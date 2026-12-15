import * as Arr from 'effect/Array';
import * as Effect from 'effect/Effect';
import * as Option from 'effect/Option';
import * as Semaphore from 'effect/Semaphore';

import type {
  HistoryPass,
  MailboxDocument,
  MailboxHistory,
  MailboxScope,
} from './mailbox-document.ts';
import type { GmailMessage } from './mailbox-message.ts';

import { inView, labelsOf } from './gmail-actions.ts';
import { overlaid, segmentNames, shownPass } from './gmail-history.ts';
import { cacheLimit, newestFirst } from './mailbox-document.ts';

// A fold or replacement pass invalidates a cursor; appended pages keep its prefix valid.
const samePrefix = (names: readonly string[], pass: HistoryPass) =>
  names.every((name, index) => pass.segments[index]?.name === name);

interface Reveal {
  names: string[];
  messages: GmailMessage[];
  // The oldest receipt in the segments read so far.
  frontier?: string | undefined;
  target: number;
  // Restored selections do not move the ordinary paging cursor.
  // An ID without a segment came from the changes awaiting a fold.
  restored: Map<string, { segment?: string; message: GmailMessage }>;
  // The older messages last rendered, kept while a fold's renamed segments are read again.
  shown: readonly GmailMessage[];
  // The pass `names` was last checked against; a new one is checked again before reading on.
  pass?: HistoryPass;
  // Search's cursor over the pass after an expired history ID.
  replacement: { names: string[]; messages: GmailMessage[] };
  // The rows last rendered only for search, which ordinary lists leave out.
  searched: readonly string[];
  // The cached rows last rendered that search leaves out, which ordinary lists keep.
  left: readonly string[];
}

// Mail is in chronological order down to the read segments' frontier; once every segment of a
// complete pass is read, nothing older is missing.
const frontierOf = (
  {
    names,
    frontier,
  }: Readonly<{ names: readonly string[]; frontier?: string | undefined }>,
  history: MailboxHistory,
  oldest: string | undefined,
) => {
  const pass = shownPass(history);
  if (!samePrefix(names, pass)) {
    return oldest;
  }
  return pass.complete === true && names.length === pass.segments.length
    ? undefined
    : (frontier ?? oldest);
};

// The history a view reveals: Gmail's All Mail, which every view filters, or a Microsoft folder's own.
export const historyOf = (
  document: MailboxDocument | undefined,
  label: string,
) =>
  document?.graphHistory === undefined
    ? document?.history
    : document.graphHistory.folders.find(({ folder }) => folder === label)
        ?.history;

// Whether a listing is refilling the Inbox's or a view's cache: Gmail's, or a Microsoft folder's
// until its delta round is current and while it awaits the refill of a cache a settlement shortened.
const refilling = ({
  listing,
  checkpoint,
}: Readonly<{
  listing?: unknown;
  checkpoint?:
    | MailboxDocument['checkpoint']
    | NonNullable<MailboxDocument['views']>[number]['checkpoint'];
}>) =>
  listing !== undefined ||
  checkpoint?.kind === 'backfill' ||
  checkpoint?.kind === 'graph-listing' ||
  (checkpoint?.kind === 'graph-current' &&
    checkpoint.refillUntil !== undefined);

const cachedOf = (document: MailboxDocument | undefined, label: string) =>
  label === 'INBOX'
    ? (document?.messages ?? [])
    : (document?.views?.find((view) => view.label === label)?.messages ?? []);

// A view the saved document no longer keeps, whose cursor and read rows are dropped.
const evicted = (document: MailboxDocument | undefined, label: string) =>
  label !== 'INBOX' &&
  document?.views?.some((view) => view.label === label) !== true;

// Whether a view's cache holds all the mail its listing found: it is short and no listing is
// refilling it.
// Undefined for a view the document does not keep.
const covered = (document: MailboxDocument | undefined, label: string) => {
  const cached =
    label === 'INBOX'
      ? document
      : document?.views?.find((entry) => entry.label === label);
  return cached === undefined
    ? undefined
    : cached.messages.length < cacheLimit && !refilling(cached);
};

