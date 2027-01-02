import * as Arr from 'effect/Array';
import * as DateTime from 'effect/DateTime';
import * as Deferred from 'effect/Deferred';
import * as Effect from 'effect/Effect';
import * as Latch from 'effect/Latch';
import * as Option from 'effect/Option';
import * as Order from 'effect/Order';
import * as Schedule from 'effect/Schedule';
import * as Schema from 'effect/Schema';
import * as Semaphore from 'effect/Semaphore';
import * as Struct from 'effect/Struct';

import type {
  AttachmentFailure,
  NativeAttachments,
} from './attachment-downloads.ts';
import type { DeliveryProblem } from './draft-model.ts';
import type {
  GmailAction,
  GmailLabel,
  GmailVacation,
  GmailVacationChange,
} from './gmail-actions.ts';
import type { AnsweredRevision } from './invitation-record.ts';
import type {
  Cache,
  GmailMessage,
  GraphHistory,
  InvitationResponse,
  MailboxDocument,
  MailboxHistory,
  MailboxScope,
  PendingAction,
} from './mailbox-document.ts';
import type {
  GmailInvalidPage,
  GmailMissingScope,
  NativeGmailRequests,
  NativeGraphMailbox,
  ReadProgress,
} from './mailbox-read.ts';
import type {
  BodyDocument,
  GmailPart,
  MessagePresentation,
} from './message-body.ts';
import type {
  GraphAutomaticReplies,
  GraphAutomaticRepliesChange,
  GraphCategory,
  GraphCategoryChange,
  GraphCategoryChanged,
} from './microsoft-graph.ts';
import type { DraftFile, OutgoingSend } from './outgoing-message.ts';
import type {
  ProviderPayload,
  ProviderReader,
  ReaderViews,
  ThreadRead,
  ViewEntry,
} from './provider-reader.ts';
import type { MailProvider } from './registration-snapshot.ts';
import type { MailGrantProvider } from './registration-snapshot.ts';
import type {
  NativeRemoteContentCache,
  RetainedRemote,
} from './remote-content-loader.ts';
import type { SavedMail } from './saved-mail.ts';
import type { LatestSent } from './sent-history.ts';
import type { ThreadMail } from './thread-mail.ts';

import {
  AttachmentDamaged,
  createAttachmentDownloads,
  sameAttachment,
} from './attachment-downloads.ts';
import {
  rejectionCode,
  rejectionDiagnostic,
  runLogged,
} from './diagnostics.ts';
import {
  allMail,
  canOrganize,
  gmailAction,
  GmailLabelSchema,
  inView,
  labelsOf,
  offeredViews,
  relabel,
  resultView,
  undoOf,
} from './gmail-actions.ts';
import { createHistoryReveals, historyOf } from './gmail-history-reveals.ts';
import {
  keepingBodies,
  keptBodies,
  progress,
  recorded,
  segmentName,
  storedBodies,
} from './gmail-history.ts';
import { createGmailReader } from './gmail-reader.ts';
import { graphProgress, withPendingFolders } from './graph-history.ts';
import { createGraphReader } from './graph-reader.ts';
import { sanitizeHtml } from './html-sanitizer.ts';
import { decodedSize, inlineImageLimits } from './inline-images.ts';
import { withResponse } from './invitation-record.ts';
import {
  cachedViews,
  cacheLimit,
  decodeCache,
  decodeDocument,
  decodeSegment,
  encodeDocument,
  encodeSegment,
  everyView,
  GmailId,
  latestNotificationHistory,
  merge,
  newestFirst,
  pageSize,
  sameCheckpoint,
  sameHistory,
  sameMailbox,
} from './mailbox-document.ts';
import { GraphId } from './mailbox-message.ts';
import {
  decodeResponse,
  GmailNotFound,
  malformed,
  rateLimited,
  rejected,
  rejectedGrant,
  SyncFailure,
} from './mailbox-read.ts';
import {
  bodyParts,
  calendarPart,
  contentIdsOf,
  decodeBodyDocument,
  decodeCachedBody,
  encodeBodyDocument,
  imageTally,
  inlineImageParts,
  partText,
  presentation,
  receivedAttachments,
  recentWorkingSet,
  responseHeadersOf,
  sameBody,
  singleReadablePart,
  withinMetadataBudgets,
  missesAttachments,
  missesInvitation,
} from './message-body.ts';
import { readableOnly } from './message-presentation.ts';
import { messageIdOf } from './outgoing-message.ts';
import { pinnedThread } from './pins.ts';
import {
  createRemoteContentLoader,
  shownRemote,
} from './remote-content-loader.ts';
import { savedBodyTexts } from './saved-body-search.ts';
import { answerFromSaved } from './saved-mail.ts';
import { latestSentTo, savedSent } from './sent-history.ts';
import { savedThreads, threadMail, withHeldThreads } from './thread-mail.ts';
import { uuid } from './uuid.ts';

export type { GmailMessage } from './mailbox-document.ts';
export type { RemoteResource } from './remote-content-loader.ts';

// History segments to write, by name, and the names of every segment to keep.
export type HistoryWrite = Readonly<{
  segments: Readonly<Record<string, string>>;
  keep: readonly string[];
}>;

// The native Registration module's mailbox operations. Native code attaches the Gmail credential
// and keeps the cache encrypted; the Gmail reader chooses the Gmail requests and this module owns the cached document.
export interface NativeGmailMailbox
  extends
    NativeAttachments,
    NativeGmailRequests,
    NativeGraphMailbox,
    NativeRemoteContentCache {
  // Resolves `{ revision, address, generation, document }`; another mailbox's document reads as null.
  readonly openMailbox: () => Promise<unknown>;
  // Resolves as `openMailbox` does, without asking the product backend about this device.
  readonly openCachedMailbox: () => Promise<unknown>;
  // Replaces the document read at `expectedRevision`, or rejects with `conflict`. History
  // segments are written first; afterwards every segment `keep` does not name is removed.
  // oxlint-disable-next-line eslint/max-params -- The history write rides on the native commit.
  readonly commitMailbox: (
    mailbox: Readonly<{ address: string; generation: string }>,
    expectedRevision: number,
    document: string,
    history?: HistoryWrite,
  ) => Promise<unknown>;
  // Resolves `{ document }` for a history segment, null when it is absent.
  readonly openMailboxSegment: (
    mailbox: Readonly<{ address: string; generation: string }>,
    name: string,
  ) => Promise<unknown>;
  // The Bounded Encrypted Body Cache, bound to the mailbox and message ID. Opening resolves
  // `{ document }`, null when absent; an unreadable entry is discarded and reads as null.
  readonly openMessageBody: (
    mailbox: Readonly<{ address: string; generation: string }>,
    id: string,
  ) => Promise<unknown>;
  // Stores a body in the 'opened' or 'prefetched' eviction tier, or a prefetch exclusion marker in
  // the 'excluded' tier, evicting least recently read bodies outside the protected working set;
  // resolves `{ admitted }`, false when it cannot fit.
  readonly commitMessageBody: (
    mailbox: Readonly<{ address: string; generation: string }>,
    id: string,
    admission: Readonly<{
      document: string;
      tier: BodyTier;
      protectedIds: readonly string[];
      // When supplied, admission requires this metadata revision inside the storage transaction.
      expectedRevision?: number;
    }>,
  ) => Promise<unknown>;
  // Resolves `{ stored, excluded }`: which of these messages have a cached body or exclusion
  // marker, and which of those are only exclusion markers.
  readonly listMessageBodies: (
    mailbox: Readonly<{ address: string; generation: string }>,
    ids: readonly string[],
  ) => Promise<unknown>;
  // Resolves `{ documents }`, each cached body in `ids` order or null when absent, for search. It
  // reads without marking bodies read for eviction and never discards an unreadable one.
  readonly readMessageBodies: (
    mailbox: Readonly<{ address: string; generation: string }>,
    ids: readonly string[],
  ) => Promise<unknown>;
  // Removes cached bodies only if the named Inbox revision is still current. Reconciling an
  // over-budget cache keeps the protected bodies that fit, in the order given.
  readonly retainMessageBodies: (
    mailbox: Readonly<{
      address: string;
      generation: string;
      revision: number;
    }>,
    ids: readonly string[],
    protectedIds: readonly string[],
  ) => Promise<unknown>;
}

type BodyTier = 'opened' | 'prefetched' | 'excluded';

// Online search results per page and mailbox.
const searchPageSize = 20;
const minute = 60_000;
// setTimeout's longest delay.
const longestTimer = 2 ** 31 - 1;

// The latest organizing outcome, until the next one; unsaved batches also report their size.
export type OrganizeNotice = Readonly<
  {
    action: GmailAction;
    message: GmailMessage;
    // Every message of a change made to several at once, in the order given; `message` is the
    // first.
    batch?: readonly GmailMessage[];
    // The change is itself an Undo, which offers none.
    undoing?: true;
  } & ({ kind: 'done' | 'rejected' } | { kind: 'unsaved'; count: number })
>;

type Sync = 'syncing' | 'current' | 'authentication' | 'retry';

// Gmail's usage limit paused synchronization: until the ISO instant Gmail named, or, when it named
// none, for a wait that grows with each limit in a row. `times` counts today's limits.
type GmailLimit = Readonly<{ until?: string; times: number }>;

// A time Gmail named, as epoch milliseconds, and the usage limits met on `day` until it.
export type GmailPause = Readonly<{
  until: number;
  day: string;
  times: number;
}>;

// A Gmail view other than the Inbox: its newest messages with requested changes applied. A view
// whose last read failed keeps its saved messages.
export type GmailView = Readonly<{
  label: string;
  messages: readonly GmailMessage[];
  status: 'syncing' | 'current' | 'failed';
  // Older messages may follow: the view has not revealed the whole of a completed history.
  limited?: true;
  // Listed only for a search under way, so ordinary lists leave them out (#3791).
  searchOnly?: readonly string[];
  // Listed for ordinary lists, but left out of a search under way: a Microsoft folder's rows its
  // history saw leave (#3958).
  searchLeft?: readonly string[];
}>;

// Unread messages a list counts, without those listed only for a search under way (#3791).
export const listedUnread = (
  list: Readonly<{
    messages?: ReadonlyArray<Readonly<{ id: string; unread: boolean }>>;
    searchOnly?: readonly string[];
  }>,
) => {
  const searchOnly = new Set(list.searchOnly);
  return (
    list.messages?.filter(({ id, unread }) => unread && !searchOnly.has(id))
      .length ?? 0
  );
};

// Historical Metadata Backfill progress: All Mail messages stored on this device, and Gmail's
// count when it reported one. A failed read pauses an unfinished backfill until the next
// synchronization.
export type HistoryProgress = Readonly<{
  downloaded: number;
  total?: number;
  complete: boolean;
  paused?: true;
}>;

export type GmailInboxState =
  | { readonly kind: 'loading' | 'locked' | 'failed' }
  | {
      readonly kind: 'ready';
      // Absent when no Gmail mailbox is connected on this device.
      readonly address?: string;
      readonly messages: readonly GmailMessage[];
      // Inbox messages listed only for a search under way, so ordinary lists leave them out.
      readonly searchOnly?: readonly string[];
      // Inbox messages a search under way leaves out, which ordinary lists keep.
      readonly searchLeft?: readonly string[];
      // Online search results the reader can open, kept in memory only until the Inbox closes.
      readonly found?: readonly GmailMessage[];
      readonly sync: Sync;
      // Present while a 'retry' waits out Gmail's usage limit.
      readonly limit?: GmailLimit;
      // The mailbox's own labels, empty until Gmail lists them, or its folders.
      readonly labels: readonly GmailLabel[];
      // More folders exist than `labels` lists.
      readonly labelsLimited?: true;
      // The Gmail views a reader opened, most recently opened first.
      readonly views?: readonly GmailView[];
      // Absent until this mailbox starts its Historical Metadata Backfill.
      readonly history?: HistoryProgress;
      // When the last completed synchronization began, as an ISO instant; absent before one.
      readonly synchronizedAt?: string;
      // Invitation Responses this device sent or may have sent, most recent first.
      readonly responses?: readonly InvitationResponse[];
      // Folder-role actions this mailbox cannot perform, including while roles are unknown.
      readonly unavailableActions?: ReadonlyArray<GmailAction['kind']>;
      // Changes saved on this device that Gmail has not confirmed yet.
      readonly pending: number;
      readonly saving: number;
      // What each of the changes being saved does.
      readonly savingKinds: ReadonlyArray<GmailAction['kind']>;
      readonly blocked: boolean;
      readonly blockedAction?: PendingAction;
      // Messages with organizing changes still being saved or awaiting provider confirmation.
      readonly organizing?: readonly string[];
      // False while only the saved Inbox is open, before Gmail access verifies again; nothing can
      // be saved then.
      readonly organize: boolean;
      readonly notice?: OrganizeNotice;
    };

// An opened message's body. 'download' means it is not on this device and Gmail could not
// provide it now; 'missing' means Gmail no longer has the message.
export type MessageBodyState =
  | { readonly kind: 'loading' }
  | { readonly kind: 'ready'; readonly presentation: MessagePresentation }
  | {
      readonly kind: 'unavailable';
      readonly reason:
        | 'download'
        | 'authentication'
        | 'missing'
        | 'locked'
        | 'failed';
    };

const loadingBody: MessageBodyState = { kind: 'loading' };

export type {
  AttachmentState,
  ReceivedAttachment,
  SavedCopy,
} from './attachment-downloads.ts';

// Offline, quota and server failures can pass on a later try; stale work shows nothing new.
export const downloadFailure = (
  kind: SyncFailure['kind'],
): AttachmentFailure => {
  if (kind === 'locked' || kind === 'failed') {
    return kind;
  }
  return kind === 'retry' ? 'download' : 'failed';
};

const attachmentMetadata = (payload: GmailPart) =>
  receivedAttachments(payload).map(({ locator, name, mimeType, size }) => ({
    locator,
    name,
    mimeType,
    size,
  }));

const decodeStoredBodies = Schema.decodeUnknownEffect(
  Schema.Struct({
    stored: Schema.Array(Schema.String),
    excluded: Schema.Array(Schema.String),
  }),
);
const decodeStoredSegment = Schema.decodeUnknownEffect(
  Schema.Struct({ document: Schema.NullOr(Schema.String) }),
);

// One page of a mailbox's online search, or why Gmail could not answer.
export type GmailSearchPage =
  | Readonly<{
      kind: 'found';
      messages: readonly GmailMessage[];
      next?: string;
    }>
  | Readonly<{
      kind: 'unavailable';
      reason: 'offline' | 'authentication' | 'failed';
    }>;

type Unavailable = Extract<GmailSearchPage, { kind: 'unavailable' }>;

const searchUnavailable = (reason: Unavailable['reason']): Unavailable => ({
  kind: 'unavailable',
  reason,
});

// A mailbox setting as its provider stores it, or why the provider could not answer.
// Microsoft refuses the read for want of a settings grant that the mail grant does not include.
type SettingRead<Found> =
  | Found
  | Unavailable
  | Readonly<{ kind: 'unavailable'; reason: 'permission' }>;

// A mailbox's Out of Office as its provider stores it, or why the provider could not answer.
export type OutOfOfficeRead = SettingRead<
  | Readonly<{ kind: 'found'; vacation: GmailVacation }>
  | Readonly<{ kind: 'found'; automaticReplies: GraphAutomaticReplies }>
>;

// A Microsoft mailbox's Outlook category list, or why Microsoft could not answer.
export type OutlookCategoriesRead = SettingRead<
  Readonly<{ kind: 'found'; categories: readonly GraphCategory[] }>
>;

// A Microsoft mailbox's Outlook category list after a change, or why Microsoft did not change it.
export type OutlookCategoryChangeResult = SettingRead<GraphCategoryChanged>;

// A change to a mailbox's Out of Office, named as its provider's read answers it.
export type OutOfOfficeChange =
  | Readonly<{ vacation: GmailVacationChange }>
  | Readonly<{ automaticReplies: GraphAutomaticRepliesChange }>;

// A saved Out of Office as its provider stores it afterwards, or why the provider did not save it.
// Each provider refuses the save for want of the settings grant that the mail grant does not
// include.
export type OutOfOfficeSave = SettingRead<
  | Readonly<{ kind: 'saved'; vacation: GmailVacation }>
  | Readonly<{ kind: 'saved'; automaticReplies: GraphAutomaticReplies }>
>;

const bodyFailure = (kind: SyncFailure['kind']): MessageBodyState => {
  let reason: Extract<MessageBodyState, { kind: 'unavailable' }>['reason'] =
    'download';
  if (kind === 'authentication' || kind === 'locked' || kind === 'failed') {
    reason = kind;
  }
  return { kind: 'unavailable', reason };
};

// A Thread lists the side it was opened from, both in the cache and on a provider read.
const threadSide = (opened: GmailMessage) =>
  ['SPAM', 'TRASH'].find((label) => labelsOf(opened).includes(label)) ??
  allMail;

// A message held for the reader, with the observation of it that it shows.
type Held = Readonly<{ message: GmailMessage; at: number }>;
// A change settled, or a deletion confirmed, while a provider read was under way: the labels its
// provider confirmed, or none once it no longer had the message.
type Observed = Readonly<{ at: number; labels: readonly string[] | undefined }>;
type ThreadObservation = Readonly<{
  completeAt: number;
  sides: Map<string, Readonly<{ at: number; side: string }>>;
}>;

// Holds a provider's read of a Thread, which began at `since`, among the found messages. A Thread
// never spans another Thread identity, whatever the provider answers. A message held from before
// follows a move to either side so Undo can find it. A complete read also drops a held message
// the provider no longer has, unless observed after the read began. Returns the IDs no longer held.
const holdThread = (
  found: Map<string, Held>,
  {
    threads,
    threadId,
    side,
    read: { messages, complete },
    since,
  }: Readonly<{
    threads: Map<string, ThreadObservation>;
    threadId: string;
    side: string;
    read: ThreadRead;
    since: number;
  }>,
  hold: (message: GmailMessage, since: number) => void,
) => {
  // A partial read confirms the side of each message it saw, but says nothing about the rest.
  const previous = complete ? undefined : threads.get(threadId);
  const observed: ThreadObservation = previous ?? {
    completeAt: complete ? since : 0,
    sides: new Map(),
  };
  for (const message of messages) {
    observed.sides.set(message.id, { at: since, side: threadSide(message) });
  }
  threads.set(threadId, observed);
  const dropped = [...found.values()]
    .filter(
      ({ message, at }) =>
        complete &&
        message.threadId === threadId &&
        !observed.sides.has(message.id) &&
        at < since,
    )
    .map(({ message }) => message.id);
  for (const id of dropped) {
    found.delete(id);
  }
  for (const message of messages) {
    if (found.has(message.id) || inView(side, labelsOf(message))) {
      hold(message, since);
    }
  }
  return dropped;
};

// ponytail: opened bodies held in memory; reopening an older one reads the encrypted cache again.
const bodiesInMemory = 20;

// A message listed in the exact view its reader belongs to.
export const viewMessage = (
  state: Extract<GmailInboxState, { kind: 'ready' }>,
  id: string,
  view: string,
) =>
  (view === 'INBOX'
    ? state.messages
    : state.views?.find(({ label }) => label === view)?.messages
  )?.find((message) => message.id === id);

// The message a reader opened in `view` shows, and the view whose actions it offers: the one that
// lists it, else, for a mail server result, the place the result is in.
export const readerMessage = (
  state: Extract<GmailInboxState, { kind: 'ready' }>,
  id: string,
  { view, provider }: Readonly<{ view: string; provider?: MailProvider }>,
) => {
  const listed = viewMessage(state, id, view);
  const result = listed ?? state.found?.find((message) => message.id === id);
  return result === undefined || result === listed
    ? { message: listed, view }
    : { message: result, view: resultView(result, provider) };
};

// A message the Inbox or another opened view lists.
export const listedMessage = (
  state: Extract<GmailInboxState, { kind: 'ready' }>,
  id: string,
) =>
  [state.messages, ...(state.views ?? []).map((view) => view.messages)]
    .flat()
    .find((message) => message.id === id);

// The cached conversation for a message in this mailbox; the Inbox's metadata wins over other
// views', and listed metadata over search copies. Like the views, a Thread opened from Spam or
// Trash lists only its messages there, and any other Thread leaves those out.
export function threadMessages(state: GmailInboxState, id: string) {
  if (state.kind !== 'ready') {
    return [];
  }
  const messages = new Map(
    [
      ...(state.found ?? []),
      ...(state.views ?? []).flatMap((view) => view.messages),
      ...state.messages,
    ].map((message) => [message.id, message]),
  );
  const opened = messages.get(id);
  if (opened === undefined) {
    return [];
  }
  const side = threadSide(opened);
  return Arr.sort(
    [...messages.values()].filter(
      (message) =>
        message.id === opened.id ||
        (opened.threadId !== '' &&
          message.threadId === opened.threadId &&
          inView(side, labelsOf(message))),
    ),
    newestFirst,
  );
}

// The message under other labels, which keeps whom it was addressed to only while it is Sent mail.
// The provider confirmed where the message is, so a cached row's `left` mark ends.
const withLabels = (
  { recipients, ...message }: GmailMessage,
  labels: readonly string[],
): GmailMessage => ({
  ...Struct.omit(message, ['left']),
  labels,
  unread: labels.includes('UNREAD'),
  ...(recipients !== undefined && labels.includes('SENT')
    ? { recipients }
    : {}),
});

// A message with one requested change applied.
const relabeled = (
  current: Readonly<{ message: GmailMessage; labels: readonly string[] }>,
  action: GmailAction,
) => {
  const labels = relabel(current.labels, action);
  return {
    labels,
    // Legacy pending work may also lack labels. Project it without claiming a known baseline
    // for new actions or Undo until Gmail supplies the memberships.
    message: canOrganize(current.message)
      ? withLabels(current.message, labels)
      : { ...current.message, unread: labels.includes('UNREAD') },
  };
};

// Provider-confirmed messages with the requested changes applied in order. A message that left
// the cache returns only for a change that puts it back into the view, which is the Inbox, or
// a label, All Mail, Spam or Trash.
const organized = (
  messages: readonly GmailMessage[],
  pending: readonly PendingAction[],
  view = 'INBOX',
) => {
  const byId = new Map(
    messages.map((message) => [
      message.id,
      { message, labels: labelsOf(message) },
    ]),
  );
  for (const { action, message } of pending) {
    const before = labelsOf(message);
    const current =
      byId.get(message.id) ??
      (action.add.includes(view === allMail ? 'INBOX' : view) ||
      (!inView(view, before) && inView(view, relabel(before, action)))
        ? { message, labels: before }
        : undefined);
    if (current !== undefined) {
      byId.set(message.id, relabeled(current, action));
    }
  }
  return Arr.sort(
    [...byId.values()]
      .filter(({ labels }) => inView(view, labels))
      .map(({ message }) => message),
    newestFirst,
  );
};

// Online results with the changes made here not yet settled, as the rows they are listed in show.
const organizedResults = (
  found: readonly GmailMessage[],
  pending: readonly PendingAction[],
) =>
  found.map((message) => {
    const changes = pending.filter(
      (change) => change.message.id === message.id,
    );
    return changes.length === 0 || !canOrganize(message)
      ? message
      : withLabels(
          message,
          changes.reduce(
            (labels, { action }) => relabel(labels, action),
            labelsOf(message),
          ),
        );
  });

// Every message the document keeps, once, whether in the Inbox or in other views.
const cachedMessages = (document: MailboxDocument) => [
  ...new Map(
    [
      ...(document.views ?? []).flatMap((view) => view.messages),
      ...document.messages,
    ].map((message) => [message.id, message]),
  ).values(),
];

// Microsoft's next delta page refills a full cache a settlement shortened, and still classifies the
// mail it names; until then the cache keeps its previous oldest receipt as its edge.
type GraphCheckpoint = NonNullable<
  NonNullable<MailboxDocument['views']>[number]['checkpoint']
