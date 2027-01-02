import { messageDay, messageMonth } from '@private-email/localization';
import * as Deferred from 'effect/Deferred';
import * as Effect from 'effect/Effect';
import * as Option from 'effect/Option';
import * as Result from 'effect/Result';
import * as Schema from 'effect/Schema';

import type {
  ImapFolder,
  ImapInbox,
  ImapInboxState,
  ImapMessage,
  ImapSearchPage,
  NativeImapMailbox,
} from './imap-inbox.ts';
import type {
  GmailInbox,
  GmailInboxState,
  GmailMessage,
  GmailPause,
  GmailSearchPage,
  HistoryWrite,
  NativeGmailMailbox,
  RemoteResource,
} from './inbox-store.ts';
import type { ReadProgress } from './mailbox-read.ts';
import type { ArrivedMessage, NotificationMailbox } from './notifications.ts';
import type {
  MailboxConnection,
  MailGrantProvider,
  MailProvider,
  RegistrationSnapshot,
} from './registration-snapshot.ts';
import type { Registration } from './registration.ts';

import { logNote, rejectionCode } from './diagnostics.ts';
import { gmailAction, inView, labelsOf, resultView } from './gmail-actions.ts';
import { imapRoleFolder, searchedFolders } from './imap-actions.ts';
import { createImapInbox, createImapReceipts } from './imap-inbox.ts';
import { createBodyLoads, createInboxStore } from './inbox-store.ts';
import { folded, searchQuery } from './mailbox-matching.ts';
import { newestFirst } from './mailbox-views.ts';
import {
  defaultProfile,
  mailboxesOf,
  unavailableProfile,
} from './registration-snapshot.ts';
import { canOpenInbox } from './registration.ts';

export { filterMessages, matchedRanges } from './mailbox-matching.ts';
export type { InboxFilter } from './mailbox-matching.ts';
export { createPinsMailbox } from './pins-mailbox.ts';
export type { MailboxProblem } from './mailbox-views.ts';
export type { RowMotionState, ShownRows } from './mailbox-motion.ts';
export {
  advanceRowMotion,
  motionIdentityOf,
  organizingWork,
  placeLeavingRows,
  restingRowMotion,
} from './mailbox-motion.ts';
export {
  failedFolders,
  folderListing,
  folderUnlisted,
  withoutSearchLeft,
  withoutSearchOnly,
  gmailMailbox,
  historyMailbox,
  gmailViewRow,
  gmailViewName,
  mailboxFolder,
  listedFolder,
  inboxChoice,
  inboxUnlisted,
  mailboxSidebar,
  notIncludedDetail,
  profileMailboxes,
  createUnifiedMailboxRetention,
  unifiedFolders,
  unifiedMailbox,
  unifiedRow,
  unifiedRoles,
  allInboxes,
  pinsMailbox,
  favoriteRow,
  favoriteRows,
  favoriteView,
  showsFavorite,
  spansMailboxes,
  listLoading,
  hasNoMail,
  emptyDetail,
  moveFavorite,
  showFavorite,
  folderRows,
  messageRowLabel,
  messageRowPreview,
  moveFolder,
  sectionFolders,
  sectionShown,
  showFolder,
  threadRows,
} from './mailbox-views.ts';
export type {
  Favorite,
  FavoriteEntries,
  Section,
  SectionFolders,
  Sections,
  UnifiedRole,
} from './mailbox-views.ts';
export {
  ambiguousFolders,
  folderChoice,
  folderSummary,
  startingPicks,
} from './folder-choice.ts';
export type { FolderRole } from './folder-choice.ts';

type Scope = Readonly<{
  connection: string;
  address: string;
  generation: string;
}>;
// A provider read's cancellation and progress handler.
type Read = Readonly<{
  signal?: Readonly<AbortSignal>;
  progress?: ReadProgress;
}>;
// The cancellation and progress handler a read was given.
const read = ({ signal, progress }: Read) => ({
  ...(signal === undefined ? {} : { signal }),
  ...(progress === undefined ? {} : { progress }),
});