// A read segment's messages the view can show, or that a later change may admit to it.
const keptOf = (
  label: string,
  segment: readonly GmailMessage[],
  history: MailboxHistory,
) => {
  const changed = new Set(history.changes.map(({ id }) => id));
  return segment.filter(
    (message) => changed.has(message.id) || inView(label, labelsOf(message)),
  );
};

const latestChange = (
  history: MailboxHistory,
  id: string,
  replacement: boolean,
) => {
  const { changes } = history;
  const start = replacement ? (history.reconcilingThrough ?? 0) : 0;
  for (let index = changes.length - 1; index >= start; index -= 1) {
    const change = changes[index];
    if (change?.id === id) {
      return change;
    }
  }
  return undefined;
};

// A page takes over a selection when it reaches it. Keep the last row while
// a fold's renamed segments are read again, applying later changes immediately.
function restoredRows(
  label: string,
  restored: Reveal['restored'],
  {
    history,
    listed,
  }: Readonly<{ history: MailboxHistory; listed: ReadonlySet<string> }>,
) {
  const rows = [];
  for (const [id, row] of restored) {
    const replacement =
      history.previous !== undefined &&
      history.current.segments.some(({ name }) => name === row.segment);
    const changed = latestChange(history, id, replacement);
    const message = changed === undefined ? row.message : changed.message;
    if (
      message !== undefined &&
      !listed.has(id) &&
      inView(label, labelsOf(message))
    ) {
      if (changed !== undefined) {
        restored.set(id, { message });
      }
      rows.push(message);
    } else {
      restored.delete(id);
    }
  }
  return rows;
}

