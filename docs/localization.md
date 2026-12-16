# Interface translations

The Expo iOS/iPadOS and React Native Mac clients ship English. The **Language**
control offers the system default and **English**, so the language can be chosen before signing
in. It is a pop-up offering **System Default** in Settings' **Language** and on the sign-in
page: a SwiftUI menu picker on iPhone and iPad, an AppKit pop-up on the Mac. The system default
matches the device's preferred languages against the shipped catalogs, including
regional variants, and falls back to English. An explicit selection overrides the
device language, persists across launches, and applies to every open Mac window.
Returning to the system default removes the override.

The preference lives in the app's local `NSUserDefaults` domain as
`interfaceLanguage`. It is not part of mailbox storage or Private Sync. Locale
notifications and foreground activation refresh system settings. The override is
loaded before the first React render. Mac menus and window titles use the same
catalog and saved preference, including before JavaScript starts.

Dates and attachment sizes use the device's regional format under System default,
including explicit calendar, numbering-system, and 12/24-hour preferences, and the
selected language's format under an override. Message dates use the device's time
zone, which the native settings report and refresh when they are read, as they are when it
changes; native menu text lookups leave it cached. The date a
response quotes for a message without a Date header stays a full UTC date. Times
leave the hour unpadded (`8:12`), as `hour: 'numeric'` asks, although Apple's
formatter, which Hermes uses, pads a 24-hour clock; a message header joins its date and
time with the translatable `message.dated` string and adds the year once it differs in the
display calendar. Message senders, subjects, previews, bodies, attachment names, Gmail label
names, mailbox addresses, device names, and Draft subjects, recipients and bodies are
content and are never treated as translation keys.

The Swift targets bundle the same JSON files. [InterfaceCatalog](../native/mail-client/Sources/MailPresentation/InterfaceCatalog.swift)
reads the manifest and the same device override, matches regional preferences
and falls back per key to English. It uses the shipped English cardinal, zero
and ordinal suffixes. When adding a language, verify its plural categories in
the Swift and maintained clients. German remains a test fixture.

## Catalog conventions

Use [`@private-email/localization`](../packages/localization/src/index.ts) for typed
keys, interpolation, plurals and English fallback. Each host uses react-i18next
with its own React version. Resources ship with the application; translation does
not make a network request. Regenerate the native projects after changing
[`catalogs.bundle`](../packages/localization/catalogs.bundle). Native menu labels
use the catalog's `native` section with per-key English fallback, and a key missing
from every catalog shows as the key itself; `windowTitle`
uses `{{number}}`, while other native labels are plain text.

Shared copy that depends on state, such as the registration, private sync,
sign-in method and Gmail action messages in `@private-email/mail-core`, takes the
host's `Translate` function as its first argument and returns finished text; fixed
copy is looked up with `t` in the host. `mail-core` never imports React or
react-i18next. Link warnings are returned as kinds (`linkWarnings`), which the
hosts describe through `linkWarnings.<kind>`.

Use complete messages with named interpolation values, such as
`t('inbox.unreadRow', { sender, subject })`. Do not concatenate translated sentence
fragments. A message that differs by Gmail action uses an i18next context, such as
`gmailActions.done_archive`. Draft recipient groups use `drafts.recipientGroups.*`
with `{{recipients}}`, so each language can place its To, Cc and Bcc labels around
the recipient list. React Native renders text directly, so interpolation does not HTML-escape
message content. For counts, use i18next's `_one`, `_other`, and other plural
categories required by the target locale, and pass `{ count }`.

## Interface wording

