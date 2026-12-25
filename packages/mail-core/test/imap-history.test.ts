import assert from 'node:assert/strict';

import type { ImapInboxState } from '@private-email/mail-core/imap-inbox';

import { createImapInbox } from '@private-email/mail-core/imap-inbox';
import { createSyntheticImap } from '@private-email/mail-core/testing/imap-mailbox';
import * as Schema from 'effect/Schema';

import { withNativeHistory } from './native-history-store.ts';

const createImap = () => withNativeHistory(createSyntheticImap());
type Imap = ReturnType<typeof createImap>;

const ready = (state: ImapInboxState) => {
  if (state.kind !== 'ready') {
    throw new Error(`Expected a ready IMAP Inbox, received ${state.kind}`);
  }
  return state;
};

// Delivers `count` messages to the folder, oldest first, and returns their UIDs.
const fill = (imap: Imap, folder: string, count: number) =>
  Array.from({ length: count }, (_, index) =>
    imap.deliver(folder, { subject: `${folder} ${index}` }),
  );

const historyOf = (inbox: ReturnType<typeof createImapInbox>) =>
  ready(inbox.getSnapshot()).history;

const completed = async (inbox: ReturnType<typeof createImapInbox>) => {
  await vi.waitFor(
    () => {
      expect(historyOf(inbox)?.complete).toBe(true);
    },
    { timeout: 30_000 },
  );
  return historyOf(inbox);
};

const historyReads = (imap: Imap) =>
  imap.server.reads.filter((read) => read.startsWith('history '));

const decodeSegment = Schema.decodeUnknownSync(
  Schema.fromJsonString(
    Schema.Array(
      Schema.Struct({
        folder: Schema.String,
        uid: Schema.Int,
        subject: Schema.String,
      }),
    ),
  ),
);

// A native history page with its messages, whose other fields pass through unread.
const decodePage = Schema.decodeUnknownSync(
  Schema.StructWithRest(
    Schema.Struct({ messages: Schema.Array(Schema.Unknown) }),
    [Schema.Record(Schema.String, Schema.Unknown)],
  ),
);

const savedMessages = (imap: Imap, folder: string) =>
  [...imap.segments.values()].flatMap((segment) =>
    decodeSegment(segment).filter((message) => message.folder === folder),
  );

const savedUids = (imap: Imap, folder: string) =>
  savedMessages(imap, folder).map(({ uid }) => uid);

// Runs each callback just before the history read with its number, counting from 1.
const beforeHistoryReads = (
  imap: Imap,
  before: Readonly<Record<number, () => void>>,
) => {
  const read = imap.native.imapHistory;
  let calls = 0;
  return vi
    .spyOn(imap.native, 'imapHistory')
    .mockImplementation(async (...request) => {
      calls += 1;
      before[calls]?.();
      return read(...request);
    });
};

// Refuses every history read of the folder as gone, counting the refusals.
const refusingFolder = (imap: Imap, folder: string) => {
  const read = imap.native.imapHistory;
  const refused = { count: 0 };
  vi.spyOn(imap.native, 'imapHistory').mockImplementation(
    async (mailbox, request) => {
      if (request.folder !== folder) {
        return read(mailbox, request);
      }
      refused.count += 1;
      throw Object.assign(new Error('Synthetic imap-missing'), {
        code: 'imap-missing',
      });
    },
  );
  return refused;
};

