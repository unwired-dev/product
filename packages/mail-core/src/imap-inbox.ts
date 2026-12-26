import * as Arr from 'effect/Array';
import * as Clock from 'effect/Clock';
import * as DateTime from 'effect/DateTime';
import * as Deferred from 'effect/Deferred';
import * as Duration from 'effect/Duration';
import * as Effect from 'effect/Effect';
import * as Base64 from 'effect/encoding/Base64';
import * as Latch from 'effect/Latch';
import * as Option from 'effect/Option';
import * as Pull from 'effect/Pull';
import * as Random from 'effect/Random';
import * as Result from 'effect/Result';
import * as Schedule from 'effect/Schedule';
import * as Schema from 'effect/Schema';
import * as Semaphore from 'effect/Semaphore';
import * as Struct from 'effect/Struct';

import type { AttachmentFailure } from './attachment-downloads.ts';
import type { DeliveryProblem } from './draft-model.ts';
import type {
  Envelope,
  FolderCache,
  FolderRead,
  ImapAction,
  ImapCapabilities,
  ImapDocument,
  ImapFolder,
  ImapFolderHistory,
  ImapMessage,
  ImapPending,
  ImapRelocation,
} from './imap-model.ts';
import type {
  HistoryProgress,
  HistoryWrite,
  NativeGmailMailbox,
  OutgoingSend,
  SendOutcome,
} from './inbox-store.ts';
import type { InvitationResponse } from './invitation-record.ts';
import type {
  BodyDocument,
  GmailPart,
  MessagePresentation,
} from './message-body.ts';
import type { ChosenFolders } from './registration-snapshot.ts';
import type { NativeRemoteContentCache } from './remote-content-loader.ts';
import type { SavedMail } from './saved-mail.ts';
import type { LatestSent } from './sent-history.ts';
import type { ThreadMail } from './thread-mail.ts';

import {
  createAttachmentDownloads,
  sameAttachment,
} from './attachment-downloads.ts';
import {
  decodeDiagnostic,
  rejectionCode,
  rejectionDiagnostic,
  runLogged,
} from './diagnostics.ts';
import { segmentName } from './gmail-history.ts';
import { sanitizeHtml } from './html-sanitizer.ts';
import {
  imapOwnFolder,
  imapRoleFolder,
  searchedFolders,
  withChosenRoles,
} from './imap-actions.ts';
import {
  applyHistoryRead,
  historyBodies,
  historyProgress,
  historyRequest,
  nextHistoryFolder,
  historySegmentNames,
  pageSegments,
  searchedHistory,
  withBodies,
  withoutLeftBodies,
} from './imap-history.ts';
import {
  applyFolderRead,
  arrivedMessages,
  cachedFolders,
  decodeBodyCommit,
  decodeCache,
  decodeCapabilities,
  decodeCommit,
  decodeDocument,
  decodeEnvelopes,
  decodeFlags,
  decodeHistoryRead,
  decodeHeaders,
  decodeIdle,
  decodeListedFolders,
  decodeReceipt,
  decodeSelected,
  decodeRaw,
  decodeSearch,
  decodeSegment,
  decodeSelection,
  decodeSession,
  encodeDocument,
  encodeSegment,
  folderListing,
  idleOutcome,
  inboxFolder,
  listedMessage,
  messageId,
  newestFirst,
  ofOtherGeneration,
  revisions,
  window,
  withFlag,
  withoutRecipients,
} from './imap-model.ts';
import {
  createBodyLoads,
  downloadFailure,
  foregroundPermit,
  listCount,
  reportArrivals,
  sendRejection,
} from './inbox-store.ts';
import { inlineImageLimits } from './inline-images.ts';
import { withResponse } from './invitation-record.ts';
import { pageSize, sameMailbox } from './mailbox-document.ts';
import { fieldDay } from './mailbox-matching.ts';
import { SyncFailure } from './mailbox-read.ts';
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
  singleReadablePart,
} from './message-body.ts';
import { readableOnly } from './message-presentation.ts';
import { parseMime } from './mime.ts';
import { withoutBcc } from './outgoing-message.ts';
import {
  createRemoteContentLoader,
  shownRemote,
} from './remote-content-loader.ts';
import { savedBodyTexts } from './saved-body-search.ts';
import { answerFromSaved } from './saved-mail.ts';
import { latestSentTo, savedImapSent } from './sent-history.ts';
import {
  including,
  savedImapThread,
  savedImapThreads,
  threadMail,
} from './thread-mail.ts';

export { applyFolderRead, inboxFolder } from './imap-model.ts';
export type {
  ImapAction,
  ImapCapabilities,
  ImapFolder,
  ImapMessage,
} from './imap-model.ts';

// The native Registration module's IMAP operations for one Standards-Based Mailbox Connection.
// Native code logs in with the connection's password and keeps the cache encrypted; this module
// chooses what to read and owns the cached document. Messages are read without setting \Seen.
export interface NativeImapMailbox
  // The connection's encrypted cache, Authorized Remote Content Cache and Downloaded Attachments,
  // as for Gmail.
  extends
    Pick<
      NativeGmailMailbox,
      | 'openMailbox'
      | 'openCachedMailbox'
      | 'commitMailbox'
      | 'openMailboxSegment'
      | 'openMessageBody'
      | 'commitMessageBody'
      | 'listMessageBodies'
      | 'readMessageBodies'
      | 'retainMessageBodies'
      | 'saveAttachment'
      | 'discardAttachment'
      | 'presentAttachment'
    >,
    NativeRemoteContentCache {
  // Logs in and resolves `{ session }`, an opaque handle to one authenticated session for this
  // connection generation. Native code runs one command at a time on it and closes it when the
  // generation changes or it stays unused; at most four are open per connection.
  readonly imapOpen: (
    mailbox: Readonly<{ address: string; generation: string }>,
  ) => Promise<unknown>;
  // Resolves `{ capabilities }`, the server's advertised capability names.
  readonly imapCapabilities: (
    mailbox: Readonly<{ address: string; generation: string }>,
    session: Readonly<{ session: string }>,
  ) => Promise<unknown>;
  // Resolves `{ folders: [{ name, attributes, delimiter? }], skippable? }`, every folder the server
  // lists and the LIST patterns of other users' and shared namespaces it may have skipped.
  readonly imapListFolders: (
    mailbox: Readonly<{ address: string; generation: string }>,
    session: Readonly<{ session: string }>,
  ) => Promise<unknown>;
  // Ends the session; a command still in flight rejects at once with `mailbox-invalidated`. An
  // unknown or closed session is ignored.
  readonly imapClose: (
    mailbox: Readonly<{ address: string; generation: string }>,
    session: Readonly<{ session: string }>,
  ) => Promise<unknown>;
  // Examines `folder` for the session's reads that follow and resolves its
  // `{ uidValidity, uidNext, messages }`; a folder without UIDVALIDITY rejects with `imap-changed`.
  readonly imapExamine: (
    mailbox: Readonly<{ address: string; generation: string }>,
    request: Readonly<{ session: string; folder: string }>,
  ) => Promise<unknown>;
  // Resolves `{ messages }`, the envelopes of the examined folder's messages that exactly one of
  // `uids` (at most 200), `from` (`UID from:*`, which always names the newest message) or the
  // `newest` of its `total` messages (at most 200) names.
  readonly imapEnvelopes: (
    mailbox: Readonly<{ address: string; generation: string }>,
    request: Readonly<
      { session: string } & (
        | { uids: readonly number[] }
        | { from: number }
        | { newest: number; total: number }
      )
    >,
  ) => Promise<unknown>;
  // Resolves `{ flags: [{ uid, flags }] }` for each of at most 200 `uids` still in the selected
  // or examined folder.
  readonly imapFlags: (
    mailbox: Readonly<{ address: string; generation: string }>,
    request: Readonly<{ session: string; uids: readonly number[] }>,
  ) => Promise<unknown>;
  // Resolves the folder's `{ uidValidity, uidNext, total, messages, below, present }`: up to `limit`
  // of the newest messages with UIDs from `above` up to, not including, `below` (UIDNEXT when
  // absent), the cursor to read the rest below, and which `known` UIDs remain. Each read examines
  // the folder and searches bounded UID ranges; `imap-missing` when the folder is gone.
  readonly imapHistory: (
    mailbox: Readonly<{ address: string; generation: string }>,
    request: Readonly<{
      folder: string;
      above: number;
      below?: number;
      limit: number;
      known: readonly number[];
    }>,
  ) => Promise<unknown>;
  // Resolves `{ data }`, the raw message as standard base64; rejects with `imap-changed` when the
  // folder's UIDVALIDITY no longer matches.
  readonly imapMessage: (
    mailbox: Readonly<{
      address: string;
      generation: string;
      signal?: Readonly<AbortSignal>;
    }>,
    message: Readonly<{ folder: string; uidValidity: number; uid: number }>,
  ) => Promise<unknown>;
  // Resolves `{ messages: [{ uid, headers: [{ name, value }] }] }`: the Content-Type and
  // Content-Disposition fields of each message still present, without reading any body. Rejects
  // with `imap-changed` when the folder's UIDVALIDITY no longer matches.
  readonly imapHeaders: (
    mailbox: Readonly<{ address: string; generation: string }>,
    request: Readonly<{
      folder: string;
      uidValidity: number;
      uids: readonly number[];
    }>,
  ) => Promise<unknown>;
  // Selects `folder` read-write for the session's changes that follow and resolves its
  // `{ uidValidity }`. Rejects with `imap-missing` when the server does not select it,
  // `imap-changed` without UIDVALIDITY and `imap-unsupported` for a read-only selection.
  readonly imapSelect: (
    mailbox: Readonly<{ address: string; generation: string }>,
    request: Readonly<{ session: string; folder: string }>,
  ) => Promise<unknown>;
  // Each change sends one command for message `uid` of the selected folder and rejects with
  // `imap-rejected` when the server refuses it, `imap-unsupported` when the server lacks the
  // command and `imap-interrupted` when the server may have applied it.
  // Sets or clears one flag; resolves `{}`.
  readonly imapStore: (
    mailbox: Readonly<{ address: string; generation: string }>,
    request: Readonly<{
      session: string;
      uid: number;
      flag: 'seen' | 'flagged' | 'deleted';
      set: boolean;
    }>,
  ) => Promise<unknown>;
  // MOVE and COPY resolve `{ uidValidity, uid }` where COPYUID says the message went, or `{}`
  // without a receipt.
  readonly imapMove: (
    mailbox: Readonly<{ address: string; generation: string }>,
    request: Readonly<{ session: string; uid: number; destination: string }>,
  ) => Promise<unknown>;
  readonly imapCopy: (
    mailbox: Readonly<{ address: string; generation: string }>,
    request: Readonly<{ session: string; uid: number; destination: string }>,
  ) => Promise<unknown>;
  // UID EXPUNGE of this message alone; resolves `{}`.
  readonly imapExpunge: (
    mailbox: Readonly<{ address: string; generation: string }>,
    request: Readonly<{ session: string; uid: number }>,
  ) => Promise<unknown>;
  // Examines the `folder` in the open `session` and searches its text for `query`, unless empty, and
  // by each of its `fields`, or its Message-ID headers for a Sent copy's `messageId`. Resolves
  // `{ uidValidity, uids, total }`:
  // the `newest` matching UIDs, newest first, and how many matched. Rejects with `imap-missing` for
  // a folder the server no longer selects, `imap-changed` for one without UIDVALIDITY and
  // `imap-unsupported` for a query in a charset the server cannot search.
  readonly imapSearch: (
    mailbox: Readonly<{ address: string; generation: string }>,
    request: Readonly<
      { session: string; folder: string; newest: number } & (
        | {
            query: string;
            fields?: readonly ImapSearchField[];
            messageId?: never;
          }
        | { messageId: string; query?: never }
      )
    >,
  ) => Promise<unknown>;
  // Waits in IDLE on the folder until the server sends an event or `seconds` pass. Resolves
  // `{ events }`, the kinds of event sent before the wait ended (`exists`, `expunge`, `vanished`,
  // `recent`, `flags`, `fetch`, `alert`, `capability` or `bye`), empty when the folder stayed quiet.
  readonly imapIdle: (
    mailbox: Readonly<{ address: string; generation: string }>,
    request: Readonly<{ session: string; folder: string; seconds: number }>,
  ) => Promise<unknown>;
  // Submits the message as given through the connection's SMTP server to `recipients`. Resolves
  // once SMTP accepted it; rejects with `delivery-unknown` when it may have.
  readonly imapSend: (
    message: Readonly<{
      segments: OutgoingSend['segments'];
      recipients: readonly string[];
    }>,
    mailbox: Readonly<{ address: string; generation: string }>,
  ) => Promise<unknown>;
  // Appends the message, read, to the Sent `folder` in the open `session`.
  readonly imapAppend: (
    mailbox: Readonly<{ address: string; generation: string }>,
    request: Readonly<{
      session: string;
      folder: string;
      segments: OutgoingSend['segments'];
    }>,
  ) => Promise<unknown>;
}

// 'authentication' needs the password again; 'retry' may succeed on a later synchronization.
type Sync = 'syncing' | 'current' | 'authentication' | 'retry';

export type ImapFolderView =
  | { readonly kind: 'loading' | 'failed' }
  | {
      readonly kind: 'ready';
      readonly messages: readonly ImapMessage[];
      readonly status: Sync;
      // Listed only for a saved search under way, so ordinary lists leave them out.
      readonly searchOnly?: readonly string[];
    };

// The latest organizing outcome: shown at once, or refused by the server.
export type ImapNotice = Readonly<{
  kind: 'done' | 'rejected' | 'blocked';
  action: ImapAction;
  // The message as shown when the change was made.
  message: ImapMessage;
  // Every message of a change made to several at once, in the order given; `message` is the
  // first.
  batch?: readonly ImapMessage[];
  // The change is itself an Undo, which offers none.
  undoing?: true;
  // Undo reverses the change, at once or after the move under way ends.
  undoable?: true;
}>;

export type ImapInboxState =
  | { readonly kind: 'loading' | 'locked' | 'failed' }
  | {
      readonly kind: 'ready';
      readonly address: string;
      // The Inbox folder's messages, newest first, with changes not yet applied by the server.
      readonly messages: readonly ImapMessage[];
      // Inbox messages listed only for a saved search under way, so ordinary lists leave them out.
      readonly searchOnly?: readonly string[];
      // Online search results the reader can open, kept in memory only until the Inbox closes.
      readonly found?: readonly ImapMessage[];
      readonly status: Sync;
      // When the Inbox folder's last completed read began, as an ISO instant; absent before one.
      readonly synchronizedAt?: string;
      readonly folders: readonly ImapFolder[];
      // The Spam and Trash folders the server itself marks, which chosen folders never replace.
      readonly marked: ChosenFolders;
      // What the server advertised at its last listing; unknown before one was read.
      readonly capabilities: ImapCapabilities | undefined;
      // Changes saved on this device that the server has not applied yet.
      readonly pending: number;
      readonly blocked: string | undefined;
      readonly notice?: ImapNotice;
      // Messages with unfinished changes, including Undo until its destination is read again.
      readonly organizing?: readonly string[];
      // The ID each message a verified move gave a new UID was first shown with, so its row stays
      // the same row when an Undo moves it back.
      readonly originalIds?: ReadonlyMap<string, string>;
      // Whether Undo can still reverse the notice's move.
      readonly undo: boolean;
      // Historical Metadata Backfill of every folder; absent until it starts.
      readonly history?: HistoryProgress;
      // The Invitation Responses this mailbox sent, newest first.
      readonly responses?: readonly InvitationResponse[];
      // Marks an IMAP Inbox among other providers'.
      readonly imap: true;
    };

// One online search of this connection: each searched folder's newest matches, and whether some
// folders or older matches were left out.
export type ImapSearchPage =
  | Readonly<{
      kind: 'found';
      messages: readonly ImapMessage[];
      limited: boolean;
    }>
  | Readonly<{
      kind: 'unavailable';
      reason: 'offline' | 'authentication' | 'failed';
    }>;

/**
 * Retires unavailable folder choices after a ready listing, preserving them
 * while it is unresolved.
 *
 * @example
 *   imapFolderName(undefined, 'Archive'); // 'Archive'
 *
 * @param {ImapInboxState | undefined} state - The subscribed Inbox state, or no
 *   IMAP connection.
 * @param {string} requested - The folder this window chose.
 * @returns {string} The admitted folder name, or Inbox when the listing rejects
 *   it.
 */
export const imapFolderName = (
  state: ImapInboxState | undefined,
  requested: string,
) =>
  state?.kind === 'ready' &&
  !state.folders.some(
    ({ name, selectable }) => selectable && name === requested,
  )
    ? inboxFolder
    : requested;

/**
 * Reports refresh failure even when cached rows remain readable.
 *
 * @example
 *   imapFolderFailed({ kind: 'ready', messages: [], status: 'retry' }); // true
 *
 * @param {ImapFolderView | undefined} view - The subscribed view of the chosen
 *   folder.
 * @returns {boolean} Whether the folder needs a synchronization failure notice.
 */
export const imapFolderFailed = (view: ImapFolderView | undefined) =>
  view?.kind === 'failed' ||
  (view?.kind === 'ready' &&
    (view.status === 'retry' || view.status === 'authentication'));

export type ImapBodyState =
  | { readonly kind: 'loading' }
  | {
      readonly kind: 'ready';
      readonly presentation: MessagePresentation;
    }
  | {
      readonly kind: 'unavailable';
      readonly reason:
        | 'imap-download'
        | 'imap-authentication'
        | 'imap-missing'
        | 'too-large'
        | 'locked'
        | 'failed';
    };

class ImapFailure extends Schema.TaggedError<
  ImapFailure,
  { readonly brand: unique symbol }
>()('ImapFailure', {
  kind: Schema.Literals([
    'authentication',
    'retry',
    'locked',
    'conflict',
    'invalidated',
    'revoked',
    'changed',
    'missing',
    'rejected',
    'unsupported',
    'interrupted',
    'too-large',
    'failed',
  ]),
  cause: Schema.Defect(),
  // Logged instead of the cause; see rejectionDiagnostic.
  diagnostic: Schema.String,
}) {}

const failureKinds: Readonly<Record<string, ImapFailure['kind']>> = {
  'gmail-unavailable': 'authentication',
  'imap-refused': 'authentication',
  locked: 'locked',
  conflict: 'conflict',
  'mailbox-invalidated': 'invalidated',
  'mailbox-revoked': 'revoked',
  'imap-changed': 'changed',
  'imap-missing': 'missing',
  'imap-rejected': 'rejected',
  'imap-unsupported': 'unsupported',
  'imap-interrupted': 'interrupted',
  'too-large': 'too-large',
  'imap-insecure': 'retry',
  offline: 'retry',
  unavailable: 'retry',
};

// Letter case folded one character at a time, as Unicode case folding equates it: lowering,
// raising and lowering again reads a final sigma as any other and a capital sharp s as `ss`.
// Decomposed and stripped of combining marks, canonically equivalent spellings and a Turkish dotted
// capital I read alike; matching more keeps more folders, never fewer. Folding each character alone
// keeps every match it had; ASCII other than capitals is its own fold.
const folded = (text: string) => {
  const folds = new Map<string, string>();
  return text.replaceAll(/[A-Z]|[^\0-\u007F]/gu, (character) => {
    let fold = folds.get(character);
    if (fold === undefined) {
      fold = character
        .normalize('NFD')
        .toLowerCase()
        .toUpperCase()
        .toLowerCase()
        .normalize('NFD')
        .replaceAll(/\p{M}/gu, '');
      folds.set(character, fold);
    }
    return fold;
  });
};
// Whether a folded LIST pattern matches a folded folder name. IMAP's `*` and `%` match any run of
// characters, `%` only up to a hierarchy delimiter: matching `%` like `*` keeps more folders, never
// fewer. The text between wildcards is found leftmost and in order, so no part is retried.
const listMatches = (pattern: string, text: string) => {
  const [first = '', ...parts] = pattern.split(/[*%]/u);
  const last = parts.pop();
  if (last === undefined) {
    return text === first;
  }
  let at = first.length;
  for (const part of parts) {
    const found = text.indexOf(part, at);
    if (found === -1) {
      return false;
    }
    at = found + part.length;
  }
  return (
    text.startsWith(first) &&
    text.length - last.length >= at &&
    text.endsWith(last)
  );
};
// A search may compare each pattern character with each name character; past this many, a folder
// stays as one a skipped LIST would match.
const listMatchBudget = 2 ** 24;
const skippedMatcher = (skippable: readonly string[]) => {
  const patterns = skippable.map(folded);
  let budget = listMatchBudget;
  const retained = new Map<string, boolean>();
  return (name: string) => {
    let keep = retained.get(name);
    if (keep === undefined) {
      const text = folded(name);
      keep = patterns.some((pattern) => {
        budget -= (pattern.length + 1) * (text.length + 1);
        return budget < 0 || listMatches(pattern, text);
      });
      retained.set(name, keep);
    }
    return keep;
  };
};
// A removed mailbox can remain listed as a nonselectable parent. Only
// an omitted name can still belong to a skipped namespace.
const retainedFolders = (
  folders: readonly ImapFolder[],
  skippable: readonly string[],
) => {
  const listed = new Set(folders.map(({ name }) => name));
  const offered = new Set(
    folders.filter(({ selectable }) => selectable).map(({ name }) => name),
  );
  const skippedMatch = skippedMatcher(skippable);
  return (name: string) =>
    name === inboxFolder ||
    offered.has(name) ||
    (!listed.has(name) && skippedMatch(name));
};
const call = (operation: (signal: Readonly<AbortSignal>) => Promise<unknown>) =>
  Effect.tryPromise({
    try: operation,
    catch: (cause) => {
      const code = rejectionCode(cause);
      return new ImapFailure({
        kind:
          code !== undefined && Object.hasOwn(failureKinds, code)
            ? (failureKinds[code] ?? 'failed')
            : 'failed',
        cause,
        diagnostic: rejectionDiagnostic(cause),
      });
    },
  });
const decodeAccepted = Schema.decodeUnknownEffect(
  Schema.Struct({ accepted: Schema.Literal(true) }),
);
const decodeEmpty = Schema.decodeUnknownEffect(Schema.Struct({}));
const decodeStoredBodies = Schema.decodeUnknownEffect(
  Schema.Struct({
    stored: Schema.Array(Schema.String),
    excluded: Schema.Array(Schema.String),
  }),
);

// The UID after the newest of `messages`.
const uidAfter = (messages: ReadonlyArray<Readonly<{ uid: number }>>) =>
  messages.reduce((next, { uid }) => Math.max(next, uid + 1), 0);

