import type { CommandTarget } from '@private-email/mail-core/commands';
import type { ErrorReporting } from '@private-email/mail-core/error-reporting';
import type {
  ImapInbox,
  ImapMessage,
} from '@private-email/mail-core/imap-inbox';
import type { GmailInbox } from '@private-email/mail-core/inbox-store';
import type { Introduced } from '@private-email/mail-core/introductions';
import type { MailboxConnection } from '@private-email/mail-core/registration';
import type { ResponseKind } from '@private-email/mail-core/responses';
import type { Dispatch, ReactNode, RefObject, SetStateAction } from 'react';
import type { LayoutRectangle } from 'react-native';

import {
  commandTarget,
  expectedCommands,
  responseCommands,
} from '@private-email/mail-core/commands';
import { messageContextMenu } from '@private-email/mail-core/context-menu';
import {
  newMessageSender,
  profileOf,
  recipientsOf,
  sendingMailboxes,
} from '@private-email/mail-core/drafts';
import { canOrganize } from '@private-email/mail-core/gmail-actions';
import { listedMessage } from '@private-email/mail-core/inbox-store';
import { threadMessages } from '@private-email/mail-core/inbox-store';
import { thankedIn } from '@private-email/mail-core/introductions';
import { startResponse } from '@private-email/mail-core/responses';
import { ipadListScale, radius, spacing } from '@private-email/mail-core/theme';
import {
  Component,
  createContext,
  use,
  useEffect,
  useLayoutEffect,
  useMemo,
  useRef,
  useState,
  useSyncExternalStore,
} from 'react';
import {
  ActivityIndicator,
  Platform,
  StyleSheet,
  Text,
  useWindowDimensions,
  View,
} from 'react-native';
import { useSafeAreaInsets } from 'react-native-safe-area-context';
import { SafeAreaView } from 'react-native-screens/experimental';

import type { SavedAttachment } from './message-body.tsx';
import type { ReaderPanel } from './organize.tsx';
import type { Marked } from './organize.tsx';
import type { InboxStore } from './private-storage.ts';

import { Action } from './action.tsx';
import {
  SaveFailedNotice,
  SaveOutcomeToast,
  useSaveOutcome,
} from './attachment-save.tsx';
import {
  CommandInput,
  CommandInputRow,
  RegisterCommands,
  useCommandPalette,
  useMessageCommands,
  usePaletteHeader,
} from './command-palette.tsx';
import {
  ArrowKeys,
  ContextMenu,
  GlassGroup,
  scaledToolbarHeight,
  ToolbarButton,
  useOutcomeAnnouncement,
} from './design.tsx';
import { ErrorReportingContext } from './error-reporting.tsx';
import { ImapMessageBody } from './imap-message-body.tsx';
import {
  ReaderSenderContext,
  ScrollEdge,
  WindowBarContext,
} from './inbox-bar.tsx';
import { barInset } from './inbox-styles.ts';
import { useLocalization, useMessageDateFormat } from './localization.ts';
import { ProfileMailAssistanceGate } from './mail-assistance.tsx';
import { useMailboxList } from './mailbox-state.ts';
import {
  MailboxScope,
  useComposerNavigation,
  useDraftStore,
  useDrafts,
  useDraftsNotice,
  useInbox,
  useInboxActions,
  useMailbox,
  useProfile,
} from './mailbox.tsx';
import {
  AnnouncedFailuresContext,
  AssistanceRow,
  AttachContext,
  BodyUnavailable,
  GmailMessageBody,
  LinkConfirmationProvider,
  QuotedHistoryContext,
  ReaderScrollView,
  SaveOutcomeContext,
  useReaderScrollTo,
  useReaderViewport,
} from './message-body.tsx';
import { MessagePrintScope } from './message-print.tsx';
import { MessageSummary } from './message-summary.tsx';
import {
  MessageActions,
  MessageActionsNotice,
  OrganizeKeysContext,
  ReadWhenOpened,
  readerToolbarInset,
} from './organize.tsx';
import {
  MessageCount,
  MessageHeader,
  ReaderBar,
  ReaderHeader,
} from './reader-chrome.tsx';
import { closeMessageZoom } from './reading.ts';
import {
  AccountContext,
  SettingsCoveredContext,
} from './registration-gate.tsx';
import { ReplySheet } from './reply-sheet.tsx';
import { SidebarToggleContext } from './sidebar-toggle.tsx';
import {
  OfferThankAndReply,
  offerReview,
  ThankAndReplyScope,
} from './thank-and-reply.tsx';
import { textStyles, usePalette } from './theme.ts';
import { MessageTranslation } from './translation.tsx';
import { UnsubscribeBanner, useUnsubscribeToast } from './unsubscribe.tsx';

