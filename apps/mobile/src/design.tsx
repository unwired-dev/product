import type { Translate } from '@private-email/localization';
import type {
  MenuSection,
  NativeMenuItem,
} from '@private-email/mail-core/context-menu';
import type { ReactNode } from 'react';
import type {
  ColorValue,
  GestureResponderEvent,
  LayoutRectangle,
  NativeSyntheticEvent,
  StyleProp,
  TextProps,
  TextStyle,
  ViewProps,
  ViewStyle,
} from 'react-native';

import {
  Host,
  RNHostView,
  Button as SwiftUIButton,
  Text as SwiftUIText,
} from '@expo/ui/swift-ui';
import {
  buttonStyle,
  contentShape,
  disabled as inactive,
  font,
  foregroundStyle,
  frame as sized,
  shapes,
  accessibilityLabel as spokenLabel,
} from '@expo/ui/swift-ui/modifiers';
import { menuState } from '@private-email/mail-core/context-menu';
import {
  ipadListScale,
  radius,
  spacing,
  typography,
} from '@private-email/mail-core/theme';
import { GlassView } from 'expo-glass-effect';
import {
  createContext,
  use,
  useEffect,
  useEffectEvent,
  useLayoutEffect,
  useMemo,
  useRef,
  useState,
} from 'react';
import {
  AccessibilityInfo,
  Alert,
  Animated,
  Easing,
  Pressable,
  Platform,
  requireNativeComponent,
  StyleSheet,
  Text,
  useWindowDimensions,
  View,
} from 'react-native';

import { textStyles, useAppearance, usePalette } from './theme.ts';

const ipad = Platform.OS === 'ios' && Platform.isPad;

const NativeSymbol = requireNativeComponent<
  ViewProps & {
    readonly name: string;
    readonly size: number;
    readonly symbolScale?: SymbolScale | undefined;
    readonly semibold?: boolean | undefined;
    readonly light?: boolean | undefined;
    readonly monochrome?: boolean | undefined;
    readonly color: ColorValue;
  }
>('UnwiredSymbol');

// Controls inside interactive glass keep only the native glass press, with no added fill.
const InteractiveGlass = createContext(false);

// Push buttons that sit side by side, as a notice's actions do, take their label's width; elsewhere
// one spans its column.
export const InlineButtons = createContext(false);

export function Glass({
  cornerRadius,
  interactive = false,
  style = StyleSheet.absoluteFill,
  ...props
}: ViewProps & {
  readonly cornerRadius: number;
  // Controls inside interactive glass get the system press response.
  readonly interactive?: boolean;
}) {
  const colors = usePalette();
  return (
    <InteractiveGlass value={interactive}>
      <GlassView
        {...props}
        isInteractive={interactive}
        tintColor={colors.glassTint}
        style={[style, { borderRadius: cornerRadius }]}
      />
    </InteractiveGlass>
  );
}

interface NavigationChromeProps extends Pick<ViewProps, 'testID'> {
  // A screen that names its Back keeps the system navigation bar instead of hiding it.
  readonly backLabel?: string | undefined;
  // Shown on a disk beside the Back chevron; empty shows the chevron alone.
  readonly backCount?: string | undefined;
  // Fills the screen behind the bar.
  readonly surface?: ColorValue | undefined;
  // The kept bar's title view, sized by its own layout.
  readonly children?: ReactNode;
  // The kept bar's More (…) beside Back, and its menu; none shows no More.
  readonly menuLabel?: string | undefined;
  readonly menu?: readonly MenuSection[] | undefined;
  // While selecting, Select All in Back's place and Done, filled with accent, in place of More.
  readonly selectAllLabel?: string | undefined;
  readonly doneLabel?: string | undefined;
  readonly accent?: ColorValue | undefined;
  readonly onSelectAll?: (() => void) | undefined;
  readonly onDone?: (() => void) | undefined;
  // Previous and Next message at the trailing end, each shown with its label and disabled when off.
  readonly previousLabel?: string | undefined;
  readonly nextLabel?: string | undefined;
  readonly previousEnabled?: boolean | undefined;
  readonly nextEnabled?: boolean | undefined;
  readonly onStep?: ((next: boolean) => void) | undefined;
}

const NativeNavigationChrome = requireNativeComponent<
  ViewProps &
    Omit<NavigationChromeProps, 'menu' | 'onStep'> & {
      readonly menuSections: ReturnType<typeof menuState>['sections'];
      readonly onMenuSelect: (
        event: NativeSyntheticEvent<{ id: string }>,
      ) => void;
      readonly onStep: (event: NativeSyntheticEvent<{ next: boolean }>) => void;
    }
>('UnwiredNavigationChrome');

const noMenu: readonly MenuSection[] = [];

// Hides the native navigation bar while a compact screen shows its own header, unless the screen
// names its system Back, whose bar shows the children as its title.
export function NavigationChrome({
  menu: sections = noMenu,
  onStep,
  ...props
}: NavigationChromeProps) {
  const menu = menuState(sections);
  return (
    <NativeNavigationChrome
      {...props}
      menuSections={menu.sections}
      onMenuSelect={({ nativeEvent }) => {
        void menu.runs.get(nativeEvent.id)?.();
      }}
      onStep={({ nativeEvent }) => {
        onStep?.(nativeEvent.next);
      }}
      style={{ position: 'absolute', width: 0, height: 0 }}
    />
  );
}

