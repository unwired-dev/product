import type { MailboxConnection } from '@private-email/mail-core/registration';
import type { ReactNode, RefObject } from 'react';
import type { StyleProp, TextInputInstance, ViewStyle } from 'react-native';

import { composeCommand } from '@private-email/mail-core/commands';
import {
  newMessageSender,
  profileOf,
  sendingMailboxes,
} from '@private-email/mail-core/drafts';
import { spacing } from '@private-email/mail-core/theme';
import {
  createContext,
  use,
  useEffect,
  useLayoutEffect,
  useRef,
  useState,
  useSyncExternalStore,
} from 'react';
import {
  Pressable,
  StyleSheet,
  Text,
  TextInput,
  useWindowDimensions,
  View,
} from 'react-native';
import {
  useKeyboardState,
  useReanimatedKeyboardAnimation,
} from 'react-native-keyboard-controller';
import Animated, { useAnimatedStyle } from 'react-native-reanimated';
import { useSafeAreaInsets } from 'react-native-safe-area-context';

import { RegisterCommands, usePaletteHeader } from './command-palette.tsx';
import { GlassGroup, SFSymbol } from './design.tsx';
import { useLocalization } from './localization.ts';
import {
  useComposerNavigation,
  useDrafts,
  useDraftStore,
  useProfile,
} from './mailbox.tsx';
import { AccountContext } from './registration-gate.tsx';
import { SidebarToggleContext } from './sidebar-toggle.tsx';
import { textStyles, usePalette } from './theme.ts';

export const barHeight = 48;

// The list's content edge in a regular window, the frames' x303: the 286pt sidebar column, its 1pt
// separator and the list's 16pt inset.
const listContentEdge = 286 + 1 + spacing.l;

// How wide the leading control may grow while it centers with the field beside a shown sidebar.
export const LeadingRoomContext = createContext<number | undefined>(undefined);

const styles = StyleSheet.create({
  unseen: { opacity: 0 },
  newMessage: {
    width: barHeight,
    height: barHeight,
    alignItems: 'center',
    justifyContent: 'center',
  },
  search: { ...textStyles.body, flex: 1, minHeight: barHeight },
  round: { padding: 0, borderRadius: 24, backgroundColor: 'transparent' },
  filtered: {
    flexShrink: 1,
    flexWrap: 'nowrap',
    alignItems: 'center',
    padding: 0,
    paddingRight: spacing.l,
    borderRadius: 24,
    backgroundColor: 'transparent',
  },
  filterIcon: {
    width: 36,
    height: 36,
    borderRadius: 18,
    alignItems: 'center',
    justifyContent: 'center',
  },
  filteredBy: { flexShrink: 1, minHeight: barHeight, justifyContent: 'center' },
  filteredByCaption: { ...textStyles.caption1Emphasized },
  filteredByValue: {
    flexDirection: 'row',
    alignItems: 'center',
    gap: spacing.xs,
  },
  filteredByLabel: { ...textStyles.caption1, flexShrink: 1 },
  spacer: { flex: 1 },
  scrollEdge: { position: 'absolute', bottom: 0, height: 72 },
  listEdge: { left: 0, right: 0 },
  readerEdge: { right: 0 },
  bottomBar: {
    position: 'absolute',
    left: 0,
    right: 0,
    bottom: 0,
    flexDirection: 'row',
    alignItems: 'center',
    gap: spacing.s,
    // The frames hold the bar 4pt above the bottom safe area.
    padding: spacing.l,
    paddingBottom: spacing.xs,
  },
  // A regular-width window's bar: the field 400pt wide and centered, the Filter control leading it
  // and New Message pinned to the trailing edge.
  windowBar: {
    position: 'absolute',
    left: 0,
    right: 0,
    flexDirection: 'row',
    alignItems: 'center',
    gap: spacing.s,
    paddingHorizontal: spacing.l,
  },
  // A toast centered 12pt above the 48pt bar.
  notice: {
    position: 'absolute',
    left: 0,
    right: 0,
    alignItems: 'center',
    paddingHorizontal: spacing.l,
  },
  side: {
    flex: 1,
    flexDirection: 'row',
    justifyContent: 'flex-end',
    alignItems: 'center',
  },
  // Its basis is the control and a gap, so the space before the control matches the space after
  // the field and the two center together. Yoga bases a positive flex at zero, so it grows instead.
  groupedSide: { flex: 0, flexGrow: 1, paddingLeft: spacing.s },
  field: { width: 400, flexDirection: 'row' },
  searchBar: {
    flex: 1,
    alignSelf: 'stretch',
    flexWrap: 'nowrap',
    alignItems: 'center',
    gap: spacing.s,
    paddingLeft: spacing.m,
    paddingRight: spacing.s,
    paddingVertical: 0,
    borderRadius: 24,
    backgroundColor: 'transparent',
  },
});

