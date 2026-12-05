import * as Effect from 'effect/Effect';
import * as Option from 'effect/Option';

import type { ImapDocument, ImapMessage } from './imap-model.ts';
import type {
  Cache,
  GmailMessage,
  MailboxHistory,
} from './mailbox-document.ts';

import { overlaid } from './gmail-history.ts';

// The mail a lookup reads in one saved document: its history segments, and every row, later states
// of one message last, once those are read. `keeps` names the rows the lookup reads.
export type SavedMail<M> = Readonly<{
  names: readonly string[];
  rows: (segments: ReadonlyMap<string, readonly M[]>) => readonly M[];
  keeps: (message: M) => boolean;
}>;

// A history's stored messages, later states last. While a new pass lists everything again, the last
// pass counts beside what the new one listed, which is newer than the changes before it began.
export const stored = (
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

// The saved mail of one IMAP folder: the cached rows, whose flags are read again, after its history.
// Where the two disagree about its UIDVALIDITY, which only rises, the folder was made anew and the
// lower one's rows no longer name its mail.
export const imapFolderMail = (
  { history, mailboxes }: Pick<ImapDocument, 'history' | 'mailboxes'>,
  folder: string,
) => {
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
    rows: (segments: ReadonlyMap<string, readonly ImapMessage[]>) => [
      ...names.flatMap((name) => segments.get(name) ?? []),
      ...(cachedAs < downloadedAs ? [] : (cached?.messages ?? [])),
    ],
  };
};

// `rows` without any message one of whose rows was read since it was flagged \Draft.
export const withoutImapDrafts = (rows: readonly ImapMessage[]) => {
  const drafts = new Set(rows.filter(({ draft }) => draft).map(({ id }) => id));
  return rows.filter(({ id }) => !drafts.has(id));
};

// Adds the kept rows of each segment not read yet; false once one is missing.
const readInto = Effect.fnUntraced(function* <M, E>(
  segments: Map<string, readonly M[]>,
  saved: SavedMail<M>,
  read: (name: string) => Effect.Effect<Option.Option<readonly M[]>, E>,
) {
  for (const name of saved.names) {
    if (!segments.has(name)) {
      const segment = yield* read(name);
      if (Option.isNone(segment)) {
        return false;
      }
      segments.set(name, segment.value.filter(saved.keeps));
    }
  }
  return true;
});

// Reads the mailbox's saved document and every segment it names, failing with `missing` without one,
// and answers from them. A segment a concurrent commit replaced is looked for again in the newer
// document, and those already read are kept, as a segment's content never changes. Undefined when
// the mailbox is no longer open here, or what it saved holds nothing the lookup reads.
// ponytail: each lookup reads the whole history; an index beside the document would avoid it.
export const answerFromSaved = Effect.fnUntraced(function* <
  C extends Pick<Cache, 'revision' | 'generation'>,
  M,
  A,
  E,
>(
  answer: (
    saved: SavedMail<M>,
    segments: ReadonlyMap<string, readonly M[]>,
  ) => A,
  {
    open,
    read,
    missing,
  }: Readonly<{
    open: Effect.Effect<
      Readonly<{ cache: C; saved: SavedMail<M> | undefined }> | undefined,
      E
    >;
    read: (
      scope: C,
      name: string,
    ) => Effect.Effect<Option.Option<readonly M[]>, E>;
    missing: Effect.Effect<never, E>;
  }>,
): Effect.fn.Return<A | undefined, E> {
  const segments = new Map<string, readonly M[]>();
  for (let tried: C | undefined = undefined; ;) {
    const opened: Effect.Success<typeof open> = yield* open;
    if (opened?.saved === undefined) {
      return undefined;
    }
    const { cache, saved } = opened;
    if (
      tried?.revision === cache.revision &&
      tried.generation === cache.generation
    ) {
      return yield* missing;
    }
    tried = cache;
    if (yield* readInto(segments, saved, (name) => read(cache, name))) {
      return answer(saved, segments);
    }
  }
});
