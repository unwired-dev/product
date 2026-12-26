import type { Translate } from '@private-email/localization';
import type {
  MenuSection,
  NativeMenuItem,
} from '@private-email/mail-core/context-menu';
import type { ReactNode } from 'react';
import type {
  ColorValue,
  NativeSyntheticEvent,
  StyleProp,
  TextStyle,
  TurboModule,
  ViewProps,
  ViewStyle,
} from 'react-native';

import { menuState } from '@private-email/mail-core/context-menu';
import { radius, spacing, typography } from '@private-email/mail-core/theme';
import {
  createContext,
  useEffect,
  useLayoutEffect,
  useMemo,
  useRef,
  useState,
  useSyncExternalStore,
} from 'react';
import {
  AccessibilityInfo,
  Animated,
  Easing,
  findNodeHandle,
  processColor,
  Pressable,
  requireNativeComponent,
  StyleSheet,
  Text,
  TurboModuleRegistry,
  useColorScheme,
  View,
} from 'react-native';

import { Label } from './label.tsx';
import { isAlertChoice, isMenuChoice, isTextChoice } from './native-menu.ts';
import { textStyles, usePalette } from './theme.ts';

const NativeSymbol = requireNativeComponent<
  ViewProps & {
    readonly name: string;
    readonly size: number;
    readonly semibold?: boolean | undefined;
    readonly monochrome?: boolean | undefined;
    readonly color: ColorValue;
  }
>('UnwiredSymbol');

const NativePushButton = requireNativeComponent<
  ViewProps & {
    readonly text: string;
    readonly label: string;
    readonly tint: ReturnType<typeof processColor>;
    readonly textColor: ReturnType<typeof processColor>;
    readonly focusColor: ReturnType<typeof processColor>;
    readonly destructive: boolean;
    readonly enabled: boolean;
    readonly returnKey: boolean;
    readonly escapeKey: boolean;
    readonly backKey?: boolean;
    readonly symbol?: string;
    readonly help: string | undefined;
    readonly onPress: () => void;
  }
>('UnwiredPushButton');

const NativeGlass = requireNativeComponent<
  ViewProps & { readonly cornerRadius: number }
>('UnwiredGlass');

export const ModalBackground = requireNativeComponent<ViewProps>(
  'UnwiredModalBackground',
);

// An AppKit popover showing this view's React children, pointing up from the top edge of the view
// that holds it, or down from its bottom edge when `below`. AppKit presents it, closes it when the person clicks elsewhere or presses Escape,
// and then reports `onClose`.
const NativePopover = requireNativeComponent<
  ViewProps & {
    readonly shown: boolean;
    readonly below?: boolean;
    readonly beside?: boolean;
    readonly contentWidth: number;
    readonly contentHeight: number;
    readonly title: string;
    readonly onClose: () => void;
  }
>('UnwiredPopover');

export function Glass({
  cornerRadius,
  panel = false,
  search = false,
  style = StyleSheet.absoluteFill,
  ...props
}: ViewProps & {
  readonly cornerRadius: number;
  // A menu panel over content, whose glass shows that content blurred beneath the fill.
  readonly panel?: boolean;
  // The search field's glass, whose top seam is fainter.
  readonly search?: boolean;
}) {
  const colors = usePalette();
  const shape: StyleProp<ViewStyle> = [
    style,
    { borderRadius: cornerRadius, overflow: 'hidden' },
  ];
  let edge = search ? colors.macSearchGlassEdge : colors.macGlassEdge;
  if (panel) {
    edge = colors.macPanelGlassEdge;
  }
  // AppKit's glass takes no dark tint, so Dark backs it with the frames' glass fill, which
  // carries the frames' rim and highlights.
  const fill = (
    <View
      pointerEvents="none"
      style={[
        shape,
        {
          backgroundColor: panel
            ? colors.macPanelGlassFill
            : colors.macGlassFill,
          boxShadow: edge,
        },
      ]}
    />
  );
  const glass = (
    <NativeGlass
      {...props}
      cornerRadius={cornerRadius}
      style={[shape, { opacity: panel ? 1 : colors.macGlassOpacity }]}
    />
  );
  return panel ? (
    <>
      {glass}
      {fill}
    </>
  ) : (
    <>
      {fill}
      {glass}
    </>
  );
}

