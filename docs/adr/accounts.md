# Product identity, mailbox grants and deletion

- [ADR 0061: Separate product identity from registration mailbox authorization](#adr-0061-separate-product-identity-from-registration-mailbox-authorization)
- [ADR 0010: Keep mailbox authorization device-local](#adr-0010-keep-mailbox-authorization-device-local)
- [ADR 0021: Delete Product Accounts immediately](#adr-0021-delete-product-accounts-immediately)

## ADR 0061: Separate product identity from registration mailbox authorization

### Recovery amendment — 2026-11-11

[ADR 0077](0077-remove-friction-that-privacy-does-not-require.md) adds an optional iCloud Keychain copy of the Recovery Key as a second
fallback when no Trusted Device remains. The user-held Recovery Key and the
separation of identity from mailbox permission below remain in force.

### Launch scope amendment — 2026-10-11

The power-user Apple launch replaces the original Gmail-only mailbox setup.
Google and Apple remain the launch Product Sign-In Providers; Microsoft mailbox
authorization does not require Microsoft Product Sign-In. The existing Gmail
onboarding paths remain documented behavior, not a requirement that every launch
user connect Gmail. Identity, device trust and mailbox consent remain separate. See
[ADR 0069](0069-expand-the-apple-launch-to-power-user-mail.md).

### IMAP setup amendment — 2026-10-11

The #629 decision panel chose provider selection before the first Mailbox
Connection grant (3–0). Google or Apple Product Sign-In no longer starts Gmail
consent automatically when no mailbox is saved. The person chooses Gmail,
Microsoft mail or IMAP after Product Sign-In and device admission. A saved Gmail
or Microsoft connection needing authorization still resumes its provider's
consent automatically, starting with the first non-IMAP connection even when an
IMAP connection precedes it in the saved list. Failure or cancellation retains the
Product Account and resumable mailbox setup.

This supersedes the original automatic first-mailbox Gmail authorization;
identity and device-local mailbox credential boundaries remain unchanged. See the
[IMAP implementation companion](../architecture/imap-mailboxes.md).

### Identity and consent

The application creates or authorizes the Mailbox Connection only after verifying
that the user granted the required Gmail access. Identity permission and mailbox
permission remain separate, even when the interface obtains them during one
journey. An Apple relay address, a Google identity token, or a matching email
address cannot substitute for a Gmail grant. If Gmail is unavailable, consent is
cancelled, or mail permissions are declined, retain the Product Account and show
resumable mailbox setup. The user can retry or choose another Google account.
Do not present a connected Gmail inbox until Gmail authorization succeeds.

Apple and Google may become alternate sign-ins for the same Product Account
through explicit linking that verifies both identities. Never merge Product
Accounts because their email addresses match. Adding another Gmail Mailbox
Connection does not automatically add that Google identity as a Linked Sign-In.

Retain Convex, but replace Apple-specific assumptions in authentication and
affected backend contracts. Product Account identity, device trust, and mailbox
authorization remain distinct. Preserve End-to-End Encrypted Product Sync and
device-local provider credentials. Each new device obtains its own Gmail grant
and receives or recovers the Product Sync keys independently of Product Sign-In.
New-device enrollment uses approval from an existing trusted device, with a
user-held Recovery Key as the fallback. Missing local keys never silently create
replacement account keys or reset an existing Product Account. If every trusted
device and the Recovery Key are lost, explain that encrypted product data cannot
be recovered. Any reset of that user's encrypted product data must be explicit
and must leave provider mail untouched. Recent-authentication, revocation, and
deletion flows must enforce these boundaries for both Sign-In Providers.

The requested database clearing is a one-time reset of the unused development
data during replacement cutover. It is not the production recovery flow and does
not authorize a global database reset when a user cannot unlock an account.

This supersedes the Apple-only sign-in prerequisite for the replacement. It
reaffirms the privacy boundaries in
[ADR 0001](product-sync.md#adr-0001-end-to-end-encrypted-product-sync) and
[ADR 0002](notifications.md#adr-0002-device-held-mail-provider-tokens-with-push-relay), while requiring
new implementations of their Apple-specific authentication steps. See
[device enrollment](devices.md) and [key rotation](revocation.md).
Provider facts and supporting sources are recorded in the
[rewrite research](../research/expo-react-native-rewrite.md#registration-and-gmail-authorization).

## ADR 0010: Keep mailbox authorization device-local

Product Sync synchronizes the non-secret definition of each Mailbox Connection and the Default Sending Connection, but provider passwords, app passwords, OAuth refresh tokens, and equivalent credentials remain in the current trusted device's Keychain. A device that receives a definition without local credentials presents authorization-required state and exposes no provider-reading, push, action, or sending capabilities. It retains a synchronized Default Sending Connection even when that connection is unavailable locally and requires authorization or explicit sender selection instead of substituting another identity.

Mailbox Authorization prefers OAuth for known providers and may use passwords or app-specific passwords only over Secure Mail Transport; client-certificate and enterprise SSO authentication are deferred. Every device must obtain its own authorization, accepting additional setup friction to prevent provider credentials from entering backend or cross-device sync and to preserve the existing device-held credential boundary.

The generic-mail verification boundary applies this decision entirely on device. It supports XOAUTH2 access tokens, app-specific passwords, and passwords, saves the reviewed connection definition and credential together in a ThisDeviceOnly Keychain item scoped to the Product Account, and clears those items on sign-out or account switch. The final session-validity check and Keychain save are serialized with Product Account cleanup for that account, so cleanup cannot be followed by a late credential write. After successful verification, the reviewed non-secret address, username, endpoints, transport modes, authorization method, and role mappings synchronize separately through encrypted Product Sync; the credential remains only in the local authorization payload. Because these protocols do not supply a shared immutable account identifier, the stable mailbox identity uses the exact username that successfully authenticated to the verified endpoints after trimming surrounding whitespace, without case folding; the reviewed address remains display metadata rather than the authenticated identity.

Remove Device Authorization clears only the current device's provider credentials, cached mail, metadata, queued provider actions and deliveries, and push state while preserving the encrypted connection definition. Provider access and enqueue operations hold the connection gate from generation validation through completion so cleanup runs after already-started work and no stale work can be queued after cleanup. Remove Mailbox Connection Everywhere first completes the initiating device's local cleanup, then replaces the synchronized definition with a durable encrypted tombstone and clears it as the default sender without choosing a replacement. Other devices reconcile that tombstone before provider access, clear their local authorization, and never delete provider mail. If initiating-device cleanup or tombstone publication fails, the definition remains visible so the user can retry safely.

Each encrypted Mailbox Connection definition and each device-local Mailbox Authorization carry a monotonically increasing authorization generation. Removal advances the generation and retains that history even after the same stable provider identity is explicitly recreated; the historical tombstone is hidden from the active connection view but remains inside encrypted Product Sync and signals current clients to purge local state unless they already hold authorization for the recreated generation. Each device durably records the generation of a completed local purge so a retained tombstone does not repeatedly clear already-absent credentials, while any stale credential that reappears still forces cleanup. The generation floor is also retained in a separate encrypted ledger that older app versions do not rewrite, preventing a legacy definition save from downgrading the fence; advancing an uncommitted write preserves the prior committed floor until the matching Product Sync write commits. A provider adapter advertises authorization and performs provider access only when the local credential generation matches the active synchronized definition. Gmail loads synchronized removal and generation history before it verifies or registers statusless scoped or legacy credentials; credentials without generation evidence may migrate only when that history contains no later fence for their identity. If that synchronized history is unavailable, Gmail retains stored connections for presentation but marks them authorization-required so no provider capability is exposed before the fence loads. EWS setup performs Product Sync reads and compare-and-swap writes outside the connection gate, rejects a removal or authorization-generation change observed after definition persistence, then performs only device-local cleanup and authorization persistence through a revision-checked gate commit so an intervening local cleanup, removal, re-add, or competing setup invalidates stale work. Legacy definitions and credentials decode as generation zero, while legacy removal tombstones decode as generation one, so existing authorized connections remain usable and a pre-removal credential cannot be blessed by a later re-add.

Generic-mail setup treats a synchronized tombstone without a matching device cleanup receipt as durable pending work. Account and Settings loads retry the complete local purge of credentials, cached bodies, metadata, Pending Provider Actions, and Outbox deliveries; they record the generation receipt only after every cleanup step succeeds, so an interrupted purge remains retryable.

Authorizing a synchronized definition on one device never clears a removal tombstone observed in the latest Product Sync state. The authorization attempt instead reports that the Mailbox Connection was removed so the device can discard or roll back the new local credential and refresh its view. Only an explicit Add Mailbox Connection flow may recreate the same stable identity. The first attempt that observes a tombstone returns its identity and removal timestamp and changes the next action to an explicit recreation confirmation; the synchronized recreation command clears only that exact observed tombstone, so a newer removal requires a new confirmation.

## ADR 0021: Delete Product Accounts immediately

Deleting a Product Account is immediate and irreversible after recent authentication and explicit confirmation, with no recovery grace period. For Sign in with Apple accounts, the backend first keeps the revocation token material only in a transient, revocation-only record; it deletes that material immediately when Apple revokes the token or confirms it is already invalid. A terminal revocation failure aborts the deletion before the account data is deleted or a tombstone is created, so a later authenticated request can retry rather than retain token material. The operation then deletes backend operational account data, encrypted Product Sync payloads, and push routes and instructs reachable devices to purge local product data and mailbox credentials. It retains only a nonrecoverable deletion tombstone keyed to the prior account identity, with no Product Sync, mailbox, or Apple revocation-token data, so a previously signed-in device is rejected and purges on reconnect instead of recreating an empty Product Account. Offline or compromised devices may retain local copies until they reconnect and process the purge or account-rejection rule. It never deletes mail held by a Mail Provider and does not claim to revoke provider-issued authorization, which the user may need to revoke separately. This favors a clear privacy and deletion guarantee over recovery from an accidental confirmed deletion.
