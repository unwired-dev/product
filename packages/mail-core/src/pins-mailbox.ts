import type { ImapMessage } from './imap-inbox.ts';
import type { GmailMessage } from './inbox-store.ts';
import type { BrowsableMailbox } from './mailbox-views.ts';
import type { Pins } from './pins.ts';
import type { ThreadMail } from './thread-mail.ts';

import { allMail, labelsOf } from './gmail-actions.ts';
import { inboxFolder } from './imap-model.ts';
import { newestFirst } from './mailbox-views.ts';
import { labeledFolder } from './microsoft-graph.ts';
import { pinnedThread } from './pins.ts';

type Mail = ThreadMail<GmailMessage | ImapMessage>;
const failed: Mail = { kind: 'failed' };
const none: Mail = { kind: 'read', messages: [] };
interface Followed {
  inbox: BrowsableMailbox['inbox'];
  unsubscribe: () => void;
  // The pinned Threads the answer is for.
  threads: string;
  reading: boolean;
  // A Pin or store change arrived during a read, which is read again rather than shown.
  again: boolean;
  answer: Mail | undefined;
  // Each pinned Thread with no saved mail asked of the provider: `asking` while it is read,
  // `answered` until the saved mail is read again after, then `asked`; or the synchronization a
  // read that failed followed, which is asked again after a newer one.
  provider: Map<string, Asked>;
}
type Asked =
  | 'asking'
  | 'answered'
  | 'asked'
  | Readonly<{ failedAfter: string | undefined }>;
const underWay = (asked: Asked | undefined) =>
  asked === 'asking' || asked === 'answered';
// Whether a pinned Thread is asked of its provider: never yet, or after a failed read once the
// mailbox synchronized again.
const askable = (asked: Asked | undefined, synchronized: string | undefined) =>
  asked === undefined ||
  (!underWay(asked) && asked !== 'asked' && asked.failedAfter !== synchronized);

// The folder or view a pinned message is listed in, whose actions it has: an IMAP message's folder,
// a Microsoft message's folder, which its one label other than Unread or a category names; for Gmail, Spam, Trash or the Inbox by
// its labels, and All Mail otherwise.
const folderOf = (
  mailbox: BrowsableMailbox,
  message: GmailMessage | ImapMessage,
) => {
  if ('folder' in message) {
    return message.folder;
  }
  const labels = labelsOf(message);
  if (mailbox.provider === 'microsoft-graph') {
    return labeledFolder(labels) ?? inboxFolder;
  }
  return (
    ['SPAM', 'TRASH', inboxFolder].find((label) => labels.includes(label)) ??
    allMail
  );
};

// What `read` resolves, or `fallback` when it rejects.
const settled = async <A>(read: () => Promise<A>, fallback: A) => {
  try {
    return await read();
  } catch {
    return fallback;
  }
};

// One window's Pins mailbox: the saved mail of its mailboxes' pinned Threads, newest first across
// them, read from each store's device-local saved mail. Each Pin or Unpin and each store change
// reads again, one read at a time per mailbox, so a late answer never replaces a newer one.
// `listed` keeps its list until the mailboxes or an answer change, and calls `changed` when an
// answer does. A list that could not read the Pins or a mailbox's saved mail is `failed`; one still
// waiting for a mailbox to open, the Pins, or the read of Threads newly pinned is `unlisted`. A
// read again for the same Pins keeps the list it replaces.
export function createPinsMailbox<
  M extends BrowsableMailbox & Readonly<{ id: string }>,
