import type { openedTarget } from '@private-email/mail-core/notifications';
import type {
  ProfileChoicesStore,
  WindowPlace,
} from '@private-email/mail-core/profile-windows';
import type { NativeSyntheticEvent, ViewProps } from 'react-native';

import {
  commandTarget,
  runWhenOffered,
} from '@private-email/mail-core/commands';
import { inboxFolder } from '@private-email/mail-core/imap-inbox';
import { listedFolder } from '@private-email/mail-core/mailboxes';
import { followOpenedNotifications } from '@private-email/mail-core/notifications';
import { windowProfile } from '@private-email/mail-core/profile-windows';
import { previewInbox } from '@private-email/mail-core/registration-mode';
import { spacing } from '@private-email/mail-core/theme';
import {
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
  Pressable,
  requireNativeComponent,
  StyleSheet,
  View,
} from 'react-native';

import type { OpenDraft, Recovered, ReturnTo } from './composer.tsx';
import type { Selection } from './inbox.tsx';
import type { SavedSearch } from './saved-searches.tsx';
import type { DomainSender } from './settings-window-client.ts';
import type { MailboxView } from './sidebar.tsx';

import { BlockDomainSheet } from './block-domain.tsx';
import {
  CommandBar,
  CommandPaletteProvider,
  floatingInputWidth,
  OutsideClickLayer,
  useCommandRegistry,
} from './command-palette.tsx';
import { useRecoveryOffer } from './composer.tsx';
import {
  askInSheet,
  GlassGroup,
  SFSymbol,
  WindowHeightContext,
} from './design.tsx';
import { DraftComposer } from './evaluation-composer.tsx';
import { FolderChoiceSheet } from './folder-choice.tsx';
import {
  BarOffsetContext,
  createBarOffset,
  MailLinkContext,
} from './inbox-bar.tsx';
import { listWidth } from './inbox-styles.ts';
import { Inbox } from './inbox.tsx';
import { OpenMessageContext, ShowOutboxContext } from './invitation.tsx';
import { useLocalization } from './localization.ts';
import {
  InboxProvider,
  ProfileScope,
  useMailboxes,
  useProfile,
  useLeaveComposer,
} from './mailbox.tsx';
import { LinkConfirmationProvider } from './message-body.tsx';
import { MessageDetail, ReaderToolbarWidthContext } from './message-detail.tsx';
import { createWindowProfileChoices, windowPlaces } from './profile-choices.ts';
import {
  AccountContext,
  RegistrationGate,
  SettingsGate,
} from './registration-gate.tsx';
import { native, registration } from './registration.ts';
import { useSavedSearches } from './saved-searches.tsx';
import { SelectionOrReader } from './selection.tsx';
import { settingsHost, windowHost } from './settings-window-client.ts';
import { useSettingsRequest } from './settings-window.ts';
import { Mailboxes } from './sidebar.tsx';
import { usePalette } from './theme.ts';

const sidebarWidth = 236;
const sidebarPaneWidth = sidebarWidth + 2 * spacing.s;
// The reader's toolbar row: the Command input at its leading end, clear of the reader's glass
// groups, whose laid-out width the reader reports, at its trailing end.
const commandsWidth = (readerWidth: number, toolbarWidth: number) =>
  Math.max(
    0,
    Math.min(
      floatingInputWidth,
      readerWidth -
        2 * spacing.l -
        (toolbarWidth > 0 ? toolbarWidth + spacing.s : 0),
    ),
  );
// The composer docks across the reading pane's full width at its bottom edge, as the Figma inline
// composer does, at 70% of the panes' height clamped from 420 to 720pt.
const composerHeight = (panesHeight: number) =>
  Math.min(panesHeight, Math.min(720, Math.max(420, panesHeight * 0.7)));

// The window's sidebar pane in AppKit's split view, which lays out its children beside the Inbox.
const NativeSidebar = requireNativeComponent<
  ViewProps & {
    // The pane's width, which the window's sidebar keeps.
    readonly thickness: number;
    readonly onCollapse: (
      event: NativeSyntheticEvent<{ readonly collapsed: boolean }>,
    ) => void;
    // Where the Inbox pane begins in the window, through each frame of AppKit's animation.
    readonly onInset: (
      event: NativeSyntheticEvent<{ readonly inset: number }>,
    ) => void;
  }
>('UnwiredSidebar');

