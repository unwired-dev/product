import assert from 'node:assert/strict';

import * as Vitest from '@effect/vitest';
import { threadRows } from '@private-email/mail-core/mailboxes';

import type {
  ImapBodyState,
  ImapFolderView,
  ImapInboxState,
} from '../src/imap-inbox.ts';

import { applyFolderRead, createImapInbox } from '../src/imap-inbox.ts';
import { createMailboxes } from '../src/mailboxes.ts';
import { createRegistration, mailboxesOf } from '../src/registration.ts';
import { syntheticConnections } from '../src/testing/gmail-mailbox.ts';
import { createSyntheticImap } from '../src/testing/imap-mailbox.ts';
import {
  createSyntheticDevice,
  createSyntheticVault,
} from '../src/testing/registration-vault.ts';

const setup = (password: string) => ({
  address: 'alex@example.invalid',
  host: 'imap.example.invalid',
  port: 993,
  username: 'alex@example.invalid',
  password,
  smtp: {
    host: 'smtp.example.invalid',
    port: 465,
    security: 'tls' as const,
    username: 'alex@example.invalid',
  },
});

const ready = (state: ImapInboxState) => {
  if (state.kind !== 'ready') {
    throw new Error(`Expected a ready IMAP Inbox, received ${state.kind}`);
  }
  return state;
};

const imapInbox = (
  mailboxes: Readonly<ReturnType<typeof createMailboxes>>,
  index = 0,
) => {
  const entry = mailboxes.getConnections()[index];
  if (entry === undefined || !('openFolder' in entry.inbox)) {
    throw new Error('Expected an IMAP connection');
  }
  return entry.inbox;
};

// A read folder's first message.
const firstMessage = (view: ImapFolderView) => {
  const [message] = view.kind === 'ready' ? view.messages : [];
  if (message === undefined) {
    throw new Error('Expected a read folder with a message');
  }
  return message;
};

const readyBody = (body: ImapBodyState | undefined) => {
  if (body?.kind !== 'ready') {
    throw new Error(`Expected a ready body, received ${body?.kind}`);
  }
  return body;
};

const crlf = (lines: readonly string[]) => lines.join('\r\n');

