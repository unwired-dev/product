import type {
  GmailInboxState,
  GmailView,
} from '@private-email/mail-core/inbox-store';

import { gmailAction } from '@private-email/mail-core/gmail-actions';
import { inboxFolder } from '@private-email/mail-core/imap-inbox';
import { createInboxStore } from '@private-email/mail-core/inbox-store';
import {
  gmailViewName,
  mailboxSidebar,
} from '@private-email/mail-core/mailboxes';
import { defaultProfile } from '@private-email/mail-core/registration';
import { createSyntheticGraph } from '@private-email/mail-core/testing/graph-mailbox';

type Graph = ReturnType<typeof createSyntheticGraph>;
type Inbox = ReturnType<typeof createInboxStore>;

const ready = (state: GmailInboxState) => {
  if (state.kind !== 'ready') {
    throw new Error(`Expected a ready Inbox, received ${state.kind}`);
  }
  return state;
};

const view = (inbox: Inbox, label: string): GmailView => {
  const found = ready(inbox.getSnapshot()).views?.find(
    (entry) => entry.label === label,
  );
  if (found === undefined) {
    throw new Error(`View ${label} is not open`);
  }
  return found;
};

const ids = (messages: ReadonlyArray<Readonly<{ id: string }>>) =>
  messages.map(({ id }) => id);

const first = <A>(messages: readonly A[]): A => {
  const [message] = messages;
  if (message === undefined) {
    throw new Error('Expected a listed message');
  }
  return message;
};

const opened = async (native: Graph['native']) => {
  const inbox = createInboxStore(native, { provider: 'microsoft-graph' });
  await inbox.load();
  return inbox;
};

const openViews = (inbox: Inbox) =>
  ready(inbox.getSnapshot()).views?.map(({ label }) => label);

// The folder rows the sidebar shows for the mailbox.
const sidebarFolders = (inbox: Inbox) =>
  mailboxSidebar({
    mailboxes: [
      {
        id: 'casey',
        provider: 'microsoft-graph',
        state: inbox.getSnapshot(),
      },
    ],
    connections: [],
    profile: defaultProfile,
    view: { mailbox: 'casey' },
  }).entries.flatMap((entry) =>
    'section' in entry ? entry.section.folders.map(({ name }) => name) : [],
  );

// Full listings of a folder, apart from its delta rounds and single-message reads.
const listings = (graph: Graph, folder: string) =>
  graph.requests.filter(({ pathname }) =>
    pathname.endsWith(`/mailFolders/${folder}/messages`),
  );

// Graph answers every read of `folder` with a server error while `failing` says so.
const failingFolder = (
  graph: Graph,
  folder: string,
  failing: () => boolean,
): Graph['native'] => ({
  ...graph.native,
  graphRequest: (url, owner) =>
    failing() && decodeURIComponent(url).includes(folder)
      ? Promise.resolve({ status: 503, body: '{}' })
      : graph.native.graphRequest(url, owner),
});

// A provider throttles redundant delta polls within the same synchronization.
const throttledPolling = (
  graph: Graph,
  read: Set<string>,
): Graph['native'] => ({
  ...graph.native,
  graphRequest: (url, owner) => {
    const repeated = read.has(url);
    read.add(url);
    return repeated && url.includes('/messages/delta?')
      ? Promise.resolve({ status: 429, body: '{}' })
      : graph.native.graphRequest(url, owner);
  },
});

const recipients = {
  to: ['maya@example.invalid', 'ben@example.invalid'],
  cc: ['MAYA@example.invalid', '/o=ExchangeLabs/cn=Recipients/cn=ben'],
  bcc: ['secret@example.invalid'],
};
const keptRecipients = [
  'maya@example.invalid',
  'ben@example.invalid',
  'secret@example.invalid',
];
// The recipients each message `messages` lists keeps, by ID.
const recipientsIn = (
  messages: ReadonlyArray<
    Readonly<{ id: string; recipients?: readonly string[] }>
  >,
) => new Map(messages.map((message) => [message.id, message.recipients]));
// The requests that asked Graph whom messages were addressed to.
const recipientReads = (graph: Graph) =>
  graph.requests.filter(
    ({ searchParams }) =>
      searchParams.get('$select')?.includes('Recipients') === true,
  );

