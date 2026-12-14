# Private Sync: architecture notes

Architecture notes for [docs/private-product-sync.md](../private-product-sync.md).
Extracted passages retain their source scope; prototype details do not establish
replacement requirements or release qualification.

[ADR 0070](../adr/revocation.md#adr-0070-seal-key-rotations-to-each-remaining-trusted-device)
owns the accepted #753 protocol below, recorded before runtime implementation.
It supersedes #602's shared-key pending transitions, acknowledgement-gated
commitment, post-removal Recovery Key confirmation and #750's temporary
previous-Recovery-Key allowance. Existing #602/#750 evidence establishes their
foundation, not implementation or qualification of #753.

## Keys and envelopes

Each Product Account has a
device-only Keychain item (`WhenUnlockedThisDeviceOnly`, not synchronizable, Data
Protection Keychain on Mac). It holds the account key ring and publication state. The initializing device
also holds the Recovery Key, recovery envelope and confirmation state; an enrolled
or recovering device receives only the key ring.

- **Key ring.** A random 256-bit AES key per epoch, starting at epoch 1. Earlier
  epochs stay in the ring for older records, matching
  [ADR 0070](../adr/revocation.md#adr-0070-seal-key-rotations-to-each-remaining-trusted-device) rotation.
- **Device encryption key.** An account-scoped, long-lived X25519 key pair per
  installation, separate from the one-time enrollment key. Its device-only
  private key remains native. Setup or authorized admission binds the public key
  immutably; losing the private key requires fresh authorized enrollment and
  does not replace or remove the abandoned registration through sign-in.
- **Rotation envelope.** A complete ring sealed independently to each remaining
  Trusted Device with HPKE base mode, X25519/HKDF-SHA-256/ChaCha20-Poly1305.
  Length-prefixed info and authenticated data bind purpose, protocol version,
  account, recipient device, exact public key and epoch. No earlier shared key
  protects the new ring. Convex retains each remaining Trusted Device's latest
  complete ring envelope in `productSyncKeyEnvelopes` for direct catch-up until
  a newer activation replaces it or that device is removed, irrespective of
  acknowledgements.
- **Records.** AES-GCM-256 with a fresh random 96-bit nonce for every seal.
  The authenticated data binds the Product Account ID, the opaque record
  identifier, the algorithm, the key epoch and the record schema. Convex stores
  only the algorithm, nonce, ciphertext, tag, key epoch and schema, plus its own row metadata
  such as `updatedAt` for compare-and-set. Changing any sealed field, moving a record
  to another identifier or account, or relabelling its epoch fails authentication;
  row metadata is not authenticated. Records with an unexpected schema are rejected.
- **Record identifiers.** `mailbox.` followed by a truncated HMAC-SHA-256 of the
  provider-scoped subject (`microsoft-graph:<Graph subject>` for Microsoft,
  `gmail:<Google subject>` for Gmail, unchanged from existing records). The HMAC key is derived from the first epoch key. Identifiers
  are stable across devices and epochs. They reveal no address or subject, and
  they differ between Product Accounts.
- **Recovery envelope.** The key ring encrypted with a key derived by HKDF from the
  Recovery Key and the Product Account ID. Its authenticated data also binds the
  account, epoch and schema. Schema 3 marks this format; the prototype's unbound
  schema 1 and 2 wrappers are never opened. It is stored under the reserved
  `product-account-recovery-v1` identifier.
- **Enrollment envelope.** HPKE (X25519, HKDF-SHA-256, ChaCha20-Poly1305) seals
  the key ring to one enrolling device's public key. PSK-mode HPKE info and authenticated data bind the Product Account, target
  Pending Device and key epoch. Its current one-time public key identifies the request; renewing it invalidates earlier approvals. The Enrollment Code supplies the PSK.
  [Trusted-device enrollment](#trusted-device-enrollment) defines transport and storage.

Mailbox descriptor reconciliation treats every record it cannot open or decode
as read-only, including authentication failures at the current schema and a
known epoch. A newer client may use bindings an older client cannot authenticate
even at the same schema and epoch; replacing that record could discard a removal
fence. Preserving it follows the tombstone and downgrade protections in
[ADR 0001](../adr/product-sync.md#adr-0001-end-to-end-encrypted-product-sync) and
[ADR 0010](../adr/accounts.md#adr-0010-keep-mailbox-authorization-device-local). The backend can
already remove ciphertext, so overwriting an authentication failure adds no
recovery guarantee against backend tampering. The observable write policy remains
in [the operational guide](../private-product-sync.md#keys-and-envelopes).

## Initialization and relaunch

`productAccount:connect` reports whether the Product Account already has Product
Sync material.

`packages/mail-core/src/product-sync.ts` owns initialization, synchronization,
mailbox descriptor reconciliation and status derivation as Effect programs. Both
hosts supply the same purpose-named native vault operations. Native creates and
stores the key ring, Recovery Key and device key before returning the recovery
envelope, verifier and public device key for TypeScript to publish. An interrupted
attempt reuses that stored material; TypeScript records the initialization answer
before any descriptor write.

TypeScript names initialization, descriptor listing and conditional writes through
`RegistrationStore.call`, requesting the process's verified Product Sign-In session
and device proof. It follows every 100-record page until `isDone`, passing each
`continueCursor`, and Schema-decodes every reply. A reply that repeats a cursor, or
a listing past 1,000 pages, fails as `unavailable` instead of reading on. Native opens and seals descriptors
under their account and record bindings, returning null for unopenable records.
A key item that cannot be read becomes the `productSync: unreadable` projection;
registration and Gmail remain usable.

`packages/mail-core/src/product-sync-devices.ts` owns enrollment, recovery,
rotation adoption, revocation and device-list refresh as Effect programs. The
process-held request and Trusted Device lists live in TypeScript. Native creates
and stores enrollment keys before returning the public request fields, opens and
stores authorized rings before admission, and prepares and preserves removal
material before submission. Native makes recovery-proof and admission calls,
keeping proofs and credentials on device and saving the admitted receipt before
returning. TypeScript selects and decodes the other credentialed backend calls,
including removal activation, and acknowledges rotations after durable adoption.
Native Draft synchronization retains its own list/put/get transport; a refused
old-epoch write asks the TypeScript registration flow to adopt before the next
pass retries. Mailbox descriptor coordination uses only the TypeScript
credentialed-call path. Every backend request the native registration vault
makes goes through one ephemeral URL session without a response cache or cookie storage; it
refuses redirects and fails a reply larger than 40 MiB.

`productSync:initialize` stores the first recovery envelope and its purpose-specific Recovery Key verifier and marks the account
initialized in one mutation. It requires the authenticated Trusted Device proof
and the current key epoch. It returns `initialized: false` when the account
already has other material or any encrypted record, so exactly one device wins. Repeating the winning
envelope after a lost response succeeds without another write. A device that
loses discards its unpublished keys, which have protected nothing, and needs
enrollment. No record is written before publication succeeds. The legacy
recovery-material replacement route still requires recent authentication.

Convex checks for the account's recovery envelope before single-record inserts
or updates and before atomic record checks, deletes or writes.
Both `productSync:initialize` and first publication through the legacy
recovery-material route use the same helper to insert the envelope and set
`productSyncMaterialInitializedAt` in one mutation. An existing marker or record
without an envelope prevents both paths from creating new key material; the
legacy route returns HTTP `409`. This preserves earlier encrypted data instead
of silently resetting its keys. An envelope left without a marker by the earlier
legacy route can still acquire the marker through an exact-envelope retry of
`initialize`, without replacing that envelope.

The vault
keeps the mailbox list it last decrypted, so the list stays visible, and records
which descriptors this device read back.

## Trusted-device enrollment

[#750](https://github.com/unwired-dev/product/issues/750) implements
[ADR 0066](../adr/devices.md#adr-0066-admit-devices-only-through-authorized-enrollment).
Product Sign-In admits only the first key-creating device. Every later installation
starts in `pendingDevices`, separate from the Trusted Device table and invisible
to ordinary account operations, encrypted-data reads, push routing and rotation counts.
An account with no initialized keys and no Trusted Device may assign its next
installation to create the first keys; it cannot replace existing material.

The Pending Device authenticates its own request with Product Sign-In and a
device-only credential whose digest Convex stores. It may request or renew
approval, read its status, receive a sealed ring, submit Recovery Key proof,
confirm durable key adoption, sign out, or delete the account after recent
interactive sign-in. All other entry points require Trusted Device proof.
Product-Sign-In-only legacy Private Sync reads are removed. There are no existing
users to migrate, and the legacy Swift host is not adapted.

The requesting device creates a one-time X25519 key and an Enrollment Code with
55 uniformly random Crockford digits, providing 275 bits of entropy, plus one
SHA-256-derived check digit. HKDF-SHA-256 derives a 32-byte PSK from the normalized
code. [RFC 9180 section 9.5](https://www.rfc-editor.org/rfc/rfc9180.html#section-9.5)
requires at least 256 bits of PSK entropy; expanding a shorter code with HKDF
would not satisfy that requirement. The check digit catches most typing mistakes
and adds no entropy. A shorter human code needs a separately designed and
qualified protocol, rather than weakening this PSK.

The trusted person transfers the code directly from the requesting device to
the key-holding device. The backend never receives it. The approver seals its
existing key ring with CryptoKit's Curve25519/SHA-256/ChaChaPoly HPKE PSK mode.
Length-prefixed info and associated data bind account, Pending Device and key
epoch. The current one-time public key and code fence renewal of the request.
The authenticated enrollment context also binds the candidate long-lived encryption
public key; changing it invalidates authorization, and confirmation binds the same
key to the trusted registration. A backend public-key substitution yields ciphertext it cannot open
without the code, and a forged approval without the code cannot be opened by the
requester. Native decoding also validates the envelope's declared key epoch and
key lengths. This flow uses normal authenticated device access and explicit
code entry; it does not replace or disclose the Recovery Key. The accepted ADRs
require recent authentication for recovery-material replacement and other named
sensitive operations, but do not impose a separate authentication-age limit on
this approval path.

The one-time private key and code live in a device-only Keychain item bound to
account and Pending Device. The new device saves the adopted ring before
confirming admission or removing that item. This approval path gives it no Recovery
Key or recovery envelope, and cannot initialize or replace the account's existing
material.

The Pending Device and its code have a 15-minute window; approval grants a fresh
15-minute collection window. Each identifier has one pending record, with at most
three unexpired records per account. Expired records are cleaned up in bounded
batches. Pending Devices do not count toward the Trusted Device limit, which the
admission transaction enforces. `listPending` and `status` are mutations used as
explicit refresh operations, so each evaluates fresh server time.

Approval requires a live Trusted Device of the same account acknowledged at the
newest epoch. The approver adopts the latest committed ring first. Approval also
names the public key it sealed to, so a concurrent request renewal cannot collect
that ring. Status and confirmation revalidate approver membership and the newest
epoch. Confirmation names the epoch actually stored in the vault; an older saved
ring cannot acknowledge a newer approval. Only a valid confirmation creates the
Trusted Device acknowledged at that epoch and deletes the pending record and
envelope. No rotation transition is returned during admission.

Removal through a retained Trusted Device ID also deletes any Pending Device
with that installation's identifier in the same Product Account. An installation
that signed out and returned to wait cannot survive its removal as a pending
record. `productSyncEnrollment.complete` independently rechecks the account-scoped
identifier tombstone before creating a Trusted Device; a pending record that
outlived removal is deleted and receives `admitted: false`, even with a current
approval or Recovery Key authorization.

An unreadable ring, removed approver or superseded epoch leaves the device pending;
the client discards unusable saved keys and asks again with a fresh key and code.
Credential reissue after a lost connection reply likewise clears old authorization.
Sign-out removes the pending record; when confirmation already committed but its
reply was lost, the same credential unregisters that admitted installation instead.
The two mutations arbitrate in one transaction order, preserving admission and
rotation roster validation.
Account deletion drains all pending records in bounded batches. Expired approvals
are withheld until cleanup, renewal, sign-out or deletion removes them.

Refresh is explicit on both devices; pending requests on the approver are kept
only in memory. Google can renew silently, while Apple requires interactive
sign-in after relaunch. Mock journeys use isolated synthetic identities and
controlled transport. Real Keychain and CryptoKit evidence establishes local
encryption boundaries, not deployment JWT verification or two real devices.

## Recovery Key adoption

[#601](https://github.com/unwired-dev/product/issues/601) adds explicit Recovery Key
entry beside approval. Under ADR 0066, a Pending Device must prove the Recovery
Key before receiving its recovery envelope. HKDF-SHA-256 derives an account-bound
value under purpose `recovery-verifier`, distinct from the `recovery-key` encryption
key. The device sends only that value; Convex compares its SHA-256 hex digest with
the verifier published atomically with initialization, Recovery Key replacement
or revocation. The verifier cannot open the envelope. A malformed key is rejected before renewing
Product Sign-In. Before reading the recovery envelope for a well-formed key, Google
renews its Product Sign-In silently and Apple signs in interactively on every
attempt. The existing subject and Product Account checks fence the renewed
identity, including after relaunch. Reusing an in-process Apple token would strand
retries after expiry and violate [ADR 0001](../adr/product-sync.md#adr-0001-end-to-end-encrypted-product-sync)'s
recovery authentication requirement.

Already-trusted devices may read the current reserved recovery envelope with
their authenticated device proof. A Pending Device receives only the current
envelope its proof authorized. Rotation replaces the recovery envelope and
verifier in the activation transaction, without an acknowledgement-waiting state.
The previous Recovery Key provides no current recovery access to either pending
or already-trusted devices; retained older ciphertext remains historically readable.

Native CryptoKit opens schema 3 using the entered Recovery Key and the
Product Account binding. Adoption also requires the declared current epoch to
match the ring, its key to exist, and every key to have 32 bytes. Only then does
the device save a published, confirmed vault with the account's existing ring. A Pending Device confirms the stored epoch before becoming trusted.
It neither stores the Recovery Key nor initializes or replaces recovery material.
After native recovery succeeds, the TypeScript flow synchronizes and reads the
encrypted mailbox descriptors; Gmail credentials remain device-local and require
their own authorization.

Reconnect may create or refresh an enrollment request before the key is checked.
If the key cannot open the envelope, native recovery reports rejection; the
TypeScript flow assembles the current registration status with a transient
`recoveryNotice: "rejected"`. The shared store
consumes the notice and publishes that snapshot with `recoveryFailure: "rejected"`,
so an expired or cancelled request's replacement Enrollment Code remains visible.
Malformed keys use the same status-and-notice reply without reconnecting. The
notice is not persisted or returned on restore; rejection does not use a native
promise error code.
Recovery saves verified keys before confirmation. A crash before that save leaves
recovery retryable without keys; a crash after it retains the ring for confirmation.
A lost confirmation reply is reconciled by reconnecting with the same credential,
which returns the admitted Trusted Device receipt. A stale epoch is refused and
discarded before renewed approval or proof. The Recovery Key itself is not stored
by the recovering device. A wrong proof returns nothing and preserves the current
Enrollment Code. These operations do not reset encrypted data or touch provider mail.

After activation, only the current Recovery Key can restore access when every
Trusted Device is lost. Losing it leaves deletion as the only remaining path;
there is no reset or authorization bypass. Offline survivors do not delay
activation or replacement recovery access.

The [qualification record](https://github.com/unwired-dev/product/blob/420990da93c9261fb480783835b9135941f4dffc/docs/qualification/expo-react-native-client.md#recovery-key-evidence-2026-10-04)
records the 2026-10-04 iOS storage and packaged recovery/enrollment passes after
the initial reviewer corrections, plus a fresh iOS storage pass for the rejection
snapshot fix. The packaged journeys were not rerun for that follow-up. Real
Keychain and CryptoKit checks use a synthetic Convex
boundary; packaged journeys use Mock Mail Sessions. That run left Mac recovery
automation and hosted storage pending. The [operational guide](../private-product-sync.md)
records #750's later mocked Mac, iPhone and iPad journeys and final hosted iOS
regressions. Mac hosted storage, physical devices and protected Convex and
provider qualification remain deferred.

## Device revocation

[ADR 0070](../adr/revocation.md#adr-0070-seal-key-rotations-to-each-remaining-trusted-device)
replaces the shared-key transition protocol shipped by
[#602](https://github.com/unwired-dev/product/issues/602) / PR #751. The removed
device's secrets plus read access to every current or retained backend payload
must not open the removal epoch or a later one. Active backend tampering/key
substitution, compromised survivors and later authorized reenrollment are excluded;
existing enrollment protections and historical-data limits remain intact.

The initiator adopts the latest ring and captures the epoch, exact survivor
roster/public keys and recovery revision. It durably prepares a proposal identity,
new epoch with every historical key, one sealed ring per survivor and a replacement
Recovery Key envelope/verifier. It shows the proposed Recovery Key and requires
saved-key confirmation before activation. Cancellation changes nothing remotely;
a rejected or superseded proposal is not current. A conflict requiring a fresh
proposal/key requires fresh presentation and confirmation. Prepared keys are not
used for ordinary writes.

Under recent Google or Apple Product Sign-In and Trusted Device proof, Convex
validates that snapshot and exact envelope coverage. A single transaction removes
the target and its push routes, activates the epoch, publishes exactly one envelope
per surviving Trusted Device including the initiator, and replaces the recovery
envelope/verifier. Pending, removed, foreign-account, missing, duplicate or extra
recipients are refused. Concurrent enrollment, removal or recovery cannot commit
a stale snapshot or a partial change. Recent authentication is renewed when
preparation outlasts its freshness window. Installation-level self-removal refusal
and account-scoped tombstones remain in force, including retained row-ID aliases.

A durable proposal receipt distinguishes rejected activation, committed activation
and a commit followed by later rotation, even after a lost reply or restart.
Duplicate requests cannot rotate twice or activate a different proposal. A target
tombstone or current epoch alone cannot prove which Recovery Key activated; no
receipt contains plaintext keys. Reconciliation must not present an uncommitted
or subsequently superseded Recovery Key as current.

Retain a submitted proposal until its receipt and adopted ring are durable.
An absent receipt cannot rule out an in-flight activation: cancellation, a new
removal or sign-out must not discard it. A later definite refusal cannot settle
an earlier unanswered attempt. A malformed success reply is an unknown outcome.
When a later rotation replaced a successful proposal's Recovery Key, report the
selected device's removal without claiming that key is current.

Reenrollment after losing the device private key preserves an unconfirmed initial
Recovery Key and any submitted proposal. Ordinary synchronization, enrollment
decisions and new removal proposals require device-key custody. Receipt queries
and replay of the exact previously confirmed, submitted proposal remain available.
With its exact committed receipt, the retained proposal Recovery Key can open its
locally stored recovery envelope, validate the committed epoch and retained history,
and durably settle the proposal without the missing device key or an adoption
acknowledgement. The installation then enters fresh authorized enrollment; a
superseded proposal key cannot recover the newest ring.

Each survivor opens its latest complete ring envelope and validates account,
recipient/key, protocol version, epoch, key lengths and retention of held history.
It stores the ring durably before acknowledging. Offline devices skip any number
of rotations directly; another device's acknowledgement never discards their only
catch-up envelope. Acknowledgements are adoption tracking only, cannot regress
state, and gate neither activation, later removals nor recovery replacement.
Old-epoch writes fail immediately after activation: retain local changes, adopt
and reseal on retry without bypassing record-conflict checks. No generic queued-write
system is required. Enrollment approval requires the latest ring; confirmation
overtaken by activation fails and requires fresh current-epoch authorization.

The replacement Recovery Key is current in the same transaction. Previous keys
receive no envelope containing the new epoch, though they can open retained old
ciphertext. This replaces post-removal confirmation and the temporary previous-key
allowance in #750. Only the current key can recover when all Trusted Devices are
lost; losing it leaves account deletion.

Every registration flow program enters `createRegistrationFlow.guarded` in
`packages/mail-core`. When a readable saved registration contains a Trusted
Device's Product Account, this boundary calls `requireNotRevoked` using
`productAccount:isTrustedDeviceRevoked` before invoking
the requested operation. Restore, Linked Sign-In, signing in again, provider
switching, Recovery Key unlock and removal therefore check before provider
validation or an interactive prompt. Failed provider renewal or prompt
cancellation cannot suppress credential-proven revocation. An unreadable
registration skips the preflight and leaves the operation to report its own
failure; this preserves purge's clearing of in-memory authorization before its
throwing registration read. Transport unavailability likewise leaves the
requested operation's resumable/offline and cancellation behavior intact.
The query authenticates only the device's revocation rejection, using the
account-scoped tombstone and SHA-256 digest of the credential copied at removal;
it returns one boolean and grants no account data or API access. It needs no
renewable Product Sign-In token, which Apple relaunch cannot supply. Invalid IDs
or a mismatched credential disclose nothing. Transport unavailability retains
local state. A positive rejection removes the account vault, enrollment item and
registration record (including identity and mailbox credentials) before later
provider work. The unrelated encrypted synthetic Inbox fixture has no account
ownership and is outside this purge; the Gmail mailbox cache joins this boundary in #604. Future account-owned mail
storage must join it too. Purge clears in-memory authorization before reading the persisted
registration, attempts every known account item despite a deletion failure and
throws the first failure before deleting registration. Registration is removed
last, preserving the account locator for a later cleanup retry. Unregistration
retains only the credential digest in the existing minimal revocation-target
record, so owner removal after sign-out still supplies this
rejection to the old installation. Removal also retains the digest of any live row with that installation
identifier. A reconnect between target selection and revocation can change its
row ID; the credential-only query then matches that retained proof and the
installation tombstone. The target digest is not a live authorization grant,
and account deletion already drains these target records.

### Authorized enrollment after removal

ADR 0066 supersedes ADR 0020's account-wide unseen-identifier lock and its
identifier-history migration. Issue #750 removes the lock, migration gate,
migration mutation and registration history. The removed installation identifier
and credential stay refused; an invented identifier gains only Pending Device
access. Hosts show the enrollment gate and permit Gmail authorization only after
admission. ADR 0070 supersedes the temporary previous-Recovery-Key allowance;
only the current key provides current recovery access.

Issue #756 moved registration sequencing and the revocation guard to TypeScript;
#757 moved Private Sync initialization and synchronization, and #758 moved
enrollment, recovery, rotation and revocation coordination. The shared flow reads
proposal receipts, settles durably adopted removal material through the native
vault and synchronizes before deriving the removed/superseded notice against the
latest durable epoch. Native key custody,
credentialed transport and persist-before-acknowledge guarantees remain in force;
these migrations do not establish live-provider qualification.

## Mailbox Connections (#606)

Issue #629 extends descriptors with the IMAP provider while retaining old Gmail
decoding and keys. IMAP endpoint-derived subjects keep their `imap:` keys; passwords
remain device-local. The [IMAP companion](imap-mailboxes.md) records this adapter's
ownership and qualification separately from Gmail.

Each connection's descriptor remains schema 1 and adds optional `epoch` and
`removed` fields, retaining older readable records. Its HMAC-derived record
identifier deduplicates the provider-scoped subject within the Product Account;
Microsoft descriptors carry `provider: microsoft-graph`, and absent provider fields
retain Gmail interpretation. Existing Gmail record identifiers stay unchanged. A
connection epoch binds local authorization to one incarnation; new incarnations
use random epochs, while pre-epoch records converge on the reserved `legacy`
epoch. A first authorization on a new device also gives an epochless descriptor
that legacy epoch, rather than its fresh local UUID, so existing legacy devices
retain their grants. Published epochs survive older-client epochless rewrites;
retained removal/recreation intent still advances the epoch. Provider
credentials and subjects never enter the descriptor. A new explicit authorization
may adopt a live descriptor's epoch or recreate a tombstone at a new epoch.

`SavedRegistration.mailboxRemovals` durably queues provider, subject, address and
removed epoch; reconciliation writes a tombstone even for an absent record, and never
replaces an unreadable one. Epochless removal intent names the legacy incarnation,
including after another device upgrades it, and cannot tombstone a later random
epoch. An absent legacy descriptor receives a legacy tombstone. Retained explicit
offline recreation matches that tombstone or upgraded legacy record and advances
to its own new epoch. It clears a retry only after reading a matching removal
or an authoritative later incarnation. Remove followed by explicit re-add retains
that retry and a new local epoch, so the old incarnation is fenced even if the
removal publication was interrupted. `newlyAuthorizedMailboxes` distinguishes
current explicit consent from ordinary restore: an unpublished grant obtained
while sync was unavailable cannot subsequently resurrect a tombstone or adopt a
different live incarnation. An unpublished grant may adopt the live epoch that
the vault last read before that consent only when the same epoch is still live.
The vault records every readable descriptor's epoch, including tombstones; an
absent or unreadable descriptor supplies no observation for this exception.
New connections receive an epoch before publication. The user
must authorize again after learning that removal.

Concurrent fresh additions or matching retained recreations adopt the live
descriptor returned by their losing compare-and-set. The adopted epoch and
publication receipt are saved before later fallible reads. Ordinary restore of
an unpublished grant and updates of a published connection cannot adopt a
different CAS epoch. A tombstone returned by CAS purges that grant. Final
read-back confirms only the epoch established by the initial read or CAS; a
removal or different live epoch learned afterward durably removes credentials
and queues cache cleanup rather than extending the earlier consent to a new
incarnation. Unreadable responses remain unknown and never grant adoption.
Address and legacy-epoch updates use the same CAS fence. Learned purges are
checkpointed before another connection's fallible publication, so a failure
later in the batch cannot restore already-removed credentials. Epochless readable
legacy records keep their incarnation and can be upgraded through that fence.

Local and synchronized removal delete connections from the durable registration
before awaited cache cleanup. `mailboxCacheRemovals` retains only opaque cache
identifiers for retry, not credentials; cleanup invalidates each generation,
attempts every queued connection, and checkpoints successful deletions. A later
synchronization failure reloads that durable registration rather than returning
its previous connection list. Unfinished removals/cleanup set the existing
`privateSyncPending: mailbox` presentation marker. The common pending copy covers
both publishing mailbox changes and finishing local cleanup. The bridge FIFO gate
continues to span native credential and detached storage work.

Issue #757 moves these reconciliation decisions into `product-sync.ts`. Native
`recordMailboxChanges` applies the learned deltas to the latest saved registration,
preserving native callback changes interleaved between TypeScript steps. Native
purge retains watch, credential and cache cleanup custody. The shared registration
store serializes host actions; the bridge gate serializes each native operation.
The remaining #758–#759 migrations authorize no new native application subsystem.

## Synchronized Mail Profiles

Issue #1036 adds content-blind client fencing. Each Trusted Device declares its
capability version; the first atomic `profile.` or `mailbox-profile.` transaction
checks the complete trusted roster and activates the account fence in that same
mutation. Afterwards every payload read and write requires the request's capability.
For records from an earlier release without the activation marker, payload handlers
check bounded, account-scoped index ranges for either prefix before admitting an
incompatible request. The next capable declaration persists the marker. Detection
also bypasses first-publication roster admission, so capable clients can undo an
existing Profile move before declaring again. The round-4 #1036 OCR panel chose
immediate enforcement over waiting for a capable sync, 3–0, with
`claude-fable-5-1`, `gpt-6.1-sol` and `gpt-6-astra`, read-only at high reasoning.
Native Draft transport and shared TypeScript transport both present it. Operational
delivery claims and wakeups remain account-wide and Profile-blind under #921.

An unpublished Profile removed while the first-record fence is active retains
`pendingRemoval` in the native registration's opaque Profile-state JSON. Shared
TypeScript hides that identity immediately, preserves the intent when learning a
delayed publication, and retries its tombstone after the fence lifts. Confirmed
tombstones clear the pending intent. Native stores this additive field unchanged,
so no native Codable shape changes. The #1036 OCR decision panel chose this durable
intent over accepting resurrection of an empty Profile, 3–0, with
`claude-fable-5-1`, `gpt-6.1-sol` and `gpt-6-astra`, all read-only at high reasoning.
Retrying that removal uses the same complete ownership and descriptor emptiness
check as explicit removal. Pending intent is not a confirmed tombstone and cannot
project ownership into Default. If a delayed publication gains live or unknown
ownership before retry, cancel the intent and restore the Profile instead of
deleting populated state. The #1036 thermo-nuclear review panel chose cancellation
over retaining a hidden Profile and quarantining its connections, 2–1:
`claude-fable-5-1` and `gpt-6.1-sol` chose cancellation; `gpt-6-astra` chose quarantine.

Issue #920 adds independently updated `profile.` definitions and `mailbox-profile.`
ownership records without changing the mailbox descriptor format. Native derives
each opaque identifier with the existing first-epoch HMAC: the Profile identity
for a definition, and the descriptor's opaque record identifier for ownership.
Opening verifies that the authenticated content derives the served identifier.
Definitions carry an authenticated write version and an optional name; absence
of that name is a removal tombstone. Ownership names a descriptor epoch, so a
later incarnation starts in Default. The Default Profile has no record.

`mail-profiles.ts` owns listing, merging and CAS publication. The account's
device-only `SavedRegistration.profiles` retains the confirmed records and version
floors, plus pending names. Definitions also carry optional raw Color and Icon
keys. Snapshot projection admits known non-default keys while rewrites preserve
stored keys, including unknown ones. A style edited before first publication is
confirmed retains `pendingStyle` in the protected Profile state through delayed
publication and CAS loss, until an authenticated record matches that exact style.
A tombstone drops the pending style with the name. Published Profile restyling
otherwise uses the same online CAS boundary as a move. Lower authenticated
versions are read-only even under
a newer unauthenticated row revision. Absent or unreadable ownership retains the
last confirmed owner. Pending names survive a CAS loss and apply to the winner on
the next pass; a remote tombstone drops them. Removal publishes a tombstone even
for a never-confirmed Profile, fencing a delayed first publication. Removal also
refuses unknown ownership, unreadable descriptors or an omitted owned descriptor
instead of assuming emptiness. Online lifecycle writes require an authenticated
CAS winner matching each write's identifier and ciphertext, with unique and
complete returned records for a claimed commit; an unreadable winner leaves publication
pending and a move or removal unavailable.
A move into a non-Default Profile atomically rewrites that Profile's definition
alongside ownership, incrementing its version while retaining its stored name and
any pending local rename. Both writes use their observed row revisions, so a
concurrent removal and move cannot both commit. Moving to Default writes only
ownership. The fence was selected by the #920 review panel, 2–1, over documenting
the disjoint-record race as a limitation. Connections already owned by a removed
Profile still project into Default. A device that never observed a newer version
retains the existing backend rollback limitation.
Each authenticated listing page and CAS winner is persisted before later fallible work,
including the next page or record namespace's query.
Publication and lifecycle callers therefore need no separate save step, and a
later refusal cannot discard a confirmed version floor.

The review panel (`claude-fable-5-1`, `gpt-6.1-sol`, `gpt-6-astra`) chose retaining
confirmed ownership through ciphertext omission over projecting Default while
retaining a separate version floor, 3–0. Initial absent ownership still means
Default; omission of an already confirmed record is unknown, not an authenticated
move. Moving back to Default writes explicit ownership.

The #920 review panel (`claude-fable-5-1`, `gpt-6.1-sol`, `gpt-6-astra`) chose
the optional registration field over a separate Profile Keychain item, 3–0.
Registration survives authorized re-enrollment while the key-ring vault is
replaced; keeping authored metadata outside that replaceable vault preserves
pending identities and edits without another purge boundary. Registration projects
`profiles` independently of the key-dependent `productSync` result; malformed
saved bytes report `unreadable` rather than absence. Pending devices cannot
record or publish Profiles; account purge removes the registration and metadata.

The round-5 #920 review panel unanimously chose a reversible account-wide local
quarantine over persisting a second connection-to-descriptor mapping. When saved
Profile state is unreadable, or a key vault is absent/unreadable while saved state
confirms a non-Default owner, every device connection projects the reserved
`unavailable` owner. `readingProfile` rejects that selector. Accounts without a
confirmed non-Default owner keep Default when only keys are unreadable. Readability
restores the original owners without a write or cleanup; quarantine changes no
stored connection, Draft, Outbox payload or originating-device delivery rule.
This favors isolation over temporary Default-connection availability and avoids
another persistence/incarnation-cleanup boundary in #920. #921/#922 still own the
remaining caller, presentation and lifetime qualification before app enablement.

Issue #921 owns the remaining Profile Record Scope callers, and #922 owns app
controls, window restoration and incompatible-client fencing. Neither host offers
Profile creation in #920.

## Synchronized Draft records and assets

This section records the current Private Sync Draft implementation.
[ADR 0074](../adr/drafts.md#adr-0074-use-provider-hosted-drafts-for-cross-client-editing)
supersedes this transport for the maintained launch target. Provider authority,
encrypted offline copies and automatic verified migration remain unimplemented;
the [launch contract](../product/power-user-launch.md#confirmed-scope-additions-from-2026-10-24)
owns the observable requirements. Other Private Sync data retains its existing
encryption boundary.

Issue #614 keeps merge orchestration in the framework-independent TypeScript Draft
store; native `DraftSync` seals/opens and moves ciphertext, with keys retained in
Apple code. Draft identifiers are account-specific HMAC addresses under `draft.`.
Each authenticated record carries its Draft identity, write version and semantic
JSON, or a nil Draft deletion tombstone. The local encrypted document retains the
last synchronized records, including tombstones, as its three-way merge base and
version floor. CAS uses Convex's unauthenticated row revision; lower authenticated
versions and unreadable records are read-only. Removing ciphertext or replaying a
record to a device that never observed its newer version remains a backend
availability/rollback limitation, not a cryptographic guarantee.

Before a first Draft publication, the local encrypted document durably stores its
exact proposed record without a Convex `updatedAt`. Local storage CAS recovery
must confirm that this intent survived before the remote write. An intent is not
a confirmed version floor: a matching pull confirms it, while a competing first
record preserves different retained local content as a conflict copy. An
authenticated tombstone removes unchanged intended content and preserves only
divergent local edits. Remote absence retains the intent because its write may
still arrive; a retained Draft retries publication, while a locally discarded
identity publishes a tombstone against that absent identity. This preserves
Discard across concurrent local stores, lost replies and relaunch. Confirmed absent records still retain their floors and stay
read-only.

Before updating a confirmed Draft, the local encrypted document retains the exact
pending payload and version beside its confirmed record. Intent persistence must
survive local CAS recovery before publication; the current account and authored
content are checked again after awaited preparation. Only an authenticated pull
matching the pending payload and version advances the merge base to that write,
so this device's later Discard or edit does not conflict with its own lost reply.
The confirmed replay floor remains independent. Reading the prior confirmed
version retains pending evidence because its write may still arrive; another
publication clears it and follows ordinary conflict preservation. This is an
optional local field, with no change to the encrypted wire record or native API.
The review panel selected this repair over accepting the residual resurrection
window, 3–0.

One pending payload is immutable for each confirmed CAS revision, enforced during
local admission and checked after storage CAS recovery. A retained Draft settles
that exact admitted write before a distinct update, even after reverting to the
confirmed content. This recovery retains the account fence but may replay older
admitted content; newer local edits remain separate. A committed replay ends the
pass and requires a new pull before newer publication. Discard instead writes a
tombstone directly without replacing pending evidence. On a confirmed update's
CAS refusal, refresh shared local state before deriving a remote conflict; late
confirmations cannot regress a newer floor or erase another pending write. The
panel chose this ordering over retaining an expanding collection of candidates,
3–0. Recovery can briefly expose the older admitted record and delays newer
publication while its outcome remains uncertain.

The missing-row conditional-write refusal carries the content-free
`PRODUCT_SYNC_PAYLOAD_CHANGED` error code. Native Draft synchronization requires
that specific refusal, an expected revision and confirmed row absence before
returning a conflict; generic backend, transport and cancellation errors propagate.
Request and success envelopes are unchanged. Older clients keep their generic
unknown-error fallback; updated clients against an older backend safely report
unavailability until the coded refusal is deployed.

The Draft merge preserves an offline local Discard even when a remote edit was
published first, copying that edit before tombstoning its original identity.
An editor of the published version follows an accepted, surviving conflict copy
whose generated identifier names its removed original and whose authored content
matches after normalizing identity and conflict metadata. Repeated copies restart
from the root when their source identity exceeds 100 characters, keeping generated
identifiers below the native bridge's 200-character limit. Association groups local
sources by the same bounded base and requires one removed exact-content match.
Identical removed sources sharing that base remain recoverable but unassociated;
explicit synchronized provenance would be needed to distinguish them. The review
panel chose this bounded association without extending the wire format. Other authored
versions and already-rebound editors do not acquire that association.

Immutable assets use account-specific HMAC addresses over asset identity and
SHA-256 digest, followed by the chunk position. AES-GCM associated data authenticates
the account, opaque identifier, schema and epoch. The authenticated Draft version
names each asset's identity, size and digest; this reference binds verified bytes
to that Draft version while allowing conflict copies and Undo to share immutable
bytes. Native download opens every chunk in place and verifies total size and
SHA-256 before storing bytes. Complete references publish only after successful
upload or verification of already-retained cloud bytes; partial uploads leave the
local edit pending for a later pass. Missing chunks remain visibly incomplete.

The review decision panel unanimously selected retention over a new atomic
asset-reference fencing protocol: uploaded asset ciphertext remains until Product
Account deletion. Deleting chunks based on one device's last read can destroy an
offline or concurrently published conflict copy's only bytes. No unconditional
asset deletion endpoint is introduced. Storage growth and safe individual cloud
reclamation remain follow-up work; local unreferenced-file cleanup is unchanged.

The bridge reads a trusted, published vault and session under the registration
gate, then releases it for network transfers. Credential-only revocation preflight
runs before use. Results revalidate current owner/key availability under the gate;
revoked/deleted responses purge only the same account that began the operation.
Shared hosts hand the removal back to the registration store. A late rejection
for an earlier account cannot purge or relabel the current one.