// On iPhone the reader is a pushed screen with its own header and bottom toolbar, in every
// orientation; on iPad the toolbar sits at the top like the Mac's.
const compact = Platform.OS === 'ios' && !Platform.isPad;
// On iPhone the content runs to the screen's bottom edge beneath the home indicator, and the
// floating toolbar's 52pt glass sits 2pt above the bottom safe area, as the frames place them.
const readerEdges = { top: true, bottom: !compact, left: true, right: true };
const toolbarLift = 2;
// The toolbar the reader's toast sits 12pt above: iPhone's 52pt glass or iPad's scaled bar.
const bottomToolbarHeight = compact ? 52 : scaledToolbarHeight;
// The iPad reader follows the Mac reading pane at 1.15×: 46pt side padding, and the subject 82.8pt
// beneath the safe area, under the toolbar.
const sideInset = compact ? spacing.l : 40 * ipadListScale;
// The iPad Portrait frames halve it beside the 442pt reader, leaving no room for hanging initials.
const portraitInset = { paddingHorizontal: 20 * ipadListScale };
// Only a reader beside the list; a collapsed window's full-width reader keeps the wide inset.
const usePortrait = () => {
  const { width, height } = useWindowDimensions();
  return use(SidebarToggleContext) !== undefined && height > width;
};
const usePortraitInset = () => (usePortrait() ? portraitInset : undefined);
const topToolbarHeight = readerToolbarInset + scaledToolbarHeight;
// The compact iPad window frame's command input in the navigation bar.
const barTitleWidth = 200;
// iPhone's message text fades out over the frames' 140pt Scroll Edge Bottom, beneath the toolbar's
// glass.
const readerEdgeHeight = 140;
// Its stops: clear, then 85% and 97% of the surface.
const readerEdgeAlphas = ['00', 'D9', 'F7'];
// The content's bottom padding lets its last line scroll clear of iPhone's scroll edge, or of a
// regular window's floating bar and on iPhone the home indicator it runs beneath.
const clearsBottom = (bar: boolean, inset: number) => ({
  paddingBottom:
    compact && !bar
      ? readerEdgeHeight
      : (bar ? 52 + 2 * spacing.l : spacing.s) + (compact ? inset : 0),
});
const styles = StyleSheet.create({
  // Takes keys only; it lays out nothing beside the toolbar's buttons.
  responseKeys: { position: 'absolute' },
  fill: { flex: 1 },
  barTitle: { position: 'absolute' },
  // The regular-width toolbar: glass groups at the pane's trailing edge. Groups that wrap in a
  // narrow pane push the content down.
  topToolbar: {
    minHeight: topToolbarHeight,
    zIndex: 1,
    alignItems: 'flex-end',
    paddingTop: readerToolbarInset,
    paddingHorizontal: spacing.l,
  },
  // The compact toolbar floats over the content's bottom edge.
  bottomToolbar: {
    position: 'absolute',
    left: spacing.l,
    right: spacing.l,
    flexDirection: 'row',
    alignItems: 'flex-end',
    justifyContent: 'space-between',
    gap: spacing.s,
  },
  bottomActions: {
    flexShrink: 1,
    flexDirection: 'column-reverse',
    gap: spacing.s,
  },
  content: {
    width: '100%',
    maxWidth: 760,
    alignSelf: 'center',
    paddingHorizontal: sideInset,
    paddingVertical: spacing.s,
    gap: spacing.l,
  },
  // A single message on iPhone lines its sender and body up with a thread's cards, 24pt in, 8pt
  // below its count.
  // It fills the screen, so a body still loading can centre itself in the space left.
  compactContent: {
    flexGrow: 1,
    paddingHorizontal: spacing.xxl,
    gap: spacing.s,
  },
  // On iPad the sender sits 18.4pt beneath the frames' 29pt subject line, which holds the 25pt
  // Reading Subject, so it keeps the frames' y.
  padSingleContent: { paddingTop: spacing.l * ipadListScale + (29 - 25) },
  header: {
    width: '100%',
    maxWidth: 760,
    alignSelf: 'center',
    flexDirection: 'row',
    alignItems: 'center',
    gap: spacing.m,
    paddingHorizontal: compact ? spacing.xl : sideInset,
    paddingTop: compact ? spacing.xl : 72 * ipadListScale - topToolbarHeight,
  },
  headerText: { flex: 1 },
  subject: { ...textStyles.reading.subject },
  metadata: {
    gap: 2,
    paddingTop: 4,
    paddingBottom: 14,
    borderBottomWidth: StyleSheet.hairlineWidth,
  },
  // iPhone's frames draw the 40pt sender header alone, its body 10pt beneath. The message menu's
  // bounds take in the sender's 44pt target, 2pt beyond the header on each side (4pt on iPad), as
  // the native menu only receives touches within them; its padding sits on the content, which the
  // menu would offset twice.
  menu: { marginTop: compact ? -2 : -4 },
  compactMetadata: { paddingVertical: 2 },
  secondary: { ...textStyles.footnote },
  body: { ...textStyles.reading.body },
  empty: {
    flex: 1,
    alignItems: 'center',
    justifyContent: 'center',
    padding: spacing.xl,
    gap: spacing.s,
  },
  emptyTitle: { ...textStyles.headline, textAlign: 'center' },
  emptyDescription: { ...textStyles.body, textAlign: 'center' },
  // iPhone's Thread frame draws each message as a block 16pt wider than the content's 24pt axis on
  // each side, its text on the axis, above a 1pt separator; the iPad's is a card.
  threadMessage: {
    gap: 10,
    paddingVertical: 14,
    paddingHorizontal: spacing.l,
    marginHorizontal: compact ? -spacing.l : 0,
    borderBottomWidth: compact ? 1 : StyleSheet.hairlineWidth,
    borderRadius: compact ? 0 : radius.card,
  },
  // A bar beside the opened message, so it stands out without relying on color. It takes its
  // width from the padding, so the body keeps its width as the palette opens and closes.
  openedMessage: { borderLeftWidth: 4, paddingLeft: spacing.l - 4 },
  // The iPad Portrait frames draw the Thread flat as iPhone's, on the reader's 23pt inset.
  flatMessage: { paddingHorizontal: 0, borderRadius: 0 },
  // On iPhone and in iPad Portrait the tint reaches 16pt beyond the text, which stays on the
  // content's axis.
  compactOpenedMessage: {
    marginHorizontal: -spacing.l,
    paddingRight: spacing.l,
    borderRadius: radius.card,
  },
  readerEdge: { left: 0, right: 0, height: readerEdgeHeight },
});

const singleContent = [
  styles.content,
  compact ? styles.compactContent : styles.padSingleContent,
];

// Keeps the message being read in place while bodies above it load.
const keepVisibleMessage = { minIndexForVisible: 0 };

// Beside the list, its command input serves the reader too; a reader alone keeps its own.
function ReaderCommandRow() {
  return use(SidebarToggleContext) === undefined ? <CommandInputRow /> : null;
}

// iPhone's fade beneath the reader's toolbar. A regular-width window's floating bar brings its own.
function ReaderEdge() {
  return use(WindowBarContext) === undefined ? (
    <ScrollEdge
      style={styles.readerEdge}
      alphas={readerEdgeAlphas}
    />
  ) : null;
}

// Nothing selected, or a message that is not in any open mailbox.
function EmptyDetail({ id }: { readonly id: string | undefined }) {
  const colors = usePalette();
  const { t } = useLocalization();
  const header = usePaletteHeader();
  return (
    <SafeAreaView
      // The frames centre No Thread Selected down to the window's bottom edge.
      edges={{ top: true, bottom: Boolean(id), left: true, right: true }}
      style={[styles.fill, { backgroundColor: colors.surfaceContent }]}>
      <ReaderCommandRow />
      <View
        style={styles.empty}
        {...header.swipe}>
        <Text
          accessibilityRole="header"
          style={
            id
              ? [styles.emptyTitle, { color: colors.textPrimary }]
              : [styles.emptyDescription, { color: colors.textSecondary }]
          }
          {...header.action}>
          {id ? t('message.unavailable') : t('message.empty')}
        </Text>
        {id ? (
          <Text
            style={[styles.emptyDescription, { color: colors.textSecondary }]}>
            {t('message.chooseAnother')}
          </Text>
        ) : null}
      </View>
    </SafeAreaView>
  );
}