// Toolbar buttons are 28pt; the group adds a 4pt inset and takes half its height.
const groupRadius = (28 + 2 * spacing.xs) / 2;

const styles = StyleSheet.create({
  menuContent: { flexGrow: 1 },
  // The popover points at the holder's top edge; the host itself takes no space.
  popoverHost: { position: 'absolute', top: 0, left: 0, right: 0, height: 0 },
  popoverHostBelow: { top: undefined, bottom: 0 },
  // Beside the holder, it opens from the holder's trailing edge, level with its bottom.
  popoverHostBeside: { top: undefined, left: undefined, bottom: 0, width: 0 },
  // Laid out at its own size, which the popover takes.
  popoverContent: { position: 'absolute', top: 0, left: 0 },
  group: {
    alignSelf: 'flex-start',
    flexDirection: 'row',
    flexWrap: 'wrap',
    padding: spacing.xs,
    borderRadius: groupRadius,
  },
  toolbarButton: {
    minWidth: 32,
    minHeight: 28,
    alignItems: 'center',
    justifyContent: 'center',
    borderRadius: groupRadius - spacing.xs,
    borderCurve: 'continuous',
  },
  marker: { flexDirection: 'row', alignItems: 'flex-start', gap: spacing.xs },
  compactMarker: { alignItems: 'center' },
  markerText: { ...textStyles.subheadline, flex: 1 },
  captionMarker: { ...textStyles.caption1Emphasized },
  notice: {
    gap: spacing.s,
    paddingHorizontal: spacing.m,
    paddingVertical: spacing.s,
    borderRadius: radius.card,
    borderCurve: 'continuous',
  },
  noticeMessage: { flexDirection: 'row', gap: spacing.s },
  noticeMessageText: { flex: 1 },
  // A 48pt glass capsule, its message on one line.
  toast: {
    flexDirection: 'row',
    alignItems: 'center',
    gap: 10,
    height: 48,
    paddingLeft: spacing.l,
    paddingRight: 20,
    borderRadius: 24,
    borderCurve: 'continuous',
  },
  toastSymbol: { width: 22, alignItems: 'center' },
  toastMessage: { flexShrink: 1 },
  toastMessageText: { ...textStyles.title3Emphasized },
  // The frames' 26pt before the action: the 6pt spacer and the gap on both its sides. Its 28pt
  // target extends 3pt above and below the 22pt label.
  toastAction: {
    minHeight: 28,
    marginLeft: 16,
    marginVertical: -3,
    justifyContent: 'center',
    outlineWidth: 2,
    borderRadius: radius.control,
  },
  toastActionLabel: { ...typography.ios.headline },
  noticeWithDetail: {
    marginHorizontal: -spacing.s,
    paddingLeft: 22,
    paddingVertical: 14,
  },
  noticeDetailMessage: { gap: 10 },
  noticeDetailBody: { gap: 2 },
  noticeActions: {
    flexDirection: 'row',
    flexWrap: 'wrap',
    gap: spacing.s,
    paddingLeft: 16 + spacing.s,
  },
  button: {
    height: 28,
    justifyContent: 'center',
    paddingHorizontal: spacing.m,
  },
  buttonSizing: { opacity: 0 },
  backButton: { width: 28, height: 28 },
});

// An SF Symbol at regular weight unless semibold. It is decorative: the control around it carries
// the label.
export function SFSymbol({
  name,
  color,
  size = 16,
  semibold,
  monochrome,
  style,
}: {
  readonly name: string;
  readonly color: ColorValue;
  readonly size?: number;
  readonly semibold?: boolean | undefined;
  // Every layer in the color, for a symbol whose default rendering is hierarchical.
  readonly monochrome?: boolean | undefined;
  // A slot other than the square of its point size, the symbol centred in it.
  readonly style?: StyleProp<ViewStyle>;
}) {
  return (
    <NativeSymbol
      accessibilityElementsHidden
      importantForAccessibility="no-hide-descendants"
      name={name}
      size={size}
      semibold={semibold}
      monochrome={monochrome}
      color={color}
      style={[{ width: size, height: size }, style]}
    />
  );
}

