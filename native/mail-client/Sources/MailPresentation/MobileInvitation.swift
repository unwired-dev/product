import Foundation
import MailDomain
import MailEngine
import Observation

/// Keep the organizer clock separate from the device clock, including date changes.
struct InvitationTime {
  let when: String
  let organizerTime: String?

  init(
    start: MeetingTime, end: MeetingTime?, zone: String?, name: String,
    catalog: InterfaceCatalog, device: TimeZone = .autoupdatingCurrent
  ) {
    let first = Date(timeIntervalSince1970: start.at / 1000)
    let last = end.map { Date(timeIntervalSince1970: $0.at / 1000) }
    let local = Date.FormatStyle(locale: catalog.locale, timeZone: start.allDay ? .gmt : device)
    func day(_ date: Date, _ style: Date.FormatStyle) -> String {
      date.formatted(style.weekday(.abbreviated).day().month(.abbreviated).year())
    }
    func range(_ a: String, _ b: String) -> String {
      catalog.text("invitation.dateRange", values: ["start": a, "end": b])
    }
    func describe(_ style: Date.FormatStyle, includeDay: Bool) -> String {
      func time(_ date: Date) -> String { date.formatted(style.hour().minute()) }
      func instant(_ date: Date) -> String {
        catalog.text("invitation.dateTime", values: ["date": day(date, style), "time": time(date)])
      }
      guard let last else { return includeDay ? instant(first) : time(first) }
      if day(first, style) != day(last, style) { return range(instant(first), instant(last)) }
      return catalog.text(
        includeDay ? "invitation.timeRange" : "invitation.times",
        values: ["date": day(first, style), "start": time(first), "end": time(last)])
    }
    if start.allDay {
      // DATE endpoints are exclusive UTC calendar days.
      let from = day(first, local)
      let through = day(last?.addingTimeInterval(-86400) ?? first, local)
      when = catalog.text(
        "invitation.allDay", values: ["date": from == through ? from : range(from, through)])
      organizerTime = nil
      return
    }
    when = describe(local, includeDay: true)
    // CLDR maps aliases to one zone, but keeps cities with the same offset distinct.
    func clock(_ id: String) -> String {
      let key = Locale.identifier(.bcp47, from: "en@timezone=" + id)
      if key == "en-u-tz-gmt" { return "en-u-tz-utc" }
      return key.hasPrefix("en-u-tz-") ? key : id
    }
    guard let zone, let remote = TimeZone(identifier: zone), clock(zone) != clock(device.identifier)
    else {
      organizerTime = nil
      return
    }
    func place(_ id: String) -> String {
      guard !id.hasPrefix("Etc/"), let city = id.split(separator: "/").last else { return id }
      return city.replacingOccurrences(of: "_", with: " ")
    }
    let other = Date.FormatStyle(locale: catalog.locale, timeZone: remote)
    let sameDay = [first, last ?? first].allSatisfy {
      day($0, local) == day(first, local) && day($0, other) == day(first, local)
    }
    organizerTime = catalog.text(
      "invitation.organizerTime",
      values: [
        "yours": place(device.identifier), "name": name, "place": place(zone),
        "when": describe(other, includeDay: !sameDay),
      ])
  }
}

@Observable final class InvitationResponse {
  private(set) var status: InvitationStatus?
  private(set) var busy = false
  private(set) var failure: DeliveryFailure?

  func update(
    reader: MessageReader, in scene: MobileScene, choice: InvitationChoice? = nil,
    check: Bool = false
  ) async {
    guard !busy, scene.inbox.presentation === reader, let mailbox = scene.readerMailbox,
      let event = reader.invitation
    else { return }
    busy = true
    failure = nil
    defer { busy = false }
    do {
      let next: InvitationStatus
      if let outbox = scene.outbox {
        if let choice {
          next = try await outbox.respond(choice, to: reader)
        } else if check {
          next = try await outbox.checkResponse(reader)
        } else {
          next = try await outbox.invitationStatus(reader)
        }
      } else {
        // The local transcript can read invitations but never submit or queue a reply.
        try await reader.requireCurrent()
        guard choice == nil && !check else { throw DeliveryFailure.offline }
        next = mailbox.canSend && event.invites(mailbox.address) ? .unanswered : .unavailable
      }
      guard scene.inbox.presentation === reader else { return }
      status = next
    } catch {
      guard scene.inbox.presentation === reader else { return }
      failure = error as? DeliveryFailure ?? .refused
    }
  }
}

