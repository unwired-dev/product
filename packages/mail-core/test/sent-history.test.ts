import assert from 'node:assert/strict';

import type {
  GmailInboxState,
  NativeGmailMailbox,
} from '@private-email/mail-core/inbox-store';

import { gmailAction } from '@private-email/mail-core/gmail-actions';
import { createInboxStore } from '@private-email/mail-core/inbox-store';
import { createSyntheticGmail } from '@private-email/mail-core/testing/gmail-mailbox';
import { createSyntheticGraph } from '@private-email/mail-core/testing/graph-mailbox';

type Inbox = ReturnType<typeof createInboxStore>;
type Gmail = ReturnType<typeof createSyntheticGmail>;
type Reads = 'openMailbox' | 'openCachedMailbox' | 'openMailboxSegment';
type Native = Omit<NativeGmailMailbox, Reads> & Pick<Gmail['native'], Reads>;
type Segment = Awaited<ReturnType<Native['openMailboxSegment']>>;

const createInbox = (native: Native) => {
  const inbox = createInboxStore(native);
  onTestFinished(() => inbox.forget());
  return inbox;
};
const createMicrosoft = (native: Native) => {
  const inbox = createInboxStore(native, { provider: 'microsoft-graph' });
  onTestFinished(() => inbox.forget());
  return inbox;
};

const historyOf = (state: GmailInboxState) =>
  state.kind === 'ready' ? state.history : undefined;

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

const quiet = () => {
  const logged = vi.spyOn(console, 'error').mockReturnValue(undefined);
  onTestFinished(() => {
    logged.mockRestore();
  });
  return logged;
};

const day = (index: number) => Date.UTC(2026, 8, index);
const sentOn = (index: number) => new Date(day(index)).toISOString();
const maya = 'maya@example.invalid';
const ben = 'ben@example.invalid';
const me = 'me@example.invalid';
const alias = 'alias@example.invalid';
const none = { kind: 'read' };
const found = (from: string, sentAt: string) => ({
  kind: 'read',
  latest: { from, sentAt },
});

// A message Gmail lists under `label` and no longer in the Inbox.
const filed = (
  gmail: Gmail,
  at: number,
  {
    from = me,
    label = 'SENT',
    ...headers
  }: Readonly<Record<string, string>> = {},
) => {
  const id = gmail.deliver({ from: `Me <${from}>`, at, headers });
  gmail.setLabel(id, label, true);
  gmail.archive(id);
  return id;
};

// Newer mail, so the Inbox's cached messages leave older Sent mail to the history segments.
const filler = (gmail: Gmail, count: number) =>
  Array.from({ length: count }, (_, index) =>
    gmail.deliver({ at: day(3) + index * 1000 }),
  );

// The cache or a segment as it was stored before rows kept recipients.
const withoutRecipients = <Saved extends Readonly<{ document: string | null }>>(
  saved: Saved,
) => ({
  ...saved,
  document:
    saved.document?.replaceAll(/,"recipients":\[[^\]]*\]/gu, '') ?? null,
});
const withOldCache = (native: Native): Native => {
  const open = async () => withoutRecipients(await native.openMailbox());
  return { ...native, openMailbox: open, openCachedMailbox: open };
};
const withOldSegments = (native: Native): Native => ({
  ...native,
  openMailboxSegment: async (owner, name) =>
    withoutRecipients(await native.openMailboxSegment(owner, name)),
});

// Holds every provider request `held` names, once `hold` was called, until released.
const holding = (
  native: Native,
  held: (path: string, query: ReadonlyMap<string, string>) => boolean,
) => {
  const released = Promise.withResolvers<undefined>();
  const reached = Promise.withResolvers<undefined>();
  let armed = false;
  onTestFinished(() => {
    released.resolve(undefined);
  });
  const wait = async (
    path: string,
    query: ReadonlyArray<readonly [string, string]> = [],
  ) => {
    if (armed && held(path, new Map(query))) {
      reached.resolve(undefined);
      await released.promise;
    }
  };
  return {
    reached: reached.promise,
    hold: () => {
      armed = true;
    },
    release: () => {
      released.resolve(undefined);
    },
    native: {
      ...native,
      gmailRequest: async (path, query, owner) => {
        await wait(path, query);
        return native.gmailRequest(path, query, owner);
      },
      graphRequest: async (url, owner) => {
        await wait(url);
        return native.graphRequest(url, owner);
      },
    } satisfies Native,
  };
};

