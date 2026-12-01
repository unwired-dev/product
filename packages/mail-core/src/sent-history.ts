import * as Arr from 'effect/Array';
import * as Effect from 'effect/Effect';
import * as Option from 'effect/Option';
import * as Order from 'effect/Order';

import type { ImapDocument, ImapMessage } from './imap-model.ts';
import type {
  Cache,
  GmailMessage,
  MailboxDocument,
  MailboxHistory,
} from './mailbox-document.ts';

import { inView, labelsOf } from './gmail-actions.ts';
import { overlaid, segmentNames } from './gmail-history.ts';
import { imapOwnFolder } from './imap-actions.ts';

// Which saved Sent message to one address is the latest, if any; `failed` when the saved mail could
// not be read, which is not the same as no match.
export type LatestSent =
  | Readonly<{
      kind: 'read';
      latest?: Readonly<{ from: string; sentAt: string }>;
      // When the latest Sent message with unknown recipients was sent, if no match is as late.
      unknownSince?: string;
    }>
  | Readonly<{ kind: 'failed' }>;

// What a lookup reads of one saved row.
type SentRow = Pick<
  GmailMessage,
  'id' | 'address' | 'receivedAt' | 'recipients' | 'sentAt'
>;

// The Sent mail one saved document names: its history segments, and every row, later states of one
// message last, once those are read.
export type SavedSent<M> = Readonly<{
  names: readonly string[];
  rows: (segments: ReadonlyMap<string, readonly M[]>) => readonly M[];
  isSent: (message: M) => boolean;
}>;

const isSent = (message: GmailMessage) => inView('SENT', labelsOf(message));

// Gmail's history of All Mail, or Microsoft's of Sent Items, its only folder of Sent mail.
const sentHistories = ({ history, graphHistory }: MailboxDocument) => [
  ...(history === undefined ? [] : [history]),
  ...(graphHistory?.folders ?? []).flatMap((entry) =>
    entry.folder === 'SENT' ? [entry.history] : [],
  ),
];

// A history's stored messages, later states last. While a new pass lists everything again, the last
// pass counts beside what the new one listed, which is newer than the changes before it began.
const stored = (
  history: MailboxHistory,
  segments: ReadonlyMap<string, readonly GmailMessage[]>,
) => {
  const { changes, current, previous, reconcilingThrough = 0 } = history;
  const messages = (names: ReadonlyArray<Readonly<{ name: string }>>) =>
    names.flatMap(({ name }) => segments.get(name) ?? []);
  return [
    ...overlaid(changes, messages(previous?.segments ?? [])),
    ...overlaid(
      changes,
      changes.flatMap(({ message }) => message ?? []),
    ),
    ...overlaid(changes.slice(reconcilingThrough), messages(current.segments)),
  ];
};

// Whom Sent mail was addressed to and when it was sent, by ID, where recipients are known. A row that
// kept its time of sending is never replaced by one that did not. Gmail's rows keep none, as they
// are dated by it.
const knownSent = (messages: readonly SentRow[]) => {
  const known = new Map<
    string,
    Pick<GmailMessage, 'sentAt'> & { recipients: readonly string[] }
  >();
  for (const { id, recipients, sentAt } of messages) {
    if (
      recipients !== undefined &&
      (sentAt !== undefined || known.get(id)?.sentAt === undefined)
    ) {
      known.set(id, {
        recipients,
        ...(sentAt === undefined ? {} : { sentAt }),
      });
    }
  }
  return known;
};

type Sent = Readonly<{ id: string; from: string; sentAt: string }>;
const newestSent = Order.flip(
  Order.combine(
    Order.mapInput(Order.String, ({ sentAt }: Sent) => sentAt),
    Order.mapInput(Order.String, ({ id }: Sent) => id),
  ),
);

// The answer among these segments and rows, later states of one message last. An older state, or a
// row the segments listed before a change replaced it, may know what a later one, such as a change made
// before recipients were kept, does not: it never changes.
const answered = <M extends SentRow>(
  sentMail: SavedSent<M>,
  segments: ReadonlyMap<string, readonly M[]>,
  address: string,
): LatestSent => {
  const messages = sentMail.rows(segments);
  const wanted = address.toLowerCase();
  const known = knownSent([...[...segments.values()].flat(), ...messages]);
  const sent = Arr.sort(
    [...new Map(messages.map((message) => [message.id, message])).values()]
      .filter(sentMail.isSent)
      .map(({ id, address: from, receivedAt }) => ({
        id,
        from,
        sentAt: known.get(id)?.sentAt ?? receivedAt,
      })),
    newestSent,
  );
  const match = sent.find(({ id }) =>
    known
      .get(id)
      ?.recipients.some((recipient) => recipient.toLowerCase() === wanted),
  );
  const unknown = sent.find(
    ({ id, sentAt }) =>
      !known.has(id) && (match === undefined || sentAt > match.sentAt),
  );
  return {
    kind: 'read',
    ...(match === undefined
      ? {}
      : { latest: { from: match.from, sentAt: match.sentAt } }),
    ...(unknown === undefined ? {} : { unknownSince: unknown.sentAt }),
  };
};

