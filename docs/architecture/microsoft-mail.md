# Microsoft mail: architecture notes

Architecture notes for [the operational guide](../microsoft-mail.md).
Issue [#634](https://github.com/unwired-dev/product/issues/634) adds a fresh Graph
reader for the replacement hosts, without reusing the prototype mail engine.
[ADR 0069](../adr/0069-expand-the-apple-launch-to-power-user-mail.md) establishes
Microsoft mail at launch; #634 covers own-mailbox authorization and reading,
and [#635](https://github.com/unwired-dev/product/issues/635) adds organizing and
online search. [#636](https://github.com/unwired-dev/product/issues/636) adds
originating-device Outbox sending. Microsoft Product Sign-In remains separate.

The [Swift engine](swift-client-architecture.md#microsoft-mail) uses the same vault
operations and encrypted formats. The TypeScript ownership below describes
the maintained release and rollback clients.

## Adapter evaluation

Microsoft offers a [Graph JavaScript SDK and React Native sample](https://learn.microsoft.com/en-us/graph/tutorials/react-native)
and [MSAL for iOS/macOS](https://learn.microsoft.com/en-us/entra/msal/objc/acquire-tokens).
The existence of a sample does not qualify either maintained renderer or permit
JavaScript token custody. MSAL can own native authorization and refresh, but would
add a second credential cache and native dependency to integrate and qualify.
The Graph SDK could construct requests behind a native token-free transport, but
would still need the product's Schema decoding, durable checkpoints, cancellation,
response bounds and ownership fences. No SDK compatibility experiment is claimed.

For reading and organizing, direct Graph REST requests over the existing bounded
native transport keep those boundaries explicit without a new SDK or native
module. TypeScript owns URLs, response decoding and synchronization; native owns
OAuth presentation, token exchange/renewal, credential custody and authenticated
transport under [ADR 0067](../adr/0067-keep-native-code-to-a-minimal-vault.md).
This is a source-and-contract evaluation; live and physical-host qualification
remains required under #855. SDK/broker integration can be evaluated when a
later slice needs capabilities this public-client flow cannot supply.

## Authorization and transport

`GraphMailProvider` uses the Microsoft identity platform's
[authorization code flow with PKCE](https://learn.microsoft.com/en-us/entra/identity-platform/v2-oauth2-auth-code-flow)
and `ASWebAuthenticationSession`. Random state binds both success and error
callbacks; scheme, host, path and unique state/code are validated before accepting
an answer. The common authority admits personal and work/school accounts. Actual
granted mail access, `/me` identity and own Inbox availability are checked before
connection publication. New consent requests `offline_access User.Read Mail.ReadWrite Mail.Send`;
an existing `Mail.Read` or `Mail.ReadWrite` connection keeps its granted capabilities.
Refresh requests the connection's
granted scopes rather than requiring an unconsented write scope. The only scope added
later is `Mail-Advanced.ReadWrite`, for Graph's beta `importMime` of a moved message: a
work or school connection, whose Graph token names an organization's tenant, asks for it
once per session through a refresh-token exchange without a prompt, and keeps it only
when Microsoft grants it. A refresh refused with it retries without it. A write denied for
missing permission retains its durable action and requests reauthorization, which
must match the saved Graph subject.

Access/refresh tokens and expiry are archived only in the existing device-only
Keychain registration record. Refresh begins within five minutes of expiry;
rotated tokens are persisted with the connection. Token exchange uses the same
redirect-refusing bounded transport with a 1 MiB response limit and no bearer
header. Credential-bearing forms cannot follow a redirect to another endpoint. Microsoft authorization never
reuses Product Sign-In's Google credential or introduces Microsoft Product Sign-In.
Native Graph requests validate the connection, generation and process verification
before renewal and after suspension. Gmail refuses Microsoft grants and vice versa.

The Graph URL allowlist admits only HTTPS `graph.microsoft.com/v1.0/me` message,
attachment, own-folder and mailbox search paths, the one setting
`mailboxSettings/automaticRepliesSetting` and the category list
`outlook/masterCategories`; no shared/delegated `/users` path is
accepted. The settings writes are two. `graphSaveAutomaticReplies` (#3124) sends a
`PATCH me/mailboxSettings` whose body native code builds as
`{ "automaticRepliesSetting": … }` from a JSON object of at most 1 MiB holding only the
automatic-reply fields the read decodes. `graphChangeCategory` (#3292) sends one
change to the category list, in a request native code builds: a `POST
outlook/masterCategories` with a new category's one-line name of at most 255
characters and colour preset, a `PATCH` of only the colour preset, or a `DELETE`,
of `outlook/masterCategories/{id}` for a Graph ID. A refresh also asks for a granted `MailboxSettings.Read` or
`MailboxSettings.ReadWrite`, so the settings reads keep their grant. Continuations support documented `mailFolders`/`mailfolders`, slash and
quoted folder IDs. Responses use the existing ephemeral, redirect-refusing,
bounded `GmailTransport`, and carry `Prefer: IdType="ImmutableId"` and page size 50.
Credentials never cross the bridge; only status/body do.

## Synchronization and identity

`graph-reader.ts` is the Microsoft [Provider reader](../domain/privacy-and-sync.md#language):
it owns Graph synchronization, attachment metadata, body reads, folder discovery,
organizing response interpretation, online search and sending. The host-facing
[Inbox store](../domain/privacy-and-sync.md#language) (`inbox-store.ts`) delegates
those operations to the reader it was created with, typed by `provider-reader.ts`,
while retaining cache publication, reader lifetime, prefetch and presentation
admission. Both providers use the same `mailbox-document.ts` cache
schemas/reconciliation and `mailbox-read.ts` request decoding/failures; the
exported store interface and persisted version remains 1 with optional
folder-limit metadata. Hosts consume a nonpersisted unavailable-action list
derived from discovered folder roles.

Initial lists follow [`@odata.nextLink`](https://learn.microsoft.com/en-us/graph/api/user-list-messages?view=graph-rest-1.0)
until the newest 200 messages or all available messages are retained, with a
200-page bound. A delta round then durably commits each continuation in the
connection's encrypted document. Its final delta link is retained after relisting
to cover changes during initialization. Later rounds preserve that checkpoint
and restart boundedly on expired delta state. This is the bounded whole-document
cache already used by Gmail; the separate backfill below retains older metadata.
Each foreground synchronization admits at most 200 Graph advancement steps, including empty
or repeated delta continuations. The last admitted checkpoint remains durable for
retry; a quiet round's final-link commit ends the pass without another request.

[Graph delta](https://learn.microsoft.com/en-us/graph/delta-query-overview)
can repeat identities, omit unchanged properties and supply removals in no
reliable order. Each page therefore deduplicates identities and reads their
current own-Inbox metadata (four queued reads); a 404 removes the identity.
A full cache losing an entry relists to refill it. Schema validates list metadata,
delta identities and continuation destinations before use. This avoids deriving
current state from partial or stale change objects.

Microsoft connection/cache IDs and Private Sync descriptor IDs include the
provider with the verified Graph subject. Existing Gmail IDs and encrypted
records stay unchanged. Descriptors carry the encrypted provider/address/epoch,
not tokens or the subject. Body storage and generation, removal, revocation and
compare-and-swap fences remain shared with
[the native cache](private-inbox-storage.md#gmail-mailbox-cache).

## Historical Metadata Backfill

The operational [backfill contract](../microsoft-mail.md#historical-metadata-backfill)
owns folder scope, progress, recovery and remaining qualification. `graphHistory`
is separate from Gmail's All Mail history and holds one folder history per entry.
The shared store commits each listed page as an immutable encrypted segment with
its folder checkpoint, through the existing native history-write boundary.

Each folder starts a full delta round before listing. Its resulting link covers
changes the listing can miss. The listing is newest first and uses the oldest
saved receipt as a keyset boundary, with saved edge identities to deduplicate mail
sharing that receipt. For large groups with one receipt, a saved Graph continuation
avoids rereading an expanding prefix. After a continued page, a durable check
tracks its starting receipt and listed identities. A delta change to one of those
identities can indicate a shifted continuation, so reconciliation rewinds to that
receipt while excluding the identities already stored. Completion waits for the
check to clear. Folds add their stored identities to the edge and pending check so
replay does not duplicate folded arrivals.

When the bounded Move to inventory is incomplete, a separate breadth-first walk
saves folder-list continuations and child-list URLs. Its previous complete
inventory stays retained during a new walk, but cannot establish current
completion or a total. Discovered folders are persisted as incomplete entries
before requesting their totals; otherwise a failed first count request could
leave progress derived only from already-complete folders. Counts are read before
folder listing begins, and a 404 removes the absent folder for that run.

Later runs reconcile each folder's delta state. An expired link starts a new pass
while the preceding pass stays counted until replacement completes. The existing
Gmail history fold writes recorded changes into segments. Graph history changes
also block stale whole-document CAS rebases, preserving independently committed
checkpoints and referenced segments. These device-local metadata segments do not
change provider-token custody, key custody or Private Sync payloads.

## Bodies, images and attachments

Graph's decoded body and separately paginated attachment metadata map to the
existing MIME presentation boundary. Metadata requests select Content-ID and
file fields without `contentBytes`; unsupported item/reference attachments stay
provider-local. Attachment metadata has a 200-page/500-entry bound before tree
construction. Missing or refused metadata leaves text readable, omits the resolved
attachment list from the cache and retries on a later open. Grant refusal also
publishes the owner-fenced authorization notice.

The synthetic MIME tree passes the shared metadata budgets before shared MIME
parsing, cached-body completion or attachment locating. The 500-entry tree fits
the aggregate budgets; oversized individual fields reject the explicit read.
A recorded attachment grant refusal retains authorization priority on that rejection.

Only sanitized visible CID references read file bytes through shared inline-image
admission, preserving transfer, count, per-image, geometry and account-wide display
bounds. A failed optional image does not replace readable text. Exact decoded
byte sizes are checked against their reserved approximate Graph size. Ordinary
attachments revalidate the current descriptor before explicit download; decoded
sizes enter the existing protected attachment store. Encryption, remote-content
consent, isolated WebKit rendering and cleanup follow
[the shared reader](gmail-inbox.md#message-reading),
[ADR 0029](../adr/0029-sanitize-html-before-webkit-rendering.md) and
[ADR 0030](../adr/attachments.md#adr-0030-gate-incoming-attachment-downloads-in-message-presentation).

## Organization and search

Well-known folder lookups bind provider IDs to Inbox, Archive, Deleted Items,
Junk Email, Drafts, Sent Items and Outbox without guessing localized names.
Other folders are breadth-first traversal targets with path names. Discovery
stops at 250 offered folders or each folder's first page; the encrypted document
retains the resulting list and a visible truncation flag. Role actions remain
unavailable until their required folder is known and present. Microsoft offers
read state, moves and Outlook categories, with no star.

The shared durable action queue retains ordered intent, immutable attempts,
ownership fences, refusal markers and removal-only Undo. Graph placement maps to
internal role labels plus UNREAD, with ARCHIVE distinct from every other folder.
Each Outlook category in a message's `categories` maps to a label of its own:
`CATEGORY_` and the name in base64url, a prefix no role label or Graph folder ID
has. So a category never names a folder, and Move to never offers one or moves
to one. Actions admit category labels up to the length of Outlook's 255-character
name limit; a longer name stays on the message in Graph without a label. The
`label` and `unlabel` actions with category labels are Graph changes. The reader
reads the message's current categories, adds or removes only the requested names
and writes the resulting list, so a category changed elsewhere before that read
is kept. A read that omits the categories or describes another message writes
nothing and the action waits for the next attempt. An action naming a category
Outlook could not store is not queued, and a resulting list native code would
refuse settles as a refusal instead of blocking the queue. A change made in Outlook between that read and the write can still be
overwritten, because Graph's message PATCH replaces the whole list.
Archive reconciliation requires that role rather than merely absence from Inbox.
Authoritative placement replies require both parentFolderId and isRead; incomplete
replies keep the action pending for read-back and retry. Permanent refusal restores
provider-derived state, and interrupted writes reconcile before another dispatch.

Native `graphModify` admits only one read-state change, category list or destination
folder. It validates identifiers and category names (one line of at most 255
characters each) and constructs PATCH message or POST move requests behind
the existing `graphCall` authorization and generation fences. Each write requires
a current credential-only Trusted Device check before provider renewal; an
unavailable check prevents dispatch, and a revoked device is purged first.
Tokens stay native;
`Prefer: IdType="ImmutableId"` preserves message identity across moves.

Online search uses Graph's own-mailbox `/me/messages?$search`, quoted and escaped,
with Schema-validated results and same-host own-message continuation URLs.
Graph orders these matches by sent time and caps them at 1,000; the unified view
orders returned messages by received time. Search results remain in memory and
offer the organizing actions of their folder, settling as Gmail results do (see
[Gmail Inbox](gmail-inbox.md)). No backend-readable index is added.

A Thread's messages are read on demand with `/me/messages?$filter=conversationId eq '…'`
(quotes doubled) and the search's fields, at most 100 at once. Graph orders no such
filtered read, so a longer Thread is reported incomplete; see [Thread view](../catch-up.md#thread-view).

## Sending and uncertain outcomes

The shared Outbox freezes the MIME segments and a client Message-ID at admission,
retaining the selected own-mailbox address, reply headers and verified assets.
The default ten-second Undo Send window and content-free Convex claim precede
durable handoff, as [the Outbox companion](outbox.md) describes.

Native `graphSend` reuses the asset assembly boundary and POSTs base64 MIME with
`Content-Type: text/plain` to `/me/sendMail`. This purpose-specific write is not
admitted by the read URL allowlist. The existing `graphCall` checks the current
Trusted Device proof, connection, address and generation before dispatch; tokens
and asset bytes remain native. A failure proving the request never left the device
is retryable. Other transport failures after dispatch are `deliveryUnknown`, and
a received provider answer survives a concurrent generation change.

Graph's empty 202 answer records acceptance immediately, independently of later
Sent Items visibility. Definite refusals retain the existing queued or failed
outcome rules; 401/403 also publish the owner-fenced reauthorization notice without
changing the connection or Delivery Owner. Server errors and unreadable replies
remain unknown and never authorize another submission.

Unknown recovery filters own Sent Items by the frozen Message-ID. Only a unique,
complete result confirms acceptance; missing, ambiguous or unavailable evidence
retains unknown. Live preservation of the Message-ID remains unqualified.

The #636 decision panel chose one MIME request with a 3,000,000-byte message cap
to fit the 4 MB request after base64 encoding, 3–0. Larger-message draft/upload
sessions are [#917](https://github.com/unwired-dev/product/issues/917), blocked by
#636. The panel also chose stacking this slice on SMTP #915, 3–0. #917 now extends
the runtime with draft creation and native asset attachment for larger messages;
it retains the single-request limit for file-free MIME. This does not qualify
arbitrarily large bodies up to the mailbox's own message limit.

`graphPrepare` keeps MIME creation, asset reads and attachment/session requests in
one purpose-specific native operation. Each upload range requires a fresh
credential-only device proof and generation/ownership checks; pre-authorized
upload URLs and asset bytes remain native, and Graph bearer tokens never reach
upload endpoints. Intermediate upload replies must be 200 and the final reply
201 before the shared Outbox can hand off the draft. The native registration
operation gate orders `graphDiscard` after an in-flight preparation. Its durable
cleanup intent and local-store serialization are described in
[the Outbox companion](outbox.md#microsoft-acceptance-and-sent-items-636).

## Evidence

Shared store journeys cover realistic continuation pages, partial/repeated delta
identities, relaunch, expired state, image admission/failure, metadata failure and
retry, attachment reads, and Gmail/Microsoft isolation. Organizing tests also cover
read and move requests, Undo, interrupted/throttled writes, concurrent placement
changes, incomplete replies, refused grants and missing folder roles. Native hosted tests use
real local storage and a controlled HTTP boundary through `GraphMailProvider`;
packaged Microsoft-first registration uses synthetic providers. Neither proves
live OAuth, real Graph shapes, physical lock enforcement or Mac
native compatibility. The [certification status](../microsoft-mail.md#certification-status)
records the live personal-account evidence and the checks the owner waived on
8 December 2026; work/school tenants are not qualified live.

Sending journeys parse the frozen reply, inline image, attachment and Bcc with an
independent MIME parser, exercise safe refusals and retain unknown across relaunch
until Sent Items supplies evidence. Hosted native tests cover device-proof gating,
MIME size/segment rejection, text/plain transport and interrupted handoff. These
controlled boundaries do not establish real Graph delivery, Outlook threading or
Bcc handling, Message-ID preservation, or packaged iPhone/iPad/Mac send journeys.
The [certification status](../microsoft-mail.md#certification-status) records the
protected iPhone and iPad evidence accepted for #637 and the live checks waived under #855.