interface SearchToolbarProps {
  readonly placeholder: string;
  readonly searchLabel: string;
  // The search field's accessibility action that opens the Command Palette.
  readonly paletteLabel: string;
  // Closes the system search when it turns false.
  readonly searching: boolean;
  // Each increase focuses the system search field, opening search.
  readonly focusRequest: number;
  // Each increase shows `query` in the field and opens search without the keyboard, as choosing a
  // Saved Search does.
  readonly query: string;
  readonly queryRequest: number;
  // The opened Saved Search's name, which the field shows in its query's place until editing
  // begins.
  readonly savedName?: string | undefined;
  // Hides the toolbar while a screen such as the composer covers the Inbox.
  readonly covered: boolean;
  // Shows Filter once the Inbox has mail to narrow.
  readonly ready: boolean;
  readonly filtered: boolean;
  readonly filterLabel: string;
  readonly filteredBy: string;
  readonly filterSummary: string | undefined;
  readonly filterSummaryLabel: string | undefined;
  readonly filterHint: string;
  // Gmail's usage limit paused synchronization: the capsule's two lines take Filter's place.
  readonly pausedCaption: string | undefined;
  readonly pausedDetail: string | undefined;
  readonly pausedLabel: string | undefined;
  readonly pausedHint: string;
  readonly pausedTint: ColorValue;
  readonly composeLabel: string;
  readonly composeEnabled: boolean;
  readonly accent: ColorValue;
  readonly accentOnFill: ColorValue;
  readonly accentInk: ColorValue;
  readonly onSearchFocus: () => void;
  readonly onSearchText: (event: { nativeEvent: { text: string } }) => void;
  readonly onSearchClose: () => void;
  readonly onPalette: () => void;
  readonly onFilterToggle: () => void;
  readonly onFilterOpen: () => void;
  readonly onPausedOpen: () => void;
  readonly onCompose: () => void;
  // While messages are selected, their changes in place of Filter, search and New Message.
  readonly selectionItems?:
    | ReadonlyArray<
        Readonly<{
          id: string;
          symbol: string;
          label: string;
          enabled: boolean;
          destructive: boolean;
        }>
      >
    | undefined;
  readonly destructiveTint?: ColorValue | undefined;
  readonly onSelectionItem?:
    | ((event: { nativeEvent: { id: string } }) => void)
    | undefined;
}

const NativeSearchToolbar = requireNativeComponent<
  ViewProps & SearchToolbarProps
>('UnwiredSearchToolbar');

// The compact Inbox's system toolbar: Filter, the system search field and New Message.
export function SearchToolbar(props: SearchToolbarProps) {
  return (
    <NativeSearchToolbar
      {...props}
      style={{ position: 'absolute', width: 0, height: 0 }}
    />
  );
}

const easeOut = Easing.bezier(0.23, 1, 0.32, 1);

// Reduce Motion, following changes while shown. It reads as on until the system answers.
export function useReducedMotion() {
  const [reduced, setReduced] = useState(true);
  useEffect(() => {
    let current = true;
    const read = async () => {
      const enabled = await AccessibilityInfo.isReduceMotionEnabled();
      if (current) {
        setReduced(enabled);
      }
    };
    void read();
    const subscription = AccessibilityInfo.addEventListener(
      'reduceMotionChanged',
      (enabled) => {
        current = false;
        setReduced(enabled);
      },
    );
    return () => {
      current = false;
      subscription.remove();
    };
  }, []);
  return reduced;
}

// Keep the presentation mounted until its exit finishes, but hide closing controls immediately.
// A menu barely grows and a dropped panel arrives 8pt from above.
// `from` is the scale a menu grows from: a panel growing out of its control starts small.
export function useMenuMotion(
  open: boolean,
  kind: 'menu' | 'drop',
  {
    from = 0.95,
    onOpened,
  }: {
    readonly from?: number | undefined;
    readonly onOpened?: (() => void) | undefined;
  } = {},
) {
  const [shown, setShown] = useState(open);
  const progress = useMemo(() => new Animated.Value(0), []);
  const reduced = useReducedMotion();
  const reportOpened = useEffectEvent(() => onOpened?.());
  if (open && !shown) {
    setShown(true);
  }
  useEffect(() => {
    const animation = Animated.timing(progress, {
      toValue: open ? 1 : 0,
      duration: open ? 200 : 150,
      easing: easeOut,
      useNativeDriver: true,
    });
    animation.start(({ finished }) => {
      if (finished && open) {
        reportOpened();
      } else if (finished) {
        setShown(false);
      }
    });
    return () => {
      animation.stop();
    };
  }, [open, progress]);
  const backdropStyle = { opacity: progress };
  const transform = [
    kind === 'drop'
      ? {
          translateY: progress.interpolate({
            inputRange: [0, 1],
            outputRange: [-8, 0],
          }),
        }
      : {
          scale: progress.interpolate({
            inputRange: [0, 1],
            outputRange: [from, 1],
          }),
        },
  ];
  const style = {
    opacity: progress,
    transform: reduced ? [] : transform,
  };
  return { shown: open || shown, style, backdropStyle };
}

// The iPhone's menus open above its bottom toolbar; elsewhere they hang from the top one.
const iphone = Platform.OS === 'ios' && !Platform.isPad;

// Toolbar buttons are 44pt for touch; the group adds a 4pt inset and takes half its height.
const groupRadius = (44 + 2 * spacing.xs) / 2;

// The iPad reader toolbar draws the Mac toolbar at 1.15×: 36.8×32.2pt buttons 2.3pt apart with
// 18.4pt symbols in 41.4pt groups. Hit slop extends each button to 44pt tall, and 44pt wide at a group's ends.
export const scaledToolbar = {
  width: 32 * ipadListScale,
  height: 28 * ipadListScale,
  symbol: 16 * ipadListScale,
  inset: spacing.xs * ipadListScale,
};
export const scaledToolbarHeight =
  scaledToolbar.height + 2 * scaledToolbar.inset;
export const scaledToolbarSlop = {
  top: (44 - scaledToolbar.height) / 2,
  bottom: (44 - scaledToolbar.height) / 2,
  left: (44 - scaledToolbar.width) / 2,
  right: (44 - scaledToolbar.width) / 2,
};
// The iPad composer's format bar draws its buttons at the same scale.
export const ScaledToolbar = createContext(false);
// The iPhone reader's bottom group: 56×48pt buttons 4pt apart, inset 6pt, as its frames draw it.
const WideToolbar = createContext(false);

