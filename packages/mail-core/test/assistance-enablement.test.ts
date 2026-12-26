import type { NativeMailAssistance } from '../src/assistance-enablement.ts';

import {
  createMailAssistanceEnablement,
  mailAssistanceEnabled,
  privateCloudEnabled,
} from '../src/assistance-enablement.ts';
import { createRegistration, defaultProfile } from '../src/registration.ts';
import { createRegistrationScenario } from '../src/testing/registration-scenarios.ts';

const account = 'account-synthetic-product-subject';

// A connected synthetic Product Account whose Recovery Key is confirmed, so it can sign out.
async function signedIn(
  scenario?: Awaited<ReturnType<typeof createRegistrationScenario>>,
) {
  const synthetic =
    scenario ?? (await createRegistrationScenario('registration-success'));
  const registration = createRegistration(synthetic.vault);
  await registration.register('google');
  await registration.addMailbox();
  const { snapshot } = registration.getSnapshot();
  const recoveryKey =
    'recoveryKey' in snapshot ? (snapshot.recoveryKey ?? '') : '';
  await registration.confirmRecoveryKey(recoveryKey.slice(-4));
  return { ...synthetic, registration, recoveryKey };
}

// Native storage that confirms every save.
const confirmingSave = () =>
  vi.fn<NativeMailAssistance['setMailAssistance']>(
    (owner, profiles, privateCloud) =>
      Promise.resolve({ owner, profiles, privateCloud }),
  );

