import * as Arr from 'effect/Array';
import * as Struct from 'effect/Struct';

import type {
  HistoryRead,
  ImapDocument,
  ImapFolderHistory,
  ImapMessage,
} from './imap-model.ts';
import type { HistoryProgress } from './inbox-store.ts';

import { inboxFolder, listedMessage, messageId } from './imap-model.ts';

// ponytail: messages per history read and per saved segment, without Gmail's folding; a million
// messages name 2,000 segments in the document. Fold segments if that ever slows its commits.
const historyPage = 500;

const downloaded = (history: ImapFolderHistory) =>
  history.segments.reduce((sum, { count }) => sum + count, 0);

type Segment = ImapFolderHistory['segments'][number];

const segmentOf = (name: string, rows: readonly ImapMessage[]) => ({
  name,
  count: rows.length,
  newest: rows.reduce(
    (latest, { receivedAt }) => (receivedAt > latest ? receivedAt : latest),
    '',
  ),
});

// Each later pass appends new arrivals. Read unindexed segments first, then the
// newest possible contributor to the page, without changing the expunge cursor.
export const pageSegments = (history: ImapFolderHistory) =>
  Arr.sort(
    history.segments,
    ({ newest: a }: Segment, { newest: b }: Segment) => {
      if (a === b) {
        return 0;
      }
      return a === undefined || (b !== undefined && a > b) ? -1 : 1;
    },
  );

// The folders Historical Metadata Backfill downloads, the Inbox first.
const historyFolders = (document: ImapDocument) => [
  inboxFolder,
  ...document.folders
    .filter(({ name, selectable }) => selectable && name !== inboxFolder)
    .map(({ name }) => name),
];

// The first folder with history left to read. `settled` folders were read up to date since this
// connection opened, each with the UIDVALIDITY its cached view had then; a later UIDNEXT at the
// history's UIDVALIDITY, or a cached UIDVALIDITY seen since, makes one eligible again. A cached view
// left stale by a rebuilt history does not. `skipped` folders are gone or refused their UIDVALIDITY,
// and stay skipped. Other folders begin or continue a pass or expunge check, or learn what changed.
export function nextHistoryFolder(
  document: ImapDocument,
  settled: ReadonlyMap<string, number | undefined>,
  skipped: ReadonlySet<string>,
) {
  const histories = new Map(
    (document.history ?? []).map((history) => [history.folder, history]),
  );
  const cached = new Map(
    document.mailboxes.map(({ name, cache }) => [name, cache]),
  );
  return historyFolders(document).find((name) => {
    const history = histories.get(name);
    const cache = cached.get(name);
    return (
      !skipped.has(name) &&
      (!settled.has(name) ||
        (history !== undefined &&
          cache !== undefined &&
          (cache.uidValidity === history.uidValidity
            ? cache.uidNext > history.top
            : cache.uidValidity !== settled.get(name))))
    );
  });
}

// The folder's next history read: the rest of its pass, or no messages but the UIDs `known` that
// remain, its UIDNEXT and its count.
export const historyRequest = (
  folder: string,
  history: ImapFolderHistory | undefined,
  known: readonly number[],
) =>
  history === undefined
    ? { folder, above: 1, limit: historyPage, known }
    : {
        folder,
        above: history.above,
        below: history.below,
        limit: historyPage,
        known,
      };

type Step = Readonly<{
  // Absent when the folder's UIDVALIDITY changed: only its history starts over.
  history?: ImapFolderHistory;
  written: ReadonlyMap<string, readonly ImapMessage[]>;
  // Read up to date for now.
  settled: boolean;
}>;

// After a pass, or a read with nothing left to download: a pass over what arrived since, a check of
// the saved segments when they hold more messages than the folder now does, or settled.
const decided = (
  history: ImapFolderHistory,
  read: HistoryRead,
  checked: boolean,
): Omit<Step, 'written'> => {
  // A finished expunge check ends here, whatever follows.
  const { checking: _, ...rest } = history;
  if (read.uidNext > history.top) {
    return {
      history: {
        ...rest,
        above: history.top,
        below: read.uidNext,
        top: read.uidNext,
      },
      settled: false,
    };
  }
  if (!checked && downloaded(history) > read.total) {
    return { history: { ...rest, checking: 0 }, settled: false };
  }
  return { history: { ...rest, complete: true }, settled: true };
};

// An expunge check of the segment being checked: only its `kept` messages remain, saved as segment
// `name`.
function reconciled(
  history: ImapFolderHistory,
  kept: readonly ImapMessage[],
  name: string,
) {
  const at = history.checking ?? 0;
  const before = history.segments.slice(0, at);
  const after = history.segments.slice(at + 1);
  if (kept.length === history.segments[at]?.count) {
    return { segments: history.segments, next: at + 1, written: new Map() };
  }
  if (kept.length === 0) {
    return { segments: [...before, ...after], next: at, written: new Map() };
  }
  return {
    segments: [...before, segmentOf(name, kept), ...after],
    next: at + 1,
    written: new Map([[name, kept]]),
  };
}

// The history keeping the bodies `ids` names, which it keeps no more otherwise.
export const withBodies = (
  history: ImapFolderHistory,
  ids: readonly string[],
): ImapFolderHistory =>
  ids.length === 0
    ? Struct.omit(history, ['bodies'])
    : { ...history, bodies: [...new Set(ids)] };

// The history without the kept bodies of `left`, messages that left it.
const withoutBodies = (history: ImapFolderHistory, left: ReadonlySet<string>) =>
  history.bodies?.some((id) => left.has(id)) === true
    ? withBodies(
        history,
        history.bodies.filter((id) => !left.has(id)),
      )
    : history;

// Every body the document's histories keep.
export const historyBodies = (document: ImapDocument) =>
  (document.history ?? []).flatMap(({ bodies }) => bodies ?? []);

