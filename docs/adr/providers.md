# Mail adapters, thread identity, roles and actions

- [ADR 0011: Preserve provider-native mail adapters](#adr-0011-preserve-provider-native-mail-adapters)
- [ADR 0009: Keep thread identity scoped to one mailbox connection](#adr-0009-keep-thread-identity-scoped-to-one-mailbox-connection)
- [ADR 0014: Require trustworthy mailbox role mapping](#adr-0014-require-trustworthy-mailbox-role-mapping)
- [ADR 0015: Queue provider mail actions optimistically](#adr-0015-queue-provider-mail-actions-optimistically)
- [ADR 0031: Refresh On-Premises Exchange Connection OAuth authorization on device](#adr-0031-refresh-on-premises-exchange-connection-oauth-authorization-on-device)
- [ADR 0056: Keep the Google Gmail REST client internal-only](#adr-0056-keep-the-google-gmail-rest-client-internal-only)

## ADR 0011: Preserve provider-native mail adapters

Expose provider capabilities rather than forcing all mailboxes through IMAP.
[ADR 0069](0069-expand-the-apple-launch-to-power-user-mail.md) replaces the Gmail-only rollout in [ADR 0059](platform.md#adr-0059-replace-the-client-for-a-shared-cross-platform-product). POP3 and on-premises
EWS here describe legacy adapter boundaries, not launch commitments.

The shared mail domain will be implemented by provider-specific adapters behind one provider-neutral Mailbox Connection boundary rather than routing every mailbox through IMAP and SMTP. The boundary carries distinct typed Product Account, Mailbox Connection, Stable Provider Mailbox Identity, Thread, and Stable Provider Message Identity values and explicitly declares metadata synchronization, reading, provider search, push registration, sending, reply, forward, historical-categorization, and Provider Mail Action capabilities. Presentation code consumes those capabilities instead of switching on provider type. Gmail will continue using the Gmail API, generic providers will use IMAP and SMTP, Exchange Online and Microsoft 365 will use Microsoft Graph, and Exchange Web Services will be reserved for on-premises Exchange because Graph does not support it. POP3 will use a deliberately reduced legacy adapter that retrieves from one maildrop, sends through a separately configured SMTP connection authenticated as the mailbox's selected sender identity, leaves server copies by default, keeps folder and read state product-owned instead of claiming IMAP-equivalent synchronization, and has no server-side body-search capability. SMTP acceptance completes its Outbox delivery attempt and records the message in the product-owned Sent role; because POP3 cannot reconcile a provider Sent mailbox, the adapter neither claims a server copy nor retries a completed delivery solely to create one. A POP3 connection may search locally retained metadata, while body search is unavailable unless the body is already present in the bounded encrypted cache; it must not fetch or retain additional bodies solely to provide search. This accepts multiple integration implementations and explicit capability differences to retain provider-native incremental sync, push, labels, authentication, and actions instead of reducing every connection to the lowest common protocol capabilities. The EWS boundary also avoids depending on a service that [Microsoft is retiring from Exchange Online](https://learn.microsoft.com/en-us/exchange/clients-and-mobile-in-exchange-online/deprecation-of-ews-exchange-online).

## ADR 0009: Keep thread identity scoped to one mailbox connection

Threads shown in a Unified Mailbox will remain scoped to one Mailbox Connection rather than merging related messages across accounts. Within a connection, a reliable provider conversation identity is preferred; otherwise RFC `Message-ID`, `In-Reply-To`, and `References` linkage is used, while subject similarity alone never merges messages and unlinked messages remain separate. This preserves sending identity, permissions, provider actions, and sync identity while favoring harmless false splits over dangerous false merges. See [RFC 5322](https://www.rfc-editor.org/info/rfc5322/).

## ADR 0014: Require trustworthy mailbox role mapping

Unified Mailboxes will normalize provider mailboxes and labels through canonical Mailbox Roles. Provider-native semantics and IMAP `SPECIAL-USE` markers are trusted when unambiguous; otherwise connection setup asks the user to map required roles and permits later changes. A changed mapping reclassifies existing local metadata and applies to future synchronization; the prior mapping remains available until migration completes and is restored if migration fails. Every pending Provider Mail Action whose target or meaning changes is cancelled until the user reconfirms it against the new mapping. The product accepts additional setup friction and will not guess from localized folder names, avoiding incorrect sent-mail placement and destructive actions against the wrong folder. See [RFC 6154](https://www.rfc-editor.org/rfc/rfc6154.html).

Generic IMAP setup therefore reads `SPECIAL-USE`, accepts a role only when exactly one provider mailbox declares it, and asks for explicit Drafts, Sent, Archive, Spam, or Trash values only where the result is missing or ambiguous. Saved setup can be reopened and reverified after changing those mappings. The setup screen does not infer localized names. A Legacy POP3 Connection omits server mailbox mappings because its reduced contract uses product-owned local roles.

## ADR 0015: Queue provider mail actions optimistically

Provider Mail Actions will update local mailbox presentation immediately and persist as ordered Pending Provider Actions scoped to their Mailbox Connection until the provider confirms them. Each action has a stable idempotency key and immutable attempt record. One action executes at a time per connection; transient failures retry with bounded exponential backoff and jitter for at most five attempts, then stop in a visible user-action-required state while preserving the unresolved optimistic state for reconciliation or discard. Every dispatch from the queue, including its initial resume, an automatic retry, and a user-triggered blocked-action retry, first revalidates the current Trusted Device. Failed revalidation performs no provider call and enters the existing revoked-session cleanup path. While an action is user-action-required, later actions for that connection remain queued; reconciliation or discard resolves the blocked action, restores provider-derived state when needed, and replays those later actions in order. Other connections continue independently. An ambiguous response is reconciled with the provider before retrying; every mutating action must have provider-supported idempotency or reconciliation that proves its effect, otherwise it transitions to user-action-required rather than being replayed. An IMAP move, archive, or copy is retried only after reconciliation proves the source-to-target mapping. Permanent rejection restores provider-derived state, then replays later pending actions in order so newer optimistic changes are preserved, and surfaces a visible failure. An incomplete metadata refresh is not authoritative enough to contradict a provider-confirmed action: cached-message controls remain available during historical backfill and enqueue without waiting for that sync to finish, while the optimistic projection remains until refreshed metadata confirms the action or a complete reconciliation observes a contradiction. Product-owned actions such as Pin synchronize independently. A bulk batch expands into ordered actions queued behind existing work for each Mailbox Connection; compatible EWS messages selected for one action share one queued attempt, so the adapter performs one mailbox-wide pre-action reconciliation and at most one best-effort post-commit refresh for the whole selection instead of per message. Messages are compatible only when shared scheduling and mailbox refresh preserve each message's provider-specific identity refresh, ambiguity evidence, retry state, provider idempotency, and immutable attempt guarantees; coalescing never replaces those per-message semantics with batch-level state. Execution is serialized within each connection, while batches for different connections may proceed independently, preserve successful batches, and report failures by connection rather than pretending to provide a cross-provider transaction. A failure lookup records the matched Pending Provider Action IDs and whether they cover every selected stable message ID. Reconciled selection evidence remains available across partial lookups until the complete selection is covered, is bounded in memory, and is cleared with its connection or Product Account. A complete lookup with no failure details is authoritative success, while an incomplete or unavailable lookup may fall back to the connection-level resume or retry error. This accepts reconciliation complexity to keep locally cached mail responsive and usable offline without silently losing user intent.

EWS action coalescing changes only scheduling: it does not change credential handling, expose additional mail content, or move persistence outside the existing device-local Pending Provider Action boundary.

### Amendment — 2026-12-18: Move to another provider's Mailbox Connection

The product owner approved on 2026-12-17 that Move may target a folder in
another Mailbox Connection of the same Profile, including one with another
provider ([#4352](https://github.com/unwired-dev/product/issues/4352)). Such a
move is two ordered steps on two connections, never a cross-provider
transaction.

- **Queue and order.** The move is one Pending Provider Action on the source
  connection, kept in its device-local encrypted mailbox state. The message
  leaves the source's presentation at once. Each attempt revalidates the
  Trusted Device through each connection's own provider write. It reads the
  source's original RFC 5322 bytes, copies them into the destination folder
  and confirms the copy. Only then does it queue the source message's move to
  the source's Trash, which the source queue settles like any other action. A
  later action on the same message waits behind the move.
- **What moves.** The original bytes move unchanged: headers, body and
  attachments, including 8-bit content that is not UTF-8. Read state and the
  star become the destination's `\Seen` and `\Flagged` flags, and the received
  date becomes its `INTERNALDATE`. Gmail takes the read state and star as its
  `UNREAD` and `STARRED` labels, and its date from the message's `Date` header,
  the one date its import accepts besides the moment of import. Microsoft
  takes the read state; Unwired shows no star for Microsoft mail, so none
  comes along. Its received date is the moment of the move, because the
  import cannot set one, while the sent date comes from the `Date` header.
  Microsoft takes messages of at most 3 MB, within Graph's 4 MB request
  limit; a larger one is refused. Labels, categories, other folder
  memberships and the Thread stay with the source
  ([ADR 0009](#adr-0009-keep-thread-identity-scoped-to-one-mailbox-connection)).
  So do product-owned state such as Pins. Drafts are not offered.
- **At the source.** The source message moves to the source's Trash, where the
  provider keeps it recoverable for its own retention period (Gmail empties
  Trash after 30 days). In Gmail, trashing removes the message from all its
  labels. The client never expunges or permanently deletes the source.
- **Proof of the copy.** A move requires exactly one valid `Message-ID` in the
  source bytes; without one no copy could be proven, so the move is refused,
  nothing is copied and the message returns. Before its first APPEND the
  action records the destination folder's `UIDVALIDITY` and `UIDNEXT`. A copy
  counts as this move's only when it has that `UIDVALIDITY`, the same
  `Message-ID` and a UID at or above the recorded `UIDNEXT`, or when the
  server's `APPENDUID` names it. A Mail Rule on another device can take a copy
  out of the Inbox before the move has found it, when the reply was lost or
  named no UID, and another move can then bring the same message there. So if
  another folder, other than Sent, Drafts and All Mail, holds the `Message-ID`,
  the server did not list and search every folder, or the destination has more
  than one such copy, the move stops as user-action-required. A rule moves no
  mail to those three, nor to Junk or Trash. The action also records the
  server's folders and which of them it searches, and stops if either has since
  changed. It also stops if none were recorded, because the server did not list every folder or
  the app was from before Mail Rules. If the Inbox holds no copy, it is appended
  again only while the Inbox still has the recorded `UIDNEXT`, which proves that
  none was made. Any other new mail there since then also stops the move. No list
  shows a folder that a rule could use only between two attempts. If a rule put
  the copy there and another move then brought the same message into the Inbox,
  this move takes that one for its own: no mail is lost, but its Undo moves the
  other copy to Trash. A copy the
  destination already held, such as the same message delivered to both accounts,
  is never mistaken for it. A rule can also move one that the Inbox already held
  into the destination. So for a move to another folder the action records which
  ones the Inbox holds, and a new one in the folder stops the move unless the
  Inbox still holds them all. A search names only the newest two, so more than
  two also stop it. So does a move that an app from before Mail Rules began, if
  the folder has a new one, in IMAP and in Microsoft. One that reaches the Inbox
  only after the action recorded this, and that a rule files in the destination
  before an interrupted move tries again, is taken for the copy, and Undo moves
  it to Trash. So is one that is delivered to the destination in that time, as
  before Mail Rules. The `Message-ID` alone identifies a message here: if a
  sender gave it to two different messages, the source is still in its Trash.
  The other destinations follow the same rule
  ([#4392](https://github.com/unwired-dev/product/issues/4392)):
  - **Gmail** imports the bytes with `messages.import`, which the existing
    `gmail.modify` grant covers. Before the import the action records Gmail's
    history ID. A copy counts as this move's only when Gmail's history lists it
    as added after that ID with the same `Message-ID`; the import's reply names
    which one, and a reply naming any other message stops the move. Gmail may
    merge an import with a message it already holds
    under the same `Message-ID`, so a Gmail account that holds one anywhere,
    Spam and Trash included, refuses the move before anything is imported. So
    does a `Message-ID` a Gmail search cannot name exactly. History Gmail no
    longer keeps proves nothing, as a changed `UIDVALIDITY` does.
  - **Microsoft** imports the bytes into the folder with Graph's `importMime`,
    which makes a delivered, non-draft message without sending it. Before the
    import the action records the IDs of the messages with the same
    `Message-ID` in every folder, because a Mail Rule can move one that the
    Inbox already held into the destination. A copy counts as this move's only
    when the import's reply names it, or it is the one such message in the
    folder that the record does not name. A Mail Rule on another device can
    also take the copy out of the Inbox, so for a move to the Inbox a new one
    in another folder stops the move as user-action-required.
- **Failure and partial copies.** An interrupted or ambiguous attempt
  reconciles before it retries: if the destination holds this move's copy, it
  is not appended again and the source is trashed once. A changed
  `UIDVALIDITY` cannot prove either outcome, so the action stops as
  user-action-required. So does the fifth failed attempt, for example while
  the destination is offline or needs reauthorization. The message stays out
  of the source's presentation until the person retries or discards the
  action. Discard returns it and leaves any copy the destination may hold. A
  definite refusal (a missing destination folder, a rejected APPEND or no
  usable `Message-ID`) appends nothing, returns the message and reports the
  failure. Only the source queue waits on a blocked move; the destination's
  queue continues.
- **Undo.** Until a copy may have been sent, Undo removes the queued move
  without a provider call. After the move completes, Undo queues the source
  message's return from Trash, then queues this move's copy, named by its
  recorded UID or provider message ID, for the destination's Trash. It never touches another copy,
  and nothing is expunged. While a copy is being made, Undo is unavailable.
- **Privacy.** The bytes travel from the device to the destination provider
  over that connection's authenticated TLS session. They never reach Convex
  or any other backend, are never written to disk and are never logged. They
  are held in memory for one attempt, at most 40 MB, and each retry reads the
  source again. The durable action holds only identifiers: the source message
  and its metadata, the destination connection, Profile and folder, and the
  recorded folder state. Logs and diagnostics carry neither the `Message-ID`
  nor folder names. Destinations are limited to the same Product Account and
  Profile when the move is offered, queued and dispatched. The copy then
  synchronizes and caches like any other message of the destination.
- **Capabilities.** A connection offers this move only when its adapter
  declares the needed capability
  ([ADR 0011](#adr-0011-preserve-provider-native-mail-adapters)): the source
  reads original bytes and the destination accepts a byte-exact APPEND with
  flags and date, and can move the copy to a trustworthy Trash for Undo. A
  destination's Drafts, All Mail and Trash are not offered. Every source
  reads the original bytes through its own provider: Gmail's raw format,
  Microsoft's MIME from `GET /messages/{id}/$value`, and the IMAP message
  source. An IMAP source keeps the move in its own encrypted document and
  goes to its Trash through the IMAP action queue once the copy is proven.
  Destinations are IMAP folders, Gmail's Inbox and user labels, and a
  Microsoft account's Inbox and own folders.
- **Microsoft destinations (owner decision, 2026-12-20).** Graph's
  `importMime` is a beta API: Microsoft does not support beta APIs in
  production, offers it only in its global cloud and may change it. Only one
  vault adapter calls it, so its v1.0 successor replaces one address. It needs
  the delegated `Mail-Advanced.ReadWrite` scope, which only a tenant
  administrator can grant and which personal Microsoft accounts cannot hold.
  Sign-in and reauthorization keep asking for the same scopes as before, so
  nothing they do changes or fails. A work or school connection without the
  scope asks Microsoft for it at most once per app session, by refreshing its
  tokens without a prompt; this succeeds only once an administrator has
  consented for the app. A refusal leaves the saved tokens and mail access as
  they were. A refresh keeps the scope once granted, and drops it without a
  prompt if the administrator withdraws it. A Microsoft connection's folders
  are offered as destinations only while its tokens hold the scope and
  `Mail.ReadWrite`, so a personal account's never are. Undo of a finished move
  trashes the copy with `Mail.ReadWrite` alone.

## ADR 0031: Refresh On-Premises Exchange Connection OAuth authorization on device

An On-Premises Exchange Connection uses OAuth 2.0 authorization code with PKCE through the system authentication session. The Apple target supplies the organization's HTTPS authorization endpoint, HTTPS token endpoint, public client identifier, callback scheme, and EWS scope. Unwired does not accept or bundle a client secret.

The access token, refresh token, and access-token expiry are one device-local authorization record in the ThisDeviceOnly Keychain. They never enter Product Sync or Convex. The synchronized EWS definition continues to contain only the reviewed endpoint, mailbox identity, username, authorization method, and server version. An older OAuth authorization record without refresh metadata fails closed as authorization-required instead of attempting provider access with an indefinitely stale token.

Every adapter path obtains authorization at the provider-access boundary. Tokens within five minutes of expiry are refreshed there, and concurrent callers for one mailbox share the same in-flight exchange. A successful exchange replaces the Keychain record, including a rotated refresh token, before the EWS request proceeds. An `invalid_grant` response clears the unusable authorization and requires the user to sign in again; transient transport and server failures preserve the refresh credential for a later retry.

### Consequences

Each operator must supply and rotate the provider endpoints and public client identifier. A rejected refresh grant presents a user-visible reauthorization prompt. Removing the device's Keychain authorization record removes mailbox access on that device while leaving the synchronized connection in place.

## ADR 0056: Keep the Google Gmail REST client internal-only

**Prototype only.** [#434](https://github.com/unwired-dev/product/issues/434)
kept Google's generated REST client out of production. Its binary cost was
disproportionate for search alone. A broader migration needs separate approval,
a binary budget and staged rollout. Keep SDK types inside the adapter and
authorization device-local and request-scoped. [ADR 0059](platform.md#adr-0059-replace-the-client-for-a-shared-cross-platform-product) supersedes the
Swift build configuration; it does not approve a new dependency.
