---
status: accepted
---

# Keep native code to a minimal vault

**Partly superseded by [ADR 0082](platform.md#adr-0082-separate-swift-mail-policy-from-vault-operations) — 2026-12-15.**
The TypeScript policy split remains in force for both maintained clients.
The Swift replacement retains the vault's custody and durability guarantees.

## IMAP adapter amendment — 2026-10-11

This amends ADR 0067's provider-adapter scope without reversing its decision to
keep the native layer minimal.

The #629 decision panel selected SwiftMail 1.16.0 behind a native adapter while
TypeScript owns synchronization policy and the cache (2–1). The adapter owns the
credentialed IMAP session and verified TLS; passwords remain in native custody.
An entered password crosses only as transient form text passed directly to that
operation, like the entered recovery text below. TypeScript never persists, logs
or sends it elsewhere. This extends the provider-credential boundary below to
IMAP without moving mailbox synchronization policy into Swift.

The panel also chose a separate reduced IMAP reader for this slice (3–0): sanitized
body and inline CID images, blocked remote content, counted attachments, and no
prefetch, responses or organization. Parity remains follow-up work. Qualification
evidence and limits are recorded in the
[IMAP implementation companion](../architecture/imap-mailboxes.md).

`native/private-inbox` has grown to about 2,350 lines of Swift. Besides holding
keys, it runs the registration flow, Convex transport, Product Sync coordination,
and the synthetic registration scenarios. Contract shapes are duplicated as Swift
`Decodable` types. Flow behavior can only be tested in the hosted Swift suite, and
mocked journeys need a native build. Both hosts already share the same Swift
sources, so keeping this logic native saves no duplication.

## Decision

The native layer stays minimal. It owns only what needs Apple platform APIs or
must never enter JavaScript. Everything else lives in TypeScript workspace
packages. New native code must meet one of the criteria below; otherwise it
belongs in TypeScript.

Native code owns:

- **Keychain and file storage**: every Keychain item and its accessibility,
  synchronization and Data Protection Keychain policy, file protection, backup
  exclusion, and the encrypted Inbox store with its database key.
- **Key material**: generating, storing and using the Product Sync key ring,
  deriving keys from the Recovery Key, enrollment key agreement, and sealing and
  opening every envelope and record. Turning an entered Recovery Key or
  Enrollment Code into key bytes stays native too.
- **Provider SDKs and credentials**: Google Sign-In, Gmail authorization and
  Sign in with Apple. Provider tokens never leave native code.
- **Credentialed backend calls**: every credential and provider proof a Convex
  call carries, in either direction:
  - A generic primitive for ordinary calls attaches the credentials the call
    requires: the Product identity credential, plus the Pending Device
    credential or the Trusted Device Credential, according to the device's
    authorization state. TypeScript chooses the function and the non-secret
    arguments and decodes the response.
  - Purpose-specific operations handle calls that carry a provider proof, such as
    registering a Gmail connection with its transient identity token.
  - Purpose-specific operations also handle calls whose response issues a
    credential, such as connecting the device. Native code stores the issued
    Pending Device credential or Trusted Device Credential durably, then returns
    only the non-secret fields.

  No credential or provider proof carried by a Convex call crosses the bridge
  in either direction.

- **Persist-then-return steps**: operations that must store keys durably before
  anything is acknowledged complete that storage before they return.

TypeScript packages own, as Effect programs in `packages/mail-core` following
[ADR 0065](platform.md#adr-0065-scope-effect-adoption), with shapes from
`packages/contracts`:

- the registration flow: restore, sign-in, linking, reconfirmation, mailbox
  selection, Gmail authorization sequencing, the statuses shown to the user, and
  retry and resume;
- choosing Convex functions, building their arguments and decoding their responses
  with `Schema`;
- Product Sync coordination: pagination, compare-and-set retries, sequencing of
  initialization, enrollment, recovery, rotation and revocation, and mailbox
  descriptor reconciliation;
- synthetic providers and the mock backend, as test layers.

Shared packages keep no React Native or native-module imports, as
[ADR 0064](platform.md#adr-0064-isolate-mobile-and-macos-native-dependencies) requires. Each
host passes its native module to the shared program as an adapter.

The native interface exposes operations named by purpose, such as "create the key
ring and return its recovery envelope" or "open this recovery envelope with the
entered Recovery Key and store the ring". It never exposes raw encrypt, decrypt or
read-key primitives. Values crossing the bridge are ciphertext, opaque
identifiers, presentation data, fixed error codes or the transient text exceptions
below. Product Sync key material, database keys, provider tokens, credentials
carried by Convex calls and foreign error descriptions never cross.

The Recovery Key and the Enrollment Code are recovery-text exceptions, because a
person must read and type them. They cross only as text: native code returns them for
display, and receives what the person enters. React Native shows and collects
them, as it does today. TypeScript holds them only for that screen: it never
stores, logs or sends them, and passes entered text straight to the native
operation that uses it. The key ring, keys derived from the Recovery Key,
enrollment key pairs and the database key never cross.

An entered IMAP or SMTP password is a separate provider-credential exception.
Issue #631 extends the existing native SwiftMail adapter to credentialed SMTP
submission and IMAP Sent filing while TypeScript retains Outbox policy. Each
password crosses only as transient form text passed directly to its native operation.
TypeScript never persists, logs or sends it elsewhere; native code keeps the
stored password and never returns it to TypeScript.

## Why

Logic that both hosts run belongs in one language with typed contracts, and its
tests should run in the workspace without a native build. A smaller native
surface is easier to audit and to qualify on devices. Custody of keys and
credentials stays exactly where [ADR 0001](product-sync.md#adr-0001-end-to-end-encrypted-product-sync),
[ADR 0002](notifications.md#adr-0002-device-held-mail-provider-tokens-with-push-relay) and
[ADR 0005](local-mail.md#adr-0005-app-level-encryption-for-sensitive-local-cache) put it.

## Considered options

- **Keep the flows native.** Rejected: contract types are duplicated, flow tests
  need the hosted suite, and mocked journeys need native builds, with no sharing
  benefit in return.
- **Move encryption to TypeScript** with a JavaScript crypto library. Rejected:
  key material would sit in the JavaScript heap, Hermes offers no platform
  cryptography, and it adds a production dependency.
- **Give TypeScript the device credentials and provider proofs** so it can call
  Convex directly. Rejected: JavaScript logs can leave the device, and the native
  call primitive and the few purpose-specific calls that keep them native are
  small.
- **Native screens for showing and entering the Recovery Key and Enrollment
  Code**, so their text never reaches JavaScript. Rejected: each host would need
  separate native screens inside its React Native interface, against the minimal
  native layer. The text is shown to and typed by a person anyway, and TypeScript
  never stores, logs or sends it.

## Consequences

- [ADR 0070](revocation.md#staged-native-coordination-exception)
  records the narrow #753 exception for extending existing rotation coordination
  and its native synthetic backend through the respective #757 and #758
  migrations. Registration sequencing and recent-sign-in renewal moved to
  TypeScript in #756. The exception does not change permanent flow ownership or
  credential/key custody.

- Splitting a flow across the bridge creates new failure points, for example the
  app being killed between storing a key and acknowledging it. Vault operations
  must store before they return, TypeScript acknowledges only after they succeed,
  and the interruption and resume tests move along with each flow.
- Decrypted mailbox descriptors reach JavaScript as presentation data, as
  mailbox addresses already do.
- The hosted Swift suite narrows to the vault, Keychain and file protection.
  Mocked TypeScript journeys still need real native integration evidence, as
  [ADR 0060](testing.md#adr-0060-pair-mocked-mail-journeys-with-real-integration-evidence)
  requires.
- The migration moves one flow at a time. Architecture documents that describe
  native ownership of a flow, such as
  [private Product Sync](../architecture/private-product-sync.md) and
  [Mock Mail Sessions](../architecture/mock-mail-sessions.md), change when that
  flow moves. Issues #756, #757, #758 and #759 own the migration, in that
  order.