// The sender of the New Message a reader covering the Inbox shows, with what changes it, so the
// Inbox's New Message command starts from it too (#3840).
export const ReaderSenderContext = createContext<
  Readonly<{
    sender: MailboxConnection | undefined;
    setSender: (sender: MailboxConnection | undefined) => void;
  }>
>({ sender: undefined, setSender: () => undefined });

// New Message's state and its command, or nothing while no Draft can start.
export function useNewMessage({
  onCompose,
  scope,
  reader,
  registerCommand = true,
}: {
  readonly onCompose: (id: string) => void;
  // The mailbox the Inbox shows, which a new message sends from when it can.
  readonly scope: string | undefined;
  // The sender of a covering reader's own New Message, which the command follows.
  readonly reader?: MailboxConnection | undefined;
  // The mounted Inbox owns the shared command; another column can reuse only its button.
  readonly registerCommand?: boolean;
}) {
  const { t } = useLocalization();
  const account = use(AccountContext);
  const store = useDraftStore();
  const state = useDrafts();
  const navigation = useComposerNavigation();
  const windowProfile = useProfile();
  const creating = useRef(false);
  const [creatingShown, setCreatingShown] = useState(false);
  if (account === undefined || state.kind === 'closed') {
    return undefined;
  }
  // A covering reader's New Message chose its sender. One shown mailbox sends only from itself; the
  // unified Inbox sends from the window Profile's Default Sending Identity, or its first usable
  // mailbox.
  const sender =
    reader ??
    (scope === undefined
      ? newMessageSender(account.mailboxes, windowProfile)
      : sendingMailboxes(
          account.mailboxes,
          profileOf(scope, account.mailboxes),
        ).find(({ id }) => id === scope));
  const disabled =
    state.kind !== 'ready' || sender === undefined || creatingShown;
  const compose = async () => {
    if (creating.current || sender === undefined) {
      return;
    }
    creating.current = true;
    setCreatingShown(true);
    let id: string | undefined = undefined;
    try {
      id = await navigation.create(store, sender);
    } catch {
      // An unexpected rejection, such as a throwing Draft subscriber, keeps New Message usable.
    }
    // Not in `finally`: React Compiler cannot compile a finally clause.
    creating.current = false;
    setCreatingShown(false);
    if (id !== undefined) {
      onCompose(id);
    }
  };
  return {
    disabled,
    compose: () => {
      void compose();
    },
    command:
      disabled || !registerCommand ? null : (
        <RegisterCommands
          offer={() => [
            composeCommand(t, () => {
              void compose();
            }),
          ]}
        />
      ),
  };
}

// The New Message control of the floating search bar.
export function NewMessageButton(props: Parameters<typeof useNewMessage>[0]) {
  const colors = usePalette();
  const { t } = useLocalization();
  const message = useNewMessage(props);
  if (message === undefined) {
    return null;
  }
  const { disabled, compose, command } = message;
  return (
    <>
      {command}
      <GlassGroup style={styles.round}>
        <Pressable
          accessibilityLabel={t('drafts.newMessage')}
          accessibilityRole="button"
          accessibilityState={{ disabled }}
          disabled={disabled}
          onPress={compose}
          style={styles.newMessage}>
          <SFSymbol
            name="square.and.pencil"
            color={disabled ? colors.textSecondary : colors.accentInk}
          />
        </Pressable>
      </GlassGroup>
    </>
  );
}