// Starts a Draft from the reader's mailbox when it can send, or the first one that can, with a
// copy of a Downloaded Attachment. The Draft keeps the bytes, never the mailbox they came from.
// Without `onCompose`, as beneath an open composer, it offers nothing but keeps the reader mounted.
function AttachToNewMessage({
  onCompose,
  children,
}: {
  readonly onCompose: ((id: string) => void) | undefined;
  readonly children: ReactNode;
}) {
  const store = useDraftStore();
  const drafts = useDrafts();
  const navigation = useComposerNavigation();
  const account = use(AccountContext);
  const mailbox = useMailbox();
  const { t } = useLocalization();
  const colors = usePalette();
  const mounted = useRef(true);
  const attaching = useRef(false);
  const [failed, setFailed] = useState(false);
  useOutcomeAnnouncement(
    failed ? t('attachment.attachFailed') : undefined,
    false,
  );
  useDraftsNotice();
  // Only open Draft storage and an eligible sender in the reader's Mail Profile can start a new
  // message.
  const mailboxes = account?.mailboxes ?? [];
  const canSend =
    onCompose !== undefined &&
    newMessageSender(
      mailboxes,
      profileOf(mailbox?.id, mailboxes),
      mailbox?.id,
    ) !== undefined;
  useLayoutEffect(() => {
    mounted.current = true;
    return () => {
      mounted.current = false;
    };
  }, []);
  const attach = async (saved: () => Promise<SavedAttachment | undefined>) => {
    if (!mounted.current || attaching.current) {
      return;
    }
    if (mailbox === undefined) {
      return;
    }
    attaching.current = true;
    setFailed(false);
    try {
      const draft = await navigation.attachReceived(store, {
        mailbox: mailbox.id,
        mailboxes,
        saved,
        // Try Again keeps a file that wasn't added.
        keep: true,
      });
      if (mounted.current && draft !== undefined) {
        onCompose?.(draft);
      }
    } catch {
      // Keep the reader usable if an unexpected host operation rejects, and say so. An undefined
      // result can mean a later destination was chosen, the open composer stayed open, or its
      // Draft/account disappeared. Non-ready storage has its own subscribed feedback below.
      if (mounted.current) {
        setFailed(true);
      }
    }
    // Not in `finally`: React Compiler cannot compile a finally clause, and the catch above
    // handles every rejection.
    attaching.current = false;
  };
  return (
    <AttachContext
      value={
        canSend && drafts.kind === 'ready'
          ? (saved) => {
              void attach(saved);
            }
          : undefined
      }>
      {canSend && (drafts.kind === 'locked' || drafts.kind === 'failed') ? (
        <View>
          <View
            accessible
            accessibilityLabel={
              drafts.kind === 'locked'
                ? t('drafts.listLocked')
                : t('drafts.listFailed')
            }
            accessibilityLiveRegion="polite"
            accessibilityRole="alert">
            <Text style={[styles.secondary, { color: colors.textPrimary }]}>
              {drafts.kind === 'locked'
                ? t('drafts.listLocked')
                : t('drafts.listFailed')}
            </Text>
          </View>
          <Action
            label={t('common.retry')}
            onPress={() => {
              void store.load();
            }}
          />
        </View>
      ) : null}
      {failed ? (
        <View
          accessible
          accessibilityLabel={t('attachment.attachFailed')}
          accessibilityLiveRegion="polite"
          accessibilityRole="alert">
          <Text style={[styles.secondary, { color: colors.textPrimary }]}>
            {t('attachment.attachFailed')}
          </Text>
        </View>
      ) : null}
      {children}
    </AttachContext>
  );
}

export function MessageDetail({
  mailbox,
  id,
  folder,
  onClose,
  onCompose,
}: {
  // The mailbox the message belongs to; Gmail message IDs are unique only within it.
  readonly mailbox: string | undefined;
  readonly id: string | undefined;
  // The Gmail view the message was chosen in, when not the Inbox.
  readonly folder?: string | undefined;
  // Leaves the reader after its message leaves the Inbox.
  readonly onClose?: (() => void) | undefined;
  // Opens a Draft the reader started, such as one with a received attachment.
  readonly onCompose?: ((id: string) => void) | undefined;
}) {
  const profile = useProfile();
  if (mailbox === undefined || id === undefined) {
    return <EmptyDetail id={id} />;
  }
  return (
    <MailboxScope
      id={mailbox}
      fallback={<EmptyDetail id={id} />}>
      <ProfileMailAssistanceGate profile={profile}>
        {/* Each message starts with its own reader state, such as a closed toolbar panel. */}
        <AttachToNewMessage
          key={`${mailbox}/${id}`}
          onCompose={onCompose}>
          <MailboxMessage
            id={id}
            folder={folder}
            onClose={onClose}
            onCompose={onCompose}
          />
        </AttachToNewMessage>
      </ProfileMailAssistanceGate>
    </MailboxScope>
  );
}

// A listed message, or an online search result, which opens here though the Inbox does not list it.
const shownMessage = (state: ReturnType<typeof useInbox>, id: string) => {
  if (state.kind !== 'ready') {
    return undefined;
  }
  return (
    ('sync' in state
      ? listedMessage(state, id)
      : state.messages.find((item) => item.id === id)) ??
    ('found' in state ? state.found?.find((item) => item.id === id) : undefined)
  );
};

// The reader's header where the compact Back header is absent: the subject and the gestures that
// open the Command Palette. A reader shown alone in a compact iPad window puts its command input in
// the navigation bar, between Back and the bar's trailing end.
function RegularHeader({ subject }: { readonly subject: string }) {
  const colors = usePalette();
  const header = usePaletteHeader();
  const besideList = use(SidebarToggleContext) !== undefined;
  const inset = usePortraitInset();
  const { width } = useWindowDimensions();
  return (
    <View
      style={[styles.header, inset]}
      {...header.swipe}>
      <View
        accessible
        accessibilityLabel={subject}
        accessibilityRole="header"
        style={styles.headerText}
        {...header.action}>
        <Text
          selectable
          style={[styles.subject, { color: colors.textPrimary }]}>
          {subject}
        </Text>
      </View>
      {besideList || compact ? null : (
        <ReaderBar>
          {/* The bar takes one native view at its own size as its title. */}
          <View
            collapsable={false}
            style={[
              styles.barTitle,
              { width: Math.min(barTitleWidth, width - 2 * barInset) },
            ]}>
            <CommandInput bar />
          </View>
        </ReaderBar>
      )}
    </View>
  );
}

// The response controls live in the fixed toolbar; their failure shows in the reader's scrolling
// content, for the message it belongs to.
type ResponseStatus = Readonly<{ id: string; kind: 'failed' }> | undefined;
const ResponseStatusContext = createContext<
  Dispatch<SetStateAction<ResponseStatus>> | undefined
>(undefined);

function ResponseStatusNotice({
  status,
  id,
}: {
  readonly status: ResponseStatus;
  // The shown message; a status reported for another one stays hidden.
  readonly id: string;
}) {
  const colors = usePalette();
  const { t } = useLocalization();
  const shown = status !== undefined && status.id === id;
  useOutcomeAnnouncement(
    shown ? t('message.respondFailed') : undefined,
    false,
    status,
  );
  if (!shown) {
    return null;
  }
  return (
    <Text
      accessibilityLiveRegion="polite"
      accessibilityRole="alert"
      style={[styles.secondary, { color: colors.textPrimary }]}>
      {t('message.respondFailed')}
    </Text>
  );
}

// The introduction iPad's More offers Thank and Reply for, as `sender` received it (#3999). iPhone's
// Reply sheet has no place for it yet (#4000).
const introductionIn = (
  subject: string,
  source: Pick<Parameters<typeof thankedIn>[0], 'headers'> | undefined,
  {
    sender,
    mailboxes,
  }: Readonly<{
    sender: MailboxConnection;
    mailboxes: readonly MailboxConnection[];
  }>,
) =>
  compact || source === undefined
    ? undefined
    : thankedIn(
        { subject, headers: source.headers },
        sender.address,
        // Only the sending Mail Profile's own addresses are this person's.
        mailboxes
          .filter(({ profile }) => profile === sender.profile)
          .map(({ address }) => address),
      );