// Graph as asked before rows kept recipients: no request selects them.
const unaddressed = (graph: Graph): Graph['native'] => ({
  ...graph.native,
  graphRequest: (url, owner) =>
    graph.native.graphRequest(
      url.replace(',toRecipients,ccRecipients,bccRecipients', ''),
      owner,
    ),
});

describe('the recipients Microsoft mail keeps on the device', () => {
  it('keeps To, Cc and Bcc of Sent Items only, through search', async () => {
    expect.hasAssertions();
    const graph = createSyntheticGraph({ pageSize: 2 });
    const projects = graph.createFolder('Projects');
    const received = graph.deliver({ subject: 'Plan', recipients });
    const filed = graph.deliver({
      subject: 'Plan',
      recipients,
      folder: projects,
    });
    const sent = graph.deliver({
      subject: 'Plan',
      recipients,
      folder: 'sentitems',
    });
    const toNobody = graph.deliver({ folder: 'sentitems' });
    const inbox = await opened(graph.native);
    await inbox.openView(projects);
    expect(recipientReads(graph)).toHaveLength(0);
    expect(
      recipientsIn([
        ...ready(inbox.getSnapshot()).messages,
        ...view(inbox, projects).messages,
      ]),
    ).toStrictEqual(
      new Map([
        [received, undefined],
        [filed, undefined],
      ]),
    );

    await inbox.openView('SENT');
    expect(recipientsIn(view(inbox, 'SENT').messages)).toStrictEqual(
      new Map([
        [toNobody, []],
        [sent, keptRecipients],
      ]),
    );
    const found = await inbox.searchGmail('Plan');
    expect(found).toMatchObject({
      messages: [{ id: sent, recipients: keptRecipients }, { id: filed }],
    });
    expect(found).not.toHaveProperty('messages[1].recipients');
  });

  it('keeps Sent recipients through delta rounds and relaunch', async () => {
    expect.hasAssertions();
    const graph = createSyntheticGraph({ pageSize: 2 });
    const sent = graph.deliver({ recipients, folder: 'sentitems' });
    const toNobody = graph.deliver({ folder: 'sentitems' });
    const inbox = await opened(graph.native);
    await inbox.openView('SENT');
    const later = graph.deliver({ recipients, folder: 'sentitems' });
    await inbox.load();
    const relaunched = await opened(graph.native);
    expect(recipientsIn(view(relaunched, 'SENT').messages)).toStrictEqual(
      new Map([
        [later, keptRecipients],
        [toNobody, []],
        [sent, keptRecipients],
      ]),
    );
  });

  it('drops them from a message moved out of Sent Items, also when its folder cannot be read again', async () => {
    expect.hasAssertions();
    const graph = createSyntheticGraph({ pageSize: 50 });
    const projects = graph.createFolder('Projects');
    const sent = graph.deliver({ recipients, folder: 'sentitems' });
    let failing = false;
    const inbox = await opened(failingFolder(graph, projects, () => failing));
    await inbox.openView(projects);
    await inbox.openView('SENT');
    failing = true;
    await inbox.organize(
      first(view(inbox, 'SENT').messages),
      gmailAction.move(projects, 'SENT', 'microsoft-graph'),
    );
    expect(graph.folderOf(sent)).toBe(projects);
    expect(recipientsIn(view(inbox, projects).messages)).toStrictEqual(
      new Map([[sent, undefined]]),
    );
    const { document } = await graph.native.openMailbox();
    expect(document).not.toContain('secret@example.invalid');
  });

  it('never reads a Sent row stored without recipients as addressed to nobody, and lists nothing again', async () => {
    expect.hasAssertions();
    const graph = createSyntheticGraph({ pageSize: 50 });
    const sent = graph.deliver({ recipients, folder: 'sentitems' });
    const older = await opened(unaddressed(graph));
    await older.openView('SENT');
    const listed = listings(graph, 'sentitems').length;
    const inbox = await opened(graph.native);
    expect(recipientsIn(view(inbox, 'SENT').messages)).toStrictEqual(
      new Map([[sent, undefined]]),
    );
    expect(listings(graph, 'sentitems')).toHaveLength(listed);
  });
});

