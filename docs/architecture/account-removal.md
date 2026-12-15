# Account removal: architecture notes

Architecture notes for [the operational guide](../account-removal.md).

## Identity and backend cleanup

Issue #603 uses the existing durable deletion pipeline with a recently authenticated
HTTP entry point for Google-only accounts. The route checks the validated bearer
identity and a five-minute issue-time bound before calling an internal action.
Initial deletion retains the caller's Trusted Device or Pending Device proof. An account opened by Apple requires
Apple's single-use authorization code and client binding, regardless of its original
provider. Revocation finishes before irreversible data deletion; Google mailbox
authorization is never revoked by this operation. These boundaries apply
[ADR 0021](../adr/accounts.md#adr-0021-delete-product-accounts-immediately) and
[ADR 0061](../adr/accounts.md#adr-0061-separate-product-identity-from-registration-mailbox-authorization).

The Google-only request starts directly in `deleting-data` and schedules its
continuation in the same transaction. Existing requests in that phase have already
passed authorization and fence all ordinary account access. Scheduled Delivery
Authorization and Scheduled Send wakeups act without a Product Sign-In, so they
check the same fence by Product Account (#3333). A recent authenticated
identity owning such a request may resume without a surviving device row;
bounded cleanup removes those rows before completion. Initial requests and
revocation-pending work still verify the device proof. Linked identities receive
their own identity tombstones before their links are drained.

When deletion uses a different provider from the saved sign-in, the vault sends
the same `expectedProductAccountId` constraint as [reconnect](linked-sign-in.md).
Convex resolves the authenticated identity first and compares the saved ID with
its account or tombstone before starting or resuming deletion. A mismatch returns 403. Only a matching request receives its `productAccountId` back with `deleted`.
The vault requires that acknowledgement before local cleanup. Deploy the route
before releasing the clients. An older response without the ID leaves removal
pending for a retry. Requests without the constraint keep their original response.

[ADR 0066](../adr/devices.md#adr-0066-admit-devices-only-through-authorized-enrollment)'s
Pending Device deletion is implemented in #750. An expired pending record may
still prove initial deletion if it remains stored. Before an initial local attempt,
the client checks the pending proof and reconnects only to renew a record removed
by expiry cleanup or an invalid credential, then records intent. An existing
expired proof remains sufficient, even when the Pending Device limit would block
renewal. A retry of unanswered deletion never reconnects.

## Local interruption and key safety

`SavedRegistration.accountRemoval` records requested removal before remote work.
An unanswered request retains its account locator and data, clears in-memory
authorization on restore, and offers only that removal's retry through the bridge.
It cannot reconnect a potentially unregistered installation. The pending status
crosses the bridge as presentation metadata, without keys or provider credentials.

Definite HTTP refusals (401, 400, unstructured 403, unavailable Pending Device proof
and Apple-required 409) clear
intent only when this attempt created it. They establish that this request did not
start deletion, not that an earlier unanswered request did nothing. A refused
retry preserves pending deletion and reports an uncertain outcome. Structured
revocation and deletion rejections still purge. An Apple-required refusal also
adds Apple to the saved provider list, so the next deletion signs in through Apple
even when this device had not observed the link.

An Apple authorization refusal settles earlier uncertainty only after Convex
successfully aborts the owning revocation-pending attempt. The internal action
then carries `PRODUCT_ACCOUNT_DELETION_ABORTED` in `ConvexError.data` to the HTTP
route, which returns 403. A superseded attempt cannot establish that the account
was kept; abort rejects it, preserving the client's pending removal instead.

`purge` durably records acknowledgement before attempting dependent Keychain
removals, attempts every known account item, and deletes registration last. A crash
or failed dependent removal therefore leaves a locator and acknowledged cleanup
state that restore processes before provider work. The purge path also owns
revocation and deleted-account rejection, retaining their distinct notices.

Sign-out renews Google silently or Apple interactively, matches the saved identity,
reconciles rotation and retains unconfirmed setup Recovery Keys. An unanswered
submitted removal proposal also blocks sign-out until its outcome and ring are
durably reconciled; an absent receipt cannot prove that an in-flight request failed.
The former held-key comparison and matching-pending-epoch exception are superseded
for the replacement by
[ADR 0070](../adr/revocation.md#adr-0070-seal-key-rotations-to-each-remaining-trusted-device):
rotation and recovery activate together after pre-activation key confirmation.
This preserves the other backup guards in
[ADR 0001](../adr/product-sync.md#adr-0001-end-to-end-encrypted-product-sync) and
[ADR 0020](../adr/revocation.md#adr-0020-revoke-devices-with-product-sync-key-rotation).

Remote deletion is learned through authenticated account rejection. A Google
restore reconnects; Apple relaunch checks its provider grant and learns deletion
on its next interactive sign-in or authenticated backend operation. No public
account-ID tombstone oracle or retained device credentials are added. Offline or
compromised copies remain outside remote-erasure guarantees. The synthetic Inbox
fixture has no Product Account ownership; the Gmail mailbox cache joins the purge boundary in #604. Future Drafts must
join it too.

## Evidence

[The operational guide](../account-removal.md#deterministic-evidence) records the
suite paths and distinguishes real Keychain/CryptoKit with synthetic backend
boundaries from packaged mock journeys and protected provider qualification.
