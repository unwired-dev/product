import { setImmediate } from 'node:timers/promises';

import type { GmailInboxState } from '@private-email/mail-core/inbox-store';

import {
  allMail,
  gmailAction,
  gmailArchive,
} from '@private-email/mail-core/gmail-actions';
import {
  createInboxStore,
  listedUnread,
} from '@private-email/mail-core/inbox-store';
import { inboxUnlisted } from '@private-email/mail-core/mailboxes';
import { restoredSelection } from '@private-email/mail-core/profile-windows';
import { createSyntheticGmail } from '@private-email/mail-core/testing/gmail-mailbox';
import * as Schema from 'effect/Schema';

import { withNativeHistory } from './native-history-store.ts';

const createGmail = () => withNativeHistory(createSyntheticGmail());

type Inbox = ReturnType<typeof createInboxStore>;
type Gmail = ReturnType<typeof createSyntheticGmail>;

// Stop background work before the signed storage process's earlier-registered teardown closes it.
const createInbox = (...args: Parameters<typeof createInboxStore>) => {
  const inbox = createInboxStore(...args);
  onTestFinished(() => inbox.forget());
  return inbox;
};

const ready = (state: GmailInboxState) => {
  if (state.kind !== 'ready') {
    throw new Error(`Expected a ready Inbox, received ${state.kind}`);
  }
  return state;
};

// The messages a view shows; the Inbox is its own list.
const shown = (inbox: Inbox, label: string) => {
  const state = ready(inbox.getSnapshot());
  return label === 'INBOX'
    ? state.messages
    : (state.views?.find((view) => view.label === label)?.messages ?? []);
};

const ids = (messages: ReadonlyArray<Readonly<{ id: string }>>) =>
  messages.map(({ id }) => id);

// A mailbox whose oldest `archived` of `count` messages left the Inbox, so All Mail holds more
// than the Inbox does. Returns the IDs newest first, as Gmail lists them.
const mailbox = (gmail: Gmail, count: number, archived: number) => {
  const delivered = Array.from({ length: count }, (_, index) =>
    gmail.deliver({ subject: `Message ${index}`, unread: index % 2 === 0 }),
  );
  for (const id of delivered.slice(0, archived)) {
    gmail.archive(id);
  }
  return delivered.toReversed();
};

const backfilled = async (inbox: Inbox) => {
  await vi.waitFor(
    () => {
      expect(ready(inbox.getSnapshot()).history?.complete).toBe(true);
    },
    { timeout: 60_000, interval: 1 },
  );
};

// Scrolls a view to its end, asking for older mail until it shows `count` messages.
const scrolled = async (inbox: Inbox, label: string, count: number) => {
  while (shown(inbox, label).length < count) {
    const before = shown(inbox, label).length;
    inbox.showOlder(label);
    await vi.waitFor(
      () => {
        expect(shown(inbox, label).length).toBeGreaterThan(before);
      },
      { interval: 1 },
    );
  }
};

// The All Mail pages Historical Metadata Backfill asked Gmail for, by page token.
const historyPages = (gmail: Gmail) =>
  gmail.requests
    .filter(
      ({ path, query }) =>
        path === 'messages' &&
        !query.has('labelIds') &&
        !query.has('q') &&
        query.get('maxResults') === '100',
    )
    .map(({ query }) => query.get('pageToken') ?? '');

// The mailbox document the device saved last.
const saved = (gmail: Gmail) => gmail.commits.at(-1) ?? '';

// How many recorded changes the saved history keeps.
const savedChanges = (gmail: Gmail) =>
  Schema.decodeSync(
    Schema.fromJsonString(
      Schema.Struct({
        history: Schema.Struct({ changes: Schema.Array(Schema.Unknown) }),
      }),
    ),
  )(saved(gmail)).history.changes.length;

// How many messages a saved mailbox document's current history pass holds.
const downloadedIn = (document: string) =>
  [
    ...(
      /"current":\{"segments":\[(?<segments>[^\]]*)\]/u.exec(document)?.groups
        ?.segments ?? ''
    ).matchAll(/"count":(?<count>\d+)/gu),
  ].reduce((sum, { groups }) => sum + Number(groups?.count), 0);

// Every message ID the saved mailbox document names outside its history segments.
const savedIds = (gmail: Gmail) =>
  [...saved(gmail).matchAll(/"id":"(?<id>[0-9a-f]+)"/gu)].map(
    ({ groups }) => groups?.id,
  );

const at = <T>(messages: readonly T[], index: number) => {
  const id = messages.at(index);
  if (id === undefined) {
    throw new Error(`Expected a message at ${index}`);
  }
  return id;
};

const pausedInbox = async (gmail: Gmail) => {
  const everything = mailbox(gmail, 400, 0);
  gmail.failPage('300', { code: 'unavailable' });
  const inbox = createInbox(gmail.native);
  await inbox.load();
  await vi.waitFor(() => {
    expect(ready(inbox.getSnapshot()).history).toMatchObject({
      downloaded: 300,
      paused: true,
    });
  });
  await scrolled(inbox, 'INBOX', 300);
  const older = at(shown(inbox, 'INBOX'), 299);
  expect(older).toMatchObject({ id: at(everything, 299), unread: true });
  return { inbox, everything, older };
};

// Holds Historical Metadata Backfill's All Mail pages until released; the All Mail view lists
// its newest messages in smaller pages, so it keeps going.
const holdingHistory = (gmail: Gmail, pageToken?: string) => {
  const listing = Promise.withResolvers<undefined>();
  const reached = Promise.withResolvers<undefined>();
  let holding = false;
  const native: Gmail['native'] = {
    ...gmail.native,
    gmailRequest: async (path, query, request) => {
      if (
        holding &&
        (pageToken === undefined ||
          query.some(
            ([name, value]) => name === 'pageToken' && value === pageToken,
          )) &&
        path === 'messages' &&
        query.some(
          ([name, value]) => name === 'maxResults' && value === '100',
        ) &&
        query.every(([name]) => name !== 'labelIds' && name !== 'q')
      ) {
        reached.resolve(undefined);
        await listing.promise;
      }
      return gmail.native.gmailRequest(path, query, request);
    },
  };
  return {
    native,
    reached: reached.promise,
    hold: () => {
      holding = true;
    },
    release: () => {
      holding = false;
      listing.resolve(undefined);
    },
  };
};

// The third page is the first outside the recent cache. Its write can fail on either side of the save.
const interruptedWrite = (
  gmail: Gmail,
  when: 'before' | 'after',
): Gmail['native'] => ({
  ...gmail.native,
  commitMailbox: async (...args) => {
    if (args[3]?.keep.length !== 3) {
      return gmail.native.commitMailbox(...args);
    }
    if (when === 'after') {
      await gmail.native.commitMailbox(...args);
    }
    throw Object.assign(new Error('Interrupted history write'), {
      code: 'unavailable',
    });
  },
});

// Holds commits that write history segments, as a fold does, once `hold` is called.
const holdingSegmentWrites = (gmail: Gmail) => {
  const reached = Promise.withResolvers<undefined>();
  const release = Promise.withResolvers<undefined>();
  let holding = false;
  return {
    reached: reached.promise,
    hold: () => {
      holding = true;
    },
    release: () => release.resolve(undefined),
    native: {
      ...gmail.native,
      commitMailbox: async (...args) => {
        if (holding && Object.keys(args[3]?.segments ?? {}).length > 0) {
          reached.resolve(undefined);
          await release.promise;
        }
        return gmail.native.commitMailbox(...args);
      },
    } satisfies Gmail['native'],
  };
};

// Refuses reveal reads only after the fold's metadata and segments are durable.
const refusingFoldReveals = (gmail: Gmail, code: string) => {
  let armed = false;
  let refused = false;
  const read = vi.fn<Gmail['native']['openMailboxSegment']>(
    gmail.native.openMailboxSegment,
  );
  return {
    arm: () => {
      armed = true;
    },
    refused: () => refused,
    resume: () => {
      armed = false;
      read.mockImplementation(gmail.native.openMailboxSegment);
    },
    native: {
      ...gmail.native,
      commitMailbox: async (...args) => {
        const result = await gmail.native.commitMailbox(...args);
        if (armed && args[3] !== undefined) {
          refused = true;
          read.mockRejectedValue({ code });
        }
        return result;
      },
      openMailboxSegment: read,
    } satisfies Gmail['native'],
  };
};

// Mail received in the last hour, so recent-body prefetch selects it. Returns the IDs newest first.
const recentMailbox = (gmail: Gmail, count: number) => {
  const now = Date.now();
  return Array.from({ length: count }, (_, index) =>
    gmail.deliver({
      subject: `Recent ${index}`,
      at: now - (count - index) * 60_000,
    }),
  ).toReversed();
};

// Holds recent-body prefetch's first metadata request until released.
const holdingPrefetch = (gmail: Gmail, status = 200) => {
  const metadata = Promise.withResolvers<undefined>();
  const reached = Promise.withResolvers<undefined>();
  let responseStatus = status;
  const native: Gmail['native'] = {
    ...gmail.native,
    gmailRequest: async (path, query, request) => {
      // Finish synchronization only once prefetch owns the speculative lane.
      if (path === 'labels') {
        await reached.promise;
      }
      if (
        query.some(
          ([name, value]) =>
            name === 'metadataHeaders' && value === 'Content-Disposition',
        )
      ) {
        reached.resolve(undefined);
        await metadata.promise;
        if (responseStatus !== 200) {
          return { status: responseStatus, body: '{}' };
        }
      }
      return gmail.native.gmailRequest(path, query, request);
    },
  };
  return {
    native,
    reached: reached.promise,
    release: () => {
      metadata.resolve(undefined);
    },
    resume: () => {
      responseStatus = 200;
    },
  };
};

const recordingSyncPages = (gmail: Gmail, native: Gmail['native']) => {
  const pages: number[] = [];
  return {
    pages,
    native: {
      ...native,
      gmailRequest: (
        ...[path, query, request]: Parameters<Gmail['native']['gmailRequest']>
      ) => {
        if (path === 'history') {
          pages.push(historyPages(gmail).length);
        }
        return native.gmailRequest(path, query, request);
      },
    },
  };
};

const holdingBody = (native: Gmail['native'], id: string) => {
  const body = Promise.withResolvers<undefined>();
  const reached = Promise.withResolvers<undefined>();
  return {
    reached: reached.promise,
    release: () => {
      body.resolve(undefined);
    },
    native: {
      ...native,
      gmailRequest: async (
        ...[path, query, request]: Parameters<Gmail['native']['gmailRequest']>
      ) => {
        if (
          path === `messages/${id}` &&
          query.some(([name, value]) => name === 'format' && value === 'full')
        ) {
          reached.resolve(undefined);
          await body.promise;
        }
        return native.gmailRequest(path, query, request);
      },
    },
  };
};