// The native module's mailbox operations, each naming the Mailbox Connection it belongs to.
export interface NativeGmailMailboxes {
  readonly graphDiscard: (
    messageId: string,
    mailbox: Scope,
  ) => Promise<unknown>;
  readonly gmailRequest: (
    path: string,
    query: ReadonlyArray<readonly [string, string]>,
    mailbox: Scope & Read,
  ) => Promise<unknown>;
  readonly graphRequest: (
    url: string,
    mailbox: Scope & Read,
  ) => Promise<unknown>;
  readonly gmailModify: (
    change: Parameters<NativeGmailMailbox['gmailModify']>[0],
    mailbox: Scope,
  ) => Promise<unknown>;
  readonly graphModify: (
    change: Parameters<NativeGmailMailbox['graphModify']>[0],
    mailbox: Scope,
  ) => Promise<unknown>;
  readonly gmailCreateLabel: (name: string, mailbox: Scope) => Promise<unknown>;
  readonly gmailSaveVacation: (
    vacation: Parameters<NativeGmailMailbox['gmailSaveVacation']>[0],
    mailbox: Scope,
  ) => Promise<unknown>;
  readonly graphSaveAutomaticReplies: (
    automaticReplies: Parameters<
      NativeGmailMailbox['graphSaveAutomaticReplies']
    >[0],
    mailbox: Scope,
  ) => Promise<unknown>;
  readonly graphChangeCategory: (
    change: Parameters<NativeGmailMailbox['graphChangeCategory']>[0],
    mailbox: Scope,
  ) => Promise<unknown>;
  readonly gmailSend: (
    message: Parameters<NativeGmailMailbox['gmailSend']>[0],
    mailbox: Scope,
  ) => Promise<unknown>;
  readonly graphSend: (
    message: Parameters<NativeGmailMailbox['graphSend']>[0],
    mailbox: Scope,
  ) => Promise<unknown>;
  readonly graphPrepare: (
    draft: Parameters<NativeGmailMailbox['graphPrepare']>[0],
    mailbox: Scope,
  ) => Promise<unknown>;
  readonly openMailbox: (connection: string) => Promise<unknown>;
  readonly openCachedMailbox: (connection: string) => Promise<unknown>;
  // Each connection's cache, `{ cache }`, or the code its open rejected with, `{ code }`, behind
  // one revocation query.
  readonly openSavedMailboxes: (
    connections: readonly string[],
  ) => Promise<unknown>;
  // oxlint-disable-next-line eslint/max-params -- The history write rides on the native commit.
  readonly commitMailbox: (
    mailbox: Scope,
    expectedRevision: number,
    document: string,
    // The bridge needs every argument, so hosts pass null when no history segments change.
    history?: HistoryWrite | null,
  ) => Promise<unknown>;
  readonly openMailboxSegment: (
    mailbox: Scope,
    name: string,
  ) => Promise<unknown>;
  readonly openMessageBody: (mailbox: Scope, id: string) => Promise<unknown>;
  readonly commitMessageBody: (
    mailbox: Scope,
    id: string,
    admission: Parameters<NativeGmailMailbox['commitMessageBody']>[2],
  ) => Promise<unknown>;
  readonly listMessageBodies: (
    mailbox: Scope,
    ids: readonly string[],
  ) => Promise<unknown>;
  readonly readMessageBodies: (
    mailbox: Scope,
    ids: readonly string[],
  ) => Promise<unknown>;
  readonly retainMessageBodies: (
    mailbox: Scope & Readonly<{ revision: number }>,
    ids: readonly string[],
    protectedIds: readonly string[],
  ) => Promise<unknown>;
  readonly saveAttachment: (
    mailbox: Scope,
    attachment: Parameters<NativeGmailMailbox['saveAttachment']>[1],
  ) => Promise<unknown>;
  readonly discardAttachment: (
    mailbox: Scope,
    file: string,
  ) => Promise<unknown>;
  // oxlint-disable-next-line eslint/max-params -- A repeated presentation's name rides on the native call.
  readonly presentAttachment: (
    mailbox: Scope,
    file: string,
    action: Parameters<NativeGmailMailbox['presentAttachment']>[2],
    request: string,
  ) => Promise<unknown>;
  readonly openRemoteContent: (
    mailbox: Scope,
    resource: RemoteResource,
  ) => Promise<unknown>;
  readonly touchRemoteContent: (
    mailbox: Scope,
    resource: RemoteResource,
  ) => Promise<unknown>;
  readonly fetchRemoteContent: (
    mailbox: Scope,
    url: string,
    request: Readonly<{ session: string; request: string }>,
  ) => Promise<unknown>;
  readonly cancelRemoteContent: (
    mailbox: Scope,
    session: string,
    finished: boolean,
  ) => Promise<unknown>;
  readonly commitRemoteContent: (
    mailbox: Scope,
    resource: RemoteResource,
    admission: Parameters<NativeGmailMailbox['commitRemoteContent']>[2],
  ) => Promise<unknown>;
  // A Standards-Based Mailbox Connection's server reads.
  readonly imapOpen: (mailbox: Scope) => Promise<unknown>;
  readonly imapCapabilities: (
    mailbox: Scope,
    session: Parameters<NativeImapMailbox['imapCapabilities']>[1],
  ) => Promise<unknown>;
  readonly imapListFolders: (
    mailbox: Scope,
    session: Parameters<NativeImapMailbox['imapListFolders']>[1],
  ) => Promise<unknown>;
  readonly imapClose: (
    mailbox: Scope,
    session: Parameters<NativeImapMailbox['imapClose']>[1],
  ) => Promise<unknown>;
  readonly imapExamine: (
    mailbox: Scope,
    request: Parameters<NativeImapMailbox['imapExamine']>[1],
  ) => Promise<unknown>;
  readonly imapEnvelopes: (
    mailbox: Scope,
    request: Parameters<NativeImapMailbox['imapEnvelopes']>[1],
  ) => Promise<unknown>;
  readonly imapFlags: (
    mailbox: Scope,
    request: Parameters<NativeImapMailbox['imapFlags']>[1],
  ) => Promise<unknown>;
  readonly imapHistory: (
    mailbox: Scope,
    request: Parameters<NativeImapMailbox['imapHistory']>[1],
  ) => Promise<unknown>;
  readonly imapMessage: (
    mailbox: Scope & Readonly<{ signal?: Readonly<AbortSignal> }>,
    message: Parameters<NativeImapMailbox['imapMessage']>[1],
  ) => Promise<unknown>;
  readonly imapHeaders: (
    mailbox: Scope,
    request: Parameters<NativeImapMailbox['imapHeaders']>[1],
  ) => Promise<unknown>;
  readonly imapSelect: (
    mailbox: Scope,
    request: Parameters<NativeImapMailbox['imapSelect']>[1],
  ) => Promise<unknown>;
  readonly imapStore: (
    mailbox: Scope,
    request: Parameters<NativeImapMailbox['imapStore']>[1],
  ) => Promise<unknown>;
  readonly imapMove: (
    mailbox: Scope,
    request: Parameters<NativeImapMailbox['imapMove']>[1],
  ) => Promise<unknown>;
  readonly imapCopy: (
    mailbox: Scope,
    request: Parameters<NativeImapMailbox['imapCopy']>[1],
  ) => Promise<unknown>;
  readonly imapExpunge: (
    mailbox: Scope,
    request: Parameters<NativeImapMailbox['imapExpunge']>[1],
  ) => Promise<unknown>;
  readonly imapSearch: (
    mailbox: Scope,
    request: Parameters<NativeImapMailbox['imapSearch']>[1],
  ) => Promise<unknown>;
  readonly imapIdle: (
    mailbox: Scope,
    request: Parameters<NativeImapMailbox['imapIdle']>[1],
  ) => Promise<unknown>;
  readonly imapSend: (
    message: Parameters<NativeImapMailbox['imapSend']>[0],
    mailbox: Scope,
  ) => Promise<unknown>;
  readonly imapAppend: (
    mailbox: Scope,
    request: Parameters<NativeImapMailbox['imapAppend']>[1],
  ) => Promise<unknown>;
}

// One connection's view of the native module: every call names that connection, and only the
// fields native code checks cross the bridge.
// The fields of a mailbox scope native code checks, for one connection.
const scopeOf =
  (connection: string) =>
  ({
    address,
    generation,
  }: Readonly<{ address: string; generation: string }>) => ({
    connection,
    address,
    generation,
  });

const bound = (
  native: NativeGmailMailboxes,
  connection: string,
): NativeGmailMailbox => {
  const scope = scopeOf(connection);
  return {
    gmailRequest: (path, query, mailbox) =>
      native.gmailRequest(path, query, { ...scope(mailbox), ...read(mailbox) }),
    graphRequest: (url, mailbox) =>
      native.graphRequest(url, { ...scope(mailbox), ...read(mailbox) }),
    gmailModify: (change, mailbox) =>
      native.gmailModify(change, scope(mailbox)),
    graphModify: (change, mailbox) =>
      native.graphModify(change, scope(mailbox)),
    gmailCreateLabel: (name, mailbox) =>
      native.gmailCreateLabel(name, scope(mailbox)),
    gmailSaveVacation: (vacation, mailbox) =>
      native.gmailSaveVacation(vacation, scope(mailbox)),
    graphSaveAutomaticReplies: (automaticReplies, mailbox) =>
      native.graphSaveAutomaticReplies(automaticReplies, scope(mailbox)),
    graphChangeCategory: (change, mailbox) =>
      native.graphChangeCategory(change, scope(mailbox)),
    gmailSend: (message, mailbox) => native.gmailSend(message, scope(mailbox)),
    graphSend: (message, mailbox) => native.graphSend(message, scope(mailbox)),
    graphPrepare: (draft, mailbox) =>
      native.graphPrepare(draft, scope(mailbox)),
    graphDiscard: (messageId, mailbox) =>
      native.graphDiscard(messageId, scope(mailbox)),
    openMailbox: () => native.openMailbox(connection),
    openCachedMailbox: () => native.openCachedMailbox(connection),
    // oxlint-disable-next-line eslint/max-params -- The history write rides on the native commit.
    commitMailbox: (mailbox, expectedRevision, document, history) =>
      native.commitMailbox(scope(mailbox), expectedRevision, document, history),
    openMailboxSegment: (mailbox, name) =>
      native.openMailboxSegment(scope(mailbox), name),
    openMessageBody: (mailbox, id) =>
      native.openMessageBody(scope(mailbox), id),
    commitMessageBody: (mailbox, id, admission) =>
      native.commitMessageBody(scope(mailbox), id, admission),
    listMessageBodies: (mailbox, ids) =>
      native.listMessageBodies(scope(mailbox), ids),
    readMessageBodies: (mailbox, ids) =>
      native.readMessageBodies(scope(mailbox), ids),
    retainMessageBodies: (mailbox, ids, protectedIds) =>
      native.retainMessageBodies(
        { ...scope(mailbox), revision: mailbox.revision },
        ids,
        protectedIds,
      ),
    saveAttachment: (mailbox, attachment) =>
      native.saveAttachment(scope(mailbox), attachment),
    discardAttachment: (mailbox, file) =>
      native.discardAttachment(scope(mailbox), file),
    // oxlint-disable-next-line eslint/max-params -- A repeated presentation's name rides on the native call.
    presentAttachment: (mailbox, file, action, request) =>
      native.presentAttachment(scope(mailbox), file, action, request),
    openRemoteContent: (mailbox, resource) =>
      native.openRemoteContent(scope(mailbox), resource),
    touchRemoteContent: (mailbox, resource) =>
      native.touchRemoteContent(scope(mailbox), resource),
    fetchRemoteContent: (mailbox, url, request) =>
      native.fetchRemoteContent(scope(mailbox), url, request),
    cancelRemoteContent: (mailbox, session, finished) =>
      native.cancelRemoteContent(scope(mailbox), session, finished),
    commitRemoteContent: (mailbox, resource, admission) =>
      native.commitRemoteContent(scope(mailbox), resource, admission),
  };
};

