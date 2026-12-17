import AuthenticationServices
import Foundation

#if os(iOS)
  import UIKit
#else
  import AppKit
#endif

// Presents Microsoft's authorization page in the system web authentication session and resolves
// its callback. The session shares the system browser's sign-in, so a Microsoft account already
// signed in there is offered.
@MainActor
final class MicrosoftAuthentication: NSObject, ASWebAuthenticationPresentationContextProviding {
  let presentation: RegistrationWindow
  init(presentation: @escaping RegistrationWindow) { self.presentation = presentation }

  private var anchor: ASPresentationAnchor?
  private var session: ASWebAuthenticationSession?

  func authenticate(_ url: URL, callbackScheme: String) async throws -> URL {
    guard let window = presentation() else { throw RegistrationError.unavailable }
    guard session == nil else { throw RegistrationError.unavailable }
    anchor = window
    defer {
      session = nil
      anchor = nil
    }
    return try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        // A session that fails to start can also call back with its error, so whichever answers
        // first answers the caller.
        let reply = SingleReply(continuation)
        let session = ASWebAuthenticationSession(
          url: url, callback: .customScheme(callbackScheme)
        ) { callback, error in
          if let callback {
            reply.resume(.success(callback))
          } else if (error as? ASWebAuthenticationSessionError)?.code == .canceledLogin {
            reply.resume(.failure(RegistrationError.cancelled))
          } else {
            reply.resume(.failure(error ?? RegistrationError.unavailable))
          }
        }
        session.presentationContextProvider = self
        self.session = session
        if !session.start() {
          self.session = nil
          reply.resume(.failure(RegistrationError.unavailable))
        }
      }
    } onCancel: {
      Task { @MainActor in self.session?.cancel() }
    }
  }

  nonisolated func presentationAnchor(for session: ASWebAuthenticationSession)
    -> ASPresentationAnchor
  {
    MainActor.assumeIsolated { anchor ?? ASPresentationAnchor() }
  }
}
