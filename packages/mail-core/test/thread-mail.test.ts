import assert from 'node:assert/strict';

import type { GmailInboxState } from '@private-email/mail-core/inbox-store';

import {
  gmailAction,
  restoreAfter,
} from '@private-email/mail-core/gmail-actions';
import { createImapInbox } from '@private-email/mail-core/imap-inbox';
import { createInboxStore } from '@private-email/mail-core/inbox-store';
import { createSyntheticGmail } from '@private-email/mail-core/testing/gmail-mailbox';
import { createSyntheticGraph } from '@private-email/mail-core/testing/graph-mailbox';
import { createSyntheticImap } from '@private-email/mail-core/testing/imap-mailbox';

type Gmail = ReturnType<typeof createSyntheticGmail>;
type Inbox = ReturnType<typeof createInboxStore>;
type Answer = Awaited<ReturnType<Inbox['savedThreadMail']>>;

const day = (index: number) => Date.UTC(2026, 8, index);
const failed = { kind: 'failed' };

// The IDs an answer lists, newest first.
const ids = (
  answer: Answer | Awaited<ReturnType<ImapInbox['savedThreadMail']>>,
) => (answer?.kind === 'read' ? answer.messages.map(({ id }) => id) : answer);

const createInbox = (
  native: Parameters<typeof createInboxStore>[0],
  provider?: 'microsoft-graph',
) => {
  const inbox = createInboxStore(
    native,
    provider === undefined ? {} : { provider },
  );
  onTestFinished(() => inbox.forget());
  return inbox;
};
const historyOf = (state: GmailInboxState) =>
  state.kind === 'ready' ? state.history : undefined;
// The IDs the shown Inbox lists.
const inboxIds = (state: GmailInboxState) =>
  state.kind === 'ready' ? state.messages.map(({ id }) => id) : undefined;
// The row a shown view lists for `id`.
const rowOf = (state: GmailInboxState, label: string, id: string) =>
  state.kind === 'ready'
    ? state.views
        ?.find((view) => view.label === label)
        ?.messages.find((message) => message.id === id)
    : undefined;
// The IDs a shown view lists.
const viewOf = (state: GmailInboxState, label: string) =>
  state.kind === 'ready'
    ? state.views
        ?.find((view) => view.label === label)
        ?.messages.map(({ id }) => id)
    : undefined;
// The rows the history's segments hold.
const historyRows = (inbox: Inbox) =>
  historyOf(inbox.getSnapshot())?.downloaded ?? 0;
const synchronized = async (inbox: Inbox) => {
  await inbox.load();
  await vi.waitFor(
    () => {
      expect(historyOf(inbox.getSnapshot())?.complete).toBe(true);
    },
    { timeout: 60_000 },
  );
  return inbox;
};

// A message in `thread`, archived so only the history keeps it once newer mail fills the Inbox.
const filed = (gmail: Gmail, at: number, thread: string) => {
  const id = gmail.deliver({ at, thread });
  gmail.archive(id);
  return id;
};
const filler = (gmail: Gmail, count: number) =>
  Array.from({ length: count }, (_, index) =>
    gmail.deliver({ at: day(10) + index * 1000 }),
  );

describe('the saved Gmail mail of some Threads', () => {
  it('lists every saved message of the Threads, revealed or not, and asks Gmail nothing', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail();
    const first = filed(gmail, day(1), 'pinned');
    const second = gmail.deliver({ at: day(2), thread: 'pinned' });
    gmail.setLabel(
      gmail.deliver({ at: day(3), thread: 'pinned' }),
      'DRAFT',
      true,
    );
    const other = filed(gmail, day(4), 'other');
    const lone = filed(gmail, day(5), 'lone');
    filler(gmail, 250);
    const inbox = await synchronized(createInbox(gmail.native));
    const requests = gmail.requests.length;
    const answers = [
      ids(await inbox.savedThreadMail(['pinned', 'lone'])),
      ids(await inbox.savedThreadMail(['missing'])),
    ];
    expect(gmail.requests).toHaveLength(requests);
    expect(answers).toStrictEqual([[lone, second, first], []]);
    expect(answers.flat()).not.toContain(other);
  });

  it('answers with messages its actions apply to, listed or only saved', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail();
    const archived = gmail.deliver({
      at: day(1),
      thread: 'pinned',
      unread: true,
    });
    gmail.archive(archived);
    const listed = gmail.deliver({
      at: day(2),
      thread: 'pinned',
      unread: true,
    });
    const inbox = await synchronized(createInbox(gmail.native));
    const answer = await inbox.savedThreadMail(['pinned']);
    assert.ok(answer?.kind === 'read');
    for (const message of answer.messages) {
      await inbox.organize(message, gmailAction.read);
    }
    expect(gmail.modifies.map(({ id, remove }) => [id, remove])).toStrictEqual([
      [listed, ['UNREAD']],
      [archived, ['UNREAD']],
    ]);
  });

  it('answers with the changes still waiting for Gmail', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail();
    const archived = gmail.deliver({
      at: day(1),
      thread: 'pinned',
      unread: true,
    });
    gmail.archive(archived);
    gmail.deliver({ at: day(2), thread: 'pinned', unread: true });
    const inbox = await synchronized(createInbox(gmail.native));
    const before = await inbox.savedThreadMail(['pinned']);
    assert.ok(before?.kind === 'read');
    for (const message of before.messages) {
      gmail.failModify({ code: 'unavailable' });
      await inbox.organize(message, gmailAction.read);
    }
    const answer = await inbox.savedThreadMail(['pinned']);
    assert.ok(answer?.kind === 'read');
    expect(answer.messages.map(({ unread }) => unread)).toStrictEqual([
      false,
      false,
    ]);
  });

  it('leaves out a message Gmail removed, and reads what was saved offline', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail();
    const first = filed(gmail, day(1), 'pinned');
    const second = filed(gmail, day(2), 'pinned');
    filler(gmail, 250);
    const inbox = await synchronized(createInbox(gmail.native));
    gmail.remove(second);
    await inbox.load();
    const answers = [ids(await inbox.savedThreadMail(['pinned']))];
    inbox.forget();
    gmail.fail(...Array.from({ length: 9 }, () => ({ code: 'offline' })));
    const relaunched = createInbox(gmail.native);
    await relaunched.load();
    answers.push(ids(await relaunched.savedThreadMail(['pinned'])));
    expect(answers).toStrictEqual([[first], [first]]);
  });

  it('fails when the saved mail cannot be read, and answers nothing once forgotten', async () => {
    expect.hasAssertions();
    const logged = vi.spyOn(console, 'error').mockReturnValue(undefined);
    onTestFinished(() => {
      logged.mockRestore();
    });
    const gmail = createSyntheticGmail();
    filed(gmail, day(1), 'pinned');
    filler(gmail, 250);
    let openSegment = gmail.native.openMailboxSegment;
    const inbox = await synchronized(
      createInbox({
        ...gmail.native,
        openMailboxSegment: (owner, name) => openSegment(owner, name),
      }),
    );
    openSegment = () =>
      Promise.reject(
        Object.assign(new Error('pinned'), { code: 'unavailable' }),
      );
    const answers = [await inbox.savedThreadMail(['pinned'])];
    inbox.forget();
    answers.push(await inbox.savedThreadMail(['pinned']));
    expect(answers).toStrictEqual([failed, undefined]);
    const lines = JSON.stringify(logged.mock.calls);
    expect(lines).toContain('Thread mail could not be looked up');
    expect(lines).not.toContain('pinned');
  });
});