// An IMAP connection's view of the native module, scoped as the Gmail view is.
const boundImap = (
  native: NativeGmailMailboxes,
  connection: string,
): NativeImapMailbox => {
  const scope = scopeOf(connection);
  // The encrypted cache, Remote Message Content and Downloaded Attachments are reached as for
  // Gmail.
  const cache = bound(native, connection);
  return {
    imapOpen: (mailbox) => native.imapOpen(scope(mailbox)),
    imapCapabilities: (mailbox, session) =>
      native.imapCapabilities(scope(mailbox), session),
    imapListFolders: (mailbox, session) =>
      native.imapListFolders(scope(mailbox), session),
    imapClose: (mailbox, session) => native.imapClose(scope(mailbox), session),
    imapExamine: (mailbox, request) =>
      native.imapExamine(scope(mailbox), request),
    imapEnvelopes: (mailbox, request) =>
      native.imapEnvelopes(scope(mailbox), request),
    imapFlags: (mailbox, request) => native.imapFlags(scope(mailbox), request),
    imapHistory: (mailbox, request) =>
      native.imapHistory(scope(mailbox), request),
    imapMessage: (mailbox, message) =>
      native.imapMessage(
        {
          ...scope(mailbox),
          ...(mailbox.signal === undefined ? {} : { signal: mailbox.signal }),
        },
        message,
      ),
    imapHeaders: (mailbox, request) =>
      native.imapHeaders(scope(mailbox), request),
    imapSelect: (mailbox, request) =>
      native.imapSelect(scope(mailbox), request),
    imapStore: (mailbox, request) => native.imapStore(scope(mailbox), request),
    imapMove: (mailbox, request) => native.imapMove(scope(mailbox), request),
    imapCopy: (mailbox, request) => native.imapCopy(scope(mailbox), request),
    imapExpunge: (mailbox, request) =>
      native.imapExpunge(scope(mailbox), request),
    imapSearch: (mailbox, request) =>
      native.imapSearch(scope(mailbox), request),
    imapIdle: (mailbox, request) => native.imapIdle(scope(mailbox), request),
    imapSend: (message, mailbox) => native.imapSend(message, scope(mailbox)),
    imapAppend: (mailbox, request) =>
      native.imapAppend(scope(mailbox), request),
    openMailbox: cache.openMailbox,
    openCachedMailbox: cache.openCachedMailbox,
    commitMailbox: cache.commitMailbox,
    openMailboxSegment: cache.openMailboxSegment,
    openMessageBody: cache.openMessageBody,
    commitMessageBody: cache.commitMessageBody,
    listMessageBodies: cache.listMessageBodies,
    readMessageBodies: cache.readMessageBodies,
    retainMessageBodies: cache.retainMessageBodies,
    saveAttachment: cache.saveAttachment,
    discardAttachment: cache.discardAttachment,
    presentAttachment: cache.presentAttachment,
    openRemoteContent: cache.openRemoteContent,
    touchRemoteContent: cache.touchRemoteContent,
    fetchRemoteContent: cache.fetchRemoteContent,
    cancelRemoteContent: cache.cancelRemoteContent,
    commitRemoteContent: cache.commitRemoteContent,
  };
};

export type Mailbox = Readonly<{
  id: string;
  provider: MailGrantProvider;
  address: string;
  // The owning Mail Profile.
  profile: string;
  inbox: GmailInbox;
  state: GmailInboxState;
}>;

// A Standards-Based Mailbox Connection's Inbox; it receives mail only.
export type ImapMailbox = Readonly<{
  id: string;
  provider: 'imap';
  address: string;
  profile: string;
  inbox: ImapInbox;
  state: ImapInboxState;
}>;

const loading = { kind: 'loading' } as const;

// The Inbox shows only its own mailbox's mail, never a previous address's.
const visible = <S extends Readonly<{ kind: string; address?: string }>>(
  state: S,
  address: string,
) => (state.kind === 'ready' && state.address !== address ? loading : state);

type OpenMailbox = Readonly<{
  account: string;
  epoch: string;
  id: string;
  provider: MailProvider;
  address: string;
  profile: string;
  connectionOwner: string;
  owner: string;
  folders: MailboxConnection['folders'];
  state: MailboxConnection['state'];
}>;

// The connections the signed-in account lists, also while registration needs a mailbox, each owned
// by its Product Account, connection and address.
const listedMailboxes = (
  account: RegistrationSnapshot,
): readonly OpenMailbox[] =>
  account.kind === 'signed-out'
    ? []
    : mailboxesOf(account).map(
        ({ id, provider, address, profile, epoch, folders, state }) => {
          const connectionOwner = [
            account.productAccountId,
            id,
            address,
            epoch ?? 'legacy',
          ].join('\n');
          return {
            account: account.productAccountId,
            epoch: epoch ?? 'legacy',
            id,
            provider,
            address,
            profile,
            folders,
            state,
            connectionOwner,
            // A transfer replaces the IMAP Inbox and its queue, but keeps late move replies.
            owner:
              provider === 'imap'
                ? `${connectionOwner}\n${profile}`
                : connectionOwner,
          };
        },
      );
// The connections whose Inbox can open.
const openMailboxes = (account: RegistrationSnapshot) =>
  canOpenInbox(account)
    ? listedMailboxes(account).filter(({ state }) => state !== 'authorization')
    : [];

// The Inbox open for one connection; an IMAP one is read through its folders.
type Opened = Readonly<
  { owner: string; address: string; unsubscribe: () => void } & (
    | { provider: MailGrantProvider; inbox: GmailInbox }
    | { provider: 'imap'; inbox: ImapInbox }
  )
>;

// One connection's cache from a shared native call, or the code its open rejected with.
const decodeSavedOpens = Schema.decodeUnknownOption(
  Schema.Record(Schema.String, Schema.Unknown),
);
const decodeSavedOpen = Schema.decodeUnknownOption(
  Schema.Union([
    Schema.Struct({ cache: Schema.Unknown }),
    Schema.Struct({ code: Schema.String }),
  ]),
  { onExcessProperty: 'error' },
);

// The messages screening moves to Trash, looked up once per arrival of a burst of any size.
const movedBy = (screened: Readonly<{ move: readonly string[] }> | undefined) =>
  new Set(screened?.move);

