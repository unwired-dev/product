import * as Base64Url from 'effect/encoding/Base64Url';

import type { GmailMessage } from '../src/inbox-store.ts';

import { gmailAction, restoreAfter, resultView } from '../src/gmail-actions.ts';
import { createInboxStore, threadMessages } from '../src/inbox-store.ts';
import { createGmailSearch, createMailboxes } from '../src/mailboxes.ts';
import { createRegistration, defaultProfile } from '../src/registration.ts';
import {
  createSyntheticGmail,
  syntheticConnections,
} from '../src/testing/gmail-mailbox.ts';
import { createSyntheticGraph } from '../src/testing/graph-mailbox.ts';
import { createRegistrationScenario } from '../src/testing/registration-scenarios.ts';
import { syntheticMailboxes } from '../src/testing/registration-vault.ts';
import { present, ready } from './expectations.ts';
import { pauseGate } from './pause-gate-fixture.ts';

type Graph = ReturnType<typeof createSyntheticGraph>;
type Inbox = ReturnType<typeof createInboxStore>;

// A search page that found messages.
const results = (page: Awaited<ReturnType<Inbox['searchGmail']>>) => {
  if (page?.kind !== 'found') {
    throw new Error('Expected search results');
  }
  return page;
};

const message = (inbox: Inbox, id: string): GmailMessage =>
  present(
    ready(inbox.getSnapshot()).messages.find((each) => each.id === id),
    `message ${id} in the Inbox`,
  );

const ids = (inbox: Inbox) =>
  ready(inbox.getSnapshot()).messages.map(({ id }) => id);

// An Outlook category's label: CATEGORY_ and its name in base64url.
const categoryLabels = (names: readonly string[]) =>
  names.map((name) => `CATEGORY_${Base64Url.encode(name)}`);

const microsoftInbox = (graph: Graph) =>
  createInboxStore(graph.native, { provider: 'microsoft-graph' });

// A loaded Inbox over `graph`, except that the first search's answer, read at once, arrives only
// after `release`.
const heldSearch = async (graph: Graph) => {
  const held = Promise.withResolvers<undefined>();
  let waiting = true;
  const native: Graph['native'] = {
    ...graph.native,
    graphRequest: async (url, owner) => {
      const answer = graph.native.graphRequest(url, owner);
      const first = waiting && new URL(url).searchParams.has('$search');
      waiting &&= !first;
      await (first ? held.promise : undefined);
      return answer;
    },
  };
  const inbox = createInboxStore(native, { provider: 'microsoft-graph' });
  await inbox.load();
  return { inbox, release: () => held.resolve(undefined) };
};

// Graph as `graph` answers it, except that a change, applied at once, is confirmed only after
// `release`; `applied` settles once Graph has it, and `searches` counts search requests.
const heldChange = (graph: Graph) => {
  const gate = pauseGate();
  let searches = 0;
  const native: Graph['native'] = {
    ...graph.native,
    graphRequest: (url, owner) => {
      searches += Number(new URL(url).searchParams.has('$search'));
      return graph.native.graphRequest(url, owner);
    },
    graphModify: async (request) => {
      const answer = await graph.native.graphModify(request);
      await gate.pass();
      return answer;
    },
  };
  return {
    native,
    applied: gate.reached,
    release: gate.open,
    searches: () => searches,
  };
};

const opened = async (graph: Graph) => {
  const inbox = microsoftInbox(graph);
  await inbox.load();
  return inbox;
};