Interface strings use everyday words. The domain terms in the [Glossary](../GLOSSARY.md)
stay canonical in code, issues and documentation. The owner approved this word list
on 15 November 2026 ([#2006](https://github.com/unwired-dev/product/issues/2006)):

| Domain term           | Interface wording                                                    |
| --------------------- | -------------------------------------------------------------------- |
| Product Account       | your Unwired account; as a name (Settings, buttons): Unwired Account |
| Mailbox Connection    | account: Accounts, Add Account…                                      |
| Mailbox (a folder)    | mailbox, Mailboxes                                                   |
| Mail Profile          | Profile, including in Settings                                       |
| Trusted Device        | your devices in sentences; Trusted Devices in Settings               |
| Enrollment            | approve this device, add this device                                 |
| Private Sync          | sync; explain end-to-end encryption once per screen                  |
| Mailbox authorization | access, as in "Gmail needs your permission again"                    |
| Sending Identity      | From address                                                         |

Recovery Key and Mail Assistance keep their names. Technical server terms (STARTTLS,
ports) appear only where people must match their provider's settings.

An error says what happened, gives the cause when the app knows it, and offers a
useful next step. Never invent a cause.

## Add a language

1. Add `<BCP-47-code>.json` alongside `en.json`. Preserve key names and interpolation
   names. Translate visible labels, accessibility copy, error text, and the native
   menu section. Missing keys fall back to English.
2. Add its code and native language name to `languages.json`. Keep English first
   as the native fallback. Import the new JSON file and register its translation
   resource in `packages/localization/src/shipped-catalogs.ts`, and add the same
   entries to `src/testing/catalogs.ts` and `src/testing/languages.json` so the
   [German test catalog](#german-length-strings) keeps every shipped language.
   The selector reads the manifest automatically; never register a language whose
   catalog is not shipped.
3. Add the code to `CFBundleLocalizations` in
   `apps/macos/macos/UnwiredMail/Info.plist`. Expo generates this list from the
   manifest. Regenerate both native projects so their resource bundles are current.
4. Run the shared and host checks, production bundle checks, and native journeys.
   Verify device-language matching, explicit override, System default, relaunch,
   Mac menus/windows, longer labels, accessibility, plurals, and date formatting.
   Right-to-left languages require layout and native direction qualification
   before adding them to the shipped manifest; this English-only slice does not
   claim RTL support.

Translation resources and language names are shipped application assets. Do not
put message content, credentials, or server responses in catalogs. The retired
SwiftUI prototype and server diagnostic text are outside this client migration.

## Verify

```sh
mise exec -- pnpm lint
mise exec -- pnpm format
mise exec -- pnpm exec turbo run check-types test \
  --filter=@private-email/mobile... --filter=@private-email/macos...
mise exec -- node --test native/localization/test/native.test.mjs
```

The Node integration test requires macOS/Xcode. It compiles the real Foundation
adapter into an isolated temporary app, tests a temporary French catalog and
regional matching and language changes within one process, and launches separate
processes to verify preference persistence and removal. Assertions are disabled
to exercise Release fallback for missing and unparseable catalogs, including
cached lookups. It removes its preferences domain and temporary bundle.
French exists only in tests; it is not shipped.

Follow [Expo native validation](expo-client.md#validate) for the packaged iPhone
and iPad journey, whose Apple registration scenario also checks the Sign In page's Language
menu across relaunch. The
focused Mac language journey chooses from the sign-in page's Language pop-up in two
windows. It checks that repeated preference changes keep one Window menu entry per
open window, remove closed windows and survive relaunch. Unlike the other Mac
journeys it leaves the interface language unpinned, so System Default must
resolve to English: run it on a Mac whose system language is English. Build with
`UNWIRED_MOCK_SCENARIO=registration-performance` so the app opens signed out:

```sh
UNWIRED_MOCK_SCENARIO=registration-performance \
  mise exec -- pnpm --filter @private-email/macos native:build Testing
mise exec -- pnpm --filter @private-email/macos test:native \
  "$PWD/artifacts/macos-inbox/DerivedData/Build/Products/Testing/UnwiredMail.app" \
  testLanguagePreferenceAcrossWindowsAndRelaunch
```

Without a test name the runner selects the mailbox lifecycle journey. Every Mac
journey runs in the runner's disposable signed identity, so both require the
signing/provisioning setup described in the [Mac client guide](macos-client.md#verification).

### German-length strings

[`src/testing/de.json`](../packages/localization/src/testing/de.json) is a German
test catalog for layout checks, never a shipped language. It translates the
strings of the screens in [#2096](https://github.com/unwired-dev/product/issues/2096)'s
frames and Search's No Results and Searching states; other keys fall back to English. Mac and iPhone Mock Mail Session builds offer
it as **Deutsch** after the shipped languages: Metro substitutes
`src/testing/catalogs.ts` for `src/shipped-catalogs.ts`, and the native build (on
iPhone, the Expo localization plugin) copies the catalog and its manifest into
`catalogs.bundle` only when a scenario is set. Shipped builds and bundles without
a scenario never carry it; the bundle check enforces this for the JavaScript bundle.
Every other Mac journey launches with `-interfaceLanguage en`, so a German Mac
still runs them in English.

The Mac German strings journey signs in, relaunches with `-interfaceLanguage de`
and checks the Inbox with a Thread open, the Command Palette, a New Message window,
Settings › Notifications, and Search's No Results and Searching states against the frames,
in Light and Dark:

```sh
UNWIRED_MOCK_SCENARIO=registration-performance \
  mise exec -- pnpm --filter @private-email/macos native:build Testing
mise exec -- pnpm --filter @private-email/macos test:native \
  "$PWD/artifacts/macos-inbox/DerivedData/Build/Products/Testing/UnwiredMail.app" \
  testGermanStrings # or testGermanStringsDark
```

The iPhone German strings journey adds a Gmail mailbox to the Microsoft one,
relaunches with `-interfaceLanguage de` and checks the Inbox, a Thread, a New
Message with the keyboard up, Settings, and Search's No Results and Searching states
against the frames. In the Inbox, the
swipe hint's **Hinweis ausblenden**, a system button, retires the hint
([#3190](https://github.com/unwired-dev/product/issues/3190)). Build the
`registration-performance` Mock Mail Session as the
[mobile entry point](mock-mail-sessions.md#mobile-entry-point) describes, then run it in Dark and in
Light:

```sh
UNWIRED_JOURNEY=testGermanStrings UNWIRED_APPEARANCE=light \
  mise exec -- pnpm --filter @private-email/mobile test:native \
  "$PWD/artifacts/mock-mail/DerivedData/Build/Products/Release-iphonesimulator/UnwiredMail.app" \
  com.apple.CoreSimulator.SimDeviceType.iPhone-18-Pro
```

On an iPad the same journey turns on Mail Assistance while it adds Gmail, relaunches in
German in landscape, with Mailboxes beside the list
([#3515](https://github.com/unwired-dev/product/issues/3515)), and checks Search's No Results
and Searching states beside an empty reader, after the search key ends editing, as the frames
draw them ([#3516](https://github.com/unwired-dev/product/issues/3516)). It then checks the
Inbox with a Thread and its summary open: the sidebar, the Command Input, the heading and its
subtitle, the rows, the reader toolbar and header, and the summary marker. Pass the iPad
device type instead:

```sh
UNWIRED_JOURNEY=testGermanStrings UNWIRED_APPEARANCE=light \
  mise exec -- pnpm --filter @private-email/mobile test:native \
  "$PWD/artifacts/mock-mail/DerivedData/Build/Products/Release-iphonesimulator/UnwiredMail.app" \
  com.apple.CoreSimulator.SimDeviceType.iPad-Pro-11-inch-M5-12GB
```
