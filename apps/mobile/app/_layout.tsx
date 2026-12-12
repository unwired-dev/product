import type { NativeAssistance } from '@private-email/mail-core/assistance';
import type { NativeQualification } from '@private-email/mail-core/assistance-qualification';
import type { WindowPlace } from '@private-email/mail-core/profile-windows';
import type { MailboxConnection } from '@private-email/mail-core/registration';
import type { NativeTranslation } from '@private-email/mail-core/translation';
import type { ComponentProps, ReactNode } from 'react';
import type { TurboModule } from 'react-native';
import type { SplitHostCommands } from 'react-native-screens/experimental';

import { startAssistanceQualification } from '@private-email/mail-core/assistance-qualification';
import {
  commandTarget,
  runWhenOffered,
} from '@private-email/mail-core/commands';
import { draftOf } from '@private-email/mail-core/drafts';
import { followOpenedNotifications } from '@private-email/mail-core/notifications';
import { defaultProfile } from '@private-email/mail-core/registration';
import { previewInbox } from '@private-email/mail-core/registration-mode';
import { ipadListScale, radius, spacing } from '@private-email/mail-core/theme';
import { router, Slot, useGlobalSearchParams } from 'expo-router';
import { StatusBar } from 'expo-status-bar';
import {
  use,
  useCallback,
  useEffect,
  useLayoutEffect,
  useMemo,
  useRef,
  useState,
} from 'react';
import {
  Keyboard,
  Linking,
  Platform,
  StyleSheet,
  TurboModuleRegistry,
  useWindowDimensions,
  View,
} from 'react-native';
import { KeyboardProvider } from 'react-native-keyboard-controller';
import {
  SafeAreaProvider,
  useSafeAreaInsets,
} from 'react-native-safe-area-context';
import { Split } from 'react-native-screens/experimental';

import type { Selection } from '../src/inbox.tsx';
import type { SavedSearch } from '../src/saved-searches.tsx';
import type { MailboxView } from '../src/sidebar.tsx';

import { restoreAppearance } from '../src/appearance-settings.tsx';
import {
  CommandKeyScope,
  CommandPaletteProvider,
  useCommandRegistry,
  useCommandPalette,
} from '../src/command-palette.tsx';
import { ComposerSheet } from '../src/composer-sheet.tsx';
import { ComposerLayoutContext, useRecoveryOffer } from '../src/composer.tsx';
import { DraftComposer } from '../src/evaluation-composer.tsx';
import {
  followOpenedDrafts,
  pollGmailWhileActive,
  scheduleGmailFreshness,
} from '../src/freshness.ts';
import {
  createWindowBar,
  ReaderSenderContext,
  WindowBarContext,
  WindowBarHost,
} from '../src/inbox-bar.tsx';
import { ipad } from '../src/inbox-styles.ts';
import { Inbox } from '../src/inbox.tsx';
import { ShowOutboxContext } from '../src/invitation.tsx';
import { isMailLink, OpenedMailLinks } from '../src/mail-link.tsx';
import {
  InboxProvider,
  useDrafts,
  useLeaveComposer,
  useProfile,
  WindowProfileScope,
} from '../src/mailbox.tsx';
import {
  followOpenedOutboxes,
  openOutboxAfterSwitch,
} from '../src/outbox-taps.ts';
import { createWindowProfileChoices } from '../src/profile-choices.ts';
import {
  createReaderSteps,
  ReaderPaneWidthContext,
  ReaderStepsContext,
} from '../src/reader-chrome.tsx';
import { AccountContext, RegistrationGate } from '../src/registration-gate.tsx';
import { native, registration, start } from '../src/registration.ts';
import { useOpenedSavedSearch } from '../src/saved-searches.tsx';
import { useKeptPlace, useScenePlace } from '../src/scene-place.ts';
import { SelectionPaneHost } from '../src/selection-pane.tsx';
import {
  SidebarToggleContext,
  useSidebarToggle,
} from '../src/sidebar-toggle.tsx';
import { Mailboxes } from '../src/sidebar.tsx';
import { useLargeText, usePalette } from '../src/theme.ts';

// A collapsed iPhone shows the Inbox's title and Back to Mailboxes in its navigation bar.
const phone = Platform.OS === 'ios' && !Platform.isPad;

