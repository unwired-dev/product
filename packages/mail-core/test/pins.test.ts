import type { NativePins, NativePinSync } from '@private-email/mail-core/pins';
import type { RegistrationSnapshot } from '@private-email/mail-core/registration';
import type { SyntheticProductSync } from '@private-email/mail-core/testing/drafts';

import { createPins, pinnedThread } from '@private-email/mail-core/pins';
import { createSyntheticProductSync } from '@private-email/mail-core/testing/drafts';
import * as Option from 'effect/Option';
import * as Schema from 'effect/Schema';

const november8 = Date.UTC(2026, 10, 8);

const openRecord = Schema.decodeUnknownOption(
  Schema.fromJsonString(
    Schema.Struct({
      id: Schema.String,
      version: Schema.Finite,
      pins: Schema.String,
    }),
  ),
);

// Product Sync as native code moves Pin records for `owner`: one record per Mailbox Connection
// under an identifier derived from its own.
const remote = (server: SyntheticProductSync): NativePinSync => ({
  pullPins: (owner, known) => {
    const refused = server.reach();
    if (refused !== undefined) {
      return Promise.reject(refused);
    }
    const opened = server
      .list(owner, 'mailbox-pins.')
      .map(({ identifier, sealed, updatedAt }) => {
        const record = Option.getOrUndefined(
          openRecord(server.open(sealed, owner, identifier) ?? ''),
        );
        return record === undefined ||
          identifier !== `mailbox-pins.${record.id}`
          ? { identifier }
          : { identifier, record: { ...record, updatedAt } };
      });
    return Promise.resolve({
      owner,
      records: opened.flatMap(({ record }) =>
        record === undefined ? [] : [record],
      ),
      unreadable: known.filter((id) =>
        opened.some(
          ({ identifier, record }) =>
            identifier === `mailbox-pins.${id}` && record === undefined,
        ),
      ),
    });
  },
  pushPins: async (owner, { id, version, pins, expectedUpdatedAt }) => {
    const refused = server.reach();
    if (refused !== undefined) {
      throw refused;
    }
    const identifier = `mailbox-pins.${id}`;
    return {
      owner,
      ...server.put(owner, identifier, {
        sealed: server.seal(
          owner,
          identifier,
          JSON.stringify({ id, version, pins }),
        ),
        expected: expectedUpdatedAt,
      }),
    };
  },
});

// Native Pin storage as the store sees it: one document for the signed-in account, replaced only
// from the revision read. The clock starts on 8 November. With `server`, the store also
// synchronizes through it as `sync`.
const storage = (server?: SyntheticProductSync) => {
  vi.useFakeTimers({ toFake: ['Date'] });
  vi.setSystemTime(november8);
  onTestFinished(() => {
    vi.useRealTimers();
  });
  const state: {
    account: string;
    // `cached` while registration has not verified again, as offline after a relaunch.
    kind: 'connected' | 'cached' | 'signed-out';
    locked: boolean;
    revision: number;
    owner?: string;
    document?: string;
    commits: number;
    // Runs before the next commit, as another writer would.
    before?: () => void;
  } = {
    account: 'account-1',
    kind: 'connected',
    locked: false,
    revision: 0,
    commits: 0,
  };
  const refuse = (code: string) =>
    Promise.reject(Object.assign(new Error(code), { code }));
  const native: NativePins = {
    openPins: () =>
      state.locked
        ? refuse('locked')
        : Promise.resolve({
            owner: state.account,
            revision: state.revision,
            document: state.owner === state.account ? state.document : null,
          }),
    commitPins: (owner, expectedRevision, document) => {
      state.before?.();
      state.before = undefined;
      if (state.locked) {
        return refuse('locked');
      }
      if (owner !== state.account) {
        return refuse('mailbox-invalidated');
      }
      if (state.revision !== expectedRevision) {
        return refuse('conflict');
      }
      state.commits += 1;
      Object.assign(state, { revision: expectedRevision + 1, owner, document });
      return Promise.resolve({ owner, revision: state.revision });
    },
  };
  // Registration as the store reads it: whichever account is signed in now.
  const registration = {
    getSnapshot: () => ({
      snapshot: {
        kind: state.kind,
        productAccountId: state.account,
        signInProvider: 'google',
        mailboxes: '[]',
      } satisfies RegistrationSnapshot,
      busy: false,
      failed: false,
    }),
  };
  const sync = server === undefined ? undefined : remote(server);
  const relaunch = () =>
    createPins(
      native,
      registration,
      sync === undefined ? undefined : { native: sync },
    );
  return { state, store: relaunch(), relaunch, sync };
};

