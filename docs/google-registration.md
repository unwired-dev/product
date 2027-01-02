# Google registration and Gmail consent

Setup, coding rules, validation and observable requirements remain in this file.
Architecture notes live in the separate [architecture companion](architecture/google-registration.md).

## Launch first-connection requirement

At the [power-user launch](product/power-user-launch.md#first-mailbox-after-product-sign-in),
Google Product Sign-In and device admission lead to a Mail Provider choice.
The sign-in mailbox may be suggested for Gmail, but the person can instead choose
iCloud Mail, Fastmail, manual IMAP/SMTP or Microsoft mail without granting Gmail
access. A Google Product identity without Gmail can therefore complete setup
with another Mail Provider. Microsoft mailbox authorization does not add a
Microsoft Product Sign-In.

Cancelling, declining or failing mailbox setup retains the Product Account and
offers retry or another provider, including after relaunch. Open an Inbox only
after the selected provider's connection is verified and setup is complete;
Gmail verification is required only for a Gmail connection. Adding another
mailbox offers the same provider choices and preserves existing connections on
failure or cancellation. These are launch requirements; the implementation and
evidence below describe the current Gmail path.

## Current Gmail implementation

[#596](https://github.com/unwired-dev/product/issues/596) adds the replacement
registration path to both native hosts. Until launch has read the saved registration,
the app shows Welcome's seal on its deep background with **Opening your mail…**, so an
installation with a Product Account never shows Welcome first
([#1070](https://github.com/unwired-dev/product/issues/1070)). The seal breathes unless
Reduce Motion is on, and the status line fades in after 0.6 seconds.
Signed out, the app opens on Welcome; its **Continue** leads to Sign In with
**Sign in with Apple** and **Sign in with Google**, and iPhone returns to Welcome with **Back**. A removed-device or deleted-account
notice opens Sign In directly with that notice. Product Sign-In creates or reconnects the
Product Account through Convex and then offers the first mailbox: the **Gmail** row
with the original account, **Choose Another Google Mailbox**, **Microsoft 365 and
Outlook** when configured for this build ([Microsoft mail](microsoft-mail.md)), or an
[IMAP mailbox](imap-mailboxes.md). Sign-in alone starts no mailbox authorization;
saved mailboxes that all need authorization again are authorized again right after
sign-in. Cancelled or declined Gmail consent and Google identities without
Gmail retain the Product Account, and both Gmail actions retry. Once a mailbox is
connected, Settings' **Email Accounts** adds others (**Add Account…** on iPhone and iPad); see
[Gmail mailboxes](gmail-inbox.md#gmail-mailboxes). A failed or cancelled addition
keeps every connected mailbox connected. Adding a mailbox does not link its Google
identity as another Product Sign-In; only [explicit linking](linked-sign-in.md) does.

Production builds open onboarding. Explicit `open-read-relaunch` and
`mail-unavailable` builds retain the synthetic Inbox preview. Once the mailbox is
connected and setup needs nothing more, the [Gmail Inbox](gmail-inbox.md) opens and
synchronizes it. A known network outage can open the last verified mailbox's
saved Inbox with a retry notice, while provider access stays closed until
verification succeeds. Rejected grants and unknown verification errors retain
resumable account setup. No synthetic message is presented as mail from the connected account.
[Apple registration](apple-registration.md) offers the other Product Sign-In and
the same mailbox choice.

## Native credentials and verification

The Gmail session requests `https://www.googleapis.com/auth/gmail.modify`. An identity token, a matching address or a cached receipt cannot
substitute for verified granted scope and Gmail mailbox access. Restoring a mailbox refreshes its credential and
rechecks Gmail access. Failed verification returns to pending setup.

JavaScript receives only account/connection status, opaque IDs and the mailbox
address. Refresh credentials and Gmail access tokens never enter JavaScript or
Convex. Convex receives identity JWTs and trusted-device proofs for Product Sign-In
and push registration; identity JWTs can contain Google profile claims, including
email. The [production disclosure](#google-user-data-disclosure) covers backend
metadata and encrypted Private Sync data.

## Where the registration flow runs

Both hosts share the TypeScript registration flow in `packages/mail-core`. It
owns restoring and resuming setup, Product Sign-In, switching and linking sign-ins,
mailbox authorization sequencing, sign-out and deletion sequencing, and the statuses
shown to the person. The hosts only wire native adapters. Every native result is
Schema-decoded and malformed replies fail closed against the shared Convex
contracts. Host-facing rejection codes and fixed texts are unchanged.

The native vault owns Google and Apple SDKs, device-only credentials and storage,
and backend calls that carry credentials. Tokens, credentials, installation
identifiers and provider subjects never enter TypeScript. Native stores every
issued device credential before returning its non-secret receipt. A reconnect
must open the retained Product Account. The flow also sequences
[Private Sync](private-product-sync.md#initialization-and-relaunch) initialization,
mailbox descriptor synchronization, device enrollment, Recovery Key recovery, key
rotation adoption and Device Revocation, and derives the Private Sync status it
shows. Native code keeps every key operation behind purpose-named steps.

Offline restore retains the Product Account and opens a previously verified
mailbox's saved Inbox when available. Without one, it reports mailbox setup as
unavailable. The vault refuses to open a saved registration for another
deployment or Google client, or one with an unsupported version. Sign-in buttons
can still appear after restore fails. The vault preserves the record and prevents
a new sign-in from replacing it.

Interruption after identity authorization can resume the same subject and installation ID. Pending setup offers
interactive sign-in again when the saved account cannot be verified or authorization
is interrupted. Cancelling Product Sign-In returns to the previous status without
an error; other native failures reject with their registration code and are logged
without credentials. A launch while the device is locked cannot read the saved
registration from Keychain: the bridge rejects with `locked`, both hosts show a
locked state instead of onboarding, and the shared store recovers quietly. Every
activation retries restore, as the Inbox does, including for an unlocked account.
An activation during a pending registration operation is retained until that
operation finishes. Unchanged restored state keeps setup and linking feedback;
changed verification results replace the previous status. Retry cannot replace
an existing Product identity with a different subject. Product Accounts remain
identified by verified issuer and subject, never by matching email. No existing
backend rows, Inbox files or Private Sync keys are reset or regenerated. A new
Product Account then [initializes Private Sync](private-product-sync.md). The device
that wins initialization presents the Recovery Key; another device of that account
[waits for approval](private-product-sync.md#approving-a-new-device) from a Trusted Device
or [unlocks with the Recovery Key](private-product-sync.md#recovering-with-the-recovery-key).

## Configure the hosts

Create a native OAuth client for the hosts' shared bundle ID `dev.unwired.mail`
in the protected Google project. Both hosts use Google's iOS/macOS SDK configuration,
including the reversed client-ID URL scheme. Enable the Gmail and Google Calendar APIs and review the
consent screen's restricted scope and test-user configuration. Do not provide a
web client secret or send provider refresh credentials to Convex.

Set `UNWIRED_GOOGLE_CLIENT_ID` and `UNWIRED_CONVEX_URL` when generating each host.
They are public configuration, embedded in that host's Info.plist. Mobile's config
plugin also installs GoogleSignIn and adds the SDK URL handler. Mac's generator
adds its URL event handler, native bridge and plist entries. Set
`GOOGLE_PRODUCT_CLIENT_IDS` on the Convex deployment to the comma-separated native
client IDs, then deploy the auth configuration. An empty list adds no Google
provider and leaves the existing Apple provider intact. Every Google audience
must be explicit; there is no audience-free JWT provider.

```sh
UNWIRED_GOOGLE_CLIENT_ID='<native client ID>' \
UNWIRED_CONVEX_URL='https://<deployment>.convex.cloud' \
mise exec -- bun run --cwd apps/mobile native:generate --no-install
(cd apps/mobile/ios && pod install)
```

Use the corresponding environment values with
`bun run --cwd apps/macos native:build Testing` under the
[Mac signing prerequisites](macos-client.md#build-and-run).

[Push wakes](gmail-inbox.md#push-wake-routes) need three more settings. Set
`UNWIRED_GMAIL_PUBSUB_TOPIC` to the fully qualified Cloud Pub/Sub topic, such as
`projects/<project>/topics/gmail-push`, when generating each host. Grant
`gmail-api-push@system.gserviceaccount.com` permission to publish to it, and push
its subscription to `https://<deployment>.convex.site/gmail/push` with
[authentication](#authenticated-gmail-push): set the deployment's
`GMAIL_PUSH_SERVICE_ACCOUNT` and `GMAIL_PUSH_AUDIENCE`. The deployment's
`GMAIL_OAUTH_CLIENT_ID` must be the native client ID, because the relay verifies
each mailbox's identity token for that audience. The deployment also needs its
`GMAIL_ROUTING_*` keys and `APNS_*` credentials, with `APNS_TOPIC` set to
`dev.unwired.mail`. Without a topic, a development host registers no route and
synchronizes on its schedule alone; [TestFlight uploads](testflight.md) refuse to
run without one.
Do not commit configured deployment values or credentials. App Check enforcement,
App Store disclosures and distribution entitlements remain protected release
qualifications; Google's audience and verification follow
[production authorization](#production-authorization).

On Mac, real sign-in requires development signing and a matching provisioning
profile even in Debug. An ad-hoc build can show onboarding but Google's SDK cannot
store its credential. Its `com.google.GIDSignIn` error code `-2` identifies this
Keychain failure. The native adapter retains the SDK error for the private OS log;
JavaScript still receives only the stable registration failure code.

### Authenticated Gmail push

Pub/Sub signs each push with a Google OIDC token in its `Authorization` header.
The relay accepts a push only when Google's current keys verify that token's
signature, its issuer is Google, it has not expired, its audience is
`GMAIL_PUSH_AUDIENCE` and its verified `email` is `GMAIL_PUSH_SERVICE_ACCOUNT`.
Any other `Authorization` header is refused, as is every push with one while
either setting is missing.

Deployments that still push to `/gmail/push?token=<token>` move off that shared
token without losing deliveries:

1. Deploy this relay with `GMAIL_PUSH_VERIFICATION_TOKEN` still set. Set
   `GMAIL_PUSH_SERVICE_ACCOUNT` to the service account Pub/Sub signs as, in the
   subscription's project, and `GMAIL_PUSH_AUDIENCE` to the endpoint without its
   query string, `https://<deployment>.convex.site/gmail/push`. The Pub/Sub
   service agent needs `iam.serviceAccounts.getOpenIdToken` on that account, and
   whoever runs step 2 needs `iam.serviceAccounts.actAs` on it; see Google's
   [prerequisites](https://docs.cloud.google.com/pubsub/docs/create-push-subscription#prerequisites_for_enabling_authentication).
2. Point the subscription at the authenticated endpoint:

   ```sh
   gcloud pubsub subscriptions modify-push-config <subscription> \
     --push-endpoint='https://<deployment>.convex.site/gmail/push' \
     --push-auth-service-account='<service account>' \
     --push-auth-token-audience='https://<deployment>.convex.site/gmail/push'
   ```

   Pushes already in flight still carry the query-string token, which the relay
   accepts while `GMAIL_PUSH_VERIFICATION_TOKEN` is set and the push has no
   `Authorization` header.

3. Each push the query-string token admits logs the warning
   `Gmail push used the query-string token`. Once pushes keep succeeding and
   the deployment has logged no such warning for the subscription's message
   retention duration (7 days by default), unset
   `GMAIL_PUSH_VERIFICATION_TOKEN`. A push without a valid OIDC token is then
   refused.

## Production authorization

[#668](https://github.com/unwired-dev/product/issues/668) requires that people outside
the test-user list can register with Google, or with Apple and then Gmail, and
authorize Gmail in the released app. **Status: owner-verified on 2026-10-28.**
The owner confirmed that production Google authorization was verified and requested
closure of #668. This records the owner's confirmation, not a new agent-run
qualification or additional Google console evidence.
Google requirements below were checked on 2026-10-25.

### What the hosts request

| Request                | Scopes                                                                                                                                                                                                                                                                   | Google classification |
| ---------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ | --------------------- |
| Product Sign-In        | `email` and `profile`, which GoogleSignIn 10.0.0 adds to every sign-in, and the OpenID ID token                                                                                                                                                                          | Non-sensitive         |
| Gmail mailbox consent  | The same sign-in plus `https://www.googleapis.com/auth/gmail.modify` (`RegistrationStore.gmailScope`)                                                                                                                                                                    | Restricted            |
| Gmail settings consent | Gmail mailbox consent plus `https://www.googleapis.com/auth/gmail.settings.basic` (`RegistrationStore.gmailSettingsScope`), only when the person edits [Out of Office](gmail-inbox.md#out-of-office)                                                                     | Restricted            |
| Calendar consent       | The same sign-in plus `https://www.googleapis.com/auth/calendar.calendarlist.readonly` and `https://www.googleapis.com/auth/calendar.events` (`RegistrationStore.calendarScopes`), only when the person chooses [Connect Calendar](google-calendar.md) in the Swift apps | Sensitive             |

Google's consent screen lists these as `openid`, `.../auth/userinfo.email`,
`.../auth/userinfo.profile` and `.../auth/gmail.modify`, the four scopes the
production authorization verified. The SDK sends `include_granted_scopes`, so a grant can include scopes
given to the same client earlier. Mailbox verification also accepts
`https://mail.google.com/` in such a grant, but the hosts never request it.

`gmail.settings.basic` ([#3917](https://github.com/unwired-dev/product/issues/3917))
is a fifth scope that the verified production authorization does not list yet.
Until the owner adds it to the consent screen and Google verifies it, each
TestFlight archive's findings record reports it as an `unverified-google-scope`.

The two Calendar scopes ([#1703](https://github.com/unwired-dev/product/issues/1703),
[#1749](https://github.com/unwired-dev/product/issues/1749)) are not in the verified production
authorization either. The testing project must list both; it was set up with
`calendar.events.readonly`, which `calendar.events` replaces. Do not release Connect Calendar outside the test users before the owner adds
them to the production consent screen and Google verifies them. An archive of the
Swift apps reports them the same way.

`gmail.modify` is the narrowest single scope for the shipped behavior: reading
metadata and bodies, history synchronization, archive, label, read state and
Trash changes, sending, and `users/me/watch` and `stop`. Every narrower scope that
reads bodies (`gmail.readonly`) or metadata (`gmail.metadata`) is restricted as
well, and neither allows changing labels or sending. Splitting the grant would
add scopes without avoiding restricted-scope verification.

Configuration in the repository:

- **OAuth client:** each host reads one native client ID through
  `UNWIRED_GOOGLE_CLIENT_ID`; the setup above uses a shared iOS client for bundle
  ID `dev.unwired.mail`. Its redirect is `<reversed-client-ID>:/oauth2callback`.
  The hosts configure no web client, client secret or web redirect.
  Convex accepts several Product Sign-In audiences (`GOOGLE_PRODUCT_CLIENT_IDS`), but
  the push relay verifies mailbox identity tokens for one (`GMAIL_OAUTH_CLIENT_ID`).
  Separate platform clients would therefore need a relay change before push wakes
  work on every host.
- **Cloud Pub/Sub:** the Gmail push topic and its subscription to the Convex relay,
  as configured above.
- **Not in the repository:** the provisioned OAuth clients and the production
  project's audience and publishing status, app name, logo, support and developer
  contacts, home page, privacy policy, authorized domains and verification state.
  The owner records them, without
  identifiers or credentials, when production is configured.

### Google's requirements for these scopes

Sources: [restricted-scope verification](https://developers.google.com/identity/protocols/oauth2/production-readiness/restricted-scope-verification),
[Gmail API scopes](https://developers.google.com/workspace/gmail/api/auth/scopes),
[OAuth app audience](https://support.google.com/cloud/answer/15549945),
[Google Workspace user data and developer policy](https://developers.google.com/workspace/workspace-api-user-data-developer-policy).

- **Audience.** Dedicated consumer Gmail test accounts use an external audience;
  an internal audience admits only members of its Workspace organization.
  An external app in **Testing** admits at most 100 listed test users,
  and their grants and refresh tokens expire seven days after consent because the
  request adds `gmail.modify` to the basic-profile scopes. An unverified app **In production** shows the
  unverified-app warning and admits 100 new users over the project's lifetime.
  The public release therefore needs an external audience, **In production**, with
  restricted-scope verification complete.
- **Exceptions.** None of Google's exceptions applies to the public release:
  personal use, development or testing, service-owned data, internal use, or
  domain-wide installation.
- **Verification.** Brand verification, domain ownership verified in Google Search
  Console, a public home page, and a privacy policy on that domain meeting the
  Limited Use requirements. The home page must describe the app and link to the
  privacy policy. Also an unlisted YouTube demo video showing sign-in,
  Gmail consent and the features using the requested scope, and a justification
  of why narrower scopes are insufficient (above).
  The video must show the consent flow in English, the app name and OAuth client
  ID, and data access for each client submitted for verification.
- **Security assessment.** Google requires one when restricted-scope data is stored
  on servers or transmitted through them. Google's pages make no exception for
  device-local credentials or end-to-end encryption. The current backend handles:
  - **Push wakes:** Pub/Sub delivers each Gmail notification, with its mailbox
    address and history ID, to the Convex relay. The relay keeps keyed address
    digests and history IDs to match wakes to routes.
  - **Private Sync:** [mailbox descriptions](private-product-sync.md#keys-and-envelopes)
    contain provider names and addresses. [Reply and forward Drafts](drafts.md#replies-and-forwards)
    hold quoted text, and forwards carry attachments as Draft Assets. These records
    and assets are stored end-to-end encrypted in Convex.

  Plan for a security assessment, renewed with reverification at least every 12
  months, unless Google confirms that the actual data flows are out of scope.
  The relay's persisted history IDs also need reconciliation with the product's
  requirement that push payload values remain transient. This inventory describes
  the implementation; production qualification must resolve that retention conflict.

### Google user data disclosure

Publish these disclosures in the privacy policy for Google's review. Revise them
with any change to the flows above. Google's Workspace policy also requires a
prominent in-app disclosure immediately before consent; the privacy policy alone
does not satisfy it. Verify that disclosure and user help for managing and deleting
data before submission. This documentation slice does not qualify either.

- **Access:** the Google account's name, email address and profile picture for
  Google Product Sign-In and GoogleSignIn mailbox consent; Gmail messages, labels
  and sending through `gmail.modify` for each mailbox the person connects.
- **Use:** only to provide the mail features the person uses. Summaries,
  translation, rewrites and categorization run on the person's device. Google user
  data is not used for advertising and is not used to develop, improve or train
  generalized AI or machine-learning models.
- **Storage:** Gmail tokens stay in the device's Keychain. Mail is cached encrypted on
  the device. The backend receives the Google identity token for Product Sign-In and
  for registering push wakes. It stores the sign-in's issuer and subject, keyed
  digests of mailbox addresses and identities, Gmail history IDs, and end-to-end
  encrypted Private Sync data, including mailbox descriptions and Drafts, that it
  cannot read.
- **Sharing:** Convex hosts the backend data described above. Google Cloud Pub/Sub
  delivers Gmail push metadata to the relay; Apple Push Notification service
  carries wake payloads with opaque routes and Gmail history IDs. Google user data
  is not sold.
  Opt-in [error reports](telemetry.md) exclude message content.
- **Limited Use:** include Google's required statement that the app's
  use and transfer of information received from Google APIs adheres to the
  [Google API Services User Data Policy](https://developers.google.com/terms/api-services-user-data-policy),
  including the Limited Use requirements.

### Google SDK privacy and retention

GoogleSignIn 10.0.0's bundled manifest declares linked Name, Email Address,
Phone Number and Coarse Location for App Functionality; User ID and Other Data
Types for App Functionality and Analytics; Device ID and Other Usage Data for
Analytics. All are declared not used for tracking. These partner practices are
included in the proposed [App Privacy answers](app-privacy.md), independently of
Unwired's future product analytics. They do not imply that Unwired stores all
these types in readable form or requests a phone-number scope.

The SDK adds the existing basic `email` and `profile` scopes and sends SDK version
and execution-environment metadata with OAuth requests. Google describes
IP-derived general location for fraud prevention. Its SDK disclosure does not
explain every manifest category or set per-type retention deadlines; the general
policy permits longer retention for security and fraud prevention. Clearing the
SDK's local cache is not proof of provider deletion. Retain the broader partner
disclosures until version/configuration-specific evidence supports narrowing them.
[Google SDK disclosure](https://developers.google.com/identity/sign-in/ios/app-privacy),
[Google retention policy](https://policies.google.com/technologies/retention),
[pinned source evidence](compliance/app-privacy-2026-11-15.md#google-sign-in).

A read-only aggregate on 15 November found zero readable `emailAddress` rows in
both `mailProviderConnections` and `gmailPushVerificationSignals` on the production
backend deployed by the reviewed TestFlight run. This is a dated observation,
not a historical or infrastructure-log guarantee. The final archive's backend
still needs matching because its configured URL is masked in the retained logs.
[Observed counts and limits](compliance/app-privacy-2026-11-15.md#production-observations).

### Remaining owner actions

The owner confirmed #668 complete on 2026-10-28. The checklist below remains the
production configuration and revalidation procedure for future authorization,
scope, client or data-flow changes, rather than an outstanding task list for #668.
Each TestFlight archive's [findings record](testflight.md#what-the-script-does)
keeps this status and asks for revalidation only when the shipped code names a
Google scope outside the four above
([#1977](https://github.com/unwired-dev/product/issues/1977)). Archives cannot
show data-flow changes; review those against this checklist.

1. Resolve the push-history retention conflict and decide the security-assessment
   route above using the resulting data flows.
2. Configure the production project: external audience, **In production** publishing
   status, the four scopes above, app name and logo, support and developer contacts,
   and the verified domain's home page and privacy policy, including the disclosure
   above. Verify the required in-app
   disclosure and data-management and deletion help before submission.
3. Submit brand and restricted-scope verification with the scope justification and
   demo video, and complete any security assessment.
4. After approval, on iPhone, iPad and Mac with a dedicated account outside the
   test-user list, verify Google and Apple-then-Gmail registration, Gmail consent,
   token refresh after relaunch, and recovery after revoking the grant in the Google
   account. Keep credentials and mailbox content out of the evidence.
5. Record updated configuration and verification status without identifiers.
   Track any renewed authorization or verification blocker in a qualification issue.

## Deterministic evidence

Shared application and rendered host tests construct Registration over the
synthetic native vault (`packages/mail-core/src/testing/registration-vault.ts`), so
they run the real registration flow and Product Sync. The registration Mock Mail
Session scenarios are presets of that vault
(`packages/mail-core/src/testing/registration-scenarios.ts`). These tests exercise
consent separation, errors, retry, adding, reauthorizing and removing mailboxes, and
remounting. The flow's own tests run it over the same vault directly: consent
failures, interrupted Google and Apple registration, offline restore, another
client's record, linking and its refusals, sign-out and deletion sequencing,
revocation, Convex reply decoding and the fixed rejection codes. Convex tests exercise public account operations with authenticated
test identities and prove same-address Apple and Google isolation; `convex-test`
does not exercise the deployment's JWT gateway.

The hosted native storage suite exercises real Keychain persistence of an
interrupted sign-in, connect receipt validation, credential attachment to
credentialed calls, a projection free of secrets and provider subjects, Gmail
verification failure, several mailbox connections, wrong-subject rejection and
preservation of existing encrypted Inbox bytes. Its tests reach registration states
through the vault operations in the flow's order. Its
Google and backend boundaries are controlled synthetic providers. The nonce,
issuer, audience and expiry checks run there too. These checks are deterministic
native application integration evidence, not real OAuth evidence.

External Mock Mail Sessions also accept `registration-cancelled`,
`registration-declined`, `registration-no-gmail`, `registration-interrupted`,
the Apple-first [`registration-apple`](apple-registration.md#deterministic-evidence),
[`registration-link`](linked-sign-in.md#deterministic-evidence), and the Private Sync
[`registration-enrollment` and `registration-recovery`](private-product-sync.md#deterministic-evidence).
In an explicitly selected build, the real native vault asks a relay compiled only
with `UNWIRED_REGISTRATION_MOCK`, and the synthetic TypeScript layers in
`packages/mail-core/src/testing/` answer as Google, Apple, Microsoft and Convex
would. Each accepts only its fixed scenario and has no network or real credential
inputs. Their bundles add only those synthetic layers to production JavaScript; the
bundle checks expect them in every selected registration bundle. Both native UI probes retain the original Inbox journey
and add registration, relaunch into pending setup, alternate mailbox authorization
and connected relaunch. The existing disposable app/simulator ownership and
cleanup rules apply; Mac cleanup removes the run's registration Keychain record
as well as its Inbox key.

```sh
mise exec -- bun run lint
mise exec -- bun run format
mise exec -- bun run check-types
mise exec -- bun run test
mise exec -- bun run test:legacy-hosts
mise exec -- zsh native/private-inbox/integration/test.zsh ios
```

For packaged onboarding, substitute `registration-declined` for
`open-read-relaunch` in the [native Mock Mail Session commands](mock-mail-sessions.md).
Run normal and selected JavaScript exports and their matching bundle checks.
Version-27 native and protected checks remain required before release when unavailable.

## Protected real OAuth qualification

Use only the [dedicated Gmail test accounts](gmail-provider-test-tenant.md), approved
native client IDs, a configured Convex development deployment and signed hosts.
Never put these credentials in a Mock Mail Session. Follow the test accounts' access and
account-isolation requirements. Do not record authorization URLs, tokens or
mailbox content in screenshots, logs or test artifacts.

On iPhone, iPad and Mac, verify identity-only account creation followed by actual
Gmail consent. Cancel, decline the Gmail scope, and select a Google identity
without Gmail; confirm the Product Account survives and no Inbox appears. Relaunch
and complete consent, including selection of another protected Google mailbox.
Confirm the Product Account ID stays fixed. Expire/revoke the mailbox grant and
confirm restore does not report a connection. Reauthenticate the original Product
identity independently. Verify an account with the same email under another
issuer cannot read this account's devices or Private Sync data.

At the real callback boundary, dismiss the session, deliver an old/duplicate
callback, and deliver a callback with the wrong state. They must not complete a
new session or replace retained credentials. Verify token refresh after process
relaunch, configured audience rejection in Convex, device-only Keychain policy,
physical lock/unlock behavior and signed Mac storage. Record target, SDK/toolchain,
non-secret scenario result and evidence date separately from deterministic tests.
No real OAuth pass is claimed until this protected path has actually run.

Launch qualification must additionally exercise Google-first registration with
each non-Gmail provider and no Gmail grant, including a Google identity without
Gmail, cancellation, choosing a different provider, retry and connected relaunch.
Track that evidence in [#855](https://github.com/unwired-dev/product/issues/855);
the Gmail scenarios above do not qualify those paths.