// The Sent mail of a Gmail or Microsoft mailbox.
export const savedSent = (
  document: MailboxDocument,
): SavedSent<GmailMessage> => {
  const histories = sentHistories(document);
  const microsoft = document.checkpoint.kind.startsWith('graph-');
  const rows = [
    ...(document.views ?? []).flatMap(({ messages }) => messages),
    ...document.messages,
  ];
  return {
    names: histories.flatMap(segmentNames),
    // Each Microsoft row knows only the folder it was read in, so one elsewhere takes none away.
    rows: (segments) => [
      ...histories.flatMap((history) => stored(history, segments)),
      ...(microsoft ? rows.filter(isSent) : rows),
    ],
    isSent,
  };
};

// IMAP's Sent folder, with the cached rows, whose flags are read again, after its history; undefined
// without exactly one. Where the two disagree about its UIDVALIDITY, which only rises, the folder
// was made anew and the lower one's rows no longer name its mail.
export const savedImapSent = ({
  folders,
  history,
  mailboxes,
}: ImapDocument): SavedSent<ImapMessage> | undefined => {
  const folder = imapOwnFolder(folders, 'sent');
  if (folder === undefined) {
    return undefined;
  }
  const cached = mailboxes.find(({ name }) => name === folder)?.cache;
  const downloaded = history?.find((saved) => saved.folder === folder);
  const cachedAs = cached?.uidValidity ?? 0;
  const downloadedAs = downloaded?.uidValidity ?? 0;
  const names =
    downloadedAs < cachedAs
      ? []
      : (downloaded?.segments ?? []).map(({ name }) => name);
  return {
    names,
    rows: (segments) => {
      const rows = [
        ...names.flatMap((name) => segments.get(name) ?? []),
        ...(cachedAs < downloadedAs ? [] : (cached?.messages ?? [])),
      ];
      // Either of a message's rows may be the one read since it was flagged \Draft.
      const drafts = new Set(
        rows.filter(({ draft }) => draft).map(({ id }) => id),
      );
      return rows.filter(({ id }) => !drafts.has(id));
    },
    isSent: () => true,
  };
};

// Adds the Sent mail of each segment not read yet; false once one is missing.
const readInto = Effect.fnUntraced(function* <M, E>(
  segments: Map<string, readonly M[]>,
  saved: SavedSent<M>,
  read: (name: string) => Effect.Effect<Option.Option<readonly M[]>, E>,
) {
  for (const name of saved.names) {
    if (!segments.has(name)) {
      const segment = yield* read(name);
      if (Option.isNone(segment)) {
        return false;
      }
      segments.set(name, segment.value.filter(saved.isSent));
    }
  }
  return true;
});

// Reads the mailbox's saved document and every segment it names, failing with `missing` without one.
// A segment a concurrent commit replaced is looked for again in the newer document, and those
// already read are kept, as a segment's content never changes. Undefined when the mailbox is no
// longer open here, or what it saved names no Sent mail.
// ponytail: each lookup reads the whole history, which a mailbox without a match needs anyway; an
// index of Sent addresses beside the document would avoid it.
export const latestSentIn = Effect.fnUntraced(function* <
  C extends Pick<Cache, 'revision' | 'generation'>,
  M extends SentRow,
  E,
>(
  address: string,
  {
    open,
    read,
    missing,
  }: Readonly<{
    open: Effect.Effect<
      Readonly<{ cache: C; sent: SavedSent<M> | undefined }> | undefined,
      E
    >;
    read: (
      scope: C,
      name: string,
    ) => Effect.Effect<Option.Option<readonly M[]>, E>;
    missing: Effect.Effect<never, E>;
  }>,
): Effect.fn.Return<LatestSent | undefined, E> {
  const segments = new Map<string, readonly M[]>();
  for (let tried: C | undefined = undefined; ;) {
    const saved: Effect.Success<typeof open> = yield* open;
    if (saved?.sent === undefined) {
      return undefined;
    }
    const { cache, sent } = saved;
    if (
      tried?.revision === cache.revision &&
      tried.generation === cache.generation
    ) {
      return yield* missing;
    }
    tried = cache;
    if (yield* readInto(segments, sent, (name) => read(cache, name))) {
      return answered(sent, segments, address);
    }
  }
});