// The histories without the kept bodies of the rows `revised` marks as having left.
export const withoutLeftBodies = (
  histories: readonly ImapFolderHistory[],
  revised: Iterable<readonly ImapMessage[]>,
) => {
  const left = new Set(
    [...revised].flatMap((rows) =>
      rows.filter((row) => row.left === true).map(({ id }) => id),
    ),
  );
  return histories.map((history) => withoutBodies(history, left));
};

// Applies one history read to the folder's history. A pass saves the read's messages as segment
// `name`; an expunge check keeps only the `checked` segment's messages the server still holds.
export function applyHistoryRead(
  history: ImapFolderHistory | undefined,
  {
    folder,
    read,
    name,
    checked,
  }: Readonly<{
    folder: string;
    read: HistoryRead;
    name: string;
    checked: readonly ImapMessage[];
  }>,
): Step {
  if (history !== undefined && history.uidValidity !== read.uidValidity) {
    return { written: new Map(), settled: false };
  }
  const base: ImapFolderHistory = {
    folder,
    uidValidity: read.uidValidity,
    top: read.uidNext,
    above: 1,
    below: read.uidNext,
    segments: [],
    ...history,
    total: read.total,
  };
  if (history?.checking !== undefined) {
    const present = new Set(read.present);
    const { segments, next, written } = reconciled(
      base,
      checked.filter(({ uid }) => present.has(uid)),
      name,
    );
    const expunged = new Set(
      checked.filter(({ uid }) => !present.has(uid)).map(({ id }) => id),
    );
    const updated = {
      ...withoutBodies(base, expunged),
      segments,
      checking: next,
    };
    // A further drop can be a deletion from a segment we already checked.
    if (
      history.checking > 0 &&
      read.total < history.total &&
      downloaded(updated) > read.total
    ) {
      return { history: { ...updated, checking: 0 }, written, settled: false };
    }
    return next < segments.length
      ? { history: updated, written, settled: false }
      : { ...decided(updated, read, true), written };
  }
  if (base.below <= base.above) {
    return { ...decided(base, read, false), written: new Map() };
  }
  // A message outside the read's range belongs to another segment.
  const below = Math.max(read.below, base.above);
  const messages = read.messages
    .filter(({ uid }) => uid >= below && uid < base.below)
    .map((message) => listedMessage(folder, read.uidValidity, message));
  const updated = {
    ...base,
    below,
    segments:
      messages.length === 0
        ? base.segments
        : [...base.segments, segmentOf(name, messages)],
    ...(messages.some(({ recipients }) => recipients !== undefined)
      ? { addressed: true as const }
      : {}),
  };
  const written = new Map(messages.length === 0 ? [] : [[name, messages]]);
  return updated.below > updated.above
    ? { history: updated, written, settled: false }
    : { ...decided(updated, read, false), written };
}

// The downloaded rows a saved search of the folder lists beside its cached ones: those of the
// segments `read` holds, at the cached folder's UIDVALIDITY, that the cache does not list and no
// read or move marked gone. A folder without a cache lists none.
export function searchedHistory(
  document: ImapDocument | undefined,
  folder: string,
  {
    read,
    gone,
  }: Readonly<{
    read: ReadonlyMap<string, readonly ImapMessage[]>;
    gone: Set<string>;
  }>,
) {
  const cache = document?.mailboxes.find(({ name }) => name === folder)?.cache;
  const history = document?.history?.find((saved) => saved.folder === folder);
  if (cache === undefined || history?.uidValidity !== cache.uidValidity) {
    return [];
  }
  const listed = new Set(cache.messages.map(({ id }) => id));
  for (const uid of history.departed ?? []) {
    gone.add(messageId(folder, history.uidValidity, uid));
  }
  // A move may mark just one copy. Remember it even if the search releases
  // that segment while a page still holds a stale copy in another.
  for (const { name } of history.segments) {
    for (const row of read.get(name) ?? []) {
      if (
        row.left === true &&
        row.folder === folder &&
        row.uidValidity === cache.uidValidity &&
        row.id === messageId(folder, cache.uidValidity, row.uid)
      ) {
        gone.add(row.id);
      }
    }
  }
  return history.segments.flatMap(({ name }) =>
    (read.get(name) ?? []).filter((message) => {
      if (
        message.left === true ||
        gone.has(message.id) ||
        listed.has(message.id) ||
        message.folder !== folder ||
        message.uidValidity !== cache.uidValidity ||
        message.id !== messageId(folder, cache.uidValidity, message.uid)
      ) {
        return false;
      }
      listed.add(message.id);
      return true;
    }),
  );
}

// Every segment the document's history names, which a history commit keeps.
export const historySegmentNames = (document: ImapDocument) =>
  [...(document.history ?? []), ...(document.unopened ?? [])].flatMap(
    ({ segments }) => segments.map(({ name }) => name),
  );

// The connection's progress, absent before its first history read. The total is known once every
// folder began, and the backfill completes once every folder was downloaded once.
export function historyProgress(
  document: ImapDocument,
): HistoryProgress | undefined {
  if (document.history === undefined || document.history.length === 0) {
    return undefined;
  }
  const histories = new Map(
    document.history.map((history) => [history.folder, history]),
  );
  const folders = historyFolders(document).map((name) => histories.get(name));
  const begun = folders.filter((history) => history !== undefined);
  return {
    downloaded: begun.reduce(
      (sum, history) => sum + Math.min(downloaded(history), history.total),
      0,
    ),
    ...(begun.length === folders.length
      ? { total: begun.reduce((sum, { total }) => sum + total, 0) }
      : {}),
    complete:
      begun.length === folders.length &&
      begun.every(({ complete }) => complete === true),
  };
}
