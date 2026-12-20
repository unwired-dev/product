# Implementation and review

## Model routing

Start development threads with the latest GPT Astra as lead. It owns scope,
claims, integration, verification and delivery with `full-stop`. These role
assignments override the global skills' model defaults in this repository.

- **Implementation:** Astra handles routine changes and code lookups directly.
  Delegate independent work to Astra, Claude Opus or Gemini Neon when it
  saves time. Give each delegate a boundary, acceptance criteria and checks.
  Keep concurrent edits disjoint.
- **Optimization:** delegate optimization work to the latest Gemini Neon.
  Give it a reproducible workload and a metric. Compare before and after
  under the same conditions and check for behavioral regressions. Report
  unmeasured results as deferred, not improvements.
- **Mechanical work:** delegate these steps to the latest GPT Luna or Claude
  Sonnet:
  - **Image capture:** screenshots and screen recordings for verification,
    including the app captures of the
    [design judge](design-judge.md#3-capture-the-app). Give it the states,
    devices, appearances and output paths.
  - **Figma frame exports:** the frame images for the design judge's
    [pairs](design-judge.md#2-export-the-frames).
  - **Long test runs:** native journeys, E2E and test suites. It watches for
    stalls, retries only as the
    [native validation guide](native-validation.md) allows and returns the
    logs and results.
  - **CI triage:** while babysitting a PR, it reads failed CI logs and
    summarises each failure. The lead decides reruns.

  These delegates report what they saw and judge nothing. The lead or the
  reviewer judges images, failures and fixes.

- **Review:** use a fresh, read-only GPT Astra delegate for each code, document
  or design review round, including rechecks. Neither the lead nor an
  implementation delegate reviews its own work.

In T3, resolve the latest available models with `orchestrator_capabilities`
before the first delegation in the thread. Use `delegate_task` with the selected
provider and model, not an inherited default. If a required model or delegation
is unavailable, report the blocked step rather than silently substituting
another model. The lead verifies the integrated result before independent
review. CI and automated PR reviews still follow [PR delivery](pull-request-babysitting.md).

### Capacity and handoff

Before delegating or retrying, check provider and harness signals for usage,
rate limits, context space and concurrency. Stay within reported limits,
including shared budgets across models. A catalog listing is not a quota.
When capacity is unknown, keep routine work other than
[mechanical work](#model-routing) with the lead and run at most
one delegate at a time. Never invent a quota or reset time.

| Capacity signal       | Action                                                                                                                |
| --------------------- | --------------------------------------------------------------------------------------------------------------------- |
| Astra low             | Reserve capacity for coordination and independent review. Prefer Opus or available Neon for implementation.           |
| Opus low or exhausted | Prefer Astra or Neon for implementation without spending their reserved capacity.                                     |
| Neon low              | Reserve it for optimization. Route ordinary implementation to Astra or Opus.                                          |
| Astra exhausted       | Pause work requiring Astra, including review and rechecks. Do not substitute another reviewer or ship without review. |
| Neon exhausted        | Continue independent work. Record optimization as deferred and keep any acceptance criterion that requires it open.   |

Use an alternative only for flexible implementation work and only within the
user's model choices. If no eligible model has capacity, pause that work.
Respect retry-after or reset signals; do not busy-retry or bypass a shared
limit. Keep briefs scoped to the relevant files and evidence. Before context
runs out or work changes hands, record the revision, edits, decisions, checks
and next unfinished step. Confirm the previous writer has stopped, reconcile
its changes and resume there. Reuse valid evidence; rerun affected checks
when inputs change.

## PR scope

Default to one PR for the full requested outcome. Include the changes to shared
logic, storage, adapters, affected clients, migrations, tests and documentation
that it needs. Review large changes by tracing the workflow across those layers.
File count, line count and the number of acceptance criteria are not reasons to
split. Keep unrelated work out.

Split when the request calls for it, outcomes ship independently, a real
dependency or approval blocks part of the work, or separate rollout or rollback
is necessary. Explain the boundary and deliver a complete, verifiable outcome
on the unblocked side. For example, implement resumable mailbox history with
checkpointing, restart, error recovery and their tests together. If the behavior
already works, identify the unmet criterion before proposing more permutations.

## Implement

1. Record `git status --short` and leave unrelated changes where they are. Use
   the task's open PR branch, otherwise its task branch, otherwise a new branch
   from the latest `origin/main`.
2. Write down the acceptance criteria and the checks that prove them. For UI,
   list every visible state you add or change with its Figma frame, or the
   nearest one for a [small change](#design-approval); that list
   feeds [design approval](#design-approval) and the [design review](#design-review).
   Name each place a provided native component (menu, popover, sheet, alert,
   button) will draw or anchor differently from its frame, and settle it
   before writing that code by the
   [native component rule](native-components.md#native-behavior-and-design).
   For a Swift port, start the [migration checklist](../architecture/swift-client-architecture.md#swift-migration-checklist)
   with the current consumers and protected outcomes.
3. Implement the agreed scope and its tests under the
   [testing policy](testing.md). For code, run
   `mise exec -- scripts/pre-handoff.sh`; it ends with one `pre-handoff: PASS`
   or `FAIL` line. Documentation changes check formatting, links and any
   affected command or example.
4. Commit a local snapshot.

## Review

Use the global `sol-loop` procedure on the committed snapshot, but replace its
reviewer with [Astra](#model-routing) in every round, including when invoked by
`full-stop`. Keep the round limits, findings ledger and approval criteria. Start
a new `delegate_task` with role `review`, mode `async` and high reasoning effort.
Give it the base and head, the request, acceptance criteria, deferred checks,
relevant architecture notes and ADRs, and the [checklist](#review-checklist).
The reviewer inspects the diff independently and starts no subagents.

Save the final report with the evidence. In the PR, name the actual reviewer
and verdict and record each finding's disposition. Fix every instance of a
confirmed defect in scope.

User-visible changes also pass the [design review](#design-review).

## Review checklist

Report a defect only when the change introduces or worsens it and the code you
read shows it is reachable, or, for documentation, when the code, a link or a
documented requirement shows the text is wrong. Defects in privacy, identity isolation, encryption,
data loss, Draft safety or duplicate delivery block the PR. Anything else
blocks only when it breaks a documented requirement or an item below.

CI already runs oxlint, oxfmt, `tsgo`, Effect diagnostics, Fallow, the changeset
gate and bundle checks; leave what they decide to them. A change that weakens a
check (a new `oxlint-disable`, `fallow-ignore`, lint override or skipped test)
needs a stated reason and the narrowest scope.

- **Requested behavior**: matches the issue and the requirements in
  [docs/product](../product/); adds no unrequested scope.
- **UI behavior**: check the [interaction defaults](#interaction-defaults)
  while the action is pending, interrupted and complete.
- **Swift migration**: verify the [port checklist](../architecture/swift-client-architecture.md#swift-migration-checklist)
  against the diff, including the last consumer and coverage for every retired risk.
- **Identity**: Product Sign-In, Trusted Device proof, mailbox authorization and
  key possession stay separate. Accounts are never merged by email. Missing keys
  on an initialized account recover through trusted-device approval or the
  Recovery Key, never through new keys or an implicit reset.
- **Isolation**: provider identities, mailbox and thread state, restored
  credentials and keys stay scoped to their owning account, connection, device
  and deployment.
- **Privacy and storage**: provider credentials and decryption keys stay
  device-local. The backend stores and relays only opaque ciphertext and the
  metadata its owning decision allows. Logs and diagnostics carry allow-listed
  fields only: no mail content, tokens or account identifiers.
  [ADR 0077](../adr/0077-remove-friction-that-privacy-does-not-require.md) lets
  the person keep a copy of the Recovery Key in iCloud Keychain, which never
  reaches the backend; a change that implements it follows that ADR.
- **Data loss**: durable adoption comes before cleanup, and crash or
  uncertain-write recovery comes before destructive cleanup or new keys. Synced
  Drafts and records keep conflicts and tombstones. An encrypted-data reset or
  device cleanup leaves provider mail untouched.
- **Rendering and transport**: messages render sanitized and isolated; remote
  content loads only with per-message consent over the isolated cookie- and
  credential-free path. Connections require TLS 1.2 or later with certificate
  and hostname checks. Notifications show generic content unless previews are
  explicitly turned on.
  [ADR 0077](../adr/0077-remove-friction-that-privacy-does-not-require.md)
  changes three of these rules as its issues ship: previews become the
  notification default, remote images can be allowed for one sender, and a
  mail server endpoint entered by hand may use a pinned certificate. A change
  that implements one of them follows that ADR.
- **Delivery**: the Outbox sends only from the originating device, after the
  Convex ownership claim and the Undo Send window. Offline queueing does not
  authorize provider submission, and an uncertain provider outcome never
  triggers an automatic resubmission.
- **Assistance**: runs on device over bounded local input, with no network or
  backend dependency. Explicit actions return an ephemeral preview; summaries
  and unaccepted outputs never sync or reach a server. Cancellation, refusal or
  staleness leaves mail and Drafts unchanged.
- **Untrusted input**: decoded with Schema at the boundary and fails closed.
- **Boundaries**: shared packages stay free of React, React Native, Expo and
  native modules; packages import each other by name per
  [packages/README.md](../../packages/README.md); one pnpm workspace and lockfile.
- **Failure paths**: every async action settles on rejection, leaving the UI
  retryable. A new component, flow or guard covers the same states and
  failure paths as the existing one it parallels. For Swift, use the
  [race and recovery examples](swift.md#reproduce-a-race-or-recovery-failure)
  to check what happens if navigation, ownership or a write changes mid-operation.
- **Tests**: prove the named behavior through public interfaces and run
  deterministically.

Turn a recurring defect into a test or lint rule rather than a longer checklist.

## Interaction defaults

For Swift, Expo and React Native macOS, include the applicable behaviors in
the acceptance criteria even when the issue only describes the final screen.
Follow the [design rules](../../AGENTS.md#design) and the feature's timing,
privacy and recovery requirements.

- **Respond immediately.** For reversible actions the store can reconcile,
  show the requested state optimistically. For example, [Archive](../gmail-inbox.md#organizing-mail)
  removes the row and offers Undo while the change settles. On refusal, remove
  only that change and reapply later edits to current data. For Send,
  permissions and permanent deletion, acknowledge input immediately and wait
  for confirmation before announcing success. If [delivery](../outbox.md)
  is uncertain, show that status and never resubmit on that basis.
- **Animate the result.** Use native transitions first. Make user-driven
  changes brief and interruptible. When search replaces or clears content,
  transition the results area as a unit, such as with a short fade. Keep the
  field, caret and keyboard focus stable. Follow the [motion specification](../product/interaction-motion.md#motion-specification)
  for row removal and Undo. Skip individual row animations during search
  replacement and background sync. With Reduce Motion, use opacity or an
  immediate update. Never wait for animation completion to commit an action.
- **Debounce expensive work once.** Echo every edit and clear immediately.
  Show saved matches as they arrive. [Gmail search](../gmail-inbox.md#searching-gmail-online)
  shows Searching from the first keystroke and waits 500 ms after the last
  edit before asking Gmail. Keep that delay in the search owner. On edit,
  clear, close or scope change, cancel the pending timer. Let an in-flight
  Gmail request finish, but discard its reply. Check the request identity,
  Mail Profile and view before publishing results, errors or loading state.
  Remove another Profile's content immediately, even during a transition.
- **Keep the screen usable.** During refresh, preserve valid content, reading
  position and selection where they still apply. Distinguish loading, partial
  results, failure and a confirmed empty result. Offer the supported recovery
  action, keep edits and prevent duplicate submissions. Make outcomes available
  to VoiceOver without moving focus or announcing every keystroke.

**Verify the interruption.** Delay a provider response. Undo or edit again,
then refuse the first change. Check that the latest intent survives. Hold
the first request for A, type B, then return to A. Finish the first A last
and check that it cannot overwrite the second. Close during the pause and
verify no request starts. Use controlled replies for state checks and a native
recording for motion. Repeat with Reduce Motion and check keyboard and
VoiceOver focus.

See Apple's guidance on [motion](https://developer.apple.com/design/human-interface-guidelines/motion),
[loading](https://developer.apple.com/design/human-interface-guidelines/loading),
[focus](https://developer.apple.com/design/human-interface-guidelines/focus-and-selection)
and [debouncing input](https://developer.apple.com/documentation/combine/receiving-and-handling-events-with-combine),
and React's [optimistic update examples](https://react.dev/reference/react/useOptimistic).

## Design approval

The Figma file already covers most of the app, so only a big change needs new
frames and the user's approval. Implementing existing frames needs neither.

- **Big:** a new screen, flow or component, or a rearranged layout, that the
  approved frames do not show; a change to a design token's value; a request
  for a visual design or a Figma proposal.
- **Small:** everything else, such as copy, an icon, a value, a spacing, or a
  state built from existing components and tokens. Build it from DESIGN.md and
  the nearest approved frame, without new frames. In the PR, name that frame and
  each difference the request makes from it. When the change sets a lasting rule
  or value, update DESIGN.md too.

When unsure, treat the change as big. A change to a privacy guarantee or an
accepted ADR still waits for the owner's [decision](#decisions), whatever its size.

For a big change, do the following:

1. Read [DESIGN.md](../../DESIGN.md). In the
   [Unwired Mail — Design](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T)
   file, add or update the frames for every affected screen and state on the
   `macOS · …`, `iPadOS · …` and `iOS · …` pages, in Light and Dark, with
   DESIGN.md's tokens, the file's components and SF Symbols. Put proposals
   awaiting approval on the platform's Review page, copying any approved frame
   they change so the approved design stays in place, and move approved
   sections to the page of their product area, named like
   "#1673 Send and Archive · approved 2026-11-11".
2. Run the [frame lint](figma-frame-lint.md) on every changed frame and fix
   what it reports.
3. Ask the user to review: link each changed frame, say what changed and why,
   list open questions and any lint finding you kept deliberately.
4. Write design-dependent code only after the user approves; other work can
   proceed meanwhile. Approval covers the sections the user names: move each
   one, renamed from its proposal label to "· approved <date>". Record the
   approved frame links in the issue and the PR, and write each decision the
   approval settles (an order, a rule, a removed control) into DESIGN.md or the
   owning product document in the same session.

The Figma steps of design approval need the Figma MCP server. If the lead
lacks access, delegate them to an [implementation model](#model-routing) with
access. Missing Figma access blocks design-dependent work.

## Design review

Applies to anything people see or hear in a maintained client: screens,
components, styles, copy, icons, motion, notifications and accessibility labels.

1. Find the frames for every changed screen and state, in Light and Dark.
   Enumerate the file's pages (`figma.root.children` through `use_figma`)
   before concluding a frame does not exist. A [small change](#design-approval)
   without its own frame uses the nearest approved one.
2. Capture the result on the Mac host and on iPhone and iPad Simulators, in
   Light and Dark and in each size class the design shows, using mock mail
   sessions under [native validation](native-validation.md).
3. Run the [design judge](design-judge.md) on those captures: an independent
   Astra delegate measures each against its frame export. Differences
   the frames show deliberately between platforms are intended.
4. Check what the frames cannot show: resize to window sizes the frame doesn't
   show (layouts hold, touch targets stay at least 44pt, content clears
   floating controls) and accessibility (contrast, target size, labels). When
   copy or accessibility labels change, update the native journey queries that
   find them; on macOS a disclosure needs the `button` role, not `header`.
   Where a frame differs from a product requirement, follow the
   [frames rule](../../AGENTS.md#design). A capture you could not take leaves
   its state not compared: say so in the PR, never that it matches.

## Decisions

The lead decides routine, reversible details within the acceptance criteria
and records material assumptions. Reserve the global `council` skill for
unresolved architectural decisions. Read `~/.agents/skills/council/SKILL.md`
when this rule applies. Use the three [implementation models](#model-routing) as read-only advisers
instead of the default panel. Apply [capacity limits](#capacity-and-handoff)
to the panel too. If needed, collect the three opinions sequentially, not by
substituting or skipping a member. Give them the question, options, recommendation,
code, ADRs and requirements. Record the decision and any disagreement in the
PR. Advice does not replace independent Astra review.

Changes to product scope, user-visible behavior beyond the request, privacy
guarantees or an accepted ADR still need the owner's decision: present the
concrete choice with the council's recommendation and continue independent
work while it is pending. Credentials, accounts, devices, paid services and
[design approval](#design-approval) are prerequisites only the user can give:
request them, because the council cannot answer them.