// Holds the first prune that removes this body, before its new metadata is published.
const holdingBodyPrune = (native: Gmail['native'], id: string) => {
  const reached = Promise.withResolvers<undefined>();
  const release = Promise.withResolvers<undefined>();
  let holding = false;
  return {
    reached: reached.promise,
    hold: () => {
      holding = true;
    },
    release: () => release.resolve(undefined),
    native: {
      ...native,
      retainMessageBodies: async (...args) => {
        const reply = await native.retainMessageBodies(...args);
        if (holding && !args[1].includes(id)) {
          holding = false;
          reached.resolve(undefined);
          await release.promise;
        }
        return reply;
      },
    } satisfies Gmail['native'],
  };
};

// A provider action settles, but the following history read cannot refresh older segments.
const withoutHistoryAfterOrganizing = (gmail: Gmail, refuseAll = false) => {
  let refuseHistory = false;
  return {
    ...gmail.native,
    gmailModify: async (
      ...args: Parameters<Gmail['native']['gmailModify']>
    ) => {
      const reply = await gmail.native.gmailModify(...args);
      refuseHistory = true;
      return reply;
    },
    gmailRequest: (
      ...[path, query, request]: Parameters<Gmail['native']['gmailRequest']>
    ) =>
      (refuseAll || path === 'history') && refuseHistory
        ? Promise.reject(new Error('Controlled history outage'))
        : gmail.native.gmailRequest(path, query, request),
  };
};

// A mailbox with spam whose history is downloaded, and the All Mail IDs newest first.
const downloaded = async () => {
  const gmail = createGmail();
  const everything = mailbox(gmail, 500, 250);
  const spam = everything.slice(-5);
  for (const id of spam) {
    gmail.setLabel(id, 'SPAM', true);
  }
  const inbox = createInbox(gmail.native);
  await inbox.load();
  return {
    gmail,
    inbox,
    everything,
    allMailIds: everything.filter((id) => !spam.includes(id)),
  };
};