// One Inbox per Mailbox Connection that can open, in the order the connections were added, read
// from Gmail, Microsoft Graph or IMAP. Each keeps its own cache, changes, synchronization and
// authorization; a connection that needs authorization again, is removed, or changes Product
// Account or address loses its Inbox and the mail it held in memory.
export function createMailboxes(
  native: NativeGmailMailboxes,
  registration: Pick<Registration, 'subscribe' | 'getSnapshot'> &
    Partial<Pick<Registration, 'refreshInbox'>>,
  {
    removed,
    arrived,
    screen,
    relocated,
  }: Readonly<{
    removed?: () => void;
    // New Inbox mail for a connection whose New Mail Notifications are on, while it still
    // belongs to the same Product Account and incarnation, and its current Mail Profile.
    // `eligible` and `profile` answer again later, so posting can recheck after its own
    // asynchronous work.
    arrived?: (
      mailbox: NotificationMailbox &
        Readonly<{ address: string; profile: () => string | undefined }>,
      messages: readonly ArrivedMessage[],
      eligible: () => boolean,
    ) => void | Promise<void>;
    // Which new Inbox mail the connection's current Mail Profile blocks, and which of it to move
    // to Trash; see BlockedSenders' `screen`. Undefined lets every message through.
    screen?: (
      profile: string,
      // `moves` says whether the connection can move them to Trash now.
      connection: Readonly<{ id: string; moves: boolean }>,
      messages: ReadonlyArray<
        ArrivedMessage & Readonly<{ receivedAt: string }>
      >,
    ) => Promise<
      | Readonly<{ blocked: ReadonlySet<string>; move: readonly string[] }>
      | undefined
    >;
    // An IMAP message `connection`'s server moved from ID `from`, with the ID it has now, or
    // undefined when the server did not say its new UID; resolves whether it kept that.
    relocated?: (
      connection: string,
      from: string,
      to: string | undefined,
    ) => Promise<boolean>;
  }> = {},
) {
  const shared = createBodyLoads();
  // A usage limit's automatic resume verifies its connection first, as a push wake does.
  const { refreshInbox } = registration;
  const inboxes = new Map<string, Opened>();
  // Each IMAP connection's moves, shared by the Inboxes its owner opens here, also across a gap
  // while it needs authorization, until the owner leaves; see createImapReceipts.
  const receipts = new Map<string, ReturnType<typeof createImapReceipts>>();
  const receiptsOf = (owner: string, id: string) => {
    const known = receipts.get(owner);
    if (known !== undefined) {
      return known;
    }
    const created = createImapReceipts(
      relocated && ((from, to) => relocated(id, from, to)),
    );
    receipts.set(owner, created);
    return created;
  };
  // The time Gmail named for a connection whose Inbox closed while waiting for it, such as when
  // the Product Sign-In could not be confirmed, kept for that connection's owner.
  const keptPauses = new Map<
    string,
    GmailPause & Readonly<{ owner: string }>
  >();
  let keptSnapshot: RegistrationSnapshot | undefined = undefined;
  let order: readonly OpenMailbox[] = [];
  let connections: ReadonlyArray<Mailbox | ImapMailbox> = [];
  let snapshot: readonly Mailbox[] = [];
  // While watched, each IMAP Inbox waits with IDLE; stopping a watch ends its future waits.
  let watched = false;
  const watches = new Map<string, () => void>();
  // Set once the host loads, so a connection added later synchronizes as soon as it appears.
  let started = false;
  const listeners = new Set<() => void>();
  // The connection's listing; its Inbox shows only its own address's mail.
  const listing = (
    id: string,
    profile: string,
  ): Mailbox | ImapMailbox | undefined => {
    const entry = inboxes.get(id);
    if (entry === undefined) {
      return undefined;
    }
    const { provider, address } = entry;
    return provider === 'imap'
      ? {
          id,
          provider,
          address,
          profile,
          inbox: entry.inbox,
          state: visible(entry.inbox.getSnapshot(), address),
        }
      : {
          id,
          provider,
          address,
          profile,
          inbox: entry.inbox,
          state: visible(entry.inbox.getSnapshot(), address),
        };
  };
  const notify = () => {
    connections = order.flatMap(({ id, profile }) => {
      const next = listing(id, profile);
      const previous = connections.find((mailbox) => mailbox.id === id);
      if (next === undefined) {
        return [];
      }
      return previous !== undefined &&
        previous.inbox === next.inbox &&
        previous.state === next.state &&
        previous.profile === profile
        ? [previous]
        : [next];
    });
    const gmail = connections.filter(
      (mailbox): mailbox is Mailbox => mailbox.provider !== 'imap',
    );
    snapshot =
      gmail.length === snapshot.length &&
      gmail.every((mailbox, index) => mailbox === snapshot[index])
        ? snapshot
        : gmail;
    for (const listener of listeners) {
      listener();
    }
  };
  // Retires the moves of each owner the account no longer lists.
  const retireReceipts = (account: RegistrationSnapshot) => {
    const owners = new Set(
      listedMailboxes(account).map(({ connectionOwner }) => connectionOwner),
    );
    for (const [owner, kept] of receipts) {
      if (!owners.has(owner)) {
        kept.retire();
        receipts.delete(owner);
      }
    }
  };
  // Forgets each Inbox whose connection left, then opens one for each new connection.
  const forgetClosed = (open: readonly OpenMailbox[]) => {
    let changed = false;
    for (const [id, entry] of inboxes) {
      if (!open.some((mailbox) => mailbox.owner === entry.owner)) {
        inboxes.delete(id);
        watches.get(id)?.();
        watches.delete(id);
        entry.unsubscribe();
        const pause =
          entry.provider === 'imap' ? undefined : entry.inbox.pause();
        if (pause !== undefined) {
          keptPauses.set(id, { ...pause, owner: entry.owner });
        }
        entry.inbox.forget();
        changed = true;
      }
    }
    return changed;
  };
  // Gmail's time for a connection reopened with the same owner, while it is still to come. Once it
  // passed, verification that skipped the connection left it opening from its cache: its Inbox
  // verifies at once.
  const keptPauseOf = ({ id, owner, state }: OpenMailbox) => {
    const kept = keptPauses.get(id);
    keptPauses.delete(id);
    return kept?.owner === owner &&
      (kept.until > Date.now() || state === 'cached')
      ? { keptPause: kept }
      : {};
  };
  const openNew = (
    open: readonly OpenMailbox[],
    mailboxLoading: 'automatic' | 'explicit',
  ) => {
    const added = open.filter(({ id }) => !inboxes.has(id));
    for (const opening of added) {
      const {
        id,
        provider,
        address,
        owner,
        account: productAccount,
        epoch,
        folders,
      } = opening;
      const kept = keptPauseOf(opening);
      // Notifications follow the connection while it keeps this owner and its switch is on.
      const eligible = () => {
        const { snapshot: account } = registration.getSnapshot();
        return (
          openMailboxes(account).some(
            (mailbox) => mailbox.id === id && mailbox.owner === owner,
          ) &&
          mailboxesOf(account).some(
            (mailbox) => mailbox.id === id && mailbox.notifications === true,
          )
        );
      };
      // The connection's Mail Profile now, which it can move out of while its Inbox is open.
      const profile = () =>
        openMailboxes(registration.getSnapshot().snapshot).find(
          (mailbox) => mailbox.id === id && mailbox.owner === owner,
        )?.profile;
      // Mail from a Blocked Sender of the connection's current Mail Profile posts no notification,
      // whether or not notifications are on, and moves to Trash through the reader's queued change.
      // `trashing` is how the connection takes a message to Trash now, or undefined without one.
      // `earlier` arrivals, beyond the reader's window, are screened but never notified.
      const report =
        <M extends ArrivedMessage & Readonly<{ receivedAt: string }>>(
          trashing: () => ((message: M) => void) | undefined,
        ) =>
        async (listed: readonly M[], earlier: readonly M[] = []) => {
          const arrivals = [...listed, ...earlier];
          const trash = trashing();
          const screenedFor = profile();
          const result =
            screenedFor === undefined
              ? undefined
              : await screen?.(
                  screenedFor,
                  { id, moves: trash !== undefined },
                  arrivals,
                );
          // A connection moved to another Profile meanwhile follows neither Profile's blocks.
          const screened = profile() === screenedFor ? result : undefined;
          const move = movedBy(screened);
          const moving = arrivals.filter((message) => move.has(message.id));
          for (const message of moving) {
            trash?.(message);
          }
          const messages = listed.filter(
            (message) => screened?.blocked.has(message.id) !== true,
          );
          if (arrived === undefined || messages.length === 0) {
            return;
          }
          if (eligible()) {
            return arrived(
              {
                account: productAccount,
                connection: id,
                epoch,
                address,
                // Check the connection's current Profile at delivery.
                profile: () =>
                  mailboxesOf(registration.getSnapshot().snapshot).find(
                    (mailbox) => mailbox.id === id,
                  )?.profile,
              },
              messages,
              eligible,
            );
          }
          return Effect.runPromise(
            logNote(
              'New mail notifications not posted: connection closed or its notifications off',
            ),
          );
        };
      // The Inbox open for this connection and owner, which the arrival's message came from.
      const own = () => {
        const entry = inboxes.get(id);
        return entry?.owner === owner ? entry : undefined;
      };
      const queueOwner = {
        account: productAccount,
        connection: id,
        profile: opening.profile,
        ...(epoch === 'legacy' ? {} : { epoch }),
      };
      const opened =
        provider === 'imap'
          ? {
              provider,
              inbox: createImapInbox(boundImap(native, id), {
                removed,
                queueOwner,
                // Only a server that moves messages, to the Trash folder it declares or the
                // person chose.
                arrived: report<ImapMessage>(() => {
                  const entry = own();
                  if (entry?.provider !== 'imap') {
                    return undefined;
                  }
                  const state = entry.inbox.getSnapshot();
                  const destination =
                    state.kind === 'ready' && state.capabilities?.moves === true
                      ? imapRoleFolder(state.folders, 'trash')
                      : undefined;
                  return destination === undefined
                    ? undefined
                    : (message) => {
                        void entry.inbox.organize(
                          message,
                          { kind: 'trash', destination },
                          { quiet: true },
                        );
                      };
                }),
                shared,
                connection: id,
                chosen: folders,
                receipts: receiptsOf(opening.connectionOwner, id),
              }),
            }
          : {
              provider,
              inbox: createInboxStore(bound(native, id), {
                removed,
                // Microsoft without a Deleted Items folder offers no Trash, which changes nothing.
                arrived: report<GmailMessage>(() => {
                  const entry = own();
                  if (entry === undefined || entry.provider === 'imap') {
                    return undefined;
                  }
                  const state = entry.inbox.getSnapshot();
                  return state.kind === 'ready' &&
                    state.unavailableActions?.includes('trash') !== true
                    ? (message) => {
                        void entry.inbox.organize(message, gmailAction.trash, {
                          quiet: true,
                        });
                      }
                    : undefined;
                }),
                shared,
                connection: id,
                queueOwner: () => ({
                  ...queueOwner,
                  profile: profile() ?? queueOwner.profile,
                }),
                provider,
                ...kept,
                ...(refreshInbox === undefined
                  ? {}
                  : {
                      verify: async (load: () => Promise<void>) => {
                        try {
                          await refreshInbox(load, 'explicit', id);
                        } catch {
                          // Registration reports its failure; the Inbox keeps its saved mail.
                        }
                      },
                    }),
              }),
            };
      inboxes.set(id, {
        ...opened,
        owner,
        address,
        unsubscribe: opened.inbox.subscribe(notify),
      });
      if (started && mailboxLoading === 'automatic') {
        void opened.inbox.load();
      }
      if (watched && opened.provider === 'imap') {
        watches.set(id, opened.inbox.watch());
      }
    }
    return added.length > 0;
  };
  // Password repair renews the native generation without changing the connection's listing, so
  // the Inbox this process already held for it reopens at the new generation and reads again. A
  // connection first opened by this change loads as any new one does.
  const reloadRepaired = (
    connection: string,
    held: (() => void) | undefined,
  ) => {
    const entry = inboxes.get(connection);
    // The same subscription means this process held the Inbox before the repair.
    if (
      started &&
      held !== undefined &&
      entry?.provider === 'imap' &&
      entry.unsubscribe === held
    ) {
      void entry.inbox.load();
    }
  };
  const chooseFolders = (open: readonly OpenMailbox[]) => {
    for (const { id, folders } of open) {
      const entry = inboxes.get(id);
      if (entry?.provider === 'imap') {
        entry.inbox.choose(folders);
      }
    }
  };
  // An Inbox whose synchronization a foreground restore invalidated synchronizes again.
  const resumeInterrupted = () => {
    for (const { inbox } of inboxes.values()) {
      inbox.resume();
    }
  };
  // IMAP reopens on a Profile change to recheck the owner of saved actions.
  const follow = (
    mailboxLoading: 'automatic' | 'explicit' = 'automatic',
    repairedImap?: string,
  ) => {
    const held =
      repairedImap === undefined
        ? undefined
        : inboxes.get(repairedImap)?.unsubscribe;
    const { snapshot: account, busy, failed } = registration.getSnapshot();
    const open = openMailboxes(account);
    const closed = forgetClosed(open);
    retireReceipts(account);
    const opened = openNew(open, mailboxLoading);
    // A pause outlasts its Inbox while registration runs, fails, or names why setup paused, as an
    // unconfirmed Product Sign-In does. A cancelled sign-in republishes the same snapshot, which
    // keeps it too. Any other settled change reopened, removed or signed out its connection, or it
    // needs authorization: that ends its pause.
    if (
      account !== keptSnapshot &&
      !busy &&
      !failed &&
      !('reason' in account)
    ) {
      keptPauses.clear();
    }
    // A listed snapshot drops the pauses of connections it no longer lists or that need
    // authorization again, even while it names a setup reason.
    if ('mailboxes' in account) {
      const listed = mailboxesOf(account);
      for (const id of keptPauses.keys()) {
        if (!listed.some((m) => m.id === id && m.state !== 'authorization')) {
          keptPauses.delete(id);
        }
      }
    }
    if (!busy) {
      keptSnapshot = account;
    }
    chooseFolders(open);
    if (repairedImap !== undefined) {
      reloadRepaired(repairedImap, held);
    }
    // An explicit change loads its Inbox itself.
    if (mailboxLoading === 'automatic') {
      resumeInterrupted();
    }
    if (
      closed ||
      opened ||
      open.length !== order.length ||
      open.some(
        ({ id, profile }, index) =>
          id !== order[index]?.id || profile !== order[index]?.profile,
      )
    ) {
      order = open;
      notify();
    }
  };
  registration.subscribe(follow);
  follow();
  return {
    // Gmail and Microsoft connections; consumers filter capabilities at their own boundaries.
    getSnapshot: () => snapshot,
    // Every connection whose Inbox can open, in the order they were added.
    getConnections: () => connections,
    // The connections whose Inbox waits for a time Gmail named, whatever its storage shows.
    paused: () => [
      ...[...inboxes]
        .filter(
          ([, entry]) => entry.provider !== 'imap' && entry.inbox.paused(),
        )
        .map(([id]) => id),
      ...[...keptPauses]
        .filter(([, { until }]) => until > Date.now())
        .map(([id]) => id),
    ],
    subscribe: (listener: () => void) => {
      listeners.add(listener);
      return () => {
        listeners.delete(listener);
      };
    },
    // Changes whenever any connection saves or prunes bodies, so saved states can be read again.
    bodies: {
      getSnapshot: shared.cache.getSnapshot,
      subscribe: shared.cache.subscribe,
    },
    // Synchronizes every open connection; each one's failure stays its own.
    load: async () => {
      started = true;
      await Promise.all([...inboxes.values()].map(({ inbox }) => inbox.load()));
    },
    // Shows each saved listing no synchronization has opened yet, without asking any provider.
    // The caches of those whose stores are free open in one native call, behind one revocation
    // query; a busy store opens its own once its operation ends.
    showSaved: async () => {
      const waiting = new Set(
        [...inboxes]
          .filter(([, { inbox }]) => inbox.getSnapshot().kind === 'loading')
          .map(([id]) => id),
      );
      const asking: string[] = [];
      const replies = Deferred.makeUnsafe<Result.Result<unknown, string>>();
      // The call goes out once every waiting store has asked or settled without asking.
      const settle = (id: string) => {
        if (waiting.delete(id) && waiting.size === 0 && asking.length > 0) {
          void Effect.runPromise(
            Deferred.complete(
              replies,
              Effect.result(
                Effect.tryPromise({
                  try: () => native.openSavedMailboxes(asking),
                  catch: (error) => rejectionCode(error) ?? 'unavailable',
                }),
              ),
            ),
          );
        }
      };
      const open = (id: string) => async () => {
        if (!waiting.has(id)) {
          return native.openMailbox(id);
        }
        asking.push(id);
        settle(id);
        const outcome = await Effect.runPromise(Deferred.await(replies));
        const reply = Result.isSuccess(outcome)
          ? Option.getOrUndefined(
              decodeSavedOpen(
                Option.getOrUndefined(decodeSavedOpens(outcome.success))?.[id],
              ),
            )
          : { code: outcome.failure };
        if (reply !== undefined && 'cache' in reply) {
          return reply.cache;
        }
        throw Object.assign(new Error('The saved mailbox did not open.'), {
          code: reply?.code ?? 'unavailable',
        });
      };
      await Promise.all(
        [...inboxes].map(async ([id, { inbox }]) => {
          try {
            await inbox.showSaved(open(id));
          } finally {
            settle(id);
          }
        }),
      );
    },
    // Waits with IDLE on each IMAP connection's Inbox, including connections added later, until
    // the returned function stops every wait.
    watch: () => {
      watched = true;
      for (const [id, entry] of inboxes) {
        if (entry.provider === 'imap' && !watches.has(id)) {
          watches.set(id, entry.inbox.watch());
        }
      }
      return () => {
        watched = false;
        for (const stop of watches.values()) {
          stop();
        }
        watches.clear();
      };
    },
  };
}

