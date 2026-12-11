import type { RegistrationSnapshot } from '@private-email/mail-core/registration';
import type { NativeSavedSearches } from '@private-email/mail-core/saved-searches';

import { createSavedSearches } from '@private-email/mail-core/saved-searches';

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

// Native storage as the store reads it: one document for the account that wrote it.
const storage = () => {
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
  const relaunch = () => createSavedSearches(native, registration);
  return { state, store: relaunch(), relaunch };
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
        { ...contracts, profile: 'primary' },
        { ...fromMum, profile: 'primary' },
      ],
      [{ ...contracts, id: 'search-3', profile: 'work' }],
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
      { ...contracts, name: 'Leases', profile: 'primary' },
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
      { ...contracts, profile: 'primary' },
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
