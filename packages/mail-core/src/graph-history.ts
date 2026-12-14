import * as Arr from 'effect/Array';
import * as Struct from 'effect/Struct';

import type {
  GmailMessage,
  GraphFolderHistory,
  GraphHistory,
  MailboxDocument,
} from './mailbox-document.ts';

import {
  listed,
  recorded,
  restarted,
  segmentNames,
  shownPass,
} from './gmail-history.ts';
import { newestFirst } from './mailbox-document.ts';

// A Microsoft mailbox's Historical Metadata Backfill keeps each folder's metadata in encrypted
// segments beside the mailbox document, one per listed page, as Gmail's does for All Mail. Each
// folder's own delta link reports the changes its segments then miss.

// Messages each listing asks for: the page size the native Graph request prefers.
export const historyPage = 50;

// Inbox, Sent Items and Archive, then the mailbox's own folders. Deleted Items, Junk Email, Drafts
// and Outbox stay out, as Trash and Spam stay out of Gmail's All Mail. Move to lists every own
// folder unless the mailbox has more than it lists; then the walked inventory names them too, and
// they are `known` once the current walk completed without being cut short.
export const historyFolders = (document: MailboxDocument) => {
  const limited = document.labelsLimited === true;
  const inventory = document.graphHistory?.inventory;
  return {
    wanted: [
      ...new Set([
        'INBOX',
        'SENT',
        'ARCHIVE',
        ...(document.labels ?? []).map(({ id }) => id),
        ...(limited
          ? [...(inventory?.found ?? []), ...(inventory?.walk?.seen ?? [])]
          : []),
      ]),
    ],
    known:
      !limited ||
      (inventory?.found !== undefined &&
        inventory.walk === undefined &&
        inventory.partial !== true),
  };
};

// Whether the step walks the mailbox's folders: when Move to lists only part of them, a walk runs
// once per backfill run and continues a saved one.
export const walkDue = (document: MailboxDocument, walked: boolean) =>
  document.labelsLimited === true &&
  (document.graphHistory?.inventory?.walk !== undefined || !walked);

// The saved folders a step starts from: once the mailbox's folders are all known, and no new walk
// is due to check them, a folder it no longer has leaves the history.
export const keptFolders = (document: MailboxDocument, walked: boolean) => {
  const { wanted, known } = historyFolders(document);
  const keep = !known || walkDue(document, walked);
  return (document.graphHistory?.folders ?? []).filter(
    ({ folder }) => keep || wanted.includes(folder),
  );
};

// The history with `folders`, keeping its walk of the mailbox's folders.
export const withFolders = (
  history: GraphHistory | undefined,
  folders: readonly GraphFolderHistory[],
): GraphHistory => ({
  folders,
  ...(history?.inventory === undefined ? {} : { inventory: history.inventory }),
});

export const newFolder = (folder: string, total?: number) => ({
  folder,
  history: {
    ...(total === undefined ? {} : { total }),
    current: { segments: [] },
    changes: [],
  },
});

// Publish newly listed folders as pending with the listing, before background work can run.
export const withPendingFolders = (
  document: MailboxDocument,
): MailboxDocument => {
  const history = document.graphHistory;
  if (history === undefined) {
    return document;
  }
  const saved = new Set(history.folders.map(({ folder }) => folder));
  const pending = (document.labels ?? []).flatMap(({ id }) =>
    saved.has(id) ? [] : [newFolder(id)],
  );
  return {
    ...document,
    graphHistory: withFolders(history, [...history.folders, ...pending]),
  };
};

// After Graph expired the folder's delta link, a new round and pass list it again; the last pass
// stays shown until the new one completes.
export const restartedFolder = (
  entry: GraphFolderHistory,
): GraphFolderHistory => ({
  folder: entry.folder,
  history: restarted(entry.history),
});

// Adds one listed page as the pass's next segment; the page that ends the folder completes it.
// Messages listed at the page's oldest receipt are skipped by the next page, which lists from that
// receipt again so equal receipts across pages are neither lost nor repeated. While a page stays at
// the receipt it listed from, the next one follows Graph's continuation `next` instead.
// The check a listed page leaves for the folder's next round: a page read through a continuation
// starts one, and a pending check also covers each page listed before its round.
const checked = (
  { check, edge = [], history }: GraphFolderHistory,
  page: readonly GmailMessage[],
  continued: boolean,
) => {
  const until =
    check?.until ?? (continued ? history.current.pageToken : undefined);
  return until === undefined
    ? undefined
    : {
        until,
        edge: [...(check?.edge ?? edge), ...page.map(({ id }) => id)],
      };
};