const styles = StyleSheet.create({
  fill: { flex: 1 },
  hidden: { display: 'none' },
  // The iPad Compose frame's New Message card, centred on the window.
  // The #2071 frames draw the card as a 1.15× Mac Sheet.
  card: {
    position: 'absolute',
    overflow: 'hidden',
    borderWidth: ipadListScale,
    borderRadius: radius.window * ipadListScale,
    borderCurve: 'continuous',
  },
  // The iPad Compose Inline frame's reply, docked across the reading column's lower two thirds.
  docked: {
    position: 'absolute',
    right: 0,
    overflow: 'hidden',
    borderTopWidth: StyleSheet.hairlineWidth,
  },
});

// The Compose frame's card at its widest, inset from a narrower window.
const cardWidth = 874;
// The Portrait Compose Inline frame's reply: two thirds of a taller window would cover more of
// the message it answers.
const dockedHeight = 720;

// Every gate shows the Registration and remote content settings the host restores once here.
if (!previewInbox) {
  void start();
}
void scheduleGmailFreshness();
pollGmailWhileActive();
// The kept Light or Dark choice, before the first screen draws.
restoreAppearance();

interface AssistanceModule
  extends TurboModule, NativeAssistance, NativeTranslation {}
interface QualificationModule extends TurboModule, NativeQualification {}

// Only the assistance qualification build runs its synthetic corpus, once per interactive launch.
startAssistanceQualification(() => ({
  assistance:
    TurboModuleRegistry.getEnforcing<AssistanceModule>('UnwiredAssistance'),
  qualification: TurboModuleRegistry.getEnforcing<QualificationModule>(
    'UnwiredAssistanceQualification',
  ),
}));

// A tapped New Mail Notification opens its message once Registration admits the shell; its Reply
// then starts a reply as soon as the message's reader offers one. Open Draft on a typed reply's
// notification opens that Draft in the composer. Either ends restoring the scene's place before it
// navigates, so the place never replaces it.
function OpenedNotifications({ onTarget }: Readonly<{ onTarget: () => void }>) {
  const leave = useLeaveComposer();
  const registry = useCommandRegistry();
  const { close } = useCommandPalette();
  // The palette's `close` changes as it opens; a pending tap or Open Draft outlives that.
  const closing = useRef(close);
  useLayoutEffect(() => {
    closing.current = close;
  }, [close]);
  useEffect(() => {
    if (!previewInbox) {
      return followOpenedNotifications(native(), '', {
        snapshot: () => registration.getSnapshot().snapshot,
        leave,
        open: (target, reply, current) => {
          closing.current();
          onTarget();
          router.navigate({
            pathname: '/message/[id]',
            params: {
              id: target.id,
              mailbox: target.mailbox,
              profileId: target.profile,
            },
          });
          if (reply) {
            runWhenOffered(registry, {
              id: 'reply',
              target: commandTarget(target.mailbox, {
                id: target.id,
                subject: '',
              }).id,
              current,
            });
          }
        },
      });
    }
  }, [leave, registry, onTarget]);
  useEffect(() => {
    let stopped = false;
    const stop = followOpenedDrafts((draft, profile) => {
      void (async () => {
        // As for a tap, the composer may leave first, and the Draft must still be valid afterwards.
        if (profile() !== undefined && (await leave(draft))) {
          const profileId = stopped ? undefined : profile();
          if (profileId !== undefined) {
            closing.current();
            onTarget();
            router.navigate({
              pathname: '/compose/[draft]',
              params: { draft, profileId },
            });
          }
        }
      })();
    });
    return () => {
      stopped = true;
      stop();
    };
  }, [leave, onTarget]);
  return null;
}

// Whether the split view shows its reading column: the reader, or beside the list the card. A
// collapsed one's composer covers the window, so the column beneath stays, such as Mailboxes for
// its New Message.
function showsReader(
  reader: string | undefined,
  draft: string | undefined,
  collapsed: boolean,
) {
  return reader !== undefined || (draft !== undefined && !collapsed);
}

// Whether the composer, expanded to the regular-width window, covers the list.
function coversList(expanded: boolean, draft: string | undefined) {
  return expanded && draft !== undefined;
}