// Reply, Reply All and Forward, once an opened message's body and headers are read. A response
// always sends from the reader's own mailbox; one that cannot send offers none.
function ResponseActions({
  message,
  onCompose,
  onPanel,
}: {
  readonly message: NonNullable<ReturnType<typeof shownMessage>>;
  readonly onCompose: ((id: string) => void) | undefined;
  readonly onPanel: (panel: ReaderPanel | undefined) => void;
}) {
  const inbox = useInboxActions();
  const list = useMailboxList();
  const store = useDraftStore();
  const drafts = useDrafts();
  const navigation = useComposerNavigation();
  const account = use(AccountContext);
  const mailbox = useMailbox();
  const { t } = useLocalization();
  const dateFormat = useMessageDateFormat();
  const mounted = useRef(true);
  const starting = useRef(false);
  const [pending, setPending] = useState<ResponseKind | undefined>();
  const report = use(ResponseStatusContext);
  const source = useSyncExternalStore(inbox.subscribe, () =>
    'responseSource' in inbox ? inbox.responseSource(message.id) : undefined,
  );
  const body = useSyncExternalStore(inbox.subscribe, () =>
    'responseSource' in inbox ? inbox.messageBody(message.id)?.kind : undefined,
  );
  const [choosing, setChoosing] = useState<typeof source>();
  const responseOpen = compact && choosing !== undefined && choosing === source;
  const close = () => {
    setChoosing(undefined);
  };
  useLayoutEffect(() => {
    mounted.current = true;
    return () => {
      mounted.current = false;
    };
  }, []);
  const mailboxes = account?.mailboxes ?? [];
  const sender = sendingMailboxes(
    mailboxes,
    profileOf(mailbox?.id, mailboxes),
  ).find(({ id }) => id === mailbox?.id);
  // While the body, its headers or the Drafts load, the same buttons show disabled, so the toolbar
  // keeps its layout as the message loads; a body or Drafts that cannot open leaves them out.
  const ready = source !== undefined && drafts.kind === 'ready';
  if (
    !('responseSource' in inbox) ||
    onCompose === undefined ||
    sender === undefined ||
    (!ready &&
      (body === 'unavailable' ||
        (drafts.kind !== 'ready' && drafts.kind !== 'loading')))
  ) {
    return null;
  }
  const disabled = !ready || pending !== undefined;
  const received = t('message.received', {
    date: dateFormat.format(new Date(message.receivedAt)),
  });
  const thanked = introductionIn(message.subject, source, {
    sender,
    mailboxes,
  });
  // Thank and Reply starts Reply All, whose composer reviews the change before anything moves.
  // fallow-ignore-start code-duplication -- The Mac reader starts a response the same way: the apps share no UI package.
  const start = async (kind: ResponseKind, people?: Introduced) => {
    if (
      !mounted.current ||
      starting.current ||
      inbox.responseSource(message.id) !== source
    ) {
      return;
    }
    starting.current = true;
    setPending(kind);
    report?.(undefined);
    try {
      const draft = await startResponse(
        {
          navigation,
          drafts: store,
          inbox,
          // Authorizing the mailbox again replaces its Inbox.
          inboxOf: () => {
            const current = list
              .getSnapshot()
              .find(({ id }) => id === sender.id)?.inbox;
            return current !== undefined && 'responseSource' in current
              ? current
              : undefined;
          },
          keep: true,
        },
        t,
        {
          kind,
          mailbox: sender,
          message,
          received,
          mailboxes: account?.mailboxes ?? [sender],
          current: () => mounted.current,
        },
      );
      if (mounted.current && draft !== undefined) {
        if (people !== undefined) {
          offerReview(draft, people);
        }
        onCompose(draft);
      }
    } catch {
      // The reader stays usable when an unexpected host operation rejects, and says so.
      if (mounted.current) {
        report?.({ id: message.id, kind: 'failed' });
      }
    }
    // Not in `finally`: React Compiler cannot compile a finally clause.
    starting.current = false;
    if (mounted.current) {
      setPending(undefined);
    }
  };
  // fallow-ignore-end code-duplication
  return (
    <>
      {ready ? (
        <RegisterCommands
          offer={() =>
            responseCommands(t, commandTarget(mailbox?.id, message), {
              start,
              starting: pending !== undefined,
            })
          }
        />
      ) : null}
      {compact ? (
        <ToolbarButton
          icon="arrowshape.turn.up.left"
          label={t('message.reply')}
          disabled={disabled}
          expanded={responseOpen}
          onPress={() => {
            // The Reply sheet replaces an open More or Move rather than covering it.
            onPanel(undefined);
            setChoosing(source);
          }}
        />
      ) : (
        <>
          <OfferThankAndReply
            target={commandTarget(mailbox?.id, message).id}
            people={thanked}
            disabled={disabled}
            onThank={(people) => {
              void start('replyAll', people);
            }}
          />
          {disabled ? null : (
            <ResponseKeys
              onResponse={(kind) => {
                void start(kind);
              }}
            />
          )}
          <ToolbarButton
            icon="arrowshape.turn.up.left"
            label={t('message.reply')}
            disabled={disabled}
            onPress={() => {
              void start('reply');
            }}
          />
          <ToolbarButton
            icon="arrowshape.turn.up.left.2"
            label={t('message.replyAll')}
            disabled={disabled}
            onPress={() => {
              void start('replyAll');
            }}
          />
          <ToolbarButton
            icon="arrowshape.turn.up.right"
            label={t('message.forward')}
            disabled={disabled}
            onPress={() => {
              void start('forward');
            }}
          />
        </>
      )}
      {compact ? (
        <ReplySheet
          open={responseOpen}
          message={message}
          onClose={close}
          onResponse={(kind) => {
            void start(kind);
          }}
        />
      ) : null}
    </>
  );
}

// On iPad a hardware keyboard's R, Shift-R and F press the reader's Reply, Reply All and Forward,
// as on the Mac (#3442), while no palette or Settings covers the reader.
function ResponseKeys({
  onResponse,
}: {
  readonly onResponse: (kind: ResponseKind) => void;
}) {
  const palette = useCommandPalette();
  const covered = use(SettingsCoveredContext);
  return palette.isOpen || covered ? null : (
    <ArrowKeys
      testID="response-keys"
      style={styles.responseKeys}
      onResponse={onResponse}
    />
  );
}

// Starts a new message from the reader's mailbox, as the Inbox's New Message does.
function ComposeButton({
  mailbox,
  onCompose,
}: {
  readonly mailbox: MailboxConnection;
  readonly onCompose: (id: string) => void;
}) {
  const store = useDraftStore();
  const drafts = useDrafts();
  const navigation = useComposerNavigation();
  const { t } = useLocalization();
  const { setSender } = use(ReaderSenderContext);
  const creating = useRef(false);
  const mounted = useRef(true);
  useLayoutEffect(() => {
    mounted.current = true;
    return () => {
      mounted.current = false;
    };
  }, []);
  // The palette's New Message, run over this reader, starts from the same mailbox (#3840).
  useLayoutEffect(() => {
    setSender(mailbox);
    return () => {
      setSender(undefined);
    };
  }, [setSender, mailbox]);
  const compose = async () => {
    if (!mounted.current || creating.current) {
      return;
    }
    creating.current = true;
    let id: string | undefined = undefined;
    try {
      id = await navigation.create(store, mailbox);
    } catch {
      // An unexpected rejection, such as a throwing Draft subscriber, keeps New Message usable.
    }
    // Not in `finally`: React Compiler cannot compile a finally clause.
    creating.current = false;
    if (mounted.current && id !== undefined) {
      onCompose(id);
    }
  };
  return (
    <GlassGroup pointerEvents="box-none">
      <ToolbarButton
        icon="square.and.pencil"
        label={t('drafts.newMessage')}
        disabled={drafts.kind !== 'ready'}
        onPress={() => {
          void compose();
        }}
      />
    </GlassGroup>
  );
}