// Owns only the device-memory cursors. The Inbox supplies its current snapshot, decoded segment
// reads and publication, retaining mailbox fencing and failure recovery at that boundary.
export function createHistoryReveals<E>({
  snapshot,
  read,
  publish,
}: Readonly<{
  snapshot: () =>
    | Readonly<{ scope: MailboxScope; document: MailboxDocument | undefined }>
    | undefined;
  read: (
    scope: MailboxScope,
    name: string,
  ) => Effect.Effect<Option.Option<readonly GmailMessage[]>, E>;
  publish: () => void;
}>) {
  const reveals = new Map<string, Reveal>();
  // Searches under way in each view, which also show the saved mail the list cannot join yet.
  const searches = new Map<string, number>();
  // Views whose new cursor can show saved changes before any segment is read.
  const unpublished = new Set<string>();
  // Drops the cursors of views the saved document no longer keeps.
  const prune = () => {
    const document = snapshot()?.document;
    for (const label of reveals.keys()) {
      if (evicted(document, label)) {
        reveals.delete(label);
      }
    }
  };
  const revealing = Semaphore.makeUnsafe(1);
  // A view's cached messages, then the older stored ones it revealed.
  const withRevealed = (
    label: string,
    cached: readonly GmailMessage[],
    history: MailboxHistory | undefined,
  ) => {
    const entry = reveals.get(label);
    if (history === undefined || entry === undefined) {
      return cached;
    }
    const oldest = cached.at(-1)?.receivedAt;
    const frontier = frontierOf(entry, history, oldest);
    const within = (message: GmailMessage) =>
      frontier === undefined || message.receivedAt >= frontier;
    // Search shows every stored message the view holds, even one dated among the cached rows that
    // its next synchronization has yet to list; a scroll only extends the list below them.
    const below = (message: GmailMessage) =>
      entry.target === Infinity ||
      oldest === undefined ||
      message.receivedAt <= oldest;
    // Mail arriving while a pass lists can move a message onto the next page as well.
    const ids = new Set(cached.map(({ id }) => id));
    // A later change can admit a message this view skipped when its segment was read, but only
    // within the frontier: older restored mail waits until the mail between is read.
    const older = overlaid(history.changes, [
      ...(samePrefix(entry.names, shownPass(history)) ? entry.messages : []),
      ...history.changes.flatMap(({ message }) =>
        message !== undefined && within(message) ? [message] : [],
      ),
      // Equal receipts can span segments; only reading past that date confirms their membership.
      ...entry.shown.filter(
        (message) => frontier !== undefined && message.receivedAt <= frontier,
      ),
    ]).filter((message) => {
      const kept =
        !ids.has(message.id) &&
        below(message) &&
        inView(label, labelsOf(message));
      ids.add(message.id);
      return kept;
    });
    entry.shown = older;
    const listed = new Set([...cached, ...older].map(({ id }) => id));
    const restored = restoredRows(label, entry.restored, { history, listed });
    for (const { id } of restored) {
      listed.add(id);
    }
    // Search also lists saved mail the list leaves out to keep its downloaded mail contiguous:
    // changes older than the segments read, and what a pass after an expired history ID saved.
    // Only listed rows hide them: a version the list rejected, such as one archived before a
    // restore, must not hide the restored one.
    const searched = searches.has(label)
      ? [
          ...overlaid(
            history.changes,
            history.changes.flatMap(({ message }) =>
              message === undefined || within(message) ? [] : [message],
            ),
          ),
          ...(history.previous === undefined ||
          !samePrefix(entry.replacement.names, history.current)
            ? []
            : overlaid(
                history.changes.slice(history.reconcilingThrough ?? 0),
                entry.replacement.messages,
              )),
        ].filter((message) => {
          const kept =
            !listed.has(message.id) && inView(label, labelsOf(message));
          if (kept) {
            listed.add(message.id);
          }
          return kept;
        })
      : [];
    entry.searched = searched.map(({ id }) => id);
    // A Microsoft folder's search leaves out the cached rows its history last saw leave, which the
    // cache keeps until its own next read: a removal still among the changes, or one a fold wrote,
    // which marks the row `left`, unless a later change records the message there again. The list
    // keeps them, since every window shares it (#3958).
    const removed = new Map(
      history.changes.map(({ id, message }) => [id, message === undefined]),
    );
    entry.left =
      searches.has(label) && snapshot()?.document?.graphHistory !== undefined
        ? cached
            .filter(({ id, left }) => removed.get(id) ?? left === true)
            .map(({ id }) => id)
        : [];
    const rows = [...older, ...restored, ...searched];
    return rows.length === 0
      ? cached
      : Arr.sort([...cached, ...rows], newestFirst);
  };
  // Adds a read segment's messages the view can show, and moves the frontier to its oldest
  // receipt. Segments of a pass still listing can overlap, so the frontier is the oldest seen.
  // A segment of a pass after an expired history ID only adds to what search lists.
  const advance = ({
    label,
    name,
    replacement,
    segment,
    history,
  }: Readonly<{
    label: string;
    name: string;
    replacement: boolean;
    segment: readonly GmailMessage[];
    history: MailboxHistory;
  }>) => {
    const entry = reveals.get(label);
    if (entry === undefined) {
      return;
    }
    if (replacement) {
      entry.replacement.names.push(name);
      entry.replacement.messages.push(...keptOf(label, segment, history));
      return;
    }
    entry.names.push(name);
    const last = segment.at(-1)?.receivedAt;
    if (
      last !== undefined &&
      (entry.frontier === undefined || last < entry.frontier)
    ) {
      entry.frontier = last;
    }
    entry.messages.push(...keptOf(label, segment, history));
  };
  // A short cache is complete only after its listing finishes; a removal can leave a refill
  // interrupted. Otherwise every segment must be revealed. Spam and Trash stay outside history.
  const revealedAll = (
    entry: NonNullable<MailboxDocument['views']>[number],
    history: MailboxHistory | undefined,
  ) => {
    const { label, messages } = entry;
    const pass = history === undefined ? undefined : shownPass(history);
    if (label === 'SPAM' || label === 'TRASH' || pass?.complete !== true) {
      return false;
    }
    return (
      (messages.length < cacheLimit && !refilling(entry)) ||
      reveals.get(label)?.names.length === pass.segments.length
    );
  };
  // Whether a view shows the messages it asked for. Rows kept from before a fold must be read
  // again before it stops; rows its segments already returned are not waiting. A view that asked
  // for all of them reads every segment, so its rows are assembled only once they are published.
  const satisfied = (
    label: string,
    document: MailboxDocument | undefined,
    history: MailboxHistory,
  ) => {
    const entry = reveals.get(label);
    if (entry === undefined || entry.target === Infinity) {
      return false;
    }
    const cached = cachedOf(document, label);
    const frontier = frontierOf(entry, history, cached.at(-1)?.receivedAt);
    const returned = new Set(entry.messages.map(({ id }) => id));
    return (
      withRevealed(label, cached, history).length >= entry.target &&
      !entry.shown.some(
        (message) =>
          frontier !== undefined &&
          message.receivedAt <= frontier &&
          !returned.has(message.id),
      )
    );
  };
  // The shown pass's next segment for the view to read. Once none is left, search reads the
  // segments a pass after an expired history ID has saved, starting again when that pass did.
  const nextSegment = (label: string, history: MailboxHistory) => {
    const entry = reveals.get(label);
    if (entry === undefined) {
      return undefined;
    }
    // A completed pass is the shown one, so its search cursor is dropped.
    if (history.previous === undefined) {
      entry.replacement = { names: [], messages: [] };
    }
    const name = shownPass(history).segments[entry.names.length]?.name;
    if (name !== undefined) {
      return { name, replacement: false };
    }
    if (history.previous === undefined || !searches.has(label)) {
      return undefined;
    }
    if (!samePrefix(entry.replacement.names, history.current)) {
      entry.replacement = { names: [], messages: [] };
    }
    const next = history.current.segments[entry.replacement.names.length]?.name;
    return next === undefined ? undefined : { name: next, replacement: true };
  };
  // Check the shown pass first, then any pages already saved after an expired
  // history ID. Only changes since that restart apply to replacement pages.
  const lookup = Effect.fnUntraced(function* (
    current: NonNullable<ReturnType<typeof snapshot>>,
    history: MailboxHistory,
    { label, id }: Readonly<{ label: string; id: string }>,
  ) {
    const change = latestChange(history, id, false);
    if (
      change?.message !== undefined &&
      inView(label, labelsOf(change.message))
    ) {
      return { message: change.message };
    }
    // A removal from the shown pass rules out its segments, but the new
    // pass may have listed the message again since that change.
    if (
      change !== undefined &&
      (history.previous === undefined ||
        latestChange(history, id, true) !== undefined)
    ) {
      return undefined;
    }
    const previous =
      change === undefined ? history.previous?.segments : undefined;
    for (const { name } of [...(previous ?? []), ...history.current.segments]) {
      const segment = yield* read(current.scope, name);
      if (snapshot() !== current) {
        return undefined;
      }
      const message = Option.getOrUndefined(segment)?.find(
        (item) => item.id === id,
      );
      if (message !== undefined && inView(label, labelsOf(message))) {
        return { segment: name, message };
      }
    }
    return undefined;
  });
  const restore = (label: string, id: string) => {
    const entry = reveals.get(label);
    if (entry === undefined) {
      return Effect.void;
    }
    return revealing.withPermit(
      Effect.gen(function* () {
        while (reveals.get(label) === entry) {
          const current = snapshot();
          const history = historyOf(current?.document, label);
          if (current === undefined || history === undefined) {
            return;
          }
          const row = yield* lookup(current, history, { label, id });
          // A refresh can replace the pass during a read. Resolve against the
          // new snapshot only while this mailbox still owns the same view.
          if (snapshot() === current) {
            if (row !== undefined) {
              entry.restored.set(id, row);
              publish();
            } else if (entry.restored.delete(id)) {
              publish();
            }
            return;
          }
        }
      }),
    );
  };
  // Reads further segments until the view has the messages it asked for or the pass runs out; a
  // fold or a completed pass rewrote the segments, so the view reads them again. Publishes only
  // when the view's revealed rows changed.
  const reveal = (label: string) =>
    revealing.withPermit(
      // fallow-ignore-next-line complexity -- Each guard decides whether one more stored segment can still serve the view.
      Effect.gen(function* () {
        let changed = unpublished.delete(label);
        for (;;) {
          const current = snapshot();
          const history = historyOf(current?.document, label);
          if (evicted(current?.document, label)) {
            reveals.delete(label);
          }
          const entry = reveals.get(label);
          if (
            current === undefined ||
            history === undefined ||
            entry === undefined
          ) {
            return;
          }
          const pass = shownPass(history);
          if (pass !== entry.pass) {
            if (!samePrefix(entry.names, pass)) {
              entry.names = [];
              entry.messages = [];
              entry.frontier = undefined;
              changed = true;
            }
            entry.pass = pass;
          }
          const next = nextSegment(label, history);
          if (
            next === undefined ||
            satisfied(label, current.document, history)
          ) {
            break;
          }
          const segment = yield* read(current.scope, next.name);
          // When a commit changed the shown document meanwhile, the next round reads against it.
          if (snapshot() === current) {
            if (Option.isNone(segment)) {
              break;
            }
            advance({ label, ...next, segment: segment.value, history });
            changed = true;
          }
        }
        if (changed) {
          publish();
        }
      }),
    );
  const revealAll = Effect.gen(function* () {
    prune();
    for (const [label, entry] of reveals) {
      yield* reveal(label);
      // Re-read a selection if a fold or new pass replaced its source.
      const history = historyOf(snapshot()?.document, label);
      if (history !== undefined && reveals.get(label) === entry) {
        for (const [id, row] of entry.restored) {
          const missing =
            row.segment === undefined
              ? latestChange(history, id, false) === undefined
              : !segmentNames(history).includes(row.segment);
          if (missing) {
            yield* restore(label, id);
          }
        }
      }
    }
  });

  return {
    clear: () => {
      reveals.clear();
      unpublished.clear();
    },
    withRevealed,
    // Whether a view's last render showed the message from its downloaded history, also only for
    // a search under way.
    revealed: (label: string, id: string) => {
      const entry = reveals.get(label);
      return (
        entry !== undefined &&
        (entry.restored.has(id) ||
          entry.shown.some((message) => message.id === id) ||
          (searches.has(label) && entry.searched.includes(id)))
      );
    },
    // The rows a view's last render showed only for search.
    searchOnly: (label: string) =>
      searches.has(label) ? (reveals.get(label)?.searched ?? []) : [],
    // The rows a view's last render showed that search leaves out.
    searchLeft: (label: string) =>
      searches.has(label) ? (reveals.get(label)?.left ?? []) : [],
    revealedAll,
    revealAll,
    // Starts a search of a view, which also shows the saved mail its list leaves out; the returned
    // function ends it. Searches keep counting across the Inbox's reloads.
    search: (label: string) => {
      searches.set(label, (searches.get(label) ?? 0) + 1);
      unpublished.add(label);
      let ended = false;
      return () => {
        if (ended) {
          return;
        }
        ended = true;
        const count = (searches.get(label) ?? 1) - 1;
        if (count === 0) {
          searches.delete(label);
        } else {
          searches.set(label, count);
        }
        if (count === 0 && snapshot() !== undefined && reveals.has(label)) {
          publish();
        }
      };
    },
    // fallow-ignore-next-line complexity -- Each guard keeps a reveal to a view with a full cache or a running listing.
    request: (label: string, count: number | Readonly<{ id: string }>) => {
      if (label === 'SPAM' || label === 'TRASH') {
        return undefined;
      }
      const document = snapshot()?.document;
      const history = historyOf(document, label);
      const covers = covered(document, label);
      const existing = reveals.get(label);
      // A scroll in a view its cache covers reads nothing. Search reads the history even then: the
      // backfill can store mail restored to the view before its next synchronization lists it.
      if (
        history === undefined ||
        covers === undefined ||
        (covers &&
          existing === undefined &&
          typeof count === 'number' &&
          count !== Infinity)
      ) {
        return undefined;
      }
      const entry: Reveal = existing ?? {
        names: [],
        messages: [],
        target: 0,
        restored: new Map(),
        shown: [],
        replacement: { names: [], messages: [] },
        searched: [],
        left: [],
      };
      if (typeof count !== 'number') {
        reveals.set(label, entry);
        return restore(label, count.id);
      }
      // A pending scroll keeps its target, but search's unlimited request outgrows it.
      const visible =
        count === Infinity
          ? 0
          : withRevealed(label, cachedOf(document, label), history).length;
      // A new cursor, or a scroll's turning unlimited, can show rows with no segment left to read.
      if (
        existing === undefined ||
        (count === Infinity && entry.target !== Infinity)
      ) {
        unpublished.add(label);
      }
      if (count === Infinity || visible >= entry.target) {
        entry.target = visible + count;
      }
      reveals.set(label, entry);
      return reveal(label);
    },
  };
}
