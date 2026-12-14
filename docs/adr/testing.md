# Test isolation and provider qualification

- [ADR 0060: Pair mocked mail journeys with real integration evidence](#adr-0060-pair-mocked-mail-journeys-with-real-integration-evidence)
- [ADR 0049: Use a risk-weighted test portfolio](#adr-0049-use-a-risk-weighted-test-portfolio)
- [ADR 0032: Use only synthetic mail in test environments](#adr-0032-use-only-synthetic-mail-in-test-environments)
- [ADR 0033: Bootstrap mail tests without external Product Account authentication](#adr-0033-bootstrap-mail-tests-without-external-product-account-authentication)
- [ADR 0037: Keep mail-test control outside the app](#adr-0037-keep-mail-test-control-outside-the-app)
- [ADR 0035: Isolate mail testing in harness-owned simulators](#adr-0035-isolate-mail-testing-in-harness-owned-simulators)
- [ADR 0042: Fail closed when mail-test cleanup ownership is uncertain](#adr-0042-fail-closed-when-mail-test-cleanup-ownership-is-uncertain)
- [ADR 0038: Use a dedicated Google Workspace test tenant](#adr-0038-use-a-dedicated-google-workspace-test-tenant)
- [ADR 0039: Isolate Gmail testing in a Provider Test Project](#adr-0039-isolate-gmail-testing-in-a-provider-test-project)
- [ADR 0040: Split automated Gmail push testing at APNs](#adr-0040-split-automated-gmail-push-testing-at-apns)
- [ADR 0041: Broker provider compatibility through protected workflows](#adr-0041-broker-provider-compatibility-through-protected-workflows)
- [ADR 0034: Use GreenMail standalone for local mail testing](#adr-0034-use-greenmail-standalone-for-local-mail-testing)
- [ADR 0036: Generate mail-test certificates per environment](#adr-0036-generate-mail-test-certificates-per-environment)

## ADR 0060: Pair mocked mail journeys with real integration evidence

Use deterministic Mock Mail Sessions for repeatable journeys and failure cases
with synthetic identity, mail and AI. They cannot qualify authentication,
provider APIs, persistence or native bindings. Exercise those integrations
separately. For Gmail, use controlled responses for protocol contracts and
protected accounts for live compatibility. [ADR 0069](0069-expand-the-apple-launch-to-power-user-mail.md) replaces Gmail-only
scope with the launch provider matrix and its specific evidence waivers.

[#1371](https://github.com/unwired-dev/product/issues/1371) removed the Swift
prototype, tests, local harness and assistance workflow. Use maintained-host CI,
not the retired Core Mail Loop or disabled SwiftMail workflow, as the merge gate.
Retain or replace coverage for data loss, duplicate sends, identity isolation,
encryption, backend contracts and critical journeys. Keep production credentials
and real mailboxes out of mocks.

## ADR 0049: Use a risk-weighted test portfolio

Related issue: `#297`.

Amended on 2026-09-28 at the maintainer’s request: prefer integration and end-to-end tests, with only the minimum unit tests needed for risks those layers cannot cover reliably or efficiently. This replaces the default preference for the cheapest reliable test layer.

Tests are admitted and retained when they protect a credible product risk through observable behavior. Test count and line coverage are evidence inputs rather than targets; duplicated mechanics, implementation-detail assertions, fixture echoes, incidental scheduler checks, and coverage for superseded behavior may be consolidated or retired when the protected risk is preserved or no longer exists.

Privacy and security boundaries, data loss, incorrect delivery, irreversible state changes, concurrency and recovery, migrations, and external contracts remain merge-blocking. Fast deterministic tests run for affected changes, while expensive performance, compatibility, visible-journey, live-provider, and physical-device evidence runs conditionally, on a schedule, or before release according to the risk it covers. This accepts less duplicated diagnostic granularity in exchange for faster feedback, lower maintenance cost, and investment in stronger boundaries such as the visible Core Mail Loop.

Operational test selection, admission, retirement, validation and feedback budgets live in [the testing policy](../agents/testing.md).

## ADR 0032: Use only synthetic mail in test environments

Every Local Mail Test Environment and Provider Test Mailbox uses only Synthetic Test Messages; personal mail, production mail, and content derived from either are prohibited even when anonymized. This gives up captured real-world samples in favor of a durable privacy boundary, safe agent access, reproducible scenarios, and fixtures that can be reviewed and committed without risking disclosure of private mail.

## ADR 0033: Bootstrap mail tests without external Product Account authentication

Isolate the Test Product Account and preauthorized mailbox from external
Product Account authentication. Keep the bootstrap test-only, guarded at build
time and absent from release builds. Cover real sign-in separately.

## ADR 0037: Keep mail-test control outside the app

The harness owns scenario selection, seeding, inspection, reset and cleanup.
The app must not expose a production fixture loader, control server, provider
bypass or reset backdoor. [ADR 0060](#adr-0060-pair-mocked-mail-journeys-with-real-integration-evidence) permits simulated providers only in
isolated Mock Mail Sessions; visible journeys still use the product interface.

## ADR 0035: Isolate mail testing in harness-owned simulators

Keep disposable test devices separate from persistent manual sandboxes and
ordinary simulators. Isolate app data, Keychain and certificate trust per run;
never change trust on the developer Mac. Remove only verified owned resources.
The retired harness's simulator model is not a current device requirement.

## ADR 0042: Fail closed when mail-test cleanup ownership is uncertain

The Mail Test Harness may terminate, delete, or reset only resources identified by a valid Mail Test Ownership Record and must fail closed when exact ownership cannot be proven. Interrupted or ambiguous cleanup leaves a reported orphan for an explicit ownership-checked recovery command rather than matching processes, simulators, or files by a broad name or pattern. This accepts occasional manual cleanup to prevent an automated run or agent from damaging unrelated developer state.

## ADR 0038: Use a dedicated Google Workspace test tenant

### Consumer Gmail amendment, 2026-10-29

The owner's decision in [#1527](https://github.com/unwired-dev/product/issues/1527)
supersedes the Workspace, organization-owned domain and internal OAuth requirements
of the original decision. Gmail qualification uses dedicated project-controlled consumer accounts
with External OAuth under the [operational runbook](../gmail-provider-test-tenant.md).
That runbook owns provisioning, scope and readiness requirements. Synthetic-only
mail, protected credentials, isolated test resources and real provider/native
evidence remain required. This amendment does not change Microsoft or IMAP/SMTP
certification requirements or qualify Workspace administrator policies.

## ADR 0039: Isolate Gmail testing in a Provider Test Project

Keep OAuth clients, Gmail quotas, Pub/Sub routes and credentials separate
from production. Test runs cannot consume production quotas or enter production
push routes. The consumer-account amendment in [ADR 0038](#adr-0038-use-a-dedicated-google-workspace-test-tenant) changes provisioning,
not project isolation. Neither is required for local IMAP/SMTP development.

## ADR 0040: Split automated Gmail push testing at APNs

Automated Gmail compatibility testing proves real watch registration, Pub/Sub delivery, isolated Convex routing, and the exact APNs background-push payload, then injects that payload into a Mail Test Device to prove device-side history synchronization. It does not claim to test live APNs transport; a manual physical-device pre-release check owns that remaining seam. This trades a single uninterrupted automated path for deterministic hosted-CI coverage of both sides without disguising simulator injection as production push delivery.

## ADR 0041: Broker provider compatibility through protected workflows

Autonomous agents request Provider Compatibility Runs through a protected, serialized GitHub Actions workflow and receive only redacted Mail Test Evidence. Environment-scoped secrets remain inside that workflow, which owns scenario execution and cleanup and permits only one run against the shared Provider Test Accounts at a time; agents never receive reusable Gmail, Workspace, Google Cloud, or Convex credentials. This accepts less convenient local debugging to reduce credential exposure and eliminate concurrent mutation of shared provider mailboxes.

Gmail account provisioning and readiness follow the
[operational runbook](../gmail-provider-test-tenant.md), as amended by the owner
on 2026-10-29 in [ADR 0038](#consumer-gmail-amendment-2026-10-29).

## ADR 0034: Use GreenMail standalone for local mail testing

**Retired with the harness.** GreenMail supplied isolated IMAP/SMTP without
external forwarding. It is not a maintained setup step or provider evidence.

## ADR 0036: Generate mail-test certificates per environment

**Retired harness.** Each environment used its own short-lived, self-signed,
hostname-valid certificate, trusted only on its test device. No permanent
repository trust anchor or committed private keys. Keep generated keys isolated
until ownership-checked cleanup; never relax production TLS for tests.