const malformed = (error: Schema.SchemaError) =>
  new ImapFailure({
    kind: 'failed',
    cause: error,
    diagnostic: decodeDiagnostic(error),
  });

// A native reply decoded with `decode`; a reply that does not decode is a failure.
const decoded = <A>(
  run: () => Promise<unknown>,
  decode: (reply: unknown) => Effect.Effect<A, Schema.SchemaError>,
) =>
  call(run).pipe(
    Effect.flatMap((reply) => decode(reply).pipe(Effect.mapError(malformed))),
  );

// Refuses a change TypeScript decided not to send, or whose result is uncertain.
const refusal = (
  kind: 'changed' | 'missing' | 'unsupported' | 'interrupted' | 'rejected',
  diagnostic: string,
) => new ImapFailure({ kind, cause: kind, diagnostic });

type Scope = Readonly<{
  address: string;
  generation: string;
  owner?: string;
  lifetime: number;
}>;

// A query's field as the IMAP search key the server reads: FROM a sender, or SINCE or BEFORE a
// `YYYY-MM-DD` day received.
type ImapSearchField = Readonly<{
  field: 'from' | 'since' | 'before';
  value: string;
}>;

// One query word as an IMAP search key, `attachment` for `has:attachment`, which IMAP has no key
// for, or undefined for a word that stays text.
const imapKey = (word: string): ImapSearchField | 'attachment' | undefined => {
  const { field = '', value = '' } =
    /^(?<field>[a-z]+):(?<value>.+)$/iu.exec(word)?.groups ?? {};
  const name = field.toLowerCase();
  if (name === 'from') {
    return { field: 'from', value };
  }
  if (name === 'has' && value.toLowerCase() === 'attachment') {
    return 'attachment';
  }
  if (name !== 'after' && name !== 'before') {
    return undefined;
  }
  const day = fieldDay(value);
  const date =
    day === undefined ? '' : new Date(day * 86_400_000).toISOString();
  // IMAP dates hold the years 1900 to 2500 only.
  return date >= '1900' && date < '2501'
    ? { field: name === 'after' ? 'since' : 'before', value: date.slice(0, 10) }
    : undefined;
};

// The saved search's `from:`, `after:` and `before:` fields as IMAP search keys, and whether
// `has:attachment` keeps only matches the row marks with an attachment. The other words, unknown
// fields and dates that do not exist or IMAP cannot write stay the text, so they never widen the
// results.
const imapQuery = (query: string) => {
  const words = query.split(/\s+/u).filter(Boolean);
  const keys = words.map(imapKey);
  return {
    text: words.filter((_, index) => keys[index] === undefined).join(' '),
    fields: keys.filter((key) => key !== undefined && key !== 'attachment'),
    attachment: keys.includes('attachment'),
  };
};

// Folders one online search asks the server about and the newest matches it reads from each, and
// the longest single IDLE wait, inside the 29 minutes after which servers may drop an idle client.
const searchFolderLimit = 50;
const searchMatchLimit = 50;
const idleSeconds = 300;

const moves = (
  action: ImapAction,
): action is Extract<ImapAction, { destination: string }> =>
  'destination' in action;

// What native code stores for each flag change: \Seen for read state, \Flagged for the star.
const deleted = (flag: string) => flag.toLowerCase() === String.raw`\deleted`;

// The flag each read-state or star change stores.
const flagStores = {
  read: { flag: 'seen', set: true },
  unread: { flag: 'seen', set: false },
  star: { flag: 'flagged', set: true },
  unstar: { flag: 'flagged', set: false },
} as const;

const moveRole = ({ action, undoing }: ImapPending) => {
  const role = action.kind === 'spam' ? 'junk' : action.kind;
  return undoing !== true &&
    moves(action) &&
    (role === 'archive' || role === 'trash' || role === 'junk')
    ? ({ role, destination: action.destination } as const)
    : undefined;
};

// The server's answer to one change: decoded, or a refusal that repeating cannot change.
type Answer =
  | Readonly<{ outcome: 'stored' | 'absent' }>
  | Readonly<{ outcome: 'copied'; uidValidity: number; uid: number }>
  | Readonly<{ outcome: 'moved'; uidValidity?: number; uid?: number }>
  | Readonly<{ outcome: 'refused'; copyMissing?: boolean }>;
const refused = (kind: ImapFailure['kind']) =>
  kind === 'changed' ||
  kind === 'missing' ||
  kind === 'rejected' ||
  kind === 'unsupported';

const rejectCopy = (source: readonly string[], copyMissing = false) => {
  if (source.some(deleted)) {
    return Effect.fail(refusal('interrupted', 'Source deletion outstanding'));
  }
  return Effect.succeed({ outcome: 'refused', copyMissing } as const);
};

// Absence alone cannot prove a move: another client may have removed the source.
const applied = (answer: Answer) =>
  answer.outcome === 'stored' || answer.outcome === 'moved';

// Whether the message left its folder, or had left it before.
const leftFolder = (answer: Answer) =>
  answer.outcome === 'moved' || answer.outcome === 'absent';

// The folder an applied move delivered the message to.
const deliveredTo = (change: ImapPending, answer: Answer) =>
  moves(change.action) && applied(answer)
    ? change.action.destination
    : undefined;

// Where a move the server mapped to a new UID left the message, which Undo moves back, without whom
// Sent mail was addressed to.
const movedTo = (
  { action, message }: ImapPending,
  answer: Answer,
): ImapMessage | undefined =>
  answer.outcome === 'moved' &&
  answer.uid !== undefined &&
  answer.uidValidity !== undefined &&
  moves(action)
    ? {
        ...Struct.omit(message, ['recipients', 'sentAt']),
        id: messageId(action.destination, answer.uidValidity, answer.uid),
        folder: action.destination,
        uidValidity: answer.uidValidity,
        uid: answer.uid,
      }
    : undefined;

// Puts each receipt after the move that left its message where it starts, keeping their order
// otherwise. IMAP message IDs never recur, so each message's moves form one chain.
const followMoves = (receipts: readonly ImapRelocation[]) => {
  const before = new Map(receipts.map((receipt) => [receipt.to, receipt]));
  const ordered = new Set<ImapRelocation>();
  for (const receipt of receipts) {
    const chain: ImapRelocation[] = [];
    for (
      let at: ImapRelocation | undefined = receipt;
      at !== undefined && !ordered.has(at) && !chain.includes(at);
      at = before.get(at.from)
    ) {
      chain.push(at);
    }
    for (const link of Arr.reverse(chain)) {
      ordered.add(link);
    }
  }
  return [...ordered];
};

// The moves one connection's Inboxes in this process share, so a later move another Inbox made
// is handed to `relocated` only after the earlier move of its message. `relocated` is called once
// the server moved message `from`, Undo's moves included, with the ID it has now, or undefined
// when the server did not say its new UID; it resolves whether it kept that. One it did not keep
// is called again, in order, after an Inbox next opens, also after relaunch.
export const createImapReceipts = (
  relocated?: (from: string, to: string | undefined) => Promise<boolean>,
) => {
  // Applied moves `relocated` has not kept yet, oldest first.
  let held: readonly ImapRelocation[] = [];
  // Moves still waiting for the server's answer, which may come before the held ones.
  let answering = 0;
  // Set once the moves' owner left, after which none is kept.
  let retired = false;
  let handing = false;
  // A request that arrived while handing, which runs once it ends.
  let requested = false;
  // A rejection keeps the move for the next handing.
  const kept = async (
    keeps: NonNullable<typeof relocated>,
    { from, to }: ImapRelocation,
  ) => {
    try {
      return await keeps(from, to);
    } catch {
      return false;
    }
  };
  // Hands each held move to `relocated` in order, until one it does not keep or while a move
  // waits for its answer. The last Inbox's leaving empties `held`.
  const handHeld = async (
    keeps: NonNullable<typeof relocated>,
  ): Promise<void> => {
    const [head] = held;
    if (head !== undefined && answering === 0 && (await kept(keeps, head))) {
      held = held.filter(({ from }) => from !== head.from);
      return handHeld(keeps);
    }
  };
  const hand = async () => {
    if (relocated === undefined) {
      return;
    }
    if (handing) {
      requested = true;
      return;
    }
    handing = true;
    try {
      do {
        requested = false;
        await handHeld(relocated);
      } while (requested);
    } finally {
      handing = false;
    }
  };
  return {
    follows: relocated !== undefined,
    // Saved with each commit, so a move answered while storage is locked still counts.
    held: () => held,
    // A move the server applied, after the move that brought its message there, also one answered
    // after its Inbox closed.
    add: (relocation: ImapRelocation) => {
      if (!retired) {
        held = followMoves([...held, relocation]);
      }
    },
    // Keeps the moves an opened cache saved, in their order, then the others; returns those
    // others, which the cache does not hold yet.
    restore: (saved: readonly ImapRelocation[]) => {
      const known = new Set(saved.map(({ from }) => from));
      const unsaved = held.filter(({ from }) => !known.has(from));
      held = followMoves([...saved, ...unsaved]);
      return unsaved;
    },
    hand: () => {
      void hand();
    },
    // Runs a move, handing nothing until its answer says where it left its message.
    answer: <A, E, R>(move: Effect.Effect<A, E, R>) =>
      Effect.acquireUseRelease(
        Effect.sync(() => {
          answering += 1;
        }),
        () => move,
        () =>
          Effect.sync(() => {
            answering -= 1;
            void hand();
          }),
      ),
    retire: () => {
      retired = true;
      held = [];
    },
  } as const;
};
type ImapReceipts = ReturnType<typeof createImapReceipts>;

// The ID a move the server mapped to a new UID gave the message, Undo's included.
const movedId = ({ action }: ImapPending, answer: Answer) =>
  answer.outcome === 'moved' &&
  answer.uid !== undefined &&
  answer.uidValidity !== undefined &&
  moves(action)
    ? messageId(action.destination, answer.uidValidity, answer.uid)
    : undefined;

// Listings with the changes the server has not applied yet: read state and the star show at once,
// and a moved message leaves the folder it was in.
const projected = (
  messages: readonly ImapMessage[],
  changes: readonly ImapPending[],
) =>
  changes.reduce<readonly ImapMessage[]>(
    (shown, { action, message }) =>
      moves(action)
        ? shown.filter(({ id }) => id !== message.id)
        : shown.map((item) =>
            item.id === message.id ? withFlag(item, action) : item,
          ),
    messages,
  );

// Updates every retained view by full message identity, including evicted folders.
const settledMessages = (
  messages: readonly ImapMessage[],
  change: ImapPending,
  answer: Answer,
) =>
  leftFolder(answer)
    ? messages.filter(({ id }) => id !== change.message.id)
    : messages.map((item) =>
        item.id === change.message.id &&
        answer.outcome === 'stored' &&
        !moves(change.action)
          ? withFlag(item, change.action)
          : item,
      );

const sameOwner = (
  owner: NonNullable<ImapPending['owner']>,
  other: ImapPending['owner'],
) =>
  owner.account === other?.account &&
  owner.connection === other.connection &&
  owner.profile === other.profile &&
  owner.epoch === other.epoch;

// A refused move can release the queue without losing the destination
// receipt. Only a missing UID in the recorded generation proves copy loss.
const settledCopies = (
  { partialCopies }: ImapDocument,
  { message, action, copied, owner }: ImapPending,
  answer: Answer,
) => {
  if (leftFolder(answer) && partialCopies) {
    return {
      partialCopies: partialCopies.filter(({ from }) => from !== message.id),
    };
  }
  if (answer.outcome !== 'refused' || !copied || !owner || !moves(action)) {
    return {};
  }
  const retained = (partialCopies ?? []).filter(
    (entry) =>
      entry.from !== message.id ||
      entry.destination !== action.destination ||
      !sameOwner(entry.owner, owner),
  );
  if (!answer.copyMissing) {
    retained.push({
      owner,
      from: message.id,
      destination: action.destination,
      copied,
    });
  }
  return { partialCopies: retained };
};

// The cache after the server answered the change: it leaves the queue, a moved or absent message
// leaves its folder, and read state is kept. A refusal changes nothing until the next read.
const settle = (
  current: ImapDocument,
  change: ImapPending,
  answer: Answer,
): ImapDocument => {
  const { message } = change;
  return {
    ...current,
    ...settledCopies(current, change, answer),
    pending: (current.pending ?? []).filter(({ id }) => id !== change.id),
    mailboxes: current.mailboxes.map((entry) =>
      entry.name === message.folder &&
      entry.cache.uidValidity === message.uidValidity
        ? {
            ...entry,
            cache: {
              ...entry.cache,
              messages: settledMessages(entry.cache.messages, change, answer),
            },
          }
        : entry,
    ),
  };
};

type Failure = Readonly<Pick<ImapFailure, 'kind' | 'diagnostic'>>;

// History segments a commit rewrote: each replaced name's new name, and the new segments' text and
// rows.
type RevisedSegments = Readonly<{
  names: ReadonlyMap<string, string>;
  segments: Readonly<Record<string, string>>;
  rows: ReadonlyMap<string, readonly ImapMessage[]>;
}>;

// The segments `names` lists, with the rows already read or just read; undefined when they are
// the segments already held.
const keptSegments = (
  names: readonly string[],
  current: ReadonlyMap<string, readonly ImapMessage[]>,
  read: ReadonlyMap<string, readonly ImapMessage[]>,
) => {
  const kept = new Map(
    names.flatMap((segment) => {
      const rows = current.get(segment) ?? read.get(segment);
      return rows === undefined ? [] : [[segment, rows] as const];
    }),
  );
  return kept.size === current.size &&
    [...kept.keys()].every((segment) => current.has(segment))
    ? undefined
    : kept;
};
// Refused or transient server access, which the Inbox states rather than logs.
const expected = (kind: ImapFailure['kind']) =>
  kind === 'authentication' || kind === 'retry' || kind === 'interrupted';
const closesAccess = (kind: ImapFailure['kind']) =>
  kind === 'locked' || kind === 'revoked' || kind === 'invalidated';
// A saved-body lookup that failed answers unknown, logged unless access is refused or closed.
const unknownBodies =
  (message: string) =>
  <A, R>(lookup: Effect.Effect<A, ImapFailure, R>) =>
    lookup.pipe(
      Effect.catchTag('ImapFailure', ({ kind, diagnostic }) =>
        expected(kind) || closesAccess(kind)
          ? Effect.undefined
          : Effect.logError(message, diagnostic).pipe(Effect.as(undefined)),
      ),
    );
const changesAccess = (kind: ImapFailure['kind']) =>
  closesAccess(kind) || kind === 'authentication';
const statusOf = (kind: ImapFailure['kind']): Sync =>
  kind === 'authentication' ? 'authentication' : 'retry';

// Why a body could not be shown, as the reader explains it.
const bodyFailures: Partial<
  Record<
    ImapFailure['kind'],
    Extract<ImapBodyState, { kind: 'unavailable' }>['reason']
  >
> = {
  authentication: 'imap-authentication',
  changed: 'imap-missing',
  missing: 'imap-missing',
  'too-large': 'too-large',
  locked: 'locked',
  retry: 'imap-download',
};
const unavailable = ({ kind }: Failure): ImapBodyState => ({
  kind: 'unavailable',
  reason: bodyFailures[kind] ?? 'failed',
});
// Why an attachment could not be downloaded, as its row explains it.
const attachmentFailures: Partial<
  Record<ImapFailure['kind'], AttachmentFailure>
> = {
  authentication: 'authentication',
  retry: 'download',
  interrupted: 'download',
  changed: 'missing',
  missing: 'missing',
  locked: 'locked',
};

// A readable part's text in its declared charset.
const textOf = (part: GmailPart) =>
  partText(part, part.body?.data ?? '').pipe(
    Effect.mapError(
      (cause) =>
        new ImapFailure({
          kind: 'failed',
          cause,
          diagnostic: 'invalid body encoding',
        }),
    ),
  );

type HeaderFields = ReadonlyArray<Readonly<{ name: string; value: string }>>;
// UIDs per header preflight; native limits each message's header literals to 256 KiB in all.
const preflightSize = 20;
// Whether a message's Content-Type and Content-Disposition fields describe one plain-text or HTML
// part, parsed as its full source would be.
const describesReadablePart = (fields: HeaderFields) => {
  const described = parseMime(
    new TextEncoder().encode(
      `${fields.map(({ name, value }) => `${name}: ${value}\r\n`).join('')}\r\n`,
    ),
  );
  return described !== undefined && singleReadablePart(described);
};

// A meeting invitation's calendar text. Text that cannot decode, which the MIME parser reads as an
// empty part, leaves the message readable without its invitation.
const calendarText = (payload: GmailPart) => {
  const part = calendarPart(payload);
  return part === undefined || part.body?.size === 0
    ? Effect.undefined
    : partText(part, part.body?.data ?? '').pipe(
        Effect.option,
        Effect.map(Option.getOrUndefined),
      );
};

// The body the reader presents: the readable alternatives, received attachments' metadata, the
// headers Reply, Reply All and Forward read, a meeting invitation's calendar text, and the inline
// images the HTML names within the per-message bounds. Remote content is never fetched.
const bodyDocument = Effect.fnUntraced(function* (
  id: string,
  payload: GmailPart,
) {
  const { html, text, path } = bodyParts(payload);
  const calendar = yield* calendarText(payload);
  const body: BodyDocument = {
    version: 2,
    id,
    attachments: receivedAttachments(payload).map(
      ({ locator, name, mimeType, size }) => ({
        locator,
        name,
        mimeType,
        size,
      }),
    ),
    headers: responseHeadersOf(payload),
    ...(calendar === undefined ? {} : { calendar }),
    ...(text === undefined ? {} : { text: yield* textOf(text) }),
    ...(html === undefined ? {} : { html: yield* textOf(html) }),
  };
  const parts = inlineImageParts(path);
  const tally = imageTally();
  for (const [index, contentId] of contentIdsOf(body).entries()) {
    const part = parts.get(contentId);
    if (part === undefined || !tally.request(part, index)) {
      tally.refuse(contentId);
    } else {
      tally.receive(contentId, part, part.body?.data);
    }
  }
  return { ...body, images: tally.result().images };
});

// The Invitation Responses a mailbox's cache records, for its ready state.
const renderedResponses = ({ responses }: ImapDocument) =>
  responses === undefined ? {} : { responses };