const styles = StyleSheet.create({
  fill: { flex: 1 },
  window: { flex: 1 },
  panes: { flex: 1, flexDirection: 'row' },
  // The sidebar's children fill its pane; the host itself takes no space in the Inbox.
  sidebarHost: { position: 'absolute', top: 0, bottom: 0, left: 0, width: 0 },
  sidebarPane: { width: sidebarPaneWidth, height: '100%' },
  // The floating glass sidebar, inset from the pane's edges, with the frames' 18pt corners.
  sidebar: {
    flex: 1,
    margin: spacing.s,
    padding: 0,
    borderRadius: 18,
    borderCurve: 'continuous',
    backgroundColor: 'transparent',
  },
  sidebarBacking: {
    ...StyleSheet.absoluteFill,
    borderRadius: 18,
    borderCurve: 'continuous',
  },
  detail: { flex: 1 },
  composer: {
    position: 'absolute',
    overflow: 'hidden',
    borderTopWidth: StyleSheet.hairlineWidth,
  },
  composerOverlay: { left: 0, right: 0, bottom: 0 },
  toggleTarget: {
    width: 28,
    height: 28,
    alignItems: 'center',
    justifyContent: 'center',
    borderWidth: 2,
    borderRadius: 14,
  },
});

type WindowProps = Readonly<{
  windowId: string;
  // The Mail Profile AppKit restored with the window; a new window names none.
  profile?: string;
  // The token AppKit saves with the window, under which the window keeps its place.
  place?: string;
  // Opened by File › New Message, so it starts a Draft once it can.
  newMessage?: boolean;
  // Opened for a `mailto:` link, which AppKit keeps for it, so it starts a Draft holding the
  // link's fields once it can.
  mailLink?: boolean;
  // Opened for a New Message window's Draft, which its composer opens.
  draft?: string;
}>;

// A Draft returned to a new Inbox window, with the Mail Profile it belongs to.
type Launch = Readonly<{ draft: string; profile: string }>;

// The returned Draft opens once, when its Mail Profile's contents first mount. The window keeps
// it above its gate, so contents remounted after a lock or a Profile switch do not reopen it.
const useLaunch = (draft: string | undefined, profile: string | undefined) => {
  const [launch, setLaunch] = useState<Launch | undefined>(
    draft === undefined || profile === undefined
      ? undefined
      : { draft, profile },
  );
  const launched = useCallback(() => {
    setLaunch(undefined);
  }, []);
  return { launch, launched };
};

// The window's saved place applies once, when contents of its Mail Profile first mount. The window
// keeps whether it has applied above its gate, like the returned Draft.
const usePlaceRestore = () => {
  const [restoring, setRestoring] = useState(true);
  const restored = useCallback(() => {
    setRestoring(false);
  }, []);
  return { restoring, restored };
};

// The window's place, kept under `token` for the Mail Profile the window keeps, so another Profile
// shown meanwhile neither restores nor replaces it. Only a window AppKit restored reads its place,
// until the place applies; its contents wait while `reading`. A targeted message wins over it.
const useWindowPlace = ({
  account,
  token,
  restoring,
  restored,
  link,
  profile,
  kept,
}: Readonly<{
  account: string;
  token: string | undefined;
  restoring: boolean;
  restored: string | undefined;
  link: string | undefined;
  profile: string;
  kept: string;
}>) => {
  const [saved, setSaved] = useState<{
    readonly account: string;
    readonly place: WindowPlace | undefined;
  }>();
  const reads =
    restoring &&
    restored !== undefined &&
    account !== '' &&
    token !== undefined;
  useEffect(() => {
    if (!reads) {
      return undefined;
    }
    let current = true;
    const read = async () => {
      const place = await windowPlaces.read(account, token);
      if (current) {
        setSaved({ account, place });
      }
    };
    void read();
    return () => {
      current = false;
    };
  }, [reads, account, token]);
  const save = useCallback(
    (place: WindowPlace) => {
      if (token !== undefined && account !== '') {
        void windowPlaces.save(account, token, place);
      }
    },
    [account, token],
  );
  const place = reads && saved?.account === account ? saved.place : undefined;
  return {
    reading: reads && saved?.account !== account,
    initialPlace:
      link === undefined && place?.profile === profile ? place : undefined,
    onPlace: profile === kept ? save : undefined,
  };
};