const styles = StyleSheet.create({
  menuContent: { flexGrow: 1 },
  // The label keeps its own height and the button centres it: a growing label stretched the
  // translation pop-up down the whole evaluation composer.
  menuButton: { justifyContent: 'center' },
  group: {
    alignSelf: 'flex-start',
    flexDirection: 'row',
    flexWrap: 'wrap',
    padding: spacing.xs,
    borderRadius: groupRadius,
  },
  // One line: Yoga sizes a wrapping row without its gaps, which dropped the last button below.
  scaledGroup: {
    flexWrap: 'nowrap',
    padding: scaledToolbar.inset,
    gap: 2 * ipadListScale,
    borderRadius: scaledToolbarHeight / 2,
  },
  panel: { borderRadius: radius.menu, maxWidth: '100%' },
  wideGroup: { paddingHorizontal: 6, paddingVertical: 2, gap: spacing.xs },
  wideButton: { minWidth: 56, minHeight: 48 },
  scaledButton: {
    width: scaledToolbar.width,
    height: scaledToolbar.height,
    alignItems: 'center',
    justifyContent: 'center',
    borderRadius: scaledToolbar.height / 2,
    borderCurve: 'continuous',
  },
  toolbarButton: {
    minWidth: 44,
    minHeight: 44,
    alignItems: 'center',
    justifyContent: 'center',
    borderRadius: groupRadius - spacing.xs,
    borderCurve: 'continuous',
  },
  chipTarget: { minHeight: 44, maxWidth: '100%', justifyContent: 'center' },
  // Layout passes through to the button, as if this view were not there.
  buttonResponder: { display: 'contents' },
  buttonTarget: { minHeight: 44, justifyContent: 'center' },
  buttonFill: {
    minHeight: 28,
    justifyContent: 'center',
    alignItems: 'center',
    paddingHorizontal: spacing.m,
    borderRadius: radius.control,
    borderCurve: 'continuous',
  },
  monogram: {
    alignItems: 'center',
    justifyContent: 'center',
  },
  monogramText: { fontSize: 12, lineHeight: 16, fontWeight: '600' },
  marker: {
    flexDirection: 'row',
    alignItems: 'flex-start',
    gap: spacing.xs * (ipad ? ipadListScale : 1),
  },
  // iPhone's On Device Marker is Caption 1 Emphasized; iPad's is the Mac's 10/13 medium at 1.15×,
  // rounded to whole points.
  markerText: {
    ...(ipad
      ? { fontSize: 12, lineHeight: 15, fontWeight: '500' }
      : textStyles.caption1Emphasized),
    flex: 1,
  },
  // Centres the symbol on the label's first line.
  markerSymbol: {
    height: ipad ? 15 : textStyles.caption1Emphasized.lineHeight,
    justifyContent: 'center',
  },
  // A 48pt glass capsule; a message that wraps grows it to 64pt, 12pt above and below.
  toast: {
    flexDirection: 'row',
    alignItems: 'center',
    gap: 10,
    minHeight: 48,
    paddingLeft: spacing.l,
    paddingRight: 20,
    paddingVertical: 12,
    borderRadius: 24,
    borderCurve: 'continuous',
  },
  toastSymbol: { width: 22, alignItems: 'center' },
  toastText: { flexShrink: 1 },
  // With a fixed width, the message takes the room before the action, which keeps to the end.
  toastFill: { flex: 1 },
  toastMessage: { ...textStyles.subheadlineEmphasized },
  toastDetail: { ...textStyles.footnote },
  // 6pt more before the action; its 44pt target extends 10pt above and below the 24pt content.
  toastAction: { marginLeft: 6, marginVertical: -10 },
  // Without a symbol, #1676's P3 frames set the action 26pt from the message.
  toastActionApart: { marginLeft: 16 },
  notice: {
    gap: spacing.s,
    paddingHorizontal: spacing.m,
    paddingVertical: spacing.s,
    borderRadius: radius.card,
    borderCurve: 'continuous',
  },
  noticeMessage: { flexDirection: 'row', gap: spacing.s },
  noticeBody: { flex: 1 },
  noticeWithDetail: {
    marginHorizontal: ipad ? 6 * ipadListScale - spacing.l : 0,
    paddingLeft: ipad ? 22 * ipadListScale : 18,
    paddingRight: ipad ? spacing.m * ipadListScale : 0,
    paddingVertical: ipad ? 14 * ipadListScale : spacing.l,
  },
  noticeDetailMessage: { gap: ipad ? 10 * ipadListScale : spacing.m },
  noticeDetailBody: { gap: 2 * (ipad ? ipadListScale : 1) },
  noticeDetailTitle: {
    ...(ipad ? typography.ipadList.body : textStyles.subheadline),
    fontWeight: '600',
  },
  noticeDetail: {
    ...(ipad ? typography.ipadList.subheadline : textStyles.footnote),
  },
  noticeText: {
    ...(Platform.OS === 'ios' && Platform.isPad
      ? typography.ipadList.body
      : textStyles.body),
  },
  noticeActions: {
    flexDirection: 'row',
    flexWrap: 'wrap',
    gap: spacing.s,
    paddingLeft: 16 + spacing.s,
  },
  button: {
    minHeight: 44,
    justifyContent: 'center',
    paddingHorizontal: spacing.m,
    borderRadius: radius.control,
    borderCurve: 'continuous',
  },
  // The Authorization Needed banner: 16 by 12pt inside, its message row 10pt above its action.
  signInNotice: {
    gap: 10,
    paddingHorizontal: spacing.l,
    paddingVertical: spacing.m,
    borderRadius: radius.card,
    borderCurve: 'continuous',
  },
  signInMessage: { flexDirection: 'row', alignItems: 'center', gap: spacing.m },
  signInText: { ...textStyles.subheadlineEmphasized },
  signInButton: { alignSelf: 'flex-start' },
  signInPill: {
    minHeight: 44,
    justifyContent: 'center',
    paddingHorizontal: 14,
    borderRadius: 22,
  },
});

// UIKit draws SF Symbols larger than the iPad frames' 18.4pt artwork; this size matches its ink.
export const ipadFrameSymbolSize = 14.5 * (18.4 / 18);

type SymbolScale = 'small' | 'medium' | 'large';

// An SF Symbol at regular weight unless semibold or light, at the system's default symbol scale unless one
// is given. Monochrome draws every layer in the color, as the frames draw device symbols. It is
// decorative: the control around it carries the label.
export function SFSymbol({
  name,
  color,
  size = 16,
  scale,
  semibold,
  light,
  monochrome,
}: {
  readonly name: string;
  readonly color: ColorValue;
  readonly size?: number | undefined;
  readonly scale?: SymbolScale | undefined;
  readonly semibold?: boolean | undefined;
  readonly light?: boolean | undefined;
  readonly monochrome?: boolean | undefined;
}) {
  return (
    <NativeSymbol
      accessibilityElementsHidden
      importantForAccessibility="no-hide-descendants"
      name={name}
      size={size}
      symbolScale={scale}
      semibold={semibold}
      light={light}
      monochrome={monochrome}
      color={color}
      style={{ width: size, height: size }}
    />
  );
}