// One IMAP connection's Inbox, its folder list and the folders a reader opened, from the encrypted
// cache first and then from the server. Messages are addressed by folder, UIDVALIDITY and UID.
export function createImapInbox(
  native: NativeImapMailbox,
  {
    removed,
    arrived,
    shared = createBodyLoads(),
    connection = '',
    queueOwner,
    chosen: initiallyChosen,
    relocated,
    receipts: given,
  }: Readonly<{
    // Called after native code purged this device because another device removed it.
    removed?: (() => void) | undefined;
    // Called once a committed Inbox read brought unread mail newly into it; see arrivedMessages.
    // `earlier` arrived beyond the cached window.
    arrived?:
      | ((
          messages: readonly ImapMessage[],
          earlier: readonly ImapMessage[],
        ) => void | Promise<void>)
      | undefined;
    shared?: Readonly<ReturnType<typeof createBodyLoads>>;
    connection?: string;
    queueOwner?: NonNullable<ImapPending['owner']>;
    // The Spam and Trash folders the person chose for this connection.
    chosen?: ChosenFolders | undefined;
    // See createImapReceipts; an Inbox given `receipts` follows moves with theirs.
    relocated?:
      | ((from: string, to: string | undefined) => Promise<boolean>)
      | undefined;
    // Shared by the connection's Inboxes in this process, which retires them once its owner
    // leaves; otherwise the Inbox's own, retired when it is forgotten.
    receipts?: ImapReceipts;
  }> = {},
) {
  const receipts = given ?? createImapReceipts(relocated);
  const changedOwner = new ImapFailure({
    kind: 'invalidated',
    cause: 'owner',
    diagnostic: 'Mailbox ownership changed',
  });
  const semaphore = Semaphore.makeUnsafe(1);
  const foreground = foregroundPermit(semaphore);
  const speculativeLane = Semaphore.makeUnsafe(1);
  const listeners = new Set<() => void>();
  // Runs `use` in one authenticated server session and always closes it, also when `use` fails
  // or is interrupted; closing cancels a command still in flight.
  const withSession = <A>(
    scope: Scope,
    use: (
      session: Readonly<{ session: string }>,
    ) => Effect.Effect<A, ImapFailure>,
  ) =>
    Effect.acquireUseRelease(
      Effect.flatMap(
        call(() => native.imapOpen(scope)),
        (reply) => decodeSession(reply).pipe(Effect.mapError(malformed)),
      ),
      use,
      (session) =>
        call(() => native.imapClose(scope, session)).pipe(
          Effect.flatMap(decodeEmpty),
          Effect.ignore,
        ),
    );
  let state: ImapInboxState = { kind: 'loading' };
  let chosen = initiallyChosen;
  // The listing with chosen roles applied, kept while neither changes.
  let roled = {
    listed: [] as readonly ImapFolder[],
    chosen,
    folders: [] as readonly ImapFolder[],
  };
  const roleFolders = (listed: readonly ImapFolder[]) => {
    if (roled.listed !== listed || roled.chosen !== chosen) {
      roled = { listed, chosen, folders: withChosenRoles(listed, chosen) };
    }
    return roled.folders;
  };
  let marked = {
    listed: [] as readonly ImapFolder[],
    roles: {} as ChosenFolders,
  };
  const markedRoles = (listed: readonly ImapFolder[]) => {
    if (marked.listed !== listed) {
      marked = {
        listed,
        roles: Object.fromEntries(
          (['junk', 'trash'] as const).flatMap((role) => {
            const name = imapRoleFolder(listed, role);
            return name === undefined ? [] : [[role, name]];
          }),
        ),
      };
    }
    return marked.roles;
  };
  let opened: (Scope & { revision: number }) | undefined = undefined;
  const currentGeneration = (scope: Pick<Scope, 'address' | 'generation'>) =>
    opened?.address === scope.address && opened.generation === scope.generation;
  let document: ImapDocument | undefined = undefined;
  const foldersWithRole = (...roles: readonly string[]) =>
    new Set(
      roleFolders(document?.folders ?? [])
        .filter((folder) => folder.roles.some((role) => roles.includes(role)))
        .map(({ name }) => name),
    );
  let forgotten = false;
  let lifetime = 0;
  const binding = queueOwner === undefined ? {} : { owner: queueOwner };
  // An explicit retry by the same Profile can resume a partial copy.
  const initialAttempt = (source: string, action: ImapAction) => {
    if (!moves(action)) {
      return { attempts: 0 };
    }
    const receipt = document?.partialCopies?.find(
      ({ from, destination, owner }) =>
        from === source &&
        destination === action.destination &&
        sameOwner(owner, queueOwner),
    );
    return receipt === undefined
      ? { attempts: 0 }
      : { attempts: 1, copied: receipt.copied };
  };
  // Reject the whole revision before projection, dispatch or discard. A
  // filtered queue could otherwise erase the other Profile's actions.
  const checkQueue = (stored: ImapDocument) =>
    stored.pending?.some(
      ({ owner }) => owner !== undefined && !sameOwner(owner, queueOwner),
    )
      ? Effect.fail(changedOwner)
      : Effect.void;
  const closedFolder = { kind: 'failed' } as const;
  // Folder snapshots read before any view is recorded stay the same object across reads, as
  // React's external stores require; a cached listing keeps its view while its messages do.
  const loadingFolder = { kind: 'loading' } as const;
  const cachedViews = new WeakMap<readonly ImapMessage[], ImapFolderView>();
  // Folder views per name, and the bodies opened in this process by message ID.
  const folderViews = new Map<string, ImapFolderView>();
  const bodies = new Map<string, ImapBodyState>();
  // Saved bodies' searchable text, dropped with the Inbox.
  const bodyTexts = savedBodyTexts(malformed);
  const documents = new Map<string, BodyDocument>();
  const readers = new Map<string, number>();
  const legacyReaders = new Map<string, number>();
  const viewReaders = new Map<symbol, string>();
  const viewBodies = new Map<symbol, ImapBodyState>();
  const imageOwner = Symbol('IMAP images');
  const reservations = new Map<
    string | symbol,
    { bytes: number; pixels: number }
  >();
  const reading = new Map<string, Promise<void>>();
  // One reference instant per synchronization, including cache admission before prefetch starts.
  let selectionReference: DateTime.Utc | undefined = undefined;
  const referenceInstant = Effect.suspend(() =>
    selectionReference === undefined
      ? DateTime.now
      : Effect.succeed(selectionReference),
  );
  // An explicit read of the same message waits for its prefetch.
  const speculative = new Map<string, Deferred.Deferred<undefined>>();
  // Changes made in this process and not yet saved with the cache; saving moves them to its queue.
  let queued: readonly ImapPending[] = [];
  // Changes Undo withdrew, which the next save removes before anything else is sent; also an
  // intent whose first cache commit is still in flight.
  let withdrawals: ReadonlySet<string> = new Set();
  let shownStatus: Sync = 'current';
  let authenticationRejected = false;
  // Whether a restore invalidated the shown Inbox's generation since it last opened.
  let interrupted = false;
  // Folders whose history was read up to date since the connection opened, and folders it skips
  // until the next launch because they are gone or refused their UIDVALIDITY.
  const settled = new Map<string, number | undefined>();
  const skipped = new Set<string>();
  // A failed speculative read pauses prefetch and backfill until the next Inbox synchronization.
  let backfillPaused = false;
  const renderedHistory = (current: ImapDocument) => {
    const history = historyProgress(current);
    return history === undefined
      ? {}
      : {
          history: {
            ...history,
            ...(backfillPaused && !history.complete
              ? { paused: true as const }
              : {}),
          },
        };
  };
  // The change being dispatched; its pending move cannot be withdrawn.
  let sending: string | undefined = undefined;
  let notice: ImapNotice | undefined = undefined;
  let originalIds: ReadonlyMap<string, string> = new Map();
  // Folders a move delivered a message to, until they are read again.
  const movedInto = new Set<string>();
  // Undo changes, until the folder they move a message back to is read again.
  const restoring = new Map<
    string,
    Readonly<{ message: string; destination: string }>
  >();
  // The changes the notice reports, in order, and where the server moved each message, which Undo
  // reverses.
  let noticed:
    | ReadonlyArray<
        Readonly<{ id: string; original: ImapMessage; restore?: ImapMessage }>
      >
    | undefined = undefined;
  // Online search results, by message ID, held for the reader until the Inbox closes.
  const found = new Map<string, ImapMessage>();
  // Messages a confirmed change moved or removed. A server never reuses a UID within its
  // UIDVALIDITY, so a search answer that still lists one was read before the change.
  // ponytail: grows with the moves confirmed while the Inbox is open.
  const gone = new Set<string>();
  // Saved searches and explicit pages share a folder's downloaded segments by name.
  // A renamed segment is read again (#3977).
  const historySearches = new Map<string, Set<symbol>>();
  // Only these downloaded messages belong to the ordinary list after the last search ends.
  const paged = new Map<string, ReadonlySet<string>>();
  const searchedSegments = new Map<
    string,
    ReadonlyMap<string, readonly ImapMessage[]>
  >();
  // Each searched folder's shown history rows, and all of them by ID, kept while their sources do.
  const shownHistory = new Map<
    string,
    Readonly<{
      document: ImapDocument | undefined;
      read: ReadonlyMap<string, readonly ImapMessage[]>;
      rows: readonly ImapMessage[];
    }>
  >();
  const historyRows = (name: string): readonly ImapMessage[] => {
    const read = searchedSegments.get(name);
    if (read === undefined) {
      return [];
    }
    const memo = shownHistory.get(name);
    if (
      memo !== undefined &&
      memo.document === document &&
      memo.read === read
    ) {
      return memo.rows;
    }
    const downloaded = searchedHistory(document, name, { read, gone });
    const rows = historySearches.has(name)
      ? downloaded
      : downloaded.filter(({ id }) => paged.get(name)?.has(id));
    shownHistory.set(name, { document, read, rows });
    return rows;
  };
  let searchedIndex:
    | Readonly<{
        sources: ReadonlyArray<readonly ImapMessage[]>;
        rows: ReadonlyMap<string, ImapMessage>;
      }>
    | undefined = undefined;
  const searchedRow = (id: string) => {
    const sources = [...searchedSegments.keys()].map(historyRows);
    if (
      searchedIndex === undefined ||
      sources.length !== searchedIndex.sources.length ||
      sources.some((rows, index) => rows !== searchedIndex?.sources[index])
    ) {
      searchedIndex = {
        sources,
        rows: new Map(sources.flat().map((message) => [message.id, message])),
      };
    }
    return searchedIndex.rows.get(id);
  };
  // History rows an open reader shows after their search ended, until it closes.
  const readerRows = new Map<string, ImapMessage>();
  // The segment that holds each of them. Any rewrite renames a segment, so a row whose segment the
  // history still names is still in it, unchanged.
  const readerSegments = new Map<string, string>();
  // Follows each reader row into the segment a commit just wrote in place of its own; one no
  // segment holds any more, or that left its folder, is no longer in the history.
  const followReaderSegments = (
    written: ReadonlyMap<string, readonly ImapMessage[]>,
  ) => {
    const named = new Set(
      document === undefined ? [] : historySegmentNames(document),
    );
    for (const [id, segment] of readerSegments) {
      if (!named.has(segment)) {
        const next = [...written].find(
          ([name, rows]) =>
            named.has(name) &&
            rows.some((row) => row.id === id && row.left !== true),
        )?.[0];
        if (next === undefined) {
          readerSegments.delete(id);
        } else {
          readerSegments.set(id, next);
        }
      }
    }
  };
  // Keeps the history row a search shows an open reader, with the segment that holds it, so it
  // outlasts the search and its folder's cache.
  const keepReaderRow = (id: string) => {
    const row = searchedRow(id);
    if (row === undefined) {
      return;
    }
    readerRows.set(id, row);
    const segment = [...(searchedSegments.get(row.folder) ?? [])].find(
      ([, rows]) => rows.some((message) => message.id === id),
    )?.[0];
    if (segment !== undefined) {
      readerSegments.set(id, segment);
    }
  };
  // Another mailbox, or none, reads each searched folder's history again.
  const forgetSearched = () => {
    readerRows.clear();
    readerSegments.clear();
    paged.clear();
    shownHistory.clear();
    searchedSegments.clear();
    for (const name of historySearches.keys()) {
      searchedSegments.set(name, new Map());
    }
  };
  // Release segments held only for a search, keeping complete segments for later flag changes.
  const keepPage = (name: string) => {
    if (historySearches.has(name)) {
      return;
    }
    const page = paged.get(name);
    shownHistory.delete(name);
    if (page === undefined) {
      searchedSegments.delete(name);
      return;
    }
    const held = [...(searchedSegments.get(name) ?? [])];
    searchedSegments.set(
      name,
      new Map(held.filter(([, rows]) => rows.some(({ id }) => page.has(id)))),
    );
  };
  // A folder's messages with its pages and any extra rows listed for search, newest first.
  const withHistory = (name: string, messages: readonly ImapMessage[]) => {
    const listed = new Set(messages.map(({ id }) => id));
    const rows = historyRows(name).filter(({ id }) => !listed.has(id));
    const page = paged.get(name);
    const searchOnly = rows
      .filter(({ id }) => !page?.has(id))
      .map(({ id }) => id);
    return rows.length === 0
      ? { messages }
      : {
          messages: newestFirst([...messages, ...rows]),
          ...(searchOnly.length === 0 ? {} : { searchOnly }),
        };
  };
  const searchedViews = new WeakMap<
    ImapFolderView,
    Readonly<{ rows: readonly ImapMessage[]; view: ImapFolderView }>
  >();
  const withSearched = (name: string, view: ImapFolderView) => {
    const rows = historyRows(name);
    if (view.kind !== 'ready' || rows.length === 0) {
      return view;
    }
    const memo = searchedViews.get(view);
    if (memo?.rows === rows) {
      return memo.view;
    }
    const next = { ...view, ...withHistory(name, view.messages) };
    searchedViews.set(view, { rows, view: next });
    return next;
  };
  // Searches under way, and each flag change the server confirmed meanwhile, by message, with
  // when it was confirmed; a search applies those confirmed after it asked for a folder's
  // envelopes to that folder's answer.
  let searches = 0;
  let confirmations = 0;
  const confirmed = new Map<
    string,
    ReadonlyArray<
      Readonly<{
        at: number;
        action: Exclude<ImapPending['action'], { destination: string }>;
      }>
    >
  >();
  // Fences the server's answer to a change as soon as it is known, before the session closes or
  // the answer is saved: a message it moved or removed leaves the held results for good.
  const confirm = (change: ImapPending, answer: Answer) => {
    if (answer.outcome === 'refused' || answer.outcome === 'copied') {
      return;
    }
    const [retained] = settledMessages([change.message], change, answer);
    if (retained === undefined) {
      gone.add(change.message.id);
      shownHistory.delete(change.message.folder);
      found.delete(change.message.id);
    } else if (
      searches > 0 &&
      answer.outcome === 'stored' &&
      !moves(change.action)
    ) {
      confirmations += 1;
      confirmed.set(change.message.id, [
        ...(confirmed.get(change.message.id) ?? []),
        { at: confirmations, action: change.action },
      ]);
    }
  };
  // Saved and queued changes not withdrawn, the same array while none of them changes.
  let changeList: Readonly<{
    durable: readonly ImapPending[] | undefined;
    queued: readonly ImapPending[];
    withdrawn: ReadonlySet<string>;
    all: readonly ImapPending[];
  }> = { durable: undefined, queued, withdrawn: withdrawals, all: [] };
  const changes = () => {
    const durable = document?.pending;
    if (
      changeList.durable !== durable ||
      changeList.queued !== queued ||
      changeList.withdrawn !== withdrawals
    ) {
      changeList = {
        durable,
        queued,
        withdrawn: withdrawals,
        all: [...(durable ?? []), ...queued].filter(
          ({ id }) => !withdrawals.has(id),
        ),
      };
    }
    return changeList.all;
  };
  // Projected views and messages stay the same objects while their source and the changes do.
  const projectedViews = new WeakMap<
    ImapFolderView,
    Readonly<{ changes: readonly ImapPending[]; view: ImapFolderView }>
  >();
  const projectView = (view: ImapFolderView) => {
    const current = changes();
    if (view.kind !== 'ready' || current.length === 0) {
      return view;
    }
    const memo = projectedViews.get(view);
    if (memo?.changes === current) {
      return memo.view;
    }
    const next = { ...view, messages: projected(view.messages, current) };
    projectedViews.set(view, { changes: current, view: next });
    return next;
  };
  const projectedMessages = new WeakMap<
    ImapMessage,
    Readonly<{ changes: readonly ImapPending[]; message: ImapMessage }>
  >();
  const projectMessage = (message: ImapMessage) => {
    const current = changes();
    const memo = projectedMessages.get(message);
    if (memo?.changes === current) {
      return memo.message;
    }
    const next = current.reduce(
      (shown, { action, message: changed }) =>
        changed.id === message.id && !moves(action)
          ? withFlag(shown, action)
          : shown,
      message,
    );
    projectedMessages.set(message, { changes: current, message: next });
    return next;
  };

  const notify = () => {
    for (const listener of listeners) {
      listener();
    }
  };
  const cacheOf = (name: string, source = document) =>
    source?.mailboxes.find((entry) => entry.name === name)?.cache;
  // Working-set membership sets the tier; open readers also receive temporary eviction protection.
  const bodyProtection = referenceInstant.pipe(
    Effect.map((reference) => {
      const selected = recentWorkingSet(
        cacheOf(inboxFolder)?.messages ?? [],
        reference,
      );
      return {
        selected,
        protectedIds: [...new Set([...readers.keys(), ...selected])],
      };
    }),
  );
  const otherImageUsage = (key: string | symbol) => {
    let bytes = 0;
    let pixels = 0;
    for (const ledger of shared.images.values()) {
      for (const [other, reserved] of ledger) {
        if (ledger !== reservations || other !== key) {
          bytes += reserved.bytes;
          pixels += reserved.pixels;
        }
      }
    }
    return { bytes, pixels };
  };
  // Readers whose inline images the shared budget withheld, presented again when it frees.
  const limited = new Set<string | symbol>();
  const remoteContent = createRemoteContentLoader(native, {
    connection,
    shared,
    scope: readableScope,
    ...shownRemote({ viewReaders, viewBodies, bodies, legacyReaders }),
    inlineImages: (id) => documents.get(id)?.images?.admitted.length ?? 0,
    present: presentRemote,
    notify,
    failed: (mailbox, cause) => {
      const kind = failureKinds[rejectionCode(cause) ?? ''];
      return kind !== undefined &&
        closesAccess(kind) &&
        currentGeneration(mailbox)
        ? loadFailed({ kind, diagnostic: rejectionDiagnostic(cause) })
        : Effect.void;
    },
  });
  // Gmail and IMAP readers share one budget; every visible occurrence and window counts.
  const present = (
    key: string | symbol,
    body: BodyDocument,
    count = 1,
  ): Extract<ImapBodyState, { kind: 'ready' }> => {
    let { bytes, pixels } = otherImageUsage(key);
    let occurrences: readonly string[] = [];
    let remoteOccurrences: readonly string[] = [];
    try {
      const sanitized = sanitizeHtml(body.html ?? '');
      occurrences = sanitized.contentIdOccurrences;
      remoteOccurrences = sanitized.remoteImages;
    } catch {
      // Presentation retains the readable fallback when sanitization fails.
    }
    let reservedBytes = 0;
    let reservedPixels = 0;
    const images = (body.images?.admitted ?? []).filter((image) => {
      const copies =
        count * occurrences.filter((id) => id === image.contentId).length;
      const size =
        Math.floor((image.data.replace(/[=]+$/u, '').length * 3) / 4) * copies;
      const area = image.width * image.height * copies;
      if (
        bytes + size > inlineImageLimits.aggregateBytes ||
        pixels + area > inlineImageLimits.aggregatePixels
      ) {
        return false;
      }
      bytes += size;
      pixels += area;
      reservedBytes += size;
      reservedPixels += area;
      return true;
    });
    // Loaded Remote Message Content takes what the inline images leave of the budget.
    const remote = remoteContent.admit(body.id, remoteOccurrences, {
      bytes,
      pixels,
      count,
    });
    reservations.set(key, {
      bytes: reservedBytes + remote.bytes,
      pixels: reservedPixels + remote.pixels,
    });
    shared.images.set(imageOwner, reservations);
    shared.waiting.set(imageOwner, presentWaiting);
    if (images.length < (body.images?.admitted.length ?? 0)) {
      limited.add(key);
    } else {
      limited.delete(key);
    }
    return {
      kind: 'ready',
      presentation: presentation(body, images, remote.admitted),
    };
  };
  // Presents every reader of the message again with its loaded Remote Message Content; true when
  // a presentation changed. A failed rich view stays readable until the message opens again.
  function presentRemote(id: string) {
    const body = documents.get(id);
    if (body === undefined) {
      return false;
    }
    let changed = false;
    const refresh = (
      key: string | symbol,
      previous: ImapBodyState | undefined,
      count = 1,
    ) => {
      if (
        previous?.kind !== 'ready' ||
        previous.presentation.rich === undefined
      ) {
        return previous;
      }
      const next = present(key, body, count);
      // Replacing an unchanged presentation would make measured readers retry deferred cache hits.
      if (
        previous.presentation.rich.document ===
          next.presentation.rich?.document &&
        previous.presentation.rich.initialDocument ===
          next.presentation.rich.initialDocument
      ) {
        return previous;
      }
      changed = true;
      return next;
    };
    for (const [reader, shown] of viewReaders) {
      const next =
        shown === id ? refresh(reader, viewBodies.get(reader)) : undefined;
      if (next !== undefined) {
        viewBodies.set(reader, next);
      }
    }
    const count = legacyReaders.get(id) ?? 0;
    const next = count > 0 ? refresh(id, bodies.get(id), count) : undefined;
    if (next !== undefined) {
      bodies.set(id, next);
    }
    return changed;
  }
  // A released reservation lets the readers the budget held back show their images.
  const presentLimited = () => {
    let changed = false;
    const refresh = (key: string | symbol, body: BodyDocument, count = 1) => {
      const previous =
        typeof key === 'symbol' ? viewBodies.get(key) : bodies.get(key);
      const next = present(key, body, count);
      if (
        previous?.kind === 'ready' &&
        previous.presentation.rich?.document ===
          next.presentation.rich?.document
      ) {
        return previous;
      }
      changed = true;
      return next;
    };
    for (const [reader, id] of viewReaders) {
      const body = documents.get(id);
      if (limited.has(reader) && body !== undefined) {
        viewBodies.set(reader, refresh(reader, body));
      }
    }
    for (const [id, count] of legacyReaders) {
      const body = documents.get(id);
      if (limited.has(id) && body !== undefined) {
        bodies.set(id, refresh(id, body, count));
      }
    }
    return changed;
  };
  // Another store released part of the budget.
  function presentWaiting() {
    if (presentLimited()) {
      notify();
    }
  }
  // A closing legacy reader keeps its share of the reservation only while others remain.
  function releaseLegacyReader(id: string) {
    const count = legacyReaders.get(id) ?? 1;
    if (count === 1) {
      legacyReaders.delete(id);
      reservations.delete(id);
      limited.delete(id);
      remoteContent.withdraw(id, id);
      return;
    }
    legacyReaders.set(id, count - 1);
    const reserved = reservations.get(id);
    if (reserved !== undefined) {
      reservations.set(id, {
        bytes: (reserved.bytes * (count - 1)) / count,
        pixels: (reserved.pixels * (count - 1)) / count,
      });
    }
  }
  // A change the server cannot have received yet, which Undo withdraws.
  const unsent = (target: string) =>
    target !== sending &&
    changes().some(({ id, attempts }) => id === target && attempts === 0);
  const blockedChange = () => {
    const [head] = changes();
    return head !== undefined &&
      moves(head.action) &&
      head.attempts > 0 &&
      (head.copied === undefined || head.discardOnly === true) &&
      head.id !== sending
      ? head
      : undefined;
  };
  const reportBlocked = () => {
    const blocked = blockedChange();
    if (blocked !== undefined && notice?.kind !== 'blocked') {
      notice = {
        kind: 'blocked',
        action: blocked.action,
        message: blocked.message,
      };
      noticed = undefined;
    }
  };
  const inSpam = ({ folder }: ImapMessage) =>
    roleFolders(document?.folders ?? []).some(
      ({ name, roles }) => name === folder && roles.includes('junk'),
    );
  // A queued move can still be withdrawn; an applied one is reversed where the server put it.
  const undoable = () =>
    notice?.kind === 'done' &&
    notice.undoable === true &&
    noticed !== undefined &&
    noticed.every(({ id, restore }) => restore !== undefined || unsent(id));
  // What row motion reads: messages whose organizing work is unfinished, and the ID each verified
  // move started from.
  const motionFacts = () => {
    const organizing = [
      ...changes().map(({ message }) => message.id),
      ...[...restoring.values()].map(({ message }) => message),
    ];
    return {
      ...(organizing.length === 0 ? {} : { organizing }),
      ...(originalIds.size === 0 ? {} : { originalIds }),
    };
  };
  const render = (next: Sync = shownStatus) => {
    if (forgotten || opened === undefined || document === undefined) {
      return;
    }
    reportBlocked();
    shownStatus = authenticationRejected ? 'authentication' : next;
    const { messages = [], synchronizedAt } = cacheOf(inboxFolder) ?? {};
    const listed = withHistory(inboxFolder, messages);
    state = {
      ...listed,
      kind: 'ready',
      address: opened.address,
      messages: projected(listed.messages, changes()),
      ...(found.size === 0
        ? {}
        : { found: [...found.values()].map(projectMessage) }),
      status: shownStatus,
      ...(synchronizedAt === undefined ? {} : { synchronizedAt }),
      folders: roleFolders(document.folders),
      marked: markedRoles(document.folders),
      capabilities: document.capabilities,
      // An Undo's withdrawals count until saved.
      pending: changes().length + withdrawals.size,
      blocked: blockedChange()?.id,
      ...(notice === undefined ? {} : { notice }),
      ...motionFacts(),
      undo: undoable(),
      ...renderedHistory(document),
      ...renderedResponses(document),
      imap: true,
    };
    notify();
  };
  // A folder never read shows loading, or failed once its first read fails.
  const showFolder = (name: string, status: Sync) => {
    if (forgotten) {
      return;
    }
    const cache = cacheOf(name);
    let view: ImapFolderView = {
      kind: 'ready',
      messages: cache?.messages ?? [],
      status,
    };
    if (cache === undefined && status === 'syncing') {
      view = { kind: 'loading' };
    } else if (cache === undefined && status !== 'current') {
      view = { kind: 'failed' };
    }
    folderViews.set(name, view);
    notify();
  };

  // Still the mailbox the caller read, though a restore may have renewed its generation.
  const owns = (scope: Scope) =>
    !forgotten &&
    scope.lifetime === lifetime &&
    opened !== undefined &&
    sameMailbox(opened, scope);
  const storedSegment = Effect.fnUntraced(function* (
    scope: Pick<Scope, 'address' | 'generation'>,
    name: string,
  ) {
    const { document: text } = yield* decodeCachedBody(
      yield* call(() => native.openMailboxSegment(scope, name)),
    ).pipe(Effect.mapError(malformed));
    return text === null
      ? Option.none()
      : Option.some(
          yield* decodeSegment(text).pipe(Effect.mapError(malformed)),
        );
  });
  // Reads the searched folder's history segments it has not read yet, from this device only, and
  // drops those its history no longer names. A missing segment lists nothing; a failed read keeps
  // the rows read before, so the listed results stay searchable.
  const searchReads = Semaphore.makeUnsafe(1);
  const historyOf = (name: string, source = document) =>
    source?.history?.find(({ folder }) => folder === name);
  const searchableHistory = (name: string, source = document) => {
    const history = historyOf(name, source);
    return history?.uidValidity === cacheOf(name, source)?.uidValidity
      ? history
      : undefined;
  };
  // The segments the folder's committed history names now: a commit may rename one during a read.
  const segmentNames = (name: string) =>
    (historyOf(name)?.segments ?? []).map((segment) => segment.name);
  // Capture the searches before waiting for the permit. A later search of the same folder
  // gets a new set once the last window ends its search.
  const readSearched = (name: string, active = historySearches.get(name)) =>
    searchReads.withPermit(
      Effect.gen(function* () {
        const scope = opened;
        const known = searchedSegments.get(name);
        if (scope === undefined || known === undefined || !active?.size) {
          return;
        }
        const history = searchableHistory(name);
        if (history === undefined) {
          return;
        }
        const read = new Map<string, readonly ImapMessage[]>();
        for (const { name: segment } of history.segments.filter(
          (each) => !known.has(each.name),
        )) {
          // Either the cache or the history can change while the previous segment opens.
          if (searchableHistory(name)?.uidValidity !== history.uidValidity) {
            return;
          }
          const rows = yield* storedSegment(scope, segment).pipe(
            Effect.map(Option.getOrUndefined),
            // The native store reports a damaged segment as unavailable.
            Effect.catchIf(
              ({ cause }) => rejectionCode(cause) === 'unavailable',
              () => Effect.void,
            ),
            Effect.catchIf(
              ({ kind }) => kind === 'failed',
              ({ diagnostic }) =>
                Effect.logError('IMAP history search failed:', diagnostic),
            ),
            Effect.tapError((failure) => historyAccessFailed(scope, failure)),
          );
          if (active.size === 0 || !owns(scope)) {
            return;
          }
          if (rows !== undefined) {
            read.set(segment, rows);
          }
        }
        const current = searchedSegments.get(name);
        const kept =
          current === undefined || !owns(scope)
            ? undefined
            : keptSegments(segmentNames(name), current, read);
        if (kept !== undefined) {
          searchedSegments.set(name, kept);
          render();
        }
      }).pipe(
        Effect.catchTag('ImapFailure', ({ kind, diagnostic }) =>
          expected(kind) || closesAccess(kind)
            ? Effect.void
            : Effect.logError('IMAP history search failed:', diagnostic),
        ),
      ),
    );
  // A searched folder holds the segments a commit wrote as saved, in place of those it replaced.
  const adoptWritten = (
    written: ReadonlyMap<string, readonly ImapMessage[]>,
  ) => {
    followReaderSegments(written);
    for (const [folder, read] of searchedSegments) {
      const kept = keptSegments(segmentNames(folder), read, written);
      if (kept !== undefined) {
        searchedSegments.set(folder, kept);
        // A move, expunge or unreadable replacement can leave fewer rows on the page.
        const page = paged.get(folder);
        if (page !== undefined) {
          const ids = historyRows(folder)
            .map(({ id }) => id)
            .filter((id) => page.has(id));
          if (ids.length > 0) {
            paged.set(folder, new Set(ids));
          } else {
            paged.delete(folder);
          }
        }
        keepPage(folder);
      }
    }
  };
  // Reads the segments a commit added to or renamed in a searched folder's history.
  const refreshSearched = () => {
    for (const name of paged.keys()) {
      if (!searchableHistory(name)) {
        paged.delete(name);
        keepPage(name);
      }
    }
    for (const [name, read] of searchedSegments) {
      const unread = searchableHistory(name)?.segments.some(
        (segment) => !read.has(segment.name),
      );
      if (unread === true && historySearches.has(name)) {
        void runLogged(readSearched(name));
      }
    }
  };

  // Rewrites keep their position or shift left after expunges. Backfill appends.
  // Only new names up to the last replaced page segment can hold its surviving rows.
  const replacementNames = (
    folder: string,
    page: ReadonlySet<string>,
    stored: ImapDocument,
  ) => {
    const previous = searchableHistory(folder);
    const next = searchableHistory(folder, stored);
    if (previous === undefined || next?.uidValidity !== previous.uidValidity) {
      return [];
    }
    const held = searchedSegments.get(folder);
    const named = new Set(next.segments.map(({ name }) => name));
    const known = new Set<string>();
    let limit = 0;
    for (const [index, { name }] of previous.segments.entries()) {
      known.add(name);
      if (!named.has(name) && held?.get(name)?.some(({ id }) => page.has(id))) {
        limit = index + 1;
      }
    }
    return next.segments.slice(0, limit).filter(({ name }) => !known.has(name));
  };

  type PageReads = Readonly<{
    attempted: ReadonlySet<string>;
    replacements: ReadonlyMap<string, readonly ImapMessage[]>;
  }>;
  // Read another window's replacements before publishing the new cache so the list
  // never loses the surviving rows between snapshots.
  const reopenHistory = Effect.fnUntraced(function* (
    scope: Scope,
    stored: ImapDocument,
    previous?: PageReads,
  ) {
    const reads = {
      attempted: new Set(previous?.attempted),
      replacements: new Map(previous?.replacements),
    };
    if (opened === undefined) {
      return reads;
    }
    // Another owner's mailbox keeps none of the search results held for the last one.
    if (!sameMailbox(opened, scope)) {
      found.clear();
      gone.clear();
      forgetSearched();
      return reads;
    }
    // New reads need the renewed access immediately. Keep the revision paired with
    // the displayed document until its replacement and pages are ready together.
    opened = { ...opened, generation: scope.generation };
    // Scrolling can reveal more of an active search during a read. Recheck every
    // folder before publishing, attempting each segment at most once per revision.
    const { attempted, replacements } = reads;
    const pending = () =>
      [...paged].flatMap(([folder, page]) =>
        replacementNames(folder, page, stored).filter(
          ({ name }) => !attempted.has(name),
        ),
      );
    for (let batch = pending(); batch.length > 0; batch = pending()) {
      for (const { name } of batch) {
        attempted.add(name);
        const rows = yield* storedSegment(scope, name).pipe(
          Effect.map(Option.getOrUndefined),
          Effect.catchIf(
            ({ kind }) => kind === 'retry',
            () => Effect.void,
          ),
          Effect.catchIf(
            ({ kind }) => kind === 'failed',
            ({ diagnostic }) =>
              Effect.logError('IMAP history page failed:', diagnostic),
          ),
        );
        if (forgotten || lifetime !== scope.lifetime) {
          return;
        }
        if (rows !== undefined) {
          replacements.set(name, rows);
        }
      }
    }
    return reads;
  });

  // Opens the cache through `read`: the connection's own open, or one several connections share.
  const readCache = Effect.fnUntraced(function* (
    read: () => Promise<unknown>,
    previous?: Readonly<{
      scope: Scope & { readonly revision: number };
      history: PageReads;
    }>,
  ) {
    const started = lifetime;
    const cache = yield* decoded(read, decodeCache);
    if (forgotten || started !== lifetime) {
      return;
    }
    // Only an absent cache starts a listing; preserve an unreadable document for later recovery.
    const stored: ImapDocument =
      cache.document === null
        ? { version: 1, folders: [], mailboxes: [] }
        : yield* decodeDocument(cache.document).pipe(
            Effect.mapError(malformed),
          );
    yield* checkQueue(stored);
    const scope = {
      address: cache.address,
      generation: cache.generation,
      ...(cache.owner === undefined ? {} : { owner: cache.owner }),
      revision: cache.revision,
      lifetime,
    };
    // On the same revision, read only pages revealed during the cache recheck.
    const unchanged =
      previous?.scope.revision === scope.revision &&
      currentGeneration(scope) &&
      sameMailbox(previous.scope, scope);
    const history = yield* reopenHistory(
      scope,
      stored,
      unchanged ? previous.history : undefined,
    );
    if (history !== undefined) {
      return {
        scope,
        stored,
        history,
        verified: cache.availability === undefined,
      };
    }
  });
  const openCacheWith = Effect.fnUntraced(function* (
    read: () => Promise<unknown>,
  ) {
    let cache = yield* readCache(read);
    // A second commit can remove a replacement during the read. Check once.
    if (
      cache &&
      cache.history.attempted.size !== cache.history.replacements.size
    ) {
      cache = yield* readCache(read, cache);
    }
    if (cache === undefined) {
      return;
    }
    const { scope, stored } = cache;
    opened = scope;
    interrupted = false;
    document = stored;
    retireSuperseded();
    adoptWritten(cache.history.replacements);
    refreshSearched();
    // Reopening refreshes no other folder, so one whose last read failed keeps saying so.
    const previous = new Map(folderViews);
    folderViews.clear();
    for (const { name, cache: folder } of stored.mailboxes) {
      const last = previous.get(name);
      folderViews.set(name, {
        kind: 'ready',
        messages: folder.messages,
        status: last?.kind === 'ready' ? last.status : 'current',
      });
    }
    // Keep shown evicted rows and failed first reads until their folder is read or retired;
    // access-closing failures have already cleared every view.
    for (const [name, view] of previous) {
      if (view.kind !== 'loading' && !folderViews.has(name)) {
        folderViews.set(name, view);
      }
    }
    yield* restoreRelocations(stored);
    return cache.verified;
  });
  // Tells the attachment downloads whether opening failed for a reason other than a restore still
  // verifying the mailbox.
  const openWith = (read: () => Promise<unknown>) =>
    openCacheWith(read).pipe(
      Effect.tap(() =>
        Effect.sync(() => {
          cacheOpened(false);
        }),
      ),
      Effect.tapError(({ kind }) =>
        Effect.sync(() => {
          cacheOpened(kind !== 'invalidated');
        }),
      ),
    );
  const open = openWith(() => native.openMailbox());

  const writeDocument = Effect.fnUntraced(function* (
    scope: Scope & { readonly revision: number },
    stored: ImapDocument,
    history?: HistoryWrite,
  ) {
    const text = yield* encodeDocument(stored).pipe(Effect.mapError(malformed));
    return yield* decoded(
      () => native.commitMailbox(scope, scope.revision, text, history),
      decodeCommit,
    );
  });

  const commit = Effect.fnUntraced(function* (
    next: ImapDocument,
    history?: HistoryWrite,
    written?: ReadonlyMap<string, readonly ImapMessage[]>,
  ) {
    const scope = opened;
    if (scope === undefined || forgotten) {
      return yield* new ImapFailure({
        kind: 'invalidated',
        cause: 'closed',
        diagnostic: 'Inbox closed',
      });
    }
    const { relocations: _saved, ...rest } = next;
    const stored =
      receipts.held().length === 0
        ? rest
        : { ...rest, relocations: receipts.held() };
    const { revision } = yield* writeDocument(scope, stored, history);
    if (!forgotten) {
      opened = { ...scope, revision };
      document = next;
      retireSuperseded();
      if (written !== undefined) {
        adoptWritten(written);
      }
      refreshSearched();
    }
    return { revision, stored };
  });

  // Keeps the relocations the opened cache saved, in their order, then this run's others, which it
  // saves at once so they outlast a relaunch, and hands them on. One already kept repeats
  // harmlessly: no Pin remains under its `from`.
  function restoreRelocations(stored: ImapDocument) {
    return Effect.gen(function* () {
      // A subscriber may have forgotten the Inbox while it opened.
      if (forgotten) {
        return;
      }
      const unsaved = receipts.restore(stored.relocations ?? []);
      if (unsaved.length > 0) {
        // Another window's commit reopens the cache to save them again; another failure leaves
        // them to the next commit.
        yield* commit(stored).pipe(
          Effect.catchIf(
            ({ kind }) => kind !== 'conflict',
            () => Effect.void,
          ),
        );
      }
      receipts.hand();
    });
  }

  // A refreshed listing retires the cache and views of folders the server no longer offers, so
  // pruning stops keeping their bodies. The Inbox always stays, and so do the cache and views of a
  // folder the listing leaves out that a LIST the native listing may have skipped would match; only
  // listed folders carry roles.
  const acceptListing = Effect.fnUntraced(function* (
    current: ImapDocument,
    {
      folders,
      skippable,
      ...capabilities
    }: Readonly<
      {
        folders: ImapDocument['folders'];
        skippable: readonly string[];
      } & ImapCapabilities
    >,
  ) {
    const kept = retainedFolders(folders, skippable);
    const next: ImapDocument = {
      ...current,
      folders,
      capabilities,
      mailboxes: current.mailboxes.filter(({ name }) => kept(name)),
      ...(current.history === undefined
        ? {}
        : {
            history: current.history.filter(({ folder }) => kept(folder)),
          }),
    };
    // A retired folder's history segments leave with it.
    yield* commit(
      next,
      next.history?.length === current.history?.length
        ? undefined
        : { segments: {}, keep: historySegmentNames(next) },
    );
    for (const name of [...settled.keys(), ...skipped]) {
      if (!kept(name)) {
        settled.delete(name);
        skipped.delete(name);
      }
    }
    for (const name of folderViews.keys()) {
      if (!kept(name)) {
        folderViews.delete(name);
      }
    }
  });

  // Bodies of messages that no cached folder lists, no view still shows and no history keeps leave
  // the device, so expunged or reset mail never crowds out bodies that stay listed. Open readers'
  // and the recent working set's bodies stay protected as far as they fit. A skipped prune happens
  // after the next folder read.
  const pruneBodies = Effect.gen(function* () {
    const scope = opened;
    if (scope === undefined || document === undefined) {
      return;
    }
    const cached = new Set(document.mailboxes.map(({ name }) => name));
    // A cached folder's document is authoritative; only an evicted folder's shown rows add to it.
    const kept = new Set(
      [
        ...document.mailboxes.flatMap(({ cache }) => cache.messages),
        ...[...folderViews].flatMap(([name, view]) =>
          view.kind === 'ready' && !cached.has(name) ? view.messages : [],
        ),
      ].map(({ id }) => id),
    );
    for (const id of historyBodies(document)) {
      kept.add(id);
    }
    const { protectedIds } = yield* bodyProtection;
    yield* call(() =>
      native.retainMessageBodies(scope, [...kept], protectedIds),
    ).pipe(
      Effect.andThen(shared.cache.changed),
      Effect.catchIf(
        (failure) => !changesAccess(failure.kind),
        ({ kind, diagnostic }) =>
          expected(kind) || kind === 'conflict'
            ? Effect.void
            : Effect.logError(
                'IMAP message bodies were not pruned:',
                diagnostic,
              ),
      ),
    );
  });

  // An Undo whose move the server applied finishes once the folder it returns to is read again.
  const retireRestorations = (folder: string) => {
    for (const [id, restoration] of restoring) {
      if (
        restoration.destination === folder &&
        !changes().some((change) => change.id === id)
      ) {
        restoring.delete(id);
      }
    }
  };
  // The folder's envelopes, with whom they were addressed to only in the Sent folder.
  const addressed = (folder: string, envelopes: readonly Envelope[]) =>
    imapOwnFolder(document?.folders ?? [], 'sent') === folder
      ? envelopes
      : envelopes.map((envelope) => Struct.omit(envelope, ['recipients']));
  // The Inbox's arrivals from the checkpoint up to the oldest of the newest window `listed`, when
  // more than it keeps arrived, read only for Blocked Sender screening. History reads page them by
  // UID, newest first and at most a window at a time, so mail expunged meanwhile shifts nothing.
  const readEarlier = Effect.fnUntraced(function* (
    scope: Scope,
    folder: string,
    {
      uidValidity,
      checkpoint,
      listed,
    }: Readonly<{
      uidValidity: number;
      checkpoint: number;
      listed: readonly Envelope[];
    }>,
  ) {
    const earlier: ImapMessage[] = [];
    if (
      arrived === undefined ||
      folder !== inboxFolder ||
      listed.length === 0
    ) {
      return earlier;
    }
    // UIDs start at 1; a server that omits UIDNEXT leaves a checkpoint of 0.
    const floor = Math.max(1, checkpoint);
    const pageBelow = (below: number) =>
      call(() =>
        native.imapHistory(scope, {
          folder,
          above: floor,
          below,
          limit: window,
          known: [],
        }),
      ).pipe(
        Effect.flatMap((reply) =>
          decodeHistoryRead(reply).pipe(Effect.mapError(malformed)),
        ),
      );
    let below = Math.min(...listed.map(({ uid }) => uid));
    while (below > floor) {
      const end = below;
      const page = yield* pageBelow(end);
      // A new UIDVALIDITY lists the folder afresh next time; a cursor that does not move ends.
      if (page.uidValidity !== uidValidity || page.below >= end) {
        break;
      }
      earlier.push(
        ...addressed(folder, page.messages)
          .filter(({ uid }) => uid >= floor && uid < end)
          .map((message) => listedMessage(folder, uidValidity, message)),
      );
      ({ below } = page);
    }
    return earlier;
  });
  // Reads what changed in the folder since the cached checkpoint, or its newest messages afresh
  // without one at the folder's UIDVALIDITY.
  const readFolder = Effect.fnUntraced(function* (
    scope: Scope,
    request: Readonly<{ session: string; folder: string }>,
    cached: FolderCache | undefined,
  ) {
    const session = { session: request.session };
    const selection = yield* call(() =>
      native.imapExamine(scope, request),
    ).pipe(
      Effect.flatMap((reply) =>
        decodeSelection(reply).pipe(Effect.mapError(malformed)),
      ),
    );
    const envelopes = (
      range: Parameters<NativeImapMailbox['imapEnvelopes']>[1],
    ) =>
      call(() => native.imapEnvelopes(scope, range)).pipe(
        Effect.flatMap((reply) =>
          decodeEnvelopes(reply).pipe(Effect.mapError(malformed)),
        ),
        Effect.map(({ messages }) => addressed(request.folder, messages)),
      );
    const newest =
      selection.messages === 0
        ? Effect.succeed([])
        : envelopes({ ...session, newest: window, total: selection.messages });
    if (cached === undefined || cached.uidValidity !== selection.uidValidity) {
      const messages = yield* newest;
      return {
        uidValidity: selection.uidValidity,
        uidNext: Math.max(selection.uidNext, uidAfter(messages)),
        reset: true,
        total: selection.messages,
        examinedNext: selection.uidNext,
        messages,
        flags: [],
      } satisfies FolderRead;
    }
    const known = cached.messages.map(({ uid }) => uid);
    const { flags } =
      known.length === 0
        ? { flags: [] }
        : yield* call(() =>
            native.imapFlags(scope, { ...session, uids: known }),
          ).pipe(
            Effect.flatMap((reply) =>
              decodeFlags(reply).pipe(Effect.mapError(malformed)),
            ),
          );
    // Both counts bound arrivals still present: old uncached messages inflate the folder count,
    // while arrivals expunged before this read inflate the UIDNEXT gap.
    const next = selection.uidNext;
    const unlisted = Math.max(0, selection.messages - flags.length);
    const remaining =
      next === 0
        ? unlisted
        : Math.min(unlisted, next - Math.min(next, cached.uidNext));
    let messages: readonly Envelope[] = [];
    let earlier: readonly ImapMessage[] = [];
    if (remaining > window) {
      // More arrived than the window keeps: only the newest are listed.
      messages = yield* newest;
      earlier = yield* readEarlier(scope, request.folder, {
        uidValidity: selection.uidValidity,
        checkpoint: cached.uidNext,
        listed: messages,
      });
    } else if (next === 0 || next > cached.uidNext) {
      // `UID n:*` always names the newest message, even one below n, so it is left out.
      messages = (yield* envelopes({
        ...session,
        from: Math.max(1, cached.uidNext),
      })).filter(({ uid }) => uid >= cached.uidNext);
    }
    return {
      uidValidity: selection.uidValidity,
      uidNext: Math.max(next, cached.uidNext, uidAfter(messages)),
      reset: false,
      total: selection.messages,
      examinedNext: selection.uidNext,
      messages,
      flags,
      earlier,
    } satisfies FolderRead;
  });
  const missingSegment = new ImapFailure({
    kind: 'failed',
    cause: 'segment',
    diagnostic: 'history segment missing',
  });
  // A checkpoint's segment must be readable before an expunge check can replace it.
  const readSegment = (scope: Scope, name: string) =>
    storedSegment(scope, name).pipe(
      Effect.flatMap(
        Option.match({
          onNone: () => Effect.fail(missingSegment),
          onSome: Effect.succeed,
        }),
      ),
    );
  // Stop once no unread segment can change the page. A changed folder or checkpoint
  // invalidates the pending read, including while it waits behind a search.
  const readPage = (name: string, count: number) => {
    const scope = opened;
    const cache = cacheOf(name);
    const history = searchableHistory(name);
    if (scope === undefined || history === undefined || cache === undefined) {
      return Effect.void;
    }
    const current = () =>
      owns(scope) &&
      cacheOf(name) === cache &&
      searchableHistory(name) === history;
    return searchReads.withPermit(
      Effect.gen(function* () {
        if (!current()) {
          return;
        }
        const page = paged.get(name);
        const read = new Map(searchedSegments.get(name));
        const select = () => {
          const saved = searchedHistory(document, name, { read, gone }).filter(
            ({ id }) => !page?.has(id),
          );
          return newestFirst(projected(saved, changes())).slice(0, count);
        };
        // Include held segments even when the search has already read past the page.
        // Another copy of a candidate can record that it left the folder.
        const unread = pageSegments(history).filter(
          (segment) => !read.has(segment.name),
        );
        let next: readonly ImapMessage[] | undefined = undefined;
        for (const { name: segment, newest } of unread) {
          // Unindexed segments all need reading before we can choose a cutoff.
          if (newest !== undefined) {
            const candidates = select();
            const cutoff = candidates[count - 1];
            if (cutoff && newest < cutoff.receivedAt) {
              next = candidates;
              break;
            }
          }
          const rows = yield* readSegment(scope, segment);
          if (!current()) {
            return;
          }
          read.set(segment, rows);
        }
        next ??= select();
        if (next.length > 0) {
          paged.set(
            name,
            new Set([...(page ?? []), ...next.map(({ id }) => id)]),
          );
          searchedSegments.set(name, read);
          keepPage(name);
          render();
        }
      }).pipe(
        Effect.catchTag('ImapFailure', (failure) => {
          if (!owns(scope) || expected(failure.kind)) {
            return Effect.void;
          }
          return closesAccess(failure.kind)
            ? historyAccessFailed(scope, failure)
            : Effect.logError('IMAP history page failed:', failure.diagnostic);
        }),
      ),
    );
  };
  // The folder's downloaded rows as `revised`: each segment that holds one, saved under a new name.
  // A segment a saved search holds is not read again. A missing or damaged segment must not hold up
  // the commit; a locked store does.
  const revisedSegments = Effect.fnUntraced(function* (
    scope: Scope,
    { folder, uidValidity }: Pick<ImapMessage, 'folder' | 'uidValidity'>,
    revised: ReadonlyMap<number, (message: ImapMessage) => ImapMessage>,
  ) {
    const names = new Map<string, string>();
    const segments: Record<string, string> = {};
    const rows = new Map<string, readonly ImapMessage[]>();
    const held = searchedSegments.get(folder);
    const history = document?.history?.find(
      (saved) => saved.folder === folder && saved.uidValidity === uidValidity,
    );
    // Mail from the history's UIDNEXT on was not downloaded yet.
    const remaining = new Set(
      [...revised.keys()].filter((uid) => uid < (history?.top ?? 0)),
    );
    for (const { name: replaced } of history?.segments ?? []) {
      if (remaining.size === 0) {
        break;
      }
      const messages =
        held?.get(replaced) ??
        (yield* readSegment(scope, replaced).pipe(
          Effect.catchIf(
            ({ kind }) => kind === 'failed' || kind === 'retry',
            () => Effect.succeed<readonly ImapMessage[]>([]),
          ),
        ));
      if (messages.some(({ uid }) => revised.has(uid))) {
        const name = yield* segmentName;
        const rewritten = messages.map((message) => {
          remaining.delete(message.uid);
          return revised.get(message.uid)?.(message) ?? message;
        });
        names.set(replaced, name);
        rows.set(name, rewritten);
        segments[name] = yield* encodeSegment(rewritten).pipe(
          Effect.mapError(malformed),
        );
      }
    }
    return { names, segments, rows } satisfies RevisedSegments;
  });
  // Commits with the revised segments in place of those they replace. A message that left the
  // history takes its kept body with it.
  const commitRevised = (next: ImapDocument, revised: RevisedSegments) => {
    const { names, segments, rows } = revised;
    if (names.size === 0) {
      return commit(next);
    }
    const rewritten: ImapDocument = {
      ...next,
      history: withoutLeftBodies(
        (next.history ?? []).map((history) => ({
          ...history,
          segments: history.segments.map((segment) => ({
            ...segment,
            name: names.get(segment.name) ?? segment.name,
          })),
        })),
        rows.values(),
      ),
    };
    return commit(
      rewritten,
      { segments, keep: historySegmentNames(rewritten) },
      rows,
    );
  };
  const synchronizeFolder = Effect.fnUntraced(function* (name: string) {
    const scope = opened;
    if (scope === undefined || document === undefined) {
      return;
    }
    const cached = cacheOf(name);
    const started = DateTime.formatIso(yield* DateTime.now);
    const read = yield* withSession(scope, (session) =>
      readFolder(scope, { ...session, folder: name }, cached),
    );
    const changed = yield* revisedSegments(
      scope,
      { folder: name, uidValidity: read.uidValidity },
      revisions(cached, read),
    );
    if (forgotten || document === undefined) {
      return;
    }
    const current = document;
    const others = current.mailboxes.filter((entry) => entry.name !== name);
    const inbox = others.filter((entry) => entry.name === inboxFolder);
    const rest = others.filter((entry) => entry.name !== inboxFolder);
    const entry = {
      name,
      cache: {
        ...applyFolderRead(name, cached, read),
        synchronizedAt: started,
      },
    };
    // A new UIDVALIDITY retires the folder's history at once, and its new history begins: an
    // evicted cache would leave no sign that the old rows no longer name the folder's mail.
    const history = (current.history ?? []).filter(
      (saved) =>
        saved.folder !== name || saved.uidValidity === read.uidValidity,
    );
    const retired = history.length !== (current.history ?? []).length;
    const next: ImapDocument = {
      ...current,
      mailboxes:
        name === inboxFolder
          ? [entry, ...rest]
          : [...inbox, entry, ...rest].slice(0, cachedFolders + 1),
      ...(retired ? { history } : {}),
    };
    yield* retired && changed.names.size === 0
      ? commit(next, { segments: {}, keep: historySegmentNames(next) })
      : commitRevised(next, changed);
    if (retired) {
      settled.delete(name);
    }
    retireRestorations(name);
    movedInto.delete(name);
    if (name === inboxFolder) {
      // Shows the new mail, and the folders and capabilities just listed, before reporting it.
      render();
      const { listed, earlier } = arrivedMessages(cached, read, entry.cache);
      yield* reportArrivals(arrived, listed, earlier);
    }
    yield* pruneBodies;
  });

  // A restore renews the native generation, so work from before it is invalidated; an open Inbox
  // keeps its saved mail, says so once, and reopens when `resume` follows the restore, as a Gmail
  // Inbox does.
  const keepsShown = (kind: ImapFailure['kind']) =>
    kind === 'invalidated' && document !== undefined;
  // A removed device purged its data; the account page, not the Inbox, explains it. Locked storage
  // and transient or refused server access are expected; anything else is logged.
  function loadFailed({ kind, diagnostic }: Failure) {
    if (forgotten) {
      return Effect.void;
    }
    if (keepsShown(kind)) {
      if (!interrupted) {
        interrupted = true;
        render('retry');
      }
      return Effect.void;
    }
    if (closesAccess(kind)) {
      interrupted = false;
      originalIds = new Map();
      restoring.clear();
      authenticationRejected = false;
      settled.clear();
      skipped.clear();
      lifetime += 1;
      opened = undefined;
      document = undefined;
      folderViews.clear();
      found.clear();
      gone.clear();
      forgetSearched();
      selectionReference = undefined;
      discardAttachments();
      remoteContent.releaseAll();
      bodies.clear();
      bodyTexts.forget();
      documents.clear();
      viewBodies.clear();
      reservations.clear();
      shared.images.delete(imageOwner);
      shared.waiting.delete(imageOwner);
      state = { kind: kind === 'locked' ? 'locked' : 'failed' };
      notify();
      shared.released(imageOwner);
      if (kind === 'revoked') {
        removed?.();
      }
      return Effect.void;
    }
    if (opened === undefined || document === undefined) {
      state = { kind: 'failed' };
      notify();
      return Effect.logError('IMAP Inbox could not open:', diagnostic);
    }
    render(statusOf(kind));
    return expected(kind)
      ? Effect.void
      : Effect.logError('IMAP synchronization failed:', diagnostic);
  }

  // What the notice says once the server answered: a refusal replaces it unless opening asked for
  // the change, and a move the server mapped to a new UID can be undone from there.
  const announce = (change: ImapPending, answer: Answer) => {
    const { action, message } = change;
    if (applied(answer) || change.quiet === true) {
      const restore = movedTo(change, answer);
      if (restore !== undefined) {
        noticed = noticed?.map((entry) =>
          entry.id === change.id ? { ...entry, restore } : entry,
        );
      }
      return;
    }
    notice = {
      kind: 'rejected',
      action,
      message,
    };
    noticed = undefined;
  };

  // Still the cache generation the caller read from; commits change only its revision.
  const current = (scope: Scope) =>
    !forgotten && scope.lifetime === lifetime && currentGeneration(scope);
  const requireCurrent = (scope: Scope) =>
    current(scope) ? Effect.void : Effect.fail(changedOwner);

  // Another action can drain an offline retry before load refreshes LIST.
  // Only an explicit retry rechecks the role. An original COPY is already underway.
  const recheckCopyRole = Effect.fnUntraced(function* (
    scope: Scope,
    session: Readonly<{ session: string }>,
    head: ImapPending,
  ) {
    const target = moveRole(head);
    if (
      target === undefined ||
      initialAttempt(head.message.id, head.action).copied === undefined
    ) {
      return;
    }
    const listed = yield* decoded(
      () => native.imapListFolders(scope, session),
      decodeListedFolders,
    );
    const { folders } = folderListing(listed.folders, []);
    const matches = () =>
      imapRoleFolder(withChosenRoles(folders, chosen), target.role) ===
      target.destination;
    if (!matches()) {
      return yield* refusal('rejected', 'Folder role changed');
    }
    return matches;
  });

  // The bridge reports a tagged EXAMINE refusal as unavailable. Only a
  // fresh LIST that covers the folder can distinguish removal from a retry.
  const examineCopyFolder = (
    scope: Scope,
    session: Readonly<{ session: string }>,
    folder: string,
  ) =>
    decoded(
      () => native.imapExamine(scope, { ...session, folder }),
      decodeSelection,
    ).pipe(
      Effect.catchIf(
        ({ cause }) => rejectionCode(cause) === 'unavailable',
        (failure) =>
          Effect.gen(function* () {
            const listed = yield* decoded(
              () => native.imapListFolders(scope, session),
              decodeListedFolders,
            );
            const { folders } = folderListing(listed.folders, []);
            if (retainedFolders(folders, listed.skippable ?? [])(folder)) {
              return yield* failure;
            }
            return yield* refusal('missing', 'Folder no longer selectable');
          }),
      ),
    );

  const flagsOf = Effect.fnUntraced(function* (
    scope: Scope,
    session: Readonly<{ session: string }>,
    uid: number,
  ) {
    const { flags } = yield* decoded(
      () => native.imapFlags(scope, { ...session, uids: [uid] }),
      decodeFlags,
    );
    return flags.find((entry) => entry.uid === uid)?.flags;
  });

  // Applies one saved change in a session of its own. A change command is sent only once SELECT
  // confirms the folder's UIDVALIDITY and the message is still there; a saved copy receipt
  // finishes its move by deleting only the source.
  const apply = (
    scope: Scope,
    head: ImapPending,
    rest: readonly ImapPending[],
  ) =>
    withSession(scope, (session) =>
      Effect.gen(function* () {
        const { message, action, copied } = head;
        // The copied destination is only read, so it is examined; a read-only folder still
        // proves the copy. The source is selected for the change.
        const enter = Effect.fnUntraced(function* (
          folder: string,
          uidValidity: number,
          read: boolean,
        ) {
          const entered = yield* (
            read
              ? examineCopyFolder(scope, session, folder)
              : decoded(
                  () => native.imapSelect(scope, { ...session, folder }),
                  decodeSelected,
                )
          ).pipe(
            // A native selection failure can mean UIDVALIDITY was omitted.
            // Only a decoded mismatch proves that the saved UID is stale.
            Effect.catchIf(
              ({ kind }) => copied !== undefined && kind === 'changed',
              () => Effect.fail(refusal('interrupted', 'Missing UIDVALIDITY')),
            ),
          );
          if (entered.uidValidity !== uidValidity) {
            return yield* refusal('changed', 'Folder UIDVALIDITY changed');
          }
        });
        const store = (flag: 'seen' | 'flagged' | 'deleted', set: boolean) =>
          decoded(
            () =>
              native.imapStore(scope, {
                ...session,
                uid: message.uid,
                flag,
                set,
              }),
            decodeEmpty,
          );

        // Moves the message, or copies it and later deletes the source, as the server allows.
        const relocate = Effect.fnUntraced(function* (
          destination: string,
          matchesRole?: () => boolean,
        ) {
          const { capabilities } = yield* decoded(
            () => native.imapCapabilities(scope, session),
            decodeCapabilities,
          );
          const advertised = new Set(
            capabilities.map((name) => name.toUpperCase()),
          );
          yield* requireCurrent(scope);
          // Without MOVE, only UIDPLUS can delete the source alone after its copy.
          if (
            !advertised.has('UIDPLUS') &&
            (copied !== undefined || !advertised.has('MOVE'))
          ) {
            return yield* refusal(
              'unsupported',
              'Server lacks MOVE and UIDPLUS',
            );
          }
          if (copied !== undefined) {
            // The chosen Spam or Trash folder can change during SELECT or FLAGS.
            if (matchesRole && !matchesRole()) {
              return yield* refusal('rejected', 'Folder role changed');
            }
            yield* store('deleted', true);
            yield* requireCurrent(scope);
            yield* decoded(
              () => native.imapExpunge(scope, { ...session, uid: message.uid }),
              decodeEmpty,
            );
            // UID EXPUNGE can succeed without removing the message when
            // another client cleared its deletion flag after STORE.
            const remaining = yield* flagsOf(scope, session, message.uid);
            return remaining === undefined
              ? ({ outcome: 'moved', ...copied } as const)
              : yield* rejectCopy(remaining);
          }
          // A Profile change during preflight leaves a retryable intent. Only
          // persist the no-replay marker when the move is ready to dispatch.
          if (document === undefined) {
            return yield* changedOwner;
          }
          const { revision, stored } = yield* commit({
            ...document,
            pending: [{ ...head, attempts: 1 }, ...rest],
          });
          if (!current(scope)) {
            // No command left this worker. Undo only our marker, against its
            // exact revision and generation, without reopening the old Inbox.
            yield* writeDocument(
              { ...scope, revision },
              { ...stored, pending: [head, ...rest] },
            );
            return yield* changedOwner;
          }
          const request = {
            ...session,
            uid: message.uid,
            destination,
          };
          if (advertised.has('MOVE')) {
            const receipt = yield* decoded(
              () => native.imapMove(scope, request),
              decodeReceipt,
            );
            return { outcome: 'moved', ...receipt } as const;
          }
          // The caller saves this receipt before requesting the source's deletion.
          const receipt = yield* decoded(
            () => native.imapCopy(scope, request),
            decodeReceipt,
          );
          if (receipt.uidValidity === undefined || receipt.uid === undefined) {
            return yield* refusal('interrupted', 'COPY reported no COPYUID');
          }
          return {
            outcome: 'copied',
            uidValidity: receipt.uidValidity,
            uid: receipt.uid,
          } as const;
        });

        let copyProblem: 'missing' | 'deleted' | undefined = undefined;
        let matchesRole: (() => boolean) | undefined = undefined;
        if (moves(action) && copied !== undefined) {
          matchesRole = yield* recheckCopyRole(scope, session, head);
          yield* enter(action.destination, copied.uidValidity, true);
          const flags = yield* flagsOf(scope, session, copied.uid);
          if (flags === undefined) {
            copyProblem = 'missing';
          } else if (flags.some(deleted)) {
            copyProblem = 'deleted';
          }
        }
        yield* enter(message.folder, message.uidValidity, false);
        const source = yield* flagsOf(scope, session, message.uid);
        if (source === undefined) {
          return copied === undefined || copyProblem !== undefined
            ? ({ outcome: 'absent' } as const)
            : ({ outcome: 'moved', ...copied } as const);
        }
        if (copyProblem !== undefined) {
          return yield* rejectCopy(source, copyProblem === 'missing');
        }
        yield* requireCurrent(scope);
        if (!moves(action)) {
          const { flag, set } = flagStores[action.kind];
          yield* store(flag, set);
          return { outcome: 'stored' } as const;
        }
        return yield* relocate(action.destination, matchesRole);
      }).pipe(
        Effect.tap((answer) =>
          Effect.sync(() => {
            confirm(head, answer);
          }),
        ),
      ),
    );

  // A refused destination check or EXPUNGE can leave a deleted source.
  // Read its exact generation and UID before retiring the continuation.
  const refusedCopy = (scope: Scope, head: ImapPending) =>
    withSession(scope, (session) =>
      Effect.gen(function* () {
        const { message } = head;
        const selected = yield* examineCopyFolder(
          scope,
          session,
          message.folder,
        ).pipe(
          Effect.catchIf(
            ({ kind }) => kind === 'missing',
            () => Effect.undefined,
          ),
        );
        if (selected?.uidValidity !== message.uidValidity) {
          return { outcome: 'absent' } as const;
        }
        const source = yield* flagsOf(scope, session, message.uid);
        if (source === undefined) {
          return { outcome: 'absent' } as const;
        }
        return yield* rejectCopy(source);
      }),
    );

  // Sends one saved change; an unmapped move remains recorded if its result is uncertain. Resolves
  // undefined, sending nothing, for a change an Undo withdrew after it was chosen.
  const send = Effect.fnUntraced(
    function* (scope: Scope, head: ImapPending, rest: readonly ImapPending[]) {
      const { action } = head;
      sending = head.id;
      if (withdrawals.has(head.id)) {
        return undefined;
      }
      render();
      return yield* apply(scope, head, rest).pipe(
        Effect.catchIf(
          ({ kind }) => refused(kind),
          (): Effect.Effect<Answer, ImapFailure> =>
            head.copied === undefined
              ? Effect.succeed({ outcome: 'refused' })
              : refusedCopy(scope, head).pipe(
                  Effect.tap((answer) =>
                    Effect.sync(() => {
                      confirm(head, answer);
                    }),
                  ),
                ),
        ),
        Effect.tapError(({ kind }) =>
          moves(action) &&
          head.copied === undefined &&
          // A refused oversized reply comes only from a read before the change.
          (kind === 'retry' ||
            kind === 'authentication' ||
            kind === 'too-large') &&
          document !== undefined
            ? commit({
                ...document,
                pending: [{ ...head, attempts: 0 }, ...rest],
              })
            : Effect.void,
        ),
      );
    },
    Effect.ensuring(
      Effect.sync(() => {
        sending = undefined;
      }),
    ),
  );

  // Saves local intents and withdrawals before the cache's queue may dispatch.
  const saveQueued = Effect.gen(function* () {
    while (queued.length > 0 || withdrawals.size > 0) {
      if (document === undefined) {
        return;
      }
      const taken = queued;
      const withdrawn = withdrawals;
      // A change already dispatched is never withdrawn.
      const durable = (document.pending ?? []).filter(
        ({ id, attempts }) => !withdrawn.has(id) || attempts > 0,
      );
      // A commit whose reply was lost already saved some of them.
      const known = new Set(durable.map(({ id }) => id));
      yield* commit({
        ...document,
        pending: [...durable, ...taken.filter(({ id }) => !known.has(id))],
      });
      queued = queued.filter((change) => !taken.includes(change));
      withdrawals = new Set(
        [...withdrawals].filter((id) => !withdrawn.has(id)),
      );
    }
  });

  const settleViews = (change: ImapPending, answer: Answer) => {
    // Opened and evicted folders have their own snapshots, which must settle with the cache.
    const view = folderViews.get(change.message.folder);
    if (view?.kind === 'ready') {
      folderViews.set(change.message.folder, {
        ...view,
        messages: settledMessages(view.messages, change, answer),
      });
    }
    const shown = readerRows.get(change.message.id);
    if (shown !== undefined) {
      const [retained] = settledMessages([shown], change, answer);
      if (retained === undefined) {
        readerRows.delete(change.message.id);
        readerSegments.delete(change.message.id);
      } else {
        readerRows.set(change.message.id, retained);
      }
    }
    const searched = found.get(change.message.id);
    if (searched !== undefined) {
      const [retained] = settledMessages([searched], change, answer);
      if (retained === undefined) {
        found.delete(change.message.id);
      } else {
        found.set(change.message.id, retained);
      }
    }
  };

  // Tells `relocated` where a move the server applied left its message.
  const reportMoved = (change: ImapPending, answer: Answer) => {
    if (receipts.follows && deliveredTo(change, answer) !== undefined) {
      const to = movedId(change, answer);
      receipts.add({
        from: change.message.id,
        ...(to === undefined ? {} : { to }),
      });
      receipts.hand();
    }
  };

  // Commits the answer. The downloaded row of a message that left its folder keeps no recipients;
  // that of one whose flag changed keeps the change, which saved search shows once the cache no
  // longer lists it.
  const commitSettled = Effect.fnUntraced(function* (
    change: ImapPending,
    answer: Answer,
  ) {
    const scope = opened;
    const { action, message } = change;
    let revise: ((row: ImapMessage) => ImapMessage) | undefined = undefined;
    if (leftFolder(answer)) {
      revise = withoutRecipients;
    } else if (answer.outcome === 'stored' && !moves(action)) {
      revise = (row) => withFlag(row, action);
    }
    const row =
      scope === undefined || revise === undefined
        ? undefined
        : yield* revisedSegments(
            scope,
            message,
            new Map([[message.uid, revise]]),
          );
    if (document === undefined) {
      return yield* new ImapFailure({
        kind: 'invalidated',
        cause: 'closed',
        diagnostic: 'Inbox closed',
      });
    }
    const answered = settle(document, change, answer);
    // A message that left its folder takes its kept body with it, even when its segment was unread.
    const next: ImapDocument =
      revise === withoutRecipients
        ? {
            ...answered,
            history: withoutLeftBodies(answered.history ?? [], [
              [withoutRecipients(message)],
            ]),
          }
        : answered;
    return yield* row === undefined ? commit(next) : commitRevised(next, row);
  });

  const acceptAnswer = Effect.fnUntraced(function* (
    head: ImapPending,
    rest: readonly ImapPending[],
    answer: Answer,
  ) {
    if (forgotten || document === undefined) {
      return undefined;
    }
    if (answer.outcome === 'copied') {
      // The copy is in its destination even if deleting the source later fails.
      if (moves(head.action)) {
        movedInto.add(head.action.destination);
      }
      yield* commit({
        ...document,
        pending: [
          {
            ...head,
            attempts: 1,
            copied: { uidValidity: answer.uidValidity, uid: answer.uid },
          },
          ...rest,
        ],
      });
      return {};
    }
    if (
      answer.outcome === 'refused' &&
      !answer.copyMissing &&
      head.copied !== undefined &&
      head.owner === undefined
    ) {
      // Keep the receipt on its original intent. No Profile can adopt it.
      yield* commit({
        ...document,
        pending: [{ ...head, discardOnly: true }, ...rest],
      });
      render();
      return undefined;
    }
    const delivered = deliveredTo(head, answer);
    if (delivered !== undefined) {
      movedInto.add(delivered);
    }
    yield* commitSettled(head, answer);
    if (!applied(answer)) {
      restoring.delete(head.id);
    }
    const moved = movedId(head, answer);
    if (moved !== undefined) {
      originalIds = new Map([
        ...originalIds,
        [moved, originalIds.get(head.message.id) ?? head.message.id],
      ]);
    }
    settleViews(head, answer);
    announce(head, answer);
    render();
    return { delivered };
  });

  // Sends the oldest saved change and keeps its answer. Resolves the folder a move delivered to,
  // or undefined once nothing remains to send.
  const sendNext = Effect.gen(function* () {
    yield* saveQueued;
    const scope = opened;
    const [head, ...rest] = document?.pending ?? [];
    if (head === undefined || scope === undefined) {
      return undefined;
    }
    if (blockedChange() !== undefined) {
      render();
      return undefined;
    }
    const target = moveRole(head);
    const remapped =
      head.attempts === 0 &&
      target !== undefined &&
      imapRoleFolder(roleFolders(document?.folders ?? []), target.role) !==
        target.destination;
    const answered = Effect.gen(function* () {
      const answer = remapped
        ? ({ outcome: 'refused' } as const)
        : yield* send(scope, head, rest);
      // The server moved the message even when the Inbox closed meanwhile or saving that fails.
      if (answer !== undefined) {
        reportMoved(head, answer);
      }
      return answer;
    });
    // No Inbox of the connection hands a receipt until this move's answer says where it left its
    // message.
    const answer = yield* moves(head.action)
      ? receipts.answer(answered)
      : answered;
    // The next save removes a withdrawn change.
    return answer === undefined ? {} : yield* acceptAnswer(head, rest, answer);
  });

  // Sends saved changes in order until none remain or the server cannot be reached. Cached
  // folders that received a moved message are read again afterwards, so a message moved back
  // shows there.
  const drain = Effect.gen(function* () {
    const received = new Set<string>();
    for (
      let sent = yield* sendNext;
      sent !== undefined;
      sent = yield* sendNext
    ) {
      if (sent.delivered !== undefined) {
        received.add(sent.delivered);
      }
    }
    // A completed Undo whose destination read failed still needs that read on the next drain.
    for (const [id, restoration] of restoring) {
      if (!changes().some((change) => change.id === id)) {
        received.add(restoration.destination);
      }
    }
    for (const name of [...received].filter(
      (folder) => cacheOf(folder) !== undefined,
    )) {
      yield* synchronizeFolder(name);
      showFolder(name, 'current');
    }
    render();
  });

  // Draining outside a load: a commit from another window reopens the cache once, and failures
  // leave the changes saved for the next opportunity.
  const drainNow = () =>
    runLogged(
      foreground.withPermit(
        drain.pipe(
          Effect.catchIf(
            ({ kind }) => kind === 'conflict' || kind === 'invalidated',
            () => open.pipe(Effect.andThen(drain)),
          ),
          // oxlint-disable-next-line promise/prefer-await-to-then -- Effect's typed error channel.
          Effect.catch(loadFailed),
        ),
      ),
    );

  // Shows the changes at once and saves them on this device, each its own pending change; they
  // reach the server in order. A quiet change, as opening marks mail read, keeps the latest notice
  // and its Undo; several changes made at once share one notice.
  const organize = async (
    made: ReadonlyArray<Readonly<{ message: ImapMessage; action: ImapAction }>>,
    {
      quiet = false,
      undoing,
    }: Readonly<{ quiet?: boolean; undoing?: true }> = {},
  ) => {
    const undo = undoing === undefined ? {} : { undoing };
    const started = await runLogged(
      Effect.gen(function* () {
        const [first] = made;
        if (
          first === undefined ||
          forgotten ||
          opened === undefined ||
          document === undefined
        ) {
          return false;
        }
        const entries = [];
        for (const { message, action } of made) {
          const id = `${yield* Random.nextInt}:${yield* Random.nextInt}`;
          entries.push({ id, original: message });
          queued = [
            ...queued,
            {
              id,
              action,
              message,
              ...initialAttempt(message.id, action),
              ...binding,
              ...(quiet ? { quiet: true as const } : {}),
              ...undo,
            },
          ];
          if (
            action.kind === 'restore' ||
            (undoing === true && moves(action))
          ) {
            restoring.set(id, {
              message: message.id,
              destination: action.destination,
            });
          }
        }
        if (!quiet) {
          notice = {
            kind: 'done',
            action: first.action,
            message: first.message,
            ...(made.length > 1
              ? { batch: made.map(({ message }) => message) }
              : {}),
            ...undo,
            // An Undo is final, and of the moves back to the Inbox only Not Spam offers one.
            ...(undoing !== true &&
            made.every(
              ({ message, action }) =>
                moves(action) && (action.kind !== 'restore' || inSpam(message)),
            )
              ? { undoable: true as const }
              : {}),
          };
          noticed = entries;
        }
        render();
        return true;
      }),
    );
    if (started) {
      await drainNow();
    }
  };

  // Withdraws the noticed moves the server has not received yet and moves every other message back
  // from where the server put it, as one change. Both are saved together before anything else is
  // sent, so a failed save sends neither.
  const undo = () => {
    const target = noticed;
    if (target === undefined || !undoable()) {
      return Promise.resolve();
    }
    // Of the moves back to the Inbox only Not Spam is undoable; a Move to out of Spam is restored
    // as any move.
    const kind =
      notice?.action.kind === 'restore'
        ? ('spam' as const)
        : ('restore' as const);
    const unsentIds = target.flatMap(({ id, restore }) =>
      restore === undefined ? [id] : [],
    );
    withdrawals = new Set([...withdrawals, ...unsentIds]);
    queued = queued.filter(({ id }) => !unsentIds.includes(id));
    for (const id of unsentIds) {
      restoring.delete(id);
    }
    notice = undefined;
    noticed = undefined;
    const back = target.flatMap(({ original, restore }) =>
      restore === undefined
        ? []
        : [
            {
              message: restore,
              action: { kind, destination: original.folder },
            },
          ],
    );
    if (back.length > 0) {
      return organize(back, { undoing: true });
    }
    render();
    return drainNow();
  };

  // Saves `response` in place of any record of the same invitation revision, or removes that
  // record without one. Resolves whether the mailbox's cache holds it.
  const recordResponse = (
    revision: Readonly<
      Pick<InvitationResponse, 'uid' | 'sequence' | 'recurrence'>
    >,
    response: InvitationResponse | undefined,
  ) =>
    runLogged(
      foreground.withPermit(
        Effect.gen(function* () {
          if (document === undefined || forgotten) {
            return false;
          }
          const { responses: _replaced, ...rest } = document;
          const responses = withResponse(
            document.responses,
            revision,
            response,
          );
          yield* commit(responses.length === 0 ? rest : { ...rest, responses });
          render();
          return true;
        }).pipe(Effect.orElseSucceed(() => false)),
      ),
    );

  // Discard acknowledges an unknown move outcome without replaying it; later changes may resume.
  const discardPending = (id: string) =>
    runLogged(
      foreground.withPermit(
        Effect.gen(function* () {
          const verified = yield* open;
          const head = blockedChange();
          if (head === undefined || head.id !== id || document === undefined) {
            return;
          }
          if (head.copied !== undefined) {
            // A deletion flag may have appeared since the refusal.
            const scope = opened;
            if (!verified || scope === undefined) {
              return;
            }
            yield* refusedCopy(scope, head);
            yield* requireCurrent(scope);
          }
          yield* commit({
            ...document,
            pending: (document.pending ?? []).filter(
              (change) => change.id !== head.id,
            ),
          });
          notice = undefined;
          noticed = undefined;
          yield* synchronizeFolder(head.message.folder);
          showFolder(head.message.folder, 'current');
          yield* drain;
        }).pipe(
          // oxlint-disable-next-line promise/prefer-await-to-then -- Effect's typed error channel.
          Effect.catch(loadFailed),
        ),
      ),
    );

  // Opens the cache, then reads the folder list and the Inbox. Each failure keeps what the cache
  // already shows; a conflicting commit from another window starts again from the cache once.
  const load = () =>
    runLogged(
      foreground.withPermit(
        Effect.suspend(() => {
          // Internal retries must preserve a refusal raised during this load.
          authenticationRejected = false;
          backfillPaused = false;
          return Effect.gen(function* () {
            if (forgotten) {
              return;
            }
            selectionReference = yield* DateTime.now;
            const verified = yield* open;
            render('syncing');
            if (!verified) {
              render('retry');
              return;
            }
            const scope = opened;
            if (scope !== undefined) {
              const listing = yield* withSession(scope, (session) =>
                Effect.gen(function* () {
                  const advertised = yield* decodeCapabilities(
                    yield* call(() => native.imapCapabilities(scope, session)),
                  ).pipe(Effect.mapError(malformed));
                  const listed = yield* decodeListedFolders(
                    yield* call(() => native.imapListFolders(scope, session)),
                  ).pipe(Effect.mapError(malformed));
                  return {
                    ...folderListing(listed.folders, advertised.capabilities),
                    skippable: listed.skippable ?? [],
                  };
                }),
              );
              if (document !== undefined) {
                yield* acceptListing(document, listing);
              }
            }
            yield* synchronizeFolder(inboxFolder);
            yield* drain;
            render('current');
            schedulePrefetch();
            scheduleBackfill();
          }).pipe(
            Effect.retry({
              times: 1,
              while: (failure) =>
                failure.kind === 'conflict' || failure.kind === 'invalidated',
            }),
            // oxlint-disable-next-line promise/prefer-await-to-then -- Effect's typed error channel.
            Effect.catch(loadFailed),
          );
        }),
      ),
    );

  // Shows the saved listing without asking the server, as a load starts, for an Inbox nothing has
  // opened yet; the next `load` reads it. `read` opens the cache when several connections share one
  // open. A running operation is not awaited: a load shows the saved listing itself before it asks
  // the server, and after any other, such as a folder read, the listing shows once it ends.
  const savedFrom = (opening: () => Promise<unknown>) =>
    Effect.suspend(() =>
      forgotten || state.kind !== 'loading'
        ? Effect.void
        : Effect.gen(function* () {
            selectionReference = yield* DateTime.now;
            render((yield* openWith(opening)) ? 'syncing' : 'retry');
          }).pipe(
            // oxlint-disable-next-line promise/prefer-await-to-then -- Effect's typed error channel.
            Effect.catch(loadFailed),
          ),
    );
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

  const folderFailed = (name: string) => (failure: Failure) => {
    const { kind, diagnostic } = failure;
    if (changesAccess(kind)) {
      return loadFailed(failure).pipe(
        Effect.andThen(
          Effect.sync(() => {
            if (kind === 'authentication' || keepsShown(kind)) {
              showFolder(name, statusOf(kind));
            }
          }),
        ),
      );
    }
    showFolder(name, statusOf(kind));
    return expected(kind)
      ? Effect.void
      : Effect.logError('IMAP folder failed:', diagnostic);
  };

  // Reads another folder on demand; its view shows the cached messages first.
  const openFolder = (name: string) => {
    if (forgotten) {
      return Promise.resolve();
    }
    if (name === inboxFolder) {
      return load();
    }
    showFolder(name, 'syncing');
    // Another window or process may have committed this cache since it opened; like `load`, the
    // folder read reopens it and tries once more.
    const read = Effect.fnUntraced(function* (reopen: boolean) {
      if (forgotten) {
        return;
      }
      if (reopen || opened === undefined) {
        yield* open;
      }
      yield* synchronizeFolder(name);
      showFolder(name, 'current');
    });
    return runLogged(
      foreground.withPermit(
        read(false).pipe(
          Effect.catchIf(
            (failure) =>
              failure.kind === 'conflict' || failure.kind === 'invalidated',
            () => read(true),
          ),
          // oxlint-disable-next-line promise/prefer-await-to-then -- Effect's typed error channel.
          Effect.catch(folderFailed(name)),
        ),
      ),
    );
  };

  function historyAccessFailed(scope: Scope, failure: Failure) {
    return current(scope) && closesAccess(failure.kind)
      ? loadFailed(failure)
      : Effect.void;
  }
  const listed = (id: string) =>
    document?.mailboxes.some(({ cache }) =>
      cache.messages.some((message) => message.id === id),
    ) === true;
  // A folder evicted from the cache keeps its shown rows openable until its view is replaced.
  // Search results open too, and read state shows changes not yet applied.
  const messageOf = (id: string) => {
    const shown =
      [
        ...(document?.mailboxes.flatMap(({ cache }) => cache.messages) ?? []),
        ...[...folderViews.values()].flatMap((view) =>
          view.kind === 'ready' ? view.messages : [],
        ),
      ].find((message) => message.id === id) ??
      searchedRow(id) ??
      readerRows.get(id) ??
      found.get(id);
    return shown === undefined ? undefined : projectMessage(shown);
  };
  // A folder refresh can retire a UIDVALIDITY while its saved segments or a search are being read.
  const hasCurrentUidValidity = ({
    folder,
    uidValidity,
  }: Pick<ImapMessage, 'folder' | 'uidValidity'>) =>
    uidValidity >=
    Math.max(
      cacheOf(folder)?.uidValidity ?? 0,
      document?.history?.find((entry) => entry.folder === folder)
        ?.uidValidity ?? 0,
    );
  // Holds saved messages the store does not hold yet for the reader, as search results are, and
  // renders only when that changes what is held. Each answers as the store has it, so a change
  // the server settled, which the saved history does not record, shows.
  const holdSaved = (saved: readonly ImapMessage[]) => {
    if (state.kind !== 'ready') {
      return saved;
    }
    const messages = saved.filter(hasCurrentUidValidity);
    const held = messages.filter(
      (message) => messageOf(message.id) === undefined,
    );
    for (const message of held) {
      found.set(message.id, message);
    }
    if (held.length > 0) {
      render();
    }
    return messages.map((message) => messageOf(message.id) ?? message);
  };
  // A row still shown from an evicted folder reads its saved body offline too.
  const visibleRow = (id: string) => messageOf(id) !== undefined;
  // The mailbox an open reader of a readable message reads it from.
  function readableScope(id: string) {
    return readers.has(id) && visibleRow(id) ? opened : undefined;
  }

  // The message's raw source from the server, as the body the reader presents.
  // Two concurrent body downloads for this connection, within the device-wide four.
  const connectionLoads = Semaphore.makeUnsafe(2);
  const sourceOf = Effect.fnUntraced(function* (
    scope: Scope | undefined,
    message: ImapMessage,
    started?: () => void,
  ) {
    if (scope === undefined) {
      return yield* new ImapFailure({
        kind: 'retry',
        cause: 'closed',
        diagnostic: 'Inbox closed',
      });
    }
    // Interruption cancels the native read, then waits until native code confirms it ended, so a
    // cancelled download keeps its load permits only while the transfer still runs.
    let read: Promise<unknown> = Promise.resolve();
    const raw = yield* decodeRaw(
      yield* call((signal) => {
        read = native.imapMessage(
          { ...scope, signal },
          {
            folder: message.folder,
            uidValidity: message.uidValidity,
            uid: message.uid,
          },
        );
        started?.();
        return read;
      }).pipe(
        Effect.onInterrupt(() =>
          Effect.tryPromise(() => read).pipe(Effect.ignore),
        ),
      ),
    ).pipe(Effect.mapError(malformed));
    const bytes = Base64.decode(raw.data);
    const payload = Result.isSuccess(bytes)
      ? parseMime(bytes.success)
      : undefined;
    if (payload === undefined) {
      return yield* new ImapFailure({
        kind: 'failed',
        cause: 'mime',
        diagnostic: 'unreadable message',
      });
    }
    return payload;
  });
  const bodyOf = Effect.fnUntraced(function* (
    scope: Scope,
    message: ImapMessage,
    started: () => void,
  ) {
    const payload = yield* sourceOf(
      current(scope) ? scope : undefined,
      message,
      started,
    );
    return yield* bodyDocument(message.id, payload);
  });
  // Downloads share the device's body loads: four at a time across connections, two for this one,
  // and speculative prefetch waits while an explicit read waits its turn or runs.
  const explicitLoad = <A>(
    read: Effect.Effect<A, ImapFailure>,
    turn = Effect.void,
  ) =>
    Effect.acquireUseRelease(
      shared.begin,
      () =>
        Effect.andThen(
          turn,
          connectionLoads.withPermit(shared.loads.withPermit(read)),
        ),
      () => shared.end,
    );

  // Each opened message's attachment downloads. Download reads the message's source again at its
  // folder's UIDVALIDITY and keeps the attachment only while its descriptor is unchanged; a saved
  // file is deleted when the message's last reader closes.
  const attachments = createAttachmentDownloads(native, {
    scope: () => opened,
    owner: () => lifetime,
    readable: (id) => visibleRow(id) && !superseded(id),
    listed: (id) => documents.get(id)?.attachments,
    fetch: (scope, id, listedAttachment) =>
      explicitLoad(
        Effect.gen(function* () {
          const message = messageOf(id);
          const descriptor =
            message === undefined
              ? undefined
              : receivedAttachments(yield* sourceOf(scope, message)).find(
                  // A UID's message never changes, but a body saved before an update can name
                  // its attachment the way that version read it.
                  (candidate) =>
                    sameAttachment(
                      { ...candidate, name: listedAttachment.name },
                      listedAttachment,
                    ),
                );
          if (descriptor?.part.body === undefined) {
            return yield* new ImapFailure({
              kind: 'missing',
              cause: 'attachment',
              diagnostic: 'attachment changed',
            });
          }
          return {
            data: descriptor.part.body.data ?? '',
            size: descriptor.part.body.size,
          };
        }),
      ).pipe(
        Effect.tapError((failure) =>
          current(scope) && changesAccess(failure.kind)
            ? loadFailed(failure)
            : Effect.void,
        ),
      ),
    failed: (failure) => {
      if (failure.kind === 'invalidated') {
        return Effect.succeed('stale');
      }
      const reason =
        failure instanceof SyncFailure
          ? downloadFailure(failure.kind)
          : (attachmentFailures[failure.kind] ?? 'failed');
      return (
        reason === 'failed'
          ? Effect.logError('Attachment download failed:', failure.diagnostic)
          : Effect.void
      ).pipe(Effect.as(reason));
    },
    notify,
  });
  // Callers above drop downloads through this, declared once the downloads exist.
  function discardAttachments(id?: string, reason?: AttachmentFailure) {
    attachments.discard(id, reason);
  }
  function cacheOpened(failed: boolean) {
    attachments.cacheOpened(failed);
  }
  // A message of a folder the cache now records at another UIDVALIDITY. Like saved bodies, its
  // attachments follow the committed folder identity, even while a reader still shows it.
  function superseded(id: string) {
    return (
      document?.mailboxes.some(({ name, cache }) =>
        ofOtherGeneration(id, name, cache.uidValidity),
      ) === true
    );
  }
  // Retires search results of a UIDVALIDITY the cache replaced, and the saved and in-flight
  // downloads of superseded messages once per change.
  function retireSuperseded() {
    for (const [id, message] of found) {
      if (!hasCurrentUidValidity(message)) {
        found.delete(id);
      }
    }
    let retired = false;
    for (const id of documents.keys()) {
      const shown = attachments.messageAttachments(id) ?? [];
      if (
        superseded(id) &&
        shown.some(
          (attachment) =>
            attachment.state.kind !== 'unavailable' ||
            attachment.state.reason !== 'missing',
        )
      ) {
        attachments.discard(id, 'missing');
        retired = true;
      }
    }
    if (retired) {
      notify();
    }
  }

  // Which of these cached messages have a body saved on this device, read without the server and
  // without touching what the cache keeps. A reply for an Inbox that closed or changed meanwhile
  // names none, and a failed read leaves the answer unknown.
  const savedBodies = (ids: readonly string[]) => {
    const scope = opened;
    const wanted = ids.filter(visibleRow);
    if (scope === undefined || wanted.length === 0) {
      return Promise.resolve(new Set<string>());
    }
    return runLogged(
      call(() => native.listMessageBodies(scope, wanted)).pipe(
        Effect.flatMap((reply) =>
          decodeStoredBodies(reply).pipe(Effect.mapError(malformed)),
        ),
        Effect.map(({ stored, excluded }) => {
          const markers = new Set(excluded);
          return new Set(
            current(scope)
              ? stored.filter((id) => !markers.has(id) && visibleRow(id))
              : [],
          );
        }),
        unknownBodies('Saved IMAP bodies could not be listed:'),
      ),
    );
  };

  // Which of these listed messages have a saved body containing every one of `words`, already
  // folded, read from this device's cache alone, like `savedBodies`. A reply for an Inbox that
  // closed or changed meanwhile names none, and a failed read leaves the answer unknown.
  const searchBodies = async (
    ids: readonly string[],
    words: readonly string[],
  ) => {
    const scope = opened;
    const matching = bodyTexts.search();
    const saved = await savedBodies(ids);
    if (scope === undefined || saved === undefined || saved.size === 0) {
      return saved;
    }
    return runLogged(
      matching(
        (chunk) => call(() => native.readMessageBodies(scope, chunk)),
        [...saved],
        words,
      ).pipe(
        Effect.map((matched) => (current(scope) ? matched : new Set<string>())),
        unknownBodies('Saved IMAP bodies could not be searched:'),
      ),
    );
  };

  // Answers from this mailbox's saved mail alone what `saved` names of its document. A lookup whose
  // Inbox closed or changed mailbox meanwhile, or that `saved` finds nothing to read in, answers
  // nothing; one that cannot read it answers `failed`.
  const fromSaved = Effect.fnUntraced(function* <A>(
    saved: (document: ImapDocument) => SavedMail<ImapMessage> | undefined,
    answer: (
      mail: SavedMail<ImapMessage>,
      segments: ReadonlyMap<string, readonly ImapMessage[]>,
    ) => A,
    lookup: string,
  ) {
    const scope = opened;
    const failed = { kind: 'failed' } as const;
    if (scope === undefined) {
      // The saved mail was never read.
      return state.kind === 'locked' || state.kind === 'failed'
        ? failed
        : undefined;
    }
    const answered = yield* answerFromSaved(answer, {
      open: decoded(() => native.openCachedMailbox(), decodeCache).pipe(
        Effect.flatMap((cache) =>
          cache.document !== null && sameMailbox(cache, scope)
            ? decodeDocument(cache.document).pipe(
                Effect.mapError(malformed),
                Effect.map((stored) => ({ cache, saved: saved(stored) })),
              )
            : Effect.undefined,
        ),
      ),
      // A foreground restore renews the generation of the same mailbox; it is opened again.
      read: (cache, name) =>
        storedSegment(cache, name).pipe(
          Effect.catchIf(
            ({ kind }) => kind === 'invalidated',
            () => Effect.succeedNone,
          ),
        ),
      missing: Effect.fail(missingSegment),
    }).pipe(
      Effect.catchTag('ImapFailure', ({ kind, diagnostic }) =>
        kind === 'invalidated' || !owns(scope)
          ? Effect.undefined
          : Effect.logError(
              `${lookup} could not be looked up:`,
              diagnostic,
            ).pipe(Effect.as(failed)),
      ),
    );
    return owns(scope) ? answered : undefined;
  });

  // The folder history, at the row's UIDVALIDITY, of a history row a search under way shows, or
  // an open reader kept after its search ended while the history still names its segment.
  const keptHistory = (id: string) => {
    const searched = searchedRow(id);
    const row = searched ?? readerRows.get(id);
    const segment = readerSegments.get(id);
    return row === undefined
      ? undefined
      : document?.history?.find(
          ({ folder, uidValidity, segments }) =>
            folder === row.folder &&
            uidValidity === row.uidValidity &&
            (searched !== undefined ||
              segments.some(({ name }) => name === segment)),
        );
  };
  // Records a history row's body in its folder history, then has `admit` store it at the recorded
  // revision, so no prune in between drops it. Kept bodies the budget evicted are forgotten.
  const recordHistoryBody = Effect.fnUntraced(function* <E>(
    scope: Scope,
    id: string,
    admit: (revision: number) => Effect.Effect<unknown, E>,
  ) {
    const recorded = keptHistory(id)?.bodies;
    const { stored } =
      recorded === undefined
        ? { stored: [] }
        : yield* decodeStoredBodies(
            yield* call(() => native.listMessageBodies(scope, recorded)),
          ).pipe(Effect.mapError(malformed));
    const saved = keptHistory(id);
    if (
      document === undefined ||
      saved === undefined ||
      listed(id) ||
      !current(scope)
    ) {
      return { admitted: false };
    }
    const kept = new Set(stored);
    yield* commit({
      ...document,
      history: (document.history ?? []).map((entry) =>
        entry === saved
          ? withBodies(entry, [
              ...(entry.bodies ?? []).filter((body) => kept.has(body)),
              id,
            ])
          : entry,
      ),
    });
    const revision = opened?.revision;
    return revision === undefined
      ? { admitted: false }
      : yield* admit(revision);
  });

  // Cache lookups run together. Start downloads in reader order, letting the next one start
  // as soon as the server read begins or the cache answers without a download.
  const bodyStarts = new Set<Latch.Latch>();
  // Opens a body from this device, or downloads it; windows opening the same message share one read.
  const readMessage = (id: string) => {
    if (bodies.get(id)?.kind === 'ready') {
      return Promise.resolve();
    }
    const pending = reading.get(id);
    if (pending !== undefined) {
      return pending;
    }
    const message = messageOf(id);
    const scope = opened;
    if (message === undefined || scope === undefined) {
      return Promise.resolve();
    }
    if (bodies.get(id)?.kind !== 'ready') {
      bodies.set(id, { kind: 'loading' });
      notify();
    }
    const turn = Latch.makeUnsafe(bodyStarts.size === 0);
    bodyStarts.add(turn);
    const advance = () => {
      if (bodyStarts.delete(turn)) {
        bodyStarts.values().next().value?.openUnsafe();
      }
    };
    const read = runLogged(
      Effect.gen(function* () {
        const prefetching = speculative.get(id);
        if (prefetching !== undefined) {
          yield* Deferred.await(prefetching);
        }
        const cached = yield* decodeCachedBody(
          yield* call(() => native.openMessageBody(scope, id)),
        ).pipe(Effect.mapError(malformed));
        const saved = Option.fromNullishOr(cached.document).pipe(
          Option.flatMap(decodeBodyDocument),
          Option.filter((body) => body.id === id && body.excluded !== true),
        );
        const kept = Option.getOrUndefined(saved);
        // A body saved before its headers were kept is read again, so the message can be answered;
        // without the server it still opens as saved.
        const download = explicitLoad(
          bodyOf(scope, message, advance),
          turn.await,
        );
        const refreshed =
          kept === undefined
            ? download
            : download.pipe(
                Effect.catchIf(
                  (failure) => !changesAccess(failure.kind),
                  ({ kind, diagnostic }) =>
                    expected(kind)
                      ? Effect.succeed(kept)
                      : Effect.logError(
                          'IMAP saved body refresh failed:',
                          diagnostic,
                        ).pipe(Effect.as(kept)),
                ),
              );
        const body = kept?.headers === undefined ? yield* refreshed : kept;
        const cache = opened;
        // Bodies are stored only for listed messages of the open cache, or for rows its downloaded
        // history lists, which records them; a full cache keeps none. A body saved while its
        // message was listed is recorded once it opens from history.
        const history = listed(id) ? undefined : keptHistory(id);
        const fromHistory = history !== undefined;
        if (
          (body !== kept ||
            (fromHistory && !(history.bodies ?? []).includes(id))) &&
          cache !== undefined &&
          (fromHistory || listed(id)) &&
          current(scope)
        ) {
          const text = yield* encodeBodyDocument(body).pipe(
            Effect.mapError(malformed),
          );
          const admit = (revision: number) =>
            bodyProtection.pipe(
              Effect.flatMap(({ selected, protectedIds }) =>
                call(() =>
                  native.commitMessageBody(scope, id, {
                    document: text,
                    // Opening a selected message keeps its prefetch status.
                    tier: selected.includes(id) ? 'prefetched' : 'opened',
                    protectedIds,
                    expectedRevision: revision,
                  }),
                ),
              ),
            );
          yield* (
            fromHistory
              ? foreground.withPermit(recordHistoryBody(scope, id, admit))
              : admit(cache.revision)
          ).pipe(
            Effect.flatMap((reply) =>
              decodeBodyCommit(reply).pipe(Effect.mapError(malformed)),
            ),
            Effect.flatMap(({ admitted }) =>
              admitted
                ? Effect.sync(() => {
                    bodyTexts.drop(id);
                  }).pipe(Effect.andThen(shared.cache.changed))
                : Effect.void,
            ),
            Effect.catchIf(
              (failure) => !changesAccess(failure.kind),
              // A metadata commit from another window since the read only skips saving.
              ({ kind, diagnostic }) =>
                expected(kind) || kind === 'conflict'
                  ? Effect.void
                  : Effect.logError(
                      'IMAP body cache write failed:',
                      diagnostic,
                    ),
            ),
          );
        }
        return body;
      }).pipe(
        Effect.tapError((failure) =>
          current(scope) && changesAccess(failure.kind)
            ? loadFailed(failure)
            : Effect.void,
        ),
        Effect.match({
          onFailure: unavailable,
          onSuccess: (body): ImapBodyState => {
            if (!readers.has(id) || !current(scope)) {
              return { kind: 'loading' };
            }
            documents.set(id, body);
            if (superseded(id)) {
              attachments.discard(id, 'missing');
            }
            for (const [reader, shownId] of viewReaders) {
              if (shownId === id) {
                viewBodies.set(reader, present(reader, body));
              }
            }
            const count = legacyReaders.get(id) ?? 0;
            return count === 0
              ? { kind: 'ready', presentation: presentation(body, []) }
              : present(id, body, count);
          },
        }),
        Effect.tap((shown) =>
          Effect.sync(() => {
            if (readers.has(id) && current(scope)) {
              bodies.set(id, shown);
              notify();
            }
          }),
        ),
        Effect.asVoid,
        Effect.ensuring(
          Effect.sync(() => {
            advance();
            reading.delete(id);
          }),
        ),
      ),
    );
    reading.set(id, read);
    return read;
  };

  // Saves a prefetched body or exclusion marker under the working set's protection. Synchronization
  // commits and prunes under the same permit, so a message a new UIDVALIDITY or expunge removed
  // from the cache stores nothing.
  const keep = Effect.fnUntraced(function* (scope: Scope, body: BodyDocument) {
    const text = yield* encodeBodyDocument(body).pipe(
      Effect.mapError(malformed),
    );
    yield* semaphore.withPermit(
      Effect.gen(function* () {
        const cache = opened;
        if (cache === undefined || !current(scope) || !listed(body.id)) {
          return;
        }
        const { protectedIds } = yield* bodyProtection;
        yield* call(() =>
          native.commitMessageBody(scope, body.id, {
            document: text,
            tier: body.excluded === true ? 'excluded' : 'prefetched',
            protectedIds,
            expectedRevision: cache.revision,
          }),
        ).pipe(
          Effect.flatMap((reply) =>
            decodeBodyCommit(reply).pipe(Effect.mapError(malformed)),
          ),
          Effect.flatMap(({ admitted }) =>
            admitted
              ? Effect.sync(() => {
                  bodyTexts.drop(body.id);
                }).pipe(Effect.andThen(shared.cache.changed))
              : Effect.void,
          ),
        );
      }),
    );
  });
  // A speculative read holds one of the connection's two loads and yields the device's loads to
  // every explicit read.
  const speculativeLoad = <A>(read: Effect.Effect<A, ImapFailure>) =>
    connectionLoads.withPermit(
      shared.loads.withPermit(read, undefined, () => Infinity),
    );
  const prefetchPaused = (scope: Scope) =>
    !current(scope) ||
    backfillPaused ||
    shownStatus === 'authentication' ||
    shownStatus === 'retry';
  // Only a single plain-text or HTML part is saved; any other message, or one too large or
  // unreadable, gets an exclusion marker so later selections leave it on demand.
  // Waits while an explicit read waits or runs anywhere on the device; true once prefetch pauses.
  const yielded = (scope: Scope) =>
    shared.idle.await.pipe(Effect.map(() => prefetchPaused(scope)));
  // The Content-Type and Content-Disposition fields of up to `preflightSize` still-present messages,
  // requested without any body. A native size refusal leaves every message of the read without fields.
  const preflight = (
    scope: Scope,
    uidValidity: number,
    messages: readonly ImapMessage[],
  ) =>
    speculativeLoad(
      call(() =>
        native.imapHeaders(scope, {
          folder: inboxFolder,
          uidValidity,
          uids: messages.map(({ uid }) => uid),
        }),
      ),
    ).pipe(
      Effect.flatMap((reply) =>
        decodeHeaders(reply).pipe(Effect.mapError(malformed)),
      ),
      Effect.map(
        (reply): ReadonlyMap<number, HeaderFields | undefined> =>
          new Map(reply.messages.map(({ uid, headers }) => [uid, headers])),
      ),
      Effect.catchIf(
        ({ kind }: Failure) => kind === 'too-large',
        () =>
          Effect.succeed(
            new Map(messages.map(({ uid }) => [uid, undefined] as const)),
          ),
      ),
    );
  // Without fields, the message's header fields were too large to read and it stays on demand.
  const prefetchBody = Effect.fnUntraced(function* (
    scope: Scope,
    message: ImapMessage,
    fields: HeaderFields | undefined,
  ) {
    const pending = yield* Deferred.make<undefined>();
    speculative.set(message.id, pending);
    const excluded: BodyDocument = {
      version: 2,
      id: message.id,
      excluded: true,
    };
    const download = speculativeLoad(sourceOf(scope, message)).pipe(
      Effect.flatMap((payload): Effect.Effect<BodyDocument, ImapFailure> =>
        singleReadablePart(payload)
          ? bodyDocument(message.id, payload)
          : Effect.succeed(excluded),
      ),
      Effect.catchIf(
        ({ kind }: Failure) => kind === 'too-large' || kind === 'failed',
        ({ kind, diagnostic }) =>
          (kind === 'failed'
            ? Effect.logError('IMAP body prefetch failed:', diagnostic)
            : Effect.void
          ).pipe(Effect.as(excluded)),
      ),
      Effect.flatMap((body) => keep(scope, body)),
      // An expunged message or a new UIDVALIDITY leaves the cache at the next synchronization.
      Effect.catchIf(
        ({ kind }: Failure) => kind === 'changed' || kind === 'missing',
        () => Effect.void,
      ),
    );
    yield* call(() => native.listMessageBodies(scope, [message.id])).pipe(
      Effect.flatMap((reply) =>
        decodeStoredBodies(reply).pipe(Effect.mapError(malformed)),
      ),
      // An explicit open may have saved this body while the bulk preflight was pending.
      Effect.flatMap(({ stored }) => {
        if (stored.includes(message.id) || prefetchPaused(scope)) {
          return Effect.void;
        }
        return fields !== undefined && describesReadablePart(fields)
          ? download
          : keep(scope, excluded);
      }),
      Effect.ensuring(
        Effect.suspend(() => {
          if (speculative.get(message.id) === pending) {
            speculative.delete(message.id);
          }
          return Deferred.succeed(pending, undefined);
        }),
      ),
    );
  });
  // Selects the Inbox's recent working set, newest first, and returns its messages that have
  // neither a saved body nor an exclusion marker.
  const unsavedSelection = Effect.fnUntraced(function* (
    scope: Scope,
    messages: readonly ImapMessage[],
  ) {
    const byId = new Map(messages.map((item) => [item.id, item]));
    const selection = recentWorkingSet(messages, yield* referenceInstant);
    const { stored } = yield* call(() =>
      native.listMessageBodies(scope, selection),
    ).pipe(
      Effect.flatMap((reply) =>
        decodeStoredBodies(reply).pipe(Effect.mapError(malformed)),
      ),
    );
    const saved = new Set(stored);
    return selection.flatMap((id) => {
      const message = byId.get(id);
      return message === undefined || saved.has(id) ? [] : [message];
    });
  });
  // Prefetches one preflight's messages in order; false once prefetch pauses.
  const prefetchChunk = Effect.fnUntraced(function* (
    scope: Scope,
    uidValidity: number,
    chunk: readonly ImapMessage[],
  ) {
    const headers = yield* preflight(scope, uidValidity, chunk);
    for (const message of chunk) {
      if (yield* yielded(scope)) {
        return false;
      }
      // An expunged message or one an explicit read is saving needs no prefetch.
      if (headers.has(message.uid) && !reading.has(message.id)) {
        yield* prefetchBody(scope, message, headers.get(message.uid));
      }
    }
    return true;
  });
  // One speculative lane: the Inbox's recent working set, newest first. A body-free read of every
  // unsaved message's Content-Type and Content-Disposition chooses which sources to read, so no
  // attachment is downloaded speculatively.
  const prefetch = Effect.fnUntraced(function* (scope: Scope) {
    const inbox = cacheOf(inboxFolder);
    if (inbox === undefined || prefetchPaused(scope)) {
      return;
    }
    const wanted = yield* unsavedSelection(scope, inbox.messages);
    for (const chunk of Arr.chunksOf(wanted, preflightSize)) {
      if (
        (yield* yielded(scope)) ||
        !(yield* prefetchChunk(scope, inbox.uidValidity, chunk))
      ) {
        return;
      }
    }
  });
  let prefetching = false;
  let prefetchAgain = false;
  // A refused password asks for it again; offline and server failures, and a folder that changed
  // since its synchronization, pause prefetch until the next synchronization.
  const prefetchFailed =
    (scope: Scope) =>
    ({ kind, diagnostic }: Failure) => {
      if (!current(scope)) {
        return Effect.void;
      }
      if (changesAccess(kind)) {
        authenticationRejected ||= kind === 'authentication';
        return loadFailed({ kind, diagnostic });
      }
      backfillPaused = true;
      render();
      return expected(kind) || kind === 'changed' || kind === 'conflict'
        ? Effect.void
        : Effect.logError('IMAP body prefetch failed:', diagnostic);
    };
  // Starts the lane after an Inbox synchronization, or asks a running one to select again once its
  // pass ends. Declared here, after what it runs; synchronization above starts it.
  function schedulePrefetch() {
    if (prefetching) {
      prefetchAgain = true;
      return;
    }
    prefetching = true;
    void runLogged(
      Effect.gen(function* () {
        do {
          prefetchAgain = false;
          const scope = opened;
          if (scope !== undefined) {
            yield* speculativeLane.withPermit(
              prefetch(scope).pipe(Effect.catch(prefetchFailed(scope))),
            );
          }
          yield* Effect.yieldNow;
        } while (prefetchAgain);
      }).pipe(
        Effect.ensuring(
          Effect.sync(() => {
            prefetching = false;
          }),
        ),
      ),
    );
  }

  // The segment an expunge check compares with the server next; none unless one is under way.
  const checkedSegment = Effect.fnUntraced(function* (
    scope: Scope,
    history: ImapFolderHistory | undefined,
  ) {
    const segment =
      history?.checking === undefined
        ? undefined
        : history.segments[history.checking];
    return segment === undefined ? [] : yield* readSegment(scope, segment.name);
  });
  // One bounded history read; none when the folder is gone or refuses its UIDVALIDITY.
  const readHistory = (
    scope: Scope,
    request: Readonly<ReturnType<typeof historyRequest>>,
  ) =>
    call(() => native.imapHistory(scope, request)).pipe(
      Effect.flatMap((reply) =>
        decodeHistoryRead(reply).pipe(Effect.mapError(malformed)),
      ),
      Effect.asSome,
      Effect.catchIf(
        ({ kind }) => kind === 'missing' || kind === 'changed',
        () => Effect.succeedNone,
      ),
    );
  // Commits the read's folder history with the segments it wrote, removing any it dropped.
  const saveHistory = Effect.fnUntraced(function* (
    latest: ImapDocument,
    step: ReturnType<typeof applyHistoryRead>,
    name: string,
  ) {
    const others = (latest.history ?? []).filter(
      ({ folder }) => folder !== name,
    );
    const next: ImapDocument = {
      ...latest,
      history: step.history === undefined ? others : [...others, step.history],
    };
    const segments: Record<string, string> = {};
    for (const [segment, messages] of step.written) {
      segments[segment] = yield* encodeSegment(messages).pipe(
        Effect.mapError(malformed),
      );
    }
    yield* commit(
      next,
      { segments, keep: historySegmentNames(next) },
      step.written,
    );
  });
  // One Historical Metadata Backfill read of the next folder, committed with the segment it saved.
  // A folder the server no longer selects is skipped. False once every folder settled or is skipped.
  // The folder backfill reads next, with its history; none while paused or done.
  const nextBackfill = (scope: Scope) => {
    const name =
      document === undefined || prefetchPaused(scope)
        ? undefined
        : nextHistoryFolder(document, settled, skipped);
    return name === undefined
      ? undefined
      : {
          name,
          history: document?.history?.find(({ folder }) => folder === name),
        };
  };
  const backfillStep = Effect.fnUntraced(function* (scope: Scope) {
    const target = nextBackfill(scope);
    if (target === undefined) {
      return false;
    }
    const { name, history } = target;
    const checked = yield* checkedSegment(scope, history);
    const read = yield* readHistory(
      scope,
      historyRequest(
        name,
        history,
        checked.map(({ uid }) => uid),
      ),
    );
    if (!current(scope) || document === undefined) {
      return false;
    }
    const step = Option.isNone(read)
      ? undefined
      : applyHistoryRead(history, {
          folder: name,
          read: {
            ...read.value,
            messages: addressed(name, read.value.messages),
          },
          name: yield* segmentName,
          checked,
        });
    if (step !== undefined) {
      yield* saveHistory(document, step, name);
      render();
    }
    // A gone folder, or one refusing its UIDVALIDITY, waits for the next launch.
    if (step === undefined) {
      skipped.add(name);
    } else if (step.settled) {
      settled.set(name, cacheOf(name)?.uidValidity);
    } else {
      settled.delete(name);
    }
    return true;
  });
  // A refused password asks for it again, as for prefetch; any other failure pauses the backfill.
  const backfillFailed = (scope: Scope) => (failure: Failure) => {
    if (!current(scope)) {
      return Effect.void;
    }
    if (changesAccess(failure.kind)) {
      return prefetchFailed(scope)(failure);
    }
    backfillPaused = true;
    render();
    return expected(failure.kind) || failure.kind === 'conflict'
      ? Effect.void
      : Effect.logError('IMAP history read failed:', failure.diagnostic);
  };
  let backfilling = false;
  let backfillAgain = false;
  // Starts the backfill lane after an Inbox synchronization. Each step waits
  // while an explicit read waits or runs anywhere on the device, and holds the connection's
  // synchronization permit; the lane stops once every folder settled or a step fails.
  function scheduleBackfill() {
    if (backfilling) {
      backfillAgain = true;
      return;
    }
    backfilling = true;
    const scope = opened;
    if (scope === undefined) {
      backfilling = false;
      return;
    }
    // A read or another request may have queued while either permit was queued.
    const step = Effect.suspend(() =>
      shared.idle.isOpen() && !foreground.pending()
        ? backfillStep(scope)
        : Effect.succeed(true),
    );
    void runLogged(
      Effect.gen(function* () {
        for (;;) {
          yield* shared.idle.await;
          if (
            !(yield* speculativeLane.withPermit(
              semaphore
                .withPermit(step)
                .pipe(
                  Effect.catch((error) =>
                    backfillFailed(scope)(error).pipe(Effect.as(false)),
                  ),
                ),
            ))
          ) {
            return;
          }
          // Let queued synchronization acquire the permit before the next step.
          yield* Effect.yieldNow;
        }
      }).pipe(
        Effect.ensuring(
          Effect.suspend(() => {
            backfilling = false;
            const again = backfillAgain;
            backfillAgain = false;
            if (again) {
              scheduleBackfill();
            }
            return Effect.void;
          }),
        ),
      ),
    );
  }

  // One folder's newest matches with their envelopes, and whether older ones were left out; none
  // when the folder is gone or refuses its UIDVALIDITY.
  const searchFolder = (
    scope: Scope,
    request: Readonly<{
      session: string;
      folder: string;
      query: string;
      fields: readonly ImapSearchField[];
    }>,
  ) =>
    Effect.gen(function* () {
      const { session, folder } = request;
      const { uidValidity, uids, total } = yield* call(() =>
        native.imapSearch(scope, { ...request, newest: searchMatchLimit }),
      ).pipe(
        Effect.flatMap((reply) =>
          decodeSearch(reply).pipe(Effect.mapError(malformed)),
        ),
      );
      // A flag change confirmed before the envelopes are asked for is in them already.
      const since = confirmations;
      const { messages } =
        uids.length === 0
          ? { messages: [] }
          : yield* call(() =>
              native.imapEnvelopes(scope, { session, uids }),
            ).pipe(
              Effect.flatMap((reply) =>
                decodeEnvelopes(reply).pipe(Effect.mapError(malformed)),
              ),
            );
      return {
        folder,
        uidValidity,
        messages,
        more: total > uids.length,
        since,
      };
    }).pipe(
      Effect.asSome,
      Effect.catchIf(
        ({ kind }) => kind === 'missing' || kind === 'changed',
        () => Effect.succeedNone,
      ),
    );

  // The server's own search of the Inbox and the connection's other folders, newest first, in one
  // session. Results stay readable until the Inbox closes and are never saved.
  const search = (query: string) =>
    runLogged(
      Effect.gen(function* () {
        const scope = opened;
        if (scope === undefined || document === undefined) {
          return { kind: 'unavailable', reason: 'failed' } as const;
        }
        searches += 1;
        yield* Effect.addFinalizer(() =>
          Effect.sync(() => {
            searches -= 1;
            if (searches === 0) {
              confirmed.clear();
            }
          }),
        );
        const folders = searchedFolders(roleFolders(document.folders));
        const asked = folders.slice(0, searchFolderLimit);
        const { text, fields, attachment } = imapQuery(query);
        const searched = Arr.getSomes(
          // A session answers one command at a time.
          yield* withSession(scope, (session) =>
            Effect.forEach(
              asked,
              (folder) =>
                searchFolder(scope, {
                  ...session,
                  folder,
                  query: text,
                  fields,
                }),
              { concurrency: 1 },
            ),
          ),
        );
        if (!owns(scope)) {
          return { kind: 'found', messages: [], limited: false } as const;
        }
        const eligible = new Set(
          searchedFolders(roleFolders(document?.folders ?? [])),
        );
        // A folder renumbered since it answered counts as not searched.
        const answered = searched.filter(hasCurrentUidValidity);
        const messages = newestFirst(
          answered
            .filter(({ folder }) => eligible.has(folder))
            .flatMap(({ folder, uidValidity, messages: matches, since }) =>
              addressed(folder, matches).map((match) => {
                const message = listedMessage(folder, uidValidity, match);
                return (confirmed.get(message.id) ?? [])
                  .filter(({ at }) => at > since)
                  .reduce(
                    (shown, { action }) => withFlag(shown, action),
                    message,
                  );
              }),
            )
            .filter(
              (message) =>
                !gone.has(message.id) &&
                (!attachment || message.attachment === true),
            ),
        );
        for (const message of messages) {
          found.set(message.id, message);
        }
        render();
        return {
          kind: 'found',
          messages,
          limited:
            [...eligible].some((folder) => !asked.includes(folder)) ||
            answered.length < asked.length ||
            answered.some(({ more }) => more),
        } as const;
      }).pipe(
        Effect.scoped,
        Effect.catchTag(
          'ImapFailure',
          (failure): Effect.Effect<ImapSearchPage> => {
            if (failure.kind === 'authentication') {
              return Effect.succeed({
                kind: 'unavailable',
                reason: 'authentication',
              });
            }
            if (failure.kind === 'retry') {
              return Effect.succeed({ kind: 'unavailable', reason: 'offline' });
            }
            return (
              closesAccess(failure.kind)
                ? loadFailed(failure)
                : Effect.logError('IMAP search failed:', failure.diagnostic)
            ).pipe(
              Effect.as({ kind: 'unavailable', reason: 'failed' } as const),
            );
          },
        ),
      ),
    );

  // Submits one message through SMTP from this connection's open generation. A connection not open
  // yet reaches no server, so the message waits.
  const submit = (message: OutgoingSend, recipients: readonly string[]) => {
    const scope = opened;
    if (scope === undefined || forgotten) {
      return Promise.resolve<SendOutcome>({
        kind: 'queued',
        problem: 'offline',
      });
    }
    return runLogged(
      call(() =>
        native.imapSend(
          { segments: withoutBcc(message.segments), recipients },
          scope,
        ),
      ).pipe(
        Effect.tapError((failure) =>
          current(scope) && changesAccess(failure.kind)
            ? loadFailed(failure)
            : Effect.void,
        ),
        Effect.mapError(({ cause }) => sendRejection(cause)),
        Effect.flatMap((reply) =>
          decodeAccepted(reply).pipe(
            Effect.mapError((): SendOutcome => ({ kind: 'unknown' })),
          ),
        ),
        Effect.match({
          onFailure: (outcome) => outcome,
          onSuccess: (): SendOutcome => ({ kind: 'accepted' }),
        }),
      ),
    );
  };
  // How many messages in the Sent folder carry the Message-ID, searched in the open session. Some
  // servers, such as Seznam Email's, drop the connection on a Content-Type search.
  const sentCopies = (
    scope: Scope,
    request: Readonly<{ session: string; folder: string; messageId: string }>,
  ) =>
    call(() => native.imapSearch(scope, { ...request, newest: 1 })).pipe(
      Effect.flatMap((reply) =>
        decodeSearch(reply).pipe(Effect.mapError(malformed)),
      ),
      Effect.map(({ total }) => total),
    );
  // Files an accepted message's copy in the Sent folder the server declares, unless a copy with its
  // Message-ID is there already, as after a lost answer to an earlier filing. Resolves undefined
  // once the copy is there, or why it still waits.
  const appendSent = (
    message: OutgoingSend,
    id: string,
  ): Promise<DeliveryProblem | undefined> => {
    const scope = opened;
    if (scope === undefined || forgotten || document === undefined) {
      return Promise.resolve('offline');
    }
    const folder = imapRoleFolder(document.folders, 'sent');
    if (folder === undefined) {
      return Promise.resolve('sent-folder');
    }
    return runLogged(
      withSession(scope, (session) =>
        Effect.gen(function* () {
          if (
            (yield* sentCopies(scope, { ...session, folder, messageId: id })) >
            0
          ) {
            return;
          }
          const reply = yield* call(() =>
            native.imapAppend(scope, {
              ...session,
              folder,
              segments: message.segments,
            }),
          );
          yield* decodeEmpty(reply).pipe(Effect.mapError(malformed));
        }),
      ).pipe(
        Effect.tapError((failure) =>
          current(scope) && changesAccess(failure.kind)
            ? loadFailed(failure)
            : Effect.void,
        ),
        Effect.match({
          onSuccess: () => (current(scope) ? undefined : 'offline'),
          onFailure: ({ kind }): DeliveryProblem => {
            if (kind === 'authentication') {
              return 'authorization';
            }
            return kind === 'locked' ? 'locked' : 'offline';
          },
        }),
      ),
    );
  };
  // Files the copy as `appendSent` does; once it is there, a cached Sent folder is read again, so
  // an open Sent list shows it. A folder read running meanwhile settles first, since it may have
  // read the folder before the copy.
  const fileSent = async (message: OutgoingSend, id: string) => {
    const problem = await appendSent(message, id);
    if (problem !== undefined) {
      return problem;
    }
    const folder = await runLogged(
      foreground.withPermit(
        Effect.sync(() => imapRoleFolder(document?.folders ?? [], 'sent')),
      ),
    );
    if (folder !== undefined && cacheOf(folder) !== undefined) {
      await openFolder(folder);
    }
    return undefined;
  };
  // Looks for a message whose submission had no answer in the Sent folder by its Message-ID, not
  // its MIME boundary, which the Gmail and Microsoft inboxes take too. Resolves sent for exactly one
  // copy, unknown otherwise, or undefined when the open connection was not looked at, as when it
  // closed or changed meanwhile.
  const findSent = (_boundary: string, id?: string) => {
    const scope = opened;
    if (scope === undefined || forgotten || document === undefined) {
      return Promise.resolve(undefined);
    }
    const folder = imapRoleFolder(document.folders, 'sent');
    if (folder === undefined || id === undefined) {
      return Promise.resolve<SendOutcome>({ kind: 'unknown' });
    }
    return runLogged(
      withSession(scope, (session) =>
        sentCopies(scope, { ...session, folder, messageId: id }),
      ).pipe(
        Effect.tapError((failure) =>
          current(scope) && changesAccess(failure.kind)
            ? loadFailed(failure)
            : Effect.void,
        ),
        Effect.match({
          onSuccess: (count): SendOutcome | undefined => {
            if (!current(scope)) {
              return undefined;
            }
            return count === 1 ? { kind: 'sent' } : { kind: 'unknown' };
          },
          onFailure: ({ kind }): SendOutcome | undefined =>
            kind === 'invalidated' ? undefined : { kind: 'unknown' },
        }),
      ),
    );
  };

  // One wait in its own session: a reported change, a quiet bound, a pause before trying again, or
  // the end. Events that are neither a change nor the server closing the connection wait on until
  // the bound. Stopping closes the session, which ends the wait.
  const waitOnce = async (signal: Readonly<AbortSignal>) => {
    const scope = opened;
    const idle = document?.capabilities?.idle;
    if (idle === false) {
      return 'stop';
    }
    if (scope === undefined || idle === undefined) {
      return 'pause';
    }
    const wait = withSession(scope, (session) =>
      Effect.gen(function* () {
        const { capabilities } = yield* call(() =>
          native.imapCapabilities(scope, session),
        ).pipe(
          Effect.flatMap((reply) =>
            decodeCapabilities(reply).pipe(Effect.mapError(malformed)),
          ),
        );
        if (!capabilities.some((name) => name.toUpperCase() === 'IDLE')) {
          return 'stop' as const;
        }
        const deadline = (yield* Clock.currentTimeMillis) + idleSeconds * 1000;
        let seconds = idleSeconds;
        while (seconds >= 1) {
          const request = { ...session, folder: inboxFolder, seconds };
          const { events } = yield* call(() =>
            native.imapIdle(scope, request),
          ).pipe(
            Effect.flatMap((reply) =>
              decodeIdle(reply).pipe(Effect.mapError(malformed)),
            ),
          );
          const outcome = idleOutcome(events);
          if (outcome !== 'neither') {
            // The server is closing the connection; a later wait reconnects.
            return outcome === 'closing' ? ('pause' as const) : outcome;
          }
          seconds = Math.ceil(
            (deadline - (yield* Clock.currentTimeMillis)) / 1000,
          );
        }
        return 'quiet' as const;
      }),
    ).pipe(
      // A refused password, a lock or a repaired connection pauses until it is usable.
      Effect.orElseSucceed(() => 'pause' as const),
    );
    try {
      return await runLogged(wait, { signal });
    } catch (error) {
      if (signal.aborted) {
        return 'stop';
      }
      throw error;
    }
  };
  // Waits with IDLE on the Inbox and reads it again whenever the server reports a change. A server
  // without IDLE leaves freshness to polling and foreground catch-up; any other failed wait, and a
  // wait before the first listing, tries again after a pause that grows to five minutes.
  // Stopping ends future waits and the one in progress.
  const watch = () => {
    const controller = new AbortController();
    const pause = Schedule.min([
      Schedule.exponential(Duration.seconds(5)),
      Schedule.spaced(Duration.minutes(5)),
    ]);
    const watching = () => !controller.signal.aborted && !forgotten;
    const nextStep = () => runLogged(Schedule.toStepWithSleep(pause));
    // Pauses before the next attempt; false once stopped meanwhile.
    const rest = async (step: Awaited<ReturnType<typeof nextStep>>) => {
      try {
        await runLogged(
          step(undefined).pipe(Pull.catchDone(() => Effect.never)),
          {
            signal: controller.signal,
          },
        );
        return true;
      } catch {
        return false;
      }
    };
    const follow = async () => {
      let step = await nextStep();
      while (watching()) {
        const waited = await waitOnce(controller.signal);
        if (waited === 'stop' || !watching()) {
          return;
        }
        if (waited === 'pause') {
          if (!(await rest(step))) {
            return;
          }
        } else {
          step = await nextStep();
          if (waited === 'changed') {
            await load();
          }
        }
      }
    };
    void follow();
    return () => {
      controller.abort();
    };
  };

  return {
    getSnapshot: () => state,
    subscribe: (listener: () => void) => {
      listeners.add(listener);
      return () => {
        listeners.delete(listener);
      };
    },
    // Takes the connection's newly chosen Spam and Trash folders; retained messages follow them
    // without being read again.
    choose: (next: ChosenFolders | undefined) => {
      if (next?.junk !== chosen?.junk || next?.trash !== chosen?.trash) {
        chosen = next;
        render();
      }
    },
    load,
    showSaved,
    openFolder,
    // A folder's messages as last read, cached ones first; the Inbox reads `messages`.
    folder: (name: string): ImapFolderView => {
      if (state.kind === 'locked' || state.kind === 'failed') {
        return closedFolder;
      }
      const recorded = folderViews.get(name);
      const messages = cacheOf(name)?.messages;
      if (recorded !== undefined || messages === undefined) {
        return projectView(withSearched(name, recorded ?? loadingFolder));
      }
      const cached = cachedViews.get(messages) ?? {
        kind: 'ready',
        messages,
        status: 'current',
      };
      cachedViews.set(messages, cached);
      return projectView(withSearched(name, cached));
    },
    organize: (
      message: ImapMessage,
      action: ImapAction,
      options?: Readonly<{ quiet?: boolean }>,
    ) => organize([{ message, action }], options),
    // Makes one change to several messages at once, in the given order, with one notice and one
    // Undo.
    organizeAll: (messages: readonly ImapMessage[], action: ImapAction) =>
      organize(messages.map((message) => ({ message, action }))),
    // Marks a message the person opened as read, as Mark as Read does, without announcing it.
    // Another reader of the same message may have asked already, so it checks the changes the
    // store holds, not the caller's copy.
    readOpened: (message: ImapMessage) =>
      (messageOf(message.id) ?? projectMessage(message)).unread
        ? organize([{ message, action: { kind: 'read' } }], { quiet: true })
        : Promise.resolve(),
    undo,
    discardPending,
    // The shared online-search contract's name; IMAP has no further pages.
    searchGmail: (query: string) => search(query),
    // Starts a saved search of a folder: while it lasts, `showOlder(folder, Infinity)` reads the
    // folder's downloaded history, which its listing then shows as `searchOnly`. The returned
    // function ends it. Searches keep counting across the Inbox's reloads.
    searchHistory: (folder: string) => {
      const active = historySearches.get(folder) ?? new Set<symbol>();
      const token = Symbol('IMAP history search');
      active.add(token);
      historySearches.set(folder, active);
      if (!searchedSegments.has(folder)) {
        searchedSegments.set(folder, new Map());
      } else if (active.size === 1) {
        shownHistory.delete(folder);
        render();
      }
      return () => {
        if (!active.delete(token) || active.size > 0) {
          return;
        }
        historySearches.delete(folder);
        for (const id of readers.keys()) {
          if (searchedRow(id)?.folder === folder) {
            keepReaderRow(id);
          }
        }
        keepPage(folder);
        render();
      };
    },
    // A finite page joins the ordinary list. Only a saved search asks for all history.
    showOlder: (folder: string, count = pageSize) => {
      if (count === Infinity && historySearches.has(folder)) {
        return runLogged(readSearched(folder));
      }
      return Number.isSafeInteger(count) && count > 0
        ? runLogged(readPage(folder, count))
        : Promise.resolve();
    },
    send: submit,
    fileSent,
    findSent,
    recordResponse,
    watch,
    // A cached message from any folder, for the reader.
    message: messageOf,
    // An opened message's body and headers, which Reply, Reply All and Forward start from;
    // undefined until both are read, or once a new UIDVALIDITY supersedes it.
    responseSource: (id: string) => {
      const body = documents.get(id);
      return visibleRow(id) && !superseded(id) && body?.headers !== undefined
        ? body
        : undefined;
    },
    // How many messages in the Inbox the list with Mailing List Identity `identity` sent in the 30
    // days before `now`, in milliseconds since the epoch; undefined unless the Inbox cache holds the
    // whole Inbox and the last synchronization completed. A partial cache keeps the newest UIDs, whose
    // dates cannot show how far back it reaches: a message moved in keeps its older date. A move into
    // the Inbox leaves the count unknown until the Inbox is read again.
    listCount: (identity: string, now: number) => {
      const cache = cacheOf(inboxFolder);
      return state.kind === 'ready' &&
        state.status === 'current' &&
        cache?.whole === true &&
        !changes().some(
          ({ action }) => moves(action) && action.destination === inboxFolder,
        ) &&
        !movedInto.has(inboxFolder)
        ? listCount([], state.messages, { identity, now, whole: true })
        : undefined;
    },
    savedBodies,
    searchBodies,
    // The latest saved Sent message to exactly this address, without asking the server; undefined
    // when no one folder is Sent, or the Inbox has no saved mail, or closed or changed meanwhile.
    latestSentTo: (address: string): Promise<LatestSent | undefined> =>
      runLogged(
        fromSaved(
          savedImapSent,
          latestSentTo(address),
          'The latest Sent message',
        ),
      ),
    // The saved messages of the Thread the held message `id` names, the message among them, newest
    // first, in this connection's folders on the side it was opened from (`savedImapThread`),
    // without asking the server. Undefined for a retired or unknown message, a Draft, a message
    // naming no Thread, or an Inbox with no saved mail or that closed or changed meanwhile.
    // Each opens, as `savedThreadMail` holds them.
    savedThread: (id: string): Promise<ThreadMail<ImapMessage> | undefined> => {
      const shown = messageOf(id);
      const thread = shown?.thread;
      if (
        shown === undefined ||
        thread === undefined ||
        shown.draft === true ||
        foldersWithRole('drafts').has(shown.folder)
      ) {
        return Promise.resolve(undefined);
      }
      const spamAndTrash = foldersWithRole('junk', 'trash');
      return runLogged(
        fromSaved(
          (stored) =>
            savedImapThread(
              stored,
              { folder: shown.folder, thread },
              spamAndTrash,
            ),
          threadMail,
          'Thread mail',
        ).pipe(
          Effect.map((answer) => {
            if (!hasCurrentUidValidity(shown)) {
              return undefined;
            }
            if (answer?.kind !== 'read') {
              return answer;
            }
            // A folder choice or server listing can change while saved history opens.
            const now = foldersWithRole('junk', 'trash');
            if (
              now.size !== spamAndTrash.size ||
              [...now].some((name) => !spamAndTrash.has(name))
            ) {
              return undefined;
            }
            return {
              ...answer,
              messages: holdSaved(including(answer.messages, shown)),
            };
          }),
        ),
      );
    },
    // Every saved message of these Threads in every folder, without asking the server; undefined
    // when the Inbox has no saved mail, or closed or changed meanwhile. The messages no folder
    // shows are held for the reader, as search results are, so each one opens.
    savedThreadMail: (
      threads: readonly string[],
    ): Promise<ThreadMail<ImapMessage> | undefined> =>
      runLogged(
        fromSaved(
          (stored) => savedImapThreads(stored, new Set(threads)),
          threadMail,
          'Thread mail',
        ).pipe(
          Effect.map((answer) =>
            answer?.kind === 'read'
              ? { ...answer, messages: holdSaved(answer.messages) }
              : answer,
          ),
        ),
      ),
    readMessage,
    messageBody: (id: string, reader?: symbol) => {
      if (reader === undefined) {
        return bodies.get(id);
      }
      return viewReaders.get(reader) === id
        ? (viewBodies.get(reader) ?? bodies.get(id))
        : undefined;
    },
    // Visible readers keep their body; the last one to close releases it. A `hold` keeps it
    // without showing it, so it takes none of the image budget.
    retainMessage: (id: string, reader?: symbol | 'hold') => {
      readers.set(id, (readers.get(id) ?? 0) + 1);
      keepReaderRow(id);
      if (reader === undefined) {
        legacyReaders.set(id, (legacyReaders.get(id) ?? 0) + 1);
      } else if (reader !== 'hold') {
        viewReaders.set(reader, id);
      }
      const body = documents.get(id);
      if (
        reader !== 'hold' &&
        body !== undefined &&
        bodies.get(id)?.kind === 'ready'
      ) {
        if (reader === undefined) {
          bodies.set(id, present(id, body, legacyReaders.get(id)));
        } else {
          viewBodies.set(reader, present(reader, body));
        }
        notify();
      }
      // A second call releases nothing.
      let released = false;
      return () => {
        if (released || forgotten) {
          return;
        }
        released = true;
        if (reader === undefined) {
          releaseLegacyReader(id);
        } else if (reader !== 'hold') {
          viewReaders.delete(reader);
          viewBodies.delete(reader);
          reservations.delete(reader);
          limited.delete(reader);
          remoteContent.withdraw(id, reader);
        }
        const count = (readers.get(id) ?? 1) - 1;
        if (count <= 0) {
          readers.delete(id);
          readerRows.delete(id);
          readerSegments.delete(id);
          attachments.discard(id);
          remoteContent.release(id);
          bodies.delete(id);
          documents.delete(id);
        } else {
          readers.set(id, count);
        }
        // The readers that remain are presented again with the budget the closed one held.
        const remoteChanged = remoteContent.has(id) && presentRemote(id);
        if (presentLimited() || remoteChanged) {
          notify();
        }
        shared.released(imageOwner);
      };
    },
    // An opened message's received attachments, downloaded, opened and shared as for Gmail.
    messageAttachments: attachments.messageAttachments,
    downloadAttachment: attachments.downloadAttachment,
    cancelAttachment: attachments.cancelAttachment,
    presentAttachment: attachments.presentAttachment,
    saveAttachmentCopy: attachments.saveAttachmentCopy,
    saveAttachmentToDownloads: attachments.saveAttachmentToDownloads,
    holdAttachmentFile: attachments.holdAttachmentFile,
    // Loads an opened message's Remote Message Content, as for Gmail: from the Authorized Remote
    // Content Cache, and with `network` also through the isolated native fetch.
    loadRemoteImages: remoteContent.load,
    // Drops a message's loaded Remote Message Content from memory and presents it again, as when
    // its policy becomes Never; cached bytes stay until eviction or Clear Remote Content.
    forgetRemoteImages: (id: string) => {
      remoteContent.forget(id);
      presentWaiting();
      shared.released(imageOwner);
    },
    // A failed rich view falls back to the readable text.
    discardRichMessage: (
      id: string,
      failed: MessagePresentation,
      reader?: symbol,
    ) => {
      const shown =
        reader === undefined ? bodies.get(id) : viewBodies.get(reader);
      if (shown?.kind === 'ready' && shown.presentation === failed) {
        const next = {
          ...shown,
          presentation: readableOnly(failed),
        };
        if (reader === undefined) {
          bodies.set(id, next);
        } else {
          viewBodies.set(reader, next);
        }
        reservations.delete(reader ?? id);
        limited.delete(reader ?? id);
        // Its remote requests end with the rich view; nothing it loads could be shown.
        remoteContent.discard(id, reader ?? id);
        presentLimited();
        notify();
        shared.released(imageOwner);
      }
    },
    // Reopens an Inbox a restore interrupted, once registration changes after it.
    resume: () => {
      if (interrupted) {
        void load();
      }
    },
    // Forgets the mail held in memory when the connection or its account leaves the Inbox.
    forget: () => {
      if (given === undefined) {
        receipts.retire();
      }
      forgotten = true;
      attachments.discard();
      remoteContent.releaseAll();
      opened = undefined;
      document = undefined;
      folderViews.clear();
      bodies.clear();
      bodyTexts.forget();
      documents.clear();
      readers.clear();
      legacyReaders.clear();
      viewReaders.clear();
      viewBodies.clear();
      reservations.clear();
      limited.clear();
      found.clear();
      gone.clear();
      forgetSearched();
      selectionReference = undefined;
      queued = [];
      withdrawals = new Set();
      notice = undefined;
      noticed = undefined;
      originalIds = new Map();
      restoring.clear();
      shared.images.delete(imageOwner);
      shared.waiting.delete(imageOwner);
      state = { kind: 'loading' };
      notify();
      shared.released(imageOwner);
    },
  };
}

export type ImapInbox = ReturnType<typeof createImapInbox>;
