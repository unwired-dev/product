import Foundation
import MailContent
import MailDomain

/// An invitation that the person added to a calendar of this device.
struct InvitationEvent: Codable, Equatable {
  let uid, organizer: String
  /// Of the version that was added. What the organizer changed since is in `changes`.
  let sequence: Int
  /// Which meeting of a series it is.
  let recurrence: Double?
  /// What names the message the person added it from. An IMAP message gets another identifier when
  /// it moves to another folder, but keeps its Message-ID. Empty in what another mailbox recorded.
  var message: [String]
  /// Recorded before the calendar saves the event, so the calendar tells whether it is there.
  var event: DeviceEvent.ID
  /// True once the calendar no longer had the event, because a calendar account that is turned off
  /// cannot tell. The record stays, because an account that was just turned on gets its events back
  /// later.
  var gone: Bool?
  /// The meetings that a series did not have, for the same reason. In order, because a record is
  /// read only when it is written again as it was.
  var missing: [Double]?
  /// The meetings of an earlier version of the series that the calendar no longer had when the
  /// organizer left them out, so that they do not come back with a later one. In order, and by the
  /// starts they would have now.
  var lost: [Double]?
  /// When the organizer wrote the version that was added.
  var stamp: Double?
  /// What was added. Nil in the records of older versions of the app.
  var added: DeviceEvent?
  /// The name of its calendar, for when that one is gone.
  var calendar: String?
  /// The last change that the organizer made to the event, and to each meeting of a series alone.
  var changes: [InvitationChange]?
  /// This mailbox has been searched for changes up to a message that arrived at this time.
  var searched: String?

  /// Whether both are versions of one meeting or one series. Another organizer can use the same UID.
  func shares(_ invitation: Invitation) -> Bool {
    uid == invitation.uid && organizer.lowercased() == invitation.organizer.lowercased()
  }

  /// The meeting of this series that the invitation is for.
  func meeting(for invitation: Invitation) -> Double? {
    recurrence == nil ? invitation.recurrence : nil
  }
}

/// What the organizer changed after the person added the meeting.
struct InvitationChange: Codable, Equatable {
  /// The one meeting of a series that changed. Nil when the whole event did.
  let meeting: Double?
  var sequence: Int
  var stamp: Double?
  /// What the calendar is to have. Nil once the organizer cancelled it.
  let event: DeviceEvent?
  /// What the calendar had before, if that is known.
  var was: DeviceEvent?
  /// Recorded before the calendar saves the change, so that one that was interrupted is known and
  /// made once more.
  var pending: Bool?
  /// What earlier changes that are not known to be made may have put in the calendar instead of
  /// `was`, in order.
  var tried: [DeviceEvent]?
  /// The organizer sent another change that nothing tells apart from this one. It is not made, but
  /// gives way to a newer one.
  var unclear: Bool?
  /// True while the calendar certainly does not have it, because it was not asked to save it or
  /// refused to.
  var held: Bool?
  /// Recorded with the meetings that the person had deleted, before the calendar was first asked for
  /// it. Later a series without its last meeting looks like one that the change made shorter.
  var checked: Bool?
  /// Whether it was found when the mailbox could be reached again.
  let offline: Bool?

  /// Whether a calendar is still to get it.
  var waits: Bool { pending == true && unclear != true }

  /// Whether the organizer made this after `other`, or for one meeting in the same version.
  func follows(_ other: InvitationChange) -> Bool {
    guard sequence == other.sequence else { return sequence > other.sequence }
    guard let stamp, let earlier = other.stamp else { return true }
    return stamp >= earlier
  }
}

extension InvitationEvent {
  enum Age { case older, same, newer }

  /// Whether the invitation is about this event or one meeting of it. A series says nothing about a
  /// meeting that was added alone, unless the organizer cancelled all of it.
  func concerns(_ invitation: Invitation) -> Bool {
    shares(invitation)
      && (recurrence == nil || recurrence == invitation.recurrence
        || invitation.cancelled && invitation.recurrence == nil)
  }