export type Mailboxes = ReturnType<typeof createMailboxes>;

// One Inbox store as the only mailbox, such as the preview fixture, which has no address and
// belongs to the Default Profile.
export function singleMailbox<
  S extends Readonly<{
    getSnapshot: () => Readonly<{ kind: string }>;
    subscribe: (listener: () => void) => () => void;
    load: () => Promise<void>;
  }>,
>(inbox: S, id: string) {
  let shown: ReadonlyArray<
    Readonly<{
      id: string;
      profile: string;
      inbox: S;
      state: ReturnType<S['getSnapshot']>;
    }>
  > = [];
  return {
    getSnapshot: () => {
      // oxlint-disable-next-line typescript/no-unsafe-type-assertion -- The store's own snapshot type.
      const state = inbox.getSnapshot() as ReturnType<S['getSnapshot']>;
      if (shown[0]?.state !== state) {
        shown = [{ id, profile: defaultProfile, inbox, state }];
      }
      return shown;
    },
    subscribe: inbox.subscribe,
    load: inbox.load,
  };
}

// Any Inbox listing: a connection's Gmail Inbox, or the preview fixture.
type Listing = Readonly<{
  id: string;
  profile: string;
  state: Readonly<{ kind: string }>;
}>;

// A view's Mail Profile, and optionally one of its connections. Every reading view names its
// Profile, so a connection owned by another Profile, or a Profile owning nothing here, shows
// nothing.
export type ViewScope = Readonly<{
  profile: string;
  mailbox?: string | undefined;
}>;