type Native = Parameters<typeof createInboxStore>[0];

// Graph answers the first request for `path` after `refuse()` with a 503.
const refusingOnce = (native: Native, path: string) => {
  let armed = false;
  return {
    refuse: () => {
      armed = true;
    },
    native: {
      ...native,
      graphRequest: (url, owner) => {
        const refused = armed && url.includes(path);
        armed &&= !refused;
        return refused
          ? Promise.resolve({ status: 503, body: '{}' })
          : native.graphRequest(url, owner);
      },
    } satisfies Native,
  };
};

// Runs `act` before the second request for `path` after `arm()`.
const actingBefore = (native: Native, path: string, act: () => void) => {
  let seen: number | undefined = undefined;
  return {
    arm: () => {
      seen = 0;
    },
    native: {
      ...native,
      graphRequest: (url, owner) => {
        seen = seen === undefined || !url.includes(path) ? seen : seen + 1;
        if (seen === 2 && url.includes(path)) {
          act();
        }
        return native.graphRequest(url, owner);
      },
    } satisfies Native,
  };
};

// Graph is asked `isDraft` only by the requests `asks`, as by none before #3556.
const unmarked = (native: Native, asks: (url: string) => boolean): Native => ({
  ...native,
  graphRequest: (url, owner) =>
    native.graphRequest(asks(url) ? url : url.replace(',isDraft', ''), owner),
});