const NativeContextMenu = requireNativeComponent<
  ViewProps & {
    readonly previewColor: ColorValue;
    readonly previewRadius: number;
    readonly menuTitle: string | undefined;
    readonly onPreview: (
      event: NativeSyntheticEvent<{ previewing: boolean }>,
    ) => void;
    readonly sections: ReadonlyArray<
      Readonly<{
        palette?: boolean | undefined;
        title?: string | undefined;
        items: readonly NativeMenuItem[];
      }>
    >;
    readonly onSelect: (event: NativeSyntheticEvent<{ id: string }>) => void;
  }
>('UnwiredContextMenu');

// The system context menu for its children: long-press on iPhone and iPad, secondary click with
// a pointer or on the Mac. Empty sections are left out.
export function ContextMenu({
  title,
  sections,
  previewRadius = radius.card,
  onPreview,
  children,
  ...props
}: ViewProps & {
  // A title over the menu, such as the pressed attachment's file name.
  readonly title?: string | undefined;
  readonly sections: readonly MenuSection[];
  // The lifted preview's corner radius.
  readonly previewRadius?: number;
  // Whether the content shows as the lifted preview, which draws it live.
  readonly onPreview?: ((previewing: boolean) => void) | undefined;
}) {
  const colors = usePalette();
  const menu = menuState(sections);
  return (
    <NativeContextMenu
      {...props}
      previewColor={colors.surfaceContent}
      previewRadius={previewRadius}
      menuTitle={title}
      onPreview={({ nativeEvent }) => {
        onPreview?.(nativeEvent.previewing);
      }}
      sections={menu.sections}
      onSelect={({ nativeEvent }) => {
        void menu.runs.get(nativeEvent.id)?.();
      }}>
      {/* React Native's legacy view interop mounts a nested menu without its offset, so another
          menu never becomes this one's direct native child. */}
      <View
        collapsable={false}
        style={styles.menuContent}>
        {children}
      </View>
    </NativeContextMenu>
  );
}

// Shows the system grabber on the sheet it is in, which React Native's page sheet Modal leaves out.
export const SheetGrabber = requireNativeComponent<ViewProps>(
  'UnwiredSheetGrabber',
);

const NativeArrowKeys = requireNativeComponent<
  ViewProps & {
    readonly enabled: boolean;
    readonly tabs: boolean;
    readonly forwardTab: boolean;
    readonly backTab: boolean;
    readonly onArrow: (event: NativeSyntheticEvent<{ key: string }>) => void;
    readonly onTab: (event: NativeSyntheticEvent<{ shift: boolean }>) => void;
    readonly escape: boolean;
    readonly onEscape: () => void;
    readonly handlesReturn?: boolean;
    readonly onReturn?: (() => void) | undefined;
    readonly back: boolean;
    readonly onBack?: (() => void) | undefined;
    readonly down: boolean;
    readonly onDown?: (() => void) | undefined;
    readonly undo: boolean;
    readonly onUndo: (event: NativeSyntheticEvent<{ redo: boolean }>) => void;
    readonly palette: boolean;
    readonly onPalette?: (() => void) | undefined;
    readonly messages: boolean;
    readonly onMessage: (
      event: NativeSyntheticEvent<{ next: boolean }>,
    ) => void;
    readonly move: boolean;
    readonly onMove?: (() => void) | undefined;
    readonly responses: boolean;
    readonly onResponse: (
      event: NativeSyntheticEvent<{ kind: ResponseKey }>,
    ) => void;
    readonly organize: boolean;
    readonly onOrganize: (
      event: NativeSyntheticEvent<{ kind: OrganizeKey }>,
    ) => void;
    readonly inboxKeys: boolean;
    readonly onInboxKey: (
      event: NativeSyntheticEvent<{ key: InboxKey }>,
    ) => void;
    readonly selectionKeys: boolean;
    readonly onSelectionKey: (
      event: NativeSyntheticEvent<{ key: SelectionKey }>,
    ) => void;
    readonly send: boolean;
    readonly onSend?: (() => void) | undefined;
  }
>('UnwiredArrowKeys');

type ResponseKey = 'reply' | 'replyAll' | 'forward';

// E, Delete and Shift-L.
export type OrganizeKey = 'archive' | 'trash' | 'pin';

// Command-F, Command-1, Command-N and Command-Z.
type InboxKey = 'search' | 'allInboxes' | 'newMessage' | 'undo';

// Command-A, Escape or Command-period, and Shift-Down and Shift-Up.
export type SelectionKey = 'selectAll' | 'done' | 'extendDown' | 'extendUp';