const NativeContextMenu = requireNativeComponent<
  ViewProps & {
    readonly destructiveColor: ReturnType<typeof processColor>;
    readonly sections: ReadonlyArray<
      Readonly<{
        palette?: boolean | undefined;
        items: readonly NativeMenuItem[];
      }>
    >;
    readonly onSelect: (event: NativeSyntheticEvent<{ id: string }>) => void;
    readonly onOpen: (event: NativeSyntheticEvent<{ open: boolean }>) => void;
  }
>('UnwiredContextMenu');

// The system context menu for its children: long-press on iPhone and iPad, secondary click with
// a pointer or on the Mac. Empty sections are left out. `onOpen` hears the menu open and close.
export function ContextMenu({
  sections,
  onOpen,
  children,
  ...props
}: ViewProps & {
  readonly sections: readonly MenuSection[];
  readonly onOpen?: (open: boolean) => void;
}) {
  const colors = usePalette();
  const menu = menuState(sections);
  return (
    <NativeContextMenu
      {...props}
      destructiveColor={processColor(colors.statusDestructive)}
      sections={menu.sections}
      onSelect={({ nativeEvent }) => {
        void menu.runs.get(nativeEvent.id)?.();
      }}
      onOpen={({ nativeEvent }) => {
        onOpen?.(nativeEvent.open);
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

interface NativeMenu extends TurboModule {
  readonly show: (
    anchor: number,
    sections: ReturnType<typeof menuState>['sections'],
    destructiveColor: ReturnType<typeof processColor>,
  ) => Promise<unknown>;
}

// The current minute, so what a view reads by the clock, such as a day, ends while it is open.
const minute = 60_000;
// One clock for every reader of the minute, ticking on the minute, so the list and an open reader
// always read the same minute and change day together.
const minuteListeners = new Set<() => void>();
const currentMinute = () => Math.floor(Date.now() / minute) * minute;
let shownMinute = currentMinute();
let minuteTimer: ReturnType<typeof setTimeout> | undefined = undefined;
const tickMinute = () => {
  shownMinute = currentMinute();
  minuteTimer = setTimeout(
    () => {
      tickMinute();
      for (const listener of minuteListeners) {
        listener();
      }
    },
    shownMinute + minute - Date.now(),
  );
};
const subscribeMinute = (notify: () => void) => {
  minuteListeners.add(notify);
  if (minuteTimer === undefined) {
    tickMinute();
  }
  return () => {
    minuteListeners.delete(notify);
    if (minuteListeners.size === 0) {
      clearTimeout(minuteTimer);
      minuteTimer = undefined;
    }
  };
};
export const useNow = () =>
  useSyncExternalStore(subscribeMinute, () =>
    minuteTimer === undefined ? currentMinute() : shownMinute,
  );

// React Native macOS 0.83 types `findNodeHandle` as taking a class component, but a `View` ref holds
// the host instance React created, which `findNodeHandle` resolves to its native tag at runtime.
const nativeTag = (anchor: View | null) =>
  // oxlint-disable-next-line typescript/no-unsafe-class-instance-assignment -- see above.
  findNodeHandle(anchor);

// Drops an AppKit menu of `sections` from `anchor`, as a pull-down button's does, and runs the
// chosen item.
export async function showMenu(
  anchor: View | null,
  sections: readonly MenuSection[],
  destructiveColor: ColorValue,
) {
  const tag = nativeTag(anchor);
  if (tag === null) {
    return;
  }
  const menu = menuState(sections);
  const chosen = await TurboModuleRegistry.getEnforcing<NativeMenu>(
    'UnwiredMenu',
  ).show(tag, menu.sections, processColor(destructiveColor));
  if (isMenuChoice(chosen) && chosen !== null) {
    await menu.runs.get(chosen)?.();
  }
}

// A pull-down button whose AppKit menu drops below it on click, Space or VoiceOver press. Its
// children draw the label; the latest items answer the chosen one.
export function MenuButton({
  sections,
  children,
  style,
  ...props
}: ViewProps & { readonly sections: readonly MenuSection[] }) {
  const colors = usePalette();
  const dark = useColorScheme() === 'dark';
  const anchor = useRef<View>(null);
  const latest = useRef(menuState(sections));
  const [open, setOpen] = useState(false);
  const [focused, setFocused] = useState(false);
  useLayoutEffect(() => {
    latest.current = menuState(sections);
    return () => {
      latest.current.runs.clear();
    };
  });
  const show = async () => {
    const tag = nativeTag(anchor.current);
    if (tag === null) {
      return;
    }
    const menu = TurboModuleRegistry.getEnforcing<NativeMenu>('UnwiredMenu');
    setOpen(true);
    const chosen = await menu
      .show(
        tag,
        latest.current.sections,
        processColor(colors.statusDestructive),
      )
      .finally(() => {
        setOpen(false);
      });
    if (isMenuChoice(chosen) && chosen !== null) {
      await latest.current.runs.get(chosen)?.();
    }
  };
  return (
    <Pressable
      {...props}
      ref={anchor}
      collapsable={false}
      accessibilityRole="button"
      // In Dark, an accent/ink ring replaces the system focus ring.
      enableFocusRing={!dark}
      focusable
      onBlur={() => {
        setFocused(false);
      }}
      onFocus={() => {
        setFocused(true);
      }}
      onPress={() => {
        void show();
      }}
      style={({ pressed }) => [
        style,
        pressed || open
          ? { backgroundColor: colors.accentSelectionSubtle }
          : null,
        dark && focused
          ? { outlineWidth: 3, outlineColor: colors.accentInk }
          : null,
      ]}>
      {children}
    </Pressable>
  );
}

type SheetQuestion = Readonly<{
  title: string;
  detail: string;
  buttons: readonly string[];
  // The button Escape answers; the last unless given.
  cancel?: number;
  destructive?: number;
  // An SF Symbol in place of the app icon, drawn small on its tile if it has
  // one; outline draws only its first layer, leaving a device's screen empty.
  symbol?: Readonly<{
    name: string;
    color: ColorValue;
    tile?: ColorValue;
    outline?: boolean;
  }>;
  // A complete selectable text below the detail that scrolls beyond a few lines.
  passage?: string;
  // A focused text field's placeholder, and the text it starts with; see askForText.
  field?: string;
  text?: string;
}>;

interface NativeAlert extends TurboModule {
  readonly show: (
    anchor: number,
    request: number,
    question: Omit<SheetQuestion, 'symbol'> & {
      readonly symbol?: Readonly<{
        name: string;
        color: unknown;
        tile?: unknown;
        outline?: boolean;
      }>;
    },
  ) => Promise<unknown>;
  readonly retire: (request: number) => void;
}

let alertRequests = 0;

// A question's symbol as UnwiredAlert reads it, with its colours processed.
const nativeSymbol = ({
  name,
  color,
  tile,
  outline,
}: NonNullable<SheetQuestion['symbol']>) => ({
  name,
  color: processColor(color),
  ...(tile === undefined ? {} : { tile: processColor(tile) }),
  ...(outline === undefined ? {} : { outline }),
});

// Asks in an AppKit alert sheet on `anchor`'s window. `answer` resolves the native answer when
// `answers` accepts it, otherwise null; `retire` closes the sheet and ignores later native results.
function sheet<A>(
  anchor: View | null,
  question: SheetQuestion,
  answers: (chosen: unknown) => chosen is A,
) {
  const alert = TurboModuleRegistry.getEnforcing<NativeAlert>('UnwiredAlert');
  const tag = nativeTag(anchor);
  alertRequests += 1;
  const request = alertRequests;
  let current = tag !== null;
  const ask = async () => {
    if (tag === null) {
      return null;
    }
    const { symbol } = question;
    const chosen = await alert.show(
      tag,
      request,
      symbol === undefined
        ? question
        : { ...question, symbol: nativeSymbol(symbol) },
    );
    return current && answers(chosen) ? chosen : null;
  };
  return {
    answer: ask(),
    retire: () => {
      if (current) {
        current = false;
        alert.retire(request);
      }
    },
  };
}

// Asks in an AppKit alert sheet on `anchor`'s window. `answer` resolves the chosen button's index;
// the first button is the default and `cancel` answers Escape. `retire` closes the sheet
// and ignores later native results. The caller must still check its lifetime after awaiting `answer`.
export const askInSheet = (
  anchor: View | null,
  question: Omit<SheetQuestion, 'field'>,
) => sheet(anchor, question, isAlertChoice);

// Asks as askInSheet does, with a focused text field showing `field` as its placeholder and holding
// any `text`; `answer` resolves the chosen button's index with the field's text.
export const askForText = (
  anchor: View | null,
  question: SheetQuestion & { readonly field: string },
) => sheet(anchor, question, isTextChoice);

// Asks before a destructive action in a sheet on `anchor`'s window: Cancel is the default button
// that Return and Escape answer, and the action is marked destructive. A question that is not
// `destructive` makes the action the default and leaves Escape to Cancel. `confirm` resolves true
// only when the action is chosen while the caller is still mounted; unmounting closes the sheet.
// A `symbol` replaces the app icon.
export function useConfirmation() {
  const anchor = useRef<View>(null);
  const asked = useRef<ReturnType<typeof askInSheet>>(undefined);
  useLayoutEffect(
    () => () => {
      asked.current?.retire();
      asked.current = undefined;
    },
    [],
  );
  const confirm = async (
    question: Readonly<{
      title: string;
      detail: string;
      cancel: string;
      action: string;
      destructive?: boolean;
      symbol?: SheetQuestion['symbol'];
      passage?: string;
    }>,
  ) => {
    asked.current?.retire();
    const destructive = question.destructive ?? true;
    const asking = askInSheet(anchor.current, {
      title: question.title,
      detail: question.detail,
      ...(question.symbol === undefined ? {} : { symbol: question.symbol }),
      ...(question.passage === undefined ? {} : { passage: question.passage }),
      ...(destructive
        ? {
            buttons: [question.cancel, question.action],
            cancel: 0,
            destructive: 1,
          }
        : { buttons: [question.action, question.cancel], cancel: 1 }),
    });
    asked.current = asking;
    const choice = await asking.answer;
    return choice === (destructive ? 1 : 0) && asked.current === asking;
  };
  return { anchor, confirm };
}

const storeOrAsk = async (
  ask: () => Promise<boolean>,
  write: () => Promise<boolean>,
): Promise<boolean> =>
  (await write()) || ((await ask()) && storeOrAsk(ask, write));

// Runs a write of `profile`'s preferences to `store`, asking in the sheet of `confirm` whether to
// try again each time storage refuses it. Resolves whether it was stored. Once the Product Account
// or the Profile changed, or the caller unmounted, it no longer asks, and Try Again in a sheet still
// open writes nothing.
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
  return (
    confirm: ReturnType<typeof useConfirmation>['confirm'],
    write: () => Promise<boolean>,
  ) => {
    const account = store.account();
    const current = () =>
      store.account() === account && shown.current === profile;
    const ask = async () =>
      current() &&
      (await confirm({
        title: t('markRead.saveFailed'),
        detail: '',
        cancel: t('common.cancel'),
        action: t('common.retry'),
        destructive: false,
      })) &&
      current();
    return storeOrAsk(ask, write);
  };
}

// A Liquid Glass toolbar group on the navigation layer; never place it on content or other glass.
export function GlassGroup({
  children,
  search = false,
  style,
}: {
  readonly children: ReactNode;
  readonly search?: boolean;
  readonly style?: StyleProp<ViewStyle>;
}) {
  const colors = usePalette();
  const cornerRadius = StyleSheet.flatten(style)?.borderRadius;
  return (
    <View
      style={[
        styles.group,
        {
          boxShadow: colors.smallGlassShadow,
          backgroundColor: colors.surfaceContent,
        },
        style,
      ]}>
      <Glass
        cornerRadius={
          typeof cornerRadius === 'number' ? cornerRadius : groupRadius
        }
        search={search}
        style={StyleSheet.absoluteFill}
      />
      {children}
    </View>
  );
}

// A panel that animates and hides from VoiceOver, which core React Native does not do on Mac.
export const AnimatedPanel = Animated.createAnimatedComponent(ModalBackground);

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

// Keeps a menu shown until its exit finishes: it eases in over 200 ms and fades away over 150 ms,
// growing slightly out of its control or arriving 8pt from above. Reduce Motion keeps only the fade.
export function useMenuMotion(open: boolean, arrival: 'grow' | 'drop') {
  const [shown, setShown] = useState(open);
  const progress = useMemo(() => new Animated.Value(0), []);
  const reduced = useReducedMotion();
  if (open && !shown) {
    setShown(true);
  }
  useEffect(() => {
    const animation = Animated.timing(progress, {
      toValue: open ? 1 : 0,
      duration: open ? 200 : 150,
      easing: easeOut,
      // Fabric on Mac resets a natively animated opacity to the committed one on its next layout,
      // which left the Command Palette undrawn at 0 (#1573), so the committed value must move.
      useNativeDriver: false,
    });
    animation.start(({ finished }) => {
      if (finished && !open) {
        setShown(false);
      }
    });
    return () => {
      animation.stop();
    };
  }, [open, progress]);
  const transform =
    arrival === 'grow'
      ? {
          scale: progress.interpolate({
            inputRange: [0, 1],
            outputRange: [0.95, 1],
          }),
        }
      : {
          translateY: progress.interpolate({
            inputRange: [0, 1],
            outputRange: [-8, 0],
          }),
        };
  return {
    shown: open || shown,
    style: { opacity: progress, transform: reduced ? [] : [transform] },
  };
}

// A menu that eases out of its control and fades away once closed. Closing hides it from
// VoiceOver and the pointer at once.
export function MenuPresence({
  open,
  origin,
  style,
  children,
  ...props
}: ViewProps & {
  readonly open: boolean;
  // The corner of its control the menu grows from, as a CSS transform origin.
  readonly origin: string;
}) {
  const motion = useMenuMotion(open, 'grow');
  if (!motion.shown) {
    return null;
  }
  return (
    <AnimatedPanel
      {...props}
      accessibilityElementsHidden={!open}
      pointerEvents={open ? 'auto' : 'none'}
      style={[style, motion.style, { transformOrigin: origin }]}>
      {children}
    </AnimatedPanel>
  );
}

// The glass toast above the search bar, with its symbol when it has one, message and at most one
// action.
export function Toast({
  open,
  symbol,
  message,
  messageLabel = message,
  messageWidth,
  action,
  actionLabel = action,
  onAction,
}: {
  readonly open: boolean;
  readonly symbol?: string | undefined;
  readonly message: string;
  // What VoiceOver reads for the message, when the toast shows a shorter one.
  readonly messageLabel?: string;
  // The least width its frame gives the message, when the frame holds it wider than its text.
  readonly messageWidth?: number;
  readonly action?: string | undefined;
  // What VoiceOver says for the action, when its title alone is not enough.
  readonly actionLabel?: string | undefined;
  readonly onAction?: (() => void) | undefined;
}) {
  const colors = usePalette();
  const dark = useColorScheme() === 'dark';
  const [focused, setFocused] = useState(false);
  // A closed toast's action leaves, taking its keyboard focus; a reopened one starts without it.
  if (!open && focused) {
    setFocused(false);
  }
  const ink = { color: colors.textPrimary };
  return (
    <MenuPresence
      open={open}
      origin="bottom"
      style={[styles.toast, { boxShadow: colors.toastShadow }]}>
      {/* React Native's legacy view interop mounts a nested native view without its offset,
          so the glass and the symbol each sit in a plain view. */}
      <View
        collapsable={false}
        style={StyleSheet.absoluteFill}>
        <Glass cornerRadius={24} />
      </View>
      {symbol === undefined ? null : (
        <View
          collapsable={false}
          style={styles.toastSymbol}>
          <SFSymbol
            name={symbol}
            color={colors.textPrimary}
          />
        </View>
      )}
      <View
        accessible
        accessibilityRole="text"
        accessibilityLabel={messageLabel}
        style={[styles.toastMessage, { minWidth: messageWidth }]}>
        <Text
          numberOfLines={1}
          style={[styles.toastMessageText, ink]}>
          {message}
        </Text>
      </View>
      {action === undefined ? null : (
        <Pressable
          accessibilityLabel={actionLabel}
          accessibilityRole="button"
          enableFocusRing={false}
          focusable
          onBlur={() => {
            setFocused(false);
          }}
          onFocus={() => {
            setFocused(true);
          }}
          onPress={onAction}
          style={[
            styles.toastAction,
            { outlineColor: focused ? colors.accentInk : 'transparent' },
          ]}>
          <Text
            style={[
              styles.toastActionLabel,
              { color: dark ? colors.textPrimary : colors.accentInk },
            ]}>
            {action}
          </Text>
        </Pressable>
      )}
    </MenuPresence>
  );
}

// An icon button on a toolbar's glass: the label is for accessibility, the SF Symbol for sight.
export function ToolbarButton({
  label,
  icon,
  onPress,
  disabled = false,
  selected,
  destructive = false,
  accessibilityHint,
}: {
  readonly label: string;
  readonly icon: string;
  readonly onPress: () => void;
  readonly disabled?: boolean;
  // A toggle, such as a format bar mark, reports whether it is on; it is outlined, not by fill alone.
  readonly selected?: boolean;
  readonly destructive?: boolean;
  readonly accessibilityHint?: string;
}) {
  const colors = usePalette();
  const [focused, setFocused] = useState(false);
  return (
    <Pressable
      accessibilityHint={accessibilityHint}
      accessibilityLabel={label}
      accessibilityRole="button"
      accessibilityState={{
        disabled,
        ...(selected === undefined ? {} : { selected }),
      }}
      disabled={disabled}
      focusable
      onBlur={() => {
        setFocused(false);
      }}
      onFocus={() => {
        setFocused(true);
      }}
      onPress={onPress}
      style={({ pressed }) => [
        styles.toolbarButton,
        {
          backgroundColor:
            pressed || selected === true
              ? colors.accentSelectionSubtle
              : 'transparent',
          borderWidth: 2,
          borderColor:
            focused || selected === true ? colors.accentInk : 'transparent',
          opacity: disabled ? 0.35 : 1,
        },
      ]}>
      <SFSymbol
        name={icon}
        size={14}
        color={destructive ? colors.statusDestructive : colors.textPrimary}
      />
    </Pressable>
  );
}

// A banner beside the content it explains, with an optional detail under its message and its
// actions stacked below. A warning tints its icon; the message is an alert when it reports a failure.
export function Notice({
  icon,
  iconColor,
  message,
  detail,
  messageRole = 'text',
  announce,
  children,
}: {
  readonly icon: string;
  readonly iconColor?: ColorValue;
  readonly message: string;
  readonly detail?: string;
  readonly messageRole?: 'alert' | 'text';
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
          size={detail === undefined ? 16 : 14}
        />
        <View
          style={[
            styles.noticeMessageText,
            detail !== undefined && styles.noticeDetailBody,
          ]}>
          <Label
            accessibilityLiveRegion={announce}
            accessibilityRole={messageRole}
            style={[
              detail === undefined
                ? textStyles.body
                : textStyles.bodyEmphasized,
              {
                color:
                  detail === undefined
                    ? colors.textPrimary
                    : colors.textSecondary,
              },
            ]}>
            {message}
          </Label>
          {detail === undefined ? null : (
            <Label
              style={[textStyles.subheadline, { color: colors.textSecondary }]}>
              {detail}
            </Label>
          )}
        </View>
      </View>
      {children === undefined ? null : (
        <View style={styles.noticeActions}>{children}</View>
      )}
    </View>
  );
}

// A push button, 28pt tall, that AppKit draws: the accent tint carries the view's main action and
// the brand tint Welcome's Continue; the others take the standard bezel. The default button
// also answers Return.
export function Button({
  label,
  onPress,
  fill = 'quiet',
  disabled = false,
  destructive = false,
  isDefault = false,
  isCancel = false,
  accessibilityLabel,
  help,
}: {
  readonly label: string;
  readonly onPress: () => void;
  readonly fill?: 'accent' | 'brand' | 'quiet';
  readonly disabled?: boolean;
  readonly destructive?: boolean;
  readonly isDefault?: boolean;
  // Escape presses it, as it does a sheet's Cancel.
  readonly isCancel?: boolean;
  readonly accessibilityLabel?: string;
  // The tooltip, which VoiceOver reads as the button's help, such as why it is unavailable.
  readonly help?: string | undefined;
}) {
  const colors = usePalette();
  const dark = useColorScheme() === 'dark';
  const tints = {
    accent: [colors.accentFill, colors.accentOnFill],
    brand: [colors.brandSeal, colors.brandOnSeal],
    quiet: [undefined, destructive ? colors.statusDestructive : undefined],
  } as const;
  const [tint, textColor] = tints[fill];
  return (
    <View style={styles.button}>
      {/* The hidden title sizes the button, which AppKit draws over it. */}
      <Text
        style={[
          tint === undefined ? textStyles.body : textStyles.bodyEmphasized,
          styles.buttonSizing,
        ]}>
        {label}
      </Text>
      {/* The accessibility props serve Testing Library; VoiceOver reads the AppKit button. */}
      <NativePushButton
        accessible
        accessibilityLabel={accessibilityLabel ?? label}
        accessibilityRole="button"
        accessibilityState={{ disabled }}
        accessibilityHint={help}
        help={help}
        destructive={destructive}
        enabled={!disabled}
        focusColor={dark ? processColor(colors.accentInk) : undefined}
        onPress={onPress}
        returnKey={isDefault}
        escapeKey={isCancel}
        style={StyleSheet.absoluteFill}
        label={accessibilityLabel ?? label}
        text={label}
        textColor={processColor(textColor)}
        tint={processColor(tint)}
      />
    </View>
  );
}

// The round 28pt Back before a detail's title, drawn by AppKit. Command-[ presses it.
export function BackButton({
  label,
  onPress,
}: {
  readonly label: string;
  readonly onPress: () => void;
}) {
  const colors = usePalette();
  const dark = useColorScheme() === 'dark';
  return (
    <NativePushButton
      accessible
      accessibilityLabel={label}
      accessibilityRole="button"
      backKey
      destructive={false}
      enabled
      escapeKey={false}
      focusColor={dark ? processColor(colors.accentInk) : undefined}
      help={undefined}
      label={label}
      onPress={onPress}
      returnKey={false}
      style={styles.backButton}
      symbol="chevron.left"
      text=""
      textColor={processColor(colors.textPrimary)}
      tint={undefined}
    />
  );
}

// The existing disclosure stays beside unaccepted assistance output and disappears with it. A
// Settings section header and a result card's header take the compact one, its lock sized to the
// 11/14 text; a Writing tools card's header takes the frames' Caption 1 Emphasized instead.
export function OnDeviceMarker({
  label,
  compact = false,
  header = false,
  caption = false,
}: {
  readonly label: string;
  readonly compact?: boolean;
  readonly header?: boolean;
  readonly caption?: boolean;
}) {
  const colors = usePalette();
  let symbol = compact ? 9 : 16;
  if (caption) {
    symbol = 11;
  }
  return (
    <View
      accessible
      accessibilityLabel={label}
      accessibilityRole={header ? 'header' : 'text'}
      style={[styles.marker, compact && styles.compactMarker]}>
      <SFSymbol
        name="cpu"
        color={colors.onDeviceInk}
        size={symbol}
      />
      <Text
        selectable
        style={[
          styles.markerText,
          caption && styles.captionMarker,
          { color: colors.onDeviceInk },
        ]}>
        {label}
      </Text>
    </View>
  );
}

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
    <Label
      accessibilityRole="alert"
      style={style}>
      {children}
    </Label>
  );
}

// The height of the window's panes, which bounds a popover's content; 0 until they are laid out.
export const WindowHeightContext = createContext(0);

export function Popover({
  title,
  shown,
  below = false,
  beside = false,
  onClose,
  children,
}: {
  // VoiceOver's name for the popover.
  readonly title: string;
  readonly shown: boolean;
  readonly below?: boolean;
  // Opens beside the trailing edge, as from the sidebar.
  readonly beside?: boolean;
  readonly onClose: () => void;
  readonly children: ReactNode;
}) {
  const [size, setSize] = useState({ width: 0, height: 0 });
  // The content stays until AppKit has closed the popover, so it does not empty while closing.
  const [presented, setPresented] = useState(shown);
  if (shown && !presented) {
    setPresented(true);
  }
  return (
    <NativePopover
      below={below}
      beside={beside}
      contentHeight={size.height}
      contentWidth={size.width}
      onClose={() => {
        setPresented(false);
        onClose();
      }}
      shown={shown && size.height > 0}
      style={[
        styles.popoverHost,
        below && styles.popoverHostBelow,
        // Its holder's bottom, as tall as the popover, which AppKit centres beside it.
        beside && [styles.popoverHostBeside, { height: size.height }],
      ]}
      title={title}>
      {presented ? (
        // The popover takes this one view as its content, so Fabric must not flatten it.
        <View
          collapsable={false}
          onLayout={({ nativeEvent }) => {
            setSize({
              width: nativeEvent.layout.width,
              height: nativeEvent.layout.height,
            });
          }}
          style={styles.popoverContent}>
          {children}
        </View>
      ) : null}
    </NativePopover>
  );
}