describe('the saved Microsoft mail of some Threads', () => {
  it('keeps an omitted pinned Sent reply until a complete Microsoft Thread read confirms its deletion', async () => {
    expect.hasAssertions();
    const graph = createSyntheticGraph();
    const inbox = await synchronized(
      createInbox(graph.native, 'microsoft-graph'),
    );
    const conversation = 'pinned';
    const refresh = async () => {
      await inbox.readPinnedThread(conversation);
      return ids(await inbox.savedThreadMail([conversation]));
    };
    const original = graph.deliver({ conversation });
    const sent = graph.deliver({ conversation, folder: 'sentitems' });
    await expect(refresh()).resolves.toStrictEqual([sent, original]);

    graph.purge(sent);
    const replies = Array.from({ length: 99 }, () =>
      graph.deliver({ conversation }),
    ).toReversed();
    const beyondLimit = graph.deliver({ conversation });
    await expect(refresh()).resolves.toStrictEqual([
      ...replies,
      sent,
      original,
    ]);

    graph.purge(beyondLimit);
    await expect(refresh()).resolves.toStrictEqual([...replies, original]);
  });

  it('lists a conversation across folders, without drafts or other conversations', async () => {
    expect.hasAssertions();
    const graph = createSyntheticGraph();
    const received = graph.deliver({ at: day(1), conversation: 'pinned' });
    const filedAway = graph.deliver({
      at: day(2),
      conversation: 'pinned',
      folder: 'sentitems',
      recipients: { to: ['maya@example.invalid'] },
    });
    graph.deliver({ at: day(3), conversation: 'pinned', folder: 'drafts' });
    graph.deliver({
      at: day(5),
      conversation: 'pinned',
      folder: 'sentitems',
      isDraft: true,
    });
    graph.deliver({ at: day(4) });
    const inbox = await synchronized(
      createInbox(graph.native, 'microsoft-graph'),
    );
    const requests = graph.requests.length;
    expect(ids(await inbox.savedThreadMail(['pinned']))).toStrictEqual([
      filedAway,
      received,
    ]);
    expect(graph.requests).toHaveLength(requests);
  });

  it('counts no message Graph reports as a draft, in any folder', async () => {
    expect.hasAssertions();
    const graph = createSyntheticGraph();
    const kept = graph.deliver({
      at: day(1),
      conversation: 'pinned',
      folder: 'archive',
    });
    graph.deliver({
      at: day(2),
      conversation: 'pinned',
      folder: 'archive',
      isDraft: true,
    });
    graph.deliver({ at: day(3), conversation: 'pinned', isDraft: true });
    const inbox = await synchronized(
      createInbox(graph.native, 'microsoft-graph'),
    );
    await inbox.openView('ARCHIVE');
    expect(ids(await inbox.savedThreadMail(['pinned']))).toStrictEqual([kept]);
  });

  it('counts no cached row its folder history found gone, and the copy where it moved', async () => {
    expect.hasAssertions();
    const graph = createSyntheticGraph();
    const deleted = graph.deliver({
      at: day(1),
      conversation: 'pinned',
      folder: 'archive',
    });
    const moved = graph.deliver({
      at: day(2),
      conversation: 'pinned',
      folder: 'archive',
    });
    // Archive's next delta read fails once; its history's own read after it does not.
    const archive = refusingOnce(
      graph.native,
      "mailfolders('archive')/messages/delta",
    );
    const inbox = await synchronized(
      createInbox(archive.native, 'microsoft-graph'),
    );
    await inbox.openView('ARCHIVE');
    graph.move(deleted, 'deleteditems');
    graph.move(moved, 'inbox');
    archive.refuse();
    await inbox.load();
    await vi.waitFor(async () => {
      expect(ids(await inbox.savedThreadMail(['pinned']))).toStrictEqual([
        moved,
      ]);
    });
    // The view still shows both until its next read.
    expect(viewOf(inbox.getSnapshot(), 'ARCHIVE')).toStrictEqual([
      moved,
      deleted,
    ]);
  });

  it("answers the folder its history recorded, not a stale view's", async () => {
    expect.hasAssertions();
    const graph = createSyntheticGraph();
    const moved = graph.deliver({
      at: day(1),
      conversation: 'pinned',
      folder: 'archive',
      recipients: { to: ['maya@example.invalid'] },
    });
    const archive = refusingOnce(
      graph.native,
      "mailfolders('archive')/messages/delta",
    );
    const inbox = await synchronized(
      createInbox(archive.native, 'microsoft-graph'),
    );
    await inbox.openView('ARCHIVE');
    graph.move(moved, 'sentitems');
    archive.refuse();
    await inbox.load();
    await vi.waitFor(async () => {
      const answer = await inbox.savedThreadMail(['pinned']);
      assert.ok(answer?.kind === 'read');
      expect(answer.messages.map(({ labels }) => labels)).toStrictEqual([
        ['SENT', 'UNREAD'],
      ]);
    });
    expect(viewOf(inbox.getSnapshot(), 'ARCHIVE')).toStrictEqual([moved]);
  });

  it('counts no cached row whose recorded removal its folder history folded in', async () => {
    expect.hasAssertions();
    const graph = createSyntheticGraph();
    const deleted = graph.deliver({
      at: day(1),
      conversation: 'pinned',
      folder: 'archive',
    });
    const archive = refusingOnce(
      graph.native,
      "mailfolders('archive')/messages/delta",
    );
    const inbox = await synchronized(
      createInbox(archive.native, 'microsoft-graph'),
    );
    await inbox.openView('ARCHIVE');
    const before = historyRows(inbox);
    graph.move(deleted, 'deleteditems');
    // Enough recorded changes that the history folds them, the removal too, into its segments.
    Array.from({ length: 200 }, (_, index) =>
      graph.deliver({ at: day(3) + index * 1000, folder: 'archive' }),
    );
    archive.refuse();
    await inbox.load();
    await vi.waitFor(
      () => {
        expect(historyRows(inbox)).toBe(before + 199);
      },
      { timeout: 60_000 },
    );
    expect(ids(await inbox.savedThreadMail(['pinned']))).toStrictEqual([]);
    expect(viewOf(inbox.getSnapshot(), 'ARCHIVE')).toContain(deleted);
  });

  it('counts no cached row of a folder the mailbox no longer has', async () => {
    expect.hasAssertions();
    const graph = createSyntheticGraph();
    const projects = graph.createFolder('Projects');
    const filed = graph.deliver({
      at: day(1),
      conversation: 'pinned',
      folder: projects,
    });
    // Outlook deletes the folder after its view's read and before its history's.
    const deleting = actingBefore(
      graph.native,
      `mailfolders('${projects}')/messages/delta`,
      () => {
        graph.deleteFolder(projects);
      },
    );
    const inbox = await synchronized(
      createInbox(deleting.native, 'microsoft-graph'),
    );
    await inbox.openView(projects);
    deleting.arm();
    await inbox.load();
    await vi.waitFor(async () => {
      expect(ids(await inbox.savedThreadMail(['pinned']))).toStrictEqual([]);
    });
    expect(viewOf(inbox.getSnapshot(), projects)).toStrictEqual([filed]);
  });

  it('counts a message moved back where its folder history last saw it leave', async () => {
    expect.hasAssertions();
    const graph = createSyntheticGraph();
    const pinned = graph.deliver({ at: day(1), conversation: 'pinned' });
    // The Inbox's next delta read after the move back fails, so its history reads no round.
    const inboxReads = refusingOnce(
      graph.native,
      "mailfolders('inbox')/messages/delta",
    );
    const inbox = await synchronized(
      createInbox(inboxReads.native, 'microsoft-graph'),
    );
    graph.move(pinned, 'deleteditems');
    await inbox.load();
    await vi.waitFor(async () => {
      expect(ids(await inbox.savedThreadMail(['pinned']))).toStrictEqual([]);
    });
    await inbox.openView('TRASH');
    const trashed = rowOf(inbox.getSnapshot(), 'TRASH', pinned);
    expect(trashed).toBeDefined();
    inboxReads.refuse();
    await inbox.organize(trashed!, restoreAfter(gmailAction.trash)!);
    expect(graph.folderOf(pinned)).toBe('inbox');
    expect(inboxIds(inbox.getSnapshot())).toStrictEqual([pinned]);
    expect(ids(await inbox.savedThreadMail(['pinned']))).toStrictEqual([
      pinned,
    ]);
  });

  it('counts no message a confirmed move took out of its folder before that folder reads again', async () => {
    expect.hasAssertions();
    const graph = createSyntheticGraph();
    const pinned = graph.deliver({ at: day(1), conversation: 'pinned' });
    const inboxReads = refusingOnce(
      graph.native,
      "mailfolders('inbox')/messages/delta",
    );
    const inbox = await synchronized(
      createInbox(inboxReads.native, 'microsoft-graph'),
    );
    expect(ids(await inbox.savedThreadMail(['pinned']))).toStrictEqual([
      pinned,
    ]);
    const state = inbox.getSnapshot();
    assert.ok(state.kind === 'ready');
    inboxReads.refuse();
    await inbox.organize(state.messages[0]!, gmailAction.trash);
    expect(graph.folderOf(pinned)).toBe('deleteditems');
    expect(ids(await inbox.savedThreadMail(['pinned']))).toStrictEqual([]);
  });

  it('counts no message an action found Graph no longer has, in any folder', async () => {
    expect.hasAssertions();
    const graph = createSyntheticGraph();
    const pinned = graph.deliver({
      at: day(1),
      conversation: 'pinned',
      folder: 'archive',
    });
    const archive = refusingOnce(
      graph.native,
      "mailfolders('archive')/messages/delta",
    );
    const inbox = await synchronized(
      createInbox(archive.native, 'microsoft-graph'),
    );
    // Moved in Outlook; Archive's history misses the move, so it still holds the message.
    graph.move(pinned, 'inbox');
    archive.refuse();
    await inbox.load();
    await vi.waitFor(() => {
      expect(inboxIds(inbox.getSnapshot())).toStrictEqual([pinned]);
    });
    graph.purge(pinned);
    const state = inbox.getSnapshot();
    assert.ok(state.kind === 'ready');
    await inbox.organize(state.messages[0]!, gmailAction.read);
    expect(inboxIds(inbox.getSnapshot())).toStrictEqual([]);
    expect(ids(await inbox.savedThreadMail(['pinned']))).toStrictEqual([]);
  });

  it('counts no cached row its folder history listed as a draft', async () => {
    expect.hasAssertions();
    const graph = createSyntheticGraph();
    const kept = graph.deliver({
      at: day(1),
      conversation: 'pinned',
      folder: 'archive',
    });
    graph.deliver({
      at: day(2),
      conversation: 'pinned',
      folder: 'archive',
      isDraft: true,
    });
    // Only the history's pages ask; the Archive view lists and reads its rows unmarked.
    const inbox = await synchronized(
      createInbox(
        unmarked(graph.native, (url) => url.includes('$top=50')),
        'microsoft-graph',
      ),
    );
    await inbox.openView('ARCHIVE');
    expect(ids(await inbox.savedThreadMail(['pinned']))).toStrictEqual([kept]);
  });

  it('counts no cached row its folder history last saw as a draft', async () => {
    expect.hasAssertions();
    const graph = createSyntheticGraph();
    const projects = graph.createFolder('Projects');
    const kept = graph.deliver({
      at: day(1),
      conversation: 'pinned',
      folder: 'archive',
    });
    const draft = graph.deliver({
      at: day(2),
      conversation: 'pinned',
      folder: 'archive',
      isDraft: true,
    });
    // Rows saved before Graph was asked `isDraft` carry no mark; the Archive view keeps its row
    // while its next read fails, and its history records the draft's change with the mark.
    let asked = false;
    const archive = refusingOnce(
      unmarked(graph.native, () => asked),
      "mailfolders('archive')/messages/delta",
    );
    const inboxReads = refusingOnce(
      archive.native,
      "mailfolders('inbox')/messages/delta",
    );
    const inbox = await synchronized(
      createInbox(inboxReads.native, 'microsoft-graph'),
    );
    await inbox.openView('ARCHIVE');
    asked = true;
    graph.markRead(draft);
    archive.refuse();
    await inbox.load();
    await vi.waitFor(async () => {
      expect(ids(await inbox.savedThreadMail(['pinned']))).toStrictEqual([
        kept,
      ]);
    });
    // A confirmed flag change leaves the history's draft mark while the next read fails.
    const row = rowOf(inbox.getSnapshot(), 'ARCHIVE', draft);
    expect(row).toBeDefined();
    archive.refuse();
    await inbox.organize(row!, gmailAction.unread);
    expect(rowOf(inbox.getSnapshot(), 'ARCHIVE', draft)?.unread).toBe(true);
    expect(ids(await inbox.savedThreadMail(['pinned']))).toStrictEqual([kept]);
    // Nor does a confirmed move, which records the draft in the folder it moved into.
    inboxReads.refuse();
    await inbox.organize(
      rowOf(inbox.getSnapshot(), 'ARCHIVE', draft)!,
      gmailAction.move(projects, 'ARCHIVE', 'microsoft-graph'),
    );
    expect(graph.folderOf(draft)).toBe(projects);
    expect(ids(await inbox.savedThreadMail(['pinned']))).toStrictEqual([kept]);
  });

  it('counts no Sent draft addressed to nobody once a confirmed move files it', async () => {
    expect.hasAssertions();
    const graph = createSyntheticGraph();
    const draft = graph.deliver({
      at: day(1),
      conversation: 'pinned',
      folder: 'sentitems',
      isDraft: true,
    });
    // Saved before Graph was asked `isDraft`; the Inbox's next read after the move fails.
    let asked = false;
    const inboxReads = refusingOnce(
      unmarked(graph.native, () => asked),
      "mailfolders('inbox')/messages/delta",
    );
    const inbox = await synchronized(
      createInbox(inboxReads.native, 'microsoft-graph'),
    );
    await inbox.openView('SENT');
    expect(ids(await inbox.savedThreadMail(['pinned']))).toStrictEqual([]);
    asked = true;
    inboxReads.refuse();
    await inbox.organize(
      rowOf(inbox.getSnapshot(), 'SENT', draft)!,
      gmailAction.archive,
    );
    expect(graph.folderOf(draft)).toBe('archive');
    expect(ids(await inbox.savedThreadMail(['pinned']))).toStrictEqual([]);
  });
});