const isSecondHistoryPage: Parameters<typeof holding>[1] = (path, query) =>
  path === 'messages' &&
  query.get('maxResults') === '100' &&
  query.get('pageToken') === '100';
const isOlderSentPage = (url: string) =>
  url.includes('sentitems') && url.includes('$filter');

// Refuses the reads of `operation` once told to, with an error that names the address.
const refusing = (
  native: Native,
  operation: 'openCachedMailbox' | 'openMailboxSegment',
) => {
  const read = vi.fn<(...args: never[]) => Promise<unknown>>(native[operation]);
  return {
    native: { ...native, [operation]: read },
    refuse: () => {
      read.mockRejectedValue({ code: 'unavailable', message: maya });
    },
  };
};

// Every segment reads as `document`.
const withSegments = (native: Native, document: string | null): Native => ({
  ...native,
  openMailboxSegment: () => Promise.resolve({ document }),
});

// Runs `before` ahead of the first segment read, and names the segments found missing.
const interrupting = (native: Native, before: () => Promise<void>) => {
  const missing: string[] = [];
  let interrupted = false;
  return {
    missing,
    native: {
      ...native,
      openMailboxSegment: async (owner, name): Promise<Segment> => {
        if (!interrupted) {
          interrupted = true;
          await before();
        }
        const segment = await native.openMailboxSegment(owner, name);
        if (segment.document === null) {
          missing.push(name);
        }
        return segment;
      },
    } satisfies Native,
  };
};

// Enough changes for the store's next synchronization to fold them into new segments.
const folding =
  (gmail: Gmail, store: Inbox, ids: readonly string[]) => async () => {
    for (const id of ids) {
      gmail.setLabel(id, 'STARRED', true);
    }
    await store.load();
    await vi.waitFor(() => {
      expect(gmail.commits.at(-1)).toContain('"changes":[]');
    });
  };

// A foreground restore renews the generation of the same mailbox at the first segment read.
const renewing = (native: Native) => {
  let generation: string | undefined = undefined;
  const open = async () => {
    const cache = await native.openMailbox();
    return { ...cache, generation: generation ?? cache.generation };
  };
  const refused = vi.fn<() => void>();
  return {
    refused,
    native: {
      ...native,
      openMailbox: open,
      openCachedMailbox: open,
      openMailboxSegment: async (owner, name): Promise<Segment> => {
        generation = 'renewed';
        if (owner.generation !== generation) {
          refused();
          throw Object.assign(new Error('Refused'), {
            code: 'mailbox-invalidated',
          });
        }
        const { generation: current } = await native.openMailbox();
        return native.openMailboxSegment(
          { ...owner, generation: current },
          name,
        );
      },
    } satisfies Native,
  };
};

// The mailbox another one takes the place of once told to.
const replacing = (first: Native, second: Native) => {
  let current = first;
  return {
    replace: () => {
      current = second;
    },
    native: {
      ...first,
      openMailbox: () => current.openMailbox(),
      openCachedMailbox: () => current.openCachedMailbox(),
      openMailboxSegment: (owner, name) =>
        current.openMailboxSegment(owner, name),
    } satisfies Native,
  };
};

// A message in Microsoft's Sent Items.
const posted = (
  graph: ReturnType<typeof createSyntheticGraph>,
  at: number,
  recipients: Readonly<Partial<Record<'to' | 'cc' | 'bcc', readonly string[]>>>,
) =>
  graph.deliver({
    folder: 'sentitems',
    from: { name: 'Me', address: at === day(1) ? alias : me },
    recipients,
    at,
  });