// The window's view and selected message, from a targeted message or the place it restores, kept
// whenever they change. A restored message stays selected only if the list, read from this
// device, still has it; a restored IMAP folder is read again once its mailbox opens, as choosing
// it in the sidebar does.
const useWindowView = ({
  initialSelection,
  initialOutbox,
  initialPlace,
  onInitialPlace,
  onPlace,
}: Readonly<{
  initialSelection: Selection | undefined;
  initialOutbox: boolean;
  initialPlace: WindowPlace | undefined;
  onInitialPlace: () => void;
  onPlace: ((place: WindowPlace) => void) | undefined;
}>) => {
  const profile = useProfile();
  const mailboxes = useMailboxes();
  const [selected, setSelected] = useState<Selection | undefined>(
    initialSelection ?? initialPlace?.selected,
  );
  const [checking, setChecking] = useState(
    initialPlace?.selected !== undefined,
  );
  const [view, setView] = useState<MailboxView>(
    initialOutbox ? { outbox: true } : (initialPlace?.view ?? {}),
  );
  const restoredSelection = useCallback((listed: boolean) => {
    setChecking(false);
    if (!listed) {
      setSelected(undefined);
    }
  }, []);
  useEffect(() => {
    if (initialPlace !== undefined) {
      onInitialPlace();
    }
  }, [initialPlace, onInitialPlace]);
  useEffect(() => {
    onPlace?.({
      profile,
      view,
      ...(selected === undefined ? {} : { selected }),
    });
  }, [onPlace, profile, view, selected]);
  const reopening = useRef(initialPlace?.view);
  useEffect(() => {
    const restored = reopening.current;
    const mailbox = mailboxes.find(({ id }) => id === restored?.mailbox);
    if (restored === undefined || mailbox?.state.kind !== 'ready') {
      return;
    }
    reopening.current = undefined;
    const { folder, dropped } = listedFolder([mailbox], restored);
    if (!dropped && folder !== inboxFolder && 'openFolder' in mailbox.inbox) {
      void mailbox.inbox.openFolder(folder);
    }
  }, [mailboxes]);
  return {
    selected,
    setSelected,
    view,
    setView,
    onRestoredSelection: checking ? restoredSelection : undefined,
  };
};

// The Inbox windows a New Message window's Draft can return to, by window identifier: the Mail
// Profile each shows, and how it takes the Draft.
const returnTargets = new Map<
  string,
  Readonly<{ profile: string; receive: ReturnTo }>
>();

// The Draft returns to the Inbox window it was expanded from while that window shows its Mail
// Profile, otherwise to another Inbox window of the Profile.
const returnTarget = (profile: string, origin: string) => {
  const own = returnTargets.get(origin);
  if (own?.profile === profile) {
    return { window: origin, receive: own.receive };
  }
  const other = [...returnTargets].find(
    ([, target]) => target.profile === profile,
  );
  return other && { window: other[0], receive: other[1].receive };
};

// A switcher's Profile, a notification's targeted message or a tapped Outbox notification's
// Profile, whose Outbox shows, owned by the window above its gate and kept only for the Product
// Account it was made in.
type OpenedChoice =
  | NonNullable<ReturnType<typeof openedTarget>>
  | Readonly<{ profile: string; outbox: true }>;
type ProfileChoice = Readonly<{
  account: string;
  choice: string | OpenedChoice;
}>;

// The message a notification opened in the window, or whether one opened its Outbox.
const openedBy = (choice: ProfileChoice['choice'] | undefined) => {
  if (choice === undefined || typeof choice === 'string') {
    return { opened: undefined, outbox: false };
  }
  return 'outbox' in choice
    ? { opened: undefined, outbox: true }
    : { opened: choice, outbox: false };
};

export function PreviewWindow({
  windowId,
  profile,
  place,
  draft,
}: WindowProps) {
  const [choice, setChoice] = useState<ProfileChoice>();
  const savedChoices = useMemo(() => createWindowProfileChoices(), []);
  const { launch, launched } = useLaunch(draft, profile);
  const { restoring, restored } = usePlaceRestore();
  return (
    <CommandPaletteProvider windowId={windowId}>
      <ProfileWindow
        windowId={windowId}
        profile={profile}
        place={place}
        restoring={restoring}
        onRestored={restored}
        launch={launch}
        onLaunched={launched}
        choice={choice}
        savedChoices={savedChoices}
        onChoose={setChoice}
      />
    </CommandPaletteProvider>
  );
}