export const listedFolder = (
  entry: GraphFolderHistory,
  page: readonly GmailMessage[],
  {
    name,
    next,
    continued,
  }: Readonly<{ name: string; next: string | undefined; continued: boolean }>,
): GraphFolderHistory => {
  const end = next === undefined;
  const messages = Arr.sort(page, newestFirst);
  const oldest = messages.at(-1)?.receivedAt;
  const until = entry.history.current.pageToken;
  const edge = [
    ...(oldest === until ? (entry.edge ?? []) : []),
    ...messages.flatMap(({ id, receivedAt }) =>
      receivedAt === oldest ? [id] : [],
    ),
  ];
  // A listed message among the changes is recorded again, so a fold can place what it held.
  const changed = new Set(entry.history.changes.map(({ id }) => id));
  const history = listed(
    recorded(
      entry.history,
      messages.flatMap((message) =>
        changed.has(message.id) ? [[message.id, message] as const] : [],
      ),
    ),
    { name, count: messages.length },
    {
      pageToken: end ? undefined : (oldest ?? until),
      ids: messages.map(({ id }) => id),
    },
  );
  const check = checked(entry, messages, continued);
  return {
    ...Struct.omit(entry, ['edge', 'scan', 'check']),
    ...(check === undefined ? {} : { check }),
    ...(end ? {} : { edge: oldest === undefined ? (entry.edge ?? []) : edge }),
    ...(next !== undefined && (oldest === undefined || oldest === until)
      ? { scan: next }
      : {}),
    history,
  };
};

// A folder after a round's changes. A change to a message listed through a continuation lists the
// pass from the receipt it listed from again, without the messages listed there before, since the
// continuation may have shifted past one. A change among the messages listed at the pass's oldest
// receipt lists its next page from that receipt rather than its continuation. A round that ended
// has checked every page listed before it.
export const reconciledFolder = (
  entry: GraphFolderHistory,
  changed: readonly string[],
  ended: boolean,
): GraphFolderHistory => {
  const { check, history } = entry;
  if (check !== undefined && changed.some((id) => check.edge.includes(id))) {
    return {
      ...Struct.omit(entry, ['scan', 'check']),
      edge: check.edge,
      history: {
        ...history,
        current: {
          segments: history.current.segments,
          pageToken: check.until,
        },
      },
    };
  }
  const edge = new Set(entry.edge);
  const listing = changed.some((id) => edge.has(id))
    ? Struct.omit(entry, ['scan'])
    : entry;
  return ended ? Struct.omit(listing, ['check']) : listing;
};

// Progress across folders, unknown in total and incomplete until the mailbox's folders are known. A
// folder whose pass after an expired link is still listing counts its last complete pass, so
// downloaded history never rewinds.
export const graphProgress = (document: MailboxDocument) => {
  const { known } = historyFolders(document);
  const folders = document.graphHistory?.folders ?? [];
  const passes = folders.map(({ history }) => shownPass(history));
  const totals = folders.map(({ history }) => history.total);
  return {
    downloaded: passes.reduce(
      (sum, { segments }) =>
        segments.reduce((count, segment) => count + segment.count, sum),
      0,
    ),
    ...(known && totals.every((total) => total !== undefined)
      ? { total: totals.reduce((sum, total) => sum + total, 0) }
      : {}),
    complete:
      known &&
      folders.every(
        ({ history, check }) =>
          history.current.complete === true && check === undefined,
      ),
  };
};

export const graphSegmentNames = ({ folders }: GraphHistory) =>
  folders.flatMap(({ history }) => segmentNames(history));

// Each message's latest change a folder's history recorded, absent while the history has no folder.
const latestChanges = (from: GraphHistory | undefined, folder: string) => {
  const entry = from?.folders.find((each) => each.folder === folder);
  return entry === undefined
    ? undefined
    : new Map(entry.history.changes.map((change) => [change.id, change]));
};

// `document` with `history`, marking `left` the cached rows of each folder whose recorded removal
// leaves its history's changes, as a fold or a new pass writes them, and every row of a folder that
// leaves the history; a recorded return leaving them clears the mark. While a change is among the
// changes, the lookups read it there.
export const withLeftRows = (
  document: MailboxDocument,
  history: GraphHistory,
): MailboxDocument => {
  const marked = (folder: string, rows: readonly GmailMessage[]) => {
    const before = latestChanges(document.graphHistory, folder);
    const after = latestChanges(history, folder);
    if (before === undefined) {
      return rows;
    }
    return rows.map((message) => {
      if (
        after !== undefined &&
        (after.has(message.id) || !before.has(message.id))
      ) {
        return message;
      }
      if (
        after === undefined ||
        before.get(message.id)?.message === undefined
      ) {
        return { ...message, left: true as const };
      }
      const { left: _, ...kept } = message;
      return kept;
    });
  };
  return {
    ...document,
    graphHistory: history,
    messages: marked('INBOX', document.messages),
    ...(document.views === undefined
      ? {}
      : {
          views: document.views.map((view) => ({
            ...view,
            messages: marked(view.label, view.messages),
          })),
        }),
  };
};