// A hardware keyboard's Up and Down Arrow, as `ArrowUp` and `ArrowDown`, while `enabled`, its
// Tab and Shift-Tab while `tabs`, and its Escape or Command-period while `onEscape` is given:
// taken ahead of a text field among the children, which would otherwise move its caret or type a
// tab. While `onReturn` is given, this view also takes Return for its visible picker, and while
// `onBack` is given, Command-[. While `down`, Down Arrow from the text field's last line, and
// while `onUndo` is given, Command-Z and Shift-Command-Z, as `redo`. While `onPalette` is given,
// Command-K from anywhere inside, which this view takes itself while nothing else takes the keys.
// While `onMessage` is given, J and K from anywhere in the window with no field focused and nothing
// presented over it, as `next` for J. While `onResponse` is given, R, Shift-R and F the same way, as
// `reply`, `replyAll` and `forward`. While `onOrganize` is given, E, Delete and Shift-L the same
// way, as `archive`, `trash` and `pin`. While `onMove` is given, V the same way.
// While `onInboxKey` is given, Command-F, Command-1 and Command-N from anywhere in the window with
// nothing presented over it, and Command-Z the same way while no field takes it.
// While `onSelectionKey` is given, Command-A, Escape or Command-period, Shift-Down and Shift-Up the
// same way, Command-A and the Shift arrows only while no field takes them; otherwise the window
// leaves them to whatever takes them.
// While `onSend` is given, Command-Return from anywhere inside.
// fallow-ignore-next-line complexity -- Each key prop maps to its native flag and event; the Inbox, composer and palette suites press each.
export function ArrowKeys({
  enabled = false,
  onArrow,
  tabs = false,
  onTab,
  onEscape,
  onReturn,
  onBack,
  down = false,
  onDown,
  onUndo,
  onPalette,
  onMessage,
  onMove,
  onResponse,
  onOrganize,
  onInboxKey,
  onSelectionKey,
  onSend,
  contentStyle,
  children,
  ...props
}: ViewProps & {
  readonly enabled?: boolean;
  readonly onArrow?: (key: string) => void;
  readonly onReturn?: () => void;
  readonly onBack?: () => void;
  readonly down?: boolean;
  readonly onDown?: () => void;
  readonly onUndo?: ((redo: boolean) => void) | undefined;
  readonly onPalette?: () => void;
  readonly onMessage?: ((next: boolean) => void) | undefined;
  readonly onMove?: (() => void) | undefined;
  readonly onResponse?: ((kind: ResponseKey) => void) | undefined;
  readonly onOrganize?: ((kind: OrganizeKey) => void) | undefined;
  readonly onInboxKey?: ((key: InboxKey) => void) | undefined;
  readonly onSelectionKey?: ((key: SelectionKey) => void) | undefined;
  readonly onSend?: () => void;
  readonly contentStyle?: ViewProps['style'];
  // Both Tab and Shift-Tab, or only one of them.
  readonly tabs?: boolean | 'forward' | 'back';
  readonly onTab?: (shift: boolean) => void;
  readonly onEscape?: (() => void) | undefined;
}) {
  return (
    <NativeArrowKeys
      {...props}
      enabled={enabled}
      tabs={tabs === true && onTab !== undefined}
      forwardTab={tabs === 'forward' && onTab !== undefined}
      backTab={tabs === 'back' && onTab !== undefined}
      escape={onEscape !== undefined}
      handlesReturn={onReturn !== undefined}
      onReturn={onReturn}
      back={onBack !== undefined}
      onBack={onBack}
      down={down && onDown !== undefined}
      onDown={onDown}
      undo={onUndo !== undefined}
      palette={onPalette !== undefined}
      onPalette={() => {
        onPalette?.();
      }}
      messages={onMessage !== undefined}
      onMessage={({ nativeEvent }) => {
        onMessage?.(nativeEvent.next);
      }}
      move={onMove !== undefined}
      onMove={onMove}
      responses={onResponse !== undefined}
      onResponse={({ nativeEvent }) => {
        onResponse?.(nativeEvent.kind);
      }}
      organize={onOrganize !== undefined}
      onOrganize={({ nativeEvent }) => {
        onOrganize?.(nativeEvent.kind);
      }}
      inboxKeys={onInboxKey !== undefined}
      onInboxKey={({ nativeEvent }) => {
        onInboxKey?.(nativeEvent.key);
      }}
      selectionKeys={onSelectionKey !== undefined}
      onSelectionKey={({ nativeEvent }) => {
        onSelectionKey?.(nativeEvent.key);
      }}
      send={onSend !== undefined}
      onSend={onSend}
      onUndo={({ nativeEvent }) => {
        onUndo?.(nativeEvent.redo);
      }}
      onArrow={({ nativeEvent }) => {
        onArrow?.(nativeEvent.key);
      }}
      onTab={({ nativeEvent }) => {
        onTab?.(nativeEvent.shift);
      }}
      onEscape={() => {
        onEscape?.();
      }}>
      {/* Fabric would flatten a layout-only child the legacy view takes as its own. */}
      <View
        collapsable={false}
        style={[styles.menuContent, contentStyle]}>
        {children}
      </View>
    </NativeArrowKeys>
  );
}

const NativeMenuButton = requireNativeComponent<
  ViewProps & {
    readonly sections: ReadonlyArray<
      Readonly<{
        palette?: boolean | undefined;
        title?: string | undefined;
        items: readonly NativeMenuItem[];
      }>
    >;
    readonly enabled: boolean;
    readonly alignMenuToRowEnd?: boolean | undefined;
    readonly onSelect: (event: NativeSyntheticEvent<{ id: string }>) => void;
  }
>('UnwiredMenuButton');

// A pull-down button whose system menu opens on tap or click. Its children only draw the label:
// the native button receives every touch and carries the accessibility label.
export function MenuButton({
  sections,
  disabled = false,
  accessibilityState,
  children,
  style,
  ...props
}: ViewProps & {
  readonly sections: readonly MenuSection[];
  readonly disabled?: boolean;
  readonly alignMenuToRowEnd?: boolean | undefined;
}) {
  const menu = menuState(sections);
  return (
    <NativeMenuButton
      {...props}
      accessible
      accessibilityRole="button"
      accessibilityState={{ ...accessibilityState, disabled }}
      enabled={!disabled}
      sections={menu.sections}
      onSelect={({ nativeEvent }) => {
        void menu.runs.get(nativeEvent.id)?.();
      }}
      style={[styles.menuButton, { opacity: disabled ? 0.4 : 1 }, style]}>
      <View
        collapsable={false}
        pointerEvents="none">
        {children}
      </View>
    </NativeMenuButton>
  );
}

// A Liquid Glass toolbar group on the navigation layer; never place it on content or other glass.
// A scaled group holds the iPad reader toolbar's buttons.
export function GlassGroup({
  children,
  style,
  pointerEvents,
  scaled = false,
  wide = false,
}: {
  readonly children: ReactNode;
  readonly style?: StyleProp<ViewStyle>;
  readonly pointerEvents?: ViewProps['pointerEvents'];
  readonly scaled?: boolean;
  readonly wide?: boolean;
}) {
  const colors = usePalette();
  const cornerRadius = StyleSheet.flatten([
    scaled && styles.scaledGroup,
    style,
  ])?.borderRadius;
  return (
    <Glass
      interactive
      pointerEvents={pointerEvents}
      cornerRadius={
        typeof cornerRadius === 'number' ? cornerRadius : groupRadius
      }
      style={[
        styles.group,
        scaled && styles.scaledGroup,
        wide && styles.wideGroup,
        { boxShadow: colors.smallGlassShadow },
        style,
      ]}>
      <ScaledToolbar value={scaled}>
        <WideToolbar value={wide}>{children}</WideToolbar>
      </ScaledToolbar>
    </Glass>
  );
}

