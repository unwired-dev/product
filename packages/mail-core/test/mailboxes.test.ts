import * as Effect from 'effect/Effect';

import type { ImapInboxState } from '../src/imap-inbox.ts';
import type { GmailInboxState } from '../src/inbox-store.ts';
import type {
  Mailbox,
  NativeGmailMailboxes,
  OnlineSearch,
} from '../src/mailboxes.ts';
import type { MailboxConnection } from '../src/registration.ts';

import { allMail, gmailAction, resultView } from '../src/gmail-actions.ts';
import { threadMessages } from '../src/inbox-store.ts';
import {
  createGmailSearch,
  createMailboxes,
  inboxChoice,
  inboxMessages,
  mailboxSidebar,
  matchedRanges,
  messageDateSections,
  searchGmail,
  searchMessages,
  unifiedMailbox,
} from '../src/mailboxes.ts';
import { createRegistrationFlow } from '../src/registration-flow.ts';
import {
  createRegistration,
  defaultProfile,
  mailboxesOf,
} from '../src/registration.ts';
import {
  createSyntheticGmail,
  syntheticConnections,
} from '../src/testing/gmail-mailbox.ts';
import { createRegistrationScenario } from '../src/testing/registration-scenarios.ts';
import { syntheticMailboxes } from '../src/testing/registration-vault.ts';

const alex = syntheticMailboxes['alex@example.invalid'];
const other = syntheticMailboxes['other@example.invalid'];

const ready = (state: GmailInboxState) => {
  if (state.kind !== 'ready') {
    throw new Error(`Expected a ready Inbox, received ${state.kind}`);
  }
  return state;
};

const mailbox = (mailboxes: readonly Mailbox[], id: string) => {
  const found = mailboxes.find((item) => item.id === id);
  if (found === undefined) {
    throw new Error(`Expected mailbox ${id}`);
  }
  return found;
};

const onlineAnswer = <T>(answer: T | undefined): T => {
  if (answer === undefined) {
    throw new Error('Expected an online search answer');
  }
  return answer;
};

// A Gmail result of an online search answer, by its ID.
const gmailResult = (
  answer:
    | Readonly<{
        results: ReadonlyArray<
          Readonly<{ message: OnlineSearch['results'][number]['message'] }>
        >;
      }>
    | undefined,
  id: string,
) => {
  const message = onlineAnswer(answer).results.find(
    (result) => result.message.id === id,
  )?.message;
  if (message === undefined || !('threadId' in message)) {
    throw new Error(`Expected Gmail result ${id}`);
  }
  return message;
};

const at = (day: number) => Date.UTC(2026, 8, day);

// Native mailbox reads while `pending` holds, as native code answers while a restore verifies a
// connection again: invalidated, never refused.
const pendingWhile = (
  pending: () => boolean,
  native: NativeGmailMailboxes,
): NativeGmailMailboxes => {
  const invalidated = () =>
    Promise.reject(
      Object.assign(new Error('Synthetic mailbox-invalidated'), {
        code: 'mailbox-invalidated',
      }),
    );
  return {
    ...native,
    openMailbox: (connection) =>
      pending() ? invalidated() : native.openMailbox(connection),
    gmailRequest: (path, query, scope) =>
      pending() ? invalidated() : native.gmailRequest(path, query, scope),
  };
};

// The open sections and waiting connections of a sidebar projection, in its order.
const sectionsOf = (sidebar: ReturnType<typeof mailboxSidebar>) =>
  sidebar.entries.flatMap((entry) =>
    'section' in entry ? [entry.section] : [],
  );
const waitingOf = (sidebar: ReturnType<typeof mailboxSidebar>) =>
  sidebar.entries.flatMap((entry) =>
    'waiting' in entry ? [entry.waiting] : [],
  );

// Every connection of the Default Profile, which owns every connection listed before Profiles.
const everything = { profile: defaultProfile };

// Whether a Gmail request from `connection` is an online search of `mailbox`.
const searchesIn = (
  mailbox: string,
  connection: string,
  query: ReadonlyArray<readonly [string, string]>,
) => connection === mailbox && query.some(([name]) => name === 'q');

const firstOf = <T>(items: readonly T[]) => {
  const [item] = items;
  if (item === undefined) {
    throw new Error('Expected an item');
  }
  return item;
};

const attachmentsOf = (inbox: Mailbox['inbox'], id: string) => {
  const attachments = inbox.messageAttachments(id);
  if (attachments === undefined) {
    throw new Error('Expected attachment metadata');
  }
  return attachments;
};

// Holds every body download until released, counting how many run at once overall and per
// connection.
function holdingBodies(base: NativeGmailMailboxes) {
  let active = 0;
  let most = 0;
  let mostPerConnection = 0;
  let started = 0;
  const starts: Array<{ total: number; resolve: () => void }> = [];
  const perConnection = new Map<string, number>();
  const waiting: Array<() => void> = [];
  const native: NativeGmailMailboxes = {
    ...base,
    gmailRequest: async (path, query, scope) => {
      if (
        query.some(([name, value]) => name === 'format' && value === 'full')
      ) {
        active += 1;
        most = Math.max(most, active);
        const count = (perConnection.get(scope.connection) ?? 0) + 1;
        perConnection.set(scope.connection, count);
        mostPerConnection = Math.max(mostPerConnection, count);
        const held = Promise.withResolvers<undefined>();
        waiting.push(() => {
          held.resolve(undefined);
        });
        started += 1;
        for (const start of starts) {
          if (started >= start.total) {
            start.resolve();
          }
        }
        await held.promise;
        active -= 1;
        perConnection.set(
          scope.connection,
          (perConnection.get(scope.connection) ?? 1) - 1,
        );
      }
      return base.gmailRequest(path, query, scope);
    },
  };
  return {
    native,
    active: () => active,
    most: () => most,
    mostPerConnection: () => mostPerConnection,
    whenStarted: (total: number) => {
      if (started >= total) {
        return Promise.resolve();
      }
      const reached = Promise.withResolvers<undefined>();
      starts.push({ total, resolve: () => reached.resolve(undefined) });
      return reached.promise;
    },
    // Releases the oldest held download, if any.
    release: () => {
      waiting.shift()?.();
      return waiting.length + active > 0;
    },
  };
}

// A Product Account with Alex's mailbox, then Other's added through the chooser, each backed by
// its own controlled Gmail.
async function twoMailboxes(
  native?: (base: NativeGmailMailboxes) => NativeGmailMailboxes,
) {
  const gmail = {
    alex: createSyntheticGmail({ address: 'alex@example.invalid' }),
    other: createSyntheticGmail({ address: 'other@example.invalid' }),
  };
  const synthetic = await createRegistrationScenario('registration-success');
  const registration = createRegistration(synthetic.vault);
  await registration.register('google');
  // Product Sign-In connects no mailbox; the person chooses Gmail.
  await registration.addMailbox();
  await registration.addMailbox('gmail', true);
  const base = syntheticConnections({
    [alex]: gmail.alex,
    [other]: gmail.other,
  });
  const mailboxes = createMailboxes(native?.(base) ?? base, registration);
  return { gmail, synthetic, registration, mailboxes, base };
}

