import type {
  Command,
  CommandChoice,
  CommandRegistry,
  CommandTarget,
} from '@private-email/mail-core/commands';
import type { ReactElement, ReactNode, Ref } from 'react';
import type {
  GestureResponderEvent,
  LayoutChangeEvent,
  LayoutRectangle,
  NativeScrollEvent,
  NativeSyntheticEvent,
  ScrollViewInstance,
  ScrollViewProps,
  TextInputInstance,
  StyleProp,
  ViewInstance,
  ViewProps,
  ViewStyle,
} from 'react-native';

import { Host, RNHostView, Button as SwiftUIButton } from '@expo/ui/swift-ui';
import {
  buttonStyle,
  accessibilityLabel as spokenLabel,
} from '@expo/ui/swift-ui/modifiers';
import {
  createCommandRegistry,
  createPaletteHint,
  expectedCommands,
  matchCommands,
  mergeCommands,
  offeredCommand,
  orderCommands,
  sectionTitle,
} from '@private-email/mail-core/commands';
import { messageCommands } from '@private-email/mail-core/context-menu';
import { radius, spacing, typography } from '@private-email/mail-core/theme';
import {
  createContext,
  use,
  useCallback,
  useEffect,
  useEffectEvent,
  useLayoutEffect,
  useMemo,
  useRef,
  useState,
  useSyncExternalStore,
} from 'react';
import {
  Animated,
  FlatList,
  Platform,
  Pressable,
  ScrollView,
  StyleSheet,
  Text,
  TextInput,
  useWindowDimensions,
  View,
} from 'react-native';
import { useSafeAreaInsets } from 'react-native-safe-area-context';

import { ArrowKeys, Glass, SFSymbol, useMenuMotion } from './design.tsx';
import { useLocalization } from './localization.ts';
import { native } from './registration.ts';
import { textStyles, useLargeText, usePalette } from './theme.ts';

const PaletteContext = createContext<
  Readonly<{
    registry: CommandRegistry;
    // The commands as listed when the palette opened, while it is open.
    opened: readonly Command[] | undefined;
    // Where the iPad command input that opens the palette sits in the window.
    anchor: Anchor | undefined;
    // With `choosing`, it opens at that command's choices.
    open: (from?: Anchor, sheet?: boolean, choosing?: Command) => void;
    // Opens the palette as Command-K does, at the choices of the command `choice` names, as V opens
    // Move to…'s.
    choose: (choice: string) => void;
    close: () => void;
    // Counts a system sheet with a palette of its own as showing over the window until the
    // returned function is called.
    showSheet: () => () => void;
    // Offers a visible iPad command input to Command-K until the returned function is called; the
    // latest shown is the one the key opens the palette from, `place` passing where it sits now.
    showInput: (place: (open: (from?: Anchor) => void) => void) => () => void;
  }>
>({
  registry: createCommandRegistry(),
  opened: undefined,
  anchor: undefined,
  open: () => undefined,
  choose: () => undefined,
  close: () => undefined,
  showSheet: () => () => undefined,
  showInput: () => () => undefined,
});

// The Command-K of each palette in a window, in the order they were shown: the latest, such as
// Settings' over the Inbox's, takes the key from any of them, whichever view has focus.
const KeyScope = createContext<Set<(choice?: string) => void> | null>(null);

export function CommandKeyScope({
  children,
}: {
  readonly children: ReactNode;
}) {
  const keys = useMemo(() => new Set<(choice?: string) => void>(), []);
  return <KeyScope value={keys}>{children}</KeyScope>;
}

// The palette opened from inside a system sheet, which the sheet shows over its own content.
const SheetPaletteContext = createContext<ReactNode>(null);
// How the palette a sheet shows leaves the sheet's composer before a command runs.
const SheetLeaveContext = createContext<(() => Promise<boolean>) | undefined>(
  undefined,
);

// An iPad command input's frame in the window. The palette opens as a popover beneath it, its
// field taking the input's place, as the iPad Palette frames draw it.
type Anchor = Readonly<{ x: number; y: number; width: number }>;

export function useCommandPalette() {
  const { opened, open, choose, close } = use(PaletteContext);
  return {
    open,
    choose,
    close,
    isOpen: opened !== undefined,
    // Whether the open palette's commands act on the message `commandTarget` names.
    targets: (id: string) =>
      opened?.some((command) => command.target?.id === id) === true,
  };
}

// Offers commands while it is mounted, with the same handlers the owning screen's buttons use.
// They are built outside rendering, so a handler may read a ref.
export function RegisterCommands({
  offer,
}: {
  readonly offer: () => readonly Command[];
}) {
  const { registry } = use(PaletteContext);
  const owner = useMemo(() => Symbol('commands'), []);
  useLayoutEffect(
    () => registry.register(owner, offer()),
    [registry, owner, offer],
  );
  return null;
}

// The commands the mounted screens offer, for running one when it is offered.
export function useCommandRegistry() {
  return use(PaletteContext).registry;
}

// The commands the mounted screens offer now for one message, which its context menu lists.
export function useMessageCommands(target: CommandTarget) {
  const { registry } = use(PaletteContext);
  const commands = useSyncExternalStore(
    registry.subscribe,
    registry.getSnapshot,
  );
  return messageCommands(commands, target);
}

// This device's one-time gesture hint.
const hint = createPaletteHint({
  preference: (key) => native().preference(key),
  setPreference: (key, value) => native().setPreference(key, value),
});

// iPad keeps a visible command input; iPhone opens the palette by gesture alone.
const pad = Platform.OS === 'ios' && Platform.isPad;
const scrim = 'rgba(0, 0, 0, 0.3)';
// The iPad Palette frames' popover: 460pt beside a landscape reader, 420pt in portrait.
const popoverWidth = (width: number) => (width > 1000 ? 460 : 420);
// iPadOS draws a window's controls in its navigation bar's row, outside the safe area.
const windowControlsRow = 50;
// The esc and ⌘K key caps' 16pt line grows no taller than the ~30pt inside the 36pt query field's
// focus ring (#3198) and Command input.
const keyCapScale = 1.85;