const decodeProfile = Schema.decodeUnknownOption(Schema.NonEmptyString);

// An absent profileId uses Default; malformed or repeated selectors, and the owner of connections
// whose Profile is unknown, cannot name any decoded connection.
export const readingProfile = (profileId: unknown): string =>
  profileId === undefined
    ? defaultProfile
    : Option.getOrElse(
        Option.filter(
          decodeProfile(profileId),
          (profile) => profile !== unavailableProfile,
        ),
        () => '',
      );

const inScope =
  ({ profile, mailbox }: ViewScope) =>
  (listing: Readonly<{ id: string; profile: string }>) =>
    listing.profile === profile &&
    (mailbox === undefined || listing.id === mailbox);
type MessageOf<L extends Listing> = L['state'] extends infer S
  ? S extends Readonly<{ messages: ReadonlyArray<infer M> }>
    ? M
    : never
  : never;

export type MailboxMessage<L extends Listing = Mailbox> = Readonly<{
  mailbox: L;
  message: MessageOf<L>;
}>;

// A Profile's unified Inbox, or one of its connections', newest first.
export function inboxMessages<L extends Listing>(
  mailboxes: readonly L[],
  scope: ViewScope,
): ReadonlyArray<MailboxMessage<L>> {
  return newestFirst(
    mailboxes,
    mailboxes
      .filter(inScope(scope))
      .flatMap((mailbox) =>
        'messages' in mailbox.state && Array.isArray(mailbox.state.messages)
          ? (mailbox.state.messages as ReadonlyArray<MessageOf<L>>).map(
              (item) => ({ mailbox, message: item }),
            )
          : [],
      ),
  );
}

/**
 * Group an already newest-first metadata list into date sections of the
 * device's time zone and display calendar, retaining each entry's mailbox
 * identity and relative order. An empty list keeps a section for the host's
 * empty state.
 *
 * @example
 *   messageDateSections(inboxMessages(mailboxes, scope), now, settings);
 *
 * @param {readonly M[]} messages - Validated metadata in newest-first order.
 * @param {number} now - The device's current time in milliseconds since the
 *   Unix epoch.
 * @param {{ timeZone: string; locale: string }} settings - The device's IANA
 *   time zone, whose calendar days the sections follow, and the display locale,
 *   whose calendar's months the earlier sections follow, as their dividers do.
 * @returns {{ key: string; data: readonly M[] }[]} Date sections in arrival
 *   order, or one empty saved section.
 */
export function messageDateSections<
  M extends Readonly<{ message: Readonly<{ receivedAt: string }> }>,
>(
  messages: readonly M[],
  now: number,
  { timeZone, locale }: Readonly<{ timeZone: string; locale: string }>,
) {
  const groups = new Map<string, M[]>();
  for (const entry of messages) {
    const { receivedAt } = entry.message;
    const day = messageDay(receivedAt, now, timeZone);
    const key = `saved\n${day === 'earlier' ? messageMonth(receivedAt, timeZone, locale) : day}`;
    const group = groups.get(key);
    if (group === undefined) {
      groups.set(key, [entry]);
    } else {
      group.push(entry);
    }
  }
  // A malformed arrival sorts above every date; its undated section follows the dated ones.
  const undated = groups.get('saved\n');
  if (undated !== undefined) {
    groups.delete('saved\n');
    groups.set('saved\n', undated);
  }
  return groups.size === 0
    ? [{ key: 'saved', data: messages }]
    : [...groups].map(([key, data]) => ({ key, data }));
}

type Searched = Parameters<ReturnType<typeof searchQuery>['selects']>[0];

