# Blocking, Inbox Cleanup and unsubscribe

- [ADR 0051: Enforce profile-scoped Blocked Senders on trusted devices](#adr-0051-enforce-profile-scoped-blocked-senders-on-trusted-devices)
- [ADR 0078: Block explicit sender domains beside exact Blocked Senders](#adr-0078-block-explicit-sender-domains-beside-exact-blocked-senders)
- [ADR 0043: Make Inbox Cleanup reviewed and recoverable](#adr-0043-make-inbox-cleanup-reviewed-and-recoverable)
- [ADR 0044: Isolate standards-based unsubscribe actions](#adr-0044-isolate-standards-based-unsubscribe-actions)

## ADR 0051: Enforce profile-scoped Blocked Senders on trusted devices

Blocked Senders are profile-scoped Mail Workflow Preferences represented by exact normalized email addresses. The Apple client synchronizes their last-writer-wins block and unblock mutations through an opaque singleton protected by End-to-End Encrypted Product Sync. The backend sees a stable record identifier and encrypted payload, never readable sender addresses, message identities, or provider mutation requests. A device keeps pending mutations locally so blocking and unblocking remain available offline and converge when Product Sync returns.

Enforcement happens only for messages identified as newly arriving by a Mailbox Connection synchronization. An exact normalized sender match is removed from that synchronization's new-message notification candidates and, when the current trusted device is authorized and the connection supports the recoverable delete action, is enqueued through the existing durable Provider Mail Action boundary to move it to Trash. Device-local receipts prevent the same arrival from being enqueued repeatedly. Existing messages are not scanned retroactively, display names and domains do not match, provider aliases are not inferred, and unblocking does not restore mail already moved to Trash.

This keeps provider credentials and execution on trusted devices, preserves recoverability and Pending Provider Action retry semantics, and makes capability gaps visible in Account Settings. It accepts that a profile can retain a synchronized preference while a connection waits for an authorized capable trusted device to enforce it.

## ADR 0078: Block explicit sender domains beside exact Blocked Senders

### Context

[ADR 0051, Enforce profile-scoped Blocked Senders on trusted devices](#adr-0051-enforce-profile-scoped-blocked-senders-on-trusted-devices)
matches a **Blocked Sender** by its exact normalized address, never by a display
name or domain. On 2 November 2026 the product owner approved
[#1691](https://github.com/unwired-dev/product/issues/1691), which lets a person
block a whole sender domain, and on 12 November approved its block sheet and
Settings frames: subdomains are included by default, the sender's own host is
offered alone, and contacts at the domain can be exempted.

### Decision

A **Blocked Domain** is a separate profile-scoped preference beside the Blocked
Senders, so ADR 0051's exact-address rule for a Blocked Sender stays. It holds one
normalized domain the person chose explicitly, whether it also matches every
subdomain, and the exact addresses at it that it lets through. A domain is matched
as sender addresses carry it: lowercase letter, digit and hyphen labels, with an
internationalized name in its ASCII (`xn--`) form. Nothing is inferred: no
organization, display name, alias or lookalike domain matches, and a subdomain
matches only when the person chose it.

Blocked Domains live in the same device document and the same sealed Private Sync
record per **Mail Profile** as the Blocked Senders, merged domain by domain with
the same last-writer-wins rule and unblock tombstones. A record without domains
keeps its earlier shape, and a device that predates Blocked Domains reads the
addresses alone. Enforcement is ADR 0051's: only new arrivals, no notification, a
recoverable move to Trash through the owning **Mailbox Connection**, device-local
receipts and nothing restored by unblocking. An arrival whose exact address is a
Blocked Sender counts for that Blocked Sender, not for a Blocked Domain.

### Consequences

The backend still sees only an opaque record identifier and ciphertext. Exempt
addresses are stored and synchronized inside that ciphertext, since enforcement
runs where Contacts may not be readable. A device that predates Blocked Domains
rewrites a Profile's record without its domains when it changes an address there;
devices that know Blocked Domains publish them again on their next pass.
Choosing which domain the sheet offers, reading Contacts at the domain and showing
lookalike domains with their real characters belong to the clients
([#1691](https://github.com/unwired-dev/product/issues/1691)).

## ADR 0043: Make Inbox Cleanup reviewed and recoverable

Inbox Cleanup will detect candidates on device and present a reviewable proposal rather than deleting mail automatically. The first-release eligibility predicate is the **Inbox Cleanup Candidate** definition in the [organization glossary](../domain/organization.md): a message must currently belong to Inbox, be read, be assigned the **Newsletters & Promotions** **System Category**, be older than 90 days, not belong to a **Thread** with a **Pin**, and have no reply evidence; the stated category and Spam or Trash exclusions also apply. A proposal selects individual **Inbox Cleanup Candidates**. The review UI may group candidates by **Thread**, but selecting that group expands to the individual eligible message identities and never enqueues a Thread-level action. The final action states how many messages will move to the Mail Provider's Trash; permanent erasure is outside this feature.

The Apple client owns detection, review, final revalidation, and enqueueing through the existing durable Provider Mail Action boundary. A Unified Inbox proposal may span Mailbox Connections and reports each connection's outcome without claiming a cross-provider transaction. Immediately before enqueueing, the client revalidates every selected candidate against the same eligibility predicate. If the eligible set changes, it returns to confirmation, identifies skipped messages, and displays the updated final Move to Trash count; only that reconfirmed set is enqueued. Each queued action records the selected message's **Stable Provider Message Identity** and is bound to its **Mailbox Connection**; a local database ID, Thread identity, or unscoped provider ID cannot identify the action. Immediately before provider mutation, execution revalidates that identity against the same eligibility predicate, cancels and reports candidates that changed, and moves only the unchanged eligible set to Trash. One proposal contains at most 500 messages, explains each group in plain language, and permits deselection; successful moves offer immediate Undo when supported, while provider Trash remains the longer recovery boundary. The TypeScript backend receives neither candidate content nor provider execution requests.

For an initial display, the card appears when one normalized sender mailbox address has at least ten eligible messages or the selected Inbox scope has at least fifty candidates. The sender key is the RFC 5322 `addr-spec` parsed from the `From` header after removing display-name and comment formatting, then canonicalized using rules configured for that Mail Provider. Without a provider rule, canonicalization preserves the local-part's case and normalizes only the domain's case. The sender threshold aggregates by this provider-scoped key and never crosses the selected Mailbox Connection Inbox or Unified Inbox scope. Not Now records a 30-day cooldown in Inbox Cleanup's **Feature Suggestion Preference** for the same Product Account and selected Inbox scope: either one Mailbox Connection's Inbox or the Unified Inbox selection. The Apple client computes the local baseline from the total eligible candidate count in that scope and owns every preference transition. The card may return early when the current eligible count for the same scope reaches at least twice that baseline, even when the doubled count is below the initial 50-candidate threshold. Showing the doubled-count card consumes that early-return eligibility: before rendering it, the client records the display time as the new cooldown start and the current eligible count as the new baseline, so the same candidate set cannot repeatedly display the card. It may next appear when that new cooldown expires or the eligible count doubles again; a later Not Now replaces both values. The TypeScript backend only transports or stores the opaque end-to-end-encrypted preference data, and neither candidate content nor message identities cross that boundary. The first release keeps these thresholds fixed and exposes enablement and suppression settings rather than speculative rule tuning.

## ADR 0044: Isolate standards-based unsubscribe actions

The Apple client owns mailing-list header parsing, Unsubscribe detection, confirmation, one-click requests, and `mailto:` delivery. It scopes an action to the Mailing List Identity conveyed by the currently expanded or newest eligible message, rather than a display sender or an entire mixed-sender Thread. The client will prefer RFC one-click HTTPS unsubscribe, then `mailto:`; an ordinary link remains an explicit Open Unsubscribe Page action. Every action requires user confirmation. The TypeScript backend never receives an unsubscribe URL, request body, recipient, or provider request.

HTTPS unsubscribe uses an isolated, cookie-free, credential-free request boundary. It rejects authenticated URLs and any literal or resolved non-public destination, pins one validated public address while preserving TLS authentication for the original hostname, permits at most three HTTPS redirects with the same resolution and destination checks repeated at every hop, sends no referrer, and applies a 30-second aggregate deadline. The request sends only the standards-defined one-click body.

Open Unsubscribe Page is a distinct, confirmed normal external-link navigation. The Apple client accepts only an HTTPS initial URL without embedded credentials, then hands that URL to the system browser. The browser, not the app, owns cookies, stored credentials, referrer policy, redirects, and every destination after the initial handoff; the app does not inject credentials or headers and does not claim the isolated one-click guarantees for this path.

A successful response is described only as "Unsubscribe request sent"; the suggestion may return if that Mailing List Identity sends another eligible message after 14 days. The client never retries automatically after dispatch because a lost response is not proof that the request failed; it reports an uncertain outcome and allows an explicit retry. A `mailto:` unsubscribe is an ordinary outgoing message from the receiving Mailbox Connection, appears in Sent, and honors the Undo Send Window.

Gmail and Standards-Based IMAP metadata synchronization request only `List-ID`, `List-Unsubscribe`, and `List-Unsubscribe-Post` alongside the existing envelope metadata; they do not fetch a missing message body to discover an action. IMAP preserves the parsed suggestion in its device-local durable metadata and routes `mailto:` through the receiving IMAP/SMTP Mailbox Connection and shared Outbox. A receive-only or unauthorized connection explains why it cannot send while keeping an ordinary HTTPS unsubscribe page available when the message supplied one.

Microsoft Graph and Exchange Web Services likewise retrieve those headers alongside existing envelope metadata without requesting a missing message body. Microsoft Graph v1.0 exposes RFC 5322 headers as one collection, so the Apple client explicitly selects that complete collection, filters it immediately after decoding, and retains only ordered name/value pairs for those three headers in its local provider record. Graph delta links encode the original selection contract; the first sync after this contract changes therefore rebuilds local Graph metadata once instead of continuing a header-blind cursor. EWS reads the values as named `InternetHeaders` extended properties, keeps them associated with the owning item and stable search-key identity in device-local durable metadata, and routes `mailto:` through that receiving EWS Mailbox Connection and the shared Outbox. Header values, unsubscribe destinations, and request data remain device-local and never enter Product Sync.
