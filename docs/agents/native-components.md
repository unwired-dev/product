# Native component selection

Use native, React Native and Expo-provided components for standard platform
interactions. This applies to new UI and changes to existing UI in the maintained
mobile and Mac clients. An existing custom implementation is migration work,
not a precedent to copy.

## Choose the provided implementation

Before implementing a standard interaction, record the component choice, with
the API and installed versions checked, in the existing issue or task plan. State
which behavior the framework owns and which mail requirements remain
application-owned, such as Draft save guards or a nonmodal composer. Record any
remaining gap under [exceptions and review](#exceptions-and-review). This is part
of planning, not a separate approval or review stage.

1. Check the public components and APIs supported by the host's installed React
   Native, Expo and navigation versions. Use the provided control or presenter
   directly when it meets the product requirement. Prefer the complete native
   interaction over recreating its appearance with `View`, `Pressable` and `Text`.
2. Compose application-specific mail content with React Native primitives.
   Keep domain state and actions in application code; let the native component
   own its standard interaction, focus, selection, dismissal and transition.
3. If the host does not expose a required platform capability, check maintained
   compatible packages before writing a minimal adapter to the system control.
   Expo components belong only in supported hosts; the Mac client keeps its
   React Native macOS/AppKit dependency boundary.

Apply this order before reusing a house component or following a skill's generic
reuse advice. A styling or localization wrapper is useful only when it removes
real repetition without duplicating the underlying component's API or lifecycle.

Standard navigation, Back gestures, headers, toolbars, search fields, menus,
dialogs, sheets, popovers, buttons, switches and pickers follow this rule. Use
public framework composition rather than creating another navigation adapter,
presentation state machine or shared widget framework. A dependency upgrade
must preserve the host's supported compatibility set; a fork or experimental API
is not the default shortcut to a missing control. Existing native menus,
file/photo pickers, sharing and window integration can already satisfy this
policy; preserve them unless a provided equivalent removes maintenance.

Confirm skill examples against the installed package's exports and declarations.
When compatibility or behavior is uncertain, use the smallest task-owned probe
of the required interaction before building surrounding UI. A custom component
already in the app, a matching screenshot or an example from another host does
not establish a missing framework API.

## Native behavior and design

Use the provided control, and work through these steps in order for every
difference between it and the approved frame, except one that a
[small change](implementation-review.md#design-approval) requests:

1. **Customize it wherever you can.** If the component can be made to match the
   frame, do it, even when it already looks close. This covers its public API and
   anything the app draws behind or around it, such as the inset panel behind the
   Mac and iPad sidebar's column
   ([#4411](https://github.com/unwired-dev/product/issues/4411)). A style that
   fails in one state does not count: a colored detail line in SwiftUI's Mac `Menu`
   keeps its color on the highlighted row, so the From menu is an `NSMenu`, whose
   delegate recolors that row.
2. **Keep it when it then looks almost like the frame.** Do not replace or rebuild a
   control for a small difference that it offers no way to change, such as a system
   grey, a highlight, a few points of size or placement, or its motion.
3. **Ask the owner when the difference is still obvious**, such as another layout, and
   show both. The owner chose the system's
   [alert card](../../DESIGN.md#known-frame-differences) this way.

The frame always decides which control is used, its content, wording, order and
actions, and everything the app draws itself, except what a
[small change](implementation-review.md#design-approval) asks to differ. Privacy guarantees and accepted ADRs
stand above the frame and the system.

[What the system draws](#what-the-system-draws) lists what is known to be
possible. For an element it does not cover, search the SDK declaration and run a
small probe, then add a row.

A difference that remains after these steps needs an entry in
[Known frame differences](../../DESIGN.md#known-frame-differences) that names the
element, the frames and what cannot be customized. The
[design judge](design-judge.md) passes only listed differences. Then bring the
frame in line through [design approval](implementation-review.md#design-approval),
and remove the entry once the frame shows what the system draws.

Let the native presenter own its transitions and interactive gestures, including
cancellation, touch arbitration and accessibility preferences. Use custom
Animated/Reanimated motion only for application-specific behavior the provided
component does not implement. Existing native-driver animations do not need a
library migration merely to satisfy this policy.

Use DESIGN.md's tokens where the component supports customization. Draft safety
holds whatever a component offers, and this rule does not authorize dropping
required behavior to fit one.

A SwiftUI `Button` in a sheet's or popover's React Native content, whether an `@expo/ui`
`BottomSheet` (`BottomSheet` → `RNHostView` → React Native views → `Host`) or a React Native
`Modal` such as the composer, gives up its press to a drag like a `Pressable`. SwiftUI's own recognizers in a
`Host` are not prevented by the sheet's drag or a React Native scroll view, so
the `@expo/ui` patch in `patches/` gives every `Host` on iOS and iPadOS a passive recognizer that cancels them when a
pan outside the `Host` begins, as React Native cancels its own touches
([#3077](https://github.com/unwired-dev/product/issues/3077),
[#3202](https://github.com/unwired-dev/product/issues/3202)). A sheet slice that converts its
controls adds a swipe released early from one of them to its journey, as `testSheetSwipes` does
from **New Label…**. Delete the patch hunk once `@expo/ui` cancels a `Host`'s touches itself.

Layouts hold at window and screen sizes other than the frame's, keep 44pt touch
targets on iPhone and iPad, and keep controls and final content rows clear of
floating chrome such as the search bar, toolbar groups and the composer.

### What the system draws

Checked on 2026-12-20 against the macOS and iOS 27.3 SDKs. **Probe** means a small
app showed it, on macOS 27.3 or on iPhone and iPad Simulators with iOS 27.0.
**Declaration** means only the SDK's interface was read. The Mac was locked during
the probes, so its windows were made to draw as active through private overrides,
and colors that depend on the key window are marked as not verified.

| Element                                                               | Public API can style                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                              | The system decides                                                                                                                                                                                                                                                                                                                                                          | Evidence                                                                                                                |
| --------------------------------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------- |
| Mac menu and pop-up menu (`Menu`, `NSMenu`)                           | An item's title color and font. A detail line's color, as the second line of one `Text` or `attributedTitle`, but it stays on the highlighted row unless an `NSMenuDelegate` changes it. In AppKit only: a heading's color through `attributedTitle`, the menu's `minimumWidth`, a row's height through its lines' paragraph style, the check through `onStateImage`, whose width also sets where the text starts, and the menu's place through `popUp(positioning:at:in:)`. Symbols through `preferredImageVisibility`.          | A SwiftUI heading's color, a `subtitle`'s color, the minimum height of a heading's row, the highlight, the shortcut color, the material. `role: .destructive` is not red.                                                                                                                                                                                                   | Probe; symbols: declaration (`NSMenuItem.h`)                                                                            |
| iPhone and iPad menu (`Menu`)                                         | A symbol's color through `tint`, which a `role: .destructive` item then needs too; red through `role: .destructive`.                                                                                                                                                                                                                                                                                                                                                                                                              | The color of headings, titles and detail lines, even for a styled run in one `Text`. `UIMenuElement` has only a plain `title` and `subtitle`. Rows with the same title, subtitle and symbol show as one, whatever their SwiftUI ids.                                                                                                                                        | Probe; declaration (`UIMenuElement.h`)                                                                                  |
| iPhone template body (SwiftUI `TextEditor` with `AttributedString`)   | Text style, marks, and editor insets.                                                                                                                                                                                                                                                                                                                                                                                                                                                                                             | Paragraph spacing. Setting `uiKit.paragraphStyle` left the 22pt line pitch unchanged across paragraph breaks.                                                                                                                                                                                                                                                               | Probe on iPhone, iOS 27.0 (#4373)                                                                                       |
| Mac and iPad sidebar (`NavigationSplitView`, `NSSplitViewController`) | Rows, column width, bottom inset, toolbar items, and a background behind the column. The app can draw the frames' inset panel there, and its own Hide Sidebar in place of the default one.                                                                                                                                                                                                                                                                                                                                        | A flush, full-height column. By default, Hide Sidebar sits in a glass circle. No option insets the column itself: the styles are `automatic`, `balanced` and `prominentDetail`, and `NSSplitViewItem` has no inset or material.                                                                                                                                             | Probe: eight SwiftUI window setups and an AppKit split view on the Mac, linked for 26 and 27; iPad in both orientations |
| Mac alert (`alert`, `NSAlert`)                                        | The order buttons are added in, the red destructive button (`hasDestructiveAction`), the icon. A symbol is gray unless its image carries the color.                                                                                                                                                                                                                                                                                                                                                                               | Where each button is placed. A card about 260pt wide. Two short buttons sit side by side under leading text; three stack under centered text, or leading text with an icon. The message color and the dim behind it.                                                                                                                                                        | Probe; the fill of a default button in the app's accent: not verified                                                   |
| iPhone and iPad web link menu (`WKUIDelegate` context menu)           | The heading (`UIMenu` title), the items, and the preview (`previewProvider`). WebKit offers the menu only for a web address, and only while `allowsLinkPreview` is on.                                                                                                                                                                                                                                                                                                                                                            | The menu's place, width and text styles, the lifted link and the dim behind it.                                                                                                                                                                                                                                                                                             | Probe on iPhone and iPad, iOS 27.0 (#4825)                                                                              |
| iPhone and iPad alert (`alert`)                                       | Button wording and roles; `tint` colors Cancel.                                                                                                                                                                                                                                                                                                                                                                                                                                                                                   | A 320pt card with leading text, centered in the safe area, and the message color. Two short buttons sit side by side, Cancel first; a longer label, such as Respond Again, stacks them, Cancel last. A default action is filled in system blue; no supported option changes that fill.                                                                                      | Probe; the default action and stacking on iPhone, iOS 27.0 (#4730)                                                      |
| `confirmationDialog`                                                  | Button wording and roles, title visibility.                                                                                                                                                                                                                                                                                                                                                                                                                                                                                       | iPhone and iPad draw a popover at its anchor, without the Cancel button. The Mac draws the alert card.                                                                                                                                                                                                                                                                      | Probe                                                                                                                   |
| Sheet (`sheet`)                                                       | `presentationBackground` everywhere; `presentationCornerRadius` and detents on iPhone and iPad.                                                                                                                                                                                                                                                                                                                                                                                                                                   | The Mac's corner radius, which ignores `presentationCornerRadius`, the dim and the motion.                                                                                                                                                                                                                                                                                  | Probe                                                                                                                   |
| Popover (`popover`)                                                   | `presentationBackground`, which fills the Mac's arrow too.                                                                                                                                                                                                                                                                                                                                                                                                                                                                        | The corners, shadow and final placement, and the arrow's fill on iPhone and iPad.                                                                                                                                                                                                                                                                                           | Probe                                                                                                                   |
| Toolbar                                                               | Groups through `ToolbarSpacer`, no glass through `sharedBackgroundVisibility(.hidden)`, the fill of a `borderedProminent` button. On iPhone and iPad the glass of a `glassProminent` button through `tint`, but not while it is disabled, and several in one group part. The glass of the system's Back only through a background image over it (`setBackButtonBackgroundImage`, `backButtonAppearance`). Set it for every bar through `UINavigationBar.appearance()`: `UIBarButtonItem.appearance()` misses a page pushed later. | The other glass: on Back, `tint`, `accentColor`, `tintColor`, `setBackIndicatorImage`, `toolbarColorScheme` and the `prominent` style change at most its chevron and title (iOS 27.2, #4888). The buttons' size and place, and a symbol's size: `font`, `imageScale` and top safe area padding change nothing on iPhone and iPad. The Mac ignores `tint` on a plain button. | Probe                                                                                                                   |
| iPhone and iPad navigation bar over scrolled content                  | `toolbarBackground(_:for:)` with a translucent color tints the glass. The system still hides it at rest. An opaque color replaces the glass.                                                                                                                                                                                                                                                                                                                                                                                      | The Large Title's and inline title's place, and the hairline at the bar's end. `scrollEdgeEffectStyle(.soft, for: .top)` removes the hairline, but the content then shows through the bar. `scrollEdgeEffectHidden(_:for:)` removes the whole effect, its blur included (declaration only).                                                                                 | Probe on iPhone, iOS 27.0 (#845)                                                                                        |
| Search field (`searchable`)                                           | Placement and prompt, `searchToolbarBehavior`.                                                                                                                                                                                                                                                                                                                                                                                                                                                                                    | Its height, fill and Clear button.                                                                                                                                                                                                                                                                                                                                          | Looks: probe; options: declaration                                                                                      |
| iPhone and iPad swipe action (`swipeActions`)                         | Its fill through `tint`, its symbol and label, and full swipe.                                                                                                                                                                                                                                                                                                                                                                                                                                                                    | The capsule's shape and size, whatever `buttonBorderShape` and `controlSize` say, and the dimmed row while it is open.                                                                                                                                                                                                                                                      | Probe, iOS 27.2                                                                                                         |
| iPhone and iPad context menu (`contextMenu`)                          | The items, a symbol's color through `tint`, the preview's content, and its shape through `contentShape(.contextMenuPreview, _:)`.                                                                                                                                                                                                                                                                                                                                                                                                 | The dimmed screen, which it does not blur, the menu's place, glass and width, a symbol before its title, the title's red with `role: .destructive`, and the preview's width: at most the source's divided by 1.1.                                                                                                                                                           | Probe, iOS 27.2                                                                                                         |
| Segmented control (`Picker`)                                          | On the Mac, `tint` fills the chosen segment. On iPhone and iPad, only `UISegmentedControl`'s appearance proxy sets the fill and label colors.                                                                                                                                                                                                                                                                                                                                                                                     | Height and shape. SwiftUI ignores `tint` and label colors on iPhone and iPad.                                                                                                                                                                                                                                                                                               | Probe; proxy: declaration (`UISegmentedControl.h`)                                                                      |
| Switch and checkbox (`Toggle`)                                        | `tint` colors the on state.                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                       | Size, thumb, motion and the off track.                                                                                                                                                                                                                                                                                                                                      | Probe                                                                                                                   |
| Pop-up value (`Picker`)                                               | `tint` colors the value.                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                          | Its height and chevron.                                                                                                                                                                                                                                                                                                                                                     | Probe                                                                                                                   |
| List selection                                                        | `listRowBackground` draws the app's own.                                                                                                                                                                                                                                                                                                                                                                                                                                                                                          | The default selection's shape and color.                                                                                                                                                                                                                                                                                                                                    | Probe; `tint` on an active Mac selection: not verified                                                                  |
| List separators                                                       | `listRowSeparatorTint`, `listRowSeparator`.                                                                                                                                                                                                                                                                                                                                                                                                                                                                                       | Thickness.                                                                                                                                                                                                                                                                                                                                                                  | iPhone and iPad: probe; Mac: declaration                                                                                |
| Mac focus ring                                                        | `focusEffectDisabled` hides it.                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                   | Its color and width; no API sets them.                                                                                                                                                                                                                                                                                                                                      | Declaration; its look: not verified                                                                                     |
| Mac spinner (`ProgressView`)                                          | The size class with `controlSize`.                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                | The exact size, motion and gray spokes. The small indeterminate spinner ignores `tint`, `foregroundStyle` and `CircularProgressViewStyle(tint:)`.                                                                                                                                                                                                                           | Probe on macOS 27.3 (#4451)                                                                                             |

## Exceptions and review

A custom standard interaction needs a concrete gap recorded in its issue or
local task artifact: the requirement, provided APIs/packages checked and their host versions,
the provided object's documented configuration properties, the installed declarations
searched (file and symbols), why they cannot meet it, the smallest retained custom part, and the condition
for deleting it. Include or link the record in the PR when delivery includes one.
Keep application-specific content separate from that exception.
Reviewers reject custom replacements that have a suitable provided equivalent.
Check the recorded component choice before reviewing its styling. A known
custom-control follow-up does not satisfy the exception rule; validate an API
gap or replace the standard interaction within the agreed scope.

Every migration moves all affected callers and removes its superseded controls,
bridges, presence state and motion in the same change. Add a replacement wrapper
only when the remaining requirement needs it. Before expanding the change,
exercise the smallest affected native journey (open, interact, cancel and
reopen), then verify completed and cancelled navigation/presentations,
keyboard/focus, VoiceOver, Reduced Motion and responsive layouts under the
[native validation guide](native-validation.md) and the
[testing policy](testing.md#proportionate-verification); mocks do not validate a
system gesture, presenter or presentation workaround.

The [migration epic #1053](https://github.com/unwired-dev/product/issues/1053)
tracks remaining migrations, and the mobile [navigation](../expo-client.md#navigation)
docs record its navigation exceptions. Each exception stays until its deletion
condition holds.

### Recorded exceptions

**iOS SF Symbols.** `expo-symbols` `SymbolView` has no point-size prop (checked
through 58.0.4), so `SFSymbol` in `apps/mobile/src/design.tsx` keeps the iOS
`UnwiredSymbolView` and `UnwiredSymbolManager` in `native/design/UnwiredDesign.m`;
delete them and use `SymbolView` once a supported release renders at a given
point size. The Mac `UnwiredSymbolView` is not part of this exception.

**iPhone and iPad segmented controls' labels and chosen segment.** The frames
fill Search's chosen scope segment with accent/fill, write its label in
accent/on-fill and the other labels in text/primary (#3203). `SearchScope` in `inbox-heading.tsx` is the `@expo/ui` 58.0.30
segmented `Picker`, which SwiftUI's `tint` leaves alone. Expo UI's registered
`selectedSegmentTintColor` modifier
(`ios/Modifiers/SelectedSegmentTintColorModifier.swift`) sets the fill only a
main-queue turn after the control appears, and neither SwiftUI nor the
package's declarations (`build/swift-ui/modifiers`,
`build/community/segmented-control/types.d.ts`) set the chosen label's colour,
which the system draws black on the Light graphite, nor the other labels',
which the system draws opaque. So `UnwiredDesign.m` sets all three on
`UISegmentedControl`'s appearance proxy before any control appears: the fill as
a dynamic accent/fill colour, the chosen label white and the other labels black
or white at 85%, keeping the system font. Delete it once Expo UI sets them as
the control appears.

**iPhone and iPad Settings › Appearance choice list.** The frames show Light,
Dark and System as checkmark rows in a Settings group (#2168). `@expo/ui`
58.0.28 `Picker` (`swift-ui/Picker`, `modifiers/pickerStyle.d.ts`) draws
`pickerStyle('inline')` as a wheel outside a `Form` or `List`. Inside a `Form`
it draws the checkmark rows, but a `Form` has no content height: in a
`Host matchContents` within the Settings page's `ScrollView` it collapses to
zero, and a fixed height breaks Dynamic Type. So `appearance-settings.tsx`,
and List density's Comfortable and Compact in `list-density.tsx`, draw each
choice as a system `Button` row (`SettingsActionRow`) with a checkmark, the
chosen one carrying the selected trait (#3154). Replace them with the inline
`Picker` once Settings pages are a native `Form` (#1053) or `Host` sizes a
`Form` to its content.

**iPhone and iPad Color page.** A connection's Color page (`ConnectionColorPage`
in `connection-order.tsx`) has a full-height `Host` and `List`, where an inline
`Picker` draws checkmark rows. But a failed save keeps the stored Color checked
(I2, P2; #3997), and `@expo/ui` 58.1.2's `PickerView.swift` keeps its own
`@State` selection: a tap moves it, and only a changed `selection` prop moves it
back. A refused save leaves the prop unchanged, so the check would stay on the
Color that failed. Each Color is therefore a system `Button` row with a
checkmark, the stored one carrying the selected trait. Replace it with the
inline `Picker` once Expo UI resets the selection to the prop it is given.

## Skills

Follow the [React skill requirements](../../AGENTS.md#coding-principles). Apply
composition patterns only to the components the task needs. Load additional
skills by task:

- Expo controls and presenters: the project-local [expo-ui skill](../../.agents/skills/expo-ui/SKILL.md).
- Expo routes, native stacks, headers, search and sheets: the project-local [expo-router skill](../../.agents/skills/expo-router/SKILL.md).
- Expo SDK upgrades: the project-local [expo-upgrade skill](../../.agents/skills/expo-upgrade/SKILL.md).
- Animation and motion: the [animation skills](#animation-skills) below.
- Measured performance problems: Callstack's `react-native-best-practices`.

Apply guidance to the host's installed versions. Repository component selection,
design, Effect and dependency-boundary rules take precedence over generic skill
examples. Expo guidance applies to the mobile host; it does not authorize adding
Expo to the Mac bundle. Load relevant references, rather than treating every
skill as a reason to add dependencies, wrappers or a component framework.
When updating `expo-ui` or `expo-router`, reapply the
[local corrections](expo-skill-patches.md).

### Animation skills

Any task that adds, changes or reviews animation, motion, transitions, gestures,
press feedback or haptics must load the matching animation skill before planning
or editing, in addition to the design skills in the root guide:

- React Native and Expo motion, including Reanimated, Gesture Handler, screen
  and sheet transitions, press feedback and expo-haptics: the project-local
  [expo-animation skill](../../.agents/skills/expo-animation/SKILL.md), and
  `animate-expo` when the session catalogue has it.
- Motion principles and review: `apple-design`.

The native presenter still owns its own transitions under
[native behavior and design](#native-behavior-and-design). Repository design
tokens and Reduced Motion requirements take precedence over skill examples.