function ReadingColumn({
  windowBar,
}: {
  readonly windowBar: ReturnType<typeof createWindowBar>;
}) {
  const colors = usePalette();
  // The reader's surface also fills beneath the status bar and the home indicator.
  return (
    <View style={[styles.fill, { backgroundColor: colors.surfaceContent }]}>
      <Slot />
      <SelectionPaneHost windowBar={windowBar} />
    </View>
  );
}

// The New Message card dims the window behind it, as the iPad Compose frame does; the window
// beneath stays usable.
function ComposerScrim({
  open,
  floating,
  replying,
}: Readonly<{ open: boolean; floating: boolean; replying: boolean }>) {
  const colors = usePalette();
  return open && floating && !replying ? (
    <View
      pointerEvents="none"
      testID="composer-scrim"
      style={[StyleSheet.absoluteFill, { backgroundColor: colors.scrimTouch }]}
    />
  ) : null;
}

// A composer keeps the host it opened in until it closes, so a window changing width never
// remounts its editor (ADR 0057): iPhone and a compact iPad window open the system sheet, which
// stays a compact sheet when the window widens; a regular-width window opens the card, which
// covers the window when it narrows.
function useSheetHost(draft: string | undefined, regular: boolean) {
  const compact = !ipad || !regular;
  const [host, setHost] = useState({ draft, sheet: compact });
  // A conflict copy replaces the open Draft in place, in the same host.
  const [rebound, setRebound] = useState<string>();
  if (draft !== host.draft) {
    setHost({
      draft,
      sheet: draft === undefined || draft === rebound ? host.sheet : compact,
    });
    setRebound(undefined);
  }
  return { sheet: host.sheet, rebind: setRebound };
}

// Whether the open Draft answers a message.
function useReplying(draft: string | undefined) {
  return draftOf(useDrafts(), draft)?.response !== undefined;
}

// Where the regular-width composer floats: a reply docks across the reading column's lower two
// thirds, beneath the message it answers; a new message opens as a card centred on the window.
// Both rise above a docked keyboard.
function floatingComposer({
  replying,
  width,
  height,
  available,
  readerWidth,
  top,
  colors,
}: Readonly<{
  replying: boolean;
  width: number;
  height: number;
  available: number;
  readerWidth: number;
  top: number;
  colors: ReturnType<typeof usePalette>;
}>) {
  const keyboard = height - available;
  if (replying) {
    return [
      styles.docked,
      {
        left: Math.max(0, width - readerWidth),
        bottom: keyboard,
        height: Math.min(
          Math.max(0, available - top),
          Math.max(420, Math.min(dockedHeight, available * 0.66)),
        ),
        backgroundColor: colors.surfaceContent,
        borderColor: colors.separator,
      },
    ];
  }
  const card = Math.min(cardWidth, width - 4 * spacing.xl);
  return [
    styles.card,
    {
      width: card,
      left: (width - card) / 2,
      // 30pt below the status bar and 36pt above the keyboard or screen edge, as the #2071 frames
      // draw it.
      top: top + 30,
      bottom: 36 + keyboard,
      backgroundColor: colors.surfaceContent,
      borderColor: colors.separator,
      boxShadow: colors.cardShadow,
    },
  ];
}

// Mailboxes, whose choice of a Mailbox, the Outbox, Drafts or a Saved Search then shows its list by
// `onOpen`.
function OpeningMailboxes({
  onOpen,
  onView,
  onOutbox,
  onDrafts,
  onSavedSearch,
  ...props
}: ComponentProps<typeof Mailboxes> & {
  readonly onOutbox: () => void;
  readonly onDrafts: () => void;
  readonly onSavedSearch: NonNullable<
    ComponentProps<typeof Mailboxes>['onSavedSearch']
  >;
  readonly onOpen: () => void;
}) {
  return (
    <Mailboxes
      {...props}
      onView={(next) => {
        onView(next);
        onOpen();
      }}
      onOutbox={() => {
        onOutbox();
        onOpen();
      }}
      onDrafts={() => {
        onDrafts();
        onOpen();
      }}
      onSavedSearch={(search) => {
        onSavedSearch(search);
        onOpen();
      }}
    />
  );
}