describe('mailbox connections and the unified Inbox', () => {
  /* oxlint-disable vitest/max-expects -- Each journey proves one multi-connection path end to end. */
  it('shows every connection newest first, or one connection on its own, with stable ties', async () => {
    expect.hasAssertions();
    const { gmail, mailboxes, registration } = await twoMailboxes();
    gmail.alex.deliver({ subject: 'Alex, oldest', at: at(1) });
    gmail.other.deliver({ subject: 'Other, middle', at: at(2) });
    gmail.alex.deliver({ subject: 'Alex, newest', at: at(4) });
    // Both mailboxes received a message at the same time.
    gmail.alex.deliver({ subject: 'Alex, tied', at: at(3) });
    gmail.other.deliver({ subject: 'Other, tied', at: at(3) });
    await mailboxes.load();

    const current = mailboxes.getSnapshot();
    expect(current.map(({ id, address }) => [id, address])).toStrictEqual([
      [alex, 'alex@example.invalid'],
      [other, 'other@example.invalid'],
    ]);
    const unified = inboxMessages(current, everything);
    expect(
      unified.map(({ mailbox: { address }, message }) => [
        address,
        message.subject,
      ]),
    ).toStrictEqual([
      ['alex@example.invalid', 'Alex, newest'],
      ['alex@example.invalid', 'Alex, tied'],
      ['other@example.invalid', 'Other, tied'],
      ['other@example.invalid', 'Other, middle'],
      ['alex@example.invalid', 'Alex, oldest'],
    ]);
    // Grouping preserves connection identity and tie order, and advances at midnight in the given time zone.
    const sections = messageDateSections(unified, at(4), {
      timeZone: 'UTC',
      locale: 'en',
    });
    expect(
      sections.map(({ key, data }) => [
        key,
        data.map(({ message }) => message.subject),
      ]),
    ).toStrictEqual([
      ['saved\ntoday', ['Alex, newest']],
      ['saved\nyesterday', ['Alex, tied', 'Other, tied']],
      ['saved\nlastWeek', ['Other, middle', 'Alex, oldest']],
    ]);
    expect(sections.flatMap(({ data }) => data)).toStrictEqual(unified);
    expect(
      messageDateSections(unified, at(5), { timeZone: 'UTC', locale: 'en' })[0]
        ?.key,
    ).toBe('saved\nyesterday');
    expect(
      messageDateSections([], at(4), { timeZone: 'UTC', locale: 'en' }),
    ).toStrictEqual([{ key: 'saved', data: [] }]);
    // A malformed arrival sorts first as a string but follows the dated sections, undated.
    const [newest] = unified;
    expect(
      messageDateSections(
        [
          {
            ...newest,
            message: { ...newest?.message, receivedAt: '99-02-01' },
          },
          ...unified,
        ],
        at(4),
        { timeZone: 'UTC', locale: 'en' },
      ).map(({ key }) => key),
    ).toStrictEqual([
      'saved\ntoday',
      'saved\nyesterday',
      'saved\nlastWeek',
      'saved\n',
    ]);
    // The same order holds on every render, and each connection can be shown alone.
    expect(inboxMessages(mailboxes.getSnapshot(), everything)).toStrictEqual(
      unified,
    );
    expect(
      inboxMessages(current, { ...everything, mailbox: other }).map(
        ({ message }) => message.subject,
      ),
    ).toStrictEqual(['Other, tied', 'Other, middle']);
    // Registration lists each connection once, in the order it was added. Native storage records
    // no Profile, so every connection belongs to the Default Profile.
    expect(mailboxesOf(registration.getSnapshot().snapshot)).toStrictEqual([
      {
        id: alex,
        provider: 'gmail',
        address: 'alex@example.invalid',
        epoch: 'synthetic-epoch-1',
        state: 'connected',
        profile: defaultProfile,
      },
      {
        id: other,
        provider: 'gmail',
        address: 'other@example.invalid',
        epoch: 'synthetic-epoch-2',
        state: 'connected',
        profile: defaultProfile,
      },
    ]);
  });

  it('searches saved senders and subjects without Gmail, within the chosen scope, and forgets a removed connection', async () => {
    expect.hasAssertions();
    const { gmail, registration, mailboxes } = await twoMailboxes();
    // Recent mail, so prefetch saves the single-part body and marks the multipart one excluded.
    const now = Date.now();
    const studio = gmail.alex.deliver({
      from: 'Maya Chen <maya@example.invalid>',
      subject: 'Studio review',
      at: now - 120_000,
      content: { text: 'Notes', single: true },
    });
    const cafe = gmail.alex.deliver({
      from: 'Oliver Park <oliver@example.invalid>',
      subject: 'Café on Saturday',
      at: now - 180_000,
      content: { text: 'Coffee', html: '<p>Coffee</p>' },
    });
    // Other's synthetic Gmail reuses Alex's message IDs.
    expect(
      gmail.other.deliver({
        from: 'Maya Chen <maya@example.invalid>',
        subject: 'Invoice',
        at: now - 60_000,
        content: { text: 'Invoice', single: true },
      }),
    ).toBe(studio);
    await mailboxes.load();
    await vi.waitFor(() => {
      expect(gmail.alex.bodyCommits).toHaveLength(2);
    });
    await vi.waitFor(async () => {
      await expect(
        mailbox(mailboxes.getSnapshot(), other).inbox.savedBodies([studio]),
      ).resolves.toStrictEqual(new Set([studio]));
    });

    // Relaunched during a known network outage, only the saved Inboxes open, and searching and
    // checking saved bodies ask Gmail nothing.
    // The saved Inbox only, as native code opens it after a known network outage.
    const savedOnly = (synthetic: ReturnType<typeof createSyntheticGmail>) => ({
      native: {
        ...synthetic.native,
        openMailbox: async () => ({
          ...(await synthetic.native.openMailbox()),
          availability: 'retry',
        }),
      },
    });
    const offline = createMailboxes(
      syntheticConnections({
        [alex]: savedOnly(gmail.alex),
        [other]: savedOnly(gmail.other),
      }),
      registration,
    );
    const requests = gmail.alex.requests.length + gmail.other.requests.length;
    await offline.load();
    const alexInbox = mailbox(offline.getSnapshot(), alex).inbox;
    const otherInbox = mailbox(offline.getSnapshot(), other).inbox;
    expect(ready(mailbox(offline.getSnapshot(), alex).state).sync).toBe(
      'retry',
    );
    const search = (mailbox: string | undefined, query: string) =>
      searchMessages(
        inboxMessages(offline.getSnapshot(), { ...everything, mailbox }),
        query,
        'UTC',
      ).map(({ mailbox: { address }, message }) => [address, message.subject]);
    expect(search(undefined, 'maya')).toStrictEqual([
      ['other@example.invalid', 'Invoice'],
      ['alex@example.invalid', 'Studio review'],
    ]);
    // Every word must match, ignoring case and accents, in the name, address or subject.
    expect(search(undefined, '  MAYA   studio ')).toStrictEqual([
      ['alex@example.invalid', 'Studio review'],
    ]);
    expect(search(undefined, 'cafe oliver@example')).toStrictEqual([
      ['alex@example.invalid', 'Café on Saturday'],
    ]);
    expect(search(undefined, 'nothing like this')).toStrictEqual([]);
    expect(search(undefined, ' ')).toHaveLength(3);
    // One mailbox's view searches only its own mail.
    expect(search(other, 'maya')).toStrictEqual([
      ['other@example.invalid', 'Invoice'],
    ]);
    expect(search(alex, 'invoice')).toStrictEqual([]);
    // The excluded multipart message is not saved; each connection answers for its own cache.
    await expect(alexInbox.savedBodies([studio, cafe])).resolves.toStrictEqual(
      new Set([studio]),
    );
    await expect(otherInbox.savedBodies([studio, cafe])).resolves.toStrictEqual(
      new Set([studio]),
    );
    expect(gmail.alex.requests.length + gmail.other.requests.length).toBe(
      requests,
    );

    // Opening a saved result through the reader needs no Gmail either.
    await alexInbox.readMessage(studio);
    expect(alexInbox.messageBody(studio)?.kind).toBe('ready');
    expect(gmail.alex.requests.length + gmail.other.requests.length).toBe(
      requests,
    );

    // Online, opening an unsaved result through the reader downloads and saves its body.
    const onlineAlex = mailbox(mailboxes.getSnapshot(), alex).inbox;
    await onlineAlex.readMessage(cafe);
    expect(onlineAlex.messageBody(cafe)?.kind).toBe('ready');
    await expect(onlineAlex.savedBodies([studio, cafe])).resolves.toStrictEqual(
      new Set([studio, cafe]),
    );

    // A removed connection's mail leaves the results, and its store names no saved bodies.
    await registration.removeMailbox(other);
    expect(search(undefined, 'maya')).toStrictEqual([
      ['alex@example.invalid', 'Studio review'],
    ]);
    expect(
      searchMessages(
        inboxMessages(mailboxes.getSnapshot(), everything),
        'maya',
        'UTC',
      ),
    ).toHaveLength(1);
    await expect(otherInbox.savedBodies([studio])).resolves.toStrictEqual(
      new Set(),
    );
  });

  it('marks the query words where search matched them, across accents, case and expanded letters', () => {
    expect.hasAssertions();
    const marked = (text: string, query: string) =>
      matchedRanges(text, query).map(([start, end]) => text.slice(start, end));
    expect(marked('Café on Saturday', 'cafe SAT')).toStrictEqual([
      'Café',
      'Sat',
    ]);
    // A decomposed accent stays with its letter, and one letter that folds to two matches whole.
    expect(marked('Cafe\u0301 Straße', 'cafe strasse')).toStrictEqual([
      'Cafe\u0301',
      'Straße',
    ]);
    // Repeated and overlapping words merge into one mark.
    expect(marked('review reviewers', 'review view')).toStrictEqual([
      'review',
      'review',
    ]);
    expect(matchedRanges('Studio', ' ')).toStrictEqual([]);
  });

  it.each([
    ['😀 Maya café', 'maya cafe', ['Maya', 'café']],
    ['Maya 😀 room', '😀 room', ['😀', 'room']],
    ['𐐨 studio', '𐐀 stu', ['𐐨', 'stu']],
    ['Maya\u{1D185} room', 'maya', ['Maya\u{1D185}']],
  ])('keeps UTF-16 highlights intact in %s', (text, query, expected) => {
    expect.hasAssertions();
    expect(
      matchedRanges(text, query).map(([start, end]) => text.slice(start, end)),
    ).toStrictEqual(expected);
  });

  it('searches Gmail online across connections, pages and opens results without saving them, and keeps each failure its own', async () => {
    expect.hasAssertions();
    // Holds Other's online searches until released, as a slow network would.
    const held: Array<() => void> = [];
    let holding = false;
    let locked = false;
    const { gmail, registration, mailboxes } = await twoMailboxes((base) => ({
      ...base,
      openMailbox: async (connection) => {
        // oxlint-disable-next-line vitest/no-conditional-in-test -- Protected storage fails closed.
        if (locked && connection === other) {
          throw Object.assign(new Error('Protected storage is locked'), {
            code: 'locked',
          });
        }
        return base.openMailbox(connection);
      },
      gmailRequest: async (path, query, scope) => {
        // oxlint-disable-next-line vitest/no-conditional-in-test -- Only Other's held searches wait.
        if (holding && searchesIn(other, scope.connection, query)) {
          const release = Promise.withResolvers<undefined>();
          held.push(() => {
            release.resolve(undefined);
          });
          await release.promise;
        }
        return base.gmailRequest(path, query, scope);
      },
    }));
    // Alex has 21 matching messages, more than one page; the oldest left the Inbox long ago.
    const archived = gmail.alex.deliver({
      subject: 'Quarterly report 2024',
      at: at(1),
      content: { text: 'Archived quarterly numbers', single: true },
    });
    gmail.alex.archive(archived);
    for (let day = 2; day <= 21; day += 1) {
      gmail.alex.deliver({ subject: `Quarterly report ${day}`, at: at(day) });
    }
    // The word is only in Other's content, and its trashed copy is not searched.
    const otherMatch = gmail.other.deliver({
      subject: 'Numbers',
      at: at(30),
      content: { text: 'The quarterly figures', single: true },
    });
    const trashed = gmail.other.deliver({
      subject: 'Quarterly draft',
      at: at(31),
    });
    gmail.other.setLabel(trashed, 'TRASH', true);
    await mailboxes.load();
    const shown = mailboxes.getSnapshot();
    const alexInbox = mailbox(shown, alex).inbox;
    const subjects = (
      search: Awaited<ReturnType<typeof searchGmail<Mailbox>>>,
    ) =>
      search.results.map(({ mailbox: { address }, message }) => [
        address,
        message.subject,
      ]);

    // The first page from each mailbox, newest first across them.
    const online = createGmailSearch(shown, 'QUARTERLY', everything);
    await online.search();
    const first = onlineAnswer(online.getSnapshot().found);
    expect(first.failures).toStrictEqual([]);
    expect(first.results).toHaveLength(21);
    expect(subjects(first).slice(0, 2)).toStrictEqual([
      ['other@example.invalid', 'Numbers'],
      ['alex@example.invalid', 'Quarterly report 21'],
    ]);
    expect([...first.next.keys()]).toStrictEqual([alex]);
    const asked = gmail.alex.requests.filter(({ query }) => query.has('q'));
    expect(
      asked.map(({ path, query }) => [path, query.toString()]),
    ).toStrictEqual([['messages', 'q=QUARTERLY&maxResults=20']]);
    // The next page asks only the mailbox that has one, and reaches mail outside the Inbox.
    await online.more();
    const second = onlineAnswer(online.getSnapshot().found);
    expect(second.results).toHaveLength(22);
    expect(subjects(second).at(-1)).toStrictEqual([
      'alex@example.invalid',
      'Quarterly report 2024',
    ]);
    expect(second.next.size).toBe(0);
    expect(
      gmail.other.requests.filter(({ query }) => query.has('q')),
    ).toHaveLength(1);

    // An archived result opens through the reader from Gmail and is not saved on this device.
    const state = ready(mailbox(mailboxes.getSnapshot(), alex).state);
    expect(state.messages.some(({ id }) => id === archived)).toBe(false);
    expect(state.found?.some(({ id }) => id === archived)).toBe(true);
    await alexInbox.readMessage(archived);
    expect(alexInbox.messageBody(archived)?.kind).toBe('ready');
    expect(gmail.alex.bodyCommits.map(({ id }) => id)).not.toContain(archived);
    expect(gmail.alex.cachedBodies().has(archived)).toBe(false);
    // A synchronization keeps the open result readable.
    await alexInbox.load();
    expect(alexInbox.messageBody(archived)?.kind).toBe('ready');

    // One mailbox's outage or refused grant leaves the other's results.
    gmail.other.fail({ code: 'unavailable' });
    const outage = await searchGmail(shown, 'quarterly');
    expect(
      outage.failures.map(({ mailbox: { id }, reason }) => [id, reason]),
    ).toStrictEqual([[other, 'offline']]);
    expect(outage.results).toHaveLength(20);
    gmail.alex.fail({ status: 401 });
    const refused = await searchGmail(shown, 'quarterly');
    expect(
      refused.failures.map(({ mailbox: { id }, reason }) => [id, reason]),
    ).toStrictEqual([[alex, 'authentication']]);
    expect(subjects(refused)).toStrictEqual([
      ['other@example.invalid', 'Numbers'],
    ]);
    // The refused grant asks for Gmail again, as a reader would.
    expect(ready(mailbox(mailboxes.getSnapshot(), alex).state).sync).toBe(
      'authentication',
    );
    // A failed next page keeps its token, so asking again retries it.
    gmail.alex.failPage('20', { status: 503 });
    const retried = await searchGmail(shown, 'QUARTERLY', first);
    expect(retried.failures.map(({ reason }) => reason)).toStrictEqual([
      'offline',
    ]);
    expect(retried.next.get(alex)).toBe('20');
    expect(retried.results).toHaveLength(21);
    // A mailbox whose first page failed has no next page, so its failure stays through More.
    gmail.other.fail({ code: 'unavailable' });
    const partial = await searchGmail(shown, 'QUARTERLY');
    const more = await searchGmail(shown, 'QUARTERLY', partial);
    expect(
      more.failures.map(({ mailbox: { id }, reason }) => [id, reason]),
    ).toStrictEqual([[other, 'offline']]);
    expect(more.results).toHaveLength(21);

    // A protected-storage rejection from search hides this connection's mail immediately.
    const protectedInbox = mailbox(mailboxes.getSnapshot(), other).inbox;
    gmail.other.fail({ code: 'locked' });
    const protectedSearch = await searchGmail(shown, 'quarterly');
    expect(protectedInbox.getSnapshot().kind).toBe('locked');
    expect(
      online.matches(mailboxes.getSnapshot(), 'QUARTERLY', everything),
    ).toBe(false);
    expect(
      protectedSearch.results.every(({ mailbox: { id } }) => id === alex),
    ).toBe(true);
    await protectedInbox.load();

    // A pending reply cannot republish readable mail after protected storage has locked.
    holding = true;
    const beforeLock = searchGmail(mailboxes.getSnapshot(), 'quarterly');
    await vi.waitFor(() => {
      expect(held).toHaveLength(1);
    });
    const lockedInbox = mailbox(mailboxes.getSnapshot(), other).inbox;
    locked = true;
    await lockedInbox.load();
    expect(lockedInbox.getSnapshot().kind).toBe('locked');
    held.shift()?.();
    const afterLock = await beforeLock;
    expect(afterLock.results.every(({ mailbox: { id } }) => id === alex)).toBe(
      true,
    );
    expect(lockedInbox.getSnapshot().kind).toBe('locked');
    locked = false;
    await lockedInbox.load();

    // A connection removed while its search runs adds nothing, and its results leave memory.
    holding = true;
    const pending = searchGmail(mailboxes.getSnapshot(), 'quarterly');
    await vi.waitFor(() => {
      expect(held).toHaveLength(1);
    });
    const otherInbox = mailbox(mailboxes.getSnapshot(), other).inbox;
    await registration.removeMailbox(other);
    held.shift()?.();
    const late = await pending;
    expect(late.results.every(({ mailbox: { id } }) => id === alex)).toBe(true);
    expect(late.failures).toStrictEqual([]);
    expect(otherInbox.getSnapshot().kind).toBe('loading');
    await otherInbox.readMessage(otherMatch);
    expect(otherInbox.messageBody(otherMatch)).toBeUndefined();
  });

  it('asks the mail servers once typing pauses, and never for a query replaced or closed before it', async () => {
    expect.hasAssertions();
    const { gmail, mailboxes } = await twoMailboxes();
    gmail.alex.deliver({ subject: 'Invoice', at: at(1) });
    await mailboxes.load();
    const shown = mailboxes.getSnapshot();
    const asked = () =>
      [...gmail.alex.requests, ...gmail.other.requests].flatMap(({ query }) =>
        query.getAll('q'),
      );
    vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout'] });
    // A store asks nothing until it is listened to.
    const typed = createGmailSearch(shown, 'invoice', everything);
    try {
      // A query still being typed reads as searching, so nothing claims no matches yet.
      const typing = createGmailSearch(shown, 'inv', everything);
      const stopTyping = typing.subscribe(() => undefined);
      expect(typing.getSnapshot()).toStrictEqual({ searching: true });
      await vi.advanceTimersByTimeAsync(499);
      // The next keystroke replaces that search before its pause ends.
      stopTyping();
      typing.forget();
      // Closing search before the pause ends asks nothing.
      const closed = createGmailSearch(shown, 'closed', everything);
      closed.subscribe(() => undefined)();
      closed.forget();
      // Nor does a store that replaced one whose field had already moved on, as when the scope
      // widens before the deferred query catches up.
      const moved = createGmailSearch(shown, 'moved', everything);
      moved.typed('moved on');
      moved.replaced(shown, 'moved', everything).subscribe(() => undefined);
      // A keystroke that still reaches the replaced store reaches its replacement too.
      const replaced = createGmailSearch(shown, 'replaced', everything);
      replaced
        .replaced(shown, 'replaced', everything)
        .subscribe(() => undefined);
      replaced.typed('replaced by more');
      await vi.advanceTimersByTimeAsync(500);
      typed.subscribe(() => undefined);
      await vi.advanceTimersByTimeAsync(450);
      // A keystroke that changes the query cancels the pause at once.
      typed.typed('invoic');
      // Nor does Try Again ask for the query the field no longer holds.
      await typed.search();
      await vi.advanceTimersByTimeAsync(100);
      // Typing the query again, with a trailing space, starts the pause again.
      typed.typed('invoice ');
      await vi.advanceTimersByTimeAsync(499);
      expect(asked()).toStrictEqual([]);
      await vi.advanceTimersByTimeAsync(1);
    } finally {
      vi.useRealTimers();
    }
    await vi.waitFor(() => {
      expect(typed.getSnapshot()).toMatchObject({
        searching: false,
        found: {
          query: 'invoice',
          results: [{ message: { subject: 'Invoice' } }],
        },
      });
    });
    expect(asked()).toStrictEqual(['invoice', 'invoice']);
  });

  it('drops a mail server answer that arrives after the field changed, and asks again once it matches', async () => {
    expect.hasAssertions();
    // Holds Gmail's answers until released.
    const holding = Promise.withResolvers<undefined>();
    let hold: Promise<undefined> | undefined = undefined;
    const { gmail, mailboxes } = await twoMailboxes((base) => ({
      ...base,
      gmailRequest: async (path, query, scope) => {
        await hold;
        return base.gmailRequest(path, query, scope);
      },
    }));
    gmail.alex.deliver({ subject: 'Invoice', at: at(1) });
    await mailboxes.load();
    hold = holding.promise;
    const search = createGmailSearch(
      mailboxes.getSnapshot(),
      'invoice',
      everything,
    );
    search.subscribe(() => undefined);
    const answered = search.search();
    // The field is cleared while Gmail answers.
    search.typed('');
    hold = undefined;
    holding.resolve(undefined);
    await answered;
    expect(search.getSnapshot()).toStrictEqual({ searching: true });
    search.typed('invoice');
    await vi.waitFor(() => {
      expect(search.getSnapshot()).toMatchObject({
        searching: false,
        found: { results: [{ message: { subject: 'Invoice' } }] },
      });
    });
  });

  it('drops a result Gmail confirmed deleted from an open search, keeping the rest in order with their next page', async () => {
    expect.hasAssertions();
    // Holds Alex's next result page until released.
    let paging: PromiseWithResolvers<undefined> | undefined = undefined;
    let held = 0;
    const { gmail, mailboxes } = await twoMailboxes((base) => ({
      ...base,
      gmailRequest: async (path, query, scope) => {
        const page = query.some(([name]) => name === 'pageToken');
        // oxlint-disable-next-line vitest/no-conditional-in-test -- Only Alex's next page waits.
        if (paging !== undefined && page) {
          held += 1;
          await paging.promise;
        }
        return base.gmailRequest(path, query, scope);
      },
    }));
    for (let day = 1; day <= 21; day += 1) {
      gmail.alex.deliver({ subject: `Invoice ${day}`, at: at(day) });
    }
    const fromOther = gmail.other.deliver({ subject: 'Invoice', at: at(30) });
    await mailboxes.load();
    const shown = mailboxes.getSnapshot();
    const online = createGmailSearch(shown, 'invoice', everything);
    const stop = online.subscribe(() => undefined);
    await online.search();
    const first = onlineAnswer(online.getSnapshot().found);
    const ids = (search: typeof first) =>
      search.results.map(({ message }) => message.id);
    expect(first.results).toHaveLength(21);
    const deleted = firstOf(ids(first).slice(1));

    // Gmail's history confirms the deletion; the open search drops only that result.
    gmail.alex.remove(deleted);
    await mailbox(shown, alex).inbox.load();
    const after = onlineAnswer(online.getSnapshot().found);
    expect(ids(after)).toStrictEqual(ids(first).filter((id) => id !== deleted));
    expect(after.next).toStrictEqual(first.next);

    // A deletion confirmed while the next page loads is not restored by that page.
    paging = Promise.withResolvers<undefined>();
    const more = online.more();
    gmail.other.remove(fromOther);
    await mailbox(shown, other).inbox.load();
    expect(held).toBe(1);
    paging.resolve(undefined);
    await more;
    const paged = ids(onlineAnswer(online.getSnapshot().found));
    // The synthetic mailbox pages by offset, so the deletion moved its last match onto the shown page.
    expect(paged).toStrictEqual(ids(after).filter((id) => id !== fromOther));
    expect(onlineAnswer(online.getSnapshot().found).next.size).toBe(0);
    stop();
  });

  it('organizes a result outside the Inbox from the open search, showing the change at once, and drops one sent to Trash', async () => {
    expect.hasAssertions();
    const { gmail, mailboxes } = await twoMailboxes();
    const starred = gmail.alex.deliver({ subject: 'Invoice kept', at: at(2) });
    const trashed = gmail.alex.deliver({ subject: 'Invoice old', at: at(1) });
    gmail.alex.archive(starred);
    gmail.alex.archive(trashed);
    await mailboxes.load();
    const shown = mailboxes.getSnapshot();
    const { inbox } = mailbox(shown, alex);
    expect(ready(inbox.getSnapshot()).messages).toStrictEqual([]);
    const online = createGmailSearch(shown, 'invoice', everything);
    const stop = online.subscribe(() => undefined);
    await online.search();
    const result = (id: string) => gmailResult(online.getSnapshot().found, id);
    const archived = result(starred);
    expect(resultView(archived)).toBe(allMail);

    // The row shows the star at once, and keeps it once Gmail confirms it.
    const starring = inbox.organize(archived, gmailAction.star);
    expect(result(starred).labels).toContain('STARRED');
    await starring;
    expect(gmail.alex.labelsOf(starred)).toContain('STARRED');
    expect(result(starred).labels).toContain('STARRED');

    // A result sent to Trash leaves the open search once Gmail confirms it; the other stays.
    await inbox.organize(result(trashed), gmailAction.trash);
    expect(gmail.alex.labelsOf(trashed)).toContain('TRASH');
    expect(
      onlineAnswer(online.getSnapshot().found).results.map(
        ({ message }) => message.id,
      ),
    ).toStrictEqual([starred]);

    // Undo returns it to All Mail, and the open search lists it again.
    await inbox.undo();
    expect(gmail.alex.labelsOf(trashed)).not.toContain('TRASH');
    expect(
      onlineAnswer(online.getSnapshot().found).results.map(
        ({ message }) => message.id,
      ),
    ).toStrictEqual([starred, trashed]);
    stop();
  });

  it('keeps a result sent to Trash out of a search that listed it before the move and read it after', async () => {
    expect.hasAssertions();
    const listed = Promise.withResolvers<undefined>();
    const reading = Promise.withResolvers<undefined>();
    let searching = false;
    const { gmail, mailboxes } = await twoMailboxes((base) => ({
      ...base,
      gmailRequest: async (path, query, scope) => {
        const answer = await base.gmailRequest(path, query, scope);
        // Gmail lists the matches at once, and their labels are read only after `reading`.
        // oxlint-disable-next-line vitest/no-conditional-in-test -- Only the search waits.
        if (searching && query.some(([name]) => name === 'q')) {
          listed.resolve(undefined);
          await reading.promise;
        }
        return answer;
      },
    }));
    gmail.alex.deliver({ subject: 'Invoice listed', at: at(1) });
    await mailboxes.load();
    const shown = mailboxes.getSnapshot();
    const { inbox } = mailbox(shown, alex);
    const online = createGmailSearch(shown, 'invoice', everything);
    const stop = online.subscribe(() => undefined);
    const ids = () =>
      onlineAnswer(online.getSnapshot().found).results.map(
        ({ message }) => message.id,
      );
    searching = true;
    const answering = online.search();
    await listed.promise;
    const [message] = ready(inbox.getSnapshot()).messages;
    assert.ok(message);
    await inbox.organize(message, gmailAction.trash);
    reading.resolve(undefined);
    await answering;
    expect(ids()).toStrictEqual([]);
    stop();
  });

  it('asks Gmail again for a result archived before its search began, once Gmail confirms the move', async () => {
    expect.hasAssertions();
    const applied = Promise.withResolvers<undefined>();
    const confirmed = Promise.withResolvers<undefined>();
    const { gmail, mailboxes } = await twoMailboxes((base) => ({
      ...base,
      // Gmail applies the move at once and confirms it only after `confirmed`.
      gmailModify: async (change, scope) => {
        const answer = await base.gmailModify(change, scope);
        applied.resolve(undefined);
        await confirmed.promise;
        return answer;
      },
    }));
    const id = gmail.alex.deliver({ subject: 'Invoice listed', at: at(1) });
    await mailboxes.load();
    const shown = mailboxes.getSnapshot();
    const { inbox } = mailbox(shown, alex);
    const [message] = ready(inbox.getSnapshot()).messages;
    assert.ok(message);
    const archiving = inbox.organize(message, gmailAction.archive);
    await applied.promise;

    const search = createGmailSearch(shown, 'invoice', everything);
    const stop = search.subscribe(() => undefined);
    const searching = search.search();
    confirmed.resolve(undefined);
    await archiving;
    await searching;
    expect(
      gmail.alex.requests.filter(({ query }) => query.has('q')),
    ).toHaveLength(2);
    expect(
      onlineAnswer(search.getSnapshot().found).results.map(
        (result) => result.message.id,
      ),
    ).toStrictEqual([id]);
    stop();
  });

  it('lists a result restored from Trash during its search, found in the Inbox before Gmail applied the Delete', async () => {
    expect.hasAssertions();
    const requested = Promise.withResolvers<undefined>();
    const applying = Promise.withResolvers<undefined>();
    const read = Promise.withResolvers<undefined>();
    const answered = Promise.withResolvers<undefined>();
    let holding = false;
    const { gmail, mailboxes } = await twoMailboxes((base) => ({
      ...base,
      // Gmail receives Delete at once and applies it only after `applying`.
      gmailModify: async (change, scope) => {
        // oxlint-disable-next-line vitest/no-conditional-in-test -- Only Delete waits.
        if (change.add.includes('TRASH')) {
          requested.resolve(undefined);
          await applying.promise;
        }
        return base.gmailModify(change, scope);
      },
      gmailRequest: async (path, query, scope) => {
        const answer = await base.gmailRequest(path, query, scope);
        // oxlint-disable-next-line vitest/no-conditional-in-test -- Only the search's read waits.
        if (holding && path.startsWith('messages/')) {
          read.resolve(undefined);
          await answered.promise;
        }
        return answer;
      },
    }));
    const id = gmail.alex.deliver({ subject: 'Invoice listed', at: at(1) });
    await mailboxes.load();
    const shown = mailboxes.getSnapshot();
    const { inbox } = mailbox(shown, alex);
    await inbox.openView('TRASH');
    const [message] = ready(inbox.getSnapshot()).messages;
    assert.ok(message);
    const deleting = inbox.organize(message, gmailAction.trash);
    await requested.promise;

    // Gmail reads the result in the Inbox; the person restores it from the Trash row meanwhile.
    const online = createGmailSearch(shown, 'invoice', everything);
    const stop = online.subscribe(() => undefined);
    holding = true;
    const searching = online.search();
    await read.promise;
    holding = false;
    const trashed = ready(inbox.getSnapshot())
      .views?.find(({ label }) => label === 'TRASH')
      ?.messages.find((each) => each.id === id);
    assert.ok(trashed);
    const restoring = inbox.organize(trashed, gmailAction.restore('TRASH'));
    applying.resolve(undefined);
    await Promise.all([deleting, restoring]);
    expect(gmail.alex.labelsOf(id)).toContain('INBOX');
    answered.resolve(undefined);
    await searching;
    expect(
      onlineAnswer(online.getSnapshot().found).results.map(
        (result) => result.message.id,
      ),
    ).toStrictEqual([id]);
    stop();
  });

  it('lists a result read during its search in All Mail, where Gmail found it before confirming the Archive', async () => {
    expect.hasAssertions();
    const applied = Promise.withResolvers<undefined>();
    const confirmed = Promise.withResolvers<undefined>();
    const read = Promise.withResolvers<undefined>();
    const answered = Promise.withResolvers<undefined>();
    let holding = false;
    const { gmail, mailboxes } = await twoMailboxes((base) => ({
      ...base,
      // Gmail applies Archive at once and confirms it only after `confirmed`.
      gmailModify: async (change, scope) => {
        const answer = await base.gmailModify(change, scope);
        // oxlint-disable-next-line vitest/no-conditional-in-test -- Only Archive waits.
        if (change.remove.includes('INBOX')) {
          applied.resolve(undefined);
          await confirmed.promise;
        }
        return answer;
      },
      gmailRequest: async (path, query, scope) => {
        const answer = await base.gmailRequest(path, query, scope);
        // oxlint-disable-next-line vitest/no-conditional-in-test -- Only the search's read waits.
        if (holding && path.startsWith('messages/')) {
          read.resolve(undefined);
          await answered.promise;
        }
        return answer;
      },
    }));
    const id = gmail.alex.deliver({ subject: 'Invoice listed', at: at(1) });
    await mailboxes.load();
    const shown = mailboxes.getSnapshot();
    const { inbox } = mailbox(shown, alex);
    await inbox.openView(allMail);
    const [message] = ready(inbox.getSnapshot()).messages;
    assert.ok(message);
    const archiving = inbox.organize(message, gmailAction.archive);
    await applied.promise;

    // Gmail reads the result in All Mail; the person reads it there meanwhile.
    const online = createGmailSearch(shown, 'invoice', everything);
    const stop = online.subscribe(() => undefined);
    holding = true;
    const searching = online.search();
    await read.promise;
    holding = false;
    const archived = ready(inbox.getSnapshot())
      .views?.find(({ label }) => label === allMail)
      ?.messages.find((each) => each.id === id);
    assert.ok(archived);
    const reading = inbox.readOpened(archived);
    confirmed.resolve(undefined);
    await Promise.all([archiving, reading]);
    answered.resolve(undefined);
    await searching;
    expect(
      onlineAnswer(online.getSnapshot().found).results.map(
        (result) => result.message.id,
      ),
    ).toStrictEqual([id]);
    stop();
  });

  it('keeps a result out of its search once it left All Mail, where Gmail read it between two moves not yet confirmed', async () => {
    expect.hasAssertions();
    const applied = Promise.withResolvers<undefined>();
    const confirmed = Promise.withResolvers<undefined>();
    const read = Promise.withResolvers<undefined>();
    const answered = Promise.withResolvers<undefined>();
    let holding = false;
    const { gmail, mailboxes } = await twoMailboxes((base) => ({
      ...base,
      // Gmail applies Archive at once and confirms it only after `confirmed`; Delete waits behind it.
      gmailModify: async (change, scope) => {
        const answer = await base.gmailModify(change, scope);
        // oxlint-disable-next-line vitest/no-conditional-in-test -- Only Archive waits.
        if (!change.add.includes('TRASH') && change.remove.includes('INBOX')) {
          applied.resolve(undefined);
          await confirmed.promise;
        }
        return answer;
      },
      gmailRequest: async (path, query, scope) => {
        const answer = await base.gmailRequest(path, query, scope);
        // oxlint-disable-next-line vitest/no-conditional-in-test -- Only the search's read waits.
        if (holding && path.startsWith('messages/')) {
          read.resolve(undefined);
          await answered.promise;
        }
        return answer;
      },
    }));
    const id = gmail.alex.deliver({ subject: 'Invoice listed', at: at(1) });
    await mailboxes.load();
    const shown = mailboxes.getSnapshot();
    const { inbox } = mailbox(shown, alex);
    await inbox.openView(allMail);
    await inbox.openView('TRASH');
    const row = (label: string) =>
      ready(inbox.getSnapshot())
        .views?.find((view) => view.label === label)
        ?.messages.find((each) => each.id === id);
    const [message] = ready(inbox.getSnapshot()).messages;
    assert.ok(message);
    const archiving = inbox.organize(message, gmailAction.archive);
    await applied.promise;
    const archived = row(allMail);
    assert.ok(archived);
    const trashing = inbox.organize(archived, gmailAction.trash);

    // Gmail reads the result in All Mail; the person opens it from Trash meanwhile.
    const online = createGmailSearch(shown, 'invoice', everything);
    const stop = online.subscribe(() => undefined);
    holding = true;
    const searching = online.search();
    await read.promise;
    holding = false;
    const trashed = row('TRASH');
    assert.ok(trashed);
    const reading = inbox.readOpened(trashed);
    confirmed.resolve(undefined);
    await Promise.all([archiving, trashing, reading]);
    expect(gmail.alex.labelsOf(id)).toContain('TRASH');
    answered.resolve(undefined);
    await searching;
    expect(onlineAnswer(online.getSnapshot().found).results).toStrictEqual([]);
    stop();
  });

  it('keeps a result out of its search once deleted again, where Gmail listed it between a Delete and Restore not yet applied', async () => {
    expect.hasAssertions();
    const waiting = Promise.withResolvers<undefined>();
    const deleted = Promise.withResolvers<undefined>();
    const listed = Promise.withResolvers<undefined>();
    const answered = Promise.withResolvers<undefined>();
    let deletions = 0;
    let holding = false;
    const { gmail, mailboxes } = await twoMailboxes((base) => ({
      ...base,
      // Gmail applies the first Delete only after `deleted`.
      gmailModify: async (change, scope) => {
        deletions += Number(change.add.includes('TRASH'));
        // oxlint-disable-next-line vitest/no-conditional-in-test -- Only the first Delete waits.
        if (deletions === 1 && change.add.includes('TRASH')) {
          waiting.resolve(undefined);
          await deleted.promise;
        }
        return base.gmailModify(change, scope);
      },
      gmailRequest: async (path, query, scope) => {
        const answer = await base.gmailRequest(path, query, scope);
        // oxlint-disable-next-line vitest/no-conditional-in-test -- Only the search's listing waits.
        if (holding && query.some(([name]) => name === 'q')) {
          holding = false;
          listed.resolve(undefined);
          await answered.promise;
        }
        return answer;
      },
    }));
    const id = gmail.alex.deliver({ subject: 'Invoice listed', at: at(1) });
    await mailboxes.load();
    const shown = mailboxes.getSnapshot();
    const { inbox } = mailbox(shown, alex);
    await inbox.openView('TRASH');
    const [message] = ready(inbox.getSnapshot()).messages;
    assert.ok(message);
    const deleting = inbox.organize(message, gmailAction.trash);
    await waiting.promise;
    const trashed = ready(inbox.getSnapshot())
      .views?.find((view) => view.label === 'TRASH')
      ?.messages.find((each) => each.id === id);
    assert.ok(trashed);
    const restoring = inbox.organize(trashed, gmailAction.restore('TRASH'));

    // Gmail lists the result in the Inbox; the person deletes it again before Gmail reads it.
    const online = createGmailSearch(shown, 'invoice', everything);
    const stop = online.subscribe(() => undefined);
    holding = true;
    const searching = online.search();
    await listed.promise;
    const restored = ready(inbox.getSnapshot()).messages.find(
      (each) => each.id === id,
    );
    assert.ok(restored);
    const deletingAgain = inbox.organize(restored, gmailAction.trash);
    deleted.resolve(undefined);
    await Promise.all([deleting, restoring, deletingAgain]);
    expect(gmail.alex.labelsOf(id)).toContain('TRASH');
    answered.resolve(undefined);
    await searching;
    expect(onlineAnswer(online.getSnapshot().found).results).toStrictEqual([]);
    stop();
  });

  it('keeps a result archived from one search out of it when another search finds it in All Mail', async () => {
    expect.hasAssertions();
    const { gmail, mailboxes } = await twoMailboxes();
    const id = gmail.alex.deliver({ subject: 'Invoice listed', at: at(1) });
    await mailboxes.load();
    const shown = mailboxes.getSnapshot();
    const { inbox } = mailbox(shown, alex);
    const first = createGmailSearch(shown, 'invoice', everything);
    const stop = first.subscribe(() => undefined);
    await first.search();
    const listed = () =>
      onlineAnswer(first.getSnapshot().found).results.map(
        ({ message }) => message.id,
      );
    expect(listed()).toStrictEqual([id]);

    await inbox.organize(
      gmailResult(first.getSnapshot().found, id),
      gmailAction.archive,
    );
    expect(listed()).toStrictEqual([]);
    const second = createGmailSearch(shown, 'invoice', everything);
    const stopSecond = second.subscribe(() => undefined);
    await second.search();
    expect(resultView(gmailResult(second.getSnapshot().found, id))).toBe(
      allMail,
    );
    expect(listed()).toStrictEqual([]);

    // A forgotten search lists nothing again and asks for no further page.
    first.forget();
    await inbox.organize(
      gmailResult(second.getSnapshot().found, id),
      gmailAction.star,
    );
    expect(first.getSnapshot().found).toBeUndefined();
    expect(first.more()).toBeUndefined();
    stopSecond();
    stop();
  });

  it('reconciles a lost Move to Inbox reply from unified Trash only on the chosen connection', async () => {
    expect.hasAssertions();
    const { gmail, registration, mailboxes, base } = await twoMailboxes();
    const shared = gmail.alex.deliver({ subject: 'Keep deleted', at: at(2) });
    expect(gmail.other.deliver({ subject: 'Restore', at: at(1) })).toBe(shared);
    for (const account of Object.values(gmail)) {
      account.archive(shared);
      account.setLabel(shared, 'TRASH', true);
    }
    await mailboxes.load();
    for (const { inbox } of mailboxes.getSnapshot()) {
      await inbox.openView('TRASH');
    }
    const trash = unifiedMailbox(mailboxes.getSnapshot(), 'TRASH');
    const kept = {
      mailbox: { id: alex },
      message: { id: shared, subject: 'Keep deleted' },
    };
    const restored = {
      mailbox: { id: other },
      message: { id: shared, subject: 'Restore' },
    };
    expect(trash.entries).toMatchObject([kept, restored]);
    const [, row] = trash.entries;
    assert.ok(row);
    assert.ok('threadId' in row.message);

    gmail.other.failModify({ lost: true });
    await row.mailbox.inbox.organize(
      row.message,
      gmailAction.restore(row.folder),
    );
    expect(gmail.other.labelsOf(shared)).toContain('INBOX');

    const relaunched = createMailboxes(base, registration);
    const pending = (id: string) =>
      ready(mailbox(relaunched.getSnapshot(), id).state).pending;
    await relaunched.showSaved();
    expect([pending(alex), pending(other)]).toStrictEqual([0, 1]);
    await relaunched.load();
    expect([pending(alex), pending(other)]).toStrictEqual([0, 0]);
    const current = relaunched.getSnapshot();
    expect(inboxMessages(current, everything)).toMatchObject([restored]);
    expect(unifiedMailbox(current, 'TRASH').entries).toMatchObject([kept]);
    expect(gmail.other.modifies).toStrictEqual([
      { id: shared, add: ['INBOX'], remove: ['TRASH'] },
    ]);
    expect(gmail.alex.modifies).toStrictEqual([]);
  });

  it('isolates Gmail history retries and saved bodies when two connections share message IDs', async () => {
    expect.hasAssertions();
    const { gmail, mailboxes, base, registration } = await twoMailboxes();
    const oldest = (name: string) => ({
      subject: `Older in ${name}`,
      content: { text: `For ${name}` },
    });
    const shared = gmail.alex.deliver(oldest('Alex'));
    expect(gmail.other.deliver(oldest('Other'))).toBe(shared);
    for (let index = 0; index < 200; index += 1) {
      gmail.alex.deliver();
      gmail.other.deliver();
    }
    gmail.alex.failPage('200', { code: 'unavailable' });
    await mailboxes.load();

    const connection = (id: string) => mailbox(mailboxes.getSnapshot(), id);
    const older = (stores = mailboxes) =>
      inboxMessages(stores.getSnapshot(), everything)
        .filter(({ message }) => message.id === shared)
        .map(({ mailbox: { id }, message }) => [id, message.subject]);
    await vi.waitFor(() => {
      expect(ready(connection(alex).state).history).toMatchObject({
        downloaded: 200,
        complete: false,
        paused: true,
      });
      expect(ready(connection(other).state).history?.complete).toBe(true);
    });
    expect(older()).toStrictEqual([]);
    await connection(other).inbox.showOlder('INBOX');
    expect(older()).toStrictEqual([[other, 'Older in Other']]);

    const otherRequests = gmail.other.requests.length;
    const beforeRetry = gmail.alex.requests.length;
    await connection(alex).inbox.load();
    await vi.waitFor(() => {
      expect(ready(connection(alex).state).history?.complete).toBe(true);
    });
    await connection(alex).inbox.showOlder('INBOX');
    expect(
      gmail.alex.requests
        .slice(beforeRetry)
        .filter(({ path }) => path === 'messages')
        .map(({ query }) => query.get('pageToken')),
    ).toStrictEqual(['200']);
    expect(gmail.other.requests).toHaveLength(otherRequests);
    const both = [
      [alex, 'Older in Alex'],
      [other, 'Older in Other'],
    ];
    expect(older()).toStrictEqual(both);
    for (const { inbox } of mailboxes.getSnapshot()) {
      await inbox.readMessage(shared);
    }

    const requests = () =>
      gmail.alex.requests.length + gmail.other.requests.length;
    const beforeReopen = requests();
    const reopened = createMailboxes(base, registration);
    await reopened.showSaved();
    for (const [id, text] of [
      [alex, 'For Alex'],
      [other, 'For Other'],
    ] as const) {
      const { inbox } = mailbox(reopened.getSnapshot(), id);
      await inbox.showOlder('INBOX');
      await inbox.readMessage(shared);
      expect(inbox.messageBody(shared)).toMatchObject({
        kind: 'ready',
        presentation: { readable: { paragraphs: [[{ text }]] } },
      });
    }
    expect(older(reopened)).toStrictEqual(both);
    expect(requests()).toBe(beforeReopen);

    gmail.alex.remove(shared);
    await reopened.load();
    expect(older(reopened)).toStrictEqual([[other, 'Older in Other']]);
    expect(gmail.alex.cachedBodies().has(shared)).toBe(false);
    expect(gmail.other.cachedBodies().has(shared)).toBe(true);
  });

  it('resumes Gmail history at the refused page after authorizing the same mailbox again', async () => {
    expect.hasAssertions();
    const { gmail, synthetic, registration, mailboxes } = await twoMailboxes();
    const delivered = Array.from({ length: 400 }, () => gmail.alex.deliver());
    const saved = gmail.other.deliver();
    gmail.alex.failPage('300', { status: 401 });
    await mailboxes.load();

    const connection = (id: string) => mailbox(mailboxes.getSnapshot(), id);
    await vi.waitFor(() => {
      expect(connection(alex).state).toMatchObject({
        sync: 'authentication',
        history: { downloaded: 300, complete: false, paused: true },
      });
      expect(connection(other).state).toMatchObject({
        sync: 'current',
        history: { complete: true },
      });
    });

    synthetic.expire('alex@example.invalid');
    await registration.restore();
    expect(mailboxes.getSnapshot().map(({ id }) => id)).toStrictEqual([other]);
    const arrival = gmail.other.deliver();
    await connection(other).inbox.load();
    expect(
      ready(connection(other).state).messages.map(({ id }) => id),
    ).toStrictEqual([arrival, saved]);

    const beforeAuthorization = gmail.alex.requests.length;
    await expect(registration.authorizeMailbox(alex)).resolves.toBe(true);
    await vi.waitFor(() => {
      expect(connection(alex).state).toMatchObject({
        sync: 'current',
        history: { downloaded: 400, complete: true },
      });
    });
    expect(
      gmail.alex.requests
        .slice(beforeAuthorization)
        .filter(({ path }) => path === 'messages')
        .filter(({ query }) => !query.has('labelIds'))
        .map(({ query }) => query.get('pageToken')),
    ).toStrictEqual(['300']);
    expect(ready(connection(alex).state).messages).toHaveLength(200);
    await connection(alex).inbox.showOlder('INBOX', 200);
    expect(
      ready(connection(alex).state).messages.map(({ id }) => id),
    ).toStrictEqual(delivered.toReversed());
  });

  it('keeps one connection usable and isolated while another needs Gmail again', async () => {
    expect.hasAssertions();
    const { gmail, synthetic, registration, mailboxes } = await twoMailboxes();
    const shared = gmail.alex.deliver({ subject: 'In Alex', at: at(2) });
    expect(gmail.other.deliver({ subject: 'In Other', at: at(1) })).toBe(
      shared,
    );
    await mailboxes.load();

    // Gmail refuses Alex's grant during a synchronization; Other's mail stays available.
    gmail.alex.fail({ status: 401 });
    await mailboxes.load();
    expect(ready(mailbox(mailboxes.getSnapshot(), alex).state).sync).toBe(
      'authentication',
    );
    const otherInbox = mailbox(mailboxes.getSnapshot(), other);
    expect(ready(otherInbox.state).sync).toBe('current');
    const message = firstOf(ready(otherInbox.state).messages);
    expect(message.subject).toBe('In Other');
    // Organizing in Other reaches only Other's Gmail, though Alex has a message with the same ID.
    await otherInbox.inbox.organize(message, gmailAction.star);
    expect(gmail.other.modifies).toStrictEqual([
      { id: shared, add: ['STARRED'], remove: [] },
    ]);
    expect(gmail.alex.modifies).toStrictEqual([]);
    expect(gmail.alex.labelsOf(shared)).not.toContain('STARRED');
    expect(
      ready(mailbox(mailboxes.getSnapshot(), alex).state).messages.map(
        ({ subject }) => subject,
      ),
    ).toStrictEqual(['In Alex']);

    // Verification then finds Alex's grant refused: its Inbox closes, and Other's stays open.
    synthetic.expire('alex@example.invalid');
    await registration.restore();
    expect(registration.getSnapshot().snapshot.kind).toBe('connected');
    expect(mailboxes.getSnapshot().map(({ id }) => id)).toStrictEqual([other]);
    expect(
      ready(mailbox(mailboxes.getSnapshot(), other).state).messages,
    ).toHaveLength(1);

    // A cancelled sign-in says so and leaves Alex closed.
    synthetic.google.outcome = 'cancelled';
    await expect(registration.authorizeMailbox(alex)).resolves.toBe(false);
    expect(mailboxes.getSnapshot().map(({ id }) => id)).toStrictEqual([other]);
    synthetic.google.outcome = undefined;

    // Authorizing Alex again reopens its Inbox, which synchronizes on its own.
    await expect(registration.authorizeMailbox(alex)).resolves.toBe(true);
    expect(mailboxes.getSnapshot().map(({ id }) => id)).toStrictEqual([
      alex,
      other,
    ]);
    await mailboxes.load();
    expect(
      ready(mailbox(mailboxes.getSnapshot(), alex).state).messages.map(
        ({ subject }) => subject,
      ),
    ).toStrictEqual(['In Alex']);
  });

  it('removes a connection with the mail it held, leaving the other connection and Gmail untouched', async () => {
    expect.hasAssertions();
    const held = Promise.withResolvers<undefined>();
    let holding = false;
    const { gmail, registration, mailboxes } = await twoMailboxes((base) => ({
      ...base,
      gmailRequest: async (path, query, scope) => {
        // oxlint-disable-next-line vitest/no-conditional-in-test -- Only Other's next history read is held.
        if (holding && scope.connection === other && path === 'history') {
          holding = false;
          await held.promise;
        }
        return base.gmailRequest(path, query, scope);
      },
    }));
    gmail.alex.deliver({ subject: 'Stays', at: at(2) });
    const leaving = gmail.other.deliver({ subject: 'Leaves', at: at(1) });
    await mailboxes.load();
    const removed = mailbox(mailboxes.getSnapshot(), other).inbox;

    // A synchronization of Other is still running when Other is removed.
    gmail.other.deliver({ subject: 'Arrived during removal', at: at(3) });
    holding = true;
    const running = mailboxes.load();
    await registration.removeMailbox(other);
    expect(mailboxesOf(registration.getSnapshot().snapshot)).toStrictEqual([
      {
        id: alex,
        provider: 'gmail',
        address: 'alex@example.invalid',
        epoch: 'synthetic-epoch-1',
        state: 'connected',
        profile: defaultProfile,
      },
    ]);
    expect(mailboxes.getSnapshot().map(({ id }) => id)).toStrictEqual([alex]);
    expect(removed.getSnapshot()).toStrictEqual({ kind: 'loading' });
    held.resolve(undefined);
    await running;
    // The late result cannot bring Other's mail back into memory or the unified Inbox.
    expect(removed.getSnapshot()).toStrictEqual({ kind: 'loading' });
    expect(
      inboxMessages(mailboxes.getSnapshot(), everything).map(
        ({ message }) => message.subject,
      ),
    ).toStrictEqual(['Stays']);
    // Removing a connection never changes mail in Gmail.
    expect(gmail.other.modifies).toStrictEqual([]);
    expect(gmail.other.labelsOf(leaving)).toContain('INBOX');
  });

  it('forgets every connection held in memory when its account leaves, including a late result', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail({ messages: 2 });
    const synthetic = await createRegistrationScenario('registration-success');
    const registration = createRegistration(synthetic.vault);
    await registration.register('google');
    await registration.addMailbox();
    // A confirmed Recovery Key lets this device sign out.
    await registration.confirmRecoveryKey(
      String(synthetic.device.productSync.vault?.recoveryKey).slice(-4),
    );
    let release: () => void = () => undefined;
    let paused = false;
    const base = syntheticConnections({ [alex]: gmail });
    const mailboxes = createMailboxes(
      {
        ...base,
        gmailRequest: async (path, query, scope) => {
          // oxlint-disable-next-line vitest/no-conditional-in-test -- Only the paused history read is held.
          if (paused && path === 'history') {
            // oxlint-disable-next-line promise/avoid-new -- Hold the history response across sign-out.
            await new Promise<void>((resolve) => {
              release = resolve;
            });
          }
          return base.gmailRequest(path, query, scope);
        },
      },
      registration,
    );
    await registration.restore();
    const [first] = mailboxes.getSnapshot();
    await mailboxes.load();
    expect(
      ready(mailbox(mailboxes.getSnapshot(), alex).state).messages,
    ).toHaveLength(2);

    // Signing out forgets the mail at once; a synchronization still running cannot bring it back.
    paused = true;
    const running = mailboxes.load();
    await registration.signOut();
    expect(mailboxes.getSnapshot()).toStrictEqual([]);
    expect(first?.inbox.getSnapshot()).toStrictEqual({ kind: 'loading' });
    gmail.fail({ code: 'mailbox-invalidated' });
    paused = false;
    release();
    await running;
    expect(first?.inbox.getSnapshot()).toStrictEqual({ kind: 'loading' });

    // Another Product Account connecting the same mailbox gets a new Inbox; nothing carries over.
    synthetic.choose('alex@example.invalid');
    await registration.register('apple');
    await registration.addMailbox();
    const [next] = mailboxes.getSnapshot();
    expect(next?.id).toBe(alex);
    expect(next?.inbox).not.toBe(first?.inbox);
    expect(first?.inbox.getSnapshot()).toStrictEqual({ kind: 'loading' });
    await mailboxes.load();
    // Another window removes and recreates the connection, which keeps its identifier.
    const elsewhere = createRegistrationFlow(synthetic.vault);
    await Effect.runPromise(elsewhere.removeMailbox(alex));
    await Effect.runPromise(elsewhere.addMailbox('gmail', false));
    await registration.restore();
    const recreated = mailbox(mailboxes.getSnapshot(), alex);
    expect(recreated.inbox).not.toBe(next?.inbox);
    expect(next?.inbox.getSnapshot()).toStrictEqual({ kind: 'loading' });
  });

  it.each([
    { saved: true, heldPath: 'history', messages: 2 },
    { saved: false, heldPath: 'profile', messages: 0 },
  ])(
    'never asks for Gmail again while a foreground restore verifies a valid connection, but still does for a refused grant (saved mail: $saved)',
    async ({ saved, heldPath, messages }) => {
      expect.hasAssertions();
      const gmail = createSyntheticGmail({ messages: 2 });
      const synthetic = await createRegistrationScenario(
        'registration-success',
      );
      // Native code forgets mailbox access when a restore starts and grants it again once the
      // connection verifies; until then its mailbox reads as invalidated.
      let verifying = false;
      const forgotten = Promise.withResolvers<undefined>();
      const verified = Promise.withResolvers<undefined>();
      let holdVerification = false;
      const registration = createRegistration({
        ...synthetic.vault,
        forgetMailboxAccess: async () => {
          await synthetic.vault.forgetMailboxAccess();
          verifying = true;
          forgotten.resolve(undefined);
          return null;
        },
        confirmMailbox: async (connection) => {
          // oxlint-disable-next-line vitest/no-conditional-in-test -- Only the foreground restore waits.
          if (holdVerification) {
            await verified.promise;
          }
          await synthetic.vault.confirmMailbox(connection);
          verifying = false;
          return null;
        },
      });
      await registration.register('google');
      await registration.addMailbox();
      const reading = Promise.withResolvers<undefined>();
      const released = Promise.withResolvers<undefined>();
      let paused = false;
      const base = pendingWhile(
        () => verifying,
        syntheticConnections({ [alex]: gmail }),
      );
      const mailboxes = createMailboxes(
        {
          ...base,
          gmailRequest: async (path, query, scope) => {
            // oxlint-disable-next-line vitest/no-conditional-in-test -- Only the selected synchronization read is held.
            if (paused && path === heldPath) {
              reading.resolve(undefined);
              await released.promise;
            }
            return base.gmailRequest(path, query, scope);
          },
        },
        registration,
      );
      // oxlint-disable-next-line vitest/no-conditional-in-test -- Exercise both a saved Inbox and its first synchronization.
      if (saved) {
        await mailboxes.load();
      }
      const { inbox } = mailbox(mailboxes.getSnapshot(), alex);
      const published: GmailInboxState[] = [];
      inbox.subscribe(() => {
        published.push(inbox.getSnapshot());
      });

      // The app returns to the foreground while a synchronization is reading Gmail.
      paused = true;
      holdVerification = true;
      const running = mailboxes.load();
      await reading.promise;
      paused = false;
      const foreground = registration.refreshInbox(mailboxes.load);
      await forgotten.promise;
      released.resolve(undefined);
      await running;
      // The saved or first-sync Inbox stays shown while the restore verifies Gmail again.
      expect(ready(inbox.getSnapshot()).sync).toBe('syncing');
      expect(ready(inbox.getSnapshot()).messages).toHaveLength(messages);
      verified.resolve(undefined);
      await foreground;
      expect(ready(inbox.getSnapshot()).sync).toBe('current');
      expect(ready(inbox.getSnapshot()).messages).toHaveLength(2);
      expect(published.length).toBeGreaterThan(0);
      expect(published.map((state) => ready(state).sync)).not.toContain(
        'authentication',
      );

      // A grant Gmail refuses still asks for Gmail, and allowing access again synchronizes.
      gmail.fail({ status: 401 });
      await mailboxes.load();
      expect(ready(inbox.getSnapshot()).sync).toBe('authentication');
      // Cancelling the only mailbox's sign-in is not an authorization.
      synthetic.google.outcome = 'cancelled';
      await expect(registration.authorizeMailbox(alex)).resolves.toBe(false);
      synthetic.google.outcome = undefined;
      await expect(registration.authorizeMailbox(alex)).resolves.toBe(true);
      await mailboxes.load();
      expect(ready(mailbox(mailboxes.getSnapshot(), alex).state).sync).toBe(
        'current',
      );
    },
  );

  it('synchronizes again after an activation restore that no Inbox load follows invalidated its first synchronization', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail({ messages: 2 });
    const synthetic = await createRegistrationScenario('registration-success');
    // Native code forgets mailbox access when a restore starts and grants it again once the
    // connection verifies; until then its mailbox reads as invalidated.
    let verifying = false;
    const forgotten = Promise.withResolvers<undefined>();
    const verified = Promise.withResolvers<undefined>();
    let verification: Promise<undefined> = Promise.resolve(undefined);
    const registration = createRegistration({
      ...synthetic.vault,
      forgetMailboxAccess: async () => {
        await synthetic.vault.forgetMailboxAccess();
        verifying = true;
        forgotten.resolve(undefined);
        return null;
      },
      confirmMailbox: async (connection) => {
        await verification;
        await synthetic.vault.confirmMailbox(connection);
        verifying = false;
        return null;
      },
    });
    await registration.register('google');
    await registration.addMailbox();
    const reading = Promise.withResolvers<undefined>();
    const released = Promise.withResolvers<undefined>();
    const base = pendingWhile(
      () => verifying,
      syntheticConnections({ [alex]: gmail }),
    );
    // Only the first synchronization's first Gmail read is held.
    const holds = [released.promise];
    const mailboxes = createMailboxes(
      {
        ...base,
        gmailRequest: async (path, query, scope) => {
          reading.resolve(undefined);
          await holds.shift();
          return base.gmailRequest(path, query, scope);
        },
      },
      registration,
    );
    // The new connection's Inbox opens and synchronizes as the app becomes active again, and the
    // activation's restore, which no Inbox load follows, forgets mailbox access meanwhile.
    const running = mailboxes.load();
    await reading.promise;
    verification = verified.promise;
    const restoring = registration.resume();
    await forgotten.promise;
    released.resolve(undefined);
    await running;
    const { inbox } = mailbox(mailboxes.getSnapshot(), alex);
    expect(ready(inbox.getSnapshot()).sync).toBe('syncing');
    // Another load during the restore, as when the Inbox mounts again, is invalidated too.
    await mailboxes.load();
    expect(ready(inbox.getSnapshot()).sync).toBe('syncing');

    verified.resolve(undefined);
    await restoring;
    await vi.waitFor(() => {
      expect(ready(inbox.getSnapshot()).sync).toBe('current');
    });
    expect(ready(inbox.getSnapshot()).messages).toHaveLength(2);
  });

  it('shares the image budget across connections and returns only a closed connection’s reservations', async () => {
    expect.hasAssertions();
    const { gmail, mailboxes, registration } = await twoMailboxes();
    // One small single-frame GIF on a 4096-square canvas costs 16 Mi decoded pixels.
    const image = Buffer.from(
      'R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7',
      'base64',
    );
    image.writeUInt16LE(4096, 6);
    image.writeUInt16LE(4096, 8);
    const content = {
      html: '<p>Photo <img src="cid:photo" alt="Photo"></p>',
      images: [
        { contentId: 'photo', mimeType: 'image/gif', bytes: [...image] },
      ],
    };
    const first = gmail.alex.deliver({ content });
    const second = gmail.alex.deliver({ content });
    const third = gmail.other.deliver({ content });
    await mailboxes.load();
    const a = mailbox(mailboxes.getSnapshot(), alex).inbox;
    const b = mailbox(mailboxes.getSnapshot(), other).inbox;
    a.retainMessage(first);
    a.retainMessage(second);
    const closeThird = b.retainMessage(third);
    await a.readMessage(first);
    await a.readMessage(second);
    await b.readMessage(third);
    expect(a.messageBody(first)).toMatchObject({
      kind: 'ready',
      presentation: {
        rich: { document: expect.stringContaining('data:image/gif') },
      },
    });
    expect(a.messageBody(second)).toMatchObject({
      kind: 'ready',
      presentation: {
        rich: { document: expect.stringContaining('data:image/gif') },
      },
    });
    expect(b.messageBody(third)).toMatchObject({
      kind: 'ready',
      presentation: {
        rich: { document: expect.not.stringContaining('data:image') },
      },
    });
    // Forgetting A releases A's budget; B's existing reader is still live and unchanged.
    await registration.removeMailbox(alex);
    closeThird();
    const closeReopened = b.retainMessage(third);
    await b.readMessage(third);
    expect(b.messageBody(third)).toMatchObject({
      kind: 'ready',
      presentation: {
        rich: { document: expect.stringContaining('data:image/gif') },
      },
    });
    closeReopened();
  });

  it('keeps a missing reply local to its connection when Gmail Thread and message IDs repeat', async () => {
    expect.hasAssertions();
    const { gmail, mailboxes } = await twoMailboxes();
    const deliver = (account: typeof gmail.alex, name: string) => {
      const thread = 'a1';
      const reply = account.deliver({
        thread,
        subject: `${name} reply`,
        content: { text: `From ${name}` },
      });
      account.archive(reply);
      return { reply, opened: account.deliver({ thread, subject: 'Plans' }) };
    };
    const { reply, opened } = deliver(gmail.alex, 'Alex');
    const otherIds = deliver(gmail.other, 'Other');
    expect(otherIds).toStrictEqual({ reply, opened });
    await mailboxes.load();
    const a = mailbox(mailboxes.getSnapshot(), alex).inbox;
    const b = mailbox(mailboxes.getSnapshot(), other).inbox;
    const subjects = (inbox: Mailbox['inbox']) =>
      threadMessages(inbox.getSnapshot(), opened).map(
        (message) => message.subject,
      );

    await Promise.all([a.findThread(opened), b.findThread(opened)]);
    expect(subjects(a)).toStrictEqual(['Plans', 'Alex reply']);
    expect(subjects(b)).toStrictEqual(['Plans', 'Other reply']);

    gmail.alex.remove(reply);
    await Promise.all([a.readMessage(reply), b.readMessage(reply)]);
    expect(a.messageBody(reply)).toStrictEqual({
      kind: 'unavailable',
      reason: 'missing',
    });
    expect(b.messageBody(reply)).toMatchObject({
      kind: 'ready',
      presentation: { readable: { paragraphs: [[{ text: 'From Other' }]] } },
    });

    await expect(a.findThread(opened)).resolves.toBe('complete');
    expect(subjects(a)).toStrictEqual(['Plans']);
    expect(subjects(b)).toStrictEqual(['Plans', 'Other reply']);
    expect(b.messageBody(reply)?.kind).toBe('ready');
  });

  it('downloads an attachment only through its own connection and deletes it when that mailbox is removed', async () => {
    expect.hasAssertions();
    const { gmail, mailboxes, registration } = await twoMailboxes();
    const content = { text: 'Attached.' };
    // Gmail message IDs repeat across mailboxes.
    const alexMessage = gmail.alex.deliver({ content });
    const otherMessage = gmail.other.deliver({ content });
    expect(otherMessage).toBe(alexMessage);
    await mailboxes.load();
    const a = mailbox(mailboxes.getSnapshot(), alex).inbox;
    const b = mailbox(mailboxes.getSnapshot(), other).inbox;
    a.retainMessage(alexMessage);
    b.retainMessage(otherMessage);
    await a.readMessage(alexMessage);
    await b.readMessage(otherMessage);
    const otherRequests = gmail.other.requests.length;

    await a.downloadAttachment(
      alexMessage,
      firstOf(attachmentsOf(a, alexMessage)).locator,
    );

    expect(firstOf(attachmentsOf(a, alexMessage)).state).toStrictEqual({
      kind: 'downloaded',
    });
    expect(firstOf(attachmentsOf(b, otherMessage)).state).toStrictEqual({
      kind: 'available',
    });
    expect(gmail.alex.savedFiles.size).toBe(1);
    expect(gmail.other.savedFiles.size).toBe(0);
    expect(gmail.other.requests).toHaveLength(otherRequests);

    await registration.removeMailbox(alex);
    expect(gmail.alex.savedFiles.size).toBe(0);
    expect(firstOf(attachmentsOf(b, otherMessage)).state).toStrictEqual({
      kind: 'available',
    });
  });

  it('runs at most two body downloads per connection and four across connections', async () => {
    expect.hasAssertions();
    const synthetic = await createRegistrationScenario('registration-success');
    const registration = createRegistration(synthetic.vault);
    await registration.register('google');
    // The person chooses three Google accounts.
    for (const letter of ['a', 'b', 'c']) {
      synthetic.google.chosen = `synthetic-${letter}`;
      synthetic.google.addresses[`synthetic-${letter}`] =
        `${letter}@example.invalid`;
      await registration.addMailbox('gmail', true);
    }
    const connections = mailboxesOf(registration.getSnapshot().snapshot).map(
      ({ id, address }) => {
        const gmail = createSyntheticGmail({ address });
        return {
          id,
          gmail,
          delivered: [1, 2, 3].map((day) => gmail.deliver({ at: at(day) })),
        };
      },
    );
    const held = holdingBodies(
      syntheticConnections(
        Object.fromEntries(connections.map(({ id, gmail }) => [id, gmail])),
      ),
    );
    const mailboxes = createMailboxes(held.native, registration);
    await registration.restore();
    await mailboxes.load();
    const inboxes = connections.map(({ id, delivered }) => ({
      inbox: mailbox(mailboxes.getSnapshot(), id).inbox,
      delivered,
    }));
    const reads = inboxes.flatMap(({ inbox, delivered }) =>
      delivered.map((id) => inbox.readMessage(id)),
    );
    await held.whenStarted(4);
    expect(held.active()).toBe(4);
    // Release one download at a time until every read finished.
    for (let total = 1; total <= reads.length; total += 1) {
      await held.whenStarted(total);
      held.release();
    }
    await Promise.all(reads);
    expect(held.most()).toBe(4);
    expect(held.mostPerConnection()).toBe(2);
    expect(
      inboxes.flatMap(({ inbox, delivered }) =>
        delivered.map((id) => inbox.messageBody(id)?.kind),
      ),
    ).toStrictEqual(Array.from({ length: 9 }, () => 'ready'));
  });
  /* oxlint-enable vitest/max-expects */
});