// Menus float independently of their toolbar, with the deeper menu shadow.
export function GlassPanel({
  open,
  children,
  cornerRadius = radius.menu,
  origin = iphone ? 'bottom' : 'top right',
  from,
  onOpened,
  style,
}: {
  readonly open: boolean;
  readonly children: ReactNode;
  readonly cornerRadius?: number;
  readonly style?: StyleProp<ViewStyle>;
  // Where the panel grows from: the control that opened it.
  readonly origin?: string;
  // The scale it grows from.
  readonly from?: number;
  // Runs once the panel has finished growing.
  readonly onOpened?: () => void;
}) {
  const colors = usePalette();
  const motion = useMenuMotion(open, 'menu', { from, onOpened });
  const [frame, setFrame] = useState<LayoutRectangle>();
  if (!motion.shown) {
    return null;
  }
  return (
    <>
      {/* UIKit leaves glass inside the panel's own views clear, so it is drawn beside them at the
          panel's frame and moves with them, as the iPad Command Palette draws its glass. */}
      {frame === undefined ? null : (
        <Animated.View
          accessibilityElementsHidden
          importantForAccessibility="no-hide-descendants"
          pointerEvents="none"
          style={{
            position: 'absolute',
            left: frame.x,
            top: frame.y,
            width: frame.width,
            height: frame.height,
            // Fades with the panel, as the Command Palette's layer fades its glass.
            opacity: motion.style.opacity,
            transform: motion.style.transform,
            transformOrigin: origin,
          }}>
          <Glass cornerRadius={cornerRadius} />
        </Animated.View>
      )}
      <Animated.View
        accessibilityElementsHidden={!open}
        onLayout={(event) => {
          setFrame(event.nativeEvent.layout);
        }}
        pointerEvents={open ? 'auto' : 'none'}
        style={[
          styles.panel,
          style,
          motion.style,
          {
            borderRadius: cornerRadius,
            boxShadow: colors.menuGlassShadow,
            transformOrigin: origin,
          },
        ]}>
        {children}
      </Animated.View>
    </>
  );
}

// An icon button on a toolbar's glass: the label is for accessibility, the SF Symbol for sight.
export function ToolbarButton({
  label,
  icon,
  onPress,
  disabled = false,
  expanded,
  selected,
  destructive = false,
  accessibilityHint,
  size,
}: {
  readonly label: string;
  readonly icon: string;
  // The symbol's point size; by default 20pt, or the symbol box in a scaled toolbar.
  readonly size?: number | undefined;
  readonly onPress: (event: GestureResponderEvent) => void;
  readonly disabled?: boolean;
  // A control that reveals a panel reports whether the panel is open.
  readonly expanded?: boolean;
  // A toggle, such as a format bar mark, reports whether it is on; it is outlined, not by fill alone.
  readonly selected?: boolean;
  readonly destructive?: boolean;
  readonly accessibilityHint?: string;
}) {
  const colors = usePalette();
  const inGlass = use(InteractiveGlass);
  const scaled = use(ScaledToolbar);
  const wide = use(WideToolbar);
  return (
    <Pressable
      accessibilityHint={accessibilityHint}
      accessibilityLabel={label}
      accessibilityRole="button"
      accessibilityState={{
        disabled,
        ...(expanded === undefined ? {} : { expanded }),
        ...(selected === undefined ? {} : { selected }),
      }}
      disabled={disabled}
      focusable
      hitSlop={scaled ? scaledToolbarSlop : undefined}
      onPress={onPress}
      style={({ pressed }) => [
        scaled ? styles.scaledButton : styles.toolbarButton,
        wide && styles.wideButton,
        {
          backgroundColor:
            (pressed && !inGlass) || expanded === true || selected === true
              ? colors.accentSelectionSubtle
              : 'transparent',
          borderWidth: 2,
          borderColor: selected === true ? colors.accentInk : 'transparent',
          opacity: disabled ? 0.35 : 1,
        },
      ]}>
      <SFSymbol
        name={icon}
        size={size ?? (scaled ? scaledToolbar.symbol : 20)}
        color={destructive ? colors.statusDestructive : colors.textPrimary}
      />
    </Pressable>
  );
}

// Neutral initials for a sender without a contact photo; never a generated color.
export function Monogram({
  name,
  size = 36,
}: {
  readonly name: string;
  readonly size?: 36 | 48;
}) {
  const colors = usePalette();
  const initials = name
    .split(/\s+/u)
    .filter((word) => word !== '')
    .slice(0, 2)
    .map((word) => [...word][0]?.toLocaleUpperCase() ?? '')
    .join('');
  return (
    <View
      accessibilityElementsHidden
      importantForAccessibility="no-hide-descendants"
      style={[
        styles.monogram,
        {
          width: size,
          height: size,
          borderRadius: size / 2,
          // The frames draw the 36pt avatar's rim at 1pt.
          borderWidth: size === 36 ? 1 : StyleSheet.hairlineWidth,
          backgroundColor: colors.surfaceBubble,
          borderColor: colors.separator,
        },
      ]}>
      {/* The initials keep the circle's size, which does not grow with the text. */}
      <Text
        allowFontScaling={false}
        style={[
          size === 48 ? textStyles.headline : styles.monogramText,
          { color: colors.textSecondary },
        ]}>
        {initials}
      </Text>
    </View>
  );
}

// A fixed capsule width, at most the space there is, gives the message the room before the action.
const toastWidth = (width: number | undefined) =>
  width === undefined
    ? { capsule: null, text: null }
    : { capsule: { width, maxWidth: '100%' as const }, text: styles.toastFill };