// The list's column, where Mailboxes takes the list's place while `inList`; the list stays mounted
// beneath it, keeping its place (#2193).
function ListColumn({
  inList,
  mailboxes,
  children,
}: {
  readonly inList: boolean;
  readonly mailboxes: ReactNode;
  readonly children: ReactNode;
}) {
  return (
    <>
      <View style={inList ? styles.hidden : styles.fill}>{children}</View>
      {inList ? mailboxes : null}
    </>
  );
}

// The shell waits for the place the launch restores, then keeps its place whenever it changes.
function RestoringMailShell(props: Parameters<typeof useScenePlace>[0]) {
  const { reading, initialPlace, onPlace } = useScenePlace(props);
  return reading ? null : (
    <MailShell
      initialPlace={initialPlace}
      initialView={initialPlace?.view ?? {}}
      onPlace={onPlace}
      onRestored={props.onRestored}
    />
  );
}

// A tapped Outbox notification closes Settings and the window's Command Palette, then shows its
// Mail Profile's Outbox once the composer leaves, switching the window to that Profile first,
// while its Product Account still has the Profile.
function useOpenedOutboxes({
  profile: shown,
  showOutbox,
  onRestored,
}: Readonly<{
  profile: string;
  showOutbox: () => void;
  onRestored: () => void;
}>) {
  const leave = useLeaveComposer();
  const closeSettings = use(AccountContext)?.closeSettings;
  const { close: closePalette } = useCommandPalette();
  const open =
    useRef<
      (profile: string, current: () => boolean, switched: boolean) => void
    >(undefined);
  useLayoutEffect(() => {
    open.current = (profile, current, switched) => {
      void (async () => {
        if (!current()) {
          return;
        }
        // An edited composer's Save Draft or Delete Draft must not wait behind them.
        closeSettings?.();
        closePalette();
        if (!(await leave()) || !current()) {
          return;
        }
        onRestored();
        if (profile === shown) {
          showOutbox();
        } else if (!switched) {
          openOutboxAfterSwitch(profile, current);
          router.replace({ pathname: '/', params: { profileId: profile } });
        }
      })();
    };
  });
  useEffect(
    () =>
      followOpenedOutboxes((profile, current, switched) => {
        open.current?.(profile, current, switched);
      }),
    [],
  );
}

