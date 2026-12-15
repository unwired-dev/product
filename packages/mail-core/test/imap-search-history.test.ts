import assert from 'node:assert/strict';

import type {
  ImapFolderView,
  ImapInboxState,
} from '@private-email/mail-core/imap-inbox';

import { createImapInbox } from '@private-email/mail-core/imap-inbox';
import {
  singleMailbox,
  unifiedMailbox,
  withoutSearchOnly,
} from '@private-email/mail-core/mailboxes';
import { createSyntheticImap } from '@private-email/mail-core/testing/imap-mailbox';

import { withNativeHistory } from './native-history-store.ts';

// Saved search of an IMAP folder's downloaded history (#3977), through the real store and the
// native encrypted history store.
const createImap = () => {
  const imap = withNativeHistory(createSyntheticImap());
  imap.addFolder('Archive', ['archive']);
  return imap;
};
type Imap = ReturnType<typeof createImap>;
type Inbox = ReturnType<typeof createImapInbox>;

const ready = (state: ImapInboxState) => {
  if (state.kind !== 'ready') {
    throw new Error(`Expected a ready IMAP Inbox, received ${state.kind}`);
  }
  return state;
};
const readyView = (view: ImapFolderView) => {
  if (view.kind !== 'ready') {
    throw new Error(`Expected a ready IMAP folder, received ${view.kind}`);
  }
  return view;
};

// Delivers `count` messages to the folder, oldest first, and returns their UIDs.
const fill = (imap: Imap, folder: string, count: number) =>
  Array.from({ length: count }, (_, index) =>
    imap.deliver(folder, { subject: `${folder} ${index}` }),
  );

const opened = async (imap: Imap, removed?: () => void) => {
  const inbox = createImapInbox(imap.native, { removed });
  await inbox.load();
  await vi.waitFor(
    () => {
      expect(ready(inbox.getSnapshot()).history?.complete).toBe(true);
    },
    { timeout: 30_000 },
  );
  return inbox;
};

// Starts a saved search of the folder and waits for its whole downloaded history.
const searched = async (inbox: Inbox, folder: string) => {
  const end = inbox.searchHistory(folder);
  await inbox.showOlder(folder, Infinity);
  return end;
};

// Holds the next message download, already read from the server, until released.
const holdDownload = (imap: Imap) => {
  const download = imap.native.imapMessage;
  const started = Promise.withResolvers<undefined>();
  const resume = Promise.withResolvers<undefined>();
  vi.spyOn(imap.native, 'imapMessage').mockImplementationOnce(
    async (scope, request) => {
      const source = await download(scope, request);
      started.resolve(undefined);
      await resume.promise;
      return source;
    },
  );
  return {
    started: started.promise,
    resume: () => resume.resolve(undefined),
  };
};

// Holds each expunge check's server read until released.
const holdChecks = (imap: Imap) => {
  const history = imap.native.imapHistory;
  const checking = Promise.withResolvers<undefined>();
  const release = Promise.withResolvers<undefined>();
  vi.spyOn(imap.native, 'imapHistory').mockImplementation(
    async (scope, request) => {
      if (request.known.length > 0) {
        checking.resolve(undefined);
        await release.promise;
      }
      return history(scope, request);
    },
  );
  return {
    checking: checking.promise,
    release: () => release.resolve(undefined),
  };
};

const holdNextSegment = (imap: Imap) => {
  const read = imap.native.openMailboxSegment;
  const started = Promise.withResolvers<undefined>();
  const resume = Promise.withResolvers<undefined>();
  const segments = vi
    .spyOn(imap.native, 'openMailboxSegment')
    .mockImplementationOnce(async (scope, name) => {
      started.resolve(undefined);
      await resume.promise;
      return read(scope, name);
    });
  return { segments, started, resume };
};

// Holds reads of segments saved from now on until released.
const holdNewSegments = (imap: Imap) => {
  const saved = new Set(imap.segments.keys());
  const read = imap.native.openMailboxSegment;
  const release = Promise.withResolvers<undefined>();
  vi.spyOn(imap.native, 'openMailboxSegment').mockImplementation(
    async (scope, name) => {
      if (!saved.has(name)) {
        await release.promise;
      }
      return read(scope, name);
    },
  );
  return () => release.resolve(undefined);
};

const subjects = (messages: ReadonlyArray<{ subject: string }>) =>
  messages.map(({ subject }) => subject);
// The subjects `folder <from>` down to `folder <to>`, newest first.
const range = (folder: string, from: number, to: number) =>
  Array.from(
    { length: from - to + 1 },
    (_, index) => `${folder} ${from - index}`,
  );
const inboxRow = (inbox: Inbox, subject: string) => {
  const row = ready(inbox.getSnapshot()).messages.find(
    (message) => message.subject === subject,
  );
  if (row === undefined) {
    throw new Error(`Expected ${subject} in the Inbox`);
  }
  return row;
};

