import assert from 'node:assert/strict';
import { setImmediate } from 'node:timers/promises';

import type { GmailInbox } from '@private-email/mail-core/inbox-store';
import type { NativePins } from '@private-email/mail-core/pins';
import type { RegistrationSnapshot } from '@private-email/mail-core/registration';

import { gmailAction } from '@private-email/mail-core/gmail-actions';
import { createImapInbox } from '@private-email/mail-core/imap-inbox';
import {
  createInboxStore,
  threadMessages,
} from '@private-email/mail-core/inbox-store';
import { createPinsMailbox } from '@private-email/mail-core/mailboxes';
import { createPins } from '@private-email/mail-core/pins';
import { createSyntheticGmail } from '@private-email/mail-core/testing/gmail-mailbox';
import { createSyntheticGraph } from '@private-email/mail-core/testing/graph-mailbox';
import { createSyntheticImap } from '@private-email/mail-core/testing/imap-mailbox';

const day = (index: number) => Date.UTC(2026, 8, index);

// Pin storage for the signed-in `account`, which `locked` makes unreadable.
const pinStorage = () => {
  const state: {
    account: string;
    owner: string;
    revision: number;
    document: string | null;
    locked: boolean;
  } = {
    account: 'account-1',
    owner: 'account-1',
    revision: 0,
    document: null,
    locked: false,
  };
  const locked = () =>
    Promise.reject(Object.assign(new Error('locked'), { code: 'locked' }));
  const native: NativePins = {
    openPins: () =>
      state.locked
        ? locked()
        : Promise.resolve({
            owner: state.account,
            revision: state.revision,
            document: state.owner === state.account ? state.document : null,
          }),
    commitPins: (owner, expected, document) => {
      if (state.locked) {
        return locked();
      }
      Object.assign(state, { revision: expected + 1, owner, document });
      return Promise.resolve({ owner, revision: state.revision });
    },
  };
  const registration = {
    getSnapshot: () => ({
      snapshot: {
        kind: 'connected',
        productAccountId: state.account,
        signInProvider: 'google',
        mailboxes: '[]',
      } satisfies RegistrationSnapshot,
      busy: false,
      failed: false,
    }),
  };
  return { state, pins: createPins(native, registration) };
};

// Opened, with every message's metadata downloaded.
const ready = async <
  S extends Readonly<{
    load: () => Promise<unknown>;
    getSnapshot: () => Readonly<{
      kind: string;
      history?: Readonly<{ complete: boolean }> | undefined;
    }>;
  }>,
>(
  store: S,
) => {
  await store.load();
  await vi.waitFor(
    () => {
      const state = store.getSnapshot();
      expect(state.kind === 'ready' && state.history?.complete).toBe(true);
    },
    { timeout: 60_000 },
  );
  return store;
};
const gmailInbox = (
  native: Parameters<typeof createInboxStore>[0],
  provider?: 'microsoft-graph',
) => {
  const inbox = createInboxStore(
    native,
    provider === undefined ? {} : { provider },
  );
  onTestFinished(() => inbox.forget());
  return ready(inbox);
};
const imapInbox = (native: Parameters<typeof createImapInbox>[0]) => {
  const inbox = createImapInbox(native);
  onTestFinished(() => inbox.forget());
  return ready(inbox);
};

type Store = GmailInbox | ReturnType<typeof createImapInbox>;
type Shown = Readonly<{
  id: string;
  provider: 'gmail' | 'microsoft-graph' | 'imap';
  inbox: Store;
}>;

// A window's Pins mailbox over `shown`, given again as each store's state changes, as a host does.
const pinsWindow = (
  pins: Parameters<typeof createPinsMailbox>[0],
  shown: readonly Shown[],
) => {
  const changed = vi.fn<() => void>();
  const mailbox = createPinsMailbox(pins, changed);
  onTestFinished(() => {
    mailbox.dispose();
  });
  const update = () => {
    mailbox.update(
      shown.map(({ id, provider, inbox }) => ({
        id,
        provider,
        inbox,
        state: inbox.getSnapshot(),
      })),
    );
  };
  update();
  // The IDs listed, with the mailbox each is in, once the list has listed.
  const listed = async () => {
    await vi.waitFor(() => {
      expect(mailbox.listed().unlisted).toBe(false);
    });
    return mailbox
      .listed()
      .entries.map(({ mailbox: { id }, message }) => `${id} ${message.id}`);
  };
  return { mailbox, changed, update, listed };
};