// The listed messages the query's fields select whose sender name, address or subject holds every
// other word, in the listing's order. It reads only the metadata already on this device; nothing
// asks Gmail. `timeZone` is the device's, whose days `after:` and `before:` name.
export function searchMessages<L extends Listing>(
  entries: ReadonlyArray<MailboxMessage<L>>,
  query: string,
  timeZone: string,
): ReadonlyArray<MailboxMessage<L>> {
  const { words, selects } = searchQuery(query, timeZone);
  return entries.filter((entry) => {
    const message: Searched = entry.message;
    if (!selects(message)) {
      return false;
    }
    const fields = [message.sender, message.address, message.subject].map(
      folded,
    );
    return words.every((word) => fields.some((field) => field.includes(word)));
  });
}

// A listed message whose store can report its cached bodies. Preview stores keep every body
// with the metadata and need no separate lookup.
type BodyResult = Readonly<{
  mailbox: Readonly<{
    id: string;
    inbox: Readonly<{
      getSnapshot: () => Readonly<{ kind: string }>;
      savedBodies?: (
        ids: readonly string[],
      ) => Promise<ReadonlySet<string> | undefined>;
    }>;
  }>;
  message: Readonly<{ id: string }>;
}>;

const byMailbox = <R extends Readonly<{ mailbox: object }>>(
  results: readonly R[],
) => {
  const groups = new Map<R['mailbox'], R[]>();
  for (const result of results) {
    const group = groups.get(result.mailbox);
    if (group === undefined) {
      groups.set(result.mailbox, [result]);
    } else {
      group.push(result);
    }
  }
  return groups;
};

// Gmail message IDs are unique only within their mailbox.
export const resultKey = ({
  mailbox,
  message,
}: Readonly<{
  mailbox: Readonly<{ id: string }>;
  message: Readonly<{ id: string }>;
}>) => `${mailbox.id}\n${message.id}`;

// Each connection answers from its own cache. Unknown answers remain absent, never unsaved. Each
// store's `savedBodies` is its own host-facing run, so this only combines their answers.
export async function savedMessageBodies(results: readonly BodyResult[]) {
  const answers = await Promise.all(
    [...byMailbox(results)].map(async ([{ inbox }, found]) => {
      const ids = found.map(({ message }) => message.id);
      const saved =
        inbox.savedBodies === undefined
          ? new Set(ids)
          : await inbox.savedBodies(ids);
      return saved === undefined
        ? []
        : found.map(
            (result) =>
              [resultKey(result), saved.has(result.message.id)] as const,
          );
    }),
  );
  return new Map(answers.flat());
}

// A listed message whose store can search its saved bodies. Preview stores have none to search.
type BodySearch = Readonly<{
  mailbox: Readonly<{
    id: string;
    inbox: Readonly<{
      getSnapshot: () => Readonly<{ kind: string }>;
      searchBodies?: (
        ids: readonly string[],
        words: readonly string[],
      ) => Promise<ReadonlySet<string> | undefined>;
    }>;
  }>;
  message: Searched & Readonly<{ id: string }>;
}>;

// The saved results of `query`: the `matched` entries, which `searchMessages` found by sender,
// address or subject, and the other entries the query's fields select whose body saved on this
// device holds every other word, in the entries' order. Each connection reads only its own cache;
// one that cannot answer adds none.
export async function savedBodyMatches<E extends BodySearch>(
  entries: readonly E[],
  matched: readonly E[],
  { query, timeZone }: Readonly<{ query: string; timeZone: string }>,
): Promise<readonly E[]> {
  const { words, selects } = searchQuery(query, timeZone);
  const metadata = new Set(matched);
  const answers = await Promise.all(
    [
      ...byMailbox(
        entries.filter(
          (entry) => !metadata.has(entry) && selects(entry.message),
        ),
      ),
    ].map(async ([{ inbox }, unmatched]) => {
      const found = await inbox.searchBodies?.(
        unmatched.map(({ message }) => message.id),
        words,
      );
      return unmatched.filter(({ message }) => found?.has(message.id));
    }),
  );
  const bodies = new Set(answers.flat());
  return entries.filter((entry) => metadata.has(entry) || bodies.has(entry));
}

// One page of a provider's search: Gmail's, Microsoft Graph's, or an IMAP server's, which has no
// further pages and may leave folders out.
type SearchPage = GmailSearchPage | ImapSearchPage;

// A mailbox whose store may search its provider online; preview stores have no online search.
type Searchable = Readonly<{
  id: string;
  address?: string | undefined;
  inbox: Readonly<{
    searchGmail?:
      | ((query: string, pageToken?: string) => Promise<SearchPage | undefined>)
      | undefined;
  }>;
}>;

// A page's continuation, which only Gmail and Microsoft Graph give.
const nextPage = (page: SearchPage | undefined) =>
  page?.kind === 'found' && 'next' in page ? page.next : undefined;
// Whether an IMAP search left some folders out.
const leftOut = (page: SearchPage | undefined) =>
  page?.kind === 'found' && 'limited' in page && page.limited;

export type OnlineSearch<M extends Searchable = Mailbox> = Readonly<{
  query: string;
  // Every page so far across the searched mailboxes, newest first.
  results: ReadonlyArray<
    Readonly<{ mailbox: M; message: GmailMessage | ImapMessage }>
  >;
  // The next page of each mailbox that has one, by mailbox ID.
  next: ReadonlyMap<string, string>;
  // Mailboxes the provider could not search when last asked; their earlier results stay.
  failures: ReadonlyArray<
    Readonly<{
      mailbox: M;
      reason: Extract<SearchPage, { kind: 'unavailable' }>['reason'];
    }>
  >;
  // IMAP mailboxes whose search left some folders out.
  limited: readonly M[];
}>;

// A mailbox not asked again, such as one whose first page failed, keeps its failure.
const keptFailures = <M extends Searchable>(
  asked: readonly M[],
  previous: OnlineSearch<M> | undefined,
) =>
  (previous?.failures ?? []).filter(
    ({ mailbox }) => !asked.some(({ id }) => id === mailbox.id),
  );

// Searches every given mailbox that has online search at its provider at once. With `previous`, asks each mailbox that has
// another page for it and adds the results; a mailbox that fails keeps its page to try again. Each
// mailbox's failure stays its own, and a mailbox whose Inbox closed meanwhile adds nothing.
export async function searchGmail<M extends Searchable>(
  mailboxes: readonly M[],
  query: string,
  previous?: OnlineSearch<M>,
): Promise<OnlineSearch<M>> {
  const asked = mailboxes.filter(
    ({ id, inbox }) =>
      inbox.searchGmail !== undefined &&
      (previous === undefined || previous.next.has(id)),
  );
  const pages = await Promise.all(
    asked.map(
      async (mailbox) =>
        [
          mailbox,
          await mailbox.inbox.searchGmail?.(
            query,
            previous?.next.get(mailbox.id),
          ),
        ] as const,
    ),
  );
  const next = new Map(previous?.next);
  const results = [...(previous?.results ?? [])];
  const seen = new Set(results.map(resultKey));
  const failures = keptFailures(asked, previous);
  const limited = [
    ...(previous?.limited ?? []),
    ...pages.flatMap(([mailbox, page]) => (leftOut(page) ? [mailbox] : [])),
  ];
  for (const [mailbox, page] of pages) {
    if (page?.kind === 'unavailable') {
      failures.push({ mailbox, reason: page.reason });
    } else {
      next.delete(mailbox.id);
    }
    const following = nextPage(page);
    if (following !== undefined) {
      next.set(mailbox.id, following);
    }
    const messages = page?.kind === 'found' ? page.messages : [];
    for (const message of messages) {
      const result = { mailbox, message };
      // Mail arriving between pages can shift a message onto the next page as well.
      if (!seen.has(resultKey(result))) {
        seen.add(resultKey(result));
        results.push(result);
      }
    }
  }
  return {
    query,
    results: newestFirst(mailboxes, results),
    next,
    failures,
    limited,
  };
}

