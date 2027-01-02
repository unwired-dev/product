import * as Arr from 'effect/Array';
import * as Effect from 'effect/Effect';
import * as Order from 'effect/Order';
import * as Schema from 'effect/Schema';
import * as Struct from 'effect/Struct';

import { recipientAddresses } from './drafts.ts';
import { InvitationResponseSchema } from './invitation-record.ts';
import {
  isMessageId,
  MailboxOwnerSchema,
  newMailSince,
  RuleRunSchema,
  SynchronizationTime,
  unknownFields,
  withoutRuleChanges,
} from './mailbox-message.ts';
import { mailingListOf, mixedContent } from './message-body.ts';

// ponytail: the newest messages kept per folder, as for Gmail's Inbox; older ones stay on the
// server until Historical Metadata Backfill.
export const window = 200;
// Folders whose messages stay cached besides the Inbox; the least recently opened leaves first.
export const cachedFolders = 8;
export const inboxFolder = 'INBOX';

const Uid = Schema.Int.check(
  Schema.isBetween({ minimum: 1, maximum: 4_294_967_295 }),
);
const Validity = Schema.Int.check(
  Schema.isBetween({ minimum: 1, maximum: 4_294_967_295 }),
);
// Moving without expunging other messages (MOVE, or UIDPLUS's UID EXPUNGE), and IDLE.
const Capabilities = Schema.Struct({
  moves: Schema.Boolean,
  idle: Schema.Boolean,
});
export type ImapCapabilities = typeof Capabilities.Type;

const FolderSchema = Schema.Struct({
  name: Schema.NonEmptyString,
  roles: Schema.Array(Schema.String),
  selectable: Schema.Boolean,
  // The server's hierarchy delimiter, which nests `Parent/Child`; absent from older listings.
  delimiter: Schema.optionalKey(Schema.NonEmptyString),
});
export type ImapFolder = typeof FolderSchema.Type;

const ImapMessageSchema = Schema.Struct({
  // The folder, UIDVALIDITY and UID together identify a message; none is reused within them.
  id: Schema.NonEmptyString,
  folder: Schema.NonEmptyString,
  uidValidity: Validity,
  uid: Uid,
  sender: Schema.String,
  address: Schema.String,
  subject: Schema.String,
  // IMAP has no snippet; the reader shows the body once opened.
  preview: Schema.String,
  receivedAt: Schema.String,
  unread: Schema.Boolean,
  // The \Flagged flag, shown as Gmail's star; absent from caches saved before it was kept.
  flagged: Schema.optionalKey(Schema.Boolean),
  // The To, Cc and Bcc addresses of Sent mail, each once; empty when it names none, and in the
  // history of a folder it was moved out of. Absent for other mail and for Sent mail stored before
  // they were kept, whose recipients are unknown.
  recipients: Schema.optionalKey(Schema.Array(Schema.String)),
  // When Sent mail was sent, or received where its envelope names no such time; beside `recipients`,
  // and absent where they were kept before it.
  sentAt: Schema.optionalKey(Schema.String),
  // The \Draft flag; absent from rows saved before it was kept.
  draft: Schema.optionalKey(Schema.Literal(true)),
  // The Thread it belongs to, as an RFC Message-ID (`threadOf`); absent where its envelope names
  // none and from rows saved before it was kept, which stay Threads of their own. The Swift apps
  // keep such a Thread through a move, named by the ID the message had before.
  thread: Schema.optionalKey(Schema.NonEmptyString),
  // Its top-level Content-Type is `multipart/mixed` (`mixedContent`), the sign the Inbox shows as an
  // attachment; absent otherwise and from rows saved before it was kept.
  attachment: Schema.optionalKey(Schema.Literal(true)),
  // The Mailing List Identity of its List-Id field, '' when it conveys none. Absent where the read
  // left its fields out and from rows saved before it was kept, whose list is unknown.
  list: Schema.optionalKey(Schema.String),
  // Set on the history row of a message that left its folder, moved or expunged; absent from rows
  // saved before it was kept.
  left: Schema.optionalKey(Schema.Literal(true)),
});
export type ImapMessage = typeof ImapMessageSchema.Type;

