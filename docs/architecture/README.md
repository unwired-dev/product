# Architecture index

The maintained clients are Expo on iPhone and iPad and React Native macOS.
They share mail logic and contracts, with separate native dependency graphs
in [one workspace](../adr/platform.md#adr-0064-isolate-mobile-and-macos-native-dependencies).
Use [feature guides](../README.md) for behavior and commands, the
[launch specification](../product/power-user-launch.md) for scope and the
[ADR index](../adr/README.md) for decisions and explicit supersessions. Earlier
privacy, identity, transport and delivery guarantees still apply unless replaced.

## Implementation notes

- **Hosts:** [mobile](expo-client.md), [Mac](macos-client.md), [Effect boundaries](agents/effect.md), [package boundaries](../../packages/README.md), [patterns](../../.patterns/README.md)
- **Accounts:** [Google](google-registration.md), [Apple](apple-registration.md), [linked sign-in](linked-sign-in.md), [removal](account-removal.md), [identity and trust](product/identity.md)
- **Data:** [local storage](private-inbox-storage.md), [Private Sync](private-product-sync.md), [privacy](product/privacy-and-sync.md), [notifications](new-mail-notifications.md)
- **Providers:** [connection identity and actions](product/mailboxes.md), [Gmail](gmail-inbox.md), [Microsoft](microsoft-mail.md), [IMAP and SMTP](imap-mailboxes.md)
- **Mail:** [messages and delivery](product/messages-and-delivery.md), [Outbox](outbox.md), [organization](product/organization.md), [Mail Commitments](product/mail-commitments.md)
- **Composer:** [Tiptap decision and rollout gates](../adr/0080-edit-the-draft-body-in-the-tiptap-page.md), [editor boundary](draft-editor-evaluation.md), [table editing plan](draft-table-editing.md)
- **Language and models:** [localization](localization.md), [translation](message-translation.md), [assistance](product/assistance.md), [category benchmarks](system-category-benchmark.md)
- **Operations:** [Mock Mail Sessions](mock-mail-sessions.md), [telemetry](telemetry.md), [TestFlight signing](testflight.md), [qualification](../qualification/expo-react-native-client.md)

## Swift migration

- [Swift client architecture: modules, interfaces and runtime ownership](swift-client-architecture.md)
- [Native Apple client migration specification](native-apple-client.md)
- [Message processing dependency analysis](../research/native-message-processing.md)

The [Swift migration tracker](https://github.com/unwired-dev/product/issues/4266)
orders the [approved port](../adr/platform.md#adr-0081-port-the-apple-clients-to-one-swift-engine)
under the [Swift vault boundary](../adr/platform.md#adr-0082-separate-swift-mail-policy-from-vault-operations).
Both maintained clients remain the release and rollback path through
qualification and owner acceptance of rollout.

## Research and history

- [Siri AI](../research/siri-ai.md) · [iPhone Duo displays](../research/iphone-duo-simultaneous-displays.md) · [Hosted IMAP and SMTP candidate](../research/free-imap-smtp-provider.md)
- [Editor comparisons](../research/editor-alternatives.md) · [BlockNote](../research/blocknote.md) · [Original client rewrite](../research/expo-react-native-rewrite.md)
- [System Categories](../../tools/system-category-benchmark/README.md) · [Custom Categories](../../tools/system-category-benchmark/CUSTOM.md) · [Concluded DeBERTa study](../../tools/deberta-mac-spike/README.md)

The [historical index](https://github.com/unwired-dev/product/blob/420990da93c9261fb480783835b9135941f4dffc/docs/architecture/README.md#retired-prototype-architecture-and-qualification)
records the [retired Swift prototype](https://github.com/unwired-dev/product/issues/1371)
and its provider runs. Its [SwiftMail 1.11.0 tool](https://github.com/unwired-dev/product/tree/420990da93c9261fb480783835b9135941f4dffc/tools/swiftmail-provider-qualification)
and [disabled workflow](https://github.com/unwired-dev/product/blob/420990da93c9261fb480783835b9135941f4dffc/.github/workflows/swiftmail-provider-qualification.yml)
are archived. For the maintained clients, use the [PrivateInbox pin](../imap-mailboxes.md#engine-and-dependencies)
and [certification runs](../imap-mailboxes.md#certification-mailboxes).
[ADR 0047](../adr/transport.md#adr-0047-stage-mail-engine-adoption-before-provider-certification)
requires certification of the exact pin, subject to the [ADR 0069 exceptions](../adr/0069-expand-the-apple-launch-to-power-user-mail.md#imap-and-smtp-certification-acceptance-2026-11-30).