const styles = StyleSheet.create({
  fill: { flex: 1 },
  layer: { zIndex: 10, elevation: 10 },
  sheet: {
    borderBottomLeftRadius: radius.window,
    borderBottomRightRadius: radius.window,
    borderCurve: 'continuous',
    paddingBottom: spacing.s,
    maxHeight: '80%',
  },
  sheetPanel: { flexShrink: 1 },
  // The iPad popover: the query field over the command input, the commands 8pt beneath it.
  popover: { position: 'absolute', gap: spacing.s },
  anchoredInput: {
    height: 36,
    paddingHorizontal: 0,
    paddingVertical: 0,
    borderRadius: 18,
    borderCurve: 'continuous',
  },
  anchoredField: { minHeight: 36, borderRadius: 18 },
  // The query's touch target reaches 44pt tall, 4pt past the field's top and bottom, and back 36pt
  // over what precedes it (the field's padding, 16pt ⌘ symbol and gap), so it stays 44pt wide where
  // the field takes the narrow width of a portrait iPad's command input. Its padding takes back
  // what its margins give away, so the query keeps its place at every text size (#3700).
  anchoredQuery: {
    minHeight: 44,
    paddingVertical: 4,
    marginVertical: -4,
    paddingStart: spacing.m + 16 + spacing.s,
    marginStart: -(spacing.m + 16 + spacing.s),
  },
  // The frames outline the focused query; esc beside it cancels, as its key does.
  focusRing: { borderWidth: 3 },
  keyCap: {
    ...typography.ipadList.subheadline,
    paddingHorizontal: 6,
    borderRadius: radius.control,
    borderCurve: 'continuous',
    overflow: 'hidden',
  },
  // The esc key cap's touch target reaches 44pt into the field's end padding without moving it, and
  // leaves the query's end to the query, at every text size (#1873). The system button's label
  // sets the 44pt minimum and the 12pt end padding, which the slot's end margin takes back. The label
  // has no vertical padding: where the field bounds the button, at large text sizes, it would push
  // the key cap below the field's centre (#3198).
  escape: { marginVertical: -spacing.m, marginEnd: -spacing.m },
  escapeTarget: {
    minWidth: 44,
    minHeight: 44,
    justifyContent: 'center',
    alignItems: 'flex-end',
    paddingEnd: spacing.m,
  },
  // The commands on the frames' 16pt glass panel.
  popoverPanel: {
    flexShrink: 1,
    paddingVertical: spacing.s,
    borderRadius: radius.window,
    borderCurve: 'continuous',
  },
  inputRow: {
    flexDirection: 'row',
    alignItems: 'center',
    gap: spacing.s,
    paddingHorizontal: spacing.l,
    paddingVertical: spacing.s,
  },
  field: {
    flex: 1,
    flexDirection: 'row',
    alignItems: 'center',
    gap: spacing.s,
    minHeight: 44,
    paddingHorizontal: spacing.m,
    borderRadius: 22,
    borderCurve: 'continuous',
  },
  input: { ...textStyles.body, flex: 1, paddingVertical: 0 },
  chip: {
    ...textStyles.subheadlineEmphasized,
    paddingHorizontal: 10,
    paddingVertical: 3,
    borderRadius: radius.chip,
    overflow: 'hidden',
  },
  cancel: { ...textStyles.body, paddingVertical: spacing.s },
  backRow: {
    flexDirection: 'row',
    alignItems: 'center',
    gap: spacing.s,
    marginHorizontal: spacing.l,
    paddingBottom: spacing.xs,
    marginBottom: spacing.xs,
    borderBottomWidth: StyleSheet.hairlineWidth,
  },
  back: { minHeight: 44, justifyContent: 'center' },
  backPill: {
    flexDirection: 'row',
    alignItems: 'center',
    gap: 2,
    height: 36,
    paddingLeft: spacing.s,
    paddingRight: spacing.m,
    borderRadius: 18,
    borderCurve: 'continuous',
  },
  backText: { ...textStyles.subheadline },
  choosing: { ...textStyles.subheadlineEmphasized, flex: 1 },
  // iPad's commands sit 8pt inside their panel, beneath 32pt group headers, in the list's type.
  list: { paddingHorizontal: pad ? spacing.s : spacing.m },
  section: {
    ...textStyles.footnote,
    fontWeight: '600',
    paddingTop: pad ? 10 : spacing.m,
    paddingBottom: spacing.xs,
    paddingHorizontal: pad ? spacing.m : spacing.s,
  },
  divider: { borderTopWidth: StyleSheet.hairlineWidth, marginTop: spacing.s },
  row: {
    flexDirection: 'row',
    alignItems: 'center',
    gap: spacing.m,
    minHeight: 44,
    paddingHorizontal: pad ? spacing.m : spacing.s,
    borderRadius: radius.control,
    borderCurve: 'continuous',
  },
  title: { ...(pad ? typography.ipadList.body : textStyles.body), flex: 1 },
  // A command that cannot run keeps its name legible but recedes behind its reason.
  dimmed: { opacity: 0.35 },
  detail: { ...textStyles.footnote },
  empty: { ...textStyles.subheadline, padding: spacing.l },
  // 36pt as the iPad frames draw the command input, taller rather than cutting its label with larger
  // text; its hit slop keeps a 44pt touch target.
  pill: {
    flexDirection: 'row',
    alignItems: 'center',
    gap: spacing.s,
    minHeight: 36,
    paddingHorizontal: spacing.m,
    borderRadius: 18,
    borderCurve: 'continuous',
  },
  pillText: { ...typography.ipadList.body },
  // The compact window's inputs end in the ⌘K key cap 8pt from their trailing edge, the label
  // taking the room between.
  shortcutPill: { paddingEnd: spacing.s },
  shortcutText: { flex: 1 },
  shortcut: {
    ...textStyles.caption1Emphasized,
    paddingHorizontal: 6,
    paddingVertical: 2,
    borderRadius: 5,
    borderCurve: 'continuous',
    overflow: 'hidden',
  },
  // Matches the reader's header and the composer's top bar, where the input otherwise sits.
  commandRow: {
    width: '100%',
    maxWidth: 760,
    alignSelf: 'center',
    alignItems: 'flex-end',
    paddingHorizontal: spacing.xl,
    paddingTop: spacing.xl,
  },
  // The iPhone Inbox frames' Command Hint: the list's first item, on the quiet fill.
  hint: {
    flexDirection: 'row',
    alignItems: 'center',
    gap: spacing.m,
    marginHorizontal: spacing.l,
    marginBottom: spacing.l,
    paddingLeft: spacing.l,
    paddingRight: spacing.s,
    paddingVertical: spacing.m,
    borderRadius: radius.card,
    borderCurve: 'continuous',
  },
  hintText: { flex: 1, gap: 2 },
  // At accessibility text sizes the symbol, text and Dismiss stack, giving the text the full width.
  hintStacked: { flexDirection: 'column', alignItems: 'flex-start' },
  hintTextStacked: { flex: 0, alignSelf: 'stretch' },
  dismissStacked: { alignSelf: 'flex-end' },
  hintTitle: { ...textStyles.subheadlineEmphasized },
  hintDetail: { ...textStyles.footnote },
  dismiss: {
    width: 44,
    height: 44,
    borderRadius: 22,
    alignItems: 'center',
    justifyContent: 'center',
  },
});