describe('organizing Microsoft mail through Graph', () => {
  it('refills a full Inbox after a confirmed archive and still allows Undo', async () => {
    expect.hasAssertions();
    const graph = createSyntheticGraph({ messages: 201, pageSize: 50 });
    const inbox = await opened(graph);
    const target = present(ready(inbox.getSnapshot()).messages[0], 'a message');
    await inbox.organize(target, gmailAction.archive);
    expect(ids(inbox)).toHaveLength(200);
    expect(ids(inbox)).not.toContain(target.id);
    const relaunched = await opened(graph);
    expect(ids(relaunched)).toHaveLength(200);
    await inbox.organize(
      target,
      present(restoreAfter(gmailAction.archive, target.labels), 'Undo'),
    );
    expect(ids(inbox)).toHaveLength(200);
    expect(ids(inbox)).toContain(target.id);
  });

  it('moves mail between Graph folders and changes read state, through an outage and relaunch', async () => {
    /* oxlint-disable vitest/max-expects -- One journey follows each change through an outage, relaunch and Undo. */
    expect.hasAssertions();
    const graph = createSyntheticGraph({ messages: 5 });
    const travel = graph.createFolder('Travel');
    // A v1 cache without folder paths acquires them even when folder IDs and names are unchanged.
    const cache = await graph.native.openMailbox();
    await graph.native.commitMailbox(
      cache,
      cache.revision,
      JSON.stringify({
        version: 1,
        messages: [],
        labels: [{ id: travel, name: 'Travel' }],
        checkpoint: { kind: 'graph-listing' },
      }),
    );
    const inbox = await opened(graph);
    // Move to offers the mailbox's own folders, not its well-known ones.
    expect(ready(inbox.getSnapshot()).labels).toStrictEqual([
      { id: travel, name: 'Travel', path: ['Travel'], inboxPath: false },
    ]);
    const [read = '', archived = '', trashed = '', junk = '', moved = ''] =
      ids(inbox);

    // Graph cannot be reached: the change shows at once and waits, saved on this device.
    graph.failModify({ code: 'unavailable' });
    const reading = inbox.organize(message(inbox, read), gmailAction.read);
    expect(message(inbox, read).unread).toBe(false);
    await reading;
    expect(ready(inbox.getSnapshot())).toMatchObject({
      sync: 'retry',
      pending: 1,
    });

    // A relaunch sends the saved change again, and Graph's reply settles it.
    const relaunched = await opened(graph);
    expect(ready(relaunched.getSnapshot()).labels).toStrictEqual(
      ready(inbox.getSnapshot()).labels,
    );
    expect(ready(relaunched.getSnapshot())).toMatchObject({
      sync: 'current',
      pending: 0,
    });
    expect(message(relaunched, read).labels).toStrictEqual(['INBOX']);
    expect(graph.modifies).toStrictEqual([
      { message: read, read: true },
      { message: read, read: true },
    ]);

    await relaunched.organize(
      message(relaunched, archived),
      gmailAction.archive,
    );
    await relaunched.organize(message(relaunched, trashed), gmailAction.trash);
    await relaunched.organize(message(relaunched, junk), gmailAction.spam);
    await relaunched.organize(
      message(relaunched, moved),
      gmailAction.move(travel),
    );
    expect([archived, trashed, junk, moved].map(graph.folderOf)).toStrictEqual([
      'archive',
      'deleteditems',
      'junkemail',
      travel,
    ]);
    expect(ids(relaunched)).toStrictEqual([read]);

    // Undo moves the message back to the Inbox.
    const notice = present(ready(relaunched.getSnapshot()).notice, 'a move');
    await relaunched.organize(
      notice.message,
      present(restoreAfter(notice.action, notice.message.labels), 'Undo'),
    );
    expect(graph.folderOf(moved)).toBe('inbox');
    expect(ids(relaunched)).toStrictEqual([read, moved]);
    expect(graph.modifies.slice(2)).toStrictEqual([
      { message: archived, folder: 'archive' },
      { message: trashed, folder: 'deleteditems' },
      { message: junk, folder: 'junkemail' },
      { message: moved, folder: travel },
      { message: moved, folder: 'inbox' },
    ]);
  });

  it('never sends what a Mail Rule of the Swift apps left waiting', async () => {
    expect.hasAssertions();
    const graph = createSyntheticGraph({ messages: 2 });
    const inbox = await opened(graph);
    const [target = '', other = ''] = ids(inbox);
    graph.failModify({ code: 'unavailable' });
    await inbox.organize(message(inbox, target), gmailAction.archive);
    const cache = await graph.native.openMailbox();
    await graph.native.commitMailbox(
      cache,
      cache.revision,
      String(cache.document).replace(
        '"pending":[{',
        '"pending":[{"rule":{"read":"no","version":"1"},',
      ),
    );
    const sent = graph.modifies.length;

    const relaunched = await opened(graph);

    expect(ready(relaunched.getSnapshot()).pending).toBe(0);
    expect(ids(relaunched)).toStrictEqual([target, other]);
    expect(graph.folderOf(target)).toBe('inbox');
    expect(graph.modifies).toHaveLength(sent);
  });

  it('archives once after a lost reply, without moving the message twice', async () => {
    expect.hasAssertions();
    const graph = createSyntheticGraph({ messages: 2 });
    const inbox = await opened(graph);
    const [target = '', other = ''] = ids(inbox);
    graph.failModify({ lost: true });

    await inbox.organize(message(inbox, target), gmailAction.archive);
    expect(ready(inbox.getSnapshot()).pending).toBe(1);
    const relaunched = await opened(graph);

    expect(ready(relaunched.getSnapshot()).pending).toBe(0);
    expect(ids(relaunched)).toStrictEqual([other]);
    expect(graph.folderOf(target)).toBe('archive');
    expect(graph.modifies).toHaveLength(1);
  });

  it('follows an Outlook move to Deleted Items when opening an unread Sent reply', async () => {
    expect.hasAssertions();
    const graph = createSyntheticGraph();
    const conversation = 'plan';
    const original = graph.deliver({ conversation });
    const sent = graph.deliver({ conversation, folder: 'sentitems' });
    const inbox = await opened(graph);
    const thread = (id: string) => threadMessages(inbox.getSnapshot(), id);
    await inbox.findThread(original);
    const before = thread(original);
    expect(before).toMatchObject([
      { id: sent, unread: true },
      { id: original, unread: true },
    ]);

    graph.move(sent, 'deleteditems');
    await inbox.readOpened(present(before[0], 'the Sent reply'));

    expect(graph.modifies).toStrictEqual([{ message: sent, read: true }]);
    expect(thread(original)).toMatchObject([{ id: original, unread: true }]);
    expect(thread(sent)).toMatchObject([
      { id: sent, unread: false, labels: ['TRASH'] },
    ]);

    const deleted = graph.deliver({ conversation, folder: 'deleteditems' });
    await expect(inbox.findThread(sent)).resolves.toBe('complete');
    expect(thread(sent).map(({ id }) => id)).toStrictEqual([deleted, sent]);
  });

  it('recovers a lost Delete response for a Sent reply held only through Thread history', async () => {
    expect.hasAssertions();
    const graph = createSyntheticGraph();
    const conversation = 'plan';
    const original = graph.deliver({ conversation });
    const sent = graph.deliver({ conversation, folder: 'sentitems' });
    const inbox = await opened(graph);
    await inbox.findThread(original);
    const thread = threadMessages(inbox.getSnapshot(), original);
    expect(thread.map(({ id }) => id)).toStrictEqual([sent, original]);

    graph.failModify({ lost: true });
    await inbox.organize(
      present(thread[0], 'the Sent reply'),
      gmailAction.trash,
    );
    expect(ready(inbox.getSnapshot()).pending).toBe(1);
    expect(graph.folderOf(sent)).toBe('deleteditems');
    inbox.forget();

    graph.requests.length = 0;
    const reopened = await opened(graph);
    expect(graph.requests.map(({ pathname }) => pathname)).toContain(
      `/v1.0/me/messages/${sent}`,
    );
    expect(ready(reopened.getSnapshot()).pending).toBe(0);
    expect(graph.modifies).toStrictEqual([
      { message: sent, folder: 'deleteditems' },
    ]);
    expect(ids(reopened)).toStrictEqual([original]);

    await reopened.openView('TRASH');
    await expect(reopened.findThread(original)).resolves.toBe('complete');
    await expect(reopened.findThread(sent)).resolves.toBe('complete');
    expect(threadMessages(reopened.getSnapshot(), original)).toMatchObject([
      { id: original },
    ]);
    expect(threadMessages(reopened.getSnapshot(), sent)).toMatchObject([
      { id: sent },
    ]);
  });

  it('shows mail as Graph has it when a change finds the message or folder gone', async () => {
    expect.hasAssertions();
    const graph = createSyntheticGraph({ messages: 2 });
    const travel = graph.createFolder('Travel');
    const inbox = await opened(graph);
    const [deleted = '', kept = ''] = ids(inbox);

    // Deleted for good in Outlook meanwhile: Graph no longer has it, and it leaves the Inbox.
    graph.purge(deleted);
    await inbox.organize(message(inbox, deleted), gmailAction.read);
    expect(ready(inbox.getSnapshot()).notice).toMatchObject({
      kind: 'rejected',
      action: gmailAction.read,
    });
    expect(ids(inbox)).toStrictEqual([kept]);

    // A folder removed in Outlook refuses the move; the message stays where Graph has it.
    graph.deleteFolder(travel);
    await inbox.organize(message(inbox, kept), gmailAction.move(travel));
    expect(ready(inbox.getSnapshot())).toMatchObject({
      pending: 0,
      notice: { kind: 'rejected' },
    });
    expect(ids(inbox)).toStrictEqual([kept]);
    expect(graph.folderOf(kept)).toBe('inbox');
  });

  it('retries Archive when Outlook moved the message to Trash during an interrupted attempt', async () => {
    expect.hasAssertions();
    const graph = createSyntheticGraph({ messages: 1 });
    const inbox = await opened(graph);
    const [target = ''] = ids(inbox);
    graph.failModify({ status: 503 });
    await inbox.organize(message(inbox, target), gmailAction.archive);
    graph.remove(target);

    const relaunched = await opened(graph);
    expect(ready(relaunched.getSnapshot()).pending).toBe(0);
    expect(graph.folderOf(target)).toBe('archive');
    expect(graph.modifies).toHaveLength(2);
  });

  it('keeps an action pending when its Graph reply omits parentFolderId', async () => {
    expect.hasAssertions();
    const graph = createSyntheticGraph({ messages: 1 });
    const inbox = createInboxStore(
      {
        ...graph.native,
        graphModify: ({ message: id }) =>
          Promise.resolve({
            status: 200,
            body: JSON.stringify({
              id,
              isRead: true,
            }),
          }),
      },
      { provider: 'microsoft-graph' },
    );
    await inbox.load();
    const [target = ''] = ids(inbox);
    await inbox.organize(message(inbox, target), gmailAction.read);

    expect(ready(inbox.getSnapshot())).toMatchObject({
      pending: 1,
      sync: 'retry',
    });
    expect(ids(inbox)).toStrictEqual([target]);
    const relaunched = await opened(graph);
    expect(ready(relaunched.getSnapshot()).pending).toBe(0);
    expect(message(relaunched, target).unread).toBe(false);
  });

  it('keeps a change saved and asks for Microsoft again when the grant cannot organize mail', async () => {
    expect.hasAssertions();
    const graph = createSyntheticGraph({ messages: 1 });
    const inbox = await opened(graph);
    const [target = ''] = ids(inbox);

    // A connection authorized only to read mail: Graph refuses the write.
    graph.failModify({ status: 403 });
    await inbox.organize(message(inbox, target), gmailAction.trash);

    expect(ready(inbox.getSnapshot())).toMatchObject({
      sync: 'authentication',
      pending: 1,
    });
    expect(graph.folderOf(target)).toBe('inbox');
    // Once Microsoft allows organizing again, the saved change is sent.
    const authorized = await opened(graph);
    expect(ready(authorized.getSnapshot()).pending).toBe(0);
    expect(graph.folderOf(target)).toBe('deleteditems');
  });

  it('lists nested folders by their paths and says when some are left out', async () => {
    expect.hasAssertions();
    const graph = createSyntheticGraph({
      messages: 1,
      inboxName: 'Posteingang',
    });
    const travel = graph.createFolder('Travel');
    const lisbon = graph.createFolder('Lisbon', travel);
    const projects = graph.createFolder('Projects', 'inbox');
    graph.createFolder('Travel', projects);
    const inbox = await opened(graph);
    const [target = ''] = ids(inbox);

    // Equal names stay apart by their paths. Inbox ancestry is separate from localized names.
    expect(ready(inbox.getSnapshot())).toMatchObject({
      labels: [
        {
          id: projects,
          name: 'Posteingang / Projects',
          path: ['Posteingang', 'Projects'],
          inboxPath: true,
        },
        {
          name: 'Posteingang / Projects / Travel',
          path: ['Posteingang', 'Projects', 'Travel'],
          inboxPath: true,
        },
        { id: travel, name: 'Travel', path: ['Travel'], inboxPath: false },
        {
          id: lisbon,
          name: 'Travel / Lisbon',
          path: ['Travel', 'Lisbon'],
          inboxPath: false,
        },
      ],
    });
    await inbox.organize(message(inbox, target), gmailAction.move(lisbon));
    expect(graph.folderOf(target)).toBe(lisbon);

    for (let index = 0; index < 250; index += 1) {
      graph.createFolder(`Folder ${index}`);
    }
    const reopened = await opened(graph);
    const crowded = ready(reopened.getSnapshot());
    expect({
      listed: crowded.labels.length,
      limited: crowded.labelsLimited,
    }).toStrictEqual({ listed: 250, limited: true });
  });

  it('moves several messages to Archive as one change and returns them all on one Undo', async () => {
    expect.hasAssertions();
    const graph = createSyntheticGraph({ messages: 3 });
    const inbox = await opened(graph);
    const [first = '', second = '', kept = ''] = ids(inbox);
    const batch = [first, second].map((id) => message(inbox, id));
    // Graph cannot star mail, so a batch star changes nothing.
    await inbox.organizeAll(batch, gmailAction.star);
    expect(ready(inbox.getSnapshot()).notice).toBeUndefined();
    await inbox.organizeAll(batch, gmailAction.archive);
    expect(ids(inbox)).toStrictEqual([kept]);
    await inbox.undo();
    expect(ids(inbox)).toStrictEqual([first, second, kept]);
    expect(graph.modifies).toStrictEqual([
      { message: first, folder: 'archive' },
      { message: second, folder: 'archive' },
      { message: first, folder: 'inbox' },
      { message: second, folder: 'inbox' },
    ]);
  });

  it('assigns and removes Outlook categories, keeping those changed in Outlook, through an outage and relaunch', async () => {
    expect.hasAssertions();
    const graph = createSyntheticGraph({ messages: 0 });
    const target = graph.deliver({ categories: ['Planning'] });
    const inbox = await opened(graph);
    const [planning = '', finance = '', travel = '', ruzova = ''] =
      categoryLabels(['Planning', 'Finance', 'Travel', 'Růžová']);
    expect(message(inbox, target).labels).toStrictEqual([
      'INBOX',
      'UNREAD',
      planning,
    ]);

    // Outlook adds Travel after the listing. Graph can't be reached: Finance shows at once and
    // waits, saved on this device.
    graph.categorize(target, ['Planning', 'Travel']);
    graph.failModify({ code: 'unavailable' });
    await inbox.organize(message(inbox, target), gmailAction.label(finance));
    expect(message(inbox, target).labels).toContain(finance);
    expect(ready(inbox.getSnapshot())).toMatchObject({
      sync: 'retry',
      pending: 1,
    });

    // A relaunch sends it again, adding Finance only.
    const relaunched = await opened(graph);
    expect(ready(relaunched.getSnapshot()).pending).toBe(0);
    expect(graph.categoriesOf(target)).toStrictEqual([
      'Planning',
      'Travel',
      'Finance',
    ]);
    expect(message(relaunched, target).labels).toStrictEqual([
      'INBOX',
      'UNREAD',
      planning,
      travel,
      finance,
    ]);

    // Removing Planning and adding a name outside ASCII keeps the rest and the folder.
    await relaunched.organize(
      message(relaunched, target),
      gmailAction.unlabel(planning),
    );
    await relaunched.organize(
      message(relaunched, target),
      gmailAction.label(ruzova),
    );
    expect(graph.categoriesOf(target)).toStrictEqual([
      'Travel',
      'Finance',
      'Růžová',
    ]);
    expect(graph.folderOf(target)).toBe('inbox');
    expect(ids(relaunched)).toStrictEqual([target]);
    expect(graph.modifies).toStrictEqual([
      { message: target, categories: ['Planning', 'Travel', 'Finance'] },
      { message: target, categories: ['Planning', 'Travel', 'Finance'] },
      { message: target, categories: ['Travel', 'Finance'] },
      { message: target, categories: ['Travel', 'Finance', 'Růžová'] },
    ]);
    // Folders stay apart from categories: Move to still offers only folders.
    expect(ready(relaunched.getSnapshot()).labels).toStrictEqual([]);
  });

  it('leaves categories as Graph has them when a change is refused or the grant cannot organize mail', async () => {
    expect.hasAssertions();
    const graph = createSyntheticGraph({ messages: 0 });
    const kept = graph.deliver({ categories: ['Travel'] });
    const deleted = graph.deliver();
    const inbox = await opened(graph);
    const [travel = '', finance = ''] = categoryLabels(['Travel', 'Finance']);

    // Graph refuses the change for good: the message shows its categories as Graph has them.
    graph.failModify({ status: 400 });
    await inbox.organize(message(inbox, kept), gmailAction.label(finance));
    expect(ready(inbox.getSnapshot())).toMatchObject({
      pending: 0,
      notice: { kind: 'rejected' },
    });
    expect(message(inbox, kept).labels).toStrictEqual([
      'INBOX',
      'UNREAD',
      travel,
    ]);

    // Deleted for good in Outlook meanwhile: nothing is written and it leaves the Inbox.
    graph.purge(deleted);
    await inbox.organize(message(inbox, deleted), gmailAction.label(finance));
    expect(ids(inbox)).toStrictEqual([kept]);

    // A connection authorized only to read mail keeps the change until Microsoft allows it.
    graph.failModify({ status: 403 });
    await inbox.organize(message(inbox, kept), gmailAction.unlabel(travel));
    expect(ready(inbox.getSnapshot())).toMatchObject({
      sync: 'authentication',
      pending: 1,
    });
    expect(graph.categoriesOf(kept)).toStrictEqual(['Travel']);
    const authorized = await opened(graph);
    expect(ready(authorized.getSnapshot()).pending).toBe(0);
    expect(graph.categoriesOf(kept)).toStrictEqual([]);
    expect(message(authorized, kept).labels).toStrictEqual(['INBOX', 'UNREAD']);
  });

  it.each([
    { reply: 'omits categories', fields: {} },
    {
      reply: 'is about another message',
      fields: { id: 'AAMkOther=', categories: ['Other'] },
    },
  ])(
    'writes no categories while the Graph read before the change $reply',
    async ({ fields }) => {
      expect.hasAssertions();
      const graph = createSyntheticGraph({ messages: 0 });
      const target = graph.deliver({ categories: ['Travel'] });
      const inbox = await opened(graph);
      const [finance = ''] = categoryLabels(['Finance']);
      // The change's first Graph request reads the message's categories.
      const read = vi.spyOn(graph.native, 'graphRequest');
      read.mockResolvedValueOnce({
        status: 200,
        body: JSON.stringify({
          id: target,
          parentFolderId: 'AQMkFolder-inbox=',
          isRead: false,
          ...fields,
        }),
      });

      await inbox.organize(message(inbox, target), gmailAction.label(finance));
      expect(ready(inbox.getSnapshot())).toMatchObject({
        pending: 1,
        sync: 'retry',
      });
      expect(graph.modifies).toStrictEqual([]);
      const relaunched = await opened(graph);
      expect(ready(relaunched.getSnapshot()).pending).toBe(0);
      expect(graph.categoriesOf(target)).toStrictEqual(['Travel', 'Finance']);
    },
  );

  it('refuses a category change Outlook could not store without holding back later changes', async () => {
    expect.hasAssertions();
    const graph = createSyntheticGraph({ messages: 0 });
    const target = graph.deliver({ categories: ['Travel', 'x'.repeat(256)] });
    const inbox = await opened(graph);
    const [travel = '', twoLines = ''] = categoryLabels([
      'Travel',
      'Two\nlines',
    ]);

    // A name no Outlook category can have is never queued.
    await inbox.organize(message(inbox, target), gmailAction.label(twoLines));
    expect(ready(inbox.getSnapshot())).not.toHaveProperty('notice');
    // Graph reports a name longer than Outlook allows, so the list can't be written back: removing
    // Travel is refused and the next change still goes through.
    await inbox.organize(message(inbox, target), gmailAction.unlabel(travel));
    await inbox.organize(message(inbox, target), gmailAction.read);
    expect(ready(inbox.getSnapshot()).pending).toBe(0);
    expect(graph.modifies).toStrictEqual([{ message: target, read: true }]);
    expect(graph.categoriesOf(target)).toStrictEqual([
      'Travel',
      'x'.repeat(256),
    ]);
    expect(message(inbox, target).labels).toStrictEqual(['INBOX', travel]);
  });

  it('does not offer or queue archive, trash or spam when their folders are absent', async () => {
    expect.hasAssertions();
    const graph = createSyntheticGraph({ messages: 1 });
    graph.withoutFolder('archive');
    graph.withoutFolder('deleteditems');
    graph.withoutFolder('junkemail');
    const inbox = await opened(graph);
    const [target = ''] = ids(inbox);
    for (const action of [
      gmailAction.archive,
      gmailAction.trash,
      gmailAction.spam,
    ]) {
      expect(ready(inbox.getSnapshot()).unavailableActions).toContain(
        action.kind,
      );
      await inbox.organize(message(inbox, target), action);
    }
    expect(ready(inbox.getSnapshot()).pending).toBe(0);
    expect(graph.modifies).toStrictEqual([]);
  });

  it('searches every folder, labels results by where they are, and continues on the next page', async () => {
    expect.hasAssertions();
    const graph = createSyntheticGraph({ pageSize: 1 });
    const inboxed = graph.deliver({ subject: 'Quarterly plan', isRead: true });
    const archived = graph.deliver({ subject: 'Quarterly review' });
    const inbox = await opened(graph);
    await inbox.organize(message(inbox, archived), gmailAction.archive);

    // The query reaches Graph quoted, with its own quote escaped.
    await expect(
      inbox.searchGmail('quarterly "plan', undefined),
    ).resolves.toStrictEqual({ kind: 'found', messages: [] });
    const page = results(await inbox.searchGmail('quarterly', undefined));
    const next = results(await inbox.searchGmail('quarterly', page.next));
    expect({
      searches: graph.searches,
      found: [...page.messages, ...next.messages].map(({ id, labels }) => [
        id,
        labels,
      ]),
    }).toStrictEqual({
      searches: [String.raw`"quarterly \"plan"`, '"quarterly"', '"quarterly"'],
      found: [
        [archived, ['ARCHIVE', 'UNREAD']],
        [inboxed, ['INBOX']],
      ],
    });
    // A page token this Inbox never issued reaches no provider.
    const before = graph.requests.length;
    await expect(
      inbox.searchGmail('quarterly', 'https://example.invalid/me/messages'),
    ).resolves.toStrictEqual({ kind: 'unavailable', reason: 'failed' });
    expect(graph.requests).toHaveLength(before);
  });

  it('narrows the search by has:attachment, after: and before: as KQL, and sends other fields as typed', async () => {
    expect.hasAssertions();
    const graph = createSyntheticGraph();
    const file = {
      name: 'plan.pdf',
      contentType: 'application/pdf',
      bytes: [1],
      isInline: false,
    };
    const at = (day: number) => Date.UTC(2026, 9, day, 12);
    const deliver = (day: number, attachments = [file]) =>
      graph.deliver({ subject: 'Quarterly plan', at: at(day), attachments });
    deliver(1);
    const wanted = deliver(2);
    deliver(2, []);
    deliver(2, [{ ...file, isInline: true }]);
    deliver(3);
    const inbox = await opened(graph);
    const found = async (query: string) =>
      results(await inbox.searchGmail(query, undefined)).messages.map(
        ({ id }) => id,
      );

    await expect(
      found(
        'Has:Attachment after:2026-10-02 before:2026/10/3 from:rowan quarterly',
      ),
    ).resolves.toStrictEqual([wanted]);
    // An unknown field or a day that does not exist reaches Graph as typed, matching nothing.
    await expect(
      found('has:pdf after:2026-02-30 quarterly'),
    ).resolves.toStrictEqual([]);
    // KQL typed as such stays where it was typed.
    await expect(
      found('received>=2026-10-03 AND quarterly before:2026-10-03'),
    ).resolves.toStrictEqual([]);
    // A quoted phrase goes as typed.
    await found('subject:"plan after:2026-10-01"');
    expect(graph.searches).toStrictEqual([
      '"hasAttachments:true from:rowan quarterly (received>=2026-10-02 AND received<2026-10-03)"',
      '"has:pdf after:2026-02-30 quarterly"',
      '"received>=2026-10-03 AND quarterly received<2026-10-03"',
      String.raw`"subject:\"plan after:2026-10-01\""`,
    ]);
  });

  it('organizes a result outside the Inbox as its folder does, and holds it in Deleted Items once deleted', async () => {
    expect.hasAssertions();
    const graph = createSyntheticGraph();
    const archived = graph.deliver({ subject: 'Quarterly review' });
    const inbox = await opened(graph);
    await inbox.organize(message(inbox, archived), gmailAction.archive);
    const [found] = results(await inbox.searchGmail('quarterly')).messages;
    const result = present(found, 'the archived result');
    const view = resultView(result, 'microsoft-graph');
    expect(view).toBe('ARCHIVE');
    const held = () =>
      ready(inbox.getSnapshot()).found?.find(({ id }) => id === archived);

    await inbox.organize(result, gmailAction.read);
    expect(held()?.labels).toStrictEqual(['ARCHIVE']);
    await inbox.organize(present(held(), 'the read result'), gmailAction.trash);
    expect(held()?.labels).toContain('TRASH');

    // Undo returns it to its folder, not to the Inbox.
    await inbox.undo();
    expect(graph.folderOf(archived)).toBe('archive');
    expect(held()?.labels).toStrictEqual(['ARCHIVE']);
  });

  it('returns mail to the Inbox when Graph did not name its folder', () => {
    expect.hasAssertions();
    expect(
      restoreAfter(gmailAction.trash, ['UNREAD'], 'microsoft-graph'),
    ).toMatchObject({ add: ['INBOX'], remove: ['TRASH'] });
  });

  it('keeps a result deleted here in Deleted Items when an older search answer arrives afterwards', async () => {
    expect.hasAssertions();
    const graph = createSyntheticGraph();
    const id = graph.deliver({ subject: 'Quarterly review' });
    const { inbox, release } = await heldSearch(graph);
    const searching = inbox.searchGmail('quarterly');
    await inbox.organize(message(inbox, id), gmailAction.trash);
    release();
    await searching;
    expect(
      ready(inbox.getSnapshot()).found?.find((each) => each.id === id)?.labels,
    ).toContain('TRASH');
  });

  it('lists a result read here while its search answer was on its way, as read', async () => {
    expect.hasAssertions();
    const graph = createSyntheticGraph();
    const id = graph.deliver({ subject: 'Quarterly review' });
    const { inbox, release } = await heldSearch(graph);
    const searching = inbox.searchGmail('quarterly');
    await inbox.organize(message(inbox, id), gmailAction.read);
    release();
    await searching;
    expect(
      ready(inbox.getSnapshot()).found?.find((each) => each.id === id)?.unread,
    ).toBe(false);
  });

  it('keeps what a newer search found when an older answer arrives after it', async () => {
    expect.hasAssertions();
    const graph = createSyntheticGraph();
    const id = graph.deliver({ subject: 'Quarterly review' });
    const { inbox, release } = await heldSearch(graph);
    const older = inbox.searchGmail('quarterly');
    // Archived on another device, which a newer search, started with nothing observed meanwhile,
    // finds.
    graph.move(id, 'archive');
    await inbox.searchGmail('quarterly');
    release();
    await older;
    const result = ready(inbox.getSnapshot()).found?.find(
      (each) => each.id === id,
    );
    expect(resultView(present(result, 'the result'), 'microsoft-graph')).toBe(
      'ARCHIVE',
    );
  });

  it('holds a result first found by an answer that arrives after it was archived, so Undo returns it', async () => {
    expect.hasAssertions();
    const graph = createSyntheticGraph();
    const id = graph.deliver({ subject: 'Quarterly review' });
    const { inbox, release } = await heldSearch(graph);
    const searching = inbox.searchGmail('quarterly');
    await inbox.organize(message(inbox, id), gmailAction.archive);
    release();
    await searching;
    const result = () =>
      present(
        ready(inbox.getSnapshot()).found?.find((each) => each.id === id),
        'the result',
      );
    expect(resultView(result(), 'microsoft-graph')).toBe('ARCHIVE');
    await inbox.undo();
    expect(resultView(result(), 'microsoft-graph')).toBe('INBOX');
  });

  it('keeps a deleted result in Deleted Items when a later search answered before Graph confirmed the move', async () => {
    expect.hasAssertions();
    const graph = createSyntheticGraph();
    const archived = graph.deliver({ subject: 'Quarterly review' });
    const inbox = await opened(graph);
    await inbox.organize(message(inbox, archived), gmailAction.archive);
    const change = heldChange(graph);
    const searching = createInboxStore(change.native, {
      provider: 'microsoft-graph',
    });
    await searching.load();
    const [found] = results(await searching.searchGmail('quarterly')).messages;
    const trashing = searching.organize(
      present(found, 'the archived result'),
      gmailAction.trash,
    );
    await change.applied;
    // The later search is asked again once Graph confirms the move.
    const later = searching.searchGmail('quarterly');
    await vi.waitFor(() => {
      expect(change.searches()).toBe(2);
    });
    change.release();
    await trashing;
    await later;
    expect(change.searches()).toBe(3);
    expect(
      ready(searching.getSnapshot()).found?.find(({ id }) => id === archived)
        ?.labels,
    ).toContain('TRASH');
  });

  it('keeps a move seen in an incomplete Thread read when an older search arrives', async () => {
    expect.hasAssertions();
    const graph = createSyntheticGraph();
    const conversation = 'plan';
    const original = graph.deliver({ conversation });
    const reply = {
      conversation,
      subject: 'Quarterly review',
      folder: 'sentitems',
    };
    const moved = graph.deliver(reply);
    // The second Sent reply falls just beyond the 100 messages Graph returns.
    for (let i = 0; i < 98; i += 1) {
      graph.deliver({ conversation, folder: 'deleteditems' });
    }
    const omitted = graph.deliver(reply);
    const { inbox, release } = await heldSearch(graph);
    const thread = () =>
      threadMessages(inbox.getSnapshot(), original).map(({ id }) => id);

    const searching = inbox.searchGmail('quarterly');
    await vi.waitFor(() => expect(graph.searches).toHaveLength(1));
    graph.move(moved, 'deleteditems');
    await expect(inbox.findThread(original)).resolves.toBe('incomplete');
    release();
    await searching;
    expect(thread()).toStrictEqual([omitted, original]);

    graph.move(moved, 'sentitems');
    await inbox.searchGmail('quarterly');
    expect(thread()).toStrictEqual([omitted, moved, original]);
  });

  it('leaves a Thread message a later Thread read no longer found out of an older search', async () => {
    expect.hasAssertions();
    const graph = createSyntheticGraph();
    const kept = graph.deliver({
      subject: 'Quarterly review',
      folder: 'archive',
      conversation: 'plan',
    });
    const removed = graph.deliver({
      subject: 'Quarterly review notes',
      folder: 'archive',
      conversation: 'plan',
    });
    const { inbox, release } = await heldSearch(graph);
    const searching = inbox.searchGmail('quarterly');
    await inbox.searchGmail('quarterly');
    // The first search answered both archived messages; before its answer arrives, another
    // client deletes one and a complete Thread read no longer finds it.
    graph.purge(removed);
    await expect(inbox.findThread(kept)).resolves.toBe('complete');
    release();
    await searching;
    expect(ready(inbox.getSnapshot()).found?.map(({ id }) => id)).toStrictEqual(
      [kept],
    );
  });

  it('sends each change only to the connection that showed the message', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail({ address: 'other@example.invalid' });
    const graph = createSyntheticGraph();
    gmail.deliver({ subject: 'From Gmail' });
    graph.deliver({ subject: 'From Outlook' });
    const synthetic = await createRegistrationScenario('registration-success');
    const registration = createRegistration(synthetic.vault);
    await registration.register('apple');
    await registration.addMailbox('microsoft-graph');
    await registration.addMailbox('gmail', true);
    const mailboxes = createMailboxes(
      syntheticConnections({
        [syntheticMailboxes['other@example.invalid']]: gmail,
        [syntheticMailboxes['casey@example.invalid']]: graph,
      }),
      registration,
    );
    await mailboxes.load();
    const [microsoft, google] = mailboxes.getSnapshot();
    const outlook = present(microsoft, 'the Microsoft mailbox').inbox;
    const gmailInbox = present(google, 'the Gmail mailbox').inbox;
    const [fromOutlook = ''] = ids(outlook);
    const [fromGmail = ''] = ids(gmailInbox);

    await outlook.organize(message(outlook, fromOutlook), gmailAction.read);
    await gmailInbox.organize(
      message(gmailInbox, fromGmail),
      gmailAction.archive,
    );
    // A message shown by one connection is never organized through another.
    await gmailInbox.organize(message(outlook, fromOutlook), gmailAction.trash);

    expect(graph.modifies).toStrictEqual([
      { message: fromOutlook, read: true },
    ]);
    expect(gmail.modifies).toStrictEqual([
      { id: fromGmail, add: [], remove: ['INBOX'] },
    ]);
    const search = createGmailSearch(mailboxes.getSnapshot(), 'From', {
      profile: defaultProfile,
    });
    await search.search();
    expect(
      search
        .getSnapshot()
        .found?.results.map(({ mailbox, message: found }) => [
          mailbox.provider,
          found.subject,
        ]),
    ).toStrictEqual(
      expect.arrayContaining([
        ['microsoft-graph', 'From Outlook'],
        ['gmail', 'From Gmail'],
      ]),
    );
  });
});