// A window over `inbox` whose saved mail reads wait in `held` until released, asking for `asked`.
const heldWindow = (
  pins: Parameters<typeof createPinsMailbox>[0],
  inbox: GmailInbox,
) => {
  const held: Array<(value: undefined) => void> = [];
  const asked: string[][] = [];
  const slow: GmailInbox = {
    ...inbox,
    savedThreadMail: async (threads) => {
      asked.push([...threads]);
      const answer = await inbox.savedThreadMail(threads);
      const { promise, resolve } = Promise.withResolvers<undefined>();
      held.push(resolve);
      await promise;
      return answer;
    },
  };
  const window = pinsWindow(pins, [
    { id: 'gmail', provider: 'gmail', inbox: slow },
  ]);
  return { held, asked, window };
};

// The Thread reads `requests` shows: Gmail's `threads/…` and Graph's by `conversationId`.
const gmailThreadReads = (gmail: ReturnType<typeof createSyntheticGmail>) =>
  gmail.requests
    .filter(({ path }) => path.startsWith('threads/'))
    .map(({ path }) => path);
const graphThreadReads = (graph: ReturnType<typeof createSyntheticGraph>) =>
  graph.requests.filter((url) =>
    url.searchParams.get('$filter')?.startsWith('conversationId eq'),
  ).length;

// The second page starts with the last message of the first.
const overlapThreadPages = (
  graph: ReturnType<typeof createSyntheticGraph>,
  betweenPages: () => void,
) => {
  const request = graph.native.graphRequest;
  graph.native.graphRequest = (url, owner) => {
    const page = new URL(url);
    if (
      page.searchParams.get('$filter')?.startsWith('conversationId') &&
      page.searchParams.get('$skip') === '2'
    ) {
      betweenPages();
      page.searchParams.set('$skip', '1');
    }
    return request(page.href, owner);
  };
};

// `inbox` as a window sees it: its pinned Thread reads wait for `held`, `change` tells the window
// its store changed, and `synchronize` that it synchronized again.
const observed = (inbox: GmailInbox, held: Promise<unknown>) => {
  const listeners: Array<() => void> = [];
  let synchronizedAt = 'first';
  const change = () => {
    for (const listener of listeners) {
      listener();
    }
  };
  const seen: GmailInbox = {
    ...inbox,
    subscribe: (listener) => {
      listeners.push(listener);
      return inbox.subscribe(listener);
    },
    getSnapshot: () => {
      const state = inbox.getSnapshot();
      return state.kind === 'ready' ? { ...state, synchronizedAt } : state;
    },
    readPinnedThread: async (thread) => {
      await held;
      return inbox.readPinnedThread(thread);
    },
  };
  return {
    inbox: seen,
    change,
    synchronize: () => {
      synchronizedAt = 'second';
      change();
    },
  };
};