// Presentation choices live below WindowProfileScope, which retires them with the Profile. The
// view and message the scene showed when the app last ran show again; a restored message stays
// selected only if the list, read from this device, still has it.
function MailShell({
  initialPlace,
  initialView,
  onPlace,
  onRestored,
}: Readonly<{
  initialPlace: WindowPlace | undefined;
  initialView: MailboxView;
  onPlace: (place: WindowPlace) => void;
  onRestored: () => void;
}>) {
  const splitView = useRef<SplitHostCommands>(null);
  const leave = useLeaveComposer();
  const { width, height: windowHeight } = useWindowDimensions();
  const [collapsed, setCollapsed] = useState(width < 600);
  const regular = width >= 600 && !collapsed;
  const largeText = useLargeText();
  const sidebarToggle = useSidebarToggle(
    regular,
    windowHeight > width,
    largeText,
  );
  const [expanded, setExpanded] = useState(false);
  // On iPad the composer floats over the reader until it is expanded to the full window.
  const floating = regular && !expanded;
  // iPhone's single column, where Mailboxes and the Inbox share one navigation bar.
  const bar = phone && collapsed;
  const [height, setHeight] = useState(0);
  // UIKit changes the reading column's width when either leading column moves or hides; every
  // reading-column route reports it.
  const [readerWidth, setReaderWidth] = useState(width);
  // The sender of the reader's own New Message, which the Inbox's New Message command follows.
  const [readerSender, setReaderSender] = useState<MailboxConnection>();
  const colors = usePalette();
  // A regular-width window shows the Inbox's floating bar across its bottom edge.
  const windowBar = useMemo(() => createWindowBar(), []);
  // iPhone's reader steps through the Inbox's list with Previous and Next.
  const readerSteps = useMemo(() => createReaderSteps(), []);
  // The composer sits outside the split view's screens, so it keeps clear of the system bars here.
  const insets = useSafeAreaInsets();
  const { id, mailbox, folder, draft } = useGlobalSearchParams<{
    id?: string;
    mailbox?: string;
    folder?: string;
    draft?: string;
  }>();
  const { sheet, rebind } = useSheetHost(draft, regular);
  // The open Draft of the in-window composer.
  const overlay = sheet ? undefined : draft;
  const composerLayout = useMemo(
    () =>
      ({
        size: regular && !sheet ? 'regular' : 'compact',
        avoidKeyboard: !regular || sheet || expanded,
        top: insets.top,
      }) as const,
    [regular, sheet, expanded, insets.top],
  );
  // A docked software keyboard leaves the overlay and the window bar only the height above it; a
  // floating one is ignored. On iPhone only an open composer listens: re-rendering the shell for
  // every keyboard change remounts the reader beneath it, which would close a sheet whose field
  // raised the keyboard. A composer opened there starts without a keyboard, since one closed with
  // its keyboard up hears no hide; a conflict copy replacing the Draft in place keeps it.
  const [keyboardTop, setKeyboardTop] = useState<number>();
  const listening = regular || draft !== undefined;
  const [wasListening, setWasListening] = useState(listening);
  if (wasListening !== listening) {
    setWasListening(listening);
    setKeyboardTop(undefined);
  }
  useEffect(() => {
    if (!listening) {
      return undefined;
    }
    // React Native reports the frame in the key window's coordinates despite `screenY`'s name, so it
    // compares with the window-filling shell even in an iPad window below the top of the screen.
    const docked = (frame: { width: number; screenY: number }) =>
      frame.width < width ? undefined : frame.screenY;
    const subscriptions = [
      Keyboard.addListener('keyboardWillChangeFrame', ({ endCoordinates }) => {
        setKeyboardTop(docked(endCoordinates));
      }),
      Keyboard.addListener('keyboardWillHide', () => {
        setKeyboardTop(undefined);
      }),
    ];
    return () => {
      for (const subscription of subscriptions) {
        subscription.remove();
      }
    };
  }, [listening, width]);
  const available =
    keyboardTop === undefined ? height : Math.min(height, keyboardTop);
  // The window's Mail Profile, which WindowProfileScope chose.
  const shownProfile = useProfile();
  // Close or New Message can finish saving after the reader beneath it changes. The router
  // commits navigation after this render, so a handler that changes the reader updates this first.
  const reader = useRef({ id, mailbox, folder, profile: shownProfile });
  useLayoutEffect(() => {
    reader.current = { id, mailbox, folder, profile: shownProfile };
  }, [id, mailbox, folder, shownProfile]);
  // Likewise the open composer's Draft: a command that leaves the composer and then closes the
  // reader runs both closes before the next render.
  const composing = useRef(draft);
  // A reply docks beneath the message it answers; a new message opens as a card over the window.
  const replying = useReplying(draft);
  useLayoutEffect(() => {
    composing.current = draft;
  }, [draft]);
  const reading = showsReader(id, overlay, collapsed);
  const [inboxVisible, setInboxVisible] = useState(false);
  // The Mailboxes column's choice, which the message list column shows.
  const [view, setView] = useState(initialView);
  // Set each time View in Outbox or Mailboxes shows the Outbox, or Mailboxes shows Drafts, which
  // ends a search that would list mail instead.
  const [outboxShown, setOutboxShown] = useState<object>();
  const saved = useOpenedSavedSearch();

  // A collapsed split view keeps showing a column until told otherwise, so leaving the reader
  // returns to the message list.
  useEffect(() => {
    splitView.current?.show(reading ? 'secondary' : 'supplementary');
  }, [reading]);

  function selectMessage(selection: Selection) {
    reader.current = {
      ...selection,
      folder: selection.folder,
      profile: shownProfile,
    };
    router.replace({
      pathname: '/message/[id]',
      params: { ...selection, profileId: shownProfile },
    });
  }

  async function switchProfile(profile: string) {
    if (await leave()) {
      router.replace({
        pathname: '/',
        params: { profileId: profile },
      });
    }
  }

  // The compose destination retains the reader's selection beneath its editor.
  function compose(opened: string) {
    setExpanded(false);
    composing.current = opened;
    const latest = reader.current;
    router.replace({
      pathname: '/compose/[draft]',
      params: {
        draft: opened,
        id: latest.id,
        mailbox: latest.mailbox,
        ...(latest.folder === undefined ? {} : { folder: latest.folder }),
        profileId: latest.profile,
      },
    });
  }

  function handleSavedSearchEnded() {
    saved.end();
  }

  // Choosing a view in Mailboxes ends a Saved Search.
  function handleView(next: MailboxView) {
    saved.end();
    setView(next);
  }

  // Mailboxes in its column or, at the accessibility text sizes, in the list's (#2193).
  const mailboxes = {
    view,
    onProfile: (profile: string) => {
      void switchProfile(profile);
    },
    onView: handleView,
    onSelect: handleView,
    onOutbox: () => {
      saved.end();
      setView({ outbox: true });
      setOutboxShown({});
    },
    onDrafts: () => {
      handleView({ drafts: true });
      setOutboxShown({});
    },
    savedSearches: saved.searches,
    savedSearch: saved.shown,
    onSavedSearch: (search: SavedSearch) => {
      setView(search.view);
      saved.open(search);
    },
    onCompose: compose,
    bar,
  };

  const recovery = useRecoveryOffer(draft, compose);

  function showOutbox() {
    saved.end();
    setView({ outbox: true });
    setOutboxShown({});
    sidebarToggle.hideInList();
    // iPhone's single column returns to the list; beside it, the list is already shown.
    if (collapsed) {
      closeReader();
    }
  }

  useOpenedOutboxes({ profile: shownProfile, showOutbox, onRestored });

  function closeReader() {
    reader.current = {
      id: undefined,
      mailbox: undefined,
      folder: undefined,
      profile: shownProfile,
    };
    const open = regular ? composing.current : undefined;
    router.replace({
      pathname: open === undefined ? '/' : '/compose/[draft]',
      params: {
        ...(open === undefined ? {} : { draft: open }),
        profileId: shownProfile,
      },
    });
    // On iPhone the list returns over the reader, or over Mailboxes for the palette.
    splitView.current?.show('supplementary');
  }

  const onRestoredSelection = useKeptPlace({
    initialPlace,
    onPlace,
    view,
    reader: { id, mailbox, folder },
    onUnlisted: closeReader,
  });

  // A collapsed split view pops the reader by its system Back or edge swipe, and the column beneath
  // appears; a cancelled swipe never does. The route then leaves the reader too.
  function followBack() {
    if (
      collapsed &&
      reader.current.id !== undefined &&
      composing.current === undefined
    ) {
      closeReader();
    }
  }

  const composer = (opened: string) => (
    <ComposerLayoutContext value={composerLayout}>
      <DraftComposer
        id={opened}
        recovered={recovery.recovered}
        expanded={expanded}
        onExpand={
          regular && !sheet
            ? () => {
                setExpanded((current) => !current);
              }
            : undefined
        }
        onClose={() => {
          // The sheet sliding away still shows the composer it closed.
          if (opened !== draft) {
            return;
          }
          setExpanded(false);
          composing.current = undefined;
          const latest = reader.current;
          if (latest.id === undefined || latest.mailbox === undefined) {
            router.replace({
              pathname: '/',
              params: { profileId: latest.profile },
            });
          } else {
            router.replace({
              pathname: '/message/[id]',
              params: {
                id: latest.id,
                mailbox: latest.mailbox,
                ...(latest.folder === undefined
                  ? {}
                  : { folder: latest.folder }),
                profileId: latest.profile,
              },
            });
          }
        }}
        onRebind={(copy) => {
          rebind(copy);
          recovery.follow(copy);
          composing.current = copy;
          router.setParams({ draft: copy });
        }}
      />
    </ComposerLayoutContext>
  );

  return (
    <>
      <StatusBar style="auto" />
      <View
        testID="mail-shell"
        onLayout={({ nativeEvent }) => {
          setHeight(nativeEvent.layout.height);
        }}
        style={styles.fill}>
        <WindowBarContext value={regular ? windowBar : undefined}>
          <ShowOutboxContext value={showOutbox}>
            <ReaderSenderContext
              value={{ sender: readerSender, setSender: setReaderSender }}>
              <ReaderPaneWidthContext value={setReaderWidth}>
                <ReaderStepsContext value={bar ? readerSteps : undefined}>
                  <SidebarToggleContext value={sidebarToggle.value}>
                    <Split.Host
                      ref={splitView}
                      testID="mail-split"
                      // The iPad frames: a floating sidebar inset 8pt, beside a 391pt list (the Mac columns
                      // at 1.15×). The system's 1pt column separators place the list at x287 and the
                      // reader at x679, as the frames do.
                      // UIKit would keep the reader 448pt wide in portrait, narrowing the list to 385pt.
                      columnMetrics={{
                        preferredPrimaryColumnWidthOrFraction: 286,
                        preferredSupplementaryColumnWidthOrFraction: 391,
                        minimumSecondaryColumnWidth: 442,
                      }}
                      displayModeButtonVisibility="never"
                      onDisplayModeWillChange={({ nativeEvent }) => {
                        sidebarToggle.follow(nativeEvent.nextDisplayMode);
                      }}
                      onCollapse={() => {
                        setCollapsed(true);
                      }}
                      onExpand={() => {
                        setCollapsed(false);
                      }}
                      style={styles.fill}
                      // Both sidebars beside the reader in landscape; portrait hides Mailboxes until Show
                      // Sidebar brings it back beside the list.
                      preferredDisplayMode={sidebarToggle.displayMode}
                      preferredSplitBehavior="tile"
                      // The sidebar draws its own floating glass panel over the window's surface.
                      primaryBackgroundStyle="none"
                      topColumnForCollapsing={
                        reading ? 'secondary' : 'supplementary'
                      }>
                      <Split.Column
                        testID="mailboxes-column"
                        onDidAppear={followBack}>
                        <SafeAreaProvider>
                          <SidebarToggleContext value={sidebarToggle.column}>
                            <OpeningMailboxes
                              {...mailboxes}
                              onOpen={() => {
                                // On iPhone a Mailbox opens its list; beside it, the list is already shown.
                                splitView.current?.show('supplementary');
                              }}
                            />
                          </SidebarToggleContext>
                        </SafeAreaProvider>
                      </Split.Column>
                      <Split.Column
                        testID="inbox-column"
                        onWillDisappear={() => {
                          setInboxVisible(false);
                        }}
                        onDidAppear={() => {
                          setInboxVisible(true);
                          followBack();
                        }}>
                        <SafeAreaProvider>
                          <ListColumn
                            inList={sidebarToggle.inList}
                            mailboxes={
                              <OpeningMailboxes
                                {...mailboxes}
                                onOpen={() => {
                                  sidebarToggle.hideInList();
                                }}
                              />
                            }>
                            <Inbox
                              visible={inboxVisible}
                              composing={draft}
                              onClose={closeReader}
                              onRestoredSelection={onRestoredSelection}
                              bar={bar}
                              onCompose={compose}
                              onSelect={selectMessage}
                              onSelectBehindComposer={
                                regular && overlay !== undefined
                                  ? (selection) => {
                                      // A message chosen in the Inbox clears the previous one's view.
                                      const next = {
                                        ...selection,
                                        folder: selection.folder,
                                      };
                                      reader.current = {
                                        ...reader.current,
                                        ...next,
                                      };
                                      router.setParams(next);
                                    }
                                  : undefined
                              }
                              onView={handleView}
                              selected={
                                id === undefined || mailbox === undefined
                                  ? undefined
                                  : {
                                      mailbox,
                                      id,
                                      ...(folder === undefined
                                        ? {}
                                        : { folder }),
                                    }
                              }
                              view={view}
                              outboxShown={outboxShown}
                              openedSearch={saved.opened}
                              savedSearch={saved.shown}
                              onSavedSearchEnded={handleSavedSearchEnded}
                              covered={coversList(expanded, draft)}
                            />
                          </ListColumn>
                        </SafeAreaProvider>
                      </Split.Column>
                      <Split.Column>
                        <ReadingColumn windowBar={windowBar} />
                      </Split.Column>
                    </Split.Host>
                  </SidebarToggleContext>
                </ReaderStepsContext>
              </ReaderPaneWidthContext>
            </ReaderSenderContext>
          </ShowOutboxContext>
          {regular ? (
            <WindowBarHost
              windowBar={windowBar}
              readerWidth={readerWidth}
              keyboardLift={height - available}
              // The bar sits on the home indicator's inset and rises above a docked keyboard.
              bottom={Math.max(insets.bottom, spacing.l) + height - available}
            />
          ) : null}
        </WindowBarContext>
        <ComposerScrim
          open={overlay !== undefined}
          floating={floating}
          replying={replying}
        />
        <ComposerSheet
          draft={sheet ? draft : undefined}
          onLeave={() => {
            void leave();
          }}
          // A card opened while the sheet slides away is the only composer.
          composer={(shown) => (overlay === undefined ? composer(shown) : null)}
        />
        {overlay === undefined ? null : (
          <View
            testID="composer-overlay"
            accessibilityViewIsModal={!floating}
            style={
              floating
                ? floatingComposer({
                    replying,
                    width,
                    height,
                    available,
                    readerWidth,
                    top: insets.top,
                    colors,
                  })
                : [
                    StyleSheet.absoluteFill,
                    {
                      backgroundColor: colors.surfaceContent,
                      // The composer's own safe area gets no insets on iPad, in any window width,
                      // so the overlay pads here.
                      paddingTop: insets.top,
                      paddingBottom: insets.bottom,
                      paddingLeft: insets.left,
                      paddingRight: insets.right,
                    },
                  ]
            }>
            {composer(overlay)}
          </View>
        )}
      </View>
    </>
  );
}