// A round glass button of the bar, as tall as the search field.
export function BarButton({
  label,
  icon,
  onPress,
}: {
  readonly label: string;
  readonly icon: string;
  readonly onPress: () => void;
}) {
  const colors = usePalette();
  return (
    <GlassGroup style={styles.round}>
      <Pressable
        accessibilityLabel={label}
        accessibilityRole="button"
        onPress={onPress}
        style={styles.newMessage}>
        <SFSymbol
          name={icon}
          color={colors.textPrimary}
        />
      </Pressable>
    </GlassGroup>
  );
}

// The filter switch, and while it is on, what the Inbox is filtered by, which opens Filters.
export function FilterControl({
  label,
  onToggle,
  onOpen,
}: {
  // The applied filter's summary; none while the Inbox is unfiltered.
  readonly label: string | undefined;
  readonly onToggle: () => void;
  readonly onOpen: () => void;
}) {
  const colors = usePalette();
  const { t } = useLocalization();
  const room = use(LeadingRoomContext);
  const on = label !== undefined;
  return (
    <GlassGroup
      style={[on ? styles.filtered : styles.round, { maxWidth: room }]}>
      <Pressable
        accessibilityLabel={t('filters.filter')}
        accessibilityRole="togglebutton"
        accessibilityState={{ checked: on }}
        onPress={onToggle}
        style={styles.newMessage}>
        <View
          style={[
            styles.filterIcon,
            on && { backgroundColor: colors.accentFill },
          ]}>
          <SFSymbol
            name="line.3.horizontal.decrease"
            color={on ? colors.accentOnFill : colors.textPrimary}
          />
        </View>
      </Pressable>
      {on ? (
        <Pressable
          accessibilityHint={t('filters.openHint')}
          accessibilityLabel={t('filters.filteredByLabel', { label })}
          accessibilityRole="button"
          onPress={onOpen}
          style={styles.filteredBy}>
          <Text
            numberOfLines={1}
            style={[styles.filteredByCaption, { color: colors.textPrimary }]}>
            {t('filters.filteredBy')}
          </Text>
          <View style={styles.filteredByValue}>
            <Text
              numberOfLines={1}
              style={[styles.filteredByLabel, { color: colors.accentInk }]}>
              {label}
            </Text>
            <SFSymbol
              name="chevron.down"
              size={10}
              color={colors.accentInk}
            />
          </View>
        </Pressable>
      ) : null}
    </GlassGroup>
  );
}

// Keeps the bar's trailing buttons at its trailing edge.
export function BarSpacer() {
  return <View style={styles.spacer} />;
}

// The search field. Focusing it opens search; it shows while a mailbox is readable.
export function SearchField({
  ready,
  query,
  onQuery,
  onFocus,
  search,
  unseen = false,
  focusRequest = 0,
}: {
  readonly ready: boolean;
  readonly query: string;
  readonly onQuery: (query: string) => void;
  readonly onFocus: () => void;
  // The search field, which the Command Palette's Search Mail focuses.
  readonly search: RefObject<TextInputInstance | null>;
  // Whether the bar's controls are hidden, and Search Mail's requests so far.
  readonly unseen?: boolean;
  readonly focusRequest?: number;
}) {
  const colors = usePalette();
  // oxlint-disable-next-line react/hook-use-state -- Native text owns edits after this mount seed.
  const [initialQuery] = useState(query);
  const { t } = useLocalization();
  const { accessibilityActions, onAccessibilityAction: handlePaletteAction } =
    usePaletteHeader().action;
  // The unseen field refuses Search Mail's focus, which React Native still counts as given, so the
  // field asks again once the request has shown it. The field asks, not its parent: WindowBarHost
  // commits the field and the bar's visibility together, so only here is the shown field known.
  const asked = useRef({ unseen, focusRequest });
  useEffect(() => {
    const before = asked.current;
    asked.current = { unseen, focusRequest };
    if (before.unseen && !unseen && focusRequest !== before.focusRequest) {
      search.current?.blur();
      search.current?.focus();
    }
  }, [unseen, focusRequest, search]);
  if (!ready) {
    return <View style={styles.searchBar} />;
  }
  return (
    <GlassGroup style={styles.searchBar}>
      <SFSymbol
        name="magnifyingglass"
        color={colors.textSecondary}
      />
      <TextInput
        // While searching the field replaces the heading, so it also opens the Command Palette.
        accessibilityActions={accessibilityActions}
        onAccessibilityAction={handlePaletteAction}
        accessibilityLabel={t('search.label')}
        accessibilityRole="search"
        autoCapitalize="none"
        autoComplete="off"
        autoCorrect={false}
        clearButtonMode="while-editing"
        onChangeText={onQuery}
        onFocus={onFocus}
        ref={search}
        placeholder={t('search.placeholder')}
        placeholderTextColor={colors.textSecondary}
        returnKeyType="search"
        style={[styles.search, { color: colors.textPrimary }]}
        // Seed once: changing defaultValue also sends text through Fabric (#970).
        defaultValue={initialQuery}
      />
    </GlassGroup>
  );
}