describe('saved search of IMAP downloaded history', () => {
  it('recovers missing Inbox history locally on retry and lists it only while a search lasts', async () => {
    expect.hasAssertions();
    const imap = createImap();
    fill(imap, 'INBOX', 501);
    fill(imap, 'Archive', 50);
    const inbox = await opened(imap);
    expect(ready(inbox.getSnapshot()).messages).toHaveLength(200);
    const reads = imap.server.reads.length;

    // The newest segment is missing. The recent cache and the oldest segment still answer.
    vi.spyOn(imap.native, 'openMailboxSegment').mockResolvedValueOnce({
      document: null,
    });
    const end = await searched(inbox, 'INBOX');
    expect(subjects(ready(inbox.getSnapshot()).messages)).toStrictEqual([
      ...range('INBOX', 500, 301),
      'INBOX 0',
    ]);

    await inbox.showOlder('INBOX', Infinity);
    const state = ready(inbox.getSnapshot());
    // Newest first, each folder's own history only, and nothing asked of the server.
    expect({
      listed: subjects(state.messages),
      searchOnly: subjects(
        state.messages.filter(({ id }) => state.searchOnly?.includes(id)),
      ),
    }).toStrictEqual({
      listed: range('INBOX', 500, 0),
      searchOnly: range('INBOX', 300, 0),
    });
    expect(imap.server.reads).toHaveLength(reads);

    end();
    const after = ready(inbox.getSnapshot());
    expect({
      subjects: subjects(after.messages),
      searchOnly: after.searchOnly,
    }).toStrictEqual({
      subjects: range('INBOX', 500, 301),
      searchOnly: undefined,
    });
  });

  it('skips downloaded rows with a mismatched folder, UIDVALIDITY or message ID', async () => {
    expect.hasAssertions();
    const imap = createImap();
    fill(imap, 'INBOX', 201);
    const inbox = await opened(imap);
    const reads = imap.server.reads.length;
    const end = await searched(inbox, 'INBOX');
    const expected = ready(inbox.getSnapshot()).messages;
    const row = inboxRow(inbox, 'INBOX 0');
    end();

    // The same UID can name different mail in another folder or before a folder reset.
    const archiveId = `${row.uidValidity}.${row.uid}.Archive`;
    vi.spyOn(imap.native, 'openMailboxSegment').mockResolvedValueOnce({
      document: JSON.stringify([
        { ...row, folder: 'Archive', id: archiveId },
        { ...row, folder: 'Archive' },
        { ...row, uidValidity: row.uidValidity - 1 },
        { ...row, id: 'inconsistent' },
        row,
      ]),
    });
    const finish = await searched(inbox, 'INBOX');
    const state = ready(inbox.getSnapshot());
    expect(state.searchOnly).toStrictEqual([row.id]);
    expect(state.messages).toStrictEqual(expected);
    expect(imap.server.reads).toHaveLength(reads);
    finish();
  });

  it('lists a searched folder’s history without the rows a read found gone', async () => {
    expect.hasAssertions();
    const imap = createImap();
    fill(imap, 'INBOX', 10);
    const archived = fill(imap, 'Archive', 250);
    const inbox = await opened(imap);
    await inbox.openFolder('Archive');
    // A read of the cached folder finds its newest message gone and marks its downloaded row.
    imap.expunge('Archive', Number(archived.at(-1)));
    await inbox.openFolder('Archive');

    await inbox.showOlder('Archive', 1);
    expect(subjects(readyView(inbox.folder('Archive')).messages)).toStrictEqual(
      range('Archive', 248, 49),
    );
    await searched(inbox, 'Archive');

    const view = readyView(inbox.folder('Archive'));
    expect(subjects(view.messages)).toStrictEqual(range('Archive', 248, 0));
    expect(view.searchOnly).toHaveLength(49);
    expect(subjects(ready(inbox.getSnapshot()).messages)).toStrictEqual(
      range('INBOX', 9, 0),
    );
  });

  it('lists each remaining message once when downloaded IMAP segments overlap', async () => {
    expect.hasAssertions();
    const imap = createImap();
    fill(imap, 'INBOX', 502);
    const inbox = await opened(imap);
    const reads = imap.server.reads.length;
    const end = await searched(inbox, 'INBOX');
    const expected = ready(inbox.getSnapshot());
    const repeated = inboxRow(inbox, 'INBOX 2');
    const stale = { ...inboxRow(inbox, 'INBOX 501'), subject: 'Stale' };
    const removedFirst = inboxRow(inbox, 'INBOX 0');
    const removedLast = inboxRow(inbox, 'INBOX 3');
    end();

    // Repeat 2 within one segment and 1 across both. The removal of 0 comes
    // before its stale copy, and the removal of 3 comes after its copy.
    vi.spyOn(imap.native, 'openMailboxSegment')
      .mockResolvedValueOnce({
        document: JSON.stringify([
          stale,
          ...expected.messages.slice(200, -1),
          repeated,
          { ...removedFirst, left: true },
          // A mismatched removal cannot hide the surviving message.
          { ...repeated, left: true, folder: 'Archive' },
          { ...repeated, left: true, uidValidity: repeated.uidValidity + 1 },
          { ...repeated, left: true, uid: repeated.uid + 1 },
        ]),
      })
      .mockResolvedValue({
        document: JSON.stringify([
          ...expected.messages.slice(-2),
          { ...removedLast, left: true },
        ]),
      });
    const finish = await searched(inbox, 'INBOX');
    const state = ready(inbox.getSnapshot());
    const removed = new Set([removedFirst.id, removedLast.id]);
    expect(state.messages).toStrictEqual(
      expected.messages.filter(({ id }) => !removed.has(id)),
    );
    expect(state.searchOnly).toStrictEqual(
      expected.searchOnly?.filter((id) => !removed.has(id)),
    );
    // A removed copy must not consume a page slot or reappear after search.
    await inbox.showOlder('INBOX', 299);
    finish();
    expect(ready(inbox.getSnapshot()).messages).toStrictEqual(
      state.messages.slice(0, 499),
    );
    const published = new Set<string>();
    const unsubscribe = inbox.subscribe(() => {
      for (const { id } of ready(inbox.getSnapshot()).messages) {
        published.add(id);
      }
    });
    const restart = await searched(inbox, 'INBOX');
    unsubscribe();
    restart();
    expect(published).toStrictEqual(
      new Set(state.messages.map(({ id }) => id)),
    );
    expect(imap.server.reads).toHaveLength(reads);
  });

  it('keeps Mark as Read and Archive on a history row when the search runs again', async () => {
    expect.hasAssertions();
    const imap = createImap();
    fill(imap, 'INBOX', 250);
    const inbox = await opened(imap);
    let end = await searched(inbox, 'INBOX');
    const read = inboxRow(inbox, 'INBOX 10');
    const archived = inboxRow(inbox, 'INBOX 20');
    expect(read.unread).toBe(true);
    // The search's rows settle without reading their segments again.
    const segments = vi
      .spyOn(imap.native, 'openMailboxSegment')
      .mockRejectedValue(
        Object.assign(new Error('Synthetic offline'), { code: 'offline' }),
      );

    await inbox.organize(read, { kind: 'read' });
    await inbox.organize(archived, { kind: 'archive', destination: 'Archive' });
    await vi.waitFor(() => {
      expect(ready(inbox.getSnapshot()).pending).toBe(0);
    });
    expect(inboxRow(inbox, 'INBOX 10').unread).toBe(false);
    expect(subjects(ready(inbox.getSnapshot()).messages)).toStrictEqual(
      range('INBOX', 249, 0).filter((subject) => subject !== 'INBOX 20'),
    );

    segments.mockRestore();
    end();
    end = await searched(inbox, 'INBOX');
    expect(inboxRow(inbox, 'INBOX 10').unread).toBe(false);
    expect(subjects(ready(inbox.getSnapshot()).messages)).toStrictEqual(
      range('INBOX', 249, 0).filter((subject) => subject !== 'INBOX 20'),
    );
    end();
  });

  it('refuses an offline Mark as Read when a recreated Archive reuses a history row’s UID', async () => {
    expect.hasAssertions();
    const imap = createImap();
    imap.deliver('Archive', { subject: 'Original' });
    fill(imap, 'Archive', 200);
    const first = await opened(imap);
    await first.openFolder('Archive');
    const end = await searched(first, 'Archive');
    const archive = readyView(first.folder('Archive'));
    const original = archive.messages.at(-1);
    assert.ok(original?.subject === 'Original');
    expect(archive.searchOnly).toStrictEqual([original.id]);
    imap.server.failure = 'offline';
    await first.organize(original, { kind: 'read' });
    end();
    first.forget();

    const inbox = createImapInbox(imap.native);
    await inbox.load();
    expect(ready(inbox.getSnapshot()).pending).toBe(1);

    // Change UIDVALIDITY before delivery so the replacement also gets UID 1.
    imap.removeFolder('Archive');
    imap.addFolder('Archive', ['archive']);
    imap.renumber('Archive');
    imap.deliver('Archive', { subject: 'Replacement' });
    fill(imap, 'Archive', 200);
    imap.server.failure = undefined;
    await inbox.load();
    expect(ready(inbox.getSnapshot())).toMatchObject({
      pending: 0,
      notice: { kind: 'rejected', action: { kind: 'read' } },
    });
    await inbox.openFolder('Archive');
    const finish = await searched(inbox, 'Archive');
    await vi.waitFor(() => {
      const rows = readyView(inbox.folder('Archive')).messages;
      expect(rows.filter(({ uid }) => uid === original.uid)).toMatchObject([
        { subject: 'Replacement', unread: true },
      ]);
    });
    expect(imap.server.changes).toStrictEqual([]);
    finish();
  });

  it('discards a late history reply when a recreated Archive reuses the same UID', async () => {
    expect.hasAssertions();
    const imap = createImap();
    const uid = imap.deliver('Archive', { subject: 'Original' });
    fill(imap, 'Archive', 200);
    const inbox = await opened(imap);
    await inbox.openFolder('Archive');
    const archive = () => readyView(inbox.folder('Archive'));
    const [original] = archive().messages;
    assert.ok(original);

    // Capture the old bytes before the refresh removes the segment.
    const read = imap.native.openMailboxSegment;
    const captured = Promise.withResolvers<unknown>();
    const resume = Promise.withResolvers<undefined>();
    vi.spyOn(imap.native, 'openMailboxSegment').mockImplementationOnce(
      async (scope, name) => {
        const reply = await read(scope, name);
        captured.resolve(reply);
        await resume.promise;
        return reply;
      },
    );
    const pending = searched(inbox, 'Archive');
    await expect(captured.promise).resolves.toMatchObject({
      document: expect.stringContaining('Original'),
    });

    imap.removeFolder('Archive');
    imap.addFolder('Archive', ['archive']);
    imap.renumber('Archive');
    const reused = imap.deliver('Archive', { subject: 'Replacement' });
    assert.equal(reused, uid);
    fill(imap, 'Archive', 200);
    await inbox.openFolder('Archive');
    const recent = archive().messages;
    assert.equal(recent.length, 200);
    assert.notEqual(recent[0]?.uidValidity, original.uidValidity);
    await inbox.load();
    const replacement = await vi.waitFor(() => {
      const row = archive().messages.at(-1);
      assert.ok(row?.subject === 'Replacement');
      return row;
    });
    expect(replacement).toMatchObject({
      uid,
      uidValidity: recent[0]?.uidValidity,
    });

    const reads = imap.server.reads.length;
    resume.resolve(undefined);
    const end = await pending;
    expect(archive()).toMatchObject({
      messages: [...recent, replacement],
      searchOnly: [replacement.id],
    });
    end();
    expect(archive().messages).toStrictEqual(recent);
    expect(imap.server.reads).toHaveLength(reads);
  });

  it('waits for the Archive cache to match the new UIDVALIDITY before reading history', async () => {
    expect.hasAssertions();
    const imap = createImap();
    fill(imap, 'INBOX', 10);
    fill(imap, 'Archive', 501);
    const first = await opened(imap);
    await first.openFolder('Archive');
    await vi.waitFor(() => {
      expect(ready(first.getSnapshot()).history?.complete).toBe(true);
    });
    // Hold the first segment open while backfill replaces both segments. Only the Inbox
    // synchronizes on relaunch, so the cached Archive keeps its old identity.
    const inbox = createImapInbox(imap.native);
    await inbox.showSaved();
    const read = imap.native.openMailboxSegment;
    const started = Promise.withResolvers<undefined>();
    const resume = Promise.withResolvers<undefined>();
    const segments = vi
      .spyOn(imap.native, 'openMailboxSegment')
      .mockImplementationOnce(async (scope, name) => {
        const segment = await read(scope, name);
        started.resolve(undefined);
        await resume.promise;
        return segment;
      });
    const searching = searched(inbox, 'Archive');
    await started.promise;
    segments.mockClear();
    imap.renumber('Archive');
    const reads = imap.server.reads.length;
    await inbox.load();
    await vi.waitFor(() => {
      expect(imap.server.reads.slice(reads)).toContain('history Archive next');
      expect(ready(inbox.getSnapshot()).history?.complete).toBe(true);
    });
    resume.resolve(undefined);
    const end = await searching;
    const before = imap.server.reads.length;
    await inbox.showOlder('Archive', 10);
    await inbox.showOlder('Archive', Infinity);
    const view = readyView(inbox.folder('Archive'));
    expect(view.messages).toHaveLength(200);
    expect(view.searchOnly).toBeUndefined();
    expect(segments).not.toHaveBeenCalled();
    expect(imap.server.reads).toHaveLength(before);

    await inbox.openFolder('Archive');
    await vi.waitFor(() => {
      expect(readyView(inbox.folder('Archive')).searchOnly).toHaveLength(301);
    });
    end();
  });

  it('lists no history of a folder once its cache is evicted', async () => {
    expect.hasAssertions();
    const imap = createImap();
    fill(imap, 'INBOX', 10);
    fill(imap, 'Archive', 300);
    const others = Array.from({ length: 8 }, (_, index) => `Folder ${index}`);
    for (const name of others) {
      imap.addFolder(name);
      imap.deliver(name, { subject: `In ${name}` });
    }
    const inbox = await opened(imap);
    await inbox.openFolder('Archive');
    let end = await searched(inbox, 'Archive');
    const id = readyView(inbox.folder('Archive')).messages.at(-1)?.id;
    end();
    // Opening other folders evicts the Archive cache; its history stays downloaded.
    for (const name of others) {
      await inbox.openFolder(name);
    }
    expect(imap.cache.document).not.toContain('"name":"Archive","cache"');

    const segments = vi.spyOn(imap.native, 'openMailboxSegment');
    end = await searched(inbox, 'Archive');
    // The evicted view keeps the rows it showed, without the history.
    expect(readyView(inbox.folder('Archive')).searchOnly).toBeUndefined();
    expect(inbox.message(String(id))).toBeUndefined();
    expect(segments).not.toHaveBeenCalled();

    await inbox.openFolder('Archive');
    await vi.waitFor(() => {
      expect(inbox.message(String(id))?.subject).toBe('Archive 0');
    });
    end();
  });

  it('records both removals when the first history segment repeats one removed UID', async () => {
    expect.hasAssertions();
    const imap = createImap();
    fill(imap, 'INBOX', 202);
    // Put the two newest messages in separate segments.
    const history = imap.native.imapHistory;
    vi.spyOn(imap.native, 'imapHistory').mockImplementationOnce(
      (scope, request) => history(scope, { ...request, limit: 1 }),
    );
    const inbox = await opened(imap);
    const newest = inboxRow(inbox, 'INBOX 201');
    imap.expunge('INBOX', newest.uid);
    imap.expunge('INBOX', inboxRow(inbox, 'INBOX 200').uid);
    vi.spyOn(imap.native, 'openMailboxSegment').mockResolvedValueOnce({
      document: JSON.stringify([newest, newest]),
    });
    await inbox.load();
    expect(subjects(ready(inbox.getSnapshot()).messages)).toStrictEqual(
      range('INBOX', 199, 2),
    );

    const reads = imap.server.reads.length;
    const end = await searched(inbox, 'INBOX');
    expect(subjects(ready(inbox.getSnapshot()).messages)).toStrictEqual(
      range('INBOX', 199, 0),
    );
    expect(imap.server.reads).toHaveLength(reads);
    end();
  });

  it('keeps older search results out of ordinary lists when the searched folder becomes Trash', async () => {
    expect.hasAssertions();
    const imap = createImap();
    imap.addFolder('Junk', ['junk']);
    imap.addFolder('Bin');
    imap.addFolder('Projects');
    fill(imap, 'Bin', 1);
    fill(imap, 'Projects', 201);
    const inbox = await opened(imap);
    inbox.choose({ trash: 'Bin' });
    await inbox.openFolder('Bin');
    await inbox.openFolder('Projects');
    const reads = imap.server.reads.length;
    const mailboxes = singleMailbox(inbox, 'imap');
    const listed = (role: 'ALL_MAIL' | 'TRASH') => {
      const { entries } = unifiedMailbox(mailboxes.getSnapshot(), role);
      return {
        available: entries.map(({ message }) => message.subject),
        ordinary: withoutSearchOnly(entries, () => 'INBOX', false).map(
          ({ message }) => message.subject,
        ),
      };
    };
    const lists = () => ({
      allMail: listed('ALL_MAIL'),
      trash: listed('TRASH'),
    });
    const cached = range('Projects', 200, 1);
    const recent = { available: cached, ordinary: cached };
    const projects = { available: [...cached, 'Projects 0'], ordinary: cached };
    const bin = { available: ['Bin 0'], ordinary: ['Bin 0'] };
    expect(lists()).toStrictEqual({ allMail: recent, trash: bin });
    const end = await searched(inbox, 'Projects');
    expect(lists()).toStrictEqual({ allMail: projects, trash: bin });

    inbox.choose({ trash: 'Projects' });
    expect(lists()).toStrictEqual({ allMail: bin, trash: projects });
    end();
    expect(lists()).toStrictEqual({ allMail: bin, trash: recent });
    expect(imap.server.reads).toHaveLength(reads);
  });

  it('keeps Mark as Read on a cached row in its downloaded row once newer mail evicts it', async () => {
    expect.hasAssertions();
    const imap = createImap();
    fill(imap, 'INBOX', 250);
    const inbox = await opened(imap);
    await inbox.organize(inboxRow(inbox, 'INBOX 240'), { kind: 'read' });
    await vi.waitFor(() => {
      expect(ready(inbox.getSnapshot()).pending).toBe(0);
    });
    for (let index = 0; index < 200; index += 1) {
      imap.deliver('INBOX', { subject: `Newer ${index}` });
    }
    await inbox.load();
    expect(subjects(ready(inbox.getSnapshot()).messages)).not.toContain(
      'INBOX 240',
    );

    const end = await searched(inbox, 'INBOX');
    expect(inboxRow(inbox, 'INBOX 240').unread).toBe(false);
    end();
  });

  it('keeps a history row an open reader shows after its search ends, settled, until the reader closes', async () => {
    expect.hasAssertions();
    const imap = createImap();
    fill(imap, 'INBOX', 250);
    const inbox = await opened(imap);
    const end = await searched(inbox, 'INBOX');
    const row = inboxRow(inbox, 'INBOX 10');
    const { id } = row;
    const close = inbox.retainMessage(id, Symbol('reader'));

    end();
    expect(inbox.message(id)?.subject).toBe('INBOX 10');
    await inbox.organize(row, { kind: 'read' });
    await vi.waitFor(() => {
      expect(ready(inbox.getSnapshot()).pending).toBe(0);
    });
    expect(inbox.message(id)?.unread).toBe(false);
    close();
    expect(inbox.message(id)).toBeUndefined();
  });

  it('keeps a row settled while the search reads another segment in the history it lists', async () => {
    expect.hasAssertions();
    const imap = createImap();
    fill(imap, 'INBOX', 800);
    const inbox = await opened(imap);
    const read = imap.native.openMailboxSegment;
    const started = Promise.withResolvers<undefined>();
    const resume = Promise.withResolvers<undefined>();
    // The older segment fails once, and its retry waits while Mark as Read settles.
    vi.spyOn(imap.native, 'openMailboxSegment')
      .mockImplementationOnce(read)
      .mockRejectedValueOnce(new Error('Synthetic damaged segment'))
      .mockImplementationOnce(async (scope, name) => {
        started.resolve(undefined);
        await resume.promise;
        return read(scope, name);
      });
    const end = await searched(inbox, 'INBOX');
    const retried = inbox.showOlder('INBOX', Infinity);
    await started.promise;
    await inbox.organize(inboxRow(inbox, 'INBOX 400'), { kind: 'read' });
    await vi.waitFor(() => {
      expect(ready(inbox.getSnapshot()).pending).toBe(0);
    });

    const lengths: number[] = [];
    const unsubscribe = inbox.subscribe(() => {
      lengths.push(ready(inbox.getSnapshot()).messages.length);
    });
    resume.resolve(undefined);
    await retried;
    unsubscribe();
    // Never published without the segment the change rewrote.
    expect(new Set(lengths)).toStrictEqual(new Set([800]));
    expect(inboxRow(inbox, 'INBOX 400').unread).toBe(false);
    end();
  });

  it('keeps a body opened from a history row, which reopens offline after a synchronization and relaunch', async () => {
    expect.hasAssertions();
    const imap = createImap();
    fill(imap, 'INBOX', 250);
    const inbox = await opened(imap);
    let end = await searched(inbox, 'INBOX');
    const { id } = inboxRow(inbox, 'INBOX 10');
    const close = inbox.retainMessage(id, Symbol('reader'));
    await inbox.readMessage(id);
    close();
    end();
    // A folder synchronization prunes the bodies no cached folder lists.
    await inbox.load();
    expect(imap.bodies.has(id)).toBe(true);

    imap.server.failure = 'offline';
    const relaunched = createImapInbox(imap.native);
    await relaunched.load();
    end = await searched(relaunched, 'INBOX');
    await expect(relaunched.savedBodies([id])).resolves.toStrictEqual(
      new Set([id]),
    );
    const reader = Symbol('offline reader');
    relaunched.retainMessage(id, reader);
    const reads = imap.server.reads.length;
    await relaunched.readMessage(id);
    expect(relaunched.messageBody(id, reader)?.kind).toBe('ready');
    expect(imap.server.reads).toHaveLength(reads);
    end();
  });

  it('keeps a body saved while its message was listed once it reopens from history', async () => {
    expect.hasAssertions();
    const imap = createImap();
    fill(imap, 'INBOX', 250);
    const inbox = await opened(imap);
    const { id } = inboxRow(inbox, 'INBOX 240');
    const close = inbox.retainMessage(id, Symbol('reader'));
    await inbox.readMessage(id);
    close();
    // Newer mail evicts the message from the cache, and that synchronization's prune is skipped.
    for (let index = 0; index < 200; index += 1) {
      imap.deliver('INBOX', { subject: `Newer ${index}` });
    }
    vi.spyOn(imap.native, 'retainMessageBodies').mockResolvedValueOnce(null);
    await inbox.load();

    const end = await searched(inbox, 'INBOX');
    const reader = Symbol('history reader');
    const reopen = inbox.retainMessage(id, reader);
    const reads = imap.server.reads.length;
    await inbox.readMessage(id);
    expect(inbox.messageBody(id, reader)?.kind).toBe('ready');
    // The 200 arrivals can still be downloading in the background.
    expect(
      imap.server.reads
        .slice(reads)
        .filter((read) => !read.startsWith('history ')),
    ).toStrictEqual([]);
    reopen();
    end();
    await inbox.load();
    expect(imap.bodies.has(id)).toBe(true);
  });

  it('lets a kept history body go once its message leaves the folder’s history', async () => {
    expect.hasAssertions();
    const imap = createImap();
    fill(imap, 'INBOX', 250);
    const inbox = await opened(imap);
    const end = await searched(inbox, 'INBOX');
    const archived = inboxRow(inbox, 'INBOX 10');
    const expunged = inboxRow(inbox, 'INBOX 20');
    for (const { id } of [archived, expunged]) {
      inbox.retainMessage(id, Symbol(id));
      await inbox.readMessage(id);
      expect(imap.bodies.has(id)).toBe(true);
    }
    await inbox.organize(archived, { kind: 'archive', destination: 'Archive' });
    await vi.waitFor(() => {
      expect(ready(inbox.getSnapshot()).pending).toBe(0);
    });
    // The move's answer takes the body out of the history's record at once.
    expect(imap.cache.document).not.toContain(archived.id);
    expect(imap.cache.document).toContain(expunged.id);
    end();
    // The second leaves the server; an expunge check of its downloaded segment drops it.
    imap.expunge('INBOX', expunged.uid);
    imap.deliver('INBOX', { subject: 'Newer' });
    await inbox.load();
    await vi.waitFor(
      () => {
        expect(imap.cache.document).not.toContain(expunged.id);
      },
      { timeout: 30_000 },
    );
    await inbox.load();
    expect(imap.bodies.has(archived.id)).toBe(false);
    expect(imap.bodies.has(expunged.id)).toBe(false);
  });

  it('drops the body and keeps a moved row out of search when its segment becomes readable again', async () => {
    expect.hasAssertions();
    const imap = createImap();
    fill(imap, 'INBOX', 250);
    const inbox = await opened(imap);
    const end = await searched(inbox, 'INBOX');
    const row = inboxRow(inbox, 'INBOX 10');
    inbox.retainMessage(row.id, Symbol('reader'));
    await inbox.readMessage(row.id);
    end();
    expect(imap.cache.document).toContain(row.id);
    const segments = vi
      .spyOn(imap.native, 'openMailboxSegment')
      .mockRejectedValue(new Error('Synthetic damaged segment'));

    await inbox.organize(row, { kind: 'archive', destination: 'Archive' });
    await vi.waitFor(() => {
      expect(ready(inbox.getSnapshot()).pending).toBe(0);
    });
    expect(imap.cache.document).not.toContain(row.id);

    segments.mockRestore();
    const reads = imap.server.reads.length;
    await searched(inbox, 'INBOX');
    expect(subjects(ready(inbox.getSnapshot()).messages)).toStrictEqual(
      range('INBOX', 249, 0).filter((subject) => subject !== row.subject),
    );
    expect(imap.server.reads).toHaveLength(reads);
  });

  it('keeps a body whose download ends after its search, which marked it read', async () => {
    expect.hasAssertions();
    const imap = createImap();
    fill(imap, 'INBOX', 250);
    const inbox = await opened(imap);
    const end = await searched(inbox, 'INBOX');
    const row = inboxRow(inbox, 'INBOX 10');
    const { started, resume } = holdDownload(imap);
    const reader = Symbol('reader');
    inbox.retainMessage(row.id, reader);
    const reading = inbox.readMessage(row.id);
    await started;
    end();
    // Marking it read rewrites the segment that holds it.
    await inbox.readOpened(row);
    await vi.waitFor(() => {
      expect(inbox.message(row.id)?.unread).toBe(false);
      expect(ready(inbox.getSnapshot()).pending).toBe(0);
    });
    resume();
    await reading;

    expect(inbox.messageBody(row.id, reader)?.kind).toBe('ready');
    await inbox.load();
    expect(imap.bodies.has(row.id)).toBe(true);
  });

  it('keeps a body whose download ends after an expunge check rewrote its segment', async () => {
    expect.hasAssertions();
    const imap = createImap();
    fill(imap, 'INBOX', 250);
    const inbox = await opened(imap);
    const end = await searched(inbox, 'INBOX');
    const { id } = inboxRow(inbox, 'INBOX 10');
    const neighbor = inboxRow(inbox, 'INBOX 20');
    const { started, resume } = holdDownload(imap);
    const { checking, release } = holdChecks(imap);
    inbox.retainMessage(id, Symbol('reader'));
    end();
    imap.expunge('INBOX', neighbor.uid);
    imap.deliver('INBOX', { subject: 'Newer' });
    await inbox.load();
    await checking;
    const reading = inbox.readMessage(id);
    await started;
    resume();
    release();
    await reading;

    await inbox.load();
    expect([...imap.segments.values()].join('\n')).not.toContain(neighbor.id);
    expect(imap.bodies.has(id)).toBe(true);
  });

  it('keeps a body whose download ends while its search rereads the segment an expunge check rewrote', async () => {
    expect.hasAssertions();
    const imap = createImap();
    fill(imap, 'INBOX', 250);
    const inbox = await opened(imap);
    const end = await searched(inbox, 'INBOX');
    const { id } = inboxRow(inbox, 'INBOX 10');
    const neighbor = inboxRow(inbox, 'INBOX 20');
    const { started, resume } = holdDownload(imap);
    const { checking, release } = holdChecks(imap);
    inbox.retainMessage(id, Symbol('reader'));
    imap.expunge('INBOX', neighbor.uid);
    imap.deliver('INBOX', { subject: 'Newer' });
    await inbox.load();
    await checking;
    const reading = inbox.readMessage(id);
    await started;
    const reread = holdNewSegments(imap);
    release();
    await vi.waitFor(() => {
      expect([...imap.segments.values()].join('\n')).not.toContain(neighbor.id);
    });
    resume();
    await reading;
    reread();

    expect(imap.bodies.has(id)).toBe(true);
    end();
  });

  it('keeps a body whose download ends after its folder’s cache was evicted during the search', async () => {
    expect.hasAssertions();
    const imap = createImap();
    fill(imap, 'INBOX', 10);
    fill(imap, 'Archive', 300);
    const others = Array.from({ length: 8 }, (_, index) => `Folder ${index}`);
    for (const name of others) {
      imap.addFolder(name);
      imap.deliver(name, { subject: `In ${name}` });
    }
    const inbox = await opened(imap);
    await inbox.openFolder('Archive');
    const end = await searched(inbox, 'Archive');
    const id = String(readyView(inbox.folder('Archive')).messages.at(-1)?.id);
    const { started, resume } = holdDownload(imap);
    inbox.retainMessage(id, Symbol('reader'));
    const reading = inbox.readMessage(id);
    await started;
    // Opening other folders evicts the Archive cache; its history stays downloaded.
    for (const name of others) {
      await inbox.openFolder(name);
    }
    resume();
    await reading;
    end();

    await inbox.load();
    expect(imap.cache.document).not.toContain('"name":"Archive","cache"');
    expect(imap.bodies.has(id)).toBe(true);
  });

  it('keeps no body for a row an expunge check dropped while its download waited to be kept', async () => {
    expect.hasAssertions();
    const imap = createImap();
    fill(imap, 'INBOX', 250);
    const inbox = await opened(imap);
    const end = await searched(inbox, 'INBOX');
    const row = inboxRow(inbox, 'INBOX 20');
    // Downloaded before the message leaves the server.
    const source = await imap.native.imapMessage(
      { address: '', generation: '' },
      { folder: row.folder, uidValidity: row.uidValidity, uid: row.uid },
    );
    vi.spyOn(imap.native, 'imapMessage').mockResolvedValueOnce(source);
    // The expunge check holds the connection while the download completes.
    const { checking, release } = holdChecks(imap);
    inbox.retainMessage(row.id, Symbol('reader'));
    end();
    imap.expunge('INBOX', row.uid);
    imap.deliver('INBOX', { subject: 'Newer' });
    await inbox.load();
    await checking;

    const reading = inbox.readMessage(row.id);
    release();
    await reading;
    await inbox.load();
    expect(imap.cache.document).not.toContain(row.id);
    expect(imap.bodies.has(row.id)).toBe(false);
  });

  it.each([
    { code: 'locked', state: { kind: 'locked' }, removals: 0 },
    { code: 'mailbox-revoked', state: { kind: 'failed' }, removals: 1 },
    {
      code: 'mailbox-invalidated',
      state: { kind: 'ready', status: 'retry' },
      removals: 0,
    },
  ])(
    'propagates $code from a history read',
    async ({ code, state, removals }) => {
      expect.hasAssertions();
      const imap = createImap();
      fill(imap, 'INBOX', 501);
      const removed = vi.fn<() => void>();
      const inbox = await opened(imap, removed);
      const recent = inboxRow(inbox, 'INBOX 500');
      const read = vi
        .spyOn(imap.native, 'openMailboxSegment')
        .mockRejectedValueOnce({ code });

      await searched(inbox, 'INBOX');

      expect(inbox.getSnapshot()).toMatchObject(state);
      expect({
        reads: read.mock.calls.length,
        visible: inbox.message(recent.id) !== undefined,
        removals: removed.mock.calls.length,
      }).toStrictEqual({ reads: 1, visible: state.kind === 'ready', removals });
    },
  );

  it.each([
    { kind: 'search', request: (inbox: Inbox) => searched(inbox, 'INBOX') },
    { kind: 'page', request: (inbox: Inbox) => inbox.showOlder('INBOX', 1) },
  ])(
    'ignores a late revocation from a history $kind after the mailbox reopens',
    async ({ request }) => {
      expect.hasAssertions();
      const imap = createImap();
      imap.cache.owner = 'same-owner';
      fill(imap, 'INBOX', 201);
      const removed = vi.fn<() => void>();
      const inbox = await opened(imap, removed);
      const started = Promise.withResolvers<undefined>();
      const answer = Promise.withResolvers<unknown>();
      vi.spyOn(imap.native, 'openMailboxSegment').mockImplementationOnce(() => {
        started.resolve(undefined);
        return answer.promise;
      });
      const pending = request(inbox);
      await started.promise;
      imap.cache.generation = 'generation-2';
      await inbox.load();
      answer.reject({ code: 'mailbox-revoked' });
      await pending;

      expect(ready(inbox.getSnapshot()).status).toBe('current');
      expect(removed).not.toHaveBeenCalled();
    },
  );

  it('stops pending and queued history reads when the last search closes, even if another starts', async () => {
    expect.hasAssertions();
    const imap = createImap();
    fill(imap, 'INBOX', 501);
    const inbox = await opened(imap);
    const reads = imap.server.reads.length;
    const { segments, started, resume } = holdNextSegment(imap);
    const end = inbox.searchHistory('INBOX');
    const pending = inbox.showOlder('INBOX', Infinity);
    await started.promise;
    const queued = inbox.showOlder('INBOX', Infinity);
    end();
    const replacement = inbox.searchHistory('INBOX');
    resume.resolve(undefined);
    await Promise.all([pending, queued]);

    const recent = ready(inbox.getSnapshot());
    expect({
      reads: segments.mock.calls.length,
      listed: recent.messages.length,
      searchOnly: recent.searchOnly,
    }).toStrictEqual({ reads: 1, listed: 200, searchOnly: undefined });

    const other = inbox.searchHistory('INBOX');
    const fresh = inbox.showOlder('INBOX', Infinity);
    replacement();
    await fresh;
    const state = ready(inbox.getSnapshot());
    expect(subjects(state.messages)).toStrictEqual(range('INBOX', 500, 0));
    expect(state.searchOnly).toHaveLength(301);
    other();
    expect(ready(inbox.getSnapshot()).messages).toHaveLength(200);
    expect(imap.server.reads).toHaveLength(reads);
  });

  it('searches past an unavailable segment and recovers it locally on retry', async () => {
    expect.hasAssertions();
    const imap = createImap();
    fill(imap, 'INBOX', 1300);
    const inbox = await opened(imap);
    const reads = imap.server.reads.length;
    // The Apple bridge reports a damaged segment as unavailable. Fail the middle of three.
    const read = imap.native.openMailboxSegment;
    vi.spyOn(imap.native, 'openMailboxSegment')
      .mockImplementationOnce(read)
      .mockRejectedValueOnce({ code: 'unavailable' });

    const end = await searched(inbox, 'INBOX');

    const state = ready(inbox.getSnapshot());
    expect(subjects(state.messages)).toStrictEqual([
      ...range('INBOX', 1299, 800),
      ...range('INBOX', 299, 0),
    ]);
    expect(state.searchOnly).toHaveLength(600);

    await inbox.showOlder('INBOX', Infinity);
    expect(subjects(ready(inbox.getSnapshot()).messages)).toStrictEqual(
      range('INBOX', 1299, 0),
    );
    end();
    expect(subjects(ready(inbox.getSnapshot()).messages)).toStrictEqual(
      range('INBOX', 1299, 1100),
    );
    expect(imap.server.reads).toHaveLength(reads);
  });
});