// The reader's actions: read state alone for the preview fixture, otherwise the provider's
// organizing actions around Reply, Reply All and Forward.
function MessageToolbar({
  message,
  folder,
  onClose,
  onCompose,
  panel,
  onPanel,
}: {
  readonly message: NonNullable<ReturnType<typeof shownMessage>>;
  readonly folder: string | undefined;
  readonly onClose: (() => void) | undefined;
  readonly onCompose: ((id: string) => void) | undefined;
  readonly panel: ReaderPanel | undefined;
  readonly onPanel: (panel: ReaderPanel | undefined) => void;
}) {
  const address = useMailbox()?.address;
  return (
    // The reader beneath an open composer offers no responses and takes no organizing keys.
    <OrganizeKeysContext value={onCompose !== undefined}>
      <ThankAndReplyScope>
        <MessageActions
          id={message.id}
          folder={folder}
          onClose={onClose}
          panel={panel}
          onPanel={onPanel}>
          {onCompose === undefined ? null : (
            <ResponseActions
              key={`${address}:${message.id}`}
              message={message}
              onCompose={onCompose}
              onPanel={onPanel}
            />
          )}
        </MessageActions>
      </ThankAndReplyScope>
    </OrganizeKeysContext>
  );
}

// The open message's context menu: the commands its reader offers, grouped as the design orders
// them, with Delete last.
function MessageMenu({
  target,
  children,
}: {
  readonly target: CommandTarget;
  readonly children: ReactNode;
}) {
  const { t } = useLocalization();
  const commands = useMessageCommands(target);
  return (
    <ContextMenu
      style={styles.menu}
      sections={messageContextMenu(t, target, commands)}>
      {children}
    </ContextMenu>
  );
}

// The names a received address-list header lists, or nothing without one.
const recipientNames = (header: string | undefined) =>
  recipientsOf(header ?? '')
    .map(({ name, address }) => name ?? address)
    .join(', ');

// iPhone's frames summarize the recipients as "to …".
const recipientKeys = compact
  ? ({ to: 'message.summaryTo', cc: 'message.summaryCc' } as const)
  : ({ to: 'message.to', cc: 'message.cc' } as const);

// Whether the message names the mailbox among its recipients, which iPhone's summary then leaves
// out.
const addresses = (
  headers: ReadonlyArray<string | undefined>,
  address: string | undefined,
) =>
  headers
    .flatMap((header) => recipientsOf(header ?? ''))
    .some(
      (recipient) => recipient.address.toLowerCase() === address?.toLowerCase(),
    );

// A message header's recipients once its headers are read and, on iPhone, the mailbox it arrived
// in when they do not name it.
function useRecipientSummary(inbox: InboxStore, id: string) {
  const { t } = useLocalization();
  const address = useMailbox()?.address;
  const headers = useSyncExternalStore(inbox.subscribe, () =>
    'responseSource' in inbox ? inbox.responseSource(id)?.headers : undefined,
  );
  const to = recipientNames(headers?.to);
  const cc = recipientNames(headers?.cc);
  return {
    recipients: [
      ...(to === '' ? [] : [t(recipientKeys.to, { recipients: to })]),
      ...(cc === '' ? [] : [t(recipientKeys.cc, { recipients: cc })]),
    ],
    // iPhone keeps the mailbox in the header's metadata, as its frames draw it.
    mailbox:
      compact &&
      address !== undefined &&
      !addresses([headers?.to, headers?.cc], address)
        ? t('inbox.inMailbox', { mailbox: address })
        : undefined,
  };
}

// The opened message's header with its recipients once its headers are read, then its mailbox and
// labels above a hairline.
function MessageMetadata({
  message,
}: {
  readonly message: NonNullable<ReturnType<typeof shownMessage>>;
}) {
  const state = useInbox();
  const inbox = useInboxActions();
  const portrait = usePortrait();
  const summary = useRecipientSummary(inbox, message.id);
  const mailbox = useMailbox();
  const address = mailbox?.address;
  const colors = usePalette();
  const { t } = useLocalization();
  const applied = new Set('labels' in message ? message.labels : []);
  const labelNames =
    state.kind === 'ready' && 'labels' in state
      ? state.labels
          .filter((label) => applied.has(label.id))
          .map((label) => label.name)
      : [];
  return (
    <MessageMenu target={commandTarget(mailbox?.id, message)}>
      <View
        style={
          compact
            ? styles.compactMetadata
            : [styles.metadata, { borderBottomColor: colors.separator }]
        }>
        <MessageHeader
          message={message}
          hanging={!compact}
          monogram={!portrait}
          recipients={summary.recipients}
          mailbox={summary.mailbox}
        />
        {compact || address === undefined ? null : (
          <Text style={[styles.secondary, { color: colors.textSecondary }]}>
            {t('inbox.inMailbox', { mailbox: address })}
          </Text>
        )}
        {labelNames.length === 0 ? null : (
          <Text style={[styles.secondary, { color: colors.textSecondary }]}>
            {t('message.labels', { labels: labelNames.join(', ') })}
          </Text>
        )}
      </View>
    </MessageMenu>
  );
}

// The scoped mailbox's storage could not open; retrying opens it again.
function StorageProblem({ kind }: { readonly kind: 'locked' | 'failed' }) {
  const actions = useInboxActions();
  const colors = usePalette();
  const { t } = useLocalization();
  const header = usePaletteHeader();
  return (
    <SafeAreaView
      edges={{ top: true, bottom: true, left: true, right: true }}
      style={styles.fill}>
      <ReaderCommandRow />
      <View
        style={styles.empty}
        {...header.swipe}>
        <Text
          accessibilityRole="alert"
          style={[styles.emptyDescription, { color: colors.textPrimary }]}
          {...header.action}>
          {kind === 'locked' ? t('storage.locked') : t('storage.failed')}
        </Text>
        <Action
          label={t('common.retry')}
          onPress={() => {
            void actions.load();
          }}
        />
      </View>
    </SafeAreaView>
  );
}

// The scoped mailbox's storage is still opening. ActivityIndicator sizes its native view to the
// spinner and leaves it out of the accessibility tree unless `accessible`, so the swipe goes on a
// full-size wrapper and the action on the now accessible spinner.
function ReaderLoading() {
  const { t } = useLocalization();
  const header = usePaletteHeader();
  return (
    <SafeAreaView
      edges={{ top: true, bottom: true, left: true, right: true }}
      style={styles.fill}>
      <ReaderCommandRow />
      <View
        style={styles.fill}
        {...header.swipe}>
        <ActivityIndicator
          accessible
          accessibilityLabel={t('message.loading')}
          style={styles.fill}
          {...header.action}
        />
      </View>
    </SafeAreaView>
  );
}

// Shows its fallback in place of children that throw while rendering, and sends the failure to
// Error Reporting, which keeps it only with consent.
class Caught extends Component<
  {
    readonly reporting: ErrorReporting;
    readonly fallback: ReactNode;
    readonly children: ReactNode;
  },
  { readonly failed: boolean }
> {
  public constructor(props: Caught['props']) {
    super(props);
    this.state = { failed: false };
  }

  public static getDerivedStateFromError() {
    return { failed: true };
  }

  public override componentDidCatch(error: unknown) {
    this.props.reporting.capture(error);
  }

  public override render() {
    return this.state.failed ? this.props.fallback : this.props.children;
  }
}