// Adds to `shown`, which keeps the order items were shown in, until the returned function is called.
function shower<T>(shown: Set<T>) {
  return (item: T) => {
    shown.add(item);
    return () => {
      shown.delete(item);
    };
  };
}

// The offered command whose choices `choice` names, while it offers them.
const choicesOf = (offered: readonly Command[], choice: string | undefined) =>
  choice === undefined
    ? undefined
    : offered.find(
        ({ id, disabled, choices }) =>
          id === choice && disabled === undefined && choices !== undefined,
      );

// Command-K opens the palette as the visible command input or the header swipe does: the
// sheet's while one of the `sheets` shows over the window, else beneath the latest of the
// `inputs`. A palette shown later in the window's key scope takes the key first. With a `choice`,
// it opens at that command's choices, only while the palette offers them.
function useCommandKey(
  {
    registry,
    open,
    opened,
  }: {
    readonly registry: CommandRegistry;
    readonly open: (from?: Anchor, sheet?: boolean, choosing?: Command) => void;
    readonly opened: unknown;
  },
  sheets: { readonly current: number },
  inputs: ReadonlySet<(open: (from?: Anchor) => void) => void>,
) {
  const keys = use(KeyScope);
  const key = useRef<(choice?: string) => void>(undefined);
  // A measurement opens the palette only if nothing has pressed, opened or closed it since: a late
  // one would otherwise reopen it over the query typed since, or after it was closed.
  const changes = useRef(0);
  const seen = useRef(opened);
  useLayoutEffect(() => {
    if (seen.current !== opened) {
      seen.current = opened;
      changes.current += 1;
    }
    key.current = (choice) => {
      const choosing = choicesOf(registry.getSnapshot(), choice);
      if (choice !== undefined && choosing === undefined) {
        return;
      }
      const place = [...inputs].at(-1);
      if (sheets.current > 0 || place === undefined) {
        open(undefined, sheets.current > 0, choosing);
        return;
      }
      changes.current += 1;
      const press = changes.current;
      place((from) => {
        if (press === changes.current) {
          open(from, false, choosing);
        }
      });
    };
  });
  useEffect(
    () =>
      keys === null
        ? undefined
        : shower(keys)((choice) => {
            key.current?.(choice);
          }),
    [keys],
  );
  return useCallback(
    (choice?: string) => {
      const latest = keys === null ? undefined : [...keys].at(-1);
      (latest ?? key.current)?.(choice);
    },
    [keys],
  );
}

// Mounts the palette over its children; every window or root layout has one.
// fallow-ignore-next-line complexity -- V's start at Move to…'s choices adds a state and the context's choose, no branch; the Inbox and palette suites open it each way.
export function CommandPaletteProvider({
  children,
}: {
  readonly children: ReactNode;
}) {
  const registry = useMemo(() => createCommandRegistry(), []);
  const { t } = useLocalization();
  const [opened, setOpened] = useState<readonly Command[]>();
  // The command whose choices the palette opened at, as V opens Move to…'s.
  const [startChoosing, setStartChoosing] = useState<Command>();
  const [anchor, setAnchor] = useState<Anchor>();
  // The palette drops in from the top and fades away; it keeps the last commands while it leaves,
  // and each opening starts afresh.
  const motion = useMenuMotion(opened !== undefined, 'drop');
  const [shown, setShown] = useState(opened);
  const [openings, setOpenings] = useState(0);
  // Opened from a system sheet, which covers the window: the sheet shows the palette itself.
  const [inSheet, setInSheet] = useState(false);
  // The system sheets with a palette of their own now showing over the window.
  const sheets = useRef(0);
  const showSheet = useMemo(
    () => () => {
      sheets.current += 1;
      return () => {
        sheets.current -= 1;
      };
    },
    [],
  );
  // The visible iPad command inputs, in the order they were shown.
  const inputs = useMemo(
    () => new Set<(open: (from?: Anchor) => void) => void>(),
    [],
  );
  const showInput = useMemo(() => shower(inputs), [inputs]);
  if (opened !== undefined && opened !== shown) {
    setShown(opened);
  }
  // The control focused when the palette opened, which closing hands focus back to.
  const previous = useRef<ReturnType<
    typeof TextInput.State.currentlyFocusedInput
  > | null>(null);
  useEffect(() => {
    if (!pad) {
      void hint.load();
    }
  }, []);
  const value = useMemo(
    () => ({
      registry,
      opened,
      anchor,
      open: (from?: Anchor, sheet = false, choosing?: Command) => {
        // A sheet's input takes over a window palette left open beneath the sheet.
        if (opened !== undefined && (!sheet || inSheet)) {
          return;
        }
        setStartChoosing(choosing);
        setAnchor(from);
        setInSheet(sheet);
        void hint.dismiss();
        previous.current = TextInput.State.currentlyFocusedInput();
        const placeholders = expectedCommands(t, {
          disabled: t('commands.selectConversation'),
        });
        const commands = mergeCommands([
          ...placeholders,
          ...registry.getSnapshot(),
        ]);
        setOpened(orderCommands(commands));
        setOpenings((count) => count + 1);
      },
      close: () => {
        setOpened(undefined);
        previous.current?.focus();
        previous.current = null;
      },
      showSheet,
      showInput,
    }),
    [registry, opened, anchor, inSheet, t, showSheet, showInput],
  );
  const paletteKey = useCommandKey(value, sheets, inputs);
  const provided = useMemo(
    () => ({ ...value, choose: paletteKey }),
    [value, paletteKey],
  );
  const palette =
    motion.shown && shown !== undefined ? (
      <Palette
        key={openings}
        anchor={pad ? anchor : undefined}
        motion={motion}
        open={opened !== undefined}
        opened={shown}
        startChoosing={startChoosing}
      />
    ) : null;
  return (
    <PaletteContext value={provided}>
      <SheetPaletteContext value={inSheet ? palette : null}>
        <ArrowKeys
          style={styles.fill}
          contentStyle={styles.fill}
          onPalette={paletteKey}>
          {children}
          {inSheet ? null : palette}
        </ArrowKeys>
      </SheetPaletteContext>
    </PaletteContext>
  );
}