// Graph as asked before rows kept when a message was sent: no request selects it.
const unsent = (native: Native): Native => ({
  ...native,
  graphRequest: (url, owner) =>
    native.graphRequest(
      url.replace(',sentDateTime', '').replace(',isDraft', ''),
      owner,
    ),
});

// Graph naming no time of sending.
const undated = (native: Native): Native => ({
  ...native,
  graphRequest: (url, owner) =>
    native.graphRequest(url.replace(',sentDateTime', ''), owner),
});

// The cached views, though not the segments, as stored before rows kept when a message was sent.
const withOldViews = (
  native: Native,
  old: (document: string) => string = (document) => document,
): Native => {
  const open = async () => {
    const saved = await native.openMailbox();
    const document = saved.document?.replaceAll(/,"sentAt":"[^"]*"/gu, '');
    return {
      ...saved,
      document: document === undefined ? null : old(document),
    };
  };
  return { ...native, openMailbox: open, openCachedMailbox: open };
};
// A draft was listed with its recipients then.
const withLegacyRecipients = (native: Native) =>
  withOldViews(native, (document) =>
    document.replaceAll('"recipients":[]', `"recipients":["${maya}"]`),
  );

// Microsoft reads nothing of `folder` once told to fail.
const failingFolder = (
  { native }: ReturnType<typeof createSyntheticGraph>,
  folder: string,
) => {
  let failing = false;
  return {
    fail: () => {
      failing = true;
    },
    native: {
      ...native,
      graphRequest: (url, owner) =>
        failing && decodeURIComponent(url).includes(folder)
          ? Promise.resolve({ status: 503, body: '{}' })
          : native.graphRequest(url, owner),
    } satisfies Native,
  };
};