// One organizing change. Read state and the star are flags; every other action moves the message
// to its `destination` folder, chosen by role when the change was made.
const ImapActionSchema = Schema.Union([
  Schema.Struct({
    kind: Schema.Literals(['read', 'unread', 'star', 'unstar']),
  }),
  Schema.Struct({
    // `restore` undoes a move, back to the folder the message came from.
    kind: Schema.Literals(['archive', 'trash', 'spam', 'move', 'restore']),
    destination: Schema.NonEmptyString,
  }),
]);
export type ImapAction = typeof ImapActionSchema.Type;

const CopyUid = Schema.Struct({ uidValidity: Validity, uid: Uid });

// A change saved on this device until the server applies or refuses it, oldest first.
const PendingSchema = Schema.Struct({
  owner: Schema.optionalKey(MailboxOwnerSchema),
  id: Schema.NonEmptyString,
  action: ImapActionSchema,
  // The message as shown when the change was made; its UIDVALIDITY keeps the change from reaching
  // a different generation of the folder.
  message: ImapMessageSchema,
  // Persisted before dispatch: without a destination mapping, a move may not be replayed.
  attempts: Schema.Int.check(Schema.isGreaterThanOrEqualTo(0)),
  // Opening the message asked for it, so neither its outcome nor a refusal is announced.
  quiet: Schema.optionalKey(Schema.Literal(true)),
  // An Undo moves the message back to the folder it came from, whatever role that folder has now.
  undoing: Schema.optionalKey(Schema.Literal(true)),
  // COPYUID is committed before the fallback may delete its source. Recovery finishes this copy.
  copied: Schema.optionalKey(CopyUid),
  // An unbound legacy receipt cannot become a Profile's partial copy.
  discardOnly: Schema.optionalKey(Schema.Literal(true)),
  // A Mail Rule of the Swift apps made this change. See `withoutRuleChanges`.
  rule: Schema.optionalKey(Schema.Unknown),
});
export type ImapPending = typeof PendingSchema.Type;

// A move the server applied, from message ID `from` to `to`, or to no ID the server said.
const RelocationSchema = Schema.Struct({
  from: Schema.NonEmptyString,
  to: Schema.optionalKey(Schema.NonEmptyString),
});
export type ImapRelocation = typeof RelocationSchema.Type;

const FolderCacheSchema = Schema.Struct({
  uidValidity: Validity,
  uidNext: Schema.Int.check(Schema.isGreaterThanOrEqualTo(0)),
  messages: Schema.Array(ImapMessageSchema),
  // Set where the read that produced the cache listed every message the folder held; absent
  // otherwise and from caches saved before it was kept. Messages leaving the folder since keep it.
  whole: Schema.optionalKey(Schema.Literal(true)),
  // When this device began the read that produced the cache, as an ISO instant; absent from caches
  // saved before it was kept.
  synchronizedAt: Schema.optionalKey(SynchronizationTime),
});
export type FolderCache = typeof FolderCacheSchema.Type;

// One folder's Historical Metadata Backfill under its UIDVALIDITY. A pass downloads the UIDs from
// `above` up to, not including, `below`, newest first, and ends once `below` reaches `above`; `top`
// is the UIDNEXT the latest pass began at, so the next one reads only what arrived since.
const FolderHistorySchema = Schema.Struct({
  folder: Schema.NonEmptyString,
  uidValidity: Validity,
  top: Schema.Int.check(Schema.isGreaterThanOrEqualTo(0)),
  above: Schema.Int.check(Schema.isGreaterThanOrEqualTo(0)),
  below: Schema.Int.check(Schema.isGreaterThanOrEqualTo(0)),
  // How many messages the folder held at its latest history read.
  total: Schema.Int.check(Schema.isGreaterThanOrEqualTo(0)),
  // Each saved segment, holding one read's messages until expunges are reconciled.
  segments: Schema.Array(
    Schema.Struct({
      name: Schema.NonEmptyString,
      count: Schema.Int.check(Schema.isGreaterThanOrEqualTo(0)),
      // Upper bound on receivedAt for paging. Absent on older downloads.
      newest: Schema.optionalKey(Schema.String),
    }),
  ),
  // The next segment whose messages are checked against the server for expunges.
  checking: Schema.optionalKey(
    Schema.Int.check(Schema.isGreaterThanOrEqualTo(0)),
  ),
  // Every message below `top` was downloaded once.
  complete: Schema.optionalKey(Schema.Literal(true)),
  // Some segment's messages were saved with their recipients.
  addressed: Schema.optionalKey(Schema.Literal(true)),
  // Messages no cached folder lists whose bodies, opened from this history, the device keeps until
  // they leave it (#3992).
  bodies: Schema.optionalKey(Schema.Array(Schema.NonEmptyString)),
  // A refresh confirmed these departures while a segment was unreadable.
  departed: Schema.optionalKey(Schema.Array(Uid)),
});
export type ImapFolderHistory = typeof FolderHistorySchema.Type;

