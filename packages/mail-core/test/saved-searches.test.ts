import type { RegistrationSnapshot } from '@private-email/mail-core/registration';
import type { NativeSavedSearches } from '@private-email/mail-core/saved-searches';

import { createSavedSearches } from '@private-email/mail-core/saved-searches';

import type { SyntheticProductSync } from '../src/testing/drafts.ts';

import {
  createSyntheticProductSync,
  syntheticSavedSearchSync,
} from '../src/testing/drafts.ts';

const contracts = {
  id: 'search-1',
  name: 'Contracts 2026',
  query: 'from:ana has:attachment contract',
  view: {},
};
const fromMum = {
  id: 'search-2',
  name: 'From Mum',
  query: 'from:mum',
  view: { mailbox: 'gmail', folder: 'Family' },
};

// Native storage as the store reads it: one document for the account that wrote it. With `server`,
// the store also synchronizes through it.
const storage = (server?: SyntheticProductSync) => {
  const state: {
    account: string;
    // `cached` while registration has not verified again, as offline after a relaunch.
    kind: 'connected' | 'cached';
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
  const native: NativeSavedSearches = {
    openSavedSearches: () =>
      state.locked
        ? refuse('locked')
        : Promise.resolve({
            owner: state.account,
            revision: state.revision,
            document: state.owner === state.account ? state.document : null,
          }),
    commitSavedSearches: (owner, expectedRevision, document) => {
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
  const sync =
    server === undefined ? undefined : syntheticSavedSearchSync(server);
  const relaunch = () =>
    createSavedSearches(
      native,
      registration,
      sync === undefined ? undefined : { native: sync },
    );
  return { state, store: relaunch(), relaunch, sync };
};

describe('stored Saved Searches', () => {
  it("keeps each Profile's Saved Searches across a relaunch with their name, query and view", async () => {
    expect.hasAssertions();
    const { store, relaunch } = storage();
    await expect(store.searches('primary')).resolves.toStrictEqual([]);
    await expect(store.save('primary', contracts)).resolves.toBe(true);
    await expect(store.save('primary', fromMum)).resolves.toBe(true);
    await expect(
      store.save('work', { ...contracts, id: 'search-3' }),
    ).resolves.toBe(true);
    const relaunched = relaunch();
    await expect(
      Promise.all([
        relaunched.searches('primary'),
        relaunched.searches('work'),
      ]),
    ).resolves.toStrictEqual([
      [
        { ...contracts, profile: 'primary', pending: true },
        { ...fromMum, profile: 'primary', pending: true },
      ],
      [{ ...contracts, id: 'search-3', profile: 'work', pending: true }],
    ]);
  });

  it('renames a Saved Search in place and removes one, never renaming one back', async () => {
    expect.hasAssertions();
    const { store } = storage();
    await store.save('primary', contracts);
    await store.save('primary', fromMum);
    await expect(store.rename('primary', contracts.id, 'Leases')).resolves.toBe(
      true,
    );
    await expect(store.rename('primary', contracts.id, ' ')).resolves.toBe(
      false,
    );
    await expect(store.remove('primary', fromMum.id)).resolves.toBe(true);
    // A rename asked before another window removed it leaves it removed.
    await expect(store.rename('primary', fromMum.id, 'Mum')).resolves.toBe(
      false,
    );
    await expect(store.searches('primary')).resolves.toStrictEqual([
      { ...contracts, name: 'Leases', profile: 'primary', pending: true },
    ]);
  });

  it("refuses to replace, rename or remove another Profile's Saved Search", async () => {
    expect.hasAssertions();
    const { state, store } = storage();
    await store.save('work', contracts);
    const { commits, document } = state;
    await expect(
      Promise.all([
        store.save('primary', { ...contracts, name: 'Taken' }),
        store.rename('primary', contracts.id, 'Taken'),
        store.remove('primary', contracts.id),
      ]),
    ).resolves.toStrictEqual([false, false, false]);
    expect(state.commits).toBe(commits);
    expect(state.document).toBe(document);
    await expect(store.searches('primary')).resolves.toStrictEqual([]);
  });

  it('never stores a Saved Search with a blank name or query', async () => {
    expect.hasAssertions();
    const error = vi.spyOn(console, 'error');
    const { state, store } = storage();
    await expect(
      store.save('primary', { ...contracts, name: '  ' }),
    ).resolves.toBe(false);
    await expect(
      store.save('primary', { ...contracts, query: '' }),
    ).resolves.toBe(false);
    await expect(store.save('', contracts)).resolves.toBe(false);
    // A view field the model does not know never widens the search to All Inboxes.
    const view = { mailbox: 'gmail', connection: 'gmail' };
    await expect(store.save('primary', { ...contracts, view })).resolves.toBe(
      false,
    );
    expect(state.commits + error.mock.calls.length).toBe(0);
  });

  it('saves and removes without a verified Product Sign-In session, writing nothing for no change', async () => {
    expect.hasAssertions();
    const { state, store, relaunch } = storage();
    state.kind = 'cached';
    await expect(store.save('primary', contracts)).resolves.toBe(true);
    const { commits } = state;
    await expect(store.remove('primary', 'search-9')).resolves.toBe(true);
    expect(state.commits).toBe(commits);
    await expect(relaunch().searches('primary')).resolves.toStrictEqual([
      { ...contracts, profile: 'primary', pending: true },
    ]);
  });

  it('changes nothing and reports a failure when another write moved the revision on', async () => {
    expect.hasAssertions();
    const error = vi.spyOn(console, 'error').mockReturnValue();
    const { state, store } = storage();
    await store.save('primary', contracts);
    const { document } = state;
    state.before = () => {
      state.revision += 1;
    };
    await expect(store.save('primary', fromMum)).resolves.toBe(false);
    expect(state.document).toBe(document);
    expect(error).toHaveBeenCalledWith(
      expect.anything(),
      'Saved Search storage failed:',
      'code conflict',
    );
  });

  it('reads and writes nothing while the device is locked', async () => {
    expect.hasAssertions();
    const error = vi.spyOn(console, 'error');
    const { state, store } = storage();
    state.locked = true;
    await expect(store.save('primary', contracts)).resolves.toBe(false);
    await expect(store.searches('primary')).resolves.toBeUndefined();
    expect(state.commits + error.mock.calls.length).toBe(0);
  });

  it("lists none of another account's Saved Searches and writes nothing into them", async () => {
    expect.hasAssertions();
    vi.spyOn(console, 'error').mockReturnValue();
    const { state, store } = storage();
    await store.save('primary', contracts);
    const { document } = state;
    state.before = () => {
      state.account = 'account-2';
    };
    await expect(store.remove('primary', contracts.id)).resolves.toBe(false);
    expect(state.document).toBe(document);
    await expect(store.searches('primary')).resolves.toStrictEqual([]);
  });

  it('lists nothing from a stored document that does not decode, logging none of its fields', async () => {
    expect.hasAssertions();
    const error = vi.spyOn(console, 'error').mockReturnValue();
    const { state, store } = storage();
    Object.assign(state, {
      owner: state.account,
      revision: 1,
      document:
        '{"searches":[{"id":"search-1","profile":"primary","name":"","query":"x","view":{}}]}',
    });
    await expect(store.searches('primary')).resolves.toBeUndefined();
    await expect(store.save('primary', contracts)).resolves.toBe(false);
    expect(state.commits).toBe(0);
    state.document =
      '{"searches":[{"id":"search-1","profile":"primary","name":"Leases","query":"x","view":{"connection":"gmail"}}]}';
    await expect(store.searches('primary')).resolves.toBeUndefined();
    expect(JSON.stringify(error.mock.calls)).not.toContain('connection');
  });
});

describe('synchronized Saved Searches', () => {
  // Two Trusted Devices of one Product Account sharing Private Sync.
  const devices = () => {
    const server = createSyntheticProductSync();
    return { server, mac: storage(server).store, phone: storage(server).store };
  };
  const synced = (search: typeof contracts | typeof fromMum) => ({
    ...search,
    profile: 'primary',
    pending: false,
  });

  it("carries a Saved Search's addition, rename and removal to another device of its Profile", async () => {
    expect.hasAssertions();
    const { mac, phone } = devices();
    await mac.save('primary', fromMum);
    await mac.synchronize();
    await phone.synchronize();
    await expect(phone.searches('primary')).resolves.toStrictEqual([
      synced(fromMum),
    ]);
    await expect(phone.searches('work')).resolves.toStrictEqual([]);

    await phone.save('primary', { ...fromMum, name: 'Family' });
    await phone.synchronize();
    await mac.synchronize();
    await expect(mac.searches('primary')).resolves.toStrictEqual([
      { ...synced(fromMum), name: 'Family' },
    ]);

    await mac.remove('primary', fromMum.id);
    await mac.synchronize();
    await phone.synchronize();
    await expect(phone.searches('primary')).resolves.toStrictEqual([]);
  });

  it('removes a Saved Search only while it is the version shown, never one another device wrote', async () => {
    expect.hasAssertions();
    const { mac, phone } = devices();
    await mac.save('primary', contracts);
    await mac.synchronize();
    await phone.synchronize();
    const [shown] = (await mac.searches('primary'))!;
    // A Saved Search as `searches` lists it saves as it is.
    await expect(mac.save('primary', shown!)).resolves.toBe(true);
    await phone.save('primary', { ...contracts, name: 'Leases' });
    await phone.synchronize();
    await mac.synchronize();
    await expect(mac.remove('primary', contracts.id, shown)).resolves.toBe(
      false,
    );
    await expect(mac.searches('primary')).resolves.toStrictEqual([
      { ...synced(contracts), name: 'Leases' },
    ]);
    const [current] = (await mac.searches('primary'))!;
    await expect(mac.remove('primary', contracts.id, current)).resolves.toBe(
      true,
    );
    await expect(mac.searches('primary')).resolves.toStrictEqual([]);
  });

  it('keeps an offline save pending and publishes it once Private Sync is back', async () => {
    expect.hasAssertions();
    const { server, mac, phone } = devices();
    server.setReachable(false);
    await expect(mac.save('primary', contracts)).resolves.toBe(true);
    await mac.synchronize();
    await expect(mac.searches('primary')).resolves.toStrictEqual([
      { ...contracts, profile: 'primary', pending: true },
    ]);

    server.setReachable(true);
    await mac.synchronize();
    await phone.synchronize();
    await expect(mac.searches('primary')).resolves.toStrictEqual([
      synced(contracts),
    ]);
    await expect(phone.searches('primary')).resolves.toStrictEqual([
      synced(contracts),
    ]);
  });

  it('keeps both sides of a rename race and an edit made while another device removed it', async () => {
    expect.hasAssertions();
    const { mac, phone } = devices();
    await mac.save('primary', contracts);
    await mac.save('primary', fromMum);
    await mac.synchronize();
    await phone.synchronize();

    await mac.save('primary', { ...contracts, name: 'Leases' });
    await mac.remove('primary', fromMum.id);
    await mac.synchronize();
    await phone.save('primary', { ...contracts, name: 'Rentals' });
    await phone.save('primary', {
      ...fromMum,
      query: 'from:mum has:attachment',
    });
    await phone.synchronize();
    await mac.synchronize();

    const merged = [
      { ...synced(contracts), name: 'Leases' },
      { ...synced(fromMum), query: 'from:mum has:attachment' },
      {
        ...synced(contracts),
        id: 'search-1-conflict-1',
        name: 'Rentals',
        conflict: true,
      },
    ];
    await expect(phone.searches('primary')).resolves.toStrictEqual(merged);
    await expect(mac.searches('primary')).resolves.toStrictEqual(merged);
  });

  it('changes nothing for a record that does not open, was replayed or names a view field it does not know', async () => {
    expect.hasAssertions();
    const { server, mac, phone } = devices();
    const identifier = `profile-saved-search.${contracts.id}`;
    await mac.save('primary', contracts);
    await mac.synchronize();
    const first = String(server.get('account-1', identifier)?.sealed);
    await mac.save('primary', { ...contracts, name: 'Leases' });
    await mac.synchronize();
    await phone.synchronize();
    const current = await phone.searches('primary');

    server.replace('account-1', identifier, first);
    await phone.synchronize();
    await expect(phone.searches('primary')).resolves.toStrictEqual(current);

    // Another device's newer record whose view names a field this model does not know.
    const widened = {
      search: {
        ...contracts,
        profile: 'primary',
        view: { connection: 'gmail' },
      },
      write: 'other-device',
    };
    server.replace(
      'account-1',
      identifier,
      server.seal(
        'account-1',
        identifier,
        JSON.stringify({
          id: contracts.id,
          version: 9,
          search: JSON.stringify(widened),
        }),
      ),
    );
    await phone.synchronize();
    await expect(phone.searches('primary')).resolves.toStrictEqual(current);

    // A record that does not open is never taken for a removal or overwritten.
    server.replace('account-1', identifier, 'damaged');
    await phone.remove('primary', contracts.id);
    await phone.synchronize();
    expect(server.get('account-1', identifier)?.sealed).toBe('damaged');
  });
});
