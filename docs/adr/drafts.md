# Provider Drafts and semantic content

- [ADR 0074: Use provider-hosted Drafts for cross-client editing](#adr-0074-use-provider-hosted-drafts-for-cross-client-editing)
- [ADR 0025: Use semantic rich-text Drafts with encrypted assets](#adr-0025-use-semantic-rich-text-drafts-with-encrypted-assets)

## ADR 0074: Use provider-hosted Drafts for cross-client editing

### Context

In the 2026-10-24 feature-gap interview, the product owner explicitly chose
editable provider-hosted Drafts for all launch providers, including Drafts begun
in other mail clients. The earlier product-owned Drafts used end-to-end encrypted
Private Sync for their content and assets, leaving provider Drafts read-only.
Those choices do not provide the requested cross-client continuation.

### Decision

Use the provider's Draft as the canonical synchronized copy for Gmail, Microsoft
mail and IMAP/SMTP connections. Replace Private Sync transport of Draft content
and assets with provider synchronization, retaining encrypted device-local copies
for offline edits and pending uploads. The
[confirmed launch requirements](../product/power-user-launch.md#confirmed-scope-additions-from-2026-10-24)
own lossless editing, known-version conflict preservation, remote send/delete
recovery, automatic verified migration and Draft/Outbox transitions.

The owner accepts that the Mail Provider receives readable Draft content before
sending. This gives compatible external mail clients access to the same Drafts,
at the cost of the earlier end-to-end encrypted product-only Draft transport.
Readable Draft content and provider credentials still never enter the product
backend. Other Private Sync data keeps its existing encryption requirements.

Preserve originating-device Outbox ownership, required content-free atomic send
admission and unknown-outcome safety under
[ADR 0062](outbox.md#adr-0062-keep-queued-delivery-on-its-originating-device). Provider Draft
retirement and Undo must preserve content through interrupted transitions. The
decision creates neither a global send lock across other mail clients nor a
guarantee to recover versions those clients never expose.

### Supersession and retained scope

This decision supersedes Draft content and asset transport through Private Sync
in [ADR 0025](#adr-0025-use-semantic-rich-text-drafts-with-encrypted-assets),
[ADR 0059](platform.md#adr-0059-replace-the-client-for-a-shared-cross-platform-product) and
[ADR 0062](outbox.md#adr-0062-keep-queued-delivery-on-its-originating-device), and the earlier
provider Draft read-only boundary. Their historical mechanisms remain recorded.
Formatting restrictions cannot limit the accepted lossless editing requirement;
this decision chooses no replacement editor, storage schema or provider protocol.
HTML/MIME encoding may change, while message sanitization and remote-content
safety remain required.

Provider mail authority does not authorize cross-device delivery takeover or
weaken account, Profile, connection, credential, deletion or transport boundaries.
It does not change Mail Templates or establish future Scheduled Send behavior.

### Status and qualification

This is a user-authorized target, not an implementation or qualification claim.
Runtime work remains pending. Existing Private Sync
Draft behavior and editor evaluations remain current implementation evidence,
not proof of provider interoperability, lossless editing or safe migration.
The launch specification owns the required qualification journeys.

## ADR 0025: Use semantic rich-text Drafts with encrypted assets

### Crash recovery amendment, 2026-11-11

[ADR 0077](0077-remove-friction-that-privacy-does-not-require.md) supersedes the
Mac amendment's acceptance below that edits are lost if the app ends before they
are stored, and the same consequence of the iPhone and iPad amendment, as
[ADR 0057's crash recovery amendment](0057-present-composing-inside-the-mail-shell.md#crash-recovery-amendment-2026-11-11)
records. An open composer journals its unsaved edits to an encrypted device-local
recovery record, which never enters the Drafts or Product Sync, and offers them
after an unexpected end ([#1989](https://github.com/unwired-dev/product/issues/1989)). Explicit
saving, semantic content and conflict preservation are unchanged.

### Mac save decision amendment, 2026-10-30

[ADR 0057's Mac save amendment](0057-present-composing-inside-the-mail-shell.md#mac-save-decision-amendment-2026-10-30)
supersedes continuous autosave below for the regular Mac composer. Its authored
edits stay local until explicitly stored, accepting their loss if the app ends
first. The [Draft guide](../drafts.md#saving) owns the observable contract.
Semantic content, encrypted storage, conflict preservation and delivery
boundaries remain unchanged; the iPhone and iPad amendment below covers mobile.

### iPhone and iPad saving amendment, 2026-10-31

[ADR 0057's mobile saving amendment](0057-present-composing-inside-the-mail-shell.md#iphone-and-ipad-saving-amendment-2026-10-31)
supersedes the mobile autosave clauses below under owner-approved
[#1612](https://github.com/unwired-dev/product/issues/1612). The regular iPhone
and iPad composer stores edits only on **Save Draft** or **Send**, as the Mac
amendment above does for Mac; semantic content, assets and conflict preservation retain their existing scope.

### Swift recipient field amendment, 2026-12-25

The Swift iPhone and iPad composer always shows Cc, as the approved frames do, and
offers Bcc at the end of the Cc row while Cc is edited, and always for VoiceOver
([#4608](https://github.com/unwired-dev/product/issues/4608)). This supersedes, there
only, the trailing “Cc/Bcc” control below. As before, both fields stay shown for that
Draft once either holds a recipient or text.
[ADR 0057's control placement amendment](0057-present-composing-inside-the-mail-shell.md#swift-iphone-and-ipad-control-placement-amendment-2026-12-25)
covers where the fields and controls sit.

### Provider Draft amendment, 2026-10-24

[ADR 0074](#adr-0074-use-provider-hosted-drafts-for-cross-client-editing) supersedes
the Draft content and asset transport below for the maintained launch clients.
The [launch contract](../product/power-user-launch.md#confirmed-scope-additions-from-2026-10-24)
requires editable provider-hosted Drafts and lossless content and visible
formatting. Earlier document restrictions cannot narrow that requirement.
The implementation below remains recorded without claiming the target is built.

Draft bodies use a Semantic Message Document shared by Markdown shortcuts, formatting controls, context actions, and standards-compatible HTML plus plain-text delivery instead of storing Markdown or raw HTML. Attachments and inline images synchronize as independently encrypted Draft Assets, trading Product Sync storage and chunk-management complexity for complete cross-device Draft editing without exposing authored content to the backend; documents and assets share the non-evicting 100 MB device-wide Outgoing Content Store with Send Reminders and Scheduled Sends, and Send remains unavailable until every required asset is locally complete and verified. ADR-0046 broadens the original Draft-only storage boundary so transitions between Draft, reminder, and scheduled states reuse the same encrypted assets instead of duplicating them.

Product-authored Drafts have no read-only presentation. Selecting one opens its Semantic Message Document directly in the composer, where every change continues through the existing encrypted autosave and conflict rules.

To, Cc, and Bcc complete from recent local correspondence and permissioned Apple Contacts. Suggestions remain directly beneath the active recipient field and support pointer, touch, arrow-key, Return, and Tab operation. Acceptance produces a validated recipient token and deduplicates the address across all recipient fields.

Manual input uses the mail parser rather than an editor-specific approximation. Comma, semicolon, Return, Tab, or leaving the field attempts to create a removable name-and-address token. Invalid text remains editable with an inline explanation and blocks Send. A duplicate across To, Cc, and Bcc is not added and reports “Already added” beside the active field.

To remains visible by default. A trailing “Cc/Bcc” control reveals both optional fields, and once either contains a recipient both stay visible with that Draft across autosave, reopen, Product Sync, and adaptive-layout changes. Reply All reveals populated optional fields automatically.

The body editor retains native spelling, autocorrection, and predictive text. Typing `/` opens a command picker over the same Semantic Message Document; block commands change semantic structure rather than inserting persistent Markdown. Compose Assistance may also appear in that picker, but every generative operation requires an explicit command and never starts or appears automatically in response to ordinary typing.

The first-release command catalog is Text, Heading 1, Heading 2, Heading 3, Bulleted List, Numbered List, Quote, and Code Block, followed by context-eligible Ask Compose Assistance, Draft from Prompt, Rewrite Selection, Proofread, Shorten, Change Tone, and Suggest Subject actions. Heading 4, To-do List, Toggle List, Page, and Callout stay outside the menu because the interoperable document model does not define their semantics.

The menu opens only when `/` is the first non-whitespace character in a body block, avoiding accidental activation in prose, dates, and URLs. Additional text filters the catalog; arrow keys move selection; Return or Tab applies the selected command and removes the query; Escape or deleting the opening slash closes the menu without transforming content.

On regular-width layouts, the menu is 320 points wide, anchored to the caret, and flips above it when necessary. On iPhone, it clamps to the composer width and keyboard-safe area instead of presenting a sheet. The menu may scroll internally, follows system appearance, highlights one active command, and preserves body-editor focus.

Typed Markdown remains an input accelerator rather than a stored format. At the start of a body block, `# `, `## `, `### `, `- `, `1. `, `> `, and triple backticks immediately remove their marker and apply the corresponding heading, list, quote, or code-block semantics without showing an intermediate style. One Undo restores the literal input, while pasted Markdown remains literal unless the person explicitly requests conversion.

Compose Assistance commands are context-bound and preview-first. Ask Compose Assistance uses the current selection when present and otherwise only the authored body. Draft from Prompt previews insertion at the caret and never overwrites existing text automatically. Rewrite Selection, Proofread, Shorten, and Change Tone require selected text. Suggest Subject reads the authored body and previews a separate subject. Every result remains outside the document until an explicit Insert, Replace, or Use Subject action.

Selecting an assistance command replaces the slash menu with an anchored panel inside the composer rather than a modal presentation. The panel contains the prompt or command options, Cancel, and Generate. Only that panel reports generation progress while the Draft remains scrollable and editable. Dismissal changes nothing and destroys the preview.
