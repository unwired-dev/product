# Expo client: architecture notes

Architecture notes for [docs/expo-client.md](../expo-client.md).
Extracted passages retain their source scope; prototype details do not establish
replacement requirements or release qualification.

## Stack and boundaries

Apply the [native component selection policy](../agents/native-components.md)
to new UI and migrations. The custom views and navigation wiring described below
record the current implementation, not requirements to retain them.

- The shell composes `react-native-screens`' experimental `Split.Host` and
  `Split.Column` directly, with Expo Router's `Slot` in the reading column. This is
  the same native host as Router's explicitly accepted alpha `unstable-split-view`;
  its wrapper hides the columns' appearance callbacks. UIKit owns compact Back and
  edge-swipe transitions. A leading column's `onDidAppear` lets the route follow a
  completed Back when collapsed and no composer is open; a cancelled swipe keeps
  the reader. The column API exposes no navigation item or bar configuration, so
  `UnwiredNavigationChrome` retains bar visibility, surface fill, system Back
  items without a history menu, and the collapsed iPhone Inbox's React title
  view. React Native lays out that title and owns its Command Palette entry;
  UIKit owns the bar and Back transitions. Remove these adapter parts when Split
  columns expose the required header configuration. It no longer detects pops.
  Route parameters identify the selected message. The iPhone registration gate owns an outer
  `react-native-screens` native stack, retaining
  the split-view mail shell as its first screen and pushing Settings as the second.
  UIKit's dismissal event retires that Settings request. The mail shell and composer
  keep their route and mounted state beneath the push; iPad retains the two-column
  Settings workspace over its mounted shell.
  The nested Settings stack uses screens' system headers for its list and pushed
  destinations. The list's React center title retains the Command Palette swipe
  and accessibility action. Native bar-button items close the list over the mail
  or show the kept Inbox; a root screen needs an explicit item to close its cover.

- React Native `StyleSheet` and framework-independent light/dark tokens in
  `packages/mail-core`. System text, accessible buttons, selection state and
  focus borders form the initial UI; there is no additional component library.

- Effect from the shared catalog runs the Persistent Inbox and Registration stores,
  following the [Effect conventions](../agents/effect.md). React owns presentation
  state. Opening an unread message marks it read, as Mark as Read does.

Catalogs centralize versions; bundle checks
and native autolinking still have to establish each host's renderer boundary.

The design config plugin compiles the first-party views in `native/design` into
the app target. Both hosts wrap the shared SF Symbol view manager through
Fabric's legacy-view interop. Mobile Liquid Glass uses `expo-glass-effect`;
the Mac retains its AppKit glass view manager without importing Expo. Native
visual, Dynamic Type and accessibility qualification remains required;
JavaScript tests and bundle checks do not establish that evidence.

The plugin also compiles `UnwiredTextStorageObservers.m`. UIKit's search field
leaves a main-queue observer for its text storage behind when the field is freed.
A text storage that React Native later allocates at the same address, while it
measures text on the JavaScript thread, then matched that observer. The edit waited
for the main queue, and the main thread waited for React Native's text-measure lock
to lay out a SwiftUI host, so the app froze for good (#3239). The file wraps
main-queue text storage observers: on the main thread they still run at once, and
from other threads they are queued without waiting. Removing the observer drops a
call still queued (#3400). `native/design/test/native.test.mjs` checks all three
cases.

The pinned `expo-glass-effect@58.0.6` patch keeps its internal effect/content views
from claiming empty-space hits. React Native can then apply `pointerEvents` to
the enclosing Expo view, so the reader's `box-none` toolbar padding reaches the
menu dismissal beneath while control children stay inside interactive glass.
Remove the patch when the supported upstream version preserves that hit-testing
contract. A JavaScript component mock cannot validate this native behavior.

The pinned `@expo/ui@58.1.2` patch keeps `BottomSheet` children mounted after
their first presentation. On an interactive swipe, SwiftUI reports dismissal
when the swipe commits, while the sheet still slides away. Unmounting the React
children then leaves the bare sheet covering the Inbox floating bar. SwiftUI
still owns presentation, dismissal and gestures; the patch preserves both
dismissal callbacks. It also applies to the reply sheet. Remove the patch when a
supported upstream version retains content through the complete dismissal.

## Inbox keyboard tracking

On React Native 0.88.1 and Reanimated 4.7.1, `KeyboardLift` in
`apps/mobile/src/inbox-bar.tsx` replaces keyboard-controller 1.22.7's
`KeyboardStickyView` for the Inbox bar and notices (#1508). It uses the same
keyboard height and progress, but updates layout `top` and `bottom` instead of a
transform. With synchronous UI props enabled, the transform can leave
Pressability's measured region behind the drawn control and cancel a moving
press. The absolute-fill wrapper preserves its height and `box-none` hit testing.
Plain React Native controls retain one accessibility element each.

`KeyboardAvoidingView`'s position behavior can add a vertical offset, but its
disabled branch does not clear an applied `bottom`, and its inner container needs
separate hit-testing configuration. Retain the small layout wrapper until a
supported provided component preserves these contracts, or the supported renderer
keeps Pressability's measurements aligned with synchronous transforms. The iPhone
simulator probe does not qualify compact-iPad keyboard motion or physical-device
performance; follow the [native validation guide](../agents/native-validation.md).

## Composer keyboard tracking

Both mobile composers use `react-native-keyboard-controller@1.22.7`'s
`KeyboardAvoidingView`. The original investigation used React Native 0.86.3 and
Reanimated 4.5.1: core keyboard avoidance scheduled its padding change through
`LayoutAnimation`, while Reanimated replaced Fabric's animation delegate, so the
core component jumped instead of following the keyboard. The SDK 58 upgrade
retains keyboard-controller; core keyboard avoidance has not been requalified.

The library's disabled animated-style branch returns an empty object. Reanimated
retains previously applied values unless they are explicitly cleared, so disabling
avoidance while the keyboard is open can retain padding after collapsing the
expanded iPad composer or moving to a regular-width layout. The pinned patch
sets `paddingBottom` to zero for disabled padding behavior, without remounting the
editor or changing the other behaviors. Native iPad transition qualification of
this patch remains deferred.

The library's iOS observer reports keyboard progress as the keyboard's position
divided by its height. A keyboard reported with no height, or a height near zero,
made that progress infinite, NaN or huge, and the padding behavior multiplies it
by the keyboard's height above the view: during software keyboard transitions the
expanded iPad composer's padding grew to about 10¹² pt and its body left the
layout (#2885). The pinned patch reports no progress for a keyboard without height
and limits progress to 0–1. The iPad `testExpandedComposerKeyboard` journey covers
it. Version 1.22.8 fixes only the zero-height `keyboardWillShow` event, so remove
this part of the patch only when an upgrade also bounds the other progress events.

## Native E2E in CI

The original 15-minute limit interrupted a hosted run after iPhone passed but
before iPad produced a test result.