describe('imap historical metadata backfill', () => {
  it('downloads every folder in bounded reads while the Inbox keeps its newest messages', async () => {
    expect.hasAssertions();
    const imap = createImap();
    imap.addFolder('Archive', ['archive']);
    const inboxUids = fill(imap, 'INBOX', 1100);
    const archived = fill(imap, 'Archive', 600);
    const inbox = createImapInbox(imap.native);
    await inbox.load();

    await expect(completed(inbox)).resolves.toStrictEqual({
      downloaded: 1700,
      total: 1700,
      complete: true,
    });
    expect(ready(inbox.getSnapshot()).messages).toHaveLength(200);
    // The Inbox first, then each folder, newest first and at most 500 messages per read.
    expect(historyReads(imap)).toStrictEqual([
      'history INBOX next',
      `history INBOX ${inboxUids[600]}`,
      `history INBOX ${inboxUids[100]}`,
      'history Archive next',
      `history Archive ${archived[100]}`,
    ]);
    expect(new Set(savedUids(imap, 'INBOX'))).toStrictEqual(new Set(inboxUids));
    expect(new Set(savedUids(imap, 'Archive'))).toStrictEqual(
      new Set(archived),
    );
  });

  it('moves an older message to Archive once after an offline restart during backfill', async () => {
    expect.hasAssertions();
    const imap = createImap();
    imap.addFolder('Archive', ['archive']);
    const uids = fill(imap, 'INBOX', 501);
    beforeHistoryReads(imap, {
      2: () => {
        imap.server.failure = 'offline';
      },
    });
    const first = createImapInbox(imap.native);
    await first.load();
    await vi.waitFor(() => {
      expect(historyOf(first)).toMatchObject({ downloaded: 500, paused: true });
    });
    const end = first.searchHistory('INBOX');
    await first.showOlder('INBOX', Infinity);
    // The oldest downloaded row also marks where the next page starts.
    const page = ready(first.getSnapshot());
    const target = page.messages.at(-1);
    assert.ok(target);
    assert.equal(target.uid, uids[1]);
    expect(page.searchOnly).toContain(target.id);
    await first.organize(target, { kind: 'archive', destination: 'Archive' });
    end();
    first.forget();

    const inbox = createImapInbox(imap.native);
    await inbox.load();
    const stop = inbox.searchHistory('INBOX');
    await inbox.showOlder('INBOX', Infinity);
    const offline = ready(inbox.getSnapshot());
    expect({
      pending: offline.pending,
      changes: imap.server.changes,
      inbox: offline.messages.map(({ uid }) => uid),
    }).toStrictEqual({
      pending: 1,
      changes: [],
      inbox: uids.slice(2).toReversed(),
    });
    stop();

    const reads = historyReads(imap).length;
    imap.server.failure = undefined;
    await inbox.load();
    await completed(inbox);
    const remaining = uids.filter((uid) => uid !== target.uid);
    expect({
      resumed: historyReads(imap)[reads],
      pending: ready(inbox.getSnapshot()).pending,
      changes: imap.server.changes,
      saved: savedUids(imap, 'INBOX').toSorted((a, b) => a - b),
    }).toStrictEqual({
      resumed: `history INBOX ${target.uid}`,
      pending: 0,
      changes: [`move INBOX ${target.uid} Archive`],
      saved: remaining,
    });
    await inbox.openFolder('Archive');
    inbox.forget();

    const reopened = createImapInbox(imap.native);
    await reopened.showSaved();
    const finish = reopened.searchHistory('INBOX');
    await reopened.showOlder('INBOX', Infinity);
    expect(
      ready(reopened.getSnapshot()).messages.map(({ uid }) => uid),
    ).toStrictEqual(remaining.toReversed());
    expect(reopened.folder('Archive')).toMatchObject({
      kind: 'ready',
      messages: [{ subject: target.subject }],
    });
    finish();
  });

  it('lets a synchronization queued behind the next history read go first', async () => {
    expect.hasAssertions();
    const imap = createImap();
    fill(imap, 'INBOX', 1100);
    const order: string[] = [];
    const list = imap.native.imapListFolders;
    let hold: Promise<unknown> | undefined = undefined;
    vi.spyOn(imap.native, 'imapListFolders').mockImplementation(
      async (...request) => {
        order.push('synchronization');
        const held = hold;
        hold = undefined;
        await held;
        return list(...request);
      },
    );
    const inbox = createImapInbox(imap.native);
    const gate = Promise.withResolvers<unknown>();
    let second: Promise<void> | undefined = undefined;
    beforeHistoryReads(imap, {
      1: () => {
        hold = gate.promise;
        second = inbox.load();
      },
      2: () => {
        order.push('history');
      },
    });
    await inbox.load();
    // Ending the first history read hands the permit to the second synchronization and queues the
    // next step behind it, before that synchronization lists folders.
    await vi.waitFor(() => {
      expect(order).toStrictEqual(['synchronization', 'synchronization']);
    });

    const third = inbox.load();
    gate.resolve(undefined);
    await Promise.all([second, third]);

    await vi.waitFor(() => {
      expect(order).toStrictEqual([
        'synchronization',
        'synchronization',
        'synchronization',
        'history',
      ]);
    });
  });

  it('updates an open saved search as the Inbox resumes from its cursor after relaunch', async () => {
    expect.hasAssertions();
    const imap = createImap();
    const uids = fill(imap, 'INBOX', 1100);
    beforeHistoryReads(imap, {
      2: () => {
        imap.server.historyFailure = 'offline';
      },
    });
    const inbox = createImapInbox(imap.native);
    await inbox.load();
    await vi.waitFor(() => {
      expect(historyOf(inbox)).toStrictEqual({
        downloaded: 500,
        total: 1100,
        complete: false,
        paused: true,
      });
    });
    expect(ready(inbox.getSnapshot()).status).toBe('current');
    inbox.forget();

    const relaunched = createImapInbox(imap.native);
    const newest = uids.toReversed();
    const checkRows = (state: ImapInboxState, count: number) => {
      const { messages, searchOnly } = ready(state);
      expect(messages.map(({ uid }) => uid)).toStrictEqual(
        newest.slice(0, count),
      );
      expect(new Set(searchOnly)).toStrictEqual(
        new Set(messages.slice(200).map(({ id }) => id)),
      );
    };
    const before = imap.server.reads.length;
    await relaunched.showSaved();
    checkRows(relaunched.getSnapshot(), 200);
    const end = relaunched.searchHistory('INBOX');
    await relaunched.showOlder('INBOX', Infinity);
    checkRows(relaunched.getSnapshot(), 500);
    expect(imap.server.reads).toHaveLength(before);

    // Capture the intermediate page even if the last read finishes before the next poll.
    const pages = new Map<number | undefined, ImapInboxState>();
    const unsubscribe = relaunched.subscribe(() => {
      pages.set(historyOf(relaunched)?.downloaded, relaunched.getSnapshot());
    });
    imap.server.historyFailure = undefined;
    const reads = historyReads(imap).length;
    await relaunched.load();

    await expect(completed(relaunched)).resolves.toStrictEqual({
      downloaded: 1100,
      total: 1100,
      complete: true,
    });
    unsubscribe();
    const intermediate = pages.get(1000);
    assert.ok(intermediate);
    checkRows(intermediate, 1000);
    checkRows(relaunched.getSnapshot(), 1100);
    end();
    checkRows(relaunched.getSnapshot(), 200);
    // The relaunch reads on below the last saved page instead of starting over.
    expect(historyReads(imap).slice(reads)).toStrictEqual([
      `history INBOX ${uids[600]}`,
      `history INBOX ${uids[100]}`,
    ]);
    expect(new Set(savedUids(imap, 'INBOX'))).toStrictEqual(new Set(uids));
  });

  it('resumes a later pass within its saved UID range before fetching newer arrivals', async () => {
    expect.hasAssertions();
    const imap = createImap();
    const original = imap.deliver('INBOX', { subject: 'Already downloaded' });
    const inbox = createImapInbox(imap.native);
    await inbox.load();
    await completed(inbox);

    // Discover UIDs 2–502, save 3–502, then lose the connection before UID 2.
    const arrivals = fill(imap, 'INBOX', 501).toReversed();
    const read = imap.native.imapHistory;
    const history = vi
      .spyOn(imap.native, 'imapHistory')
      .mockImplementationOnce(read)
      .mockImplementationOnce(read)
      .mockRejectedValueOnce({ code: 'offline' });
    await inbox.load();
    await vi.waitFor(() => {
      expect(history).toHaveBeenCalledTimes(3);
    });

    const checkSaved = async (
      store: typeof inbox,
      expected: readonly number[],
    ) => {
      const reads = imap.server.reads.length;
      const uids = () =>
        ready(store.getSnapshot()).messages.map(({ uid }) => uid);
      const recent = expected.slice(0, 200);
      expect(uids()).toStrictEqual(recent);
      const end = store.searchHistory('INBOX');
      await store.showOlder('INBOX', Infinity);
      expect(uids()).toStrictEqual(expected);
      end();
      expect(uids()).toStrictEqual(recent);
      expect(imap.server.reads).toHaveLength(reads);
    };
    await checkSaved(inbox, [...arrivals.slice(0, 500), original]);
    inbox.forget();

    const latest = imap.deliver('INBOX', { subject: 'Arrived while offline' });
    history.mockClear();
    const reopened = createImapInbox(imap.native);
    await reopened.load();
    await vi.waitFor(() => {
      expect(historyOf(reopened)?.downloaded).toBe(503);
    });
    expect(
      history.mock.calls.map(([, { above, below }]) => [above, below]),
    ).toStrictEqual([
      [2, 3],
      [503, 504],
    ]);
    await checkSaved(reopened, [latest, ...arrivals, original]);
  });

  it('replaces a paused Archive page when a new UIDVALIDITY reuses its UIDs on relaunch', async () => {
    expect.hasAssertions();
    const imap = createImap();
    imap.addFolder('Archive');
    fill(imap, 'INBOX', 1);
    const uids = fill(imap, 'Archive', 501);
    beforeHistoryReads(imap, {
      3: () => {
        imap.server.historyFailure = 'offline';
      },
    });
    const inbox = createImapInbox(imap.native);
    await inbox.load();
    await vi.waitFor(() => {
      expect(historyOf(inbox)).toStrictEqual({
        downloaded: 501,
        total: 502,
        complete: false,
        paused: true,
      });
    });
    expect(savedUids(imap, 'Archive')).toHaveLength(500);
    const reads = historyReads(imap).length;

    // Renumber the empty replacement so it has a new UIDVALIDITY but still starts at UID 1.
    imap.removeFolder('Archive');
    imap.addFolder('Archive');
    imap.renumber('Archive');
    const replacements = uids.map((uid) => {
      const subject = `Replacement ${uid}`;
      imap.deliver('Archive', { subject });
      return { folder: 'Archive', uid, subject };
    });
    imap.server.historyFailure = undefined;
    const relaunched = createImapInbox(imap.native);
    await relaunched.load();

    await expect(completed(relaunched)).resolves.toStrictEqual({
      downloaded: 502,
      total: 502,
      complete: true,
    });
    expect(
      savedMessages(imap, 'Archive').toSorted((a, b) => a.uid - b.uid),
    ).toStrictEqual(replacements);
    expect(savedUids(imap, 'INBOX')).toStrictEqual([1]);
    expect(historyReads(imap).slice(reads)).not.toContain('history INBOX next');
  });

  it('reconciles expunges and arrivals that happen while the backfill runs', async () => {
    expect.hasAssertions();
    const imap = createImap();
    const uids = fill(imap, 'INBOX', 1100);
    const expunged = [uids[1050], uids[0]].filter((uid) => uid !== undefined);
    let arrived = 0;
    // The first page was saved: one of its messages and an unread one go, one arrives.
    beforeHistoryReads(imap, {
      2: () => {
        for (const uid of expunged) {
          imap.expunge('INBOX', uid);
        }
        arrived = imap.deliver('INBOX', { subject: 'Arrived mid-backfill' });
      },
    });
    const inbox = createImapInbox(imap.native);
    await inbox.load();

    await expect(completed(inbox)).resolves.toStrictEqual({
      downloaded: 1099,
      total: 1099,
      complete: true,
    });
    const saved = savedUids(imap, 'INBOX');
    expect(saved).toHaveLength(1099);
    expect(saved).toContain(arrived);
    expect(saved).not.toContain(expunged[0]);
    expect(saved).not.toContain(expunged[1]);
  });

  it('saves only the messages of its range when a page reports another', async () => {
    expect.hasAssertions();
    const imap = createImap();
    const uids = fill(imap, 'INBOX', 501);
    const read = imap.native.imapHistory;
    vi.spyOn(imap.native, 'imapHistory').mockImplementationOnce(
      async (mailbox, request) => {
        const page = decodePage(await read(mailbox, request));
        const oldest = decodePage(
          await read(mailbox, { ...request, below: uids[1] }),
        );
        return { ...page, messages: [...page.messages, ...oldest.messages] };
      },
    );
    const inbox = createImapInbox(imap.native);
    await inbox.load();

    await expect(completed(inbox)).resolves.toStrictEqual({
      downloaded: 501,
      total: 501,
      complete: true,
    });
    const saved = savedUids(imap, 'INBOX');
    expect(saved).toHaveLength(501);
    expect(new Set(saved)).toStrictEqual(new Set(uids));
  });

  it('removes mail expunged from a segment already checked during backfill', async () => {
    expect.hasAssertions();
    const imap = createImap();
    const uids = fill(imap, 'INBOX', 1100);
    // Both messages are in the first segment, outside the recent 200. Read 4 checks it.
    const first = Number(uids[600]);
    const second = Number(uids[601]);
    beforeHistoryReads(imap, {
      3: () => imap.expunge('INBOX', first),
      5: () => imap.expunge('INBOX', second),
    });
    const inbox = createImapInbox(imap.native);
    await inbox.load();
    await completed(inbox);

    const kept = uids.toSpliced(600, 2);
    expect(savedUids(imap, 'INBOX').toSorted((a, b) => a - b)).toStrictEqual(
      kept,
    );
    const reads = imap.server.reads.length;
    const end = inbox.searchHistory('INBOX');
    await inbox.showOlder('INBOX', Infinity);
    expect(
      ready(inbox.getSnapshot()).messages.map(({ uid }) => uid),
    ).toStrictEqual(kept.toReversed());
    end();
    expect(ready(inbox.getSnapshot()).messages).toHaveLength(200);
    expect(imap.server.reads).toHaveLength(reads);
  });

  it('resumes at the first unchecked segment after a relaunch during expunge checks', async () => {
    expect.hasAssertions();
    const imap = createImap();
    const uids = fill(imap, 'INBOX', 1100);
    const first = Number(uids[700]);
    const second = Number(uids[200]);
    const history = beforeHistoryReads(imap, {
      // Both messages are saved before the last page downloads.
      3: () => {
        imap.expunge('INBOX', first);
        imap.expunge('INBOX', second);
      },
      // The first segment has been checked and committed.
      5: () => {
        imap.server.historyFailure = 'offline';
      },
    });
    const inbox = createImapInbox(imap.native);
    await inbox.load();
    await vi.waitFor(() => {
      expect(historyOf(inbox)?.paused).toBe(true);
    });
    expect(
      ready(inbox.getSnapshot()).messages.map(({ uid }) => uid),
    ).toStrictEqual(uids.slice(-200).toReversed());
    expect(new Set(savedUids(imap, 'INBOX'))).toStrictEqual(
      new Set(uids.filter((uid) => uid !== first)),
    );

    history.mockClear();
    imap.server.historyFailure = undefined;
    const relaunched = createImapInbox(imap.native);
    await relaunched.load();
    await completed(relaunched);
    expect(
      history.mock.calls.map(([, { known }]) => new Set(known)),
    ).toStrictEqual([
      new Set(uids.slice(100, 600)),
      new Set(uids.slice(0, 100)),
    ]);

    const reads = imap.server.reads.length;
    const end = relaunched.searchHistory('INBOX');
    await relaunched.showOlder('INBOX', Infinity);
    const { messages } = ready(relaunched.getSnapshot());
    end();
    expect(messages.map(({ uid }) => uid)).toStrictEqual(
      uids.filter((uid) => ![first, second].includes(uid)).toReversed(),
    );
    expect(imap.server.reads).toHaveLength(reads);
  });

  it('downloads a message that arrives during the last expunge check', async () => {
    expect.hasAssertions();
    const imap = createImap();
    const uids = fill(imap, 'INBOX', 1100);
    const expunged = Number(uids[1050]);
    let arrived = 0;
    // Reads 1-3 pass over the folder and 4-6 check its three segments.
    beforeHistoryReads(imap, {
      3: () => imap.expunge('INBOX', expunged),
      6: () => {
        arrived = imap.deliver('INBOX', { subject: 'Arrived mid-check' });
      },
    });
    const inbox = createImapInbox(imap.native);
    await inbox.load();

    await expect(completed(inbox)).resolves.toStrictEqual({
      downloaded: 1100,
      total: 1100,
      complete: true,
    });
    const saved = savedUids(imap, 'INBOX');
    expect(saved).toContain(arrived);
    expect(saved).not.toContain(expunged);
  });

  it('skips a folder the server no longer selects, even after its cached view moved on', async () => {
    expect.hasAssertions();
    const imap = createImap();
    imap.addFolder('Archive');
    fill(imap, 'INBOX', 3);
    fill(imap, 'Archive', 3);
    const inbox = createImapInbox(imap.native);
    onTestFinished(() => inbox.forget());
    await inbox.load();
    await completed(inbox);
    fill(imap, 'Archive', 2);
    await inbox.openFolder('Archive');
    imap.addFolder('Later');
    const later = fill(imap, 'Later', 1);
    const refused = refusingFolder(imap, 'Archive');
    await inbox.load();

    // Repeatedly selecting Archive would prevent the next folder from downloading.
    await vi.waitFor(() => {
      expect(savedUids(imap, 'Later')).toStrictEqual(later);
    });
    await expect(completed(inbox)).resolves.toMatchObject({
      downloaded: 7,
      total: 7,
    });
    expect(refused.count).toBe(1);
  });

  it('keeps the checkpoint and pauses when a saved segment is unavailable during expunge reconciliation', async () => {
    expect.hasAssertions();
    const imap = createImap();
    const kept = fill(imap, 'INBOX', 1099);
    const expunged = imap.deliver('INBOX', {
      subject: 'Expunged after saving',
    });
    beforeHistoryReads(imap, { 2: () => imap.expunge('INBOX', expunged) });
    let checkpoint: string | null = null;
    vi.spyOn(imap.native, 'openMailboxSegment').mockImplementationOnce(() => {
      checkpoint = imap.cache.document;
      return Promise.resolve({ document: null });
    });
    const inbox = createImapInbox(imap.native);
    onTestFinished(() => inbox.forget());
    await inbox.load();

    await vi.waitFor(() => {
      expect(historyOf(inbox)).toMatchObject({ complete: false, paused: true });
    });
    expect(imap.cache.document).toBe(checkpoint);
    expect(savedUids(imap, 'INBOX')).toContain(expunged);

    await inbox.load();
    await expect(completed(inbox)).resolves.toStrictEqual({
      downloaded: 1099,
      total: 1099,
      complete: true,
    });
    expect(new Set(savedUids(imap, 'INBOX'))).toStrictEqual(new Set(kept));
  });

  it.each([
    {
      mode: 'reload',
      resume: (_imap: Imap, inbox: ReturnType<typeof createImapInbox>) => inbox,
    },
    {
      mode: 'relaunch',
      resume: (imap: Imap) => createImapInbox(imap.native),
    },
  ])(
    'restarts only the folder whose UIDVALIDITY changed after $mode',
    async ({ resume }) => {
      expect.hasAssertions();
      const imap = createImap();
      imap.addFolder('Archive', ['archive']);
      fill(imap, 'INBOX', 300);
      fill(imap, 'Archive', 300);
      const inbox = createImapInbox(imap.native);
      await inbox.load();
      await completed(inbox);
      const segments = new Set(imap.segments.keys());
      const inboxSegments = [...imap.segments].filter(([, segment]) =>
        segment.includes('"folder":"INBOX"'),
      );

      imap.renumber('Archive');
      // An opened folder observes the new identity before the next Inbox synchronization.
      await inbox.openFolder('Archive');
      const resumed = resume(imap, inbox);
      await resumed.load();

      // The renumbered folder's old UIDs are gone; its new ones follow them.
      await vi.waitFor(() => {
        expect(new Set(savedUids(imap, 'Archive'))).toStrictEqual(
          new Set(Array.from({ length: 300 }, (_, index) => 301 + index)),
        );
      });
      await expect(completed(resumed)).resolves.toStrictEqual({
        downloaded: 600,
        total: 600,
        complete: true,
      });
      expect(
        new Map([...imap.segments].filter(([name]) => segments.has(name))),
      ).toStrictEqual(new Map(inboxSegments));
    },
  );

  it('settles a rebuilt history while its cached view keeps the old UIDVALIDITY', async () => {
    expect.hasAssertions();
    const imap = createImap();
    imap.addFolder('Archive', ['archive']);
    imap.addFolder('Later');
    fill(imap, 'Archive', 300);
    const inbox = createImapInbox(imap.native);
    await inbox.load();
    await inbox.openFolder('Archive');
    await completed(inbox);

    // Only the Inbox synchronizes on relaunch, so the cached Archive view keeps its old identity.
    imap.renumber('Archive');
    const later = fill(imap, 'Later', 2);
    const reads = historyReads(imap).length;
    const relaunched = createImapInbox(imap.native);
    await relaunched.load();

    await vi.waitFor(() => {
      expect(new Set(savedUids(imap, 'Later'))).toStrictEqual(new Set(later));
    });
    await expect(completed(relaunched)).resolves.toStrictEqual({
      downloaded: 302,
      total: 302,
      complete: true,
    });
    // Each folder verifies once; Archive then rebuilds in one read and Later reads its arrivals.
    expect(historyReads(imap).slice(reads)).toStrictEqual([
      'history INBOX 1',
      'history Archive 1',
      'history Archive next',
      'history Later 1',
      'history Later 3',
    ]);
  });

  it('resumes a paused shared folder after a skippable LIST omits it on relaunch', async () => {
    expect.hasAssertions();
    const imap = createImap();
    const folder = 'Shared/Team';
    imap.addFolder(folder);
    const uids = fill(imap, folder, 501);
    beforeHistoryReads(imap, {
      3: () => {
        imap.server.historyFailure = 'offline';
      },
    });
    const inbox = createImapInbox(imap.native);
    await inbox.load();
    await vi.waitFor(() => {
      expect(historyOf(inbox)?.paused).toBe(true);
    });
    inbox.forget();

    // Let another folder finish while Shared/Team is missing from this listing.
    imap.server.historyFailure = undefined;
    imap.addFolder('Personal');
    fill(imap, 'Personal', 1);
    vi.spyOn(imap.native, 'imapListFolders').mockResolvedValueOnce({
      folders: ['INBOX', 'Personal'].map((name) => ({
        name,
        attributes: [],
        delimiter: '/',
      })),
      skippable: ['Shared/*'],
    });
    const relaunched = createImapInbox(imap.native);
    const reads = historyReads(imap).length;
    await relaunched.load();
    const sharedReads = () =>
      historyReads(imap)
        .slice(reads)
        .filter((read) => read.startsWith(`history ${folder} `));
    await completed(relaunched);
    const state = ready(relaunched.getSnapshot());
    expect({
      folders: state.folders.map(({ name }) => name),
      history: state.history,
      saved: savedUids(imap, folder).length,
      reads: sharedReads(),
    }).toStrictEqual({
      folders: ['INBOX', 'Personal'],
      history: { downloaded: 1, total: 1, complete: true },
      saved: 500,
      reads: [],
    });

    await relaunched.load();
    await completed(relaunched);
    expect(sharedReads()).toStrictEqual([`history ${folder} ${uids[1]}`]);
    expect(savedUids(imap, folder).toSorted((a, b) => a - b)).toStrictEqual(
      uids,
    );
  });

  it('keeps a folder history while it is listed, after its opened view leaves the bounded cache', async () => {
    expect.hasAssertions();
    const imap = createImap();
    imap.addFolder('Archive', ['archive']);
    const archived = fill(imap, 'Archive', 300);
    const others = Array.from({ length: 8 }, (_, index) => `Folder ${index}`);
    for (const name of others) {
      imap.addFolder(name);
      imap.deliver(name, { subject: `In ${name}` });
    }
    const inbox = createImapInbox(imap.native);
    await inbox.load();
    await inbox.openFolder('Archive');
    await completed(inbox);

    for (const name of others) {
      await inbox.openFolder(name);
    }

    expect(imap.cache.document).not.toContain('"name":"Archive","cache"');
    expect(historyOf(inbox)).toStrictEqual({
      downloaded: 308,
      total: 308,
      complete: true,
    });
    expect(new Set(savedUids(imap, 'Archive'))).toStrictEqual(
      new Set(archived),
    );

    // A folder the server stops offering takes its history segments with it.
    imap.removeFolder('Archive');
    await inbox.load();
    expect(savedUids(imap, 'Archive')).toStrictEqual([]);

    // A new selectable folder with the retired name starts its own backfill in this process.
    imap.addFolder('Archive', ['archive']);
    const recreated = fill(imap, 'Archive', 2);
    await inbox.load();
    await vi.waitFor(() => {
      expect(new Set(savedUids(imap, 'Archive'))).toStrictEqual(
        new Set(recreated),
      );
    });
    await expect(completed(inbox)).resolves.toStrictEqual({
      downloaded: 10,
      total: 10,
      complete: true,
    });
  });

  it('asks for the password again when a history read is refused', async () => {
    expect.hasAssertions();
    const imap = createImap();
    fill(imap, 'INBOX', 600);
    imap.server.historyFailure = 'imap-refused';
    const inbox = createImapInbox(imap.native);
    await inbox.load();

    await vi.waitFor(() => {
      expect(ready(inbox.getSnapshot()).status).toBe('authentication');
    });
  });
});