// A message body that throws while rendering shows the reader's failed state in its place, so the
// header, the window and a Thread's other messages stay; Try Again renders the body again.
function BodyBoundary({
  id,
  children,
}: {
  readonly id: string;
  readonly children: ReactNode;
}) {
  const reporting = use(ErrorReportingContext);
  const [attempt, setAttempt] = useState(0);
  return (
    <Caught
      key={attempt}
      reporting={reporting}
      fallback={
        <BodyUnavailable
          id={id}
          reason="failed"
          provider={undefined}
          onTryAgain={() => {
            setAttempt((last) => last + 1);
          }}
        />
      }>
      {children}
    </Caught>
  );
}

// The reader for the message's store: an IMAP or Gmail body, or the preview fixture's text.
function ReaderBody({
  inbox,
  message,
  connection,
}: {
  readonly inbox: InboxStore;
  readonly message: NonNullable<ReturnType<typeof shownMessage>>;
  readonly connection: string | undefined;
}) {
  const colors = usePalette();
  if ('openFolder' in inbox) {
    return (
      <ImapMessageBody
        id={message.id}
        inbox={inbox}
        subject={message.subject}
        connection={connection}
      />
    );
  }
  if ('responseSource' in inbox) {
    return (
      <GmailMessageBody
        id={message.id}
        inbox={inbox}
        subject={message.subject}
        connection={connection}
      />
    );
  }
  return (
    <>
      <AssistanceRow>
        <MessageSummary
          source={inbox}
          id={message.id}
          subject={message.subject}
          body={'body' in message ? message.body : message.preview}
        />
        <MessageTranslation
          source={inbox}
          id={message.id}
          body={'body' in message ? message.body : message.preview}
        />
      </AssistanceRow>
      <Text
        selectable
        style={[styles.body, { color: colors.textPrimary }]}>
        {'body' in message ? message.body : message.preview}
      </Text>
    </>
  );
}

function MailboxMessage({
  id,
  folder,
  onClose,
  onCompose,
}: {
  readonly id: string;
  readonly folder: string | undefined;
  readonly onClose: (() => void) | undefined;
  readonly onCompose: ((id: string) => void) | undefined;
}) {
  const state = useInbox();
  const actions = useInboxActions();
  const mailbox = useMailbox();
  const account = use(AccountContext);
  const windowBar = use(WindowBarContext);
  const insets = useSafeAreaInsets();
  const inset = usePortraitInset();
  const [responseStatus, setResponseStatus] = useState<ResponseStatus>();
  const [panel, setPanel] = useState<ReaderPanel>();
  // Closing the message, or opening another, drops its own zoom.
  useEffect(
    () => () => {
      closeMessageZoom(id);
    },
    [id],
  );
  const colors = usePalette();
  const { t } = useLocalization();
  // An IMAP message can come from any folder this mailbox has read, not only its Inbox.
  const folderMessage = useSyncExternalStore(actions.subscribe, () =>
    'openFolder' in actions ? actions.message(id) : undefined,
  );
  const message = folderMessage ?? shownMessage(state, id);
  const saving = useSaveOutcome(
    id,
    state.kind === 'ready' && message !== undefined,
  );
  const unsubscribing = useUnsubscribeToast(id, message);
  // A new message sends from the reader's mailbox when it can, otherwise as the Inbox's New
  // Message does in its Mail Profile.
  const mailboxes = account?.mailboxes ?? [];
  const sender = newMessageSender(
    mailboxes,
    profileOf(mailbox?.id, mailboxes),
    mailbox?.id,
  );

  if (state.kind === 'loading') {
    return <ReaderLoading />;
  }

  if (state.kind === 'locked' || state.kind === 'failed') {
    return <StorageProblem kind={state.kind} />;
  }

  if (message === undefined) {
    return <EmptyDetail id={id} />;
  }

  // The compact header carries the subject and Back; without a way back use the regular header.
  const header = compact && onClose !== undefined;
  const toolbar = (
    <MessageToolbar
      message={message}
      folder={folder}
      onClose={onClose}
      onCompose={onCompose}
      panel={panel}
      onPanel={setPanel}
    />
  );
  return (
    <MessagePrintScope message={message}>
      <SafeAreaView
        edges={readerEdges}
        style={[styles.fill, { backgroundColor: colors.surfaceContent }]}>
        <ResponseStatusContext value={setResponseStatus}>
          <SaveOutcomeContext value={saving.start}>
            <LinkConfirmationProvider
              inbox={actions}
              ids={[message.id]}>
              <RegisterCommands
                offer={() =>
                  expectedCommands(t, {
                    target: commandTarget(mailbox?.id, message),
                    disabled: t('commands.unavailable'),
                  })
                }
              />
              {header ? <ReaderHeader subject={message.subject} /> : null}
              {compact ? null : (
                <View
                  // Its empty width leaves taps to the message beneath.
                  pointerEvents="box-none"
                  style={styles.topToolbar}>
                  {toolbar}
                </View>
              )}
              {header ? null : <RegularHeader subject={message.subject} />}
              <SaveFailedNotice shown={saving.shown} />
              <ReaderScrollView
                contentContainerStyle={[
                  singleContent,
                  inset,
                  clearsBottom(windowBar !== undefined, insets.bottom),
                ]}>
                <UnsubscribeBanner
                  message={message}
                  above
                />
                {/* iPhone counts a single message as its frames count a thread's. */}
                {compact ? <MessageCount count={1} /> : null}
                <MessageMetadata message={message} />
                <UnsubscribeBanner message={message} />
                <MessageActionsNotice id={message.id} />
                <ResponseStatusNotice
                  status={responseStatus}
                  id={message.id}
                />
                <BodyBoundary
                  key={message.id}
                  id={message.id}>
                  <ReaderBody
                    inbox={actions}
                    message={message}
                    connection={mailbox?.id}
                  />
                </BodyBoundary>
              </ReaderScrollView>
              {compact ? (
                <>
                  <ReaderEdge />
                  <View
                    // The gaps between its groups leave taps to the message beneath.
                    pointerEvents="box-none"
                    style={[
                      styles.bottomToolbar,
                      { bottom: insets.bottom + toolbarLift },
                    ]}>
                    <View
                      pointerEvents="box-none"
                      style={styles.bottomActions}>
                      {toolbar}
                    </View>
                    {sender === undefined || onCompose === undefined ? null : (
                      <View pointerEvents="box-none">
                        <ComposeButton
                          mailbox={sender}
                          onCompose={onCompose}
                        />
                      </View>
                    )}
                  </View>
                </>
              ) : null}
              <SaveOutcomeToast
                shown={saving.shown}
                bottom={
                  insets.bottom + toolbarLift + bottomToolbarHeight + spacing.m
                }
                other={unsubscribing}
              />
            </LinkConfirmationProvider>
          </SaveOutcomeContext>
        </ResponseStatusContext>
      </SafeAreaView>
    </MessagePrintScope>
  );
}

// A Thread: every locally cached message of the opened message's Gmail thread, or every saved
// message of its IMAP Thread, newest at the top, opened scrolled to that message and highlighting
// it, with quoted history collapsed.
export function ThreadView({
  mailbox,
  id,
}: {
  // The mailbox the message belongs to; Gmail message IDs are unique only within it.
  readonly mailbox: string | undefined;
  readonly id: string | undefined;
}) {
  const profile = useProfile();
  if (mailbox === undefined || id === undefined) {
    return <EmptyDetail id={id} />;
  }
  return (
    <MailboxScope
      id={mailbox}
      fallback={<EmptyDetail id={id} />}>
      <ProfileMailAssistanceGate profile={profile}>
        <ThreadMessages
          key={`${mailbox}/${id}`}
          id={id}
        />
      </ProfileMailAssistanceGate>
    </MailboxScope>
  );
}