// Each folder's checkpoint is committed with the messages it produced, so an interrupted
// synchronization repeats at most the step that did not commit.
const DocumentSchema = Schema.Struct({
  version: Schema.Literal(1),
  folders: Schema.Array(FolderSchema),
  // Whether that listing named every folder, which the Swift apps rely on.
  listsAll: Schema.optionalKey(Schema.Boolean),
  // Cached folders, most recently opened first after the Inbox.
  mailboxes: Schema.Array(
    Schema.Struct({ name: Schema.NonEmptyString, cache: FolderCacheSchema }),
  ),
  // What the server advertised at the last listing; absent before it was first read.
  capabilities: Schema.optionalKey(Capabilities),
  pending: Schema.optionalKey(Schema.Array(PendingSchema)),
  // A refused move left a destination copy that an explicit retry must verify.
  partialCopies: Schema.optionalKey(
    Schema.Array(
      Schema.Struct({
        owner: MailboxOwnerSchema,
        from: Schema.NonEmptyString,
        destination: Schema.NonEmptyString,
        copied: CopyUid,
      }),
    ),
  ),
  // Applied moves the Inbox's `relocated` has not kept yet, oldest first, repeated after relaunch.
  relocations: Schema.optionalKey(Schema.Array(RelocationSchema)),
  rules: Schema.optionalKey(RuleRunSchema),
  // Parts of earlier histories that the Swift apps still have to read, so their segments stay.
  unopened: Schema.optionalKey(
    Schema.Array(
      Schema.StructWithRest(
        Schema.Struct({
          segments: Schema.Array(
            Schema.StructWithRest(
              Schema.Struct({ name: Schema.NonEmptyString }),
              unknownFields,
            ),
          ),
        }),
        unknownFields,
      ),
    ),
  ),
  // Historical Metadata Backfill of each folder that began one; kept apart from the cached folders,
  // so evicting a folder's newest messages never discards its downloaded history.
  history: Schema.optionalKey(Schema.Array(FolderHistorySchema)),
  // Invitation Responses sent from this mailbox, as for Gmail.
  responses: Schema.optionalKey(Schema.Array(InvitationResponseSchema)),
});
export type ImapDocument = typeof DocumentSchema.Type;
const SavedSchema = Schema.fromJsonString(
  Schema.StructWithRest(
    Schema.Struct({
      ...DocumentSchema.fields,
      pending: Schema.optionalKey(
        Schema.Array(Schema.StructWithRest(PendingSchema, unknownFields)),
      ),
    }),
    unknownFields,
  ),
);
const decodeSaved = Schema.decodeUnknownEffect(SavedSchema);
export const decodeDocument = (
  document: unknown,
): Effect.Effect<ImapDocument, Schema.SchemaError> =>
  decodeSaved(document).pipe(Effect.map(withoutRuleChanges));
export const encodeDocument = Schema.encodeEffect(SavedSchema);