>;
const awaitingRefill = (
  before: readonly GmailMessage[],
  after: readonly GmailMessage[],
  checkpoint: GraphCheckpoint,
): GraphCheckpoint =>
  checkpoint.kind === 'graph-current' &&
  before.length === cacheLimit &&
  after.length < cacheLimit
    ? { ...checkpoint, refillUntil: before.at(-1)?.receivedAt ?? '' }
    : checkpoint;

// A Microsoft Inbox and each folder a settlement shortened await their own refill.
const graphRefills = (
  before: MailboxDocument,
  after: MailboxDocument,
  checkpoint: GraphCheckpoint,
): MailboxDocument => {
  const refilled = (entry: NonNullable<MailboxDocument['views']>[number]) =>
    entry.checkpoint === undefined
      ? entry
      : {
          ...entry,
          checkpoint: awaitingRefill(
            before.views?.find(({ label }) => label === entry.label)
              ?.messages ?? [],
            entry.messages,
            entry.checkpoint,
          ),
        };
  return {
    ...after,
    checkpoint: awaitingRefill(before.messages, after.messages, checkpoint),
    ...(after.views === undefined ? {} : { views: after.views.map(refilled) }),
  };
};

// The period the Unsubscribe banner counts a list's messages over.
const listCountPeriod = 30 * 24 * 60 * 60 * 1000;

// How many of the Inbox's `messages` the list with Mailing List Identity `identity` sent in the
// 30 days before `now`, in milliseconds since the epoch; undefined unless the Inbox listing they come
// from covers that whole period: one of the `listed` rows, those whose date shows how far back it
// reaches, is older than the period or, where `whole`, it holds the whole Inbox, and it knows the
// list of every message in it.
export const listCount = (
  listed: ReadonlyArray<Readonly<{ receivedAt: string }>>,
  messages: ReadonlyArray<Readonly<{ receivedAt: string; list?: string }>>,
  {
    identity,
    now,
    whole,
  }: Readonly<{ identity: string; now: number; whole: boolean }>,
) => {
  const since = now - listCountPeriod;
  const covered =
    whole || listed.some(({ receivedAt }) => Date.parse(receivedAt) < since);
  const recent = messages.filter(({ receivedAt }) => {
    const at = Date.parse(receivedAt);
    return at >= since && at <= now;
  });
  return covered && recent.every(({ list }) => list !== undefined)
    ? recent.filter(({ list }) => list === identity).length
    : undefined;
};

// History and delta cannot name the older message that now fits after a settlement removes one, so a
// full Inbox or view it shortened is listed again from the history already applied.
const withRefills = (
  before: MailboxDocument,
  after: MailboxDocument,
): MailboxDocument => {
  const { checkpoint } = before;
  const shortened =
    before.messages.length === cacheLimit && after.messages.length < cacheLimit;
  if (
    checkpoint.kind === 'graph-current' ||
    checkpoint.kind === 'graph-listing'
  ) {
    return graphRefills(before, after, checkpoint);
  }
  if (checkpoint.kind !== 'current' && checkpoint.kind !== 'backfill') {
    return after;
  }
  const inbox =
    checkpoint.kind === 'current' && shortened
      ? {
          checkpoint: {
            kind: 'backfill' as const,
            historyId: checkpoint.historyId,
            seen: [],
          },
        }
      : {};
  return {
    ...after,
    ...inbox,
    ...(after.views === undefined
      ? {}
      : {
          views: after.views.map((entry, index) =>
            entry.listing === undefined &&
            before.views?.[index]?.messages.length === cacheLimit &&
            entry.messages.length < cacheLimit
              ? {
                  ...entry,
                  listing: { historyId: checkpoint.historyId, seen: [] },
                }
              : entry,
          ),
        }),
  };
};

// Microsoft's folder histories once Graph confirmed `message` in `labels`: the folder it left records
// its removal, so it no longer counts there before that folder reads again. A folder it moved into
// records it, so an older removal there no longer hides it, and so does the folder it stays in
// when that folder's cache holds no row of it, so its revealed row shows a confirmed flag change:
// a cached row can lack a draft mark only its history holds. It is recorded as a draft when its
// folder's history last read one or it is a Sent row addressed to nobody: a row saved before
// Graph was asked `isDraft` has no mark, and leaving Sent Items drops its recipients.
const confirmedIn = (
  history: GraphHistory,
  message: GmailMessage,
  {
    labels,
    cached,
  }: Readonly<{ labels: readonly string[]; cached: ReadonlySet<string> }>,
): GraphHistory => {
  const read = new Map(
    history.folders
      .filter(({ folder }) => labelsOf(message).includes(folder))
      .flatMap((entry) =>
        entry.history.changes.map(({ id, message: state }) => [id, state]),
      ),
  ).get(message.id);
  const state = withLabels(message, labels);
  const known =
    read?.draft === true ||
    (labelsOf(message).includes('SENT') && message.recipients?.length === 0)
      ? { ...state, draft: true as const }
      : state;
  return {
    ...history,
    folders: history.folders.map((entry) => {
      const into = labels.includes(entry.folder);
      const from = labelsOf(message).includes(entry.folder);
      return into !== from || (into && !cached.has(entry.folder))
        ? {
            ...entry,
            history: recorded(entry.history, [
              [message.id, into ? known : undefined],
            ]),
          }
        : entry;
    }),
  };
};

// The document after Gmail answered its oldest pending change: confirmed labels replace the
// cached ones, and a refused change only leaves the queue.
const settled = (
  document: MailboxDocument,
  confirmed: readonly string[] | undefined,
): MailboxDocument => {
  const [head, ...rest] = document.pending ?? [];
  if (head === undefined || confirmed === undefined) {
    return { ...document, pending: rest };
  }
  // A confirmed message leaves every view it no longer belongs to and joins those it now does.
  return withRefills(document, {
    ...everyView(document, (view, messages) => {
      const cached = messages.find(({ id }) => id === head.message.id);
      if (!inView(view, confirmed)) {
        return cached === undefined
          ? messages
          : messages.filter(({ id }) => id !== head.message.id);
      }
      return merge(messages, [
        [head.message.id, withLabels(cached ?? head.message, confirmed)],
      ]).slice(0, cacheLimit);
    }),
    ...(document.history === undefined
      ? {}
      : {
          history: recorded(document.history, [
            [head.message.id, withLabels(head.message, confirmed)],
          ]),
        }),
    ...(document.graphHistory === undefined
      ? {}
      : {
          graphHistory: confirmedIn(document.graphHistory, head.message, {
            labels: confirmed,
            // The folders whose cache holds a row of the message.
            cached: new Set(
              [
                { label: 'INBOX', messages: document.messages },
                ...(document.views ?? []),
              ].flatMap(({ label, messages }) =>
                messages.some(({ id }) => id === head.message.id)
                  ? [label]
                  : [],
              ),
            ),
          }),
        }),
    pending: rest,
  });
};

const sameLabels = Schema.toEquivalence(Schema.Array(GmailLabelSchema));

// Whether refreshed labels leave a document's labels and views as they were.
const sameListing = (before: MailboxDocument, after: MailboxDocument) =>
  after.labelsLimited === before.labelsLimited &&
  after.views?.length === before.views?.length &&
  sameLabels(before.labels ?? [], after.labels ?? []);

// Whether a mailbox with these labels still offers a view: its own labels, All Mail, Spam and Trash.
const offeredBy =
  (labels: readonly GmailLabel[], system: readonly string[]) =>
  ({ label }: Readonly<{ label: string }>) =>
    system.includes(label) || labels.some(({ id }) => id === label);

// The labels or folders a document lists, and whether some were left out.
const listedLabels = (document: MailboxDocument | undefined) => ({
  labels: document?.labels ?? [],
  ...(document?.labelsLimited === true ? { labelsLimited: true as const } : {}),
});

const includingLabels = (
  labels: readonly GmailLabel[],
  added: readonly GmailLabel[],
) =>
  added.length === 0
    ? labels
    : Arr.sort(
        [
          ...new Map(
            [...added, ...labels].map((label) => [label.id, label]),
          ).values(),
        ],
        Order.mapInput(Order.String, (label: GmailLabel) => label.name),
      );

const attemptCount = (pending: PendingAction) =>
  (pending.attempts?.length ?? 0) - (pending.retryFrom ?? 0);
const requestedLabels = (labels: readonly string[], action: GmailAction) =>
  action.add.every((label) => labels.includes(label)) &&
  action.remove.every((label) => !labels.includes(label));

const storage = (operation: () => Promise<unknown>) =>
  Effect.tryPromise({
    try: operation,
    catch: (cause) => rejected(cause, 'failed'),
  }).pipe(
    Effect.flatMap(decodeCache),
    Effect.mapError((failure) =>
      Schema.isSchemaError(failure) ? malformed(failure, 'failed') : failure,
    ),
  );

// ponytail: hosts have one store/process; same-process contenders share live attempt ownership.
// A multi-process host would need a storage-backed owner and explicit completion fencing.
const sendingAttempts = new Set<string>();
const sending = (head: PendingAction) => {
  const attempt = head.attempts?.at(-1);
  return attempt !== undefined && sendingAttempts.has(attempt.id);
};

// The oldest change after five completed unconfirmed attempts waits for Retry or Discard.
const blockedHead = (pending: readonly PendingAction[]) => {
  const [head] = pending;
  return head !== undefined && !sending(head) && attemptCount(head) >= 5
    ? head
    : undefined;
};

// The document once Gmail's current labels for the oldest change are known; a message Gmail no
// longer has leaves the cache.
const settleObserved = (
  document: MailboxDocument,
  head: PendingAction,
  labels: readonly string[] | undefined,
): MailboxDocument =>
  labels === undefined
    ? withRefills(document, {
        ...everyView(settled(document, undefined), (_view, messages) =>
          messages.filter(({ id }) => id !== head.message.id),
        ),
        ...(document.history === undefined
          ? {}
          : {
              history: recorded(document.history, [
                [head.message.id, undefined],
              ]),
            }),
        ...(document.graphHistory === undefined
          ? {}
          : {
              // Graph has the message in no folder, so every folder's history records it gone.
              graphHistory: {
                ...document.graphHistory,
                folders: document.graphHistory.folders.map((entry) => ({
                  ...entry,
                  history: recorded(entry.history, [
                    [head.message.id, undefined],
                  ]),
                })),
              },
            }),
      })
    : settled(document, labels);

// Appends intents by intake ID, so a commit whose reply was lost never saves one twice.
const withIntents = (
  document: MailboxDocument,
  intents: readonly PendingAction[],
): MailboxDocument => {
  const pending = document.pending ?? [];
  return {
    ...document,
    pending: [
      ...pending,
      ...intents.filter(
        (item) => !pending.some(({ id }) => id !== undefined && id === item.id),
      ),
    ],
  };
};

// Exponential delay with jitter before each attempt after the first.
const backoff = (count: number) =>
  count === 0
    ? Effect.void
    : Effect.void.pipe(
        Effect.schedule(
          Schedule.max([
            Schedule.spaced(`${100 * 2 ** (count - 1)} millis`).pipe(
              Schedule.jittered,
            ),
            Schedule.recurs(1),
          ]),
        ),
      );

// The ID of a change or an attempt, in the form the Swift apps write. They read no other (#4962).
const savedId = uuid.pipe(Effect.map((id) => id.toUpperCase()));

// The change with one more dispatch attempt recorded.
const withAttempt = (
  head: PendingAction,
  at: number,
  id: string,
): PendingAction => ({
  ...head,
  attempts: [
    ...(head.attempts ?? []),
    {
      id,
      at,
    },
  ],
});

const samePending = (left: PendingAction | undefined, right: PendingAction) =>
  left?.id === right.id && left?.message.id === right.message.id;

const sameProgress = (left: PendingAction, right: PendingAction) =>
  left.refused === right.refused &&
  left.retryFrom === right.retryFrom &&
  (left.attempts?.length ?? 0) === (right.attempts?.length ?? 0) &&
  (left.attempts ?? []).every(
    (attempt, index) =>
      attempt.id === right.attempts?.[index]?.id &&
      attempt.at === right.attempts?.[index]?.at,
  );

// Reports new Inbox mail after its commit, and any `earlier` arrivals the read could not keep.
// Awaited so a background opportunity covers posting; its failure never ends synchronization.
export const reportArrivals = Effect.fnUntraced(function* <M>(
  arrived:
    | ((messages: readonly M[], earlier: readonly M[]) => void | Promise<void>)
    | undefined,
  messages: readonly M[],
  earlier: readonly M[] = [],
) {
  if (arrived !== undefined && messages.length + earlier.length > 0) {
    yield* Effect.tryPromise(() =>
      Promise.resolve(arrived(messages, earlier)),
    ).pipe(
      Effect.catch((error) =>
        Effect.logError(
          'New mail notifications failed:',
          rejectionDiagnostic(error),
        ),
      ),
    );
  }
});

// Messages outside the cached views whose bodies downloaded history keeps: Gmail's All Mail, or
// each Microsoft folder's.
const historyBodies = (document: MailboxDocument | undefined) => [
  ...keptBodies(document?.history),
  ...(document?.graphHistory?.folders ?? []).flatMap(({ history }) =>
    keptBodies(history),
  ),
];

// `document` with `change` applied to the downloaded history `label` reveals: Gmail's All Mail, or
// that Microsoft folder's.
const withHistoryOf = (
  document: MailboxDocument,
  label: string,
  change: (history: MailboxHistory) => MailboxHistory,
): MailboxDocument => {
  if (document.graphHistory !== undefined) {
    return {
      ...document,
      graphHistory: {
        ...document.graphHistory,
        folders: document.graphHistory.folders.map((entry) =>
          entry.folder === label
            ? { ...entry, history: change(entry.history) }
            : entry,
        ),
      },
    };
  }
  return document.history === undefined
    ? document
    : { ...document, history: change(document.history) };
};

// History bodies a reader kept since `base` was read stay kept, unless `next` saw their message
// leave the history or completed a pass they were still waiting for.
const keptIn = (
  base: MailboxHistory | undefined,
  saved: MailboxHistory | undefined,
  next: MailboxHistory,
) => {
  const known = new Set(keptBodies(base));
  const changed = new Map(next.changes.map(({ id, message }) => [id, message]));
  return keepingBodies(
    next,
    [
      ...(saved?.bodies ?? []),
      ...(next.reconcilingThrough === undefined
        ? []
        : (saved?.reconciling ?? [])),
    ].filter(
      (id) =>
        !known.has(id) && (!changed.has(id) || changed.get(id) !== undefined),
    ),
  );
};
const keptSince = (
  base: MailboxDocument | undefined,
  saved: MailboxDocument,
  next: MailboxDocument,
) => ({
  ...(next.history === undefined
    ? {}
    : { history: keptIn(base?.history, saved.history, next.history) }),
  ...(next.graphHistory === undefined
    ? {}
    : {
        graphHistory: {
          ...next.graphHistory,
          folders: next.graphHistory.folders.map((entry) => ({
            ...entry,
            history: keptIn(
              historyOf(base, entry.folder),
              historyOf(saved, entry.folder),
              entry.history,
            ),
          })),
        },
      }),
});

// `next` over the latest saved document: intents saved since `base` was read are added, and
// intents another store instance settled since then leave instead of being sent again.
const rebasedOnto = (
  base: MailboxDocument | undefined,
  saved: MailboxDocument,
  next: MailboxDocument,
) => {
  const known = new Set((base?.pending ?? []).map(({ id }) => id));
  const remaining = new Set((saved.pending ?? []).map(({ id }) => id));
  const advanced = (item: PendingAction) => {
    const previous = base?.pending?.find((entry) => samePending(entry, item));
    return previous !== undefined && !sameProgress(previous, item);
  };
  return withIntents(
    {
      ...Struct.omit(next, ['responses']),
      // Metadata work preserves the latest completed synchronization and Invitation Responses.
      ...Struct.pick(saved, ['synchronizedAt', 'responses']),
      ...keptSince(base, saved, next),
      // Intake may have saved a newly created label while synchronization was reading.
      labels: includingLabels(
        next.labels ?? [],
        (saved.labels ?? []).filter(
          (label) => !base?.labels?.some(({ id }) => id === label.id),
        ),
      ),
      ...latestNotificationHistory(
        saved.notificationHistoryId,
        next.notificationHistoryId,
      ),
      pending: [
        // A stale label read or Discard cannot remove a newly prepared attempt or Retry.
        ...(saved.pending ?? []).filter(
          (item) =>
            advanced(item) &&
            !next.pending?.some((entry) => samePending(entry, item)),
        ),
        ...(next.pending ?? [])
          .filter(
            ({ id }) => id === undefined || !known.has(id) || remaining.has(id),
          )
          .map((item) => {
            const latest = saved.pending?.find((entry) =>
              samePending(entry, item),
            );
            // A CAS winner owns its newer attempt/refusal/retry state; a stale writer cannot
            // replace it with a competing preparation or an older copy of the pending head.
            return latest !== undefined && advanced(latest) ? latest : item;
          }),
      ],
    },
    (saved.pending ?? []).filter(
      ({ id }) => id !== undefined && !known.has(id),
    ),
  );
};

// An unreadable document is preserved; only an absent cache starts a new listing.
const documentOf = (cache: Cache) =>
  cache.document === null
    ? Effect.succeedNone
    : decodeDocument(cache.document).pipe(
        Effect.asSome,
        // oxlint-disable-next-line promise/prefer-await-to-callbacks -- Effect's typed error channel.
        Effect.mapError((error) => malformed(error, 'failed')),
      );

// A listing that started again from its first page after Gmail rejected a saved page token, or
// after Graph expired a delta link.
const restartedListing = (
  previous: MailboxDocument | undefined,
  next: MailboxDocument,
) =>
  (previous?.checkpoint.kind === 'backfill' &&
    previous.checkpoint.pageToken !== undefined &&
    next.checkpoint.kind === 'backfill' &&
    next.checkpoint.pageToken === undefined) ||
  ((previous?.checkpoint.kind === 'graph-current' ||
    (previous?.checkpoint.kind === 'graph-listing' &&
      previous.checkpoint.link !== undefined)) &&
    next.checkpoint.kind === 'graph-listing' &&
    next.checkpoint.link === undefined);

// Gmail rejecting a saved page token repeatedly ends this synchronization as a retry.
const restartLimit = (restarts: number) =>
  restarts > 2
    ? Effect.fail(
        new SyncFailure({
          kind: 'retry',
          cause: 400,
          diagnostic: 'rejected page token',
        }),
      )
    : Effect.void;

export type { OutgoingSend } from './outgoing-message.ts';

// What became of a message handed to its provider: sent, accepted by SMTP with its Sent copy still
// to file ('accepted'), never delivered and safe to try again ('queued'), refused for good
// ('failed'), or possibly delivered without a confirmed answer.
export type SendOutcome =
  | Readonly<{ kind: 'sent'; message?: string }>
  | Readonly<{ kind: 'accepted' }>
  | Readonly<{ kind: 'queued' | 'failed'; problem: DeliveryProblem }>
  | Readonly<{ kind: 'unknown' }>;

// What became of keeping a Microsoft message as an Outlook draft to send: its draft, or why it waits
// or failed. Nothing was delivered either way.
export type Prepared =
  | Readonly<{ kind: 'prepared'; draft: string }>
  | Readonly<{ kind: 'queued' | 'failed'; problem: DeliveryProblem }>;
// Graph's answer without a draft may still have kept one, which the next attempt replaces.
const notPrepared = (outcome: SendOutcome): Prepared =>
  outcome.kind === 'queued' || outcome.kind === 'failed'
    ? outcome
    : { kind: 'queued', problem: 'offline' };

const decodeSent = Schema.decodeUnknownOption(
  Schema.fromJsonString(Schema.Struct({ id: GmailId })),
);
const decodeDraft = Schema.decodeUnknownOption(
  Schema.fromJsonString(Schema.Struct({ id: GraphId })),
);

// Native code rejects with 'delivery-unknown' once the request may have reached the provider; every
// other rejection happened before the provider could accept it.
const rejectionOutcomes = new Map<string, SendOutcome>([
  ['delivery-unknown', { kind: 'unknown' }],
  ['gmail-unavailable', { kind: 'failed', problem: 'authorization' }],
  // An SMTP server refused the password, or refused the message for good.
  ['smtp-refused', { kind: 'failed', problem: 'authorization' }],
  ['smtp-rejected', { kind: 'failed', problem: 'refused' }],
  ['mailbox-revoked', { kind: 'failed', problem: 'mailbox' }],
  // A mailbox generation refreshed meanwhile, as on returning to the app: nothing left the device,
  // so it waits. A connection that is really gone fails on the next pass, before any handoff.
  ['mailbox-invalidated', { kind: 'queued', problem: 'offline' }],
  ['attachment-missing', { kind: 'failed', problem: 'assets' }],
  ['too-large', { kind: 'failed', problem: 'too-large' }],
  ['locked', { kind: 'queued', problem: 'locked' }],
]);
export const sendRejection = (cause: unknown): SendOutcome =>
  rejectionOutcomes.get(rejectionCode(cause) ?? '') ?? {
    kind: 'queued',
    problem: 'offline',
  };

// The provider answered: a 2xx accepted the message. Refusals reported before accepting it are
// final, apart from rate limits; a server error may follow acceptance, so its outcome is unknown.
// Final refusals by status, apart from Gmail's rate-limit 403.
const refusedStatuses = new Map<number, SendOutcome>([
  [401, { kind: 'failed', problem: 'authorization' }],
  [403, { kind: 'failed', problem: 'authorization' }],
  [413, { kind: 'failed', problem: 'too-large' }],
  [429, { kind: 'queued', problem: 'rate-limited' }],
]);
const sendStatus = ({
  status,
  body,
}: Readonly<{ status: number; body: string }>): SendOutcome => {
  if (status >= 200 && status < 300) {
    return {
      kind: 'sent',
      ...Option.match(decodeSent(body), {
        onNone: () => ({}),
        onSome: ({ id }) => ({ message: id }),
      }),
    };
  }
  if (status === 403 && Option.isSome(rateLimited(body))) {
    return { kind: 'queued', problem: 'rate-limited' };
  }
  const refused = refusedStatuses.get(status);
  if (refused !== undefined) {
    return refused;
  }
  return status >= 400 && status < 500
    ? { kind: 'failed', problem: 'refused' }
    : { kind: 'unknown' };
};

interface WaitingBodyLoad {
  readonly connection: symbol | undefined;
  readonly rank: () => number;
  wake: (() => void) | undefined;
}

const createBodyLoadQueue = () => {
  let free = 4;
  const active = new Map<symbol, number>();
  const waiting = new Set<WaitingBodyLoad>();
  const first = () => {
    let next: WaitingBodyLoad | undefined = undefined;
    for (const entry of waiting) {
      if (
        (entry.connection === undefined ||
          (active.get(entry.connection) ?? 0) < 2) &&
        (next === undefined || entry.rank() < next.rank())
      ) {
        next = entry;
      }
    }
    return next;
  };
  const wakeWaiting = () => {
    if (free > 0) {
      first()?.wake?.();
    }
  };
  return {
    withPermit: <A, E, R>(
      effect: Effect.Effect<A, E, R>,
      connection?: symbol,
      rank: () => number = () => -1,
    ) =>
      Effect.uninterruptibleMask((restore) => {
        const entry: WaitingBodyLoad = { connection, rank, wake: undefined };
        waiting.add(entry);
        const acquire: Effect.Effect<A, E, R> = Effect.suspend(() => {
          if (free > 0 && first() === entry) {
            waiting.delete(entry);
            free -= 1;
            if (connection !== undefined) {
              active.set(connection, (active.get(connection) ?? 0) + 1);
            }
            wakeWaiting();
            return restore(effect).pipe(
              Effect.ensuring(
                Effect.sync(() => {
                  free += 1;
                  if (connection !== undefined) {
                    active.set(connection, (active.get(connection) ?? 1) - 1);
                  }
                  wakeWaiting();
                }),
              ),
            );
          }
          return restore(
            Effect.callback<undefined>((resume) => {
              entry.wake = () => {
                resume(Effect.undefined);
              };
              wakeWaiting();
              return Effect.sync(() => {
                waiting.delete(entry);
                wakeWaiting();
              });
            }),
          ).pipe(Effect.andThen(acquire));
        });
        return acquire;
      }),
  } as const;
};