describe('stored Pins', () => {
  it("keeps each connection's Pins across a relaunch and lists only the connections asked for", async () => {
    expect.hasAssertions();
    const { store, relaunch } = storage();
    await expect(store.pins(['gmail'])).resolves.toStrictEqual([]);
    await expect(store.pin('gmail', 'thread-1')).resolves.toBe(true);
    vi.setSystemTime(november8 + 1000);
    await store.pin('imap', 'message-7');
    const relaunched = relaunch();
    await expect(relaunched.pins(['gmail'])).resolves.toStrictEqual([
      { connection: 'gmail', thread: 'thread-1', pinnedAt: november8 },
    ]);
    await expect(relaunched.pins(['imap', 'gmail'])).resolves.toStrictEqual([
      { connection: 'gmail', thread: 'thread-1', pinnedAt: november8 },
      { connection: 'imap', thread: 'message-7', pinnedAt: november8 + 1000 },
    ]);
    await expect(relaunched.pins([])).resolves.toStrictEqual([]);
  });

  it('unpins a Thread in one connection and leaves the same identity pinned in another', async () => {
    expect.hasAssertions();
    const { store } = storage();
    await store.pin('gmail', 'thread-1');
    await store.pin('outlook', 'thread-1');
    await expect(store.unpin('gmail', 'thread-1')).resolves.toBe(true);
    await expect(store.pins(['gmail', 'outlook'])).resolves.toStrictEqual([
      { connection: 'outlook', thread: 'thread-1', pinnedAt: november8 },
    ]);
  });

  it('keeps the first date of a Thread pinned again', async () => {
    expect.hasAssertions();
    const { state, store } = storage();
    await store.pin('gmail', 'thread-1');
    const { commits } = state;
    vi.setSystemTime(november8 + 1000);
    await expect(store.pin('gmail', 'thread-1')).resolves.toBe(true);
    // Unpinning a Thread that is not pinned writes nothing either.
    await expect(store.unpin('gmail', 'thread-2')).resolves.toBe(true);
    expect(state.commits).toBe(commits);
    await expect(store.pins(['gmail'])).resolves.toStrictEqual([
      { connection: 'gmail', thread: 'thread-1', pinnedAt: november8 },
    ]);
  });

  it('never stores a Pin without a connection or Thread', async () => {
    expect.hasAssertions();
    const error = vi.spyOn(console, 'error');
    const { state, store } = storage();
    await expect(store.pin('', 'thread-1')).resolves.toBe(false);
    await expect(store.pin('gmail', '')).resolves.toBe(false);
    await expect(store.unpin('', 'thread-1')).resolves.toBe(false);
    expect(state.commits + error.mock.calls.length).toBe(0);
  });

  it('pins and unpins without a verified Product Sign-In session', async () => {
    expect.hasAssertions();
    const { state, store, relaunch } = storage();
    state.kind = 'cached';
    await expect(store.pin('gmail', 'thread-1')).resolves.toBe(true);
    await expect(store.pin('gmail', 'thread-2')).resolves.toBe(true);
    await expect(store.unpin('gmail', 'thread-1')).resolves.toBe(true);
    await expect(relaunch().pins(['gmail'])).resolves.toStrictEqual([
      { connection: 'gmail', thread: 'thread-2', pinnedAt: november8 },
    ]);
  });

  it('changes nothing when another write moved the revision on', async () => {
    expect.hasAssertions();
    const error = vi.spyOn(console, 'error').mockReturnValue();
    const { state, store } = storage();
    await store.pin('gmail', 'thread-1');
    const { document } = state;
    state.before = () => {
      state.revision += 1;
    };
    await expect(store.pin('gmail', 'thread-2')).resolves.toBe(false);
    expect(state.document).toBe(document);
    expect(error).toHaveBeenCalledWith(
      expect.anything(),
      'Pin storage failed:',
      'code conflict',
    );
  });

  it('reads and writes nothing while the device is locked', async () => {
    expect.hasAssertions();
    const error = vi.spyOn(console, 'error');
    const { state, store } = storage();
    state.locked = true;
    await expect(store.pin('gmail', 'thread-1')).resolves.toBe(false);
    await expect(store.pins(['gmail'])).resolves.toBeUndefined();
    expect(state.commits + error.mock.calls.length).toBe(0);
  });

  it("lists none of another account's Pins and writes nothing into them", async () => {
    expect.hasAssertions();
    vi.spyOn(console, 'error').mockReturnValue();
    const { state, store } = storage();
    await store.pin('gmail', 'thread-1');
    const { document } = state;
    state.before = () => {
      state.account = 'account-2';
    };
    await expect(store.unpin('gmail', 'thread-1')).resolves.toBe(false);
    expect(state.document).toBe(document);
    await expect(store.pins(['gmail'])).resolves.toStrictEqual([]);
  });

  it('stops a selection once another account signs in while it changes (#3527)', async () => {
    expect.hasAssertions();
    const error = vi.spyOn(console, 'error').mockReturnValue();
    const { state, store } = storage();
    // The second account signs in as the first Thread's Pin is written.
    state.before = () => {
      state.account = 'account-2';
    };
    const threads = [
      { connection: 'gmail', thread: 'thread-1' },
      { connection: 'gmail', thread: 'thread-2' },
      { connection: 'gmail', thread: 'thread-3' },
    ];
    await expect(store.changeEach(threads, false)).resolves.toBeUndefined();
    // Nothing is written, and the switch is logged once, not once per Thread.
    expect([state.commits, error.mock.calls.length]).toStrictEqual([0, 1]);
    await expect(store.pins(['gmail'])).resolves.toStrictEqual([]);
  });

  it('writes nothing of a selection started with no account signed in, also once one signs in (#3527)', async () => {
    expect.hasAssertions();
    const { state, store } = storage();
    state.kind = 'signed-out';
    // The account signs in as the first Thread's refusal is logged.
    vi.spyOn(console, 'error').mockImplementation(() => {
      state.kind = 'connected';
    });
    const threads = [
      { connection: 'gmail', thread: 'thread-1' },
      { connection: 'gmail', thread: 'thread-2' },
    ];
    await expect(store.changeEach(threads, false)).resolves.toBeUndefined();
    expect(state.commits).toBe(0);
  });

  it("starts a selection's change once the one before it is written, counting the Threads it changes (#3565)", async () => {
    expect.hasAssertions();
    const stored = storage();
    const { store } = stored;
    const threads = [
      { connection: 'gmail', thread: 'thread-1' },
      { connection: 'gmail', thread: 'thread-2' },
    ];
    await store.changeEach(threads, false);
    // Pin starts as Unpin writes the first Thread, and pins both again after it.
    const { state } = stored;
    let pinning: Promise<unknown> = Promise.resolve();
    state.before = () => {
      pinning = store.changeEach(threads, false);
    };
    await expect(store.changeEach(threads, true)).resolves.toStrictEqual({
      refused: [],
      asked: 2,
    });
    await expect(pinning).resolves.toStrictEqual({ refused: [], asked: 2 });
    await expect(store.pins(['gmail'])).resolves.toHaveLength(2);
  });

  it('counts no refusal for a Thread already as asked whose read failed (#3565)', async () => {
    expect.hasAssertions();
    const { state, store } = storage();
    await store.pin('gmail', 'thread-1');
    // Storage is locked for the first Thread's read alone.
    let locked = true;
    Object.defineProperty(state, 'locked', {
      get: () => {
        const was = locked;
        locked = false;
        return was;
      },
    });
    const threads = [
      { connection: 'gmail', thread: 'thread-1' },
      { connection: 'gmail', thread: 'thread-2' },
    ];
    const listener = vi.fn<() => void>();
    store.subscribe(listener);
    await expect(store.changeEach(threads, false)).resolves.toStrictEqual({
      refused: [],
      asked: 1,
    });
    // Hosts read again for the second Thread's Pin and for the first Thread found pinned.
    expect(listener).toHaveBeenCalledTimes(2);
  });

  it('stops a selection once another account signs in while its refusals are read again (#3565)', async () => {
    expect.hasAssertions();
    const { state, store } = storage();
    await store.pin('gmail', 'thread-1');
    // Storage is locked for the Thread's read, and another account signs in as it is read again.
    const reads = (function* locks() {
      yield true;
      state.account = 'account-2';
      yield false;
    })();
    Object.defineProperty(state, 'locked', {
      get: () => reads.next().value,
    });
    await expect(
      store.changeEach([{ connection: 'gmail', thread: 'thread-1' }], false),
    ).resolves.toBeUndefined();
  });

  it('lists nothing from a stored document that does not decode', async () => {
    expect.hasAssertions();
    vi.spyOn(console, 'error').mockReturnValue();
    const { state, store } = storage();
    Object.assign(state, {
      owner: state.account,
      revision: 1,
      document: '{"pins":[{"connection":"gmail"}]}',
    });
    await expect(store.pins(['gmail'])).resolves.toBeUndefined();
    await expect(store.pin('gmail', 'thread-1')).resolves.toBe(false);
    expect(state.commits).toBe(0);
    state.document =
      '{"pins":[{"connection":"gmail","thread":"","pinnedAt":0}]}';
    await expect(store.pins(['gmail'])).resolves.toBeUndefined();
  });

  it('pins a message as its provider conversation, or as itself without one, and tells hosts of each stored change', async () => {
    expect.hasAssertions();
    vi.spyOn(console, 'error').mockReturnValue();
    const { state, store } = storage();
    // An IMAP message has no conversation; an empty one is none either.
    expect(
      [
        { id: 'reply', threadId: 'thread-1' },
        { id: 'INBOX:7:42' },
        { id: 'graph-1', threadId: '' },
      ].map(pinnedThread),
    ).toStrictEqual(['thread-1', 'INBOX:7:42', 'graph-1']);
    let changes = 0;
    const unsubscribe = store.subscribe(() => {
      changes += 1;
    });
    await store.pin('imap', 'INBOX:7:42');
    expect(changes).toBe(1);
    // Pinning again stores nothing but still tells hosts, so one whose read failed reads again; a
    // refused write tells nothing.
    await store.pin('imap', 'INBOX:7:42');
    state.locked = true;
    await expect(store.unpin('imap', 'INBOX:7:42')).resolves.toBe(false);
    expect(changes).toBe(2);
    state.locked = false;
    unsubscribe();
    await store.unpin('imap', 'INBOX:7:42');
    expect(changes).toBe(2);
  });
});

