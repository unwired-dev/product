import type { CommandTarget } from '@private-email/mail-core/commands';
import type { MenuItem } from '@private-email/mail-core/context-menu';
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
import { startResponse } from '@private-email/mail-core/responses';
import { spacing } from '@private-email/mail-core/theme';
import Clipboard from '@react-native-clipboard/clipboard';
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
import { ActivityIndicator, StyleSheet, Text, View } from 'react-native';

import type { SavedAttachment } from './message-body.tsx';
import type { InboxStore } from './private-storage.ts';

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
  useMessageCommands,
} from './command-palette.tsx';
import { ContextMenu, GlassGroup, ToolbarButton, useNow } from './design.tsx';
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
  LinkConfirmationProvider,
  MessageBody,
  ReaderScrollView,
  ReaderTop,
  useReaderViewport,
  DownloadsContext,
  SaveOutcomeContext,
} from './message-body.tsx';
import { MessageSummary } from './message-summary.tsx';
import {
  MessageZoomScope,
  OutsideMessageZoom,
  ZoomCommands,
} from './message-zoom.tsx';
import { MessageActions, MessageActionsNotice } from './organize.tsx';
import { AccountContext } from './registration-gate.tsx';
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
  // Every message after the newest starts 16pt under a separator 12pt below the message above.
  threadNext: {
    marginTop: spacing.m,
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

function ToolbarWidth({ children }: { readonly children: ReactNode }) {
  const report = use(ReaderToolbarWidthContext);
  // The toolbar leaves with its message, so the input takes the whole row again.
  useLayoutEffect(
    () => () => {
      report(0);
    },
    [report],
  );
  return (
    <View
      onLayout={({ nativeEvent }) => {
        report(nativeEvent.layout.width);
      }}>
      {children}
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
  if (mailbox === undefined || id === undefined) {
    return <EmptyDetail id={id} />;
  }
  const message = (
    <MessageZoomScope id={`${mailbox}/${id}`}>
      <MailboxMessage
        id={id}
        folder={folder}
        onClose={onClose}
        onCompose={onCompose}
      />
    </MessageZoomScope>
  );
  return (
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
  const start = async (kind: ResponseKind) => {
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
          { name: 'copy', label: t('contextMenu.copyAddress') },
        ]}
        onAccessibilityAction={({ nativeEvent }) => {
          if (nativeEvent.actionName === 'copy') {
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

type ThreadEntry = ReturnType<typeof threadMessages>[number];

// Where `view` lies in the reader's content.
function measureIn(
  viewport: ReturnType<typeof useReaderViewport>,
  view: View | null,
  then: (top: number) => void,
) {
  const content = viewport?.content();
  if (content) {
    view?.measureLayout(content, (_left, top) => {
      then(top);
    });
  }
}

// The opened message's Thread in one flat scroll, newest first: the opened message as `children`,
// each other one under a compact header, a separator between them. Bodies load the opened message
// first, then the others by distance from it. The reader keeps the opened message in view while the
// messages above it lay out, until the person scrolls.
function ThreadMessages({
  inbox,
  messages,
  opened,
  children,
}: {
  readonly inbox: GmailInbox;
  readonly messages: readonly ThreadEntry[];
  readonly opened: string;
  readonly children: ReactNode;
}) {
  const viewport = useReaderViewport();
  const colors = usePalette();
  const section = useRef<View>(null);
  // The offset the reader last scrolled the opened message to; false once the person scrolls.
  const pinned = useRef<number | false | undefined>(undefined);
  // The offsets the reader scrolled it to whose reports have yet to arrive, oldest first.
  const requested = useRef<Array<{ offset: number; time: number }>>([]);
  // Notices beneath the opened message's header bring it back into view.
  const top = useCallback(() => {
    measureIn(viewport, section.current, (at) => {
      viewport?.scrollTo(at);
    });
  }, [viewport]);
  const index = messages.findIndex(({ id }) => id === opened);
  const ids = messages.map(({ id }) => id).join('\n');
  // Requested in that order before each body's own reader asks, which then shares the read.
  useLayoutEffect(() => {
    const order = ids.split('\n');
    const ranked = order
      .flatMap((_, distance) => [
        order[index - distance],
        distance === 0 ? undefined : order[index + distance],
      ])
      .filter((id) => id !== undefined);
    const release = inbox.rankBodies(ranked);
    for (const id of ranked) {
      void inbox.readMessage(id);
    }
    return release;
  }, [inbox, ids, index]);
  useEffect(() => {
    if (viewport === undefined) {
      return undefined;
    }
    let last = viewport.get().reported;
    return viewport.subscribe(() => {
      const at = pinned.current;
      const { reported } = viewport.get();
      // Only AppKit's report of a scroll moves the reader; a layout leaves it where it is.
      if (reported === undefined || reported.offset === last?.offset) {
        return;
      }
      const previous = last?.offset ?? 0;
      last = reported;
      if (at === undefined || at === false) {
        return;
      }
      // AppKit reports each of the reader's own scrolls, possibly after its next request, where
      // it stopped it: at the end of the content the report carries when the request lies past
      // it. A request AppKit never reports, the reader being there already, lapses after a second.
      // A taller window or shorter content also moves the reader back to the content's new end.
      // Any other scroll is the person's.
      const { offset } = reported;
      const end = Math.max(0, reported.extent - reported.height);
      const now = Date.now();
      const pending = requested.current.filter(({ time }) => now - time < 1000);
      const own = pending.findIndex(
        (asked) => Math.abs(offset - Math.min(asked.offset, end)) <= 1,
      );
      requested.current = pending.slice(own + 1);
      if (
        own === -1 &&
        Math.abs(offset - at) > 1 &&
        (Math.abs(offset - end) > 1 || previous <= end + 1)
      ) {
        pinned.current = false;
      }
    });
  }, [viewport]);
  return (
    <LinkConfirmationProvider
      inbox={inbox}
      ids={messages.map(({ id }) => id)}>
      {messages.map((message, position) =>
        message.id === opened ? (
          <View
            key={message.id}
            ref={section}
            collapsable={false}
            onLayout={() => {
              if (position > 0 && pinned.current !== false) {
                measureIn(viewport, section.current, (at) => {
                  if (pinned.current !== false) {
                    pinned.current = at;
                    requested.current.push({ offset: at, time: Date.now() });
                    viewport?.scrollTo(at);
                  }
                });
              }
            }}
            style={[
              styles.threadOpened,
              position > 0 && [
                styles.threadNext,
                { borderTopColor: colors.separator },
              ],
            ]}>
            {position === 0 ? (
              children
            ) : (
              <ReaderTop top={top}>{children}</ReaderTop>
            )}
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

// A Thread message besides the opened one: its compact header and its body.
function ThreadMessage({
  inbox,
  message,
  next,
}: {
  readonly inbox: GmailInbox;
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
        <ReaderBody
          inbox={inbox}
          message={message}
          connection={connection}
        />
      </OutsideMessageZoom>
    </View>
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
  // The opened Gmail message's Thread as this device holds it, newest first.
  const thread = useMemo(
    () =>
      state.kind === 'ready' && 'labels' in state
        ? threadMessages(state, id)
        : [],
    [state, id],
  );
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
              <Text style={[styles.secondary, { color: colors.textSecondary }]}>
                {thread.length > 1
                  ? t('message.inMailboxThread', {
                      mailbox: address,
                      count: thread.length,
                    })
                  : t('inbox.inMailbox', { mailbox: address })}
              </Text>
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
        <ReaderBody
          key={message.id}
          inbox={actions}
          message={message}
          connection={connection}
        />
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
            <View style={styles.toolbar}>
              <ToolbarWidth>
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
              </ToolbarWidth>
            </View>
            <ReaderScrollView contentContainerStyle={styles.content}>
              <Text
                accessibilityRole="header"
                selectable
                style={[styles.subject, { color: colors.textPrimary }]}>
                {message.subject}
              </Text>
              <SaveOutcomeContext value={saving.start}>
                <DownloadsContext value={downloads}>
                  {thread.length > 1 && 'rankBodies' in actions ? (
                    <ThreadMessages
                      inbox={actions}
                      messages={thread}
                      opened={message.id}>
                      {opened}
                    </ThreadMessages>
                  ) : (
                    opened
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