#if os(iOS)
  import SwiftUI

  struct MobileInvitation: View {
    let reader: MessageReader
    let scene: MobileScene
    let mailbox: InboxConnection
    let compact: Bool
    @State private var response = InvitationResponse()
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var size
    private var colors: MailColors { MailColors(scheme: scheme) }
    private var catalog: InterfaceCatalog { scene.catalog }
    private func title(_ key: String, _ values: [String: String] = [:]) -> String {
      catalog.text("invitation." + key, values: values)
    }

    var body: some View {
      if let event = reader.invitation {
        let organizer = event.organizerName ?? event.organizer
        let first = event.organizerName?.split(whereSeparator: \.isWhitespace).first.map(
          String.init)
        let time = InvitationTime(
          start: event.start, end: event.end, zone: event.timeZone, name: first ?? event.organizer,
          catalog: catalog)
        VStack(alignment: .leading, spacing: 12) {
          Label(
            title(event.cancelled ? "cancelledBy" : "from", ["name": organizer]),
            systemImage: "calendar"
          )
          .font(.footnote.weight(.semibold)).foregroundStyle(colors.secondary)
          Text(event.summary ?? title("untitled")).font(
            compact ? .headline : .subheadline.weight(.semibold)
          )
          .strikethrough(event.cancelled).accessibilityAddTraits(.isHeader)
          VStack(alignment: .leading, spacing: 6) {
            row("when", time.when, time.organizerTime)
            if let location = event.location, !location.isEmpty { row("where", location) }
            row("organizer", organizer, event.organizerName == nil ? nil : event.organizer)
            if !event.cancelled {
              if event.invites(mailbox.address) {
                let address =
                  mailbox.providerLabel.map {
                    title("yourAddress", ["address": mailbox.address, "provider": $0])
                  } ?? mailbox.address
                row("invited", title("you"), address)
              } else {
                row("invited", event.attendees.joined(separator: ", "))
              }
            }
          }
          colors.rule.frame(height: 1)
          if event.cancelled {
            Text(title("meetingCancelled"))
          } else if event.ambiguous {
            Text(title("ambiguous"))
          } else {
            controls(organizer)
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .font(compact ? .subheadline : .footnote)
        .padding(14).background(colors.commandField, in: .rect(cornerRadius: compact ? 16 : 10))
        .task { await response.update(reader: reader, in: scene) }
      }
    }

    private func row(_ key: String, _ value: String, _ detail: String? = nil) -> some View {
      let label = Text(title(key)).foregroundStyle(colors.secondary)
      let content = VStack(alignment: .leading, spacing: 2) {
        Text(value)
        if let detail { Text(detail).foregroundStyle(colors.secondary) }
      }
      return Group {
        if size.isAccessibilitySize {
          VStack(alignment: .leading, spacing: 2) {
            label
            content
          }
        } else {
          HStack(alignment: .top, spacing: 8) {
            label.frame(width: compact ? 76 : 80, alignment: .leading)
            content
          }
        }
      }
      .accessibilityElement(children: .combine)
    }

    @ViewBuilder private func controls(_ organizer: String) -> some View {
      if response.busy {
        ProgressView()
      } else if let failure = response.failure {
        VStack(alignment: .leading, spacing: 2) {
          if failure == .offline {
            Text(title("offline")).fontWeight(.semibold)
            Text(title("offlineDetail")).foregroundStyle(colors.secondary)
          }
          Button(catalog.text("common.retry")) { update() }
        }
      } else {
        switch response.status {
        case nil: ProgressView()
        case .unanswered, .updated:
          let prompt = responsePrompt(organizer)
          VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 8) {
              Image(systemName: "circle").foregroundStyle(colors.secondary)
                .frame(width: compact ? 18 : 17).accessibilityHidden(true)
              VStack(alignment: .leading, spacing: 2) {
                Text(prompt.heading).fontWeight(.semibold)
                Text(prompt.detail).foregroundStyle(colors.secondary)
              }
            }
            ViewThatFits(in: .horizontal) {
              HStack(spacing: 8) { actions }
              VStack(spacing: 8) { actions }
            }
            .buttonStyle(.bordered).buttonBorderShape(.capsule).tint(colors.ink)
          }
        case .unknown: Button(title("checkAgain")) { update(check: true) }
        case .sent(let answer): Text(title(answer.choice.rawValue))
        case .pending: Text(title("inOutbox"))
        case .older: Text(title("older"))
        case .receiveOnly: Text(title("cannotSend"))
        case .unavailable: Text(title("elsewhere"))
        }
      }
    }

    private func responsePrompt(_ organizer: String) -> (heading: String, detail: String) {
      if case .updated(let prior) = response.status {
        return (title("changedTime", ["name": organizer]), title(prior.choice.rawValue + "Earlier"))
      }
      return (
        title("unanswered"),
        title("unansweredDetail", ["name": organizer, "address": mailbox.address])
      )
    }

    @ViewBuilder private var actions: some View {
      choice("accept", .accepted)
      choice("maybe", .tentative)
      choice("decline", .declined)
    }

    private func choice(_ label: String, _ action: InvitationChoice) -> some View {
      Button {
        update(action)
      } label: {
        Text(title(label)).fontWeight(.semibold).frame(maxWidth: .infinity)
      }
    }

    private func update(_ choice: InvitationChoice? = nil, check: Bool = false) {
      Task { await response.update(reader: reader, in: scene, choice: choice, check: check) }
    }
  }
#endif