describe('paging through downloaded IMAP history', () => {
  it('restores just the selected row when a cache refresh interrupts the lookup', async () => {
    expect.hasAssertions();
    const imap = createImap();
    fill(imap, 'INBOX', 205);
    const first = await opened(imap);
    await first.showOlder('INBOX');
    const { id } = inboxRow(first, 'INBOX 0');
    first.forget();

    const inbox = createImapInbox(imap.native);
    await inbox.showSaved();
    const { started, resume } = holdNextSegment(imap);
    const restoring = inbox.showOlder('INBOX', { id });
    await started.promise;
    imap.server.failure = 'offline';
    await inbox.load();
    resume.resolve(undefined);
    await restoring;
    expect(
      subjects(ready(inbox.getSnapshot()).messages.slice(200)),
    ).toStrictEqual(['INBOX 0']);
  });

  it('keeps a page revealed while refreshing changes from another window', async () => {
    expect.hasAssertions();
    const imap = createImap();
    imap.cache.owner = 'same-owner';
    fill(imap, 'INBOX', 550);
    const inbox = await opened(imap);
    const end = await searched(inbox, 'INBOX');
    await inbox.showOlder('INBOX', 300);
    // Load the saved page without starting a backfill that could invalidate its read.
    const writer = createImapInbox(imap.native);
    await writer.showSaved();
    await writer.showOlder('INBOX', 350);
    for (const subject of ['INBOX 50', 'INBOX 0']) {
      await writer.organize(inboxRow(writer, subject), { kind: 'read' });
    }
    await vi.waitFor(() => {
      expect(ready(writer.getSnapshot()).pending).toBe(0);
    });

    const { started, resume } = holdNextSegment(imap);
    imap.cache.generation = 'generation-2';
    const refresh = inbox.load();
    await started.promise;
    await inbox.showOlder('INBOX', 50);
    end();
    const revealed = ready(inbox.getSnapshot()).messages;
    const { id } = inboxRow(inbox, 'INBOX 0');
    const close = inbox.retainMessage(id);
    const reading = inbox.readMessage(id);
    resume.resolve(undefined);
    await Promise.all([refresh, reading]);
    expect(revealed).toHaveLength(550);
    expect(ready(inbox.getSnapshot()).messages).toHaveLength(550);
    expect(inboxRow(inbox, 'INBOX 0').unread).toBe(false);
    expect(inbox.messageBody(id)?.kind).toBe('ready');
    close();
  });

  it('keeps the page when another window replaces the segment again during refresh', async () => {
    expect.hasAssertions();
    const imap = createImap();
    fill(imap, 'INBOX', 205);
    const inbox = await opened(imap);
    await inbox.showOlder('INBOX', 3);
    const selected = inboxRow(inbox, 'INBOX 4');
    const writer = createImapInbox(imap.native);
    await writer.showSaved();
    await writer.showOlder('INBOX', 3);
    await writer.organize(inboxRow(writer, 'INBOX 4'), { kind: 'read' });
    const { started, resume } = holdNextSegment(imap);
    const refresh = inbox.load();
    await started.promise;
    await writer.organize(inboxRow(writer, 'INBOX 3'), {
      kind: 'archive',
      destination: 'Archive',
    });
    await vi.waitFor(() => {
      expect(ready(writer.getSnapshot()).pending).toBe(0);
    });

    imap.server.failure = 'offline';
    resume.resolve(undefined);
    await refresh;
    const page = () => subjects(ready(inbox.getSnapshot()).messages.slice(200));
    expect(page()).toStrictEqual(['INBOX 4', 'INBOX 2']);
    expect(inbox.message(selected.id)?.unread).toBe(false);
    await inbox.showOlder('INBOX', 1);
    expect(page()).toStrictEqual(['INBOX 4', 'INBOX 2', 'INBOX 1']);
  });

  it('starts with the newest arrivals outside the cache across download passes', async () => {
    expect.hasAssertions();
    const imap = createImap();
    fill(imap, 'INBOX', 250);
    const inbox = await opened(imap);
    fill(imap, 'INBOX', 220);
    await inbox.load();
    await vi.waitFor(() => {
      expect(ready(inbox.getSnapshot()).history?.downloaded).toBe(470);
    });

    const segments = vi.spyOn(imap.native, 'openMailboxSegment');
    await inbox.showOlder('INBOX', 3);
    expect({
      segments: segments.mock.calls.length,
      uids: ready(inbox.getSnapshot())
        .messages.slice(200)
        .map(({ uid }) => uid),
    }).toStrictEqual({ segments: 1, uids: [270, 269, 268] });
  });

  it('fills a page past a message waiting to move offline', async () => {
    expect.hasAssertions();
    const imap = createImap();
    fill(imap, 'INBOX', 205);
    const inbox = await opened(imap);
    const end = await searched(inbox, 'INBOX');
    imap.server.failure = 'offline';
    await inbox.organize(inboxRow(inbox, 'INBOX 4'), {
      kind: 'archive',
      destination: 'Archive',
    });
    end();
    await inbox.showOlder('INBOX', 1);
    expect(
      subjects(ready(inbox.getSnapshot()).messages.slice(200)),
    ).toStrictEqual(['INBOX 3']);
  });

  it('reveals only the requested pages and keeps them when a saved search ends', async () => {
    expect.hasAssertions();
    const imap = createImap();
    fill(imap, 'Archive', 503);
    const inbox = await opened(imap);
    await inbox.openFolder('Archive');
    const archive = () => readyView(inbox.folder('Archive'));
    const reads = imap.server.reads.length;
    const segments = vi.spyOn(imap.native, 'openMailboxSegment');

    await inbox.showOlder('Archive', 25);
    expect({
      segments: segments.mock.calls.length,
      subjects: subjects(archive().messages),
    }).toStrictEqual({ segments: 1, subjects: range('Archive', 502, 278) });
    const end = await searched(inbox, 'Archive');
    await inbox.showOlder('Archive', 275);
    const during = archive();
    expect(
      subjects(
        during.messages.filter(({ id }) => during.searchOnly?.includes(id)),
      ),
    ).toStrictEqual(range('Archive', 2, 0));
    end();
    expect(subjects(archive().messages)).toStrictEqual(
      range('Archive', 502, 3),
    );
    await inbox.showOlder('Archive', 25);
    expect({
      subjects: subjects(archive().messages),
      searchOnly: archive().searchOnly,
      reads: imap.server.reads.length,
    }).toStrictEqual({
      subjects: range('Archive', 502, 0),
      searchOnly: undefined,
      reads,
    });
  });

  it('retries a failed Inbox page without losing recent messages', async () => {
    expect.hasAssertions();
    const imap = createImap();
    fill(imap, 'INBOX', 205);
    const inbox = await opened(imap);
    const recent = ready(inbox.getSnapshot()).messages;
    vi.spyOn(imap.native, 'openMailboxSegment')
      .mockResolvedValueOnce({ document: null })
      .mockResolvedValueOnce({ document: null });
    await inbox.showOlder('INBOX', 3);
    expect(ready(inbox.getSnapshot()).messages).toStrictEqual(recent);
    const end = await searched(inbox, 'INBOX');
    await inbox.showOlder('INBOX', 3);
    end();
    expect(subjects(ready(inbox.getSnapshot()).messages)).toStrictEqual(
      range('INBOX', 204, 2),
    );
  });
});