const CacheSchema = Schema.Struct({
  revision: Schema.Int.check(Schema.isGreaterThanOrEqualTo(0)),
  address: Schema.NonEmptyString,
  generation: Schema.NonEmptyString,
  owner: Schema.optionalKey(Schema.NonEmptyString),
  document: Schema.NullOr(Schema.String),
  availability: Schema.optionalKey(Schema.Literal('retry')),
});
export const decodeCache = Schema.decodeUnknownEffect(CacheSchema);
export const decodeCommit = Schema.decodeUnknownEffect(
  Schema.Struct({ revision: Schema.Int }),
);
// An open native IMAP session, named by an opaque handle.
export const decodeSession = Schema.decodeUnknownEffect(
  Schema.Struct({ session: Schema.NonEmptyString }),
);
export const decodeCapabilities = Schema.decodeUnknownEffect(
  Schema.Struct({ capabilities: Schema.Array(Schema.String) }),
);
// Each folder as the server lists it: its name, LIST attributes such as `\Sent` or `\Noselect`,
// and its hierarchy delimiter.
const ListedFolderSchema = Schema.Struct({
  name: Schema.NonEmptyString,
  attributes: Schema.Array(Schema.String),
  delimiter: Schema.optionalKey(Schema.NonEmptyString),
});
// `skippable` holds the LIST patterns of other users' and shared namespaces, a namespace root or a
// prefix ending in `*`: SwiftMail skips one the server refuses without saying which.
export const decodeListedFolders = Schema.decodeUnknownEffect(
  Schema.Struct({
    folders: Schema.Array(ListedFolderSchema),
    skippable: Schema.optionalKey(Schema.Array(Schema.NonEmptyString)),
  }),
);

// Special-use attributes (RFC 6154) and the role each gives its folder.
const specialUse = [
  [String.raw`\Archive`, 'archive'],
  [String.raw`\Drafts`, 'drafts'],
  [String.raw`\Junk`, 'junk'],
  [String.raw`\Sent`, 'sent'],
  [String.raw`\Trash`, 'trash'],
  [String.raw`\All`, 'all'],
  [String.raw`\Flagged`, 'flagged'],
] as const;