const imapSearchScope = (folders: readonly ImapFolder[] | undefined) =>
  folders === undefined ? undefined : JSON.stringify(searchedFolders(folders));

// How long the query must stay unchanged before the mail servers are asked, so typing asks nothing.
const onlineSearchPause = 500;

// Whether a held result is still in the place a search answer found it. The IMAP Inbox itself
// drops a result it moved, so only Gmail and Microsoft results are compared.
const inFoundPlace = (
  answer: GmailMessage | ImapMessage,
  held: GmailMessage | ImapMessage,
  provider: MailProvider | undefined,
) =>
  !('threadId' in answer && 'threadId' in held) ||
  inView(resultView(answer, provider), labelsOf(held));

// One view's online search. This composes Promise-returning Inbox actions without another Effect
// run. Replacing the view's query or scope replaces this store, so an old answer cannot reappear.
// Only the scope's own ready mailboxes are asked, once the store has been listened to for the
// pause and only while the field's latest text still matches, and it reads as searching from the
// start, so nothing claims no matches meanwhile. A
// result stays listed while its Inbox still holds it in the place this search found it, so one the
// provider confirmed deleted, or a change made here moved away, leaves the open search until Undo
// returns it; it shows the changes made to it here.
export function createGmailSearch<
  M extends Readonly<{
    id: string;
    address?: string | undefined;
    provider?: MailProvider | undefined;
    profile: string;
    inbox: Readonly<{
      getSnapshot: () => Readonly<{
        kind: string;
        folders?: readonly ImapFolder[];
        found?: ReadonlyArray<GmailMessage | ImapMessage>;
      }>;
      subscribe: (listener: () => void) => () => void;
      searchGmail?: Searchable['inbox']['searchGmail'];
    }>;
  }>,
>(shown: readonly M[], query: string, scope: ViewScope) {
  const kinds = shown.map(({ inbox }) => inbox.getSnapshot().kind);
  const folders = shown.map(({ inbox }) =>
    imapSearchScope(inbox.getSnapshot().folders),
  );
  const mailboxes = shown.filter(
    (mailbox): mailbox is M & Searchable =>
      inScope(scope)(mailbox) &&
      mailbox.inbox.getSnapshot().kind === 'ready' &&
      mailbox.inbox.searchGmail !== undefined,
  );
  const available = mailboxes.length > 0 && query !== '';
  const listeners = new Set<() => void>();
  let request = 0;
  // Whether an answer is on its way.
  let asking = false;
  let pause: ReturnType<typeof setTimeout> | undefined = undefined;
  // The field's latest text, and the store that replaced this one, which a keystroke still
  // reaching this store also reaches.
  let field = query;
  let successor: Readonly<{ typed: (text: string) => void }> | undefined =
    undefined;
  const current = () => field.trim() === query;
  let state: Readonly<{
    searching: boolean;
    found?: OnlineSearch<M & Searchable>;
  }> = { searching: available };
  const publish = (next: typeof state) => {
    state = next;
    for (const listener of listeners) {
      listener();
    }
  };
  // The providers' answer, before its results are held to what each Inbox now holds, so a result
  // that leaves and returns, as after Undo, is listed again.
  let answered: OnlineSearch<M & Searchable> | undefined = undefined;
  // Each result as its Inbox now holds it, with the changes made to it here.
  const held = (found: OnlineSearch<M & Searchable>) => {
    const holding = new Map(
      mailboxes.map(({ id, inbox }) => [
        id,
        new Map(
          inbox.getSnapshot().found?.map((message) => [message.id, message]),
        ),
      ]),
    );
    const results = found.results.flatMap((result) => {
      const message = holding.get(result.mailbox.id)?.get(result.message.id);
      if (
        message === undefined ||
        !inFoundPlace(result.message, message, result.mailbox.provider)
      ) {
        return [];
      }
      return message === result.message ? [result] : [{ ...result, message }];
    });
    return results.length === found.results.length &&
      results.every((result, index) => result === found.results[index])
      ? found
      : { ...found, results };
  };
  // Lists the answer's results again only when the Inbox holds a different set of them.
  const prune = () => {
    const listed = state.found?.results;
    const found = answered === undefined ? undefined : held(answered);
    if (
      found !== undefined &&
      (found.results.length !== listed?.length ||
        found.results.some(
          ({ message }, index) => message !== listed[index]?.message,
        ))
    ) {
      publish({ ...state, found });
    }
  };
  let unwatch: (() => void) | undefined = undefined;
  const wait = () => {
    clearTimeout(pause);
    pause = undefined;
  };
  // Asks only while the field's latest text still matches, so neither the pause, Try Again nor More
  // asks for text the person has since changed.
  const run = async (previous?: OnlineSearch<M & Searchable>) => {
    wait();
    if (!current()) {
      return;
    }
    request += 1;
    const mine = request;
    asking = true;
    answered = previous;
    publish({ searching: true, ...(previous && { found: held(previous) }) });
    // A deletion confirmed while a page loads still drops its earlier result.
    const next = await searchGmail(mailboxes, query, previous);
    if (mine === request) {
      asking = false;
      answered = next;
      publish({ searching: false, found: held(next) });
    }
  };
  const pauseThenAsk = () => {
    clearTimeout(pause);
    pause = setTimeout(() => void run(), onlineSearchPause);
  };
  return {
    getSnapshot: () => state,
    subscribe: (listener: () => void) => {
      listeners.add(listener);
      if (unwatch === undefined) {
        const stops = mailboxes.map(({ inbox }) => inbox.subscribe(prune));
        unwatch = () => {
          for (const stop of stops) {
            stop();
          }
        };
        // A deletion confirmed while nothing listened leaves too.
        prune();
      }
      if (state.searching && !asking && pause === undefined) {
        pauseThenAsk();
      }
      return () => {
        listeners.delete(listener);
        if (listeners.size === 0) {
          unwatch?.();
          unwatch = undefined;
          wait();
        }
      };
    },
    matches: (next: readonly M[], text: string, view: ViewScope) =>
      query === text &&
      scope.profile === view.profile &&
      scope.mailbox === view.mailbox &&
      shown.length === next.length &&
      shown.every(
        (mailbox, index) =>
          mailbox.inbox === next[index]?.inbox &&
          mailbox.profile === next[index]?.profile &&
          kinds[index] === next[index]?.inbox.getSnapshot().kind &&
          folders[index] ===
            imapSearchScope(next[index]?.inbox.getSnapshot().folders),
      ),
    available,
    replaced: (next: readonly M[], text: string, view: ViewScope) => {
      const store = createGmailSearch(next, text, view);
      store.typed(field);
      successor = store;
      return store;
    },
    // Each keystroke settles the search at once, before React replaces this store: other text
    // cancels the pause and drops an answer still on its way, and the same query, such as after a
    // trailing space, starts the pause again.
    typed: (text: string) => {
      field = text;
      successor?.typed(text);
      if (!current()) {
        wait();
        request += 1;
        asking = false;
      } else if (state.searching && !asking && listeners.size > 0) {
        pauseThenAsk();
      }
    },
    search: () => run(),
    more: () => (answered === undefined ? undefined : run(answered)),
    forget: () => {
      wait();
      request += 1;
      asking = false;
      answered = undefined;
      publish({ searching: false });
    },
  };
}
