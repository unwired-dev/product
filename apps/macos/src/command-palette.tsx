import type {
  Command,
  CommandChoice,
  CommandId,
  CommandRegistry,
  CommandTarget,
} from '@private-email/mail-core/commands';
import type { ReactNode } from 'react';
import type {
  KeyEvent,
  LayoutChangeEvent,
  LayoutRectangle,
  NativeScrollEvent,
  NativeSyntheticEvent,
  TextInput as TextInputHandle,
  TurboModule,
} from 'react-native';

import {
  createCommandRegistry,
  expectedCommands,
  matchCommands,
  mergeCommands,
  offeredCommand,
  orderCommands,
  sectionTitle,
} from '@private-email/mail-core/commands';
import { messageCommands } from '@private-email/mail-core/context-menu';
import { radius, spacing } from '@private-email/mail-core/theme';
import {
  createContext,
  use,
  useCallback,
  useEffect,
  useLayoutEffect,
  useMemo,
  useRef,
  useState,
  useSyncExternalStore,
} from 'react';
import {
  FlatList,
  NativeEventEmitter,
  Pressable,
  ScrollView,
  StyleSheet,
  Text,
  TextInput,
  TurboModuleRegistry,
  View,
} from 'react-native';

import { AnimatedPanel, Glass, SFSymbol, useMenuMotion } from './design.tsx';
import { spokenKeys } from './keyboard-shortcuts.tsx';
import { Label } from './label.tsx';
import { useLocalization } from './localization.ts';
import { textStyles, usePalette } from './theme.ts';

// The menu items whose events name the window they were chosen in.
type MenuEvent =
  | 'refresh'
  | 'newMessage'
  | 'undo'
  | 'zoom'
  | 'moveSelection'
  | 'extendSelection'
  | 'clearSelection'
  | 'allInboxes'
  | 'search'
  | 'print'
  | 'sendDraft'
  | 'respond'
  | 'organize'
  | 'selectAll';

const PaletteContext = createContext<
  Readonly<{
    registry: CommandRegistry;
    // The AppKit window whose Commands… menu item opens this palette.
    identifier: string;
    // Whether a menu item was chosen for this window before it could run, once.
    takePending: (event: MenuEvent) => boolean;
  }>
>({
  registry: createCommandRegistry(),
  identifier: 'inbox-window-',
  takePending: () => false,
});

// Closes the open palette; undefined while it is closed.
const OutsideClickContext = createContext<
  Readonly<{
    close: (() => void) | undefined;
    setClose: (close: (() => void) | undefined) => void;
  }>
>({ close: undefined, setClose: () => undefined });

// The AppKit window this screen shows in, such as the Inbox window a sheet opens on.
export function useWindowIdentifier() {
  return use(PaletteContext).identifier;
}

