# Swift architecture rules

These rules apply to Swift in `native/mail-client`, `native/private-inbox` and
`apps/apple`. They condense the [Swift client architecture](../architecture/swift-client-architecture.md)
and ADRs [0081 and 0082](../adr/platform.md#adr-0081-port-the-apple-clients-to-one-swift-engine)
for authors and reviewers, including CodeRabbit. Where they disagree, the
architecture document wins; correct this guide in the same PR.

## Module boundaries

[`imports.json`](../../apps/apple/imports.json) lists each target's allowed
first-party imports. The [graph check](../../apps/apple/check-graph.rb) compares
it with the manifests and app targets, and the package tests check source
imports. A new import, dependency or exception updates that table and is
justified in the PR.

- `MailEngine` never imports `AppleAdapters` or `PrivateInbox`. It names the
  capability it needs in `MailDomain`; the adapter implements it.
- `MailDomain` holds immutable, `Sendable` values and narrow capability
  protocols. No UI, storage, SDK objects, credentials, keys, tokens or mutable
  reference graphs.
- `MailContent` transforms bounded input into values or a specific refusal.
  No network, file I/O, credentials or WebKit; it never fetches a missing resource.
- `AppleAdapters` converts types, connects cancellation and translates errors.
  It does not decide policy or retry a write.
- `MailPresentation` imports no adapter or vault code.
- `PrivateInbox` imports no client module.
- `MailScenarios` stays out of production products and Release archives.
- Only `apps/apple/Shared` constructs the production graph. A scene receives a
  scoped client, not the adapter collection. No service locator, process-wide
  mutable view model or generic bridge that takes a function name and an
  untyped payload.
- Add a protocol only at a boundary that really varies: a durable store,
  provider transport, clock or system service. Internal helpers need none.
- `MailEngine` features are folders in one target. Gmail history IDs, Graph
  delta links and IMAP UID state stay private to their reader; do not force a
  common cursor type.

## Identity

Use distinct types for Product Account, Mail Profile, Mailbox Connection,
provider folder, Thread, message, Draft and delivery identifiers. References to
provider data carry the connection incarnation; IMAP UIDs also carry the folder
and UIDVALIDITY. An email address, row index or bare provider ID never selects
an owner.

## Concurrency and durable state

- Use actors where work competes for mutable state, not one per folder.
  `MailPresentation` defaults to the main actor.
- After any suspension, recheck the session generation, ownership and
  operation identity before writing or publishing. Compare the durable
  revision under the file lock; actor isolation does not replace it.
- The Draft repository is the sole writer of the Draft and local Outbox
  document. No second writable copy, independent database, plaintext index or
  credential cache.
- Never drop commands, Undo requests or delivery results because a subscriber
  went away.
- Return typed outcomes: a locked store is unavailable, a conflict is a reread
  and an uncertain submission is reconciliation work, not a generic retry. An
  Outbox receipt is not a delivery confirmation. Never resend a message a
  provider may already have accepted.
- Retiring a handle cancels its subscriptions, WebKit loads and assistance
  tasks. Discard late results, even when a new account has the same provider ID.
- Keep routes, selection and focus in the owning scene. Mac commands act on
  the key window's scope, not the most recently created one.

## Vault and privacy

- The vault keeps key and credential custody, encrypted storage, verified
  transport and authenticated operations. It stores issued secrets durably
  before acknowledging success.
- Raw keys, credentials and tokens never reach the engine, views or
  diagnostics. Raw MIME input stays out of UI snapshots and diagnostics. Mail
  content and decrypted Private Sync data are never logged or stored outside
  the vault.
- The reader shows only sanitized output in an isolated WebKit view with
  content JavaScript disabled. The editor never shares its script channel.
- The React Native bridges in `native/private-inbox/bridge` keep serving the
  maintained clients. Keep their restrictions and the transient Recovery Key
  and Enrollment Code exception unchanged.

## Tests

Follow the [testing policy](testing.md). Exercise the real engine, adapters and
vault through public interfaces. `MailScenarios` replaces external responses and
time, never the state machine under test. Cover interruption, restart, a stale
revision and a lost provider reply where the change touches durable state.
Avoid sleeps and ordering dependencies. A port also follows the
[migration checklist](../architecture/swift-client-architecture.md#swift-migration-checklist),
including the [retirement references](../../native/mail-client/Tests/MailClientTests/RetirementTests.swift).

Document public and cross-module surfaces with the
[Swift documentation patterns](../../.patterns/swift-docs.md).