// Body loads shared by every connection's Inbox on this device: four at a time account-wide,
// and speculative prefetch in any connection waits while an explicit read waits or runs.
export function createBodyLoads() {
  const idle = Latch.makeUnsafe(true);
  const waiting = new Map<symbol, () => void>();
  let interactive = 0;
  let cacheVersion = 0;
  const cacheListeners = new Set<() => void>();
  return {
    // Advances whenever a connection saves a body or prunes its cache. The limit is device-wide,
    // so saving one connection's body can also evict another's.
    cache: {
      getSnapshot: () => cacheVersion,
      subscribe: (listener: () => void) => {
        cacheListeners.add(listener);
        return () => {
          cacheListeners.delete(listener);
        };
      },
      changed: Effect.sync(() => {
        cacheVersion += 1;
        for (const listener of cacheListeners) {
          listener();
        }
      }),
    } as const,
    loads: createBodyLoadQueue(),
    // Remote Message Content requests, twelve at a time account-wide.
    remote: Semaphore.makeUnsafe(12),
    remoteImages: new Map<symbol, ReadonlyMap<string, RetainedRemote>>(),
    // Separate owner ledgers share one presentation budget without colliding on Gmail IDs.
    images: new Map<
      symbol,
      ReadonlyMap<string | symbol, { bytes: number; pixels: number }>
    >(),
    // Each ledger owner's way to present again the readers the budget held back.
    waiting,
    // A store that releases part of the budget offers it to the readers every other store holds back.
    released: (owner: symbol) => {
      for (const [other, present] of waiting) {
        if (other !== owner) {
          present();
        }
      }
    },
    idle,
    begin: Effect.sync(() => {
      interactive += 1;
      idle.closeUnsafe();
    }),
    end: Effect.sync(() => {
      interactive -= 1;
      if (interactive === 0) {
        idle.openUnsafe();
      }
    }),
  };
}
type BodyLoads = ReturnType<typeof createBodyLoads>;

// A connection's synchronization permit, as every request but a Historical Metadata Backfill step
// takes it. Effect grants a waiting permit in request order, so a step queued first would run
// ahead of a request made while it waited. Holding the permit, the step finds the request pending
// and releases the permit to it instead.
export const foregroundPermit = (semaphore: Semaphore.Semaphore) => {
  let requests = 0;
  return {
    withPermit: <A, E, R>(effect: Effect.Effect<A, E, R>) =>
      Effect.acquireUseRelease(
        Effect.sync(() => {
          requests += 1;
        }),
        () => semaphore.withPermit(effect),
        () =>
          Effect.sync(() => {
            requests -= 1;
          }),
      ),
    // Whether a request waits for the permit or holds it.
    pending: () => requests > 0,
  };
};

const requireAttachments = (payload: ProviderPayload) =>
  payload.attachmentsPending === true
    ? Effect.fail(
        new SyncFailure({
          kind: payload.authentication === true ? 'authentication' : 'retry',
          cause: 'attachments',
          diagnostic: 'attachment metadata unavailable',
        }),
      )
    : Effect.succeed(payload);

// The copy keeps one list of files, under the key that says how complete it is: `pending` when only
// the invitation or the inline images of a message without files did not load.
const withInventory = (
  { attachments, listed, unconfirmed, ...document }: BodyDocument,
  payload: ProviderPayload,
  pending: boolean,
): BodyDocument => {
  const saved = attachments ?? listed ?? unconfirmed;
  if (payload.attachmentsPending === true && payload.withoutFiles === true) {
    return { ...document, listed: [] };
  }
  if (payload.attachmentsPending === true || missesAttachments(payload)) {
    return { ...document, ...(saved && { unconfirmed: saved }) };
  }
  // For Gmail, either parser can miss a file that the other one recognizes. A file that both know
  // keeps this one's metadata, which its download compares. A Microsoft message has no earlier
  // list here, as its files can have changed.
  const files = attachmentMetadata(payload);
  const locators = new Set(files.map(({ locator }) => locator));
  const all = [
    ...files,
    ...(saved ?? []).filter(({ locator }) => !locators.has(locator)),
  ];
  return { ...document, ...(pending ? { listed: all } : { attachments: all }) };
};