describe('the Pins mailbox of a window', () => {
  it("lists the saved mail of every mailbox's pinned Threads, newest first, and no other connection's", async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail();
    const first = gmail.deliver({ at: day(1), thread: 'trip' });
    const second = gmail.deliver({ at: day(4), thread: 'trip' });
    gmail.deliver({ at: day(5), thread: 'other' });
    const graph = createSyntheticGraph();
    const reply = graph.deliver({ at: day(3), conversation: 'budget' });
    graph.deliver({ at: day(6), conversation: 'trip' });
    const imap = createSyntheticImap();
    const lone = `7.${imap.deliver('INBOX', { subject: 'Lone', received: day(2) })}.INBOX`;
    imap.deliver('INBOX', { subject: 'Unpinned', received: day(7) });
    const { pins } = pinStorage();
    await pins.pin('gmail', 'trip');
    await pins.pin('outlook', 'budget');
    await pins.pin('imap', lone);
    // The same Thread in a connection of another Profile, which this window does not show.
    await pins.pin('elsewhere', 'trip');
    const shown: Shown[] = [
      {
        id: 'gmail',
        provider: 'gmail',
        inbox: await gmailInbox(gmail.native),
      },
      {
        id: 'outlook',
        provider: 'microsoft-graph',
        inbox: await gmailInbox(graph.native, 'microsoft-graph'),
      },
      { id: 'imap', provider: 'imap', inbox: await imapInbox(imap.native) },
    ];
    const window = pinsWindow(pins, shown);
    expect(window.mailbox.listed()).toMatchObject({
      entries: [],
      unlisted: true,
    });
    await expect(window.listed()).resolves.toStrictEqual([
      `gmail ${second}`,
      `outlook ${reply}`,
      `imap ${lone}`,
      `gmail ${first}`,
    ]);
    expect(window.mailbox.listed().failed).toBe(false);
    expect(window.changed).toHaveBeenCalledWith();
  });

  it('keeps saved and fetched Microsoft Threads separate when their Graph IDs match', async () => {
    expect.hasAssertions();
    const saved = createSyntheticGraph();
    const remote = createSyntheticGraph({ pageSize: 3 });
    const conversation = 'plan';
    const deliver = (graph: typeof saved, subject: string, start: number) => {
      const original = graph.deliver({ conversation, subject, at: day(start) });
      const reply = graph.deliver({
        conversation,
        subject: `Re: ${subject}`,
        at: day(start + 1),
        folder: 'sentitems',
        recipients: { to: ['maya@example.invalid'] },
      });
      return { original, reply };
    };
    const { original, reply } = deliver(saved, 'Work', 1);
    const work = await gmailInbox(saved.native, 'microsoft-graph');
    const home = await gmailInbox(remote.native, 'microsoft-graph');
    // This Thread reached the second mailbox after its last synchronization.
    expect(deliver(remote, 'Home', 3)).toStrictEqual({ original, reply });
    const draft = remote.deliver({
      conversation,
      at: day(5),
      folder: 'sentitems',
      isDraft: true,
      recipients: { to: ['maya@example.invalid'] },
    });
    const { pins } = pinStorage();
    await pins.pin('work', conversation);
    await pins.pin('home', conversation);
    const window = pinsWindow(pins, [
      { id: 'work', provider: 'microsoft-graph', inbox: work },
      { id: 'home', provider: 'microsoft-graph', inbox: home },
    ]);
    const rows = async () => {
      await window.listed();
      return window.mailbox
        .listed()
        .entries.map(({ mailbox, message, folder }) => [
          mailbox.id,
          message.id,
          folder,
          message.subject,
        ]);
    };
    const homeRows = [
      ['home', reply, 'SENT', 'Re: Home'],
      ['home', original, 'INBOX', 'Home'],
    ];
    await expect(rows()).resolves.toStrictEqual([
      ...homeRows,
      ['work', reply, 'SENT', 'Re: Work'],
      ['work', original, 'INBOX', 'Work'],
    ]);

    // Pins omits the draft even in Sent Items. The reader still has the full Thread.
    expect(threadMessages(home.getSnapshot(), reply)).toMatchObject([
      { id: draft, draft: true },
      { id: reply },
      { id: original },
    ]);

    await pins.unpin('work', conversation);
    await expect(rows()).resolves.toStrictEqual(homeRows);
    expect([graphThreadReads(saved), graphThreadReads(remote)]).toStrictEqual([
      0, 1,
    ]);
  });

  it('lists each pinned message in the folder whose actions it has', async () => {
    expect.hasAssertions();
    const graph = createSyntheticGraph();
    const filed = graph.deliver({
      at: day(1),
      conversation: 'budget',
      folder: 'archive',
    });
    const reply = graph.deliver({ at: day(2), conversation: 'budget' });
    const { pins } = pinStorage();
    await pins.pin('outlook', 'budget');
    const inbox = await gmailInbox(graph.native, 'microsoft-graph');
    await inbox.openView('ARCHIVE');
    const window = pinsWindow(pins, [
      { id: 'outlook', provider: 'microsoft-graph', inbox },
    ]);
    await window.listed();
    expect(
      window.mailbox
        .listed()
        .entries.map(({ message, folder }) => [message.id, folder]),
    ).toStrictEqual([
      [reply, 'INBOX'],
      [filed, 'ARCHIVE'],
    ]);
  });

  it('lists an unread message in the folder a change waiting for Graph moves it to', async () => {
    expect.hasAssertions();
    const graph = createSyntheticGraph();
    const unread = graph.deliver({
      at: day(1),
      conversation: 'budget',
      isRead: false,
    });
    const { pins } = pinStorage();
    await pins.pin('outlook', 'budget');
    const inbox = await gmailInbox(graph.native, 'microsoft-graph');
    const window = pinsWindow(pins, [
      { id: 'outlook', provider: 'microsoft-graph', inbox },
    ]);
    await window.listed();
    const [entry] = window.mailbox.listed().entries;
    assert.ok(entry);
    assert.ok('threadId' in entry.message);
    graph.failModify({ code: 'unavailable' });
    await inbox.organize(entry.message, gmailAction.trash);
    window.update();
    await vi.waitFor(() => {
      expect(window.mailbox.listed().entries[0]?.folder).not.toBe('INBOX');
    });
    expect(
      window.mailbox
        .listed()
        .entries.map(({ message, folder }) => [message.id, folder]),
    ).toStrictEqual([[unread, 'TRASH']]);
  });

  it('lists again after a Pin, an Unpin and new mail in a pinned Thread', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail();
    const first = gmail.deliver({ at: day(1), thread: 'trip' });
    const other = gmail.deliver({ at: day(2), thread: 'other' });
    const { pins } = pinStorage();
    const inbox = await gmailInbox(gmail.native);
    const window = pinsWindow(pins, [
      { id: 'gmail', provider: 'gmail', inbox },
    ]);
    const lists = [await window.listed()];
    await pins.pin('gmail', 'trip');
    await vi.waitFor(() => {
      expect(window.mailbox.listed().entries).toHaveLength(1);
    });
    lists.push(await window.listed());
    const later = gmail.deliver({ at: day(3), thread: 'trip' });
    await inbox.load();
    window.update();
    await vi.waitFor(() => {
      expect(window.mailbox.listed().entries).toHaveLength(2);
    });
    lists.push(await window.listed());
    await pins.unpin('gmail', 'trip');
    await pins.pin('gmail', 'other');
    await vi.waitFor(() => {
      expect(window.mailbox.listed().entries[0]?.message.id).toBe(other);
    });
    lists.push(await window.listed());
    expect(lists).toStrictEqual([
      [],
      [`gmail ${first}`],
      [`gmail ${later}`, `gmail ${first}`],
      [`gmail ${other}`],
    ]);
  });

  it('tells unreadable Pins and saved mail apart from an empty list', async () => {
    expect.hasAssertions();
    const logged = vi.spyOn(console, 'error').mockReturnValue(undefined);
    onTestFinished(() => {
      logged.mockRestore();
    });
    const gmail = createSyntheticGmail();
    const trip = gmail.deliver({ at: day(1), thread: 'trip' });
    const { state, pins } = pinStorage();
    await pins.pin('gmail', 'trip');
    const inbox = await gmailInbox(gmail.native);
    const unreadable: GmailInbox = {
      ...inbox,
      savedThreadMail: () => Promise.resolve({ kind: 'failed' }),
    };
    const failing = pinsWindow(pins, [
      { id: 'gmail', provider: 'gmail', inbox: unreadable },
    ]);
    await expect(failing.listed()).resolves.toStrictEqual([]);
    expect(failing.mailbox.listed().failed).toBe(true);
    state.locked = true;
    const locked = pinsWindow(pins, [
      { id: 'gmail', provider: 'gmail', inbox },
    ]);
    await expect(locked.listed()).resolves.toStrictEqual([]);
    expect(locked.mailbox.listed().failed).toBe(true);
    // Read again as a store changes.
    state.locked = false;
    await inbox.load();
    await vi.waitFor(() => {
      expect(locked.mailbox.listed().failed).toBe(false);
    });
    await expect(locked.listed()).resolves.toStrictEqual([`gmail ${trip}`]);
  });

  it('lists an empty window and a mailbox given while it opens', async () => {
    expect.hasAssertions();
    const { pins } = pinStorage();
    await expect(pinsWindow(pins, []).listed()).resolves.toStrictEqual([]);
    const gmail = createSyntheticGmail();
    const trip = gmail.deliver({ at: day(1), thread: 'trip' });
    await pins.pin('gmail', 'trip');
    const opening = createInboxStore(gmail.native, {});
    onTestFinished(() => opening.forget());
    const window = pinsWindow(pins, [
      { id: 'gmail', provider: 'gmail', inbox: opening },
    ]);
    expect(window.mailbox.listed().unlisted).toBe(true);
    await ready(opening);
    await expect(window.listed()).resolves.toStrictEqual([`gmail ${trip}`]);
  });

  it('has not listed mailboxes it does not follow yet', async () => {
    expect.hasAssertions();
    const { pins } = pinStorage();
    const mailbox = createPinsMailbox(pins, () => undefined);
    onTestFinished(() => {
      mailbox.dispose();
    });
    const none: Parameters<typeof mailbox.update>[0] = [];
    mailbox.update(none);
    await vi.waitFor(() => {
      expect(mailbox.listed(none).unlisted).toBe(false);
    });
    const inbox = await gmailInbox(createSyntheticGmail().native);
    const arrived = [
      {
        id: 'gmail',
        provider: 'gmail' as const,
        inbox,
        state: inbox.getSnapshot(),
      },
    ];
    expect(mailbox.listed(arrived).unlisted).toBe(true);
  });

  it('leaves out pinned Threads as soon as a window drops or replaces their Inbox', async () => {
    expect.hasAssertions();
    const { pins } = pinStorage();
    const saved = async (
      id: string,
      subject: string,
      gmail = createSyntheticGmail(),
    ) => {
      gmail.deliver({ thread: 'trip', subject, at: day(1) });
      const inbox = await gmailInbox(gmail.native);
      return {
        id,
        provider: 'gmail' as const,
        inbox,
        state: inbox.getSnapshot(),
      };
    };
    const gmail = createSyntheticGmail();
    const home = await saved('home', 'Home');
    const work = await saved('work', 'Work', gmail);
    const replacement = await saved('work', 'New work');
    await pins.pin('home', 'trip');
    await pins.pin('work', 'trip');
    const { mailbox, listed } = pinsWindow(pins, [home, work]);
    const subjects = async () => {
      await listed();
      return mailbox.listed().entries.map(({ message }) => message.subject);
    };
    await expect(subjects()).resolves.toStrictEqual(['Home', 'Work']);
    const next = [home, replacement];
    for (const current of [[home], next]) {
      expect(mailbox.listed(current)).toMatchObject({
        entries: [{ message: { subject: 'Home' } }],
        unlisted: true,
      });
    }

    // The old Inbox is still fetching a second pinned Thread when the window changes.
    const late = gmail.deliver({ thread: 'late' });
    const release = Promise.withResolvers<undefined>();
    const request = gmail.native.gmailRequest;
    gmail.native.gmailRequest = async (...args) => {
      const answer = await request(...args);
      await release.promise;
      return answer;
    };
    await pins.pin('work', 'late');
    await vi.waitFor(() => {
      expect(gmailThreadReads(gmail)).toContain('threads/late');
    });

    mailbox.update(next);
    await expect(subjects()).resolves.toStrictEqual(['Home', 'New work']);
    release.resolve(undefined);
    await vi.waitFor(() => {
      expect(threadMessages(work.inbox.getSnapshot(), late)).toHaveLength(1);
    });
    await expect(subjects()).resolves.toStrictEqual(['Home', 'New work']);
  });

  it("has not listed while its Pins are read, nor another account's store by the old Pins", async () => {
    expect.hasAssertions();
    const { state, pins } = pinStorage();
    // The window's Pins reads wait for `held`.
    let held: Promise<unknown> = Promise.resolve();
    const heldPins: typeof pins = {
      ...pins,
      pins: async (connections) => {
        await held;
        return pins.pins(connections);
      },
    };
    const gmail = createSyntheticGmail();
    const trip = gmail.deliver({ at: day(1), thread: 'trip' });
    await pins.pin('gmail', 'trip');
    const shown: Shown[] = [
      { id: 'gmail', provider: 'gmail', inbox: await gmailInbox(gmail.native) },
    ];
    const window = pinsWindow(heldPins, shown);
    await expect(window.listed()).resolves.toStrictEqual([`gmail ${trip}`]);
    const { promise, resolve } = Promise.withResolvers();
    held = promise;
    const other = gmail.deliver({ at: day(2), thread: 'other' });
    await pins.pin('gmail', 'other');
    expect(window.mailbox.listed().unlisted).toBe(true);
    // Another Product Account signs in with a mailbox of the same connection ID.
    state.account = 'account-2';
    shown.length = 0;
    window.update();
    shown.push({
      id: 'gmail',
      provider: 'gmail',
      inbox: await gmailInbox(gmail.native),
    });
    window.update();
    await setImmediate();
    expect(window.mailbox.listed()).toMatchObject({
      entries: [],
      unlisted: true,
    });
    resolve(undefined);
    await expect(window.listed()).resolves.toStrictEqual([]);
    state.account = 'account-1';
    await pins.unpin('gmail', 'trip');
    await expect(window.listed()).resolves.toStrictEqual([`gmail ${other}`]);
  });

  it('never shows an answer a newer read overtook, and reads nothing once released', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail();
    gmail.deliver({ at: day(1), thread: 'trip' });
    const other = gmail.deliver({ at: day(2), thread: 'other' });
    const { pins } = pinStorage();
    await pins.pin('gmail', 'trip');
    const inbox = await gmailInbox(gmail.native);
    const { held, asked, window } = heldWindow(pins, inbox);
    await vi.waitFor(() => {
      expect(held).toHaveLength(1);
    });
    await pins.unpin('gmail', 'trip');
    await pins.pin('gmail', 'other');
    held.shift()?.(undefined);
    await vi.waitFor(() => {
      expect(held).toHaveLength(1);
    });
    expect(window.mailbox.listed()).toMatchObject({
      entries: [],
      unlisted: true,
    });
    held.shift()?.(undefined);
    await expect(window.listed()).resolves.toStrictEqual([`gmail ${other}`]);
    window.mailbox.dispose();
    window.changed.mockClear();
    await pins.unpin('gmail', 'other');
    await inbox.load();
    expect({ asked, changed: window.changed.mock.calls }).toStrictEqual({
      asked: [['trip'], ['other']],
      changed: [],
    });
  });

  it('lists a pinned Gmail or Microsoft Thread this device has not saved from its provider, asking once', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail();
    const saved = gmail.deliver({ at: day(1), thread: 'trip' });
    const graph = createSyntheticGraph();
    const gmailStore = await gmailInbox(gmail.native);
    const graphStore = await gmailInbox(graph.native, 'microsoft-graph');
    // Mail that reached the providers after this device's last synchronization.
    const older = gmail.deliver({ at: day(2), thread: 'plan' });
    const reply = gmail.deliver({ at: day(3), thread: 'plan' });
    const trashed = gmail.deliver({ at: day(4), thread: 'plan' });
    gmail.archive(older);
    gmail.setLabel(trashed, 'INBOX', false);
    gmail.setLabel(trashed, 'TRASH', true);
    const draft = gmail.deliver({ at: day(6), thread: 'plan' });
    gmail.setLabel(draft, 'INBOX', false);
    gmail.setLabel(draft, 'DRAFT', true);
    const budget = graph.deliver({
      at: day(5),
      conversation: 'budget',
      folder: 'archive',
    });
    const { pins } = pinStorage();
    await pins.pin('gmail', 'trip');
    await pins.pin('gmail', 'plan');
    await pins.pin('outlook', 'budget');
    const window = pinsWindow(pins, [
      { id: 'gmail', provider: 'gmail', inbox: gmailStore },
      { id: 'outlook', provider: 'microsoft-graph', inbox: graphStore },
    ]);
    await vi.waitFor(() => {
      expect(window.mailbox.listed().entries).toHaveLength(4);
    });
    expect(
      window.mailbox
        .listed()
        .entries.map(({ mailbox: { id }, message, folder }) => [
          id,
          message.id,
          folder,
        ]),
    ).toStrictEqual([
      ['outlook', budget, 'ARCHIVE'],
      ['gmail', reply, 'INBOX'],
      ['gmail', older, 'ALL_MAIL'],
      ['gmail', saved, 'INBOX'],
    ]);
    expect(window.mailbox.listed()).toMatchObject({
      unlisted: false,
      failed: false,
    });
    // Each listed message opens, as the reader's lookup finds it, in a Thread that shows its Draft.
    expect(
      threadMessages(gmailStore.getSnapshot(), reply).map(({ id }) => id),
    ).toStrictEqual([draft, reply, older]);
    // A listed message's actions apply, as a saved one's do.
    const entry = window.mailbox
      .listed()
      .entries.find(({ message }) => message.id === reply);
    assert.ok(entry);
    assert.ok('threadId' in entry.message);
    await gmailStore.organize(entry.message, gmailAction.archive);
    await vi.waitFor(() => {
      expect(gmail.modifies).toContainEqual(
        expect.objectContaining({ id: reply, remove: ['INBOX'] }),
      );
    });
    // Later store changes and Pins ask nothing more of the providers.
    await pins.pin('gmail', 'unknown');
    await gmailStore.load();
    await graphStore.load();
    await window.listed();
    expect({
      gmail: gmailThreadReads(gmail),
      graph: graphThreadReads(graph),
    }).toStrictEqual({
      gmail: ['threads/plan', 'threads/unknown'],
      graph: 1,
    });
  });

  it('lists a pinned Sent reply once and follows its move between overlapping Microsoft Thread pages', async () => {
    expect.hasAssertions();
    const graph = createSyntheticGraph({ pageSize: 2 });
    const inbox = await gmailInbox(graph.native, 'microsoft-graph');
    const conversation = 'plan';
    const original = graph.deliver({ conversation, at: day(1) });
    const reply = graph.deliver({
      conversation,
      at: day(2),
      folder: 'sentitems',
    });
    const latest = graph.deliver({ conversation, at: day(3) });
    let secondPageFolder = 'sentitems';
    overlapThreadPages(graph, () => graph.move(reply, secondPageFolder));
    const { pins } = pinStorage();
    await pins.pin('outlook', conversation);
    const window = pinsWindow(pins, [
      { id: 'outlook', provider: 'microsoft-graph', inbox },
    ]);
    await expect(window.listed()).resolves.toStrictEqual([
      `outlook ${latest}`,
      `outlook ${reply}`,
      `outlook ${original}`,
    ]);

    secondPageFolder = 'deleteditems';
    await expect(inbox.readPinnedThread(conversation)).resolves.toBe('read');
    expect(
      threadMessages(inbox.getSnapshot(), latest).map(({ id }) => id),
    ).toStrictEqual([latest, original]);
    expect(threadMessages(inbox.getSnapshot(), reply)).toMatchObject([
      { id: reply, labels: expect.arrayContaining(['TRASH']) },
    ]);
    await vi.waitFor(() => {
      expect(window.mailbox.listed().entries).toMatchObject([
        { message: { id: latest } },
        { message: { id: original } },
      ]);
    });
  });

  it('lists no message held before of a pinned Thread its provider no longer has', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail();
    const inbox = await gmailInbox(gmail.native);
    const gone = gmail.deliver({ at: day(1), thread: 'plan' });
    await inbox.findMessage(gone);
    gmail.remove(gone);
    const { pins } = pinStorage();
    await pins.pin('gmail', 'plan');
    const window = pinsWindow(pins, [
      { id: 'gmail', provider: 'gmail', inbox },
    ]);
    await vi.waitFor(() => {
      expect(gmailThreadReads(gmail)).toStrictEqual(['threads/plan']);
    });
    await expect(window.listed()).resolves.toStrictEqual([]);
  });

  it('lists in no window a pinned Thread another window found its provider no longer has', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail();
    const inbox = await gmailInbox(gmail.native);
    const gone = gmail.deliver({ at: day(1), thread: 'plan' });
    const { pins } = pinStorage();
    await pins.pin('gmail', 'plan');
    const first = pinsWindow(pins, [{ id: 'gmail', provider: 'gmail', inbox }]);
    await expect(first.listed()).resolves.toStrictEqual([`gmail ${gone}`]);
    gmail.remove(gone);
    // Another window's read of the Thread.
    await expect(inbox.readPinnedThread('plan')).resolves.toBe('read');
    await vi.waitFor(() => {
      expect(first.mailbox.listed().entries).toStrictEqual([]);
    });
  });

  it('uses a Microsoft message ID as a Pin only when Graph names no conversation', async () => {
    expect.hasAssertions();
    const graph = createSyntheticGraph();
    const inbox = await gmailInbox(graph.native, 'microsoft-graph');
    const subject = 'Budget';
    const lone = graph.deliver({
      subject,
      conversation: '',
      folder: 'archive',
    });
    const received = graph.deliver({ subject, conversation: 'plan' });
    const reply = graph.deliver({
      subject,
      conversation: 'plan',
      folder: 'sentitems',
    });
    const { pins } = pinStorage();
    await pins.pin('outlook', lone);
    await pins.pin('outlook', received);
    const window = pinsWindow(pins, [
      { id: 'outlook', provider: 'microsoft-graph', inbox },
    ]);
    await expect(window.listed()).resolves.toStrictEqual([`outlook ${lone}`]);
    expect(threadMessages(inbox.getSnapshot(), received)).toStrictEqual([]);

    await pins.pin('outlook', 'plan');
    await expect(window.listed()).resolves.toStrictEqual([
      `outlook ${reply}`,
      `outlook ${received}`,
      `outlook ${lone}`,
    ]);
    expect(
      threadMessages(inbox.getSnapshot(), received).map(({ id }) => id),
    ).toStrictEqual([reply, received]);
  });

  it('has not listed while a pinned Thread is read from its provider, and asks again after a failed read only once the mailbox synchronized', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail();
    const saved = gmail.deliver({ at: day(1), thread: 'trip' });
    const inbox = await gmailInbox(gmail.native);
    const unsaved = gmail.deliver({ at: day(2), thread: 'plan' });
    const { pins } = pinStorage();
    await pins.pin('gmail', 'trip');
    await pins.pin('gmail', 'plan');
    const { promise, resolve } = Promise.withResolvers();
    const seen = observed(inbox, promise);
    gmail.fail({ code: 'unavailable' });
    const window = pinsWindow(pins, [
      { id: 'gmail', provider: 'gmail', inbox: seen.inbox },
    ]);
    await vi.waitFor(() => {
      expect(window.mailbox.listed()).toMatchObject({
        entries: [{ message: { id: saved } }],
        unlisted: true,
      });
    });
    resolve(undefined);
    // The failed read keeps the saved list, and a change before a newer synchronization asks
    // nothing.
    const lists = [await window.listed()];
    seen.change();
    lists.push(await window.listed());
    const reads = [gmailThreadReads(gmail).length];
    seen.synchronize();
    await vi.waitFor(() => {
      expect(window.mailbox.listed().entries).toHaveLength(2);
    });
    lists.push(await window.listed());
    reads.push(gmailThreadReads(gmail).length);
    expect({
      lists,
      reads,
      failed: window.mailbox.listed().failed,
    }).toStrictEqual({
      lists: [
        [`gmail ${saved}`],
        [`gmail ${saved}`],
        [`gmail ${unsaved}`, `gmail ${saved}`],
      ],
      reads: [1, 2],
      failed: false,
    });
  });

  it('has not listed a newly pinned Thread until its read answers', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail();
    const trip = gmail.deliver({ at: day(1), thread: 'trip' });
    const other = gmail.deliver({ at: day(2), thread: 'other' });
    const { pins } = pinStorage();
    await pins.pin('gmail', 'other');
    const { held, window } = heldWindow(pins, await gmailInbox(gmail.native));
    await vi.waitFor(() => {
      expect(held).toHaveLength(1);
    });
    held.shift()?.(undefined);
    await expect(window.listed()).resolves.toStrictEqual([`gmail ${other}`]);
    await pins.pin('gmail', 'trip');
    await vi.waitFor(() => {
      expect(held).toHaveLength(1);
    });
    expect(window.mailbox.listed()).toMatchObject({
      entries: [{ message: { id: other } }],
      unlisted: true,
    });
    held.shift()?.(undefined);
    await expect(window.listed()).resolves.toStrictEqual([
      `gmail ${other}`,
      `gmail ${trip}`,
    ]);
  });
});