function ThreadMessages({ id }: { readonly id: string }) {
  const state = useInbox();
  const inbox = useInboxActions();
  const colors = usePalette();
  const { t } = useLocalization();
  const mailbox = useMailbox();
  const windowBar = use(WindowBarContext);
  const insets = useSafeAreaInsets();
  const inset = usePortraitInset();
  // The opened message stays scrolled into place as the Thread lays out until the person scrolls.
  const pinned = useRef(true);
  // The opened message, once this Thread marked it read.
  const markedRef: Marked = useRef(undefined);
  // oxlint-disable-next-line react/hook-use-state -- One map for this Thread visit, mutated in place.
  const [announcedFailures] = useState(() => new Map<string, string>());
  // An IMAP message can come from any folder this mailbox has read, not only its Inbox.
  const imap = useSyncExternalStore(inbox.subscribe, () =>
    'openFolder' in inbox ? inbox.message(id) : undefined,
  );
  const saved = useSavedThread(inbox, id);
  const saving = useSaveOutcome(
    id,
    (imap ?? shownMessage(state, id)) !== undefined,
  );
  const held = useMemo(
    () =>
      state.kind === 'ready' && 'labels' in state
        ? threadMessages(state, id)
        : [],
    [state, id],
  );
  if (state.kind === 'loading') {
    return <ReaderLoading />;
  }
  if (state.kind === 'locked' || state.kind === 'failed') {
    return <StorageProblem kind={state.kind} />;
  }
  const thread = readerThread(state, inbox, { id, imap, held, saved });
  if (thread === undefined) {
    return <EmptyDetail id={id} />;
  }
  const { opened, messages } = thread;
  return (
    <SafeAreaView
      edges={readerEdges}
      style={[styles.fill, { backgroundColor: colors.surfaceContent }]}>
      <QuotedHistoryContext value="collapsible">
        <SaveOutcomeContext value={saving.start}>
          <AnnouncedFailuresContext value={announcedFailures}>
            <LinkConfirmationProvider
              inbox={inbox}
              ids={messages.map((message) => message.id)}>
              <ReadThreadOpened
                thread={thread}
                markedRef={markedRef}
              />
              <RegisterCommands
                offer={() =>
                  expectedCommands(t, {
                    target: commandTarget(mailbox?.id, opened),
                    disabled: t('commands.unavailable'),
                  })
                }
              />
              {compact ? (
                <ReaderHeader subject={opened.subject} />
              ) : (
                <RegularHeader subject={opened.subject} />
              )}
              <SaveFailedNotice shown={saving.shown} />
              <ReaderScrollView
                contentContainerStyle={[
                  compact ? singleContent : styles.content,
                  inset,
                  clearsBottom(windowBar !== undefined, insets.bottom),
                ]}
                maintainVisibleContentPosition={keepVisibleMessage}
                onScrollBeginDrag={() => {
                  pinned.current = false;
                }}>
                <MessageCount count={messages.length} />
                <ThreadMessageList
                  inbox={thread.inbox}
                  messages={messages}
                  opened={id}
                  pinned={pinned}
                />
              </ReaderScrollView>
              {compact ? <ReaderEdge /> : null}
              <SaveOutcomeToast
                shown={saving.shown}
                bottom={insets.bottom + spacing.m}
              />
            </LinkConfirmationProvider>
          </AnnouncedFailuresContext>
        </SaveOutcomeContext>
      </QuotedHistoryContext>
    </SafeAreaView>
  );
}

type ThreadEntry = ReturnType<typeof threadMessages>[number] | ImapMessage;

// The opened message's Thread and the Inbox it reads it from: a Gmail or Microsoft message's as
// this device holds it, an IMAP message's as it saved it, alone until that read finds another
// message. `reads` says whether opening marks the opened message read, as its reader does.
function readerThread(
  state: ReturnType<typeof useInbox>,
  inbox: InboxStore,
  {
    id,
    imap,
    held,
    saved,
  }: Readonly<{
    id: string;
    imap: ImapMessage | undefined;
    held: ReturnType<typeof threadMessages>;
    saved: readonly ImapMessage[] | undefined;
  }>,
) {
  if (state.kind !== 'ready') {
    return undefined;
  }
  if (imap !== undefined && 'openFolder' in inbox) {
    return {
      kind: 'imap' as const,
      inbox,
      opened: imap,
      messages: saved !== undefined && saved.length > 1 ? saved : [imap],
      reads: 'imap' in state,
    };
  }
  const opened = shownMessage(state, id);
  if (
    opened === undefined ||
    !('threadId' in opened) ||
    !('responseSource' in inbox) ||
    'openFolder' in inbox
  ) {
    return undefined;
  }
  return {
    kind: 'gmail' as const,
    inbox,
    opened,
    messages: held,
    reads: 'organize' in state && state.organize && canOrganize(opened),
  };
}

// Opening reads only the opened message, never the rest of its Thread.
function ReadThreadOpened({
  thread,
  markedRef,
}: {
  readonly thread: NonNullable<ReturnType<typeof readerThread>>;
  readonly markedRef: Marked;
}) {
  if (!thread.reads) {
    return null;
  }
  if (thread.kind === 'imap') {
    return (
      <ReadWhenOpened
        markedRef={markedRef}
        store={thread.inbox}
        message={thread.opened}
        read={thread.inbox.readOpened}
      />
    );
  }
  return (
    <ReadWhenOpened
      markedRef={markedRef}
      store={thread.inbox}
      message={thread.opened}
      read={thread.inbox.readOpened}
    />
  );
}

// fallow-ignore-start code-duplication -- The apps share no UI package; the Mac reader reads an IMAP message's saved Thread the same way.
// The opened IMAP message's Thread as this device saved it (`savedThread`), newest first;
// undefined until it is first read, none when the message names no Thread or its saved mail cannot
// be read. Read again as the Inbox changes, one read at a time.
function useSavedThread(inbox: InboxStore, id: string) {
  const [thread, setThread] =
    useState<Readonly<{ id: string; messages: readonly ImapMessage[] }>>();
  useEffect(() => {
    if (!('savedThread' in inbox)) {
      return undefined;
    }
    let current = true;
    let reading = false;
    let again = false;
    const read = async () => {
      if (reading) {
        again = true;
        return;
      }
      reading = true;
      const answer = await inbox.savedThread(id).catch(() => undefined);
      reading = false;
      if (!current) {
        return;
      }
      if (again) {
        again = false;
        void read();
        return;
      }
      setThread({
        id,
        messages: answer?.kind === 'read' ? answer.messages : [],
      });
    };
    void read();
    const unsubscribe = inbox.subscribe(() => {
      void read();
    });
    return () => {
      current = false;
      unsubscribe();
    };
  }, [inbox, id]);
  return thread?.id === id ? thread.messages : undefined;
}
// fallow-ignore-end code-duplication

// Ordered by distance from the viewport, then by distance from the opened message.
const nearestFirst = (
  left: Readonly<{ distance: number; index: number }>,
  right: Readonly<{ distance: number; index: number }>,
) =>
  left.distance === right.distance
    ? left.index - right.index
    : left.distance - right.distance;

