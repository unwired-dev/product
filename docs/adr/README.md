# Architecture decision records

Start with the topic you are changing. Follow the linked decision and its
amendments, not every record. An accepted target is not evidence that it
shipped or passed qualification. See the [architecture index](../architecture/README.md)
for the maintained clients and Swift migration.

## Index

### Platform and release

- [Apple launch scope and certification waivers](0069-expand-the-apple-launch-to-power-user-mail.md) — 0069
- [Usability amendments and privacy exceptions](0077-remove-friction-that-privacy-does-not-require.md) — 0077
- [Swift client port](platform.md#adr-0081-port-the-apple-clients-to-one-swift-engine) and [vault boundary](platform.md#adr-0082-separate-swift-mail-policy-from-vault-operations) — 0081, 0082
- [Clients, workspace and backend](platform.md) — 0059, 0064, 0003, 0065, 0004
- [Native vault and IMAP adapter](0067-keep-native-code-to-a-minimal-vault.md) — 0067
- [Test isolation and provider qualification](testing.md) — 0032, 0033, 0034, 0035, 0036, 0037, 0038, 0039, 0040, 0041, 0042, 0049, 0060
- [Diagnostics and opt-in telemetry](diagnostics.md) — 0071, 0046

### Accounts and privacy

- [Product identity, mailbox grants and deletion](accounts.md) — 0061, 0010, 0021
- [Device enrollment and activity](devices.md) — 0066, 0079
- [Revocation and key rotation](revocation.md) — 0070, 0020
- [Encrypted Product Sync and offline preferences](product-sync.md) — 0001, 0019, 0022
- [Profile ownership, lifecycle and Settings](profiles.md) — 0048, 0050, 0055, 0058

### Mail and organization

- [Mail adapters, thread identity, roles and actions](providers.md) — 0011, 0009, 0014, 0015, 0031, 0056
- [Secure transport and mail engines](transport.md) — 0017, 0028, 0026, 0027, 0047
- [Notifications, push and background refresh](notifications.md) — 0063, 0002, 0013, 0008
- [Offline mail, search and performance](local-mail.md) — 0012, 0006, 0018, 0005
- [Message HTML and remote content](0029-sanitize-html-before-webkit-rendering.md) — 0029
- [Attachments, contacts and invitations](attachments.md) — 0030, 0045
- [Classification, categories and learning](categories.md) — 0024, 0007, 0049
- [Pins, snooze, muting and follow-up](threads.md) — 0023, 0050, 0051
- [Blocking, Inbox Cleanup and unsubscribe](inbox.md) — 0051, 0078, 0043, 0044

### Composition and delivery

- [Provider Drafts and semantic content](drafts.md) — 0074, 0025
- [Composer placement, saving and recovery](0057-present-composing-inside-the-mail-shell.md) — 0057
- [Tiptap editor and rollout gates](0080-edit-the-draft-body-in-the-tiptap-page.md) — 0080
- [Immediate and scheduled delivery](outbox.md) — 0062, 0076, 0016, 0054, 0046

### Assistance and external access

- [Mail Assistance, enablement and Private Cloud Compute](assistance.md) — 0052, 0053, 0068, 0075
- [Post-launch Mail Commitments](0072-allow-reviewed-post-launch-mail-commitments.md) — 0072
- [External Agent access](0073-separate-external-agent-access-from-on-device-assistance.md) — 0073

## Numbering

Keep IDs and section titles stable. Cite the title as well as the number for
0046 (diagnostics or scheduling), 0049 (testing or categories), 0050 (Profile
lifecycle, windows, Quiet or snooze) and 0051 (blocking, nudges or muting).
Link directly to the decision heading. The [original records](https://github.com/unwired-dev/product/blob/420990da93c9261fb480783835b9135941f4dffc/docs/adr/README.md)
preserve the old filenames, prototype evidence and superseded text.

Reserve a new ID for a hard-to-reverse choice with a real trade-off that a
future maintainer might otherwise undo. Use the next unused number after the
highest in the index, currently 0082. Add the decision to its topic and update
this index. Explain why, the cost, privacy impact and exactly which earlier
clauses it supersedes. Keep procedures in guides, work in issues and obsolete
implementation detail in Git history.
