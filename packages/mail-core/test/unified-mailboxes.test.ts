import assert from 'node:assert/strict';

import {
  allMail,
  gmailAction,
  gmailArchive,
  leavesView,
} from '@private-email/mail-core/gmail-actions';
import { createImapInbox } from '@private-email/mail-core/imap-inbox';
import {
  createInboxStore,
  viewMessage,
} from '@private-email/mail-core/inbox-store';
import {
  inboxUnlisted,
  mailboxSidebar,
  notIncludedDetail,
  profileMailboxes,
  threadRows,
  unifiedFolders,
  unifiedMailbox,
  withoutSearchLeft,
  withoutSearchOnly,
} from '@private-email/mail-core/mailboxes';
import { pinnedThread } from '@private-email/mail-core/pins';
import { defaultProfile } from '@private-email/mail-core/registration';
import { createSyntheticGmail } from '@private-email/mail-core/testing/gmail-mailbox';
import { createSyntheticGraph } from '@private-email/mail-core/testing/graph-mailbox';
import { createSyntheticImap } from '@private-email/mail-core/testing/imap-mailbox';

const minute = (n: number) => Date.UTC(2026, 8, 1, 9, n);

// One connection of each provider, opened as the Mailboxes registry would.
async function connections() {
  const gmail = createSyntheticGmail();
  const graph = createSyntheticGraph({ pageSize: 50 });
  const imap = createSyntheticImap();
  const bare = createSyntheticImap({ address: 'bare@example.invalid' });
  imap.addFolder('Archive', ['archive']);
  imap.addFolder('Sent Messages', ['sent']);
  imap.addFolder('Junk', ['junk']);
  imap.addFolder('Deleted Messages', ['trash']);
  // A virtual Flagged folder may gather Junk too, so All Mail never reads it.
  imap.addFolder('Flagged', ['flagged']);
  // Named like Archive but not marked as it, so it is never guessed to be one.
  bare.addFolder('Archive');
  // A server's All folder may hold Junk, Trash and mail found nowhere else.
  bare.addFolder('All Mail', ['all']);

  const gmailInbox = createInboxStore(gmail.native);
  const graphInbox = createInboxStore(graph.native, {
    provider: 'microsoft-graph',
  });
  const imapInbox = createImapInbox(imap.native);
  const bareInbox = createImapInbox(bare.native);
  const stores = [
    { id: 'gmail', provider: 'gmail' as const, inbox: gmailInbox },
    { id: 'graph', provider: 'microsoft-graph' as const, inbox: graphInbox },
    { id: 'imap', provider: 'imap' as const, inbox: imapInbox },
    { id: 'bare', provider: 'imap' as const, inbox: bareInbox },
  ];
  return { gmail, graph, imap, bare, stores };
}

type Stores = Awaited<ReturnType<typeof connections>>['stores'];

const snapshot = (stores: Stores) =>
  stores.map((store) => ({ ...store, state: store.inbox.getSnapshot() }));

// Opens each mailbox's folders for the role, as the window does, then projects the list.
async function opened(
  stores: Stores,
  role: Parameters<typeof unifiedMailbox>[1],
) {
  for (const mailbox of snapshot(stores)) {
    for (const name of unifiedFolders(mailbox, role) ?? []) {
      if ('openFolder' in mailbox.inbox) {
        await mailbox.inbox.openFolder(name);
      } else if (name !== 'INBOX') {
        await mailbox.inbox.openView(name);
      }
    }
  }
  return unifiedMailbox(snapshot(stores), role);
}

// Graph throttles requests for mail older than the first Archive page.
const archiveMailbox = (id: string) => {
  const graph = createSyntheticGraph({
    address: `${id}@example.invalid`,
    pageSize: 50,
  });
  const provider = 'microsoft-graph' as const;
  let throttled = true;
  const inbox = createInboxStore(
    {
      ...graph.native,
      graphRequest: (url, owner) => {
        if (
          throttled &&
          url.includes('/archive/messages?') &&
          url.includes('$filter=')
        ) {
          graph.fail({ status: 429 });
        }
        return graph.native.graphRequest(url, owner);
      },
    },
    { provider, connection: id },
  );
  onTestFinished(() => inbox.forget());
  return {
    id,
    provider,
    inbox,
    graph,
    allow: () => {
      throttled = false;
    },
  };
};

async function downloadedArchive(stores: Stores) {
  for (const { inbox } of stores) {
    onTestFinished(() => inbox.forget());
    await inbox.load();
  }
  await vi.waitFor(
    () => {
      for (const { state } of snapshot(stores)) {
        expect(state).toMatchObject({
          kind: 'ready',
          history: { complete: true },
        });
      }
    },
    { timeout: 30_000 },
  );
  return opened(stores, 'ARCHIVE');
}