describe('connecting IMAP mailboxes', () => {
  /* oxlint-disable vitest/max-expects -- Each journey proves one IMAP path end to end. */
  it('offers IMAP as the first mailbox without Gmail, keeps the account on failure and resumes after relaunch', async () => {
    expect.hasAssertions();
    const device = createSyntheticDevice();
    const launch = () => createRegistration(createSyntheticVault(device).vault);
    const store = launch();
    await store.register('apple');
    // Signing in asks for no Gmail consent; the person chooses the first mailbox's provider.
    expect(store.getSnapshot().snapshot).toMatchObject({
      kind: 'mailbox-needed',
      signInProvider: 'apple',
    });
    expect(device.google.hints).toStrictEqual([]);

    await store.connectImap(setup('wrong-password'));
    expect(store.getSnapshot()).toMatchObject({
      snapshot: { kind: 'mailbox-needed', reason: 'imap-refused' },
      failed: false,
    });
    expect(device.device.record?.product).toBeDefined();
    expect(device.device.record?.connections).toStrictEqual([]);

    // The failure and the Product Account survive a relaunch.
    const relaunched = launch();
    await relaunched.restore();
    expect(relaunched.getSnapshot().snapshot).toMatchObject({
      kind: 'mailbox-needed',
      reason: 'imap-refused',
    });
    device.imap.outcome = 'imap-insecure';
    await relaunched.connectImap(setup(device.imap.password));
    expect(relaunched.getSnapshot().snapshot).toMatchObject({
      reason: 'imap-insecure',
    });
    device.imap.outcome = undefined;
    await relaunched.connectImap(setup(device.imap.password));
    const connected = relaunched.getSnapshot().snapshot;
    expect(connected.kind).toBe('connected');
    expect(mailboxesOf(connected)).toStrictEqual([
      expect.objectContaining({
        address: 'alex@example.invalid',
        provider: 'imap',
        state: 'connected',
      }),
    ]);
    // The password never reaches the snapshot hosts read.
    expect(JSON.stringify(connected)).not.toContain(device.imap.password);
    expect(device.google.hints).toStrictEqual([]);

    // Each launch logs in again; a changed password asks for it again and opens nothing.
    const again = launch();
    await again.restore();
    expect(again.getSnapshot().snapshot.kind).toBe('connected');
    device.imap.password = 'rotated-password';
    const rotated = launch();
    await rotated.restore();
    expect(mailboxesOf(rotated.getSnapshot().snapshot)).toStrictEqual([
      expect.objectContaining({ provider: 'imap', state: 'authorization' }),
    ]);
    // Offline keeps the saved Inbox open from this device.
    await rotated.connectImap(setup('rotated-password'));
    device.imap.outcome = 'offline';
    const offline = launch();
    await offline.restore();
    expect(offline.getSnapshot().snapshot.kind).toBe('cached');
  });

  it('reopens a current IMAP Inbox at the generation a proactive password repair renews', async () => {
    expect.hasAssertions();
    const device = createSyntheticDevice();
    const store = createRegistration(createSyntheticVault(device).vault);
    await store.register('google');
    await store.connectImap(setup(device.imap.password));
    const [connection] = mailboxesOf(store.getSnapshot().snapshot);
    Vitest.assert.isDefined(connection);
    const imap = createSyntheticImap();
    imap.deliver('INBOX', { subject: 'Saved IMAP message' });
    const opened = vi.fn<typeof imap.native.imapOpen>(imap.native.imapOpen);
    const mailboxes = createMailboxes(
      syntheticConnections(
        {},
        { [connection.id]: { ...imap.native, imapOpen: opened } },
      ),
      store,
    );
    await mailboxes.load();
    expect(ready(imapInbox(mailboxes).getSnapshot()).status).toBe('current');
    // Entering the password again while the Inbox is current renews its native generation.
    imap.cache.generation = 'generation-2';
    await store.connectImap(setup(device.imap.password));
    await vi.waitFor(() => {
      expect(ready(imapInbox(mailboxes).getSnapshot()).status).toBe('current');
    });
    expect(opened).toHaveBeenLastCalledWith(
      expect.objectContaining({ generation: 'generation-2' }),
    );
  });

  it('reads a refused IMAP Inbox again once its password is repaired, without a relaunch', async () => {
    expect.hasAssertions();
    const device = createSyntheticDevice();
    const store = createRegistration(createSyntheticVault(device).vault);
    await store.register('google');
    await store.connectImap(setup(device.imap.password));
    const [connection] = mailboxesOf(store.getSnapshot().snapshot);
    Vitest.assert.isDefined(connection);
    await store.connectImap({
      ...setup(device.imap.password),
      host: 'other.example.invalid',
    });
    const [, otherConnection] = mailboxesOf(store.getSnapshot().snapshot);
    Vitest.assert.isDefined(otherConnection);
    const imap = createSyntheticImap();
    const other = createSyntheticImap();
    imap.deliver('INBOX', { subject: 'Saved IMAP message' });
    const opened = vi.fn<typeof imap.native.imapOpen>(imap.native.imapOpen);
    const mailboxes = createMailboxes(
      syntheticConnections(
        {},
        {
          [connection.id]: { ...imap.native, imapOpen: opened },
          [otherConnection.id]: other.native,
        },
      ),
      store,
    );
    await mailboxes.load();
    // A live read refuses the password while registration still lists the connection.
    imap.server.failure = 'gmail-unavailable';
    other.server.failure = 'gmail-unavailable';
    await mailboxes.load();
    expect(ready(imapInbox(mailboxes).getSnapshot()).status).toBe(
      'authentication',
    );
    // Drain each Inbox's serialized work with one explicit read so extra automatic reads count.
    let reads = imap.server.reads.length;
    await store.refreshPrivateSync();
    await mailboxes.load();
    expect(imap.server.reads).toHaveLength(reads + 1);
    reads = imap.server.reads.length;
    device.imap.outcome = 'offline';
    await store.refreshInbox(mailboxes.load, 'explicit');
    device.imap.outcome = undefined;
    expect(store.getSnapshot().snapshot.kind).toBe('cached');
    expect(imap.server.reads).toHaveLength(reads + 1);
    reads = imap.server.reads.length;
    await store.connectImap(setup('wrong-password'));
    await mailboxes.load();
    expect(imap.server.reads).toHaveLength(reads + 1);
    reads = imap.server.reads.length;
    device.imap.outcome = 'cancelled';
    await store.connectImap(setup(device.imap.password));
    device.imap.outcome = undefined;
    await mailboxes.load();
    expect(imap.server.reads).toHaveLength(reads + 1);

    const otherReads = other.server.reads.length;
    reads = imap.server.reads.length;
    const { logins } = device.imap;
    // Native password repair rotates this connection's cache generation.
    imap.cache.generation = 'generation-2';
    imap.server.failure = undefined;
    imap.deliver('INBOX', { subject: 'Read after password repair' });
    await store.connectImap({
      ...setup(device.imap.password),
      host: 'IMAP.EXAMPLE.INVALID',
    });
    await vi.waitFor(() => {
      expect(ready(imapInbox(mailboxes).getSnapshot()).status).toBe('current');
    });
    expect(ready(imapInbox(mailboxes).getSnapshot()).messages[0]?.subject).toBe(
      'Read after password repair',
    );
    expect(opened).toHaveBeenLastCalledWith(
      expect.objectContaining({ generation: 'generation-2' }),
    );
    // Login, listing and the Inbox; Historical Metadata Backfill may read on.
    expect(imap.server.reads.slice(reads, reads + 4)).toStrictEqual([
      'login',
      'folders',
      'login',
      'examine INBOX',
    ]);
    expect(device.imap.logins).toBe(logins + 1);
    const otherInbox = mailboxes.getConnections()[1]?.inbox;
    Vitest.assert.isDefined(otherInbox);
    await otherInbox.load();
    expect(other.server.reads).toHaveLength(otherReads + 1);
    expect(otherInbox.getSnapshot()).toMatchObject({
      status: 'authentication',
    });
  });

  it('resumes only the repaired IMAP history when two hosts share an address and message IDs', async () => {
    expect.hasAssertions();
    const device = createSyntheticDevice();
    const store = createRegistration(createSyntheticVault(device).vault);
    await store.register('apple');
    const account = setup(device.imap.password);
    const other = { ...account, host: 'other.example.invalid' };
    await store.connectImap(account);
    await store.connectImap(other);
    const [first, second] = mailboxesOf(store.getSnapshot().snapshot);
    Vitest.assert.isDefined(first);
    Vitest.assert.isDefined(second);

    // Both Inboxes start at UID 1 with UIDVALIDITY 7, but page two starts at different cursors.
    const server = (host: string, total: number) => {
      const imap = createSyntheticImap();
      const messages = Array.from({ length: total }, (_, index) => {
        const subject = `${host} ${index}`;
        const uid = imap.deliver('INBOX', { subject });
        return { id: `7.${uid}.INBOX`, subject };
      }).toReversed();
      const read = imap.native.imapHistory;
      const history = vi
        .spyOn(imap.native, 'imapHistory')
        .mockImplementationOnce(read)
        .mockRejectedValueOnce({ code: 'imap-refused' });
      return { imap, messages, history };
    };
    const primary = server(account.host, 501);
    const secondary = server(other.host, 502);
    const mailboxes = createMailboxes(
      syntheticConnections(
        {},
        { [first.id]: primary.imap.native, [second.id]: secondary.imap.native },
      ),
      store,
    );
    const hosts = [
      { ...primary, login: account, below: 2, inbox: imapInbox(mailboxes) },
      { ...secondary, login: other, below: 3, inbox: imapInbox(mailboxes, 1) },
    ];
    const listed = (inbox: ReturnType<typeof imapInbox>) =>
      ready(inbox.getSnapshot()).messages.map(({ id, subject }) => ({
        id,
        subject,
      }));
    const saved = async (inbox: ReturnType<typeof imapInbox>) => {
      const end = inbox.searchHistory('INBOX');
      await inbox.showOlder('INBOX', Infinity);
      const rows = listed(inbox);
      end();
      return rows;
    };
    await mailboxes.load();
    for (const { inbox, messages } of hosts) {
      onTestFinished(() => inbox.forget());
      await vi.waitFor(() => {
        expect(inbox.getSnapshot()).toMatchObject({
          status: 'authentication',
          history: { downloaded: 500, total: messages.length, complete: false },
        });
      });
      expect(listed(inbox)).toStrictEqual(messages.slice(0, 200));
      await expect(saved(inbox)).resolves.toStrictEqual(messages.slice(0, 500));
    }

    for (const { inbox, imap, messages, history, login, below } of hosts) {
      expect(ready(inbox.getSnapshot()).status).toBe('authentication');
      expect(history).toHaveBeenCalledTimes(2);
      const generation = `repaired-${login.host}`;
      imap.cache.generation = generation;
      await store.connectImap(login);
      await vi.waitFor(() => {
        expect(inbox.getSnapshot()).toMatchObject({
          status: 'current',
          history: {
            downloaded: messages.length,
            total: messages.length,
            complete: true,
          },
        });
      });
      expect(
        history.mock.calls.map(([scope, request]) => [
          scope.generation,
          request.below,
        ]),
      ).toStrictEqual([
        ['generation-1', undefined],
        ['generation-1', below],
        [generation, below],
      ]);
      await expect(saved(inbox)).resolves.toStrictEqual(messages);
    }
  });

  it('keeps connected mailboxes open when adding an IMAP mailbox cannot confirm sign-in offline', async () => {
    expect.hasAssertions();
    const device = createSyntheticDevice();
    const store = createRegistration(createSyntheticVault(device).vault);
    await store.register('google');
    await store.addMailbox();
    const connected = store.getSnapshot().snapshot;
    expect(connected.kind).toBe('connected');
    device.backend.offline = true;
    await store.connectImap(setup(device.imap.password));
    // The form reports the failure; no setup reason is recorded and every Inbox stays listed.
    expect(store.getSnapshot()).toMatchObject({
      snapshot: connected,
      imapFailure: 'failed',
    });
    expect(device.device.record?.mailboxSetupReason).toBeUndefined();
    expect(device.imap.logins).toBe(0);
  });

  it('keeps Microsoft and IMAP connections for the same address independently removable', async () => {
    expect.hasAssertions();
    const device = createSyntheticDevice();
    const store = createRegistration(createSyntheticVault(device).vault);
    await store.register('apple');
    await store.addMailbox('microsoft-graph');
    await store.connectImap({
      ...setup(device.imap.password),
      address: device.microsoft.address,
    });
    const connected = mailboxesOf(store.getSnapshot().snapshot);
    expect(connected.map(({ provider }) => provider)).toStrictEqual([
      'microsoft-graph',
      'imap',
    ]);
    expect(new Set(connected.map(({ id }) => id)).size).toBe(2);
    const imap = connected.find(({ provider }) => provider === 'imap');
    assert.ok(imap);
    await store.removeMailbox(imap.id);
    expect(mailboxesOf(store.getSnapshot().snapshot)).toStrictEqual([
      expect.objectContaining({
        provider: 'microsoft-graph',
        state: 'connected',
      }),
    ]);
  });

  it('keeps a Sent folder reset local to one IMAP Thread when two hosts share an address and UIDs', async () => {
    expect.hasAssertions();
    const device = createSyntheticDevice();
    const store = createRegistration(createSyntheticVault(device).vault);
    await store.register('apple');
    const account = setup(device.imap.password);
    await store.connectImap(account);
    await store.connectImap({ ...account, host: 'other.example.invalid' });
    const [first, second] = mailboxesOf(store.getSnapshot().snapshot);
    Vitest.assert.isDefined(first);
    Vitest.assert.isDefined(second);

    const root = '<plans@example.invalid>';
    const server = (subject: string) => {
      const imap = createSyntheticImap();
      imap.addFolder('Sent', ['sent']);
      imap.deliver('INBOX', {
        subject: 'Plans',
        messageId: root,
        received: Date.UTC(2020, 0, 1),
      });
      imap.deliver('Sent', {
        subject,
        inReplyTo: root,
        received: Date.UTC(2020, 0, 2),
        body: `${subject} works.`,
      });
      return imap;
    };
    const monday = server('Monday');
    const friday = server('Friday');
    const mailboxes = createMailboxes(
      syntheticConnections(
        {},
        { [first.id]: monday.native, [second.id]: friday.native },
      ),
      store,
    );
    const reset = imapInbox(mailboxes);
    const unchanged = imapInbox(mailboxes, 1);
    onTestFinished(() => reset.forget());
    onTestFinished(() => unchanged.forget());
    await mailboxes.load();
    await Promise.all([reset.openFolder('Sent'), unchanged.openFolder('Sent')]);
    const opened = '7.1.INBOX';
    const reply = '3.1.Sent';
    const thread = (subject: string) => ({
      kind: 'read',
      messages: [{ id: reply, subject }, { id: opened }],
    });
    const body = async (inbox: ReturnType<typeof imapInbox>) => {
      inbox.retainMessage(reply);
      await inbox.readMessage(reply);
      return readyBody(inbox.messageBody(reply)).presentation.readable;
    };
    await expect(reset.savedThread(opened)).resolves.toMatchObject(
      thread('Monday'),
    );
    await expect(unchanged.savedThread(opened)).resolves.toMatchObject(
      thread('Friday'),
    );
    await expect(body(reset)).resolves.toMatchObject({
      paragraphs: [[{ text: 'Monday works.' }]],
    });

    monday.addFolder('Sent', ['sent']);
    monday.renumber('Sent');
    expect(monday.deliver('Sent', { subject: 'Monday' })).toBe(1);
    await reset.openFolder('Sent');
    await expect(reset.savedThread(opened)).resolves.toMatchObject({
      kind: 'read',
      messages: [{ id: opened }],
    });
    await expect(unchanged.savedThread(opened)).resolves.toMatchObject(
      thread('Friday'),
    );
    await expect(body(unchanged)).resolves.toMatchObject({
      paragraphs: [[{ text: 'Friday works.' }]],
    });
  });

  it('reconciles expunged history through the connection-bound IMAP store', async () => {
    expect.hasAssertions();
    const device = createSyntheticDevice();
    const store = createRegistration(createSyntheticVault(device).vault);
    await store.register('apple');
    await store.connectImap(setup(device.imap.password));
    const [connection] = mailboxesOf(store.getSnapshot().snapshot);
    Vitest.assert.isDefined(connection);
    const imap = createSyntheticImap();
    const expunged = imap.deliver('INBOX', {
      subject: 'Expunged after saving',
    });
    for (let index = 0; index < 2; index += 1) {
      imap.deliver('INBOX', { subject: `Kept ${index}` });
    }
    const mailboxes = createMailboxes(
      syntheticConnections({}, { [connection.id]: imap.native }),
      store,
    );
    const inbox = imapInbox(mailboxes);
    onTestFinished(() => inbox.forget());
    await mailboxes.load();
    await vi.waitFor(() => {
      expect(ready(inbox.getSnapshot()).history?.complete).toBe(true);
    });

    imap.expunge('INBOX', expunged);
    // Relaunch verifies the saved history and reads its segment before reconciling expunges.
    inbox.forget();
    const relaunched = createMailboxes(
      syntheticConnections({}, { [connection.id]: imap.native }),
      store,
    );
    const resumed = imapInbox(relaunched);
    onTestFinished(() => resumed.forget());
    await relaunched.load();
    await vi.waitFor(() => {
      expect([...imap.segments.values()].join('')).not.toContain(
        'Expunged after saving',
      );
    });
    await vi.waitFor(() => {
      expect(ready(resumed.getSnapshot()).history).toStrictEqual({
        downloaded: 2,
        total: 2,
        complete: true,
      });
    });
  });

  it('synchronizes the Inbox by UID, resumes from its checkpoint and relists after a UIDVALIDITY change', async () => {
    expect.hasAssertions();
    const imap = createSyntheticImap();
    const first = imap.deliver('INBOX', {
      subject: 'First',
      flags: [String.raw`\Seen`],
    });
    imap.deliver('INBOX', { subject: 'Second' });
    const registration = {
      getSnapshot: () => ({
        busy: false,
        failed: false,
        snapshot: {
          kind: 'connected' as const,
          productAccountId: 'account',
          signInProvider: 'apple' as const,
          mailboxes: JSON.stringify([
            {
              id: 'imap-connection',
              address: 'alex@example.invalid',
              provider: 'imap',
              imap: {
                host: 'imap.example.invalid',
                port: 993,
                username: 'alex',
              },
              state: 'connected',
            },
          ]),
        },
      }),
      subscribe: () => () => undefined,
    };
    const mailboxes = createMailboxes(
      syntheticConnections({}, { 'imap-connection': imap.native }),
      registration,
    );
    // Only Gmail consumers read `getSnapshot`; the Inbox reads every connection.
    expect(mailboxes.getSnapshot()).toStrictEqual([]);
    const inbox = imapInbox(mailboxes);
    await mailboxes.load();
    const listed = ready(inbox.getSnapshot());
    expect(listed.imap).toBe(true);
    expect(listed.folders.map(({ name }) => name)).toStrictEqual(['INBOX']);
    expect(
      listed.messages.map(({ subject, unread }) => ({ subject, unread })),
    ).toStrictEqual([
      { subject: 'Second', unread: true },
      { subject: 'First', unread: false },
    ]);

    // Later synchronizations read only flags and arrivals since the committed checkpoint.
    imap.setFlags('INBOX', first, []);
    imap.expunge('INBOX', 2);
    imap.deliver('INBOX', { subject: 'Third' });
    imap.server.reads.length = 0;
    await mailboxes.load();
    expect(
      ready(inbox.getSnapshot()).messages.map(({ subject, unread }) => ({
        subject,
        unread,
      })),
    ).toStrictEqual([
      { subject: 'Third', unread: true },
      { subject: 'First', unread: true },
    ]);
    expect(imap.server.reads).toStrictEqual([
      'login',
      'folders',
      'login',
      'examine INBOX',
    ]);

    // A relaunch shows the encrypted cache before the server answers, then resumes from it.
    const { synchronizedAt } = ready(inbox.getSnapshot());
    expect(synchronizedAt).toStrictEqual(expect.any(String));
    const relaunched = createMailboxes(
      syntheticConnections({}, { 'imap-connection': imap.native }),
      registration,
    );
    imap.server.failure = 'offline';
    await relaunched.load();
    const cachedInbox = imapInbox(relaunched);
    const cached = ready(cachedInbox.getSnapshot());
    expect(cached.status).toBe('retry');
    // The last successful synchronization survives the relaunch and the failure.
    expect(cached.synchronizedAt).toBe(synchronizedAt);
    expect(cached.messages.map(({ subject }) => subject)).toStrictEqual([
      'Third',
      'First',
    ]);
    // A refused password asks for it again and keeps the saved mail.
    imap.server.failure = 'gmail-unavailable';
    await relaunched.load();
    expect(ready(cachedInbox.getSnapshot()).status).toBe('authentication');
    imap.server.failure = undefined;

    // A new UIDVALIDITY makes every earlier UID meaningless; the folder is listed again.
    const before = new Set(
      ready(inbox.getSnapshot()).messages.map(({ id }) => id),
    );
    imap.renumber('INBOX');
    await mailboxes.load();
    const after = ready(inbox.getSnapshot()).messages;
    expect(after.map(({ subject }) => subject)).toStrictEqual([
      'Third',
      'First',
    ]);
    expect(after.some(({ id }) => before.has(id))).toBe(false);
  });

  it('reads only arrivals still present, and only the newest window after more arrive', async () => {
    expect.hasAssertions();
    const imap = createSyntheticImap();
    imap.deliver('INBOX', { subject: 'Kept' });
    const inbox = createImapInbox(imap.native);
    onTestFinished(() => inbox.forget());
    await inbox.load();
    const envelopes = vi.spyOn(imap.native, 'imapEnvelopes');
    const reads = () => envelopes.mock.calls.map(([, request]) => request);
    const session = expect.any(String);
    const subjects = () =>
      ready(inbox.getSnapshot()).messages.map(({ subject }) => subject);

    // Arrivals expunged before the read widen the UIDNEXT gap past the window; the one left is
    // read by UID.
    const flood = Array.from({ length: 250 }, (_, index) =>
      imap.deliver('INBOX', { subject: `Arrival ${index}` }),
    );
    for (const uid of flood.slice(1)) {
      imap.expunge('INBOX', uid);
    }
    await inbox.load();
    expect(reads()).toStrictEqual([{ session, from: 2 }]);
    expect(subjects()).toStrictEqual(['Arrival 0', 'Kept']);

    // `UID n:*` names the newest message even when every arrival is gone; it is not listed
    // again, and the checkpoint moves past the expunged arrival.
    envelopes.mockClear();
    imap.expunge('INBOX', imap.deliver('INBOX', { subject: 'Gone' }));
    await inbox.load();
    expect(reads()).toStrictEqual([{ session, from: 252 }]);
    expect(subjects()).toStrictEqual(['Arrival 0', 'Kept']);
    envelopes.mockClear();
    await inbox.load();
    expect(reads()).toStrictEqual([]);

    // More arrivals than the window keeps: only the newest are read.
    for (let index = 0; index < 201; index += 1) {
      imap.deliver('INBOX', { subject: `Later ${index}` });
    }
    await inbox.load();
    expect(reads()).toStrictEqual([{ session, newest: 200, total: 203 }]);
    expect(subjects()).toHaveLength(200);
    expect(subjects()[0]).toBe('Later 200');
    expect(subjects()).not.toContain('Kept');
  });

  it('keeps the newest window when a UID range grows after EXAMINE', async () => {
    expect.hasAssertions();
    const imap = createSyntheticImap();
    imap.deliver('INBOX', { subject: 'Kept' });
    const inbox = createImapInbox(imap.native);
    onTestFinished(() => inbox.forget());
    await inbox.load();
    imap.deliver('INBOX', { subject: 'Trigger' });
    const examine = imap.native.imapExamine;
    vi.spyOn(imap.native, 'imapExamine').mockImplementationOnce(
      async (...args) => {
        const selection = await examine(...args);
        // EXAMINE does not freeze `UID n:*`: a bulk arrival before FETCH can exceed its count
        // and the JavaScript engine's function-argument limit.
        for (let index = 0; index < 150_000; index += 1) {
          imap.deliver('INBOX', { subject: `Arrival ${index}`, raw: '' });
        }
        return selection;
      },
    );
    await inbox.load();
    const state = ready(inbox.getSnapshot());
    expect(state.status).toBe('current');
    expect(state.messages).toHaveLength(200);
    expect(state.messages[0]?.subject).toBe('Arrival 149999');
    expect(imap.server.sessions.size).toBe(0);
    const envelopes = vi.spyOn(imap.native, 'imapEnvelopes');
    await inbox.load();
    expect(envelopes).not.toHaveBeenCalled();
    // 150,000 messages exceed the argument limit (about 125,000 on Node 24); reading and listing
    // them takes 0.4 s here, 3.3 to 7.1 s on shared CI runners.
  }, 30_000);

  it('reports only unread mail newly arriving in the Inbox, once each, after its commit', async () => {
    expect.hasAssertions();
    const at = (hour: number, minute = 0) => Date.UTC(2026, 9, 1, hour, minute);
    // Each synchronization begins at the device time set before it.
    vi.useFakeTimers({ now: at(9, 30), toFake: ['Date'] });
    try {
      const imap = createSyntheticImap();
      imap.addFolder('Junk', ['junk']);
      const listed = imap.deliver('INBOX', {
        subject: 'Listed',
        received: at(9),
      });
      // Delivered elsewhere before the first read; moved in later, it is not new mail.
      const filtered = imap.deliver('Junk', {
        subject: 'Filtered',
        received: at(9, 10),
      });
      const arrivals: string[][] = [];
      const committed: boolean[] = [];
      const inbox = createImapInbox(imap.native, {
        arrived: (messages) => {
          committed.push(
            messages.every(({ id }) => imap.cache.document?.includes(id)),
          );
          arrivals.push(messages.map(({ subject }) => subject));
        },
      });
      // The first listing is historical.
      await inbox.load();
      expect(arrivals).toStrictEqual([]);

      vi.setSystemTime(at(10, 30));
      imap.deliver('INBOX', { subject: 'New arrival', received: at(10) });
      // Delivered just as the clocks disagree: provider time a little behind this device's.
      imap.deliver('INBOX', { subject: 'Behind', received: at(9, 26) });
      imap.deliver('INBOX', {
        subject: 'Read elsewhere',
        received: at(10, 5),
        flags: [String.raw`\Seen`],
      });
      // Mail moved in gets a new UID but keeps its INTERNALDATE.
      imap.expunge('INBOX', listed);
      imap.deliver('INBOX', { subject: 'Moved back', received: at(9) });
      imap.expunge('Junk', filtered);
      imap.deliver('INBOX', {
        subject: 'Moved from Junk',
        received: at(9, 10),
      });
      await inbox.load();
      expect(arrivals).toStrictEqual([['New arrival', 'Behind']]);
      // Synchronizing again reports nothing twice.
      await inbox.load();
      expect(arrivals).toHaveLength(1);

      // Mail received exactly at the boundary, five minutes before the previous read began, is new.
      vi.setSystemTime(at(11));
      imap.deliver('INBOX', { subject: 'Same minute', received: at(10, 25) });
      await inbox.load();
      expect(arrivals).toStrictEqual([
        ['New arrival', 'Behind'],
        ['Same minute'],
      ]);

      // Mail listed again after a UIDVALIDITY change is not reported.
      vi.setSystemTime(at(12));
      imap.renumber('INBOX');
      imap.deliver('INBOX', { subject: 'After renumbering', received: at(12) });
      await inbox.load();
      expect(arrivals).toHaveLength(2);
      expect(committed).toStrictEqual([true, true]);
    } finally {
      vi.useRealTimers();
    }
  });

  it('rejects an invalid saved synchronization time before reading or committing mail', async () => {
    expect.hasAssertions();
    const imap = createSyntheticImap();
    await createImapInbox(imap.native).load();
    assert.ok(imap.cache.document !== null);
    imap.cache.document = imap.cache.document.replace(
      /"synchronizedAt":"[^"]+"/u,
      '"synchronizedAt":"invalid"',
    );
    const committed = imap.cache.commits;
    const inbox = createImapInbox(imap.native);
    await expect(inbox.load()).resolves.toBeUndefined();
    expect(inbox.getSnapshot()).toStrictEqual({ kind: 'failed' });
    expect(imap.cache.commits).toBe(committed);
  });

  it('establishes an arrival boundary silently for a cache saved before synchronization times', async () => {
    expect.hasAssertions();
    const at = (hour: number) => Date.UTC(2026, 9, 1, hour);
    vi.useFakeTimers({ now: at(9), toFake: ['Date'] });
    onTestFinished(() => {
      vi.useRealTimers();
    });
    const imap = createSyntheticImap();
    imap.deliver('INBOX', { subject: 'Cached', received: at(8) });
    await createImapInbox(imap.native).load();
    assert.ok(imap.cache.document !== null);
    expect(imap.cache.document).toContain('synchronizedAt');
    imap.cache.document = imap.cache.document.replace(
      /,"synchronizedAt":"[^"]+"/u,
      '',
    );
    const arrivals: string[][] = [];
    const inbox = createImapInbox(imap.native, {
      arrived: (messages) => {
        arrivals.push(messages.map(({ subject }) => subject));
      },
    });
    vi.setSystemTime(at(12));
    imap.deliver('INBOX', { subject: 'Moved in', received: at(10) });
    await inbox.load();
    expect(arrivals).toStrictEqual([]);
    vi.setSystemTime(at(13));
    imap.deliver('INBOX', { subject: 'New mail', received: at(13) });
    await inbox.load();
    expect(arrivals).toStrictEqual([['New mail']]);
  });

  it('keeps messages cached before their Thread identity as rows of their own until listed again', async () => {
    expect.hasAssertions();
    const imap = createSyntheticImap();
    const root = '<plans@example.invalid>';
    imap.deliver('INBOX', { subject: 'Plans', messageId: root });
    imap.deliver('INBOX', { subject: 'Re: Plans', inReplyTo: root });
    await createImapInbox(imap.native).load();
    assert.ok(imap.cache.document !== null);
    expect(imap.cache.document).toContain('"thread"');
    imap.cache.document = imap.cache.document.replaceAll(
      /,"thread":"[^"]+"/gu,
      '',
    );
    const inbox = createImapInbox(imap.native);
    await inbox.load();
    const rows = () =>
      threadRows(
        ready(inbox.getSnapshot()).messages.map((message) => ({
          mailbox: { id: 'imap' },
          message,
        })),
      ).map(({ count }) => count);
    expect(rows()).toStrictEqual([1, 1]);
  });

  it('marks a message whose top-level Content-Type is multipart/mixed as having an attachment, and a Thread by its latest message', async () => {
    expect.hasAssertions();
    const imap = createSyntheticImap();
    const raw = (subject: string, type: readonly string[]) =>
      crlf([`Subject: ${subject}`, ...type, '', 'Body']);
    const root = '<report@example.invalid>';
    imap.deliver('INBOX', {
      subject: 'Report',
      messageId: root,
      raw: raw('Report', ['Content-Type: Multipart/Mixed;', ' boundary="b"']),
    });
    imap.deliver('INBOX', {
      subject: 'Re: Report',
      inReplyTo: root,
      raw: raw('Re: Report', ['Content-Type: text/plain; charset=utf-8']),
    });
    imap.deliver('INBOX', {
      subject: 'Newsletter',
      raw: raw('Newsletter', [
        'Content-Type: multipart/alternative; boundary=a',
      ]),
    });
    imap.deliver('INBOX', { subject: 'Untyped', raw: raw('Untyped', []) });
    const inbox = createImapInbox(imap.native);
    onTestFinished(() => inbox.forget());
    await inbox.load();
    const { messages } = ready(inbox.getSnapshot());
    expect(
      messages.map(({ subject, attachment }) => [subject, attachment]),
    ).toStrictEqual([
      ['Untyped', undefined],
      ['Newsletter', undefined],
      ['Re: Report', undefined],
      ['Report', true],
    ]);
    expect(
      threadRows(
        messages.map((message) => ({ mailbox: { id: 'imap' }, message })),
      ).map(({ entry }) => [entry.message.subject, entry.message.attachment]),
    ).toStrictEqual([
      ['Untyped', undefined],
      ['Newsletter', undefined],
      ['Re: Report', undefined],
    ]);
  });

  it('refuses an unidentified folder before caching messages and retries with established UIDVALIDITY', async () => {
    expect.hasAssertions();
    const imap = createSyntheticImap();
    imap.deliver('INBOX', { subject: 'Established identity' });
    const unidentified = vi
      .spyOn(imap.native, 'imapExamine')
      .mockResolvedValue({ uidValidity: 0, uidNext: 2, messages: 1 });
    const inbox = createImapInbox(imap.native);
    await inbox.load();
    expect(ready(inbox.getSnapshot())).toMatchObject({
      status: 'retry',
      messages: [],
    });
    expect(imap.cache.commits).toBe(1);
    unidentified.mockRestore();
    await inbox.load();
    expect(ready(inbox.getSnapshot())).toMatchObject({
      status: 'current',
      messages: [expect.objectContaining({ subject: 'Established identity' })],
    });
  });

  it('refuses a cached zero-UIDVALIDITY identity while offline instead of reopening its body', async () => {
    expect.hasAssertions();
    const imap = createSyntheticImap();
    imap.deliver('INBOX', { subject: 'Cached mail' });
    const previous = createImapInbox(imap.native);
    await previous.load();
    const message = firstMessage(previous.folder('INBOX'));
    await previous.readMessage(message.id);
    assert.ok(imap.cache.document);
    imap.cache.document = imap.cache.document.replaceAll(
      '"uidValidity":7',
      '"uidValidity":0',
    );
    imap.server.failure = 'offline';
    imap.server.reads.length = 0;
    const relaunched = createImapInbox(imap.native);
    await relaunched.load();
    expect(relaunched.getSnapshot()).toStrictEqual({ kind: 'failed' });
    await relaunched.readMessage(message.id);
    expect(relaunched.messageBody(message.id)).toBeUndefined();
    expect(imap.server.reads).toStrictEqual([]);
    imap.server.failure = undefined;
    const { commits } = imap.cache;
    await relaunched.load();
    expect(relaunched.getSnapshot()).toStrictEqual({ kind: 'failed' });
    expect(imap.cache.commits).toBe(commits);
  });

  it('lists folders from one server session and closes it whether the listing succeeds or fails', async () => {
    expect.hasAssertions();
    const imap = createSyntheticImap();
    const listed = vi.spyOn(imap.native, 'imapListFolders').mockResolvedValue({
      folders: [
        { name: 'inbox', attributes: [String.raw`\HasNoChildren`] },
        // A dotless ı makes no ASCII case variant of INBOX.
        { name: 'ınbox', attributes: [] },
        { name: 'Primary', attributes: [String.raw`\Inbox`] },
        {
          name: 'Sent Items',
          attributes: [String.raw`\Sent`, String.raw`\Archive`],
          delimiter: '/',
        },
        { name: '[Gmail]', attributes: [String.raw`\Noselect`] },
      ],
    });
    vi.spyOn(imap.native, 'imapCapabilities').mockResolvedValue({
      capabilities: ['IMAP4rev1', 'uidplus'],
    });
    const inbox = createImapInbox(imap.native);
    await inbox.load();
    expect(ready(inbox.getSnapshot())).toMatchObject({
      status: 'current',
      folders: [
        { name: 'INBOX', roles: ['inbox'], selectable: true },
        { name: 'ınbox', roles: [], selectable: true },
        { name: 'Primary', roles: ['inbox'], selectable: true },
        {
          name: 'Sent Items',
          roles: ['archive', 'sent'],
          selectable: true,
          delimiter: '/',
        },
        { name: '[Gmail]', roles: [], selectable: false },
      ],
      capabilities: { moves: true, idle: false },
    });
    expect(imap.server.sessions.size).toBe(0);

    listed.mockRestore();
    imap.addFolder('Primary', ['inbox']);
    await inbox.load();
    expect(ready(inbox.getSnapshot()).folders).toContainEqual({
      name: 'Primary',
      roles: ['inbox'],
      selectable: true,
      delimiter: '/',
    });

    vi.spyOn(imap.native, 'imapListFolders').mockRejectedValueOnce({
      code: 'offline',
    });
    await inbox.load();
    expect(ready(inbox.getSnapshot()).status).toBe('retry');
    expect(imap.server.sessions.size).toBe(0);
  });

  it('reads folders on demand and opens a body once, from the server and then this device', async () => {
    expect.hasAssertions();
    const imap = createSyntheticImap();
    imap.addFolder('Archive', ['archive']);
    const pixel =
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==';
    const uid = imap.deliver('Archive', {
      subject: 'Report',
      raw: crlf([
        'From: Synthetic Sender <sender@example.invalid>',
        'Subject: Report',
        'MIME-Version: 1.0',
        'Content-Type: multipart/mixed; boundary="outer"',
        '',
        '--outer',
        'Content-Type: multipart/related; boundary="related"',
        '',
        '--related',
        'Content-Type: multipart/alternative; boundary="alt"',
        '',
        '--alt',
        'Content-Type: text/plain; charset=iso-8859-1',
        'Content-Transfer-Encoding: quoted-printable',
        '',
        'Caf=E9 report',
        '--alt',
        'Content-Type: text/html; charset=utf-8',
        'Content-Transfer-Encoding: base64',
        '',
        btoa(
          '<p>Café <img src="cid:chart@example.invalid"> report</p>'.replace(
            'é',
            'Ã©',
          ),
        ),
        '--alt--',
        '--related',
        'Content-Type: image/png',
        'Content-ID: <chart@example.invalid>',
        'Content-Transfer-Encoding: base64',
        '',
        pixel,
        '--related--',
        '--outer',
        'Content-Type: application/pdf; name="report.pdf"',
        'Content-Disposition: attachment; filename="report.pdf"',
        'Content-Transfer-Encoding: base64',
        '',
        'JVBERi0xLjQK',
        '--outer--',
      ]),
    });
    const registration = {
      getSnapshot: () => ({
        busy: false,
        failed: false,
        snapshot: {
          kind: 'connected' as const,
          productAccountId: 'account',
          signInProvider: 'google' as const,
          mailboxes: JSON.stringify([
            {
              id: 'imap-connection',
              address: 'alex@example.invalid',
              provider: 'imap',
              imap: {
                host: 'imap.example.invalid',
                port: 993,
                username: 'alex',
              },
              state: 'connected',
            },
          ]),
        },
      }),
      subscribe: () => () => undefined,
    };
    const mailboxes = createMailboxes(
      syntheticConnections({}, { 'imap-connection': imap.native }),
      registration,
    );
    await mailboxes.load();
    const inbox = imapInbox(mailboxes);
    expect(
      ready(inbox.getSnapshot()).folders.map(({ name }) => name),
    ).toStrictEqual(['INBOX', 'Archive']);
    // The server's hierarchy delimiter lets the Move picker nest folder names.
    expect(ready(inbox.getSnapshot()).folders).toContainEqual({
      name: 'Archive',
      roles: ['archive'],
      selectable: true,
      delimiter: '/',
    });
    expect(inbox.folder('Archive')).toStrictEqual({ kind: 'loading' });
    await inbox.openFolder('Archive');
    const message = firstMessage(inbox.folder('Archive'));
    expect(message).toMatchObject({
      folder: 'Archive',
      uid,
      subject: 'Report',
    });
    const { id } = message;
    // A listed message reads as saved only once its body is on this device, so search never
    // presents it as available offline before it is downloaded.
    await expect(inbox.savedBodies([id])).resolves.toStrictEqual(new Set());

    const release = inbox.retainMessage(id);
    await inbox.readMessage(id);
    await expect(inbox.savedBodies([id, 'unlisted'])).resolves.toStrictEqual(
      new Set([id]),
    );
    const body = readyBody(inbox.messageBody(id));
    // Listing the attachment reads nothing more from the server.
    expect(inbox.messageAttachments(id)).toStrictEqual([
      {
        locator: '0.1',
        name: 'report.pdf',
        mimeType: 'application/pdf',
        size: 9,
        state: { kind: 'available' },
      },
    ]);
    expect(body.presentation.rich?.document).toContain('Café');
    expect(body.presentation.rich?.document).toContain(
      'data:image/png;base64,',
    );
    expect(JSON.stringify(body.presentation.readable)).toContain('Café report');
    release();

    // The body is stored for the listed message; a second open reads only this device.
    imap.server.reads.length = 0;
    const again = inbox.retainMessage(id);
    await inbox.readMessage(id);
    expect(inbox.messageBody(id)?.kind).toBe('ready');
    expect(imap.server.reads).toStrictEqual([]);
    again();

    // A UID read under another UIDVALIDITY is gone, never a different message.
    imap.bodies.clear();
    imap.renumber('Archive');
    const stale = inbox.retainMessage(id);
    await inbox.readMessage(id);
    expect(inbox.messageBody(id)).toStrictEqual({
      kind: 'unavailable',
      reason: 'imap-missing',
    });
    stale();
  });

  it('downloads Thread bodies in reader order before prefetch even when cache misses arrive in reverse', async () => {
    expect.hasAssertions();
    const now = Date.UTC(2026, 9, 20);
    vi.useFakeTimers({ now });
    onTestFinished(() => {
      vi.useRealTimers();
    });
    const imap = createSyntheticImap();
    const root = '<plan@example.invalid>';
    imap.deliver('INBOX', { subject: 'Plan', messageId: root });
    for (const subject of ['Nearer', 'Opened', 'Newest']) {
      imap.deliver('INBOX', { subject, inReplyTo: root });
    }
    const recent = imap.deliver('INBOX', { subject: 'Recent', received: now });
    const headers = Promise.withResolvers<undefined>();
    const { imapHeaders } = imap.native;
    vi.spyOn(imap.native, 'imapHeaders').mockImplementationOnce(
      async (...args) => {
        await headers.promise;
        return imapHeaders(...args);
      },
    );
    const inbox = createImapInbox(imap.native);
    await inbox.load();
    const [, ...messages] = ready(inbox.getSnapshot()).messages;
    // The Mac reader opens the second row, then reads outward, newer first at a tie.
    const order = [1, 0, 2, 3].map((index) => messages[index]!);
    const misses = order.map(() => Promise.withResolvers<unknown>());
    const lookup = vi.spyOn(imap.native, 'openMessageBody');
    for (const miss of misses) {
      lookup.mockReturnValueOnce(miss.promise);
    }
    const reads = order.map(({ id }) => inbox.readMessage(id));
    const [opened, ...others] = misses;
    for (const miss of others.toReversed()) {
      miss.resolve({ document: null });
    }
    // Prefetch is ready to start while the opened message's cache lookup is pending.
    headers.resolve(undefined);
    await vi.runAllTimersAsync();
    opened!.resolve({ document: null });
    await vi.runAllTimersAsync();
    await Promise.all(reads);
    expect(
      imap.server.reads.filter((read) => read.startsWith('message ')),
    ).toStrictEqual([
      ...order.map(({ uid }) => `message INBOX ${uid}`),
      `message INBOX ${recent}`,
    ]);
  });

  it('starts queued downloads in order after a cache hit and a failed lookup', async () => {
    expect.hasAssertions();
    const imap = createSyntheticImap();
    for (const subject of ['Last', 'Next', 'Failed', 'Cached']) {
      imap.deliver('INBOX', { subject });
    }
    const inbox = createImapInbox(imap.native);
    await inbox.load();
    const { messages } = ready(inbox.getSnapshot());
    const first = messages[0]!;
    await inbox.readMessage(first.id);
    imap.server.reads.length = 0;

    const hit = Promise.withResolvers<unknown>();
    const failure = Promise.withResolvers<unknown>();
    vi.spyOn(imap.native, 'openMessageBody')
      .mockReturnValueOnce(hit.promise)
      .mockReturnValueOnce(failure.promise);
    const reads = messages.map(({ id }) => inbox.readMessage(id));
    hit.resolve({ document: imap.bodies.get(first.id) });
    await reads[0];
    failure.reject({ code: 'offline' });
    await Promise.all(reads);
    expect(
      imap.server.reads.filter((read) => read.startsWith('message ')),
    ).toStrictEqual(['message INBOX 2', 'message INBOX 1']);
  });

  it('keeps a body another reader holds when one reader releases twice', async () => {
    expect.hasAssertions();
    const imap = createSyntheticImap();
    imap.deliver('INBOX', { subject: 'Held twice' });
    const inbox = createImapInbox(imap.native);
    await inbox.load();
    const { id } = firstMessage(inbox.folder('INBOX'));
    const first = inbox.retainMessage(id);
    const second = inbox.retainMessage(id);
    await inbox.readMessage(id);
    first();
    first();
    expect(inbox.messageBody(id)?.kind).toBe('ready');
    second();
    expect(inbox.messageBody(id)).toBeUndefined();
  });

  it('keeps body availability unknown for unreadable storage and drops a reply after the Inbox closes', async () => {
    expect.hasAssertions();
    const imap = createSyntheticImap();
    imap.deliver('INBOX', { subject: 'Cached metadata' });
    const inbox = createImapInbox(imap.native);
    await inbox.load();
    const { id } = firstMessage(inbox.folder('INBOX'));
    const lookup = vi.spyOn(imap.native, 'listMessageBodies');
    const logs = vi.spyOn(console, 'error').mockReturnValue(undefined);
    lookup.mockRejectedValueOnce({ code: 'locked' });
    await expect(inbox.savedBodies([id])).resolves.toBeUndefined();
    expect(logs).not.toHaveBeenCalled();

    lookup.mockResolvedValueOnce({ stored: [id], excluded: [id] });
    await expect(inbox.savedBodies([id])).resolves.toStrictEqual(new Set());
    lookup.mockResolvedValueOnce({ stored: [id] });
    await expect(inbox.savedBodies([id])).resolves.toBeUndefined();
    expect(logs).toHaveBeenCalledWith(
      expect.any(String),
      'Saved IMAP bodies could not be listed:',
      'invalid at excluded',
    );

    const requested = Promise.withResolvers<undefined>();
    const answer = Promise.withResolvers<unknown>();
    lookup.mockImplementationOnce(() => {
      requested.resolve(undefined);
      return answer.promise;
    });
    const pending = inbox.savedBodies([id]);
    await requested.promise;
    inbox.forget();
    answer.resolve({ stored: [id], excluded: [] });
    await expect(pending).resolves.toStrictEqual(new Set());
    await expect(inbox.savedBodies([id])).resolves.toStrictEqual(new Set());
    lookup.mockRestore();
    logs.mockRestore();
  });

  it.each([
    {
      code: 'locked',
      state: { kind: 'locked' },
      folder: { kind: 'failed' },
      subject: undefined,
      body: undefined,
      removals: 0,
    },
    {
      code: 'mailbox-revoked',
      state: { kind: 'failed' },
      folder: { kind: 'failed' },
      subject: undefined,
      body: undefined,
      removals: 1,
    },
    {
      code: 'mailbox-invalidated',
      state: { kind: 'ready', status: 'retry' },
      folder: { kind: 'ready', status: 'retry' },
      subject: 'Private archive',
      body: 'ready',
      removals: 0,
    },
    {
      code: 'imap-refused',
      state: { kind: 'ready', status: 'authentication' },
      folder: { kind: 'ready', status: 'authentication' },
      subject: 'Private archive',
      body: 'ready',
      removals: 0,
    },
  ])(
    'propagates $code discovered in another folder and retries after access returns',
    async ({ code, state, folder, subject, body, removals }) => {
      expect.hasAssertions();
      const imap = createSyntheticImap();
      imap.addFolder('Archive');
      imap.deliver('INBOX', { subject: 'Inbox mail' });
      imap.deliver('Archive', { subject: 'Private archive' });
      const removed = vi.fn<() => void>();
      const inbox = createImapInbox(imap.native, { removed });
      await inbox.load();
      await inbox.openFolder('Archive');
      const message = firstMessage(inbox.folder('Archive'));
      const release = inbox.retainMessage(message.id);
      await inbox.readMessage(message.id);
      expect(inbox.messageBody(message.id)?.kind).toBe('ready');
      imap.server.failure = code;
      await inbox.openFolder('Archive');
      expect(inbox.getSnapshot()).toMatchObject(state);
      expect(inbox.folder('Archive')).toMatchObject(folder);
      expect(inbox.message(message.id)?.subject).toBe(subject);
      expect(inbox.messageBody(message.id)?.kind).toBe(body);
      expect(removed).toHaveBeenCalledTimes(removals);
      imap.server.failure = undefined;
      await inbox.load();
      await inbox.openFolder('Archive');
      expect(firstMessage(inbox.folder('Archive')).subject).toBe(
        'Private archive',
      );
      expect(ready(inbox.getSnapshot()).status).toBe('current');
      release();
    },
  );

  it('shows the saved Inbox without opening a server session, until the next load reads it', async () => {
    expect.hasAssertions();
    const imap = createSyntheticImap();
    imap.deliver('INBOX', { subject: 'Saved' });
    let sessions = 0;
    const native = syntheticConnections(
      {},
      {
        'imap-connection': {
          ...imap.native,
          imapOpen: (...open) => {
            sessions += 1;
            return imap.native.imapOpen(...open);
          },
        },
      },
    );
    const registration = {
      getSnapshot: () => ({
        busy: false,
        failed: false,
        snapshot: {
          kind: 'connected' as const,
          productAccountId: 'account',
          signInProvider: 'apple' as const,
          mailboxes: JSON.stringify([
            {
              id: 'imap-connection',
              address: 'alex@example.invalid',
              provider: 'imap',
              imap: {
                host: 'imap.example.invalid',
                port: 993,
                username: 'alex',
              },
              state: 'connected',
            },
          ]),
        },
      }),
      subscribe: () => () => undefined,
    };
    await createMailboxes(native, registration).load();
    imap.deliver('INBOX', { subject: 'Not yet read' });
    const opened = sessions;
    // The process launches again; nothing has synchronized this Inbox yet.
    const mailboxes = createMailboxes(native, registration);
    await mailboxes.showSaved();
    const saved = ready(imapInbox(mailboxes).getSnapshot());
    expect({
      subjects: saved.messages.map(({ subject }) => subject),
      sessions: sessions - opened,
    }).toStrictEqual({ subjects: ['Saved'], sessions: 0 });
    await mailboxes.load();
    expect(
      ready(imapInbox(mailboxes).getSnapshot()).messages.map(
        ({ subject }) => subject,
      ),
    ).toContain('Not yet read');
  });

  it('shows the saved Inbox once a folder read that held the store ends, and opens only free stores together', async () => {
    expect.hasAssertions();
    const imap = createSyntheticImap();
    imap.addFolder('Archive');
    imap.deliver('INBOX', { subject: 'Saved' });
    imap.deliver('Archive', { subject: 'Archived' });
    const held = Promise.withResolvers<undefined>();
    let opening: Promise<unknown> = Promise.resolve();
    const other = createSyntheticImap();
    other.deliver('INBOX', { subject: 'Other' });
    const base = syntheticConnections(
      {},
      {
        'imap-connection': {
          ...imap.native,
          imapOpen: async (...open) => {
            await opening;
            return imap.native.imapOpen(...open);
          },
        },
        'imap-other': other.native,
      },
    );
    const batches: string[][] = [];
    const single: string[] = [];
    const native: typeof base = {
      ...base,
      openMailbox: async (connection) => {
        single.push(connection);
        return base.openMailbox(connection);
      },
      openSavedMailboxes: async (ids) => {
        batches.push([...ids]);
        return base.openSavedMailboxes(ids);
      },
    };
    const registration = {
      getSnapshot: () => ({
        busy: false,
        failed: false,
        snapshot: {
          kind: 'connected' as const,
          productAccountId: 'account',
          signInProvider: 'apple' as const,
          mailboxes: JSON.stringify([
            {
              id: 'imap-connection',
              address: 'alex@example.invalid',
              provider: 'imap',
              imap: {
                host: 'imap.example.invalid',
                port: 993,
                username: 'alex',
              },
              state: 'connected',
            },
            {
              id: 'imap-other',
              address: 'sam@example.invalid',
              provider: 'imap',
              imap: {
                host: 'imap.example.invalid',
                port: 993,
                username: 'sam',
              },
              state: 'connected',
            },
          ]),
        },
      }),
      subscribe: () => () => undefined,
    };
    await createMailboxes(native, registration).load();
    // The process launches again, and Archive is read before anything opens the Inbox.
    const mailboxes = createMailboxes(native, registration);
    opening = held.promise;
    const archive = imapInbox(mailboxes).openFolder('Archive');
    single.length = 0;
    await mailboxes.showSaved();
    expect(imapInbox(mailboxes).getSnapshot().kind).toBe('loading');
    held.resolve(undefined);
    await archive;
    await vi.waitFor(() => {
      expect(
        ready(imapInbox(mailboxes).getSnapshot()).messages.map(
          ({ subject }) => subject,
        ),
      ).toStrictEqual(['Saved']);
    });
    expect({ batches, single }).toStrictEqual({
      batches: [['imap-other']],
      single: ['imap-connection'],
    });
  });

  it('reopens the cache and reads a folder again after another store committed it', async () => {
    expect.hasAssertions();
    const imap = createSyntheticImap();
    imap.addFolder('Archive');
    imap.deliver('Archive', { subject: 'Archived' });
    const first = createImapInbox(imap.native);
    await first.load();
    // Another window's store commits the same connection's cache after this one opened it.
    const second = createImapInbox(imap.native);
    await second.load();
    await first.openFolder('Archive');
    expect(first.folder('Archive')).toMatchObject({
      kind: 'ready',
      status: 'current',
    });
    expect(firstMessage(first.folder('Archive')).subject).toBe('Archived');
  });

  it('keeps a folder refresh failure across an Inbox reload that does not read that folder', async () => {
    expect.hasAssertions();
    const imap = createSyntheticImap();
    imap.addFolder('Archive');
    imap.deliver('Archive', { subject: 'Archived' });
    const inbox = createImapInbox(imap.native);
    await inbox.load();
    await inbox.openFolder('Archive');
    imap.server.failure = 'offline';
    await inbox.openFolder('Archive');
    expect(inbox.folder('Archive')).toMatchObject({ status: 'retry' });
    // The server answers again, but only the Inbox is read; the Archive was not refreshed.
    imap.server.failure = undefined;
    await inbox.load();
    expect(ready(inbox.getSnapshot()).status).toBe('current');
    expect(inbox.folder('Archive')).toMatchObject({
      kind: 'ready',
      status: 'retry',
    });
  });

  it('keeps rows, saved bodies, and views of a folder evicted from the cache until access closes', async () => {
    expect.hasAssertions();
    const imap = createSyntheticImap();
    const names = Array.from({ length: 9 }, (_, index) => `Folder ${index}`);
    for (const name of names) {
      imap.addFolder(name);
      imap.deliver(name, { subject: `In ${name}` });
    }
    imap.deliver('Folder 0', { subject: 'Second in Folder 0' });
    const inbox = createImapInbox(imap.native);
    await inbox.load();
    await inbox.openFolder('Folder 0');
    const folder0 = inbox.folder('Folder 0');
    assert.ok(
      folder0.kind === 'ready',
      `Expected Folder 0 to be ready, got ${folder0.kind}`,
    );
    const [unread, saved] = folder0.messages;
    assert.ok(unread !== undefined, 'Expected first message in Folder 0');
    assert.ok(saved !== undefined, 'Expected second message in Folder 0');
    // Save one body while the folder is still cached.
    const releaseSaved = inbox.retainMessage(saved.id);
    await inbox.readMessage(saved.id);
    releaseSaved();
    // Opening the ninth folder evicts the least recently read one from the cache.
    for (const name of names.slice(1)) {
      await inbox.openFolder(name);
    }
    await expect(inbox.savedBodies([saved.id])).resolves.toStrictEqual(
      new Set([saved.id]),
    );
    expect(inbox.message(unread.id)).toStrictEqual(unread);
    const releaseUnread = inbox.retainMessage(unread.id);
    await inbox.readMessage(unread.id);
    expect(inbox.messageBody(unread.id)?.kind).toBe('ready');
    expect(imap.bodies.has(unread.id)).toBe(false);
    releaseUnread();
    expect(inbox.messageBody(unread.id)).toBeUndefined();

    const shown = inbox.folder('Folder 0');
    // A routine Inbox reload reopens the cache, which no longer lists the evicted folder.
    await inbox.load();
    expect(inbox.folder('Folder 0')).toBe(shown);
    // Password repair renews the native generation of this same connection, not its owner.
    imap.cache.generation = 'generation-2';
    await inbox.load();
    expect(inbox.folder('Folder 0')).toBe(shown);
    // Closing access clears even an evicted view; reopening cannot recover its former rows.
    const opening = vi
      .spyOn(imap.native, 'openMailbox')
      .mockRejectedValue({ code: 'locked' });
    await inbox.load();
    expect(inbox.folder('Folder 0')).toStrictEqual({ kind: 'failed' });
    opening.mockRestore();
    await inbox.load();
    expect(inbox.folder('Folder 0')).toStrictEqual({ kind: 'loading' });
  });

  it('keeps an uncached folder failure and stable snapshots until recovery or retirement', async () => {
    expect.hasAssertions();
    const imap = createSyntheticImap();
    imap.addFolder('Archive');
    const inbox = createImapInbox(imap.native);
    await inbox.load();
    imap.server.failure = 'offline';
    await inbox.openFolder('Archive');
    expect(inbox.folder('Archive')).toStrictEqual({ kind: 'failed' });
    // Reopening the Inbox must preserve a failed first read even without a cached folder.
    imap.server.failure = undefined;
    await inbox.load();
    expect(inbox.folder('Archive')).toStrictEqual({ kind: 'failed' });
    expect(inbox.folder('Archive')).toBe(inbox.folder('Archive'));
    imap.deliver('Archive', { subject: 'Archived' });
    await inbox.openFolder('Archive');
    await inbox.load();
    expect(inbox.folder('Archive')).toBe(inbox.folder('Archive'));
    expect(firstMessage(inbox.folder('Archive')).subject).toBe('Archived');
    expect(inbox.folder('Archive')).toMatchObject({ status: 'current' });
    imap.removeFolder('Archive');
    await inbox.load();
    expect(inbox.folder('Archive')).toStrictEqual({ kind: 'loading' });
  });

  it('keeps the cache of folders a skippable namespace LIST would match until a listing leaves them out', async () => {
    expect.hasAssertions();
    const imap = createSyntheticImap();
    imap.addFolder('Shared');
    imap.addFolder('Shared/Team');
    imap.deliver('Shared', { subject: 'Root' });
    imap.deliver('Shared/Team', { subject: 'Team' });
    const inbox = createImapInbox(imap.native);
    await inbox.load();
    await inbox.openFolder('Shared');
    await inbox.openFolder('Shared/Team');
    const names = () =>
      ready(inbox.getSnapshot()).folders.map(({ name }) => name);
    // The server may have refused the namespace root's LIST, then its subtree's, which a server
    // permitting another letter case may name differently and whose prefix may hold a wildcard.
    const listing = vi.spyOn(imap.native, 'imapListFolders');
    listing.mockResolvedValueOnce({
      folders: [
        { name: 'INBOX', attributes: [], delimiter: '/' },
        { name: 'Shared/Team', attributes: [], delimiter: '/' },
      ],
      skippable: ['Shared'],
    });
    await inbox.load();
    // Only the listing names folders; the unlisted one keeps its cache.
    expect(names()).toStrictEqual(['INBOX', 'Shared/Team']);
    expect(firstMessage(inbox.folder('Shared')).subject).toBe('Root');
    listing.mockResolvedValueOnce({
      folders: [{ name: 'INBOX', attributes: [], delimiter: '/' }],
      skippable: ['SH%/*'],
    });
    await inbox.load();
    expect(names()).toStrictEqual(['INBOX']);
    expect(firstMessage(inbox.folder('Shared/Team')).subject).toBe('Team');
    expect(inbox.folder('Shared')).toStrictEqual({ kind: 'loading' });
    // A listing that names the folder as no longer selectable retires it all the same.
    listing.mockResolvedValueOnce({
      folders: [
        { name: 'INBOX', attributes: [], delimiter: '/' },
        {
          name: 'Shared/Team',
          attributes: [String.raw`\Noselect`],
          delimiter: '/',
        },
      ],
      skippable: ['Shared/*'],
    });
    await inbox.load();
    expect(inbox.folder('Shared/Team')).toStrictEqual({ kind: 'loading' });
  });

  it.each([
    { pattern: 'STRAẞE/*', name: 'Straße/Team', reason: 'a capital sharp s' },
    {
      pattern: 'Shared/i%\u0307/*',
      name: 'Shared/i\u0307/Team',
      reason: 'a combining dot above beside a wildcard',
    },
  ])(
    'keeps the cache of a folder a skippable LIST matches by $reason',
    async ({ pattern, name }) => {
      expect.hasAssertions();
      const imap = createSyntheticImap();
      imap.addFolder(name);
      imap.deliver(name, { subject: 'Shared' });
      const inbox = createImapInbox(imap.native);
      await inbox.load();
      await inbox.openFolder(name);
      vi.spyOn(imap.native, 'imapListFolders').mockResolvedValueOnce({
        folders: [{ name: 'INBOX', attributes: [], delimiter: '/' }],
        skippable: [pattern],
      });
      await inbox.load();
      expect(firstMessage(inbox.folder(name)).subject).toBe('Shared');
    },
  );

  it('withholds a downloaded body when its native cache write rejects with locked', async () => {
    expect.hasAssertions();
    const imap = createSyntheticImap();
    imap.deliver('INBOX', { subject: 'Private body' });
    const commit = vi
      .spyOn(imap.native, 'commitMessageBody')
      .mockRejectedValue({ code: 'locked' });
    const inbox = createImapInbox(imap.native);
    await inbox.load();
    const message = firstMessage(inbox.folder('INBOX'));
    const release = inbox.retainMessage(message.id);
    await inbox.readMessage(message.id);
    expect(inbox.messageBody(message.id)?.kind).not.toBe('ready');
    expect(inbox.getSnapshot()).toMatchObject({ kind: 'locked' });
    commit.mockRestore();
    await inbox.load();
    await inbox.readMessage(message.id);
    expect(inbox.messageBody(message.id)?.kind).toBe('ready');
    release();
  });

  it('keeps saved mail shown when a restore waiting on an unreachable server invalidates its reopen', async () => {
    expect.hasAssertions();
    const imap = createSyntheticImap();
    imap.deliver('INBOX', { subject: 'Saved before the outage' });
    const inbox = createImapInbox(imap.native);
    await inbox.load();
    // A poll's restore renews the native generation, and until its check of the unreachable server
    // times out the connection opens neither verified nor as saved mail only (#2731).
    const opening = vi
      .spyOn(imap.native, 'openMailbox')
      .mockRejectedValue({ code: 'mailbox-invalidated' });
    await inbox.load();
    expect(ready(inbox.getSnapshot())).toMatchObject({
      status: 'retry',
      messages: [
        expect.objectContaining({ subject: 'Saved before the outage' }),
      ],
    });
    // Saying so once keeps work that waits on Inbox changes, such as a Sent lookup, from retrying
    // against the invalidated generation.
    const listener = vi.fn<() => void>();
    inbox.subscribe(listener);
    await inbox.load();
    expect(listener).not.toHaveBeenCalled();
    opening.mockRestore();
    await inbox.load();
    expect(ready(inbox.getSnapshot()).status).toBe('current');
  });

  it('hides a selected cached folder when reopening storage discovers a lock', async () => {
    expect.hasAssertions();
    const imap = createSyntheticImap();
    imap.addFolder('Archive');
    imap.deliver('Archive', { subject: 'Private archive' });
    const inbox = createImapInbox(imap.native);
    await inbox.load();
    await inbox.openFolder('Archive');
    const opening = vi
      .spyOn(imap.native, 'openMailbox')
      .mockRejectedValue({ code: 'locked' });
    await inbox.load();
    expect(inbox.getSnapshot()).toStrictEqual({ kind: 'locked' });
    expect(inbox.folder('Archive')).toStrictEqual({ kind: 'failed' });
    expect(inbox.folder('Archive')).toBe(inbox.folder('Archive'));
    opening.mockRestore();
    await inbox.load();
    await inbox.openFolder('Archive');
    expect(firstMessage(inbox.folder('Archive')).subject).toBe(
      'Private archive',
    );
  });

  it('discards a body read from before a lock even after the same native generation reopens', async () => {
    expect.hasAssertions();
    const imap = createSyntheticImap();
    imap.addFolder('Archive');
    imap.deliver('INBOX', { subject: 'Private body' });
    const inbox = createImapInbox(imap.native);
    await inbox.load();
    const message = firstMessage(inbox.folder('INBOX'));
    const raw = await imap.native.imapMessage(
      { address: 'alex@example.invalid', generation: imap.cache.generation },
      {
        folder: message.folder,
        uidValidity: message.uidValidity,
        uid: message.uid,
      },
    );
    const requested = Promise.withResolvers<undefined>();
    const answer = Promise.withResolvers<unknown>();
    const reading = vi
      .spyOn(imap.native, 'imapMessage')
      .mockImplementationOnce(() => {
        requested.resolve(undefined);
        return answer.promise;
      });
    const release = inbox.retainMessage(message.id);
    const pending = inbox.readMessage(message.id);
    await requested.promise;
    imap.server.failure = 'locked';
    await inbox.openFolder('Archive');
    imap.server.failure = undefined;
    await inbox.load();
    answer.resolve(raw);
    await pending;
    expect(inbox.messageBody(message.id)).toBeUndefined();
    expect(imap.bodies.size).toBe(0);
    reading.mockRestore();
    await inbox.readMessage(message.id);
    expect(inbox.messageBody(message.id)?.kind).toBe('ready');
    release();
  });

  it('keeps known messages only while their UIDVALIDITY holds', () => {
    expect.hasAssertions();
    const read = (uidValidity: number, uids: readonly number[]) => ({
      uidValidity,
      uidNext: Math.max(0, ...uids) + 1,
      reset: false,
      total: uids.length,
      examinedNext: Math.max(0, ...uids) + 1,
      messages: uids.map((uid) => ({
        uid,
        flags: [],
        received: uid * 1000,
        size: 1,
        sender: '',
        address: 'sender@example.invalid',
        subject: `Message ${uid}`,
      })),
      flags: [],
    });
    const first = applyFolderRead('INBOX', undefined, read(7, [1, 2]));
    // An empty sender name shows the address.
    expect(first.messages[0]?.sender).toBe('sender@example.invalid');
    // Without flags for a known UID, it left the folder.
    const next = applyFolderRead('INBOX', first, read(7, [3]));
    expect(next.messages.map(({ uid }) => uid)).toStrictEqual([3]);
    const renumbered = applyFolderRead('INBOX', first, {
      ...read(8, [1]),
      flags: [{ uid: 2, flags: [] }],
    });
    expect(renumbered.messages.map(({ id }) => id)).toStrictEqual([
      '8.1.INBOX',
    ]);
  });
});

/* oxlint-enable vitest/max-expects */