describe('synchronized Pins', () => {
  // Two Trusted Devices of one Product Account sharing Product Sync.
  const devices = () => {
    const server = createSyntheticProductSync();
    return { server, mac: storage(server), phone: storage(server) };
  };

  it('carries a Pin and its Unpin to another device in the same connection only', async () => {
    expect.hasAssertions();
    const { server, mac, phone } = devices();
    await mac.store.pin('gmail', 'thread-1');
    await mac.store.synchronize();
    let told = 0;
    phone.store.subscribe(() => {
      told += 1;
    });
    await phone.store.synchronize();
    expect(told).toBe(1);
    await expect(phone.store.pins(['gmail', 'outlook'])).resolves.toStrictEqual(
      [{ connection: 'gmail', thread: 'thread-1', pinnedAt: november8 }],
    );
    // Convex names the record by its connection alone, never by a Thread.
    expect(server.identifiers('account-1')).toStrictEqual([
      'mailbox-pins.gmail',
    ]);

    vi.setSystemTime(november8 + 1000);
    await phone.store.pin('gmail', 'thread-2');
    await phone.store.unpin('gmail', 'thread-1');
    await phone.store.synchronize();
    await mac.store.synchronize();
    await expect(mac.store.pins(['gmail'])).resolves.toStrictEqual([
      { connection: 'gmail', thread: 'thread-2', pinnedAt: november8 + 1000 },
    ]);
  });

  it('keeps offline changes on the device and publishes them once Product Sync is back', async () => {
    expect.hasAssertions();
    vi.spyOn(console, 'error').mockReturnValue();
    const { server, mac, phone } = devices();
    server.setReachable(false);
    await expect(mac.store.pin('imap', 'INBOX:7:42')).resolves.toBe(true);
    await mac.store.synchronize();
    await expect(mac.store.pins(['imap'])).resolves.toHaveLength(1);
    expect(server.identifiers('account-1')).toStrictEqual([]);

    server.setReachable(true);
    await mac.store.synchronize();
    await phone.store.synchronize();
    await expect(phone.store.pins(['imap'])).resolves.toStrictEqual([
      { connection: 'imap', thread: 'INBOX:7:42', pinnedAt: november8 },
    ]);
  });

  it.each([
    ['the Mac', 'the phone', ['mac', 'phone', 'mac']],
    ['the phone', 'the Mac', ['phone', 'mac', 'phone']],
  ] as const)(
    'converges on the later change of each Thread when %s synchronizes before %s',
    async (_first, _second, order) => {
      expect.hasAssertions();
      const { server, mac, phone } = devices();
      await mac.store.pin('gmail', 'thread-1');
      await mac.store.synchronize();
      await phone.store.synchronize();

      server.setReachable(false);
      vi.setSystemTime(november8 + 10);
      await phone.store.unpin('gmail', 'thread-1');
      vi.setSystemTime(november8 + 20);
      await mac.store.unpin('gmail', 'thread-1');
      await mac.store.pin('gmail', 'thread-2');
      vi.setSystemTime(november8 + 30);
      await mac.store.pin('gmail', 'thread-1');
      vi.setSystemTime(november8 + 40);
      await phone.store.pin('gmail', 'thread-2');
      vi.setSystemTime(november8 + 50);
      await phone.store.unpin('gmail', 'thread-2');

      server.setReachable(true);
      const named = { mac, phone };
      for (const device of order) {
        await named[device].store.synchronize();
      }
      const converged = [
        { connection: 'gmail', thread: 'thread-1', pinnedAt: november8 + 30 },
      ];
      await expect(mac.store.pins(['gmail'])).resolves.toStrictEqual(converged);
      await expect(phone.store.pins(['gmail'])).resolves.toStrictEqual(
        converged,
      );
    },
  );

  it.each([
    ['the Mac', ['mac', 'phone', 'mac']],
    ['the phone', ['phone', 'mac', 'phone']],
  ] as const)(
    'keeps an Unpin made at the same instant as a Pin on every device when %s synchronizes first',
    async (_first, order) => {
      expect.hasAssertions();
      const { mac, phone } = devices();
      await mac.store.pin('gmail', 'thread-1');
      await mac.store.synchronize();
      await phone.store.synchronize();
      vi.setSystemTime(november8 + 3);
      await mac.store.unpin('gmail', 'thread-1');
      vi.setSystemTime(november8 + 5);
      await mac.store.pin('gmail', 'thread-1');
      await phone.store.unpin('gmail', 'thread-1');
      const named = { mac, phone };
      for (const device of order) {
        await named[device].store.synchronize();
      }
      await expect(mac.store.pins(['gmail'])).resolves.toStrictEqual([]);
      await expect(phone.store.pins(['gmail'])).resolves.toStrictEqual([]);
    },
  );

  it('carries an IMAP Pin that followed its message to another UID, with its date', async () => {
    expect.hasAssertions();
    const { mac, phone } = devices();
    await mac.store.pin('imap', 'INBOX:7:42');
    await mac.store.synchronize();
    await phone.store.synchronize();
    vi.setSystemTime(november8 + 1000);
    await expect(
      mac.store.move('imap', 'INBOX:7:42', 'Archive:3:9'),
    ).resolves.toBe(true);
    await mac.store.synchronize();
    await phone.store.synchronize();
    await expect(phone.store.pins(['imap'])).resolves.toStrictEqual([
      { connection: 'imap', thread: 'Archive:3:9', pinnedAt: november8 },
    ]);
    // A move that reported no new UID removes the Pin on every device.
    await phone.store.move('imap', 'Archive:3:9', undefined);
    await phone.store.synchronize();
    await mac.store.synchronize();
    await expect(mac.store.pins(['imap'])).resolves.toStrictEqual([]);
  });

  it('writes again from the newer record when another device wrote meanwhile', async () => {
    expect.hasAssertions();
    const { mac, phone } = devices();
    await mac.store.pin('gmail', 'thread-1');
    await mac.store.synchronize();
    await phone.store.synchronize();
    // The Mac writes the record between the phone's read and its write.
    const pull = phone.sync!.pullPins;
    vi.spyOn(phone.sync!, 'pullPins').mockImplementationOnce(
      async (owner, known) => {
        const stale = await pull(owner, known);
        await mac.store.pin('gmail', 'thread-2');
        await mac.store.synchronize();
        return stale;
      },
    );
    const push = vi.spyOn(phone.sync!, 'pushPins');
    vi.setSystemTime(november8 + 1000);
    await phone.store.pin('gmail', 'thread-3');
    await phone.store.synchronize();
    await expect(
      Promise.all(push.mock.results.map(({ value }) => value)),
    ).resolves.toMatchObject([{ committed: false }, { committed: true }]);
    await mac.store.synchronize();
    for (const device of [mac, phone]) {
      const pins = await device.store.pins(['gmail']);
      expect(new Set(pins?.map(({ thread }) => thread))).toStrictEqual(
        new Set(['thread-1', 'thread-2', 'thread-3']),
      );
    }
  });

  it('changes nothing for a record that does not open or names another connection, and keeps it', async () => {
    expect.hasAssertions();
    const { server, mac, phone } = devices();
    await mac.store.pin('gmail', 'thread-1');
    await mac.store.pin('outlook', 'conversation-1');
    await mac.store.synchronize();
    await phone.store.synchronize();

    // The gmail record served under the outlook connection's identifier.
    const gmail = String(server.get('account-1', 'mailbox-pins.gmail')?.sealed);
    server.replace('account-1', 'mailbox-pins.outlook', gmail);
    // A record that opens but names another connection.
    server.replace(
      'account-1',
      'mailbox-pins.gmail',
      server.seal(
        'account-1',
        'mailbox-pins.gmail',
        JSON.stringify({
          id: 'gmail',
          version: 9,
          pins: JSON.stringify({
            connection: 'outlook',
            changes: [{ thread: 'thread-1', pinned: false, at: november8 + 5 }],
          }),
        }),
      ),
    );
    const replaced = server.get('account-1', 'mailbox-pins.gmail')?.sealed;
    vi.setSystemTime(november8 + 1000);
    await phone.store.pin('outlook', 'conversation-2');
    await phone.store.synchronize();
    await expect(phone.store.pins(['gmail', 'outlook'])).resolves.toStrictEqual(
      [
        { connection: 'gmail', thread: 'thread-1', pinnedAt: november8 },
        {
          connection: 'outlook',
          thread: 'conversation-1',
          pinnedAt: november8,
        },
        {
          connection: 'outlook',
          thread: 'conversation-2',
          pinnedAt: november8 + 1000,
        },
      ],
    );
    expect(server.get('account-1', 'mailbox-pins.outlook')?.sealed).toBe(gmail);
    expect(server.get('account-1', 'mailbox-pins.gmail')?.sealed).toBe(
      replaced,
    );
  });
});
