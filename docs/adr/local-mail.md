# Offline mail, search and performance

- [ADR 0012: Use local-first metadata and a bounded encrypted body cache](#adr-0012-use-local-first-metadata-and-a-bounded-encrypted-body-cache)
- [ADR 0006: Local metadata search and provider full-text search](#adr-0006-local-metadata-search-and-provider-full-text-search)
- [ADR 0018: Set a local mail performance budget](#adr-0018-set-a-local-mail-performance-budget)
- [ADR 0005: App-level encryption for sensitive local cache](#adr-0005-app-level-encryption-for-sensitive-local-cache)

## ADR 0012: Use local-first metadata and a bounded encrypted body cache

### Amendment — 2026-12-29

A provider's message preview can include text the sender hid, such as a newsletter's preheader.
The Swift app lists the text its reader shows instead, which takes the message body. The product
owner chose to read recent bodies before anyone opens them
([#4855](https://github.com/unwired-dev/product/issues/4855), after
[#4853](https://github.com/unwired-dev/product/issues/4853)). For the Swift app this replaces the
prior decision's selection and its single-part limit:

- Each Gmail and Microsoft connection selects the messages of the last 30 days among its newest 200
  cached Inbox rows, without Spam and Trash. It does not select Sent mail or pinned Threads. IMAP
  rows have no provider preview, so IMAP bodies stay on demand.
- Multipart mail is read too, because most newsletters are multipart. Gmail's reply then contains
  the message structure and its small parts. The client requests no attachment, Inline Image or
  Remote Message Content.
- The start of the text the reader shows replaces the provider's preview in the encrypted mailbox
  document.

The cost is one body download for each recent message. The one speculative lane per connection, its
yielding to interactive work, the load limits, the 500 MB cache and its eviction order are
unchanged. The selection and the single-part limit still hold for the maintained clients.

### Launch scope amendment — 2026-10-11

The power-user Apple launch requires a configurable ordinary body cache and
explicit device-local Keep Offline retention independent of ordinary eviction.
This supersedes the affected fixed-quota and retained-content eviction clauses
below for the replacement launch, without changing current implementation claims
or remote-content consent, encryption, resource bounds and cleanup. See
[ADR 0069](0069-expand-the-apple-launch-to-power-user-mail.md).

### Amendment — 2026-10-06

At the product owner's request in
[#605](https://github.com/unwired-dev/product/issues/605) review round 3, explicit
opens resolve all visible, sanitized CID references within the existing
per-message attempt, image-count, per-image and aggregate byte, axis and
decoded-pixel limits and shared presentation budget. Inline Images are not
viewport-scoped. This supersedes the inline-image portion of the combined
viewport-plus-margin rule below, as recorded in the
[ADR 0029 amendment](0029-sanitize-html-before-webkit-rendering.md#amendment--2026-10-06).
Speculative body prefetch still does not load Inline Images. Remote Message
Content retains its viewport-plus-margin rule and all authorization, policy,
transport and separate-cache constraints under
[#763](https://github.com/unwired-dev/product/issues/763). Other coordinator and
cache decisions are unchanged. The following text preserves the prior decision.

### Prior decision

Refreshing a cached body during an explicit open preserves its current protected-set and pin metadata.

Mailbox views will read Durable Message Metadata from local persistence immediately while provider synchronization updates it in the background. A newly connected mailbox becomes usable after metadata for its newest 50 messages, or all provider-visible messages when fewer exist, arrives; resumable historical metadata backfill then paginates through the complete provider-visible history with separate progress, and body prefetch starts without delaying initial availability. Backfill pauses under low storage, low power, or network loss. At each synchronization reference instant, each Mailbox Connection selects at most 500 distinct messages combined across Inbox and Sent Mailbox whose applicable received or sent timestamp falls from that instant minus 30 days through that instant, inclusive. A message appearing in both roles counts once, uses the later applicable timestamp, and uses Stable Provider Message Identity as the deterministic tie-breaker. Recent bodies and bodies belonging to pinned Threads are admitted by evicting only eligible bodies outside the combined selected-recent and pinned-Thread protected set; they never evict one another during that selection, and refused bodies remain on-demand until a later synchronization finds space. Every non-Spam, non-Trash body in a pinned Thread remains eligible regardless of those selection cutoffs, subject to that same protected-set admission rule. Spam, Trash, attachments, embedded image parts, and older unpinned bodies remain on-demand. Gmail checks body-free Content-Type metadata before prefetch and fetches only single-part plain-text or HTML messages, falling back to the provider payload MIME type when the optional header is absent; an encrypted exclusion marker prevents unchanged multipart or attachment bodies from repeating that preflight on every synchronization while leaving explicit opens on demand, but the marker is refused rather than evicting a protected readable body. Gmail cache entries use a versioned encrypted payload that retains minimized readable text together with the original decoded HTML alternative when one exists. A cache hit restores the render-ready sanitized HTML presentation before any refresh work begins instead of first showing cached plain text and then replacing its styling. An explicit message open may additionally resolve only MIME image parts referenced by normalized `cid:` sources after sanitization; image-only CID HTML remains renderable, attachment subtrees are never searched for matching content IDs, and admitted bounded bytes remain encrypted with the versioned body-cache entry for later provider-free opens while decoded presentation bytes remain memory-scoped. Forward controls remain disabled until the expanded message body is available and quote retained in-memory text directly; if that text cannot remain within its separate memory bound, forwarding stays disabled instead of falling through to a multipart provider fetch. A cached entry whose cheap entity-aware precheck finds a possible CID reference is sanitized and parsed to decide whether an explicit online refresh is required; ordinary cached HTML skips that parse during body-selection scans. Malformed payloads are removed and fetched again. System Categorization receives only the minimized text. The encrypted body cache has a 500 MB device-wide hard limit and evicts eligible opened older non-pinned bodies first, then eligible non-pinned prefetched bodies, and finally least-recently-read pinned-Thread bodies; bodies in the current selected-recent and pinned protected set are not eviction candidates until a later selection no longer protects them, and Thread Pin metadata survives eviction. Small sidecar files hold eviction timestamps, retention flags, and an opaque body-file identifier so admission, access, and selection scans do not read every encrypted body; sidecars count toward the same hard limit, are matched to the identity of their body file so an interrupted replacement cannot leave trusted stale metadata, and an older cache entry is given a sidecar when a scan can reserve its bytes without changing the readable encrypted payload. Complete Drafts, Send Reminders, and Scheduled Sends, including semantic documents, attachments, inline images, and rendered outgoing payloads, use the separately encrypted 100 MB device-wide Outgoing Content Store defined by ADR-0046 and are never evicted automatically; each synchronized item has an encrypted manifest plus independently encrypted, ordered document, payload, and asset chunks whose encoded values stay below Convex's 1 MB limit. When full, the client prevents saving additional outgoing content until the user removes or shortens an item, while incoming synchronized content that would exceed the local limit remains encrypted in Product Sync and is marked pending local storage until space is freed. This supersedes ADR-0005's on-demand-only body-fetch policy, trading additional device storage and background work for fast list rendering, faster message opening, and bounded offline reading.

Remote Message Content remains outside the body cache. After a person or their explicit loading policy authorizes a remote fetch, successful non-tracking image bytes and the approved presentation mapping enter a separate 250 MB device-wide encrypted Authorized Remote Content Cache. Its limit is a shared quota only: each entry is encrypted and namespaced by Product Account, Mail Profile, Mailbox Connection, Stable Provider Message Identity, and resource revision, with no cross-Profile deduplication. Profile Lock makes matching entries inaccessible, and Profile removal follows the existing deletion boundary. A later open restores that presentation without contacting the remote host, including after an app relaunch, until eviction or manual removal. Least-recently-used entries are evicted first, content currently displayed is protected, and Storage Settings exposes Clear Remote Content. The fixed first-release limit does not consume the 500 MB body-cache budget. The current remote-content policy and tracking-pixel rejection still govern presentation and no cache entry grants permission for a changed resource or new network request.

Message-body loading, HTML preparation, inline- and remote-image loading, prefetch, and historical metadata backfill are read-only mail work. They never create an account-wide busy state or disable navigation, Settings, composing, or actions on already available mail. Only an operation that conflicts with the same resource may wait, such as clearing a cache entry while that entry is being written or serializing provider mutations that target the same provider state; unrelated work remains interactive.

A Product Account owns a bounded, priority-aware mail load coordinator instead of a one-at-a-time body or image gate. It permits four concurrent message-body pipelines account-wide and at most two per Mailbox Connection. Each open message permits six concurrent remote-image requests within an account-wide limit of twelve. Duplicate requests for the same Stable Provider Message Identity or remote resource share one task. Every message in a Thread remains expanded, but bodies intersecting the visible viewport take priority over all off-screen bodies and scrolling immediately reprioritizes the queue. After visible bodies finish, off-screen bodies load automatically in distance-from-viewport order until the Thread is ready. Inline Images and Remote Message Content begin only for a message in the viewport or a one-viewport prefetch margin. Each connection has at most one speculative prefetch or historical-work lane, which yields immediately to interactive work. Remaining work is ordered as explicit message opens, visible-thread content, authorized remote images, then speculative body prefetch and historical work. Interactive work may overtake or cancel queued speculative work. A provider may lower only its own connection limit when its Mail Engine cannot safely multiplex; one constrained provider cannot serialize unrelated Mailbox Connections. Coordinator state remains internal and never becomes a global interface loading state.

Opening a valid cached message does not re-fetch or revalidate its body. The client invalidates a cached presentation only when provider synchronization reports a changed revision or stable identity, a security or rendering version changes, the person clears the cache, or the person explicitly requests a reload. Message Read State, provider flags, and other Durable Message Metadata continue synchronizing independently of body validity.

Opened body text retained solely for forwarding uses a 5 MB least-recently-opened memory bound and is cleared with the mailbox view model, an explicit per-message cached-body removal, or the matching connection-wide or account-wide cached-body removal. Connection-wide and account-wide cache removal remain disabled while any explicit body load is active so a late provider result cannot repopulate cleared state. Forward controls require positively retained body text and remain disabled after a failed load or when an opened body's text exceeds the bound or is evicted while still displayed, rather than falling through to a multipart provider fetch that cannot reproduce the displayed text.

## ADR 0006: Local metadata search and provider full-text search

Search metadata, mailbox state, categories and downloaded bodies locally.
Show offline coverage. [ADR 0069](0069-expand-the-apple-launch-to-power-user-mail.md) replaced provider-only body search;
[ADR 0077](0077-remove-friction-that-privacy-does-not-require.md) replaced explicit online requests. When online, also query the
provider automatically and label its results separately from saved results.
Neither a backend-readable mail index nor a durable plaintext local body index
is acceptable. See [#847](https://github.com/unwired-dev/product/issues/847).

## ADR 0018: Set a local mail performance budget

### Reference hardware amendment, 2026-10-21

The owner's [#1106](https://github.com/unwired-dev/product/issues/1106) decision
replaces the iPhone 17 performance reference with the available physical iPhone
17 Pro Max. The [operational performance contract](../agents/native-validation.md#performance-qualification)
owns current device nominations and qualification instructions. All numerical
and next-frame budgets remain unchanged. Nomination supplies no passing
measurement and does not qualify untested hardware or narrow product support.
This amendment does not change privacy or security boundaries.

### Amendment — 2026-10-06

The product owner's
[#605](https://github.com/unwired-dev/product/issues/605) review-round-3 decision
supersedes only the inline-image portion of the image viewport rule below.
Explicit opens resolve every visible, sanitized CID reference within existing
per-message and shared presentation bounds, without viewport admission, under the
[ADR 0029 amendment](0029-sanitize-html-before-webkit-rendering.md#amendment--2026-10-06).
Remote Message Content retains viewport-plus-one-viewport-margin loading and its
authorization rules under [#763](https://github.com/unwired-dev/product/issues/763).
Body prioritization, scroll anchoring, interactivity and performance budgets are
unchanged. The following text preserves the prior decision.

### Prior decision

At the 95th percentile on the nominated reference device running a release build with a warm encrypted cache, the sidebar and initial thread list must appear within one second from app-launch entry to first rendered content; cached mailbox switching, cached Mail View switching, cached body opening, and opening a warm Draft composer must complete within 200 milliseconds from user selection to rendered interactive content, while opening an empty Draft composer must complete within 300 milliseconds. Direct input and formatting actions must produce visible feedback in the next rendered frame. The fixture contains at least two populated mailbox connections, each with 50 initially available messages and a completed historical metadata backfill; each body-opening measurement uses a cached body. Synchronization, Category filtering, unread counting, formatting, and Draft autosave must not cause any main-thread stall of 100 milliseconds or longer, measured by main-thread responsiveness instrumentation as an absolute cap rather than a percentile. Message-body loading, HTML preparation, inline- and remote-image loading, prefetch, and historical metadata backfill must not disable navigation, Settings, composing, or actions on already available mail. Provider and network latency will be measured and reported separately rather than counted against local rendering. These budgets make the local store the presentation source of truth and require synchronization, decryption, parsing, persistence, and other potentially expensive work to stay off the main thread.

Refreshes never replace cached content with a loading state. A cold thread list uses localized row-shaped skeletons, and a cold message body uses a stable message-shaped placeholder without replacing or blocking the surrounding reader. Synchronization appears only as passive per-connection Mailbox Sync Status, while failures appear inline beside the affected mailbox or message with a retry action. The client has no global loading spinner or blocking loading overlay; progress indicators remain local to the explicit operation they describe.

Read-only mail work is coordinated per Product Account instead of through a global busy state. At most four message-body pipelines run for one Product Account and two for one Mailbox Connection; a provider may reduce only its own connection limit. Each connection has one speculative prefetch or historical lane, and queued interactive body work starts before queued speculation. Authorized remote images use at most six requests for one open message and twelve for the Product Account. Loads with the same Stable Provider Message Identity or remote resource share their provider or network task so consumers do not duplicate cache writes.

Every message in the newest-first Thread reader remains expanded. Bodies intersecting the visible viewport receive load priority over every off-screen body, and scrolling reprioritizes work immediately. After visible work finishes, bodies load automatically in distance-from-viewport order until the Thread is ready; images begin only within the viewport or its one-viewport prefetch margin. Placeholders retain each unloaded message's stable position without blocking already rendered content.

As bodies and images resolve, the reader preserves the topmost visible message and its text offset. Content resolving above the viewport cannot move the content being read. A visible body reveals once beneath its anchored header without a cross-fade, while remote images reserve their sanitized dimensions when available and update the existing document without resetting typography or scroll position.

A message body does not visibly switch from plain text to styled HTML. Cold loading reveals one prepared presentation after its styling is ready, and a warm cache hit restores that same presentation directly. Loading authorized remote images must not recreate the document or reset its typography and scroll state.

The retired Release fixture also budgeted under 200 ms at p95 for 250 local
Threads (five provider families, 50 messages each) and under one second at p95
per connection for System Categorization startup (two Gmail connections,
50 messages each, ten independent disk-backed samples each). Neither path may
stall the main thread for 100 ms. Hosted simulator scaling was a regression
guard, not a change to device budgets. Keep metadata body-free; read the local
encrypted body cache only when Minimized Classification Input is insufficient.

## ADR 0005: App-level encryption for sensitive local cache

**Superseded by [ADR 0012](#adr-0012-use-local-first-metadata-and-a-bounded-encrypted-body-cache).** The prototype's open-only Gmail cache is
not the current fetch policy. Keep body data encrypted and separate from metadata.
