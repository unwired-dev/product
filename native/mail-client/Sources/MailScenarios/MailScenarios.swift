import MailDomain

/// Controlled Gmail responses. A lost reply still changes provider membership.
package actor ArchiveTranscript: GmailTransport {
  package enum Reply: String, Decodable { case offline, lost, ok }

  package let scope: MailboxScope
  private let target: String
  private let replies: [Reply]
  package private(set) var inInbox = true
  package private(set) var requests = 0
  package private(set) var effects = 0
  private var thread = "original"

  package init(scope: MailboxScope, target: String, replies: [Reply]) {
    self.scope = scope
    self.target = target
    self.replies = replies
  }

  package func recreate() { thread = "replacement" }

  package func request(_ request: GmailRequest) throws(MailboxFailure) -> GmailReply {
    let desired: Bool?
    let message: GmailMessageID
    switch request {
    case .metadata(let id): (message, desired) = (id, nil)
    case .archive(let id): (message, desired) = (id, false)
    case .restore(let id): (message, desired) = (id, true)
    case .inbox: throw .invalidated
    }
    guard message.scope == scope, message.id == target else { throw .invalidated }
    if let desired {
      guard message.threadId == thread, replies.indices.contains(requests) else { throw .invalidated }
      let reply = replies[requests]
      requests += 1
      if reply == .offline { throw .unavailable }
      if desired != inInbox { effects += 1 }
      inInbox = desired
      if reply == .lost { throw .unavailable }
    }
    let labels = inInbox ? #"["INBOX"]"# : "[]"
    return GmailReply(
      status: 200, body: #"{"id":"\#(target)","threadId":"\#(thread)","labelIds":\#(labels)}"#)
  }
}