describe('the latest saved Gmail Sent message to an address', () => {
  it('matches To, Cc and Bcc exactly, ignoring case, and asks Gmail and the backend nothing', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail();
    filed(gmail, day(1), { To: `Maya <${maya}>` });
    filed(gmail, day(2), { Cc: `Ben <${ben}>, MAYA@example.invalid` });
    filed(gmail, day(3), { Bcc: 'secret@example.invalid', from: alias });
    filed(gmail, day(4), {
      To: `"${maya}" <other@example.invalid>, xmaya@example.invalid`,
    });
    filed(gmail, day(5), { To: maya, label: 'DRAFT' });
    gmail.deliver({ at: day(6), headers: { To: maya } });
    const open = vi.fn<Native['openMailbox']>(gmail.native.openMailbox);
    const inbox = await synchronized(
      createInbox({ ...gmail.native, openMailbox: open }),
    );
    open.mockClear();
    const requests = gmail.requests.length;
    const answers = await Promise.all(
      [
        'Maya@Example.invalid',
        'secret@example.invalid',
        'Maya',
        '@example.invalid',
      ].map((address) => inbox.latestSentTo(address)),
    );
    expect(answers).toStrictEqual([
      found(me, sentOn(2)),
      found(alias, sentOn(3)),
      none,
      none,
    ]);
    expect(gmail.requests).toHaveLength(requests);
    // Its native open asks the product backend whether this device was removed.
    expect(open).not.toHaveBeenCalled();
  });

  it('reads unrevealed history and the changes waiting over it, offline too', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail();
    filed(gmail, day(1), { To: maya, from: alias });
    const second = filed(gmail, day(2), { To: maya });
    filler(gmail, 250);
    const inbox = await synchronized(createInbox(gmail.native));
    const answers = [await inbox.latestSentTo(maya)];
    gmail.setLabel(second, 'TRASH', true);
    await inbox.load();
    answers.push(await inbox.latestSentTo(maya));
    filed(gmail, day(20), { To: maya });
    await inbox.load();
    answers.push(await inbox.latestSentTo(maya));
    expect(gmail.commits.at(-1)).not.toContain('"changes":[]');
    gmail.fail(...Array.from({ length: 9 }, () => ({ code: 'offline' })));
    const relaunched = createInbox(gmail.native);
    await relaunched.load();
    answers.push(await relaunched.latestSentTo(maya));
    expect(answers).toStrictEqual([
      found(me, sentOn(2)),
      found(alias, sentOn(1)),
      found(me, sentOn(20)),
      found(me, sentOn(20)),
    ]);
  });

  it('reads what a new pass after an expired history ID listed beside the last pass', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail();
    filed(gmail, day(1), { To: maya });
    filler(gmail, 250);
    const second = holding(gmail.native, isSecondHistoryPage);
    const inbox = await synchronized(createInbox(second.native));
    gmail.expireHistory();
    filed(gmail, day(20), { To: ben });
    second.hold();
    await inbox.load();
    await second.reached;
    await expect(inbox.latestSentTo(ben)).resolves.toStrictEqual(
      found(me, sentOn(20)),
    );
    await expect(inbox.latestSentTo(maya)).resolves.toStrictEqual(
      found(me, sentOn(1)),
    );
    second.release();
    await synchronized(inbox);
    await expect(inbox.latestSentTo(maya)).resolves.toStrictEqual(
      found(me, sentOn(1)),
    );
  });

  it('reads the cached views before any history is listed', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail();
    filed(gmail, day(1), { To: maya });
    const history = holding(
      gmail.native,
      (_, query) => query.get('maxResults') === '100',
    );
    history.hold();
    const inbox = createInbox(history.native);
    await inbox.load();
    await expect(inbox.latestSentTo(maya)).resolves.toStrictEqual(none);
    await inbox.openView('SENT');
    await expect(inbox.latestSentTo(maya)).resolves.toStrictEqual(
      found(me, sentOn(1)),
    );
  });

  it('says when a newer Sent message has unknown recipients', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail();
    filed(gmail, day(1), { To: maya });
    filed(gmail, day(2));
    await synchronized(createInbox(gmail.native));
    const inbox = createInbox(withOldSegments(gmail.native));
    await inbox.load();
    const before = await inbox.latestSentTo(maya);
    filed(gmail, day(3), { To: maya });
    await inbox.load();
    expect([
      before,
      await inbox.latestSentTo(maya),
      await inbox.latestSentTo(ben),
    ]).toStrictEqual([
      { kind: 'read', unknownSince: sentOn(2) },
      found(me, sentOn(3)),
      { kind: 'read', unknownSince: sentOn(2) },
    ]);
  });

  it('counts a message with unknown recipients as newer only when it was sent later', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail();
    const match = filed(gmail, day(1), { To: maya });
    // Its ID sorts ahead of the match's.
    filed(gmail, day(1));
    await synchronized(createInbox(gmail.native));
    gmail.setLabel(match, 'STARRED', true);
    const inbox = createInbox(withOldSegments(gmail.native));
    await inbox.load();
    await expect(inbox.latestSentTo(maya)).resolves.toStrictEqual(
      found(me, sentOn(1)),
    );
  });

  it.each(['openCachedMailbox', 'openMailboxSegment'] as const)(
    'fails when %s cannot read, and logs no address',
    async (operation) => {
      expect.hasAssertions();
      const logged = quiet();
      const gmail = createSyntheticGmail();
      filed(gmail, day(1), { To: maya });
      const reads = refusing(gmail.native, operation);
      const inbox = await synchronized(createInbox(reads.native));
      reads.refuse();
      logged.mockClear();
      await expect(inbox.latestSentTo(maya)).resolves.toStrictEqual({
        kind: 'failed',
      });
      const lines = JSON.stringify(logged.mock.calls);
      expect(lines).toContain('The latest Sent message could not be looked up');
      expect(lines).not.toContain(maya);
    },
  );

  it('fails when the saved mail could never be read', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail();
    filed(gmail, day(1), { To: maya });
    await synchronized(createInbox(gmail.native));
    const inbox = createInbox({
      ...gmail.native,
      openMailbox: () =>
        Promise.reject(Object.assign(new Error('Locked'), { code: 'locked' })),
    });
    await inbox.load();
    expect(inbox.getSnapshot().kind).toBe('locked');
    await expect(inbox.latestSentTo(maya)).resolves.toStrictEqual({
      kind: 'failed',
    });
  });

  it('knows recipients a segment lists when the change over it lacks them', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail();
    const id = filed(gmail, day(1), { To: maya });
    const first = await synchronized(createInbox(gmail.native));
    gmail.setLabel(id, 'STARRED', true);
    await first.load();
    expect(gmail.commits.at(-1)).not.toContain('"changes":[]');
    const inbox = createInbox(withOldCache(gmail.native));
    await inbox.load();
    await expect(inbox.latestSentTo(maya)).resolves.toStrictEqual(
      found(me, sentOn(1)),
    );
  });

  it.each([null, '"unreadable"'])(
    'fails when a segment the current document names holds %s',
    async (document) => {
      expect.hasAssertions();
      quiet();
      const gmail = createSyntheticGmail();
      filed(gmail, day(1), { To: maya });
      await synchronized(createInbox(gmail.native));
      const inbox = createInbox(withSegments(gmail.native, document));
      await inbox.load();
      await expect(inbox.latestSentTo(maya)).resolves.toStrictEqual({
        kind: 'failed',
      });
    },
  );

  it('reads again the segments another store replaced while it read them', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail();
    filed(gmail, day(1), { To: maya });
    const ids = filler(gmail, 350).slice(0, 250);
    const other = await synchronized(createInbox(gmail.native));
    const reads = interrupting(gmail.native, folding(gmail, other, ids));
    const inbox = createInbox(reads.native);
    await inbox.load();
    await expect(inbox.latestSentTo(maya)).resolves.toStrictEqual(
      found(me, sentOn(1)),
    );
    expect(reads.missing).not.toHaveLength(0);
  });

  it('reads on when a foreground restore renews the generation of the same mailbox', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail();
    filed(gmail, day(1), { To: maya });
    const reads = renewing(gmail.native);
    const inbox = await synchronized(createInbox(reads.native));
    await expect(inbox.latestSentTo(maya)).resolves.toStrictEqual(
      found(me, sentOn(1)),
    );
    expect(reads.refused).toHaveBeenCalledExactlyOnceWith();
  });

  it('answers nothing before the Inbox opens or once it is forgotten', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail();
    filed(gmail, day(1), { To: maya });
    await synchronized(createInbox(gmail.native));
    const forget = vi.fn<() => Promise<void>>();
    const inbox = createInbox(interrupting(gmail.native, forget).native);
    await expect(inbox.latestSentTo(maya)).resolves.toBeUndefined();
    await inbox.load();
    forget.mockImplementation(async () => {
      inbox.forget();
    });
    await expect(inbox.latestSentTo(maya)).resolves.toBeUndefined();
    expect(forget).toHaveBeenCalledExactlyOnceWith();
  });

  it('answers nothing from another mailbox that took its place', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail();
    filed(gmail, day(1), { To: maya });
    const second = createSyntheticGmail();
    second.reselect('second@example.invalid');
    filed(second, day(2), { To: maya });
    await synchronized(createInbox(second.native));
    const mailbox = replacing(gmail.native, second.native);
    const inbox = await synchronized(createInbox(mailbox.native));
    mailbox.replace();
    await expect(inbox.latestSentTo(maya)).resolves.toBeUndefined();
  });
});