export function createInboxStore(
  native: NativeGmailMailbox,
  {
    removed,
    arrived,
    shared = createBodyLoads(),
    connection = '',
    provider = 'gmail',
    verify = (load) => load(),
    keptPause,
    queueOwner,
  }: Readonly<{
    // Called after native code purged this device because another device removed it; the account
    // page, not the Inbox, explains what happened.
    removed?: (() => void) | undefined;
    // Called once a committed history or Microsoft delta page brought unread messages newly into
    // the Inbox. Listings and backfill never arrive; Graph also creates moved-in mail anew.
    arrived?:
      | ((messages: readonly GmailMessage[]) => void | Promise<void>)
      | undefined;
    shared?: Readonly<BodyLoads>;
    connection?: string;
    // Microsoft mail is read, organized and sent through Graph.
    provider?: MailGrantProvider;
    // Runs `load` once registration verifies this connection again, as a pull does, so a resume
    // after a usage limit also reaches a connection whose verification met the limit.
    verify?: (load: () => Promise<void>) => Promise<void>;
    // The time Gmail named for this connection while an earlier Inbox of it was open; until then
    // this Inbox shows its saved mail and asks Gmail nothing, and then it verifies again, at once
    // when the time already passed.
    keptPause?: GmailPause | undefined;
    // Who makes a change now, saved with it. The Swift apps cannot read a change without that.
    queueOwner?: () => PendingAction['owner'];
  }> = {},
) {
  // Set when the open Inbox closes, until the next synchronization starts; synchronizations run one
  // at a time, so this drops the late results of one started for the previous account.
  let forgotten = false;
  // Advances when the open Inbox closes, so a body or history read for the previous owner is dropped.
  let owner = 0;
  // Online search results, by Gmail ID, held for the reader until the open Inbox closes. They are
  // never committed to the cache, and their bodies are read from Gmail without being saved.
  // ponytail: grows only with the result pages the person asks for; evict when that matters.
  // Each is held with the observation it shows: a provider read takes one as its request begins, a
  // change settled here or a deletion confirmed takes one as it lands.
  const found = new Map<string, Held>();
  let observations = 0;
  // Provider reads of results under way, and the changes settled or deletions confirmed for their
  // messages meanwhile, oldest first, whose outcome a read that began before one holds.
  let asking = 0;
  const settledResults = new Map<string, readonly Observed[]>();
  // When a pending change to a message left the shown document while a read was under way,
  // however it left, as when an adopted cache no longer has it.
  const leftResults = new Map<string, number>();
  // A dropped reply stays gone even for a search begun during the Thread read. For a reply
  // never held here, an older search can also predate a move to or from Spam or Trash.
  const droppedResults = new Map<string, number>();
  const threadReads = new Map<string, ThreadObservation>();
  const superseded = (message: GmailMessage, since: number) => {
    const thread = threadReads.get(message.threadId);
    const seen = thread?.sides.get(message.id);
    return (
      (droppedResults.get(message.id) ?? 0) > since ||
      (seen === undefined
        ? (thread?.completeAt ?? 0) > since
        : seen.at > since && seen.side !== threadSide(message))
    );
  };
  const stamp = () => {
    observations += 1;
    return observations;
  };
  // Records the labels a change settled here confirmed for a message, or none once the provider
  // no longer has it, for its held result and for the reads under way.
  const observe = (id: string, labels: readonly string[] | undefined) => {
    const at = stamp();
    if (asking > 0) {
      settledResults.set(id, [
        ...(settledResults.get(id) ?? []),
        { at, labels },
      ]);
    }
    const held = found.get(id);
    if (labels === undefined) {
      found.delete(id);
    } else if (held !== undefined) {
      found.set(id, { message: withLabels(held.message, labels), at });
    }
  };
  // Holds what a read whose request began at `since` answered, unless a newer observation stands:
  // with the labels a change settled meanwhile confirmed, or not at all once the provider no
  // longer has it.
  const hold = (message: GmailMessage, since: number) => {
    const latest = settledResults.get(message.id)?.at(-1);
    if (
      (found.get(message.id)?.at ?? 0) > since ||
      superseded(message, since)
    ) {
      return;
    }
    if (latest === undefined || latest.at < since) {
      found.set(message.id, { message, at: since });
    } else if (latest.labels !== undefined) {
      found.set(message.id, {
        message: withLabels(message, latest.labels),
        at: latest.at,
      });
    }
  };
  // Runs a provider read of results from the observation its request begins at. What their
  // messages go through is kept only while a read is under way, however it ends.
  const readResults = <A, E, R>(
    read: (since: number) => Effect.Effect<A, E, R>,
  ) =>
    Effect.suspend(() => {
      asking += 1;
      return read(stamp());
    }).pipe(
      Effect.ensuring(
        Effect.sync(() => {
          asking -= 1;
          if (asking === 0) {
            settledResults.clear();
            leftResults.clear();
            droppedResults.clear();
            threadReads.clear();
          }
        }),
      ),
    );
  // Provider reads supply a pinned Thread's messages until this device saves its mail.
  const pinnedReads = new Map<string, readonly string[]>();

  // Views a reader asked to open, in request order, until the saved document lists each first;
  // and views whose read failed during this synchronization, which wait for the next one.
  const requestedViews = new Set<string>();
  const failedViews = new Set<string>();
  // Window lifetimes protect shown views from another window's LRU eviction.
  const activeViews = new Map<symbol, string>();
  const retainedViews = (views: NonNullable<MailboxDocument['views']>) => {
    // A lease on a view the mailbox no longer has, such as a removed label's, protects nothing.
    const active = new Set([
      ...[...activeViews.values()].filter((label) =>
        views.some((view) => view.label === label),
      ),
      ...requestedViews,
    ]);
    let spare = Math.max(cachedViews, active.size) - active.size;
    return views.filter(({ label }) => {
      if (active.has(label)) {
        return true;
      }
      if (spare === 0) {
        return false;
      }
      spare -= 1;
      return true;
    });
  };

  // The document with the first requested view most recently opened, or none once every
  // requested view is.
  // A Gmail view is listed from the history already applied; a Microsoft folder from its own round.
  const openedView = (document: MailboxDocument, historyId?: string) => {
    for (const requested of requestedViews) {
      const views = document.views ?? [];
      if (views[0]?.label !== requested) {
        const entry = views.find(({ label }) => label === requested) ?? {
          label: requested,
          messages: [],
          ...(historyId === undefined
            ? {}
            : { listing: { historyId, seen: [] } }),
        };
        return {
          ...document,
          views: retainedViews([
            entry,
            ...views.filter(({ label }) => label !== requested),
          ]),
        };
      }
      requestedViews.delete(requested);
    }
    return undefined;
  };

  // The view state the provider reader advances through.
  const syncViews: ReaderViews = {
    opened: openedView,
    failed: failedViews,
    deletions: () => {
      const reading = owner;
      // Search results survive view removal, but not a confirmed deletion.
      return (deleted) => {
        if (!forgotten && owner === reading) {
          for (const id of deleted) {
            observe(id, undefined);
          }
        }
      };
    },
    held: () => [...found.keys()],
  };
  const providerReader: ProviderReader =
    provider === 'microsoft-graph'
      ? createGraphReader(native, syncViews)
      : createGmailReader(native, syncViews);
  // The views besides the Inbox and own labels or folders, once Graph knows the folder roles.
  const ownViews = () =>
    offeredViews(provider, providerReader.unavailableActions());

  const semaphore = Semaphore.makeUnsafe(1);
  const foreground = foregroundPermit(semaphore);
  const persistence = Semaphore.makeUnsafe(1);
  // The two metadata writers (sync and intake) may commit concurrently; body admission takes
  // both permits so it cannot interleave with either writer's commit, pruning and publication.
  // Each page releases its permit before provider work, so body saves never wait for a whole sync.
  const publication = Semaphore.makeUnsafe(2);
  // Each Out of Office save follows the one before it.
  const vacationSaves = Semaphore.makeUnsafe(1);
  // Each change to the Outlook category list follows the one before it.
  const categoryChanges = Semaphore.makeUnsafe(1);
  let state: GmailInboxState = { kind: 'loading' };
  // An already-running metadata sync cannot dismiss a newer body grant rejection.
  let authenticationRejected = false;
  // A failed body prefetch or history read pauses both until the next synchronization.
  let speculativeFailure = false;
  // The mailbox and document the Inbox shows, and whether Gmail access was verified for it.
  let shown:
    | Readonly<{
        scope: Cache;
        document: MailboxDocument | undefined;
        organize: boolean;
      }>
    | undefined = undefined;
  let sync: Sync = 'syncing';
  // Gmail's usage limits on this local day, and in a row since the last completed synchronization.
  let limits = { day: '', times: 0, streak: 0 };
  // The last usage limit met the backfill, so only the backfill finishing ends the streak.
  let limitedBackfill = false;
  // When a limited synchronization runs again, and whether Gmail named that time. Until a named
  // time passes, nothing synchronizes this mailbox.
  let pause: Readonly<{ until: number; named: boolean }> | undefined =
    undefined;
  let resume: ReturnType<typeof setTimeout> | undefined = undefined;
  const endPause = () => {
    clearTimeout(resume);
    resume = undefined;
    pause = undefined;
  };
  const held = () => pause?.named === true && Date.now() < pause.until;
  let notice: OrganizeNotice | undefined = undefined;
  // Requested changes not yet saved with the document, each bound to the mailbox it was made in.
  const queued: Array<{
    readonly scope: MailboxScope;
    pending: PendingAction;
    readonly label?: GmailLabel;
  }> = [];
  // Requested changes a cache-only mailbox rolled back before they could be saved.
  const rolledBack = new WeakSet<(typeof queued)[number]>();
  // A synchronization queued behind the running one.
  let waiting: Promise<void> | null = null;
  let ownership = 0;
  const messageOwners = new WeakMap<
    GmailMessage,
    { readonly ownership: number; readonly scope: MailboxScope }
  >();
  const listeners = new Set<() => void>();
  // Searches waiting for changes to reach the provider, woken whenever the Inbox changes or local
  // work that could send them ends: loads, and organizing until its load.
  const wakers = new Set<() => void>();
  let advancing = 0;
  const wake = () => {
    for (const waker of wakers) {
      waker();
    }
  };
  const advance = <T>(work: Promise<T>) => {
    advancing += 1;
    return work.finally(() => {
      advancing -= 1;
      wake();
    });
  };
  const notify = (next: GmailInboxState) => {
    state = next;
    for (const listener of listeners) {
      listener();
    }
    wake();
  };
  // Messages the Inbox shows can be organized only for the mailbox and owner that showed them.
  const claim = (messages: readonly GmailMessage[]) => {
    if (shown !== undefined) {
      for (const message of messages) {
        messageOwners.set(message, { ownership, scope: shown.scope });
      }
    }
  };
  const presented = (durable: readonly PendingAction[]) => {
    const blockedAction = blockedHead(durable);
    return {
      ...(shown === undefined ? {} : { address: shown.scope.address }),
      ...(blockedAction === undefined ? {} : { blockedAction }),
      ...(notice === undefined ? {} : { notice }),
      blocked: blockedAction !== undefined,
      organize: shown?.organize ?? false,
    };
  };
  // A body read that met a rejected grant keeps asking for Gmail until it is authorized.
  const shownSyncState = (): Sync =>
    authenticationRejected && sync !== 'retry' ? 'authentication' : sync;
  // Membership at the last durable publication, before any later optimistic hiding.
  let settledMessages = new Set<string>();
  const unfinishedView = providerReader.unfinished;
  // A requested view waits for the synchronization it started; a saved view still being listed
  // after a synchronization could not be read.
  const viewStatus = (entry?: ViewEntry): GmailView['status'] => {
    if (entry === undefined) {
      return sync === 'retry' || sync === 'authentication'
        ? 'failed'
        : 'syncing';
    }
    const unfinished = unfinishedView(entry);
    if (failedViews.has(entry.label) || (unfinished && sync !== 'syncing')) {
      return 'failed';
    }
    return unfinished ? 'syncing' : 'current';
  };
  const reveals = createHistoryReveals({
    snapshot: () => shown,
    read: (scope, name) => readSegment(scope, name),
    publish: () => {
      publish(render());
    },
  });
  // A view's rows listed only for a search under way, and those it leaves out.
  const searchOnly = (label: string) => {
    const ids = reveals.searchOnly(label);
    const left = reveals.searchLeft(label);
    return {
      ...(ids.length === 0 ? {} : { searchOnly: ids }),
      ...(left.length === 0 ? {} : { searchLeft: left }),
    };
  };
  // The requested and saved views with the requested changes applied, most recent first, each
  // message claimed for organizing; none when no view was opened.
  const renderedViews = (
    document: MailboxDocument | undefined,
    changes: readonly PendingAction[],
  ): Readonly<{ views?: readonly GmailView[] }> => {
    const saved = document?.views ?? [];
    const views: GmailView[] = [
      ...[...requestedViews]
        .filter((label) => saved.every((entry) => entry.label !== label))
        .map((label) => ({
          label,
          messages: [],
          status: viewStatus(),
          limited: true as const,
        })),
      ...saved.map((entry) => ({
        label: entry.label,
        messages: organized(
          reveals.withRevealed(
            entry.label,
            entry.messages,
            historyOf(document, entry.label),
          ),
          changes,
          entry.label,
        ),
        status: viewStatus(entry),
        ...searchOnly(entry.label),
        ...(reveals.revealedAll(entry, historyOf(document, entry.label))
          ? {}
          : { limited: true as const }),
      })),
    ];
    claim(views.flatMap((view) => view.messages));
    return views.length === 0 ? {} : { views };
  };
  // Labels created for changes to the shown mailbox that are not saved yet.
  const queuedLabels = () =>
    queued.flatMap(({ scope, label }) =>
      label !== undefined &&
      shown !== undefined &&
      sameMailbox(scope, shown.scope)
        ? [label]
        : [],
    );
  // Backfill progress across Gmail's All Mail or a Microsoft mailbox's folders; a failed step
  // pauses an unfinished backfill until the next synchronization.
  const shownHistory = (document: MailboxDocument | undefined) => {
    const downloaded =
      document?.graphHistory === undefined
        ? document?.history && progress(document.history)
        : graphProgress(document);
    return downloaded === undefined
      ? {}
      : {
          history: {
            ...downloaded,
            ...(speculativeFailure && !downloaded.complete
              ? { paused: true as const }
              : {}),
          },
        };
  };

  // fallow-ignore-next-line complexity -- Each optional part of the shown document maps to one field of the ready state.
  function render(): Extract<GmailInboxState, { kind: 'ready' }> {
    const document = shown?.document;
    const durable = document?.pending ?? [];
    const changes = [...durable, ...queued.map((item) => item.pending)];
    const unavailableActions = providerReader.unavailableActions();
    const messages = organized(
      reveals.withRevealed(
        'INBOX',
        document?.messages ?? [],
        historyOf(document, 'INBOX'),
      ),
      changes,
    );
    const listed = listedLabels(document);
    const results = organizedResults(
      [...found.values()].map(({ message }) => message),
      changes,
    );
    claim([...messages, ...results]);
    return {
      kind: 'ready',
      messages,
      ...searchOnly('INBOX'),
      ...(found.size === 0 ? {} : { found: results }),
      ...renderedViews(document, changes),
      ...shownHistory(document),
      ...(document?.synchronizedAt === undefined
        ? {}
        : { synchronizedAt: document.synchronizedAt }),
      ...(document?.responses === undefined
        ? {}
        : { responses: document.responses }),
      sync: shownSyncState(),
      ...(pause === undefined || shownSyncState() !== 'retry'
        ? {}
        : {
            limit: {
              ...(pause.named
                ? { until: new Date(pause.until).toISOString() }
                : {}),
              times: limits.times,
            },
          }),
      ...listed,
      labels: includingLabels(listed.labels, queuedLabels()),
      ...(unavailableActions === undefined ? {} : { unavailableActions }),
      pending: durable.length,
      saving: queued.length,
      savingKinds: queued.map(({ pending }) => pending.action.kind),
      ...(changes.length === 0
        ? {}
        : { organizing: changes.map(({ message }) => message.id) }),
      ...presented(durable),
    };
  }
  function publish(next: GmailInboxState) {
    if (!forgotten) {
      notify(next);
    }
  }
  // Bodies opened in this Inbox, in the order they were requested.
  const bodies = new Map<string, MessageBodyState>();
  // Saved bodies' searchable text, dropped with the Inbox.
  const bodyTexts = savedBodyTexts((issue) => malformed(issue, 'failed'));
  const readers = new Map<string, number>();
  const legacyReaders = new Map<string, number>();
  const viewReaders = new Map<symbol, string>();
  const viewBodies = new Map<symbol, MessageBodyState>();
  const documents = new Map<string, BodyDocument>();
  const endedReaders = new Set<string>();
  // Each independent WebView owns a reservation and an immutable prepared presentation.
  const imageOwner = Symbol('mailbox-images');
  const imageReservations = new Map<
    string | symbol,
    { bytes: number; pixels: number }
  >();
  // Readers whose inline images the shared budget withheld, presented again when it frees.
  const limitedReaders = new Set<string | symbol>();
  const readingBodies = new Map<string, Promise<void>>();
  const remoteContent = createRemoteContentLoader(native, {
    connection,
    shared,
    scope: readableScope,
    ...shownRemote({ viewReaders, viewBodies, bodies, legacyReaders }),
    inlineImages: (id) => documents.get(id)?.images?.admitted.length ?? 0,
    present: prepareRemotePresentations,
    notify: () => {
      notify(state);
    },
  });
  const releaseBody = (id: string) => {
    discardAttachments(id);
    remoteContent.release(id);
    bodies.delete(id);
    documents.delete(id);
    imageReservations.delete(id);
    limitedReaders.delete(id);
    for (const [reader, message] of viewReaders) {
      if (message === id) {
        viewBodies.delete(reader);
        imageReservations.delete(reader);
        limitedReaders.delete(reader);
      }
    }
    presentWaiting();
    shared.released(imageOwner);
  };

  // Search readers keep their bodies after Inbox removal, but removal still ends file ownership.
  const settle = (next: Sync) => {
    sync = next;
    if (next !== 'retry') {
      endPause();
    }
    if (next === 'current' && !limitedBackfill) {
      limits = { ...limits, streak: 0 };
    }
    const rendered = render();
    const listed = new Set(
      [
        ...rendered.messages,
        ...(rendered.views ?? []).flatMap((view) => view.messages),
      ].map(({ id }) => id),
    );
    const previouslyListed = settledMessages;
    settledMessages = listed;
    for (const id of bodies.keys()) {
      if (!listed.has(id)) {
        if (!found.has(id)) {
          releaseBody(id);
        } else if (previouslyListed.has(id)) {
          discardAttachments(id);
        }
      }
    }
    publish(rendered);
  };
  // A refused grant asks for Gmail again, ending any usage limit's pause.
  const refuseGrant = () => {
    authenticationRejected = true;
    if (pause === undefined) {
      publish(render());
    } else {
      settle('authentication');
    }
  };

  const ready = Effect.fnUntraced(function* (
    cache: Cache,
    document: MailboxDocument | undefined,
    next: Sync,
  ) {
    // A concurrent intake may already have published a newer durable revision.
    if (
      shown !== undefined &&
      shown.scope.address === cache.address &&
      shown.scope.owner === cache.owner &&
      shown.scope.generation === cache.generation &&
      shown.scope.revision > cache.revision
    ) {
      return;
    }
    if (shown === undefined || !sameMailbox(shown.scope, cache)) {
      reveals.clear();
      // Another mailbox's results are never shown or organized as this one's.
      found.clear();
      settledResults.clear();
      leftResults.clear();
      droppedResults.clear();
      threadReads.clear();
    }
    const before = shown?.document?.pending ?? [];
    shown = {
      scope: cache,
      document,
      organize: cache.availability === undefined,
    };
    if (asking > 0) {
      const after = new Set(
        [
          ...(document?.pending ?? []),
          ...queued.map(({ pending }) => pending),
        ].map(({ message }) => message.id),
      );
      for (const { message } of before) {
        if (!after.has(message.id)) {
          leftResults.set(message.id, stamp());
        }
      }
    }
    settle(next);
    const reading = owner;
    yield* reveals.revealAll.pipe(
      Effect.catchTag('SyncFailure', (failure) =>
        failure.kind === 'locked' || failure.kind === 'revoked'
          ? Effect.fail(failure)
          : historyFailure(failure, reading),
      ),
    );
  });

  // The recent working set of the latest selection; its stored bodies are protected from eviction.
  let selection: readonly string[] = [];
  let selectionReference: DateTime.Utc | undefined = undefined;
  const referenceInstant = Effect.suspend(() =>
    selectionReference === undefined
      ? DateTime.now
      : Effect.succeed(selectionReference),
  );
  // Protection at an admission: the working set of the Inbox shown now, from the first
  // published cached list on, plus the selection being prefetched, whose bodies never evict one
  // another.
  const protectedBodies = referenceInstant.pipe(
    Effect.map((reference) => [
      ...new Set([
        ...selection,
        ...recentWorkingSet(
          state.kind === 'ready' ? state.messages.slice(0, cacheLimit) : [],
          reference,
        ),
      ]),
    ]),
  );
  // Bodies of messages that left the cached Inbox and every other cached view leave the device
  // with them, unless downloaded history keeps them; the recent working set's bodies stay
  // protected as far as they fit. A failed prune is retried at the end of the next
  // synchronization, even when it commits nothing.
  const retainBodies = (
    { address, generation, revision }: Cache,
    document: MailboxDocument | undefined,
  ) =>
    referenceInstant.pipe(
      Effect.flatMap((reference) =>
        Effect.tryPromise({
          try: () =>
            native.retainMessageBodies(
              { address, generation, revision },
              [
                ...(document === undefined ? [] : cachedMessages(document)).map(
                  ({ id }) => id,
                ),
                ...historyBodies(document),
              ],
              // Other views' bodies stay, but only the Inbox's recent working set is protected.
              recentWorkingSet(document?.messages ?? [], reference),
            ),
          catch: (cause) => rejected(cause, 'failed'),
        }),
      ),
      Effect.andThen(shared.cache.changed),
      Effect.catchTag('SyncFailure', (failure) =>
        failure.kind === 'conflict' || failure.kind === 'invalidated'
          ? Effect.fail(failure)
          : Effect.logError(
              'Message bodies were not pruned:',
              failure.diagnostic,
            ),
      ),
    );

  // Commits a document, and any history segments it names, over the revision this
  // synchronization read.
  const commit = Effect.fnUntraced(function* (
    { address, revision, generation }: Cache,
    document: MailboxDocument,
    history?: HistoryWrite,
  ) {
    const text = yield* encodeDocument(document).pipe(
      Effect.mapError((error) => malformed(error, 'failed')),
    );
    const committed = yield* storage(() =>
      native.commitMailbox({ address, generation }, revision, text, history),
    );
    yield* retainBodies(committed, document);
    return committed;
  });

  // The mailbox whose cache the current Inbox shows; body reads use its native generation.
  let opened: MailboxScope | undefined = undefined;
  // Connection and account admission happen together, so all waiting reads can be reprioritized.
  const bodyLoadConnection = Symbol('body-load-connection');
  // The order a reader wants its messages' bodies in; unranked loads go first.
  let bodyRanks: ReadonlyMap<string, number> = new Map();
  const bodyLoads = {
    withPermit: <A, E, R>(
      effect: Effect.Effect<A, E, R>,
      rank: () => number = () => -1,
    ) => shared.loads.withPermit(effect, bodyLoadConnection, rank),
  };
  const speculativeBodies = new Map<string, Deferred.Deferred<undefined>>();

  const releaseLegacyReader = (id: string) => {
    const previous = legacyReaders.get(id) ?? 1;
    const reservation = imageReservations.get(id);
    if (previous === 1) {
      legacyReaders.delete(id);
      imageReservations.delete(id);
      limitedReaders.delete(id);
    } else {
      legacyReaders.set(id, previous - 1);
      if (reservation !== undefined) {
        imageReservations.set(id, {
          bytes: (reservation.bytes * (previous - 1)) / previous,
          pixels: (reservation.pixels * (previous - 1)) / previous,
        });
      }
    }
  };

  const setBody = (id: string, next: MessageBodyState) => {
    bodies.delete(id);
    bodies.set(id, next);
    for (const [stale, body] of bodies) {
      if (bodies.size <= bodiesInMemory) {
        break;
      }
      if (!readers.has(stale) && body.kind !== 'loading' && stale !== id) {
        releaseBody(stale);
      }
    }
    notify(state);
    presentWaiting();
    shared.released(imageOwner);
  };

  const reservedImages = (key: string | symbol) => {
    let bytes = 0;
    let pixels = 0;
    for (const reservations of shared.images.values()) {
      for (const [other, reserved] of reservations) {
        if (reservations !== imageReservations || other !== key) {
          bytes += reserved.bytes;
          pixels += reserved.pixels;
        }
      }
    }
    return { bytes, pixels };
  };

  // Admits a body's inline images in document order while the budget shared by every displayed
  // body allows; the rest stay placeholders.
  const present = (key: string | symbol, document: BodyDocument, count = 1) => {
    const { id } = document;
    let { bytes, pixels } = reservedImages(key);
    shared.images.set(imageOwner, imageReservations);
    shared.waiting.set(imageOwner, presentWaiting);
    let occurrences: readonly string[] = [];
    let remoteOccurrences: readonly string[] = [];
    try {
      // A body without HTML has no image references.
      const sanitized = sanitizeHtml(document.html ?? '');
      occurrences = sanitized.contentIdOccurrences;
      remoteOccurrences = sanitized.remoteImages;
    } catch {
      imageReservations.delete(key);
      limitedReaders.delete(key);
      return presentation({
        version: 2,
        id,
        ...(document.text === undefined ? {} : { text: document.text }),
      });
    }
    let reservedBytes = 0;
    let reservedPixels = 0;
    const visibleImages = (document.images?.admitted ?? []).filter((image) => {
      const occurrencesCount = occurrences.filter(
        (contentId) => contentId === image.contentId,
      ).length;
      const size = decodedSize(image.data) * occurrencesCount;
      const area = image.width * image.height * occurrencesCount;
      if (
        bytes + size * count > inlineImageLimits.aggregateBytes ||
        pixels + area * count > inlineImageLimits.aggregatePixels
      ) {
        return false;
      }
      bytes += size * count;
      pixels += area * count;
      reservedBytes += size * count;
      reservedPixels += area * count;
      return true;
    });
    const remote = remoteContent.admit(id, remoteOccurrences, {
      bytes,
      pixels,
      count,
    });
    imageReservations.set(key, {
      bytes: reservedBytes + remote.bytes,
      pixels: reservedPixels + remote.pixels,
    });
    if (visibleImages.length < (document.images?.admitted.length ?? 0)) {
      limitedReaders.add(key);
    } else {
      limitedReaders.delete(key);
    }
    return presentation(document, visibleImages, remote.admitted);
  };

  const refreshedRemotePresentation = (
    previous: Extract<MessageBodyState, { kind: 'ready' }>,
    next: MessagePresentation,
  ): MessageBodyState => {
    // Replacing an unchanged presentation would make measured readers retry deferred cache hits.
    if (
      previous.presentation.rich?.document === next.rich?.document &&
      previous.presentation.rich?.initialDocument === next.rich?.initialDocument
    ) {
      return previous;
    }
    return { kind: 'ready', presentation: next };
  };

  // Updates every reader before the caller publishes its reconciled remote state.
  function prepareRemotePresentations(id: string) {
    const document = documents.get(id);
    const body = bodies.get(id);
    if (document === undefined || body?.kind !== 'ready') {
      return false;
    }
    let legacyChanged = false;
    const count = legacyReaders.get(id) ?? 0;
    if (count > 0 && body.presentation.rich !== undefined) {
      const next = refreshedRemotePresentation(
        body,
        present(id, document, count),
      );
      legacyChanged = next !== body;
      bodies.set(id, next);
    }
    // A terminal fallback stays plain until a fresh body or reader prepares a rich presentation.
    const rich = [...viewReaders].flatMap(([reader, message]) => {
      const view = viewBodies.get(reader);
      return message === id &&
        view?.kind === 'ready' &&
        view.presentation.rich !== undefined
        ? [[reader, view] as const]
        : [];
    });
    const changed = rich.map(([reader, view]) => {
      const next = refreshedRemotePresentation(view, present(reader, document));
      viewBodies.set(reader, next);
      return next !== view;
    });
    return [legacyChanged, ...changed].includes(true);
  }

  // A released reservation lets the readers the budget held back, of any message, show their images.
  const presentLimited = () => {
    let changed = false;
    const refresh = (key: string | symbol, id: string, count = 1) => {
      const previous =
        typeof key === 'symbol' ? viewBodies.get(key) : bodies.get(key);
      const document = documents.get(id);
      if (
        !limitedReaders.has(key) ||
        document === undefined ||
        previous?.kind !== 'ready' ||
        previous.presentation.rich === undefined
      ) {
        return previous;
      }
      const next = refreshedRemotePresentation(
        previous,
        present(key, document, count),
      );
      changed ||= next !== previous;
      return next;
    };
    for (const [reader, id] of viewReaders) {
      const next = refresh(reader, id);
      if (next !== undefined) {
        viewBodies.set(reader, next);
      }
    }
    for (const [id, count] of legacyReaders) {
      const next = refresh(id, id, count);
      if (next !== undefined) {
        bodies.set(id, next);
      }
    }
    return changed;
  };
  // Another store released part of the budget.
  function presentWaiting() {
    if (presentLimited()) {
      notify(state);
    }
  }

  // A closing reader's view and reservation go before reconciliation, so the readers that remain
  // are presented again with the budget it held.
  const releaseReader = (id: string, reader: symbol | undefined) => {
    if (reader === undefined) {
      releaseLegacyReader(id);
      if (!legacyReaders.has(id)) {
        remoteContent.withdraw(id, id);
      }
    } else {
      viewReaders.delete(reader);
      viewBodies.delete(reader);
      imageReservations.delete(reader);
      limitedReaders.delete(reader);
      remoteContent.withdraw(id, reader);
    }
    if (remoteContent.has(id)) {
      prepareRemotePresentations(id);
      notify(state);
    }
  };

  // A Microsoft draft can become another message under its ID. Its readers then close it, as its
  // downloads and its permission for remote images belong to the draft, and offer Try Again.
  const replacements = new Map<string, number>();
  const replaced = (id: string, next: BodyDocument) => {
    const open = documents.get(id);
    if (
      provider !== 'microsoft-graph' ||
      open === undefined ||
      open.settled === true ||
      sameBody(next, open)
    ) {
      return false;
    }
    // A file replaced under the same name and size has the same descriptor.
    discardAttachments(id);
    replacements.set(id, (replacements.get(id) ?? 0) + 1);
    return (
      open.text !== next.text ||
      open.html !== next.html ||
      !sameBody(next, {
        ...next,
        ...(open.headers && { headers: open.headers }),
        ...(open.attachments && { attachments: open.attachments }),
      })
    );
  };

  const prepareReaders = (id: string, document: BodyDocument) => {
    discardChangedAttachments(id, document);
    documents.set(id, document);
    const count = legacyReaders.get(id) ?? 0;
    const prepared =
      count > 0 || !readers.has(id)
        ? present(id, document, Math.max(1, count))
        : presentation(document, []);
    for (const [reader, message] of viewReaders) {
      if (message === id) {
        viewBodies.set(reader, {
          kind: 'ready',
          presentation: present(reader, document),
        });
      }
    }
    return prepared;
  };

  const listed = (id: string) =>
    state.kind === 'ready' && listedMessage(state, id) !== undefined;
  // Every message the Inbox and its opened views list, for checking many IDs at once.
  const listedIds = () =>
    new Set(
      state.kind === 'ready'
        ? [state.messages, ...(state.views ?? []).map((view) => view.messages)]
            .flat()
            .map(({ id }) => id)
        : [],
    );
  // The reader also opens online search results, which the cache never keeps.
  const readable = (id: string) =>
    state.kind === 'ready' && (listed(id) || found.has(id));
  // The mailbox an open reader of a readable message reads it from.
  function readableScope(id: string) {
    return readers.has(id) && readable(id) ? opened : undefined;
  }

  const { partData, fullMessage } = providerReader;

  const fetchPart = Effect.fnUntraced(function* (
    scope: MailboxScope,
    id: string,
    part: GmailPart,
  ) {
    const { data } = yield* partData(scope, id, part);
    return yield* partText(part, data, part.body?.size).pipe(
      Effect.mapError(
        (cause) =>
          new SyncFailure({
            kind: 'retry',
            cause,
            diagnostic: 'invalid body encoding',
          }),
      ),
    );
  });

  // An explicit read's full message. MIME metadata over its budgets is never parsed, so the body
  // fails instead of stalling the reader; prefetch leaves such a message on demand.
  const boundedMessage = Effect.fnUntraced(function* (
    scope: MailboxScope,
    id: string,
  ) {
    const payload = yield* fullMessage(scope, id, [['format', 'full']]);
    if (!withinMetadataBudgets(payload)) {
      return yield* new SyncFailure({
        kind: payload.authentication === true ? 'authentication' : 'failed',
        cause: 'metadata',
        diagnostic: 'oversized MIME metadata',
      });
    }
    return payload;
  });

  // Resolves visible Content-ID references against the message's MIME scopes. Each image fails
  // independently; a transient failure leaves the resolution unrecorded so a later open retries.
  const resolveImages = Effect.fnUntraced(function* (
    scope: MailboxScope,
    id: string,
    wanted: Readonly<{
      path: readonly GmailPart[];
      references: readonly string[];
    }>,
  ) {
    const parts = inlineImageParts(wanted.path);
    const tally = imageTally();
    for (const [index, contentId] of wanted.references.entries()) {
      const part = parts.get(contentId);
      if (part === undefined || !tally.request(part, index)) {
        tally.refuse(contentId);
      } else {
        // A rejected grant stops resolution: later images would meet the same rejection.
        const attempt = yield* partData(scope, id, part).pipe(
          Effect.catchIf(rejectedGrant, () =>
            Effect.succeed('authentication' as const),
          ),
          Effect.orElseSucceed(() => ({ data: undefined, size: undefined })),
        );
        if (attempt === 'authentication') {
          return { ...tally.result(), complete: false, authentication: true };
        }
        // Graph's listed size includes overhead. Actual bytes must fit the reservation, then
        // image decoding checks their exact size instead of the approximate metadata size.
        const reserved = part.body?.size ?? 0;
        const received = attempt.size ?? reserved;
        tally.receive(
          contentId,
          { ...part, body: { ...part.body, size: received } },
          received <= reserved ? attempt.data : undefined,
        );
      }
    }
    return { ...tally.result(), authentication: false };
  });

  // The invitation text of a message. An unavailable invitation leaves the rest readable, and one
  // the provider can still answer later is `pending`.
  const fetchCalendar = (
    scope: MailboxScope,
    id: string,
    payload: GmailPart,
  ) => {
    const part = providerReader.invitations ? calendarPart(payload) : undefined;
    return part === undefined
      ? Effect.succeed({
          calendar: undefined,
          pending: false,
          authentication: false,
        })
      : partData(scope, id, part).pipe(
          // Calendar data that cannot decode never will, so the attachment list still loads. Graph
          // lists approximate sizes, so the bytes received report their own.
          Effect.flatMap(({ data, size }) =>
            partText(part, data, size ?? part.body?.size).pipe(
              Effect.orElseSucceed(() => undefined),
            ),
          ),
          Effect.map((calendar) => ({
            calendar,
            pending: false,
            authentication: false,
          })),
          Effect.catchIf(
            (failure) =>
              failure instanceof GmailNotFound ||
              failure.kind === 'retry' ||
              failure.kind === 'authentication',
            (failure) =>
              Effect.succeed({
                calendar: undefined,
                pending: !(failure instanceof GmailNotFound),
                authentication: rejectedGrant(failure),
              }),
          ),
        );
  };
  // The calendar a body is missing. A pending invitation leaves the attachment list out too, so a
  // later open completes both.
  const withInvitation = Effect.fnUntraced(function* (
    scope: MailboxScope,
    document: BodyDocument,
    payload: ProviderPayload,
  ) {
    // The Swift apps keep an earlier invitation beside an incomplete list. It can be out of date,
    // so only a complete list settles it.
    const known =
      document.calendar !== undefined && document.attachments !== undefined;
    const fetched = known
      ? undefined
      : yield* fetchCalendar(scope, document.id, payload);
    const pending =
      fetched !== undefined && (fetched.pending || missesInvitation(payload));
    const withFiles = withInventory(document, payload, pending);
    const { calendar: earlier, ...rest } = withFiles;
    const calendar =
      fetched?.calendar ??
      (known || withFiles.attachments === undefined ? earlier : undefined);
    const completed: BodyDocument = {
      ...rest,
      ...(calendar === undefined ? {} : { calendar }),
    };
    return {
      document: completed,
      authentication: fetched?.authentication ?? false,
    };
  });
  // Both readable alternatives of a message.
  const fetchText = Effect.fnUntraced(function* (
    scope: MailboxScope,
    id: string,
    payload: ProviderPayload,
  ) {
    const { html, text } = bodyParts(payload);
    return {
      ...(text === undefined
        ? {}
        : { text: yield* fetchPart(scope, id, text) }),
      ...(html === undefined
        ? {}
        : { html: yield* fetchPart(scope, id, html) }),
    };
  });
  // The body of a message whose text was read, with its inline images.
  const fetchRest = Effect.fnUntraced(function* (
    scope: MailboxScope,
    payload: ProviderPayload,
    { id, ...alternatives }: Pick<BodyDocument, 'html' | 'id' | 'text'>,
  ): Effect.fn.Return<
    Readonly<{ document: BodyDocument; authentication: boolean }>,
    SyncFailure | GmailNotFound
  > {
    const { path } = bodyParts(payload);
    const { document, authentication } = yield* withInvitation(
      scope,
      {
        version: 2,
        id,
        headers: responseHeadersOf(payload),
        ...(payload.draft === false ? { settled: true as const } : {}),
        ...alternatives,
      },
      payload,
    );
    if (authentication || payload.attachmentsPending === true) {
      return {
        document,
        authentication: authentication || payload.authentication === true,
      };
    }
    const references = contentIdsOf(document);
    const resolved = yield* resolveImages(scope, id, { path, references });
    return {
      document: resolved.complete
        ? { ...document, images: resolved.images }
        : document,
      authentication: resolved.authentication,
    };
  });

  // An explicit open's body from the provider.
  const fetchBody = Effect.fnUntraced(function* (
    scope: MailboxScope,
    id: string,
  ) {
    const payload = yield* boundedMessage(scope, id);
    const text = yield* fetchText(scope, id, payload);
    return yield* fetchRest(scope, payload, { id, ...text });
  });

  // A cached body opened explicitly before its inline images were resolved, or before its
  // attachment metadata or pending invitation was kept, completes them now when Gmail answers;
  // offline, it opens with placeholders and no attachment list.
  const completeImages = Effect.fnUntraced(function* (
    scope: MailboxScope,
    document: BodyDocument,
  ) {
    const references = contentIdsOf(document);
    const needsImages = document.images === undefined && references.length > 0;
    // Bodies cached before headers were kept read them too, so the message can be answered.
    const needsAttachments =
      document.attachments === undefined || document.headers === undefined;
    if (!needsImages && !needsAttachments) {
      return { document, changed: false, authentication: false };
    }
    const payload = yield* boundedMessage(scope, document.id);
    // The text, files and invitation of a message that was not a draft do not change.
    const unchanging =
      document.settled === true && document.attachments !== undefined;
    // A Microsoft draft keeps its ID when it is edited and sent, so nothing of its copy goes beside
    // what is read now.
    if (payload.withoutFiles !== undefined && !unchanging) {
      const current = yield* fetchText(scope, document.id, payload);
      // Without a list, a copy with the same text stays as it is.
      if (
        !payload.withoutFiles &&
        current.text === document.text &&
        current.html === document.html
      ) {
        yield* requireAttachments(payload);
      }
      const read = yield* fetchRest(scope, payload, {
        id: document.id,
        ...current,
      });
      return { ...read, changed: !sameBody(read.document, document) };
    }
    // Also a read for the images alone can find that the list lacks files.
    const invitation = unchanging
      ? { document, authentication: payload.authentication === true }
      : yield* withInvitation(
          scope,
          { ...document, headers: responseHeadersOf(payload) },
          payload,
        );
    const withList = invitation.document;
    if (
      !needsImages ||
      invitation.authentication ||
      payload.attachmentsPending === true
    ) {
      return {
        document: withList,
        changed: !sameBody(withList, document),
        authentication: invitation.authentication,
      };
    }
    const resolved = yield* resolveImages(scope, document.id, {
      path: bodyParts(payload).path,
      references,
    });
    const completed = resolved.complete
      ? { ...withList, images: resolved.images }
      : withList;
    return {
      document: completed,
      changed: !sameBody(completed, document),
      authentication: resolved.authentication,
    };
  });

  const cachedDocument = Effect.fnUntraced(function* (
    scope: MailboxScope,
    id: string,
  ) {
    const cached = yield* Effect.tryPromise({
      try: () => native.openMessageBody(scope, id),
      catch: (cause) => rejected(cause, 'failed'),
    });
    const reply = yield* decodeCachedBody(cached).pipe(
      Effect.mapError((error) => malformed(error, 'failed')),
    );
    return Option.fromNullishOr(reply.document).pipe(
      Option.flatMap(decodeBodyDocument),
      Option.filter((document) => document.id === id),
    );
  });

  // A message the saved document keeps, whose body is kept with it, or one whose body downloaded
  // history keeps. Online search results are read without being kept.
  const keepsBody = (id: string) =>
    shown?.document !== undefined &&
    (cachedMessages(shown.document).some((message) => message.id === id) ||
      historyBodies(shown.document).includes(id));
  // The list whose downloaded history showed this message, before requested changes moved it; the
  // history keeps its body once stored, even while another folder caches a stale copy. Junk Email
  // and Deleted Items have no history, as Spam and Trash reveal none.
  const revealedIn = (id: string) => {
    const document = shown?.document;
    return document === undefined
      ? undefined
      : ['INBOX', ...(document.views ?? []).map(({ label }) => label)].find(
          (label) => {
            const history = historyOf(document, label);
            return (
              history !== undefined &&
              !keptBodies(history).includes(id) &&
              reveals.revealed(label, id)
            );
          },
        );
  };

  // Records a stored history body in the saved document, so retention keeps it until its message
  // leaves All Mail, or the Microsoft folder that revealed it. Bodies the budget evicted are
  // forgotten meanwhile.
  const keepHistoryBody = Effect.fnUntraced(function* (
    cache: Cache,
    document: MailboxDocument,
    {
      id,
      label,
      reading,
    }: Readonly<{ id: string; label: string; reading: number }>,
  ) {
    const keeping = withHistoryOf(document, label, (history) =>
      keepingBodies(history, [id]),
    );
    const reply = yield* Effect.tryPromise({
      try: () =>
        native.listMessageBodies(cache, keptBodies(historyOf(keeping, label))),
      catch: (cause) => rejected(cause, 'failed'),
    });
    const { stored } = yield* decodeStoredBodies(reply).pipe(
      Effect.mapError((error) => malformed(error, 'failed')),
    );
    const next = withHistoryOf(keeping, label, (history) =>
      storedBodies(history, new Set(stored)),
    );
    // Body admission and its retention record share one metadata revision. A concurrent
    // deletion or reconciliation must refuse this record instead of adopting the body again.
    const saved = yield* commit(cache, next);
    if (owner === reading) {
      yield* ready(saved, next, sync);
    }
  });

  // Stores a body under the current working set's protection. Commits are fenced like mailbox
  // commits: a message that left the cached mailbox, or a closed Inbox, stores nothing.
  const store = (
    document: BodyDocument,
    {
      scope,
      tier,
      reading,
      fromReader = false,
    }: Readonly<{
      scope: MailboxScope;
      tier: BodyTier;
      reading: number;
      // A reader downloaded it, rather than prefetch, so downloaded history may keep it.
      fromReader?: boolean;
    }>,
  ) =>
    encodeBodyDocument(document).pipe(
      // oxlint-disable-next-line promise/prefer-await-to-callbacks -- Effect's typed error channel.
      Effect.mapError((error) => malformed(error, 'failed')),
      Effect.flatMap((text) =>
        publication.withPermits(2)(
          Effect.suspend(() => {
            const current = shown;
            const savedDocument = current?.document;
            if (
              owner !== reading ||
              !readable(document.id) ||
              current === undefined ||
              savedDocument === undefined
            ) {
              return Effect.fail(
                new SyncFailure({
                  kind: 'invalidated',
                  cause: 'message left',
                  diagnostic: 'message left Inbox',
                }),
              );
            }
            // A commit can move a still-readable message out of the saved views while this waits.
            const revealing = fromReader ? revealedIn(document.id) : undefined;
            return revealing !== undefined || keepsBody(document.id)
              ? protectedBodies.pipe(
                  Effect.flatMap((protectedIds) =>
                    Effect.tryPromise({
                      try: () =>
                        native.commitMessageBody(scope, document.id, {
                          document: text,
                          tier,
                          protectedIds,
                          expectedRevision: current.scope.revision,
                        }),
                      catch: (cause) => rejected(cause, 'failed'),
                    }),
                  ),
                  Effect.flatMap((reply) =>
                    Schema.decodeUnknownEffect(
                      Schema.Struct({ admitted: Schema.Boolean }),
                    )(reply).pipe(
                      // oxlint-disable-next-line promise/prefer-await-to-callbacks -- Effect's typed decoding channel.
                      Effect.mapError((error) => malformed(error, 'failed')),
                    ),
                  ),
                  Effect.tap(({ admitted }) =>
                    admitted
                      ? Effect.sync(() => {
                          bodyTexts.drop(document.id);
                        }).pipe(
                          Effect.andThen(shared.cache.changed),
                          Effect.andThen(
                            revealing === undefined
                              ? Effect.void
                              : keepHistoryBody(current.scope, savedDocument, {
                                  id: document.id,
                                  label: revealing,
                                  reading,
                                }),
                          ),
                        )
                      : Effect.void,
                  ),
                )
              : Effect.succeed({ admitted: false });
          }),
        ),
      ),
    );

  // The cached body when this device has one, otherwise Gmail's, which is then cached when it fits.
  // Images a rejected grant left unresolved are read again after Gmail is authorized.
  const imagesAwaitingGmail = new Set<string>();
  // Publishes the Inbox's authentication state for the reader that met a rejected grant.
  const askForGmail = (reading: number, id: string) =>
    Effect.sync(() => {
      if (owner === reading && readable(id)) {
        imagesAwaitingGmail.add(id);
        refuseGrant();
      }
    });

  const loadBody = Effect.fnUntraced(function* (
    scope: MailboxScope,
    id: string,
    reading: number,
  ) {
    if (reading !== owner || !readable(id)) {
      return yield* new SyncFailure({
        kind: 'invalidated',
        cause: 'closed reader',
        diagnostic: 'message left Inbox',
      });
    }
    const stored = (yield* cachedDocument(scope, id)).pipe(
      Option.filter((document) => document.excluded !== true),
    );
    const tier = (yield* protectedBodies).includes(id)
      ? 'prefetched'
      : 'opened';
    if (Option.isSome(stored)) {
      // Offline, the cached body opens with placeholders; a rejected grant also asks for Gmail.
      const completed = yield* completeImages(scope, stored.value).pipe(
        Effect.catchIf(rejectedGrant, () =>
          Effect.succeed({
            document: stored.value,
            changed: false,
            authentication: true,
          }),
        ),
        // Cached text survives unavailable enhancements, but not a closed storage or mailbox scope.
        Effect.catchIf(
          (failure) =>
            failure instanceof GmailNotFound ||
            ['retry', 'failed', 'conflict'].includes(failure.kind),
          () =>
            Effect.succeed({
              document: stored.value,
              changed: false,
              authentication: false,
            }),
        ),
      );
      if (completed.authentication) {
        yield* askForGmail(reading, id);
      }
      if (completed.changed) {
        yield* store(completed.document, { scope, tier, reading }).pipe(
          Effect.ignore,
        );
      }
      return completed.document;
    }
    const { document, authentication } = yield* fetchBody(scope, id);
    if (authentication) {
      yield* askForGmail(reading, id);
    }
    yield* store(document, { scope, tier, reading, fromReader: true }).pipe(
      // A body that could not be kept is still shown, unless its mailbox changed meanwhile.
      Effect.catchIf(
        (failure) => failure.kind !== 'invalidated',
        (failure) =>
          Effect.logError('Message body was not cached:', failure.diagnostic),
      ),
    );
    return document;
  });

  // A received attachment's bytes from Gmail, read again from the current message so a changed
  // or removed attachment is never mistaken for the listed one. Only base64url data decoding to
  // exactly its size is returned: Gmail's declared size, or the decoded size of Graph's bytes.
  // `received` hears the attachment's bytes received so far.
  // oxlint-disable-next-line eslint/max-params -- The progress handler rides on the provider read.
  const fetchAttachment = Effect.fnUntraced(function* (
    scope: MailboxScope,
    id: string,
    listedAttachment: NonNullable<BodyDocument['attachments']>[number],
    received: ReadProgress | undefined,
  ) {
    // Locating the attachment needs no inline images from Graph.
    const payload = yield* boundedMessage(scope, id).pipe(
      Effect.flatMap(requireAttachments),
    );
    const current = receivedAttachments(payload).find((candidate) =>
      sameAttachment(candidate, listedAttachment),
    );
    if (current === undefined) {
      return yield* new GmailNotFound();
    }
    const downloaded = yield* partData(scope, id, current.part, received).pipe(
      Effect.catchIf(
        (failure) => failure.cause === 'body size',
        () => Effect.fail(new AttachmentDamaged()),
      ),
    );
    return downloaded;
  });

  // Each opened message's attachment downloads; a saved file is deleted when its message leaves
  // memory.
  const attachments = createAttachmentDownloads(native, {
    scope: () => opened,
    owner: () => owner,
    readable: (id) => readable(id),
    listed: (id) => documents.get(id)?.attachments,
    // oxlint-disable-next-line eslint/max-params -- The progress handler rides on the provider read.
    fetch: (scope, id, attachment, received) =>
      Effect.acquireUseRelease(
        shared.begin,
        () =>
          bodyLoads.withPermit(
            fetchAttachment(scope, id, attachment, received),
          ),
        () => shared.end,
      ),
    failed: (failure, reading, id) => {
      if (failure instanceof GmailNotFound) {
        return Effect.succeed('missing');
      }
      if (failure.kind === 'authentication') {
        return askForGmail(reading, id).pipe(Effect.as('authentication'));
      }
      // Work from an earlier mailbox generation failed for staleness, not storage; the row
      // offers Download again.
      if (failure.kind === 'invalidated') {
        return Effect.succeed('stale');
      }
      return (
        failure.kind === 'locked'
          ? Effect.void
          : Effect.logError('Attachment download failed:', failure.diagnostic)
      ).pipe(Effect.as(downloadFailure(failure.kind)));
    },
    notify: () => {
      notify(state);
    },
  });
  // Callers above read the downloads through these, declared once the downloads exist.
  function discardAttachments(id?: string) {
    attachments.discard(id);
  }
  function discardChangedAttachments(id: string, document: BodyDocument) {
    attachments.discardChanged(id, document);
  }

  // A read shows as loading, except a refresh, which keeps the shown body, and a background read
  // nobody retains, whose body is released once it reaches this device.
  const startReading = (
    id: string,
    {
      refresh,
      background,
    }: Readonly<{ refresh: boolean; background: boolean }>,
  ) => {
    if (background && !readers.has(id)) {
      endedReaders.add(id);
    } else if (!refresh) {
      setBody(id, loadingBody);
    }
  };

  // A refresh reloads a shown body in place: it keeps showing until the reload succeeds. A
  // background read brings the body onto this device, keeping it only if a reader retains it.
  const readMessage = (
    id: string,
    {
      refresh = false,
      background = false,
    }: Readonly<{ refresh?: boolean; background?: boolean }> = {},
  ) => {
    const pending = readingBodies.get(id);
    if (pending !== undefined) {
      return pending;
    }
    const current = bodies.get(id);
    const scope = opened;
    // Only messages the open Inbox lists or found online are read, so no body outlives them.
    if (
      scope === undefined ||
      !readable(id) ||
      current?.kind === 'loading' ||
      (current?.kind === 'ready') !== refresh
    ) {
      return Promise.resolve();
    }
    const reading = owner;
    startReading(id, { refresh, background });
    const run = runLogged(
      Effect.acquireUseRelease(
        shared.begin,
        () =>
          Effect.gen(function* () {
            const speculative = speculativeBodies.get(id);
            if (speculative !== undefined) {
              yield* Deferred.await(speculative);
            }
            return yield* bodyLoads.withPermit(
              loadBody(scope, id, reading),
              () =>
                bodyRanks.get(id) ??
                (background && !readers.has(id) ? Infinity : -1),
            );
          }),
        () => shared.end,
      ).pipe(
        Effect.map((document): MessageBodyState => {
          if (owner !== reading || !readable(id) || endedReaders.has(id)) {
            return loadingBody;
          }
          if (refresh && replaced(id, document)) {
            const closed = bodyFailure('retry');
            releaseBody(id);
            setBody(id, closed);
            return closed;
          }
          return { kind: 'ready', presentation: prepareReaders(id, document) };
        }),
        Effect.catchTags({
          GmailNotFound: () =>
            Effect.succeed<MessageBodyState>({
              kind: 'unavailable',
              reason: 'missing',
            }),
          // A rejected grant also asks for Gmail again, as prefetch does, so the Inbox offers
          // authorization; retrying the body alone would repeat the same rejection.
          SyncFailure: ({ kind, diagnostic }) => {
            if (kind === 'authentication') {
              return Effect.sync(() => {
                if (owner === reading && readable(id)) {
                  refuseGrant();
                }
              }).pipe(Effect.as(bodyFailure(kind)));
            }
            return (
              kind === 'locked'
                ? Effect.void
                : Effect.logError('Message body failed:', diagnostic)
            ).pipe(
              Effect.andThen(
                Effect.sync(() => {
                  if (
                    owner === reading &&
                    readable(id) &&
                    ['locked', 'revoked', 'invalidated'].includes(kind)
                  ) {
                    // A refresh may retain text after an ordinary failure, but never after access closes.
                    releaseBody(id);
                    setBody(id, bodyFailure(kind));
                  }
                }),
              ),
              Effect.as(bodyFailure(kind)),
            );
          },
        }),
        Effect.flatMap((next) =>
          Effect.sync(() => {
            if (owner === reading && readable(id)) {
              if (endedReaders.has(id)) {
                endedReaders.delete(id);
                releaseBody(id);
                notify(state);
              } else if (!refresh || next.kind === 'ready') {
                setBody(id, next);
              }
            }
          }),
        ),
        Effect.ensuring(
          Effect.sync(() => {
            if (owner === reading) {
              readingBodies.delete(id);
            }
          }),
        ),
      ),
    );
    readingBodies.set(id, run);
    return run;
  };

  // Prefetch reads only single-part plain-text or HTML messages; others get an exclusion marker
  // so later selections skip them without asking Gmail again.
  const prefetchBody = Effect.fnUntraced(function* (
    scope: MailboxScope,
    id: string,
    reading: number,
  ) {
    const admission = { scope, tier: 'prefetched', reading } as const;
    // The marker has its own tier, so listing can tell it from a saved body.
    const exclude = () =>
      store(
        { version: 2, id, excluded: true },
        { ...admission, tier: 'excluded' },
      );
    const preflight = yield* fullMessage(scope, id, [
      ['format', 'metadata'],
      ['metadataHeaders', 'Content-Type'],
      ['metadataHeaders', 'Content-Disposition'],
    ]).pipe(Effect.flatMap(requireAttachments));
    if (!singleReadablePart(preflight)) {
      return yield* exclude();
    }
    const payload = yield* providerReader.prefetched(scope, id, preflight);
    if (!singleReadablePart(payload)) {
      return yield* exclude();
    }
    const content = yield* fetchPart(scope, id, payload);
    const html = bodyParts(payload).html !== undefined;
    return yield* store(
      {
        version: 2,
        id,
        attachments: [],
        headers: responseHeadersOf(payload),
        ...(payload.draft === false ? { settled: true as const } : {}),
        ...(html ? { html: content } : { text: content }),
      },
      admission,
    );
  });

  const prefetchItem = Effect.fnUntraced(function* (
    scope: MailboxScope,
    id: string,
    reading: number,
  ) {
    const pending = yield* Deferred.make<undefined>();
    speculativeBodies.set(id, pending);
    yield* bodyLoads.withPermit(prefetchBody(scope, id, reading)).pipe(
      Effect.catchTag('GmailNotFound', () => Effect.void),
      Effect.ensuring(
        Effect.gen(function* () {
          if (speculativeBodies.get(id) === pending) {
            speculativeBodies.delete(id);
          }
          yield* Deferred.succeed(pending, undefined);
        }),
      ),
    );
  });

  const speculationPaused = (reading: number) =>
    speculativeFailure ||
    owner !== reading ||
    state.kind !== 'ready' ||
    state.sync === 'authentication' ||
    state.sync === 'retry';
  const prefetchPaused = (reading: number, id: string) =>
    speculationPaused(reading) || !listed(id);

  // The connection's one speculative lane: a prefetch pass or a backfill step holds it, and each
  // body or step waits while an explicit read is waiting or running.
  const speculativeLane = Semaphore.makeUnsafe(1);
  // Each body holds one of the connection's two loads.
  const prefetch = Effect.fnUntraced(function* (reading: number) {
    const scope = opened;
    if (scope === undefined || state.kind !== 'ready' || owner !== reading) {
      return;
    }
    selection = recentWorkingSet(
      state.messages.slice(0, cacheLimit),
      selectionReference ?? (yield* DateTime.now),
    );
    const reply = yield* Effect.tryPromise({
      try: () => native.listMessageBodies(scope, selection),
      catch: (cause) => rejected(cause, 'failed'),
    });
    const stored = new Set(
      (yield* decodeStoredBodies(reply).pipe(
        Effect.mapError((error) => malformed(error, 'failed')),
      )).stored,
    );
    for (const id of selection) {
      yield* shared.idle.await;
      if (prefetchPaused(reading, id)) {
        return;
      }
      if (!stored.has(id) && !readingBodies.has(id)) {
        yield* prefetchItem(scope, id, reading);
      }
    }
  });

  let prefetching = false;
  let prefetchAgain = false;
  // Authentication stops provider work and asks for Gmail again; offline, quota and server
  // failures pause prefetch or backfill until the next synchronization.
  const prefetchFailure =
    (reading: number, failed = 'Body prefetch failed:') =>
    ({
      kind,
      diagnostic,
    }: Readonly<Pick<SyncFailure, 'kind' | 'diagnostic'>>) =>
      Effect.gen(function* () {
        if (owner !== reading) {
          return;
        }
        const pausing = !speculativeFailure;
        speculativeFailure = true;
        if (kind === 'authentication') {
          refuseGrant();
          return;
        }
        // An unfinished backfill now waits for the next synchronization.
        if (pausing && state.kind === 'ready') {
          publish(render());
        }
        if (kind !== 'invalidated' && kind !== 'retry') {
          yield* Effect.logError(failed, diagnostic);
        }
      });
  // Starts the lane, or asks a running lane to select again after its current pass.
  const schedulePrefetch = Effect.sync(() => {
    if (prefetching) {
      prefetchAgain = true;
      return;
    }
    prefetching = true;
    const reading = owner;
    void runLogged(
      Effect.gen(function* () {
        let again = true;
        while (again) {
          prefetchAgain = false;
          yield* speculativeLane.withPermit(prefetch(reading));
          yield* Effect.yieldNow;
          again = prefetchAgain && owner === reading;
        }
      }).pipe(
        Effect.catchTag('SyncFailure', prefetchFailure(reading)),
        // A request from a newer Inbox owner arrived while this lane ran; start it for that
        // owner. The same owner's paused lane waits for its next synchronization.
        Effect.ensuring(
          Effect.suspend(() => {
            prefetching = false;
            return prefetchAgain && owner !== reading
              ? schedulePrefetch
              : Effect.void;
          }),
        ),
      ),
    );
  });

  // Historical Metadata Backfill: All Mail's stored segments, revealed below a view's cached
  // messages as it scrolls.
  // A segment's messages, none once a later commit removed it.
  function readSegment(scope: MailboxScope, name: string) {
    return Effect.tryPromise({
      try: () => native.openMailboxSegment(scope, name),
      catch: (cause) => rejected(cause, 'failed'),
    }).pipe(
      Effect.flatMap(decodeStoredSegment),
      Effect.flatMap(({ document }) =>
        document === null
          ? Effect.succeedNone
          : Effect.asSome(decodeSegment(document)),
      ),
      Effect.mapError((failure) =>
        Schema.isSchemaError(failure) ? malformed(failure, 'failed') : failure,
      ),
    );
  }
  const storedSegment = (scope: MailboxScope) => (name: string) =>
    readSegment(scope, name).pipe(
      Effect.flatMap(
        Option.match({
          onNone: () =>
            Effect.fail(
              new SyncFailure({
                kind: 'failed',
                cause: 'segment',
                diagnostic: 'history segment missing',
              }),
            ),
          onSome: Effect.succeed,
        }),
      ),
    );

  // The latest saved document with `next` over it: intents intake saved since `base` was read stay.
  // fallow-ignore-next-line complexity -- Each guard refuses a rebase over a checkpoint, history or view another store changed.
  const rebased = Effect.fnUntraced(function* ({
    cache,
    base,
    document,
  }: Readonly<{
    cache: Cache;
    base: MailboxDocument | undefined;
    document: MailboxDocument;
  }>) {
    const latest = yield* storage(native.openMailbox);
    const saved = Option.getOrUndefined(yield* documentOf(latest));
    if (
      !sameMailbox(latest, cache) ||
      saved === undefined ||
      base === undefined
    ) {
      return yield* new SyncFailure({
        kind: 'invalidated',
        cause: 'mailbox',
        diagnostic: 'another mailbox',
      });
    }
    // Another store saved newer provider progress; synchronization restarts from it. Its
    // history may have pruned segments this document still names.
    if (
      !sameCheckpoint(base.checkpoint, saved.checkpoint) ||
      !sameHistory(base.history, saved.history) ||
      !providerReader.sameProgress(base, saved)
    ) {
      return yield* new SyncFailure({
        kind: 'conflict',
        cause: 'checkpoint',
        diagnostic: 'checkpoint changed',
      });
    }
    return {
      cache: latest,
      base: saved,
      document: rebasedOnto(base, saved, document),
    };
  });

  // Intake saves intent under its own permit, so a commit can meet a newer revision. Rebase only
  // unchanged provider progress; otherwise synchronization restarts from the durable checkpoint.
  // Keep commit, pruning and publication together against body admission.
  // oxlint-disable-next-line eslint/max-params -- History and explicit synchronization metadata ride on the native commit.
  const commitOver = Effect.fnUntraced(function* (
    cache: Cache,
    base: MailboxDocument | undefined,
    next: MailboxDocument,
    options: Readonly<{ history?: HistoryWrite; synchronizedAt?: string }> = {},
  ) {
    let target = { cache, base, document: next };
    for (let attempt = 1; ; attempt += 1) {
      // An explicit success owns its time even when it equals the prior base after clock rollback.
      const document = {
        ...target.document,
        ...Struct.pick(options, ['synchronizedAt']),
      };
      const saved = yield* commit(target.cache, document, options.history).pipe(
        Effect.asSome,
        Effect.catchIf(
          (error) =>
            attempt <= 2 &&
            error instanceof SyncFailure &&
            error.kind === 'conflict',
          () => Effect.succeedNone,
        ),
      );
      if (Option.isSome(saved)) {
        yield* ready(saved.value, document, sync);
        return { cache: saved.value, document };
      }
      target = yield* rebased(target);
    }
  }, publication.withPermit);

  const encodedSegments = Effect.fnUntraced(function* (
    written: ReadonlyArray<readonly [string, readonly GmailMessage[]]>,
  ) {
    const segments: Record<string, string> = {};
    for (const [name, messages] of written) {
      segments[name] = yield* encodeSegment(messages).pipe(
        Effect.mapError((error) => malformed(error, 'failed')),
      );
    }
    return segments;
  });

  // One backfill step for the open Inbox, after its synchronization reached the provider's
  // current changes: folds recorded changes, reconciles a Microsoft folder, or lists the next
  // page. False once nothing is left; `reconciled` names the Microsoft folders this run reconciled.
  // fallow-ignore-next-line complexity -- Each guard keeps a step to the open, current mailbox it was scheduled for.
  const backfillStep = Effect.fnUntraced(function* (
    reading: number,
    reconciled: Set<string>,
  ) {
    const scope = opened;
    if (scope === undefined || speculationPaused(reading)) {
      return false;
    }
    const cache = yield* storage(native.openMailbox);
    const document = Option.getOrUndefined(yield* documentOf(cache));
    if (
      document === undefined ||
      cache.availability !== undefined ||
      !sameMailbox(cache, scope)
    ) {
      return false;
    }
    const step = yield* providerReader.history(scope, document, {
      done: reconciled,
      read: storedSegment(scope),
      newName: segmentName,
    });
    if (Option.isNone(step)) {
      // The backfill finished, so its usage limits in a row end.
      limitedBackfill = false;
      limits = { ...limits, streak: 0 };
      return false;
    }
    const { written, keep } = step.value;
    yield* commitOver(cache, document, step.value.document, {
      history: { segments: yield* encodedSegments(written), keep },
    });
    return true;
  });

  let backfilling = false;
  let backfillAgain = false;
  // Starts the backfill lane after a synchronization; it yields to body loads the user is
  // waiting for and stops when the Inbox closes, its history is complete, or a step fails.
  const scheduleBackfill = Effect.sync(() => {
    if (backfilling) {
      backfillAgain = true;
      return;
    }
    backfilling = true;
    const reading = owner;
    const reconciled = new Set<string>();
    // A read or another request may have queued while either permit was queued. Release both and
    // let it go first.
    const step = Effect.suspend(() =>
      shared.idle.isOpen() && !foreground.pending()
        ? backfillStep(reading, reconciled)
        : Effect.succeed(true),
    );
    void runLogged(
      Effect.gen(function* () {
        for (;;) {
          yield* shared.idle.await;
          if (
            !(yield* speculativeLane.withPermit(semaphore.withPermit(step)))
          ) {
            return;
          }
          // Let queued synchronization and prefetch acquire their permits before the next step.
          yield* Effect.yieldNow;
        }
      }).pipe(
        // An expired history ID or page token waits for the next synchronization to restart.
        Effect.catchTags({
          GmailNotFound: () => Effect.void,
          GmailInvalidPage: () => Effect.void,
        }),
        Effect.catchTag('SyncFailure', (failure) =>
          historyFailure(failure, reading),
        ),
        Effect.ensuring(
          Effect.suspend(() => {
            backfilling = false;
            const again = backfillAgain;
            backfillAgain = false;
            return again ? scheduleBackfill : Effect.void;
          }),
        ),
      ),
    );
  });

  // Removes only matching intents: forget() may already have removed them, and newer intents stay.
  const removeQueued = (
    taken: (item: Readonly<(typeof queued)[number]>) => boolean,
  ) => {
    const kept = queued.filter((item) => !taken(item));
    queued.splice(0, queued.length, ...kept);
  };
  // Changes a cache-only mailbox could not save leave the queue, and their requests learn so.
  const rollBack = (
    taken: ReadonlyArray<Readonly<(typeof queued)[number]>>,
  ) => {
    removeQueued((item) => taken.includes(item));
    for (const item of taken) {
      rolledBack.add(item);
    }
  };
  // Intake IDs stay on the queued intent, so a retried save after a lost reply reuses them.
  const identify = Effect.fnUntraced(function* (cache: MailboxScope) {
    for (const item of queued) {
      if (item.pending.id === undefined && sameMailbox(item.scope, cache)) {
        item.pending = {
          ...item.pending,
          id: yield* savedId,
        };
      }
    }
  });

  // Forgets everything the open Inbox holds in memory: its mail, bodies, changes not yet saved and
  // their outcome, so another account or mailbox never renders them.
  const forgetOpenInbox = () => {
    endPause();
    limits = { day: '', times: 0, streak: 0 };
    limitedBackfill = false;
    ownership += 1;
    owner += 1;
    bodyTexts.forget();
    remoteContent.releaseAll();
    queued.length = 0;
    shown = undefined;
    reveals.clear();
    notice = undefined;
    authenticationRejected = false;
    speculativeFailure = false;
    imagesAwaitingGmail.clear();
    opened = undefined;
    attachments.discard();
    found.clear();
    settledResults.clear();
    leftResults.clear();
    droppedResults.clear();
    threadReads.clear();
    pinnedReads.clear();
    requestedViews.clear();
    failedViews.clear();
    activeViews.clear();
    settledMessages.clear();
    bodies.clear();
    readers.clear();
    legacyReaders.clear();
    viewReaders.clear();
    viewBodies.clear();
    documents.clear();
    endedReaders.clear();
    readingBodies.clear();
    imageReservations.clear();
    limitedReaders.clear();
    shared.images.delete(imageOwner);
    shared.waiting.delete(imageOwner);
    selection = [];
    selectionReference = undefined;
    speculativeBodies.clear();
    if (!forgotten || state.kind !== 'loading') {
      forgotten = true;
      notify({ kind: 'loading' });
    }
    shared.released(imageOwner);
  };

  // How many synchronizations have started, and how many had started when a foreground restore
  // invalidated the latest one while mail was shown.
  let synchronizations = 0;
  let interrupted: number | undefined = undefined;
  // Authentication and retry keep the shown mail; locked or unreadable storage hides it and drops
  // the saved bodies' searchable text. A removed device's data is already gone, so its Inbox waits
  // for the account page instead.
  const unavailable = (kind: SyncFailure['kind']) => {
    if (kind !== 'invalidated' || shown === undefined) {
      bodyTexts.forget();
      publish({ kind: kind === 'locked' ? 'locked' : 'failed' });
      return;
    }
    // The shown Inbox stays while a foreground restore verifies the mailbox again; the next
    // registration change synchronizes it, as an activation's restore may have no Inbox load after it.
    interrupted = synchronizations;
  };
  // A usage limit waits for Gmail's named time, or else one minute doubling with each limit in a
  // row up to half an hour, then synchronizes again unless the open Inbox changed.
  // Any other failure ends the pause; only a Gmail 'retry' carries a usage limit.
  const pauseFor = (limit: SyncFailure['limit']) => {
    if (limit === undefined || provider !== 'gmail') {
      endPause();
      return;
    }
    const now = Date.now();
    const day = new Date(now).toDateString();
    limits = {
      day,
      times: limits.day === day ? limits.times + 1 : 1,
      streak: limits.streak + 1,
    };
    const named =
      limit.until === undefined ? Number.NaN : Date.parse(limit.until);
    pause =
      named > now
        ? { until: named, named: true }
        : {
            until:
              now + Math.min(minute * 2 ** (limits.streak - 1), 30 * minute),
            named: false,
          };
    resumeAfter(pause.until - now);
  };
  const recover = ({
    kind,
    diagnostic,
    limit,
  }: Readonly<Pick<SyncFailure, 'kind' | 'diagnostic' | 'limit'>>) =>
    (kind === 'authentication' || kind === 'locked' || kind === 'revoked'
      ? Effect.void
      : Effect.logError('Gmail Inbox failed:', diagnostic)
    ).pipe(
      Effect.andThen(
        Effect.sync(() => {
          if (forgotten) {
            return;
          }
          if (kind === 'revoked') {
            forgetOpenInbox();
            removed?.();
          } else if (kind === 'authentication' || kind === 'retry') {
            pauseFor(limit);
            settle(
              authenticationRejected && kind === 'retry'
                ? 'authentication'
                : kind,
            );
          } else {
            unavailable(kind);
          }
        }),
      ),
    );

  function historyFailure(
    failure: Readonly<Pick<SyncFailure, 'kind' | 'diagnostic' | 'limit'>>,
    reading: number,
  ) {
    if (owner !== reading || forgotten) {
      return Effect.void;
    }
    if (failure.limit !== undefined && provider === 'gmail') {
      limitedBackfill = true;
      return recover(failure);
    }
    return failure.kind === 'locked' || failure.kind === 'revoked'
      ? recover(failure)
      : prefetchFailure(reading, 'History read failed:')(failure);
  }

  // The opened mailbox's cache and its document, absent before the first save.
  const openedDocument = Effect.gen(function* () {
    const cache = yield* storage(native.openMailbox);
    return {
      cache,
      document: Option.getOrUndefined(yield* documentOf(cache)),
    };
  });

  // Intake uses its own permit: a blocked Gmail read must not delay recording intent. Native
  // compare-and-swap fences concurrent sync commits; each intake ID also reconciles a lost commit
  // reply without appending the same intent twice.
  const save = Effect.suspend(() => {
    const startedFor = ownership;
    const stillOwned = () => !forgotten && startedFor === ownership;
    return Effect.gen(function* () {
      const { cache, document } = yield* openedDocument;
      if (!stillOwned()) {
        return false;
      }
      const taken = [...queued];
      const owned = taken.filter(({ scope }) => sameMailbox(scope, cache));
      if (cache.availability !== undefined) {
        // Only the saved Inbox opens now, so nothing can be saved: the unsaved changes roll back
        // and organizing waits until Gmail access verifies again.
        rollBack(taken);
        // Quiet changes roll back unannounced, keeping the latest notice when only they were lost.
        const announced = owned.filter(({ pending }) => pending.quiet !== true);
        const last = announced.at(-1);
        if (owned.length === 0 ? taken.length > 0 : announced.length > 0) {
          notice =
            last === undefined
              ? undefined
              : {
                  kind: 'unsaved',
                  count: announced.length,
                  action: last.pending.action,
                  message: last.pending.message,
                };
        }
        yield* ready(cache, document, 'retry');
        return false;
      }
      if (owned.length === 0) {
        removeQueued((item) => taken.includes(item));
        return true;
      }
      if (document === undefined) {
        return yield* new SyncFailure({
          kind: 'failed',
          cause: 'missing cache',
          diagnostic: 'missing cache',
        });
      }
      yield* identify(cache);
      const next = {
        ...withIntents(
          document,
          owned.map((item) => item.pending),
        ),
        labels: includingLabels(
          document.labels ?? [],
          owned.flatMap(({ label }) => (label === undefined ? [] : [label])),
        ),
      };
      return yield* publication.withPermit(
        Effect.gen(function* () {
          const saved = yield* commit(cache, next);
          removeQueued((item) => taken.includes(item));
          if (stillOwned()) {
            yield* ready(saved, next, sync);
          }
          return stillOwned();
        }),
      );
    }).pipe(
      Effect.retry({
        times: 2,
        while: (error) =>
          error instanceof SyncFailure &&
          (error.kind === 'conflict' || error.kind === 'invalidated'),
      }),
      // oxlint-disable-next-line promise/prefer-await-to-callbacks -- Typed Effect error recovery.
      Effect.catchTag('SyncFailure', (error) =>
        startedFor === ownership
          ? recover(error).pipe(Effect.as(false))
          : Effect.succeed(false),
      ),
    );
  });

  // Replaces the record of one invitation revision's response, or one series meeting's, or removes
  // it, in the opened mailbox's cache. Resolves whether it was saved.
  const recordResponse = (
    revision: AnsweredRevision,
    response: InvitationResponse | undefined,
  ) => {
    const scope = opened;
    const startedFor = ownership;
    const reading = owner;
    const stillOwned = () => !forgotten && startedFor === ownership;
    return Effect.gen(function* () {
      const { cache, document } = yield* openedDocument;
      if (
        !stillOwned() ||
        scope === undefined ||
        !sameMailbox(scope, cache) ||
        cache.availability !== undefined ||
        document === undefined
      ) {
        return false;
      }
      const responses = withResponse(document.responses, revision, response);
      const next = {
        ...Struct.omit(document, ['responses']),
        ...(responses.length === 0 ? {} : { responses }),
      };
      return yield* publication.withPermit(
        Effect.gen(function* () {
          const saved = yield* commit(cache, next);
          if (stillOwned()) {
            yield* ready(saved, next, sync);
          }
          return true;
        }),
      );
    }).pipe(
      Effect.retry({
        times: 2,
        while: (error) =>
          error instanceof SyncFailure &&
          (error.kind === 'conflict' || error.kind === 'invalidated'),
      }),
      Effect.catchTag('SyncFailure', (failure) =>
        searchFailed(
          failure,
          reading,
          'Invitation response was not saved:',
        ).pipe(Effect.as(false)),
      ),
    );
  };

  // The mailbox's provider: Gmail's label changes, or Graph's read-state changes and moves.
  const providerModify = providerReader.modify;
  // A message offers only the actions its provider can make.
  const offered = (message: GmailMessage, action: GmailAction) =>
    canOrganize(message) && providerReader.offers(action);
  const providerLabels = providerReader.readLabels;
  const providerRequested = (labels: readonly string[], action: GmailAction) =>
    requestedLabels(labels, action) && providerReader.applied(labels, action);

  // An online result follows its settled change: the confirmed labels replace its own, and one the
  // provider no longer has leaves. Each open search lists it only while it is in the place that
  // search found it, so Undo lists it there again.
  const settledResult = (
    document: MailboxDocument,
    head: PendingAction,
    labels: readonly string[] | undefined,
  ) => {
    observe(head.message.id, labels);
    return settleObserved(document, head, labels);
  };

  // A refused change leaves the queue once Gmail's current labels for its message are read.
  const settleRefusal = Effect.fnUntraced(function* (
    current: Readonly<{ cache: Cache; document: MailboxDocument }>,
    head: PendingAction,
  ) {
    // A refusal-save rebase may already have removed this head; leave later intent untouched.
    if (!samePending(current.document.pending?.[0], head)) {
      return current;
    }
    const startedFor = ownership;
    const observed = yield* providerLabels(current.cache, head.message);
    const next = settledResult(
      current.document,
      head,
      Option.getOrUndefined(observed),
    );
    // Keep rejection feedback if settlement loses its reply; a late read cannot restore the
    // previous owner's message, and forget() clears this notice while a commit is pending.
    if (startedFor === ownership && !forgotten && head.quiet !== true) {
      notice = { kind: 'rejected', ...head };
    }
    const saved = yield* commitOver(current.cache, current.document, next);
    return saved;
  });

  const dispatch = Effect.fnUntraced(function* (
    current: { readonly cache: Cache; readonly document: MailboxDocument },
    head: PendingAction,
  ) {
    yield* backoff(attemptCount(head));
    const attemptId = yield* savedId;
    sendingAttempts.add(attemptId);
    return yield* Effect.gen(function* () {
      const attempted = withAttempt(
        head,
        DateTime.toEpochMillis(yield* DateTime.now),
        attemptId,
      );
      const preparing = {
        ...current.document,
        pending: [attempted, ...(current.document.pending ?? []).slice(1)],
      };
      const prepared = yield* commitOver(
        current.cache,
        current.document,
        preparing,
      );
      // Another store instance settled this change while it was being prepared; never send it twice.
      if (!samePending(prepared.document.pending?.[0], attempted)) {
        return prepared;
      }
      if (
        prepared.document.pending?.[0]?.attempts?.at(-1)?.id !==
        attempted.attempts?.at(-1)?.id
      ) {
        // Another store instance won this preparation and sends the change itself.
        return prepared;
      }
      const outcome = yield* providerModify(prepared.cache, attempted);
      if (Option.isNone(outcome)) {
        // Refusal is not authoritative metadata: save it first, so a label read that is interrupted
        // settles the refusal later instead of sending the refused change again.
        const refusedHead = { ...attempted, refused: true } as const;
        const refused = yield* commitOver(prepared.cache, prepared.document, {
          ...prepared.document,
          pending: [refusedHead, ...(prepared.document.pending ?? []).slice(1)],
        });
        return yield* settleRefusal(refused, refusedHead);
      }
      const next = settledResult(prepared.document, attempted, outcome.value);
      const done = yield* commitOver(prepared.cache, prepared.document, next);
      return done;
    }).pipe(
      Effect.ensuring(Effect.sync(() => sendingAttempts.delete(attemptId))),
    );
  });

  // A change already sent is checked against Gmail before another attempt. It settles when Gmail
  // shows its labels or no longer has the message; otherwise it is sent again.
  const reconcile = Effect.fnUntraced(function* (
    current: Readonly<{ cache: Cache; document: MailboxDocument }>,
    head: PendingAction,
  ) {
    if (head.refused === true) {
      return Option.some(yield* settleRefusal(current, head));
    }
    if ((head.attempts?.length ?? 0) === 0) {
      return Option.none<{ cache: Cache; document: MailboxDocument }>();
    }
    const observed = yield* providerLabels(current.cache, head.message);
    if (
      Option.isSome(observed) &&
      !providerRequested(observed.value, head.action)
    ) {
      return Option.none<{ cache: Cache; document: MailboxDocument }>();
    }
    const next = settledResult(
      current.document,
      head,
      Option.getOrUndefined(observed),
    );
    if (Option.isNone(observed) && head.quiet !== true) {
      notice = { kind: 'rejected', ...head };
    }
    const saved = yield* commitOver(current.cache, current.document, next);
    return Option.some(saved);
  });

  // Sends saved changes in order. Reconcile unanswered writes before another dispatch.
  const sendPending = Effect.fnUntraced(function* (
    initial: Cache,
    document: MailboxDocument,
  ) {
    let current = { cache: initial, document };
    let [head] = current.document.pending ?? [];
    while (head !== undefined) {
      if (sending(head)) {
        return current;
      }
      const reconciled = yield* reconcile(current, head);
      if (Option.isSome(reconciled)) {
        current = reconciled.value;
      } else if (attemptCount(head) >= 5) {
        return current;
      } else {
        current = yield* dispatch(current, head);
      }
      [head] = current.document.pending ?? [];
    }
    return current;
  });

  // The mailbox's own labels, listed once per synchronization; resolves the latest cache.
  const refreshLabels = Effect.fnUntraced(function* (
    cache: Cache,
    document: MailboxDocument,
  ) {
    const { labels, limited } = yield* providerReader.labels(cache);
    const next: MailboxDocument = {
      ...Struct.omit(document, ['labelsLimited', 'views']),
      labels,
      ...(limited ? { labelsLimited: true as const } : {}),
      // A view of a label Gmail no longer has leaves with it.
      ...(document.views === undefined
        ? {}
        : { views: document.views.filter(offeredBy(labels, ownViews())) }),
    };
    if (sameListing(document, next)) {
      return { cache, document };
    }
    return yield* commitOver(cache, document, withPendingFolders(next));
  });

  // Bodies Gmail could not provide before are read again now that it answers.
  const rereadBodies = Effect.sync(() => {
    if (authenticationRejected) {
      return;
    }
    for (const [id, body] of bodies) {
      if (body.kind === 'unavailable' && body.reason !== 'missing') {
        void readMessage(id);
      }
    }
    // Shown bodies whose images a rejected grant left unresolved resolve them now.
    for (const id of imagesAwaitingGmail) {
      imagesAwaitingGmail.delete(id);
      void readMessage(id, { refresh: true });
    }
  });

  // Prunes bodies of messages that left the cache, then publishes the current Inbox and resumes
  // body work that waited for Gmail.
  const finishSynchronization = (
    cache: Cache,
    document: MailboxDocument | undefined,
  ) =>
    publication
      .withPermit(
        retainBodies(cache, document).pipe(
          Effect.andThen(
            Effect.sync(() => {
              settle('current');
            }),
          ),
        ),
      )
      .pipe(
        Effect.andThen(schedulePrefetch),
        Effect.andThen(scheduleBackfill),
        Effect.andThen(rereadBodies),
      );

  // Window exits release protection immediately; the next sync durably trims inactive extras.
  const trimViewCache = Effect.fnUntraced(function* (
    cache: Cache,
    document: MailboxDocument | undefined,
  ) {
    if (document?.views === undefined) {
      return { cache, document };
    }
    const views = retainedViews(document.views);
    return views.length === document.views.length
      ? { cache, document }
      : yield* commitOver(cache, document, { ...document, views });
  });

  // Opens the Inbox's cache, telling its attachment downloads whether that failed for a reason other
  // than a restore still verifying the mailbox.
  const openCache = (opening: () => Promise<unknown>) =>
    storage(opening).pipe(
      Effect.tap(() =>
        Effect.sync(() => {
          attachments.cacheOpened(false);
        }),
      ),
      Effect.tapError(({ kind }) =>
        Effect.sync(() => {
          attachments.cacheOpened(kind !== 'invalidated');
        }),
      ),
    );

  const synchronize = Effect.gen(function* () {
    let cache = yield* openCache(native.openMailbox);
    const { address, generation } = cache;
    const started = yield* DateTime.now;
    selectionReference = started;
    if (!forgotten) {
      opened = { address, generation };
    }
    failedViews.clear();
    let document = Option.getOrUndefined(yield* documentOf(cache));
    if (cache.availability === 'retry') {
      return yield* ready(cache, document, 'retry');
    }
    yield* ready(cache, document, 'syncing');
    ({ cache, document } = yield* trimViewCache(cache, document));
    let restarts = 0;
    for (let step = 0; ; step += 1) {
      if (document !== undefined) {
        ({ cache, document } = yield* sendPending(cache, document));
      }
      const next = yield* providerReader.advance(cache, document, step);
      if (Option.isNone(next)) {
        break;
      }
      restarts += restartedListing(document, next.value) ? 1 : 0;
      yield* restartLimit(restarts);
      const brought = providerReader.arrivals(next.value);
      ({ cache, document } = yield* commitOver(cache, document, next.value));
      // New mail beyond the listed window can still be organized, as a Blocked Sender's to Trash.
      claim(brought);
      yield* reportArrivals(arrived, brought);
      // Committed Inbox pages make recent bodies eligible after Initial Mailbox Availability.
      yield* schedulePrefetch;
    }
    if (document !== undefined) {
      ({ cache, document } = yield* refreshLabels(cache, document));
      ({ cache, document } = yield* commitOver(cache, document, document, {
        synchronizedAt: DateTime.formatIso(started),
      }));
    }
    yield* finishSynchronization(cache, document);
  }).pipe(
    // The profile and Inbox listing always exist; their absence is a provider failure to retry.
    Effect.catchTags({
      GmailNotFound: (notFound) =>
        Effect.fail(
          new SyncFailure({
            kind: 'retry',
            cause: notFound,
            diagnostic: 'status 404',
          }),
        ),
      GmailInvalidPage: (invalidPage) =>
        Effect.fail(
          new SyncFailure({
            kind: 'retry',
            cause: invalidPage,
            diagnostic: 'status 400',
          }),
        ),
    }),
    // Another store instance committed first, or a foreground restore renewed the mailbox's native
    // generation; start again from the committed cache. Native mailbox access waits for the
    // registration change, and a purge or another mailbox keeps the forgotten mail hidden.
    Effect.retry({
      times: 2,
      while: (error) =>
        error instanceof SyncFailure &&
        (error.kind === 'conflict' || error.kind === 'invalidated'),
    }),
    Effect.catchTag('SyncFailure', recover),
  );

  // Shows the saved listing without asking the provider, as a synchronization starts, for an Inbox
  // nothing has opened yet; the next `load` synchronizes it. `read` opens the cache when several
  // connections share one open. A running operation is not awaited: a synchronization shows the
  // saved listing itself before it asks the provider, and after any other, such as Retry of a
  // blocked change, the listing shows once it ends.
  const savedFrom = (opening: () => Promise<unknown>) =>
    Effect.suspend(() =>
      forgotten || state.kind !== 'loading'
        ? Effect.void
        : Effect.gen(function* () {
            const cache = yield* openCache(opening);
            if (!forgotten) {
              opened = {
                address: cache.address,
                generation: cache.generation,
              };
            }
            const document = Option.getOrUndefined(yield* documentOf(cache));
            yield* ready(
              cache,
              document,
              // A time Gmail named keeps its pause, also once it passes while the cache opens, so
              // the attempt at that time still synchronizes.
              cache.availability === 'retry' || pause?.named === true
                ? 'retry'
                : 'syncing',
            );
          }).pipe(Effect.catchTag('SyncFailure', recover)),
    );
  // A shown Inbox opens its cache only to take the generation a foreground restore renewed, so its
  // bodies and Downloaded Attachments stay readable while Gmail's pause holds.
  const adopt = openCache(native.openMailbox).pipe(
    Effect.tap((cache) =>
      Effect.sync(() => {
        if (!forgotten) {
          opened = { address: cache.address, generation: cache.generation };
        }
      }),
    ),
    Effect.ignore,
  );
  // Opens the cache and synchronizes it; requests during a synchronization share one more.
  // `admit`, when given, is asked again once the permit is held; such a load joins no other.
  const loadWhen = (admit?: () => boolean) => {
    if (waiting !== null && admit === undefined) {
      return waiting;
    }
    let started = false;
    const requestedFor = ownership;
    const run = advance(
      runLogged(
        foreground.withPermit(
          Effect.suspend(() => {
            started = true;
            if (admit === undefined) {
              waiting = null;
            }
            if (requestedFor !== ownership || admit?.() === false) {
              return Effect.void;
            }
            // Before Gmail's named time, changes made meanwhile are saved and wait for it, and an Inbox
            // that shows nothing yet shows its saved mail.
            if (held()) {
              if (queued.length > 0) {
                return persistence.withPermit(save);
              }
              return state.kind === 'loading'
                ? savedFrom(native.openMailbox)
                : adopt;
            }
            forgotten = false;
            authenticationRejected = false;
            speculativeFailure = false;
            synchronizations += 1;
            return queued.length === 0
              ? synchronize
              : persistence
                  .withPermit(save)
                  .pipe(
                    Effect.flatMap((saved) =>
                      saved ? synchronize : Effect.void,
                    ),
                  );
          }),
        ),
      ),
    );
    // With a free permit, the synchronization has already started.
    if (!started && admit === undefined) {
      waiting = run;
    }
    return run;
  };
  const load = () => loadWhen();

  // Synchronizes again after a usage limit's pause, unless the open Inbox changed meanwhile. A
  // timer waits at most about 24.8 days, so a later time of Gmail's waits again until it comes.
  function resumeAfter(delay: number) {
    const pausedFor = ownership;
    const paused = pause;
    // Still this Inbox, and no other limit, completed synchronization or refusal replaced this pause.
    const current = () =>
      pausedFor === ownership && !forgotten && pause === paused;
    // Verification, or a synchronization holding the permit, can close or replace this Inbox or
    // its pause before this one starts. A mailbox that stays cache-only, or whose verification
    // fails, synchronizes nothing, so its pause ends and it waits for a later verification.
    const resumeNow = async () => {
      await verify(() => loadWhen(current)).catch(() => undefined);
      if (!current() || paused === undefined) {
        return;
      }
      // A clock moved back during verification makes Gmail's time wait again.
      if (held()) {
        resumeAfter(paused.until - Date.now());
        return;
      }
      endPause();
      // Locked or failed storage keeps its own state; only a ready Inbox shows the pause.
      if (state.kind === 'ready') {
        publish(render());
      }
    };
    clearTimeout(resume);
    resume = setTimeout(
      () => {
        resume = undefined;
        if (!current()) {
          return;
        }
        // Only Gmail's own time follows the clock; a backoff has waited its time.
        const left =
          pause?.named === true ? pause.until - Date.now() : Number.NaN;
        if (left > 0) {
          resumeAfter(left);
          return;
        }
        void resumeNow();
      },
      Math.min(delay, longestTimer),
    );
  }

  const showSaved = (read: () => Promise<unknown> = native.openMailbox) =>
    runLogged(
      semaphore
        .withPermitsIfAvailable(1)(savedFrom(read))
        .pipe(
          Effect.flatMap((ran) =>
            Option.isSome(ran)
              ? Effect.void
              : Effect.sync(() => {
                  void runLogged(
                    semaphore.withPermit(savedFrom(native.openMailbox)),
                  );
                }),
          ),
        ),
    );

  // Only the shown mailbox's blocked change, as the person saw it, can be retried or discarded.
  const resolvable = (
    cache: Cache,
    head: PendingAction,
    expectedId: string | undefined,
  ) =>
    head.id === expectedId &&
    !sending(head) &&
    shown !== undefined &&
    sameMailbox(shown.scope, cache) &&
    cache.availability === undefined;
  // Retry counts attempts afresh; Discard settles on Gmail's current labels.
  const resolved = Effect.fnUntraced(function* (
    resolution: 'retry' | 'discard',
    {
      cache,
      document,
      head,
    }: Readonly<{
      cache: Cache;
      document: MailboxDocument;
      head: PendingAction;
    }>,
  ) {
    if (resolution === 'retry') {
      return {
        ...document,
        pending: [
          { ...head, retryFrom: head.attempts?.length ?? 0 },
          ...(document.pending ?? []).slice(1),
        ],
      };
    }
    const observed = yield* providerReader.readLabels(cache, head.message);
    return settledResult(document, head, Option.getOrUndefined(observed));
  });

  const resolvePending = (
    resolution: 'retry' | 'discard',
    expectedId = shown?.document?.pending?.[0]?.id,
  ) => {
    const requestedFor = ownership;
    return runLogged(
      foreground.withPermit(
        Effect.gen(function* () {
          if (forgotten || requestedFor !== ownership) {
            return false;
          }
          const cache = yield* storage(native.openMailbox);
          const document = Option.getOrUndefined(yield* documentOf(cache));
          const head = document?.pending?.[0];
          if (
            document === undefined ||
            head === undefined ||
            !resolvable(cache, head, expectedId)
          ) {
            return false;
          }
          const next = yield* resolved(resolution, { cache, document, head });
          const saved = yield* commitOver(cache, document, next);
          notice = undefined;
          yield* ready(saved.cache, saved.document, sync);
          return requestedFor === ownership && !forgotten;
        }).pipe(
          Effect.catchTags({
            GmailInvalidPage: () => Effect.succeed(false),
            SyncFailure: (error) => recover(error).pipe(Effect.as(false)),
          }),
        ),
      ),
    ).then((saved) => (saved ? load() : undefined));
  };

  // Which of these listed messages have a body saved on this device, read without Gmail and
  // without touching what the cache keeps or evicts. A prefetch exclusion marker is not a body.
  // A reply for an Inbox that closed or changed owner meanwhile names none, and a failed read
  // leaves the answer unknown.
  const savedBodies = Effect.fnUntraced(
    function* (ids: readonly string[]) {
      const scope = opened;
      const reading = owner;
      const before = listedIds();
      const wanted = ids.filter((id) => before.has(id));
      if (scope === undefined || wanted.length === 0) {
        return new Set<string>();
      }
      const reply = yield* Effect.tryPromise({
        try: () => native.listMessageBodies(scope, wanted),
        catch: (cause) => rejected(cause, 'failed'),
      });
      const { stored, excluded } = yield* decodeStoredBodies(reply).pipe(
        Effect.mapError((error) => malformed(error, 'failed')),
      );
      const markers = new Set(excluded);
      const after = listedIds();
      return new Set(
        owner === reading
          ? stored.filter((id) => !markers.has(id) && after.has(id))
          : [],
      );
    },
    Effect.catchTag('SyncFailure', ({ diagnostic }) =>
      Effect.logError('Saved bodies could not be listed:', diagnostic).pipe(
        Effect.as(undefined),
      ),
    ),
  );

  // Which of these listed messages have a saved body containing every one of `words`, read from
  // this device's cache alone, like `savedBodies`. An answer for an Inbox that closed or changed
  // owner meanwhile names none, and a failed read leaves it unknown.
  const searchBodies = Effect.fnUntraced(
    function* (ids: readonly string[], words: readonly string[]) {
      const scope = opened;
      const reading = owner;
      const matching = bodyTexts.search();
      const saved = yield* savedBodies(ids);
      if (scope === undefined || saved === undefined || saved.size === 0) {
        return saved;
      }
      const matched = yield* matching(
        (chunk) =>
          Effect.tryPromise({
            try: () => native.readMessageBodies(scope, chunk),
            catch: (cause) => rejected(cause, 'failed'),
          }),
        [...saved],
        words,
      );
      return owner === reading && state.kind === 'ready'
        ? matched
        : new Set<string>();
    },
    Effect.catchTag('SyncFailure', ({ diagnostic }) =>
      Effect.logError('Saved bodies could not be searched:', diagnostic).pipe(
        Effect.as(undefined),
      ),
    ),
  );

  // Answers from this mailbox's saved mail alone what `saved` names of its document. A lookup whose
  // Inbox closed or changed owner meanwhile, or that has no saved mail to read, answers nothing; one
  // that cannot read it answers `failed`.
  const fromSaved = Effect.fnUntraced(function* <A>(
    saved: (document: MailboxDocument) => SavedMail<GmailMessage>,
    answer: (
      mail: SavedMail<GmailMessage>,
      segments: ReadonlyMap<string, readonly GmailMessage[]>,
    ) => A,
    lookup: string,
  ) {
    const scope = shown?.scope;
    const reading = owner;
    const failed = { kind: 'failed' } as const;
    if (scope === undefined) {
      // The saved mail was never read.
      return state.kind === 'locked' || state.kind === 'failed'
        ? failed
        : undefined;
    }
    const answered = yield* answerFromSaved(answer, {
      open: storage(native.openCachedMailbox).pipe(
        Effect.flatMap((cache) =>
          sameMailbox(cache, scope)
            ? documentOf(cache).pipe(
                Effect.map((document) => ({
                  cache,
                  saved: document.pipe(
                    Option.map(saved),
                    Option.getOrUndefined,
                  ),
                })),
              )
            : Effect.undefined,
        ),
      ),
      // A foreground restore renews the generation of the same mailbox; it is opened again.
      read: (cache, name) =>
        readSegment(cache, name).pipe(
          Effect.catchIf(
            ({ kind }) => kind === 'invalidated',
            () => Effect.succeedNone,
          ),
        ),
      missing: new SyncFailure({
        kind: 'failed',
        cause: 'segment',
        diagnostic: 'history segment missing',
      }),
    }).pipe(
      Effect.catchTag('SyncFailure', ({ kind, diagnostic }) =>
        kind === 'invalidated' || owner !== reading
          ? Effect.undefined
          : Effect.logError(
              `${lookup} could not be looked up:`,
              diagnostic,
            ).pipe(Effect.as(failed)),
      ),
    );
    return owner === reading ? answered : undefined;
  });

  // Whether the Inbox still shows `mailbox`, the one a provider read started for, so its answer is
  // held.
  const stillShows = (mailbox: MailboxScope | undefined, reading: number) =>
    owner === reading &&
    state.kind === 'ready' &&
    mailbox !== undefined &&
    shown !== undefined &&
    sameMailbox(shown.scope, mailbox);
  // Whether a change to the message has yet to reach its provider.
  const onItsWay = (id: string) =>
    [
      ...(shown?.document?.pending ?? []),
      ...queued.map(({ pending }) => pending),
    ].some(({ message }) => message.id === id);
  // Whether a provider read that began at `since` may have found the message before or after a
  // change to it: one still on its way, or one that settled after the read began.
  const unsure = (id: string, since: number) =>
    onItsWay(id) ||
    (leftResults.get(id) ?? 0) > since ||
    (settledResults.get(id)?.some(({ at }) => at > since) ?? false);
  // Waits until `done` holds, checked again whenever the Inbox changes or local work ends.
  const until = (done: () => boolean) =>
    Effect.callback<undefined>((resolve) => {
      const check = () => {
        if (done()) {
          wakers.delete(check);
          resolve(Effect.undefined);
        }
      };
      wakers.add(check);
      check();
      return Effect.sync(() => {
        wakers.delete(check);
      });
    });
  // The saved `messages`, read from a lookup that began at `since`, as this store owns them, with
  // the changes still waiting for the provider applied, so their actions apply: a message a view
  // lists as saved is the listed one, and any other, such as one a stale view lists in another
  // folder, is held for the reader, as search results are, unless a newer observation stands, and
  // claimed. The windows hear only when that changes what is held.
  const ownSaved = (messages: readonly GmailMessage[], since: number) => {
    if (state.kind !== 'ready') {
      return messages;
    }
    const shownState = state;
    const changes = [
      ...(shown?.document?.pending ?? []),
      ...queued.map((item) => item.pending),
    ];
    const owned = messages.map((saved) => {
      const { message } = changes.reduce(
        (current, { action, message: changed }) =>
          changed.id === saved.id ? relabeled(current, action) : current,
        { message: saved, labels: labelsOf(saved) },
      );
      return {
        saved,
        message:
          [
            listedMessage(shownState, message.id),
            shownState.found?.find(({ id }) => id === message.id),
          ].find((copy) => JSON.stringify(copy) === JSON.stringify(message)) ??
          message,
      };
    });
    const unlisted = owned.filter(
      ({ message }) => listedMessage(shownState, message.id) !== message,
    );
    // Held as saved: rendering applies the changes still waiting, and a refusal rolls them back.
    // An unchanged row keeps its observation, so it never outranks a read that began before.
    const newly = unlisted.filter(({ saved }) => {
      const before = JSON.stringify(found.get(saved.id)?.message);
      if (before === JSON.stringify(saved)) {
        return false;
      }
      hold(saved, since);
      return JSON.stringify(found.get(saved.id)?.message) !== before;
    });
    claim(unlisted.map(({ message }) => message));
    if (newly.length > 0) {
      publish(render());
    }
    return owned.map(({ message }) => message);
  };

  // One page of the provider's search of this mailbox: Gmail's, or Graph's across every folder.
  // Results are held for the reader; a reply for an Inbox that closed or changed owner meanwhile
  // is dropped, and one cannot overwrite what a later read or a change made here observed. A page
  // with a result the provider may have found before or after a change to it is asked again, of
  // the open generation, once such a change settles; one whose change no local work can send now,
  // as offline, paused or behind a blocked change, is left out.
  const answerPage: (
    scope: MailboxScope,
    request: Readonly<{ query: string; pageToken?: string }>,
    asked: Readonly<{ reading: number; since: number }>,
  ) => Effect.Effect<
    GmailSearchPage | undefined,
    SyncFailure | GmailNotFound | GmailInvalidPage
  > = Effect.fnUntraced(function* (scope, request, { reading, since }) {
    const mailbox = shown?.scope;
    const page = yield* providerReader.search(scope, request, searchPageSize);
    if (!stillShows(mailbox, reading)) {
      return undefined;
    }
    // Every result found uncertain while this answer waits, however its change later leaves.
    const uncertain = new Set<string>();
    const recheck = () => {
      for (const { id } of page.messages) {
        if (unsure(id, since)) {
          uncertain.add(id);
        }
      }
      return [...uncertain];
    };
    if (recheck().length > 0) {
      // Waits while local work may still send the changes on their way.
      yield* until(
        () =>
          !stillShows(mailbox, reading) ||
          !recheck().some(onItsWay) ||
          advancing === 0,
      );
      const current = opened;
      if (!stillShows(mailbox, reading) || current === undefined) {
        return undefined;
      }
      if (recheck().some((id) => !onItsWay(id))) {
        return yield* readResults((next) =>
          answerPage(current, request, { reading, since: next }),
        );
      }
    }
    // What is left uncertain waits for changes that cannot reach the provider for now.
    const messages = page.messages.filter(({ id }) => !uncertain.has(id));
    for (const message of messages) {
      hold(message, since);
    }
    publish(render());
    const result: GmailSearchPage = {
      kind: 'found',
      messages,
      ...(page.next === undefined ? {} : { next: page.next }),
    };
    return result;
  });
  const searchPage = (
    scope: MailboxScope,
    reading: number,
    request: Readonly<{ query: string; pageToken?: string }>,
  ) => readResults((since) => answerPage(scope, request, { reading, since }));
  // Reads one of this mailbox's settings from its provider, as a search does. Undefined when it
  // was not read, as when the provider offers none, or the Inbox closed or changed meanwhile.
  // Microsoft's 403 asks for MailboxSettings, not for mail again: the mail grant works, so the
  // Inbox stays as it is.
  function readSetting<Found>(
    read:
      | ((
          scope: MailboxScope,
        ) => Effect.Effect<
          Found,
          SyncFailure | GmailNotFound | GmailInvalidPage
        >)
      | undefined,
    label: string,
    settingsGrant = true,
  ): Promise<SettingRead<Found> | undefined> {
    const scope = opened;
    const reading = owner;
    if (scope === undefined || state.kind !== 'ready' || read === undefined) {
      return Promise.resolve(undefined);
    }
    return runLogged(
      read(scope).pipe(
        Effect.catchTags({
          SyncFailure: (failure) =>
            settingsGrant &&
            failure.kind === 'authentication' &&
            failure.cause === 403
              ? Effect.succeed({
                  kind: 'unavailable' as const,
                  reason: 'permission' as const,
                })
              : searchFailed(failure, reading, label),
          GmailNotFound: () => Effect.succeed(searchUnavailable('failed')),
          GmailInvalidPage: () => Effect.succeed(searchUnavailable('failed')),
        }),
        Effect.map((result) =>
          owner === reading && state.kind === 'ready' ? result : undefined,
        ),
      ),
    );
  }

  // Reads a Thread from its provider and holds its messages for the reader, as search results are
  // held: the provider's answer, none when it has no such Thread, or undefined when the mailbox
  // closed or changed meanwhile. Pins hears the answer before the windows do.
  const holdProviderThread = (
    scope: MailboxScope,
    reading: number,
    {
      mailbox,
      answered,
      side = allMail,
      ...thread
    }: Readonly<{
      mailbox: MailboxScope | undefined;
      id?: string;
      threadId: string;
      side?: string;
      answered?: (read: ThreadRead | undefined) => void;
    }>,
  ) =>
    foreground.withPermit(
      readResults((since) =>
        providerReader.thread(scope, thread).pipe(
          Effect.map((read) => {
            if (!stillShows(mailbox, reading)) {
              return undefined;
            }
            if (Option.isSome(read)) {
              // A message the provider no longer has is not held again by a read that began before;
              // one no longer held or listed releases its body and files, as settling does.
              const dropped = holdThread(
                found,
                {
                  threads: threadReads,
                  threadId: thread.threadId,
                  side,
                  read: read.value,
                  since,
                },
                hold,
              );
              for (const id of dropped) {
                droppedResults.set(id, stamp());
                if (!listed(id)) {
                  releaseBody(id);
                }
              }
            }
            answered?.(Option.getOrUndefined(read));
            publish(render());
            return read;
          }),
        ),
      ),
    );

  function searchFailed(
    { kind, diagnostic }: Readonly<Pick<SyncFailure, 'kind' | 'diagnostic'>>,
    reading: number,
    label = 'Gmail search failed:',
  ): Effect.Effect<Unavailable | undefined> {
    // Native work started for a mailbox that changed; nothing is shown.
    if (kind === 'invalidated' || owner !== reading || state.kind !== 'ready') {
      return Effect.void.pipe(Effect.as(undefined));
    }
    if (kind === 'locked' || kind === 'revoked') {
      return recover({ kind, diagnostic }).pipe(Effect.as(undefined));
    }
    if (kind === 'retry') {
      return Effect.succeed(searchUnavailable('offline'));
    }
    if (kind !== 'authentication') {
      return Effect.logError(label, diagnostic).pipe(
        Effect.as(searchUnavailable('failed')),
      );
    }
    // A refused grant asks for Gmail again, as a reader does.
    return Effect.sync(() => {
      if (owner === reading && opened !== undefined) {
        authenticationRejected = true;
        settle('authentication');
      }
      return searchUnavailable('authentication');
    });
  }
  const searchGmail = (query: string, pageToken: string | undefined) =>
    Effect.suspend(() => {
      const scope = opened;
      const reading = owner;
      if (scope === undefined || state.kind !== 'ready') {
        return Effect.succeed(searchUnavailable('failed'));
      }
      return searchPage(scope, reading, {
        query,
        ...(pageToken === undefined ? {} : { pageToken }),
      }).pipe(
        Effect.catchTags({
          SyncFailure: (failure) => searchFailed(failure, reading),
          GmailNotFound: () => Effect.succeed(searchUnavailable('failed')),
          // Gmail no longer accepts the page token; the search can start again.
          GmailInvalidPage: () => Effect.succeed(searchUnavailable('failed')),
        }),
      );
    });

  const ownsMessage = (message: GmailMessage) => {
    const source = messageOwners.get(message);
    return (
      !forgotten &&
      shown?.organize === true &&
      source !== undefined &&
      source.ownership === ownership &&
      sameMailbox(source.scope, shown.scope)
    );
  };
  // Shows the changes at once, saves them with the cache and sends them to Gmail in order, each its
  // own pending action. Unless every one could be saved for a message of the verified open mailbox,
  // nothing changes. A quiet change, as opening marks mail read, keeps the latest notice and its
  // Undo; several changes made at once share one notice.
  const organize = (
    changes: ReadonlyArray<
      Readonly<{ message: GmailMessage; action: GmailAction }>
    >,
    {
      label,
      quiet = false,
      undoing,
    }: Readonly<{ label?: GmailLabel; quiet?: boolean; undoing?: true }> = {},
  ) => {
    const [first] = changes;
    if (
      first === undefined ||
      forgotten ||
      shown === undefined ||
      !shown.organize ||
      !changes.every(
        ({ message, action }) =>
          offered(message, action) && ownsMessage(message),
      )
    ) {
      return Promise.resolve();
    }
    const requestedFor = ownership;
    const { scope } = shown;
    const madeBy = queueOwner?.();
    const requests = changes.map(({ message, action }) => ({
      scope,
      pending: {
        ...(madeBy === undefined ? {} : { owner: madeBy }),
        action,
        message,
        // The Swift apps cannot read a change without this either.
        attempts: [],
        ...(quiet ? { quiet: true as const } : {}),
      },
      ...(label === undefined ? {} : { label }),
    }));
    queued.push(...requests);
    // Every chosen outcome is announced; only a removal from the Inbox offers Undo.
    if (!quiet) {
      notice = {
        kind: 'done',
        action: first.action,
        message: first.message,
        ...(changes.length > 1
          ? { batch: changes.map(({ message }) => message) }
          : {}),
        ...(undoing === undefined ? {} : { undoing }),
      };
    }
    // Counts as work that may send these changes from before they show until their load ends.
    advancing += 1;
    // Resolves false when a change rolled back unsaved.
    const send = async () => {
      try {
        publish(render());
        const saved = await runLogged(persistence.withPermit(save));
        // During a usage limit's pause the saved change waits for the next synchronization.
        if (saved && requestedFor === ownership && pause === undefined) {
          await load();
        }
        return !requests.some((request) => rolledBack.has(request));
      } finally {
        advancing -= 1;
        wake();
      }
    };
    return send();
  };

  // A failed creation that changed access recovers the Inbox, unless its owner already left. Gmail
  // refusing the name (409 Conflict) leaves the Inbox as it was.
  const labelNotCreated = (
    failure: Readonly<Pick<SyncFailure, 'kind' | 'diagnostic' | 'cause'>>,
    requestedFor: number,
  ) =>
    requestedFor !== ownership ||
    failure.kind === 'invalidated' ||
    failure.cause === 409
      ? Effect.succeedNone
      : recover(failure).pipe(Effect.as(Option.none()));

  // Creates a Gmail label and saves it with its message action before synchronization. Gmail
  // decides whether the name is available; a refused name never applies an existing label.
  const createLabel = async (message: GmailMessage, name: string) => {
    const scope = shown?.scope;
    const create = providerReader.createLabel;
    // Only a message shown by the open, verified mailbox can start creation.
    if (
      scope === undefined ||
      create === undefined ||
      !ownsMessage(message) ||
      !canOrganize(message)
    ) {
      return false;
    }
    const requestedFor = ownership;
    const created = await runLogged(
      create(scope, name).pipe(
        Effect.catchTag('SyncFailure', (failure) =>
          labelNotCreated(failure, requestedFor),
        ),
      ),
    );
    // A late catalog refresh may reclaim this object; it cannot renew this request.
    if (
      requestedFor !== ownership ||
      Option.isNone(created) ||
      !ownsMessage(message)
    ) {
      return false;
    }
    await organize([{ message, action: gmailAction.label(created.value.id) }], {
      label: created.value,
    });
    return true;
  };

  // One request handing a message to the provider from the open generation; a mailbox not open yet
  // reaches no provider, so the message waits. A rejection is itself an outcome, and a refused
  // Microsoft grant, as for a connection authorized before sending was offered, asks for Microsoft
  // again as a refused read does.
  const handOff = async <T extends SendOutcome | Prepared>(
    request: (scope: MailboxScope) => Promise<unknown>,
    answer: (reply: unknown) => Effect.Effect<T>,
  ): Promise<T | SendOutcome> => {
    const scope = opened;
    if (scope === undefined || forgotten) {
      return { kind: 'queued', problem: 'offline' };
    }
    const reading = owner;
    let invalidated = false;
    const result = await runLogged(
      Effect.tryPromise({
        try: () => request(scope),
        catch: (cause) => {
          invalidated = rejectionCode(cause) === 'mailbox-invalidated';
          return sendRejection(cause);
        },
      }).pipe(
        Effect.flatMap(answer),
        Effect.match({
          onFailure: (outcome): T | SendOutcome => outcome,
          onSuccess: (outcome): T | SendOutcome => outcome,
        }),
        Effect.tap((outcome) =>
          Effect.sync(() => {
            if (
              providerReader.sendRefusalRejectsGrant &&
              outcome.kind === 'failed' &&
              outcome.problem === 'authorization' &&
              owner === reading &&
              opened !== undefined
            ) {
              authenticationRejected = true;
              settle('authentication');
            }
          }),
        ),
      ),
    );
    // Reopen for the next retry without delaying persistence of known non-delivery.
    if (invalidated && owner === reading && !forgotten) {
      void load();
    }
    return result;
  };

  if (keptPause !== undefined) {
    limits = { day: keptPause.day, times: keptPause.times, streak: 1 };
    pause = { until: keptPause.until, named: true };
    sync = 'retry';
    resumeAfter(keptPause.until - Date.now());
  }

  return {
    getSnapshot: () => state,
    subscribe: (listener: () => void) => {
      listeners.add(listener);
      return () => {
        listeners.delete(listener);
      };
    },
    // Clears the mail held in memory when its account or mailbox leaves the open Inbox, with
    // changes requested there and not yet saved.
    forget: forgetOpenInbox,
    load,
    // Gmail named a time still to come: until then nothing may ask Gmail about this mailbox.
    paused: held,
    // That time and today's usage limits, which a later Inbox of this connection keeps.
    pause: (): GmailPause | undefined =>
      held() && pause !== undefined
        ? { until: pause.until, day: limits.day, times: limits.times }
        : undefined,
    // Synchronizes again after a registration change when a foreground restore invalidated the
    // latest synchronization, once per invalidation.
    resume: () => {
      const latest = interrupted === synchronizations;
      interrupted = undefined;
      if (latest) {
        void load();
      }
    },
    showSaved,
    resolvePending,
    // A window protects its chosen view before opening it, then releases this exact lease on exit.
    retainView: (label: string) => {
      const token = Symbol('gmail-view');
      activeViews.set(token, label);
      return () => {
        activeViews.delete(token);
      };
    },
    // Reveals the next stored messages below the cached ones of the Inbox or an opened view;
    // with an incomplete history, more appear as the backfill stores them. `Infinity` reveals all
    // of them, as search does. Settles once the stored messages asked for are shown.
    showOlder: async (label: string, count = pageSize) => {
      const requested = reveals.request(label, count);
      if (requested === undefined) {
        return;
      }
      const reading = owner;
      await runLogged(
        requested.pipe(
          Effect.catchTag('SyncFailure', (failure) =>
            historyFailure(failure, reading),
          ),
        ),
      );
    },
    // Starts searching a view's saved history: while it lasts, `showOlder(label, Infinity)` also
    // shows the saved mail the list leaves out to keep its downloaded mail contiguous. The
    // returned function ends it.
    searchHistory: (label: string) => reveals.search(label),
    // Lists a Gmail label, All Mail, Spam or Trash, kept current through mailbox history, or a
    // Microsoft folder, kept current through its own delta round.
    openView: (label: string) => {
      const labels = shown?.document?.labels ?? [];
      if (forgotten || !offeredBy(labels, ownViews())({ label })) {
        return Promise.resolve();
      }
      requestedViews.add(label);
      publish(render());
      return load();
    },
    // A quiet change, as moving a Blocked Sender's arrival to Trash, announces nothing.
    organize: async (
      message: GmailMessage,
      action: GmailAction,
      options?: Readonly<{ quiet?: boolean; undoing?: true }>,
    ) => {
      await organize([{ message, action }], options);
    },
    // Makes one change to several messages at once, in the given order, with one notice and one
    // Undo. Unless the change can be made to every one, none is made.
    organizeAll: async (
      messages: readonly GmailMessage[],
      action: GmailAction,
    ) => {
      await organize(messages.map((message) => ({ message, action })));
    },
    // Reverses the latest notice's change, for each of its messages, as one change that offers no
    // Undo of its own; given the notice a toast showed, only while that is still the latest.
    undo: async (toasted?: OrganizeNotice) => {
      const done = notice;
      if (done === undefined || (toasted !== undefined && toasted !== done)) {
        return;
      }
      const changes = [];
      for (const message of done.batch ?? [done.message]) {
        const action = undoOf({ ...done, message, provider });
        if (action === undefined) {
          return;
        }
        changes.push({ message, action });
      }
      await organize(changes, { undoing: true });
    },
    // Marks a message the person opened as read, as Mark as Read does, without announcing it.
    // Another reader of the same message may have asked already, so it checks the changes the
    // store holds, not the caller's copy. Resolves false when the read rolled back unsaved.
    readOpened: (message: GmailMessage) =>
      [
        ...(shown?.document?.pending ?? []),
        ...queued.map(({ pending }) => pending),
      ]
        .filter((pending) => pending.message.id === message.id)
        .reduce(
          (labels, { action }) => relabel(labels, action),
          labelsOf(
            (shown?.document === undefined
              ? undefined
              : cachedMessages(shown.document).find(
                  ({ id }) => id === message.id,
                )) ??
              (state.kind === 'ready'
                ? listedMessage(state, message.id)
                : undefined) ??
              found.get(message.id)?.message ??
              message,
          ),
        )
        .includes('UNREAD')
        ? organize([{ message, action: gmailAction.read }], { quiet: true })
        : Promise.resolve(),
    createLabel,
    // The body of a listed message, once readMessage has asked for it.
    messageBody: (id: string, reader?: symbol) => {
      const body = bodies.get(id);
      if (reader === undefined) {
        return body;
      }
      if (viewReaders.get(reader) !== id) {
        return undefined;
      }
      return (
        viewBodies.get(reader) ?? (body?.kind === 'ready' ? loadingBody : body)
      );
    },
    // Visible readers keep their body while other windows open additional mail. A `hold` keeps it
    // without showing it, so it takes none of the image budget.
    retainMessage: (id: string, reader?: symbol | 'hold') => {
      const retainedOwner = owner;
      endedReaders.delete(id);
      readers.set(id, (readers.get(id) ?? 0) + 1);
      if (reader === undefined) {
        legacyReaders.set(id, (legacyReaders.get(id) ?? 0) + 1);
      } else if (reader !== 'hold') {
        viewReaders.set(reader, id);
      }
      const document = documents.get(id);
      if (
        reader !== 'hold' &&
        document !== undefined &&
        bodies.get(id)?.kind === 'ready'
      ) {
        if (reader === undefined) {
          setBody(id, {
            kind: 'ready',
            presentation: present(id, document, legacyReaders.get(id)),
          });
        } else {
          if (!legacyReaders.has(id)) {
            imageReservations.delete(id);
            limitedReaders.delete(id);
          }
          viewBodies.set(reader, {
            kind: 'ready',
            presentation: present(reader, document),
          });
          notify(state);
        }
      }
      // A second call releases nothing.
      let released = false;
      return () => {
        if (released || owner !== retainedOwner) {
          return;
        }
        released = true;
        if (reader !== 'hold') {
          releaseReader(id, reader);
        }
        const count = (readers.get(id) ?? 1) - 1;
        if (count <= 0) {
          readers.delete(id);
          attachments.discard(id);
          // The presentation ended: its image budget returns, and a later open reads the cache.
          if (bodies.get(id)?.kind === 'loading' || readingBodies.has(id)) {
            endedReaders.add(id);
          } else {
            releaseBody(id);
          }
        } else {
          readers.set(id, count);
        }
        if (presentLimited()) {
          notify(state);
        }
        shared.released(imageOwner);
      };
    },
    // Opens a body from this device, or downloads it from Gmail; a failed read can be tried again.
    // Windows opening the same message share one read.
    readMessage,
    // Waiting body reads of these messages start in this order, after unranked loads; a reader
    // ranks again as what it shows changes. The returned function ends this ranking.
    rankBodies: (ids: readonly string[]) => {
      const ranks = new Map(ids.map((id, index) => [id, index]));
      bodyRanks = ranks;
      return () => {
        if (bodyRanks === ranks) {
          bodyRanks = new Map();
        }
      };
    },
    messageAttachments: attachments.messageAttachments,
    downloadAttachment: attachments.downloadAttachment,
    cancelAttachment: attachments.cancelAttachment,
    presentAttachment: attachments.presentAttachment,
    saveAttachmentCopy: attachments.saveAttachmentCopy,
    saveAttachmentToDownloads: attachments.saveAttachmentToDownloads,
    holdAttachmentFile: attachments.holdAttachmentFile,
    // How often another message can have replaced this one while it was open, as when a Microsoft
    // draft is sent. Its files are then no longer those listed before.
    replacements: (id: string) => replacements.get(id) ?? 0,
    // Whether the provider keeps the Message-ID a sent message carries, which then finds its copy in
    // Sent: Microsoft does, and Gmail assigns its own.
    keepsMessageIds: provider === 'microsoft-graph',
    // Sends one message from this mailbox's open generation. A mailbox not open yet reaches no
    // provider, so the message waits.
    send: (message: OutgoingSend): Promise<SendOutcome> =>
      handOff(
        (scope) => providerReader.send(message, scope),
        (reply) =>
          decodeResponse(reply).pipe(
            Effect.map(sendStatus),
            // A reply that cannot be read may follow acceptance.
            Effect.orElseSucceed((): SendOutcome => ({ kind: 'unknown' })),
          ),
      ),
    // Keeps a Microsoft message too large for one Graph request as an Outlook draft with its files,
    // which `send` then sends. Resolves the draft's ID, or why the message waits or failed.
    prepare: async (
      message: OutgoingSend,
      files: readonly DraftFile[],
    ): Promise<Prepared> => {
      const messageId = messageIdOf(message.segments);
      const { prepare } = providerReader;
      if (prepare === undefined || messageId === undefined) {
        return { kind: 'failed', problem: 'refused' };
      }
      const outcome = await handOff(
        (scope) =>
          prepare({ segments: message.segments, messageId, files }, scope),
        (reply) =>
          decodeResponse(reply).pipe(
            Effect.map((answer): Prepared => {
              if (answer.status < 200 || answer.status >= 300) {
                return notPrepared(sendStatus(answer));
              }
              return Option.match(decodeDraft(answer.body), {
                onNone: () => notPrepared({ kind: 'unknown' }),
                onSome: ({ id }) => ({ kind: 'prepared', draft: id }),
              });
            }),
            Effect.orElseSucceed(() => notPrepared({ kind: 'unknown' })),
          ),
      );
      return outcome.kind === 'prepared' ? outcome : notPrepared(outcome);
    },
    discardPrepared: async (messageId: string): Promise<boolean> => {
      const scope = opened;
      const { discard } = providerReader;
      if (discard === undefined || scope === undefined || forgotten) {
        return false;
      }
      return runLogged(
        Effect.tryPromise({
          try: () => discard(messageId, scope),
          catch: sendRejection,
        }).pipe(
          Effect.flatMap(decodeResponse),
          Effect.map(({ status }) => status === 204),
          Effect.orElseSucceed(() => false),
        ),
      );
    },
    // Looks for a message whose handoff had no answer in this mailbox's Sent messages: Gmail's by
    // its MIME boundary, Microsoft's by its Message-ID. Resolves sent, unknown when the provider
    // cannot establish it, or undefined when the open mailbox was not looked at, as when it closed
    // or changed meanwhile.
    findSent: (boundary: string, messageId?: string) => {
      const scope = opened;
      if (scope === undefined || forgotten) {
        return Promise.resolve(undefined);
      }
      const reading = owner;
      return runLogged(
        providerReader.sentCopy(scope, { boundary, messageId }).pipe(
          Effect.catchTags({
            // A lock, revocation or refused grant found here recovers the Inbox as a search does.
            SyncFailure: (failure) =>
              searchFailed(failure, reading).pipe(
                Effect.map((page) =>
                  page === undefined
                    ? undefined
                    : ({ kind: 'unknown' } satisfies SendOutcome),
                ),
              ),
            GmailNotFound: () =>
              Effect.succeed<SendOutcome | undefined>({ kind: 'unknown' }),
            GmailInvalidPage: () =>
              Effect.succeed<SendOutcome | undefined>({ kind: 'unknown' }),
          }),
        ),
      );
    },
    // Holds a Gmail message from anywhere in the mailbox for the reader, as a search result is
    // held. Resolves whether Gmail has it, or undefined when it was not looked at, as when the
    // mailbox is Microsoft's or closed or changed meanwhile. It waits for a synchronization, so
    // a deletion that synchronization applies cannot be undone by an older answer.
    findMessage: (id: string) => {
      const scope = opened;
      const mailbox = shown?.scope;
      const reading = owner;
      const lookUp = providerReader.message;
      if (scope === undefined || forgotten || lookUp === undefined) {
        return Promise.resolve(undefined);
      }
      return runLogged(
        foreground
          .withPermit(
            readResults((since) =>
              lookUp(scope, id).pipe(
                Effect.map((message) => {
                  if (!stillShows(mailbox, reading)) {
                    return undefined;
                  }
                  if (message !== undefined) {
                    hold(message, since);
                    publish(render());
                  }
                  return message !== undefined;
                }),
              ),
            ),
          )
          .pipe(
            Effect.catchTags({
              SyncFailure: (failure) =>
                searchFailed(failure, reading).pipe(Effect.as(undefined)),
              GmailInvalidPage: () => Effect.void,
            }),
          ),
      );
    },
    // Holds the rest of a message's Thread from its provider for the reader, as search results are
    // held, so `threadMessages` lists the whole Thread. Resolves whether the provider's Thread was
    // read `complete` or `incomplete`, or undefined when it was not read: the message is not held
    // here or has no Thread identity, the provider has no such Thread, or the mailbox closed or
    // changed meanwhile. It waits for a synchronization, as `findMessage` does.
    findThread: (id: string) => {
      const scope = opened;
      const mailbox = shown?.scope;
      const reading = owner;
      const message = threadMessages(state, id).find((each) => each.id === id);
      if (scope === undefined || forgotten || !message?.threadId) {
        return Promise.resolve(undefined);
      }
      return runLogged(
        holdProviderThread(scope, reading, {
          mailbox,
          id,
          threadId: message.threadId,
          side: threadSide(message),
        }).pipe(
          Effect.map((read) =>
            Option.match(read ?? Option.none(), {
              onNone: () => undefined,
              onSome: ({ complete }) =>
                complete ? ('complete' as const) : ('incomplete' as const),
            }),
          ),
          Effect.catchTags({
            SyncFailure: (failure) =>
              searchFailed(failure, reading).pipe(Effect.as(undefined)),
            GmailInvalidPage: () => Effect.undefined,
          }),
        ),
      );
    },
    // Reads a pinned Thread none of whose messages this device saved from its provider, as
    // `findThread` does, so `savedThreadMail` lists the messages it holds. Resolves `read` once the
    // provider answered, also when it has no such Thread, `failed` when it could not be read, or
    // undefined when the mailbox closed or changed meanwhile.
    readPinnedThread: (
      thread: string,
    ): Promise<'read' | 'failed' | undefined> => {
      const scope = opened;
      const mailbox = shown?.scope;
      const reading = owner;
      if (scope === undefined || forgotten) {
        return Promise.resolve(undefined);
      }
      const answered = (answer: 'read' | 'failed') =>
        owner === reading && state.kind === 'ready' ? answer : undefined;
      return runLogged(
        holdProviderThread(scope, reading, {
          mailbox,
          threadId: thread,
          answered: (read) => {
            // Only a complete answer can confirm that an omitted reply is gone.
            const ids = new Set(
              read?.complete === false ? pinnedReads.get(thread) : undefined,
            );
            for (const { id } of read?.messages ?? []) {
              ids.add(id);
            }
            pinnedReads.set(thread, [...ids]);
          },
        }).pipe(
          Effect.map(() => answered('read')),
          Effect.catchTags({
            SyncFailure: (failure) =>
              searchFailed(failure, reading).pipe(
                Effect.map(() => answered('failed')),
              ),
            GmailInvalidPage: () => Effect.sync(() => answered('failed')),
          }),
        ),
      );
    },
    recordResponse: (
      revision: AnsweredRevision,
      response: InvitationResponse | undefined,
    ) => runLogged(persistence.withPermit(recordResponse(revision, response))),
    // How many messages in the Inbox the list with Mailing List Identity `identity` sent in the 30
    // days before `now`, in milliseconds since the epoch; undefined unless the Inbox listing covers
    // that period and is current: a synchronization under way or failed may have missed newer mail.
    listCount: (identity: string, now: number) =>
      state.kind === 'ready' &&
      state.sync === 'current' &&
      // A Microsoft listing counts once a delta round completed with a full Inbox listing, and
      // while no refill is pending.
      (shown?.document?.checkpoint.kind === 'current' ||
        (shown?.document?.checkpoint.kind === 'graph-current' &&
          shown.document.checkpoint.lists === true &&
          shown.document.checkpoint.refillUntil === undefined))
        ? listCount(shown.document.messages, state.messages, {
            identity,
            now,
            // Fewer than its newest messages: the listing holds the whole Inbox.
            whole: shown.document.messages.length < cacheLimit,
          })
        : undefined,
    // An opened message's body and headers, which Reply, Reply All and Forward start from;
    // undefined until both are read.
    responseSource: (id: string) => {
      const document = documents.get(id);
      return readable(id) && document?.headers !== undefined
        ? document
        : undefined;
    },
    // The listed messages whose bodies open from this device without Gmail; undefined when unknown.
    savedBodies: (ids: readonly string[]) => runLogged(savedBodies(ids)),
    // The listed messages whose saved body contains every one of `words`, already folded;
    // undefined when unknown.
    searchBodies: (ids: readonly string[], words: readonly string[]) =>
      runLogged(searchBodies(ids, words)),
    // The latest saved Sent message to exactly this address, without asking the provider; undefined
    // when the Inbox has no saved mail to read, or closed or changed meanwhile.
    latestSentTo: (address: string): Promise<LatestSent | undefined> =>
      runLogged(
        fromSaved(savedSent, latestSentTo(address), 'The latest Sent message'),
      ),
    // Every saved message of these Threads, and of those `readPinnedThread` read with none saved
    // the messages it holds, without asking the provider; undefined when the Inbox has no saved mail
    // to read, or closed or changed meanwhile. Each message is the store's own, so it opens and its
    // actions apply.
    savedThreadMail: (
      threads: readonly string[],
    ): Promise<ThreadMail<GmailMessage> | undefined> =>
      runLogged(
        readResults((since) =>
          fromSaved(
            (document) => savedThreads(document, new Set(threads)),
            threadMail,
            'Thread mail',
          ).pipe(
            Effect.map((answer) => {
              if (answer?.kind !== 'read') {
                return answer;
              }
              // A Thread with saved mail lists it from then on, never again what a read held.
              for (const message of answer.messages) {
                pinnedReads.delete(pinnedThread(message));
              }
              return {
                ...answer,
                messages: ownSaved(
                  withHeldThreads(
                    answer.messages,
                    [...new Set(threads)].flatMap((thread) =>
                      (pinnedReads.get(thread) ?? []).flatMap((id) => {
                        const message = found.get(id)?.message;
                        return message === undefined ? [] : [message];
                      }),
                    ),
                  ),
                  since,
                ),
              };
            }),
          ),
        ),
      ),
    // Searches this mailbox at its provider; undefined when the Inbox closed or changed meanwhile.
    searchGmail: (query: string, pageToken?: string) =>
      runLogged(searchGmail(query, pageToken)),
    // Reads this mailbox's Out of Office from its provider, as a search does. Undefined when it was
    // not read, as when the provider offers none, or the Inbox closed or changed meanwhile.
    outOfOffice: (): Promise<OutOfOfficeRead | undefined> => {
      const { vacation, automaticReplies } = providerReader;
      return vacation === undefined
        ? readSetting(
            automaticReplies &&
              ((scope) =>
                automaticReplies(scope).pipe(
                  Effect.map((replies) => ({
                    kind: 'found' as const,
                    automaticReplies: replies,
                  })),
                )),
            'Out of Office could not be read:',
          )
        : readSetting(
            (scope) =>
              vacation(scope).pipe(
                Effect.map((settings) => ({
                  kind: 'found' as const,
                  vacation: settings,
                })),
              ),
            'Out of Office could not be read:',
            false,
          );
    },
    // Reads a Microsoft mailbox's Outlook category list, as Out of Office is read. Undefined when
    // it was not read, as for a mailbox of another provider.
    outlookCategories: (): Promise<OutlookCategoriesRead | undefined> => {
      const read = providerReader.outlookCategories;
      return readSetting(
        read &&
          ((scope) =>
            read(scope).pipe(
              Effect.map((categories) => ({
                kind: 'found' as const,
                categories,
              })),
            )),
        'Outlook categories could not be read:',
      );
    },
    // Saves `change` to this mailbox's Out of Office at its provider, as a read does. Undefined when
    // it was not saved, as when the provider offers no save of that change, or the Inbox closed or
    // changed meanwhile.
    saveOutOfOffice: (
      change: OutOfOfficeChange,
    ): Promise<OutOfOfficeSave | undefined> => {
      const scope = opened;
      const reading = owner;
      const current = () => owner === reading && state.kind === 'ready';
      const { saveVacation, saveAutomaticReplies } = providerReader;
      const saving:
        | ((
            mailbox: MailboxScope,
          ) => Effect.Effect<
            Option.Option<OutOfOfficeSave>,
            SyncFailure | GmailMissingScope | GmailNotFound | GmailInvalidPage
          >)
        | undefined =
        'vacation' in change
          ? saveVacation &&
            ((mailbox: MailboxScope) =>
              saveVacation(mailbox, change.vacation, current).pipe(
                Effect.map(
                  Option.map((vacation): OutOfOfficeSave => ({
                    kind: 'saved',
                    vacation,
                  })),
                ),
              ))
          : saveAutomaticReplies &&
            ((mailbox: MailboxScope) =>
              saveAutomaticReplies(
                mailbox,
                change.automaticReplies,
                current,
              ).pipe(
                Effect.map(
                  Option.map((automaticReplies): OutOfOfficeSave => ({
                    kind: 'saved',
                    automaticReplies,
                  })),
                ),
              ));
      if (
        scope === undefined ||
        state.kind !== 'ready' ||
        saving === undefined
      ) {
        return Promise.resolve(undefined);
      }
      return runLogged(
        vacationSaves.withPermit(saving(scope)).pipe(
          Effect.map(
            Option.getOrElse((): OutOfOfficeSave | undefined =>
              searchUnavailable('failed'),
            ),
          ),
          Effect.catchTags({
            // Microsoft's 403 asks for MailboxSettings.ReadWrite, not for mail again, as a read's
            // does.
            SyncFailure: (failure) =>
              'automaticReplies' in change &&
              failure.kind === 'authentication' &&
              failure.cause === 403
                ? Effect.succeed<OutOfOfficeSave>({
                    kind: 'unavailable',
                    reason: 'permission',
                  })
                : searchFailed(
                    failure,
                    reading,
                    'Out of Office could not be saved:',
                  ),
            GmailMissingScope: () =>
              Effect.succeed<OutOfOfficeSave>({
                kind: 'unavailable',
                reason: 'permission',
              }),
            GmailNotFound: () => Effect.succeed(searchUnavailable('failed')),
            GmailInvalidPage: () => Effect.succeed(searchUnavailable('failed')),
          }),
          Effect.map((result) => (current() ? result : undefined)),
        ),
      );
    },
    // Sends `change` to a Microsoft mailbox's Outlook category list, as an Out of Office save does.
    // Undefined when it was not sent, as for a mailbox of another provider, or when the Inbox closed
    // or changed meanwhile.
    changeOutlookCategory: (
      change: GraphCategoryChange,
    ): Promise<OutlookCategoryChangeResult | undefined> => {
      const scope = opened;
      const reading = owner;
      const current = () => owner === reading && state.kind === 'ready';
      const changing = providerReader.changeOutlookCategory;
      if (
        scope === undefined ||
        state.kind !== 'ready' ||
        changing === undefined
      ) {
        return Promise.resolve(undefined);
      }
      return runLogged(
        categoryChanges.withPermit(changing(scope, change, current)).pipe(
          Effect.map(
            Option.getOrElse((): OutlookCategoryChangeResult | undefined =>
              searchUnavailable('failed'),
            ),
          ),
          Effect.catchTag('SyncFailure', (failure) =>
            // Microsoft's 403 asks for MailboxSettings.ReadWrite, not for mail again.
            failure.kind === 'authentication' && failure.cause === 403
              ? Effect.succeed<OutlookCategoryChangeResult>({
                  kind: 'unavailable',
                  reason: 'permission',
                })
              : searchFailed(
                  failure,
                  reading,
                  'An Outlook category could not be changed:',
                ),
          ),
          Effect.map((result) => (current() ? result : undefined)),
        ),
      );
    },
    // Loads an opened message's Remote Message Content: from the Authorized Remote Content Cache,
    // and with `network` also through the isolated native fetch, which only an authorized
    // presentation asks for. Six requests run per message and twelve account-wide; the readers
    // are presented again once the requested sources settle.
    loadRemoteImages: remoteContent.load,
    // Drops a message's loaded Remote Message Content from memory and presents it again, as when
    // its policy becomes Never; cached bytes stay until eviction or Clear Remote Content.
    forgetRemoteImages: (id: string) => {
      remoteContent.forget(id);
      presentWaiting();
      shared.released(imageOwner);
    },
    // A failed rich view discards its document immediately and returns its image reservation.
    discardRichMessage: (
      id: string,
      expected: MessagePresentation,
      reader?: symbol,
    ) => {
      if (reader !== undefined) {
        const current = viewBodies.get(reader);
        if (
          viewReaders.get(reader) === id &&
          current?.kind === 'ready' &&
          current.presentation === expected
        ) {
          // Its remote requests end with the rich view; nothing it loads could be shown.
          imageReservations.delete(reader);
          limitedReaders.delete(reader);
          viewBodies.set(reader, {
            kind: 'ready',
            presentation: readableOnly(expected),
          });
          remoteContent.discard(id, reader);
          presentLimited();
          notify(state);
          shared.released(imageOwner);
        }
        return;
      }
      const current = bodies.get(id);
      if (current?.kind === 'ready' && current.presentation === expected) {
        imageReservations.delete(id);
        limitedReaders.delete(id);
        const fallback = {
          kind: 'ready',
          presentation: readableOnly(expected),
        } as const;
        bodies.set(id, fallback);
        remoteContent.discard(id, id);
        presentLimited();
        setBody(id, fallback);
        shared.released(imageOwner);
      }
    },
  };
}

export type GmailInbox = ReturnType<typeof createInboxStore>;
