# Device enrollment and activity

- [ADR 0066: Admit devices only through authorized enrollment](#adr-0066-admit-devices-only-through-authorized-enrollment)
- [ADR 0079: Report a Trusted Device's kind and last activity in sealed records](#adr-0079-report-a-trusted-devices-kind-and-last-activity-in-sealed-records)

## ADR 0066: Admit devices only through authorized enrollment

> [ADR 0070](revocation.md#adr-0070-seal-key-rotations-to-each-remaining-trusted-device) supersedes
> this decision's pending-rotation mechanics and temporary previous-Recovery-Key
> allowance for already-trusted devices. Rotation and replacement recovery now
> activate atomically without waiting for adoption acknowledgements. It adds an
> immutable long-lived device public-key binding at authorized admission. All
> other Pending Device authorization, recovery proof, current-epoch confirmation,
> limits and tombstone protections stand. The corresponding pending-rotation
> rationale and consequences below describe historical context.

> [ADR 0077](0077-remove-friction-that-privacy-does-not-require.md) shows the Enrollment Code as a QR code as well, and sends Trusted Devices a
> push without content when a device asks for approval, superseding "no push is
> sent" below. Every restriction on a Pending Device below stands.

A device becomes a **Trusted Device** only when an existing Trusted Device approves
it or the **Recovery Key** unlocks it. **Product Sign-In** alone admits nobody
except the device that creates a Product Account's keys. This replaces the
account-wide rule in
[ADR 0020](revocation.md#adr-0020-revoke-devices-with-product-sync-key-rotation) that refuses every
previously unseen device identifier once an account has a revocation tombstone.
That rule stopped a removed device from rejoining under an invented identifier,
and it also stopped every legitimate new device. It also supersedes ADR 0020's
identifier migration, which served that rule. The rest of ADR 0020 stands except
where subsequently superseded by ADR 0070.
Issue #750 owns the implementation.

### Decision

Every device after a Product Account's first starts as a **Pending Device**,
whether or not the account ever removed a device. A Pending Device is a separate
backend record. It is never a Trusted Device record, so everything that reads
Trusted Devices excludes it by construction: account operations, push routing,
Product Sync reads, the device list, the rotation acknowledgement set and the
Trusted Device limit.

A Pending Device authenticates with Product Sign-In and its own device-only
credential. It may create or renew its own enrollment request, read that
request's status, receive the key ring sealed to it, submit Recovery Key proof,
confirm that it stored the keys, drop its own record, and delete the Product Account after a recent interactive
Product Sign-In. It may do nothing else. It never receives a rotation transition
or a recovery envelope before it is authorized.

A Trusted Device authorizes a Pending Device by entering its **Enrollment Code**
and sealing the key ring to it. The approver must already hold the account's
newest key epoch, including a pending one, and seals that ring. A Trusted Device
that has not adopted a pending epoch adopts it first. No separate admit step
precedes the approval.

Authorization alone does not make the device trusted. The Pending Device
collects the sealed ring, stores the keys durably, and only then confirms. That
confirmation creates the Trusted Device record, acknowledged at the ring's
epoch, so the device never needs a transition. This keeps ADR 0020's rule that a
device persists a key before acknowledging it. The confirmation succeeds only
while the approver is still a Trusted Device and the ring's epoch is still the
account's newest. Otherwise the authorization is void and the device stays
pending. A device that cannot open the ring, because a different code was
entered, also stays pending and shows a new Enrollment Code.

Each recovery envelope is published with a verifier: a digest of a value derived
from the Recovery Key for this purpose only. The Recovery Key is random 256-bit
material, so a plain digest is sufficient. A Pending Device submits the derived
value. When it matches, the backend returns the envelope, and the device becomes
trusted through the same confirmation after it stores the keys. A device that
fails before confirming stays pending and proves the Recovery Key again. A wrong
value returns nothing and leaves the device pending with its current Enrollment
Code. The first device, Recovery Key replacement and Device Revocation
all publish the verifier with the envelope they write.

While a key rotation is pending, only the replacement Recovery Key issued by the
revocation admits a Pending Device, and it yields the newest epoch. The previous
Recovery Key keeps working for devices that are already trusted until the
rotation completes, as ADR 0020 describes. It admits no new device.

A removed device's own identifier and Trusted Device Credential stay refused with
the revocation tombstone. Under a new identifier it is a Pending Device like any
other.

Each device identifier has at most one Pending Device record, and each Product
Account at most three. A record expires with its Enrollment Code and does not
count toward the Trusted Device limit, which is enforced at admission. Trusted
Devices learn of a request when they synchronize or refresh; no push is sent.

### Why

The transition of a pending rotation is sealed with the committed epoch's key,
which the removed device still holds. Any path that makes a device trusted before
authorization would hand that device the transition and let it block rotation by
never acknowledging. Keeping unauthorized devices out of the Trusted Device set
removes both problems without a per-check filter that one caller could miss.

The removed device may also know the previous Recovery Key. If that key admitted
a device during a pending rotation, the removed device could recover to the
committed epoch under a new identifier and then fetch the transition. Restricting
admission to the replacement Recovery Key closes that path.

One admission path for every account avoids a second, rarely exercised path that
applies only after a removal. The product has no users yet, so no existing
registration needs to be preserved.

### Consequences

- A person who loses every Trusted Device and holds only the previous Recovery
  Key while a rotation is pending cannot regain access. If a remaining device
  never reconnects, that rotation never completes. Deleting the Product Account
  is the only path left.
- A removed device with a live Product Sign-In can delete the Product Account's
  synchronized data. It can read none of it. In-app account deletion must stay
  available to a person with no Trusted Device.
- A device waiting for authorization cannot authorize Gmail or use the product.
- The legacy Swift client registers a second device directly as trusted. That
  stops working and the client is not adapted.
- The identifier migration in ADR 0020 has no remaining purpose. Issue #750
  removes the unseen-identifier lock, the rule that an existing Product Account
  cannot revoke until its migration is marked complete, the migration mutation
  and the registration history kept for the lock. The superseded clauses remain
  in ADR 0020 as historical context; current requirements describe authorized enrollment.

## ADR 0079: Report a Trusted Device's kind and last activity in sealed records

### Context

On 13 November 2026 the product owner approved the Trusted Devices rows of
[#2107](https://github.com/unwired-dev/product/issues/2107): each row shows the
device's kind (iPhone, iPad or Mac) and when it was last active, with the exact
time. Convex's `trustedDevices` table already keeps a platform and a `lastSeenAt`
for its own checks, but `platform` cannot tell an iPhone from an iPad, and showing
a time the backend derives from requests would make device activity readable
product data on the server.

### Decision

Each Trusted Device reports itself in a **Trusted Device Record**: a Private Sync
record sealed with the account's key ring, under the opaque identifier native code
derives from the kind `device` and the device's own Trusted Device identifier. It
holds the device identifier, a version, the kind as text (`iphone`, `ipad` or
`mac`) and when the device was last active, in milliseconds since 1970. A record
opens only under the identifier its own device determines, so a record served
under another device's identifier is ignored.

A device writes its record when it synchronizes and its record is missing, does not
open, names another kind, or is 15 minutes old or more. Reading the account's
Trusted Devices reads every record; Convex's roster still decides which devices are
listed, so a removed device's record is never shown. Nothing derives the time shown
from `lastSeenAt` or request logs.

### Consequences

The backend stores one more opaque identifier and ciphertext per device, and sees
it rewritten at most about every 15 minutes while the device is in use. A device
registered before this change, or one whose record does not open, is listed with
neither kind nor activity until it next synchronizes; no device is dropped or
approved again. A kind a newer client adds still opens and is shown with the neutral
symbol. Records of removed devices stay until the account is deleted.