// One reader per IMAP message, which the list holds its body with and its view presents it to.
const readerOf = (readers: Map<string, symbol>, id: string) => {
  const reader = readers.get(id) ?? Symbol(id);
  readers.set(id, reader);
  return reader;
};

// IMAP keeps no body its reader does not hold, so the list holds the bodies about to mount, each
// until it leaves the range, and downloads them in the order given.
const holdMounting = (
  inbox: ImapInbox,
  ids: readonly string[],
  {
    held,
    readers,
  }: Readonly<{
    held: Map<string, () => void>;
    readers: Map<string, symbol>;
  }>,
) => {
  for (const [id, drop] of held) {
    if (!ids.includes(id)) {
      drop();
      held.delete(id);
    }
  }
  for (const id of ids) {
    if (!held.has(id)) {
      held.set(id, inbox.retainMessage(id, readerOf(readers, id)));
      void inbox.readMessage(id);
    }
  }
};

// Gmail and Microsoft bodies load the opened message first, then the visible ones, then the rest
// by distance from the viewport, whether or not their views are mounted; IMAP bodies load only as
// they are about to mount, in the same order. Only bodies within one viewport of it are mounted;
// the others keep their measured height.
function ThreadMessageList({
  inbox,
  messages,
  opened,
  pinned,
}: {
  readonly inbox: GmailInbox | ImapInbox;
  readonly messages: readonly ThreadEntry[];
  readonly opened: string;
  readonly pinned: RefObject<boolean>;
}) {
  const viewport = useReaderViewport();
  const scrollTo = useReaderScrollTo();
  const layouts = useRef(
    new Map<string, Readonly<{ top: number; bottom: number }>>(),
  );
  const requested = useRef(new Set<string>());
  const holding = useRef(new Map<string, () => void>());
  // oxlint-disable-next-line react/hook-use-state -- These immutable reader identities have no setter.
  const [readers] = useState(() => new Map<string, symbol>());
  const relayout = useRef<() => void>(undefined);
  const [near, setNear] = useState<ReadonlySet<string>>(
    () => new Set([opened]),
  );
  useEffect(() => {
    let ranked: readonly string[] = [];
    let release: (() => void) | undefined = undefined;
    const held = holding.current;
    const openedIndex = messages.findIndex(({ id }) => id === opened);
    const refresh = () => {
      const { offset, height } = viewport?.get() ?? { offset: 0, height: 0 };
      const distance = (id: string) => {
        const layout = layouts.current.get(id);
        return layout === undefined || height === 0
          ? Infinity
          : Math.max(0, layout.top - offset - height, offset - layout.bottom);
      };
      const order = messages
        .map(({ id }, index) => ({
          id,
          distance: id === opened && pinned.current ? -1 : distance(id),
          index: Math.abs(index - openedIndex),
        }))
        // oxlint-disable-next-line unicorn/no-array-sort -- Hermes lacks toSorted; map creates an owned array.
        .sort(nearestFirst);
      const ids = order.map(({ id }) => id);
      const next = order.filter(
        (entry) => entry.id === opened || entry.distance <= height,
      );
      if ('rankBodies' in inbox) {
        if (ids.join('\n') !== ranked.join('\n')) {
          release?.();
          ranked = ids;
          release = inbox.rankBodies(ids);
        }
        for (const id of ids) {
          if (!requested.current.has(id)) {
            requested.current.add(id);
            void inbox.readMessage(id, { background: true });
          }
        }
      } else {
        holdMounting(
          inbox,
          next.map(({ id }) => id),
          { held, readers },
        );
      }
      setNear((previous) =>
        next.length === previous.size &&
        next.every(({ id }) => previous.has(id))
          ? previous
          : new Set(next.map(({ id }) => id)),
      );
    };
    relayout.current = refresh;
    refresh();
    const unsubscribe = viewport?.subscribe(refresh);
    return () => {
      unsubscribe?.();
      release?.();
    };
  }, [inbox, viewport, messages, opened, pinned, readers]);
  // Held across refreshes, since holding a body notifies the inbox and so relists the Thread;
  // released as they leave the range and when the Thread closes.
  useEffect(() => {
    const held = holding.current;
    return () => {
      for (const drop of held.values()) {
        drop();
      }
      held.clear();
    };
  }, []);
  return messages.map((message) => (
    <ThreadMessage
      key={message.id}
      inbox={inbox}
      message={message}
      highlighted={message.id === opened}
      mounted={near.has(message.id)}
      reader={readerOf(readers, message.id)}
      onLayout={({ y, height }) => {
        layouts.current.set(message.id, { top: y, bottom: y + height });
        if (message.id === opened && pinned.current) {
          scrollTo?.(y);
        }
        relayout.current?.();
      }}
    />
  ));
}

// A Thread message's header. iPhone's Thread frame names each message's recipients beneath its
// sender.
function ThreadMessageHeader({
  inbox,
  ...header
}: {
  readonly inbox: GmailInbox | ImapInbox;
  readonly message: ThreadEntry;
  readonly highlighted: boolean;
  readonly monogram: boolean;
}) {
  const { recipients } = useRecipientSummary(inbox, header.message.id);
  return (
    <MessageHeader
      {...header}
      {...(compact ? { recipients } : null)}
    />
  );
}

function ThreadMessage({
  inbox,
  message,
  highlighted,
  mounted,
  reader,
  onLayout,
}: {
  readonly inbox: GmailInbox | ImapInbox;
  readonly message: ThreadEntry;
  // The opened message, which the Thread keeps scrolled into place.
  readonly highlighted: boolean;
  // Whether the body is near enough to the viewport to be shown.
  readonly mounted: boolean;
  // The reader the list holds an IMAP body with.
  readonly reader: symbol;
  readonly onLayout: (layout: LayoutRectangle) => void;
}) {
  const mailbox = useMailbox();
  const colors = usePalette();
  const portrait = usePortrait();
  const { targets } = useCommandPalette();
  const [bodyHeight, setBodyHeight] = useState(0);
  return (
    <View
      onLayout={({ nativeEvent }) => {
        onLayout(nativeEvent.layout);
      }}
      style={[
        styles.threadMessage,
        { borderBottomColor: colors.separator },
        portrait && styles.flatMessage,
        // Tinted only while the Command Palette targets it as the Selected Message.
        targets(commandTarget(mailbox?.id, message).id)
          ? [
              styles.openedMessage,
              compact || portrait ? styles.compactOpenedMessage : null,
              {
                backgroundColor: colors.accentSelectionSubtle,
                borderLeftColor: colors.accentInk,
              },
            ]
          : null,
      ]}>
      <ThreadMessageHeader
        inbox={inbox}
        message={message}
        highlighted={highlighted}
        monogram={!portrait}
      />
      {mounted ? (
        <View
          onLayout={({ nativeEvent }) => {
            setBodyHeight(nativeEvent.layout.height);
          }}>
          <BodyBoundary id={message.id}>
            {'openFolder' in inbox ? (
              <ImapMessageBody
                inbox={inbox}
                id={message.id}
                subject={message.subject}
                connection={mailbox?.id}
                reader={reader}
              />
            ) : (
              <GmailMessageBody
                inbox={inbox}
                id={message.id}
                subject={message.subject}
                connection={mailbox?.id}
              />
            )}
          </BodyBoundary>
        </View>
      ) : (
        <View style={{ height: bodyHeight }} />
      )}
    </View>
  );
}
