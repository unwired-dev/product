import type { CommandTarget } from '@private-email/mail-core/commands';
import type { MenuItem } from '@private-email/mail-core/context-menu';
import type { ErrorReporting } from '@private-email/mail-core/error-reporting';
import type {
  ImapInbox,
  ImapMessage,
} from '@private-email/mail-core/imap-inbox';
import type { GmailInbox } from '@private-email/mail-core/inbox-store';
import type { ResponseKind } from '@private-email/mail-core/responses';
import type { Dispatch, ReactNode, SetStateAction } from 'react';

import {
  commandTarget,
  expectedCommands,
  responseCommands,
} from '@private-email/mail-core/commands';
import { messageContextMenu } from '@private-email/mail-core/context-menu';
import {
  newMessageSender,
  profileOf,
  sendingMailboxes,
} from '@private-email/mail-core/drafts';
import {
  listedMessage,
  threadMessages,
} from '@private-email/mail-core/inbox-store';
import { introductionOf } from '@private-email/mail-core/introductions';
import { startResponse } from '@private-email/mail-core/responses';
import { spacing } from '@private-email/mail-core/theme';
import Clipboard from '@react-native-clipboard/clipboard';
import {
  Component,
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
import { ActivityIndicator, StyleSheet, Text, View } from 'react-native';

import type { SavedAttachment } from './message-body.tsx';
import type { InboxStore } from './private-storage.ts';
import type { Introduced } from './thank-and-reply.tsx';

import { Action } from './action.tsx';
import {
  SaveFailedNotice,
  SaveOutcomeToast,
  useRememberedDownloads,
  useSaveOutcome,
} from './attachment-save.tsx';
import { useBlockSender } from './block-sender.ts';
import {
  inputHeight,
  RegisterCommands,
  useMenuCommand,
  useMessageCommands,
} from './command-palette.tsx';
import { ContextMenu, GlassGroup, ToolbarButton, useNow } from './design.tsx';
import { ErrorReportingContext } from './error-reporting.tsx';
import {
  useLocalization,
  useMessageDateFormat,
  useMessageDateFormats,
} from './localization.ts';
import { ProfileMailAssistanceGate } from './mail-assistance.tsx';
import { MailboxesContext } from './mailbox-list.ts';
import {
  MailboxScope,
  useComposerNavigation,
  useDraftStore,
  useDrafts,
  useInbox,
  useInboxActions,
  useMailbox,
  useProfile,
} from './mailbox.tsx';
import {
  AssistanceRow,
  AttachContext,
  BodyUnavailable,
  LinkConfirmationProvider,
  MessageBody,
  ReaderScrollView,
  ReaderTop,
  useReaderViewport,
  DownloadsContext,
  SaveOutcomeContext,
} from './message-body.tsx';
import { MessagePrintScope, OutsideMessagePrint } from './message-print.tsx';
import { MessageSummary } from './message-summary.tsx';
import {
  MessageZoomScope,
  OutsideMessageZoom,
  ZoomCommands,
} from './message-zoom.tsx';
import { MessageActions, MessageActionsNotice } from './organize.tsx';
import { AccountContext } from './registration-gate.tsx';
import {
  OfferThankAndReply,
  ThankAndReplyScope,
  offerReview,
} from './thank-and-reply.tsx';
import { textStyles, usePalette } from './theme.ts';
import { MessageTranslation } from './translation.tsx';

const styles = StyleSheet.create({
  fill: { flex: 1 },
  // The fixed reader toolbar: glass groups at the pane's trailing edge, content below them. Its
  // leading edge stays clear of the window's Command input, at least its symbol-only width, which
  // floats in the same row.
  toolbar: {
    minHeight: 36 + spacing.m,
    zIndex: 1,
    alignItems: 'flex-end',
    paddingTop: spacing.m,
    paddingLeft: spacing.l + inputHeight + spacing.s,
    paddingRight: spacing.l,
    gap: spacing.s,
  },
  content: {
    width: '100%',
    maxWidth: 760,
    alignSelf: 'center',
    paddingHorizontal: spacing.xxxl,
    paddingTop: spacing.xl,
    // Clear of the floating search bar across the panes' bottom edge and its scroll edge fade.
    paddingBottom: 72,
    gap: spacing.l,
  },
  // Reply, Reply All and Forward 2pt apart, as the reader toolbar frames space a group.
  responses: { gap: 2 },
  subject: { ...textStyles.reading.subject },
  metadata: {
    gap: 2,
    paddingBottom: 14,
    borderBottomWidth: StyleSheet.hairlineWidth,
  },
  from: { flexDirection: 'row', gap: spacing.m, alignItems: 'flex-start' },
  // A header narrower than 400pt, as beside the sidebar in a 901pt window, puts the date beneath
  // the sender rather than squeeze the sender into a column.
  fromStacked: { flexDirection: 'column', gap: 2 },
  // The sender's line, then the mailbox 2pt beneath it, as the frames' sender and recipients sit.
  fromText: { flex: 1 },
  sender: { ...textStyles.bodyEmphasized },
  address: { ...textStyles.body },
  secondary: { ...textStyles.subheadline },
  body: { ...textStyles.reading.body },
  // A Thread's opened message spaces its header, notices and body as a lone message does; each
  // other message puts its body 12pt under its compact header.
  threadOpened: { gap: spacing.l },
  threadMessage: { gap: spacing.m },
  // Every message after the newest starts 16pt under a separator 12pt below the message above,
  // which the reader's content spaces 16pt apart.
  threadNext: {
    marginTop: spacing.m - spacing.l,
    borderTopWidth: StyleSheet.hairlineWidth,
    paddingTop: spacing.l,
  },
  empty: {
    flex: 1,
    alignItems: 'center',
    justifyContent: 'center',
    padding: spacing.xl,
    gap: spacing.s,
  },
  // The prompt's frame hugs its text: the macOS contrast audit measures every pixel in it.
  emptyPrompt: { alignItems: 'center', gap: spacing.s },
  emptyTitle: { ...textStyles.title3Emphasized, textAlign: 'center' },
  emptyDescription: { ...textStyles.body, textAlign: 'center' },
  noSelection: { ...textStyles.title3, textAlign: 'center' },
  // The frames centre the line 16pt below the pane's middle.
  noSelectionPrompt: { marginTop: 32 },
});

// Receives the reader toolbar's laid-out width, so the window's floating Command input stops short
// of the toolbar's groups whatever buttons the message offers.
export const ReaderToolbarWidthContext = createContext<(width: number) => void>(
  () => undefined,
);

// The reader's toolbar row, as the selection pane shows it too.
export function ReaderToolbar({ children }: { readonly children: ReactNode }) {
  const report = use(ReaderToolbarWidthContext);
  // The toolbar leaves with its message, so the input takes the whole row again.
  useLayoutEffect(
    () => () => {
      report(0);
    },
    [report],
  );
  return (
    <View style={styles.toolbar}>
      <View
        onLayout={({ nativeEvent }) => {
          report(nativeEvent.layout.width);
        }}>
        {children}
      </View>
    </View>
  );
}

// Nothing selected, or a message that is not in any open mailbox.
function EmptyDetail({ id }: { readonly id: string | undefined }) {
  const colors = usePalette();
  const { t } = useLocalization();
  return (
    <View style={[styles.empty, { backgroundColor: colors.surfaceContent }]}>
      <View
        accessible
        accessibilityRole="text"
        accessibilityLabel={
          id ? t('message.unavailableLabel') : t('message.empty')
        }
        style={[styles.emptyPrompt, id ? null : styles.noSelectionPrompt]}>
        <Text
          accessibilityRole="header"
          style={
            id
              ? [styles.emptyTitle, { color: colors.textPrimary }]
              : [styles.noSelection, { color: colors.textSecondary }]
          }>
          {id ? t('message.unavailable') : t('message.empty')}
        </Text>
        {id ? (
          <Text
            style={[styles.emptyDescription, { color: colors.textSecondary }]}>
            {t('message.chooseAnother')}
          </Text>
        ) : null}
      </View>
    </View>
  );
}

// Starts a Draft from the reader's mailbox when it can send, or the first one that can, with a
// copy of a Downloaded Attachment. The Draft keeps the bytes, never the mailbox they came from.
function AttachToNewMessage({
  onCompose,
  children,
}: {
  readonly onCompose: (id: string) => void;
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
  // Only open Draft storage and an eligible sender in the reader's Mail Profile can start a new
  // message.
  const mailboxes = account?.mailboxes ?? [];
  const canSend =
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
        // Try Again on Mac keeps a file that wasn't added.
        keep: true,
      });
      if (mounted.current && draft !== undefined) {
        onCompose(draft);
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
  // Printing outlives each message and a cleared reader, so a PDF that fails after either is still
  // explained.
  if (mailbox === undefined || id === undefined) {
    return (
      <MessagePrintScope>
        <EmptyDetail id={id} />
      </MessagePrintScope>
    );
  }
  const message = (
    <MessageZoomScope id={`${mailbox}/${id}`}>
      <ThankAndReplyScope>
        <MailboxMessage
          id={id}
          folder={folder}
          onClose={onClose}
          onCompose={onCompose}
        />
      </ThankAndReplyScope>
    </MessageZoomScope>
  );
  return (
    <MessagePrintScope>
      <MailboxScope
        id={mailbox}
        fallback={<EmptyDetail id={id} />}>
        <ProfileMailAssistanceGate profile={profile}>
          {onCompose === undefined ? (
            message
          ) : (
            <AttachToNewMessage
              key={`${mailbox}/${id}`}
              onCompose={onCompose}>
              {message}
            </AttachToNewMessage>
          )}
        </ProfileMailAssistanceGate>
      </MailboxScope>
    </MessagePrintScope>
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

// Whether the reader shows a message storage can read, which a save's result belongs to.
const readable = (state: ReturnType<typeof useInbox>, message: unknown) =>
  state.kind === 'ready' && message !== undefined;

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
  if (status === undefined || status.id !== id) {
    return null;
  }
  return (
    <View
      accessible
      accessibilityLabel={t('message.respondFailed')}
      accessibilityLiveRegion="polite"
      accessibilityRole="alert">
      <Text style={[styles.secondary, { color: colors.textPrimary }]}>
        {t('message.respondFailed')}
      </Text>
    </View>
  );
}

// Reply, Reply All and Forward, once an opened message's body and headers are read. A response
// always sends from the reader's own mailbox; one that cannot send offers none.
function ResponseActions({
  message,
  onCompose,
}: {
  readonly message: NonNullable<ReturnType<typeof shownMessage>>;
  readonly onCompose: ((id: string) => void) | undefined;
}) {
  const inbox = useInboxActions();
  const list = use(MailboxesContext);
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
  if (
    !('responseSource' in inbox) ||
    onCompose === undefined ||
    sender === undefined ||
    source === undefined ||
    drafts.kind !== 'ready'
  ) {
    return null;
  }
  const received = t('message.received', {
    date: dateFormat.format(new Date(message.receivedAt)),
  });
  const introduction = introductionOf(
    { subject: message.subject, headers: source.headers },
    {
      self: sender.address,
      // Only the sending Mail Profile's own addresses are this person's.
      identities: mailboxes
        .filter(({ profile }) => profile === sender.profile)
        .map(({ address }) => address),
    },
  );
  const [introducer, ...others] = introduction?.introducers ?? [];
  // Several possible introducers need M1's question first, which the Mac does not ask yet.
  const thanked =
    introduction === undefined || introducer === undefined || others.length > 0
      ? undefined
      : { introducer, introduced: introduction.introduced };
  // Thank and Reply starts Reply All, whose composer reviews the change before anything moves.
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
  const actions = [
    ['reply', 'arrowshape.turn.up.left', t('message.reply')],
    ['replyAll', 'arrowshape.turn.up.left.2', t('message.replyAll')],
    ['forward', 'arrowshape.turn.up.right', t('message.forward')],
  ] as const;
  return (
    <>
      <RegisterCommands
        offer={() =>
          responseCommands(t, commandTarget(mailbox?.id, message), {
            start,
            starting: pending !== undefined,
          })
        }
      />
      {thanked === undefined ? null : (
        <OfferThankAndReply
          target={commandTarget(mailbox?.id, message).id}
          people={thanked}
          disabled={pending !== undefined}
          onThank={(people) => {
            void start('replyAll', people);
          }}
        />
      )}
      <ResponseKeys
        start={(kind) => {
          const action = actions.find(([each]) => each === kind);
          if (action !== undefined) {
            void start(action[0]);
          }
        }}
      />
      <GlassGroup style={styles.responses}>
        {actions.map(([kind, icon, label]) => (
          <ToolbarButton
            key={kind}
            icon={icon}
            label={label}
            disabled={pending !== undefined}
            onPress={() => {
              void start(kind);
            }}
          />
        ))}
      </GlassGroup>
    </>
  );
}

// File's hidden Reply (R), Reply All (Shift-R) and Forward (F) run `start` with their kind while
// the reader offers its responses.
function ResponseKeys({
  start,
}: {
  readonly start: (kind: string | undefined) => void;
}) {
  useMenuCommand('respond', start);
  return null;
}

// fallow-ignore-start code-duplication -- Mobile keeps its own copy: the apps share no UI package.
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
function BodyBoundary({ children }: { readonly children: ReactNode }) {
  const reporting = use(ErrorReportingContext);
  const [attempt, setAttempt] = useState(0);
  return (
    <Caught
      key={attempt}
      reporting={reporting}
      fallback={
        <BodyUnavailable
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
// fallow-ignore-end code-duplication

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
  if ('openFolder' in inbox || 'responseSource' in inbox) {
    return (
      <MessageBody
        id={message.id}
        inbox={inbox}
        subject={message.subject}
        connection={connection}
        message={{
          name: message.sender,
          address: message.address,
          receivedAt: new Date(message.receivedAt).getTime(),
        }}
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
    <ContextMenu sections={messageContextMenu(t, target, commands)}>
      {children}
    </ContextMenu>
  );
}

// The sender, whose menu copies the address or blocks it, and the date beside it.
function SenderLine({
  message,
  items,
}: {
  readonly message: Readonly<{
    sender: string;
    address: string;
    receivedAt: string;
  }>;
  // Block Sender… and Block Domain… for the sender.
  readonly items: MenuItem[];
}) {
  const colors = usePalette();
  const { t } = useLocalization();
  const dates = useMessageDateFormats();
  const now = useNow();
  const [stacked, setStacked] = useState(false);
  return (
    <View
      onLayout={({ nativeEvent }) => {
        setStacked(nativeEvent.layout.width < 400);
      }}
      style={stacked ? styles.fromStacked : styles.from}>
      <ContextMenu
        accessible
        accessibilityRole="text"
        accessibilityLabel={`${message.sender}, ${message.address}`}
        accessibilityActions={[
          // The Mac reads an action's name as its title.
          { name: t('contextMenu.copyAddress') },
        ]}
        onAccessibilityAction={({ nativeEvent }) => {
          if (nativeEvent.actionName === t('contextMenu.copyAddress')) {
            Clipboard.setString(message.address);
          }
        }}
        style={stacked ? undefined : styles.fromText}
        sections={[
          {
            items: [
              {
                key: `copy\n${message.address}`,
                title: t('contextMenu.copyAddress'),
                symbol: 'doc.on.doc',
                run: () => {
                  Clipboard.setString(message.address);
                },
              },
            ],
          },
          { items },
        ]}>
        <Text style={{ color: colors.textSecondary }}>
          <Text style={[styles.sender, { color: colors.textPrimary }]}>
            {message.sender}
          </Text>
          <Text style={styles.address}>{`  ${message.address}`}</Text>
        </Text>
      </ContextMenu>
      <View
        accessible
        accessibilityRole="text"
        accessibilityLabel={dates.full.format(new Date(message.receivedAt))}>
        <Text style={[styles.secondary, { color: colors.textSecondary }]}>
          {dates.header(t, new Date(message.receivedAt), now)}
        </Text>
      </View>
    </View>
  );
}

type ThreadEntry = ReturnType<typeof threadMessages>[number] | ImapMessage;

// The opened IMAP message's Thread as this device saved it (`savedThread`), newest first;
// undefined until it is first read, none when the message names no Thread or its saved mail cannot
// be read. Read again as the Inbox changes, one read at a time.
function useSavedThread(inbox: InboxStore, id: string) {
  const [thread, setThread] =
    useState<Readonly<{ id: string; messages: readonly ThreadEntry[] }>>();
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

// Where `view` lies in the reader's content.
// The opened message's Thread in one flat scroll, newest first: the opened message as `children`,
// each other one under a compact header, a separator between them. Bodies load the opened message
// first, then the others by distance from it. An older opened message is scrolled to once, when
// the content reaches a viewport beyond it; AppKit then keeps what the reader shows in place while
// messages above it lay out or arrive (`maintainVisibleContentPosition`).
function ThreadMessages({
  inbox,
  messages,
  opened,
  settled = true,
  children,
}: {
  readonly inbox: GmailInbox | ImapInbox;
  readonly messages: readonly ThreadEntry[];
  readonly opened: string;
  // Whether `messages` is the Thread as first read, which the reader places the opened message in.
  readonly settled?: boolean;
  readonly children: ReactNode;
}) {
  const colors = usePalette();
  const index = messages.findIndex(({ id }) => id === opened);
  const { section, top, laid } = useOpenedPlace(index, opened, settled);
  const ids = messages.map(({ id }) => id).join('\n');
  // Requested in that order before each body's own reader asks, which then shares the read. A
  // lone message's body its reader requests as any other, leaving other readers' rankings be.
  useLayoutEffect(() => {
    const order = ids.split('\n');
    if (order.length < 2) {
      return undefined;
    }
    const ranked = order
      .flatMap((_, distance) => [
        order[index - distance],
        distance === 0 ? undefined : order[index + distance],
      ])
      .filter((id) => id !== undefined);
    // IMAP reads bodies in the order asked, with no ranking to release.
    const release =
      'rankBodies' in inbox ? inbox.rankBodies(ranked) : undefined;
    for (const id of ranked) {
      void inbox.readMessage(id);
    }
    return release;
  }, [inbox, ids, index]);
  return (
    <LinkConfirmationProvider
      inbox={inbox}
      ids={messages.map(({ id }) => id)}
      flat>
      {messages.map((message, position) =>
        message.id === opened ? (
          <View
            key={message.id}
            ref={section}
            collapsable={false}
            onLayout={laid}
            style={[
              styles.threadOpened,
              position > 0 && [
                styles.threadNext,
                { borderTopColor: colors.separator },
              ],
            ]}>
            <ReaderTop top={top}>{children}</ReaderTop>
          </View>
        ) : (
          <ThreadMessage
            key={message.id}
            inbox={inbox}
            message={message}
            next={position > 0}
          />
        ),
      )}
    </LinkConfirmationProvider>
  );
}

// The opened message's place in its Thread: its section's `ref`, its `onLayout`, and `top`, which
// brings its header back into view.
function useOpenedPlace(index: number, opened: string, settled: boolean) {
  const viewport = useReaderViewport();
  // The opened message's section, the content's child, and its offset there as last placed.
  const section = useRef<View>(null);
  const at = useRef<number | undefined>(undefined);
  // The opened message the reader has placed, once.
  const placed = useRef<string | undefined>(undefined);
  // Before the Thread is first read, the bottom of what lies above the opened message: AppKit
  // keeps the opened message in place as newer messages join above it once the reader is past it.
  const kept = useRef<number | undefined>(undefined);
  // Whether the Thread was first read here, which AppKit may have kept the opened message through.
  const first = useRef(false);
  // Notices beneath the opened message's header bring it back into view: the reader's top when
  // it is the newest.
  const top = useCallback(() => {
    if (index === 0) {
      viewport?.top();
    } else if (at.current !== undefined) {
      viewport?.scrollTo(at.current);
    }
  }, [index, viewport]);
  // Scrolls to an older opened message once a layout shows the content a viewport beyond it, so
  // AppKit does not stop short of it, and keeps the content reaching that far as it moves.
  const place = useCallback(() => {
    // Until the Thread is first read, which may move it, the opened message is not placed.
    if (viewport === undefined || section.current === null || !settled) {
      return;
    }
    const { floor } = viewport.get();
    // The newest stays at the top, where the reader opens; a newer message arriving later moves
    // nothing.
    if (index === 0) {
      placed.current = opened;
      // Newer messages gone from the Thread leave no reservation behind.
      if (floor !== undefined) {
        viewport.reserve(undefined);
      }
      return;
    }
    // Measured in the layout committed last, with the content and the reader around it: a layout
    // event may report an earlier one.
    const offset = section.current.offsetTop;
    const content = section.current.offsetParent;
    const extent = content?.getBoundingClientRect().height ?? 0;
    const height = content?.parentElement?.getBoundingClientRect().height ?? 0;
    at.current = offset;
    if (floor !== offset) {
      viewport.reserve(offset);
    }
    if (placed.current !== opened && height > 0 && extent >= offset + height) {
      placed.current = opened;
      // Reached since, by the person or by AppKit keeping it in place, the opened message stays.
      if (
        !first.current ||
        (content?.parentElement?.scrollTop ?? 0) < above(section.current)
      ) {
        viewport.scrollTo(offset);
      }
    }
  }, [index, opened, settled, viewport]);
  // AppKit reports one layout's sizes one by one, the content's before the opened section's:
  // the reader weighs them once all have arrived.
  const timer = useRef<ReturnType<typeof setTimeout>>(undefined);
  const settle = useCallback(() => {
    clearTimeout(timer.current);
    timer.current = setTimeout(place, 0);
  }, [place]);
  const laid = useCallback(() => {
    if (!settled && section.current !== null) {
      kept.current = above(section.current);
    }
    settle();
  }, [settle, settled]);
  // First read as the newest, it stays where the reader opens though its frame does not change,
  // whatever arrives before the reader weighs its layout. Read on past what lay above it before
  // the Thread is first read, it stays where AppKit keeps it: measured where the reader is, as a
  // scroll may not have been reported.
  const read = useRef(settled);
  useLayoutEffect(() => {
    if (settled && index === 0) {
      placed.current = opened;
    } else if (settled && !read.current) {
      const offset = section.current?.offsetParent?.parentElement?.scrollTop;
      placed.current =
        offset !== undefined &&
        kept.current !== undefined &&
        offset >= kept.current
          ? opened
          : undefined;
      first.current = true;
    }
    read.current = settled;
  }, [index, opened, settled]);
  useEffect(
    () =>
      viewport?.subscribe(() => {
        if (settled && placed.current !== opened) {
          settle();
        }
      }),
    [opened, settle, settled, viewport],
  );
  useEffect(
    () => () => {
      clearTimeout(timer.current);
      viewport?.reserve(undefined);
    },
    [viewport],
  );
  return { section, top, laid };
}

// The bottom of what lies above a Thread section in the reader's content, which AppKit keeps the
// section in place below once the reader is past it.
function above(section: View) {
  const before = section.previousElementSibling;
  const content = section.offsetParent;
  return before === null || content === null
    ? 0
    : before.getBoundingClientRect().bottom -
        content.getBoundingClientRect().top;
}

// A Thread message besides the opened one: its compact header and its body.
function ThreadMessage({
  inbox,
  message,
  next,
}: {
  readonly inbox: GmailInbox | ImapInbox;
  readonly message: ThreadEntry;
  // Below another message, after a separator.
  readonly next: boolean;
}) {
  const colors = usePalette();
  const connection = useMailbox()?.id;
  const { anchor, items } = useBlockSender();
  return (
    <View
      style={[
        styles.threadMessage,
        next && [styles.threadNext, { borderTopColor: colors.separator }],
      ]}>
      <View
        ref={anchor}
        collapsable={false}>
        <SenderLine
          message={message}
          items={items(message, connection ?? '', message.id)}
        />
      </View>
      <OutsideMessageZoom>
        <OutsideMessagePrint>
          <BodyBoundary>
            <ReaderBody
              inbox={inbox}
              message={message}
              connection={connection}
            />
          </BodyBoundary>
        </OutsideMessagePrint>
      </OutsideMessageZoom>
    </View>
  );
}

// The mailbox a message is in, counting its Thread's messages when it has others. Plain text is
// outside the accessibility tree, so VoiceOver reads the line from its wrapper.
function MailboxLine({
  address,
  count,
}: {
  readonly address: string;
  readonly count: number;
}) {
  const colors = usePalette();
  const { t } = useLocalization();
  const line =
    count > 1
      ? t('message.inMailboxThread', { mailbox: address, count })
      : t('inbox.inMailbox', { mailbox: address });
  return (
    <View
      accessible
      accessibilityRole="text"
      accessibilityLabel={line}>
      <Text style={[styles.secondary, { color: colors.textSecondary }]}>
        {line}
      </Text>
    </View>
  );
}

// The opened message's Thread, newest first, and the Inbox its reader reads it from. A Gmail or
// Microsoft message, or an IMAP message naming a Thread, shows its Thread as this device holds or
// saved it: alone until another message joins it, its section staying in place as one does.
function useReaderThread(
  state: ReturnType<typeof useInbox>,
  inbox: InboxStore,
  { id, imap }: Readonly<{ id: string; imap: ImapMessage | undefined }>,
) {
  const held = useMemo(
    () =>
      state.kind === 'ready' && 'labels' in state
        ? threadMessages(state, id)
        : [],
    [state, id],
  );
  const saved = useSavedThread(inbox, id);
  if ('rankBodies' in inbox && held.length > 0) {
    return { thread: held, inbox, settled: true };
  }
  if ('savedThread' in inbox && imap?.thread !== undefined) {
    return {
      thread: saved !== undefined && saved.length > 1 ? saved : [imap],
      inbox,
      settled: saved !== undefined,
    };
  }
  return { thread: held, inbox: undefined, settled: true };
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
  const address = mailbox?.address;
  const [responseStatus, setResponseStatus] = useState<ResponseStatus>();
  const { anchor: blockAnchor, items: blockItems } = useBlockSender();
  const colors = usePalette();
  const { t } = useLocalization();
  // An IMAP message can come from any folder this mailbox has read, not only its Inbox.
  const folderMessage = useSyncExternalStore(actions.subscribe, () =>
    'openFolder' in actions ? actions.message(id) : undefined,
  );
  const message = folderMessage ?? shownMessage(state, id);
  const {
    thread,
    inbox: threadInbox,
    settled,
  } = useReaderThread(state, actions, {
    id,
    imap: folderMessage,
  });
  const threaded = threadInbox !== undefined;
  const connection = mailbox?.id;
  const saving = useSaveOutcome(id, readable(state, message));
  const downloads = useRememberedDownloads(use(AccountContext), useProfile());
  const applied = new Set(
    message !== undefined && 'labels' in message ? message.labels : [],
  );
  const labelNames =
    state.kind === 'ready' && 'labels' in state
      ? state.labels
          .filter((label) => applied.has(label.id))
          .map((label) => label.name)
      : [];

  if (state.kind === 'loading') {
    return (
      <ActivityIndicator
        accessibilityLabel={t('message.loading')}
        style={styles.fill}
      />
    );
  }

  if (state.kind === 'locked' || state.kind === 'failed') {
    return (
      <View style={styles.empty}>
        <Text
          accessibilityRole="alert"
          style={[styles.emptyDescription, { color: colors.textPrimary }]}>
          {state.kind === 'locked' ? t('storage.locked') : t('storage.failed')}
        </Text>
        <Action
          label={t('common.retry')}
          onPress={() => {
            void actions.load();
          }}
        />
      </View>
    );
  }

  // The opened message's header, notices and body. In a Thread, its mailbox line also counts the
  // Thread's messages.
  const opened =
    message === undefined ? null : (
      <>
        <MessageMenu target={commandTarget(connection, message)}>
          <View
            ref={blockAnchor}
            collapsable={false}
            style={[styles.metadata, { borderBottomColor: colors.separator }]}>
            <SenderLine
              message={message}
              items={blockItems(message, connection ?? '', message.id)}
            />
            {address === undefined ? null : (
              <MailboxLine
                address={address}
                count={thread.length}
              />
            )}
            {labelNames.length === 0 ? null : (
              <Text style={[styles.secondary, { color: colors.textSecondary }]}>
                {t('message.labels', { labels: labelNames.join(', ') })}
              </Text>
            )}
          </View>
        </MessageMenu>
        <SaveFailedNotice shown={saving.shown} />
        <MessageActionsNotice id={message.id} />
        <ResponseStatusNotice
          status={responseStatus}
          id={message.id}
        />
        <BodyBoundary key={message.id}>
          <ReaderBody
            inbox={actions}
            message={message}
            connection={connection}
          />
        </BodyBoundary>
      </>
    );

  return (
    <ResponseStatusContext value={setResponseStatus}>
      <View style={[styles.fill, { backgroundColor: colors.surfaceContent }]}>
        {message === undefined ? (
          <View style={styles.empty}>
            <View
              accessible
              accessibilityRole="text"
              accessibilityLabel={t('message.unavailableLabel')}
              style={styles.emptyPrompt}>
              <Text
                accessibilityRole="header"
                style={[styles.emptyTitle, { color: colors.textPrimary }]}>
                {t('message.unavailable')}
              </Text>
              <Text
                style={[
                  styles.emptyDescription,
                  { color: colors.textSecondary },
                ]}>
                {t('message.chooseAnother')}
              </Text>
            </View>
          </View>
        ) : (
          <>
            <RegisterCommands
              offer={() =>
                expectedCommands(t, {
                  target: commandTarget(connection, message),
                  disabled: t('commands.unavailable'),
                })
              }
            />
            <ZoomCommands target={commandTarget(connection, message)} />
            <ReaderToolbar>
              <MessageActions
                id={message.id}
                folder={folder}
                onClose={onClose}>
                <ResponseActions
                  key={`${address}:${message.id}`}
                  message={message}
                  onCompose={onCompose}
                />
              </MessageActions>
            </ReaderToolbar>
            <ReaderScrollView
              contentContainerStyle={styles.content}
              keepsPosition={threaded}>
              <Text
                accessibilityRole="header"
                selectable
                style={[styles.subject, { color: colors.textPrimary }]}>
                {message.subject}
              </Text>
              <SaveOutcomeContext value={saving.start}>
                <DownloadsContext value={downloads}>
                  {threadInbox === undefined ? (
                    opened
                  ) : (
                    <ThreadMessages
                      inbox={threadInbox}
                      messages={thread}
                      opened={message.id}
                      settled={settled}>
                      {opened}
                    </ThreadMessages>
                  )}
                </DownloadsContext>
              </SaveOutcomeContext>
            </ReaderScrollView>
            <SaveOutcomeToast shown={saving.shown} />
          </>
        )}
      </View>
    </ResponseStatusContext>
  );
}
