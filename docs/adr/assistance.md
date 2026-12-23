# Mail Assistance, enablement and Private Cloud Compute

- [ADR 0052: Keep Mail Assistance on device and input-bound](#adr-0052-keep-mail-assistance-on-device-and-input-bound)
- [ADR 0053: Keep Mail Assistance enablement device-local](#adr-0053-keep-mail-assistance-enablement-device-local)
- [ADR 0068: Allow device-local Background Message Summaries](#adr-0068-allow-device-local-background-message-summaries)
- [ADR 0075: Prefer Private Cloud Compute for separately authorized mail assistance](#adr-0075-prefer-private-cloud-compute-for-separately-authorized-mail-assistance)

## ADR 0052: Keep Mail Assistance on device and input-bound

[ADR 0059](platform.md#adr-0059-replace-the-client-for-a-shared-cross-platform-product) replaces the prototype's version 26 floor with version 27.
Privacy and model-unavailability requirements remain in force.

For planned Catch Up only,
[ADR 0068](#adr-0068-allow-device-local-background-message-summaries) supersedes the
explicit-invocation restriction for Background Message Summaries and permits
storage of their results in the encrypted local cache. The model itself retains
no persistence or network dependency; other assistance remains explicitly invoked.

### Post-launch Mail Commitments amendment — 2026-10-13

[ADR 0072](0072-allow-reviewed-post-launch-mail-commitments.md) adds a separate
user-authorized automatic-scan and persistent-review-queue exception for planned
Mail Commitments. It qualifies the blanket invocation and preview-lifetime
restrictions below only for that feature; Catch Up retention and all other
assistance contracts remain unchanged. It adds no launch requirement or claim of
implementation.

### Private Cloud Mail Assistance amendment — 2026-10-28

[ADR 0075](#adr-0075-prefer-private-cloud-compute-for-separately-authorized-mail-assistance)
adds a separately authorized PCC mode and scopes its exceptions to the local-only
input and network restrictions below. The existing on-device mode retains those
restrictions. The linked decision preserves the consent, safety and lifecycle
boundaries and defers background PCC.

### Context

Compose, response, and understanding features need a shared model boundary before they add user interfaces. Mail and Draft content is private, can contain adversarial instructions, and can change while inference is running. The application must also remain useful when the system model is unavailable.

Apple's Foundation Models framework is available only on iOS 26, iPadOS 26, and macOS 26. Its availability distinguishes device eligibility, Apple Intelligence configuration, and model readiness; locale support and generation failures expose additional language, resource, rate-limit, refusal, and context states.

### Decision

Raise every Apple target's deployment floor to version 26 and place generative assistance behind the product-owned `MailAssistanceEngine` protocol. The system adapter uses `SystemLanguageModel` with no tools and no prewarming. It creates a fresh session only after explicit invocation, gives the model fixed product instructions that treat all mail content as untrusted data, and supplies one typed JSON request containing the explicit user operation and bounded context.

An Assistance Context can contain only already-local authored Draft text, an explicit selection, recipient display information, and already-local source-message text. The engine has no provider, attachment, remote-content, Product Sync, backend, persistence, tool, or network dependency. Assistance Contexts above 24,000 characters or 32 source messages fail before inference.

Every request carries opaque Draft, selection, and Thread revision tokens plus its Mail Profile identity. The returned Assistance Preview carries the same values and is applicable only while all of them still match. Cancellation, failure, refusal, unavailability, and stale input produce no source mutation because the engine returns a value and never edits a Draft or message.

Map system availability and generation failures into product-owned states. A deterministic engine provides success, clarification, unavailable, failure, and cancellation behavior without a live model.

Translation remains outside the generative engine. A product-owned Translation boundary admits only one already-local message body or explicit Draft selection, then uses Apple's Translation framework through an explicitly presented system session. It exposes installed, downloadable, and unsupported pair states; preserves the original beside incoming translations; and applies an accepted Draft translation only through the existing one-step semantic editor mutation. Profile and input revision fences make late results unusable, while dismissal or Profile Lock cancels work and destroys retained Translation text.

### Consequences

- Mail remains usable when assistance is unavailable; child features decide how to explain the specific state.
- Opening a composer cannot start model preparation because this foundation is not connected to composer lifecycle and never calls `prewarm`.
- Downstream features must build Assistance Context explicitly and revalidate the returned preview before insertion or display.
- Profile-scoped device enablement and each Compose, Response, Understanding, and Translation capability remain separately reviewable on the shared boundary.
- Translation continues to require Apple's dedicated Translation framework rather than this generative engine.

## ADR 0053: Keep Mail Assistance enablement device-local

For planned Catch Up only,
[ADR 0068](#adr-0068-allow-device-local-background-message-summaries) permits
Background Message Summaries while the device-local, default-off enablement gate
is on. It supersedes the clauses below that enablement never starts inference and
all generation needs an explicit action, solely for this feature. Other
assistance retains those restrictions and the existing lifecycle protections.

### Post-launch Mail Commitments amendment — 2026-10-13

[ADR 0072](0072-allow-reviewed-post-launch-mail-commitments.md) adds a separate
user-authorized automatic-scan and persistent-review-queue exception for planned
Mail Commitments. It qualifies the blanket invocation and preview-lifetime
restrictions below only for that feature; Catch Up retention and all other
assistance contracts remain unchanged. It adds no launch requirement or claim of
implementation.

### Context

On-Device Mail Assistance can process private mail and Draft content only after an explicit request. A person may trust that processing on one device but not another, and a synchronized opt-in could silently enable it on a newly trusted device. Profile Lock must also prevent retained assistance state from surviving the transition to concealed content.

The feature must remain understandable when the system model is unavailable because of hardware eligibility, Apple Intelligence configuration, model readiness, locale support, or temporary resource pressure.

### Decision

Store Mail Assistance enablement as a device-local boolean keyed by Product Account and Mail Profile. It defaults off for each key, never enters Product Sync, and is cleared with other device-local Product Account data at sign-out.

Enabling the preference only exposes explicit assistance actions. It does not prewarm the model, check availability implicitly, or begin inference. Account Settings provides an explicit availability check and explains the product-owned unavailability state without changing mail behavior.

The assistance view model owns every active availability check, generation task, retained request, error, and preview. Disabling assistance, switching Profiles, or concealing the Profile cancels active work and clears those values. Unlocking the Profile does not restore a discarded preview. Quiet State suppresses proactive suggestions but does not block a person's explicit assistance action.

### Consequences

- Enabling assistance on one Profile or device does not enable it anywhere else.
- Product Account removal clears the account's device-local enablement keys.
- Mail remains fully usable when assistance is disabled or unavailable.
- Feature surfaces must call the engine only from an explicit action and must use the lifecycle owner so lock and Profile transitions cancel work consistently.
- A person must request generation again after Profile Lock or a Profile switch.

## ADR 0068: Allow device-local Background Message Summaries

Amended on 2026-10-10 following the product owner's answers on
[PR #814](https://github.com/unwired-dev/product/pull/814): summaries share the
Bounded Encrypted Body Cache budget and lifetime, as specified below.

### Post-launch Mail Commitments amendment — 2026-10-13

[ADR 0072](0072-allow-reviewed-post-launch-mail-commitments.md) adds a separate
user-authorized automatic-scan and persistent-review-queue exception for planned
Mail Commitments. It qualifies the blanket invocation and preview-lifetime
restrictions below only for that feature; Catch Up retention and all other
assistance contracts remain unchanged. It adds no launch requirement or claim of
implementation.

### Context

[Catch Up #807](https://github.com/unwired-dev/product/issues/807) presents the
Inbox as message bubbles, each showing a summary or a preview. Requiring a
separate generation action for each message would prevent summaries from being
ready while the person triages mail. The user explicitly authorized background
summaries and their device-local storage; [#808](https://github.com/unwired-dev/product/issues/808)
records this decision.

### Decision

Allow the [Background Message Summary](../domain/assistance.md) as the sole
exception to explicitly requested Mail Assistance. Generate it with Apple's
on-device system language model for one already-local message's new content,
removing quoted history first. Keep the input bounded and treat mail as untrusted
data. Do not fetch missing bodies, attachments, Inline Images or Remote Message
Content for inference, and do not add model tools or a cloud fallback.

Generation requires [Mail Assistance Enablement](../domain/assistance.md) on the
same device. The preference remains device-local, defaults off independently on
every device, never synchronizes and is cleared with Product Account removal.
The existing Product Account and Mail Profile ownership boundaries remain; this
decision does not add advanced Profiles to replacement launch scope. The
pre-implementation decision panel selected this gate unanimously (3–0:
`claude-fable-5-1`, `gpt-6.1-sol`, `gpt-6-astra`).

Store the result only beside its message body in the device's
[Bounded Encrypted Body Cache](../product/privacy-and-sync.md). Summary bytes
count toward that cache's existing device-wide limit. Remove the summary when
its body is evicted, the cache is cleared, or the message is deleted. Never
synchronize it, even as Product Sync ciphertext, send it to any server, or write
it into provider mail or Drafts.
The model binding returns a value; the local cache owns persistence, preserving
the model's independence from storage and network access.

Retain owner and input-revision checks before displaying or storing a result.
Disabling assistance or losing access to its owning account or Profile cancels
active work and rejects late results. Changed source content invalidates its
summary. Catch Up shows the message preview when assistance is disabled or
unavailable; ordinary mail remains usable. Foreground passes and OS-granted
background execution follow the [Catch Up requirements](../catch-up.md#summaries),
without an independently running Mac helper or a promise of iOS background time.

### Scope and supersession

For Background Message Summaries only, this decision supersedes the
explicit-invocation clauses of
[ADR 0052: Keep Mail Assistance on device and input-bound](#adr-0052-keep-mail-assistance-on-device-and-input-bound),
the clauses in
[ADR 0053: Keep Mail Assistance enablement device-local](#adr-0053-keep-mail-assistance-enablement-device-local)
that enablement never starts inference and surfaces must wait for an explicit
action, and the explicitly invoked launch-assistance restriction in
[ADR 0059: Replace the client for a shared cross-platform product](platform.md#adr-0059-replace-the-client-for-a-shared-cross-platform-product).

Explicit Understanding Assistance remains ephemeral and separately requested.
Compose, Response and Translation Assistance keep their explicit invocation and
acceptance rules. This exception does not authorize background Thread analysis,
automatic replies or edits, cloud inference, or synchronized generated text.
The version-27 deployment floors and platform availability checks remain.

### Consequences

- Each opted-in device generates its own summaries; devices may show different
  text or a preview while no summary is available.
- Background execution and model availability are best effort. Summaries cannot
  become a prerequisite for reading or acting on mail.
- Catch Up remains planned, with mobile first and macOS following. Stand-in
  summaries with real synced Gmail exercise the product interface; they do not
  qualify Apple's model or background execution on devices.
- Implementation must verify encrypted local retention within the body-cache
  limit and deletion on body eviction, cache clearing and message deletion,
  absence of network or Product Sync output, enablement, cancellation and
  stale-result handling. Native iOS, iPadOS and macOS 27 model and
  background-execution evidence remains required before release.

## ADR 0075: Prefer Private Cloud Compute for separately authorized mail assistance

The product owner confirmed [Private Cloud Mail Assistance](../product/private-cloud-mail-assistance.md)
on 2026-10-28. Retain the existing on-device mode and Mail Assistance Enablement
gate, and add a separate default-off, device-local Product Account and Mail
Profile opt-in that prefers Apple's Private Cloud Compute (PCC). A larger model
and broader relevant context can improve requested mail understanding and reply
quality, at the cost of sending authorized context off device and depending on
Apple's service, eligibility and daily quotas. The operational owner defines
the complete initial scope, lifecycle, follow-ups and release checks; this
accepted decision is not implementation or qualification evidence.

Use native Foundation Models sessions from the device to Apple's PCC, rather
than a product-backend inference service. Apple's
[integration guide](https://developer.apple.com/documentation/foundationmodels/adding-server-side-intelligence-with-private-cloud-compute)
provides the system model selection, availability and quota interfaces on OS 27.
Keep readable inference inputs, outputs and provider credentials out of the
product backend. This fits the Apple-API integration boundary in
[ADR 0067](0067-keep-native-code-to-a-minimal-vault.md); it does not transfer
shared application policy into native code. Managed-entitlement approval and
[developer eligibility](https://developer.apple.com/private-cloud-compute/)
remain prerequisites, alongside eligible Apple Intelligence devices and network
access. Their absence must not block core mail or the existing local mode.

Application-owned retrieval assembles relevant context within the authorized
operation and Profile. The PCC mode can fetch missing Thread content and admit
supported attachment content instead of inheriting the local engine's
already-local text restrictions. Larger inputs still need bounded stages with
source attribution and coverage checks; a larger context window does not ensure
factual accuracy or complete coverage. Treat mail and attachments as untrusted
data, preserve source-revision and lifecycle fences, and keep generated changes
behind explicit undoable acceptance. Compatible local fallback may handle
unavailability or exhausted quota only when it can complete the same operation,
with disclosure; refusal cannot trigger another-model retry. Do not silently
truncate context to make a request fit. Evaluation determines processing budgets
and reasoning settings without promising arbitrary-file support or fixed quotas.

### Scoped supersession

For this separately authorized mode only:

- [ADR 0052](#adr-0052-keep-mail-assistance-on-device-and-input-bound): replace
  the on-device-only, already-local bounded-text and attachment/network exclusion
  clauses for the operations and contexts authorized by the operational owner.
  The existing local mode retains its input limits and no-cloud-fallback contract.
- [ADR 0059](platform.md#adr-0059-replace-the-client-for-a-shared-cross-platform-product)
  and [ADR 0069](0069-expand-the-apple-launch-to-power-user-mail.md): qualify
  their retained on-device-only assistance requirement with this optional mode,
  without making PCC a core-mail or on-device release gate.
- [ADR 0073](0073-separate-external-agent-access-from-on-device-assistance.md):
  qualify its built-in assistance privacy boundary to include separately opted-in
  PCC. External Agent access and its consent, permissions and milestone remain
  separate; neither opt-in authorizes the other.

[ADR 0053](#adr-0053-keep-mail-assistance-enablement-device-local) remains the
enablement and lifecycle foundation; existing consent never grants PCC access.
[ADR 0068](#adr-0068-allow-device-local-background-message-summaries) and
[ADR 0072](0072-allow-reviewed-post-launch-mail-commitments.md) retain their
background on-device requirements. Background PCC is a deferred evaluation,
not authorization under this decision. Translation retains its dedicated Apple
Translation boundary. Other privacy, encryption, isolation, retention, delivery
and explicit-review requirements remain in force.

### Background features amendment — 2026-12-22

**Accepted by the product owner on 2026-12-23.** Nothing here is implemented yet.

Three built-in features may use PCC without a request for each result, each after its
own opt-in. All other background PCC stays deferred. The implementation order does
not change: these features follow the first PCC release and its
[entitlement](https://github.com/unwired-dev/product/issues/1452).

| Feature                                                                           | What it may send to PCC                                                                                                                                                                                                   | When                          | What the device keeps                                                                                                     |
| --------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ----------------------------- | ------------------------------------------------------------------------------------------------------------------------- |
| Automatic Summaries ([#1711](https://github.com/unwired-dev/product/issues/1711)) | Message text of Threads with new mail, from the selected Inboxes, no older than 30 days                                                                                                                                   | When new mail arrives         | Summaries for 30 days                                                                                                     |
| Morning Briefing ([#1768](https://github.com/unwired-dev/product/issues/1768))    | Messages from the selected Inboxes received since the previous scheduled briefing, at most the last 24 hours; that day's events from the selected calendar; reminders due that day, from all reminder lists on the device | Once a day at the chosen time | The latest briefing, until it is replaced or deleted                                                                      |
| Refresh Context ([#1779](https://github.com/unwired-dev/product/issues/1779))     | Up to 50 sent messages from the selected account, and text of the public web pages the person selected                                                                                                                    | Once a week                   | Writing preferences and knowledge until the person deletes them; copies of the sampled messages for 90 days from sampling |

**Consent.** Each feature has its own switch, off by default, for one Product Account
and Mail Profile on one device. It needs Mail Assistance Enablement and the interactive
PCC opt-in first; neither turns it on. Before it can be turned on, a review names every
source (accounts, calendar, reminders and web pages), the schedule, the limits and what
is kept, and explains when the feature may run in the background. Adding a source, or
raising a limit or a retention period, needs a new review. No earlier choice carries
over.

**Background running.** [ADR
0059](platform.md#adr-0059-replace-the-client-for-a-shared-cross-platform-product) still
applies. A Mac can run these features with every window closed, but not after Quit.
iPhone and iPad run them when the system allows. Running after Quit needs the separate
Mac helper that [#1768](https://github.com/unwired-dev/product/issues/1768) asks for,
which the person must turn on.

**Limits.** The amounts in the table are maximums. Attachments, other Profiles and
unselected accounts are never included. Before each run, and again before a result is
saved or shown, the feature checks that it may still read every source. If it has lost
access to one, it cancels work that uses that source and rejects its late results. A
missed run is not repeated: at most one catch-up run follows, within the same limits.
Scheduled times are best effort under [ADR
0013](notifications.md#adr-0013-accept-best-effort-background-mail-freshness). Requests
the person makes take priority over background work. When PCC is offline, at its usage
limit or refuses, the feature waits and says so. It does not retry with another model.

**Storage.** Results and sampled copies stay encrypted on that device. They never
enter Product Sync, the product backend, provider mail or logs. They are deleted when
their source account, Profile or Product Account is removed.

**Turning it off.** Disabling a feature, Mail Assistance or PCC, and Profile Lock,
stop its new requests, cancel active work and reject late results. Turning a parent
choice back on does not restart the feature. Turning off Automatic Summaries deletes
its summaries. The last briefing, and what Refresh Context saved, stay for the periods
above and can be reviewed and deleted.

**No other effects.** Mail, calendar, reminder and web text is untrusted data. These
opt-ins cannot send mail, change mail or events, accept Draft changes or grant any other
permission.

For these three features only, this amendment supersedes:

- the last paragraph of ADR 0075 above where it defers background PCC;
- the explicit-invocation clauses of
  [ADR 0052](#adr-0052-keep-mail-assistance-on-device-and-input-bound) and
  [ADR 0053](#adr-0053-keep-mail-assistance-enablement-device-local);
- the ephemeral-result rule, for the kept data listed in the table.

[Background Message Summaries](#adr-0068-allow-device-local-background-message-summaries)
in Catch Up, categorization, [Mail Commitments](0072-allow-reviewed-post-launch-mail-commitments.md)
and Translation keep their on-device requirements. When the first of these features
ships, the permission page must stop saying that background assistance stays on the
device.