// The folder list and capabilities as the cache keeps them. Only ASCII INBOX case variants name
// the Inbox, which shares a cache and message-ID namespace; a folder marked `\Inbox` is one too.
export const folderListing = (
  listed: ReadonlyArray<typeof ListedFolderSchema.Type>,
  capabilities: readonly string[],
): Readonly<{ folders: ImapFolder[] } & ImapCapabilities> => {
  const advertised = new Set(capabilities.map((name) => name.toUpperCase()));
  return {
    folders: listed.map(({ name, attributes, delimiter }) => {
      const named = name.toLowerCase() === 'inbox';
      const inbox = named || attributes.includes(String.raw`\Inbox`);
      return {
        name: named ? inboxFolder : name,
        roles: [
          ...(inbox ? ['inbox'] : []),
          ...specialUse
            .filter(([attribute]) => attributes.includes(attribute))
            .map(([, role]) => role),
        ],
        selectable: !attributes.includes(String.raw`\Noselect`),
        ...(delimiter === undefined ? {} : { delimiter }),
      };
    }),
    moves: advertised.has('MOVE') || advertised.has('UIDPLUS'),
    idle: advertised.has('IDLE'),
  };
};
// A folder selected for changes, by its UIDVALIDITY.
export const decodeSelected = Schema.decodeUnknownEffect(
  Schema.Struct({ uidValidity: Validity }),
);
// Where COPYUID says a moved or copied message went, when the server reported it.
export const decodeReceipt = Schema.decodeUnknownEffect(
  Schema.Struct({
    uidValidity: Schema.optionalKey(Validity),
    uid: Schema.optionalKey(Uid),
  }),
);
// The kinds of event the server sent before an IDLE wait ended; none when it stayed quiet.
const IdleEventSchema = Schema.Literals([
  'exists',
  'expunge',
  'vanished',
  'recent',
  'flags',
  'fetch',
  'alert',
  'capability',
  'bye',
]);
export const decodeIdle = Schema.decodeUnknownEffect(
  Schema.Struct({ events: Schema.Array(IdleEventSchema) }),
);
// New, removed or changed messages are a change; BYE closes the connection; anything else, such as
// an alert or a changed flag list, is neither, so the wait goes on.
export const idleOutcome = (
  events: ReadonlyArray<typeof IdleEventSchema.Type>,
): 'changed' | 'closing' | 'neither' | 'quiet' => {
  if (
    events.some((event) =>
      ['exists', 'expunge', 'vanished', 'fetch'].includes(event),
    )
  ) {
    return 'changed';
  }
  if (events.includes('bye')) {
    return 'closing';
  }
  return events.length === 0 ? 'quiet' : 'neither';
};
const EnvelopeSchema = Schema.Struct({
  uid: Uid,
  flags: Schema.Array(Schema.String),
  received: Schema.Finite,
  size: Schema.Int,
  sender: Schema.String,
  address: Schema.String,
  subject: Schema.String,
  // When the sender says it was sent; absent where it doesn't. Kept of Sent mail only.
  sent: Schema.optionalKey(Schema.Finite),
  // The addresses in its To, Cc and Bcc; dropped unless it is Sent mail.
  recipients: Schema.optionalKey(Schema.Array(Schema.String)),
  // Its Message-ID, In-Reply-To and References in header order.
  messageId: Schema.optionalKey(Schema.String),
  inReplyTo: Schema.optionalKey(Schema.String),
  references: Schema.optionalKey(Schema.Array(Schema.String)),
  // Its top-level Content-Type fields; absent where it names none or the read left them out.
  contentTypes: Schema.optionalKey(Schema.Array(Schema.String)),
  // Its List-Id fields, empty where it names none; absent where the read left them out.
  listIds: Schema.optionalKey(Schema.Array(Schema.String)),
});
export type Envelope = typeof EnvelopeSchema.Type;
// A searched folder's newest matches under its UIDVALIDITY, and how many matched in all.
export const decodeSearch = Schema.decodeUnknownEffect(
  Schema.Struct({
    uidValidity: Validity,
    uids: Schema.Array(Uid),
    total: Schema.Int.check(Schema.isGreaterThanOrEqualTo(0)),
  }),
);
// What EXAMINE reported: the folder's UIDVALIDITY, its UIDNEXT (0 when the server names none) and
// how many messages it holds.
export const decodeSelection = Schema.decodeUnknownEffect(
  Schema.Struct({
    uidValidity: Validity,
    uidNext: Schema.Int.check(Schema.isGreaterThanOrEqualTo(0)),
    messages: Schema.Int.check(Schema.isGreaterThanOrEqualTo(0)),
  }),
);
export const decodeEnvelopes = Schema.decodeUnknownEffect(
  Schema.Struct({ messages: Schema.Array(EnvelopeSchema) }),
);
const FlagsSchema = Schema.Struct({
  uid: Uid,
  flags: Schema.Array(Schema.String),
});
// The flags of the named messages still in the folder.
export const decodeFlags = Schema.decodeUnknownEffect(
  Schema.Struct({ flags: Schema.Array(FlagsSchema) }),
);
// What a folder synchronization read: its identity, new or listed messages, and the flags of the
// already-known messages that remain. `reset` lists the newest messages afresh. `earlier` holds the
// arrivals older than the newest window when more arrived than it keeps, which are never cached.
export type FolderRead = Readonly<{
  uidValidity: number;
  uidNext: number;
  reset: boolean;
  // How many messages the folder held when the read examined it, and its UIDNEXT then.
  total: number;
  examinedNext: number;
  messages: readonly Envelope[];
  flags: ReadonlyArray<typeof FlagsSchema.Type>;
  earlier?: readonly ImapMessage[];
}>;
// One history read: the folder's UIDVALIDITY, UIDNEXT and message count, the newest messages of the
// requested UID range, the exclusive cursor its next read starts below, and which of the known UIDs
// remain.
const HistoryReadSchema = Schema.Struct({
  uidValidity: Validity,
  uidNext: Schema.Int.check(Schema.isGreaterThanOrEqualTo(0)),
  total: Schema.Int.check(Schema.isGreaterThanOrEqualTo(0)),
  messages: Schema.Array(EnvelopeSchema),
  below: Schema.Int.check(Schema.isGreaterThanOrEqualTo(0)),
  present: Schema.Array(Uid),
});
export type HistoryRead = typeof HistoryReadSchema.Type;
export const decodeHistoryRead = Schema.decodeUnknownEffect(HistoryReadSchema);
// A saved history segment: the messages of one read.
const SegmentSchema = Schema.fromJsonString(Schema.Array(ImapMessageSchema));
export const encodeSegment = Schema.encodeEffect(SegmentSchema);
export const decodeSegment = Schema.decodeUnknownEffect(SegmentSchema);
export const decodeRaw = Schema.decodeUnknownEffect(
  Schema.Struct({ data: Schema.String }),
);
// Each still-present message's Content-Type and Content-Disposition fields, unfolded.
export const decodeHeaders = Schema.decodeUnknownEffect(
  Schema.Struct({
    messages: Schema.Array(
      Schema.Struct({
        uid: Uid,
        headers: Schema.Array(
          Schema.Struct({ name: Schema.String, value: Schema.String }),
        ),
      }),
    ),
  }),
);
export const decodeBodyCommit = Schema.decodeUnknownEffect(
  Schema.Struct({ admitted: Schema.Boolean }),
);

