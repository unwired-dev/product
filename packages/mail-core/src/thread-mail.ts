import * as Arr from 'effect/Array';
import * as Order from 'effect/Order';

import type { ImapDocument, ImapMessage } from './imap-model.ts';
import type { GmailMessage, MailboxDocument } from './mailbox-document.ts';
import type { SavedMail } from './saved-mail.ts';

import { labelsOf } from './gmail-actions.ts';
import { segmentNames } from './gmail-history.ts';
import { pinnedThread } from './pins.ts';
import { imapFolderMail, stored } from './saved-mail.ts';

// The saved messages of some of a mailbox's Threads, newest first; `failed` when the saved mail
// could not be read, which is not the same as none.
export type ThreadMail<M> =
  | Readonly<{ kind: 'read'; messages: readonly M[] }>
  | Readonly<{ kind: 'failed' }>;

type Row = Readonly<{ id: string; receivedAt: string }>;
const newest = Order.flip(
  Order.combine(
    Order.mapInput(Order.String, ({ receivedAt }: Row) => receivedAt),
    Order.mapInput(Order.String, ({ id }: Row) => id),
  ),
);

// The saved messages the lookup keeps, newest first.
export const threadMail = <M extends Row>(
  saved: SavedMail<M>,
  segments: ReadonlyMap<string, readonly M[]>,
): ThreadMail<M> => ({
  kind: 'read',
  messages: Arr.sort(saved.rows(segments).filter(saved.keeps), newest),
});

// Each message once, in its latest state, unless `drops` that state, as a Draft's.
const latest = <M extends Row>(
  rows: readonly M[],
  drops: (message: M) => boolean,
) =>
  [...new Map(rows.map((message) => [message.id, message])).values()].filter(
    (message) => !drops(message),
  );

// A Microsoft folder's cached rows, without those whose latest change its history recorded is
// leaving the folder or a draft: the cache keeps them until its own next read. A message stays a
// draft while it stays in its folder, as sending one moves it to Sent Items.
const cachedIn = (
  { graphHistory }: MailboxDocument,
  folder: string,
  rows: readonly GmailMessage[],
) => {
  const changes = new Map(
    graphHistory?.folders
      .find((entry) => entry.folder === folder)
      ?.history.changes.map(({ id, message }) => [id, message]),
  );
  return rows.filter(({ id }) => {
    const change = changes.get(id);
    return !changes.has(id) || (change !== undefined && change.draft !== true);
  });
};

// The messages of `threads` a Gmail or Microsoft mailbox saved: Gmail's history of All Mail, or
// Microsoft's of each folder, and the cached views after them. Drafts never count.
export const savedThreads = (
  document: MailboxDocument,
  threads: ReadonlySet<string>,
): SavedMail<GmailMessage> => {
  const { history, graphHistory, views = [], messages } = document;
  // Graph saves a draft it lists in Sent Items as addressed to nobody, which sent mail never is.
  const microsoft = document.checkpoint.kind.startsWith('graph-');
  const histories = [
    ...(history === undefined ? [] : [history]),
    ...(graphHistory?.folders ?? []).map((entry) => entry.history),
  ];
  return {
    names: histories.flatMap(segmentNames),
    rows: (segments) =>
      latest(
        [
          ...histories.flatMap((each) => stored(each, segments)),
          ...views.flatMap((view) =>
            cachedIn(document, view.label, view.messages),
          ),
          ...cachedIn(document, 'INBOX', messages),
        ],
        (message) =>
          labelsOf(message).includes('DRAFT') ||
          message.draft === true ||
          (microsoft &&
            labelsOf(message).includes('SENT') &&
            message.recipients?.length === 0),
      ),
    keeps: (message) => threads.has(pinnedThread(message)),
  };
};

// The messages of `threads` an IMAP mailbox saved, in every folder but Drafts: each IMAP Thread is
// one message. A history row of a message that left its folder never counts.
export const savedImapThreads = (
  document: ImapDocument,
  threads: ReadonlySet<string>,
): SavedMail<ImapMessage> => {
  const drafts = new Set(
    document.folders
      .filter(({ roles }) => roles.includes('drafts'))
      .map(({ name }) => name),
  );
  const folders = [
    ...new Set([
      ...document.mailboxes.map(({ name }) => name),
      ...(document.history ?? []).map(({ folder }) => folder),
    ]),
  ]
    .filter((folder) => !drafts.has(folder))
    .map((folder) => imapFolderMail(document, folder));
  return {
    names: folders.flatMap(({ names }) => names),
    rows: (segments) =>
      latest(
        folders.flatMap(({ rows }) => rows(segments)),
        ({ draft, left }) => draft === true || left === true,
      ),
    keeps: (message) => threads.has(pinnedThread(message)),
  };
};