// The glass toast: an optional symbol, the message with an optional second line, and one action.
// It stays mounted while it fades out.
// fallow-ignore-next-line complexity -- Each optional part, and the fixed width, shows or not; the unsubscribe and Thank and Reply suites show each.
export function Toast({
  open,
  symbol,
  message,
  messageLabel,
  detail,
  action,
  accessibilityLabel,
  onAction,
  width,
}: {
  readonly open: boolean;
  // None shows the message alone, as an outcome with its own Undo.
  readonly symbol?: string | undefined;
  readonly message: string;
  // What VoiceOver reads for the message, when the toast shows a shorter one.
  readonly messageLabel?: string | undefined;
  readonly detail?: string | undefined;
  // None shows the message alone.
  readonly action?: string | undefined;
  // The action's spoken name, when its label alone does not say what it acts on.
  readonly accessibilityLabel?: string | undefined;
  readonly onAction?: (() => void) | undefined;
  // A frame's fixed capsule width, at most the space there is; without one the toast hugs its text.
  readonly width?: number | undefined;
}) {
  const colors = usePalette();
  const appearance = useAppearance();
  const motion = useMenuMotion(open, 'menu');
  if (!motion.shown) {
    return null;
  }
  const ink = { color: colors.textPrimary };
  const fixed = toastWidth(width);
  return (
    <Animated.View
      accessibilityElementsHidden={!open}
      pointerEvents={open ? 'auto' : 'none'}
      style={[styles.toast, fixed.capsule, motion.style]}>
      <Glass cornerRadius={24} />
      {symbol === undefined ? null : (
        <View style={styles.toastSymbol}>
          <SFSymbol
            name={symbol}
            size={18}
            color={colors.textPrimary}
          />
        </View>
      )}
      <View style={[styles.toastText, fixed.text]}>
        {/* At most the two lines DESIGN.md gives a toast; VoiceOver reads it whole. */}
        <Text
          accessibilityLabel={messageLabel}
          numberOfLines={2}
          style={[styles.toastMessage, ink]}>
          {message}
        </Text>
        {detail === undefined ? null : (
          <Text style={[styles.toastDetail, ink]}>{detail}</Text>
        )}
      </View>
      {/* The system button, with the action's text as its label (#3182). */}
      {action === undefined ? null : (
        <Host
          matchContents
          style={[
            styles.toastAction,
            symbol === undefined && styles.toastActionApart,
          ]}>
          <SwiftUIButton
            // A press the system delivers once the toast starts to close does nothing.
            onPress={() => {
              if (open) {
                onAction?.();
              }
            }}
            modifiers={[
              buttonStyle('plain'),
              ...(accessibilityLabel === undefined
                ? []
                : [spokenLabel(accessibilityLabel)]),
            ]}>
            <SwiftUIText
              modifiers={[
                font({ textStyle: 'headline' }),
                foregroundStyle(
                  appearance === 'light'
                    ? colors.accentInk
                    : colors.textPrimary,
                ),
                sized({ minHeight: 44 }),
                contentShape(shapes.rectangle()),
              ]}>
              {action}
            </SwiftUIText>
          </SwiftUIButton>
        </Host>
      )}
    </Animated.View>
  );
}

// A banner beside the content it explains, with its actions stacked under the message. A warning
// tints its icon; the message is an alert when it reports a failure.
export function Notice({
  icon,
  iconColor,
  message,
  messageLines,
  detail,
  messageRole,
  messageActions,
  announce,
  children,
}: {
  readonly icon: string;
  readonly iconColor?: ColorValue;
  readonly message: string;
  // The most lines the message takes before it is truncated.
  readonly messageLines?: number;
  // A secondary line under the message.
  readonly detail?: string;
  readonly messageRole?: 'alert';
  // Accessibility actions on the message, such as a screen header's Open Command Palette.
  readonly messageActions?:
    | Pick<TextProps, 'accessibilityActions' | 'onAccessibilityAction'>
    | undefined;
  // Preserves live-region semantics; native announcement support is platform-specific.
  readonly announce?: 'polite';
  readonly children?: ReactNode;
}) {
  const colors = usePalette();
  return (
    <View
      style={[
        styles.notice,
        detail === undefined
          ? { backgroundColor: colors.fillQuiet }
          : styles.noticeWithDetail,
      ]}>
      <View
        style={[
          styles.noticeMessage,
          detail !== undefined && styles.noticeDetailMessage,
        ]}>
        <SFSymbol
          name={icon}
          color={iconColor ?? colors.textSecondary}
          size={detail === undefined || ipad ? 16 : 18}
        />
        <View
          style={[
            styles.noticeBody,
            detail !== undefined && styles.noticeDetailBody,
          ]}>
          <Text
            accessibilityLiveRegion={announce}
            accessibilityRole={messageRole}
            numberOfLines={messageLines}
            style={[
              styles.noticeText,
              detail !== undefined && styles.noticeDetailTitle,
              {
                color:
                  detail === undefined
                    ? colors.textPrimary
                    : colors.textSecondary,
              },
            ]}
            {...messageActions}>
            {message}
          </Text>
          {detail === undefined ? null : (
            <Text
              style={[styles.noticeDetail, { color: colors.textSecondary }]}>
              {detail}
            </Text>
          )}
        </View>
      </View>
      {children === undefined ? null : (
        <View style={styles.noticeActions}>
          <InlineButtons value>{children}</InlineButtons>
        </View>
      )}
    </View>
  );
}

// The iPhone frames' Authorization Needed banner: its message in emphasized Subheadline beside the
// warning symbol, and the action that fixes it, such as Sign In…, a system button drawn as a
// content-coloured pill beneath. `accessibilityLabel` names the action's mailbox where several
// banners can show; `style` places it.
export function SignInNotice({
  message,
  action,
  accessibilityLabel,
  onPress,
  style,
}: {
  readonly message: string;
  readonly action: string;
  readonly accessibilityLabel?: string;
  readonly onPress: () => void;
  readonly style?: StyleProp<ViewStyle>;
}) {
  const colors = usePalette();
  const { fontScale } = useWindowDimensions();
  return (
    <View
      style={[
        styles.signInNotice,
        { backgroundColor: colors.fillQuiet },
        style,
      ]}>
      <View style={styles.signInMessage}>
        <SFSymbol
          name="person.crop.circle.badge.exclamationmark"
          color={colors.statusWarning}
          size={16}
        />
        <Text
          style={[styles.signInText, { flex: 1, color: colors.textPrimary }]}>
          {message}
        </Text>
      </View>
      {/* The system button, with the pill as its label (#3147), which wraps within the banner. A
          text size changed while the banner shows keeps the hosted label's old size; a fresh host
          measures it again. */}
      <Host
        key={fontScale}
        matchContents
        style={styles.signInButton}>
        <SwiftUIButton
          onPress={onPress}
          modifiers={[
            buttonStyle('plain'),
            spokenLabel(accessibilityLabel ?? action),
          ]}>
          <RNHostView
            boundedByHost
            matchContents>
            <View
              accessibilityElementsHidden
              style={[
                styles.signInPill,
                { backgroundColor: colors.surfaceContent },
              ]}>
              <Text style={[styles.signInText, { color: colors.accentInk }]}>
                {action}
              </Text>
            </View>
          </RNHostView>
        </SwiftUIButton>
      </Host>
    </View>
  );
}