// The palette opened from inside a system sheet, shown over the sheet's content as on iPhone; the
// window's palette lies beneath the sheet. A sheet swiped away closes the palette it showed. While
// the sheet shows, Command-K opens this palette, also from a field among `children`, the sheet's
// content.
export function SheetPalette({
  leave,
  children,
}: {
  readonly leave: () => Promise<boolean>;
  readonly children: ReactNode;
}) {
  const palette = use(SheetPaletteContext);
  const { close, open } = useCommandPalette();
  const { showSheet } = use(PaletteContext);
  useEffect(() => showSheet(), [showSheet]);
  const closeShown = useEffectEvent(() => {
    if (palette !== null) {
      close();
    }
  });
  useEffect(
    () => () => {
      closeShown();
    },
    [],
  );
  return (
    <ArrowKeys
      style={styles.fill}
      contentStyle={styles.fill}
      onPalette={() => {
        open(undefined, true);
      }}>
      {children}
      <SheetLeaveContext value={leave}>{palette}</SheetLeaveContext>
    </ArrowKeys>
  );
}

// Closes the palette a system sheet shows, so the question its composer asks about changes is not
// covered. A window's palette stays.
export function useCloseSheetPalette() {
  const { close } = useCommandPalette();
  const sheet = use(SheetPaletteContext) !== null;
  // Read when the question shows, which may follow a palette opened after Close began.
  const shown = useRef(sheet);
  useLayoutEffect(() => {
    shown.current = sheet;
  });
  return () => {
    if (shown.current) {
      close();
    }
  };
}

// The palette's frame: on iPad a popover beneath the command input that opened it, its field in
// the input's place and no dimming behind it; otherwise a sheet attached to the top over a scrim.
function paletteFrame(
  anchor: Anchor | undefined,
  {
    insets,
    colors,
    window,
    sheet,
  }: Readonly<{
    insets: ReturnType<typeof useSafeAreaInsets>;
    colors: ReturnType<typeof usePalette>;
    window: Readonly<{ width: number; height: number }>;
    // Opened inside a system sheet, which starts beneath the window's controls.
    sheet: boolean;
  }>,
) {
  if (anchor === undefined) {
    return {
      scrim,
      body: [
        styles.sheet,
        {
          // The sheet floats over the screens, so it clears the status bar itself, and on iPad
          // the window's controls.
          paddingTop:
            pad && !sheet
              ? Math.max(insets.top, windowControlsRow)
              : insets.top,
          paddingLeft: insets.left,
          paddingRight: insets.right,
          backgroundColor: colors.surfaceContent,
          boxShadow: colors.menuShadow,
        },
      ],
      inputRow: styles.inputRow,
      field: [styles.field, { backgroundColor: colors.fillQuiet }],
      input: styles.input,
      // Sized by its commands up to the sheet's cap; `flex: 1` would collapse it in the
      // content-sized sheet (#1841).
      panel: styles.sheetPanel,
    };
  }
  return {
    scrim: 'transparent',
    body: [
      styles.popover,
      {
        left: anchor.x,
        top: anchor.y,
        width: Math.min(
          popoverWidth(window.width),
          window.width - anchor.x - spacing.l,
        ),
        maxHeight: window.height - anchor.y - spacing.l,
      },
    ],
    // The frames fill the popover and its field with the glass panel's colour.
    inputRow: [
      styles.inputRow,
      styles.anchoredInput,
      styles.focusRing,
      {
        width: anchor.width,
        backgroundColor: colors.surfacePanel,
        borderColor: colors.focusRing,
        boxShadow: colors.smallGlassShadow,
      },
    ],
    field: [styles.field, styles.anchoredField],
    input: [styles.input, styles.anchoredQuery],
    // The commands over the frames' glass, which PanelGlass lays beneath them.
    panel: [styles.popoverPanel, { boxShadow: colors.menuGlassShadow }],
  };
}

const scrolling = {
  // The sheet can reach below the software keyboard; the commands it covers scroll above it.
  automaticallyAdjustKeyboardInsets: true,
  contentContainerStyle: styles.list,
  keyboardShouldPersistTaps: 'handled',
} as const;
const choiceKey = ({ id }: CommandChoice) => id;

// Records where a command or choice row sits in its list, so Up and Down can scroll it into view.
const PlaceContext = createContext<
  (id: string) => (event: LayoutChangeEvent) => void
>(() => () => undefined);