describe('mail Assistance Enablement', () => {
  /* oxlint-disable vitest/max-expects -- Each journey proves one enablement lifecycle end to end. */
  it('defaults off per Product Account and Profile, persists, and is removed by sign-out', async () => {
    expect.hasAssertions();
    const session = await signedIn();
    const store = createMailAssistanceEnablement(session.mailAssistance);
    const enabled = (owner = account, profile = defaultProfile) =>
      mailAssistanceEnabled(store.getSnapshot(), owner, profile);
    // Nothing is enabled before this device's enablement is read, nor after it is read.
    expect(enabled()).toBe(false);
    await store.load('first');
    expect(store.getSnapshot()).toStrictEqual({
      owner: account,
      profiles: [],
      privateCloud: [],
    });
    expect(enabled()).toBe(false);

    await store.setEnabled(account, defaultProfile, true);
    expect(enabled()).toBe(true);
    expect(enabled('another-product-account')).toBe(false);
    expect(enabled(account, 'another-profile')).toBe(false);
    // A relaunch reads it back from device storage.
    const relaunched = createMailAssistanceEnablement(session.mailAssistance);
    await relaunched.load('first');
    expect(
      mailAssistanceEnabled(relaunched.getSnapshot(), account, defaultProfile),
    ).toBe(true);

    // Turning it off applies before storage confirms it, so in-flight assistance ends at once.
    const off = store.setEnabled(account, defaultProfile, false);
    expect(enabled()).toBe(false);
    await off;
    await relaunched.setEnabled(account, defaultProfile, true);

    // Sign-out purges it; the same account signing in again starts with assistance off.
    await session.registration.signOut();
    await store.load('signed-out');
    expect(store.getSnapshot()).toStrictEqual({
      owner: null,
      profiles: [],
      privateCloud: [],
    });
    await store.setEnabled(account, defaultProfile, true);
    expect(store.getSnapshot()).toStrictEqual({
      owner: null,
      profiles: [],
      privateCloud: [],
    });
    // This installation signs in again as a new device, which the Recovery Key admits.
    await session.registration.register('google');
    await session.registration.recoverWithRecoveryKey(session.recoveryKey);
    const loading = store.load('again');
    expect(store.getSnapshot()).toBeUndefined();
    await loading;
    expect(store.getSnapshot()).toStrictEqual({
      owner: account,
      profiles: [],
      privateCloud: [],
    });
  });

  it('keeps Private Cloud consent separate, per Profile, behind Mail Assistance, and purged', async () => {
    expect.hasAssertions();
    const session = await signedIn();
    const store = createMailAssistanceEnablement(session.mailAssistance);
    const cloud = (owner = account, profile = defaultProfile) =>
      privateCloudEnabled(store.getSnapshot(), owner, profile);
    await store.load('first');
    // Earlier local consent never permits Private Cloud Compute.
    await store.setEnabled(account, defaultProfile, true);
    expect(cloud()).toBe(false);
    await store.setPrivateCloud(account, defaultProfile, true);
    expect(cloud()).toBe(true);
    expect(cloud('another-product-account')).toBe(false);
    expect(cloud(account, 'work')).toBe(false);
    // A Profile without Mail Assistance Enablement cannot consent, so enabling it later does not
    // turn Private Cloud on.
    await store.setPrivateCloud(account, 'work', true);
    await store.setEnabled(account, 'work', true);
    expect(cloud(account, 'work')).toBe(false);
    const relaunched = createMailAssistanceEnablement(session.mailAssistance);
    await relaunched.load('first');
    expect(
      privateCloudEnabled(relaunched.getSnapshot(), account, defaultProfile),
    ).toBe(true);

    // Turning Mail Assistance off withdraws Private Cloud at once; turning it on again does not
    // bring Private Cloud back.
    const off = store.setEnabled(account, defaultProfile, false);
    expect(cloud()).toBe(false);
    await off;
    await store.setEnabled(account, defaultProfile, true);
    expect(cloud()).toBe(false);
    // Nor does it give another Profile consent.
    expect(store.getSnapshot()?.privateCloud).toStrictEqual([]);

    await store.setPrivateCloud(account, defaultProfile, true);
    await session.registration.signOut();
    await store.load('signed-out');
    await session.registration.register('google');
    await session.registration.recoverWithRecoveryKey(session.recoveryKey);
    await store.load('again');
    expect(store.getSnapshot()).toStrictEqual({
      owner: account,
      profiles: [],
      privateCloud: [],
    });
  });

  it('keeps a failed Private Cloud save off and retries that choice', async () => {
    expect.hasAssertions();
    const owner = account;
    // The first save fails; the retry succeeds.
    const save = confirmingSave().mockRejectedValueOnce(
      Object.assign(new Error('full'), { code: 'full' }),
    );
    const store = createMailAssistanceEnablement({
      mailAssistance: () =>
        Promise.resolve({ owner, profiles: [defaultProfile] }),
      setMailAssistance: save,
    });
    await store.load(owner);
    await store.setPrivateCloud(owner, defaultProfile, true);
    expect(store.getSaveState()).toBe('failed');
    expect(store.getFailedSave()).toStrictEqual({
      owner,
      profile: defaultProfile,
      enabled: true,
      choice: 'privateCloud',
    });
    expect(
      privateCloudEnabled(store.getSnapshot(), owner, defaultProfile),
    ).toBe(false);
    await store.retrySave(owner);
    expect(store.getFailedSave()).toBeUndefined();
    expect(
      privateCloudEnabled(store.getSnapshot(), owner, defaultProfile),
    ).toBe(true);
    expect(save.mock.calls.map((call) => call[2])).toStrictEqual([
      [defaultProfile],
      [defaultProfile],
    ]);
  });

  it('never saves a failed Private Cloud consent with a later choice', async () => {
    expect.hasAssertions();
    const owner = account;
    const save = confirmingSave().mockRejectedValueOnce(
      Object.assign(new Error('full'), { code: 'full' }),
    );
    const store = createMailAssistanceEnablement({
      mailAssistance: () =>
        Promise.resolve({ owner, profiles: [defaultProfile] }),
      setMailAssistance: save,
    });
    await store.load(owner);
    await store.setPrivateCloud(owner, defaultProfile, true);
    await store.setEnabled(owner, 'work', true);
    expect(store.getSnapshot()).toStrictEqual({
      owner,
      profiles: [defaultProfile, 'work'],
      privateCloud: [],
    });
  });

  it.each([
    {
      change: 'local turn-on',
      method: 'setEnabled',
      profile: 'personal',
      enabled: true,
      stored: { profiles: [defaultProfile] },
      profiles: [defaultProfile, 'work'],
    },
    {
      change: 'Private Cloud turn-on',
      method: 'setPrivateCloud',
      profile: defaultProfile,
      enabled: true,
      stored: { profiles: [defaultProfile] },
      profiles: [defaultProfile, 'work'],
    },
    {
      change: 'local withdrawal',
      method: 'setEnabled',
      profile: defaultProfile,
      enabled: false,
      stored: { profiles: [defaultProfile], privateCloud: [defaultProfile] },
      profiles: ['work'],
    },
    {
      change: 'Private Cloud withdrawal',
      method: 'setPrivateCloud',
      profile: defaultProfile,
      enabled: false,
      stored: { profiles: [defaultProfile], privateCloud: [defaultProfile] },
      profiles: [defaultProfile, 'work'],
    },
  ] as const)(
    'applies no part of a failed $change to an already queued save',
    async ({ method, profile, enabled, stored, profiles }) => {
      expect.hasAssertions();
      const owner = account;
      let persisted: unknown = { owner, ...stored };
      const pending = Promise.withResolvers<unknown>();
      const save = vi
        .fn<NativeMailAssistance['setMailAssistance']>(
          (_owner, profiles, privateCloud) => {
            persisted = { owner, profiles, privateCloud };
            return Promise.resolve(persisted);
          },
        )
        .mockReturnValueOnce(pending.promise);
      const native = {
        mailAssistance: () => Promise.resolve(persisted),
        setMailAssistance: save,
      };
      const store = createMailAssistanceEnablement(native);
      await store.load(owner);
      const failing = store[method](owner, profile, enabled);
      const queued = store.setEnabled(owner, 'work', true);
      // A withdrawal applies before its save settles, and a turn-on waits for its save.
      expect(
        privateCloudEnabled(store.getSnapshot(), owner, defaultProfile),
      ).toBe(false);
      pending.reject({ code: 'locked' });
      await failing;
      await queued;
      const relaunched = createMailAssistanceEnablement(native);
      await relaunched.load(owner);
      expect(relaunched.getSnapshot()).toStrictEqual({
        owner,
        profiles,
        privateCloud: [],
      });
    },
  );

  it('retains a completed choice when the next queued turn-on fails', async () => {
    expect.hasAssertions();
    const owner = account;
    const pending = Promise.withResolvers<unknown>();
    const save = confirmingSave()
      .mockReturnValueOnce(pending.promise)
      .mockRejectedValueOnce({ code: 'locked' });
    const store = createMailAssistanceEnablement({
      mailAssistance: () => Promise.resolve({ owner, profiles: [] }),
      setMailAssistance: save,
    });
    await store.load(owner);
    const enabling = store.setEnabled(owner, defaultProfile, true);
    const queued = store.setEnabled(owner, 'work', true);
    pending.resolve({ owner, profiles: [defaultProfile], privateCloud: [] });
    await enabling;
    await queued;
    expect(store.getSnapshot()).toStrictEqual({
      owner,
      profiles: [defaultProfile],
      privateCloud: [],
    });
    await store.retrySave(owner);
    expect(store.getSnapshot()?.profiles).toStrictEqual([
      defaultProfile,
      'work',
    ]);
  });

  it('keeps assistance off for a stale or unreadable read and a removed account', async () => {
    expect.hasAssertions();
    const session = await signedIn();
    const enable = createMailAssistanceEnablement(session.mailAssistance);
    await enable.load('first');
    await enable.setEnabled(account, defaultProfile, true);

    // A read that settles after the registration scope changed is never shown.
    const answers: Array<(value: unknown) => void> = [];
    const delayed: NativeMailAssistance = {
      ...session.mailAssistance,
      mailAssistance: () => {
        // Hold each read across a scope change.
        const answer = Promise.withResolvers<unknown>();
        answers.push(answer.resolve);
        return answer.promise;
      },
    };
    const store = createMailAssistanceEnablement(delayed);
    const stale = store.load('removing');
    const current = store.load('signed-out');
    answers[0]?.({ owner: account, profiles: [defaultProfile] });
    await stale;
    expect(store.getSnapshot()).toBeUndefined();
    await vi.waitFor(() => {
      expect(answers).toHaveLength(2);
    });
    answers[1]?.({ owner: null, profiles: [] });
    await current;
    expect(
      mailAssistanceEnabled(store.getSnapshot(), account, defaultProfile),
    ).toBe(false);

    // Malformed native results and failed reads fail closed.
    for (const reply of [
      Promise.resolve({ owner: account, profiles: 'default' }),
      Promise.reject(Object.assign(new Error('locked'), { code: 'locked' })),
    ]) {
      const failing = createMailAssistanceEnablement({
        ...session.mailAssistance,
        mailAssistance: () => reply,
      });
      await failing.load('first');
      expect(failing.getSnapshot()).toBeUndefined();
    }

    // Deleting the account removes its enablement from this device too.
    await session.registration.deleteProductAccount();
    await enable.load('deleted');
    expect(enable.getSnapshot()).toStrictEqual({
      owner: null,
      profiles: [],
      privateCloud: [],
    });
  });

  it('rejects a read from an earlier admission of the same account', async () => {
    expect.hasAssertions();
    const answers: Array<(value: unknown) => void> = [];
    const store = createMailAssistanceEnablement({
      mailAssistance: () => {
        // Hold reads across sign-out and re-entry.
        const answer = Promise.withResolvers<unknown>();
        answers.push(answer.resolve);
        return answer.promise;
      },
      setMailAssistance: () => Promise.reject(new Error('unused')),
    });
    const first = store.load(account);
    const signedOut = store.load('signed-out');
    const reentered = store.load(account);
    answers[0]?.({ owner: account, profiles: [defaultProfile] });
    await first;
    expect(store.getSnapshot()).toBeUndefined();
    await vi.waitFor(() => {
      expect(answers).toHaveLength(2);
    });
    answers[1]?.({ owner: null, profiles: [] });
    await signedOut;
    await vi.waitFor(() => {
      expect(answers).toHaveLength(3);
    });
    answers[2]?.({ owner: account, profiles: [] });
    await reentered;
    expect(store.getSnapshot()).toStrictEqual({
      owner: account,
      profiles: [],
      privateCloud: [],
    });
  });

  it('turns off immediately behind a pending save and rejects queued account changes', async () => {
    expect.hasAssertions();
    let owner = account;
    const answers: Array<() => void> = [];
    const written: string[] = [];
    const store = createMailAssistanceEnablement({
      mailAssistance: () =>
        Promise.resolve({ owner, profiles: [defaultProfile] }),
      setMailAssistance: (savedOwner, profiles) => {
        written.push(savedOwner);
        // Hold a native save while Off and account changes arrive.
        const answer = Promise.withResolvers<unknown>();
        answers.push(() => answer.resolve({ owner: savedOwner, profiles }));
        return answer.promise;
      },
    });
    await store.load(account);
    const saving = store.setEnabled(account, defaultProfile, true);
    const off = store.setEnabled(account, defaultProfile, false);
    expect(
      mailAssistanceEnabled(store.getSnapshot(), account, defaultProfile),
    ).toBe(false);
    answers[0]?.();
    await saving;
    expect(
      mailAssistanceEnabled(store.getSnapshot(), account, defaultProfile),
    ).toBe(false);
    // Off is saving when the account changes.
    await vi.waitFor(() => {
      expect(written).toHaveLength(2);
    });
    const queued = store.setEnabled(account, defaultProfile, true);
    owner = 'another-account';
    const changed = store.load(owner);
    answers[1]?.();
    await off;
    await queued;
    await changed;
    // A retained control for the earlier account cannot change the replacement account either.
    await store.setEnabled(account, defaultProfile, true);
    expect(written).toStrictEqual([account, account]);
  });

  it('discards failed-save status and retry ownership when the account changes', async () => {
    expect.hasAssertions();
    let owner = account;
    const failures: Array<(failure: unknown) => void> = [];
    const store = createMailAssistanceEnablement({
      mailAssistance: () =>
        Promise.resolve({ owner, profiles: [defaultProfile] }),
      setMailAssistance: () => {
        // Reject a native save after replacement account load begins.
        const answer = Promise.withResolvers<unknown>();
        failures.push(answer.reject);
        return answer.promise;
      },
    });
    await store.load(owner);
    const off = store.setEnabled(owner, defaultProfile, false);
    expect(store.getSaveState()).toBe('saving');
    owner = 'replacement-account';
    const replacement = store.load(owner);
    failures[0]?.({ code: 'locked' });
    await off;
    await replacement;
    expect(store.getSaveState()).toBe('idle');
    await store.retrySave(account);
    expect(store.getSnapshot()).toStrictEqual({
      owner,
      profiles: [defaultProfile],
      privateCloud: [],
    });
    const replacementOff = store.setEnabled(owner, defaultProfile, false);
    failures[1]?.({ code: 'locked' });
    await replacementOff;
    expect(store.getSaveState()).toBe('failed');
    await store.retrySave(account);
    expect(store.getSnapshot()).toStrictEqual({
      owner,
      profiles: [],
      privateCloud: [],
    });
    expect(failures).toHaveLength(2);
  });
});
