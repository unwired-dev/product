# Sending Drafts through the Outbox

Setup, coding rules, validation and observable requirements remain in this file.

[#615](https://github.com/unwired-dev/product/issues/615) adds **Send** to the
composer on iPhone, iPad and Mac. A sent Draft leaves the Drafts list for the
**Outbox**, waits out the **Undo Send Window**, and is handed to Gmail from this
device. [#631](https://github.com/unwired-dev/product/issues/631) sends from IMAP
connections through their SMTP server with the same rules, then files a copy in their
Sent folder, as [IMAP sending](imap-mailboxes.md#sending) describes.
[#636](https://github.com/unwired-dev/product/issues/636) sends from Microsoft
connections through Graph with the same rules, as
[Microsoft sending](microsoft-mail.md#sending) describes. The rules below name Gmail
where IMAP and Microsoft wording differs only by provider. A handoff whose outcome is uncertain is never resubmitted; only a definite
refusal, such as a rate limit, is tried again.
[#616](https://github.com/unwired-dev/product/issues/616) recovers interrupted sends
after a relaunch and reconciles uncertain ones with Gmail's Sent mailbox. Sending
with Mac windows closed and pausing within mobile execution limits is
[#618](https://github.com/unwired-dev/product/issues/618).

[#917](https://github.com/unwired-dev/product/issues/917) sends Microsoft messages too
large for one Graph request as Outlook drafts, as
[Microsoft sending](microsoft-mail.md#sending) describes. The
[confirmed launch requirements](product/power-user-launch.md#confirmed-scope-additions-from-2026-10-24)
add [provider Draft retirement after durable Outbox admission and restoration on Undo #1275](https://github.com/unwired-dev/product/issues/1275),
which remains unimplemented. The current behavior and limits below remain accurate;
the existing originating-device and uncertain-outcome protections also apply to the
launch target.

Editing a known-unsent large Microsoft message preserves pending Outlook-draft
cleanup on this device, including offline and across relaunch. Cleanup retries
with current authorization without sending anything. A draft whose send outcome
is unknown remains untouched because Microsoft may still be sending it.

The [Swift Gmail Outbox](architecture/swift-client-architecture.md#gmail-outbox)
uses the same local document, claim and Gmail upload during migration. The
application and UI behavior below describes the maintained clients.

## Application execution

The application owns Outbox processing independently of any Inbox screen or Mac
window. On Mac, closing the last window leaves queued work running. Explicit
Quit stops execution with the process; reopening recovers this device's durable
Outbox, including its original Undo Send deadlines and confirmed claims.

On iPhone and iPad, new delivery starts only while the application is active or
holds background time for a Send admitted in the foreground, a reply typed into a
notification (which iOS may read with the app in the background), or a system-granted
delivery task. While a message is waiting, queued, sending or filing, the app asks
iOS for bounded background time, so switching apps or locking the device can let
the remaining Undo Send Window end and the message reach its provider. The time
ends once no such message
remains. When iOS denies the time or it expires, native permission is withdrawn
before the time ends: timers pause and work awaiting a claim, a storage write or
refreshed native credentials is fenced, so no new provider submission starts. The
message stays queued with its original deadline; the next permitted execution
opportunity retries due work and does not restart an Undo Send Window. A locked
device whose protected Draft storage is unavailable keeps the message waiting the
same way. Force-quitting leaves unsubmitted messages queued until the person
reopens the app, and recovery runs from the application entry, not an Inbox
screen.

A queued message can also leave during a background delivery task iOS grants
while the app is closed but not force-quit, the person allows Background App
Refresh and a network is available. The task verifies registration, reopens
protected Draft storage and holds the same bounded background time, so due
work is tried once more, including after a missing network, expired time or
ordinary termination. A task also checks uncertain outcomes against Sent without
resubmitting; an inconclusive check releases its time and leaves delivery unknown.
iOS chooses when, or whether, the task runs: delivery
promises no wake, retry time or maximum delay. Locked storage, unverified
registration, denied or expired time and an app that is already active start
no handoff from the task; overlapping opportunities share one Outbox pass, so
the message keeps its original Undo Send deadline and claim and is submitted
once. Background Inbox refreshes and push wakes do not grant permission to send.
TypeScript (`apps/mobile/src/delivery.ts`) decides when to request and release
background time, requests it before a background opportunity resumes the
Outbox and pauses the Outbox when it ends; Swift (`DeliveryExecution`
and `RegistrationStore.deliveryAllowed`) owns the iOS background task, withdraws
permission on expiry and refuses provider handoff, so the native check is the
final gate and the TypeScript pause follows it. The delivery task shares the
Gmail freshness task's iOS background-processing request, so it is not
available on simulators.

[Mock Mail Session](mock-mail-sessions.md) builds use the same lifecycle and Undo
Send Window with their synthetic providers.

A provider request already started settles through the existing outcome rules.
Suspension, termination, sign-out, connection removal or device revocation cannot
turn an uncertain handoff into permission to submit again. Native submission
revalidates account, connection and current device trust before renewing Gmail or
Graph credentials and again before handoff, then checks execution permission.
Removal hides or purges private local data under the account and connection
policies; the backend retains only the content-free
delivery claim needed to refuse takeover, until Product Account deletion removes
it.

## Sending

- **Send** first turns any address still being typed into a recipient. It sends
  the Draft exactly as the composer shows it when pressed and then closes the
  composer. It refuses, and keeps the Draft open with the reason, when the Draft:
  - has no recipient;
  - has text that is not a valid address;
  - has a sender or recipient address that is not plain ASCII, which native code
    cannot send, or that is not a single plain address (an RFC 5322 addr-spec of
    dot-atoms): one `@`, no empty part between dots, and no space, control
    character, comma, semicolon, colon, quote, backslash, angle bracket,
    parenthesis or square bracket;
  - sends from a mailbox that cannot send, or whose address changed since the Draft
    chose it;
  - has a file that is still importing, failed, or does not verify on this device;
  - is over its provider's message limit: 35 MB for Gmail, 150 MB for Microsoft,
    or 3 MB of text alone for Microsoft;
  - was changed in another window meanwhile;
  - cannot be saved.

  A Send that storage holds is never refused, even when removing the account's
  last mailbox closed the Drafts meanwhile; the message is in the Outbox when
  they reopen. When storage does not say whether it holds the message, the Swift
  apps keep the composer open with **This message may already have been sent.
  Check Sent before reopening this draft to send again.** A message that storage
  holds is sent on time, and Send again never repeats it
  ([#4938](https://github.com/unwired-dev/product/issues/4938)).

  On Mac ([#2350](https://github.com/unwired-dev/product/issues/2350)), the first
  four reasons and a file still importing disable **Send**, its Command
  Palette command and its Send menu item before anything is pressed, and the
  reason shows until it goes: under To, **Add a recipient to send.**; under the
  field holding text that is not an address, once the person leaves it, a warning
  symbol and, for example, **“tomas.dvorak@seznam” is not a complete address.
  Correct it to send.**; the sender's notice as before; the others above the
  body, without an announcement. **Remind Me to Send…** stays available. A file
  that does not verify, the message limit, a change in another window and storage
  are found only after the press. Files that were not added leave Send available,
  which asks in a sheet to send without them
  ([#2598](https://github.com/unwired-dev/product/issues/2598)).

  On iPhone and iPad ([#2396](https://github.com/unwired-dev/product/issues/2396)),
  the same reasons disable **Send**, and VoiceOver reads the reason
  with it: **Add a recipient to send.** under To, which a docked iPad reply puts
  on one line above its From and Send instead; the incomplete address under its
  field once the person leaves it, announced once; a sending mailbox that needs
  sign-in again as the Authorization Needed banner under From, for example
  **Microsoft 365 needs you to sign in again before this address can send.**,
  whose **Sign In…** starts the mailbox's authorization; the other sender
  problems, the Sent folder and files still being added among the composer's
  notices; files that were not added leave Send available, which asks to send
  without them ([#2466](https://github.com/unwired-dev/product/issues/2466)). The
  Attachment Chip's Importing and Failed states wait for the rest of
  [#2092](https://github.com/unwired-dev/product/issues/2092).

- While Send is pending, the composer accepts no edits: its fields, Undo, Redo,
  formatting and Discard wait until the message is admitted or Send is refused.
  Send dismisses any translation or writing-help preview and prevents new requests;
  a refused Send restores editing and assistance actions.
- On Mac, while Send checks the Draft's files, each file not yet checked shows
  **Checking…** beside an activity indicator, and VoiceOver hears **Checking
  attachments** once. A checked file returns to its size. The check stops at the
  first file that does not verify; that file shows why, such as **Damaged on this
  device**, and nothing sends until Send is pressed again. The Mac
  [Draft editor page](draft-editor-evaluation.md) composer does the same
  ([#3913](https://github.com/unwired-dev/product/issues/3913)). iPhone and iPad
  do not show this yet; they remain a follow-up of
  [#1092](https://github.com/unwired-dev/product/issues/1092).
- If a mailbox changes its address, **From** keeps the Draft's original address
  visible with an explanation. Choose that mailbox again to use its current
  address, or choose another mailbox.
- The **Outbox** is a row directly after Sent, only while the window's Mail
  Profile has a message in it: in the sidebar on Mac
  ([#2421](https://github.com/unwired-dev/product/issues/2421)) and iPad, and in
  Mailboxes on iPhone ([#2589](https://github.com/unwired-dev/product/issues/2589)).
  Selecting it lists its messages under the heading **Outbox** and a subtitle such
  as **3 waiting · 1 needs attention**, counting the messages Not sent; a search
  lists matching mail instead. **View in Outbox** opens it. On iPhone and iPad,
  selecting it or View in Outbox ends a search. The Inbox column lists
  no Outbox, and when the last message leaves while the Outbox is selected, the
  list returns to All Inboxes. Each row names its
  subject and recipients and says where the message stands. On iPhone the row shows
  that reason in full, with its controls as quiet capsules under it. A capsule
  that does not fit beside the one before it moves to the next line, but a single
  capsule wider than the row at an accessibility text size is not shortened yet
  ([#2374](https://github.com/unwired-dev/product/issues/2374)). On iPad Undo and
  Edit sit beside the reason, and an unknown outcome's Check Again and Edit sit
  under it. On Mac, iPhone and iPad an IMAP
  [Invitation Response](invitation-responses.md#imap) has its own row: the
  meeting, the choice and where it stands, with Undo, Check Again and Open
  Invitation but no Edit; on iPhone and iPad they are capsules under its words.
  When storage refuses its Undo, the row reads _Couldn’t undo. Still waiting to
  send._ with an amber triangle and **Try Again** in place of Undo while it
  still waits. When storage cannot be read after a failed Undo, the row makes no
  claim: VoiceOver hears that the Outbox didn’t open.
- On Mac, when a send of the window's Mail Profile is refused or its outcome
  becomes unknown while the window lists something other than the Outbox, a
  toast above the search bar says **Message wasn’t sent** or **Sending status
  unknown** with **View in Outbox**, which lists the Outbox and ends a search
  ([#2600](https://github.com/unwired-dev/product/issues/2600)). Each window of
  that Profile shows it once; a send that already needed attention when the
  window opened shows none. Each outcome has one toast, so at most two stack; a
  further send reaching an open toast's outcome leaves it in place, so keyboard
  focus on View in Outbox stays. A toast stays while a message is being
  written, and leaves on View in Outbox, once the Outbox is listed, or once
  every send it told of moves on. On iPhone and iPad the message list shows the
  same toasts above its search bar, by the same rules, while no message is
  being written; View in Outbox lists the Profile's Outbox, ending a search
  ([#3472](https://github.com/unwired-dev/product/issues/3472)). While the app
  is not active, where no toast can show, iPhone and iPad post a system
  notification instead, by the same rule, where notifications are allowed; one
  that arrives once the app is active again stays silent, while one arriving
  under Control Center or another interruption shows. It says only
  **Message wasn’t sent** or **Sending status unknown** under the application's
  name, whatever the New Mail previews choice: no subject, sender or
  recipients. A send refused or left uncertain in background time
  keeps that time until its notification is posted. Tapping it closes
  Settings and the Command Palette, leaves an open composer and opens the
  sending Mail Profile's Outbox, switching the window to that Profile; once
  another Product Account signs in or the Profile is gone it opens nothing
  ([#3502](https://github.com/unwired-dev/product/issues/3502)). The Mac posts
  the same notification while it is not the active application, and one
  arriving once it is active again stays silent. Clicking it brings an Inbox
  window forward, or opens one, which lets an open composer leave and then
  shows the sending Mail Profile's Outbox, switching that window to the Profile;
  for another Product Account or a Profile that is gone it opens nothing
  ([#3550](https://github.com/unwired-dev/product/issues/3550)).
- VoiceOver announces each change of where a message stands, and each answer to
  **Check Again** that leaves delivery unknown, once however many Mac windows show
  it. It hears them whichever list the window shows. In the composer, a refused Send, a Draft that could not be saved on Close or Discard, and the
  Discard question are announced as they appear. On iPhone and iPad these notices head
  the composer's scrolled content, so each one, even a refusal that already shows,
  scrolls the content back to it from the fields below the body
  ([#3421](https://github.com/unwired-dev/product/issues/3421)). Outbox row and Check Again
  announcements wait for existing speech; the Edit warning, a refused Undo or
  Edit, and composer outcomes announce immediately. A message confirmed in Sent
  leaves the Outbox silently; when **Check Again** finds it there, VoiceOver
  hears “<subject> is in Sent.” after existing speech, with no visible change.
  Overlapping requests share one confirmation. Editing the message or closing
  its account during the check does not confirm delivery.
- For 10 seconds a row says **Sending soon** and offers **Undo**. Undo returns the
  same Draft, with its identifier, files and reply details, and opens it in the
  composer. Nothing reaches Convex or Gmail before the window ends. Choosing
  another window length is a later slice.
- After the window this device claims the Draft through Convex and only then
  hands it to Gmail. A message Gmail accepts leaves the Outbox. Once this device
  synchronizes, the Draft is gone from the account's other Trusted Devices.
- A message that could not reach Convex or Gmail, or found storage locked or Gmail
  rate limited, says it is **Waiting to send** and why. It tries again after 30
  seconds and whenever the app becomes active, and offers **Edit**.
  If storage is locked when the Undo Send Window ends, the message remains
  cancellable and retries after the same delay.
  A mailbox refresh that prevents handoff also keeps the message waiting;
  returning to the app does not turn an ordinary refresh into **Not sent**.
  If a native session renewal invalidates a Gmail or Graph handoff before it
  starts, the app reopens that mailbox for the next retry. Delivery does not
  require opening Settings or returning to the Inbox.
  After an offline launch, retries also reverify a cache-only sending mailbox
  and reopen its Inbox. Reconnecting while the app stays active does not require
  switching apps or waiting for the five-minute Inbox poll. Verification finishes
  before the message is recorded as handed off, and pausing the app still prevents
  a new submission. If verification rejects or leaves the selected mailbox
  cache-only, the message keeps waiting for the next retry without claiming or
  handing it off, or blocking later messages in the Outbox.
- **Not sent** explains a definite refusal and offers **Edit**:
  - another of the account's devices claimed the Draft first;
  - the mailbox needs Gmail access again, is no longer connected, was removed and
    added again since Send, or changed its address;
  - its files are no longer on this device;
  - it is too large;
  - Gmail refused it.
- **Delivery unknown** means Gmail may have the message: the request started but
  no answer arrived, Gmail answered with a server error, or the app stopped while
  Gmail had it. The message is never sent again automatically.
  A connection that never reached Gmail (no network, no host, or a secure
  connection that was never established) is not unknown: the message waits to send.
- The app looks for an unknown message in Gmail's Sent mailbox when its outcome
  becomes unknown, when the app starts or becomes active, and when **Check Again** is
  pressed, waiting for its mailbox to open at launch. It checks a limited set of
  recent Sent messages; an older message can remain unknown. Unambiguous confirmation
  records the message as sent and removes it from the Outbox. No confirmation,
  conflicting evidence, or Gmail being unreachable keeps it
  unknown; after **Check Again**, the row says Gmail did not confirm it. Every Mac
  window showing the message shows the same check in progress and the same answer,
  and pressing **Check Again** again while it runs starts no second lookup.
  If mailbox verification rejects or leaves that mailbox cache-only before the
  lookup, the message stays unknown and **Check Again** returns to idle without a
  no-confirmation notice. A later activation, mailbox-ready event or **Check Again**
  can retry verification and the Sent check; the app never resubmits the message
  automatically.
  If the check finds locked storage, the Inbox hides its mail; device removal
  closes it, and refused Gmail access asks for authorization again, including
  after an offline retry. The delivery outcome remains unknown.
- A message whose mailbox is no longer connected, as after its removal, names no
  provider: it asks to check the Sent folder of the mailbox it was sent from.
  Removing a mailbox in the Swift clients [asks first](gmail-inbox.md#gmail-mailboxes)
  and then discards its messages. Their delivery claims stay with the backend. From
  that moment the mailbox admits no new message, a message that still waits for its
  request, such as for a new access token, is not sent, and a removal that an ended app
  interrupted is finished at the next start, or by **Try Again** in Settings when that
  fails too. The question counts a quarantined mailbox's messages without naming them,
  and also an unsubscribe request made before the mailbox changed Profile. It tells what the
  provider answered, also while that answer is not saved yet. A removal does
  not wait for other work's provider: work that would hold it up ends as if offline, and a
  late answer brings nothing back. Before the mailbox's access goes, it tries once, for
  five seconds at most and only if the mailbox was verified, to delete the Outlook drafts
  of messages that were certainly not sent. When that fails, or only a later answer tells
  that a message was not sent, the mailbox is still removed, and this device keeps each
  draft's ID and address, encrypted, to delete it once the mailbox is connected again.
- **Edit** on an unknown message first warns that Gmail may already have sent it,
  and asks to check Sent in Gmail, only in the window where it was pressed.
  **Edit Anyway** returns it to the Drafts; sending it again is the person's
  deliberate choice.
- **Edit** returns the message to the Drafts and opens it. A message whose claim
  was requested returns under a new identifier, because its old one stays claimed.
- A failed message that was a Draft also has **Try Again** and **Delete** in
  mail-core (`outbox.retry` and `outbox.discard`), for the Outbox reader to offer.
  **Try Again** returns it to the Drafts, as **Edit** does, and sends it again as
  a new attempt, through Send's checks and the Undo Send Window; the failed
  attempt is never changed. A refused Send leaves it in the Drafts and says why.
  **Delete** returns it to the Drafts and deletes that Draft; when storage refuses
  the deletion it stays in the Drafts. An edit made to it meanwhile is neither
  sent nor deleted. **Try Again** never sends a message another device claimed
  first, which that device may have sent. Neither acts on a message that has not
  failed, or on an Invitation Response or unsubscribe request.
- After a relaunch, only this device continues its Outbox. A message within the
  Undo Send Window keeps its deadline and Undo. A queued message resumes its claim
  or handoff from the stored state, and a claim is never assumed: one whose reply
  never arrived is asked for again, and Convex keeps it for this device. A message
  stored as handed to Gmail is unknown and is only reconciled, never resubmitted.
  A Sign in with Apple device sends after a relaunch without signing in again,
  although its Drafts wait for the next interactive sign-in to synchronize.
  For a manual alias, the Swift client checks the trusted device again before
  using the last verified list from its Keychain. Each authenticated refresh
  replaces that list. A mailbox address change stops a queued message even if
  the old address now works as an alias. A refused Gmail grant during either
  alias check leaves the message in **Not sent** for the person to edit.

## Delivery rules

- This device is the **Delivery Owner**. Admission removes the Draft and stores
  the exact rendered message and verified asset references in one encrypted write.
  The Outbox remains local; its files remain available through Undo and delivery.
- Undo succeeds only after cancellation is saved. If storage refuses Undo or
  Edit, the row stays as it was and a glass toast above the search bar says
  “Couldn’t return “<subject>” to Drafts.” (on iPhone, “Couldn’t return the
  message to Drafts.”) with **Try Again**, which repeats the request.
  VoiceOver hears the full sentence, ““<subject>” wasn’t returned to Drafts.
  It’s still in the Outbox. Choose Try Again to return it.”, which on iPhone
  begins “The message” instead of the subject. The refusal doesn’t tell a locked store from a
  failed write, so the toast names no cause. The toast
  fades in over 200 ms and out over 150 ms, fading only with Reduce Motion, and
  leaves on Try Again, the next Outbox action, or once the message is no longer
  waiting to return.
- Before provider submission, the device must durably record both a confirmed
  Convex claim and the handoff state. A failed, interrupted or unreadable claim
  response never grants permission to submit.
- Cache-only mailbox access must verify before claiming queued delivery, filing
  an accepted message's Sent copy or checking Sent for an unknown outcome. A
  completed verification action alone is not proof of verified access.
- Claims contain no message content. Another device cannot take over delivery;
  an uncertain provider outcome never causes automatic resubmission.
- A claim is proven by this Trusted Device's own credential, without a Product
  Sign-In, which Sign in with Apple cannot renew after a relaunch. Convex refuses
  a missing or wrong credential, a device that predates device credentials, a
  device of another account, a removed device and a Product Account being deleted.
  It checks the credential and its account first, so every unproven claim gets
  the same refusal whether the device is active, revoked, absent or another
  account's; only a revoked device's own credential learns of its revocation
  (#3340).
- When storage refuses to record Gmail's answer, the app saves it again with the
  next retry while it keeps running, so a message Gmail never received stays
  retryable rather than reading as unknown.
- Native code owns encrypted file access and Gmail and SMTP credentials. Keys, credentials
  and asset bytes never cross the JavaScript bridge; logs contain no mail content,
  addresses or identifiers.
- Sent messages preserve the formatted body, plain-text alternative, quoted
  correspondence, attachments, inline images and eligible reply threading.

The [Outbox architecture notes](architecture/outbox.md) record internal
mechanisms and the scope of the retry policy.

### Outbox in the Swift clients

The reader of a message that was not sent says **Couldn’t send this message** with the
reason, and offers **Edit Draft**, **Try Again** and **Delete**. Try Again returns the
message to Drafts, then sends that Draft through Send's checks as a new attempt with its
own Undo time. When Send refuses it, the Draft stays and opens in the composer with the
reason. A message that another Trusted Device claimed offers no Try Again, as that device
may have sent it.

A message whose delivery is unknown offers the same three actions and asks before each:
Try Again says that the provider may already have sent it. Delete always asks. All
three are refused while the running app knows that the provider accepted the message but
could not save that answer yet. The row leaves once its receipt is saved. Quitting first
loses the answer: the next launch checks Sent, and an inconclusive check leaves delivery
unknown with the same three actions. The
sidebar row follows Sent while a message waits, and hides its count while it is selected
(owner decisions of 19 December 2026,
[#4382](https://github.com/unwired-dev/product/issues/4382)).

On the Mac, **Select** in the list's header picks several messages for one of these actions, as the
[architecture guide](architecture/swift-client-architecture.md) describes. Invitation responses and
unsubscribe requests cannot be picked, because none of these actions apply to them.

When storage refuses an action, its notice offers Try Again only while the message is in a
list that could be read. If the Outbox cannot be read, the list's own Try Again reads it
again and never repeats the action.

On iPhone and iPad the same model gives each message the same actions and questions
([#4688](https://github.com/unwired-dev/product/issues/4688)). An iPhone row has them under
its words. An iPad message opens in the reader, as on the Mac, and only Undo is in its
row. When the Outbox cannot be read, the list says so and offers **Try Again**, and its
sidebar or Mailboxes row stays with a warning in place of the count. When the last
message leaves during a search, the search stays open and All Inboxes opens when it ends.
The Swift clients do not yet show the notice for a send that needs attention
([#2600](https://github.com/unwired-dev/product/issues/2600)).

## Verification

```sh
mise exec -- bun run --cwd packages/mail-core test
mise exec -- bun run --cwd packages/convex test
mise exec -- bun run --cwd apps/mobile test
mise exec -- bun run --cwd apps/macos test
mise exec -- zsh native/private-inbox/integration/test.zsh ios
```

Shared journeys in `packages/mail-core/test/outbox.test.ts`,
`outbox-recovery.test.ts` and `outbox-authorization.test.ts` use the real Draft
store, Gmail Inbox and Outbox with synthetic Draft storage, Gmail and Convex
claims. They send a formatted reply with an inline image and an attachment once
after the Undo Send Window, and parse it with an independent MIME parser.
The [Thread history check](catch-up.md#thread-view) reads the original message's
Thread from synthetic Gmail before and after delivery. Only the original appears
during Undo Send. After delivery the Sent reply appears once above it, outside
the Inbox, and another message with the same subject stays in its own Thread.
These journeys also cover:

- Undo before anything is claimed or sent, with the Draft continuing on another
  device, and refusal when cancellation cannot be saved;
- two devices, or two local storage writers, sending the same Draft, of which
  one submits;
- preserving a confirmed send when a stale storage writer saves;
- automatic delivery after the Undo Send deadline and cancellation of scheduled
  work when the Outbox is disposed, with delayed retries when storage is locked;
- reclaiming sent files without another Draft edit or app relaunch;
- immutable message segments through retries and folded long headers and file
  names that round-trip through an independent MIME parser;
- an unreachable claim, a claim whose reply is lost, and a claim that fails
  unexpectedly, which keeps the message queued and logs only its diagnostic;
- a Gmail refusal and an accepted message whose reply is lost, kept apart and
  never sent again through relaunch;
- the app stopping while Gmail has the message;
- the app stopping before Convex receives the claim, after Convex takes it but before
  its reply, after the claim is held, after the handoff is recorded but before Gmail
  receives the message, and after Gmail accepts it but before its answer is recorded,
  each followed by two relaunches without a second Gmail copy;
- an accepted message whose answer was lost, confirmed from Gmail's Sent mailbox;
- mailbox loading after reopened Draft storage, boundary parsing without named
  capture groups in the host runtime, and conflicting or unavailable Sent evidence;
- mailbox refresh interrupting a Sent check, with readiness returning before or
  after the interrupted check answers, and overlapping Check Again requests sharing
  one provider lookup;
- an unknown message that Gmail never kept, which stays unknown through
  **Check Again** and returns to the Drafts under a new identifier;
- a renamed sender while queued, during a claim, or while handoff is being saved,
  without submitting the frozen message;
- a mailbox refresh refusing handoff before submission, retaining the claim and
  sending on the next pass;
- automatic recovery after a native mailbox session renewal while offline work
  waits, without Inbox navigation or a duplicate provider copy;
- preserving definite pre-handoff non-delivery as queued through reopening while
  mailbox recovery is still reading from the provider;
- revalidating cache-only authorization after connectivity returns without an
  activation, keeping the message queued if the app pauses during verification,
  backing off rejected verification without blocking later entries, and preventing
  submission when native device removal is reported during held verification;
- keeping normally resolved but still cache-only verification queued through
  reopening, with Product claims and storage reachable, no claim or handoff, and
  one later submission after verification recovers;
- deferring automatic unknown recovery and **Check Again** after rejected or
  normally resolved but still cache-only verification, even with a ready cached
  Inbox, then checking Sent successfully without another submission once
  verification recovers;
- each refusal at Send.

`outbox-lifecycle.test.ts` exercises pause/resume across Undo Send, claims,
durable handoff writes, disposal and in-flight outcomes, the Outbox's wake
(cancelled on pause and disposal, planned again for the original Undo Send
deadline on resume), and authority loss from
sign-out, connection removal and device revocation before and after submission.
The host `delivery.test.tsx` journeys run application entry wiring with real shared
stores and synthetic native storage, Gmail and claims, without mounting an Inbox.
They prove mobile foreground gating and Mac processing with no mounted windows.
Mobile journeys also finish a Send admitted before switching apps within
synthetic background time, keep a Send queued after background time expires
before its deadline or is denied, and then send it once on activation. A reply
admitted from a notification while the app is in the background likewise holds
time and finishes, or stays queued when the time expires. Both background
opportunities request time before they resume the Outbox. They run
the entry's background delivery task after a headless launch: it sends a due
message once and releases its time, waits while storage is locked, keeps the
original deadline when its time expires, retries a message left queued offline
in a later task, and submits once when tasks overlap each other and activation.
A cold-entry journey starts with a persisted handoff whose provider accepted the
message before the process lost its reply. It imports `apps/mobile/index.js`
without restoring registration or Draft storage first, then runs the delivery
task and confirms Sent without submitting again, or leaves an inconclusive
outcome unknown and releases its time. Expiry also ends a task whose already
submitted provider request has not answered; that request settles without a repeat.
Cold shared-store journeys reopen Draft storage with fresh, unloaded mailbox
stores and recover queued handoffs, unknown outcomes and accepted SMTP Sent
copies without another submission.
These are deterministic integration checks, separate from native lifecycle and
real-provider qualification.

`imap-send.test.ts` runs the same Outbox through SMTP and Sent filing, as
[IMAP mailboxes](imap-mailboxes.md#validate) lists.
`microsoft-send.test.ts` runs it through Graph and Sent Items, as
[Microsoft mail](microsoft-mail.md#deterministic-evidence) lists.

`outgoing-message.test.ts` checks header folding, encoding and injection, the
exact message size, and the HTML and plain-text block structure.

`packages/convex/test/draftDelivery.test.ts` covers concurrent claims proven by
the device credential alone, repeating a held claim, other accounts, malformed
identifiers, another device's credential, devices without credentials, account
deletion and revoked devices, including sign-out retaining a content-free claim
that prevents another device taking over, and the same refusal for a wrong
credential on an active, revoked or absent device. The account
deletion test removes claims.

The host journeys in `apps/*/test/send.test.tsx` send from the composer, use
**Undo** and send again. They also show a refused Send, a Gmail refusal with
**Edit**, a lost answer confirmed from Gmail's Sent mailbox, and an unknown outcome
with **Check Again** and the warning before **Edit Anyway**, and an unknown message whose
mailbox is no longer listed in provider-neutral words. These are rendered component tests.
The composer journeys also retain the original sender after a mailbox rename and
choose its current address explicitly before reopening the Draft.

The hosted iOS 27 suite adds `OutboxTests`:

- the multipart upload with the file's verified bytes as base64 lines and the reply
  thread;
- refusal of non-ASCII text, malformed segments, moved or damaged bytes, and a
  stale mailbox generation before any request;
- a returned Gmail refusal, and an unknown outcome once a request started;
- losing native execution permission or device trust during credential refresh,
  before any handoff;
- background time withdrawing handoff permission before it ends, on expiry or
  denial, and ending once released (`DeliveryExecutionTests`);
- already-revoked Gmail and Graph sends purging local registration without
  refreshing credentials;
- opaque claim identifiers held by one device, also claimed without a Product
  Sign-In session, as after a Sign in with Apple relaunch.

The `registration-apple` [Mock Mail Session](mock-mail-sessions.md) native journey
ends by sending a new message after a relaunch: the row says **Sending soon**, and
the synthetic provider's acceptance removes it from the Outbox, on iPhone and
iPad. CI does not run
this scenario; it is local native evidence.

Switching apps, locking the device, denied or expired background time,
interruption during a provider request, a system background delivery task after
ordinary termination with and without a network, and force-quit leaving a
message queued until reopening, on a real iPhone or iPad with a single resulting
Gmail, Microsoft and SMTP submission, remain release checks. The checks above use
synthetic background time and providers.

Deferred before release:

- native Mac send journeys;
- real Gmail delivery qualification against Apple Mail, Gmail and Outlook,
  including threading, inline images and large attachments;
- confirming against real Gmail that a Sent copy keeps the message's MIME boundary,
  so an unknown outcome can be reconciled (otherwise it safely stays unknown);
- native process termination at each delivery step on iPhone, iPad and Mac;
- real Convex claims between two signed Trusted Devices;
- VoiceOver qualification of Send, the Outbox rows, their live status and the
  unknown-outcome recovery actions.
