import * as Arr from 'effect/Array';
import * as Order from 'effect/Order';

import type { ImapDocument, ImapMessage } from './imap-model.ts';
import type { GmailMessage, MailboxDocument } from './mailbox-document.ts';
import type { SavedMail } from './saved-mail.ts';

import { labelsOf } from './gmail-actions.ts';
import { segmentNames } from './gmail-history.ts';
import { pinnedThread } from './pins.ts';
import { imapFolderMail, stored, withoutImapDrafts } from './saved-mail.ts';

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

// Each message of the saved mail once, in its latest saved state, where the lookup keeps that.
export const threadMail = <M extends Row>(
  saved: SavedMail<M>,
  segments: ReadonlyMap<string, readonly M[]>,
): ThreadMail<M> => ({
  kind: 'read',
  messages: Arr.sort(
    [
      ...new Map(
        saved.rows(segments).map((message) => [message.id, message]),
      ).values(),
    ].filter(saved.keeps),
    newest,
  ),
});

// The messages of `threads` a Gmail or Microsoft mailbox saved: Gmail's history of All Mail, or
// Microsoft's of each folder, and the cached views after them. Drafts never count.
export const savedThreads = (
  document: MailboxDocument,
  threads: ReadonlySet<string>,
): SavedMail<GmailMessage> => {
  const { history, graphHistory, views = [], messages } = document;
  const histories = [
    ...(history === undefined ? [] : [history]),
    ...(graphHistory?.folders ?? []).map((entry) => entry.history),
  ];
  return {
    names: histories.flatMap(segmentNames),
    rows: (segments) => [
      ...histories.flatMap((each) => stored(each, segments)),
      ...views.flatMap((view) => view.messages),
      ...messages,
    ],
    keeps: (message) =>
      threads.has(pinnedThread(message)) &&
      !labelsOf(message).includes('DRAFT'),
  };
};

// The messages of `threads` an IMAP mailbox saved, in every folder: each IMAP Thread is one message.
export const savedImapThreads = (
  document: ImapDocument,
  threads: ReadonlySet<string>,
): SavedMail<ImapMessage> => {
  const folders = [
    ...new Set([
      ...document.mailboxes.map(({ name }) => name),
      ...(document.history ?? []).map(({ folder }) => folder),
    ]),
  ].map((folder) => imapFolderMail(document, folder));
  return {
    names: folders.flatMap(({ names }) => names),
    rows: (segments) =>
      withoutImapDrafts(folders.flatMap(({ rows }) => rows(segments))),
    keeps: (message) => threads.has(pinnedThread(message)),
  };
};
