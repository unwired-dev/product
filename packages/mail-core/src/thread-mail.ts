import * as Arr from 'effect/Array';
import * as Order from 'effect/Order';

import type { ImapDocument, ImapMessage } from './imap-model.ts';
import type {
  GmailMessage,
  MailboxDocument,
  MailboxHistory,
} from './mailbox-document.ts';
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

// `messages`, newest first, with `message` among them.
export const including = <M extends Row>(messages: readonly M[], message: M) =>
  messages.some(({ id }) => id === message.id)
    ? messages
    : Arr.sort([...messages, message], newest);

// Whether a Gmail or Microsoft message is a Draft, which a Thread's mail never lists.
const isDraft = (message: GmailMessage) =>
  labelsOf(message).includes('DRAFT') || message.draft === true;

// The `saved` messages with the `held` ones but Drafts, Spam and Trash, newest first.
export const withHeldThreads = (
  saved: readonly GmailMessage[],
  held: readonly GmailMessage[],
) => {
  const added = held.filter(
    (message) =>
      !isDraft(message) &&
      !labelsOf(message).some((label) => label === 'SPAM' || label === 'TRASH'),
  );
  return added.length === 0 ? saved : Arr.sort([...saved, ...added], newest);
};

// Each message once, in its latest state, unless `drops` that state, as a Draft's.
const latest = <M extends Row>(
  rows: readonly M[],
  drops: (message: M) => boolean,
) =>
  [...new Map(rows.map((message) => [message.id, message])).values()].filter(
    (message) => !drops(message),
  );

// A Microsoft folder's cached rows, without those its history recorded leaving the folder, which
// the cache keeps until its own next read, or last saw as a draft: a message stays a draft while it
// stays in its folder, as sending one moves it to Sent Items.
const cachedIn = (
  history: MailboxHistory | undefined,
  segments: ReadonlyMap<string, readonly GmailMessage[]>,
  rows: readonly GmailMessage[],
) => {
  const removed = new Map(
    (history?.changes ?? []).map(({ id, message }) => [
      id,
      message === undefined,
    ]),
  );
  const drafts = new Set(
    latest(history === undefined ? [] : stored(history, segments), () => false)
      .filter((message) => message.draft === true)
      .map(({ id }) => id),
  );
  return rows.filter(
    ({ id, left }) =>
      left !== true && removed.get(id) !== true && !drafts.has(id),
  );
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
  const historyOf = (folder: string) =>
    graphHistory?.folders.find((entry) => entry.folder === folder)?.history;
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
            cachedIn(historyOf(view.label), segments, view.messages),
          ),
          ...cachedIn(historyOf('INBOX'), segments, messages),
        ],
        (message) =>
          isDraft(message) ||
          (microsoft &&
            labelsOf(message).includes('SENT') &&
            message.recipients?.length === 0),
      ),
    keeps: (message) => threads.has(pinnedThread(message)),
  };
};

// The messages `keeps` admits that an IMAP mailbox saved in every folder `searched` admits but
// Drafts. A history row of a message that left its folder never counts.
const savedImapMail = (
  document: ImapDocument,
  keeps: (message: ImapMessage) => boolean,
  searched: (folder: string) => boolean = () => true,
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
    .filter((folder) => !drafts.has(folder) && searched(folder))
    .map((folder) => imapFolderMail(document, folder));
  return {
    names: folders.flatMap(({ names }) => names),
    rows: (segments) =>
      latest(
        folders.flatMap(({ rows }) => rows(segments)),
        ({ draft, left }) => draft === true || left === true,
      ),
    keeps,
  };
};

// The messages of `threads` an IMAP mailbox saved, in every folder but Drafts: each IMAP Thread is
// one message.
export const savedImapThreads = (
  document: ImapDocument,
  threads: ReadonlySet<string>,
) => savedImapMail(document, (message) => threads.has(pinnedThread(message)));

// The messages of the Thread `opened` names that an IMAP mailbox saved, on the side it was opened
// from: outside the `removed` Spam and Trash folders, none of theirs; in one of them, only its own.
export const savedImapThread = (
  document: ImapDocument,
  opened: Readonly<{ folder: string; thread: string }>,
  removed: ReadonlySet<string>,
) =>
  savedImapMail(
    document,
    ({ thread }) => thread === opened.thread,
    removed.has(opened.folder)
      ? (folder) => folder === opened.folder
      : (folder) => !removed.has(folder),
  );