  /// Whether a calendar has what the invitation is about, as far as this is known.
  func has(_ invitation: Invitation) -> Bool {
    gone != true && meeting(for: invitation).map { missing?.contains($0) != true } ?? true
  }

  func change(_ meeting: Double?) -> InvitationChange? {
    changes?.first { $0.meeting == meeting }
  }

  /// What the calendar has of the event, or of one meeting of it, unless the person changed it. A
  /// meeting that only comes with a waiting change of its series is as that one makes it.
  func current(_ meeting: Double?) -> DeviceEvent? {
    if let change = change(meeting) { return change.pending == true ? change.was : change.event }
    guard let meeting else { return added }
    guard
      let series = [current(nil), change(nil)?.event].lazy.compactMap(\.self)
        .first(where: { $0.starts?.contains(meeting) == true })
    else { return nil }
    return DeviceEvent(
      title: series.title, location: series.location,
      start: MeetingTime(at: meeting, allDay: series.start.allDay),
      end: series.end.map {
        MeetingTime(at: meeting + $0.at - series.start.at, allDay: $0.allDay)
      }, timeZone: series.timeZone)
  }

  /// What the organizer wants the calendar to have. An invitation can leave out its title.
  func wanted(_ invitation: Invitation) -> DeviceEvent {
    DeviceEvent(
      title: invitation.summary ?? current(meeting(for: invitation))?.title ?? "",
      location: invitation.location, start: invitation.start, end: invitation.end,
      timeZone: invitation.timeZone, lastStart: invitation.weeklyStarts?.last)
  }

  /// The last version that tells of the event, or of one meeting, which its series tells of too.
  private func version(of meeting: Double?) -> (sequence: Int, stamp: Double?) {
    latest(meeting).map { ($0.sequence, $0.stamp) }
      ?? change(nil).map { ($0.sequence, $0.stamp) } ?? (sequence, stamp)
  }

  /// The change of one meeting, unless the organizer changed its series after that.
  private func latest(_ meeting: Double?) -> InvitationChange? {
    guard let own = change(meeting) else { return nil }
    let series = change(nil).map { ($0.sequence, $0.stamp) } ?? (sequence, stamp)
    // One that another contradicts stays so until the series certainly is newer.
    if own.unclear == true, own.sequence == series.0, own.stamp == nil || series.1 == nil {
      return own
    }
    return (own.sequence, own.stamp ?? 0) < (series.0, series.1 ?? 0) ? nil : own
  }

  /// Whether the invitation and a change that waits are different, and nothing tells which of them
  /// the organizer wrote last.
  func contradicts(_ invitation: Invitation) -> Bool {
    guard let change = change(meeting(for: invitation)), change.pending == true,
      change.sequence == invitation.sequence
    else { return false }
    let both = change.stamp != nil && invitation.stamp != nil
    guard !both || change.stamp == invitation.stamp else { return false }
    guard (change.event == nil) == invitation.cancelled else { return both }
    return !invitation.cancelled && wanted(invitation) != change.event
  }

  /// Whether the change is for a meeting that the series never had, as far as is known. Nothing tells
  /// which ones a series of an older version of the app has.
  func lacks(_ change: InvitationChange) -> Bool {
    change.meeting != nil && change.was == nil && (added ?? self.change(nil)?.event) != nil
  }

  mutating func holdBack(_ meeting: Double?) {
    guard let index = changes?.firstIndex(where: { $0.meeting == meeting }) else { return }
    changes?[index].unclear = true
  }