// Hides the bar, or with 'controls' only its controls, keeping its notices.
export type BarHidden = boolean | 'controls';

// Unseen controls stay mounted, so the field can ask for Search Mail's focus again once shown.
const controlsHidden = (hidden: BarHidden) =>
  hidden === 'controls'
    ? ({
        pointerEvents: 'none',
        accessibilityElementsHidden: true,
        importantForAccessibility: 'no-hide-descendants',
      } as const)
    : {};

// A regular-width window's bottom edge, which shows the Inbox's floating bar across the window
// rather than over the list column. Compact layouts provide none and keep the bar in the list.
export function createWindowBar() {
  // A hidden bar stays mounted so its controls keep their commands; 'controls' keeps its notices.
  let bar: Readonly<{
    content: ReactNode;
    hidden: BarHidden;
    notice: ReactNode;
  }> | null = null;
  // How far a docked keyboard raises the bar.
  let lift = 0;
  // A toast from the reader, such as a saved attachment's, shown with the bar's own notice.
  let readerNotice: ReactNode = null;
  // The list's selection, which the reading column shows in the reader's place (#3547).
  let selection: ReactNode = null;
  const listeners = new Set<() => void>();
  const changed = () => {
    for (const listener of listeners) {
      listener();
    }
  };
  // Each setter notifies only when its value changes, since callers set it on every render.
  return {
    show: (
      content: ReactNode,
      hidden: BarHidden = false,
      notice: ReactNode = null,
    ) => {
      if (
        content === null
          ? bar === null
          : bar !== null &&
            bar.content === content &&
            bar.hidden === hidden &&
            bar.notice === notice
      ) {
        return;
      }
      bar = content === null ? null : { content, hidden, notice };
      changed();
    },
    raise: (next: number) => {
      if (next !== lift) {
        lift = next;
        changed();
      }
    },
    subscribe: (listener: () => void) => {
      listeners.add(listener);
      return () => {
        listeners.delete(listener);
      };
    },
    showReaderNotice: (next: ReactNode) => {
      if (next !== readerNotice) {
        readerNotice = next;
        changed();
      }
    },
    showSelection: (next: ReactNode) => {
      if (next !== selection) {
        selection = next;
        changed();
      }
    },
    bar: () => bar,
    lift: () => lift,
    readerNotice: () => readerNotice,
    selection: () => selection,
  };
}

export const WindowBarContext = createContext<
  ReturnType<typeof createWindowBar> | undefined
>(undefined);

// A compact list runs under its floating bar to the screen's bottom edge, so the bar and the list's
// end clear the bottom safe area themselves; a window bar's layout keeps that safe area.
export function useBarBottomInset() {
  const { bottom } = useSafeAreaInsets();
  return use(WindowBarContext) === undefined ? bottom : 0;
}

// A screen pushed over the iPhone Inbox takes the system toolbar out of the Inbox's safe area. The
// list keeps the inset it had in view, so its end padding does not shrink and clamp the scroll
// position it returns to (#1534).
export function useListBottomInset(visible: boolean) {
  const bottomInset = useBarBottomInset();
  const [kept, setKept] = useState(bottomInset);
  if (visible && kept !== bottomInset) {
    setKept(bottomInset);
  }
  return visible ? bottomInset : kept;
}