export default function RootLayout() {
  const savedChoices = useMemo(() => createWindowProfileChoices(), []);
  // The launch restores the scene's place once, above the gate. A notification, Draft or link
  // opened meanwhile ends restoring at once, before its navigation lands.
  const [restoring, setRestoring] = useState(true);
  const stillRestoring = useRef(true);
  const restored = useCallback(() => {
    stillRestoring.current = false;
    setRestoring(false);
  }, []);
  const params = useGlobalSearchParams<{
    id?: string;
    draft?: string;
    profileId?: string | string[];
  }>();
  const { id, draft, profileId } = params;
  // Keep the owner of this exact route above the gate. A new link received during bootstrap
  // names its own target, even when the preceding route belonged to another Product Account.
  const [routeAccount, setRouteAccount] = useState<
    Readonly<{
      params: typeof params;
      account: string;
    }>
  >();
  useEffect(() => {
    // Router reuses params for identical URLs; a delivered link has no preceding account owner. A
    // `mailto:` link routes nowhere, so the route keeps its owner.
    const subscription = Linking.addEventListener('url', ({ url }) => {
      if (isMailLink(url)) {
        return;
      }
      restored();
      setRouteAccount(undefined);
    });
    return () => {
      subscription.remove();
    };
  }, [restored]);
  const link =
    profileId === undefined && id !== undefined ? defaultProfile : profileId;
  return (
    // Frame-by-frame keyboard tracking for the Inbox's keyboard avoidance.
    <KeyboardProvider>
      {/* The window's palettes share Command-K, which Settings' takes over the Inbox's. */}
      <CommandKeyScope>
        <RegistrationGate>
          <InboxProvider>
            <CommandPaletteProvider>
              <OpenedNotifications onTarget={restored} />
              <OpenedMailLinks onTarget={restored} />
              {/* A message or Thread link from before Profiles names none and opens in the Default
                Profile, which owns every mailbox it can name. */}
              <WindowProfileScope
                savedChoices={savedChoices}
                routeAccount={
                  routeAccount?.params === params
                    ? routeAccount.account
                    : undefined
                }
                onRouteAccount={(account) => {
                  setRouteAccount({ params, account });
                }}
                link={link}>
                <RestoringMailShell
                  restoring={restoring}
                  stillRestoring={stillRestoring}
                  linked={link !== undefined}
                  // A launch that opens a Draft, such as its link, keeps it over the saved message.
                  drafting={draft !== undefined}
                  onRestored={restored}
                />
              </WindowProfileScope>
            </CommandPaletteProvider>
          </InboxProvider>
        </RegistrationGate>
      </CommandKeyScope>
    </KeyboardProvider>
  );
}