// Up and Down move the highlight through the enabled rows, which Return runs or chooses, and
// scroll it into view, as on the Mac. `restart`, for a new query, the picker or the way back,
// highlights the first enabled row at the top of the list again.
function useHighlight(
  listed: readonly Command[],
  choices: readonly CommandChoice[] | undefined,
) {
  const [highlighted, setHighlighted] = useState(0);
  // The query keeps focus, so the list scrolls its highlighted row into view itself: each row's
  // place in the list, and the list's visible part.
  const commands = useRef<ScrollViewInstance>(null);
  const folders = useRef<FlatList<CommandChoice>>(null);
  const places = useRef(new Map<string, LayoutRectangle>());
  const visible = useRef({ offset: 0, height: 0 });
  const rows: ReadonlyArray<Command | CommandChoice> = choices ?? listed;
  const enabled = rows.flatMap((item, index) =>
    item.disabled === undefined ? [{ item, index }] : [],
  );
  const current = Math.min(highlighted, enabled.length - 1);
  // The scroll event arrives later, so a quickly repeated key already sees the new offset.
  const scroll = (y: number) => {
    commands.current?.scrollTo({ y, animated: false });
    folders.current?.scrollToOffset({ offset: y, animated: false });
    visible.current.offset = y;
  };
  // The first enabled row shows the top of the list, as on opening: its header and any
  // unavailable rows above it, when the row fits there. Another row scrolls into view when it lies
  // outside the visible part.
  const highlight = (index: number) => {
    setHighlighted(index);
    const row = places.current.get(enabled[index]?.item.id ?? '');
    const { offset, height } = visible.current;
    if (index === 0 && (row?.y ?? 0) + (row?.height ?? 0) <= height) {
      scroll(0);
    } else if (row !== undefined && row.y < offset) {
      scroll(row.y);
    } else if (row !== undefined && row.y + row.height > offset + height) {
      scroll(row.y + row.height - height);
    }
  };
  const selected = enabled[current];
  return {
    highlighted: selected?.index,
    // Runs the highlighted command, or chooses the highlighted choice.
    enter: (
      run: (command: Command) => void,
      choose: (choice: CommandChoice) => void,
    ) => {
      if (selected === undefined) {
        return;
      }
      if ('section' in selected.item) {
        run(selected.item);
      } else {
        choose(selected.item);
      }
    },
    restart: () => {
      setHighlighted(0);
      scroll(0);
    },
    commands,
    folders,
    arrow: (key: string) => {
      highlight(
        key === 'ArrowDown'
          ? Math.min(current + 1, enabled.length - 1)
          : Math.max(current - 1, 0),
      );
    },
    place: (id: string) => (event: LayoutChangeEvent) => {
      places.current.set(id, event.nativeEvent.layout);
    },
    scrolling: {
      ...scrolling,
      onLayout: (event: LayoutChangeEvent) => {
        visible.current.height = event.nativeEvent.layout.height;
      },
      onScroll: (event: NativeSyntheticEvent<NativeScrollEvent>) => {
        visible.current.offset = event.nativeEvent.contentOffset.y;
      },
      scrollEventThrottle: 16,
    },
  };
}

// A choice's cell in its list, which places the choice: the row inside sits at the cell's origin.
function ChoiceCell({
  item,
  onLayout,
  onFocusCapture,
  style,
  children,
}: {
  readonly item: CommandChoice;
  readonly onLayout?: ((event: LayoutChangeEvent) => void) | undefined;
  readonly onFocusCapture?: ViewProps['onFocusCapture'];
  readonly style: StyleProp<ViewStyle> | undefined;
  readonly children: ReactNode;
}) {
  const place = use(PlaceContext);
  return (
    <View
      onFocusCapture={onFocusCapture}
      onLayout={(event) => {
        onLayout?.(event);
        place(item.id)(event);
      }}
      style={style}>
      {children}
    </View>
  );
}

// A palette control as the system button, with its content as the label (#3149). A text size
// changed while the palette is open keeps the hosted label's old size; a fresh host measures it again.
function PaletteButton({
  label,
  onPress,
  children,
}: {
  readonly label: string;
  readonly onPress: () => void;
  readonly children: ReactNode;
}) {
  const { fontScale } = useWindowDimensions();
  return (
    <Host
      key={fontScale}
      matchContents>
      <SwiftUIButton
        onPress={onPress}
        modifiers={[buttonStyle('plain'), spokenLabel(label)]}>
        <RNHostView matchContents>
          <View accessibilityElementsHidden>{children}</View>
        </RNHostView>
      </SwiftUIButton>
    </Host>
  );
}