describe('searching saved metadata', () => {
  it('matches Unicode case and compatibility variants without accents', () => {
    expect.hasAssertions();
    const listing = [
      {
        id: 'saved',
        profile: defaultProfile,
        state: {
          kind: 'ready',
          messages: [
            {
              id: 'a',
              receivedAt: '2026-09-03T00:00:00Z',
              sender: 'Jörg Straße',
              address: 'joerg@example.invalid',
              subject: 'Plan ΑΛΦΑ',
            },
            {
              id: 'b',
              receivedAt: '2026-09-02T00:00:00Z',
              sender: 'Ayşe Yılmaz',
              address: 'ayse@example.invalid',
              subject: 'İstanbul trip',
            },
            {
              id: 'c',
              receivedAt: '2026-09-01T00:00:00Z',
              sender: 'Isparta Office',
              address: 'office@example.invalid',
              subject: 'ﬁle ΟΣΑ notes',
            },
            {
              id: 'd',
              receivedAt: '2026-08-31T00:00:00Z',
              sender: '𝐀lice',
              address: 'participant@example.invalid',
              subject: 'ⒷⓄⓄⓀ',
            },
            {
              id: 'e',
              receivedAt: '2026-08-30T00:00:00Z',
              sender: 'Jörg STRAẞE',
              address: 'jorg@example.invalid',
              subject: 'Plan',
            },
            {
              id: 'f',
              receivedAt: '2026-08-29T00:00:00Z',
              sender: 'ᾳλφα',
              address: 'greek@example.invalid',
              subject: 'Meeting',
            },
          ],
        },
      },
    ] as const;
    const search = (query: string) =>
      searchMessages(inboxMessages(listing, everything), query, 'UTC').map(
        ({ message }) => message.id,
      );
    expect(
      [
        'STRASSE',
        'STRAẞE',
        'Straße',
        'istanbul yilmaz',
        'ıSPARTA FILE',
        'alice book',
        '𝐀LICE ⒷⓄⓄⓀ',
        'οσ',
        'ος',
        'αλφα',
        'ᾳλφα',
        'α\u0345λφα',
        'not saved',
      ].map((query) => [query, search(query)]),
    ).toStrictEqual([
      ['STRASSE', ['a', 'e']],
      ['STRAẞE', ['a', 'e']],
      ['Straße', ['a', 'e']],
      ['istanbul yilmaz', ['b']],
      ['ıSPARTA FILE', ['c']],
      ['alice book', ['d']],
      ['𝐀LICE ⒷⓄⓄⓀ', ['d']],
      ['οσ', ['c']],
      ['ος', ['c']],
      ['αλφα', ['a', 'f']],
      ['ᾳλφα', ['a', 'f']],
      ['α\u0345λφα', ['a', 'f']],
      ['not saved', []],
    ]);
  });
});