const scroll = (stores: Stores, role: Parameters<typeof unifiedMailbox>[1]) =>
  Promise.all(
    snapshot(stores).flatMap((mailbox) =>
      (unifiedFolders(mailbox, role) ?? []).map((folder) =>
        mailbox.inbox.showOlder(folder),
      ),
    ),
  );

const rows = (list: Awaited<ReturnType<typeof opened>>) =>
  list.entries.map(({ mailbox, message, folder }) => [
    mailbox.id,
    message.subject,
    folder,
  ]);

// The connection folders the sidebar marks as selected.
const selectedFolders = (sidebar: ReturnType<typeof mailboxSidebar>) =>
  sidebar.entries.flatMap((entry) =>
    'section' in entry
      ? entry.section.folders.filter(({ selected }) => selected)
      : [],
  );

describe('unified mailboxes across connections', () => {
  it('interleaves each role across Gmail, Microsoft and IMAP and names a connection without that role', async () => {
    /* oxlint-disable vitest/max-expects -- one journey reads each role from the same connections */
    expect.hasAssertions();
    const { gmail, graph, imap, bare, stores } = await connections();
    const kept = gmail.deliver({ subject: 'Gmail kept', at: minute(1) });
    gmail.archive(kept);
    gmail.deliver({ subject: 'Gmail inbox', at: minute(2) });
    const sent = gmail.deliver({ subject: 'Gmail sent', at: minute(5) });
    gmail.archive(sent);
    gmail.setLabel(sent, 'SENT', true);
    const junk = gmail.deliver({ subject: 'Gmail spam', at: minute(6) });
    gmail.setLabel(junk, 'SPAM', true);
    graph.deliver({
      subject: 'Outlook archived',
      folder: 'archive',
      at: minute(3),
    });
    graph.deliver({
      subject: 'Outlook sent',
      folder: 'sentitems',
      at: minute(4),
    });
    imap.deliver('Archive', { subject: 'IMAP archived', received: minute(7) });
    imap.deliver('Sent Messages', {
      subject: 'IMAP sent',
      received: minute(8),
    });
    imap.deliver('INBOX', { subject: 'IMAP inbox', received: minute(9) });
    imap.deliver('Junk', { subject: 'IMAP junk', received: minute(11) });
    imap.deliver('Flagged', { subject: 'IMAP junk', received: minute(11) });
    graph.deliver({
      subject: 'Outlook draft',
      folder: 'drafts',
      at: minute(0),
    });
    graph.deliver({
      subject: 'Outlook outbox',
      folder: 'outbox',
      at: minute(-1),
    });
    bare.deliver('Archive', {
      subject: 'Not an archive',
      received: minute(10),
    });
    bare.deliver('All Mail', { subject: 'Only in All', received: minute(12) });
    for (const { inbox } of stores) {
      await inbox.load();
    }
    const archive = await opened(stores, 'ARCHIVE');
    // Gmail's Archive is mail outside Inbox, Sent and Drafts; a folder merely named Archive is
    // not one, so that connection is missing instead.
    expect(rows(archive)).toStrictEqual([
      ['imap', 'IMAP archived', 'Archive'],
      ['graph', 'Outlook archived', 'ARCHIVE'],
      ['gmail', 'Gmail kept', gmailArchive],
    ]);
    expect(archive.missing.map(({ id }) => id)).toStrictEqual(['bare']);
    expect(archive.failed).toStrictEqual([]);

    // Sent is always offered; a connection without a Sent folder is listed as missing.
    expect(rows(await opened(stores, 'SENT'))).toStrictEqual([
      ['imap', 'IMAP sent', 'Sent Messages'],
      ['gmail', 'Gmail sent', 'SENT'],
      ['graph', 'Outlook sent', 'SENT'],
    ]);

    // All Mail is every message outside Spam and Trash, whatever folder holds it, Microsoft
    // Drafts and Outbox included. A connection with an All folder is not included rather than complete
    // with Junk or incomplete without the mail only that folder holds.
    const everything = await opened(stores, allMail);
    expect(
      everything.entries.map(({ message }) => message.subject),
    ).toStrictEqual([
      'IMAP inbox',
      'IMAP sent',
      'IMAP archived',
      'Gmail sent',
      'Outlook sent',
      'Outlook archived',
      'Gmail inbox',
      'Gmail kept',
      'Outlook draft',
      'Outlook outbox',
    ]);
    expect(everything.missing.map(({ id }) => id)).toStrictEqual(['bare']);

    const spam = await opened(stores, 'SPAM');
    expect(rows(spam)).toStrictEqual([
      ['imap', 'IMAP junk', 'Junk'],
      ['gmail', 'Gmail spam', 'SPAM'],
    ]);
    expect(spam.missing.map(({ id }) => id)).toStrictEqual(['bare']);
  });

  it('pages through downloaded Gmail, Microsoft and IMAP Archive mail without provider reads', async () => {
    expect.hasAssertions();
    const { gmail, graph, imap, bare, stores } = await connections();
    const expected = Array.from({ length: 251 }, (_, index) => {
      const at = minute(index);
      gmail.archive(gmail.deliver({ subject: `Gmail ${index}`, at }));
      graph.deliver({ subject: `Outlook ${index}`, folder: 'archive', at });
      imap.deliver('Archive', { subject: `IMAP ${index}`, received: at });
      return [
        ['gmail', `Gmail ${index}`, gmailArchive],
        ['graph', `Outlook ${index}`, 'ARCHIVE'],
        ['imap', `IMAP ${index}`, 'Archive'],
      ];
    })
      .toReversed()
      .flat();
    bare.deliver('Archive', { subject: 'Unmarked', received: minute(0) });
    const recent = await downloadedArchive(stores);
    expect(rows(recent)).toStrictEqual(expected.slice(0, 3 * 200));

    const reads = () => [
      gmail.requests.length,
      graph.requests.length,
      imap.server.reads.length,
      bare.server.reads.length,
    ];
    const before = reads();
    await scroll(stores, 'ARCHIVE');
    // Gmail and Graph reveal whole segments. Only the oldest IMAP row needs a second page.
    expect(rows(unifiedMailbox(snapshot(stores), 'ARCHIVE'))).toStrictEqual(
      expected.slice(0, -1),
    );
    await scroll(stores, 'ARCHIVE');
    const archive = unifiedMailbox(snapshot(stores), 'ARCHIVE');
    expect(rows(archive)).toStrictEqual(expected);
    expect(archive.missing.map(({ id }) => id)).toStrictEqual(['bare']);
    expect(reads()).toStrictEqual(before);
  });

  it('keeps matching Graph IDs separate while one Archive download pauses and resumes', async () => {
    expect.hasAssertions();
    const work = archiveMailbox('work');
    const home = archiveMailbox('home');
    const stores = [work, home];
    const expected = Array.from({ length: 201 }, (_, index) => {
      const archive = { folder: 'archive', at: minute(index) };
      const id = work.graph.deliver({ ...archive, subject: `Work ${index}` });
      home.graph.deliver({ ...archive, subject: `Home ${index}` });
      return [
        ['work', id, `Work ${index}`],
        ['home', id, `Home ${index}`],
      ];
    })
      .toReversed()
      .flat();

    const paused = {
      history: { downloaded: 50, complete: false, paused: true },
    };
    const complete = { history: { downloaded: 201, complete: true } };
    for (const { inbox } of stores) {
      await inbox.load();
      await vi.waitFor(() => {
        expect(inbox.getSnapshot()).toMatchObject(paused);
      });
    }
    // Opening Archive synchronizes both connections. Only Work can finish.
    work.allow();
    await opened(stores, 'ARCHIVE');
    await vi.waitFor(() => {
      expect(work.inbox.getSnapshot()).toMatchObject(complete);
      expect(home.inbox.getSnapshot()).toMatchObject(paused);
    });
    const archiveRows = () =>
      unifiedMailbox(snapshot(stores), 'ARCHIVE').entries.map(
        ({ mailbox, message }) => [mailbox.id, message.id, message.subject],
      );
    expect(archiveRows()).toStrictEqual(expected.slice(0, -2));
    const workReads = work.graph.requests.length;
    const homeReads = home.graph.requests.length;
    await scroll(stores, 'ARCHIVE');
    expect(archiveRows()).toStrictEqual(expected.slice(0, -1));
    expect(home.graph.requests).toHaveLength(homeReads);

    home.allow();
    await home.inbox.load();
    await vi.waitFor(() => {
      expect(home.inbox.getSnapshot()).toMatchObject(complete);
      expect(archiveRows()).toStrictEqual(expected);
    });
    expect(work.graph.requests).toHaveLength(workReads);
  });

  it('drops a Microsoft connection without Archive from that mailbox only, and leaves All Inboxes unselected', async () => {
    expect.hasAssertions();
    const { graph, stores } = await connections();
    graph.withoutFolder('archive');
    for (const { inbox } of stores) {
      await inbox.load();
    }
    const mailboxes = snapshot(stores);
    // A Microsoft mailbox without the well-known Archive folder is missing from Archive only.
    const archive = await opened(stores, 'ARCHIVE');
    expect(archive.missing.map(({ id }) => id)).toStrictEqual([
      'graph',
      'bare',
    ]);
    expect(
      mailboxes.map((mailbox) => unifiedFolders(mailbox, 'TRASH')),
    ).toStrictEqual([['TRASH'], ['TRASH'], ['Deleted Messages'], undefined]);

    const sidebar = mailboxSidebar({
      mailboxes,
      connections: [],
      profile: defaultProfile,
      view: { mailbox: 'gmail', folder: 'SPAM', unified: 'TRASH' },
    });
    expect(sidebar.allSelected).toBe(false);
    expect(selectedFolders(sidebar)).toStrictEqual([]);
  });

  it('is unlisted until each mailbox and folder of the role has listed once', async () => {
    expect.hasAssertions();
    const { gmail, imap, stores } = await connections();
    gmail.setLabel(gmail.deliver({ subject: 'Gmail sent' }), 'SENT', true);
    imap.deliver('Sent Messages', {
      subject: 'IMAP sent',
      received: minute(1),
    });
    // A mailbox still opening has not listed its folders either.
    expect(unifiedMailbox(snapshot(stores), 'SENT').unlisted).toBe(true);
    for (const { inbox } of stores) {
      await inbox.load();
    }
    // An empty list before the first listing is no answer to a search.
    expect(unifiedMailbox(snapshot(stores), 'SENT').unlisted).toBe(true);
    const sent = await opened(stores, 'SENT');
    expect(sent.unlisted).toBe(false);
    expect(rows(sent)).toContainEqual(['gmail', 'Gmail sent', 'SENT']);
  });

  it('stays unlisted while a folder whose first read failed has listed nothing', async () => {
    expect.hasAssertions();
    const { gmail, imap, stores } = await connections();
    imap.deliver('Sent Messages', {
      subject: 'IMAP sent',
      received: minute(1),
    });
    for (const { inbox } of stores) {
      await inbox.load();
    }
    gmail.fail({ code: 'unavailable' });
    const sent = await opened(stores, 'SENT');
    // Another mailbox's rows do not answer for the one that could not be read.
    expect(rows(sent)).toContainEqual(['imap', 'IMAP sent', 'Sent Messages']);
    expect(sent.failed.map(({ id }) => id)).toStrictEqual(['gmail']);
    expect(sent.unlisted).toBe(true);
  });

  it('leaves an Inbox unlisted until its first synchronization completes', async () => {
    expect.hasAssertions();
    const empty = createInboxStore(createSyntheticGmail().native);
    expect(inboxUnlisted(empty.getSnapshot())).toBe(true);
    await empty.load();
    // An empty Inbox that synchronized lists nothing, which answers a search.
    expect(inboxUnlisted(empty.getSnapshot())).toBe(false);
    const unreachable = createSyntheticGmail();
    unreachable.fail({ code: 'unavailable' });
    const fresh = createInboxStore(unreachable.native);
    await fresh.load();
    // A first synchronization that failed has listed nothing, which answers nothing.
    expect(inboxUnlisted(fresh.getSnapshot())).toBe(true);
  });

  it('reads past an unreadable All folder and never takes an All folder as Archive', async () => {
    expect.hasAssertions();
    const imap = createSyntheticImap();
    imap.addFolder('Archive', ['archive', 'all']);
    imap.addFolder('Junk', ['junk']);
    imap.addFolder('Deleted Messages', ['trash']);
    imap.addFolder('Everything', ['all'], false);
    const inbox = createImapInbox(imap.native);
    await inbox.load();
    const [mailbox] = snapshot([{ id: 'imap', provider: 'imap', inbox }]);
    assert.ok(mailbox !== undefined);
    // Archive is also the server's readable All folder, so neither mailbox includes it.
    expect(unifiedFolders(mailbox, 'ARCHIVE')).toBeUndefined();
    expect(unifiedFolders(mailbox, allMail)).toBeUndefined();
    expect(notIncludedDetail(mailbox, allMail)).toBe(
      'mailboxes.notIncludedAllMail',
    );
    expect(notIncludedDetail(mailbox, 'ARCHIVE')).toBe(
      'mailboxes.notIncludedDetail',
    );
    imap.addFolder('Archive', ['archive']);
    await inbox.load();
    const [refreshed] = snapshot([{ id: 'imap', provider: 'imap', inbox }]);
    assert.ok(refreshed !== undefined);
    // The unreadable All folder holds no mail the client can list, so All Mail reads the rest.
    expect(unifiedFolders(refreshed, 'ARCHIVE')).toStrictEqual(['Archive']);
    expect(unifiedFolders(refreshed, allMail)).toStrictEqual([
      'INBOX',
      'Archive',
    ]);
  });

  it('reveals older mail once in All Mail, including a custom folder named Deleted Items', async () => {
    expect.hasAssertions();
    const { gmail, graph, stores } = await connections();
    const mailboxes = stores.filter(({ provider }) => provider !== 'imap');
    const folder = graph.createFolder('Deleted Items', 'inbox');
    const older = gmail.deliver({ subject: 'Labelled', at: minute(0) });
    gmail.label(older, gmail.createLabel('Projects'));
    gmail.label(older, gmail.createLabel('Travel'));
    graph.deliver({ folder, subject: 'Filed', at: minute(1) });
    for (const role of ['SPAM', 'TRASH']) {
      gmail.label(gmail.deliver({ subject: role }), role);
    }
    for (const excluded of ['junkemail', 'deleteditems']) {
      graph.deliver({ folder: excluded, subject: excluded });
    }
    const recent = Array.from({ length: 200 }, (_, index) => {
      const at = minute(201 - index);
      gmail.deliver({ subject: `Gmail ${index}`, at });
      graph.deliver({ folder, subject: `Outlook ${index}`, at });
      return [
        ['gmail', `Gmail ${index}`, allMail],
        ['graph', `Outlook ${index}`, folder],
      ];
    }).flat();
    for (const { inbox } of mailboxes) {
      onTestFinished(() => inbox.forget());
      await inbox.load();
      await vi.waitFor(
        () => {
          expect(inbox.getSnapshot()).toMatchObject({
            history: { complete: true, downloaded: 201 },
          });
        },
        { timeout: 30_000 },
      );
    }
    expect(rows(await opened(mailboxes, allMail))).toStrictEqual(recent);

    const reads = () => [gmail.requests.length, graph.requests.length];
    const before = reads();
    await scroll(mailboxes, allMail);
    expect(rows(unifiedMailbox(snapshot(mailboxes), allMail))).toStrictEqual([
      ...recent,
      ['graph', 'Filed', folder],
      ['gmail', 'Labelled', allMail],
    ]);
    expect(reads()).toStrictEqual(before);
  });

  it('leaves an IMAP connection out of All Mail until its server marks one Junk and one Trash folder', async () => {
    expect.hasAssertions();
    const imap = createSyntheticImap();
    imap.addFolder('Junk', ['junk']);
    // Named like Trash but not marked as it, so it is never guessed to be one.
    imap.addFolder('Trash');
    imap.addFolder('Flagged', ['flagged']);
    const inbox = createImapInbox(imap.native);
    const read = async () => {
      await inbox.load();
      const [mailbox] = snapshot([{ id: 'imap', provider: 'imap', inbox }]);
      assert.ok(mailbox !== undefined);
      return mailbox;
    };

    // Without a marked Trash folder All Mail would list deleted mail, so the connection is left
    // out with its reason; Spam still lists its marked Junk folder.
    const unmarked = await read();
    expect(unifiedMailbox([unmarked], allMail).missing).toStrictEqual([
      unmarked,
    ]);
    expect(notIncludedDetail(unmarked, allMail)).toBe(
      'mailboxes.notIncludedSpamTrash',
    );
    expect(unifiedFolders(unmarked, 'SPAM')).toStrictEqual(['Junk']);

    // Two folders marked as Trash leave the role ambiguous, so the connection stays left out.
    imap.addFolder('Trash', ['trash']);
    imap.addFolder('Bin', ['trash']);
    expect(unifiedFolders(await read(), allMail)).toBeUndefined();

    // Once one Junk and one Trash folder are marked, All Mail reads every other real folder.
    imap.addFolder('Bin');
    expect(unifiedFolders(await read(), allMail)).toStrictEqual([
      'INBOX',
      'Bin',
    ]);
  });

  it('includes an IMAP connection in All Mail with the Spam and Trash folders the person chose, reclassifying mail already read', async () => {
    expect.hasAssertions();
    const imap = createSyntheticImap();
    imap.addFolder('Junk');
    imap.addFolder('Spam');
    imap.addFolder('Bin');
    imap.addFolder('Projects');
    imap.addFolder('Flagged', ['flagged']);
    imap.deliver('Bin', { subject: 'Deleted', received: minute(1) });
    const inbox = createImapInbox(imap.native);
    const stores = [{ id: 'imap', provider: 'imap' as const, inbox }];
    const read = () => {
      const [mailbox] = snapshot(stores);
      assert.ok(mailbox !== undefined);
      return mailbox;
    };
    await inbox.load();
    await inbox.openFolder('Bin');
    expect(unifiedFolders(read(), allMail)).toBeUndefined();

    // Both roles come from the choice. Mail already read is Trash at once, without another read.
    const reads = imap.server.reads.length;
    inbox.choose({ junk: 'Spam', trash: 'Bin' });
    expect(imap.server.reads).toHaveLength(reads);
    expect(unifiedFolders(read(), allMail)).toStrictEqual([
      'INBOX',
      'Junk',
      'Projects',
    ]);
    expect(unifiedFolders(read(), 'SPAM')).toStrictEqual(['Spam']);
    expect(rows(await opened(stores, 'TRASH'))).toStrictEqual([
      ['imap', 'Deleted', 'Bin'],
    ]);

    // A later server marker wins for Junk while the chosen Trash folder keeps its role.
    imap.addFolder('Junk', ['junk']);
    await inbox.load();
    expect(unifiedFolders(read(), allMail)).toStrictEqual([
      'INBOX',
      'Spam',
      'Projects',
    ]);
    expect(unifiedFolders(read(), 'SPAM')).toStrictEqual(['Junk']);
    expect(rows(await opened(stores, 'TRASH'))).toStrictEqual([
      ['imap', 'Deleted', 'Bin'],
    ]);

    // A chosen folder the server no longer lists leaves the connection out again.
    imap.removeFolder('Bin');
    await inbox.load();
    expect(unifiedFolders(read(), allMail)).toBeUndefined();
    expect(notIncludedDetail(read(), allMail)).toBe(
      'mailboxes.notIncludedSpamTrash',
    );

    imap.addFolder('Bin', [], false);
    await inbox.load();
    expect(unifiedFolders(read(), allMail)).toBeUndefined();
    expect(unifiedFolders(read(), 'TRASH')).toBeUndefined();
    imap.addFolder('Bin');
    await inbox.load();
    expect(unifiedFolders(read(), 'TRASH')).toStrictEqual(['Bin']);

    // A server All folder still keeps the connection out, whatever was chosen.
    imap.addFolder('Bin');
    imap.addFolder('All Mail', ['all']);
    await inbox.load();
    expect(unifiedFolders(read(), allMail)).toBeUndefined();
    expect(notIncludedDetail(read(), allMail)).toBe(
      'mailboxes.notIncludedAllMail',
    );
  });

  it('lists only the window Profile’s connections', async () => {
    expect.hasAssertions();
    const { gmail, imap, stores } = await connections();
    const personal = gmail.deliver({ subject: 'Personal sent', at: minute(1) });
    gmail.archive(personal);
    gmail.setLabel(personal, 'SENT', true);
    imap.deliver('Sent Messages', {
      subject: 'Work sent',
      received: minute(2),
    });
    for (const { inbox } of stores) {
      await inbox.load();
    }
    // The IMAP connection belongs to the Work Profile; the others to the default one.
    const [gmailStore, graphStore, imapStore, bareStore] = stores;
    const registered = [
      { ...gmailStore!, profile: defaultProfile },
      { ...graphStore!, profile: defaultProfile },
      { ...imapStore!, profile: 'work' },
      { ...bareStore!, profile: defaultProfile },
    ];
    const scoped = (profile: string) => profileMailboxes(registered, profile);
    expect(rows(await opened(scoped('work'), 'SENT'))).toStrictEqual([
      ['imap', 'Work sent', 'Sent Messages'],
    ]);
    expect(rows(await opened(scoped(defaultProfile), 'SENT'))).toStrictEqual([
      ['gmail', 'Personal sent', 'SENT'],
    ]);
  });

  it.each([
    { role: 'SENT', view: 'SENT', kept: 'SENT' },
    { role: 'ARCHIVE', view: gmailArchive, kept: 'STARRED' },
  ] as const)(
    'moves Gmail mail from $role without removing a system or synthetic label',
    async ({ role, view, kept }) => {
      expect.hasAssertions();
      const gmail = createSyntheticGmail();
      const destination = gmail.createLabel('Receipts');
      const id = gmail.deliver({ subject: 'Saved receipt' });
      gmail.archive(id);
      gmail.setLabel(id, kept, true);
      const inbox = createInboxStore(gmail.native);
      await inbox.load();
      const list = await opened(
        [{ id: 'gmail', provider: 'gmail', inbox }],
        role,
      );
      expect(list.entries).toHaveLength(1);
      const state = inbox.getSnapshot();
      assert.ok(state.kind === 'ready');
      const message = viewMessage(state, id, view);
      assert.ok(message !== undefined);
      await inbox.organize(message, gmailAction.move(destination, view));
      expect(gmail.modifies.at(-1)).toStrictEqual({
        id,
        add: [destination],
        remove: ['INBOX'],
      });
      expect(gmail.labelsOf(id)).toContain(destination);
      expect(gmail.labelsOf(id)).toContain(kept);
    },
  );

  it('keeps a cached Archive row when another IMAP connection searches history with the same ID', async () => {
    expect.hasAssertions();
    const first = createSyntheticImap();
    const second = createSyntheticImap({ address: 'second@example.invalid' });
    const inbox = createImapInbox(first.native);
    const stores = [
      { id: 'first', provider: 'imap' as const, inbox },
      {
        id: 'second',
        provider: 'imap' as const,
        inbox: createImapInbox(second.native),
      },
    ];
    first.addFolder('Archive', ['archive']);
    second.addFolder('Archive', ['archive']);
    // Both folders start at the same UID. Only the first connection has 200 newer messages.
    first.deliver('Archive', { subject: 'History' });
    second.deliver('Archive', { subject: 'Cached' });
    for (let index = 0; index < 200; index += 1) {
      first.deliver('Archive', { subject: `Recent ${index}` });
    }
    const { entries } = await downloadedArchive(stores);
    const row = ({ mailbox, message }: (typeof entries)[number]) => [
      mailbox.id,
      message.id,
      message.subject,
    ];
    const before = entries.map(row);
    expect(before).toHaveLength(201);
    const id = entries.at(-1)?.message.id;
    const reads = () => [first.server.reads.length, second.server.reads.length];
    const initialReads = reads();

    const end = inbox.searchHistory('Archive');
    await inbox.showOlder('Archive', Infinity);
    const searched = unifiedMailbox(snapshot(stores), 'ARCHIVE').entries;
    expect(searched.map(row)).toStrictEqual([
      ...before.slice(0, -1),
      ['first', id, 'History'],
      ['second', id, 'Cached'],
    ]);
    expect(
      withoutSearchOnly(searched, () => 'Archive', false).map(row),
    ).toStrictEqual(before);

    end();
    expect(
      unifiedMailbox(snapshot(stores), 'ARCHIVE').entries.map(row),
    ).toStrictEqual(before);
    expect(reads()).toStrictEqual(initialReads);
  });

  it('leaves out of search only the row of the folder whose search leaves it out (#3958)', async () => {
    expect.hasAssertions();
    const graph = createSyntheticGraph({ pageSize: 50 });
    const id = graph.deliver({ subject: 'Moved back', folder: 'inbox' });
    const inbox = createInboxStore(graph.native, {
      provider: 'microsoft-graph',
    });
    await inbox.load();
    const state = inbox.getSnapshot();
    assert.ok(state.kind === 'ready');
    const [message] = state.messages;
    assert.ok(message !== undefined);
    // Moved from Archive back to the Inbox, keeping its ID: Archive's search leaves it out.
    const mailbox = {
      id: 'graph',
      provider: 'microsoft-graph' as const,
      inbox,
      state: {
        ...state,
        views: [
          {
            label: 'Archive',
            messages: [message],
            status: 'current' as const,
            searchLeft: [id],
          },
        ],
      },
    };
    const entries = [
      { mailbox, message, folder: 'Archive' },
      { mailbox, message, folder: 'INBOX' },
    ];
    inbox.forget();

    expect(withoutSearchLeft(entries, () => 'Archive')).toStrictEqual([
      entries[1],
    ]);
  });

  it('moves Microsoft Sent mail out of its source folder', async () => {
    expect.hasAssertions();
    const graph = createSyntheticGraph();
    const destination = graph.createFolder('Receipts');
    const id = graph.deliver({ subject: 'Sent receipt', folder: 'sentitems' });
    const inbox = createInboxStore(graph.native, {
      provider: 'microsoft-graph',
    });
    await inbox.load();
    await inbox.openView('SENT');
    const state = inbox.getSnapshot();
    assert.ok(state.kind === 'ready');
    const message = viewMessage(state, id, 'SENT');
    assert.ok(message !== undefined);
    assert.ok(message.labels !== undefined);
    const action = gmailAction.move(destination, 'SENT', 'microsoft-graph');
    expect(leavesView('SENT', message.labels, action)).toBe(true);
    await inbox.organize(message, action);
    const after = inbox.getSnapshot();
    assert.ok(after.kind === 'ready');
    expect(viewMessage(after, id, 'SENT')).toBeUndefined();
    expect(graph.folderOf(id)).toBe(destination);
  });

  it('lists one row per Thread of a connection, and IMAP mail and other connections apart', async () => {
    expect.hasAssertions();
    const { gmail, graph, imap, stores } = await connections();
    const work = createSyntheticGmail({ address: 'work@example.invalid' });
    stores.push({
      id: 'work',
      provider: 'gmail',
      inbox: createInboxStore(work.native),
    });
    const thread = 'plans';
    // A Thread with archived unread mail, a read reply in the Inbox and the person's Sent reply.
    gmail.archive(gmail.deliver({ subject: 'Plans', thread, at: minute(1) }));
    gmail.deliver({
      subject: 'Re: Plans',
      thread,
      unread: false,
      at: minute(4),
    });
    const sent = gmail.deliver({
      subject: 'Re: Plans, sent',
      thread,
      unread: false,
      at: minute(6),
    });
    gmail.archive(sent);
    gmail.setLabel(sent, 'SENT', true);
    // Same subject, or the same Thread ID in another connection, is not the same Thread.
    gmail.deliver({ subject: 'Plans', unread: false, at: minute(2) });
    work.deliver({ subject: 'Plans', thread, unread: false, at: minute(8) });
    // Graph uses the same ID as Gmail, across Inbox, Sent Items and Deleted Items.
    graph.deliver({ subject: 'Plans', conversation: thread, at: minute(3) });
    graph.deliver({
      subject: 'Outlook reply',
      conversation: thread,
      folder: 'sentitems',
      isRead: true,
      at: minute(9),
    });
    graph.deliver({
      conversation: thread,
      folder: 'deleteditems',
      at: minute(10),
    });
    graph.deliver({ subject: 'Plans', conversation: '', at: minute(11) });
    graph.deliver({
      subject: 'Plans',
      conversation: '',
      isRead: true,
      at: minute(12),
    });
    imap.deliver('INBOX', { subject: 'Plans', received: minute(5) });
    imap.deliver('INBOX', {
      subject: 'Plans',
      flags: [String.raw`\Seen`],
      received: minute(7),
    });
    for (const { inbox } of stores) {
      await inbox.load();
    }

    const list = await opened(stores, allMail);
    expect(
      threadRows(list.entries).map(({ entry, count, unread }) => [
        entry.mailbox.id,
        entry.message.subject,
        count,
        unread,
      ]),
    ).toStrictEqual([
      ['graph', 'Plans', 1, false],
      ['graph', 'Plans', 1, true],
      ['graph', 'Outlook reply', 2, true],
      ['work', 'Plans', 1, false],
      ['imap', 'Plans', 1, false],
      ['gmail', 'Re: Plans, sent', 3, true],
      ['imap', 'Plans', 1, true],
      ['gmail', 'Plans', 1, false],
    ]);
    // A message listed twice, as under two labels, counts once.
    expect(
      threadRows([...list.entries, ...list.entries]).map(({ count }) => count),
    ).toStrictEqual([1, 1, 2, 1, 1, 3, 1, 1]);
    // A stale folder can still list a message as unread after it was read elsewhere.
    const stale = list.entries.map(({ mailbox, message }) => ({
      mailbox,
      message: { ...message, unread: true },
    }));
    expect(threadRows([...list.entries, ...stale], false)).toStrictEqual(
      list.entries.map((entry) => ({
        entry,
        count: 1,
        unread: entry.message.unread,
      })),
    );
    expect(threadRows([])).toStrictEqual([]);
  });

  it('groups IMAP mail by the Thread its Message-IDs name, across folders but not connections', async () => {
    expect.hasAssertions();
    const { imap, stores } = await connections();
    const other = createSyntheticImap({ address: 'other@example.invalid' });
    other.addFolder('Sent Messages', ['sent']);
    other.addFolder('Junk', ['junk']);
    other.addFolder('Deleted Messages', ['trash']);
    stores.push({
      id: 'other',
      provider: 'imap',
      inbox: createImapInbox(other.native),
    });
    const root = '<plans.1@example.invalid>';
    // The received reply has no In-Reply-To and names the root after a malformed ID.
    imap.deliver('INBOX', {
      subject: 'Plans',
      messageId: root,
      received: minute(1),
    });
    imap.deliver('INBOX', {
      subject: 'Re: Plans',
      messageId: '<plans.2@example.invalid>',
      raw: `References: <.bad@example.invalid> ${root} <later@example.invalid>\r\n\r\n`,
      flags: [String.raw`\Seen`],
      received: minute(3),
    });
    imap.deliver('Sent Messages', {
      subject: 'Re: Plans, sent',
      messageId: '<plans.3@example.invalid>',
      inReplyTo: '<plans.2@example.invalid>',
      references: [root],
      flags: [String.raw`\Seen`],
      received: minute(5),
      recipients: ['sender@example.invalid'],
    });
    // The same subject without ids, and the same root in another connection, stay apart.
    imap.deliver('INBOX', {
      subject: 'Plans',
      flags: [String.raw`\Seen`],
      received: minute(4),
    });
    other.deliver('INBOX', {
      subject: 'Re: Plans',
      references: [root],
      flags: [String.raw`\Seen`],
      received: minute(6),
    });
    // A malformed first reference, its local part starting with a dot, is passed over for the
    // message it replies to.
    imap.deliver('INBOX', {
      subject: 'Budget',
      messageId: '<budget.1@example.invalid>',
      flags: [String.raw`\Seen`],
      received: minute(2),
    });
    imap.deliver('INBOX', {
      subject: 'Re: Budget',
      references: ['<.budget@example.invalid>'],
      inReplyTo: '<budget.1@example.invalid>',
      flags: [String.raw`\Seen`],
      received: minute(7),
    });
    for (const { inbox } of stores) {
      await inbox.load();
    }

    const list = await opened(stores, allMail);
    const threads = threadRows(list.entries);
    expect(
      threads.map(({ entry, count, unread }) => [
        entry.mailbox.id,
        entry.message.subject,
        count,
        unread,
      ]),
    ).toStrictEqual([
      ['imap', 'Re: Budget', 2, false],
      ['other', 'Re: Plans', 1, false],
      ['imap', 'Re: Plans, sent', 3, true],
      ['imap', 'Plans', 1, false],
    ]);
    // An IMAP Pin stays on its message, which its move receipts follow.
    const sent = threads[2]?.entry.message;
    assert.ok(sent !== undefined);
    expect(pinnedThread(sent)).toBe(sent.id);
  });
});
