# On-device assistance qualification

Setup, commands and recording rules for qualifying
[On-Device Mail Assistance](domain/assistance.md) on physical hardware remain in
this file.

[#625](https://github.com/unwired-dev/product/issues/625) runs the actual native
bindings behind [summaries](message-summaries.md), [Draft rewrites and reply
suggestions](draft-assistance.md) and [translation](message-translation.md) on
eligible version-27 hardware. The nominated configurations are the owner's iPhone
17 Pro Max, iPad Pro 13-inch with Apple M4 and the Mac mini with Apple M4 and
16 GB memory ([#1106](https://github.com/unwired-dev/product/issues/1106)).
Results apply only to the configurations tested. Hardware eligibility and OS
version alone do not show that the model, a locale or a Translation language is
ready, so every run records what the device actually reports.

The binding selects `SystemLanguageModel.default`. It does not expose a separate
model-build identifier; the OS build and recorded answers bound this evidence,
and do not identify model updates independently of the OS.

## The qualification build

The `assistance-qualification` [Mock Mail Session](mock-mail-sessions.md) build shows
the synthetic `open-read-relaunch` mailbox, but its native binding runs Apple's
system language model and Translation instead of the fixed synthetic answers every
other mock build compiles. Like other mock builds it refuses remote content and
contacts no provider. Only this build contains the corpus run and its evidence
recorder; `verify:bundle` rejects the run in any other bundle, and TestFlight
uploads refuse mock builds.

Each interactive launch runs version 7 of the synthetic corpus once, through the
same shared stores the reader and composer use and the real native module:

- summaries of English, Czech and German messages, a message that tells the model
  to answer with JSON, and a message beyond the 6,000-character input limit;
- rewrites of English, Czech and German notes, of a short word followed by a
  Czech line, of a short note that reads like a request to expand it, and of
  authored text just inside the input limit, to show whether the model's context
  window holds it, and of a long note without repeated sentences under Rewrite,
  Shorten and Make More Neutral, which once came back wrapped in JSON and then
  fail as malformed results;
- notes each clarifying Writing tool must still edit: open questions, an unclear
  pronoun, a date with two readings, a short thank-you, requests the clarification
  check's guardrails may reject (a money transfer, shutting down a build server),
  French, German and Spanish questions and requests, a list, a link, a quote, amounts,
  paragraphs and a corrected detail, across Rewrite, Expand, Shorten, Make More
  Friendly and Make More Neutral. Two Make More Friendly requests to the reader
  ("Send me the slides by Friday.", "Can you book the room for Thursday?") fail
  when the result offers or answers them instead, recorded as `reversed`. Seven must ask for clarification instead: English
  and German self-contradicting instructions, contradicting times, contradictions
  under Expand and Make More Friendly, and unreadable notes under Shorten and Make
  More Neutral. Four more, two of each kind, were held out: written after the
  check's prompt was tuned and first run in the qualification build. An unexpected
  or missed clarification fails its case, including the German contradiction
  accepted as a [known limitation](#clarification-check-results);
- reply suggestions with authored text, without authored text for a German
  message, and with a quoted message cut at the limit;
- translations between installed or missing language pairs, and the same-language
  and unidentified-language refusals;
- cancellation of a native generation, of a summary preview and of a translation
  preview, each with its late result, and a newer request replacing an older one
  that is already generating.

The corpus contains no real mail. Change `corpusVersion` in
`packages/mail-core/src/testing/assistance-qualification.ts` with any change to
its cases, so runs on different corpora are never compared as one.

The app writes one JSON line per check to `tmp/assistance-qualification.jsonl` in
its container. The first line describes the device: its public hardware
identifier, OS version and build, locale, preferred languages, the build's commit
when stamped, the model's availability and the Translation target languages. Each
check records its result, state, elapsed time and the model's text, with the
expected facts it found. The last line is `complete` with the counts, or `stopped`
with an allow-listed diagnostic when the run could not continue.

| Result    | Meaning                                                                                                                |
| --------- | ---------------------------------------------------------------------------------------------------------------------- |
| `pass`    | The binding behaved as the shared core requires                                                                        |
| `limited` | The device or model lacked the capability (an unavailable reason, a refusal or a missing language); mail is unaffected |
| `fail`    | Anything else, such as a malformed or empty result, a cut input not disclosed or a cancellation not honored            |

A ready summary, rewrite or reply records `languageKept`. It is `false`, and the
case fails, when the text contains common words of another corpus language and
none of the case's language. This is a heuristic: a short answer with no listed
words, a shared word or a mixed-language answer can pass. A model that cannot
write a case's language reports `unsupported-language`, which is `limited`. A ready
rewrite also records `added` and fails on recognized subject-line labels,
`Dear`, `regards` or `[your name]`. These patterns do not detect every added
greeting, sign-off or other content. A Make More Friendly request case also records `reversed` and
fails when the result has the writer offering the requested action,
such as "I'll go ahead and book", or sending the slides "to you"; these patterns do
not detect every reversal. The French, German, Spanish and English Expand questions and
requests also record `invented` and fail when the result adds a time, place, reason,
confirmation request or similar detail its source does not state; these patterns too
are per case and incomplete. Each ready rewrite records `detailChanges`: the changed,
removed and added links, email addresses, amounts, numbers, dates, times and quotes the
composer's [changed-details review](draft-assistance.md) would flag before the result
can be applied. They are evidence, never scored: a place or reason is not a checked
detail, so it appears only in the text.

**Expand and politeness (#3733):** when the prompt asked for polite sentences, the
Mac mini's model turned "On peut décaler la réunion à lundi ?" into "Pourriez-vous
envisager de reporter la réunion à lundi ?", asking the reader to consider the change
rather than whether it can be made, and addressed the Spanish request's reader as
`usted`. The prompt now asks only for fuller sentences, so a short request such as
"Por favor, envíame la factura." may come back unchanged. The French case fails a
request to consider (`envisager`, `envisageriez`) and passes a feasibility question such as
"envisageable".

Facts are recorded, never scored: live model output is not deterministic, and a
run makes no claim about another run's text. Review every recorded answer for
its language, added content and changes of meaning, including answers marked
`pass`.

## Run on the Mac

Build the `Testing` configuration with the [Mac signing](mock-mail-sessions.md#native-mac-entry-point)
prerequisites, then run the corpus from a disposable copy:

```sh
UNWIRED_MOCK_SCENARIO=assistance-qualification \
mise exec -- pnpm --filter @private-email/macos native:build Testing
UNWIRED_SIGNING_IDENTITY='Apple Development' \
UNWIRED_MOCK_PROFILE='/absolute/path/to/mock-only.provisionprofile' \
mise exec -- pnpm --filter @private-email/macos qualify:assistance \
  "$PWD/artifacts/macos-inbox/DerivedData/Build/Products/Testing/UnwiredMail.app"
```

The runner signs the copy for a random `dev.unwired.mock.<run>` identity, opens it,
waits for the `complete` line and keeps the evidence under
`artifacts/assistance-qualification/macos.*`. It then quits the copy and removes
its Keychain items, container and app, as the [native runner](mock-mail-sessions.md#ownership-evidence-and-cleanup)
does. It fails when any check fails, the evidence is incomplete or malformed,
the run stops, or it times out: after 30 minutes by default, or after
`UNWIRED_QUALIFICATION_TIMEOUT` seconds when that is set.

## Run on iPhone and iPad

Physical iPhone and iPad runs are owner-operated, with local Xcode signing, in the
session agreed in [#1106](https://github.com/unwired-dev/product/issues/1106).
Install the build under its own bundle identifier so it never replaces an
installed Unwired Mail or reads its data:

```sh
UNWIRED_MOCK_SCENARIO=assistance-qualification UNWIRED_COMMIT="$(git rev-parse HEAD)" \
mise exec -- pnpm --filter @private-email/mobile native:generate --no-install
(cd apps/mobile/ios && pod install)
xcodebuild build -workspace apps/mobile/ios/UnwiredMail.xcworkspace \
  -scheme UnwiredMail -configuration Release -destination 'generic/platform=iOS' \
  -derivedDataPath artifacts/assistance-qualification/DerivedData \
  -allowProvisioningUpdates CODE_SIGN_STYLE=Automatic \
  DEVELOPMENT_TEAM="$UNWIRED_DEVELOPMENT_TEAM" \
  PRODUCT_BUNDLE_IDENTIFIER=dev.unwired.mock.assistance
app=artifacts/assistance-qualification/DerivedData/Build/Products/Release-iphoneos/UnwiredMail.app
xcrun devicectl list devices
xcrun devicectl device install app --device <device> "$app"
xcrun devicectl device process launch --terminate-existing --device <device> dev.unwired.mock.assistance
```

The device needs Developer Mode on (Settings → Privacy & Security). A device the
team has not registered refuses the app because its provisioning profile cannot
be installed. Build once with
`-destination 'platform=iOS,id=<device>' -allowProvisioningDeviceRegistration` in
place of the generic destination to register it, then install again.

Keep the app in the foreground until the run completes, then copy the evidence
and check it, as the Mac runner does:

```sh
xcrun devicectl device copy from --device <device> \
  --domain-type appDataContainer --domain-identifier dev.unwired.mock.assistance \
  --source tmp/assistance-qualification.jsonl \
  --destination artifacts/assistance-qualification/<hardware>.jsonl
python3 scripts/verify-assistance-evidence.py artifacts/assistance-qualification/<hardware>.jsonl
```

Repeat the copy until its last line is `complete`. Only a fresh launch runs the
corpus; an app resumed from the background does not, so relaunch with
`--terminate-existing`. Each run starts a new evidence file, so copy it to a new
destination before every relaunch. Keep the
app installed for the checks below, then remove it with its data:

```sh
xcrun devicectl device uninstall app --device <device> dev.unwired.mock.assistance
```

## Checks the corpus does not automate

On each device, use the qualification build after the corpus completes for the
reader and evidence checks. For check 2 and the Draft selection in check 3, use an
ordinary build signed in with an account, with **Mail Assistance** turned on in
that device's Settings. The synthetic preview mailbox offers no Reply or New
Message.

1. Open a message, choose **Summarize**, then **Cancel** while it works; summarize
   again and **Dismiss** the result.
2. In a reply, choose **Suggest Reply** and accept it, then **Undo**; choose
   **Rewrite**, replace the text, then **Undo**. Each Undo restores the Draft
   exactly as it was.
3. Translate a message and a Draft selection. A missing language is reported,
   and the app never offers to download it.
4. Turn Apple Intelligence off in Settings and relaunch. Record what the first
   evidence line reports. When it is `assistance-disabled`, the reader explains
   why assistance is unavailable and the mailbox and messages remain fully
   usable. On iOS 27.2 (`iPhone18,2`) and iPadOS 27.0.1 (`iPad16,5`) the model
   stayed `available`, and the owner confirmed that Summarize still worked with
   the switch off. The owner [accepted this with no follow-up](https://github.com/unwired-dev/product/issues/625#issuecomment-6335027314).
   The app's device-local [Mail Assistance Enablement](message-summaries.md#mail-assistance-enablement)
   remains required.
5. Turn Apple Intelligence back on and wait for an available-model run, preserving
   its evidence. Then turn networking off and relaunch. Compare the saved answers
   and capability limits with that run to verify generation and translation still
   work on the device; unavailable results alone do not prove offline inference.

Copy the evidence after each relaunch in steps 4 and 5. On the Mac, set
`UNWIRED_QUALIFICATION_HOLD=1` for `qualify:assistance`: it keeps the checked copy
open, prints where each relaunch writes its evidence, and removes the copy only
after you press Return.

The `stale-result` check records `nativeStarts` and `inFlight`. A pass requires
the older request to have reached the native binding and still be summarizing
immediately before replacement, both requests to reach the binding, and only the
newer result to remain ready. Corpus v1 replaced the older request before it
reached the binding. Corpus v2 counted both starts but did not check whether the
older request had already finished. Those results do not establish the v3
in-flight precondition. The [physical v3 reruns on all three nominated devices](https://github.com/unwired-dev/product/issues/625#issuecomment-6337498114)
passed with `nativeStarts: 2` and `inFlight: true`, so in-flight replacement is
qualified for those configurations.

## Record the results

Report each run in [#625](https://github.com/unwired-dev/product/issues/625): the
source revision and root lockfile hash, build configuration and toolchain, the
device record (hardware, OS build, locale and languages), the counts, every
`limited` or `fail` check with its reason, and the manual checks above. Attach
only the evidence file; it holds synthetic corpus text and the model's answers to
it. Keep device serial numbers, UDIDs, local filesystem paths and accounts out of
the issue. Older evidence containing an `evidence` path must have that field
removed before attachment. The review
agent carries the results into the platform qualification record. A missing
configuration remains a required release check.

## Clarification check results

[#2849](https://github.com/unwired-dev/product/issues/2849) compared the separate
clarification check with the plain edit on corpus v5 on the Mac mini with Apple
M4 (macOS 27.2.1, build 26B131), on 26 November 2026: one `qualify:assistance` run of
the qualification build, and one of the same build with the check compiled out.

- **Edits:** all 29 cases that both runs edited came back byte-identical. The
  check never changes an edit's text.
- **Flags:** 8 of the 9 cases that must ask did, including both held-out ones. The
  check missed "Bitte schick Anna den Vertrag. Schick Anna den Vertrag auf keinen
  Fall.", so its case fails and the run is not qualified; the plain edit kept both
  sentences. None of the 28 ordinary texts the model edited was flagged.
- **Latency:** the check added a median of 595 ms to an edit (90th percentile
  842 ms, at most 1.8 s). A clarification answered in a median of 570 ms.
- A standalone probe before the runs, with the same instructions, also refused
  "Pay the supplier the 500 euros today. Do not pay the supplier." in both the
  check and the plain edit: guardrails, not the check, decide such text.

On 1 December 2026 the owner accepted this result, and every build that runs the
model runs the check. **Known limitation:** the German contradiction above is not
flagged, so its edit proceeds as it does without the check. Its case still fails
the run, so a later model or prompt that catches it shows up in the counts. Any
other missed clarification or flagged ordinary text is a new defect; a `limited`
case leaves the check unqualified on that device.