const seen = String.raw`\seen`;

export const messageId = (folder: string, uidValidity: number, uid: number) =>
  `${uidValidity}.${uid}.${folder}`;

// Whether `id` names a message of this folder at another UIDVALIDITY.
export const ofOtherGeneration = (
  id: string,
  folder: string,
  uidValidity: number,
) => {
  const suffix = `.${folder}`;
  return (
    !id.startsWith(`${uidValidity}.`) &&
    id.endsWith(suffix) &&
    /^\d+\.\d+$/u.test(id.slice(0, id.length - suffix.length))
  );
};

const flagged = String.raw`\flagged`;
const draft = String.raw`\draft`;

// The read state, star and draft mark the message's flags give it.
const flagsOf = (flags: readonly string[]) => {
  const set = new Set(flags.map((flag) => flag.toLowerCase()));
  return {
    unread: !set.has(seen),
    flagged: set.has(flagged),
    ...(set.has(draft) ? { draft: true as const } : {}),
  };
};

// A message with the flags the server gives it now.
const withFlags = (
  message: ImapMessage,
  flags: readonly string[],
): ImapMessage => ({ ...Struct.omit(message, ['draft']), ...flagsOf(flags) });

// A message with a flag change shown: read state or the star.
export const withFlag = (
  message: ImapMessage,
  { kind }: Readonly<{ kind: 'read' | 'unread' | 'star' | 'unstar' }>,
): ImapMessage =>
  kind === 'read' || kind === 'unread'
    ? { ...message, unread: kind === 'unread' }
    : { ...message, flagged: kind === 'star' };

// The last instant of the years an ISO instant writes with four digits, which sort as text.
const lastSent = Date.UTC(9999, 11, 31, 23, 59, 59, 999);
// When Sent mail was sent: its envelope's date, unless it names none or one no row can order by.
const sentAt = ({ sent, received }: Envelope) =>
  new Date(
    sent !== undefined && sent >= 0 && sent <= lastSent ? sent : received,
  ).toISOString();

// The first valid References ID names the Thread, then In-Reply-To, then the message's own ID.
// A subject never groups messages.
const threadOf = ({ references, inReplyTo, messageId: own }: Envelope) => {
  const thread =
    references?.find(isMessageId) ?? [inReplyTo, own].find(isMessageId);
  return thread === undefined ? {} : { thread };
};

// A listed message from its envelope in the folder at that UIDVALIDITY.
export const listedMessage = (
  folder: string,
  uidValidity: number,
  message: Envelope,
): ImapMessage => ({
  id: messageId(folder, uidValidity, message.uid),
  folder,
  uidValidity,
  uid: message.uid,
  sender: message.sender === '' ? message.address : message.sender,
  address: message.address,
  subject: message.subject,
  preview: '',
  receivedAt: new Date(message.received).toISOString(),
  ...flagsOf(message.flags),
  ...threadOf(message),
  ...(mixedContent({
    headers: (message.contentTypes ?? []).map((value) => ({
      name: 'Content-Type',
      value,
    })),
  })
    ? { attachment: true as const }
    : {}),
  ...(message.listIds === undefined
    ? {}
    : { list: mailingListOf(message.listIds[0] ?? '') ?? '' }),
  ...(message.recipients === undefined
    ? {}
    : {
        recipients: recipientAddresses(message.recipients),
        sentAt: sentAt(message),
      }),
});

