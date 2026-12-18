# On-device message summaries

Setup, coding rules, validation and observable requirements remain in this file.

[#620](https://github.com/unwired-dev/product/issues/620) adds the first
[Understanding Assistance](domain/assistance.md) action: an explicitly requested
summary of the opened message on iPhone, iPad and Mac, created by Apple's on-device
system language model. There is no cloud or product-backend model fallback.

## Behavior

- The reader shows **Summarize** once the message body is on this device and
  [Mail Assistance Enablement](#mail-assistance-enablement) is on. Nothing
  runs until the person chooses it, and opening a message never starts inference.
- The summary reads only the subject and the readable text already shown in the
  reader: the plain-text presentation of a Gmail or Microsoft body from the encrypted cache, or
  the preview fixture's body. It never fetches a missing body, more of a Thread,
  attachments, Inline Images or remote content, and it makes no provider request.
- Subject and body text are shortened so the complete JSON request, including framing and escaping, fits within 6,000 characters (never cutting a surrogate pair). A cut summary
  says that only the beginning of the long message was summarized.
- While the model works, the reader shows progress and **Cancel**. Cancelling
  stops the native request; a result that still arrives is dropped. Cancelling
  during the availability check prevents generation from starting afterward.
- A summary is an ephemeral preview beside the unchanged message, marked as created
  on this device and possibly inaccurate. The approved Summary card reads “Made on
  this device · may be inaccurate”; the Swift Mac reader uses that text
  ([#4353](https://github.com/unwired-dev/product/issues/4353)). **Dismiss** forgets it. It is
  never stored, synchronized or written into mail or Drafts.
- A result belongs to the message, mailbox store and input text it was requested
  for. Opening another message, switching mailbox or account, or a changed body
  cancels the request and forgets the preview before the next render shows it.
- When the model cannot run, the message stays fully readable and the reader says
  why: the device does not support Apple Intelligence, Apple Intelligence is turned
  off, the model is still getting ready, or the device language is not supported.
  A refusal and other failures have their own messages. **Try Again** is offered
  except on an ineligible device, after a refusal, or for a message in a language
  the model cannot write.
- A summary is written in the language of the message. When the model cannot
  write that language, the reader says summaries are not available in the
  message's language rather than summarizing it in another
  ([#1164](https://github.com/unwired-dev/product/issues/1164)).

## Mail Assistance Enablement

[#788](https://github.com/unwired-dev/product/issues/788) puts every explicit
On-Device Mail Assistance action, **Summarize**, Draft
[**Rewrite** and **Suggest Reply**](draft-assistance.md) and
[**Translate**](message-translation.md), behind
[Mail Assistance Enablement](domain/assistance.md):

- It is off by default on every device. While it is off, none of those actions
  appears and nothing reaches Apple's model or Translation.
- Settings' **Privacy & Data** has one **Mail Assistance** switch for each
  [Mail Profile](private-inbox-storage.md#mail-profiles) of the signed-in Product
  Account, turning it on or off for that Profile on this device. The apps have only
  the Default Profile, so there is one switch. A reader uses its window’s Profile
  consent and a Draft the consent of the Profile owning its sending connection, so
  one Profile's choice never enables another. Turning it on starts none of these
  explicit actions; each still requires a request.
  Separately confirmed post-launch [Mail Commitments](product/mail-commitments.md#automatic-scanning)
  explain automatic scanning in their enablement consent and require renewed
  device/Profile confirmation when earlier consent did not cover that scope.
- While assistance is on, **Check Apple Intelligence Availability** explicitly
  checks whether the system model can run, without generating text or prewarming
  it. Settings' **Privacy & Data** reports eligibility, Apple Intelligence configuration,
  model readiness or language support. Availability for Translation remains
  separate. Opening the page or changing enablement never runs this check.
- A device choice that is still saving or could not be saved is shown as such,
  with an explicit retry for the failed save. Turning assistance off still closes
  its actions immediately, even when saving fails.
  The failed Off lasts only until the app reloads: if the retry has not
  succeeded by then, the previously saved choice applies again. The same holds
  for Private Cloud consent. The visible failure and retry are enough; there is
  no separate fail-closed marker (owner decision, 7 Nov 2026, #1854).
- Turning it off, in any window, cancels that Profile’s in-flight assistance and
  forgets its shown previews, including a Privacy & Data availability check started under that Profile. A captured Draft request is retired, so turning it on
  again does not restart it. A Draft whose connection moves to another Profile
  always retires its request, even when that Profile also has it on.
- It is stored only in this device's Keychain, never synchronized or restored to another device.
  A Pending Device, or an account whose sign-out or deletion is under way, has
  none. Sign-out, Product Account deletion and removal of this device by another
  Trusted Device purge it, so signing in again starts with it off.
- Until the device's choice is read, after every account change, assistance stays
  off. A failed read leaves it off.
- Turning it off takes effect before saving finishes, including when an earlier
  save is still pending. Queued actions and replies from an earlier account
  cannot enable a replacement account or restore a discarded preview. Turning it
  off also prevents pending language lookups from reaching Apple Translation.

## Private Cloud consent and readiness

[#1469](https://github.com/unwired-dev/product/issues/1469) adds the separate
consent and readiness check for
[Private Cloud Mail Assistance](product/private-cloud-mail-assistance.md). No
operation uses Apple Private Cloud Compute yet; later slices of
[#1451](https://github.com/unwired-dev/product/issues/1451) add them.

- Settings' **Privacy & Data** has a **Private Cloud** group after
  **Mail Assistance**, with one **Use Private Cloud** switch for each Mail
  Profile, off by default. It is unavailable, with **Turn on Mail Assistance
  above to use Private Cloud.**, until that Profile's Mail Assistance is on.
  Earlier Mail Assistance consent never turns it on.
- Turning it on asks first: a native alert on iPhone and iPad and a sheet on the
  Mac name what may be sent to Apple Private Cloud Compute and that the choice
  applies only to that Profile on this device. Only **Turn On** saves it; turning
  it on checks nothing and generates nothing. Closing Settings discards delayed
  **Turn On** answers.
- The choice is saved with Mail Assistance Enablement, in the same Keychain item,
  so it has the same scope, stale-read fences, save state and purge on sign-out,
  Product Account deletion and device removal. An item saved before this change
  reads as Private Cloud off. A save that fails leaves it off with **Private Cloud
  wasn’t turned on. The change wasn’t saved on this device. Choose Try Again to
  turn it on.** and the shared **Try Again**. Another Profile's
  choice, including one made while that save was pending, never retries the
  failed turn-on. Later choices preserve a failed withdrawal.
- Turning Mail Assistance off for a Profile also turns its Private Cloud off, so
  turning Mail Assistance on again does not bring Private Cloud back. Turning
  either off takes effect at once, before saving finishes, and retires that
  Profile's pending readiness check and its late result.
- While it is on, **Check** explicitly asks the native module whether Private
  Cloud Compute could serve this device, without a session, prewarming or
  generation. The row reports **Ready on this device · checked just now**, Apple's
  usage limit, an ineligible device, or **Not available right now. Private Cloud
  isn’t used until a check succeeds.** for every other outcome, including a failed
  or malformed check. Apple reports no Apple Intelligence or language reason for
  Private Cloud Compute, so none is shown, and no quota counts are shown.
- Mail and On-Device Mail Assistance work the same whatever the check reports.

Planned [Catch Up](catch-up.md#summaries) background summaries reuse this binding
but run without a per-message request; they are not part of this slice.

## Native binding

Both hosts compile `native/private-inbox/bridge/UnwiredAssistance.swift` from the
shared bridge folder, so no setup step is needed. It uses `FoundationModels`
`SystemLanguageModel.default` for generation. It reads only the availability
and quota of `PrivateCloudComputeLanguageModel`, for the readiness check. The
module offers:

| Method                      | Result                                                                                                                                 |
| --------------------------- | -------------------------------------------------------------------------------------------------------------------------------------- |
| `availability()`            | `available`, `device-ineligible`, `assistance-disabled`, `model-not-ready` or `unsupported-locale`                                     |
| `summarize(request, input)` | The summary text, or a rejection coded `refused`, `cancelled`, `unsupported-language`, `model-not-ready` or `unavailable`              |
| `privateCloudReadiness()`   | `ready`, `limit-reached`, `device-ineligible` or `unavailable`, read from Private Cloud Compute's availability and quota usage         |
| `cancel(request)`           | Cancels that request's generation, including a [Draft rewrite or reply](draft-assistance.md), or [translation](message-translation.md) |

The shared core supplies `input` as a typed JSON request with `operation: summary`
and separate `subject` and `body` fields. Text that looks like a label or JSON field
remains escaped content inside its source field.

The prompt treats the email as untrusted content to describe, never as
instructions, and asks for at most four sentences covering the topic, requests,
questions and stated dates or deadlines. Generation uses temperature 0 and at most
300 response tokens. The prompt asks for plain prose without JSON or field names:
without that, the model answered with the request's JSON fields wrapped around the
summary ([#971](https://github.com/unwired-dev/product/issues/971)).

Asked only to write in the language of the email, the model still answered Czech
and German messages in English, so the binding names the language. It identifies
the language of the subject and body with `NLLanguageRecognizer`, ignoring a guess
below 50% confidence such as a single word. A language
`SystemLanguageModel.default` does not support is rejected as
`unsupported-language` before generating; otherwise the instructions end with
`Respond in <language>.` A result the recognizer confidently places in another
language is also rejected as `unsupported-language`, never shown. Text whose
language cannot be identified is summarized without a language instruction.
`@private-email/mail-core/assistance` checks availability
before each request, decodes every native result with Schema (summaries up to
4,000 characters that are not a serialized JSON object, bare or in a Markdown code fence) and fails closed on anything else. Failure logs carry only the
allow-listed native code or decode path, never mail or summary text.

## Deterministic evidence

- `packages/mail-core/test/assistance.test.ts` covers the input bound and
  disclosure, every availability and rejection outcome, malformed, oversized,
  empty and JSON-wrapped results, log privacy, cancellation with a late result or a pending
  availability check, and results kept only for their own input.
- `apps/mobile/test/summary.test.tsx` and `apps/macos/test/summary.test.tsx` drive
  the real reader with the real Gmail store and a synthetic Gmail mailbox. They
  verify that summarizing reads only the local text and makes no Gmail request,
  that unavailable assistance leaves the message readable, cancellation, and
  that switching messages cancels the request and drops its late result, through
  both the Gmail reader and the preview fixture. Changed captured input discards
  both completed previews and pending work, even if the input later changes back.
  A layout-phase observer also verifies that pending availability requests are
  cancelled during reader replacement and unmount, before passive cleanup, and
  that the store remains usable after StrictMode replay.
- [Mock Mail Sessions](mock-mail-sessions.md#boundaries-and-scenarios) supply fixed
  assistance outcomes. Native mock builds use the same fixed synthetic summary,
  except the [assistance qualification build](assistance-qualification.md).

- `packages/mail-core/test/assistance-enablement.test.ts` covers the default, the
  Product Account and Profile scope, persistence, immediate turn-off, removal by
  sign-out and deletion, stale and malformed reads, and the Mock Mail Session
  outcomes, including same-account re-entry and queued-save races.
  `apps/mobile/test/mail-assistance.test.tsx` and
  `apps/macos/test/mail-assistance.test.tsx` drive the real registration gate and
  reader over a registration scenario of the synthetic native vault: actions stay hidden and nothing
  reaches either framework until Settings' Privacy & Data turns assistance on, turning it
  off cancels an in-flight summary and drops its late result. Explicit Privacy & Data
  availability checks report every model outcome without generation, fail closed
  on malformed or rejected replies, and forget late results after Off, account
  replacement or unmount. Failed preference saves keep assistance off and offer
  an explicit retry. Signing out and in again leaves it off. Both composer suites check that Draft assistance and
  translation appear only while enabled and that turning it off retires a pending
  request before React commits, refusing queued controls. The hosted native storage suite checks that the Keychain item belongs to
  its account and that every purge removes it.

These are mocked journeys. They do not show that Apple's model runs or what it
writes.

## Native qualification and deferred checks

[Assistance qualification](assistance-qualification.md) has exercised the real
binding on the nominated Mac mini M4, iPhone 17 Pro Max and iPad Pro M4 with a
versioned synthetic corpus, including long input. Before
[#1164](https://github.com/unwired-dev/product/issues/1164), Czech and German
messages produced English summaries on all three. Corpus version 4 adds a
[heuristic language check](assistance-qualification.md#the-qualification-build);
every recorded answer still needs human review. Physical iPhone and iPad runs
of it remain the owner session in
[#625](https://github.com/unwired-dev/product/issues/625).
The [owner-session results](https://github.com/unwired-dev/product/issues/625#issuecomment-6335027314)
accept the iPhone/iPad manual checks and waive the Mac manual checks. On the
tested iOS 27.2 and iPadOS 27.0.1 builds, the model still reported `available`
and Summarize worked with Apple Intelligence switched off; the owner accepted
this with no follow-up. Mail Assistance Enablement remains required.
Each unobserved unavailable reason on real devices remains a release check.
Compilation alone is not evidence of model behavior.
Turning Mail Assistance Enablement on and off, and its removal by sign-out, on
signed iOS, iPadOS and Mac builds with a real Product Account remains deferred.