describe('gmail history backfill', () => {
  it('records an explicit synchronization even when its time equals its base during a rebase', async () => {
    expect.hasAssertions();
    vi.useFakeTimers({ toFake: ['Date'] });
    onTestFinished(() => {
      vi.useRealTimers();
    });
    const synchronizedAt = '2026-10-27T09:41:00.000Z';
    vi.setSystemTime(synchronizedAt);
    const gmail = createGmail();
    mailbox(gmail, 1, 0);
    const newer = createInbox(gmail.native);
    let competing = false;
    const inbox = createInbox({
      ...gmail.native,
      commitMailbox: async (...args) => {
        // oxlint-disable-next-line vitest/no-conditional-in-test -- Inject one competing successful refresh at the native CAS boundary.
        if (competing) {
          competing = false;
          vi.setSystemTime('2026-10-27T09:42:00Z');
          await newer.load();
        }
        return gmail.native.commitMailbox(...args);
      },
    });
    await inbox.load();
    await backfilled(inbox);
    vi.setSystemTime(synchronizedAt);
    competing = true;
    await inbox.load();
    expect(ready(newer.getSnapshot()).synchronizedAt).toBe(
      '2026-10-27T09:42:00.000Z',
    );
    expect(ready(inbox.getSnapshot()).synchronizedAt).toBe(synchronizedAt);
    const cache = await gmail.native.openMailbox();
    const relaunched = createInbox({
      ...gmail.native,
      openMailbox: () => Promise.resolve({ ...cache, availability: 'retry' }),
    });
    await relaunched.load();
    expect(ready(relaunched.getSnapshot()).synchronizedAt).toBe(synchronizedAt);
  });

  it('preserves the latest successful synchronization when an older history page rebases', async () => {
    expect.hasAssertions();
    vi.useFakeTimers({ toFake: ['Date'] });
    onTestFinished(() => {
      vi.useRealTimers();
    });
    const synchronizedAt = '2026-10-27T08:41:00.000Z';
    vi.setSystemTime('2026-10-27T09:41:00Z');
    const gmail = createGmail();
    mailbox(gmail, 1, 0);
    const history = holdingHistory(gmail);
    history.hold();
    onTestFinished(history.release);
    const inbox = createInbox(history.native);
    await inbox.load();
    await history.reached;

    vi.setSystemTime(synchronizedAt);
    const newer = createInbox({
      ...gmail.native,
      gmailRequest: (path, query, request) => {
        /* oxlint-disable vitest/no-conditional-in-test -- Only the competing store's background history is unavailable. */
        if (
          path === 'messages' &&
          query.some(
            ([name, value]) => name === 'maxResults' && value === '100',
          )
        ) {
          return Promise.resolve({ status: 503, body: '{}' });
        }
        /* oxlint-enable vitest/no-conditional-in-test */
        return gmail.native.gmailRequest(path, query, request);
      },
    });
    await newer.load();
    expect(ready(newer.getSnapshot()).synchronizedAt).toBe(synchronizedAt);
    newer.forget();

    history.release();
    await backfilled(inbox);
    expect(ready(inbox.getSnapshot()).synchronizedAt).toBe(synchronizedAt);
    const cache = await gmail.native.openMailbox();
    const relaunched = createInbox({
      ...gmail.native,
      openMailbox: () => Promise.resolve({ ...cache, availability: 'retry' }),
    });
    await relaunched.load();
    expect(ready(relaunched.getSnapshot()).synchronizedAt).toBe(synchronizedAt);
  });

  it('keeps a deletion when another store tries to save an older history page', async () => {
    expect.hasAssertions();
    const gmail = createGmail();
    const messages = mailbox(gmail, 300, 0);
    const writes = holdingSegmentWrites(gmail);
    onTestFinished(writes.release);
    const first = createInbox(writes.native);
    gmail.failPage('200', { code: 'unavailable' });
    await first.load();
    await vi.waitFor(() => {
      expect(ready(first.getSnapshot()).history).toMatchObject({
        downloaded: 200,
        paused: true,
      });
    });

    // The last page still includes the oldest message when it reaches storage.
    writes.hold();
    await first.load();
    await writes.reached;
    expect(ready(first.getSnapshot()).history?.paused).toBeUndefined();
    gmail.remove(at(messages, -1));
    const second = createInbox(gmail.native);
    await second.load();
    await backfilled(second);
    writes.release();
    await vi.waitFor(() => {
      expect(ready(first.getSnapshot()).history?.paused).toBe(true);
    });

    const requests = gmail.requests.length;
    const cache = await gmail.native.openMailbox();
    const offline = createInbox({
      ...gmail.native,
      openMailbox: () => Promise.resolve({ ...cache, availability: 'retry' }),
    });
    await offline.load();
    expect(ready(offline.getSnapshot()).history?.complete).toBe(true);
    await offline.showOlder('INBOX', 100);
    expect(ids(shown(offline, 'INBOX'))).toStrictEqual(messages.slice(0, -1));
    expect(gmail.requests).toHaveLength(requests);
  });

  it('reveals equal-timestamp pages without duplicating folded changes', async () => {
    expect.hasAssertions();
    const gmail = createGmail();
    const older = Array.from({ length: 1850 }, () =>
      gmail.deliver({ at: 1_700_000_000_000 }),
    );
    const newer = Array.from({ length: 450 }, () =>
      gmail.deliver({ at: 1_700_000_001_000 }),
    );
    const everything = [
      ...newer.toSorted().toReversed(),
      ...older.toSorted().toReversed(),
    ];
    const inbox = createInbox(gmail.native);
    await inbox.load();
    await backfilled(inbox);
    await scrolled(inbox, 'INBOX', everything.length);
    expect(ids(shown(inbox, 'INBOX'))).toStrictEqual(everything);
    // These originals lie beyond the fold's first 20 segments, which share their receipt.
    for (const id of older.slice(-250)) {
      gmail.markRead(id);
    }
    const folded = gmail.commits.length;
    await inbox.load();
    await vi.waitFor(() => {
      expect(saved(gmail)).toContain('"changes":[]');
    });
    // No fold step, the unfinished first included, may hold a changed message twice.
    expect(
      new Set(gmail.commits.slice(folded).map(downloadedIn)),
    ).toStrictEqual(new Set([everything.length]));
    expect(ready(inbox.getSnapshot()).history?.downloaded).toBe(
      everything.length,
    );
    await scrolled(inbox, 'INBOX', everything.length);
    expect(ids(shown(inbox, 'INBOX'))).toStrictEqual(everything);
    // 2,300 messages are downloaded, folded and scrolled twice; shared CI runners need longer.
  }, 30_000);

  it("keeps restored mail at an incomplete pass's equal-receipt boundary after folding and offline relaunch", async () => {
    expect.hasAssertions();
    const gmail = createGmail();
    const older = Array.from({ length: 650 }, () =>
      gmail.deliver({ at: 1_700_000_000_000 }),
    );
    const newer = Array.from({ length: 150 }, () =>
      gmail.deliver({ at: 1_700_000_001_000 }),
    );
    const restored = older.slice(0, 200);
    for (const id of restored) {
      gmail.setLabel(id, 'TRASH', true);
    }
    gmail.failPage('300', { code: 'unavailable' });
    const inbox = createInbox(gmail.native);
    await inbox.load();
    await vi.waitFor(() => {
      expect(ready(inbox.getSnapshot()).history?.paused).toBe(true);
    });
    for (const id of restored) {
      gmail.setLabel(id, 'TRASH', false);
    }
    gmail.failPage('300', { code: 'unavailable' });
    await inbox.load();
    await vi.waitFor(() => {
      expect(ready(inbox.getSnapshot()).history).toStrictEqual({
        downloaded: 500,
        total: 800,
        complete: false,
        paused: true,
      });
    });
    inbox.forget();
    const cache = await gmail.native.openMailbox();
    const relaunched = createInbox({
      ...gmail.native,
      openMailbox: () => Promise.resolve({ ...cache, availability: 'retry' }),
    });
    await relaunched.load();
    await scrolled(relaunched, 'INBOX', 500);
    expect(new Set(ids(shown(relaunched, 'INBOX')))).toStrictEqual(
      new Set([...newer, ...older.slice(0, 350)]),
    );
  });

  it("grows the wait between Gmail's usage limits that meet the backfill", async () => {
    expect.hasAssertions();
    vi.useFakeTimers({ shouldAdvanceTime: true });
    onTestFinished(() => {
      vi.useRealTimers();
    });
    const gmail = createGmail();
    mailbox(gmail, 650, 0);
    gmail.failPage('300', { status: 429 });
    const inbox = createInbox(gmail.native);
    await inbox.load();
    await vi.waitFor(() => {
      expect(ready(inbox.getSnapshot()).limit).toStrictEqual({ times: 1 });
    });

    // A minute later the Inbox synchronizes, but the backfill meets the limit again.
    gmail.failPage('300', { status: 429 });
    await vi.advanceTimersByTimeAsync(60_000);
    await vi.waitFor(() => {
      expect(ready(inbox.getSnapshot()).limit).toStrictEqual({ times: 2 });
    });

    // So the next wait is two minutes, after which the backfill finishes.
    const reached = gmail.requests.length;
    await vi.advanceTimersByTimeAsync(60_000);
    expect(gmail.requests).toHaveLength(reached);
    await vi.advanceTimersByTimeAsync(60_000);
    await backfilled(inbox);
  });

  it('recovers from a failed history read when scrolling again', async () => {
    expect.hasAssertions();
    const gmail = createGmail();
    mailbox(gmail, 400, 0);
    const read = vi
      .fn<Gmail['native']['openMailboxSegment']>()
      .mockImplementation(gmail.native.openMailboxSegment)
      .mockRejectedValueOnce({ code: 'unavailable' });
    const inbox = createInbox({
      ...gmail.native,
      openMailboxSegment: read,
    });
    await inbox.load();
    await backfilled(inbox);
    inbox.showOlder('INBOX');
    await vi.waitFor(() => {
      expect(read).toHaveBeenCalledWith(expect.anything(), expect.any(String));
    });
    await scrolled(inbox, 'INBOX', 400);
    expect(shown(inbox, 'INBOX')).toHaveLength(400);
  });

  it('closes access when scrolling discovers locked', async () => {
    expect.hasAssertions();
    const gmail = createGmail();
    mailbox(gmail, 400, 0);
    const removed = vi.fn<() => void>();
    const inbox = createInbox(
      {
        ...gmail.native,
        openMailboxSegment: vi
          .fn<Gmail['native']['openMailboxSegment']>()
          .mockRejectedValue({ code: 'locked' }),
      },
      { removed },
    );
    await inbox.load();
    await backfilled(inbox);
    inbox.showOlder('INBOX');
    await vi.waitFor(
      () => {
        expect(inbox.getSnapshot().kind).toBe('locked');
      },
      { interval: 1 },
    );
    expect(removed).not.toHaveBeenCalled();
  });

  it('downloads All Mail in pages after the Inbox is usable', async () => {
    expect.hasAssertions();
    const { gmail, inbox, everything, allMailIds } = await downloaded();
    // The Inbox listing came first; history pages follow in the background.
    expect(historyPages(gmail)).toStrictEqual([]);
    expect(ids(shown(inbox, 'INBOX'))).toStrictEqual(everything.slice(0, 200));
    await backfilled(inbox);
    expect(ready(inbox.getSnapshot()).history).toStrictEqual({
      downloaded: 495,
      total: 500,
      complete: true,
    });
    expect(historyPages(gmail)).toStrictEqual([
      '',
      ...Array.from({ length: 4 }, (_, page) => String((page + 1) * 100)),
    ]);
    // The document keeps checkpoints and segment names; the segments hold older messages.
    expect(savedIds(gmail)).not.toContain(allMailIds.at(-1));
  });

  it('reveals downloaded history while scrolling, without asking Gmail', async () => {
    expect.hasAssertions();
    const { gmail, inbox, everything, allMailIds } = await downloaded();
    await backfilled(inbox);
    inbox.openView(allMail);
    await vi.waitFor(
      () => {
        expect(shown(inbox, allMail)).toHaveLength(200);
      },
      { interval: 1 },
    );
    const requests = gmail.requests.length;
    await scrolled(inbox, allMail, 495);
    await scrolled(inbox, 'INBOX', 250);
    expect(gmail.requests).toHaveLength(requests);
    expect(ids(shown(inbox, allMail))).toStrictEqual(allMailIds);
    expect(ids(shown(inbox, 'INBOX'))).toStrictEqual(everything.slice(0, 250));
    const view = ready(inbox.getSnapshot()).views?.find(
      ({ label }) => label === allMail,
    );
    expect(view?.limited).toBeUndefined();
  });

  it('keeps whom downloaded Sent mail was addressed to', async () => {
    expect.hasAssertions();
    const gmail = createGmail();
    const sent = gmail.deliver({
      headers: { To: 'Maya Chen <maya@example.invalid>' },
    });
    gmail.setLabel(sent, 'SENT', true);
    mailbox(gmail, 250, 0);
    const inbox = createInbox(gmail.native);
    await inbox.load();
    await backfilled(inbox);
    expect(savedIds(gmail)).not.toContain(sent);
    await inbox.openView(allMail);
    await scrolled(inbox, allMail, 251);
    expect(shown(inbox, allMail).at(-1)).toMatchObject({
      id: sent,
      recipients: ['maya@example.invalid'],
    });
  });

  it('restores in All Inboxes while another mailbox awaits its first listing', async () => {
    expect.hasAssertions();
    const gmail = createGmail();
    const id = at(mailbox(gmail, 205, 0), 204);
    const savedInbox = createInbox(gmail.native);
    await savedInbox.load();
    await backfilled(savedInbox);
    const waiting = createInbox(createSyntheticGmail().native);
    await waiting.showSaved();
    const history = [savedInbox, waiting].map((inbox, index) => ({
      mailbox: { id: String(index), inbox, state: inbox.getSnapshot() },
      label: 'INBOX',
    }));
    const restore = (mailboxId: string) =>
      restoredSelection(
        {
          selected: { mailbox: mailboxId, id },
          history,
          listed: [],
          connections: history.map(({ mailbox }) => ({
            id: mailbox.id,
            state: 'connected',
          })),
          unlisted: history.some(({ mailbox }) => inboxUnlisted(mailbox.state)),
          shown: history.length,
        },
        false,
      );
    expect(restore('1')).toBeUndefined();
    expect(restore('0')).toBe(savedInbox);
  });

  it('keeps the restored reader open when a fold replaces its segment', async () => {
    expect.hasAssertions();
    const gmail = createGmail();
    const everything = mailbox(gmail, 500, 0);
    const inbox = createInbox(gmail.native);
    await inbox.load();
    await backfilled(inbox);
    const id = at(everything, 403);
    await inbox.showOlder('INBOX', { id });
    await inbox.readMessage(id);
    const counts = new Set<number>();
    onTestFinished(
      inbox.subscribe(() => {
        counts.add(shown(inbox, 'INBOX').length);
      }),
    );
    for (const changed of everything.slice(200, 410)) {
      gmail.markRead(changed);
    }
    await inbox.load();
    await vi.waitFor(() => {
      expect(savedChanges(gmail)).toBe(0);
      expect(shown(inbox, 'INBOX').at(-1)).toMatchObject({ id, unread: false });
    });
    expect(counts).toStrictEqual(new Set([201]));
    expect(inbox.messageBody(id)?.kind).toBe('ready');
  });

  it('restores a selection across a concurrent cache refresh', async () => {
    expect.hasAssertions();
    const gmail = createGmail();
    const id = at(mailbox(gmail, 205, 0), 204);
    const first = createInbox(gmail.native);
    await first.load();
    await backfilled(first);
    first.forget();
    const reached = Promise.withResolvers<undefined>();
    const release = Promise.withResolvers<undefined>();
    const inbox = createInbox({
      ...gmail.native,
      openMailboxSegment: async (...args) => {
        reached.resolve(undefined);
        await release.promise;
        return gmail.native.openMailboxSegment(...args);
      },
    });
    await inbox.showSaved();
    const restoring = inbox.showOlder('INBOX', { id });
    await reached.promise;
    const before = inbox.getSnapshot();
    const refreshing = inbox.load();
    try {
      await vi.waitFor(() => {
        expect(inbox.getSnapshot()).not.toBe(before);
      });
    } finally {
      release.resolve(undefined);
    }
    await Promise.all([restoring, refreshing]);
    expect(ids(shown(inbox, 'INBOX')).slice(200)).toStrictEqual([id]);
  });

  it('reveals one batch of downloaded history per scroll', async () => {
    expect.hasAssertions();
    const gmail = createGmail();
    mailbox(gmail, 500, 0);
    const read = vi
      .fn<Gmail['native']['openMailboxSegment']>()
      .mockImplementation(gmail.native.openMailboxSegment);
    const inbox = createInbox({
      ...gmail.native,
      openMailboxSegment: read,
    });
    await inbox.load();
    await backfilled(inbox);
    await scrolled(inbox, 'INBOX', 201);
    // One batch of 50 needs the first three pages of 100, not the whole mailbox.
    expect(shown(inbox, 'INBOX')).toHaveLength(300);
    expect(read.mock.calls.length).toBeLessThanOrEqual(3);
    const reads = read.mock.calls.length;
    await inbox.load();
    expect(read).toHaveBeenCalledTimes(reads);
  });

  it('reveals all downloaded history when search asks during a pending scroll', async () => {
    expect.hasAssertions();
    const gmail = createGmail();
    const everything = mailbox(gmail, 500, 0);
    const reached = Promise.withResolvers<undefined>();
    const release = Promise.withResolvers<undefined>();
    const inbox = createInbox({
      ...gmail.native,
      openMailboxSegment: async (...request) => {
        reached.resolve(undefined);
        await release.promise;
        return gmail.native.openMailboxSegment(...request);
      },
    });
    try {
      await inbox.load();
      await backfilled(inbox);
      const scroll = inbox.showOlder('INBOX');
      await reached.promise;
      const search = inbox.showOlder('INBOX', Infinity);
      release.resolve(undefined);
      await Promise.all([scroll, search]);

      expect(ids(shown(inbox, 'INBOX'))).toStrictEqual(everything);
    } finally {
      release.resolve(undefined);
    }
  });

  it("keeps search's request for a short Inbox, revealing the mail that arrivals push out", async () => {
    expect.hasAssertions();
    const gmail = createGmail();
    // 199 messages in the Inbox, one short of a full cache.
    const everything = mailbox(gmail, 300, 101);
    const inbox = createInbox(gmail.native);
    await inbox.load();
    await backfilled(inbox);
    await inbox.showOlder('INBOX', Infinity);
    const arrived = [
      gmail.deliver({ subject: 'Arrived first' }),
      gmail.deliver({ subject: 'Arrived second' }),
    ].toReversed();
    await inbox.load();

    await vi.waitFor(
      () => {
        expect(ids(shown(inbox, 'INBOX'))).toStrictEqual([
          ...arrived,
          ...everything.slice(0, 199),
        ]);
      },
      { interval: 1 },
    );
  });

  it('answers a repeated search that has read every segment without publishing again', async () => {
    expect.hasAssertions();
    const gmail = createGmail();
    const everything = mailbox(gmail, 500, 0);
    const inbox = createInbox(gmail.native);
    await inbox.load();
    await backfilled(inbox);
    await inbox.showOlder('INBOX', Infinity);
    expect(ids(shown(inbox, 'INBOX'))).toStrictEqual(everything);
    const published = vi.fn<() => void>();
    const unsubscribe = inbox.subscribe(published);
    await inbox.showOlder('INBOX', Infinity);
    await inbox.showOlder('INBOX', Infinity);
    unsubscribe();

    expect(published).not.toHaveBeenCalled();
  });

  // Opening nine views takes longer than most tests on a busy machine.
  it('forgets what a view revealed once the saved views leave it out', async () => {
    expect.hasAssertions();
    const gmail = createGmail();
    const travel = gmail.createLabel('Travel');
    const trips = Array.from({ length: 220 }, (_, index) => {
      const id = gmail.deliver({ subject: `Trip ${index}` });
      gmail.setLabel(id, travel, true);
      return id;
    }).toReversed();
    const others = Array.from({ length: 8 }, (_, index) => {
      const label = gmail.createLabel(`Other ${index}`);
      gmail.setLabel(gmail.deliver({ subject: `Other ${index}` }), label, true);
      return label;
    });
    const inbox = createInbox(gmail.native);
    await inbox.load();
    await backfilled(inbox);
    await inbox.openView(travel);
    await inbox.showOlder(travel, Infinity);
    expect(ids(shown(inbox, travel))).toStrictEqual(trips);
    // Eight more recently opened views leave Travel out of the saved views.
    for (const label of others) {
      await inbox.openView(label);
    }
    expect(
      ready(inbox.getSnapshot()).views?.some(({ label }) => label === travel),
    ).toBe(false);

    await inbox.openView(travel);
    expect(ids(shown(inbox, travel))).toStrictEqual(trips.slice(0, 200));
  }, 30_000);

  it('reveals saved arrivals no segment holds yet while their fold waits', async () => {
    expect.hasAssertions();
    const gmail = createGmail();
    const folding = holdingSegmentWrites(gmail);
    const inbox = createInbox(folding.native);
    try {
      await inbox.load();
      await backfilled(inbox);
      folding.hold();
      const arrived = Array.from({ length: 205 }, (_, index) =>
        gmail.deliver({ subject: `Arrived ${index}` }),
      ).toReversed();
      await inbox.load();
      expect(ids(shown(inbox, 'INBOX'))).toStrictEqual(arrived.slice(0, 200));
      await inbox.showOlder('INBOX', Infinity);

      expect(ids(shown(inbox, 'INBOX'))).toStrictEqual(arrived);
    } finally {
      folding.release();
    }
  });

  it('searches history the backfill stored after a short Inbox last synchronized', async () => {
    expect.hasAssertions();
    const gmail = createGmail();
    const everything = mailbox(gmail, 300, 291);
    // Archived between the Inbox's own messages, then restored with the oldest message.
    const between = at(everything, 3);
    const oldest = at(everything, -1);
    gmail.archive(between);
    const history = holdingHistory(gmail);
    history.hold();
    const inbox = createInbox(history.native);
    try {
      await inbox.load();
      await history.reached;
      gmail.setLabel(between, 'INBOX', true);
      gmail.setLabel(oldest, 'INBOX', true);
      history.release();
      await backfilled(inbox);
      expect(shown(inbox, 'INBOX').map(({ id }) => id)).not.toContain(between);

      await inbox.showOlder('INBOX', Infinity);

      expect(ids(shown(inbox, 'INBOX'))).toStrictEqual([
        ...everything.slice(0, 9),
        oldest,
      ]);
    } finally {
      history.release();
    }
  });

  it('searches stored mail dated among the cached rows after a scroll read every segment', async () => {
    expect.hasAssertions();
    const gmail = createGmail();
    const everything = mailbox(gmail, 300, 0);
    // Archived between the Inbox's own messages, then restored before its segment is stored.
    const between = at(everything, 3);
    gmail.archive(between);
    const history = holdingHistory(gmail);
    history.hold();
    const inbox = createInbox(history.native);
    try {
      await inbox.load();
      await history.reached;
      gmail.setLabel(between, 'INBOX', true);
      history.release();
      await backfilled(inbox);
      await scrolled(inbox, 'INBOX', everything.length - 1);
      expect(ids(shown(inbox, 'INBOX'))).not.toContain(between);

      await inbox.showOlder('INBOX', Infinity);

      expect(ids(shown(inbox, 'INBOX'))).toStrictEqual(everything);
    } finally {
      history.release();
    }
  });

  it('leaves mail archived after its history was stored out of a search', async () => {
    expect.hasAssertions();
    const gmail = createGmail();
    const everything = mailbox(gmail, 300, 291);
    const inbox = createInbox(gmail.native);
    await inbox.load();
    await backfilled(inbox);
    gmail.archive(at(everything, 1));
    await inbox.load();

    await inbox.showOlder('INBOX', Infinity);

    expect(ids(shown(inbox, 'INBOX'))).toStrictEqual([
      at(everything, 0),
      ...everything.slice(2, 9),
    ]);
  });

  it('searches restored mail older than a paused backfill has read, leaving the list contiguous', async () => {
    expect.hasAssertions();
    const gmail = createGmail();
    const everything = mailbox(gmail, 600, 0);
    const oldest = at(everything, -1);
    gmail.archive(oldest);
    gmail.failPage('300', { code: 'unavailable' });
    const inbox = createInbox(gmail.native);
    await inbox.load();
    await vi.waitFor(() => {
      expect(ready(inbox.getSnapshot()).history?.paused).toBe(true);
    });
    gmail.setLabel(oldest, 'INBOX', true);
    gmail.failPage('300', { code: 'unavailable' });
    await inbox.load();

    const end = inbox.searchHistory('INBOX');
    await inbox.showOlder('INBOX', Infinity);
    expect(ids(shown(inbox, 'INBOX'))).toStrictEqual([
      ...everything.slice(0, 300),
      oldest,
    ]);
    const unread = listedUnread(ready(inbox.getSnapshot()));

    end();
    expect(ids(shown(inbox, 'INBOX'))).toStrictEqual(everything.slice(0, 300));
    // Unread counts, in the sidebar and the badge, left out what only search listed.
    expect(listedUnread(ready(inbox.getSnapshot()))).toBe(unread);
  });

  it('keeps restored mail older than a paused backfill has read searchable after a fold', async () => {
    expect.hasAssertions();
    const gmail = createGmail();
    const everything = mailbox(gmail, 600, 0);
    const oldest = at(everything, -1);
    gmail.archive(oldest);
    gmail.failPage('300', { code: 'unavailable' });
    const inbox = createInbox(gmail.native);
    await inbox.load();
    await vi.waitFor(() => {
      expect(ready(inbox.getSnapshot()).history?.paused).toBe(true);
    });
    gmail.setLabel(oldest, 'INBOX', true);
    gmail.failPage('300', { code: 'unavailable' });
    await inbox.load();
    // Enough read changes to fold them into the segments while the pass stays paused.
    for (const id of everything.slice(0, 210)) {
      gmail.markRead(id);
    }
    gmail.failPage('300', { code: 'unavailable' });
    await inbox.load();
    await vi.waitFor(
      () => {
        expect(savedChanges(gmail)).toBeLessThan(200);
      },
      { interval: 1 },
    );

    const end = inbox.searchHistory('INBOX');
    await inbox.showOlder('INBOX', Infinity);
    const searched = ids(shown(inbox, 'INBOX'));
    end();

    expect(searched).toStrictEqual([...everything.slice(0, 300), oldest]);
  });

  it('folds held restored mail again once a paused backfill lists it', async () => {
    expect.hasAssertions();
    const gmail = createGmail();
    const everything = mailbox(gmail, 700, 0);
    const restored = everything.slice(400, 610);
    for (const id of restored) {
      gmail.setLabel(id, 'TRASH', true);
    }
    gmail.failPage('300', { code: 'unavailable' });
    const inbox = createInbox(gmail.native);
    await inbox.load();
    await vi.waitFor(() => {
      expect(ready(inbox.getSnapshot()).history?.paused).toBe(true);
    });
    // Restored below the pages read while the backfill stays paused, so the fold holds every one.
    for (const id of restored) {
      gmail.setLabel(id, 'TRASH', false);
    }
    await inbox.load();
    await vi.waitFor(
      () => {
        expect(saved(gmail)).toContain('"held":210');
      },
      { interval: 1 },
    );
    // After a relaunch the backfill lists all but the last ten held messages, then pauses again.
    inbox.forget();
    gmail.failPage('600', { code: 'unavailable' });
    const relaunched = createInbox(gmail.native);
    await relaunched.load();

    await vi.waitFor(
      () => {
        expect(savedChanges(gmail)).toBe(10);
      },
      { interval: 1 },
    );

    const end = relaunched.searchHistory('INBOX');
    await relaunched.showOlder('INBOX', Infinity);
    const searched = ids(shown(relaunched, 'INBOX'));
    end();

    expect(searched).toStrictEqual(expect.arrayContaining(restored));
  });

  it('searches the segments a pass after an expired history ID saved before it completes', async () => {
    expect.hasAssertions();
    const gmail = createGmail();
    const everything = mailbox(gmail, 500, 300);
    const history = holdingHistory(gmail, '300');
    const inbox = createInbox(history.native);
    try {
      await inbox.load();
      await backfilled(inbox);
      // Restored while Gmail's history ID has expired, so only the new pass lists it in the Inbox.
      const restored = at(everything, 250);
      gmail.expireHistory();
      gmail.setLabel(restored, 'INBOX', true);
      history.hold();
      await inbox.load();
      await history.reached;
      await inbox.showOlder('INBOX', Infinity);
      expect(ids(shown(inbox, 'INBOX'))).not.toContain(restored);

      const end = inbox.searchHistory('INBOX');
      await inbox.showOlder('INBOX', Infinity);
      expect(ids(shown(inbox, 'INBOX'))).toStrictEqual([
        ...everything.slice(0, 200),
        restored,
      ]);

      end();
      expect(ids(shown(inbox, 'INBOX'))).toStrictEqual(
        everything.slice(0, 200),
      );

      const relaunched = createInbox(gmail.native);
      await relaunched.showSaved();
      await relaunched.showOlder('INBOX', { id: restored });
      expect(ids(shown(relaunched, 'INBOX'))).toStrictEqual([
        ...everything.slice(0, 200),
        restored,
      ]);
    } finally {
      history.release();
    }
  });

  it('fulfils a pending scroll as backfill commits new pages', async () => {
    expect.hasAssertions();
    const gmail = createGmail();
    const everything = mailbox(gmail, 500, 0);
    const history = holdingHistory(gmail, '300');
    history.hold();
    const inbox = createInbox(history.native);
    try {
      await inbox.load();
      await history.reached;
      await scrolled(inbox, 'INBOX', 300);
      inbox.showOlder('INBOX');
      history.release();
      await backfilled(inbox);

      await vi.waitFor(
        () => {
          expect(ids(shown(inbox, 'INBOX'))).toStrictEqual(
            everything.slice(0, 400),
          );
        },
        { interval: 1 },
      );
    } finally {
      history.release();
    }
  });

  it('keeps SPAM and TRASH scrolling outside All Mail history reads', async () => {
    expect.hasAssertions();
    vi.useFakeTimers();
    const gmail = createSyntheticGmail();
    const all = mailbox(gmail, 450, 0);
    for (const id of all.slice(0, 210)) {
      gmail.setLabel(id, 'SPAM', true);
      gmail.setLabel(id, 'TRASH', true);
    }
    const read = vi
      .fn<Gmail['native']['openMailboxSegment']>()
      .mockImplementation(gmail.native.openMailboxSegment);
    const inbox = createInbox({
      ...gmail.native,
      openMailboxSegment: read,
    });
    try {
      const loading = inbox.load();
      await vi.runAllTimersAsync();
      await loading;
      expect(ready(inbox.getSnapshot()).history?.complete).toBe(true);
      for (const label of ['SPAM', 'TRASH'] as const) {
        const opening = inbox.openView(label);
        await vi.runAllTimersAsync();
        await opening;
        const before = shown(inbox, label);
        expect(before).toHaveLength(200);

        inbox.showOlder(label);
        await vi.runAllTimersAsync();

        expect(read).not.toHaveBeenCalled();
        expect(shown(inbox, label)).toStrictEqual(before);
        expect(
          ready(inbox.getSnapshot()).views?.find((view) => view.label === label)
            ?.limited,
        ).toBe(true);
      }
    } finally {
      inbox.forget();
      vi.useRealTimers();
    }
  });

  it('keeps older mail available when Gmail rejects the saved page token on relaunch', async () => {
    expect.hasAssertions();
    const gmail = createGmail();
    const everything = mailbox(gmail, 400, 0);
    gmail.failPage('300', { code: 'unavailable' });
    const inbox = createInbox(gmail.native);
    await inbox.load();
    await vi.waitFor(() => {
      expect(ready(inbox.getSnapshot()).history).toMatchObject({
        downloaded: 300,
        paused: true,
      });
    });
    inbox.forget();

    // Reject the saved token, then pause the replacement pass after its first page.
    const beforeRelaunch = historyPages(gmail).length;
    gmail.failPage('300', { status: 400 });
    gmail.failPage('100', { code: 'unavailable' });
    const relaunched = createInbox(gmail.native);
    await relaunched.load();
    await vi.waitFor(() => {
      expect(ready(relaunched.getSnapshot()).history).toMatchObject({
        downloaded: 100,
        complete: false,
        paused: true,
      });
    });
    expect(historyPages(gmail).slice(beforeRelaunch)).toStrictEqual([
      '300',
      '',
      '100',
    ]);
    await scrolled(relaunched, 'INBOX', 300);
    expect(ids(shown(relaunched, 'INBOX'))).toStrictEqual(
      everything.slice(0, 300),
    );

    await relaunched.load();
    await backfilled(relaunched);
    await scrolled(relaunched, 'INBOX', 400);
    expect(ids(shown(relaunched, 'INBOX'))).toStrictEqual(everything);
  });

  it('resumes an interrupted backfill after relaunch without rewinding or duplicating mail', async () => {
    expect.hasAssertions();
    const gmail = createGmail();
    const everything = mailbox(gmail, 500, 300);
    gmail.failPage('200', { code: 'unavailable' });
    const interrupted = createInbox(gmail.native);
    await interrupted.load();
    // The failed read pauses the backfill until the next synchronization.
    await vi.waitFor(
      () => {
        expect(ready(interrupted.getSnapshot()).history).toStrictEqual({
          downloaded: 200,
          total: 500,
          complete: false,
          paused: true,
        });
      },
      { interval: 1 },
    );
    expect(historyPages(gmail)).toContain('200');

    const relaunched = createInbox(gmail.native);
    await relaunched.load();
    await backfilled(relaunched);
    expect(historyPages(gmail)).toStrictEqual([
      '',
      '100',
      '200',
      '200',
      '300',
      '400',
    ]);
    relaunched.openView(allMail);
    await vi.waitFor(
      () => {
        expect(shown(relaunched, allMail)).toHaveLength(200);
      },
      { interval: 1 },
    );
    await scrolled(relaunched, allMail, 500);
    expect(ids(shown(relaunched, allMail))).toStrictEqual(everything);
  });

  it.each([
    { when: 'before', remaining: ['200', '300'] },
    { when: 'after', remaining: ['300'] },
  ] as const)(
    'resumes from the durable checkpoint when storage fails $when saving a history page',
    async ({ when, remaining }) => {
      expect.hasAssertions();
      const gmail = createGmail();
      const everything = mailbox(gmail, 400, 0);
      const inbox = createInbox(interruptedWrite(gmail, when));
      await inbox.load();
      await vi.waitFor(() => {
        expect(ready(inbox.getSnapshot()).history?.paused).toBe(true);
      });
      expect(ids(shown(inbox, 'INBOX'))).toStrictEqual(
        everything.slice(0, 200),
      );
      expect(historyPages(gmail)).toStrictEqual(['', '100', '200']);
      inbox.forget();

      const relaunched = createInbox(gmail.native);
      await relaunched.load();
      await backfilled(relaunched);
      expect(historyPages(gmail).slice(3)).toStrictEqual(remaining);
      await scrolled(relaunched, 'INBOX', everything.length);
      expect(ids(shown(relaunched, 'INBOX'))).toStrictEqual(everything);
    },
  );

  it('moves older mail between saved labels when a paused backfill resumes after relaunch', async () => {
    expect.hasAssertions();
    const gmail = createGmail();
    const everything = mailbox(gmail, 400, 0);
    const source = gmail.createLabel('Travel');
    const destination = gmail.createLabel('Receipts');
    const work = gmail.createLabel('Work');
    const recent = everything.slice(0, 200);
    const filed = at(everything, 240);
    const moved = at(everything, 250);
    const oldest = at(everything, -1);
    for (const id of [...recent, oldest]) {
      gmail.setLabel(id, source, true);
      gmail.setLabel(id, destination, true);
    }
    gmail.setLabel(filed, source, true);
    gmail.setLabel(moved, source, true);

    const inbox = createInbox(gmail.native);
    // Opening each label synchronizes again. Keep the fourth All Mail page unavailable.
    for (const synchronize of [
      inbox.load,
      () => inbox.openView(source),
      () => inbox.openView(destination),
    ]) {
      gmail.failPage('300', { code: 'unavailable' });
      await synchronize();
      await vi.waitFor(() => {
        expect(ready(inbox.getSnapshot()).history).toMatchObject({
          downloaded: 300,
          paused: true,
        });
      });
    }
    await inbox.showOlder(source);
    const trips = shown(inbox, source);
    expect(ids(trips)).toStrictEqual([...recent, filed, moved]);
    gmail.failModify({ lost: true });
    await inbox.organize(
      at(trips, recent.length),
      gmailAction.move(destination, source),
    );
    expect({
      pending: ready(inbox.getSnapshot()).pending,
      labels: new Set(gmail.labelsOf(filed)),
    }).toStrictEqual({ pending: 1, labels: new Set(['INBOX', destination]) });
    inbox.forget();

    // In Gmail, label the first message and move a second one while the app is closed.
    gmail.setLabel(filed, work, true);
    gmail.setLabel(moved, source, false);
    gmail.setLabel(moved, destination, true);
    const pages = historyPages(gmail).length;
    const relaunched = createInbox(gmail.native);
    await relaunched.load();
    await backfilled(relaunched);
    expect({
      pages: historyPages(gmail).slice(pages),
      pending: ready(relaunched.getSnapshot()).pending,
      writes: gmail.modifies,
    }).toStrictEqual({
      pages: ['300'],
      pending: 0,
      writes: [{ id: filed, add: [destination], remove: [source] }],
    });

    const requests = gmail.requests.length;
    await relaunched.showOlder(source);
    await relaunched.showOlder(destination);
    const receipts = shown(relaunched, destination);
    expect({
      requests: gmail.requests.length,
      travel: ids(shown(relaunched, source)),
      receipts: ids(receipts),
      labels: new Set(at(receipts, recent.length).labels),
    }).toStrictEqual({
      requests,
      travel: [...recent, oldest],
      receipts: [...recent, filed, moved, oldest],
      labels: new Set(['INBOX', destination, work]),
    });
  });

  it('rejects a queued move of older mail when Gmail recreates the label under the same name', async () => {
    expect.hasAssertions();
    const gmail = createGmail();
    const original = gmail.createLabel('Travel');
    const { inbox, everything, older } = await pausedInbox(gmail);
    gmail.failModify({ code: 'unavailable' });
    await inbox.organize(older, gmailAction.move(original));
    expect({
      pending: ready(inbox.getSnapshot()).pending,
      visible: ids(shown(inbox, 'INBOX')).includes(older.id),
    }).toStrictEqual({ pending: 1, visible: false });
    inbox.forget();

    gmail.deleteLabel(original);
    const replacement = gmail.createLabel('Travel');
    gmail.markRead(older.id);
    const relaunched = createInbox(gmail.native);
    await relaunched.load();
    await backfilled(relaunched);
    expect(ready(relaunched.getSnapshot())).toMatchObject({
      pending: 0,
      labels: [{ id: replacement, name: 'Travel' }],
      notice: {
        kind: 'rejected',
        action: gmailAction.move(original),
        message: { id: older.id },
      },
    });
    expect(gmail.modifies.flatMap(({ add }) => add)).not.toContain(replacement);
    expect({
      labels: gmail.labelsOf(older.id),
      pages: historyPages(gmail),
    }).toStrictEqual({
      labels: ['INBOX'],
      pages: ['', '100', '200', '300', '300'],
    });

    const requests = gmail.requests.length;
    await scrolled(relaunched, 'INBOX', 400);
    const restored = shown(relaunched, 'INBOX');
    expect({
      requests: gmail.requests.length,
      ids: ids(restored),
      unread: at(restored, 299).unread,
    }).toStrictEqual({ requests, ids: everything, unread: false });
  });

  it('keeps Mark as Read on an older message through an offline relaunch and resumed backfill', async () => {
    expect.hasAssertions();
    const gmail = createGmail();
    const { inbox, everything, older } = await pausedInbox(gmail);
    gmail.failModify({ code: 'unavailable' });
    await inbox.organize(older, gmailAction.read);
    inbox.forget();

    let access: Readonly<{ availability?: string }> = { availability: 'retry' };
    const relaunched = createInbox({
      ...gmail.native,
      openMailbox: async () => ({
        ...(await gmail.native.openMailbox()),
        ...access,
      }),
    });
    const progress = () => ({
      pages: historyPages(gmail),
      pending: ready(relaunched.getSnapshot()).pending,
      unread: shown(relaunched, 'INBOX').find(({ id }) => id === older.id)
        ?.unread,
      gmailUnread: gmail.labelsOf(older.id).includes('UNREAD'),
    });
    await relaunched.load();
    await scrolled(relaunched, 'INBOX', 300);
    expect(progress()).toStrictEqual({
      pages: ['', '100', '200', '300'],
      pending: 1,
      unread: false,
      gmailUnread: true,
    });

    access = {};
    await relaunched.load();
    await backfilled(relaunched);
    await scrolled(relaunched, 'INBOX', 400);
    expect(progress()).toStrictEqual({
      pages: ['', '100', '200', '300', '300'],
      pending: 0,
      unread: false,
      gmailUnread: false,
    });
    expect(ids(shown(relaunched, 'INBOX'))).toStrictEqual(everything);
  });

  it('applies new mail, deletions and read changes to downloaded history, also after folding them in', async () => {
    expect.hasAssertions();
    const gmail = createGmail();
    const everything = mailbox(gmail, 500, 300);
    const inbox = createInbox(gmail.native);
    await inbox.load();
    await backfilled(inbox);

    const read = at(everything, -2);
    gmail.remove(at(everything, -1));
    gmail.markRead(read);
    const arrived = gmail.deliver({ subject: 'Arrived later' });
    await inbox.load();
    inbox.openView(allMail);
    await vi.waitFor(
      () => {
        expect(shown(inbox, allMail)).toHaveLength(200);
      },
      { interval: 1 },
    );
    await scrolled(inbox, allMail, 499);
    expect(ids(shown(inbox, allMail))).toStrictEqual([
      arrived,
      ...everything.slice(0, -1),
    ]);
    expect(shown(inbox, allMail).at(-1)).toMatchObject({
      id: read,
      unread: false,
    });

    // Enough changes to fold them into the segments.
    const older = everything.slice(200, 410);
    for (const id of older) {
      gmail.markRead(id);
    }
    await inbox.load();
    await vi.waitFor(
      () => {
        expect(saved(gmail)).toContain('"changes":[]');
      },
      { interval: 1 },
    );

    const relaunched = createInbox(gmail.native);
    await relaunched.load();
    relaunched.openView(allMail);
    await vi.waitFor(
      () => {
        expect(shown(relaunched, allMail)).toHaveLength(200);
      },
      { interval: 1 },
    );
    await scrolled(relaunched, allMail, 499);
    expect(ids(shown(relaunched, allMail))).toStrictEqual([
      arrived,
      ...everything.slice(0, -1),
    ]);
    expect(
      shown(relaunched, allMail)
        .filter(({ id }) => older.includes(id))
        .every(({ unread }) => !unread),
    ).toBe(true);
  });

  it('reveals an older message added to a view after its segment was read', async () => {
    expect.hasAssertions();
    const gmail = createGmail();
    const everything = mailbox(gmail, 600, 0);
    const label = gmail.createLabel('History');
    for (const id of everything.slice(0, 300)) {
      gmail.setLabel(id, label, true);
    }
    const inbox = createInbox(gmail.native);
    await inbox.load();
    await backfilled(inbox);
    inbox.openView(label);
    await vi.waitFor(() => {
      expect(shown(inbox, label)).toHaveLength(200);
    });
    await scrolled(inbox, label, 300);
    inbox.showOlder(label);
    await vi.waitFor(() => {
      expect(
        ready(inbox.getSnapshot()).views?.find((view) => view.label === label)
          ?.limited,
      ).toBeUndefined();
    });
    const restored = at(everything, -1);
    gmail.setLabel(restored, label, true);
    await inbox.load();
    await vi.waitFor(() => {
      expect(ids(shown(inbox, label))).toStrictEqual([
        ...everything.slice(0, 300),
        restored,
      ]);
    });
    inbox.forget();
  });

  it('reveals archived history in the Archive view the unified Archive lists', async () => {
    expect.hasAssertions();
    const gmail = createGmail();
    const everything = mailbox(gmail, 600, 300);
    const inbox = createInbox(gmail.native);
    await inbox.load();
    await backfilled(inbox);
    inbox.openView(gmailArchive);
    await vi.waitFor(() => {
      expect(shown(inbox, gmailArchive)).toHaveLength(200);
    });
    await scrolled(inbox, gmailArchive, 300);
    expect(ids(shown(inbox, gmailArchive))).toStrictEqual(
      everything.slice(300),
    );
    inbox.forget();
  });

  it('reveals mail restored from Trash only once the newer history before it is read', async () => {
    expect.hasAssertions();
    const gmail = createGmail();
    const everything = mailbox(gmail, 660, 0);
    const restored = everything.slice(-60);
    for (const id of restored) {
      gmail.setLabel(id, 'TRASH', true);
    }
    const inbox = createInbox(gmail.native);
    await inbox.load();
    await backfilled(inbox);
    for (const id of restored) {
      gmail.setLabel(id, 'TRASH', false);
    }
    await inbox.load();
    await inbox.openView(allMail);

    await scrolled(inbox, allMail, 300);
    const visible = ids(shown(inbox, allMail));
    expect(visible).toStrictEqual(everything.slice(0, visible.length));
    await scrolled(inbox, allMail, everything.length);
    expect(ids(shown(inbox, allMail))).toStrictEqual(everything);
  });

  it.each([
    { mode: 'verified', access: {}, sync: 'current' },
    { mode: 'cache-only', access: { availability: 'retry' }, sync: 'retry' },
  ])(
    'drops revealed rows deleted while another Inbox folded completed history ($mode)',
    async ({ access, mode, sync }) => {
      expect.hasAssertions();
      const gmail = createGmail();
      const everything = mailbox(gmail, 500, 0);
      let cacheAccess: Readonly<{ availability?: string }> = {};
      const inbox = createInbox({
        ...gmail.native,
        openMailbox: async () => ({
          ...(await gmail.native.openMailbox()),
          ...cacheAccess,
        }),
      });
      await inbox.load();
      await backfilled(inbox);
      await scrolled(inbox, 'INBOX', 500);

      // Enough deletions to fold them into the segments.
      const removed = everything.slice(200, 400);
      for (const id of removed) {
        gmail.remove(id);
      }
      const other = createInbox(gmail.native);
      await other.load();
      await vi.waitFor(() => {
        expect(saved(gmail)).toContain('"changes":[]');
      });
      cacheAccess = access;
      const requests = gmail.requests.length;
      await inbox.load();
      expect(gmail.requests.length === requests).toBe(mode === 'cache-only');
      expect(ready(inbox.getSnapshot()).sync).toBe(sync);

      const gone = new Set(removed);
      await vi.waitFor(() => {
        expect(ids(shown(inbox, 'INBOX'))).toStrictEqual(
          everything.filter((id) => !gone.has(id)),
        );
      });
    },
  );

  it.each([
    {
      code: 'unavailable',
      state: { kind: 'ready', sync: 'current' },
      removals: 0,
    },
    { code: 'mailbox-revoked', state: { kind: 'loading' }, removals: 1 },
  ])(
    'recovers from $code while revealing an already committed fold',
    async ({ code, state, removals }) => {
      expect.hasAssertions();
      const gmail = createGmail();
      const everything = mailbox(gmail, 500, 0);
      const refusal = refusingFoldReveals(gmail, code);
      const removed = vi.fn<() => void>();
      const inbox = createInbox(refusal.native, { removed });
      await inbox.load();
      await backfilled(inbox);
      await scrolled(inbox, 'INBOX', 500);
      for (const id of everything.slice(200, 400)) {
        gmail.markRead(id);
      }
      refusal.arm();
      await inbox.load();

      await vi.waitFor(
        () => {
          expect(refusal.refused()).toBe(true);
          expect(inbox.getSnapshot()).toMatchObject(state);
          expect(removed).toHaveBeenCalledTimes(removals);
        },
        { interval: 1 },
      );
      expect(saved(gmail)).toContain('"changes":[]');
      refusal.resume();
      await inbox.load();
      expect(ready(inbox.getSnapshot()).sync).toBe('current');
      await scrolled(inbox, 'INBOX', 500);
      expect(ids(shown(inbox, 'INBOX'))).toStrictEqual(everything);
    },
  );

  it("ignores a former owner's reveal revocation while a reload waits", async () => {
    expect.hasAssertions();
    const gmail = createGmail();
    const everything = mailbox(gmail, 500, 0);
    const reached = Promise.withResolvers<undefined>();
    const release = Promise.withResolvers<undefined>();
    const read = vi.fn<Gmail['native']['openMailboxSegment']>(
      gmail.native.openMailboxSegment,
    );
    const removed = vi.fn<() => void>();
    const inbox = createInbox(
      {
        ...gmail.native,
        openMailboxSegment: read,
      },
      { removed },
    );
    await inbox.load();
    await backfilled(inbox);
    await scrolled(inbox, 'INBOX', 500);
    for (const id of everything.slice(200, 400)) {
      gmail.markRead(id);
    }
    const other = createInbox(gmail.native);
    await other.load();
    await vi.waitFor(() => {
      expect(saved(gmail)).toContain('"changes":[]');
    });

    read.mockImplementationOnce(async () => {
      reached.resolve(undefined);
      await release.promise;
      throw Object.assign(new Error('Controlled former-owner refusal'), {
        code: 'mailbox-revoked',
      });
    });
    const refreshing = inbox.load();
    try {
      await reached.promise;
      inbox.forget();
      const reopening = inbox.load();
      release.resolve(undefined);
      await refreshing;
      await reopening;

      expect(removed).not.toHaveBeenCalled();
      expect(ready(inbox.getSnapshot()).sync).toBe('current');
    } finally {
      release.resolve(undefined);
    }
  });

  it('keeps revealed rows and their reader when equal receipt dates span renamed segments', async () => {
    expect.hasAssertions();
    const gmail = createGmail();
    const everything = Array.from({ length: 500 }, () =>
      gmail.deliver({ at: Date.UTC(2026, 8, 1) }),
    );
    const inbox = createInbox(gmail.native);
    await inbox.load();
    await backfilled(inbox);
    await inbox.openView(allMail);
    const cached = new Set(ids(shown(inbox, allMail)));
    await scrolled(inbox, allMail, 400);
    const before = ids(shown(inbox, allMail));
    const openedId = at(
      before.filter((id) => !cached.has(id)),
      0,
    );
    await inbox.readMessage(openedId);
    expect(inbox.messageBody(openedId)?.kind).toBe('ready');
    const counts: number[] = [];
    const unsubscribe = inbox.subscribe(() => {
      counts.push(shown(inbox, allMail).length);
    });
    onTestFinished(unsubscribe);

    for (const id of everything.slice(150, 360)) {
      gmail.markRead(id);
    }
    await inbox.load();
    await vi.waitFor(
      () => {
        expect(saved(gmail)).toContain('"changes":[]');
      },
      { interval: 1 },
    );
    expect(inbox.messageBody(openedId)?.kind).toBe('ready');
    expect(Math.min(...counts)).toBeGreaterThanOrEqual(before.length);
    await scrolled(inbox, allMail, everything.length);
    expect(new Set(ids(shown(inbox, allMail)))).toStrictEqual(
      new Set(everything),
    );
  });

  it('keeps mail restored from Trash in date order among downloaded history', async () => {
    expect.hasAssertions();
    const gmail = createGmail();
    const everything = mailbox(gmail, 850, 0);
    const inbox = createInbox(gmail.native);
    await inbox.load();
    await backfilled(inbox);
    const trashed = [...everything.slice(300, 500), ...everything.slice(-50)];
    for (const id of trashed) {
      gmail.setLabel(id, 'TRASH', true);
    }
    await inbox.load();
    await vi.waitFor(() => {
      expect(saved(gmail)).toContain('"changes":[]');
    });
    for (const id of trashed) {
      gmail.setLabel(id, 'TRASH', false);
    }
    await inbox.load();
    await vi.waitFor(() => {
      expect(saved(gmail)).toContain('"changes":[]');
    });

    const relaunched = createInbox(gmail.native);
    await relaunched.load();
    relaunched.openView(allMail);
    await scrolled(relaunched, allMail, 400);
    expect(ids(shown(relaunched, allMail)).slice(0, 400)).toStrictEqual(
      everything.slice(0, 400),
    );
    await scrolled(relaunched, allMail, everything.length);
    expect(ids(shown(relaunched, allMail))).toStrictEqual(everything);
    expect(ready(relaunched.getSnapshot()).history?.downloaded).toBe(
      everything.length,
    );
  });

  it('scrolls past deleted history pages to reveal older Inbox and All Mail', async () => {
    expect.hasAssertions();
    const gmail = createGmail();
    const everything = mailbox(gmail, 400, 0);
    const inbox = createInbox(gmail.native);
    await inbox.load();
    await backfilled(inbox);
    // Stay below the fold threshold, leaving deleted rows in the first segments.
    for (const id of everything.slice(0, 150)) {
      gmail.remove(id);
    }
    await inbox.load();
    await inbox.openView(allMail);
    expect(shown(inbox, 'INBOX')).toHaveLength(200);
    expect(shown(inbox, allMail)).toHaveLength(200);
    const requests = gmail.requests.length;

    for (const label of ['INBOX', allMail] as const) {
      inbox.showOlder(label);
      await vi.waitFor(
        () => {
          expect(shown(inbox, label).length).toBeGreaterThan(200);
        },
        { interval: 1 },
      );
      expect(ids(shown(inbox, label))).toStrictEqual(
        everything.slice(150, 150 + shown(inbox, label).length),
      );
    }
    expect(gmail.requests).toHaveLength(requests);
  });

  it('marks a message read from All Mail history after Gmail marked it unread since the Thread loaded', async () => {
    expect.hasAssertions();
    const gmail = createGmail();
    const archived = gmail.deliver({ thread: 'a1', unread: false });
    gmail.archive(archived);
    mailbox(gmail, 200, 0);
    const reply = gmail.deliver({ thread: 'a1' });
    const inbox = createInbox(gmail.native);
    await inbox.load();
    await backfilled(inbox);
    await inbox.findThread(reply);
    expect(ready(inbox.getSnapshot()).found).toContainEqual(
      expect.objectContaining({ id: archived, unread: false }),
    );
    await inbox.openView(allMail);
    await scrolled(inbox, allMail, 202);

    gmail.setLabel(archived, 'UNREAD', true);
    await inbox.load();
    const row = at(shown(inbox, allMail), -1);
    expect(row).toMatchObject({ id: archived, unread: true });
    await inbox.readOpened(row);
    expect(gmail.labelsOf(archived)).not.toContain('UNREAD');
  });

  it('keeps read, archive and deleted settlement on revealed mail if history refresh fails', async () => {
    expect.hasAssertions();
    const gmail = createGmail();
    mailbox(gmail, 300, 0);
    const inbox = createInbox(withoutHistoryAfterOrganizing(gmail));
    await inbox.load();
    await backfilled(inbox);
    await scrolled(inbox, 'INBOX', 300);
    const revealed = shown(inbox, 'INBOX');
    const toRead = at(revealed, -1);
    const toArchive = at(revealed, -2);
    const toDelete = at(revealed, -3);
    expect(toRead.unread).toBe(true);

    await inbox.organize(toRead, gmailAction.read);
    expect({
      pending: ready(inbox.getSnapshot()).pending,
      count: shown(inbox, 'INBOX').length,
      unread: shown(inbox, 'INBOX').find(({ id }) => id === toRead.id)?.unread,
    }).toStrictEqual({ pending: 0, count: 300, unread: false });

    await inbox.organize(toArchive, gmailAction.archive);
    expect({
      pending: ready(inbox.getSnapshot()).pending,
      count: shown(inbox, 'INBOX').length,
      archived: shown(inbox, 'INBOX').find(({ id }) => id === toArchive.id),
    }).toStrictEqual({ pending: 0, count: 299, archived: undefined });

    gmail.remove(toDelete.id);
    await inbox.organize(toDelete, gmailAction.read);
    expect({
      pending: ready(inbox.getSnapshot()).pending,
      count: shown(inbox, 'INBOX').length,
      deleted: shown(inbox, 'INBOX').find(({ id }) => id === toDelete.id),
    }).toStrictEqual({ pending: 0, count: 298, deleted: undefined });
    inbox.forget();
  });

  it('keeps older Inbox and All Mail available when a confirmed removal cannot refill its recent cache', async () => {
    expect.hasAssertions();
    const gmail = createGmail();
    const everything = mailbox(gmail, 300, 0);
    const native = withoutHistoryAfterOrganizing(gmail, true);
    const inbox = createInbox(native);
    await inbox.load();
    await backfilled(inbox);
    inbox.openView(allMail);
    await vi.waitFor(
      () => {
        expect(shown(inbox, allMail)).toHaveLength(200);
      },
      { interval: 1 },
    );
    await scrolled(inbox, 'INBOX', 300);
    await scrolled(inbox, allMail, 300);
    await inbox.organize(at(shown(inbox, 'INBOX'), 0), gmailAction.trash);
    expect(ids(shown(inbox, 'INBOX'))).toStrictEqual(everything.slice(1));
    expect(ids(shown(inbox, allMail))).toStrictEqual(everything.slice(1));
    inbox.forget();

    const relaunched = createInbox(native);
    await relaunched.load();
    expect(
      ready(relaunched.getSnapshot()).views?.find(
        (view) => view.label === allMail,
      )?.limited,
    ).toBe(true);
    await scrolled(relaunched, 'INBOX', 299);
    await scrolled(relaunched, allMail, 299);
    expect(ids(shown(relaunched, 'INBOX'))).toStrictEqual(everything.slice(1));
    expect(ids(shown(relaunched, allMail))).toStrictEqual(everything.slice(1));
    relaunched.forget();
  });

  it.each([
    { history: 'completed empty', kept: 0 },
    { history: 'emptied after completing', kept: 250 },
  ])(
    'keeps mail arriving after a $history history scrollable offline',
    async ({ kept }) => {
      expect.hasAssertions();
      const gmail = createGmail();
      const before = mailbox(gmail, kept, 0);
      const inbox = createInbox(gmail.native);
      await inbox.load();
      await backfilled(inbox);

      for (const id of before) {
        gmail.remove(id);
      }
      await inbox.load();
      await vi.waitFor(() => {
        expect(saved(gmail)).toContain('"changes":[]');
      });
      const arrived = mailbox(gmail, 300, 0);
      await inbox.load();
      await vi.waitFor(() => {
        expect(saved(gmail)).toContain('"changes":[]');
      });

      const relaunched = createInbox(gmail.native);
      await relaunched.load();
      await scrolled(relaunched, 'INBOX', 300);
      expect(ids(shown(relaunched, 'INBOX'))).toStrictEqual(arrived);
    },
  );

  it("runs recent-body prefetch and history backfill in the connection's one speculative lane", async () => {
    expect.hasAssertions();
    vi.useFakeTimers();
    const gmail = createSyntheticGmail();
    recentMailbox(gmail, 60);
    const prefetch = holdingPrefetch(gmail);
    const inbox = createInbox(prefetch.native);
    try {
      const loading = inbox.load();
      await vi.runAllTimersAsync();
      await loading;
      await prefetch.reached;
      expect(historyPages(gmail)).toStrictEqual([]);

      prefetch.release();
      await vi.runAllTimersAsync();
      expect(ready(inbox.getSnapshot()).history?.complete).toBe(true);
      expect(historyPages(gmail)).toStrictEqual(['']);
    } finally {
      prefetch.release();
      inbox.forget();
      vi.useRealTimers();
    }
  });

  it.each([401, 503])(
    'pauses queued history after prefetch receives HTTP %s until the next synchronization',
    async (status) => {
      expect.hasAssertions();
      vi.useFakeTimers();
      const gmail = createSyntheticGmail();
      recentMailbox(gmail, 60);
      const prefetch = holdingPrefetch(gmail, status);
      const inbox = createInbox(prefetch.native);
      try {
        const loading = inbox.load();
        await vi.runAllTimersAsync();
        await loading;
        prefetch.release();
        await vi.runAllTimersAsync();
        expect(historyPages(gmail)).toStrictEqual([]);

        prefetch.resume();
        const refreshing = inbox.load();
        await vi.runAllTimersAsync();
        await refreshing;
        expect(ready(inbox.getSnapshot()).history?.complete).toBe(true);
      } finally {
        prefetch.release();
        inbox.forget();
        vi.useRealTimers();
      }
    },
  );

  it('keeps revealed history outside the bounded recent-body prefetch selection', async () => {
    expect.hasAssertions();
    vi.useFakeTimers();
    const gmail = createSyntheticGmail();
    const everything = recentMailbox(gmail, 300);
    const inbox = createInbox(gmail.native);
    try {
      const loading = inbox.load();
      await vi.runAllTimersAsync();
      await loading;
      inbox.showOlder('INBOX');
      await vi.runAllTimersAsync();
      expect(shown(inbox, 'INBOX')).toHaveLength(300);

      const refreshing = inbox.load();
      await vi.runAllTimersAsync();
      await refreshing;
      expect([...gmail.cachedBodies().keys()]).toStrictEqual(
        everything.slice(0, 200),
      );
    } finally {
      inbox.forget();
      vi.useRealTimers();
    }
  });

  it('keeps an opened history body across a relaunch until its message leaves All Mail', async () => {
    expect.hasAssertions();
    const gmail = createGmail();
    const oldest = at(mailbox(gmail, 300, 0), 299);
    const inbox = createInbox(gmail.native);
    await inbox.load();
    await backfilled(inbox);
    await scrolled(inbox, 'INBOX', 300);
    await inbox.readMessage(oldest);
    inbox.forget();

    // Synchronization prunes bodies outside the cached views; this one stays with its history.
    const relaunched = createInbox(gmail.native);
    await relaunched.load();
    await scrolled(relaunched, 'INBOX', 300);
    const before = gmail.requests.length;
    await relaunched.readMessage(oldest);

    expect(relaunched.messageBody(oldest)?.kind).toBe('ready');
    expect(gmail.requests.slice(before).map(({ path }) => path)).not.toContain(
      `messages/${oldest}`,
    );

    gmail.remove(oldest);
    await relaunched.load();

    await expect(relaunched.savedBodies([oldest])).resolves.toStrictEqual(
      new Set(),
    );
  });

  it('keeps history bodies opened before or during an expired-history pass only if that pass lists them', async () => {
    expect.hasAssertions();
    const gmail = createGmail();
    const everything = mailbox(gmail, 300, 0);
    const [removed, trashed, keptBefore, keptDuring] = [
      at(everything, -1),
      at(everything, -2),
      at(everything, -3),
      at(everything, -4),
    ];
    const history = holdingHistory(gmail);
    const inbox = createInbox(history.native);
    await inbox.load();
    await backfilled(inbox);
    await scrolled(inbox, 'INBOX', 300);
    await inbox.readMessage(removed);
    await inbox.readMessage(keptBefore);

    // The fake keeps its history ID until the next change, so expire before removing or trashing.
    gmail.expireHistory();
    gmail.remove(removed);
    gmail.setLabel(trashed, 'TRASH', true);
    history.hold();
    await inbox.load();
    expect(ready(inbox.getSnapshot()).history?.complete).toBe(false);
    await inbox.readMessage(trashed);
    await inbox.readMessage(keptDuring);
    await expect(
      inbox.savedBodies([removed, trashed, keptBefore, keptDuring]),
    ).resolves.toStrictEqual(
      new Set([removed, trashed, keptBefore, keptDuring]),
    );

    history.release();
    await backfilled(inbox);
    await inbox.load();
    const scope = Schema.decodeSync(
      Schema.Struct({ address: Schema.String, generation: Schema.String }),
    )(await history.native.openMailbox());
    // Inspect physical membership: savedBodies leaves out messages the Inbox no longer lists.
    const { stored } = await history.native.listMessageBodies(scope, [
      removed,
      trashed,
      keptBefore,
      keptDuring,
    ]);
    expect(new Set(stored)).toStrictEqual(new Set([keptBefore, keptDuring]));
  });

  it('shows a downloaded body when a concurrent commit moves its message into revealed history', async () => {
    expect.hasAssertions();
    const gmail = createGmail();
    const id = at(mailbox(gmail, 300, 0), 199);
    const pruning = holdingBodyPrune(gmail.native, id);
    const inbox = createInbox(pruning.native);
    await inbox.load();
    await backfilled(inbox);
    await scrolled(inbox, 'INBOX', 300);
    gmail.deliver({ subject: 'New arrival' });
    pruning.hold();
    const refreshing = inbox.load();
    try {
      await pruning.reached;
      const reading = inbox.readMessage(id);
      // Let the download reach body admission while metadata publication is held.
      await setImmediate();
      pruning.release();
      await refreshing;
      await reading;

      expect(ids(shown(inbox, 'INBOX'))).toContain(id);
      expect(inbox.messageBody(id)?.kind).toBe('ready');
      await inbox.load();
      await expect(inbox.savedBodies([id])).resolves.toStrictEqual(
        new Set([id]),
      );
    } finally {
      pruning.release();
    }
  });

  it.each(['before', 'after'] as const)(
    'does not retain a deleted history body when another store removes it %s body admission',
    async (when) => {
      expect.hasAssertions();
      const gmail = createGmail();
      const id = at(mailbox(gmail, 300, 0), -1);
      const reached = Promise.withResolvers<undefined>();
      const release = Promise.withResolvers<undefined>();
      const first = createInbox({
        ...gmail.native,
        commitMessageBody: async (...args) => {
          /* oxlint-disable vitest/no-conditional-in-test -- Hold the native boundary on the table-selected side of admission. */
          if (when === 'before') {
            reached.resolve(undefined);
            await release.promise;
          }
          const result = await gmail.native.commitMessageBody(...args);
          if (when === 'after') {
            reached.resolve(undefined);
            await release.promise;
          }
          /* oxlint-enable vitest/no-conditional-in-test */
          return result;
        },
      });
      let refusePruning = false;
      const second = createInbox({
        ...gmail.native,
        retainMessageBodies: (...args) =>
          // oxlint-disable-next-line vitest/no-conditional-in-test -- Inject pruning unavailability only during the competing deletion.
          refusePruning
            ? Promise.reject(new Error('Controlled pruning outage'))
            : gmail.native.retainMessageBodies(...args),
      });
      try {
        await second.load();
        await backfilled(second);
        await first.load();
        await backfilled(first);
        await scrolled(first, 'INBOX', 300);
        const reading = first.readMessage(id);
        await reached.promise;
        gmail.remove(id);
        // A failed best-effort prune must not let a late reader adopt the deleted body.
        refusePruning = when === 'after';
        await second.load();
        release.resolve(undefined);
        await reading;
        refusePruning = false;
        await second.load();
        const scope = Schema.decodeSync(
          Schema.Struct({ address: Schema.String, generation: Schema.String }),
        )(await gmail.native.openMailbox());
        // Inspect physical membership: the removed row alone makes savedBodies return empty.
        await expect(
          gmail.native.listMessageBodies(scope, [id]),
        ).resolves.toMatchObject({
          stored: [],
        });
      } finally {
        release.resolve(undefined);
        first.forget();
        second.forget();
      }
    },
  );

  it('keeps a restored history body when synchronization rebases over its retention record', async () => {
    expect.hasAssertions();
    const gmail = createGmail();
    const id = at(mailbox(gmail, 300, 0), -1);
    const reached = Promise.withResolvers<undefined>();
    const release = Promise.withResolvers<undefined>();
    let refuseHistory = false;
    let holdLabels = false;
    const native: Gmail['native'] = {
      ...gmail.native,
      gmailRequest: async (path, query, scope) => {
        /* oxlint-disable vitest/no-conditional-in-test -- Keep reconciliation incomplete and hold the competing synchronization at its provider boundary. */
        if (
          refuseHistory &&
          path === 'messages' &&
          query.some(
            ([name, value]) => name === 'maxResults' && value === '100',
          )
        ) {
          return { status: 503, body: '{}' };
        }
        if (holdLabels && path === 'labels') {
          reached.resolve(undefined);
          await release.promise;
        }
        /* oxlint-enable vitest/no-conditional-in-test */
        return gmail.native.gmailRequest(path, query, scope);
      },
    };
    const reader = createInbox(native);
    const writer = createInbox(native);
    try {
      await reader.load();
      await backfilled(reader);
      gmail.setLabel(id, 'TRASH', true);
      await reader.load();
      refuseHistory = true;
      gmail.expireHistory();
      gmail.deliver({ subject: 'Starts the new history checkpoint' });
      await reader.load();
      gmail.setLabel(id, 'TRASH', false);
      await reader.load();
      await scrolled(reader, 'INBOX', 301);
      holdLabels = true;
      const syncing = writer.load();
      await reached.promise;
      await reader.readMessage(id);
      await expect(reader.savedBodies([id])).resolves.toStrictEqual(
        new Set([id]),
      );
      release.resolve(undefined);
      await syncing;
      await expect(reader.savedBodies([id])).resolves.toStrictEqual(
        new Set([id]),
      );
    } finally {
      release.resolve(undefined);
      reader.forget();
      writer.forget();
    }
  });

  it('opens a message while history backfill holds the speculative lane', async () => {
    expect.hasAssertions();
    const gmail = createGmail();
    const [newest] = mailbox(gmail, 300, 0);
    const history = holdingHistory(gmail);
    history.hold();
    const inbox = createInbox(history.native);
    await inbox.load();
    await history.reached;
    await inbox.readMessage(at([newest], 0));

    expect(inbox.messageBody(at([newest], 0))?.kind).toBe('ready');

    history.release();
    await backfilled(inbox);
  });

  it('lets a queued synchronization run before the next history page', async () => {
    expect.hasAssertions();
    const gmail = createGmail();
    mailbox(gmail, 400, 0);
    const history = holdingHistory(gmail);
    history.hold();
    const sync = recordingSyncPages(gmail, history.native);
    const inbox = createInbox(sync.native);
    await inbox.load();
    await history.reached;
    sync.pages.length = 0;
    const refresh = inbox.load();
    history.release();
    await refresh;
    await backfilled(inbox);

    expect(sync.pages[0]).toBe(1);
  });

  it('rechecks interactive priority after waiting for the speculative lane', async () => {
    expect.hasAssertions();
    vi.useFakeTimers();
    // This journey isolates scheduler admission; persistence journeys use createGmail above.
    const gmail = createSyntheticGmail();
    const older = at(mailbox(gmail, 1, 0), 0);
    recentMailbox(gmail, 1);
    const prefetch = holdingPrefetch(gmail);
    const body = holdingBody(prefetch.native, older);
    const inbox = createInbox(body.native);
    try {
      const loading = inbox.load();
      await vi.runAllTimersAsync();
      await loading;
      const reading = inbox.readMessage(older);
      await body.reached;
      prefetch.release();
      await vi.runAllTimersAsync();

      expect(historyPages(gmail)).toStrictEqual([]);

      // Waiting for that body must not keep a foreground refresh's sync permit.
      const refreshing = inbox.load();
      await vi.runAllTimersAsync();
      await refreshing;

      body.release();
      await reading;
      await vi.runAllTimersAsync();
      expect(ready(inbox.getSnapshot()).history?.complete).toBe(true);
    } finally {
      body.release();
      prefetch.release();
      inbox.forget();
      vi.useRealTimers();
    }
  });

  it('keeps newer read changes when a replacement history download resumes after relaunch', async () => {
    expect.hasAssertions();
    const gmail = createGmail();
    const everything = mailbox(gmail, 500, 300);
    const inbox = createInbox(gmail.native);
    await inbox.load();
    await backfilled(inbox);
    inbox.openView(allMail);
    await vi.waitFor(() => {
      expect(shown(inbox, allMail)).toHaveLength(200);
    });
    await scrolled(inbox, allMail, 500);

    // A pre-expiry overlay must stay visible during reconciliation, then lose mail the new pass
    // no longer lists. Otherwise that old overlay can resurrect a provider-deleted message.
    gmail.markRead(at(everything, -1));
    gmail.markRead(at(everything, -3));
    await inbox.load();
    // The fake keeps its history ID until the next change, so expire before removing.
    gmail.expireHistory();
    gmail.remove(at(everything, -1));
    gmail.failPage('300', { code: 'unavailable' });
    await inbox.load();
    await vi.waitFor(() => {
      expect(ready(inbox.getSnapshot()).history).toMatchObject({
        downloaded: 300,
        complete: false,
        paused: true,
      });
    });
    expect(ids(shown(inbox, allMail))).toStrictEqual(everything);
    // Both passes already saved this message as unread on the third page.
    const changed = at(shown(inbox, allMail), 249);
    expect(changed.unread).toBe(true);
    inbox.forget();

    gmail.markRead(changed.id);
    const pages = historyPages(gmail).length;
    const history = holdingHistory(gmail);
    history.hold();
    const relaunched = createInbox(history.native);
    try {
      await relaunched.load();
      await history.reached;
      await relaunched.showOlder(allMail, 300);
      expect(ids(shown(relaunched, allMail))).toStrictEqual(everything);
      expect(shown(relaunched, allMail).at(-3)?.unread).toBe(false);
    } finally {
      history.release();
    }
    await backfilled(relaunched);
    expect(historyPages(gmail).slice(pages)).toStrictEqual(['300', '400']);
    await vi.waitFor(() => {
      expect(ids(shown(relaunched, allMail))).toStrictEqual(
        everything.slice(0, -1),
      );
    });
    expect(
      shown(relaunched, allMail).find(({ id }) => id === changed.id)?.unread,
    ).toBe(false);
  });

  it('backfills thousands of messages in pages', async () => {
    expect.hasAssertions();
    const gmail = createGmail();
    const everything = mailbox(gmail, 2500, 2000);
    const inbox = createInbox(gmail.native);
    await inbox.load();
    await backfilled(inbox);
    expect(ready(inbox.getSnapshot()).history).toStrictEqual({
      downloaded: 2500,
      total: 2500,
      complete: true,
    });
    expect(historyPages(gmail)).toHaveLength(25);
    expect(savedIds(gmail)).not.toContain(everything.at(-1));

    inbox.openView(allMail);
    await vi.waitFor(
      () => {
        expect(shown(inbox, allMail)).toHaveLength(200);
      },
      { interval: 1 },
    );
    await scrolled(inbox, allMail, 1000);
    expect(ids(shown(inbox, allMail)).slice(0, 1000)).toStrictEqual(
      everything.slice(0, 1000),
    );
  }, 60_000);
});
