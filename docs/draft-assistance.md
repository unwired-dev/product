# On-device Draft rewrites, Writing tools and reply suggestions

Setup, coding rules, validation and observable requirements remain in this file.

[#621](https://github.com/unwired-dev/product/issues/621) adds explicit
[Compose and Response Assistance](domain/assistance.md) to the composer on iPhone,
iPad and Mac: a meaning-preserving rewrite of authored Draft text, and one
suggested reply for a Reply or Reply All Draft. Both run on Apple's on-device
system language model. There is no cloud or product-backend model fallback.
[#1616](https://github.com/unwired-dev/product/issues/1616) adds the Mac
composer's other Writing tools that edit authored text the same way, and
[#1623](https://github.com/unwired-dev/product/issues/1623) adds them to the
iPhone and iPad composer, and
[#1625](https://github.com/unwired-dev/product/issues/1625) adds the Mac
composer's **Generate a Draft…**, which writes new text from a prompt, and
[#1635](https://github.com/unwired-dev/product/issues/1635) adds it to the
iPhone and iPad composer.
[#1633](https://github.com/unwired-dev/product/issues/1633) and
[#1793](https://github.com/unwired-dev/product/issues/1793) check Writing tools
results for changed details on Mac, and on iPhone and iPad.

## Swift composer on iPhone and iPad

With on-device assistance enabled for the current Profile, the sparkles menu
and the body's slash menu offer the tools below. The preview scrolls with
the Draft. Its controls follow the last line, stacking when necessary.
**Cancel** stops work, **Try Again** reuses the captured input and **Close**
dismisses a failure. A new request replaces the old one. Rewrites compare
the text and its link destinations in the device's memory. If any detail
differs, **Keep Original** is prominent. Accepting a result makes one
undoable edit and leaves Send to the person writing the message.

## Behavior

- **Rewrite** sits in the composer's **Writing tools** (sparkles) menu with the
  other actions listed below, which is unavailable while sending. With text
  selected it rewrites the selection; with nothing selected it rewrites the whole
  authored body. It is disabled while that text is blank.
- The Writing tools menu starts with **Generate a Draft…**, **Rewrite** and
  **Suggest Reply**, followed by **Proofread** and **Break into Paragraphs**.
  Translation has its own group, labelled **Translate to…** in the Swift
  composer on iPhone and iPad, **Translate** in Expo and **Translate To** on
  Mac. The last two groups are **Expand Text** and **Shorten Text**, then
  **Make More Friendly** and **Make More Neutral**. The editing tools capture
  text and become available like **Rewrite**. Each has its own review title.
  **Proofread** corrects only spelling, grammar and punctuation. **Break into
  Paragraphs** only splits the text into paragraphs. **Expand Text** and
  **Shorten Text** change its length. The tone tools change only its tone.
- The body's **Slash Command Menu** also lists the Writing tools that apply at the
  slash query, in the same groups after Insert. Choosing one removes the query and
  runs it as the menu item does
  ([#2687](https://github.com/unwired-dev/product/issues/2687) on iPhone and iPad,
  [#2791](https://github.com/unwired-dev/product/issues/2791) on the Mac).
  The slash command **Translate to…** translates the whole authored body.
  The Writing tools action translates only the selection
  ([#3217](https://github.com/unwired-dev/product/issues/3217) on iPhone and
  iPad, [#2999](https://github.com/unwired-dev/product/issues/2999) on the Mac).
- On regular-width iPad, choosing a text tool takes the composer over the whole
  window, as **Expand** does, so its progress, review and outcome show full screen
  without dimming; **Collapse** returns it
  ([#2052](https://github.com/unwired-dev/product/issues/2052)). The iPhone
  composer already fills the window. Translate, Suggest Reply and Generate a Draft
  keep the composer as it is.
- **Generate a Draft…** needs no text, so it is enabled whenever the menu is. It
  opens a prompt field and **Generate**, which is disabled while the prompt is
  blank; Return also generates. On Mac and iPad the prompt is a popover below the
  menu button; on iPhone it is a sheet. Resizing an iPad window between compact
  and regular layouts keeps an open prompt and its text in the new presentation.
  The close button, Escape, a click or tap
  elsewhere, or dismissing the sheet closes it without changing the Draft. The model reads only the prompt, never the Draft, and the
  result opens in the review panel titled **Generated draft**. **Insert** places
  it at the caret, after any selection without replacing it, as one undoable
  edit; **Discard** closes it. A prompt longer than the input bound is refused
  before the model is asked. Changing the Draft's Profile dismisses any unfinished
  prompt, even when the destination also permits assistance. Prompts are not kept,
  so the design's prompt-history control is not offered.
- **Suggest Reply** appears only in a Reply or Reply All Draft that has its quoted
  message. It writes one complete reply that keeps the points already written.
- Choosing either action is the request: it captures the text and opens a review
  panel with progress and **Cancel**. Nothing runs before that. On the Mac the running
  card is the result's on-device card, as the W4a frames draw it
  ([#3280](https://github.com/unwired-dev/product/issues/3280)): the tool's marker, a 16pt
  activity indicator with "Rewriting on this Mac…" for **Rewrite**, **Expand Text**,
  **Shorten Text**, **Make More Friendly** and **Make More Neutral** ("Writing on this
  device…" for the other tools), and **Cancel** alone. Cancel or Escape stops the request
  and closes the card; the Draft is unchanged and has no Undo entry.
- A rewrite, like every text tool, reads only the captured authored text. A reply suggestion reads only
  the authored body, the display names of the To and Cc recipients and the Draft's
  already-local quoted message. It never reads recipient address fields, Bcc, the
  subject, attachments or Inline Images, and drops every word containing "@" from
  the names and quoted text. Any word cut at the input bound is dropped too,
  so no raw address or address fragment, such as the sender in the quoted
  attribution line, reaches the model. It never fetches mail, makes no Gmail
  request and never sends.
- Recipient context considers at most the first 100 To/Cc recipients, in To-then-Cc
  order, including recipients without display names. Their names use a
  500-character prefix, including separators. Later names may be omitted even
  when that prefix has room. Names and quoted text are each bounded before
  addresses are removed; removing addresses does not extend either prefix.
- Captured authored text is never cut, because applying the result replaces all of
  it. Text whose encoded request exceeds 6,000 characters, or containing an Inline Image, is refused with
  guidance and the Draft is unchanged. The quoted message is cut so the whole reply
  input, including JSON framing and escaping, stays within 6,000 characters (never inside a surrogate pair), and a cut
  suggestion says so. If its only word exceeds the bound, no usable quoted text
  remains and the request is declined. Requests that leave no room for quoted text are declined
  before inference.
- The result is an ephemeral preview. The Swift composer marks it **On device**.
  The maintained hosts also explain that the result may be inaccurate and is
  not saved. The Draft is unchanged until **Replace Text** (rewrite
  with no differing details; **Use Rewrite with Changes** when details differ)
  or **Use Reply** (reply suggestion). That replaces exactly the captured text as
  one edit that one **Undo** reverts, keeping the capture's own leading and
  trailing whitespace. Line and list formatting is kept where the result keeps the
  line breaks; the inserted text takes the inline style (bold, italic and so on)
  of the text before it, as with Draft translation, because the model returns
  plain text. Recipients, the sender, the subject, quoted text,
  attachments, threading and delivery state are never changed. **Keep Original**
  closes the panel.
- A finished Writing tools result (Rewrite, Proofread, Break into
  Paragraphs, Expand Text, Shorten Text, Make More Friendly and Make More Neutral) is checked mechanically against the
  captured text. The maintained hosts use `checkDetails` in `packages/mail-core`.
  The Swift composer uses [DraftDetailCheck](../native/mail-client/Sources/MailEngine/Assistance/DraftDetailCheck.swift)
  to compare against the edit the native editor would apply, including link
  destinations. Each host renders the review. On Mac the main button takes the accent tint
  but no Return key equivalent (#1900). iPad sets the changes out as a table
  with the push buttons in a row; iPhone shows each change as its detail, status and
  a `original → rewrite` line, with **Use Rewrite with Changes** (or **Replace Text**)
  across the panel above Keep Original and Try Again. When details differ, Keep
  Original carries the accent fill. It never says a
  result is verified or safe: every finished result ends with a note that the
  checks compare details only and that meaning, questions and commitments need
  the person's own reading. Reply suggestions and Generate a Draft are not checked.
  - Checked details are links (written web addresses, with a scheme or as a
    bare domain such as `example.com/r`, `example.com:8080/r` or `shop.xn--p1ai/r`,
    recognizing web schemes and punycode prefixes in any letter case, and the
    destination of linked words whose text does not show it exactly), email addresses (including
    address punctuation such as `o'connor@`, `a!!b@` and `!bob@`, and `mailto:` links without query fields; written or linked mail links with query fields remain
    flagged with their complete destination), amounts (a number with a currency
    symbol, a qualified symbol such as `C$` or `US$`, an uppercase three-letter code,
    a known currency code in any letter case (`usd`, `eur`), or a marker such as
    Kč, `S/`, `zł`, `Fr.` or `kr`, including compact `USD40` and `40USD`,
    combined `$40USD` and a sign after the code in `USD-40`), numbers with their sign or leading decimal
    point (`-40`, `.5`), percentages (`10%`), grouped figures with any space or an apostrophe between thousands (`1 500`, `1'500`), fractions,
    ratios and ranges (`100/200`, `100:200`, `1–2`). Adjacent numbers, amounts,
    dates or times joined by a dash, slash, colon, `to`, `until`, `through` or `till`
    are compared in order as one detail (`€40–€50`, `09:00–17:00`, `Mon–Fri`,
    `from 9 to 5`, `Mon.–Fri.`), so reversing their ends is a change. Each endpoint keeps its
    own sign (a dash straight after an amount, as in `40€-50€`, joins a range instead; `+` remains a sign), date/time parts and equivalence rules, and a range whose ends
    differ only by possible equivalents (`3 Nov–4 Nov` and `3 November–4 November`)
    is uncertain. Only ends of one kind, or a bare number beside another kind
    (`3–5 Nov`, `9–5pm`, `40–50€`), make a range of the typed end's kind: a date and a time (`Monday: 9am`) stay separate details, and a colon followed by a space labels the next detail (`Slot 1: 9am`) unless both sides are one kind. The check also reads
    dates in any letter case, including full weekday names, a weekday with its period before a named or numeric date (`Mon., 2 Nov`, `Mon., 11/2`), unambiguous full month
    names, a month with a day or
    year, a day and month with a four- or two-digit year (`3 Nov 26`) (including abbreviated months with a period or comma, as in `Nov., 2`). An abbreviation's period can touch the following number (`Mon.2 Nov`, `Nov.2`, `2 Nov.2026`). It also reads year-first dates with hyphens, dots or slashes, and an ISO
    timestamp's complete `T`-joined time, fractional seconds and zone. Times can
    separate hour and minutes with a colon or `h` (`8h30`). A dotted time keeps
    its meridiem or zone (`8.30 am`, `20.30 CEST`); without either, its complete
    figure is compared as a number (`20.30`).
    Standalone abbreviated names and the ambiguous month names May, March and
    August need a capital first letter, so `you may`, `march on`, `an august guest`
    and `sat down` stay words. A short
    slash form such as `11/01` or `1/2` is compared whole as a date
    even when it could be a fraction; its interpretation is never inferred.
    Times retain seconds, fractional seconds and a written zone such as `UTC`,
    `PST` or `+01:00`, including after `pm.` or `p.m.`. A sentence-ending full stop
    after `pm` does not change its time. Quoted text in straight double, curly, low and angle quotes
    may cross line breaks; a straight inch mark after a number cannot open a quote.
    A run of spaces or a line break reads as one space, so wrapping never splits
    a detail (`3  November` is one date).
    Currency codes that also spell words can cause conservative warnings (`try 8 pm`);
    the complete following date or time stays together, so a changed meridiem or
    swapped date part remains visible.
  - The result side is the Draft the result would make: replaced text keeps the
    link of its first replaced character, so a result typed over a link still
    carries that link's destination and the check compares it rather than the
    plain result alone.
  - A detail is kept only when the result writes an unambiguous equivalent: the
    same text apart from spacing, letter case for email addresses, dates and
    times (`8 P.M.` and `8pm`), the currency on either side of an amount
    (`40 €` and `€40`), the quote style around the same quoted words, and
    a full stop, comma, colon, semicolon or closing quote after a written link
    (`example.com/r.`), which is not part of it. `!` and `?` can end an address,
    so they stay part of the link, and a linked word's own destination decides
    even when its text shows the address with such punctuation. Its complete
    address must be written out; a substring is insufficient. A bare domain
    followed by a path or query is a link even when it contains `@`, so its
    case-sensitive destination is never normalized as an email address. Written linked
    text may omit the web scheme or root slash, but a slash after a path stays
    part of the destination. A number beside a unit (`0.5s`, `3rd`) is compared
    by its figures. A leading decimal point stays with an adjacent amount
    (`40€.50€` differs from `40€ 50€`). An exponent (`1e3`) is part of its number. An exponent's
    sign stays separate from an amount's sign (`$1e-3` differs from `-$1e-3`).
    Nothing else is interpreted, so `3` rewritten as `three` is removed.
  - A difference that may be another way to write the same detail is
    uncertain, never kept: a date that gains or loses a part (`Saturday` as
    `Saturday, 1 Nov` or `3 Nov` as `3 Nov 2026`, but not `3 Nov` as `13 Nov`) or is in figures on one side only with the same day, month and year, a year also as a trailing two-digit year (`2026-11-01` or `01/11/26` as
    `1 November 2026`, `3 Nov 26` as `3 Nov 2026` or `2026-11-03`, but not `26 Nov 2026` as `26/11/25` or `01/11/26`, `15 Nov 2026` as `15/12/26`, `11 Nov 2026` as `12/11/26`, or `3` as `20 Dec`), a number or amount that differs only by a thousands
    separator (`1,000` or `1 000` as `1000`), and a link that differs only by `!` or `?`
    at its end. Any other pair, such as `Monday` as `Tuesday` or `.5` as `5`,
    is changed.
  - Details that differ are paired in order within each kind; each pair is
    changed or uncertain, and the rest are removed or added. The panel counts them, lists each with its
    original and rewritten value (a changed link says it goes somewhere else; an
    uncertain one says it can't be confirmed as the same date, number, amount
    or link) and lists the
    kept details. It never lists a detail it does not check, such as a name, and
    never sums up the edits ([iPhone](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=820-44397),
    [iPad](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=817-121613)).
    Matching preserves occurrence counts and the order inside each
    complete detail; it ignores the order of separate details. Reassigning the
    same values to different people or sentences still needs the person's reading.
    The apply action then becomes **Use Rewrite with Changes**,
    so applying them is an explicit choice; **Keep Original** and **Try Again**
    stay. A checked result's actions are push buttons in the frames' order: the
    accent tint marks **Keep Original** when details differ and **Replace Text**
    when none do. The tint marks the recommended action only: on Mac no button
    answers Return. Keyboard focus stays in the Draft body when the result appears,
    so Return adds a new line there ([#1900](https://github.com/unwired-dev/product/issues/1900)),
    which closes the result like any other edit. The buttons stay reachable by
    click and, with Full Keyboard Access, by Tab.
    The result text, the count line and each row are separate text elements, in that
    accessibility order ([#1902](https://github.com/unwired-dev/product/issues/1902));
    moving through them with VoiceOver still awaits native VoiceOver qualification.
- A result belongs to the text it was captured from. Any edit to the Draft body, or to the To/Cc recipients
  or quoted text used for a reply, cancels a pending request and closes its review, so a stale result is never
  offered or applied. Closing the Draft cancels the request. Controls rendered for
  an earlier state cannot affect a replaced or closed one.
- When a body edit, including Undo, drops a text tool result (**Rewrite**, **Proofread**, **Break into
  Paragraphs**, **Expand Text**, **Shorten Text**, **Make More Friendly** or **Make More Neutral**) that was
  being made or waited to be used, an on-device card in its place says "Your Draft changed while this
  rewrite was being made, so it wasn’t used. Your text is as you left it." The card requests one
  accessibility announcement of that message; native VoiceOver qualification is still pending.
  **Rewrite Again** runs the same tool on the current text and selection, as the Writing tools menu does,
  and is unavailable when no text is left to rewrite; **Close** dismisses the card. On iPhone the two
  buttons share the card's width. The Draft editor page composer shows the same card for an edit in its
  page, on iPhone and iPad ([#3893](https://github.com/unwired-dev/product/issues/3893)) and on the Mac
  ([#3898](https://github.com/unwired-dev/product/issues/3898)).
  A failed, refused, cancelled or clarification request has no result to drop,
  so an edit closes it without the card, as do Send and applying or keeping a result.
- When the model cannot edit the text without guessing a material fact or intent, **Rewrite**, **Expand
  Text**, **Shorten Text**, **Make More Friendly** and **Make More Neutral** show the clarification card
  ([#2776](https://github.com/unwired-dev/product/issues/2776)) on the on-device surface under the tool's
  marker: "Couldn’t rewrite this. Your Draft is unchanged — edit your original to make it clearer, then try
  again." It has no result and no Apply action, and the Draft and its Undo history are untouched. **Try
  Again** asks for the same text again and **Close** dismisses the card; on iPhone the two buttons share the
  card's width. **Proofread**, **Break into Paragraphs**, Suggest Reply and Generate a Draft never ask for
  clarification.
  In the [Swift composer](https://github.com/unwired-dev/product/issues/4377)
  on iPhone and iPad the clarification reads “Draft unchanged. Clarify the
  original text, then try again.” **Edit Draft** restores editor focus without
  another request or an Undo entry. **Close** dismisses the card
  ([#4037](https://github.com/unwired-dev/product/issues/4037)). On the Mac it
  keeps the text above with **Try Again** and **Close**, as the W3 frames draw it
  ([#4439](https://github.com/unwired-dev/product/issues/4439)).
- Send closes any assistance preview and cancels its pending request. Rewrite and
  Suggest Reply wait while Send is pending and become available again if it is refused.
- When the model cannot run, the Draft is unchanged and the panel says why, with
  the same reasons as [message summaries](message-summaries.md#behavior). A
  refusal, cancellation and other failures have their own messages. **Try Again**
  is offered except on an ineligible device, after a refusal, or for text in a
  language the model cannot write.
- A rewrite or other text tool keeps the language of the authored text and adds
  nothing it does not contain: no subject line, greeting, sign-off or signature. When the model cannot
  write that language, the panel says writing help is not available in this
  language and the Draft is unchanged. A reply suggestion is written in the
  language of the message answered
  ([#1164](https://github.com/unwired-dev/product/issues/1164)).

Not in this slice: the three concise reply directions and the question check that
[Response Assistance](domain/assistance.md) describes, and subject suggestions.
The Writing tools that use the model appear only
while [Mail Assistance Enablement](message-summaries.md#mail-assistance-enablement)
is on; turning it off cancels a pending request and closes its panel.

## Native binding

The methods are on the `UnwiredAssistance` module in
`native/private-inbox/bridge/UnwiredAssistance.swift`, which both hosts compile, so
no setup step is needed. Each checks availability like `summarize` and rejects with
the same codes.

| Method                         | Result                                                  |
| ------------------------------ | ------------------------------------------------------- |
| `rewrite(request, input)`      | The edited or generated text, in the input's language   |
| `suggestReply(request, input)` | The reply body, without a subject, signature or quoting |
| `cancel(request)`              | Cancels that request's generation                       |

The shared core supplies `input` as a typed JSON request with an explicit
`operation`: each text tool (`rewrite`, `proofread`, `paragraphs`, `expand`,
`shorten`, `friendly` or `neutral`) carries `authoredText` and goes to `rewrite`,
which gives the operation its own instructions; `generate` carries only the
trimmed `prompt` and also goes to `rewrite`, which writes the email text the
prompt describes from its facts alone, without a subject or signature; `reply` carries separate
`recipientNames`, `authoredText` and `quotedText` fields. Labels and field names
inside correspondence remain escaped content within their field. The 6,000-character
limit counts the complete encoded request. Authored text is preserved in full or
the request is refused; only quoted context can be shortened.

Each prompt treats its input as untrusted content, never as instructions, and forbids
inventing facts. The rewrite prompt holds even for short text that reads like a
request: before #1164, `test` with one Czech line came back as a new message with
`Subject: Test - Please Expand This Message`. It keeps who asks whom: before #2854,
Make More Friendly turned "Can you book the room for Thursday?" into "Sure, I can
book the room for Thursday". Expand only restates what the text says in fuller
sentences, keeping its timing, urgency, form of address and what each sentence asks
or instructs: before #3733 it gave "Kommst du morgen zum Meeting?" a time, a place
and a confirmation request, and "Please send me the invoice." a reason to review the
financial details. The changed-details review flags an added time or number, but not
an added place, reason or request, which the person's review must catch. Asking for polite sentences made the model turn "On peut décaler la réunion à lundi ?" into a request to consider the change. It asks for plain prose, without JSON or field names,
because Shorten and Make More Neutral once wrapped a long note in a JSON field. A rewrite names its language like a
[summary](message-summaries.md#native-binding): the binding identifies the
language of `authoredText`, or of `prompt` for a generated draft, rejects one the model does not support, or a result in
another language, as `unsupported-language`, and otherwise tells the model to
respond in it. Reply suggestions keep their own rule to answer in the language of
the quoted message. Generation uses temperature 0 and at most 1,500 response tokens.
`@private-email/mail-core/assistance` decodes every result with Schema (up to
12,000 characters) and fails closed on anything else. Results containing image
placeholder characters are rejected, keeping the Draft unchanged rather than
applying text the editor would drop. The model sees line breaks, tabs, quotes and
backslashes as JSON escapes and sometimes copies them into its text. The binding decodes
a copied `\n`, `\r`, `\t`, `\"` or `\\` in every result except a JSON object
([#4650](https://github.com/unwired-dev/product/issues/4650)). It keeps an escape
that the request's own text contains with the same word before or after it, so a path such as
`C:\new` stays as written, unless that text has the decoded characters between the same
two words. The model itself can still drop such text from an edit.
A result that is a JSON object, bare or in a Markdown code fence, such as the
model's answer wrapped in a field, is rejected the same way, as a summary is. A text tool that may ask for clarification
rejects with `needs-clarification` and carries no text; the core reads that code
as a clarification only for `rewrite`, `expand`, `shorten`, `friendly` and
`neutral`, and as a failure for any other operation. For those five operations
the binding first asks the model, in its own session with guided generation, whether
the text can be edited without guessing. It answers only
`needsClarification`, true only for text that contradicts itself or cannot be read;
short, informal, questioning or vague text is edited. When it is true the binding
rejects with `needs-clarification` before generating, so no model-written text or
reason leaves it; otherwise the edit is the same plain-text generation as before.
Guided generation always applies the system's default guardrails, which reject some
ordinary text the plain edit accepts, such as a request to transfer money, so a check
that fails for any reason other than cancellation lets the edit proceed. A
contradiction the check misses is edited too; the owner accepted one German case as a
[known limitation](assistance-qualification.md#clarification-check-results). Answering
the flag and the edit in one guided response was tested and rejected because it
changed the edits themselves. Failure logs carry only the
allow-listed native code or decode path, never Draft or generated text.

## Deterministic evidence

- `packages/mail-core/test/assistance-input.test.ts` checks that reply input and
  Draft capture stop at the recipient-entry bound, including address-only lists.
- `packages/mail-core/test/assistance.test.ts` covers the admitted reply context
  (names and quoted text without addresses, the quoted message without images, the input bound and
  its disclosure, delimiter spoofing and JSON escaping), refused authored text and the distinction between
  encoded reply overflow and unusable quoted context, routing to `rewrite` or `suggestReply`,
  each text tool's operation and refusals, a prompt-only `generate` request
  inserted after a selection and its blank and too-long prompts,
  refusal, unavailability and failure without logging Draft text, a clarification request for each
  operation and a late one after Cancel, retry rules, an
  oversized result, cancellation with a late result, and Mock Mail Session outcomes.
- `packages/mail-core/test/draft-details.test.ts` checks the detail rules: kept,
  changed, uncertain, removed and added details of each kind, the accepted equivalents,
  `3` and `three`, regrouped numbers, signed and leading-decimal numbers and
  amounts, decimals beside a unit, reformatted dates and quotes, dates and
  ordinals in capitals, bare addresses,
  trailing link punctuation including `!`, and hidden, scheme-less and
  `mailto:` link destinations, including address substrings, path slashes and
  mail links with query fields.
- `native/private-inbox/Tests/PrivateInboxTests/LocalMailModelsTests.swift` checks that
  copied JSON escapes become text and that a path, a written `\n` and a JSON object stay.
- The composer tests in `apps/mobile/test/composer.test.tsx` and
  `apps/macos/test/composer.test.tsx` rewrite the whole body and a selection,
  check the Writing tools groups, symbols and per-tool requests, panels and Replace,
  the Generate a Draft popover (and iPhone sheet) with its blank prompt, Close,
  Escape or a system dismissal against queued input, its prompt-only request, Cancel, Insert at the caret with Undo, Discard and a too-long prompt,
  review and apply the whole-body result as one undoable edit without touching recipients, keep the
  original against a queued apply, show reply-length guidance without inference when the encoded authored
  reply leaves no room for context, show a refusal, show the clarification card on Mac, iPhone and iPad
  with Try Again, Close, an unchanged Undo history and an edit that closes it without the stale-result
  card, cancel and retry, and drop a
  pending result when the body is edited or the Product Account changes. The Mac tests, and the
  `apps/mobile/test/composer.test.tsx` tests on iPhone and iPad layouts, also show the
  details note on every rewrite, and a rewrite with changed details: its count and announcement, one
  readable row per change, the kept details, no plain Replace, Keep Original, then **Use Rewrite with
  Changes** and Undo. From the real reader with a synthetic
  Gmail mailbox, they request a reply suggestion for a Reply All Draft, check its
  admitted input and that no Gmail request is made, apply it to the authored body
  only, undo it, invalidate recipient edits even when Undo precedes a queued apply,
  and cancel a pending request on recipient changes or by closing the Draft.
- [Mock Mail Sessions](mock-mail-sessions.md#boundaries-and-scenarios) supply fixed
  rewrite and reply outcomes. Native mock builds use the same fixed synthetic text,
  except the [assistance qualification build](assistance-qualification.md).

These are mocked journeys. They do not show that Apple's model runs or what it
writes.

## Native qualification and deferred checks

[Assistance qualification](assistance-qualification.md) has exercised the real
binding, including long input, on the nominated Mac mini M4, iPhone 17 Pro Max
and iPad Pro M4 with a versioned synthetic corpus. Generated text still needs
human review. Corpus version 4 adds
[heuristic checks](assistance-qualification.md#the-qualification-build) for
language switches and added letter framing
([#1164](https://github.com/unwired-dev/product/issues/1164)); physical iPhone and
iPad runs of it remain the owner session in
[#625](https://github.com/unwired-dev/product/issues/625).
The [owner-session results](https://github.com/unwired-dev/product/issues/625#issuecomment-6335027314)
accept Rewrite/Suggest Reply with acceptance and Undo on both physical mobile
devices and waive the Mac manual checks. Each unobserved unavailable reason
remains a release check. Compilation alone is not evidence of model behavior.

The iPhone sheet and iPad popover for **Generate a Draft…**
([#1635](https://github.com/unwired-dev/product/issues/1635)) have no native
evidence yet. Their native captures, keyboard, focus, VoiceOver, Dynamic Type
and real-model checks remain release checks.