// A push button: the accent fill carries the view's main action, the quiet fill the rest. The
// compact size is the 28pt pill of the compose format bar and banners inside a 44pt touch target.
// It is the system button, with the push button as its label and the system's press feedback
// (#3202). It dims the label while disabled, to half strength; the frames draw a disabled button
// at 40%, so the label adds 80%. A text size or window width changed while it shows keeps the
// hosted label's old size; a fresh host measures it again.
export function Button({
  label,
  onPress,
  fill = 'quiet',
  size = 'regular',
  disabled = false,
  destructive = false,
  accessibilityLabel,
}: {
  readonly label: string;
  readonly onPress: () => void;
  readonly fill?: 'accent' | 'quiet';
  // Small is compact with 13/16 labels, as Thank and Reply's review card draws them (#3999).
  readonly size?: 'regular' | 'compact' | 'small';
  readonly disabled?: boolean;
  readonly destructive?: boolean;
  readonly accessibilityLabel?: string;
}) {
  const colors = usePalette();
  const { fontScale, width } = useWindowDimensions();
  const inline = use(InlineButtons);
  const primary = fill === 'accent';
  const compact = size !== 'regular';
  const filled = {
    backgroundColor: primary ? colors.accentFill : colors.fillQuiet,
  };
  let color = primary ? colors.accentOnFill : colors.textPrimary;
  if (destructive) {
    color = colors.statusDestructive;
  }
  let labelStyle = primary ? textStyles.headline : textStyles.body;
  if (size === 'compact') {
    labelStyle = textStyles.subheadline;
  } else if (size === 'small') {
    labelStyle = {
      ...typography.ipadList.subheadline,
      fontWeight: primary ? '600' : '400',
    };
  }
  const text = <Text style={[labelStyle, { color }]}>{label}</Text>;
  const matched = inline ? true : { vertical: true };
  return (
    // SwiftUI runs the press, outside React Native's responder system. This claims the touch as the
    // responder, so a scroll view with `handled` taps keeps the keyboard up.
    <View
      onStartShouldSetResponder={() => !disabled}
      style={styles.buttonResponder}>
      {/* The button fills its React Native frame; the host's own safe area inset would narrow and
          move it. */}
      <Host
        key={`${fontScale} ${width}`}
        ignoreSafeArea="all"
        matchContents={matched}>
        <SwiftUIButton
          role={destructive ? 'destructive' : 'default'}
          onPress={onPress}
          modifiers={[
            buttonStyle('plain'),
            inactive(disabled),
            spokenLabel(accessibilityLabel ?? label),
          ]}>
          <RNHostView
            boundedByHost
            matchContents={matched}>
            <View
              accessibilityElementsHidden
              style={[
                compact ? styles.buttonTarget : [styles.button, filled],
                { opacity: disabled ? 0.8 : 1 },
              ]}>
              {compact ? (
                <View style={[styles.buttonFill, filled]}>{text}</View>
              ) : (
                text
              )}
            </View>
          </RNHostView>
        </SwiftUIButton>
      </Host>
    </View>
  );
}

// The existing disclosure stays beside unaccepted assistance output and disappears with it. A
// result's marker heads its card.
// The frames' 13pt `cpu` on iPhone and 12.4pt on iPad, the Mac's 10.8pt at 1.15×.
const markerSymbolSize = ipad ? 12.5 : 13;

export function OnDeviceMarker({
  label,
  header = false,
}: {
  readonly label: string;
  readonly header?: boolean;
}) {
  const colors = usePalette();
  return (
    <View
      accessible
      accessibilityLabel={label}
      accessibilityRole={header ? 'header' : undefined}
      style={styles.marker}>
      <View style={styles.markerSymbol}>
        <SFSymbol
          name="cpu"
          size={markerSymbolSize}
          color={colors.onDeviceInk}
        />
      </View>
      <Text
        selectable
        style={[styles.markerText, { color: colors.onDeviceInk }]}>
        {label}
      </Text>
    </View>
  );
}

const storeOrAsk = async (
  t: Translate,
  current: () => boolean,
  write: () => Promise<boolean>,
): Promise<boolean> => {
  if (await write()) {
    return true;
  }
  if (!current()) {
    return false;
  }
  // oxlint-disable-next-line promise/avoid-new -- Alert answers through its buttons' callbacks.
  const again = await new Promise<boolean>((resolve) => {
    Alert.alert(t('markRead.saveFailed'), undefined, [
      {
        text: t('common.cancel'),
        style: 'cancel',
        onPress: () => {
          resolve(false);
        },
      },
      {
        text: t('common.retry'),
        onPress: () => {
          resolve(true);
        },
      },
    ]);
  });
  return again && current() && storeOrAsk(t, current, write);
};

// Runs a write of `profile`'s preferences to `store`, asking in an alert whether to try again each
// time storage refuses it. Resolves whether it was stored. Once the Product Account or the Profile
// changed, which remounts the window's views, or the caller unmounted, it no longer asks, and Try
// Again in an alert still open writes nothing.
export function useStoreOrAsk(
  t: Translate,
  store: Readonly<{ account: () => string | undefined }>,
  profile: string,
) {
  const shown = useRef<string>(undefined);
  useLayoutEffect(() => {
    shown.current = profile;
    return () => {
      shown.current = undefined;
    };
  }, [profile]);
  return (write: () => Promise<boolean>) => {
    const account = store.account();
    return storeOrAsk(
      t,
      () => store.account() === account && shown.current === profile,
      write,
    );
  };
}

// fallow-ignore-start code-duplication -- The Mac's design.tsx announces outcomes the same way: the apps share no UI package.
// VoiceOver hears an assistance outcome once when it appears, since iOS and macOS ignore live
// regions and the alert role: a ready result after current speech, a failure at once. React
// Native macOS treats any queue option as low priority, so only the plain call interrupts. A new
// `occasion` repeats the same words.
export function useOutcomeAnnouncement(
  words: string | undefined,
  queue: boolean,
  occasion?: unknown,
) {
  useEffect(() => {
    if (words !== undefined) {
      if (queue) {
        AccessibilityInfo.announceForAccessibilityWithOptions(words, {
          queue,
        });
      } else {
        AccessibilityInfo.announceForAccessibility(words);
      }
    }
    // oxlint-disable-next-line react/exhaustive-effect-dependencies -- A new occasion speaks again.
  }, [words, queue, occasion]);
}

// Alert-role text that VoiceOver hears at once when it appears or its words change.
export function AnnouncedAlert({
  children,
  style,
}: {
  readonly children: string;
  readonly style: StyleProp<TextStyle>;
}) {
  useOutcomeAnnouncement(children, false);
  return (
    <Text
      accessibilityRole="alert"
      style={style}>
      {children}
    </Text>
  );
}
// fallow-ignore-end code-duplication