// The open palette: a sheet attached to the top with the query focused and matching commands
// beneath, or the choices of the command being completed. Closed, it stops taking input at once
// while it fades away.
function Palette({
  anchor,
  opened,
  open,
  motion,
  startChoosing,
}: {
  readonly anchor: Anchor | undefined;
  readonly opened: readonly Command[];
  readonly open: boolean;
  readonly motion: ReturnType<typeof useMenuMotion>;
  // The command whose choices it opens at, instead of the commands.
  readonly startChoosing: Command | undefined;
}) {
  const { registry, close } = use(PaletteContext);
  const colors = usePalette();
  const insets = useSafeAreaInsets();
  const window = useWindowDimensions();
  // A sheet covers the window its commands act on, so they first leave the composer, as the
  // sheet's swipe does: a Draft with changes asks Save Draft or Delete Draft.
  const leave = use(SheetLeaveContext);
  const frame = paletteFrame(anchor, {
    insets,
    colors,
    window,
    sheet: leave !== undefined,
  });
  const { t } = useLocalization();
  const [query, setQuery] = useState('');
  const [choosing, setChoosing] = useState(startChoosing);
  const [choiceQuery, setChoiceQuery] = useState('');
  // Commands whose message disappeared after the palette opened.
  const [gone, setGone] = useState<readonly string[]>([]);
  const [panel, setPanel] = useState<LayoutRectangle>();
  const input = useRef<TextInputInstance>(null);
  // Closing hands the keyboard back unless another control already took focus.
  useEffect(() => {
    if (!open) {
      input.current?.blur();
    }
  }, [open]);
  const live = useSyncExternalStore(registry.subscribe, registry.getSnapshot);
  // `offered` finds the command again when it runs, since the registry may change while leaving.
  const perform = (offered: () => (() => unknown) | undefined) => {
    close();
    if (leave === undefined) {
      void offered()?.();
      return;
    }
    void (async () => {
      if (await leave()) {
        await offered()?.();
      }
    })();
  };
  const vanished = (command: Command): Command =>
    gone.includes(command.id)
      ? { ...command, disabled: t('commands.gone') }
      : command;
  const listed = matchCommands(query, opened.map(vanished));
  const choices =
    choosing?.choices === undefined
      ? undefined
      : matchCommands(choiceQuery, choosing.choices);
  const {
    highlighted,
    enter,
    restart,
    commands,
    folders,
    arrow,
    place,
    scrolling: listScrolling,
  } = useHighlight(listed, choices);
  const back = () => {
    setChoosing(undefined);
    restart();
  };
  // Closing hands focus back first, so a command that focuses a control keeps that focus.
  const run = (command: Command) => {
    const found = offeredCommand(live, command);
    if (found === undefined) {
      setGone([...gone, command.id]);
      return;
    }
    if (found.choices !== undefined) {
      restart();
      setChoosing(found);
      setChoiceQuery('');
      return;
    }
    perform(() => offeredCommand(registry.getSnapshot(), found)?.run);
  };
  const choose = (choice: CommandChoice) => {
    const found =
      choosing === undefined ? undefined : offeredCommand(live, choosing);
    const option = found?.choices?.find(({ id }) => id === choice.id);
    if (
      found === undefined ||
      option === undefined ||
      option.disabled !== undefined
    ) {
      if (choosing !== undefined) {
        setGone([...gone, choosing.id]);
      }
      back();
      return;
    }
    perform(
      () =>
        offeredCommand(registry.getSnapshot(), found)?.choices?.find(
          ({ id, disabled }) => id === option.id && disabled === undefined,
        )?.run,
    );
  };
  const subject = opened.find(({ target }) => target !== undefined)?.target
    ?.subject;
  const submit = () => {
    if (open) {
      enter(run, choose);
    }
  };
  const escape = () => {
    if (choosing === undefined) {
      close();
    } else {
      back();
    }
  };
  const prompt =
    choosing === undefined
      ? t('commands.placeholder')
      : t('commands.chooseFolder');
  const empty = (
    <Text style={[styles.empty, { color: colors.textSecondary }]}>
      {t('commands.empty')}
    </Text>
  );
  return (
    <Animated.View
      // Assistive controls stay within the palette while it is open.
      accessibilityElementsHidden={!open}
      accessibilityViewIsModal={open}
      pointerEvents={open ? 'auto' : 'none'}
      style={[StyleSheet.absoluteFill, styles.layer, motion.backdropStyle]}
      testID="command-palette">
      {/* A hardware Escape, or Command-period, leaves the picker, as Back does, or closes the
          palette, and Up and Down move the highlight, as on the Mac. */}
      <ArrowKeys
        style={StyleSheet.absoluteFill}
        contentStyle={StyleSheet.absoluteFill}
        enabled={open}
        onArrow={arrow}
        onEscape={open ? escape : undefined}>
        <Pressable
          accessibilityLabel={t('commands.close')}
          accessibilityRole="button"
          onPress={close}
          style={[StyleSheet.absoluteFill, { backgroundColor: frame.scrim }]}
        />
        <PanelGlass
          anchor={anchor}
          motion={motion}
          panel={panel}
        />
        <Animated.View
          style={[{ transform: motion.style.transform }, frame.body]}>
          <View style={frame.inputRow}>
            <View style={frame.field}>
              <SFSymbol
                name="command"
                color={colors.textSecondary}
              />
              {choosing === undefined ? null : (
                <Text
                  style={[
                    styles.chip,
                    {
                      backgroundColor: colors.accentFill,
                      color: colors.accentOnFill,
                    },
                  ]}>
                  {choosing.chip ?? choosing.title}
                </Text>
              )}
              <TextInput
                accessibilityLabel={prompt}
                autoCapitalize="none"
                autoCorrect={false}
                editable={open}
                key={choosing === undefined ? 'commands' : 'choices'}
                onChangeText={(text) => {
                  restart();
                  (choosing === undefined ? setQuery : setChoiceQuery)(text);
                }}
                // The input receives focus as soon as the palette, or its picker, appears.
                onLayout={() => {
                  input.current?.focus();
                }}
                onSubmitEditing={submit}
                placeholder={prompt}
                placeholderTextColor={colors.textSecondary}
                ref={input}
                returnKeyType="go"
                // Return with nothing to run keeps the query focused, and with it Escape.
                submitBehavior="submit"
                style={[frame.input, { color: colors.textPrimary }]}
                value={choosing === undefined ? query : choiceQuery}
              />
              {anchor === undefined ? null : (
                <View style={styles.escape}>
                  <PaletteButton
                    label={t('common.cancel')}
                    onPress={close}>
                    <View style={styles.escapeTarget}>
                      <Text
                        maxFontSizeMultiplier={keyCapScale}
                        style={[
                          styles.keyCap,
                          {
                            backgroundColor: colors.fillQuiet,
                            color: colors.textSecondary,
                          },
                        ]}>
                        {t('commands.escape')}
                      </Text>
                    </View>
                  </PaletteButton>
                </View>
              )}
            </View>
            {anchor === undefined ? (
              <PaletteButton
                label={t('common.cancel')}
                onPress={close}>
                <Text style={[styles.cancel, { color: colors.accentInk }]}>
                  {t('common.cancel')}
                </Text>
              </PaletteButton>
            ) : null}
          </View>
          {choosing === undefined ? null : (
            <View
              style={[styles.backRow, { borderBottomColor: colors.separator }]}>
              <PaletteButton
                label={t('commands.backLabel')}
                onPress={back}>
                <View style={styles.back}>
                  <View
                    style={[
                      styles.backPill,
                      { backgroundColor: colors.fillQuiet },
                    ]}>
                    <SFSymbol
                      name="chevron.left"
                      color={colors.textPrimary}
                      size={14}
                    />
                    <Text
                      style={[styles.backText, { color: colors.textPrimary }]}>
                      {t('commands.back')}
                    </Text>
                  </View>
                </View>
              </PaletteButton>
              <Text style={[styles.choosing, { color: colors.textPrimary }]}>
                {choosing.choosing ?? choosing.title}
              </Text>
            </View>
          )}
          <View
            onLayout={(event) => {
              setPanel(event.nativeEvent.layout);
            }}
            style={frame.panel}>
            <PlaceContext value={place}>
              {choices === undefined ? (
                <ScrollView
                  {...listScrolling}
                  ref={commands}>
                  <CommandList
                    commands={listed}
                    highlighted={highlighted}
                    onRun={run}
                    subject={subject}
                  />
                  {listed.length === 0 ? empty : null}
                </ScrollView>
              ) : (
                <ChoiceList
                  choices={choices}
                  empty={empty}
                  highlighted={highlighted}
                  onChoose={choose}
                  ref={folders}
                  scrolling={listScrolling}
                />
              )}
            </PlaceContext>
          </View>
        </Animated.View>
      </ArrowKeys>
    </Animated.View>
  );
}

// The iPad popover's glass beneath its commands. UIKit leaves glass inside the popover's own views
// clear, so it is drawn beside them at the panel's frame and moves with them.
function PanelGlass({
  anchor,
  panel,
  motion,
}: {
  readonly anchor: Anchor | undefined;
  readonly panel: LayoutRectangle | undefined;
  readonly motion: ReturnType<typeof useMenuMotion>;
}) {
  if (anchor === undefined || panel === undefined) {
    return null;
  }
  return (
    <Animated.View
      pointerEvents="none"
      style={{
        position: 'absolute',
        left: anchor.x + panel.x,
        top: anchor.y + panel.y,
        width: panel.width,
        height: panel.height,
        transform: motion.style.transform,
      }}>
      <Glass cornerRadius={radius.window} />
    </Animated.View>
  );
}

