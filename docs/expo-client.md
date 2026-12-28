# Expo client and mock Inbox

Setup, coding rules, validation and observable requirements remain in this file.
Architecture notes live in the separate [architecture companion](architecture/expo-client.md).

`apps/mobile` implements [#592](https://github.com/unwired-dev/product/issues/592):
a deterministic Inbox and message detail for iPhone and iPad. The shell is a native
split view: a Mailboxes sidebar column (**All Inboxes**, each Mailbox Connection with
its Inbox and IMAP folders, and **Account**; on iPhone, Account sits in its header and a
floating **New Message** at its bottom corner), the message list with a floating
**Filter**, search and **New Message** bar, which rises above the software keyboard while its
search field is in use (on iPhone, the system toolbar with its integrated search field, #1534), and the reader. Search opens a search mode with **Close Search**
(on iPhone, the toolbar's system close button) and a scope choice, and Filter narrows the Inbox
([search and filters](gmail-inbox.md#searching-saved-mail)). On iPad in Portrait, when the columns sit side by side, Mailboxes hides and the list sits beside the reader until **Show Sidebar** brings it back; in Landscape, launch included, Mailboxes shows beside the list (#3515); each rotation returns to the orientation's default. At the accessibility text sizes Mailboxes hides in either orientation, and **Show Sidebar** shows it in the list's place beside the reader; choosing a Mailbox shows its list again (#2193). Back at the usual sizes, Mailboxes show or hide as they did before (#2768). While the iPad list sits beside the reader, a hardware keyboard's J and K open the message row below or above the open one, as tapping it does, and scroll it to the list's middle, following the Mac's Next Message and Previous Message rules: Drafts and Outbox rows are skipped, J with no message open opens the first and K does nothing, and nothing changes at either end ([#3742](https://github.com/unwired-dev/product/issues/3742)). The keys are taken only with no field focused, so they still type in search and the composer, and do nothing while selecting, while a Draft docks beside the list, while Mailboxes takes the list's place or while a sheet or popover is open. In the Inbox search field there, Down Arrow and Up Arrow open the next and previous result as J and K do, while the field keeps its focus and text; modified arrows still edit the text ([#3858](https://github.com/unwired-dev/product/issues/3858)). On iPad, R, Shift-R and F start a Reply, Reply All or Forward to the open message, as the reader toolbar's buttons do, and do nothing while those buttons are disabled, while the Command Palette or Settings covers the reader or while a sheet is open; like J and K, they still type in a focused field ([#3764](https://github.com/unwired-dev/product/issues/3764)). At any iPad window width, V opens the Command Palette, as Command-K does, at Move to…'s folder or label choice for the open message, as the Mac's V does; it does nothing while the palette offers no Move to…, such as with no message open or Settings over the reader, and like J and K it still types in a focused field and does nothing while a sheet or popover is open ([#3824](https://github.com/unwired-dev/product/issues/3824)) E, Delete and Shift-L archive, delete and pin or unpin the open message, as the reader toolbar's Archive, Delete and Pin do, and do nothing while the toolbar does not offer that button, while the Command Palette or Settings covers the reader or while a sheet or popover is open; they too still type, or delete, in a focused field ([#3822](https://github.com/unwired-dev/product/issues/3822)). While selecting, on iPhone too, E and Delete press the selection's Archive and Delete and, on iPad, Shift-L its Pin ([selection](gmail-inbox.md#organizing-mail), [#3869](https://github.com/unwired-dev/product/issues/3869)). On iPhone the columns collapse into
one navigation stack that opens on the Inbox, with Mailboxes one Back away. The Inbox shows the system navigation bar, whose Back returns to Mailboxes and whose centered title view is the Inbox's title and status line; the bar hides while searching. A leading-edge swipe also returns from the Inbox to Mailboxes, from the reader to the Inbox, and in Settings from a destination to the list of destinations, then to the mail beneath. Each pushed Settings page, including Error Reporting over Privacy and the Welcome screen's Privacy page, shows the system navigation bar, whose Back does the same as that swipe. A Thread view cold-opened from its link has no Inbox beneath it, so only its Back returns to the Inbox. The reader's navigation bar ends in Previous and Next, which open the Inbox row above or below the open message by the same rules as iPad's K and J and are disabled at the list's ends, or both while the open message isn't in the list ([#3926](https://github.com/unwired-dev/product/issues/3926)). It uses synthetic
messages with [native encrypted read-state persistence](private-inbox-storage.md);
production builds now offer [Apple](apple-registration.md) and [Google](google-registration.md)
Product Sign-In, each followed by a choice of Gmail, [Microsoft mail](microsoft-mail.md) when configured for this build, or an [IMAP mailbox](imap-mailboxes.md).
Production mailboxes use [Gmail synchronization](gmail-inbox.md), the
[Microsoft Inbox](microsoft-mail.md) or
[IMAP synchronization](imap-mailboxes.md#synchronization); Gmail, Microsoft and IMAP
connections send. The existing Convex backend
remains available. The [native Mac host](macos-client.md) consumes the same mock mailbox.

With a hardware keyboard on iPhone and iPad, Command-F runs the Command Palette's
**Search Mail** and Command-1 shows **All Inboxes**, as its Favorites row does, also while
Mailboxes is out of view; where a reader or iPad's composer covers the list, each leaves it first
through the same checks as closing it, as on the Mac
([#3765](https://github.com/unwired-dev/product/issues/3765)). Both reach the Inbox with or
without a field focused. Command-F does nothing until the Inbox can search, and neither key acts
while Settings, a sheet such as iPhone's New Message, or the Command Palette is open, as the
Mac's New Message windows take neither.
Command-N runs the Command Palette's **New Message**, as the New Message button does and as
the Mac's File › New Message does, with or without a field focused and also with a reader open
([#3827](https://github.com/unwired-dev/product/issues/3827)). It does nothing while the palette
offers no New Message, such as while no mailbox can send, and, like Command-F and Command-1,
while Settings, a sheet or the Command Palette is open.
While the Inbox is [selecting](gmail-inbox.md), Command-A selects every listed message and Escape
ends selecting, as **Select All** and **Done** do; the window takes neither key otherwise
([#3861](https://github.com/unwired-dev/product/issues/3861)). Shift-Down and Shift-Up then select
the message row below or above the one last tapped or extended to
([#3877](https://github.com/unwired-dev/product/issues/3877)).

Command-Z does what the Inbox's Undo toast does after Archive, Delete, Move to Spam, Not Spam,
Move or a change to selected messages, as the Mac's Edit › Undo does
([#3852](https://github.com/unwired-dev/product/issues/3852)). Where All Inboxes shows a toast for
each connection, it undoes the newest change; without a toast offering Undo it does nothing. A
focused text field keeps Command-Z, and the key does nothing while Settings, a sheet, the Command
Palette, a composer, or a reader covering the Inbox and its toasts is open.

Production launches offer [Apple](apple-registration.md) or [Google](google-registration.md)
registration; the first mailbox is chosen separately: Gmail, [Microsoft mail](microsoft-mail.md) when configured for this build, or an IMAP login. Either sign-in can later be [linked](linked-sign-in.md)
as the other sign-in method. A new account [initializes Private Sync](private-product-sync.md):
the device that wins initialization presents the Recovery Key. Another device of
that account shows a code and [waits for a Trusted Device to approve it](private-product-sync.md#approving-a-new-device), or [unlocks with the Recovery Key](private-product-sync.md#recovering-with-the-recovery-key). Account & Devices [lists every Trusted Device](private-product-sync.md#listing-trusted-devices), the device in hand marked **Current Device**, with each device's kind and last activity; a row opens the device's detail, which holds [Remove](private-product-sync.md#removing-a-trusted-device). Configure the native client IDs and Convex deployment when generating the host.
Select an explicit Mock Mail Session to run the synthetic Inbox journeys.

## Dependencies and coding rules

- Mobile framework and test versions belong to `catalogs.mobile` in
  the root [`package.json`](../package.json). Shared tooling uses the default catalog.
- Use the provided [navigation](#navigation); route parameters identify the selected message.
- The message reader's Copy Link action uses `expo-clipboard`, with the native
  module included in the reviewed Expo autolinking scope. Regenerate and rebuild
  development clients after adding or updating it.
- The iPad reader's Print… uses `expo-print`, also in the reviewed autolinking
  scope; regenerate and rebuild after updating it.
- Follow [native component selection](agents/native-components.md) for controls,
  navigation and presentation. Use provided React Native and Expo components
  before custom equivalents. Compose mail content with React Native `StyleSheet`
  and framework-independent light/dark tokens in `packages/mail-core`; preserve
  accessible names, selection state and keyboard focus.
- Follow the [Effect conventions](agents/effect.md) with the catalog-pinned version.
  React owns presentation state. Opening an unread message marks it read, as Mark as Read does.
- TypeScript, the Effect patcher, Oxlint, tsrs and Oxfmt versions belong to the shared catalog.
  Install runs `effect-tsgo patch --oxlint --tsrs` once at the workspace root. Every
  TypeScript config includes the `@effect/language-service` plugin configuration;
  its diagnostics run once through Oxlint. The shared
  [Effect lint policy](agents/effect.md#enforcement) applies to every configuration.
- Vitest tests the shared core; Jest Expo and React Native Testing Library test
  message selection and unavailable routes. Their animation resolver uses the
  Worklets and Reanimated web implementations that Reanimated's own Jest resolver
  selects, matching package directories exactly because Bun names Worklets in
  other packages' directories; native motion still needs device qualification.
  The root Fallow configuration covers the mobile and Mac apps with the shared
  packages, so the blocking audit gate also checks app changes.
- Types use React Native's Strict TypeScript API, the default since React Native
  0.87: refs use instance types such as `ViewInstance` and `TextInputInstance`,
  and optional props accept `undefined`. React Native removes the legacy types after
  0.88, so do not opt back into them. `react-native-webview` 14 types every prop of
  `WebView<P>` as `never` unless `P` is set
  ([react-native-webview#3970](https://github.com/react-native-webview/react-native-webview/issues/3970)),
  so typed refs use `WebView<object>`.

One root `package.json` and `bun.lock` manage all packages under
[ADR 0064](adr/platform.md#adr-0064-isolate-mobile-and-macos-native-dependencies). Shared tooling
and Effect use the default catalog; mobile renderer, Expo and test packages use
`catalog:mobile`. The app consumes `mail-core` through `workspace:*`, so source
edits are immediately available without reinstalling. Keep React and native
imports out of that shared package. Run bundle and native autolinking checks for each host.

### Effect setup and imports

Effect is also a root development dependency, making `node_modules/effect/AGENTS.md`
and `node_modules/effect/src` available to agents. Read the installed guide before
writing Effect code, as directed by the upstream
[Effect setup skill](https://github.com/Effect-TS/skills/blob/main/skills/effect-ts/SKILL.md).
The skill was applied once for setup, without installing it into the repository.

Use namespace imports from Effect module subpaths:

```ts
import * as Effect from 'effect/Effect';
import * as Layer from 'effect/Layer';
```

All host and root Oxlint configurations enforce `effect-imports/namespace-imports` for
`effect/*` and `@effect/*`. Named, default, side-effect and root `effect` barrel
imports fail lint, including named type imports. Named and star re-exports fail
the same way, as do any re-export or dynamic `import()` of the `effect` barrel.
Namespace type imports, `export * as Module from 'effect/Module'` and dynamic
imports of a subpath are allowed. The TypeScript Effect plugin also suggests namespace imports for the
installed Effect packages; Oxlint is the enforcement layer. Run
`bun run test:tooling` from the root to check every configuration against accepted
and rejected import forms and the [boundary rules](agents/effect.md#enforcement).

### Compatibility pins

Native packages follow the selected Expo version's exact
compatibility map, rather than independently upgrading the renderer or native
peers. Keep the mobile Babel preset within the selected Expo package's declared
dependency range; [`catalogs.mobile`](../package.json) holds both pins.
Keep React paired with the selected React Native renderer. Router's transitive
native peers (gesture handler, Reanimated and Worklets) are explicitly installed
for reproducible autolinking. `react-dom` is a development peer requirement and
must not appear in the iOS production bundle.

The selected baseline is Expo SDK 58 (`expo` 58.1.5, React Native 0.88.2,
React 19.3.0), the SDK the [Expo Duo guide](https://expo.dev/blog/supporting-iphone-duo) names
for Duo development, with every native peer at its SDK 58 bundled version. The
Mac host keeps its separate `catalogs.macos` renderer (react-native-macos 0.83.1)
and shares the `react-native-webview` 14.0.1 patch. SDK 58 generates the UIKit
scene lifecycle and no longer installs `expo-symbols` for Expo Router, which loads
it only when present; the app draws SF Symbols through its own design views.
The pinned `expo-dev-launcher` 58.1.1 patch drops the development launcher's
iOS 27.1 toolbar axis, which the Xcode 27.0 SDK in CI cannot compile. Remove it
when CI builds with the iOS 27.1 SDK.

Inbox keyboard tracking uses `react-native-keyboard-controller`. Bar controls and
notices must accept presses with slight finger movement during keyboard motion
and keep one accessibility element per control (#1508). Reanimated's
`IOS_SYNCHRONOUSLY_UPDATE_UI_PROPS` static flag remains enabled for other motion;
rebuild the native app after changing it. Both composers
use that library's `KeyboardAvoidingView`, which follows the keyboard frame by
frame. The pinned keyboard-controller patch clears its padding when avoidance
is disabled, preserving the iPad composer's collapsed layout, and keeps the
keyboard's progress between 0 and 1, so a keyboard reported without height no
longer collapses the expanded iPad composer (#2885). Remove the patch when the
supported upstream version does both itself.

The composer body shows a Draft's stored fonts through React Native's iOS font
lookup, which already falls back to the system font at the stored size, weight
and italic when a family is not installed. Like the Mac renderer since React
Native macOS 0.83.0, it needs no patch for this.

Keep the Effect patcher, Oxlint and `tsrs` on the compatible catalog versions and
update them together: Oxlint runs its type-aware rules on `tsrs-lint`, the Rust port
of tsgolint that `tsrs` ships, and `@effect/tsgo` lists the tsrs and Oxlint versions
its patch supports. TypeScript 7 is intentionally
excluded from `expo install --check` because Expo recommends TypeScript 6 while
the selected Effect tooling patches TypeScript 7. Jest follows the major
`jest-expo` builds on (30 for SDK 58), and Testing Library's `test-renderer`
follows the version `jest-expo` depends on. When updating the Expo companion versions,
replace the exact `minimumReleaseAgeExcludes` entries in
[`bunfig.toml`](../bunfig.toml) they needed, drop obsolete
exceptions for the same packages, then verify a frozen install and
`expo install --check`. Node and Bun versions belong to
[the root toolchain](../README.md#local-development).

### Navigation

The shell uses the navigation React Native Screens 4.31.0 and Expo Router 58.1.2
provide on Expo 58.1.5 and React Native 0.88.2:

- `Split.Host` with Mailboxes, Inbox and reader `Split.Column`s in
  [`app/_layout.tsx`](../apps/mobile/app/_layout.tsx). The split API is experimental
  in React Native Screens. The regular layout tiles the columns; the compact layout
  collapses them into one navigation stack, which opens on the reader when a message
  is selected and on the Inbox otherwise.
- Expo Router routes in the reader column: `message/[id]`, `thread/[id]` and
  `compose/[draft]` select a message, a Thread and a Draft. An IMAP message's Thread
  lists the messages this device saved for it
  ([Thread view](catch-up.md#thread-view)). The `(reader)` group's
  layout draws the reader for `message/[id]` and beneath `compose/[draft]`, so a
  composer opening or closing over a message leaves that reader mounted.
- `ScreenStack` for iPhone Settings
  ([`registration-gate.tsx`](../apps/mobile/src/registration-gate.tsx),
  [`settings.tsx`](../apps/mobile/src/settings.tsx)) and the Welcome screen's Privacy
  page ([`error-reporting.tsx`](../apps/mobile/src/error-reporting.tsx)). Each pushed
  page shows the stack's system navigation bar. iPad shows Settings in columns.

UIKit owns Back, the leading-edge swipe and its cancellation, column collapse and
expansion, and the Settings navigation bars. The app owns route selection: a completed
compact Back or swipe from the reader closes its route, a cancelled swipe changes
nothing, and Draft exit guards preserve an open Draft. The app also owns the Command
Palette entry points on its titles: a downward swipe, an accessibility action and its hint.

The app registers `mailto:` beside `unwired-mail:`, so iOS delivers the link to Expo.
[`+native-intent.tsx`](../apps/mobile/app/+native-intent.tsx) then hands it to
[`mail-link.tsx`](../apps/mobile/src/mail-link.tsx) instead of routing it. That module keeps
the link in memory and, when Expo still holds it as the launch link, clears Expo's record so
that a Router started again in the same process does not receive it twice. Once a Draft can start (sign-in, Profile Lock and Drafts
loading), [`mail-link.tsx`](../apps/mobile/src/mail-link.tsx) starts one from the Startup
Profile's [Default Sending Identity](domain/messages-and-delivery.md), holding the link's
To, Cc, Bcc, Subject and Body as on the Mac; `from` and other fields are ignored, and
nothing is sent. The window then shows that Profile with the Draft open. An open composer
is left first, as for any other destination, and **Keep Editing** drops the link. The link
belongs to the Product Account signed in when it arrived, or else to the first one signed in
afterwards. Signing that account out, or into another, drops the link, and a `mailto:` link
never changes which account the current route belongs to. Choosing
Unwired Mail as the default email app also needs Apple's mail-client entitlement
([#1944](https://github.com/unwired-dev/product/issues/1944)).

Two native adapters in [`UnwiredDesign.m`](../native/design/UnwiredDesign.m)
fill the remaining gaps. Delete each when its condition holds:

| Adapter                                        | Gap                                                                                                                                                                                                                                                                                                                                                  | Delete when                                                                                                           |
| ---------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | --------------------------------------------------------------------------------------------------------------------- |
| `UnwiredNavigationChrome` (`NavigationChrome`) | `Split.Column` takes no header configuration. `headerConfig` and `ScreenStackHeaderCenterView` work only inside a `ScreenStack`, and one nested in a column adds a second bar without the split view's Back. The adapter hides a compact column's bar while it shows its own header, or keeps it with the screen's Back label, count and title view. | Split columns accept header configuration, including a title view and Back item.                                      |
| `UnwiredSearchToolbar` (`SearchToolbar`)       | Expo Router's `Stack.SearchBar` and `Stack.Toolbar` work only in a stack, React Native 0.88.1 has no toolbar or search controller, and items on the outer collapsed stack never render. The adapter gives the iPhone Inbox column its toolbar and integrated search field ([#1534](https://github.com/unwired-dev/product/issues/1534)).             | Split columns, or Expo Router over them, accept toolbar items and `headerSearchBarOptions` with integrated placement. |

The adapters' Back items show no menu, which would show an empty capsule
([#968](https://github.com/unwired-dev/product/issues/968)).
The regular layout's window bar fills a third gap. The approved iPad frames (Inbox
70:10332 and 70:10711, Search Results 98:37916 and 98:38223, and keyboard frames
622:78822–79705) centre one floating Search bar on the window's bottom edge, across
the list and reader columns. The owner chose to keep that placement
([#1055](https://github.com/unwired-dev/product/issues/1055#issuecomment-6531549529)).
No provided API places search there:

- React Native Screens 4.31.0 configures search only in a `ScreenStack` header
  (`RNSScreenStackHeaderConfig`, `RNSSearchBar`). A `Split.Column` takes only
  children and appearance events (`SplitScreen.types.ts`).
- Expo Router's `Stack.SearchBar` and `Stack.Toolbar` need a stack, and React
  Native 0.88.1 has no search controller.
- UIKit's `searchController` belongs to one column's navigation item
  (`UINavigationItem.h`, iOS 27.2 SDK). `UINavigationItemSearchBarPlacement` puts
  it in that column's navigation bar, or centres it there (`IntegratedCentered`).
  `searchBarPlacementAllowsToolbarIntegration` moves it into an iPhone toolbar, and
  `searchBarPlacementAllowsExternalIntegration` into the trailing column's bar.
- `@expo/ui` 58.0.28's `searchable` placements (`automatic`, `toolbar`, `sidebar`,
  `navigationBarDrawer`) belong to a SwiftUI navigation container's bars.

[`inbox-bar.tsx`](../apps/mobile/src/inbox-bar.tsx) retains `createWindowBar`,
`WindowBarHost` and the `FloatingBar`/`SearchField` composition for this gap.
They show the Inbox's floating bar over the split view's bottom
edge and lift it above a docked keyboard; `expo-glass-effect` draws its glass and a
React Native `TextInput` is its field. The compact layout keeps the bar in the list.
Replace this window-wide composition when a provided split view or search API places
one field across all columns at the window's bottom edge, or an approved design
moves Search into a column. Keep any parts still used by the compact layout.

The other custom chrome is the Mailboxes header on iPad and iPhone. iPad also keeps
its **Account** footer; iPhone's Mailboxes header holds **Edit** and **Account** and its floating
bar holds **New Message**. **Edit**, in iPhone's header and beside the iPad sidebar's
toggle, shows Favorites with each row's checkmark and drag handle until **Done**
([#2611](https://github.com/unwired-dev/product/issues/2611)). Tapping a row shows or
hides it, except All Inboxes, and VoiceOver reads it as shown or hidden; dragging its
handle, or its Move Up and Move Down actions, reorders it. Each Mailbox Connection
follows with a checkmark and handle on its header, which hide or move the whole
connection, and its folders as Edit rows; its Inbox stays shown. These rows are drawn from
React Native views, as on the Mac: SwiftUI's `List` edit mode would reorder them, but
Favorites shares one scroll view with the Mailbox Connections' rows.

Settings › **Accounts** lists each Mail Profile's Mailbox Connections in a SwiftUI
`List` ([#3864](https://github.com/unwired-dev/product/issues/3864)). **Edit** turns
on its edit mode, whose drag handles reorder a connection within its Profile, and
**Use Standard Order** returns every Profile to the order its connections were added.
A move that cannot be saved keeps the last order and shows a toast with **Try Again**.
Each row also starts with the connection's Color dot and names its Color in words
([#3997](https://github.com/unwired-dev/product/issues/3997)). Outside Edit, the row opens
its **Color** page, a SwiftUI `List` of No color and the five Colors with a check on the
saved one; a choice saves it, and the connection's unread dots in the message list take it.
A save that fails keeps the last Color and shows a toast naming both Colors, with
**Try Again**.

## Install and run

From the repository root, activate the [mise toolchain](../README.md#local-development):

```sh
mise exec -- bun install --frozen-lockfile
cd apps/mobile
mise exec -- bun run ios --device
```

Use Xcode 27, an iOS 27 simulator runtime, and CocoaPods. `bun run ios` generates and
builds the development client and starts Metro; subsequent JavaScript work can
use `bun run dev`. These commands use a development build, not Expo Go. From the
repository root, `mise exec -- bun run ios --device` and `mise exec -- bun run dev:ios` run the same commands
through Vite+. `bun run ios` loads the root `.env.local` if it exists; set
`UNWIRED_DEVELOPMENT_TEAM="<your team ID>"` there so Expo signs with that team
instead of asking which keychain identity to use. The Sign in with Apple
entitlement makes even simulator builds sign.

If `apps/mobile/ios` already exists, apply the team before the next build. From
`apps/mobile`, run
`UNWIRED_DEVELOPMENT_TEAM="<your team ID>" mise exec -- bun run native:generate`.
This command takes the team from the environment; it does not load the root
`.env.local`. `bun run ios` reuses an existing native project and its signing team.

Native projects are generated and ignored. Regenerate with `bun run native:generate`
after changing native dependencies or app configuration. Root `bun install`
applies the pinned `expo-glass-effect` patch; regenerate and rebuild after changing
it, and verify reader toolbar padding dismisses an open menu while buttons still work.
The pinned `react-native-screens` patch is native as well: CocoaPods records the
patched package's directory, whose name carries the patch hash, so after changing
the patch regenerate before rebuilding, or Xcode keeps compiling the previous patch.
Check the built binary contains the changed symbol.
Root `bun install` also applies the pinned `@expo/ui` patch. Changes to its JavaScript
require rebundling without regenerating the native project. Verify by swiping
the Filters sheet away and confirming the floating bar stays visible throughout
dismissal; repeat after Apply. Its Swift change to `Popover` draws iPad popovers
without an arrow, beside their control (#2255), sized to their content without the
safe area SwiftUI would add to it (#3132); like the screens patch, regenerate
before rebuilding after changing it, and open Filters on iPad to verify.
Keep native changes in
config plugins. The design plugin compiles `native/design`, the SF Symbol and
other native design views the Mac host shares: it copies their sources into the
generated project, so regenerate after editing them and check the built binary
contains the changed symbol. Liquid Glass uses `expo-glass-effect`. The bundle ID is `dev.unwired.mail`, the version comes from
`apps/mobile/package.json`, and the icon is the Icon Composer document in
`native/app-icon/UnwiredMail.icon`. The app sets deployment target 27.0. Expo SDK 58
generates the UIKit scene lifecycle that apps built with the iOS 27 SDK need to
launch; its scene delegate forwards opened URLs to the app delegate overrides the
private-inbox config plugin adds.
The `expo-background-task` and `expo-task-manager` plugins add the `fetch` and
`processing` background modes and the scheduler identifier for
[Gmail freshness](gmail-inbox.md#freshness-across-app-lifecycles). The app adds the
`remote-notification` mode and the `aps-environment` entitlement for
[push wake routes](gmail-inbox.md#push-wake-routes); distribution signing selects
production APNs. The private-inbox config plugin registers for remote notifications
at launch and hands token and wakes to native code. The app identifier's Push
Notifications capability must be enabled for signed builds.
Simulators report background tasks as restricted, so the app registers none there.
The app entry defines the Gmail task before Router starts, including launches
that mount no screens. A failed background-task registration logs a fixed
diagnostic and leaves foreground catch-up available.

For a packaged Release build with no running Metro server:

```sh
cd apps/mobile
mise exec -- bun run ios --configuration Release --device
```

For automated native checks, follow the [Simulator ownership policy](agents/native-validation.md):
create fresh task-owned devices, use their UDIDs, isolate DerivedData and result
paths, and shut down/delete only those devices in a failure-safe cleanup trap.

## Validate

Run the relevant [shared validation commands](../README.md#validation) from the
root, including the pinned Fallow audit when required. The root diagnostic scan
does not substitute for that gate. Run the additional mobile checks from `apps/mobile`:

```sh
mise exec -- bun run check-types
mise exec -- bun run test
mise exec -- bun run expo install --check
mise exec -- bun run build
mise exec -- bun run verify:bundle
```

`build` exports production Hermes bytecode and source maps. `verify:bundle`
checks the mobile React/native versions, shared mailbox source, Effect and native
split view, and rejects the Mac renderer graph, React DOM and backend sources.
It then requires Expo's native autolinking result to match the allowed Expo and
React Native modules exactly. Adding a native module requires an explicit update to
the [mobile verifier](../apps/mobile/scripts/verify-native.ts). Update the
[shared Swift package check](../scripts/private-inbox-pins.test.mjs) for new
Private Inbox packages. It runs in `bun run test:tooling` and checks revision pins and the exact SwiftPM version of
GoogleSignIn against the lockfile. The Expo host gets GoogleSignIn from CocoaPods.
Run native builds and interaction tests separately.
The primary CI job lints and formats the whole repository from the root, and
runs types and tests for mobile, core, contracts and the retained Convex backend,
plus the Effect import-policy tests. Formatting skips `AGENTS.md` files, whose
managed blocks agent tools rewrite, and the generated Icon Composer `icon.json`.
The Mobile workflow checks Expo compatibility and the production bundle.
Its native jobs also build the Release app on pull requests ready for review that
affect this host. Every night, and when dispatched for a branch, they build it from
that branch and run the iPhone and iPad interaction journeys in parallel
`Expo native E2E` jobs.
Legacy Swift CI and manual qualification jobs are disabled by maintainer decision.

A focused native XCTest journey is also available through the
[isolated Mock Mail Session runner](mock-mail-sessions.md). Select
`UNWIRED_MOCK_SCENARIO=open-read-relaunch` when building the simulator Release
app (from `apps/mobile`, or root `bun run native:build:ios`); ordinary builds are
rejected by this runner:

```sh
UNWIRED_MOCK_SCENARIO=open-read-relaunch mise exec -- bun run native:build
mise exec -- bun run test:native ../../artifacts/expo-bootstrap/DerivedData/Build/Products/Release-iphonesimulator/UnwiredMail.app
```

The runner requires Ruby with CocoaPods' `xcodeproj` gem (`RUBY` may select that
Ruby executable) and the iOS 27 runtime. It creates and cleans up its own
iPhone 18 Pro and iPad Pro 11-inch M5 simulators, denies the app Contacts access
on them so typing a recipient raises no system prompt, and keeps logs and xcresults
under `artifacts/expo-bootstrap/`. Before each journey it waits, for about five
minutes at most, until the new simulator's own processes are quiet: after boot a fresh
device renders its wallpaper gallery for minutes, and on CI's three-core runners
that stalled XCUITest's launch and terminate (#2336). It prints how long the wait took and whether the device went quiet. Simulator device type identifiers after the
app path limit the run to those devices; without them both devices run in turn. A testmanagerd socket/CoreSimulator disconnect
or zero-test success triggers one retry on a fresh owned device; assertion
failures fail immediately. The root `bun run test:legacy-hosts` command exercises
these retry and cleanup paths with stub tools (requires zsh). The native runner uses Dark appearance by default;
`UNWIRED_APPEARANCE=light` repeats the journey in Light. In Dark, the bottom-edge pixel comparison verifies that the iPhone Inbox
surface reaches the screen edge after scrolling to the list's end and after leaving the reader. In Light, the window matches the surface,
so that comparison cannot detect a surface that stops short. Both appearances verify that iPhone's Filter, search field and New Message are items of the system toolbar at those points, which UIKit places above the home indicator (#1534). They also verify that the list runs under the bar to the window's bottom edge, and that the list's scroll indicator track ends at the bar at rest, while searching above the keyboard and after Close Search (#1506). The same journey also covers packaged launch, a pull on the list that settles back to its first row without opening the Command Palette, scrolling the list's end clear of the floating bar, reader return, the floating search field
staying above the software keyboard, a search result under Top Results, search staying open and focused while its query is cleared, retyped and replaced, one tap opening that result while the field has focus and the keyboard leaving ([#2549](https://github.com/unwired-dev/product/issues/2549)), Close Search, on iPhone the Command Palette's Search Mail focusing the toolbar's search field and a downward swipe on that field reopening the palette, selecting and replacing a message, a swipe released early from **Summarize**, a system button, that runs nothing ([#3269](https://github.com/unwired-dev/product/issues/3269)), the Command Palette's last command scrolling above the software keyboard over a reader at a larger text size after relaunch and running, and compact
back navigation. On iPhone, the Inbox's title and status line must sit centered in the navigation bar beside its single Back to Mailboxes, which search hides and Close Search restores. Two Back holds verify the return to Mailboxes after release and reopening the Inbox each time; leading-edge swipes from the Inbox verify that one released early keeps the Inbox and a completed one shows Mailboxes, and a downward swipe on the bar's title opens the Command Palette. After each return, Mailboxes must show no navigation bar and keep its heading where the first return placed it. After the first hold, the Mailboxes surface must reach the top and bottom edges (detectable in Dark only, as for the Inbox), and in both landscape orientations its rows must keep clear of the Dynamic Island. After a vertical drag, leading-edge swipes verify that a swipe held and released early leaves the preview reader open, and that a slow and a fast swipe, each released while still moving, return to an Inbox that no longer selects the message and reopens it. A swipe from a message opened in search results returns to those results with the query kept. After the larger-text relaunch, a swipe from the list's last message returns to the list at the same scroll position. The selected-message check and both reopenings after swiping Back, plus both reader openings in the `registration-apple` journey, verify on iPhone that the navigation bar's system Back is the reader's only Back and that the reader's surface fills the bar. The short preview message fits on screen, even at the larger text size. With that reader open, the `registration-apple` journey also fails a Draft's save and verifies that the composer keeps its edits through a slow and a fast edge swipe while the reader's Back stays covered, and through an `unwired-mail://` link whose Save Draft fails again, until **Try Again** saves and closes it. A new composer with an unfinished recipient also stays open past that link. Before the journey sends a new message from its Work Profile, a long press on Send opens the Send menu, whose **Remind Me to Send…** sets **Tomorrow Morning** from the iPhone sheet or the iPad popover's **Set Reminder**, and the composer stays open with the Draft's reminder banner. The sent message waits in the Outbox, which the journey opens from its row after Sent in Mailboxes; the Primary Profile shows no Outbox row, and once delivery takes the message the row leaves Work's Mailboxes. The journey's later send likewise opens the Outbox from Mailboxes and waits for the row to leave ([#2589](https://github.com/unwired-dev/product/issues/2589)). The local `registration-thread` journey swipes back after scrolling long plain-text and HTML bodies, keeping the reading position, then reopens each to verify that the reader reaches the window's bottom edge, its Reply ends 38pt and New Message 40pt above it, and the body's end scrolls clear of them, and from a Settings destination, whose Open Inbox shows the kept Inbox rather than Mailboxes ([Mock Mail Sessions](mock-mail-sessions.md)). What shows beneath the page during a drag remains unverified; only a screen recording shows it. It does not claim hardware keyboard,
VoiceOver, resize or physical-device qualification. Native E2E runs in separate jobs from the Linux bundle check; see
[recorded evidence](qualification/expo-react-native-client.md).

The three component tests cover selecting a message, replacing the selected
message and rejecting an unknown identifier. The shared service tests cover
lookup failure. Read-state changes, including the one opening makes, and storage
recovery have additional shared and component coverage. The [private storage checks](private-inbox-storage.md#verification)
exercise real encryption and credentials separately. Real provider, authentication,
delivery and production observability belong to their approved follow-up slices.

### Native E2E in CI

The [Mobile workflow](../.github/workflows/mobile.yml) uses GitHub's arm64
[`xcode-27` image](https://github.com/actions/runner-images/blob/main/images/macos/xcode-27-arm64-Readme.md)
with Xcode 27.0 selected explicitly and the iOS 27.0 simulator runtime. The
native work is split into jobs that run side by side so that simulator startup,
which dominates the duration, is not paid serially:

- `Expo native build` performs a frozen root installation, runs the macOS-only
  legacy-host contracts (`mock-mail-runner.test.mjs`, `reporting-artifacts.test.mjs`),
  `native/design` and `native/localization` probes and cleared-scenario project
  generation lint, prebuilds and caches `InboxProbe` on cache miss, generates the
  iOS project with the test-only `open-read-relaunch` scenario, installs Pods,
  builds an ad-hoc signed arm64 simulator Release app with packaged JavaScript
  (reusing cached CocoaPods, SwiftPM checkouts and compiled sources). Nightly and
  dispatched runs also upload it as a tar archive (`expo-native-app-<run id>`).
- `Expo native E2E (iPhone)`, `Expo native E2E (iPad)`, `Expo native visual capture (iPhone)`
  and `Expo native visual capture (iPad)` start in parallel when a nightly or
  dispatched build finishes. Each downloads that app, restores the cached `InboxProbe` build and
  runs its journey (`testSelectAndReplaceMessage` or `testInboxVisual`) on its own
  simulator via `test-native.zsh`; the visual capture jobs upload the screenshots
  for Ubuntu comparison. These jobs need no JavaScript installation.

The [Native workflow](../.github/workflows/native.yml) holds the checks that outlive
this host. `Swift package tests` installs the workspace without either legacy app and
runs the package tests, the Darwin-only distribution contracts, the storage runner
contracts and the native error reporting tests, reusing cached `.build` directories.
`Swift archives` compiles the package tests for iPhone and iPad, checks the Release
archives and compiles the [registration and testing apps](../apps/apple/check-variants.rb), without workspace JavaScript packages. The required `Swift client` check
passes when both do or the changes skip them. Drafts report `Swift client (draft)`
instead, so a draft cannot satisfy it. `Native storage checks` runs the [private storage
checks](private-inbox-storage.md#verification) without installing workspace JavaScript
packages.

The `xcodebuild` jobs reuse Xcode's compilation cache, enabled by
[`compilation-cache.xcconfig`](../scripts/compilation-cache.xcconfig). It matches file
contents and paths, so give each build a fixed DerivedData path. A random one never hits.
The nightly Native and Mobile runs start without that cache and save a fresh one, which
pull requests and pushes only restore. After an Xcode update, dispatch both workflows on
`main` to refresh it sooner.

No signing credentials, provider accounts or running Metro server are required.

In the interaction journey, assertion failures fail immediately, zero selected tests
never pass, and only recognized infrastructure failures or zero-test success receive
one fresh-device retry. Visual capture runs with `UNWIRED_ALLOW_VISUAL_FAILURE=1` and a
420-second capture deadline: a failed or late capture leaves its job green, and the
visual report flags the missing screenshots. The build job has a 35-minute timeout and each journey job a 45-minute
timeout; the journey step has a separate 38-minute limit for harness
compilation (skipped on cache hit), one simulator startup, its settle wait and
its journey, including the bounded infrastructure retry. The storage job has a
75-minute timeout. Its 60-minute native integration step allows one SwiftPM
binary download retry, one fresh-simulator retry and cleanup. Superseded runs
and runs for closed pull requests are cancelled.
Logs and XCTest result bundles, including screenshots, run ownership, simulator
IDs, exit results and, for the journeys, host load, are uploaded with seven-day retention, including on failure,
as `expo-native-<interaction|visual>-<device>-<run id>-<attempt>`,
`expo-native-build-<run id>-<attempt>` and `native-checks-<run id>-<attempt>`.
Re-running a failed journey job reuses the app from the original build while that
artifact is retained.

The `Expo native E2E (iPhone)` and `Expo native E2E (iPad)` checks cover the mock
Inbox. They do not qualify the separate native Mac host or real provider
integration. Repository branch protection must select `Expo native build` and
`Native storage checks` separately if they should block merging. Do not require the
journey checks: pull requests skip the `native-e2e` job before GitHub expands its matrix,
so the device names never report and a required one would block every merge.

## Appearance

Settings' **Appearance** page ([#2168](https://github.com/unwired-dev/product/issues/2168),
a slice of [#1727](https://github.com/unwired-dev/product/issues/1727)) offers
Light, Dark and System on iPhone and iPad. Light and Dark override the app's
windows, so screens, native bars and menus switch at once; System, the default,
follows iOS again. Increase Contrast and Reduce Transparency apply in every
choice. The choice is a Device-Local Preference kept in this device's user
defaults (`UnwiredAppearance`, as on the Mac), and the root layout applies it
before the first screen draws.

Below it, **List density**
([#2202](https://github.com/unwired-dev/product/issues/2202)) offers Comfortable,
the default, and Compact for the window's Mail Profile. Compact lets a Thread-list
row's subject wrap and keeps one preview line at every text size; Comfortable keeps
the row the core Inbox frames draw. Density is a synchronized Mail Workflow
Preference: it is stored encrypted on the device and reaches the Profile's other
Trusted Devices through [Private Sync](private-product-sync.md). A choice storage
refuses shows that it was not saved, with **Try Again**, and so does an alert for a
refused change in the sidebar's Edit mode.

The default Gmail registration journey checks both pages on iPhone and iPad,
across a change of the device's appearance and a relaunch
([native journeys](native-journeys.md), [#2210](https://github.com/unwired-dev/product/issues/2210)).

## Reading

Settings' **Reading** page ([#2483](https://github.com/unwired-dev/product/issues/2483),
a slice of [#1728](https://github.com/unwired-dev/product/issues/1728)), in its own
Mail group, zooms received formatted mail on iPhone and iPad. **Text Size** reads
Follows iOS: app text, and plain-text messages, keep following Dynamic Type.
**Message Zoom** offers Safari's page zoom levels from 50% to 300%, 100% by default.
The reader applies the zoom to the mounted sanitized document as the app's own CSS `zoom`
(the patched WebView's `messageZoom`, set by the isolated client-world measurement), so
the stored message and Drafts never change, and an open reader follows a change in place,
keeping the text at the top of the reader where it is as a refit does
([#2684](https://github.com/unwired-dev/product/issues/2684)); WebKit's minimum font size still floors
the smallest text below 100%. The zoom is a Device-Local Preference in this
device's user defaults (`UnwiredMessageZoom`). **Fit Wide Messages to the Screen**
([#2485](https://github.com/unwired-dev/product/issues/2485)), on by default as in
the frames and iOS Mail, shrinks a formatted message wider than the reader to its
width at every Message Zoom; off, it scrolls sideways. CSS `zoom` cannot fit:
WebKit's minimum font size and optical sizing keep the text wider. The reader
instead marks the document with app-owned CSS: `--unwired-fit`, a zero-height
root, so WebKit's own scroll ends at the shrunk content, and a `display:flow-root`
body, so floats shrink with it. Each measurement in the patched WebView's isolated
client world, at load and after every remote image update, first lays the message
out normally. Only content that overflows, on either side, widens the body to its
widest content (`width:fit-content`, `min-width:100%`); text that wraps within
the view keeps its size. The body's `transform` then scales the full span, content
past the left edge included, to the view's width and moves it into view, or is
removed, in the same navigation. The height reported is the shrunk body's bottom,
since the root never measures shorter than the view. A refit or a zoom change to a new scale rewraps
the text, so the measurement first finds the character at the top of the reader's
visible area, the first text across that row outside an image placeholder, or, in a row without
text, the same point in the element there: a document taller than its view keeps that character in place in
WebKit's own scroll, one that grows past the reader's 20,000-point height cap scrolls
WebKit by the excess, one that shrinks below the cap returns WebKit's scroll to its top, and the reader
moves its offset by as far as the measurement reports the character moved. The reader's WebView uses WebKit's mobile content
mode, so iPad, too, leaves a wide document to this fit instead of zooming it out
with an unscaled height. The switch is kept in `UnwiredFitWideMessages`.

**Message Zoom…** ([#2806](https://github.com/unwired-dev/product/issues/2806)),
the last item of the reader's More menu, zooms the open message alone. It shows
the current level and is dimmed while the reader shows no received formatted
document. It opens a system popover on More, as the approved I2 and P2 frames draw
it: **Zoom In** and **Zoom Out** step through the Message Zoom levels and stop at
50% and 300%, **Actual Size** returns to 100%, and **Use … for All Messages** keeps
the level as Message Zoom. The open message's own zoom lives in memory: closing the
message, or opening another, drops it, and the next message opens at the stored
Message Zoom. Plain-text messages, provider content and Drafts don't change, and
Fit Wide Messages to the Screen keeps fitting at any level. Beside the iPhone Reply
sheet, which offers the other actions, More lists only Message Zoom…. The Mac's
Message zoom and fit are in the [macOS client](macos-client.md#reading).

On iPad, **Print…** ([#3535](https://github.com/unwired-dev/product/issues/3535)) leads
the reader's More menu in its own group, as the approved P1 frame draws it. It is dimmed
until the open message's body has loaded, and the reader of a Thread doesn't offer it. It
opens the system print panel (`expo-print`) with the page the Mac prints: the subject,
the sender's name and address and the date above the body as the reader shows it.
Formatted mail keeps its sanitized document and policy, so only remote images the reader
has already loaded appear, and plain text prints as text; printing loads nothing from the
network. A second Print… while the panel is open starts nothing, closing the panel says
nothing, and a page that cannot be prepared is explained in an alert. iPhone's frames
have no Print….

On iPad, **Export as PDF…** ([#3553](https://github.com/unwired-dev/product/issues/3553))
follows Print… in the same group and is offered exactly when Print… is. It renders the same
page to a PDF (`expo-print`) and opens the system Save to Files picker, the one that saves
attachments, with the file named after the subject (a slash or colon becomes a hyphen, and a
name longer than 255 bytes is shortened). The rendered PDF is deleted once its protected copy
is staged, readable by this user only, and that copy once the picker closes; launch clears any left by a terminated app.
When another message opens while the PDF renders, the PDF is deleted and no picker opens. A second Export as PDF… or Print… while
either is open starts nothing, cancelling says nothing, and a PDF that cannot be made or
saved is explained in an alert.

## Interface language

The Sign In page and Settings' **Language** offer a Language menu picker with System Default and a
saved English override. See
[interface translations](localization.md) for catalogs, adding languages, native
menu behavior, and language verification.