// The compact list's scroll indicator stops at its floating bar: 4pt above the bottom safe area,
// which UIKit adds itself, or 12pt above the keyboard. React Native replaces the indicator inset
// whenever the keyboard moves, so the inset follows the keyboard's state. iPhone's system toolbar
// already extends the safe area at rest (#1534).
export function useBarIndicatorInsets(toolbar = false) {
  const bottomInset = useBarBottomInset();
  const keyboard = useKeyboardState(({ isVisible, height }) =>
    isVisible ? height : 0,
  );
  if (use(WindowBarContext) !== undefined) {
    return undefined;
  }
  if (toolbar && keyboard === 0) {
    return { bottom: 0 };
  }
  const lift = keyboard > 0 ? keyboard - bottomInset + spacing.m : spacing.xs;
  return { bottom: lift + barHeight };
}

// The surface fades in to full.
const fadeIn = ['00', ''];

export function ScrollEdge({
  style,
  alphas = fadeIn,
}: {
  readonly style: StyleProp<ViewStyle>;
  // The surface's opacity at each stop, as hex suffixes.
  readonly alphas?: readonly string[];
}) {
  const colors = usePalette();
  return (
    <View
      pointerEvents="none"
      testID="scroll-edge"
      style={[
        styles.scrollEdge,
        style,
        {
          experimental_backgroundImage: `linear-gradient(to bottom, ${alphas.map((alpha) => colors.surfaceContent + alpha).join(', ')})`,
        },
      ]}
    />
  );
}

// Shows the window's bar above the split view, with the reader's scroll edge beneath it.
export function WindowBarHost({
  windowBar,
  readerWidth,
  bottom,
  keyboardLift,
}: {
  readonly windowBar: ReturnType<typeof createWindowBar>;
  readonly readerWidth: number;
  // The bar's distance from the window's bottom edge.
  readonly bottom: number;
  // The edge moves with the bar above a docked keyboard.
  readonly keyboardLift: number;
}) {
  const bar = useSyncExternalStore(windowBar.subscribe, windowBar.bar);
  const readerNotice = useSyncExternalStore(
    windowBar.subscribe,
    windowBar.readerNotice,
  );
  useLayoutEffect(() => {
    windowBar.raise(keyboardLift);
  }, [windowBar, keyboardLift]);
  if (bar === null) {
    return null;
  }
  return (
    <>
      <ScrollEdge
        style={[
          styles.readerEdge,
          {
            width: readerWidth,
            bottom: keyboardLift,
            display: bar.hidden ? 'none' : 'flex',
          },
        ]}
      />
      <View
        pointerEvents="box-none"
        testID="window-bar"
        {...controlsHidden(bar.hidden)}
        style={[
          styles.windowBar,
          { bottom, display: bar.hidden === true ? 'none' : 'flex' },
          bar.hidden === 'controls' && styles.unseen,
        ]}>
        {bar.content}
      </View>
      <View
        pointerEvents="box-none"
        style={[
          styles.notice,
          {
            bottom: bottom + barHeight + spacing.m,
            display: bar.hidden === true ? 'none' : 'flex',
          },
        ]}>
        {bar.notice}
        {readerNotice}
      </View>
    </>
  );
}

// A compact layout's bar stays in the list and never rises.
const listBar = createWindowBar();

