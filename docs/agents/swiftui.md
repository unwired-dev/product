# SwiftUI conventions

These rules cover SwiftUI views in `MailPresentation`, `MessageEditor` and `apps/apple`; the
[Swift conventions](swift.md) apply too. [DESIGN.md](../../DESIGN.md) and the
approved Figma frames decide what a view looks like. This guide decides how to
write it.

## State and data flow

- **Models:** a screen's model is an `@Observable` class, such as `InboxModel` or
  `ComposerModel`. The view that creates a model owns it with `@State`. A child
  receives it as a property, through `@Bindable` when it binds to the model's
  properties, or from `@Environment` when many levels need it.
- **Logic:** decisions live in the model, where package tests reach them. The view
  reads state and sends commands.
- **Changes:** react with `onChange(of:initial:_:)` in its two-value or
  no-value form.
- **Lists:** a `ForEach` identifies each row by a property of its element, such
  as an `Identifiable` ID, never by its position, and a selection stores that
  ID. Otherwise a reorder, insertion or removal moves state, focus and
  animation to another row.
- **Text:** user-visible text comes from the shared catalogs through
  `InterfaceCatalog` ([localization](../localization.md)). Message content is
  never a key. SwiftLint's `interface_catalog_text` rejects literals passed
  directly to `MailPresentation` and message editor text, controls and accessibility modifiers. It
  misses concatenation, ternaries that contain a call and text returned by helpers.
  Build visible and spoken text from one catalog string with named placeholders,
  never by joining strings or catalog fragments, so a translation can reorder it.

## Appearance and layout

- **Design values:** colors come from
  [`MailColors`](../../native/mail-client/Sources/MailPresentation/MailColors.swift).
  Text uses Apple's text styles as DESIGN.md names them, so it follows Dynamic
  Type. Each padding, spacing, size and corner radius comes from DESIGN.md or the
  approved frame. If neither gives a value, use the system default and record the
  gap in the PR.
- **Tokens:** write a spacing or corner radius that `theme.ts` names as
  `MailSpacing.m` or `MailRadius.control`, and a mailbox list's type as
  `MailType`, from
  [`MailTokens`](../../native/mail-client/Sources/MailPresentation/MailTokens.swift).
  Add a token there with its first use. `theme.ts` holds the value, and
  `ThemeTests` fails when the two differ.
- **No token:** keep the number when only the value matches and not the role, for
  a size (control height, column width, symbol), an optical adjustment or a value
  from a single frame. Never round a frame's value to a token. Put a look that
  repeats in a `ButtonStyle`, `LabelStyle` or `ViewModifier` built from tokens,
  and leave the size, shape and color of system controls to the system.
- **Settings rows:** build an iPhone or iPad Settings page from
  [`SettingsRows`](../../apps/apple/iOS/SettingsRows.swift): `accountGroup` for a
  card, `SettingsRow` for a row with a trailing value or control, `Disclosure` at
  the end of a row that opens a page, and `PopUp` for a choice. Another control,
  such as a `Toggle`, takes `.settingsRow(regular:)` for its height. The account
  card and the mailbox providers keep the smaller chevron their frames draw.
- **Touch targets:** on iPhone and iPad, give a control shorter than 44pt
  `.touchTarget(height:)` instead of making it taller.
- **Text size:** a line that can hold a sender, an address or a file name keeps
  `lineLimit(1)` only below the accessibility sizes
  (`dynamicTypeSize.isAccessibilitySize`). On the Mac, `dynamicTypeSize` and
  `@ScaledMetric` do not scale text, so an AppKit text view scales its DESIGN.md
  size by `NSFont.preferredFont(forTextStyle:)`, as the composer body does.
- **Weight:** make text bold with `bold()`. Use `fontWeight(_:)` for the other
  weights DESIGN.md asks for, such as semibold and medium.
- **Size:** read the available space with `containerRelativeFrame`,
  `onGeometryChange` or `visualEffect`, and reach for `GeometryReader` only when
  those cannot express the layout. Screen bounds are wrong in split view, Stage
  Manager and Mac windows.
- **Structure:** split a large `body` into small `View` structs. SwiftUI skips a
  struct whose inputs did not change, which a computed property cannot offer.
  Keep concrete types with `@ViewBuilder` and `some View`, not `AnyView`.

## Controls

- **Buttons:** every action is a `Button`, which brings keyboard, pointer, focus
  and VoiceOver support. Use `onTapGesture` only for a tap's location or count.
- **Icon buttons:** an icon-only button still has a title, such as
  `Button("Archive", systemImage: "archivebox", action: archive)`. Hide the
  title with `.labelStyle(.iconOnly)` where the frame shows only the icon, as the
  composer does.
- **Styles:** use static member lookup, such as `.circle`, `.borderedProminent`
  and `.rect(cornerRadius:)`.

## Current APIs

| Use                                                                        | Instead of                              |
| -------------------------------------------------------------------------- | --------------------------------------- |
| `foregroundStyle(_:)`                                                      | `foregroundColor(_:)`                   |
| `clipShape(.rect(cornerRadius:))`                                          | `cornerRadius(_:)`                      |
| `NavigationStack`, `NavigationSplitView` and `navigationDestination(for:)` | `NavigationView`                        |
| `Tab("Inbox", systemImage: "tray") { … }`                                  | `tabItem(_:)`                           |
| `ScrollPosition` and `defaultScrollAnchor(_:)`                             | `ScrollViewReader`                      |
| `.scrollIndicators(.hidden)`                                               | `ScrollView(showsIndicators: false)`    |
| `ForEach(items.enumerated(), id: \.element.id)`                            | `ForEach(Array(items.enumerated()), …)` |
| `ImageRenderer`                                                            | `UIGraphicsImageRenderer`               |
| Semantic SwiftUI colors and `MailColors`                                   | `UIColor` and `NSColor`                 |
