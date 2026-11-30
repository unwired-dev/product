import * as Arr from 'effect/Array';
import * as Effect from 'effect/Effect';
import * as Option from 'effect/Option';
import * as Order from 'effect/Order';

import type {
  Cache,
  GmailMessage,
  MailboxDocument,
  MailboxHistory,
} from './mailbox-document.ts';

import { inView, labelsOf } from './gmail-actions.ts';
import { overlaid, segmentNames } from './gmail-history.ts';
import { SyncFailure } from './mailbox-read.ts';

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
const knownSent = (messages: readonly GmailMessage[]) => {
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

// The answer among these messages, later states of one message last. An older state, or a row the
// segments `listed` before a change replaced it, may know what a later one, such as a change made
// before recipients were kept, does not: it never changes.
const answered = (
  messages: readonly GmailMessage[],
  listed: readonly GmailMessage[],
  address: string,
): LatestSent => {
  const wanted = address.toLowerCase();
  const known = knownSent([...listed, ...messages]);
  const sent = Arr.sort(
    [...new Map(messages.map((message) => [message.id, message])).values()]
      .filter(isSent)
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

// Adds the Sent mail of each segment not read yet; false once one is missing.
const readInto = Effect.fnUntraced(function* <E>(
  segments: Map<string, readonly GmailMessage[]>,
  names: readonly string[],
  read: (
    name: string,
  ) => Effect.Effect<Option.Option<readonly GmailMessage[]>, E>,
) {
  for (const name of names) {
    if (!segments.has(name)) {
      const segment = yield* read(name);
      if (Option.isNone(segment)) {
        return false;
      }
      segments.set(name, segment.value.filter(isSent));
    }
  }
  return true;
});

// Reads the mailbox's saved document and every segment it names. A segment a concurrent commit
// replaced is looked for again in the newer document, and those already read are kept, as a
// segment's content never changes. Undefined when the mailbox is no longer open here.
// ponytail: each lookup reads the whole history, which a mailbox without a match needs anyway; an
// index of Sent addresses beside the document would avoid it.
export const latestSentIn = Effect.fnUntraced(function* <E>(
  address: string,
  {
    open,
    read,
  }: Readonly<{
    open: Effect.Effect<
      | Readonly<{ cache: Cache; document: MailboxDocument | undefined }>
      | undefined,
      E
    >;
    read: (
      scope: Cache,
      name: string,
    ) => Effect.Effect<Option.Option<readonly GmailMessage[]>, E>;
  }>,
): Effect.fn.Return<LatestSent | undefined, E | SyncFailure> {
  const segments = new Map<string, readonly GmailMessage[]>();
  for (let tried: Cache | undefined = undefined; ;) {
    const saved: Effect.Success<typeof open> = yield* open;
    if (saved?.document === undefined) {
      return undefined;
    }
    const { cache, document } = saved;
    if (
      tried?.revision === cache.revision &&
      tried.generation === cache.generation
    ) {
      return yield* new SyncFailure({
        kind: 'failed',
        cause: 'segment',
        diagnostic: 'history segment missing',
      });
    }
    tried = cache;
    const histories = sentHistories(document);
    const complete = yield* readInto(
      segments,
      histories.flatMap(segmentNames),
      (name) => read(cache, name),
    );
    if (complete) {
      const microsoft = document.checkpoint.kind.startsWith('graph-');
      const rows = [
        ...(document.views ?? []).flatMap(({ messages }) => messages),
        ...document.messages,
      ];
      // Each Microsoft row knows only the folder it was read in, so one elsewhere takes none away.
      return answered(
        [
          ...histories.flatMap((history) => stored(history, segments)),
          ...(microsoft ? rows.filter(isSent) : rows),
        ],
        [...segments.values()].flat(),
        address,
      );
    }
  }
});
