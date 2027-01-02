# Attachments, contacts and invitations

- [ADR 0030: Gate incoming attachment downloads in message presentation](#adr-0030-gate-incoming-attachment-downloads-in-message-presentation)
- [ADR 0045: Keep contact and event content out of Product Sync](#adr-0045-keep-contact-and-event-content-out-of-product-sync)

## ADR 0030: Gate incoming attachment downloads in message presentation

### Download limit amendment, 2026-11-11

[ADR 0077](0077-remove-friction-that-privacy-does-not-require.md) supersedes the 25 MB limit on one attachment download below with the
provider's own message-size limit for streamed transfers, and keeps downloaded
attachments until the store evicts them
([#2001](https://github.com/unwired-dev/product/issues/2001)). Explicit download,
integrity checks, file protection, device-local storage and the 40 MB bounds on
reads that are buffered whole remain in force.

### Invitation attachment downloads, 2026-10-24

The [ADR 0045 amendment](#adr-0045-invitation-launch-amendment-2026-10-24)
supersedes the Add-to-Calendar-only part read rule below for explicit invitation
responses and automatic valid organizer updates and cancellations to events the
person opted to add. Authenticated bounded reads and other attachment and
remote-content safety remain required. This accepted launch target remains
unimplemented.

### Replacement IMAP reader amendment — 2026-10-22

The maintained replacement reader's [#1020](https://github.com/unwired-dev/product/issues/1020)
slice uses the existing #629 bounded message-source read for both body-derived
descriptors and explicit attachment downloads. A download rereads the source at
the message's folder, UIDVALIDITY and UID and revalidates the descriptor before
saving bytes. This replaces the BODYSTRUCTURE and exact-section mechanism below
for this replacement slice.

The existing native read refuses source literals over 40 MiB before buffering;
decoded attachments retain Gmail's 25 MiB limit and protected connection-owned
storage. Reading a body can therefore receive attachment bytes in its bounded
source, while its encrypted body cache retains descriptors only. Downloaded bytes
remain device-local, outside the body cache and Private Sync. Credential custody,
explicit download, descriptor validation and cleanup boundaries remain unchanged.
Provider and native-host qualification remain separate release requirements.

Cancellation in this replacement slice drops the attachment attempt immediately,
but the existing native source read has no cancellation handle and finishes in the
background. Keep that native call uninterruptible so the connection and device
load permits remain held until it settles; late cancelled results cannot retain
a saved attachment or restore its row. This applies to Cancel and last-reader
cleanup, and prevents cancel/retry from exceeding the shared load limits. Native transfer
cancellation remains [#1172](https://github.com/unwired-dev/product/issues/1172).
This interim limitation does not change the credential, size, storage, consent
or cleanup boundaries above.
See the [replacement IMAP companion](../architecture/imap-mailboxes.md#cache-identity-and-presentation)
and [operational contract](../imap-mailboxes.md#reading).

### Launch scope amendment — 2026-10-11

The power-user Apple launch permits explicit device-local Keep Offline requests
to include attachments. Selected completed retention survives ordinary attachment
eviction until released, subject to existing deletion and authorization
boundaries. The remaining admission, size, privacy and cleanup protections below
still apply; ordinary reader download behavior is unchanged. See
[ADR 0069](0069-expand-the-apple-launch-to-power-user-mail.md).

Incoming attachments use a provider-neutral descriptor and download operation. A message presentation may start that operation only through the device-local attachment policy: On Demand requires an explicit user action, Wi-Fi starts automatically on Wi-Fi or wired networking, and Always starts automatically on any available network. Policy or network changes and presentation dismissal cancel the presentation-scoped task. Failures keep the message readable and offer a retry.

Gmail is the first provider implementation because its explicit body read already returns the full MIME tree and its authenticated attachment endpoint is independently callable. Ordinary attachment-disposition parts and filename-bearing non-inline parts are exposed; inline Content-ID images remain part of the isolated message presentation instead. Gmail may include small attachment bytes in that required MIME response before a per-attachment decision is possible; the full response is capped at 40 MB, those bytes stay presentation-scoped, and the encrypted body cache stores only their descriptors. Legacy cache entries that lack attachment metadata are refreshed. Other providers expose no descriptors until their adapters implement the same boundary, so they have no attachment request path that can bypass the gate.

Calendar invitations use a narrower provider-part boundary. Metadata synchronization may retain only the calendar MIME type, provider part and attachment identifiers, transfer encoding, declared size, and an opaque dismissal identifier. It never selects part body data. An explicit Add to Calendar action may download that part through the authenticated provider operation; automatic body prefetch and ordinary attachment policy do not initiate the invitation read. Gmail caps its attachment endpoint or bounded inline-part response at 1 MB while receiving and decoding it. Standards-Based Mail uses SwiftMail BODYSTRUCTURE metadata to reject parts declared above 1 MB, selects exactly one supported calendar part, fetches only that IMAP section after the action, and rejects a decoded result above the same limit.

Microsoft Graph reads attachment metadata separately without requesting `contentBytes`, classifies inline file attachments and unsupported item or reference attachments inside the provider adapter, and exposes only ordinary file attachments through the provider-neutral descriptor. Descriptor failures do not hide otherwise readable message text and remain retryable. Resolved descriptors are stored with the text in the encrypted body cache, while downloaded `$value` bytes remain outside that cache and are read through the same authenticated size boundary. Immutable Graph message IDs and provider attachment IDs form the stable download identity across folder moves and refreshes.

Exchange Web Services reads `item:Attachments` metadata separately from attachment content, keeps item attachments and inline or Content-ID file resources provider-local, and exposes only ordinary file attachments. The encrypted EWS body cache stores the resolved descriptors with readable text and refreshes legacy text-only entries when metadata reports attachments. Each public descriptor combines the owning immutable EWS message identity with the provider attachment ID so a descriptor cannot be replayed against another message. `GetAttachment` remains device-authenticated and bounds the base64 SOAP response while receiving it, then validates the decoded bytes against both the provider-declared size and the shared 25 MB limit. The downloaded bytes enter only the existing protected attachment store.

Standards-Based Mail derives ordinary attachment descriptors from SwiftMail BODYSTRUCTURE metadata without selecting part bytes. Readable body parts and inline Content-ID resources stay out of that list, while the locally persisted descriptor retains only the filename, MIME type, transfer encoding, declared size, and part selector. The reader revalidates all descriptor fields against the current owning message before fetching exactly that decoded IMAP section. Both the declared size and the streamed and decoded response remain bounded by the shared 25 MB limit before bytes can enter the protected attachment store.

Downloads are limited to 25 MB, validated against provider-declared size when present, and bounded while reading the authenticated endpoint response rather than after an unbounded buffer. Successful downloads are saved under opaque connection, message, and part digests in Application Support with complete file protection. The store is capped at 250 MB with oldest-file eviction and is cleared with the owning Mailbox Connection or Product Account. The original filename is reduced to its final path component. Downloaded bytes remain device-local and never enter the encrypted message-body cache or Product Sync.

The reader derives preview availability only for passive image, PDF, plain-text, audio, and video types. Image and PDF thumbnails are generated in memory from the protected local file, and tapping either a thumbnail or the Quick Look action presents that same file through the system preview. Preview access refreshes the stored file's modification date so the existing 250 MB eviction policy treats recently previewed content as recently used. The app creates no separate plaintext or synchronized preview cache; unsupported types retain the explicit Share / Open path.

## ADR 0045: Keep contact and event content out of Product Sync

### ADR 0045 invitation launch amendment, 2026-10-24

The owner explicitly confirmed the [launch invitation contract](../product/power-user-launch.md#confirmed-scope-additions-from-2026-10-24).
Accept, Tentatively Accept and Decline send a response to the organizer without
requiring optional calendar addition. Calendar addition requires calendar
permission. For events the person opted to add, valid organizer updates and
cancellations apply automatically without repeated review. This supersedes
review before every change for those opted-in structured events, and permits
structured invitation reads for explicit responses and automatic opted-in event
updates instead of requiring Add to Calendar for every read.

Match the original invitation and organizer and avoid duplicates; ordinary prose
does not authorize automatic event mutation. Contact review, ambiguous event
review, device-local Calendar content and mappings, authenticated bounded reads,
and the prohibition on backend-readable event content remain. Unwired's optional
Add action does not override provider invitation-processing policy. This records
the accepted target; the historical workflows below do not implement or qualify it.
The Swift client implements it ([#1281](https://github.com/unwired-dev/product/issues/1281)) as
[Organizer updates](../invitation-responses.md#organizer-updates) describes.

The Apple client owns Add to Contacts and Add to Calendar extraction, permission requests, review, Contacts and Calendar reads, and operating-system writes. It detects a Contact Candidate only from the name and email address in message headers for People-classified direct correspondence with same-connection reply or repeated-correspondence evidence; a body already available locally may add fields but cannot establish candidacy, and detection never fetches a missing body. Independently, it detects a Calendar Event Candidate from a structured calendar invitation or, in the later prose-detection increment, from an unambiguous date and time in a body already available locally. Detected fields, Apple Contacts contents, Calendar contents, and calendar-event mappings remain device-local and do not enter Product Sync. For Contact Candidate and Calendar Event Candidate workflows, the TypeScript backend may transport only opaque encrypted **Feature Suggestion Preference** data, with one separate synchronized preference for each proactive feature, plus type-level suppressions and opaque feature-level dismissal identifiers through End-to-End Encrypted Product Sync. Those identifiers cannot identify messages, senders, contacts, calendar events, operating-system records, extracted fields, or candidates; the backend never stores extracted fields or operating-system records.

Contacts and Calendar remain authoritative for committed records. The client requests each operating-system permission only when the user acts, requires review before creating, merging, updating, or removing data, never overwrites a non-empty Contact field automatically, and checks iCalendar identity before adding or updating a structured event.

The Gmail Contact Candidate increment accepts exactly one normalized sender identity whose Reply-To, when present, resolves to the same address; aliases, mailing lists, automated mailboxes, and multi-recipient messages do not qualify. Microsoft Graph additionally retains its distinct Sender, From, and complete Reply-To identity roles in local metadata. Graph From supplies the candidate identity, while Sender must resolve to that same address and Reply-To must be empty or contain exactly one identity at that address; delegated, alias, and multiple-reply ambiguity therefore fails closed. A sent message in the same Mailbox Connection and Thread provides reply evidence, while two messages from the same correspondent provide repeated-correspondence evidence. Only a bounded signature marker in a body already held by the reader may add explicitly labeled organization or address fields, a phone number, or an HTTPS URL. The explicit Add action requests Contacts access, checks email and phone duplicates, and passes the candidate to the native Contacts create-or-merge review. A 30-day dismissal is keyed by an opaque digest of meaningful fields and evidence, so newly available contact fields or stronger correspondence evidence can present a refreshed candidate without synchronizing those values.

The On-Premises Exchange Connection increment requests EWS From, Sender, Organizer, and the complete Reply-To collection as message metadata without requesting body content or querying the provider directory. Those roles remain distinct in local metadata. A candidate requires Sender to resolve to the same single address as From; an Organizer or Reply-To identity, when present, must resolve to that address as well, and multiple reply destinations fail closed. Delegated, aliased, missing, or malformed identity metadata therefore cannot become a candidate. The shared same-connection evidence, cached-signature enrichment, permission, duplicate-check, review, dismissal, and presentation rules remain unchanged.

The Standards-Based Mail increment applies the same evidence, body, permission, duplicate, review, and dismissal boundaries to an IMAP/SMTP Mailbox Connection. Its bounded RFC mailbox parser decodes supported encoded sender names, requires exactly one safe sender and direct recipient, rejects address groups, mismatched Reply-To aliases, and malformed headers, and keeps reply and repeated-correspondence evidence scoped to the owning connection and Thread. It uses only synchronized metadata and a body already loaded through the existing encrypted-cache boundary; detection never performs an IMAP body or provider-directory request.

The Gmail and Standards-Based Mail structured-event increments detect supported calendar MIME parts from metadata alone. Their explicit action downloads at most 1 MB, accepts one bounded `VEVENT`, rejects recurrence and ambiguous floating times, and recognizes request and cancellation changes through iCalendar UID, sequence, and a content fingerprint. Standards-Based Mail obtains the part selector, transfer encoding, MIME type, and declared size from IMAP BODYSTRUCTURE without fetching body bytes. EventKit access is requested only after the explicit action. A device-local opaque-UID mapping selects Already Added, reviewed Update, reviewed Removal, or Already Removed; no silent Calendar mutation occurs. Calendar Event has presentation priority over Unsubscribe and Contact so an expanded message shows at most one proactive card.

The provider-neutral prose-event increment runs off the main actor only after the owning message body has already loaded. It rejects bodies above its scan limit rather than truncating them and offers a candidate only when the body contains exactly one unambiguous explicit calendar date—using a month name or ISO `yyyy-mm-dd`—with an explicit time. It keeps the event fields and stable fingerprint in memory or device-local storage and derives only an opaque dismissal identifier for Product Sync. Every prose candidate opens the native Calendar editor without requiring full Calendar access because time zone, duration, and location may need correction. A product-account-wide local fingerprint match produces a duplicate warning and a fresh editor; it never selects, updates, or removes an event identified by an iCalendar UID. Structured invitation reads and updates retain their full Calendar access requirement.

The Microsoft Graph structured-event increment keeps the same boundary. Message delta responses expand attachment metadata without `contentBytes` and recognize structured request and cancellation event-message types. An explicit action either retrieves one matching calendar attachment through the existing 1 MB authenticated attachment boundary or expands the event message's minimal associated-event fields in UTC. The client rejects recurrence and ambiguous time zones, uses Graph's iCalendar UID and last-modified ordering for reviewed updates and cancellations, and keeps all resulting event values and mappings device-local.

The On-Premises Exchange Connection structured-event flow also keeps that boundary and produces a Calendar Event Candidate. Metadata pages recognize `MeetingRequest` and `MeetingCancellation` items, plus equivalent `item:ItemClass` values on message items, and batch-load only attachment descriptors for messages whose `item:HasAttachments` metadata is true; these predicates do not request a message body, MIME stream, or attachment content. An explicit action uses Stable Provider Message Identity to locate and revalidate the current owning item, including recovery when item or change-key identities refresh, and either retrieves one matching calendar file through the existing authenticated 1 MB attachment boundary or requests only the structured UID, time, location, cancellation, recurrence, and appointment sequence number fields. EWS UID and appointment sequence ordering preserve reviewed event-revision and cancellation continuity, while all Calendar Event Candidate values and mappings remain device-local.