// The choices of the command being completed, the one Return chooses highlighted. A folder choice
// mounts only the rows near its visible part, as an account can have hundreds of folders and each
// row hosts a system button: the first 20 fill the sheet or popover with 44pt rows, and scrolling
// mounts those within two screens of the visible ones.
function ChoiceList({
  choices,
  empty,
  highlighted,
  onChoose,
  ref,
  scrolling: listScrolling,
}: {
  readonly choices: readonly CommandChoice[];
  readonly empty: ReactElement;
  readonly highlighted: number | undefined;
  readonly onChoose: (choice: CommandChoice) => void;
  readonly ref: Ref<FlatList<CommandChoice>>;
  readonly scrolling: Partial<ScrollViewProps>;
}) {
  return (
    <FlatList
      {...listScrolling}
      CellRendererComponent={ChoiceCell}
      data={choices}
      initialNumToRender={20}
      keyExtractor={choiceKey}
      ListEmptyComponent={empty}
      ref={ref}
      renderItem={({ item: choice, index }) => (
        <CommandRow
          detail={choice.disabled}
          disabled={choice.disabled !== undefined}
          highlighted={index === highlighted}
          icon={choice.icon ?? 'folder'}
          onPress={() => {
            onChoose(choice);
          }}
          title={choice.title}
        />
      )}
      windowSize={5}
    />
  );
}

// The matching commands under their section headers, the one Return runs highlighted.
function CommandList({
  commands,
  highlighted,
  onRun,
  subject,
}: {
  readonly commands: readonly Command[];
  readonly highlighted: number | undefined;
  readonly onRun: (command: Command) => void;
  readonly subject: string | undefined;
}) {
  const colors = usePalette();
  const { t } = useLocalization();
  const place = use(PlaceContext);
  return commands.map((command, index) => {
    const first =
      index === 0 || commands[index - 1]?.section !== command.section;
    return (
      <View
        key={command.id}
        onLayout={place(command.id)}>
        {first ? (
          <Text
            accessibilityRole="header"
            style={[
              styles.section,
              index === 0
                ? null
                : [styles.divider, { borderTopColor: colors.separator }],
              { color: colors.textSecondary },
            ]}>
            {sectionTitle(t, command.section, subject)}
          </Text>
        ) : null}
        <CommandRow
          detail={command.disabled}
          disabled={command.disabled !== undefined}
          highlighted={index === highlighted}
          icon={command.icon}
          more={command.choices !== undefined}
          onPress={() => {
            onRun(command);
          }}
          title={command.title}
        />
      </View>
    );
  });
}

// A command, highlighted in the accent fill while Return would run it: the system button, with the
// row as its label. An unavailable command is the row alone, dimmed, as the Move picker's
// unavailable folders are (#3209).
function CommandRow({
  icon,
  title,
  detail,
  disabled,
  highlighted = false,
  more = false,
  onPress,
}: {
  readonly icon: string;
  readonly title: string;
  readonly detail: string | undefined;
  readonly disabled: boolean;
  readonly highlighted?: boolean;
  readonly more?: boolean;
  readonly onPress: () => void;
}) {
  const colors = usePalette();
  // A text size changed while the palette is open keeps a hosted row's old height; a fresh host
  // measures the row again.
  const { fontScale } = useWindowDimensions();
  const label = detail === undefined ? title : `${title}. ${detail}`;
  const dimmed = disabled ? styles.dimmed : null;
  const ink = highlighted ? colors.accentOnFill : colors.textPrimary;
  const secondaryInk = highlighted ? colors.accentOnFill : colors.textSecondary;
  const row = [
    styles.row,
    highlighted && { backgroundColor: colors.accentFill },
  ];
  const content = (
    <>
      <View style={dimmed}>
        <SFSymbol
          name={icon}
          color={ink}
        />
      </View>
      <Text
        numberOfLines={1}
        style={[styles.title, dimmed, { color: ink }]}>
        {title}
      </Text>
      {detail === undefined ? null : (
        <Text style={[styles.detail, { color: secondaryInk }]}>{detail}</Text>
      )}
      {more ? (
        <SFSymbol
          name="chevron.right"
          color={secondaryInk}
          size={12}
        />
      ) : null}
    </>
  );
  if (disabled) {
    return (
      <View
        accessible
        accessibilityLabel={label}
        accessibilityRole="button"
        accessibilityState={{ disabled }}
        style={row}>
        {content}
      </View>
    );
  }
  return (
    <Host
      key={fontScale}
      matchContents={{ vertical: true }}>
      <SwiftUIButton
        onPress={onPress}
        modifiers={[buttonStyle('plain'), spokenLabel(label)]}>
        <RNHostView
          boundedByHost
          matchContents={{ vertical: true }}>
          <View
            accessibilityElementsHidden
            style={row}>
            {content}
          </View>
        </RNHostView>
      </SwiftUIButton>
    </Host>
  );
}

// Inside a system sheet, which owns the downward swipe, headers offer no palette, as the app's
// other sheets do not.
export const InSheet = createContext(false);

