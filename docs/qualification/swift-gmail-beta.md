# Signed Gmail beta checklist

Use this checklist for [#4282](https://github.com/unwired-dev/product/issues/4282)
on **each physical iPhone, iPad and Mac**. Run one host at a time. Keep
[package replay, hosted tests and signed pilot results](../architecture/swift-client-architecture.md#gmail-beta-qualification)
separate. A passing storage probe cannot certify a signed app or Gmail.

## Prepare the protected run

1. Choose a revision with interactive registration, Inbox, composer and Send
   on the target host. Check [mobile](https://github.com/unwired-dev/product/issues/4290)
   and [Mac](https://github.com/unwired-dev/product/issues/4291) integration.
   A callback-only window or a synthetic Inbox blocks this run. Record the
   missing route and stop on that host.
2. Follow the [dedicated account procedure](../gmail-provider-test-tenant.md#human-provisioning-procedure).
   Verify the External test clients, signed redirects, isolated development
   deployment and four scopes for the Swift targets. The maintained-client
   attestation alone does not establish that match. Use only protected test
   identities, synthetic mail and distinct controlled To, Cc and Bcc destinations.
   Keep the sending mailbox quiet during reconciliation.
3. In the protected checkout, set `UNWIRED_GOOGLE_CLIENT_ID` for the target
   and `UNWIRED_CONVEX_URL` for the test deployment. Leave the optional push
   topic unset. From the repository root run the following for each target,
   regenerating when the client changes.

   ```sh
   git rev-parse HEAD
   shasum -a 256 pnpm-lock.yaml
   mise exec -- pnpm install --frozen-lockfile
   mise exec -- ruby apps/apple/create-project.rb --registration
   open apps/apple/UnwiredMail.xcodeproj
   ```

   In Xcode select **UnwiredMobile** or **UnwiredMac**, the physical
   destination, Debug and the approved development team and profile. Verify
   the bundle ID, reversed client URL scheme and entitlements. Run with the
   debugger attached, without mock launch arguments or logging breakpoints.
   Use an isolated installation and keep another Trusted Device available.
   Keep the debugger's variable view and all mail inside the protected
   environment. Track local attempts at `vault.claim` and `vault.submit`.
   Check confirmed ownership on the isolated deployment. For upload starts,
   break at `task.resume()` in [BoundedResponse.data](../../native/private-inbox/Sources/PrivateInbox/GmailMailbox.swift)
   after the permission check. Count only POST tasks for
   `/upload/gmail/v1/users/me/messages/send` that you let resume, including
   on relaunch. Check acceptance and actual copies in Gmail separately.

## Exercise each host

- [ ] **Registration and recovery.** Run the [protected OAuth cases](../google-registration.md#protected-real-oauth-qualification)
      including cancellation, declined consent, stale callbacks, grant loss
      and renewal after relaunch. Check that sign-in alone on a later device
      cannot open mail. Approve on a Trusted Device and repeat with Recovery
      Key recovery on a fresh installation. Verify encrypted restore, mailbox
      authorization and Profile ownership. Lock and unlock the device. Check
      protected-data denial on mobile and signed Keychain access on Mac.
- [ ] **Arrival and Archive.** Follow the [protected Gmail cases](../gmail-inbox.md#protected-gmail-qualification).
      Deliver a fresh message after initial sync. Find it by search, open its
      previously uncached body and download its attachment. Quit and reopen
      offline. Check cached text and file metadata. Reconnect to verify the
      mailbox, then disconnect with the Inbox open and Archive. Quit and
      relaunch offline, verify one pending change, reconnect and refresh twice.
      Check Gmail has removed Inbox once and another launch keeps it removed.
- [ ] **Compose and Undo.** Enter distinct To, Cc and Bcc recipients, rich
      text, a final edit and a known binary attachment. Send and Undo within
      ten seconds. Verify the restored Draft and file, zero claims and no
      recipient or Sent copy after the original deadline. Send a fresh case
      offline and verify that no upload precedes a confirmed Convex claim
      from the originating device. Check delivery after reconnect.

## Interrupt separate attempts

Use a fresh Draft for each interruption. For the autosave case, wait for
attachment import to finish before enabling the breakpoint. Make the final
edit, then wait for its checkpoint. Earlier checkpoints can contain only an
importing placeholder.

Use **Stop** in Xcode at the indicated source breakpoint. Disable that
breakpoint and run the same installation twice without reinstalling, clearing
storage or pressing Send again. Check both launches and the protected provider
state. Mark a missed breakpoint as untested.

| Stop point                                                                                                                                                                                                          | Required result                                                                                                               |
| ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------- |
| [DraftSession.writeCheckpoint](../../native/mail-client/Sources/MailEngine/Composition/DraftSession.swift) immediately after the journal write returns, before Save                                                 | Recover the checkpoint, including the latest durable edit and attachment. No submission.                                      |
| [OutboxProcessor.deliver](../../native/mail-client/Sources/MailEngine/Delivery/OutboxProcessor.swift) on the call to `vault.claim`, then in a separate run at `var held = entry` before storing the positive answer | The originating device recovers the claim. Another device cannot send. At most one upload, with delivery once access returns. |
| [OutboxProcessor.handOff](../../native/mail-client/Sources/MailEngine/Delivery/OutboxProcessor.swift) at `vault.submit` after saving the sending state, before the call                                             | With no matching Sent copy, delivery stays unknown. No automatic resend.                                                      |
| Same function at `let answer = DeliveryAnswer` after Gmail accepts the upload, before recording the result                                                                                                          | Reconcile against one matching Sent copy. No second upload or duplicate receipt on either launch.                             |

- [ ] **Revocation.** On a separate attempt pause at `entry = held` in
      `deliver`, after saving the claim. Revoke the sender from the other Trusted
      Device, confirm revocation, then continue execution. Verify no upload
      and no recipient or Sent copy. Re-enroll before any further sends.
- [ ] **Recipient and Sent checks.** For each delivered case inspect **Show
      original** in the protected mailboxes. Only intended recipients receive
      one copy each. To and Cc copies must not expose Bcc. Compare the decoded
      plain and HTML alternatives and final edit. Compare the downloaded
      attachment with the original using `cmp` inside the protected environment.
      Verify one Sent message and compare its outer MIME boundary locally with
      the boundary in the frozen message's first segment at `vault.submit`.
      [Reconciliation](../../native/mail-client/Sources/MailEngine/Delivery/DeliveryReconciler.swift)
      examines the newest 20 Sent messages. Missing or conflicting evidence
      must leave the outcome unknown without automatic resubmission.

## Report and clean up

Record one row per host and case on [#4282](https://github.com/unwired-dev/product/issues/4282).
Include UTC date, revision, lockfile hash, host class, OS, Xcode, signing mode,
case, pass/fail/blocked, local attempts, confirmed claims, upload starts,
actual delivery counts, MIME and byte comparison results, Sent count and both
relaunch outcomes.
Use only applicable fields. Keep identifiers, addresses, headers, boundaries,
content, keys, credentials, debugger output and screenshots out of evidence.
Clean up only this run's test messages, downloads and grants inside the
protected environment. Any safety failure blocks sign-off. Leave skipped or
blocked cases open.