type ImapInbox = ReturnType<typeof createImapInbox>;
type Imap = ReturnType<typeof createSyntheticImap>;

// Opened, with every folder's history downloaded.
const downloaded = async (imap: Imap) => {
  const inbox = createImapInbox(imap.native);
  onTestFinished(() => inbox.forget());
  await inbox.load();
  await vi.waitFor(() => {
    const state = inbox.getSnapshot();
    expect(state.kind === 'ready' && state.history?.complete).toBe(true);
  });
  return inbox;
};

describe('the saved IMAP mail of some Threads', () => {
  it('lists each pinned message in any folder, cached or downloaded, and never a draft', async () => {
    expect.hasAssertions();
    const imap = createSyntheticImap();
    imap.addFolder('Archive', ['archive']);
    const inInbox = `7.${imap.deliver('INBOX', { subject: 'In', received: day(1) })}.INBOX`;
    const filedAway = `3.${imap.deliver('Archive', { subject: 'Filed', received: day(2) })}.Archive`;
    const draft = `3.${imap.deliver('Archive', {
      subject: 'Draft',
      received: day(3),
      flags: [String.raw`\Draft`],
    })}.Archive`;
    const other = `3.${imap.deliver('Archive', { subject: 'Other', received: day(4) })}.Archive`;
    const inbox = await downloaded(imap);
    const reads = imap.server.reads.length;
    imap.server.failure = 'offline';
    const answers = [
      ids(await inbox.savedThreadMail([inInbox, filedAway, draft])),
      ids(await inbox.savedThreadMail([])),
    ];
    expect(imap.server.reads).toHaveLength(reads);
    expect(answers).toStrictEqual([[filedAway, inInbox], []]);
    expect(answers.flat()).not.toContain(other);
  });

  it('answers a downloaded message as the server settled it, not as its history saved it', async () => {
    expect.hasAssertions();
    const imap = createSyntheticImap();
    imap.addFolder('Archive', ['archive']);
    const filed = `3.${imap.deliver('Archive', { subject: 'Filed', received: day(1) })}.Archive`;
    const inbox = await downloaded(imap);
    const before = await inbox.savedThreadMail([filed]);
    assert.ok(before?.kind === 'read');
    await inbox.organize(before.messages[0]!, { kind: 'read' });
    const after = await inbox.savedThreadMail([filed]);
    assert.ok(after?.kind === 'read');
    expect([
      after.messages[0]?.unread,
      inbox.message(filed)?.unread,
    ]).toStrictEqual([false, false]);
  });

  it('omits Drafts and keeps an expunged Sent reply out of its Thread across an offline restart', async () => {
    expect.hasAssertions();
    const imap = createSyntheticImap();
    imap.addFolder('Sent', ['sent']);
    imap.addFolder('Drafts', ['drafts']);
    const messageId = '<plans@example.invalid>';
    const opened = `7.${imap.deliver('INBOX', {
      subject: 'Plans',
      messageId,
      received: day(1),
    })}.INBOX`;
    const reply = { subject: 'Re: Plans', inReplyTo: messageId };
    const uid = imap.deliver('Sent', { ...reply, received: day(2) });
    const gone = `3.${uid}.Sent`;
    const kept = `3.${imap.deliver('Sent', { ...reply, received: day(3) })}.Sent`;
    const unflagged = `3.${imap.deliver('Drafts', { ...reply, received: day(4) })}.Drafts`;
    const inbox = await downloaded(imap);
    await inbox.openFolder('Drafts');
    await inbox.openFolder('Sent');
    expect(ids(await inbox.savedThread(opened))).toStrictEqual([
      kept,
      gone,
      opened,
    ]);

    imap.expunge('Sent', uid);
    imap.server.historyFailure = 'offline';
    await inbox.openFolder('Sent');
    expect(
      ids(await inbox.savedThreadMail([gone, kept, unflagged])),
    ).toStrictEqual([kept]);
    const remaining = [kept, opened];
    expect(ids(await inbox.savedThread(opened))).toStrictEqual(remaining);
    inbox.forget();

    imap.server.failure = 'offline';
    const reopened = createImapInbox(imap.native);
    onTestFinished(() => reopened.forget());
    await reopened.load();
    const reads = imap.server.reads.length;
    for (const id of remaining) {
      expect(ids(await reopened.savedThread(id))).toStrictEqual(remaining);
    }
    expect(imap.server.reads).toHaveLength(reads);
  });

  it('leaves out a downloaded message a read of its folder found gone', async () => {
    expect.hasAssertions();
    const imap = createSyntheticImap();
    imap.addFolder('Archive', ['archive']);
    const uid = imap.deliver('Archive', { subject: 'Gone', received: day(1) });
    const kept = `3.${imap.deliver('Archive', { subject: 'Kept', received: day(2) })}.Archive`;
    const inbox = await downloaded(imap);
    await inbox.openFolder('Archive');
    imap.expunge('Archive', uid);
    imap.server.historyFailure = 'offline';
    await inbox.openFolder('Archive');
    expect(
      ids(await inbox.savedThreadMail([`3.${uid}.Archive`, kept])),
    ).toStrictEqual([kept]);
  });

  it('counts a draft once a read clears its Draft flag', async () => {
    expect.hasAssertions();
    const imap = createSyntheticImap();
    imap.addFolder('Archive', ['archive']);
    const uid = imap.deliver('Archive', {
      subject: 'Draft',
      received: day(1),
      flags: [String.raw`\Draft`],
    });
    const inbox = await downloaded(imap);
    await inbox.openFolder('Archive');
    imap.setFlags('Archive', uid, []);
    await inbox.openFolder('Archive');
    expect(
      ids(await inbox.savedThreadMail([`3.${uid}.Archive`])),
    ).toStrictEqual([`3.${uid}.Archive`]);
  });

  it('counts no row of a folder made anew, also once its cache is evicted', async () => {
    expect.hasAssertions();
    const imap = createSyntheticImap();
    imap.addFolder('Archive', ['archive']);
    const before = `3.${imap.deliver('Archive', { subject: 'Filed', received: day(2) })}.Archive`;
    const inbox = await downloaded(imap);
    imap.renumber('Archive');
    await inbox.openFolder('Archive');
    const answers = [ids(await inbox.savedThreadMail([before]))];
    // Eight other folders evict Archive's cache.
    for (const index of [1, 2, 3, 4, 5, 6, 7, 8]) {
      imap.addFolder(`Other ${index}`);
    }
    // No history pass may discard the old rows first.
    imap.server.historyFailure = 'offline';
    await inbox.load();
    for (const index of [1, 2, 3, 4, 5, 6, 7, 8]) {
      await inbox.openFolder(`Other ${index}`);
    }
    answers.push(ids(await inbox.savedThreadMail([before])));
    expect(answers).toStrictEqual([[], []]);
  });
});