>(pins: Pick<Pins, 'pins' | 'subscribe'>, changed: () => void) {
  const followed = new Map<string, Followed>();
  // Undefined until the window first gives its mailboxes.
  let mailboxes: readonly M[] | undefined = undefined;
  // Each followed mailbox's pinned Threads; undefined until read, `failed` when storage could not.
  let pinned: ReadonlyMap<string, readonly string[]> | 'failed' | undefined =
    undefined;
  let pinsRead = 0;
  let pinsAnswered = 0;
  let disposed = false;
  let unsubscribePins: (() => void) | undefined = undefined;
  let last: ReturnType<typeof list> | undefined = undefined;

  const threadsOf = (id: string) =>
    pinned === undefined || pinned === 'failed' ? [] : (pinned.get(id) ?? []);
  const publish = () => {
    last = undefined;
    changed();
  };
  const read = async (id: string) => {
    const each = followed.get(id);
    if (each?.reading === true) {
      each.again = true;
      return;
    }
    // No store is read for Pins about to change, which can be another Product Account's.
    if (each === undefined || pinsAnswered !== pinsRead) {
      return;
    }
    const threads = threadsOf(id);
    const { inbox } = each;
    if (threads.length === 0 || !('savedThreadMail' in inbox)) {
      Object.assign(each, { answer: none, threads: '' });
      publish();
      return;
    }
    each.reading = true;
    const answered = [...each.provider].flatMap(([thread, asked]) =>
      asked === 'answered' ? [thread] : [],
    );
    const answer = await settled<Mail | undefined>(
      () => inbox.savedThreadMail(threads),
      failed,
    );
    if (followed.get(id) !== each) {
      return;
    }
    each.reading = false;
    if (each.again) {
      each.again = false;
      void read(id);
      return;
    }
    // An Inbox that closed or changed meanwhile tells its window, which follows the new one.
    Object.assign(each, {
      answer: answer ?? none,
      threads: threads.join('\n'),
    });
    for (const thread of answered) {
      each.provider.set(thread, 'asked');
    }
    publish();
    void ask(id, each);
  };
  // The next pinned Thread with no saved mail to ask its provider for, with the synchronization the
  // mailbox last completed; none when no provider read serves the mailbox.
  const unread = (
    id: string,
    { inbox, answer, provider }: Readonly<Followed>,
  ) => {
    if (!('readPinnedThread' in inbox) || answer?.kind !== 'read') {
      return undefined;
    }
    const state = inbox.getSnapshot();
    const synchronized =
      state.kind === 'ready' ? state.synchronizedAt : undefined;
    const saved = new Set(answer.messages.map(pinnedThread));
    const thread = threadsOf(id).find(
      (pinnedOne) =>
        !saved.has(pinnedOne) && askable(provider.get(pinnedOne), synchronized),
    );
    return thread === undefined ? undefined : { thread, synchronized };
  };
  // Asks the provider of a Gmail or Microsoft mailbox for its pinned Threads with no saved mail, one
  // at a time, each once; the saved mail read again after each answer lists what it holds.
  async function ask(id: string, each: Readonly<Followed>) {
    const { inbox } = each;
    const next = unread(id, each);
    // No provider is asked for Pins about to change, nor while it answers another read.
    if (
      next === undefined ||
      !('readPinnedThread' in inbox) ||
      pinsAnswered !== pinsRead ||
      [...each.provider.values()].some(underWay)
    ) {
      return;
    }
    const { thread, synchronized } = next;
    each.provider.set(thread, 'asking');
    publish();
    const result = await settled(
      () => inbox.readPinnedThread(thread),
      'failed',
    );
    if (followed.get(id) !== each) {
      return;
    }
    each.provider.set(
      thread,
      result === 'read' ? 'answered' : { failedAfter: synchronized },
    );
    publish();
    void read(id);
  }
  // Whether the answer `each` shows is for Threads no longer pinned, or none yet, or a pinned
  // Thread's provider read has not been listed yet or is still to start.
  const stale = (id: string, each: Readonly<Followed>) =>
    each.answer === undefined ||
    each.threads !== threadsOf(id).join('\n') ||
    threadsOf(id).some((thread) => underWay(each.provider.get(thread))) ||
    unread(id, each) !== undefined;
  const readPins = async () => {
    if (disposed) {
      return;
    }
    pinsRead += 1;
    const reading = pinsRead;
    const stored = await settled(
      () => pins.pins((mailboxes ?? []).map(({ id }) => id)),
      undefined,
    );
    if (disposed || reading !== pinsRead) {
      return;
    }
    pinsAnswered = reading;
    const grouped = new Map<string, string[]>();
    for (const { connection, thread } of stored ?? []) {
      grouped.set(connection, [...(grouped.get(connection) ?? []), thread]);
    }
    pinned = stored === undefined ? 'failed' : grouped;
    publish();
    for (const id of followed.keys()) {
      void read(id);
    }
  };
  const lookUpPins = () => {
    void readPins();
    publish();
  };
  // Pins that could not be read are read again as a store changes.
  const storeChanged = (id: string) => {
    if (pinned === 'failed') {
      lookUpPins();
    } else {
      void read(id);
    }
  };
  const list = (shown = mailboxes ?? []) => {
    const answers = shown.map((mailbox) => {
      const each = followed.get(mailbox.id);
      const answer = each?.inbox === mailbox.inbox ? each.answer : undefined;
      return [mailbox, answer] as const;
    });
    return {
      entries: newestFirst(
        shown,
        answers.flatMap(([mailbox, answer]) => {
          // An Unpin leaves at once, before its mailbox is read again.
          const threads = new Set(threadsOf(mailbox.id));
          return answer?.kind === 'read'
            ? answer.messages
                .filter((message) => threads.has(pinnedThread(message)))
                .map((message) => ({
                  mailbox,
                  message,
                  folder: folderOf(mailbox, message),
                }))
            : [];
        }),
      ),
      failed:
        pinned === 'failed' ||
        answers.some(([, answer]) => answer?.kind === 'failed'),
      // A refresh after a Pin, or a mailbox still opening, has not listed yet.
      unlisted:
        shown !== mailboxes ||
        pinned === undefined ||
        pinsAnswered !== pinsRead ||
        shown.some(({ id }) => {
          const each = followed.get(id);
          return (
            each === undefined ||
            each.inbox.getSnapshot().kind !== 'ready' ||
            stale(id, each)
          );
        }),
    };
  };

  return {
    // A render before update can reuse only the answers of stores still in the window.
    listed: (current: readonly M[] | undefined = mailboxes) => {
      if (current !== mailboxes) {
        return list(current);
      }
      last ??= list();
      return last;
    },
    // Follows `next`, the window's mailboxes now. A mailbox whose store changed is read again.
    update: (next: readonly M[]) => {
      if (disposed || next === mailboxes) {
        return;
      }
      mailboxes = next;
      last = undefined;
      for (const [id, each] of followed) {
        if (
          !next.some(
            (mailbox) => mailbox.id === id && mailbox.inbox === each.inbox,
          )
        ) {
          each.unsubscribe();
          followed.delete(id);
        }
      }
      let added = false;
      for (const { id, inbox } of next) {
        if (!followed.has(id)) {
          followed.set(id, {
            inbox,
            unsubscribe: inbox.subscribe(() => {
              storeChanged(id);
            }),
            threads: '',
            reading: false,
            again: false,
            answer: undefined,
            provider: new Map(),
          });
          added = true;
        }
      }
      unsubscribePins ??= pins.subscribe(lookUpPins);
      // A store new to the window, which can be another Product Account's, is read once its Pins are.
      if (added || pinned === undefined || pinned === 'failed') {
        void readPins();
      }
    },
    dispose: () => {
      disposed = true;
      unsubscribePins?.();
      for (const each of followed.values()) {
        each.unsubscribe();
      }
      followed.clear();
      last = undefined;
    },
  };
}