// The floating glass bar over the list, holding search, filters and New Message. A regular-width
// window shows it across its bottom edge instead.
export function FloatingBar({
  hidden = false,
  centered = false,
  leading,
  trailing,
  notice = null,
  listNotice = null,
  bottomInset = 0,
  edge,
  children,
}: {
  readonly hidden?: BarHidden;
  // The leading control centers together with the field, as a filtered Inbox's does.
  readonly centered?: boolean;
  readonly leading: ReactNode;
  readonly trailing: ReactNode;
  // A toast above the bar.
  readonly notice?: ReactNode;
  // Status that stays over the list even when the bar spans the window.
  readonly listNotice?: ReactNode;
  // The bottom safe area the list runs under; the bar and its notices stay above it.
  readonly bottomInset?: number;
  // The scroll edge fade's height from the window's bottom edge.
  readonly edge?: number;
  // The search field, or the button that opens it.
  readonly children: ReactNode;
}) {
  const windowBar = use(WindowBarContext);
  const sidebar = use(SidebarToggleContext);
  const { width } = useWindowDimensions();
  const insets = useSafeAreaInsets();
  const { subscribe, lift: lifted } = windowBar ?? listBar;
  const lift = useSyncExternalStore(subscribe, lifted);
  // The list's bar clears its bottom inset; the window-wide bar includes the safe area and rises
  // above a docked keyboard.
  const noticeBottom =
    windowBar === undefined
      ? bottomInset + spacing.xs
      : Math.max(spacing.l - insets.bottom, 0) + lift;
  // Beside a shown sidebar the frames center the control, a gap and the field together in the
  // window, the control starting no further left than the list's content and truncating before.
  // Elsewhere, or where the switch, a 44pt summary and the control's padding cannot fit, the field
  // centers alone.
  const room =
    width - 2 * listContentEdge - styles.field.width - styles.windowBar.gap;
  const grouped =
    centered &&
    leading !== null &&
    sidebar?.shown === true &&
    room >= barHeight + 44 + spacing.l;
  const content = (
    <>
      <View
        pointerEvents="box-none"
        style={[styles.side, grouped && styles.groupedSide]}>
        <LeadingRoomContext value={grouped ? room : undefined}>
          {leading}
        </LeadingRoomContext>
      </View>
      <View style={styles.field}>{children}</View>
      <View
        pointerEvents="box-none"
        style={styles.side}>
        {trailing}
      </View>
    </>
  );
  useLayoutEffect(() => {
    windowBar?.show(content, hidden, notice);
  });
  useLayoutEffect(
    () => () => {
      windowBar?.show(null);
    },
    [windowBar],
  );
  return (
    <>
      <ScrollEdge
        style={[
          styles.listEdge,
          {
            height: edge ?? styles.scrollEdge.height + bottomInset,
            display: hidden ? 'none' : 'flex',
          },
        ]}
      />
      {windowBar === undefined ? (
        <View
          pointerEvents="box-none"
          {...controlsHidden(hidden)}
          style={[
            styles.bottomBar,
            { bottom: bottomInset, display: hidden === true ? 'none' : 'flex' },
            hidden === 'controls' && styles.unseen,
          ]}>
          {leading}
          {children}
          {trailing}
        </View>
      ) : null}
      <BarNotices
        bottom={noticeBottom + barHeight + spacing.m}
        hidden={hidden === true}>
        {listNotice}
        {windowBar === undefined ? notice : null}
      </BarNotices>
    </>
  );
}

// Moves its children with the keyboard, `opened` points further once it is open. It moves by
// layout rather than KeyboardStickyView's transform: the transform reaches the screen ahead of
// Fabric's layout, so Pressable measures a stale region and cancels a press that moves slightly
// while the keyboard slides (#1508).
export function KeyboardLift({
  enabled = true,
  opened,
  testID,
  children,
}: {
  readonly enabled?: boolean;
  readonly opened: number;
  readonly testID?: string;
  readonly children: ReactNode;
}) {
  const { height, progress } = useReanimatedKeyboardAnimation();
  const lift = useAnimatedStyle(() => {
    const top = enabled ? height.get() + progress.get() * opened : 0;
    return { top, bottom: -top };
  });
  return (
    <Animated.View
      pointerEvents="box-none"
      style={[StyleSheet.absoluteFill, lift]}
      testID={testID}>
      {children}
    </Animated.View>
  );
}

// Toasts and status centered with their bottom edge at `bottom`, which callers place 12pt above
// their bar.
export function BarNotices({
  bottom,
  hidden = false,
  children,
}: {
  readonly bottom: number;
  readonly hidden?: boolean;
  readonly children: ReactNode;
}) {
  return (
    <View
      pointerEvents="box-none"
      testID="list-notice"
      style={[
        styles.notice,
        {
          bottom,
          display: hidden ? 'none' : 'flex',
        },
      ]}>
      {children}
    </View>
  );
}
