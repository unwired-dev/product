---
status: accepted
---

# Edit the Draft body in the Tiptap page

## Context

The production composers on iPhone, iPad and Mac edit the Draft body in one
multiline `TextInput`, which cannot hold table cells
([#1268](https://github.com/unwired-dev/product/issues/1268)) or draw an image at
its display size. The [editor alternatives research](../research/editor-alternatives.md)
chose Tiptap core for a test-only evaluation, with Lexical as the fallback for a
Tiptap-specific limitation and [BlockNote](../research/blocknote.md) as a
comparison baseline. The [evaluation guide](../draft-editor-evaluation.md) and its
[architecture notes](../architecture/draft-editor-evaluation.md) record what was
built and proved; the [table-editing plan](../architecture/draft-table-editing.md)
records the probes of three ways to edit tables.

The owner adopted the page conditionally on 24 November 2026
([#2856](https://github.com/unwired-dev/product/issues/2856)). The
[evaluation evidence](../draft-editor-evaluation.md#evidence) covers mobile
simulators and Mac Testing, not physical devices, Apple's models, Release
performance or battery life. The [semantic differences](../draft-editor-evaluation.md#semantic-mismatches)
and [host probes](../architecture/draft-table-editing.md#probes) explain the
rollout gates below.

Tiptap, ProseMirror and esbuild are MIT-licensed. Include their copyright and
licence notices in distributed copies. Inventory the page build's input files
as well as its generated string module so the archive's ThirdPartyNotices.txt
includes those packages ([#2916](https://github.com/unwired-dev/product/issues/2916)).

## Assessment

- **Semantic Message Document.** `src/conversion.ts` is the only boundary; Drafts
  store only the document, never Tiptap JSON, HTML or Markdown, and the host
  decodes every page message with Schema. Page tests round-trip every ordered
  pair of the evaluated block kinds with mixed marks. Drafts now also hold list
  levels, alignment, colors, fonts and tables, which the evaluation conversion
  does not keep: #2884 and #2858 make them round-trip before any existing Draft
  opens in the page.
- **Encrypted assets.** Native code keeps the bytes and their custody; the page
  receives only verified thumbnails and names assets by identifier, and the host
  saves only assets it gave the page.
- **Draft synchronization.** The page uses the existing Draft store, save model,
  and conflicting copies. Component journeys cover late page reports,
  two Mac windows, racing imports, refused saves and another Product Account;
  the native Mac two-window run passed
  ([#2938](https://github.com/unwired-dev/product/issues/2938)), as did Mac
  force-quit recovery ([#2933](https://github.com/unwired-dev/product/issues/2933))
  and iPhone and iPad termination recovery
  ([#2944](https://github.com/unwired-dev/product/issues/2944)).
- **Assistance.** Rewrites, translation and reply suggestions run through the
  current on-device capture and review, and the page refuses a result for another
  body revision. No vendor AI, Yjs or CRDT collaboration is enabled or adopted.
- **Comparison. Judgment:** the page is the only measured approach with one
  selection and one Undo history across paragraphs and cells, and it needs no new
  native code under [ADR 0067](0067-keep-native-code-to-a-minimal-vault.md). The
  current composer's native text view gets the system's input methods and
  VoiceOver, which the page has not shown on iOS.
  BlockNote was not built, so nothing here claims it would be faster or more
  reliable. A core-only BlockNote with a small schema would carry the same WebView
  host work; its core is MPL-2.0, whose distribution requires making its covered
  source, with changes to those files, available; only its optional XL email exporter is GPL-3.0 or paid
  ([licensing](../research/blocknote.md#licensing-and-cost)).
- **Lexical. Judgment:** the open risks (iOS VoiceOver, input methods in
  `contenteditable`, paste and drop interception) are WebKit's, so a bounded
  Lexical comparison would test nothing new for them. If one of them fails,
  investigate native editing, the split-region fallback of the table plan, rather
  than another web engine. The one Tiptap-side limitation seen is
  `prosemirror-tables` normalizing ragged rows as soon as they are edited
  ([table shapes](../architecture/draft-table-editing.md#what-the-evidence-does-not-show)).
  If #2858 can neither keep nor report those shapes, a Lexical comparison would
  test one hypothesis: ordinary typing in the same ragged-table fixture on the
  same host keeps its geometry.

## Decision

**Adopt, conditionally.** The production Draft body on iPhone, iPad and Mac moves
to the Tiptap page through a separately scoped integration,
[#2865](https://github.com/unwired-dev/product/issues/2865): formatting parity
(#2884) and page tables ([#2858](https://github.com/unwired-dev/product/issues/2858))
first, then the composers, then table editing per host
([#2859](https://github.com/unwired-dev/product/issues/2859),
[#2860](https://github.com/unwired-dev/product/issues/2860),
[#2861](https://github.com/unwired-dev/product/issues/2861)). The current composer
remains until #2865 replaces it. The owner also accepted WebKit's own VoiceOver
table phrasing (#2856).

The missing evidence makes these rollout gates. The owner amended them on
[1 December 2026](https://github.com/unwired-dev/product/issues/2865#issuecomment-7309394633):
gates 2, 4 and 6 must be met before the page ships outside evaluation builds.
Gates 1, 3, 5 and 7 move to public launch and no longer block the composers; the
physical-device and Release performance checks stay required there
([#855](https://github.com/unwired-dev/product/issues/855)), and
[#1282](https://github.com/unwired-dev/product/issues/1282) keeps the real-provider
check. iPhone and iPad file drops are a known release limit and need no native
interception. The owner accepts that VoiceOver or input-method problems in the page
on iOS may surface only after the composers switch. Unchanged: mail-core serializes
the body from the document, and editor HTML is never sent.

1. Physical iPhone and iPad runs, with hardware keyboards, IME composition,
   dictation, autocorrection and VoiceOver, including inside table cells. On the
   Mac, keys posted at the HID event tap with the system's inline predictions on
   reached the page without delay
   ([#2966](https://github.com/unwired-dev/product/issues/2966),
   [evidence](../draft-editor-evaluation.md#inline-predictions-2966)); a
   physical keyboard is still to be tried. Two text defects need fixing:
   automatic capitalization moves the caret
   ([#2971](https://github.com/unwired-dev/product/issues/2971)), and typing
   through an inline prediction repeats its last letters
   ([#2972](https://github.com/unwired-dev/product/issues/2972)).
2. Native exits as [#778](https://github.com/unwired-dev/product/issues/778)
   guards them for the current composer (iPhone **Back** and edge swipes, Mac
   window close, Command-W and **Quit**), and the Mac two-window journey on one
   Draft, run natively. On Mac, Command-W and **Quit** passed in
   [#2876](https://github.com/unwired-dev/product/issues/2876), and the window's
   close button and two windows on one Draft in #2938
   ([evidence](../draft-editor-evaluation.md#save-ordering-821)). Production must
   journal open edits to the encrypted
   recovery record of [ADR 0077](0077-remove-friction-that-privacy-does-not-require.md)
   and prove that they restore after a forced termination. The page does so on Mac
   since [#2933](https://github.com/unwired-dev/product/issues/2933) and on iPhone
   and iPad since [#2944](https://github.com/unwired-dev/product/issues/2944). On iPhone the
   page composer is the system sheet over the Inbox, so **Back** and edge swipes
   cannot reach it; its downward swipe closes it as **Close** does, run natively on
   the iPhone Simulator by [#2961](https://github.com/unwired-dev/product/issues/2961),
   and in a compact iPad window, where the composer is the same sheet, on the iPad
   Simulator by [#3797](https://github.com/unwired-dev/product/issues/3797).
3. **Paste Image** and in-page paste on a device. File drops on iPhone and iPad are
   not required: they are a known release limit. Image paste on Mac is met by
   [#2929](https://github.com/unwired-dev/product/issues/2929): native code reads
   the pasteboard, and the Mac journey pastes an image that reopens in place. The
   Mac Inline Image journey passed natively in
   [#2948](https://github.com/unwired-dev/product/issues/2948)
   ([evidence](../draft-editor-evaluation.md#inline-images-820)). File drops on Mac
   are met by [#2950](https://github.com/unwired-dev/product/issues/2950): native
   code reads the drag pasteboard, and the Mac journey drops a file from Finder that
   reopens as an Attachment.
4. WebKit website data after account removal and a network capture of a journey.
   Met by [#2922](https://github.com/unwired-dev/product/issues/2922) on iPhone
   and iPad Simulators and the Mac: no sample found website data during the
   journey or after it removed the mailbox and signed the device out, and a
   per-process packet capture of the journey holds no packet of the app's
   WebKit processes
   ([evidence](../draft-editor-evaluation.md#website-data-and-network-2922)).
   Physical devices follow with gate 1.
5. [#822](https://github.com/unwired-dev/product/issues/822)'s comparison of
   both composers in Release builds on the same fixtures and devices, including
   selection-change latency on large, many-block Drafts
   ([review note](https://github.com/unwired-dev/product/issues/822#issuecomment-6114571758)),
   and the current composer's interactions the page lacks. The Slash Command
   Menu is met on iPhone and iPad Simulators by
   [#2952](https://github.com/unwired-dev/product/issues/2952) and on Mac by
   [#3010](https://github.com/unwired-dev/product/issues/3010), whose Insert and
   Writing tools wait on the Mac composer having them
   ([#2791](https://github.com/unwired-dev/product/issues/2791)). **Outdent** and
   **Indent** are met by [#3261](https://github.com/unwired-dev/product/issues/3261),
   and the Body Recipient Shortcut on Mac by
   [#3451](https://github.com/unwired-dev/product/issues/3451) and on iPhone and
   iPad by [#3537](https://github.com/unwired-dev/product/issues/3537);
   startup and physical devices remain. Typing and formatting feedback in Mac
   `Testing` builds is measured by
   [#2962](https://github.com/unwired-dev/product/issues/2962): the page's p95
   to edit was 17.1 ms from key press for typing and 21.9 ms from button release
   for the format bar, against the current composer's 17.2 and 41.7 ms; neither
   met the next-rendered-frame criterion in every group
   ([evidence](../draft-editor-evaluation.md#typing-response-2962)). On Mac,
   [#2955](https://github.com/unwired-dev/product/issues/2955) timed opening a
   new message and a saved Draft in both composers on a loaded host; repeat it
   on an idle one
   ([results](../draft-editor-evaluation.md#composer-opening-2955)).
   [#2953](https://github.com/unwired-dev/product/issues/2953) measured packaged
   size: the page adds about 0.86 MB to the iPhone and iPad app and to the Mac
   app, and about 0.16 MB compressed
   ([evidence](../draft-editor-evaluation.md#packaged-size-2953)).
   Selection-change latency in Mac `Testing` builds is measured by
   [#2951](https://github.com/unwired-dev/product/issues/2951): on a 1,000-paragraph
   body the page's p95 was 43.2 ms and the current composer's 72.7 ms, against
   30.1 and 40.6 ms on one paragraph
   ([evidence](../draft-editor-evaluation.md#selection-change-latency-2951)); a
   Release comparison remains.
   [#2957](https://github.com/unwired-dev/product/issues/2957) recorded memory:
   with a pasted 50,007-character paragraph, one composer added 141–147 MiB to the
   app and the processes it is responsible for with the page, and 204–260 MiB with
   the current composer; a session with four Inbox windows and composers grew by
   261–278 MiB and 331–384 MiB
   ([evidence](../draft-editor-evaluation.md#memory-2957)).
   [#2965](https://github.com/unwired-dev/product/issues/2965) timed each
   composer's launch and the first composer after it on Mac in `Testing` builds;
   the launch fixtures differ
   ([results](../draft-editor-evaluation.md#launch-and-first-composer-2965)).
6. The Tiptap and ProseMirror notices in the distributed app; the licence
   inventory must list the page's packages. Met by
   [#2916](https://github.com/unwired-dev/product/issues/2916): every bundle that
   carries the page lists its packages in the licence inventory, and release builds
   ship their notices.
7. Outgoing mail: the body is still serialized by mail-core from the document,
   and editor HTML is never sent. Packaged-client sends to real providers
   ([#1282](https://github.com/unwired-dev/product/issues/1282)) must verify the
   serialized MIME and what recipients see.

## Consequences

Tiptap and ProseMirror become production dependencies, and `verify:bundle` must
admit the page in production builds while keeping it out of the hosts' renderer
module graphs. The bridge, its ordering rules and the page's isolation become
production contracts. Should a gate fail on WebKit itself, the split-region
fallback needs its React Native probe of caret movement and selection first.
