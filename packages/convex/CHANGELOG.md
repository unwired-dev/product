# @private-email/convex

## 0.1.1

### Patch Changes

- 6d21e32: Error reports for a failed operation whose error carries no JavaScript stack, such as a failed HTTP/envelope response or an asynchronous native rejection, now include the bundle coordinates where the operation was requested. They are taken only while error reporting is on and reach PostHog marked as synthetic operation call-site context, not as the throw site (#2331).
- d99aeb2: Scheduled Send stops once Product Account deletion begins: delivery claims, handoff, revalidation, release and completion fail with `PRODUCT_ACCOUNT_DELETED`, and background wakeups claim no further devices and stop retrying, when the account is missing, its data is being deleted, its sign-in was revoked for deletion, or it is tombstoned (#3333).
- 46b5c76: Error reporting delivery leases expire after 31 minutes, so a capture request
  that never settled no longer blocks the installation's later captures or report
  deletion. Deletion polling backs off from one minute to one hour, and while no
  vendor profile has appeared it stops after about a day instead of polling every
  minute forever; the deletion stays pending and status requests keep checking
  (#3334).
- f2116cb: The Gmail push webhook compares its verification token in constant time, by SHA-256 digest, and still refuses every request while no token is configured.
- c943580: The push relay registers an APNs device token only when it is 1 to 256 hexadecimal digits, and stores it lowercase, so a token can no longer change the APNs request path. A device whose wakeup APNs refuses with `400 BadDeviceToken` or `400 DeviceTokenNotForTopic` now loses its push route as it does after `410`, and a Scheduled Send wakeup whose every device token APNs rejected this way is no longer retried every minute until its deadline (#3339).
- 8de4883: A Draft delivery claim checks the Trusted Device credential before anything else, so a wrong or malformed credential, or a device of another account, gets the same `TRUSTED_DEVICE_RECONNECT_REQUIRED` refusal whether the named device is active, revoked or absent. Only a revoked device presenting its own credential still learns `TRUSTED_DEVICE_REVOKED`; a signed-out device is now told to reconnect (#3340).
- 8a06dce: The Gmail push webhook verifies Pub/Sub's OIDC bearer token: Google's signature, issuer, expiry, the `GMAIL_PUSH_AUDIENCE` audience and the `GMAIL_PUSH_SERVICE_ACCOUNT` service account. A push with any other `Authorization` header is refused. The query-string `GMAIL_PUSH_VERIFICATION_TOKEN` still admits a push without one until it is unset after the rollout (#3430).
- 9b2e9a8: A Microsoft Graph wakeup counts each claimed delivery as an attempt, so one whose delivery never reports back ends after the maximum attempts instead of being claimed again by its lease every 5 minutes (#3657).
- 0be3df6: A Gmail push verifies pending routes by reading only the routes with a pending verification, its recipient lookup reads at most 100 of the digest's verified routes, newest first, and the schema drops five indexes no function read (#3663).
- 8eb73d6: Product Account deletion removes up to 50 mail routes with their Microsoft Graph wakeup states, and up to 50 Trusted Devices with their push heartbeats, in each batch instead of one route or one device's heartbeats at a time, so an account with many mail routes is deleted within its deletion request. A failed background deletion batch now logs an allow-listed diagnostic of its cause (#3666).
- 94a8fc3: The Private Sync listing passes a caller's row, byte and end-cursor limits to Convex and returns Convex's whole page result, including `pageStatus` and `splitCursor`; without an end cursor, a non-finite page size reads one page of at most 100 payloads (#3677).
- bd50612: Every Convex function now declares its return validator. The last eight are the Error Reporting control, delivery-release, deletion-state and deletion-polling functions, the backend service-health capture, and the Apple revocation resume. Convex checks what each one returns, and callers get the same values as before (#3679).
- f942cd7: A Microsoft Graph webhook request enqueues all of its notifications for the route in one mutation instead of one per notification, and that mutation refuses more than the 100 notifications one request may carry (#3695).
- 24d5429: Scheduled Send claim revalidation is a mutation, so a pre-handoff claim that expired is never reported as still held from a cached query result (#3809, #2523).
- fd7007a: The Swift clients now share Google and Apple sign-in, mailbox consent and
  account removal with the existing credential vault. An interrupted removal
  keeps mailbox access closed until the request is settled.
  A different sign-in's deleted account can no longer clear the saved account
  during a switch, link or removal. If the saved account is deleted during linking,
  the device removes its local data when completion confirms the deletion.
  Linked deletion now checks the saved account
  even when an earlier request already completed.
- 70d9801: The Swift iPhone and iPad client keeps each window’s Inbox and composer together across size changes. Open commands, follow mail links, move messages to Spam, manage mailbox alerts and review an edited Draft before switching destinations.

  Account & Devices shows when each trusted device was last active using encrypted reports from that device. You can remove another device after signing in again and confirming a new Recovery Key.

  Set quiet hours for a Mail Profile on iPhone or iPad. New mail and reminder alerts pause during those hours while mail and badge counts keep updating.

  The Swift storage service can measure and clear downloaded mail without deleting message lists, Pins, Drafts, the Outbox or changes waiting to sync.

  Choose a default sending connection in Email Accounts or select an address for one Draft in the iPhone or iPad composer. Replies and forwards recognize aliases in To and Cc. The Swift service can verify a Microsoft or SMTP alias with a one-time code sent from the address to itself. The Outbox checks the selected alias again before sending and stops if the mailbox no longer offers it.

  Changing the default sender preserves open Drafts. If another device changes the default or moves the mailbox first, the original choice cannot overwrite that change.

  In the Swift iPhone and iPad client, add an iCloud Mail or other IMAP mailbox by entering its address and password. Known providers fill in their own servers.

  On iPad, choose Export as PDF in the reader’s More menu to save the message to Files.

  On iPhone and iPad, use Message Zoom in More to resize one formatted message or save the zoom level for this device. Settings → Reading lets you set the default zoom and choose whether wide messages fit the screen.

  In the Swift iPhone and iPad composer, type `/` at the start of a paragraph to choose a block style or attach a file. Type part of a command to narrow the list.

  The Swift client compares dates, times, amounts, numbers, links, addresses and quotes in a proposed rewrite with the selected Draft text on the device. Editing the Draft retires the suggestion, and accepting it registers one undoable edit.

  The iPhone and iPad reader shows the meeting time, organizer, location and invited mailbox above the message. Responses use the mailbox that received the invitation.

  The Swift export service can save cached mail as readable EML files with a JSON manifest. It requires confirmation that the files will be unencrypted and never requests missing mail from a server.

- 2ea71ce: Add `productSync:isRecoveryKeyReplaced`. A Trusted Device that presents its credential sends the verifier of its unconfirmed first Recovery Key and learns only whether the account's current verifier differs (#4424).
- 797733e: The Swift Mac, iPhone and iPad clients now sync message Categories, corrections and the Mail View configuration between Trusted Devices, end-to-end encrypted. The apps do not show them yet.
- 5278d2d: Show new-mail notifications in the Swift iPhone and iPad apps after the sign-in expired in the background, and for Sign in with Apple accounts after the app restarts. A device reads the encrypted settings that decide an alert with its own credential, without a sign-in.
- 974733e: A Microsoft Graph notification for a replacement subscription that is rolled back no longer blocks later wakeups of the active subscription. Rolling back delivers the wakeup for the active subscription instead.
- 0302409: Refresh dependencies to the latest compatible versions: Effect 4.1.5, Convex 1.51, jose 6.2.18, i18next 27.2 and react-i18next 18.0, parse5 8.1, the CSS parser 4.0.3 and Tiptap 3.34 in the Draft editor page. The Mac app moves to React Native macOS 0.83, with React Native 0.83.10 and React 19.2, and to WebView 14.0.1, the version iPhone and iPad use. In Effect 4.1 a request that waits for a lock can no longer take a free lock ahead of an earlier waiter, so a history backfill step in a Gmail, Microsoft or IMAP Inbox now steps aside for any Inbox request that is waiting, such as a synchronization, a change being sent or Discard Change, so a history read no longer delays them. Each tagged error class now carries a type brand, so another class with the same fields no longer type-checks as it.
- 974733e: Error report metadata accepts only the iOS and macOS platforms that send it.
- 974733e: Cancelling a Scheduled Send deletes its record once its latest due time, before or after any rescheduling, has passed, and at least a day after cancelling. A rescheduled record stored before this version is kept for up to a year instead, because its earlier due times are unknown. Until then the record refuses a repeated admission, which used to report success although nothing was scheduled.
- 974733e: Each edit of a Scheduled Send gets its own generation, so a late release of an earlier edit no longer ends a newer one.
- 974733e: A Scheduled Send whose provider handoff runs past the 24-hour deadline stays with the device that owns it, so that device can still record the outcome.
- Updated dependencies [6d21e32]
- Updated dependencies [ec16591]
- Updated dependencies [94a8fc3]
- Updated dependencies [0302409]
- Updated dependencies [974733e]
  - @private-email/contracts@0.1.1

## 0.1.0

### Minor Changes

- 3a6a227: Convex no longer serves the functions only the retired Swift prototype called:
  `productAccount.connectGmailProvider`, `listGmailProviderConnections`,
  `removeGmailProviderConnection` and `markProductSyncMaterialInitialized`, and
  `productSync.getEncryptedPayloadsForTrustedDevice`. The contracts package drops the
  `gmailProviderConnectionStatusValidator` and
  `productSyncMaterialInitializedResponseValidator` validators and their types. The
  maintained clients never called them: they register Gmail through the opaque routing
  actions, read Product Sync records one at a time or by page, and `productSync.initialize`
  records the initialized marker together with the first recovery envelope.
- 506964e: Send a Draft from the composer on iPhone, iPad and Mac. A sent Draft waits in the
  Outbox for a 10-second Undo Send Window, is claimed through Convex under an opaque
  identifier so only one Trusted Device can submit it, and is handed to Gmail
  as a formatted message with its files, inline images and reply threading. The
  Outbox shows messages waiting to send, refused ones to edit, and handed-off ones
  whose outcome is unknown, which are never sent again automatically.

  A mailbox refresh that prevents handoff keeps the message waiting to retry with
  its held claim, as does a retryable Gmail refusal such as a rate limit.

  If a mailbox changes its address, the composer keeps the Draft's chosen From
  address visible and asks for the mailbox to be chosen again. Queued messages
  stop before Gmail handoff if their chosen sender is no longer available.

  The composer is read-only while Send is pending and becomes editable again if
  admission is refused. Send dismisses any open translation or writing-help preview
  and prevents new requests while admission is pending.

- bdfe97d: Convex no longer serves two more functions no maintained client calls:
  `productAccountDeletion.deleteProductAccount`, the retired Swift prototype's
  deletion action, and `productAccount.renameTrustedDevice`. Hosts delete a Product
  Account through `POST /product-account/delete`, which first verifies a recent
  Product Sign-In.
- 6ee2629: Removing a Trusted Device now seals the new key epoch separately to each remaining Trusted Device's own encryption key and to a replacement Recovery Key. Nothing the removed device held opens it, not its keys, earlier rings, enrollment secrets or earlier Recovery Keys. Each device binds a long-lived encryption key when it creates the account's keys, confirms admission or first unlocks with the Recovery Key. A bound key is never replaced, and a device that loses its key enrolls again as a new device.

  On iPhone, iPad and Mac, **Remove** now shows the replacement Recovery Key first and asks for its last four characters. Cancelling changes nothing. Confirming removes the device, activates the new epoch and makes the replacement Recovery Key current, all at once, after a recent sign-in. If the account changed meanwhile, a fresh key is shown to save and confirm again. A lost reply keeps the proposal on screen, and confirming again never removes twice.

  Remaining devices no longer have to adopt a removal before it completes. A device that was offline adopts the newest keys directly when it reconnects, without the Recovery Key. Writes sealed at an earlier epoch are refused and sealed again after adopting the new one. The previous Recovery Key stops admitting devices as soon as a removal activates.

  Losing a device encryption key preserves an unconfirmed Recovery Key or unanswered removal until it is settled. Ordinary private sync and enrollment decisions remain unavailable until the installation enrolls again.

- 8d15586: Every device after a Product Account's first now signs in as a Pending Device and joins only when an existing Trusted Device approves its Enrollment Code or the Recovery Key unlocks it. Signing in alone gives a new device no account data, Product Sync, push routing or Gmail authorization. The iPhone, iPad and Mac apps show an enrollment gate instead of "This device cannot join". The gate shows the code with **Check for approval**, offers **Use your Recovery Key**, explains why approval is needed, and allows signing out or deleting the account. A device becomes trusted only after it stores the authorized keys and confirms them.

  After a device removal, new devices can join again. The removed device's own identifier stays refused, and under a new identifier it waits like any other device. While the removal's key rotation is pending, only the replacement Recovery Key admits a new device. Convex now publishes a Recovery Key verifier with each recovery envelope, and the unseen-identifier lock and its identifier migration are removed. Pending Devices are limited to one per installation and three per account, and each ends with its Enrollment Code.

  Convex also removes the Product Sync reads that needed only a Product Sign-In; all Product Sync reads now require a Trusted Device proof. The legacy Swift client can no longer add a second device.

- 84a6f8d: Add Sign in with Apple as a Product Sign-In choice on iPhone, iPad and Mac, continuing into the separate, resumable Gmail authorization. Keep Apple relay addresses as contact information only, never link identities by email, and accept the replacement hosts' bundle IDs as Apple audiences in Convex.
- 59aec8b: Bind Product Account, Product Sync, and push-relay requests to device-only Trusted Device credentials.
- 754cb3d: Delete Product Accounts immediately after Apple authorization revocation and purge account-owned backend and reachable-device data.
- 4838390: Add encrypted Product Sync payload contracts and backend storage primitives for Recovery Key-based E2EE sync.
- dfab40f: Add Google Product Sign-In and separate, resumable device-local Gmail authorization in both native hosts. Validate Gmail grants before connection, retain accounts after interrupted consent, and keep Google refresh credentials off the backend.
- 7c38123: Link Google and Apple as verified alternate sign-ins for one Product Account. Linking reverifies the current sign-in, issues a short-lived single-use ticket bound to the Trusted Device, and completes only after the other identity signs in recently. It never merges accounts, matches by email or turns a Gmail mailbox into a sign-in. Either provider then opens the same account, and `productAccount:connect` reports its Sign-In Providers and rejects reconnects that would reach another account.
- cd85233: Add Account & Devices management with Trusted Device naming and opaque Recovery Key replacement.
- 4767b92: Allow one trusted device to connect, operate, and independently remove multiple Gmail mailbox identities.
- 7048de3: Initialize End-to-End Encrypted Product Sync for a new Product Account. The first Trusted Device creates device-held keys, publishes a Recovery Key envelope through the new `productSync:initialize` mutation, and presents the Recovery Key until its final group is confirmed. Initialization succeeds only for an account with no key material, so a device without local keys for an existing account enters enrollment instead of replacing them. The authorized Gmail mailbox descriptor round-trips as an encrypted record bound to its account, identifier, key epoch and schema.
- cb7297b: Add Apple-first Product Account sign-in with trusted device registration and shared connect response contracts.
- 34651eb: Remove another Trusted Device from the iPhone, iPad and Mac apps. Removal asks for a fresh sign-in and rotates the Product Sync keys, and it replaces the Recovery Key. Remaining devices adopt the new keys. A removed device deletes its account data and credentials when it next connects, including after an Apple relaunch. Saved-account operations check removal before opening sign-in, linking or Recovery Key prompts, so cancelling a prompt cannot retain a removed device's keys or credentials.

  Retrying a removal whose reply was lost shows its adopted replacement Recovery Key. A completion notice applies only to that earlier target; choosing another device preserves the key without claiming that device was removed. Confirm the key before starting another removal.

- 1bb24aa: Schedule Gmail delivery from the originating trusted device with an encrypted payload commitment, opaque background wake, ordinary Undo Send, and 24-hour Needs Attention deadline.
- 2d82cf4: Sign out of the current device, or permanently delete the Product Account, from the iPhone, iPad and Mac apps. Each action is confirmed first. Sign-out unregisters the device and its push routes, then removes the account's keys, credentials and session data from the device. Deletion asks for a fresh sign-in: with Apple whenever Sign in with Apple opens the account, so its authorization is revoked, and otherwise with Google. Convex adds a recently authenticated `POST /product-account/delete` route, so Google-only accounts can be deleted. Other devices purge a deleted account when they next reach Convex. Mail in Gmail is never deleted.

  Save and confirm an offered Recovery Key before signing out. Interrupted removals stay paused across relaunch and can be retried; acknowledged local cleanup finishes before provider authentication.

  A definite refusal of the first deletion attempt keeps the account usable. Refused retries of an unanswered deletion stay pending until confirmed. If this device learns that Apple also opens the account, its next deletion attempt uses Apple.

- 6f28fe0: A new device of an existing Product Account asks a Trusted Device for approval and
  shows a one-time Enrollment Code. The trusted device seals the account's Product
  Sync keys to that device with HPKE, using the code as the pre-shared key. Convex
  stores only the request and the sealed approval through the new
  `productSyncEnrollment` functions. It refuses replayed, expired, declined,
  superseded, revoked and mismatched approvals without touching account keys. The
  approved device reads the synchronized mailbox list while Gmail still needs its own
  authorization.

### Patch Changes

- b9f0c48: Clients that cannot keep Mail Profiles apart are now fenced out before any Profile is
  published. Each device declares its Mail Profile capability. Convex refuses an account's
  first Profile record while a Trusted Device has not declared it. Once the account holds
  Profile records, it serves Private Sync only to clients that present the capability, so
  older builds must upgrade. Creating, renaming, removing or moving into a Profile now
  reports why it was refused: an upgrade is required, the Profile still owns a connection,
  or another device changed it first.
  An unpublished Profile removed while fenced stays removed when its delayed publication
  arrives empty. If it gains live or unknown ownership first, the stale removal is
  cancelled and the Profile returns without moving its connections into Default.
- f2d35d2: Deleting a Product Account no longer leaves the device stuck on **Confirm account
  deletion** when Apple refuses the deletion's authorization. Convex now answers that
  refusal as an aborted deletion that kept the account, instead of an unknown server
  failure, and the device returns to the account, saying nothing was deleted, even
  after an earlier attempt whose reply was lost.
- 1ccb9af: Keep Draft Discard and divergent edits safe across interrupted publication and updates,
  concurrent local stores and relaunch. Log failed automatic synchronization passes
  and distinguish deleted-record conflicts from transport failures.
  Automatic app lifecycle requests use the shared `syncInBackground` action;
  explicit `sync` callers continue to receive unexpected rejections.
  Mac windows share one Draft lifecycle subscription so each app transition starts
  one synchronization pass for their shared store.
- 09cb771: Accept Gmail push notifications with safe numeric history IDs and normalize them to exact strings for watch verification.
- 7fd6bca: Harden the Convex backend. Product Account deletion recovery now logs an allow-listed diagnostic before it aborts on a configuration failure or an unexpected defect. Exact encrypted Product Sync reads accept at most 100 identifiers. Identity token segments and Gmail push data are decoded with Effect Schema. The Gmail push HTTP action enqueues wakeups directly instead of calling another action in the same runtime. The unused `deliverGmailWakeups` path, which skipped recipient revalidation, is removed.
- 344da8a: Sign the APNs provider token and the Apple client secret, and verify Apple and Google
  identity tokens, with `jose` instead of hand-written JWT code. An Apple identity token
  that has expired or names another issuer now ends account deletion with "Apple
  authorization exchange failed" instead of "Recent authentication must match the
  Product Account"; a token for another identity or client keeps the latter message.
- ac97a50: Mail sent after relaunching the app with a Sign in with Apple account no longer
  stays in the Outbox on "Waiting to send". The delivery claim is now proven by the
  Trusted Device's own credential instead of a Product Sign-In, which Sign in with
  Apple cannot renew without asking. Builds from before this change keep sending
  when they hold a device credential.
- da83d19: Align the workspace Convex SDK version with the generated Convex 1.41 guidance.
- 59aec8b: Authenticate every Product Account deletion retry with its Trusted Device proof.
- ab47b46: Add offline Mail Profile drafts, reviewed duplication, atomic connection transfer, and guarded
  Profile deletion.
- 4c6fd0b: Allow an eligible trusted device to claim a due Gmail Scheduled Send and durably fence provider handoff.
- 0f3566e: Enable Microsoft Graph actions, idempotent sending, authoritative delta reconciliation, and
  renewable race-safe mailbox-wide privacy-preserving push wake-ups.
- 33c3e07: Remove obsolete unconditional Product Sync payload mutations after all domains adopted the typed encrypted record boundary.
- 20d1137: Drop Convex indexes that duplicate the prefix of a wider index, pass explicit table names to document reads and writes, and read deployment environment through the generated `env` export.
- 18ae953: Add shared cross-boundary health contract and wire the Convex health action to its return validator.
- 4dc032e: Decode untrusted Convex input (HTTP bodies, identity tokens, provider key sets and responses, and APNs response headers) with Effect Schema, keeping the same responses and errors for malformed input.
- 3e7f1a7: Delete Apple-registered Product Accounts using the configured Apple client that issued the authorization, and stop accepting Apple tokens when neither APPLE_BUNDLE_ID nor APPLE_PRODUCT_CLIENT_IDS is configured.
- d4bc7ee: Fix Google and Apple sign-in linking rejecting fresh identities when Convex omits the reserved JWT issue-time claim. Validate freshness from the gateway-authenticated bearer token in HTTP actions, retain internal ownership transactions, and explain that the current provider is verified before the provider being linked. Rebuild the native hosts with the matching backend deployment.

  Load local host configuration for Mac native builds, use the active Ruby gem executables, and generate automatically signed Apple Development projects. Preserve Google SDK diagnostics in the private native log.

- 627c292: Polish Thread reader alignment, Message Category controls and User Override failure visibility, Catalyst subject presentation, and move Recovery Key material replacement behind a recently authenticated HTTP endpoint.
- a426f0a: Add installation-local, opt-in error reporting with safe exception details and bounded breadcrumbs, consent revocation, and verified remote deletion. Native crash collection remains disabled pending platform qualification.
- 88bbcdc: Ignore unverified Gmail routes when deciding whether to stop a mailbox watch.
- 3507b10: Update the backend dependency toolchain and defer Gmail push proof cleanup into bounded Convex mutations.
- 80be581: Add per-device Gmail provider connection status metadata while keeping provider OAuth tokens device-held.
- e63b709: Require a verified Google mailbox identity before activating Gmail push routing.
- 88bbcdc: Add trusted-device APNs registration and a Gmail Minimal Push Metadata relay without storing provider credentials or mail content.
- b157c20: Manage Gmail Scheduled Sends from any compatible trusted device before provider handoff.
- 2e2a5ca: Import legacy signed-out Trusted Device identifiers before enforcing the account-wide revocation lock.
- 1e76216: Keep signed-out Trusted Devices owner-revocable across unregister races.
- a8dd542: Paginate encrypted Product Sync payload listing, keep legacy no-args listing calls compatible during rollout, track explicit Product Sync material initialization for connected Product Accounts, and cap sync listing pages server-side.
- 9612f48: Moves the Convex backend, the shared mail core and the iPhone, iPad and Mac apps from the Effect 4.0.0-rc.118 release candidate to the stable Effect 4.0.0 release. No user-visible behavior changes.
- 35850fa: Reject Product Sync record writes and the initialized marker until the account's recovery envelope exists. The legacy recovery-material route commits the initialized marker with a first envelope and answers `409` instead of creating key material for an account whose marker or records predate a missing envelope.
- 88bbcdc: Keep Gmail wakeup delivery and mailbox watches active for valid device routes.
- bd33345: Retire singular Gmail state, scope every mailbox path by connection, and route Gmail push through backend-only opaque HMAC digests.
- 5b6f0a1: Fix Trusted Device revocation, which always failed against a real Convex deployment. Recent authentication now comes from the bearer token's `iat` on `POST /trusted-devices/revoke`, and the ownership-changing mutation is internal. The former public `productAccount:revokeTrustedDevice` mutation is retired. Key rotation accepts the replacement's schema 3 recovery envelope and keeps rejecting prototype schemas 1 and 2. Every bearer-authenticated HTTP route, including sign-in links and recovery material, now answers `401` instead of failing when the token is missing or invalid.
- b628271: Revoke Trusted Devices with immediate API and push fencing, fail-closed provider setup,
  structured reconnect purge signaling, foreground token refresh, and concurrency-safe acknowledged
  Product Sync key rotation.
- cd164eb: Run the Apple, Google and APNs actions as Effect programs with tagged retryable and terminal failures, keeping the same responses, errors and retry persistence. APNs failure logs now carry only the status and a documented rejection reason. A Gmail identity token with a malformed signature segment now fails with the ownership proof rejection instead of a raw decoding error.
- 7a12e05: Add optimistic writes and paginated prefix reads for conflict-safe, bounded learning-signal payloads.
- db5ed32: Reconcile stale device push routes after failed authenticated unregistration without retaining obsolete identity tokens.
- 75873d1: Supersede active Product Sync key rotations with a fresh epoch before revoking another Trusted Device.
- 2d09eb1: Declare optional deployment environment settings for Convex code generation. The
  generated `env` export now exposes readonly, declared keys instead of an arbitrary
  string-keyed record, while preserving existing missing-configuration handling.
- a93506a: Use deployable Convex index identifiers for Gmail connection routing.
- Updated dependencies [b9f0c48]
- Updated dependencies [860369c]
- Updated dependencies [f2d35d2]
- Updated dependencies [3a6a227]
- Updated dependencies [1ccb9af]
- Updated dependencies [0548a1a]
- Updated dependencies [6ee2629]
- Updated dependencies [8d15586]
- Updated dependencies [da83d19]
- Updated dependencies [59aec8b]
- Updated dependencies [18ae953]
- Updated dependencies [754cb3d]
- Updated dependencies [4838390]
- Updated dependencies [a426f0a]
- Updated dependencies [80be581]
- Updated dependencies [88bbcdc]
- Updated dependencies [7c38123]
- Updated dependencies [cd85233]
- Updated dependencies [7048de3]
- Updated dependencies [cb7297b]
- Updated dependencies [a8dd542]
- Updated dependencies [6f28fe0]
  - @private-email/contracts@0.1.0