describe('the latest saved Microsoft Sent message to an address', () => {
  it('reads Sent Items history, the changes over it and no other folder', async () => {
    expect.hasAssertions();
    const graph = createSyntheticGraph();
    posted(graph, day(1), { bcc: [maya] });
    const moved = posted(graph, day(2), { to: ['MAYA@example.invalid'] });
    graph.deliver({ recipients: { to: [maya] }, at: day(3) });
    graph.deliver({ folder: 'drafts', recipients: { to: [maya] }, at: day(4) });
    const read = vi.fn<Native['openMailboxSegment']>(
      graph.native.openMailboxSegment,
    );
    const inbox = await synchronized(
      createMicrosoft({ ...graph.native, openMailboxSegment: read }),
    );
    read.mockClear();
    const requests = graph.requests.length;
    const answers = [
      await inbox.latestSentTo(maya),
      await inbox.latestSentTo('example.invalid'),
    ];
    expect(graph.requests).toHaveLength(requests);
    // Each lookup read the one segment Sent Items has, and not the Inbox's.
    expect(read).toHaveBeenCalledTimes(2);
    graph.move(moved, 'deleteditems');
    await synchronized(inbox);
    await vi.waitFor(
      async () => {
        await expect(inbox.latestSentTo(maya)).resolves.toStrictEqual(
          found(alias, sentOn(1)),
        );
      },
      { timeout: 60_000 },
    );
    // Sent elsewhere later, in the opened Sent Items.
    await inbox.openView('SENT');
    posted(graph, day(5), { cc: [maya] });
    await inbox.load();
    answers.push(await inbox.latestSentTo(maya));
    expect(answers).toStrictEqual([
      found(me, sentOn(2)),
      none,
      found(me, sentOn(5)),
    ]);
  });

  it('lets a new pass after an expired link show again what left the folder before it', async () => {
    expect.hasAssertions();
    const graph = createSyntheticGraph({ pageSize: 50 });
    Array.from({ length: 60 }, (_, index) =>
      posted(graph, day(2) + index * 60_000, { to: [ben] }),
    );
    const back = posted(graph, day(20), { to: [maya] });
    const second = holding(graph.native, isOlderSentPage);
    const inbox = await synchronized(createMicrosoft(second.native));
    graph.move(back, 'archive');
    await inbox.load();
    await vi.waitFor(
      async () => {
        await expect(inbox.latestSentTo(maya)).resolves.toStrictEqual(none);
      },
      { timeout: 60_000 },
    );
    graph.move(back, 'sentitems');
    graph.expireDelta();
    // Graph accepts the links issued from this change on.
    graph.deliver({ at: day(21) });
    second.hold();
    await inbox.load();
    await second.reached;
    await expect(inbox.latestSentTo(maya)).resolves.toStrictEqual(
      found(me, sentOn(20)),
    );
  });

  it('knows recipients the history listed when its saved view lacks them, and no others', async () => {
    expect.hasAssertions();
    const graph = createSyntheticGraph();
    posted(graph, day(1), { to: [maya] });
    const first = await synchronized(createMicrosoft(graph.native));
    await first.openView('SENT');
    const oldView = withOldCache(graph.native);
    const inbox = createMicrosoft(oldView);
    await inbox.load();
    const known = await inbox.latestSentTo(maya);
    const old = createMicrosoft(withOldSegments(oldView));
    await old.load();
    const unknown = await old.latestSentTo(maya);
    expect([known, unknown]).toStrictEqual([
      found(alias, sentOn(1)),
      { kind: 'read', unknownSince: sentOn(1) },
    ]);
  });

  it('orders by when a message was sent, and counts no draft kept in Sent Items', async () => {
    expect.hasAssertions();
    const graph = createSyntheticGraph();
    const sent = { folder: 'sentitems', recipients: { to: [maya] } };
    const from = (address: string) => ({ name: 'Me', address });
    graph.deliver({ ...sent, from: from(alias), at: day(2), sentAt: day(1) });
    graph.deliver({ ...sent, from: from(me), at: day(1), sentAt: day(2) });
    graph.deliver({ ...sent, at: day(3), isDraft: true });
    const inbox = await synchronized(createMicrosoft(graph.native));
    await expect(inbox.latestSentTo(maya)).resolves.toStrictEqual(
      found(me, sentOn(2)),
    );
  });

  it('matches a row kept without its time of sending by its receipt, and leaves one to others known', async () => {
    expect.hasAssertions();
    const graph = createSyntheticGraph();
    graph.deliver({
      folder: 'sentitems',
      from: { name: 'Me', address: alias },
      recipients: { to: [maya] },
      at: day(1),
      sentAt: day(5),
    });
    posted(graph, day(2), { to: [ben] });
    const inbox = await synchronized(createMicrosoft(unsent(graph.native)));
    await expect(inbox.latestSentTo(maya)).resolves.toStrictEqual(
      found(alias, sentOn(1)),
    );
  });

  it('keeps a time of sending one row knows when a later row lacks it', async () => {
    expect.hasAssertions();
    const graph = createSyntheticGraph();
    graph.deliver({
      folder: 'sentitems',
      from: { name: 'Me', address: me },
      recipients: { to: [maya] },
      at: day(2),
      sentAt: day(1),
    });
    const first = await synchronized(createMicrosoft(graph.native));
    await first.openView('SENT');
    const inbox = createMicrosoft(withOldViews(graph.native));
    await inbox.load();
    await expect(inbox.latestSentTo(maya)).resolves.toStrictEqual(
      found(me, sentOn(1)),
    );
  });

  it('reports no draft Graph names no time of sending for as unknown', async () => {
    expect.hasAssertions();
    const graph = createSyntheticGraph();
    graph.deliver({
      folder: 'sentitems',
      from: { name: 'Me', address: alias },
      recipients: { to: [maya] },
      at: day(1),
      sentAt: day(5),
    });
    graph.deliver({
      folder: 'sentitems',
      recipients: { to: [maya] },
      at: day(3),
      isDraft: true,
    });
    const inbox = await synchronized(createMicrosoft(undated(graph.native)));
    await expect(inbox.latestSentTo(maya)).resolves.toStrictEqual(
      found(alias, sentOn(1)),
    );
  });

  it('keeps a known draft from matching when a saved view still lists its recipients', async () => {
    expect.hasAssertions();
    const graph = createSyntheticGraph();
    const draft = { folder: 'sentitems', recipients: { to: [maya] } };
    graph.deliver({ ...draft, at: day(1), isDraft: true });
    const first = await synchronized(createMicrosoft(undated(graph.native)));
    await first.openView('SENT');
    const inbox = createMicrosoft(withLegacyRecipients(graph.native));
    await inbox.load();
    await expect(inbox.latestSentTo(maya)).resolves.toStrictEqual(none);
  });

  it('counts no message a confirmed move took out of Sent Items before it reads again', async () => {
    expect.hasAssertions();
    const graph = createSyntheticGraph();
    const moved = posted(graph, day(2), { to: [maya] });
    const sentItems = failingFolder(graph, 'sentitems');
    const inbox = await synchronized(createMicrosoft(sentItems.native));
    await inbox.openView('SENT');
    await expect(inbox.latestSentTo(maya)).resolves.toStrictEqual(
      found(me, sentOn(2)),
    );
    const state = inbox.getSnapshot();
    assert.ok(state.kind === 'ready');
    const row = state.views?.find(({ label }) => label === 'SENT')?.messages[0];
    sentItems.fail();
    await inbox.organize(row!, gmailAction.archive);
    expect(graph.folderOf(moved)).toBe('archive');
    await expect(inbox.latestSentTo(maya)).resolves.toStrictEqual(none);
  });

  it('counts a message moved back to Sent Items while another folder still lists it', async () => {
    expect.hasAssertions();
    const graph = createSyntheticGraph();
    const projects = graph.createFolder('Projects');
    const back = posted(graph, day(2), { to: [maya] });
    graph.move(back, projects);
    const elsewhere = failingFolder(graph, projects);
    const inbox = await synchronized(createMicrosoft(elsewhere.native));
    // The later opened view is saved first.
    await inbox.openView(projects);
    await inbox.openView('SENT');
    await expect(inbox.latestSentTo(maya)).resolves.toStrictEqual(none);
    graph.move(back, 'sentitems');
    elsewhere.fail();
    await inbox.load();
    await vi.waitFor(
      async () => {
        await expect(inbox.latestSentTo(maya)).resolves.toStrictEqual(
          found(me, sentOn(2)),
        );
      },
      { timeout: 60_000 },
    );
  });
});