// Newest UID first: the order a folder's arrivals take, which trims the cache window.
const byUid = Order.flip(
  Order.mapInput(Order.Number, ({ uid }: ImapMessage) => uid),
);
const newestReceived = Order.combine(
  Order.flip(
    Order.mapInput(Order.String, ({ receivedAt }: ImapMessage) => receivedAt),
  ),
  byUid,
);
export const newestFirst = (messages: readonly ImapMessage[]) =>
  Arr.sort(messages, newestReceived);

// Applies one folder synchronization to its cache: a reset or a new UIDVALIDITY replaces it, and
// otherwise known messages keep only those still present, with the flags read now.
export function applyFolderRead(
  folder: string,
  cached: FolderCache | undefined,
  read: FolderRead,
): FolderCache {
  const fresh = read.messages.map((message) =>
    listedMessage(folder, read.uidValidity, message),
  );
  const replaced =
    read.reset ||
    cached === undefined ||
    cached.uidValidity !== read.uidValidity;
  const flags = new Map(read.flags.map(({ uid, flags: set }) => [uid, set]));
  const kept = replaced
    ? []
    : cached.messages.flatMap((message) => {
        const current = flags.get(message.uid);
        return current === undefined ? [] : [withFlags(message, current)];
      });
  // One row per UID, a known row over a fresh one: a server may report a message twice, as with an
  // unsolicited FETCH, and an older cache may hold one twice.
  const merged = Arr.sort(
    [...new Map([...fresh, ...kept].map((row) => [row.uid, row])).values()],
    byUid,
  ).slice(0, window);
  return {
    uidValidity: read.uidValidity,
    uidNext: read.uidNext,
    messages: newestFirst(merged),
    // Mail that arrived after the examination does not stand in for mail it counted.
    ...(merged.filter(({ uid }) => uid < read.examinedNext).length >= read.total
      ? { whole: true as const }
      : {}),
  };
}

// A message as the history of a folder it left keeps it.
export const withoutRecipients = (message: ImapMessage): ImapMessage => ({
  ...message,
  recipients: [],
  left: true,
});

// What a read learned of the cached rows: those gone, and those whose \Draft flag changed.
export const revisions = (
  cached: FolderCache | undefined,
  read: FolderRead,
) => {
  const flags = new Map(read.flags.map(({ uid, flags: set }) => [uid, set]));
  const revised = new Map<number, (message: ImapMessage) => ImapMessage>();
  for (const row of read.reset ? [] : (cached?.messages ?? [])) {
    const current = flags.get(row.uid);
    if (current === undefined) {
      revised.set(row.uid, withoutRecipients);
    } else if (withFlags(row, current).draft !== row.draft) {
      revised.set(row.uid, (message) => withFlags(message, current));
    }
  }
  return revised;
};

// The unread mail a read brought newly into the folder: UIDs from the cached UIDNEXT on, under the
// same UIDVALIDITY, with an INTERNALDATE no earlier than the previous read began. A first listing,
// a reset or new UIDVALIDITY and refilled older mail never arrive, nor does mail moved in, which
// keeps its INTERNALDATE, unless it reached another folder since the previous read. `listed` are in
// the cache; `earlier` are the arrivals among the read's `earlier` messages.
export function arrivedMessages(
  cached: FolderCache | undefined,
  read: FolderRead,
  next: FolderCache,
) {
  if (
    cached === undefined ||
    cached.synchronizedAt === undefined ||
    read.reset ||
    cached.uidValidity !== read.uidValidity
  ) {
    return { listed: [], earlier: [] };
  }
  const since = newMailSince(cached.synchronizedAt);
  const arrival = ({ uid, unread, receivedAt }: ImapMessage) =>
    unread && uid >= cached.uidNext && receivedAt >= since;
  return {
    listed: next.messages.filter(arrival),
    earlier: (read.earlier ?? []).filter(arrival),
  };
}