// The window's Mail Profile: the one its switcher or a tapped notification chose, then the one
// AppKit restored, then the Startup Profile, then the Default Profile. AppKit saves the chosen or
// restored Profile with the window, so an unlisted restored Profile returns once it is listed.
// The window's place is kept for the Profile it keeps, so another Profile shown meanwhile neither
// restores nor replaces it.
function ProfileWindow({
  windowId,
  profile: restored,
  place: token,
  restoring,
  onRestored,
  launch,
  onLaunched,
  choice,
  savedChoices,
  onChoose,
}: {
  readonly windowId: string;
  readonly profile: string | undefined;
  readonly place: string | undefined;
  readonly restoring: boolean;
  readonly onRestored: () => void;
  readonly launch?: Launch | undefined;
  readonly onLaunched?: () => void;
  readonly choice: ProfileChoice | undefined;
  readonly savedChoices: ProfileChoicesStore;
  readonly onChoose: (choice: ProfileChoice) => void;
}) {
  const account = use(AccountContext);
  const profiles = account?.profiles;
  const owner = account?.account ?? '';
  // Another Product Account's choice never names this one's Profile.
  const current = choice?.account === owner ? choice.choice : undefined;
  const { opened, outbox } = openedBy(current);
  const choose = (next: ProfileChoice['choice']) => {
    onChoose({ account: owner, choice: next });
  };
  const choices = useSyncExternalStore(savedChoices.subscribe, () =>
    savedChoices.getSnapshot(owner),
  );
  useEffect(() => {
    if (savedChoices.getSnapshot(owner) === undefined) {
      void savedChoices.load(owner);
    }
  }, [owner, savedChoices]);
  const link = typeof current === 'string' ? current : current?.profile;
  const profile = windowProfile({
    link,
    restored,
    startup: choices?.startup,
    profiles: profiles ?? [],
  });
  const kept = link ?? restored ?? profile;
  useEffect(() => {
    windowHost()?.setWindowProfile(`inbox-window-${windowId}`, kept);
  }, [windowId, kept]);
  const { reading, initialPlace, onPlace } = useWindowPlace({
    account: owner,
    token,
    restoring,
    restored,
    link,
    profile,
    kept,
  });
  // A new window waits for the saved Startup Profile, and a restored one for its place.
  if (
    (choices === undefined && link === undefined && restored === undefined) ||
    reading
  ) {
    return null;
  }
  return (
    <InboxProvider>
      <ProfileScope profile={profile}>
        <WindowContents
          windowId={windowId}
          initialDraft={launch?.profile === profile ? launch.draft : undefined}
          onInitialDraft={onLaunched}
          initialSelection={opened}
          initialOutbox={outbox}
          initialPlace={initialPlace}
          onInitialPlace={onRestored}
          onPlace={onPlace}
          onOpenProfile={choose}
          onProfile={choose}
        />
      </ProfileScope>
    </InboxProvider>
  );
}

function SidebarToggle({
  shown,
  onPress,
}: {
  readonly shown: boolean;
  readonly onPress: () => void;
}) {
  const colors = usePalette();
  const { t } = useLocalization();
  const [focused, setFocused] = useState(false);
  return (
    <Pressable
      accessibilityLabel={t(
        shown ? 'native.hideSidebar' : 'native.showSidebar',
      )}
      accessibilityRole="button"
      // The control's accent/ink ring replaces the system focus ring.
      enableFocusRing={false}
      focusable
      onBlur={() => {
        setFocused(false);
      }}
      onFocus={() => {
        setFocused(true);
      }}
      onPress={onPress}
      style={({ pressed }) => [
        styles.toggleTarget,
        {
          backgroundColor: pressed
            ? colors.accentSelectionSubtle
            : 'transparent',
          borderColor: focused ? colors.accentInk : 'transparent',
        },
      ]}>
      <SFSymbol
        name="sidebar.leading"
        color={colors.textSecondary}
      />
    </Pressable>
  );
}

// The Saved Search a window's list shows, found by id among its Profile's Saved Searches, so a
// rename or deletion in any window reaches it. Opening one shows its view searched for its query
// through `searchRef`, the list's search; choosing a view closes it and ends its search.
function useSavedSearchView(setView: (view: MailboxView) => void) {
  const searches = useSavedSearches();
  const searchRef = useRef<(text: string) => void>(undefined);
  const [openId, setOpenId] = useState<string>();
  const savedSearch = searches.find(({ id }) => id === openId);
  // Deleted, or another Profile's.
  if (openId !== undefined && savedSearch === undefined) {
    setOpenId(undefined);
  }
  const shown = useRef(false);
  useLayoutEffect(() => {
    shown.current = savedSearch !== undefined;
  });
  const showView = useCallback(
    (next: MailboxView) => {
      if (shown.current) {
        setOpenId(undefined);
        searchRef.current?.('');
      }
      setView(next);
    },
    [setView],
  );
  return {
    searches,
    searchRef,
    savedSearch,
    showView,
    openSavedSearch: (search: SavedSearch) => {
      setView(search.view);
      setOpenId(search.id);
      searchRef.current?.(search.query);
    },
    closeSavedSearch: () => {
      setOpenId(undefined);
    },
  };
}

