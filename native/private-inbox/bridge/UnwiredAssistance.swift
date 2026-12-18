import Foundation
import FoundationModels
import React

// On-device assistance through Apple's system language model and Translation. It reads only the
// text the app passes, never fetches mail and has no cloud fallback; Private Cloud Compute is only
// checked for readiness.
@objc(UnwiredAssistance)
final class UnwiredAssistance: NSObject {
  // Generation and translation requests by id, so `cancel` stops any of them.
  @MainActor private static var tasks: [String: Task<Void, Never>] = [:]

  @objc static func requiresMainQueueSetup() -> Bool { false }

  // Runs `work` as the request's task, cancelling an earlier one under the same id. An ended task
  // removes only its own entry, so a newer task with that id stays cancellable.
  @MainActor private static func start(
    _ request: String, _ work: @escaping @MainActor () async -> Void
  ) {
    tasks[request]?.cancel()
    let task = Task { @MainActor in await work() }
    tasks[request] = task
    Task { @MainActor in
      await task.value
      if tasks[request] == task { tasks[request] = nil }
    }
  }

  private typealias Operation = LocalMailModels.Operation

  @objc(availability:rejecter:)
  func availability(
    _ resolve: @escaping RCTPromiseResolveBlock, reject: @escaping RCTPromiseRejectBlock
  ) {
    resolve(LocalMailModels.unavailable()?.rawValue ?? "available")
  }

  // Whether Apple Private Cloud Compute could serve this device now. Only reads its state: no
  // session, generation or prewarming.
  @objc(privateCloudReadiness:rejecter:)
  func privateCloudReadiness(
    _ resolve: @escaping RCTPromiseResolveBlock, reject: @escaping RCTPromiseRejectBlock
  ) {
    #if UNWIRED_ASSISTANCE_MOCK
      resolve("ready")
    #else
      let model = PrivateCloudComputeLanguageModel()
      switch model.availability {
      case .available: resolve(model.quotaUsage.isLimitReached ? "limit-reached" : "ready")
      case .unavailable(.deviceNotEligible): resolve("device-ineligible")
      case .unavailable: resolve("unavailable")
      }
    #endif
  }

  private static func respond(
    _ operation: Operation, _ request: String, _ input: String,
    _ resolve: @escaping RCTPromiseResolveBlock, _ reject: @escaping RCTPromiseRejectBlock
  ) {
    // Preserve the serial bridge's call order when registering and cancelling requests.
    DispatchQueue.main.async {
      if let reason = LocalMailModels.unavailable() {
        reject(reason.rawValue, "On-device assistance is unavailable.", nil)
        return
      }
      start(request) {
        do {
          try Task.checkCancellation()
          let text = try await LocalMailModels.generate(operation, input)
          try Task.checkCancellation()
          resolve(text)
        } catch {
          reject(
            LocalMailModels.failure(error).rawValue,
            "On-device assistance could not create a result.", nil)
        }
      }
    }
  }

  @objc(summarize:input:resolver:rejecter:)
  func summarize(
    _ request: String, input: String, resolve: @escaping RCTPromiseResolveBlock,
    reject: @escaping RCTPromiseRejectBlock
  ) {
    Self.respond(.summary, request, input, resolve, reject)
  }

  @objc(rewrite:input:resolver:rejecter:)
  func rewrite(
    _ request: String, input: String, resolve: @escaping RCTPromiseResolveBlock,
    reject: @escaping RCTPromiseRejectBlock
  ) {
    // Every Writing tool and Generate a Draft names its operation in the request.
    let operation = (LocalMailModels.fields(input)?["operation"] as? String).flatMap(Operation.init)
    Self.respond(operation ?? .rewrite, request, input, resolve, reject)
  }

  @objc(suggestReply:input:resolver:rejecter:)
  func suggestReply(
    _ request: String, input: String, resolve: @escaping RCTPromiseResolveBlock,
    reject: @escaping RCTPromiseRejectBlock
  ) {
    Self.respond(.reply, request, input, resolve, reject)
  }

  @objc(cancel:resolver:rejecter:)
  func cancel(
    _ request: String, resolve: @escaping RCTPromiseResolveBlock,
    reject: @escaping RCTPromiseRejectBlock
  ) {
    DispatchQueue.main.async {
      Self.tasks.removeValue(forKey: request)?.cancel()
      resolve(nil)
    }
  }

  @objc(translationLanguages:rejecter:)
  func translationLanguages(
    _ resolve: @escaping RCTPromiseResolveBlock, reject: @escaping RCTPromiseRejectBlock
  ) {
    Task { @MainActor in
      resolve(await LocalMailModels.languages().map { ["code": $0.code, "name": $0.name] })
    }
  }

  @objc(translate:input:target:resolver:rejecter:)
  func translate(
    _ request: String, input: String, target: String,
    resolve: @escaping RCTPromiseResolveBlock, reject: @escaping RCTPromiseRejectBlock
  ) {
    // Preserve the serial bridge's call order when registering and cancelling requests.
    DispatchQueue.main.async {
      Self.start(request) {
        do {
          try Task.checkCancellation()
          let result = try await LocalMailModels.translation(
            input, to: Locale.Language(identifier: target))
          try Task.checkCancellation()
          resolve(["source": result.source, "text": result.text])
        } catch {
          reject(
            LocalMailModels.failure(error).rawValue, "The translation could not be created.", nil)
        }
      }
    }
  }
}