// The visible command input of iPad layouts; iPhone opens the palette by gesture alone. A sheet's
// header offers none: a compact iPad window's composer sheet shows its own on the From row, as the
// command symbol and the ⌘K key cap.
export function CommandInput({
  style,
  sheet = false,
  bar = false,
}: {
  readonly style?: StyleProp<ViewStyle>;
  // The sheet's own input, shown only inside a sheet.
  readonly sheet?: boolean;
  // The navigation bar's input, which UIKit moves out of React's layout, so it cannot be measured.
  readonly bar?: boolean;
}) {
  const { open } = useCommandPalette();
  const { showInput } = use(PaletteContext);
  const colors = usePalette();
  const { t } = useLocalization();
  const input = useRef<ViewInstance>(null);
  // Measured as the press begins, so the popover opens beneath the input wherever it has moved.
  const frame = useRef<Anchor>(undefined);
  const shown = pad && use(InSheet) === sheet;
  // The approved frames draw the ⌘K key cap only on a compact window's inputs: the reader's
  // navigation bar and the composer sheet's From row.
  const shortcut = sheet || bar;
  // Command-K opens the palette where a tap on this input would; a sheet's palette takes the key
  // inside its sheet.
  useEffect(() => {
    if (!shown || sheet) {
      return undefined;
    }
    return showInput((from) => {
      const view = input.current;
      if (bar || view === null) {
        from();
        return;
      }
      // An input its column hides, such as the Inbox's behind iPad's Mailboxes at accessibility
      // sizes, measures no width: the palette then attaches to the top.
      view.measureInWindow((x, y, width) => {
        from(width > 0 ? { x, y, width } : undefined);
      });
    });
  }, [shown, sheet, bar, showInput]);
  if (!shown) {
    return null;
  }
  return (
    <Pressable
      ref={input}
      accessibilityLabel={t('commands.openPalette')}
      accessibilityRole="button"
      hitSlop={4}
      onPressIn={() => {
        input.current?.measureInWindow((x, y, width) => {
          frame.current = { x, y, width };
        });
      }}
      onPress={() => {
        // From a sheet or a compact window's navigation bar the palette is attached to the top, as
        // on iPhone.
        open(sheet || bar ? undefined : frame.current, sheet);
      }}
      style={[
        styles.pill,
        shortcut && styles.shortcutPill,
        style,
        { boxShadow: colors.smallGlassShadow },
      ]}>
      <Glass cornerRadius={18} />
      <SFSymbol
        name="command"
        color={colors.textSecondary}
      />
      {sheet ? null : <InputLabel shortcut={shortcut} />}
      {shortcut ? <KeyCap /> : null}
    </Pressable>
  );
}

const shortcutLabel = { numberOfLines: 1, maxFontSizeMultiplier: keyCapScale };

// The input's label; the navigation bar's fixed height keeps it on one line beside the key cap, and
// no taller.
function InputLabel({ shortcut }: { readonly shortcut: boolean }) {
  const colors = usePalette();
  const { t } = useLocalization();
  return (
    <Text
      {...(shortcut && shortcutLabel)}
      style={[
        styles.pillText,
        shortcut && styles.shortcutText,
        { color: colors.textSecondary },
      ]}>
      {t('commands.open')}
    </Text>
  );
}

function KeyCap() {
  const colors = usePalette();
  const { t } = useLocalization();
  return (
    <Text
      maxFontSizeMultiplier={keyCapScale}
      style={[
        styles.shortcut,
        { backgroundColor: colors.fillQuiet, color: colors.textSecondary },
      ]}>
      {t('commands.shortcut')}
    </Text>
  );
}

// The iPad command input on its own row at the top of a screen state that has no header of its
// own, such as a reader or composer that is loading or cannot open; nothing on iPhone.
export function CommandInputRow() {
  if (!pad) {
    return null;
  }
  return (
    <View style={styles.commandRow}>
      <CommandInput />
    </View>
  );
}

const swipe = 24;

// Opens the palette from a header. `swipe` goes on the header's whole area: a downward swipe
// starting on it opens the palette, while swipes that start in the content below scroll it as
// usual. `action` goes on the header's accessible element, where assistive controls find the
// Open Command Palette action.
export function usePaletteHeader(): Readonly<{
  swipe: ViewProps;
  action: Pick<ViewProps, 'accessibilityActions' | 'onAccessibilityAction'>;
}> {
  const { open } = useCommandPalette();
  const { t } = useLocalization();
  const sheet = use(InSheet);
  const start = useRef<{ x: number; y: number } | undefined>(undefined);
  if (sheet) {
    return { swipe: {}, action: {} };
  }
  const moved = ({ nativeEvent }: GestureResponderEvent) => {
    const from = start.current;
    if (from === undefined) {
      return false;
    }
    const dx = Math.abs(nativeEvent.pageX - from.x);
    const dy = nativeEvent.pageY - from.y;
    return dy >= swipe && dy > dx;
  };
  return {
    swipe: {
      onTouchStart: ({ nativeEvent }) => {
        start.current = { x: nativeEvent.pageX, y: nativeEvent.pageY };
      },
      onMoveShouldSetResponder: moved,
      onResponderGrant: () => {
        start.current = undefined;
        open();
      },
    },
    action: {
      accessibilityActions: [
        { name: 'openCommandPalette', label: t('commands.openPalette') },
      ],
      onAccessibilityAction: ({ nativeEvent }) => {
        if (nativeEvent.actionName === 'openCommandPalette') {
          open();
        }
      },
    },
  };
}

// The one-time explanation of the header swipe on iPhone, kept until dismissed or the palette
// first opens.
export function PaletteHint() {
  const due = useSyncExternalStore(hint.subscribe, hint.getSnapshot);
  const colors = usePalette();
  const large = useLargeText();
  const { t } = useLocalization();
  if (!due) {
    return null;
  }
  return (
    // A text size change keeps the large-text values on the mounted views, so the text overflowed
    // and Dismiss left the screen (#3263); each layout mounts its own.
    <View
      key={large ? 'stacked' : 'row'}
      style={[
        styles.hint,
        large && styles.hintStacked,
        { backgroundColor: colors.fillQuiet },
      ]}>
      <SFSymbol
        name="hand.draw"
        color={colors.accentInk}
        size={22}
      />
      {/* VoiceOver reads the title and detail as one element, then Dismiss. */}
      <View
        accessible
        accessibilityLabel={`${t('commands.hint')}, ${t('commands.hintDetail')}`}
        style={[styles.hintText, large && styles.hintTextStacked]}>
        <Text style={[styles.hintTitle, { color: colors.textPrimary }]}>
          {t('commands.hint')}
        </Text>
        <Text style={[styles.hintDetail, { color: colors.textSecondary }]}>
          {t('commands.hintDetail')}
        </Text>
      </View>
      <View style={large ? styles.dismissStacked : undefined}>
        <PaletteButton
          label={t('commands.dismissHint')}
          onPress={() => {
            void hint.dismiss();
          }}>
          <View style={[styles.dismiss, { backgroundColor: colors.fillQuiet }]}>
            <SFSymbol
              name="xmark"
              color={colors.textSecondary}
              size={14}
            />
          </View>
        </PaletteButton>
      </View>
    </View>
  );
}