function WindowContents({
  windowId,
  initialDraft,
  onInitialDraft,
  initialSelection,
  initialOutbox,
  initialPlace,
  onInitialPlace,
  onPlace,
  onOpenProfile,
  onProfile,
}: {
  readonly windowId: string;
  readonly initialDraft: string | undefined;
  readonly onInitialDraft: (() => void) | undefined;
  readonly initialSelection: Selection | undefined;
  // A tapped Outbox notification switched the window to this Profile to show its Outbox.
  readonly initialOutbox: boolean;
  // The view and message the window showed when the app last ran, which it shows again.
  readonly initialPlace: WindowPlace | undefined;
  readonly onInitialPlace: () => void;
  // Keeps the window's view and message whenever they change.
  readonly onPlace: ((place: WindowPlace) => void) | undefined;
  readonly onOpenProfile: (opened: OpenedChoice) => void;
  // Switches only this window to another Mail Profile.
  readonly onProfile: (profile: string) => void;
}) {
  const { selected, setSelected, view, setView, onRestoredSelection } =
    useWindowView({
      initialSelection,
      initialOutbox,
      initialPlace,
      onInitialPlace,
      onPlace,
    });
  // The window's one composer overlays the reader while it is open.
  const [composing, setComposing] = useState(initialDraft);
  useEffect(() => {
    if (initialDraft !== undefined) {
      onInitialDraft?.();
    }
  }, [initialDraft, onInitialDraft]);
  // The composer recovery record restored, while its composer is open under Draft `id`, which
  // follows the composer to a conflicting copy.
  const [recovered, setRecovered] = useState<{
    readonly record: Recovered;
    readonly id: string;
  }>();
  if (recovered !== undefined && composing !== recovered.id) {
    setRecovered(undefined);
  }
  const recoveryAnchor = useRecoveryOffer(composing, (restored) => {
    setComposing(restored.version.id);
    setRecovered({ record: restored, id: restored.version.id });
  });
  const [panes, setPanes] = useState({ width: 0, height: 0 });
  // Half the sidebar's visible width, which only the floating bar follows through the animation.
  const barOffset = useMemo(() => createBarOffset(), []);
  const [toolbarWidth, setToolbarWidth] = useState(0);
  const {
    searches,
    searchRef,
    savedSearch,
    showView,
    openSavedSearch,
    closeSavedSearch,
  } = useSavedSearchView(setView);
  const showOutbox = useCallback(() => {
    showView({ outbox: true });
    searchRef.current?.('');
  }, [showView, searchRef]);
  // AppKit owns the sidebar's collapse, including by window resizing; the toggle follows it.
  const [collapsed, setCollapsed] = useState(false);
  const inbox = useMailboxes().find(
    (mailbox) => mailbox.id === selected?.mailbox,
  )?.inbox;
  const colors = usePalette();
  const profile = useProfile();
  const leave = useLeaveComposer();
  const registry = useCommandRegistry();
  const { t } = useLocalization();
  // A New Message window's Draft returns to this window's composer. A Draft already open there is
  // saved first, once the person agrees; a composer opened meanwhile keeps the Draft in Drafts.
  const composingNow = useRef(composing);
  const openDraft = useRef<OpenDraft>(undefined);
  const receive = useRef<ReturnTo>(undefined);
  useLayoutEffect(() => {
    composingNow.current = composing;
    receive.current = async () => {
      const { current } = openDraft;
      if (composingNow.current !== undefined) {
        if (current === undefined) {
          return undefined;
        }
        const question = askInSheet(recoveryAnchor.current, {
          title: t('drafts.return.busyTitle'),
          detail: t('drafts.return.busyDetail', { title: current.title() }),
          buttons: [t('drafts.return.saveOther'), t('common.cancel')],
          symbol: { name: 'square.and.pencil', color: colors.textSecondary },
        });
        if ((await question.answer) !== 0 || !(await current.save())) {
          return undefined;
        }
      }
      return (id: string) => {
        if (composingNow.current === undefined) {
          setComposing(id);
        }
      };
    };
  });
  useEffect(() => {
    const window = `inbox-window-${windowId}`;
    const target = {
      profile,
      receive: async () => receive.current?.(),
    };
    returnTargets.set(window, target);
    return () => {
      if (returnTargets.get(window) === target) {
        returnTargets.delete(window);
      }
    };
  }, [windowId, profile]);
  // A tapped New Mail Notification selects its message in this window's Inbox when the window
  // shows its Mail Profile; native code brings the window forward. Its Reply then starts a reply
  // as soon as the message's reader offers one. A tapped Outbox notification shows its Profile's
  // Outbox.
  useEffect(() => {
    if (!previewInbox) {
      return followOpenedNotifications(native(), windowId, {
        snapshot: () => registration.getSnapshot().snapshot,
        leave,
        open: (target, reply, current) => {
          if (target.profile === profile) {
            setComposing(undefined);
            showView({});
            setSelected({ mailbox: target.mailbox, id: target.id });
          } else {
            onOpenProfile(target);
          }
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
        openOutbox: (target) => {
          if (target === profile) {
            setComposing(undefined);
            showOutbox();
          } else {
            onOpenProfile({ profile: target, outbox: true });
          }
        },
      });
    }
  }, [
    windowId,
    profile,
    leave,
    onOpenProfile,
    registry,
    setSelected,
    showView,
    showOutbox,
  ]);
  // Opening a Draft from either pane shows it in the window's composer, over the reader.
  const compose = (id: string) => {
    setComposing(id);
  };
  const switchProfile = async (next: string) => {
    if (await leave()) {
      onProfile(next);
    }
  };
  // Either pane closes the reader when its message leaves the Inbox.
  const close = () => {
    setSelected(undefined);
  };
  const toggle = (
    <SidebarToggle
      shown={!collapsed}
      onPress={() => {
        windowHost()?.toggleSidebar(`inbox-window-${windowId}`);
      }}
    />
  );
  return (
    <WindowHeightContext value={panes.height}>
      <View
        testID={`inbox-window-${windowId}`}
        style={styles.fill}>
        <NativeSidebar
          thickness={sidebarPaneWidth}
          onCollapse={({ nativeEvent }) => {
            setCollapsed(nativeEvent.collapsed);
          }}
          onInset={({ nativeEvent }) => {
            barOffset.set(nativeEvent.inset / 2);
          }}
          style={styles.sidebarHost}>
          <View
            style={[
              styles.sidebarPane,
              // The window's own surface shows around the floating glass sidebar, as in the frames.
              { backgroundColor: colors.surfaceContent },
            ]}>
            <GlassGroup
              style={[styles.sidebar, { boxShadow: colors.largeGlassShadow }]}>
              <View
                style={[
                  styles.sidebarBacking,
                  { backgroundColor: colors.materialSidebarBacking },
                ]}
              />
              <Mailboxes
                toggle={collapsed ? undefined : toggle}
                view={view}
                onView={showView}
                savedSearches={searches}
                savedSearch={savedSearch}
                onSavedSearch={openSavedSearch}
                onProfile={(next) => {
                  void switchProfile(next);
                }}
              />
            </GlassGroup>
            <OutsideClickLayer />
          </View>
        </NativeSidebar>
        <LinkConfirmationProvider
          inbox={inbox}
          ids={selected === undefined ? [] : [selected.id]}>
          <View
            ref={recoveryAnchor}
            style={[styles.window, { backgroundColor: colors.surfaceContent }]}>
            <View
              testID={`window-panes-${windowId}`}
              onLayout={({ nativeEvent }) => {
                setPanes({
                  width: nativeEvent.layout.width,
                  height: nativeEvent.layout.height,
                });
              }}
              style={styles.panes}>
              <BarOffsetContext value={barOffset}>
                <Inbox
                  composing={composing}
                  leading={collapsed ? toggle : undefined}
                  sidebarShown={!collapsed}
                  reader={
                    <View
                      // The reader's toolbar and the rest left uncovered stay interactive above the
                      // overlay.
                      style={[
                        styles.detail,
                        { backgroundColor: colors.surfaceContent },
                      ]}>
                      <ReaderToolbarWidthContext value={setToolbarWidth}>
                        {/* Another message of the same mailbox replaces the reader's, beneath an
                            open composer. */}
                        <OpenMessageContext
                          value={(id) => {
                            if (selected !== undefined) {
                              setSelected({ mailbox: selected.mailbox, id });
                            }
                          }}>
                          <ShowOutboxContext value={showOutbox}>
                            <SelectionOrReader>
                              <MessageDetail
                                id={selected?.id}
                                mailbox={selected?.mailbox}
                                folder={selected?.folder}
                                onClose={close}
                                onCompose={compose}
                              />
                            </SelectionOrReader>
                          </ShowOutboxContext>
                        </OpenMessageContext>
                      </ReaderToolbarWidthContext>
                      {composing === undefined ? null : (
                        <View
                          testID="composer-overlay"
                          style={[
                            styles.composer,
                            styles.composerOverlay,
                            {
                              height: composerHeight(panes.height),
                              borderColor: colors.separator,
                              boxShadow: colors.menuShadow,
                            },
                          ]}>
                          <DraftComposer
                            id={composing}
                            recovered={recovered?.record}
                            onClose={() => {
                              setComposing(undefined);
                            }}
                            // Expand moves the saved Draft into its own New Message window.
                            onExpand={(id) => {
                              windowHost()?.openComposer(
                                id,
                                profile,
                                `inbox-window-${windowId}`,
                              );
                              setComposing(undefined);
                            }}
                            onOpenDraft={(open) => {
                              openDraft.current = open;
                            }}
                            onRebind={(id) => {
                              setRecovered(
                                (current) => current && { ...current, id },
                              );
                              setComposing(id);
                            }}
                          />
                        </View>
                      )}
                    </View>
                  }
                  selected={selected}
                  onClose={close}
                  onRestoredSelection={onRestoredSelection}
                  onCompose={compose}
                  onSelectBehindComposer={
                    composing === undefined ? undefined : setSelected
                  }
                  onSelect={(selection) => {
                    setComposing(undefined);
                    setSelected(selection);
                  }}
                  onView={showView}
                  view={view}
                  searchRef={searchRef}
                  savedSearch={savedSearch}
                  onSavedSearchClosed={closeSavedSearch}
                />
              </BarOffsetContext>
            </View>
            <CommandBar
              floating={{
                left: listWidth + spacing.l,
                availableWidth: Math.max(
                  0,
                  panes.width - listWidth - 2 * spacing.l,
                ),
                width: commandsWidth(panes.width - listWidth, toolbarWidth),
              }}
            />
          </View>
        </LinkConfirmationProvider>
      </View>
    </WindowHeightContext>
  );
}

const accountOwner = () => {
  const { snapshot } = registration.getSnapshot();
  return snapshot.kind === 'signed-out' ? undefined : snapshot.productAccountId;
};

export function InboxWindow({
  windowId,
  profile,
  place,
  newMessage,
  mailLink,
  draft,
}: WindowProps) {
  const [choice, setChoice] = useState<ProfileChoice>();
  const savedChoices = useMemo(() => createWindowProfileChoices(), []);
  const { launch, launched } = useLaunch(draft, profile);
  const { restoring, restored } = usePlaceRestore();
  // Above the gate, so contents remounted after a lock or a Profile switch never take it again.
  // The link belongs to the Startup Profile of the first Product Account signed in when it arrived
  // or afterwards, as by cold-launch restoration: that account's signing out, or choosing another
  // Profile in the window, drops it rather than giving it to another.
  const waitingLink = useRef<{ owner: string | undefined } | undefined>(
    mailLink === true ? { owner: accountOwner() } : undefined,
  );
  // Taking the link also removes AppKit's copy, so a dropped link is gone from memory too.
  const [linkWaiting, setLinkWaiting] = useState(mailLink === true);
  const takeLink = useCallback(async () => {
    const waiting = waitingLink.current;
    waitingLink.current = undefined;
    setLinkWaiting(false);
    return waiting === undefined
      ? undefined
      : ((await windowHost()?.takeMailLink(`inbox-window-${windowId}`)) ??
          undefined);
  }, [windowId]);
  useEffect(
    () =>
      registration.subscribe(() => {
        const waiting = waitingLink.current;
        const current = accountOwner();
        if (waiting?.owner === undefined) {
          waitingLink.current = waiting && { owner: current };
        } else if (current !== waiting.owner) {
          void takeLink();
        }
      }),
    [takeLink],
  );
  const choose = useCallback(
    (next: ProfileChoice) => {
      void takeLink();
      setChoice(next);
    },
    [takeLink],
  );
  // The window's Command Palette stays above the gate, so the account page keeps it.
  return (
    <CommandPaletteProvider
      windowId={windowId}
      pending={
        newMessage === true || mailLink === true ? 'newMessage' : undefined
      }>
      <MailLinkContext value={{ take: takeLink, waiting: linkWaiting }}>
        <RegistrationGate>
          <ProfileWindow
            windowId={windowId}
            profile={profile}
            place={place}
            restoring={restoring}
            onRestored={restored}
            launch={launch}
            onLaunched={launched}
            choice={choice}
            savedChoices={savedChoices}
            onChoose={choose}
          />
        </RegistrationGate>
      </MailLinkContext>
    </CommandPaletteProvider>
  );
}

// A New Message window: the Draft Expand moved out of an Inbox window's composer, alone in its own
// window. Closing it runs the composer's own Close guards, as in the Inbox window, and brings its
// Inbox window forward; Save Draft returns the Draft to that window's composer, or to a new Inbox
// window of its Mail Profile when none shows it.
export function ComposerWindow({
  windowId,
  draft,
  profile,
  origin,
}: {
  readonly windowId: string;
  readonly draft: string;
  readonly profile: string;
  // The Inbox window it was expanded from; a notification's Draft has none, and closes in place.
  readonly origin?: string | undefined;
}) {
  const identifier = `composer-window-${windowId}`;
  const [id, setId] = useState(draft);
  const colors = usePalette();
  const { t } = useLocalization();
  const returnTo = async (from: string) => {
    const target = returnTarget(profile, from);
    if (target === undefined) {
      return (saved: string) => {
        windowHost()?.openInbox(profile, saved);
      };
    }
    windowHost()?.focusWindow(target.window);
    const take = await target.receive();
    if (take === undefined) {
      windowHost()?.focusWindow(identifier);
    }
    return take;
  };
  return (
    <CommandPaletteProvider
      windowId={windowId}
      identifier={identifier}>
      <InboxProvider>
        <ProfileScope profile={profile}>
          <View
            style={[styles.window, { backgroundColor: colors.surfaceContent }]}>
            <DraftComposer
              id={id}
              onClose={() => {
                const target =
                  origin === undefined
                    ? undefined
                    : returnTarget(profile, origin);
                if (target !== undefined) {
                  windowHost()?.focusWindow(target.window);
                }
                windowHost()?.finishClose(identifier, true);
              }}
              onRebind={setId}
              returnTo={
                origin === undefined ? undefined : async () => returnTo(origin)
              }
              renderToolbar={(from, actions) => (
                <CommandBar
                  title={t('drafts.newMessage')}
                  from={from}
                  actions={actions}
                />
              )}
            />
          </View>
        </ProfileScope>
      </InboxProvider>
    </CommandPaletteProvider>
  );
}

// The New Message window closes, rather than showing account pages, once no Inbox can open.
export function ComposerWindowRoot(
  props: Parameters<typeof ComposerWindow>[0],
) {
  const identifier = `composer-window-${props.windowId}`;
  const close = useCallback(() => {
    windowHost()?.finishClose(identifier, true);
  }, [identifier]);
  return (
    <RegistrationGate onClose={close}>
      <ComposerWindow {...props} />
    </RegistrationGate>
  );
}

// An IMAP connection's Spam and Trash choice, in the sheet Choose Folders… opens on an Inbox or
// Settings window; the sheet ends rather than showing account pages once no Inbox can open.
export function FolderChoiceWindowRoot({
  window,
  connection,
  profile,
  inbox,
  ...gate
}: Omit<Parameters<typeof RegistrationGate>[0], 'children' | 'onClose'> & {
  readonly window: string;
  readonly connection: string;
  readonly profile: string;
  // The Inbox's mailboxes, drafts and Outbox, which default to this process's.
  readonly inbox?: Omit<Parameters<typeof InboxProvider>[0], 'children'>;
}) {
  const close = useCallback(() => {
    windowHost()?.closeSheet(window);
  }, [window]);
  return (
    <RegistrationGate
      {...gate}
      onClose={close}>
      <InboxProvider {...inbox}>
        <ProfileScope profile={profile}>
          <FolderChoiceSheet
            window={window}
            connection={connection}
          />
        </ProfileScope>
      </InboxProvider>
    </RegistrationGate>
  );
}

// Block Domain…'s sheet on an Inbox window; it ends rather than showing account pages once no
// Inbox can open.
export function BlockDomainWindowRoot({
  window,
  sender,
  ...gate
}: Omit<Parameters<typeof RegistrationGate>[0], 'children' | 'onClose'> & {
  readonly window: string;
  readonly sender: DomainSender;
}) {
  const close = useCallback(() => {
    windowHost()?.closeSheet(window);
  }, [window]);
  return (
    <RegistrationGate
      {...gate}
      onClose={close}>
      <BlockDomainSheet
        window={window}
        sender={sender}
      />
    </RegistrationGate>
  );
}

const focusInbox = () => {
  settingsHost()?.focusInbox();
};
const closeSettings = () => {
  settingsHost()?.closeSettings();
};

// The Settings window, which AppKit opens with Command-, and every Inbox window's Settings entry
// points open; its Command Palette offers the way back to an Inbox window.
export function SettingsWindowRoot({
  inbox,
  ...props
}: Omit<
  Parameters<typeof SettingsGate>[0],
  'request' | 'onInbox' | 'onClose'
> & {
  // The Inbox's mailboxes, drafts and Outbox, which default to this process's; Settings › Email
  // Accounts reads their IMAP folders.
  readonly inbox?: Omit<Parameters<typeof InboxProvider>[0], 'children'>;
}) {
  const request = useSettingsRequest();
  return (
    <CommandPaletteProvider
      windowId="settings"
      identifier="settings-window">
      <InboxProvider {...inbox}>
        <SettingsGate
          {...props}
          request={request}
          onInbox={focusInbox}
          onClose={closeSettings}
        />
      </InboxProvider>
    </CommandPaletteProvider>
  );
}