  /// How the invitation compares to the version that the calendar has. Organizers can send a
  /// version again with another time stamp, and can change or cancel one without counting it.
  func age(of invitation: Invitation) -> Age {
    let meeting = meeting(for: invitation)
    let change = change(meeting) ?? change(nil)
    // A change that was made stays the one that its message tells of. Another message can have the
    // same version. One that another contradicts gives way to a later change of its series.
    let own = change.map {
      $0.unclear != true && $0.sequence == invitation.sequence && $0.stamp == invitation.stamp
        && ($0.event.map { !invitation.cancelled && $0 == wanted(invitation) }
          ?? invitation.cancelled)
    }
    let (sequence, stamp) =
      own == true ? (invitation.sequence, invitation.stamp) : version(of: meeting)
    guard invitation.sequence == sequence else {
      return invitation.sequence < sequence ? .older : .newer
    }
    let order: Age? =
      if let known = stamp, let new = invitation.stamp, known != new {
        new < known ? .older : .newer
      } else { nil }
    // Nothing tells whether it or what contradicts it is the last one.
    let latest = latest(meeting)
    if latest?.unclear == true { return order ?? .same }
    let cancelled = change.map { $0.event == nil } ?? false
    if meeting != nil, latest == nil, invitation.cancelled, !cancelled, !invitation.unclearStamp {
      // One meeting of a series can be cancelled in the version that has the series.
      return order ?? .newer
    }
    if cancelled != invitation.cancelled {
      if let order { return order }
      // A cancellation without a time stamp counts, but not one that contradicts itself.
      let contradicts = invitation.unclearStamp || invitation.stamp != nil && stamp != nil
      return cancelled ? .older : contradicts ? .same : .newer
    }
    if let meeting, latest == nil {
      // Only what differs from its series is sent about one meeting.
      guard let current = current(meeting) else {
        return order ?? (invitation.start.at == meeting ? .same : .newer)
      }
      return wanted(invitation) == current ? .same : order ?? .newer
    }
    // Nothing tells what the calendar has of an event that an older version of the app added.
    if change == nil, added == nil, order == .newer { return .newer }
    guard let event = change?.event ?? added, !invitation.cancelled, wanted(invitation) != event
    else {
      return change?.pending == true ? .newer : .same
    }
    return order ?? .same
  }

  /// Whether an invitation of the version that the calendar has names the same times as it.
  func agrees(with invitation: Invitation) -> Bool {
    let meeting = meeting(for: invitation)
    if let change = change(meeting), invitation.unclearStamp || change.unclear == true {
      return false
    }
    return invitation.cancelled
      || current(meeting).map { wanted(invitation).sameTime(as: $0) } != false
  }

  /// The organizer sent the version that the calendar has once more, so a different one that was
  /// written before that is older.
  mutating func renew(_ invitation: Invitation) {
    guard let stamp = invitation.stamp else { return }
    let meeting = meeting(for: invitation)
    // The version of one meeting can be older than that of its series, and stays so.
    let known = change(meeting).map(\.stamp) ?? version(of: meeting).stamp
    let latest = max(known ?? stamp, stamp)
    if var change = change(meeting) {
      (change.sequence, change.stamp) = (invitation.sequence, latest)
      changes = (changes ?? []).map { $0.meeting == meeting ? change : $0 }
    } else if meeting == nil {
      self.stamp = latest
    } else if let event = current(meeting), latest == stamp {
      record(
        InvitationChange(
          meeting: meeting, sequence: invitation.sequence, stamp: latest, event: event, was: nil,
          offline: nil))
    }
  }

  mutating func record(_ change: InvitationChange) {
    var others = (changes ?? []).filter { $0.meeting != change.meeting }
    guard change.meeting == nil, change.pending != true else {
      changes = others + [change]
      return
    }
    let stays = change.event.flatMap { event in change.was.map(event.sameHours(as:)) } == true
    let later = others.filter { $0.pending == true && $0.follows(change) }
    others.removeAll(where: later.contains)
    if !stays {
      // The meetings of a series that moved have other names, and none is on its own.
      others = []
      missing = nil
      if let event = change.event, let was = change.was {
        lost = lost?.compactMap { event.start(after: $0, in: was) }
      }
    }
    changes = others + [change]
    for var next in later {
      // Its meeting is as the series makes it now, or the series does not have it anymore.
      guard let now = current(next.meeting) else { continue }
      if !stays {
        (next.was, next.tried) = (now, nil)
      } else if next.was != now {
        next.tried = (next.tried ?? []) + [now]
      }
      changes?.append(next)
    }
  }
}