describe("the saved IMAP mail of an opened message's Thread", () => {
  const root = '<plans@example.invalid>';

  it('opens a Thread across Sent history pages offline and keeps the newest quote collapsible on fallback', async () => {
    expect.hasAssertions();
    const imap = createSyntheticImap();
    imap.addFolder('Sent', ['sent']);
    const parent = '<question@example.invalid>';
    const subject = 'Re: Plans';
    const received = `7.${imap.deliver('INBOX', {
      subject,
      received: day(1),
      messageId: parent,
      inReplyTo: root,
    })}.INBOX`;
    const reply = { subject, inReplyTo: parent, firstReference: root };
    const older = `3.${imap.deliver('Sent', { ...reply, received: day(2) })}.Sent`;
    // The newest reply and 499 unrelated messages fill Sent's first history page.
    for (let index = 0; index < 499; index += 1) {
      imap.deliver('Sent', { subject, received: day(3) + index });
    }
    const newest = `3.${imap.deliver('Sent', {
      ...reply,
      received: day(4),
      raw: [
        'MIME-Version: 1.0',
        'Content-Type: multipart/alternative; boundary="reply"',
        '',
        '--reply',
        'Content-Type: text/plain',
        '',
        'Friday works.',
        '',
        '> Which day?',
        '--reply',
        'Content-Type: text/html',
        '',
        '<p>Friday works.</p><blockquote type="cite">Which day?</blockquote>',
        '--reply--',
      ].join('\r\n'),
    })}.Sent`;
    imap.deliver('INBOX', { subject, received: day(5) });
    const inbox = await downloaded(imap);
    await inbox.openFolder('Sent');
    inbox.retainMessage(newest);
    await inbox.readMessage(newest);
    inbox.forget();

    imap.server.failure = 'offline';
    const reopened = createImapInbox(imap.native);
    onTestFinished(() => reopened.forget());
    await reopened.load();
    const reads = imap.server.reads.length;
    expect(reopened.message(older)).toBeUndefined();
    for (const id of [newest, received, older]) {
      expect(ids(await reopened.savedThread(id))).toStrictEqual([
        newest,
        older,
        received,
      ]);
    }
    reopened.retainMessage(newest);
    await reopened.readMessage(newest);
    const body = reopened.messageBody(newest);
    assert.equal(body?.kind, 'ready');
    expect(body.presentation.rich?.document).toContain('Which day?');
    reopened.discardRichMessage(newest, body.presentation);
    const fallback = reopened.messageBody(newest);
    assert.equal(fallback?.kind, 'ready');
    const answer = [{ text: 'Friday works.' }];
    expect(fallback.presentation).toStrictEqual({
      readable: {
        paragraphs: [answer, [{ text: '> Which day?' }]],
        hidesImages: false,
      },
      withoutQuotedHistory: {
        readable: { paragraphs: [answer], hidesImages: false },
      },
    });
    expect(imap.server.reads).toHaveLength(reads);
  });

  it('reopens the Thread offline without Drafts, Spam or Trash and retries the missing Sent body online', async () => {
    expect.hasAssertions();
    const imap = createSyntheticImap();
    imap.addFolder('Sent', ['sent']);
    imap.addFolder('Drafts', ['drafts']);
    imap.addFolder('Junk', ['junk']);
    imap.addFolder('Trash', ['trash']);
    const opened = `7.${imap.deliver('INBOX', {
      subject: 'Plans',
      received: day(1),
      messageId: root,
      body: 'Which day?',
    })}.INBOX`;
    const reply = `3.${imap.deliver('Sent', {
      subject: 'Re: Plans',
      received: day(2),
      inReplyTo: root,
      body: 'Friday works.',
    })}.Sent`;
    imap.deliver('Drafts', {
      subject: 'Re: Plans',
      received: day(3),
      inReplyTo: root,
      flags: [String.raw`\Draft`],
    });
    imap.deliver('Junk', {
      subject: 'Re: Plans',
      received: day(4),
      inReplyTo: root,
    });
    imap.deliver('Trash', {
      subject: 'Re: Plans',
      received: day(5),
      inReplyTo: root,
    });
    imap.deliver('INBOX', { subject: 'Plans', received: day(6) });
    const inbox = await downloaded(imap);
    inbox.retainMessage(opened);
    await inbox.readMessage(opened);
    inbox.forget();

    imap.server.failure = 'offline';
    const reopened = createImapInbox(imap.native);
    onTestFinished(() => reopened.forget());
    await reopened.load();
    const reads = imap.server.reads.length;
    expect(ids(await reopened.savedThread(opened))).toStrictEqual([
      reply,
      opened,
    ]);
    reopened.retainMessage(opened);
    await reopened.readMessage(opened);
    expect(reopened.messageBody(opened)).toMatchObject({
      kind: 'ready',
      presentation: { readable: { paragraphs: [[{ text: 'Which day?' }]] } },
    });
    expect(imap.server.reads).toHaveLength(reads);

    reopened.retainMessage(reply);
    await reopened.readMessage(reply);
    expect(reopened.messageBody(reply)).toStrictEqual({
      kind: 'unavailable',
      reason: 'imap-download',
    });
    imap.server.failure = undefined;
    await reopened.readMessage(reply);
    expect(reopened.messageBody(reply)).toMatchObject({
      kind: 'ready',
      presentation: { readable: { paragraphs: [[{ text: 'Friday works.' }]] } },
    });
  });

  it('discards a Thread read when a reply’s folder becomes Trash during the lookup', async () => {
    expect.hasAssertions();
    const imap = createSyntheticImap();
    imap.addFolder('Bin');
    imap.addFolder('Old Bin');
    imap.addFolder('Sent', ['sent']);
    const opened = `7.${imap.deliver('INBOX', {
      subject: 'Plans',
      received: day(1),
      messageId: root,
    })}.INBOX`;
    const reply = { subject: 'Re: Plans', received: day(2), inReplyTo: root };
    const sent = `3.${imap.deliver('Sent', reply)}.Sent`;
    const removed = `3.${imap.deliver('Bin', { ...reply, received: day(3) })}.Bin`;
    const inbox = await downloaded(imap);
    inbox.choose({ trash: 'Old Bin' });
    const reads = imap.server.reads.length;
    const { openMailboxSegment } = imap.native;
    vi.spyOn(imap.native, 'openMailboxSegment').mockImplementationOnce(
      async (...args) => {
        const segment = await openMailboxSegment(...args);
        inbox.choose({ trash: 'Bin' });
        return segment;
      },
    );
    expect([
      await inbox.savedThread(opened),
      inbox.message(removed),
    ]).toStrictEqual([undefined, undefined]);
    expect(ids(await inbox.savedThread(opened))).toStrictEqual([sent, opened]);
    inbox.choose(undefined);
    expect(ids(await inbox.savedThread(opened))).toStrictEqual([
      removed,
      sent,
      opened,
    ]);
    expect(imap.server.reads).toHaveLength(reads);
  });

  it('discards a saved Thread read across a lock even when the same mailbox generation reopens', async () => {
    expect.hasAssertions();
    const imap = createSyntheticImap();
    imap.addFolder('Sent', ['sent']);
    const opened = `7.${imap.deliver('INBOX', {
      subject: 'Plans',
      received: day(1),
      messageId: root,
    })}.INBOX`;
    const sent = `3.${imap.deliver('Sent', {
      subject: 'Re: Plans',
      received: day(2),
      inReplyTo: root,
    })}.Sent`;
    const inbox = await downloaded(imap);
    const { generation } = imap.cache;
    const { openMailboxSegment } = imap.native;
    const requested = Promise.withResolvers<undefined>();
    const resume = Promise.withResolvers<undefined>();
    vi.spyOn(imap.native, 'openMailboxSegment').mockImplementationOnce(
      async (...args) => {
        const segment = await openMailboxSegment(...args);
        requested.resolve(undefined);
        await resume.promise;
        return segment;
      },
    );
    const pending = inbox.savedThread(opened);
    await requested.promise;
    vi.spyOn(imap.native, 'openMailbox').mockRejectedValueOnce({
      code: 'locked',
    });
    await inbox.load();
    expect(inbox.getSnapshot().kind).toBe('locked');
    await inbox.load();
    expect([inbox.getSnapshot().kind, imap.cache.generation]).toStrictEqual([
      'ready',
      generation,
    ]);

    resume.resolve(undefined);
    expect([await pending, inbox.message(sent)]).toStrictEqual([
      undefined,
      undefined,
    ]);
    expect(ids(await inbox.savedThread(opened))).toStrictEqual([sent, opened]);
    const close = inbox.retainMessage(sent);
    await inbox.readMessage(sent);
    expect(inbox.messageBody(sent)?.kind).toBe('ready');
    close();
  });

  it('holds no partial Thread while Sent history is missing and retries offline', async () => {
    expect.hasAssertions();
    const imap = createSyntheticImap();
    imap.addFolder('Archive', ['archive']);
    imap.addFolder('Sent', ['sent']);
    const opened = `7.${imap.deliver('INBOX', {
      subject: 'Plans',
      received: day(1),
      messageId: root,
    })}.INBOX`;
    const reply = { subject: 'Re: Plans', inReplyTo: root };
    const archived = `3.${imap.deliver('Archive', { ...reply, received: day(2) })}.Archive`;
    const sent = `3.${imap.deliver('Sent', { ...reply, received: day(3) })}.Sent`;
    const inbox = await downloaded(imap);
    imap.server.failure = 'offline';
    const reads = imap.server.reads.length;
    const segment = [...imap.segments].find(([, text]) => text.includes(sent));
    assert.ok(segment);
    imap.segments.delete(segment[0]);
    const logged = vi.spyOn(console, 'error').mockReturnValue(undefined);
    await expect(inbox.savedThread(opened)).resolves.toStrictEqual(failed);
    logged.mockRestore();
    expect([inbox.message(archived), inbox.message(sent)]).toStrictEqual([
      undefined,
      undefined,
    ]);

    imap.segments.set(...segment);
    const thread = [sent, archived, opened];
    expect([
      ids(await inbox.savedThread(opened)),
      ids(await inbox.savedThread(archived)),
      ids(await inbox.savedThread(sent)),
    ]).toStrictEqual([thread, thread, thread]);
    expect(imap.server.reads).toHaveLength(reads);
  });

  it('never opens a different message that reused a Sent reply’s UID after the folder was recreated', async () => {
    expect.hasAssertions();
    const imap = createSyntheticImap();
    imap.addFolder('Sent', ['sent']);
    const opened = `7.${imap.deliver('INBOX', {
      subject: 'Plans',
      received: day(1),
      messageId: root,
    })}.INBOX`;
    const reply = { subject: 'Re: Plans', received: day(2), inReplyTo: root };
    const uid = imap.deliver('Sent', reply);
    const old = `3.${uid}.Sent`;
    const inbox = await downloaded(imap);
    expect(ids(await inbox.savedThread(opened))).toStrictEqual([old, opened]);

    // Reset the UID counter and change UIDVALIDITY before reusing the old number.
    imap.addFolder('Sent', ['sent']);
    imap.renumber('Sent');
    const reused = imap.deliver('Sent', {
      subject: reply.subject,
      received: day(4),
      messageId: '<other@example.invalid>',
      body: 'Unrelated.',
    });
    expect(reused).toBe(uid);
    const fresh = `4.${imap.deliver('Sent', {
      ...reply,
      received: day(3),
      body: 'Friday works.',
    })}.Sent`;

    const close = inbox.retainMessage(old);
    await inbox.readMessage(old);
    expect(inbox.messageBody(old)).toStrictEqual({
      kind: 'unavailable',
      reason: 'imap-missing',
    });
    close();

    await inbox.openFolder('Sent');
    expect([
      ids(await inbox.savedThread(old)),
      ids(await inbox.savedThread(opened)),
    ]).toStrictEqual([undefined, [fresh, opened]]);
    inbox.retainMessage(fresh);
    await inbox.readMessage(fresh);
    expect(inbox.messageBody(fresh)).toMatchObject({
      kind: 'ready',
      presentation: { readable: { paragraphs: [[{ text: 'Friday works.' }]] } },
    });
  });

  // Pause the reader and Pins after both have read the reply's saved segment.
  const pauseBothReads = (imap: Imap, id: string) => {
    const { openMailboxSegment } = imap.native;
    const paused = Promise.withResolvers<undefined>();
    const resume = Promise.withResolvers<undefined>();
    let reads = 0;
    const read = vi
      .spyOn(imap.native, 'openMailboxSegment')
      .mockImplementation(async (scope, name) => {
        const segment = await openMailboxSegment(scope, name);
        if (imap.segments.get(name)?.includes(id)) {
          reads += 1;
          if (reads === 2) {
            read.mockRestore();
            paused.resolve(undefined);
          }
          await resume.promise;
        }
        return segment;
      });
    return { paused: paused.promise, resume: () => resume.resolve(undefined) };
  };

  it('keeps a retired Sent reply out of delayed reader and Pins lookups', async () => {
    expect.hasAssertions();
    const imap = createSyntheticImap();
    imap.addFolder('Sent', ['sent']);
    const opened = `7.${imap.deliver('INBOX', {
      subject: 'Plans',
      received: day(1),
      messageId: root,
    })}.INBOX`;
    const reply = { subject: 'Re: Plans', inReplyTo: root };
    const uid = imap.deliver('Sent', { ...reply, received: day(2) });
    const old = `3.${uid}.Sent`;
    const inbox = await downloaded(imap);
    const { paused, resume } = pauseBothReads(imap, old);
    const thread = inbox.savedThread(opened);
    const pins = inbox.savedThreadMail([old]);
    await paused;

    imap.addFolder('Sent', ['sent']);
    imap.renumber('Sent');
    expect(
      imap.deliver('Sent', { subject: reply.subject, received: day(3) }),
    ).toBe(uid);
    const fresh = `4.${imap.deliver('Sent', { ...reply, received: day(4) })}.Sent`;

    await inbox.openFolder('Sent');
    resume();
    expect([
      ids(await thread),
      ids(await pins),
      inbox.message(old),
    ]).toStrictEqual([[opened], [], undefined]);
    expect(ids(await inbox.savedThread(opened))).toStrictEqual([fresh, opened]);
  });

  it('lists only the folder of a message opened from Spam or Trash', async () => {
    expect.hasAssertions();
    const imap = createSyntheticImap();
    imap.addFolder('Junk', ['junk']);
    imap.addFolder('Trash', ['trash']);
    imap.deliver('INBOX', {
      subject: 'Plans',
      received: day(1),
      messageId: root,
    });
    const first = `3.${imap.deliver('Trash', { subject: 'Re: Plans', received: day(2), inReplyTo: root })}.Trash`;
    imap.deliver('Junk', {
      subject: 'Re: Plans',
      received: day(3),
      inReplyTo: root,
    });
    const second = `3.${imap.deliver('Trash', { subject: 'Re: Plans', received: day(4), inReplyTo: root })}.Trash`;
    const inbox = await downloaded(imap);
    await inbox.openFolder('Trash');
    expect(ids(await inbox.savedThread(first))).toStrictEqual([second, first]);
  });

  it('marks only the opened Sent reply read across an offline restart when Archive has the same UID', async () => {
    expect.hasAssertions();
    const imap = createSyntheticImap();
    imap.addFolder('Archive', ['archive']);
    imap.addFolder('Sent', ['sent']);
    const original = `7.${imap.deliver('INBOX', {
      subject: 'Plans',
      received: day(1),
      messageId: root,
    })}.INBOX`;
    const reply = { subject: 'Re: Plans', inReplyTo: root };
    // Both folders start at UIDVALIDITY 3, UID 1.
    imap.deliver('Archive', { ...reply, received: day(2) });
    imap.deliver('Sent', { ...reply, received: day(3) });
    const inbox = await downloaded(imap);
    imap.server.failure = 'offline';
    const expectThread = (store: ImapInbox, sentUnread: boolean) =>
      expect(store.savedThread(original)).resolves.toMatchObject({
        messages: [
          { id: '3.1.Sent', unread: sentUnread },
          { id: '3.1.Archive', unread: true },
          { id: original, unread: true },
        ],
      });
    await expectThread(inbox, true);
    await inbox.readOpened(inbox.message('3.1.Sent')!);
    await expectThread(inbox, false);
    inbox.forget();

    const reopened = createImapInbox(imap.native);
    onTestFinished(() => reopened.forget());
    await reopened.load();
    await expectThread(reopened, false);
    expect(imap.server.changes).toStrictEqual([]);

    imap.server.failure = undefined;
    await reopened.load();
    expect(imap.server.changes).toStrictEqual(['read Sent 1']);
    await reopened.load();
    expect(imap.server.changes).toHaveLength(1);
    await expectThread(reopened, false);
  });

  it('lists a reply only in Trash until Undo restores it with a new Sent UID', async () => {
    expect.hasAssertions();
    const imap = createSyntheticImap();
    imap.addFolder('Sent', ['sent']);
    imap.addFolder('Trash', ['trash']);
    const opened = `7.${imap.deliver('INBOX', {
      subject: 'Plans',
      received: day(1),
      messageId: root,
    })}.INBOX`;
    const reply = `3.${imap.deliver('Sent', {
      subject: 'Re: Plans',
      received: day(2),
      inReplyTo: root,
      body: 'See you Friday.',
    })}.Sent`;
    const inbox = await downloaded(imap);
    expect(ids(await inbox.savedThread(opened))).toStrictEqual([reply, opened]);

    await inbox.organize(inbox.message(reply)!, {
      kind: 'trash',
      destination: 'Trash',
    });
    await inbox.openFolder('Trash');
    expect(ids(await inbox.savedThread(opened))).toStrictEqual([opened]);
    const trashed = '3.1.Trash';
    expect(ids(await inbox.savedThread(trashed))).toStrictEqual([trashed]);

    await inbox.undo();
    await inbox.openFolder('Sent');
    const restored = '3.2.Sent';
    expect(ids(await inbox.savedThread(opened))).toStrictEqual([
      restored,
      opened,
    ]);
    inbox.retainMessage(restored);
    await inbox.readMessage(restored);
    expect(inbox.messageBody(restored)).toMatchObject({
      kind: 'ready',
      presentation: {
        readable: { paragraphs: [[{ text: 'See you Friday.' }]] },
      },
    });
  });

  it('lists a Sent reply moved to Archive once after an offline restart', async () => {
    expect.hasAssertions();
    const imap = createSyntheticImap();
    imap.addFolder('Sent', ['sent']);
    imap.addFolder('Archive', ['archive']);
    const opened = `7.${imap.deliver('INBOX', {
      subject: 'Plans',
      received: day(1),
      messageId: root,
    })}.INBOX`;
    const subject = 'Re: Plans';
    const reply = `3.${imap.deliver('Sent', {
      subject,
      received: day(2),
      inReplyTo: root,
    })}.Sent`;
    // Archive already has an unrelated message with the reply's subject and UID.
    imap.deliver('Archive', { subject, received: day(3) });
    const inbox = await downloaded(imap);
    expect(ids(await inbox.savedThread(opened))).toStrictEqual([reply, opened]);

    await inbox.organize(inbox.message(reply)!, {
      kind: 'move',
      destination: 'Archive',
    });
    await inbox.openFolder('Archive');
    const moved = '3.2.Archive';
    const expected = [moved, opened];
    expect(ids(await inbox.savedThread(opened))).toStrictEqual(expected);
    inbox.forget();

    imap.server.failure = 'offline';
    const reopened = createImapInbox(imap.native);
    onTestFinished(() => reopened.forget());
    await reopened.load();
    const reads = imap.server.reads.length;
    expect(ids(await reopened.savedThread(moved))).toStrictEqual(expected);
    expect(ids(await reopened.savedThread(opened))).toStrictEqual(expected);
    expect(imap.server.reads).toHaveLength(reads);
  });

  it('answers nothing for a Draft, which opens alone', async () => {
    expect.hasAssertions();
    const imap = createSyntheticImap();
    imap.addFolder('Sent', ['sent']);
    imap.deliver('Sent', {
      subject: 'Plans',
      received: day(1),
      messageId: root,
    });
    const draft = `7.${imap.deliver('INBOX', {
      subject: 'Re: Plans',
      received: day(2),
      inReplyTo: root,
      flags: [String.raw`\Draft`],
    })}.INBOX`;
    const inbox = await downloaded(imap);
    await expect(inbox.savedThread(draft)).resolves.toBeUndefined();
  });

  it('answers nothing for a message naming no Thread or not held here', async () => {
    expect.hasAssertions();
    const imap = createSyntheticImap();
    const lone = `7.${imap.deliver('INBOX', { subject: 'Lone', received: day(1) })}.INBOX`;
    const inbox = await downloaded(imap);
    expect([
      await inbox.savedThread(lone),
      await inbox.savedThread('7.99.INBOX'),
    ]).toStrictEqual([undefined, undefined]);
  });
});
