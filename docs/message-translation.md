# On-device translation

Setup, coding rules, validation and observable requirements remain in this file.
Architecture notes live in the separate [architecture companion](architecture/message-translation.md).

[#622](https://github.com/unwired-dev/product/issues/622) adds
[Translation Assistance](domain/assistance.md) on iPhone, iPad and Mac: an
explicitly requested translation of an opened message, of selected Draft text or of
the whole authored Draft body, through Apple's on-device Translation framework. There is no remote translation
fallback and nothing is downloaded by the app.

## Behavior

- The reader shows **Translate** once the message body is on this device, next to
  **Summarize** on Mac and in a translation panel below it on iPhone and iPad
  ([#2232](https://github.com/unwired-dev/product/issues/2232)). Opening a message
  never translates it.
- **Translate** is a split control: **Translate** and a language arrow
  ([#2050](https://github.com/unwired-dev/product/issues/2050)). **Translate**
  translates the message into the app language in one click. The arrow opens a
  menu of the other target languages the device's Translation supports, without
  the app language; choosing one translates into it, and the arrow side then names
  that language, checked in the menu. Picking another language replaces the
  pending or shown translation. Opening the menu chooses nothing, and no mail text
  is sent until **Translate** or a language is chosen. On Mac the control sits in
  the reader header and the menu reads the language list once assistance is on, so
  it can open with it. On iPhone and iPad it sits in the translation panel, under
  **Translate this message** on iPhone and beside the on-device symbol on iPad;
  **Translate** is a system button
  ([#3129](https://github.com/unwired-dev/product/issues/3129)) and the system menu
  opens from the arrow.
- When the device's Translation fails to list its languages, the reader says
  **Translation languages didn’t load. Choose Try Again to load them again.** with
  **Try Again**, which asks the device again. On Mac this banner takes the place of **Translate** and stays
  visible with **Loading languages** and a small activity indicator while the
  device answers; a Draft's
  translation menu shows the failure followed by **Try Again**; on iPhone and iPad it
  takes the place of the language arrow in the translation panel. VoiceOver hears
  a failure that follows **Try Again**. A device that lists no languages instead says **Translation is
  not available on this device.**, without **Try Again**.
- A reader translation reads only the readable text already shown: the plain-text
  presentation of a Gmail or Microsoft body from the encrypted cache, or the preview fixture's
  body. It never fetches a missing body, attachments, Inline Images or remote
  content, and makes no provider request. The body is read only up to the input limit, so
  rendering a long message never joins its whole text. Input is cut at 6,000 characters (never
  inside a surrogate pair), and a cut translation says so.
- A reader translation is a read-only preview beside the unchanged message, naming
  the identified source language and the target and saying it was made on this
  device, may be inaccurate and is not saved. **Dismiss** (**Show Original** on Mac)
  forgets it. It is never
  stored, synchronized or written into mail.
- In a Draft on iPhone and iPad, the **Writing tools** menu offers **Translate to…**
  in Swift and **Translate** in Expo. The action is enabled while body text is
  selected. It captures the selection without list markers and opens a review
  panel. On Mac, the format bar's **Writing tools** menu has a **Translate To**
  submenu of the same languages, enabled while body text is selected. Choosing
  one captures the selection and starts that translation. The Swift composer on
  the Mac shows it on the same tinted card as its other Writing tools. The Draft is unchanged
  until **Replace Selection**, which replaces exactly the captured selection
  as one edit that one **Undo** reverts. In the Swift composer on iPhone and
  iPad the language chooser stays on the tinted card
  during translation, on the preview and after a failure. Choosing another
  language uses the original captured text and supersedes the earlier request.
  **Keep Original** closes the panel. When the translation retains the selected
  line breaks, those lines keep their list and block formatting. The inserted text
  takes the formatting of the text before it. The translation keeps the
  selection's leading and trailing whitespace so neighbouring words stay
  separated. Recipients, the subject,
  attachments and delivery state are never changed.
- **Translate to…** in the body's [Slash Command Menu](drafts.md#composing) translates
  the whole authored body, without the slash query or quoted history: on iPhone and
  iPad it opens the same panel
  ([#3217](https://github.com/unwired-dev/product/issues/3217)), and on Mac the
  format bar's languages
  ([#2999](https://github.com/unwired-dev/product/issues/2999)). Nothing is
  translated until a language is chosen, and **Replace Text** replaces that text. The
  row shows only while that text is not blank and fits the 6,000 characters. A body
  containing an Inline Image is refused as a selection is.
- A Draft selection containing an Inline Image is refused with guidance to select
  text without images. Text selected before or after an image still translates;
  the image and its stored bytes stay unchanged.
- A Draft selection longer than 6,000 characters is not cut, because applying the
  translation replaces the whole selection; the panel asks for a shorter selection.
- Dismissed reader controls cannot restart translation or affect a later preview.
  Cancel and Retry controls from an earlier request cannot affect its replacement.
- While Translation works, the panel shows progress and **Cancel**. Cancelling
  stops the native request; a result that still arrives is dropped.
- A result belongs to the input it was requested for. Opening another message,
  switching mailbox or account, or changing the bounded reader input cancels a
  reader translation and forgets its preview before the next render. Changes only
  beyond the captured prefix keep the translation valid: that text was not translated.
  Any edit to the Draft body cancels a
  pending Draft translation and closes its review, so a stale result is never
  offered or applied.
- When Translation cannot run, mail and the Draft stay unchanged and the panel says
  why: the languages are supported but not downloaded (the person downloads them in
  the system Translate settings; the app never starts a download), the pair is
  unsupported, the source language could not be identified, or the text is already
  in the target language. Other failures have their own message. **Try Again** is
  offered except for an unsupported pair or the same language. A device that
  reports no languages says that translation is unavailable.

The reader and composer offer translation only while
[Mail Assistance Enablement](message-summaries.md#mail-assistance-enablement) is on.
Turning it off cancels a pending translation and forgets a shown one.

## Native binding

The methods are on the `UnwiredAssistance` module in
`native/private-inbox/bridge/UnwiredAssistance.swift`, which both hosts compile, so
no setup step is needed. `cancel(request)` stops a summary or a translation.

| Method                              | Result                                                                                                                                               |
| ----------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------- |
| `translationLanguages()`            | Supported target languages as `{ code, name }`, with `name` in the device language                                                                   |
| `translate(request, input, target)` | `{ source, text }`, or a rejection coded `not-installed`, `unsupported-pair`, `unidentified-language`, `same-language`, `cancelled` or `unavailable` |

The native host identifies the source language and accepts only installed pairs;
it never requests a language download. Cancellation stops its translation session.
The shared store must validate every returned language and translation: BCP 47-shaped
codes, names up to 100 characters, at most 500 languages and translations up to
24,000 characters. Results containing image placeholder characters fail for both
reader and Draft translations, so accepting a Draft translation cannot silently
drop generated characters. Invalid results leave the source unchanged. Failure logs carry
only an allow-listed native code or decode path, never mail or translated text.

## Deterministic evidence

- `packages/mail-core/test/translation.test.ts` covers the input bounds, every
  unavailable outcome, malformed, oversized and empty results, log privacy,
  cancellation with a late result, replacing a pending language, the language list,
  Mock Mail Session outcomes, and the Draft selection capture and replacement as one
  undoable edit that keeps list items and surrounding formatting.
- `apps/mobile/test/translation.test.tsx` and `apps/macos/test/translation.test.tsx`
  drive the real reader with the real Gmail store and a synthetic Gmail mailbox:
  translating reads only the local text and makes no Gmail request, an uninstalled
  language leaves the message readable, cancellation, and switching message,
  mailbox store or account drops a late or shown result. They also cover
  **Translate** into the app language in one click and the arrow's menu, which
  leaves the app language out and is named after another chosen language.
- The Expo Inbox journey taps **Translate this message** in the packaged iPhone
  and iPad builds, checks the mock translation, then chooses German from the
  arrow's menu and checks that the arrow names it. It attaches "Translated
  message" and "Translated message into German".
- The composer tests in both hosts select Draft text, review a translation, apply
  it as one undoable edit without touching recipients, keep the original, and drop
  a pending translation when the body is edited.
- [Mock Mail Sessions](mock-mail-sessions.md#boundaries-and-scenarios) supply fixed
  translation outcomes. Native mock builds use the same fixed translation and
  language list, except the [assistance qualification build](assistance-qualification.md).

These are mocked journeys. They do not show that Apple's Translation runs or what
it produces.

## Native qualification and deferred checks

[Assistance qualification](assistance-qualification.md) has exercised the real
binding on the nominated Mac mini M4, iPhone 17 Pro Max and iPad Pro M4:
German/English pairs translated, while Czech-to-English reported
`unsupported-pair` on all three. The
[owner-session results](https://github.com/unwired-dev/product/issues/625#issuecomment-6335027314)
accept reader Translate on both physical mobile devices and Draft Translate on
iPad; iPhone Draft Translate remains blocked by
[#1165](https://github.com/unwired-dev/product/issues/1165). The owner waived the
Mac manual checks. Supported-but-uninstalled pairs remain a release check.
Compilation alone is not evidence of translation behavior.