describe('mailbox sidebar projection', () => {
  it('keeps unread totals and row selection tied to the current Inbox snapshots', async () => {
    expect.hasAssertions();
    const { gmail, mailboxes, registration } = await twoMailboxes();
    const travel = gmail.alex.createLabel('Travel');
    const flight = gmail.alex.deliver({ subject: 'Unread in Alex', at: at(1) });
    gmail.alex.setLabel(flight, travel, true);
    gmail.other.deliver({ subject: 'Unread in Other', at: at(2) });
    await mailboxes.load();
    // A Gmail label counts the unread mail of its opened view.
    const { inbox: alexInbox } = mailbox(mailboxes.getSnapshot(), alex);
    // oxlint-disable-next-line vitest/no-conditional-in-test -- Only Gmail stores open views.
    if ('openView' in alexInbox) {
      await alexInbox.openView(travel);
    }
    const project = (view: { mailbox?: string; folder?: string }) =>
      mailboxSidebar({
        mailboxes: mailboxes.getSnapshot(),
        connections: mailboxesOf(registration.getSnapshot().snapshot),
        profile: defaultProfile,
        view,
      });
    const selected = project({ mailbox: alex });
    expect({
      unread: selected.unread,
      allSelected: selected.allSelected,
      rows: sectionsOf(selected).map(({ mailbox: entry, folders }) => [
        entry.id,
        folders,
      ]),
    }).toStrictEqual({
      unread: 2,
      allSelected: false,
      rows: [
        [
          alex,
          [
            { name: 'INBOX', inbox: true, unread: 1, selected: true },
            { name: travel, inbox: false, unread: 1, selected: false },
            { name: 'ALL_MAIL', inbox: false, unread: 0, selected: false },
            { name: 'SPAM', inbox: false, unread: 0, selected: false },
            { name: 'TRASH', inbox: false, unread: 0, selected: false },
          ],
        ],
        [
          other,
          [
            { name: 'INBOX', inbox: true, unread: 1, selected: false },
            { name: 'ALL_MAIL', inbox: false, unread: 0, selected: false },
            { name: 'SPAM', inbox: false, unread: 0, selected: false },
            { name: 'TRASH', inbox: false, unread: 0, selected: false },
          ],
        ],
      ],
    });
    const { inbox } = mailbox(mailboxes.getSnapshot(), alex);
    const message = firstOf(ready(inbox.getSnapshot()).messages);
    await inbox.organize(message, gmailAction.read);
    expect(project({}).unread).toBe(1);
    expect([
      project({}).allSelected,
      project({ mailbox: 'removed' }).allSelected,
    ]).toStrictEqual([true, true]);
  });

  it('keeps a chosen connection chosen while it waits for authorization, and drops a removed one', () => {
    expect.hasAssertions();
    const connections: ReadonlyArray<
      Pick<MailboxConnection, 'id' | 'profile' | 'provider' | 'state'>
    > = [
      {
        id: 'open',
        profile: defaultProfile,
        provider: 'gmail',
        state: 'connected',
      },
      {
        id: 'lapsed',
        profile: defaultProfile,
        provider: 'gmail',
        state: 'authorization',
      },
      {
        id: 'other',
        profile: defaultProfile,
        provider: 'microsoft-graph',
        state: 'authorization',
      },
    ];
    const mailboxes = [{ id: 'open', state: { kind: 'loading' } as const }];
    const decide = (mailbox: string | undefined) => {
      const view = { mailbox };
      const sidebar = mailboxSidebar({
        mailboxes,
        connections,
        profile: defaultProfile,
        view,
      });
      const choice = inboxChoice({ mailboxes, connections, view });
      return {
        kept: choice.keepsChoice,
        waiting: choice.chosenWaiting?.id,
        // The chosen waiting connection shows its own notice; every mailbox shows all; a listed one none.
        notices: choice.waiting.map(({ id }) => id),
        allSelected: sidebar.allSelected,
        selectedWaiting: waitingOf(sidebar)
          .filter(({ selected }) => selected)
          .map(({ connection }) => connection.id),
      };
    };
    expect([
      decide('lapsed'),
      decide('open'),
      decide('removed'),
      decide(undefined),
    ]).toStrictEqual([
      {
        kept: true,
        waiting: 'lapsed',
        notices: ['lapsed'],
        allSelected: false,
        selectedWaiting: ['lapsed'],
      },
      {
        kept: true,
        waiting: undefined,
        notices: [],
        allSelected: false,
        selectedWaiting: [],
      },
      {
        kept: false,
        waiting: undefined,
        notices: ['lapsed', 'other'],
        allSelected: true,
        selectedWaiting: [],
      },
      {
        kept: false,
        waiting: undefined,
        notices: ['lapsed', 'other'],
        allSelected: true,
        selectedWaiting: [],
      },
    ]);
  });

  it('keeps every connection in its saved place while an earlier one waits for authorization', () => {
    expect.hasAssertions();
    const order = (
      first: MailboxConnection['state'],
      mailboxes: ReadonlyArray<
        Readonly<{ id: string; state: { kind: 'loading' } }>
      >,
    ) =>
      mailboxSidebar({
        mailboxes,
        connections: [
          {
            id: 'first',
            profile: defaultProfile,
            provider: 'gmail',
            state: first,
          },
          {
            id: 'second',
            profile: defaultProfile,
            provider: 'gmail',
            state: 'connected',
          },
        ],
        profile: defaultProfile,
        view: {},
      }).entries.map((entry) => [entry.id, 'waiting' in entry]);
    const loading = { kind: 'loading' } as const;
    expect([
      order('connected', [
        { id: 'first', state: loading },
        { id: 'second', state: loading },
      ]),
      order('authorization', [{ id: 'second', state: loading }]),
    ]).toStrictEqual([
      [
        ['first', false],
        ['second', false],
      ],
      [
        ['first', true],
        ['second', false],
      ],
    ]);
  });

  it('keeps selectable IMAP names distinct and missing-store recovery inside its Profile', () => {
    expect.hasAssertions();
    const state: ImapInboxState = {
      kind: 'ready',
      address: 'alex@example.invalid',
      messages: [],
      status: 'current',
      folders: [
        { name: 'INBOX', selectable: true, roles: ['inbox'] },
        { name: 'Other Inbox', selectable: true, roles: ['inbox'] },
        { name: 'Container', selectable: false, roles: [] },
      ],
      marked: {},
      capabilities: undefined,
      pending: 0,
      blocked: undefined,
      undo: false,
      imap: true,
    };
    const connections: ReadonlyArray<
      Pick<MailboxConnection, 'id' | 'profile' | 'provider' | 'state'>
    > = [
      {
        id: 'stored',
        profile: defaultProfile,
        provider: 'imap',
        state: 'authorization',
      },
      {
        id: 'imap',
        profile: defaultProfile,
        provider: 'imap',
        state: 'authorization',
      },
      {
        id: 'gmail',
        profile: defaultProfile,
        provider: 'gmail',
        state: 'authorization',
      },
      {
        id: 'graph',
        profile: defaultProfile,
        provider: 'microsoft-graph',
        state: 'authorization',
      },
      {
        id: 'foreign',
        profile: 'work',
        provider: 'gmail',
        state: 'authorization',
      },
      {
        id: 'connected',
        profile: defaultProfile,
        provider: 'gmail',
        state: 'connected',
      },
    ];
    const project = (snapshot: ImapInboxState, folder?: string) =>
      mailboxSidebar({
        mailboxes: [{ id: 'stored', state: snapshot }],
        connections,
        profile: defaultProfile,
        view: { mailbox: 'stored', folder },
      });
    const selected = project(state, 'Other Inbox');
    expect(
      sectionsOf(selected).flatMap(({ folders }) => folders),
    ).toStrictEqual([
      { name: 'INBOX', inbox: true, unread: 0, selected: false },
      { name: 'Other Inbox', inbox: false, unread: 0, selected: true },
    ]);
    expect(
      waitingOf(selected).map(({ connection, recovery }) => [
        connection.id,
        recovery,
      ]),
    ).toStrictEqual([
      ['imap', 'account'],
      ['gmail', 'authorization'],
      ['graph', 'authorization'],
    ]);
    // A problem the Inbox explains rides beside the mailbox; healthy and loading states have none.
    expect(
      (
        [
          { kind: 'locked' },
          { kind: 'failed' },
          { kind: 'loading' },
          state,
          { ...state, status: 'retry' },
          { ...state, status: 'authentication' },
          { ...state, status: 'syncing' },
        ] satisfies readonly ImapInboxState[]
      ).map((snapshot) => sectionsOf(project(snapshot))[0]?.problem),
    ).toStrictEqual([
      'locked',
      'failed',
      undefined,
      undefined,
      'retry',
      'authentication',
      undefined,
    ]);
    const unavailable: readonly ImapInboxState[] = [
      { kind: 'loading' },
      { kind: 'locked' },
      { kind: 'failed' },
    ];
    expect(
      unavailable.map((snapshot) =>
        sectionsOf(project(snapshot)).flatMap(({ folders }) => folders),
      ),
    ).toStrictEqual([
      [{ name: 'INBOX', inbox: true, unread: 0, selected: true }],
      [{ name: 'INBOX', inbox: true, unread: 0, selected: true }],
      [{ name: 'INBOX', inbox: true, unread: 0, selected: true }],
    ]);
    expect(
      sectionsOf(
        project(
          {
            ...state,
            folders: state.folders.filter(({ name }) => name !== 'Other Inbox'),
          },
          'Other Inbox',
        ),
      )
        .flatMap(({ folders }) => folders)
        .some(({ selected: chosen }) => chosen),
    ).toBe(false);
  });
});
