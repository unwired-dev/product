import * as Arr from 'effect/Array';
import * as Order from 'effect/Order';

import type { ImapDocument, ImapMessage } from './imap-model.ts';
import type { GmailMessage, MailboxDocument } from './mailbox-document.ts';
import type { SavedMail } from './saved-mail.ts';

import { inView, labelsOf } from './gmail-actions.ts';
import { segmentNames } from './gmail-history.ts';
import { imapOwnFolder } from './imap-actions.ts';
import { imapFolderMail, stored } from './saved-mail.ts';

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

const isSent = (message: GmailMessage) => inView('SENT', labelsOf(message));

// Gmail's history of All Mail, or Microsoft's of Sent Items, its only folder of Sent mail.
const sentHistories = ({ history, graphHistory }: MailboxDocument) => [
  ...(history === undefined ? [] : [history]),
  ...(graphHistory?.folders ?? []).flatMap((entry) =>
    entry.folder === 'SENT' ? [entry.history] : [],
  ),
];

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

// The latest Sent message to `address` among these segments and rows, later states of one message
// last. An older state, or a row the segments listed before a change replaced it, may know what a
// later one, such as a change made before recipients were kept, does not: it never changes.
export const latestSentTo =
  (address: string) =>
  <M extends SentRow>(
    sentMail: SavedMail<M>,
    segments: ReadonlyMap<string, readonly M[]>,
  ): LatestSent => {
    const messages = sentMail.rows(segments);
    const wanted = address.toLowerCase();
    const known = knownSent([...[...segments.values()].flat(), ...messages]);
    const sent = Arr.sort(
      [...new Map(messages.map((message) => [message.id, message])).values()]
        .filter(sentMail.keeps)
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
): SavedMail<GmailMessage> => {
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
    keeps: isSent,
  };
};

// `rows` without any message one of whose rows was read since it was flagged \Draft.
const withoutImapDrafts = (rows: readonly ImapMessage[]) => {
  const drafts = new Set(rows.filter(({ draft }) => draft).map(({ id }) => id));
  return rows.filter(({ id }) => !drafts.has(id));
};

// IMAP's Sent folder; undefined without exactly one.
export const savedImapSent = (
  document: ImapDocument,
): SavedMail<ImapMessage> | undefined => {
  const folder = imapOwnFolder(document.folders, 'sent');
  if (folder === undefined) {
    return undefined;
  }
  const { names, rows } = imapFolderMail(document, folder);
  return {
    names,
    rows: (segments) => withoutImapDrafts(rows(segments)),
    keeps: () => true,
  };
};