// Closes the window's open palette; undefined while it is closed.
export function usePaletteClose() {
  return use(OutsideClickContext).close;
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

interface CommandMenu extends TurboModule {
  readonly addListener: (eventName: string) => void;
  readonly removeListeners: (count: number) => void;
  // The window's first responder, which can be an Inbox row or a button as well as a text field.
  readonly saveFocus: (window: string) => void;
  readonly restoreFocus: (window: string) => void;
  // A guarded window asks its JavaScript before Command-W, its close button or Quit closes it.
  readonly guardClose: (window: string, guarded: boolean) => void;
  readonly finishClose: (window: string, allowed: boolean) => void;
}

// The Commands… menu item, Command-K, names the key window it was chosen in.
const commandMenu = () =>
  TurboModuleRegistry.get<CommandMenu>('UnwiredCommands');

// The keys the palette's input handles itself; the rest edit the query as usual. React Native
// macOS reports Escape in a single-line input as a key press, never a key down.
const handledKeys = [
  { key: 'ArrowUp' },
  { key: 'ArrowDown' },
  { key: 'Escape' },
];

// The keys that run a command from the window, which its row shows while it can run, as the
// approved frames draw them. Only keys that work are listed: Help › Keyboard Shortcuts' and View's.
const shortcuts: Partial<Record<CommandId, readonly string[]>> = {
  send: ['⌘', '↩'],
  reply: ['R'],
  replyAll: ['⇧', 'R'],
  forward: ['F'],
  archive: ['E'],
  trash: ['⌫'],
  move: ['V'],
  pin: ['⇧', 'L'],
  unpin: ['⇧', 'L'],
  zoomIn: ['⌘', '+'],
  zoomOut: ['⌘', '−'],
  actualSize: ['⌘', '0'],
  compose: ['⌘', 'N'],
  search: ['⌘', 'F'],
};

// The Inbox window's input also keeps this size when only its symbol fits.
export const inputHeight = 36;
// The Figma Settings title row's Command Input.
const inputWidth = 268;
// A New Message window draws its toolbar row beneath the window controls, which end 88pt in.
const toolbarHeight = 52;
const toolbarInputHeight = 32;
// Fits the open query's placeholder beside its esc key; the title and From give way first.
const toolbarInputWidth = 192;
// Closed, it keeps its symbol and key cap and leaves the title the rest.
const compactToolbarInputWidth = 75;
const windowControlsWidth = 88;
const panelWidth = 460;
// Below this width the floating input shows only its symbol.
const compactInputWidth = 140;
// The Figma reader row's Command Input.
export const floatingInputWidth = 301;
// The focus ring sits 3pt outside the input.
const ringWidth = 3;

const styles = StyleSheet.create({
  // An account page's or the Settings window's input, at the trailing end of the window
  // controls' row and level with the page title.
  bar: {
    position: 'absolute',
    top: 0,
    right: 0,
    height: toolbarHeight + spacing.xs,
    flexDirection: 'row',
    alignItems: 'center',
    paddingHorizontal: spacing.l,
  },
  toolbar: {
    height: toolbarHeight,
    flexDirection: 'row',
    alignItems: 'center',
    gap: 10,
    paddingTop: spacing.m,
    paddingBottom: spacing.s,
    paddingLeft: windowControlsWidth + 10,
    paddingRight: spacing.l,
    borderBottomWidth: StyleSheet.hairlineWidth,
  },
  // In the reader's toolbar row, level with its glass groups.
  floating: { position: 'absolute', top: spacing.m, height: inputHeight },
  windowTitle: { ...textStyles.bodyEmphasized, width: 224, flexShrink: 1 },
  // Open, the title returns the width the query takes, so the panel beneath it stays in the window.
  openWindowTitle: { width: 120 },
  field: { width: inputWidth },
  toolbarField: { flex: 1, minWidth: toolbarInputWidth, maxWidth: inputWidth },
  compactToolbarField: { width: compactToolbarInputWidth },
  trailing: {
    flexDirection: 'row',
    alignItems: 'center',
    gap: 10,
    marginLeft: 'auto',
  },
  pill: {
    flexDirection: 'row',
    alignItems: 'center',
    gap: spacing.s,
    paddingLeft: spacing.m,
    paddingRight: spacing.s,
    borderCurve: 'continuous',
  },
  compactPill: { paddingLeft: 0, paddingRight: 0, justifyContent: 'center' },
  // Without its label, the key cap keeps to the trailing end.
  toolbarPill: { justifyContent: 'space-between' },
  focusRing: {
    position: 'absolute',
    top: -ringWidth,
    left: -ringWidth,
    right: -ringWidth,
    bottom: -ringWidth,
    borderWidth: ringWidth,
    borderCurve: 'continuous',
    opacity: 0.3,
  },
  pillText: { ...textStyles.body, flex: 1 },
  key: {
    fontSize: 10,
    lineHeight: 13,
    fontWeight: '500',
    paddingHorizontal: 6,
    paddingVertical: 2,
    borderRadius: 5,
    overflow: 'hidden',
  },
  chip: {
    ...textStyles.bodyEmphasized,
    paddingHorizontal: spacing.s,
    paddingVertical: 2,
    borderRadius: radius.control,
    overflow: 'hidden',
  },
  input: { ...textStyles.body, flex: 1, paddingVertical: 0 },
  layer: { zIndex: 10 },
  // Beneath the bar and its panel, over the window's content.
  scrim: { zIndex: 5 },
  panel: {
    // Hangs 6pt beneath the input, outside the bar; still clickable, since the bar does not clip.
    position: 'absolute',
    width: panelWidth,
    maxHeight: 520,
    padding: 6,
    borderRadius: radius.card + 2,
    borderCurve: 'continuous',
  },
  backRow: {
    flexDirection: 'row',
    alignItems: 'center',
    gap: spacing.s,
    paddingHorizontal: spacing.xs,
    // Back's 28pt height takes 2pt from each side, so the row stays as tall.
    paddingTop: 2,
    paddingBottom: 6,
    marginBottom: spacing.xs,
    borderBottomWidth: StyleSheet.hairlineWidth,
  },
  back: {
    flexDirection: 'row',
    alignItems: 'center',
    gap: spacing.xs,
    height: 28,
    paddingHorizontal: spacing.s,
    borderRadius: radius.control,
  },
  backText: { ...textStyles.body },
  choosing: { ...textStyles.bodyEmphasized, alignSelf: 'center', flex: 1 },
  choosingSubject: { ...textStyles.subheadline, flexShrink: 1 },
  section: {
    ...textStyles.subheadline,
    fontWeight: '600',
    paddingTop: spacing.s,
    paddingBottom: spacing.xs,
    paddingHorizontal: spacing.s + 2,
  },
  divider: { borderTopWidth: StyleSheet.hairlineWidth, marginTop: spacing.xs },
  row: {
    flexDirection: 'row',
    alignItems: 'center',
    gap: spacing.s,
    height: 28,
    paddingLeft: spacing.s,
    paddingRight: 10,
    borderRadius: radius.control,
    borderCurve: 'continuous',
  },
  // An 18pt slot, so names start 34pt into the row.
  rowIcon: { width: 18, alignItems: 'center' },
  title: { ...textStyles.body, flex: 1 },
  // A command that cannot run keeps its name legible but recedes behind its reason.
  dimmed: { opacity: 0.35 },
  detail: { ...textStyles.subheadline },
  shortcut: { ...textStyles.body },
  // On the highlight the frames draw the shortcut at 85% opacity.
  highlightedShortcut: { opacity: 0.85 },
  empty: { ...textStyles.body, padding: spacing.m },
  hints: {
    flexDirection: 'row',
    gap: spacing.l,
    paddingHorizontal: 10,
    paddingTop: spacing.s,
    paddingBottom: spacing.xs,
    borderTopWidth: StyleSheet.hairlineWidth,
    marginTop: spacing.xs,
  },
  hint: { flexDirection: 'row', alignItems: 'center', gap: 5 },
  hintText: { fontSize: 10, lineHeight: 13 },
});

// While mounted, closing this window or quitting first runs `leave`, the composer's own Close,
// told whether Quit is closing the window, and closes the window only once it allows leaving.
export function useCloseGuard(leave: (quitting: boolean) => Promise<boolean>) {
  const { identifier } = use(PaletteContext);
  const leaveNow = useRef(leave);
  useLayoutEffect(() => {
    leaveNow.current = leave;
  }, [leave]);
  useEffect(() => {
    const menu = commandMenu();
    if (menu === null) {
      return undefined;
    }
    let pending = false;
    const subscription = new NativeEventEmitter(menu).addListener(
      'windowShouldClose',
      ({
        window,
        quitting,
      }: {
        readonly window: string;
        readonly quitting?: boolean;
      }) => {
        if (window !== identifier || pending) {
          return;
        }
        pending = true;
        const answer = async () => {
          // A failed leave keeps the window open and cancels a pending Quit.
          let allowed = false;
          try {
            allowed = await leaveNow.current(quitting === true);
          } catch {
            // The window stays open, as when the person cancels.
          }
          menu.finishClose(identifier, allowed);
          pending = false;
        };
        void answer();
      },
    );
    menu.guardClose(identifier, true);
    return () => {
      subscription.remove();
      menu.guardClose(identifier, false);
    };
  }, [identifier]);
}

// While mounted, a menu item chosen in this window runs `run`: View › Refresh (Command-R),
// File › New Message (Command-N), File › Print… (Command-P), Edit › Undo (Command-Z), the hidden All Inboxes (Command-1) and
// Search (Command-F), one of View's zoom items or its Next Message (J) and Previous Message (K), or
// File's hidden Reply, Reply All and Forward, which name their `direction`: the zoom, move or
// response kind, or Edit's hidden Archive (E), Delete (Delete) and Pin (Shift-L), which name their
// action as `direction`, and Edit › Select All (Command-A) outside text.
export function useMenuCommand(
  event: MenuEvent,
  run: (direction: string | undefined) => void,
) {
  const { identifier, takePending } = use(PaletteContext);
  const runNow = useRef(run);
  useLayoutEffect(() => {
    runNow.current = run;
  }, [run]);
  useEffect(() => {
    const menu = commandMenu();
    if (menu === null) {
      return undefined;
    }
    const subscription = new NativeEventEmitter(menu).addListener(
      event,
      ({
        window,
        direction,
      }: {
        readonly window: string;
        readonly direction?: string;
      }) => {
        if (window === identifier) {
          runNow.current(direction);
        }
      },
    );
    if (takePending(event)) {
      runNow.current(undefined);
    }
    return () => {
      subscription.remove();
    };
  }, [event, identifier, takePending]);
}

// Command-Return, File's hidden Send, sends the window's open Draft as the palette's Send does,
// and does nothing while no Draft offers Send.
function SendFromMenu() {
  const { registry } = use(PaletteContext);
  useMenuCommand('sendDraft', () => {
    void registry
      .getSnapshot()
      .find(({ id }) => id === 'send')
      ?.run?.();
  });
  return null;
}

// Collects the commands the window's screens offer; every window has one, above every screen that
// shows the CommandBar.
export function CommandPaletteProvider({
  windowId,
  identifier,
  pending,
  children,
}: {
  readonly windowId: string;
  // The AppKit window's identifier, when it is not a numbered Inbox window.
  readonly identifier?: string;
  // A menu item chosen as AppKit opened the window, before its JavaScript listened.
  readonly pending?: MenuEvent | undefined;
  readonly children: ReactNode;
}) {
  const registry = useMemo(() => createCommandRegistry(), []);
  const window = identifier ?? `inbox-window-${windowId}`;
  const waiting = useRef(pending);
  const value = useMemo(
    () => ({
      registry,
      identifier: window,
      takePending: (event: MenuEvent) => {
        if (waiting.current !== event) {
          return false;
        }
        waiting.current = undefined;
        return true;
      },
    }),
    [registry, window],
  );
  const [outsideClose, setOutsideClose] = useState<() => void>();
  // A function state is set through an updater.
  const setClose = useCallback((next: (() => void) | undefined) => {
    setOutsideClose(() => next);
  }, []);
  const outside = useMemo(
    () => ({ close: outsideClose, setClose }),
    [outsideClose, setClose],
  );
  return (
    <PaletteContext value={value}>
      <SendFromMenu />
      <OutsideClickContext value={outside}>{children}</OutsideClickContext>
    </PaletteContext>
  );
}

// The open palette's outside-click layer for a pane outside the bar's parent, such as the Mac
// window's sidebar: a click there closes the palette without reaching the control beneath.
// VoiceOver reaches the bar's own layer instead.
export function OutsideClickLayer() {
  const { close } = use(OutsideClickContext);
  return close === undefined ? null : (
    <Pressable
      accessible={false}
      focusable={false}
      onPress={close}
      testID="palette-outside-click"
      style={[StyleSheet.absoluteFill, styles.scrim]}
    />
  );
}

// The command input that stays visible at the top of the window. While the palette is closed it
// is a button; open, it is the focused query with the matching commands beneath. The open palette
// belongs to the bar, so it leaves with the screen that shows it, as when the gate replaces the
// window's screen. A New Message window's bar is its toolbar row: the window's title, the bar's
// input and the composer's From, with its actions at the trailing edge.
// A New Message window's toolbar row, the floating input in the Inbox window's reader row, or an
// account page's input at the trailing end of the window controls' row.
const barStyle = (
  toolbar: boolean,
  floating: { readonly left: number } | undefined,
) => {
  if (toolbar) {
    return styles.toolbar;
  }
  return floating === undefined
    ? styles.bar
    : [styles.floating, { left: floating.left }];
};

// The bar's input: in a New Message window's toolbar it is compact, and open it gives way to the
// title and From. Floating, it keeps the given width, only its symbol when too narrow, and the
// query's full width while open.
const fieldStyle = ({
  toolbar,
  height,
  floating,
  open,
}: {
  readonly toolbar: boolean;
  readonly height: number;
  readonly floating:
    | { readonly width: number; readonly availableWidth: number }
    | undefined;
  readonly open: boolean;
}) => {
  if (floating === undefined) {
    if (!toolbar) {
      return styles.field;
    }
    return open ? styles.toolbarField : styles.compactToolbarField;
  }
  if (open) {
    return {
      width: Math.min(
        Math.max(floating.width, floatingInputWidth),
        floating.availableWidth,
      ),
    };
  }
  return {
    width: floating.width < compactInputWidth ? height : floating.width,
  };
};

export function CommandBar({
  title,
  from,
  actions,
  floating,
}: {
  readonly title?: string | undefined;
  readonly from?: ReactNode;
  readonly actions?: ReactNode;
  // The Inbox window's input floats in the reader's toolbar row, this far in and this wide.
  readonly floating?: {
    readonly left: number;
    readonly width: number;
    readonly availableWidth: number;
  };
}) {
  const { registry, identifier } = use(PaletteContext);
  const toolbar = title !== undefined;
  // Only the Inbox reader row's floating input matches the reader's 36pt glass groups.
  const height = floating === undefined ? toolbarInputHeight : inputHeight;
  // Too narrow for its label, the floating input keeps only its symbol.
  const compact = floating !== undefined && floating.width < compactInputWidth;
  const colors = usePalette();
  const { t } = useLocalization();
  // The commands as listed when the palette opened, while it is open.
  const [opened, setOpened] = useState<readonly Command[]>();
  // The command whose choices the palette opened at, as Move to… (V) opens it.
  const [startChoosing, setStartChoosing] = useState<Command>();
  // The panel drops in from the bar and fades away; it keeps the last commands while it leaves,
  // and each opening starts afresh.
  const motion = useMenuMotion(opened !== undefined, 'drop');
  const [shown, setShown] = useState(opened);
  const [openings, setOpenings] = useState(0);
  if (opened !== undefined && opened !== shown) {
    setShown(opened);
  }
  // The bar's button, which the open palette replaces, so closing focuses its replacement itself.
  const pill = useRef<View>(null);
  const pillFocused = useRef(false);
  const refocusPill = useRef(false);
  // Opens the palette, or with `choice`, the choices of that command, only while it offers them.
  const open = useCallback(
    (choice?: string) => {
      if (opened !== undefined) {
        return;
      }
      const offered = registry.getSnapshot();
      const choosing = offered.find(
        ({ id, disabled, choices }) =>
          id === choice && disabled === undefined && choices !== undefined,
      );
      if (choice !== undefined && choosing === undefined) {
        return;
      }
      refocusPill.current = pillFocused.current;
      pillFocused.current = false;
      // AppKit keeps the focused control, which closing hands focus back to, since React Native
      // tracks only text fields.
      commandMenu()?.saveFocus(identifier);
      // A New Message window's toolbar bar has no message to select.
      const placeholders = toolbar
        ? []
        : expectedCommands(t, {
            disabled: t('commands.selectConversation'),
          });
      const commands = mergeCommands([...placeholders, ...offered]);
      setOpened(orderCommands(commands));
      setStartChoosing(choosing);
      setOpenings((count) => count + 1);
    },
    [registry, opened, t, identifier, toolbar],
  );
  const close = useCallback(() => {
    setOpened(undefined);
    if (!refocusPill.current) {
      commandMenu()?.restoreFocus(identifier);
    }
  }, [identifier]);
  // Panes outside the bar's parent close the open palette on a click too.
  const { setClose } = use(OutsideClickContext);
  useLayoutEffect(() => {
    if (opened === undefined) {
      return;
    }
    setClose(close);
    return () => {
      setClose(undefined);
    };
  }, [opened, close, setClose]);
  // The returning button takes focus back, unless the command that ran focused a field of its own.
  useEffect(() => {
    if (opened === undefined && refocusPill.current) {
      refocusPill.current = false;
      if (TextInput.State.currentlyFocusedInput() === null) {
        pill.current?.focus();
      }
    }
  }, [opened]);
  // Opens the palette when this window's Commands… menu item, Command-K, is chosen, or Move to…'s
  // choices when its hidden item, V, names that `command`.
  useEffect(() => {
    const menu = commandMenu();
    if (menu === null) {
      return;
    }
    const subscription = new NativeEventEmitter(menu).addListener(
      'openCommandPalette',
      ({
        window,
        command,
      }: {
        readonly window: string;
        readonly command?: string;
      }) => {
        if (window === identifier) {
          open(command);
        }
      },
    );
    return () => {
      subscription.remove();
    };
  }, [open, identifier]);
  return (
    <>
      {opened === undefined ? null : (
        // A click anywhere outside the bar and its panel closes the palette without reaching the
        // control beneath. React Native orders zIndex among siblings only, so the scrim shares the
        // bar's parent.
        <Pressable
          accessibilityLabel={t('commands.close')}
          accessibilityRole="button"
          onPress={close}
          style={[StyleSheet.absoluteFill, styles.scrim]}
        />
      )}
      <View
        style={[
          barStyle(toolbar, floating),
          styles.layer,
          toolbar && {
            backgroundColor: colors.surfaceContent,
            borderBottomColor: colors.separator,
          },
        ]}>
        {toolbar ? (
          // The window's own title names it for VoiceOver.
          <Text
            accessible={false}
            numberOfLines={1}
            style={[
              styles.windowTitle,
              motion.shown && styles.openWindowTitle,
              { color: colors.textPrimary },
            ]}>
            {title}
          </Text>
        ) : null}
        <View
          style={fieldStyle({
            toolbar,
            height,
            floating,
            // A New Message window's toolbar keeps the open layout until its panel has faded.
            open: toolbar ? motion.shown : opened !== undefined,
          })}>
          {opened === undefined ? (
            <Pressable
              accessibilityLabel={t('commands.openPalette')}
              accessibilityRole="button"
              onBlur={() => {
                pillFocused.current = false;
              }}
              onFocus={() => {
                pillFocused.current = true;
              }}
              onPress={() => {
                open();
              }}
              ref={pill}
              style={[
                styles.pill,
                compact && styles.compactPill,
                toolbar && styles.toolbarPill,
                {
                  height,
                  borderRadius: height / 2,
                  boxShadow: colors.smallGlassShadow,
                },
              ]}>
              <Glass cornerRadius={height / 2} />
              <SFSymbol
                name="command"
                color={colors.textSecondary}
                size={13}
              />
              {compact ? null : (
                <>
                  {toolbar ? null : (
                    <Text
                      style={[
                        styles.pillText,
                        { color: colors.textSecondary },
                      ]}>
                      {t('commands.open')}
                    </Text>
                  )}
                  <Text
                    style={[
                      styles.key,
                      {
                        backgroundColor: colors.fillQuiet,
                        color: colors.textSecondary,
                      },
                    ]}>
                    {t('commands.shortcut')}
                  </Text>
                </>
              )}
            </Pressable>
          ) : null}
          {motion.shown && shown !== undefined ? (
            <Palette
              close={close}
              height={height}
              key={openings}
              open={opened !== undefined}
              opened={shown}
              startChoosing={startChoosing}
              style={motion.style}
              trailing={!toolbar && floating === undefined}
              panelLeft={
                floating === undefined
                  ? 0
                  : Math.min(0, floating.availableWidth - panelWidth)
              }
            />
          ) : null}
        </View>
        {from}
        {toolbar ? <View style={styles.trailing}>{actions}</View> : null}
      </View>
    </>
  );
}

// The open palette: the focused query in the bar, and beneath it the matching commands or the
// choices of the command being completed. Up and Down select, Return runs, Escape goes back.
// Closed, only its panel stays while it fades away, out of reach of the pointer and VoiceOver.
function Palette({
  opened,
  startChoosing,
  open,
  close,
  height,
  style,
  trailing,
  panelLeft,
}: {
  readonly opened: readonly Command[];
  // The command whose choices it opens at, instead of the commands.
  readonly startChoosing: Command | undefined;
  readonly open: boolean;
  readonly close: () => void;
  readonly height: number;
  readonly style: ReturnType<typeof useMenuMotion>['style'];
  // Hangs from the input's trailing edge rather than its leading edge.
  readonly trailing: boolean;
  readonly panelLeft: number;
}) {
  const { registry } = use(PaletteContext);
  const colors = usePalette();
  const { t } = useLocalization();
  const [query, setQuery] = useState('');
  const [choosing, setChoosing] = useState(startChoosing);
  const [choiceQuery, setChoiceQuery] = useState('');
  const [highlighted, setHighlighted] = useState(0);
  // Commands whose message disappeared after the palette opened.
  const [gone, setGone] = useState<readonly string[]>([]);
  // Keyboard selection keeps the query focused, so the list scrolls its highlighted row into view
  // itself: each row's place in the list, and the list's visible part.
  const list = useRef<ScrollView>(null);
  // A folder choice can list hundreds of folders, so it mounts only the rows near its visible part;
  // each row is one fixed height, which places the rows it has not mounted.
  const folders = useRef<FlatList<CommandChoice>>(null);
  const places = useRef(new Map<string, LayoutRectangle>());
  const visible = useRef({ offset: 0, height: 0 });
  const place =
    (id: string) =>
    ({ nativeEvent }: LayoutChangeEvent) => {
      places.current.set(id, nativeEvent.layout);
    };
  // The scroll event arrives later, so a quickly repeated key already sees the new offset.
  const scroll = (y: number) => {
    list.current?.scrollTo({ y, animated: false });
    folders.current?.scrollToOffset({ offset: y, animated: false });
    visible.current.offset = y;
  };
  // A new query, picker or the way back highlights the first row, at the top of the list.
  const restart = () => {
    setHighlighted(0);
    scroll(0);
  };
  const live = useSyncExternalStore(registry.subscribe, registry.getSnapshot);
  const vanished = (command: Command): Command =>
    gone.includes(command.id)
      ? { ...command, disabled: t('commands.gone') }
      : command;
  const listed = matchCommands(query, opened.map(vanished));
  // Closing hands focus back first, so a command that focuses a control keeps that focus.
  const run = (command: Command) => {
    const found = offeredCommand(live, command);
    if (found === undefined) {
      setGone([...gone, command.id]);
      return;
    }
    if (found.choices !== undefined) {
      setChoosing(found);
      setChoiceQuery('');
      restart();
      return;
    }
    close();
    void found.run?.();
  };
  const back = () => {
    setChoosing(undefined);
    restart();
  };
  const choose = (choice: CommandChoice) => {
    const found =
      choosing === undefined ? undefined : offeredCommand(live, choosing);
    const option = found?.choices?.find(({ id }) => id === choice.id);
    if (option === undefined || option.disabled !== undefined) {
      if (choosing !== undefined) {
        setGone([...gone, choosing.id]);
      }
      back();
      return;
    }
    close();
    option.run();
  };
  const choices =
    choosing?.choices === undefined
      ? undefined
      : matchCommands(choiceQuery, choosing.choices);
  // The highlighted row among the enabled ones, which Up and Down move through.
  const rows: ReadonlyArray<Command | CommandChoice> = choices ?? listed;
  const enabled = rows
    .map((item, index) => ({ item, index }))
    .filter(({ item }) => item.disabled === undefined);
  const current = Math.min(highlighted, enabled.length - 1);
  const selected = enabled[current];
  const submit = () => {
    if (selected === undefined) {
      return;
    }
    if ('section' in selected.item) {
      run(selected.item);
    } else {
      choose(selected.item);
    }
  };
  // Highlights an enabled row and scrolls it into view when it lies outside the visible part.
  const highlight = (index: number) => {
    setHighlighted(index);
    // The first enabled row shows the top of the list, as on opening: its header and any
    // unavailable rows above it.
    if (index === 0) {
      scroll(0);
      return;
    }
    const next = enabled[index];
    if (next === undefined) {
      return;
    }
    const row =
      choices === undefined
        ? places.current.get(next.item.id)
        : { y: next.index * styles.row.height, height: styles.row.height };
    if (row === undefined) {
      return;
    }
    const { offset, height: shown } = visible.current;
    if (row.y < offset) {
      scroll(row.y);
    } else if (row.y + row.height > offset + shown) {
      scroll(row.y + row.height - shown);
    }
  };
  const keyDown = ({ nativeEvent }: KeyEvent) => {
    if (nativeEvent.key === 'ArrowDown') {
      highlight(Math.min(current + 1, enabled.length - 1));
    } else if (nativeEvent.key === 'ArrowUp') {
      highlight(Math.max(current - 1, 0));
    }
  };
  const scrolling = {
    onLayout: ({ nativeEvent }: LayoutChangeEvent) => {
      visible.current.height = nativeEvent.layout.height;
    },
    onScroll: ({ nativeEvent }: NativeSyntheticEvent<NativeScrollEvent>) => {
      visible.current.offset = nativeEvent.contentOffset.y;
    },
    scrollEventThrottle: 16,
    testID: 'command-list',
  };
  const empty = (
    <Label style={[styles.empty, { color: colors.textSecondary }]}>
      {t('commands.empty')}
    </Label>
  );
  const prompt =
    choosing === undefined
      ? t('commands.placeholder')
      : t('commands.chooseFolder');
  return (
    <>
      {open ? (
        <QueryField
          choosing={choosing}
          height={height}
          onChangeText={(text) => {
            restart();
            if (choosing === undefined) {
              setQuery(text);
            } else {
              setChoiceQuery(text);
            }
          }}
          onBack={back}
          onClose={close}
          onKeyDown={keyDown}
          onSubmit={submit}
          prompt={prompt}
          value={choosing === undefined ? query : choiceQuery}
        />
      ) : null}
      <AnimatedPanel
        accessibilityElementsHidden={!open}
        pointerEvents={open ? 'auto' : 'none'}
        style={[
          styles.panel,
          {
            top: height + 6,
            // The account page's input sits at the window's trailing edge, so its panel hangs
            // from there.
            ...(trailing ? { right: 0 } : { left: panelLeft }),
            boxShadow: colors.macMenuGlassShadow,
          },
          style,
        ]}
        testID="command-palette">
        {/* React Native's legacy view interop mounts a nested native view without its offset,
            so the glass sits in a plain view; its rim edges the panel. */}
        <View
          collapsable={false}
          style={StyleSheet.absoluteFill}>
          <Glass
            cornerRadius={radius.card + 2}
            panel
          />
        </View>
        {choosing === undefined ? null : (
          <View
            style={[styles.backRow, { borderBottomColor: colors.separator }]}>
            <Pressable
              accessibilityLabel={t('commands.backLabel')}
              accessibilityRole="button"
              onPress={back}
              style={[styles.back, { backgroundColor: colors.fillQuiet }]}>
              <SFSymbol
                name="chevron.left"
                color={colors.textPrimary}
                size={12}
              />
              <Text style={[styles.backText, { color: colors.textPrimary }]}>
                {t('commands.back')}
              </Text>
            </Pressable>
            <Label style={[styles.choosing, { color: colors.textPrimary }]}>
              {choosing.choosing ?? choosing.title}
            </Label>
            {/* A picker belongs to the open message, so the subject is always known here. */}
            <Text
              numberOfLines={1}
              style={[styles.choosingSubject, { color: colors.textSecondary }]}>
              {choosing.target?.subject}
            </Text>
          </View>
        )}
        {choices === undefined ? (
          <ScrollView
            {...scrolling}
            ref={list}>
            <CommandList
              commands={listed}
              highlighted={selected?.index}
              onPlace={place}
              onRun={run}
            />
            {listed.length === 0 ? empty : null}
          </ScrollView>
        ) : (
          <FlatList
            {...scrolling}
            data={choices}
            getItemLayout={(_, index) => ({
              length: styles.row.height,
              offset: styles.row.height * index,
              index,
            })}
            initialNumToRender={Math.ceil(
              styles.panel.maxHeight / styles.row.height,
            )}
            keyExtractor={({ id }) => id}
            ListEmptyComponent={empty}
            ref={folders}
            windowSize={5}
            renderItem={({ item: choice, index }) => (
              <CommandRow
                detail={choice.disabled}
                disabled={choice.disabled !== undefined}
                highlighted={selected?.index === index}
                icon={choice.icon ?? 'folder'}
                onPress={() => {
                  choose(choice);
                }}
                title={choice.title}
              />
            )}
          />
        )}
        <View style={[styles.hints, { borderTopColor: colors.separator }]}>
          <Hint
            keys={t('commands.keys.arrows')}
            label={t('commands.keys.select')}
          />
          <Hint
            keys={t('commands.keys.return')}
            label={t(
              choosing === undefined
                ? 'commands.keys.run'
                : 'commands.keys.move',
            )}
          />
          <Hint
            keys={t('commands.keys.escape')}
            label={t(
              choosing === undefined
                ? 'commands.keys.close'
                : 'commands.keys.back',
            )}
          />
        </View>
      </AnimatedPanel>
    </>
  );
}

// The open palette's query in the bar, after the chip of the command being completed. Escape
// closes the palette or leaves the picker.
function QueryField({
  choosing,
  height,
  prompt,
  value,
  onChangeText,
  onKeyDown,
  onClose,
  onBack,
  onSubmit,
}: {
  readonly choosing: Command | undefined;
  readonly height: number;
  readonly prompt: string;
  readonly value: string;
  readonly onChangeText: (text: string) => void;
  readonly onKeyDown: (event: KeyEvent) => void;
  readonly onClose: () => void;
  readonly onBack: () => void;
  readonly onSubmit: () => void;
}) {
  const colors = usePalette();
  const { t } = useLocalization();
  const input = useRef<TextInputHandle>(null);
  return (
    <View
      style={[
        styles.pill,
        {
          height,
          borderRadius: height / 2,
          boxShadow: colors.smallGlassShadow,
        },
      ]}>
      <Glass cornerRadius={height / 2} />
      <View
        pointerEvents="none"
        style={[
          styles.focusRing,
          {
            borderRadius: height / 2 + ringWidth,
            borderColor: colors.accentFill,
          },
        ]}
      />
      <SFSymbol
        name="command"
        color={colors.textPrimary}
        size={13}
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
        // The ring around the whole input shows its focus.
        enableFocusRing={false}
        key={choosing === undefined ? 'commands' : 'choices'}
        keyDownEvents={handledKeys}
        onChangeText={onChangeText}
        onKeyDown={onKeyDown}
        onKeyPress={({ nativeEvent }) => {
          if (nativeEvent.key !== 'Escape') {
            return;
          }
          if (choosing === undefined) {
            onClose();
          } else {
            onBack();
          }
        }}
        // The input receives focus as soon as the palette, or its picker, appears.
        onLayout={() => {
          input.current?.focus();
        }}
        onSubmitEditing={onSubmit}
        placeholder={prompt}
        placeholderTextColor={colors.textSecondary}
        ref={input}
        style={[styles.input, { color: colors.textPrimary }]}
        value={value}
      />
      <Text
        style={[
          styles.key,
          { backgroundColor: colors.fillQuiet, color: colors.textSecondary },
        ]}>
        {t('commands.escape')}
      </Text>
    </View>
  );
}

function Hint({
  keys,
  label,
}: {
  readonly keys: string;
  readonly label: string;
}) {
  const colors = usePalette();
  return (
    <View style={styles.hint}>
      <Text
        style={[
          styles.key,
          { backgroundColor: colors.fillQuiet, color: colors.textSecondary },
        ]}>
        {keys}
      </Text>
      <Text style={[styles.hintText, { color: colors.textSecondary }]}>
        {label}
      </Text>
    </View>
  );
}

function CommandList({
  commands,
  highlighted,
  onPlace,
  onRun,
}: {
  readonly commands: readonly Command[];
  readonly highlighted: number | undefined;
  // Records where each command's row sits in the list.
  readonly onPlace: (id: string) => (event: LayoutChangeEvent) => void;
  readonly onRun: (command: Command) => void;
}) {
  const colors = usePalette();
  const { t } = useLocalization();
  return commands.map((command, index) => {
    const first =
      index === 0 || commands[index - 1]?.section !== command.section;
    return (
      <View
        key={command.id}
        onLayout={onPlace(command.id)}
        style={
          first && index !== 0
            ? [styles.divider, { borderTopColor: colors.separator }]
            : undefined
        }>
        {first ? (
          <Label
            accessibilityRole="header"
            style={[styles.section, { color: colors.textSecondary }]}>
            {sectionTitle(
              t,
              command.section,
              // Each section names the Draft or message its commands act on.
              commands.find(
                ({ section, target }) =>
                  section === command.section && target !== undefined,
              )?.target?.subject,
            )}
          </Label>
        ) : null}
        <CommandRow
          destructive={command.destructive}
          detail={command.disabled}
          disabled={command.disabled !== undefined}
          highlighted={highlighted === index}
          icon={command.icon}
          more={command.choices !== undefined}
          onPress={() => {
            onRun(command);
          }}
          shortcut={
            command.disabled === undefined ? shortcuts[command.id] : undefined
          }
          title={command.title}
        />
      </View>
    );
  });
}

// The frames write Return out, after a space.
function Shortcut({
  keys,
  color,
  highlighted,
}: {
  readonly keys: readonly string[] | undefined;
  readonly color: string;
  readonly highlighted: boolean;
}) {
  const { t } = useLocalization();
  if (keys === undefined) {
    return null;
  }
  return (
    <Text
      style={[
        styles.shortcut,
        { color },
        highlighted ? styles.highlightedShortcut : null,
      ]}>
      {keys
        .map((key) => (key === '↩' ? ` ${t('shortcuts.key.return')}` : key))
        .join('')}
    </Text>
  );
}

function CommandRow({
  icon,
  title,
  detail,
  disabled,
  highlighted,
  more = false,
  destructive = false,
  shortcut,
  onPress,
}: {
  readonly icon: string;
  readonly title: string;
  // Why it cannot run, shown in place of its shortcut.
  readonly detail: string | undefined;
  readonly shortcut?: readonly string[] | undefined;
  readonly disabled: boolean;
  readonly highlighted: boolean;
  readonly more?: boolean;
  readonly destructive?: boolean | undefined;
  readonly onPress: () => void;
}) {
  const colors = usePalette();
  const { t } = useLocalization();
  const spoken = shortcut === undefined ? '' : `, ${spokenKeys(shortcut, t)}`;
  const resting = destructive ? colors.statusDestructive : colors.textPrimary;
  const color = highlighted ? colors.accentOnFill : resting;
  const secondary = highlighted ? colors.accentOnFill : colors.textSecondary;
  const dimmed = disabled ? styles.dimmed : null;
  return (
    <Pressable
      // VoiceOver reads the shortcut after the name, as the Keyboard Shortcuts sheet's rows do.
      accessibilityLabel={
        detail === undefined ? `${title}${spoken}` : `${title}. ${detail}`
      }
      accessibilityRole="button"
      accessibilityState={{ disabled, selected: highlighted }}
      disabled={disabled}
      onPress={onPress}
      style={({ pressed }) => [
        styles.row,
        pressed ? { backgroundColor: colors.accentSelectionSubtle } : null,
        highlighted ? { backgroundColor: colors.accentFill } : null,
      ]}>
      <View style={[styles.rowIcon, dimmed]}>
        <SFSymbol
          name={icon}
          color={color}
          size={14}
        />
      </View>
      <Text
        numberOfLines={1}
        style={[styles.title, dimmed, { color }]}>
        {title}
      </Text>
      {detail === undefined ? null : (
        <Text style={[styles.detail, { color: secondary }]}>{detail}</Text>
      )}
      <Shortcut
        color={secondary}
        highlighted={highlighted}
        keys={shortcut}
      />
      {more ? (
        // The frames center the chevron in an 18pt slot, as the row's icon.
        <View style={styles.rowIcon}>
          <SFSymbol
            name="chevron.right"
            color={secondary}
            size={12}
          />
        </View>
      ) : null}
    </Pressable>
  );
}