describe('browsing Microsoft mail folders', () => {
  /* oxlint-disable vitest/max-expects -- each journey follows one folder through its changes */
  it('lists each folder from its own delta checkpoint and keeps it current through changes and relaunch', async () => {
    expect.hasAssertions();
    const graph = createSyntheticGraph({ pageSize: 50 });
    const projects = graph.createFolder('Projects');
    const launch = graph.createFolder('Launch', projects);
    const welcome = graph.deliver({ subject: 'Welcome' });
    const note = graph.deliver({
      subject: 'Sent note',
      folder: 'sentitems',
      isRead: true,
    });
    const plan = graph.deliver({ subject: 'Plan', folder: projects });
    const brief = graph.deliver({ subject: 'Brief', folder: launch });
    const offer = graph.deliver({ subject: 'Offer', folder: 'junkemail' });
    const inbox = await opened(graph.native);
    // Inbox, the well-known folders, then the mailbox's own folders by path.
    expect(sidebarFolders(inbox)).toStrictEqual([
      inboxFolder,
      'SENT',
      'ARCHIVE',
      'SPAM',
      'TRASH',
      projects,
      launch,
    ]);
    expect(
      ready(inbox.getSnapshot()).labels.map(({ name }) => name),
    ).toStrictEqual(['Projects', 'Projects / Launch']);

    await inbox.openView(projects);
    expect(view(inbox, projects)).toMatchObject({
      status: 'current',
      limited: true,
    });
    expect(view(inbox, projects).messages).toStrictEqual([
      expect.objectContaining({ id: plan, labels: [projects, 'UNREAD'] }),
    ]);
    await inbox.openView(launch);
    expect(ids(view(inbox, launch).messages)).toStrictEqual([brief]);
    await inbox.openView('SENT');
    expect(ids(view(inbox, 'SENT').messages)).toStrictEqual([note]);
    expect(openViews(inbox)).toStrictEqual(['SENT', launch, projects]);
    expect(ids(ready(inbox.getSnapshot()).messages)).toStrictEqual([welcome]);

    // Changes made in Outlook reach each saved folder through its own delta link.
    const kickoff = graph.deliver({ subject: 'Kickoff', folder: projects });
    graph.move(welcome, projects);
    graph.move(plan, launch);
    const listed = listings(graph, projects).length;
    const relaunched = await opened(graph.native);
    expect(ids(view(relaunched, projects).messages)).toStrictEqual([
      kickoff,
      welcome,
    ]);
    expect(ids(view(relaunched, launch).messages)).toStrictEqual([brief, plan]);
    expect(ready(relaunched.getSnapshot()).messages).toStrictEqual([]);
    // Relaunch read each folder's changes; none was listed again.
    expect(listings(graph, projects)).toHaveLength(listed);

    // Deleting from a folder view shows the message in Deleted Items, which restores it.
    const deleting = relaunched.organize(
      first(view(relaunched, projects).messages),
      gmailAction.trash,
    );
    expect(ids(view(relaunched, projects).messages)).toStrictEqual([welcome]);
    await deleting;
    expect(graph.folderOf(kickoff)).toBe('deleteditems');
    await relaunched.openView('TRASH');
    const deleted = first(view(relaunched, 'TRASH').messages);
    expect(deleted.id).toBe(kickoff);
    const restoring = relaunched.organize(
      deleted,
      gmailAction.restore('TRASH'),
    );
    expect(view(relaunched, 'TRASH').messages).toStrictEqual([]);
    expect(ids(ready(relaunched.getSnapshot()).messages)).toStrictEqual([
      kickoff,
    ]);
    await restoring;
    expect(graph.folderOf(kickoff)).toBe('inbox');

    // Junk Email restores to the Inbox too.
    await relaunched.openView('SPAM');
    await relaunched.organize(
      first(view(relaunched, 'SPAM').messages),
      gmailAction.restore('SPAM'),
    );
    expect(graph.folderOf(offer)).toBe('inbox');
    expect(view(relaunched, 'SPAM').messages).toStrictEqual([]);
    expect(ids(ready(relaunched.getSnapshot()).messages)).toContain(offer);
  });

  it('finishes opening a folder without polling quiet folders again, then reads their later changes', async () => {
    expect.hasAssertions();
    const graph = createSyntheticGraph({ pageSize: 1 });
    const projects = graph.createFolder('Projects');
    const travel = graph.createFolder('Travel');
    const flight = graph.deliver({ subject: 'Flight', folder: travel });
    const hotel = graph.deliver({ subject: 'Hotel', folder: travel });
    const read = new Set<string>();
    const inbox = await opened(throttledPolling(graph, read));
    read.clear();
    await inbox.openView(projects);
    read.clear();
    await inbox.openView(travel);
    expect(ready(inbox.getSnapshot()).sync).toBe('current');
    expect(view(inbox, projects).status).toBe('current');
    expect(view(inbox, travel).status).toBe('current');
    expect(ids(view(inbox, travel).messages)).toStrictEqual([hotel, flight]);

    // A new synchronization still reads changes since the quiet checkpoint.
    const plan = graph.deliver({ subject: 'Plan', folder: projects });
    read.clear();
    await inbox.load();
    expect(ready(inbox.getSnapshot()).sync).toBe('current');
    expect(ids(view(inbox, projects).messages)).toStrictEqual([plan]);
  });

  it('preserves a folder another store cached while an earlier folder-open commit waited', async () => {
    expect.hasAssertions();
    const graph = createSyntheticGraph();
    const projects = graph.createFolder('Projects');
    const travel = graph.createFolder('Travel');
    const flight = graph.deliver({ subject: 'Flight', folder: travel });
    const entered = Promise.withResolvers<undefined>();
    const release = Promise.withResolvers<undefined>();
    let holding = false;
    const slow = await opened({
      ...graph.native,
      commitMailbox: async (...args) => {
        // oxlint-disable-next-line vitest/no-conditional-in-test -- Hold one stale commit while a second store durably opens another folder.
        if (holding) {
          holding = false;
          entered.resolve(undefined);
          await release.promise;
        }
        return graph.native.commitMailbox(...args);
      },
    });
    const fast = await opened(graph.native);
    holding = true;
    const opening = slow.openView(projects);
    await entered.promise;
    try {
      await fast.openView(travel);
      expect(ids(view(fast, travel).messages)).toStrictEqual([flight]);
    } finally {
      release.resolve(undefined);
      await opening;
    }
    const relaunched = await opened(graph.native);
    expect(openViews(relaunched)).toStrictEqual([projects, travel]);
    expect(ids(view(relaunched, travel).messages)).toStrictEqual([flight]);
  });

  it('keeps a folder whose read fails with its saved messages, and drops a folder Outlook removed', async () => {
    expect.hasAssertions();
    const graph = createSyntheticGraph();
    const projects = graph.createFolder('Projects');
    const travel = graph.createFolder('Travel');
    const plan = graph.deliver({ subject: 'Plan', folder: projects });
    graph.deliver({ subject: 'Flight', folder: travel });
    let failing = false;
    const inbox = await opened(failingFolder(graph, projects, () => failing));
    await inbox.openView(projects);
    await inbox.openView(travel);
    expect(view(inbox, projects).status).toBe('current');

    failing = true;
    graph.deliver({ subject: 'Later plan', folder: projects });
    const arrival = graph.deliver({ subject: 'New arrival' });
    await inbox.load();
    // The folder that could not be read says so and keeps its saved mail; the Inbox stays current.
    expect(view(inbox, projects).status).toBe('failed');
    expect(ids(view(inbox, projects).messages)).toStrictEqual([plan]);
    expect(ready(inbox.getSnapshot()).sync).toBe('current');
    expect(ids(ready(inbox.getSnapshot()).messages)).toStrictEqual([arrival]);
    failing = false;
    await inbox.load();
    expect(view(inbox, projects).status).toBe('current');
    expect(view(inbox, projects).messages).toHaveLength(2);

    graph.deleteFolder(projects);
    await inbox.load();
    expect(openViews(inbox)).toStrictEqual([travel]);
    expect(sidebarFolders(inbox)).not.toContain(projects);
    // A window that chose the removed folder falls back to the Inbox; reopening it opens nothing.
    expect(
      gmailViewName(ready(inbox.getSnapshot()), projects, 'microsoft-graph'),
    ).toBe(inboxFolder);
    await inbox.openView(projects);
    expect(openViews(inbox)).toStrictEqual([travel]);
  });

  it('keeps a full folder full when a message leaves it', async () => {
    expect.hasAssertions();
    const graph = createSyntheticGraph({ pageSize: 50 });
    const archived = Array.from({ length: 201 }, (_, index) =>
      graph.deliver({ subject: `Archived ${index}`, folder: 'archive' }),
    );
    const inbox = await opened(graph.native);
    await inbox.openView('ARCHIVE');
    expect(view(inbox, 'ARCHIVE').messages).toHaveLength(200);
    expect(ids(view(inbox, 'ARCHIVE').messages)).not.toContain(archived[0]);
    const newest = first(view(inbox, 'ARCHIVE').messages);
    graph.restore(newest.id);
    await inbox.load();
    // The oldest message, which the folder's delta never names, fills the place the restored one left.
    expect(view(inbox, 'ARCHIVE').messages).toHaveLength(200);
    expect(ids(view(inbox, 'ARCHIVE').messages)).toContain(archived[0]);
    expect(ids(ready(inbox.getSnapshot()).messages)).toContain(newest.id);
  });

  it('reports a folder round longer than one synchronization as unfinished, then finishes it', async () => {
    expect.hasAssertions();
    const graph = createSyntheticGraph({ pageSize: 1 });
    Array.from({ length: 201 }, (_, index) =>
      graph.deliver({ subject: `Archived ${index}`, folder: 'archive' }),
    );
    const inbox = await opened(graph.native);
    await inbox.openView('ARCHIVE');
    expect(ready(inbox.getSnapshot()).sync).toBe('retry');
    expect(view(inbox, 'ARCHIVE').status).toBe('failed');
    expect(view(inbox, 'ARCHIVE').messages).toHaveLength(200);
    await inbox.load();
    expect(ready(inbox.getSnapshot()).sync).toBe('current');
    expect(view(inbox, 'ARCHIVE').status).toBe('current');
  });

  it('offers only the well-known folders the mailbox has', async () => {
    expect.hasAssertions();
    const graph = createSyntheticGraph();
    graph.withoutFolder('archive');
    const inbox = await opened(graph.native);
    expect(sidebarFolders(inbox)).toStrictEqual([
      inboxFolder,
      'SENT',
      'SPAM',
      'TRASH',
    ]);
    await inbox.openView('ARCHIVE');
    expect(openViews(inbox)).toBeUndefined();
  });
  /* oxlint-enable vitest/max-expects */
});
