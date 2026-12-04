import type { NativeRegistrationVault } from '@private-email/mail-core/registration-flow';

import * as Schema from 'effect/Schema';
import * as Struct from 'effect/Struct';

import type { RegistrationFlow } from './registration-flow-fixture.ts';

import { readingProfile } from '../src/mailboxes.ts';
import {
  createRegistration,
  defaultProfile,
  mailboxesOf,
  profilesOf,
  RegistrationSnapshotSchema,
  unavailableProfile,
} from '../src/registration.ts';
import { SemanticDocumentSchema } from '../src/semantic-document.ts';
import {
  createSyntheticVault,
  mailboxRecord,
  storeDescriptor,
  storeProfile,
  storedProfiles,
} from '../src/testing/registration-vault.ts';
import {
  productSubject as trustedSubject,
  setup as trustedDevices,
} from './device-trust-fixture.ts';
import { account, setup } from './product-sync-fixture.ts';
import { createRegistrationFlow } from './registration-flow-fixture.ts';

type BackendCall = Parameters<NativeRegistrationVault['call']>[0];
const ReplySchema = Schema.Struct({
  status: Schema.Finite,
  body: Schema.String,
});

// A connected account with Product Sync and one Gmail connection.
const connected = async () => {
  const context = setup();
  await context.flow.signIn('google');
  await context.flow.addMailbox('gmail', false);
  return context;
};
const decode = Schema.decodeUnknownSync(RegistrationSnapshotSchema);
const listed = (snapshot: unknown) => profilesOf(decode(snapshot));
const profileNamed = (snapshot: unknown, name: string) => {
  const found = listed(snapshot).find((profile) => profile.name === name);
  if (found === undefined) {
    throw new Error(`No Profile named ${name}`);
  }
  return found;
};
// This device as a publication whose outcome it never recorded left it: the Profile still pending.
const forgetPublication = (
  device: ReturnType<typeof setup>['device'],
  id: string,
) => {
  const saved = device.record;
  if (saved?.profiles === undefined || saved.profiles === 'unreadable') {
    throw new Error('No Profile state');
  }
  saved.profiles = { ...saved.profiles, profiles: [{ id, pending: 'Work' }] };
};
// The only connection ownership stored for the account.
const ownershipOf = (sync: ReturnType<typeof setup>['sync']) => {
  const ownership = storedProfiles(sync, account).find(
    ({ kind }) => kind === 'mailbox',
  );
  if (ownership?.kind !== 'mailbox') {
    throw new Error('No ownership');
  }
  return ownership;
};
// The only Spam and Trash folder choice stored for the account.
const choiceOf = (sync: ReturnType<typeof setup>['sync']) => {
  const choice = storedProfiles(sync, account).find(
    ({ kind }) => kind === 'folders',
  );
  if (choice?.kind !== 'folders') {
    throw new Error('No folder choice');
  }
  return choice;
};
// Every stored record of one kind as ciphertext this device can no longer open.
const forgetKeys = (
  sync: ReturnType<typeof setup>['sync'],
  kind: 'notifications' | 'folders' | 'display' | 'sending' | 'signature',
) => {
  for (const [ciphertext, { record }] of sync.sealedProfiles) {
    if (record.kind === kind) {
      sync.sealedProfiles.delete(ciphertext);
    }
  }
};
// A saved policy from before notification records retained their opaque identifier.
const forgetPolicyIdentifiers = (
  device: ReturnType<typeof setup>['device'],
) => {
  const saved = device.record;
  if (saved?.profiles === undefined || saved.profiles === 'unreadable') {
    throw new Error('No Profile state');
  }
  saved.profiles = {
    ...saved.profiles,
    notifications: saved.profiles.notifications?.map((policy) =>
      Struct.omit(policy, ['identifier']),
    ),
  };
};
// Profile state from before this device read any signature record.
const forgetSignatures = (device: ReturnType<typeof setup>['device']) => {
  const saved = device.record;
  if (saved?.profiles === undefined || saved.profiles === 'unreadable') {
    throw new Error('No Profile state');
  }
  saved.profiles = Struct.omit(saved.profiles, [
    'signatures',
    'unreadableSignatures',
  ]);
};
// The only notification policy stored for the account.
const policyOf = (sync: ReturnType<typeof setup>['sync']) => {
  const policy = storedProfiles(sync, account).find(
    ({ kind }) => kind === 'notifications',
  );
  if (policy?.kind !== 'notifications') {
    throw new Error('No notification policy');
  }
  return policy;
};
// Another device's Profile whose ciphertext this device cannot open.
const unreadableProfile = (sync: ReturnType<typeof setup>['sync']) => {
  storeProfile(sync, account, {
    kind: 'profile',
    id: 'unrelated',
    name: 'Other',
    version: 1,
  });
  const unreadable = [...sync.sealedProfiles.entries()].find(
    ([, { record }]) => record.kind === 'profile' && record.id === 'unrelated',
  );
  if (unreadable === undefined) {
    throw new Error('No unrelated Profile record');
  }
  sync.sealedProfiles.delete(unreadable[0]);
  return unreadable[1].identifier;
};
const owners = (snapshot: unknown) =>
  mailboxesOf(decode(snapshot)).map(({ profile }) => profile);
// Each listed connection's address, Profile and display Color, in the order the snapshot lists them.
const arrangement = (snapshot: unknown) =>
  mailboxesOf(decode(snapshot)).map(({ address, profile, color }) =>
    color === undefined ? [address, profile] : [address, profile, color],
  );
// The only stored display record holding this Color key.
const displayColored = (
  sync: ReturnType<typeof setup>['sync'],
  color: string,
) => {
  const display = storedProfiles(sync, account).find(
    (item) => item.kind === 'display' && item.color === color,
  );
  if (display?.kind !== 'display') {
    throw new Error('No display record');
  }
  return display;
};
// The addresses the snapshot marks as their Mail Profile's Default Sending Identity.
const sendingDefaults = (snapshot: unknown) =>
  mailboxesOf(decode(snapshot)).flatMap(({ address, sendingDefault }) =>
    sendingDefault === true ? [address] : [],
  );
// The stored Default Sending Identity record of one Mail Profile.
const sendingOf = (sync: ReturnType<typeof setup>['sync'], profile: string) => {
  const sending = storedProfiles(sync, account).find(
    (item) => item.kind === 'sending' && item.profile === profile,
  );
  if (sending?.kind !== 'sending') {
    throw new Error('No Default Sending Identity');
  }
  return sending;
};
// Each listed connection's address and signature text.
const signatures = (snapshot: unknown) =>
  mailboxesOf(decode(snapshot)).map(
    ({ address, signature, signatureUnreadable }) => [
      address,
      signatureUnreadable === true
        ? 'unreadable'
        : signature?.map(({ spans }) => spans.map(({ text }) => text).join('')),
    ],
  );
// The stored signature record of one connection.
const signatureOf = (
  sync: ReturnType<typeof setup>['sync'],
  address: string,
) => {
  const signature = storedProfiles(sync, account).find(
    (item) => item.kind === 'signature' && item.address === address,
  );
  if (signature?.kind !== 'signature') {
    throw new Error('No signature');
  }
  return signature;
};
const document = Schema.decodeUnknownSync(SemanticDocumentSchema);
// A signature with one paragraph per line.
const signed = (...lines: readonly string[]) =>
  document(lines.map((text) => ({ kind: 'paragraph', spans: [{ text }] })));

// A native request whose caller loses the reply before Convex receives the first publication.
const delayPublication = (vault: NativeRegistrationVault) => {
  let delayed: BackendCall | undefined = undefined;
  const flow = createRegistrationFlow({
    ...vault,
    call: (request) => {
      if (request.path === 'productSync:putEncryptedPayloadsAtomically') {
        delayed = request;
        return Promise.reject(new Error('Synthetic unanswered publication'));
      }
      return vault.call(request);
    },
  });
  const publish = () => {
    if (delayed === undefined) {
      throw new Error('No delayed Profile publication');
    }
    return vault.call(delayed);
  };
  return { flow, publish };
};

// A native request whose Profile writes are answered with this write's ciphertext under a key epoch
// the account never had, as an altered reply would carry it.
const alterProfileReplies = (vault: NativeRegistrationVault) =>
  createRegistrationFlow({
    ...vault,
    call: async (request) => {
      const reply = await vault.call(request);
      if (request.path !== 'productSync:putEncryptedPayloadsAtomically') {
        return reply;
      }
      const altered = Schema.decodeUnknownSync(ReplySchema)(reply);
      return {
        ...altered,
        body: altered.body.replace('"keyVersion":1', '"keyVersion":99'),
      };
    },
  });

// A backend reply that proves only the Profile fence, duplicated to hide missing ownership.
const repeatProfileFenceReply = (vault: NativeRegistrationVault) => {
  const payloads = Schema.Array(Schema.Unknown);
  const resultSchema = Schema.fromJsonString(
    Schema.Struct({
      status: Schema.Literal('success'),
      value: Schema.Struct({
        committed: Schema.Boolean,
        payloads,
      }),
    }),
  );
  return createRegistrationFlow({
    ...vault,
    call: async (request) => {
      if (request.path !== 'productSync:putEncryptedPayloadsAtomically') {
        return vault.call(request);
      }
      // The server stores only the Profile fence, then repeats its authentic record as proof
      // for both writes. No ownership was stored.
      const writes = Schema.decodeUnknownSync(payloads)(request.args.writes);
      const reply = Schema.decodeUnknownSync(ReplySchema)(
        await vault.call({
          ...request,
          args: { ...request.args, writes: writes.slice(1) },
        }),
      );
      const result = Schema.decodeSync(resultSchema)(reply.body);
      return {
        ...reply,
        body: JSON.stringify({
          ...result,
          value: {
            ...result.value,
            payloads: [...result.value.payloads, ...result.value.payloads],
          },
        }),
      };
    },
  });
};

// A process whose ownership listing fails after the definitions listing succeeded.
const failOwnershipListing = (vault: NativeRegistrationVault) =>
  createRegistrationFlow({
    ...vault,
    call: (request) =>
      request.args.payloadIdentifierPrefix === 'mailbox-profile.'
        ? Promise.reject(new Error('Synthetic ownership listing failure'))
        : vault.call(request),
  });

const failProfileContinuation = (vault: NativeRegistrationVault) =>
  createRegistrationFlow({
    ...vault,
    call: (request) =>
      request.args.payloadIdentifierPrefix === 'profile.' &&
      Schema.is(Schema.Struct({ cursor: Schema.NonEmptyString }))(
        request.args.paginationOpts,
      )
        ? Promise.reject(new Error('Synthetic Profile continuation failure'))
        : vault.call(request),
  });

const profileRecordOf = (
  sync: ReturnType<typeof setup>['sync'],
  ciphertext: string,
) => {
  const record = sync.sealedProfiles.get(ciphertext)?.record;
  if (record?.kind !== 'profile') {
    throw new Error('No first Profile');
  }
  return record;
};

// A device that knows the definitions but has never opened the now-unreadable ownership record.
const unreadableOwnership = ({ device, sync }: ReturnType<typeof setup>) => {
  const saved = device.record;
  if (saved?.profiles === undefined || saved.profiles === 'unreadable') {
    throw new Error('No Profile state');
  }
  saved.profiles = { ...saved.profiles, owners: [] };
  for (const [ciphertext, { record }] of sync.sealedProfiles) {
    if (record.kind === 'mailbox') {
      sync.sealedProfiles.delete(ciphertext);
    }
  }
};

describe('mail profiles', () => {
  /* oxlint-disable vitest/max-expects -- Each journey proves one synchronization path end to end. */

  it('publishes a Profile named offline once, under an opaque identifier, and keeps it across relaunch', async () => {
    expect.hasAssertions();
    const { flow, relaunch, sync, records, device } = await connected();
    sync.offline = true;
    const drafted = await flow.createProfile('Work');
    expect(listed(drafted)).toStrictEqual([
      { id: expect.any(String), name: 'Work', pending: true },
    ]);
    const { id } = profileNamed(drafted, 'Work');
    expect(storedProfiles(sync, account)).toStrictEqual([]);

    // The drafted Profile keeps its identity across relaunch until Product Sync is reachable.
    sync.offline = false;
    const published = await relaunch().refreshPrivateSync();
    expect(listed(published)).toStrictEqual([{ id, name: 'Work' }]);
    expect(storedProfiles(sync, account)).toStrictEqual([
      { kind: 'profile', id, version: 1, name: 'Work' },
    ]);
    // Convex holds only opaque identifiers and ciphertext.
    expect(JSON.stringify([...records().values()])).not.toMatch(
      new RegExp(`Work|${id}`, 'u'),
    );

    // A publication whose outcome this device never recorded settles without writing again.
    const stored = [...records().values()].map(({ updatedAt }) => updatedAt);
    forgetPublication(device, id);
    await expect(relaunch().refreshPrivateSync()).resolves.toStrictEqual(
      published,
    );
    expect(
      [...records().values()].map(({ updatedAt }) => updatedAt),
    ).toStrictEqual(stored);
    // Every connection still belongs to the Default Profile.
    expect(owners(published)).toStrictEqual([defaultProfile]);
  });

  // A restored Apple sign-in has no session for this process, and cannot renew one silently.
  it('signs in with Apple again before a relaunched process writes Profiles, and writes nothing if cancelled', async () => {
    expect.hasAssertions();
    const context = setup();
    const { flow, relaunch, google, apple, sync, mailboxId } = context;
    const appleAccount = 'account-synthetic-apple-subject';
    await flow.signIn('apple');
    google.subject = 'synthetic-mailbox-subject';
    await flow.addMailbox('gmail', false);
    const id = await mailboxId();
    // Each write runs in a freshly relaunched process.
    const relaunched = async (
      write: (process: ReturnType<typeof relaunch>) => Promise<unknown>,
    ) => {
      const process = relaunch();
      await process.restore();
      return write(process);
    };

    const { signIns } = apple;
    const created = await relaunched((process) =>
      process.createProfile('Work'),
    );
    const work = profileNamed(created, 'Work').id;
    expect(listed(created)).toStrictEqual([{ id: work, name: 'Work' }]);
    await relaunched((process) => process.renameProfile(work, 'Office'));
    await relaunched((process) => process.moveMailbox(id, work));
    await relaunched((process) => process.notifyMailbox(id, true));
    expect(storedProfiles(sync, appleAccount)).toStrictEqual(
      expect.arrayContaining([
        { kind: 'profile', id: work, version: 3, name: 'Office' },
        expect.objectContaining({ kind: 'mailbox', profile: work }),
        expect.objectContaining({ kind: 'notifications', enabled: true }),
      ]),
    );
    expect(apple.signIns).toBe(signIns + 4);

    // Cancelling that sign-in changes nothing and reports no failure, even when removing the
    // Profile would first remove its mailbox.
    apple.outcome = 'cancelled';
    const stored = storedProfiles(sync, appleAccount);
    const store = createRegistration(createSyntheticVault(context).vault);
    await store.restore();
    await store.createProfile('Home');
    await store.removeProfile(work, [id]);
    expect(apple.signIns).toBe(signIns + 6);
    expect(store.getSnapshot()).not.toHaveProperty('profileFailure');
    expect(listed(store.getSnapshot().snapshot)).toStrictEqual([
      { id: work, name: 'Office' },
    ]);
    expect(owners(store.getSnapshot().snapshot)).toStrictEqual([work]);
    expect(storedProfiles(sync, appleAccount)).toStrictEqual(stored);

    // A failed sign-in also keeps the populated Profile intact, but offers failure feedback.
    apple.outcome = 'unavailable';
    await store.removeProfile(work, [id]);
    expect(store.getSnapshot().profileFailure).toBe('failed');
    expect(listed(store.getSnapshot().snapshot)).toStrictEqual([
      { id: work, name: 'Office' },
    ]);
    expect(owners(store.getSnapshot().snapshot)).toStrictEqual([work]);
    expect(storedProfiles(sync, appleAccount)).toStrictEqual(stored);

    // Signed in again, the Profile goes with its mailbox.
    apple.outcome = undefined;
    await store.removeProfile(work, [id]);
    expect(apple.signIns).toBe(signIns + 8);
    expect(store.getSnapshot()).not.toHaveProperty('profileFailure');
    expect(listed(store.getSnapshot().snapshot)).toStrictEqual([]);
    expect(owners(store.getSnapshot().snapshot)).toStrictEqual([]);
  });

  it('renews a Google sign-in silently when the relaunch restored it offline, before a Profile write', async () => {
    expect.hasAssertions();
    const { relaunch, backend, google, sync } = await connected();
    backend.offline = true;
    const process = relaunch();
    await process.restore();
    backend.offline = false;

    const hints = google.hints.length;
    const created = await process.createProfile('Work');
    const { id } = profileNamed(created, 'Work');
    expect(listed(created)).toStrictEqual([{ id, name: 'Work' }]);
    expect(storedProfiles(sync, account)).toStrictEqual([
      { kind: 'profile', id, version: 1, name: 'Work' },
    ]);
    // No interactive sign-in.
    expect(google.hints).toHaveLength(hints);
  });

  it('renames a Profile on this device while a Google relaunch stays offline, and publishes it after renewal', async () => {
    expect.hasAssertions();
    const { flow, relaunch, backend, sync } = await connected();
    const { id } = profileNamed(await flow.createProfile('Work'), 'Work');
    backend.offline = true;
    const process = relaunch();
    await process.restore();

    expect(listed(await process.renameProfile(id, 'Office'))).toStrictEqual([
      { id, name: 'Office', pending: true },
    ]);
    expect(storedProfiles(sync, account)).toStrictEqual([
      { kind: 'profile', id, version: 1, name: 'Work' },
    ]);

    backend.offline = false;
    expect(listed(await process.refreshPrivateSync())).toStrictEqual([
      { id, name: 'Office' },
    ]);
    expect(storedProfiles(sync, account)).toStrictEqual([
      { kind: 'profile', id, version: 2, name: 'Office' },
    ]);
  });

  it('applies only its own pending name over another device’s edits, and a removal elsewhere wins', async () => {
    expect.hasAssertions();
    const { flow, sync } = await connected();
    const { id } = profileNamed(await flow.createProfile('Work'), 'Work');

    // Another device's rename lands while this device renames offline; this device's later name
    // is applied to the newer record rather than replacing it blindly.
    storeProfile(sync, account, {
      kind: 'profile',
      id,
      version: 2,
      name: 'Office',
    });
    sync.offline = true;
    await flow.renameProfile(id, 'Job');
    sync.offline = false;
    // A third write lands between this device's read and its compare-and-set: it loses, keeps its
    // name pending and publishes it over the winner on the next pass.
    sync.beforePut = () => {
      sync.beforePut = undefined;
      storeProfile(sync, account, {
        kind: 'profile',
        id,
        version: 3,
        name: 'Desk',
      });
    };
    expect(listed(await flow.refreshPrivateSync())).toStrictEqual([
      { id, name: 'Job', pending: true },
    ]);
    expect(listed(await flow.refreshPrivateSync())).toStrictEqual([
      { id, name: 'Job' },
    ]);
    expect(storedProfiles(sync, account)).toStrictEqual([
      { kind: 'profile', id, version: 4, name: 'Job' },
    ]);

    // Another device removes the Profile while this device renames it offline: the removal stays.
    storeProfile(sync, account, { kind: 'profile', id, version: 5 });
    sync.offline = true;
    await flow.renameProfile(id, 'Later');
    sync.offline = false;
    await expect(flow.refreshPrivateSync()).resolves.not.toHaveProperty(
      'profiles',
    );
    expect(storedProfiles(sync, account)).toStrictEqual([
      { kind: 'profile', id, version: 5 },
    ]);
  });

  it('moves a connection in one compare-and-set write and keeps it only for that incarnation', async () => {
    expect.hasAssertions();
    const { flow, relaunch, sync, mailboxId, descriptor } = await connected();
    const id = await mailboxId();
    const work = profileNamed(await flow.createProfile('Work'), 'Work').id;
    const before = descriptor();

    const moved = await flow.moveMailbox(id, work);
    expect(owners(moved)).toStrictEqual([work]);
    await expect(relaunch().restore()).resolves.toStrictEqual(moved);
    // One ownership record; the connection's descriptor, which older clients read, is unchanged.
    expect(
      storedProfiles(sync, account).filter(({ kind }) => kind === 'mailbox'),
    ).toStrictEqual([
      {
        kind: 'mailbox',
        record: expect.any(String),
        epoch: expect.any(String),
        version: 1,
        profile: work,
      },
    ]);
    expect(descriptor()).toStrictEqual(before);

    // A Profile still named only on this device cannot receive a connection.
    sync.offline = true;
    const home = profileNamed(await flow.createProfile('Home'), 'Home').id;
    sync.offline = false;
    await expect(flow.moveMailbox(id, home)).rejects.toMatchObject({
      code: 'unavailable',
    });
    // Moving needs Product Sync.
    sync.offline = true;
    await expect(flow.moveMailbox(id, defaultProfile)).rejects.toBeDefined();
    sync.offline = false;

    // Another device moves it first: this move changes nothing and reports the conflict.
    // Publishing Home first lets the other device move the connection there.
    await flow.refreshPrivateSync();
    const ownership = ownershipOf(sync);
    sync.beforePut = () => {
      sync.beforePut = undefined;
      storeProfile(sync, account, { ...ownership, version: 2, profile: home });
    };
    await expect(flow.moveMailbox(id, defaultProfile)).rejects.toMatchObject({
      code: 'profile-changed',
    });
    expect(owners(await flow.restore())).toStrictEqual([home]);

    // Removed and added again, the connection starts over in the Default Profile.
    await flow.removeMailbox(id);
    await expect(flow.addMailbox('gmail', false)).resolves.toMatchObject({
      kind: 'connected',
    });
    expect(owners(await flow.restore())).toStrictEqual([defaultProfile]);
  });

  it('turns New Mail Notifications on only through Product Sync, for one incarnation', async () => {
    expect.hasAssertions();
    const { flow, relaunch, sync, mailboxId } = await connected();
    const id = await mailboxId();
    const notifying = (snapshot: unknown) =>
      mailboxesOf(decode(snapshot)).map(
        ({ notifications }) => notifications === true,
      );
    const policies = () =>
      storedProfiles(sync, account).filter(
        ({ kind }) => kind === 'notifications',
      );
    // Off until turned on.
    expect(notifying(await flow.restore())).toStrictEqual([false]);

    const enabled = await flow.notifyMailbox(id, true);
    expect(notifying(enabled)).toStrictEqual([true]);
    expect(policies()).toStrictEqual([
      {
        kind: 'notifications',
        record: expect.any(String),
        epoch: expect.any(String),
        version: 1,
        enabled: true,
      },
    ]);
    await expect(relaunch().restore()).resolves.toStrictEqual(enabled);

    // A change needs Product Sync; one that does not commit leaves the stored policy.
    sync.offline = true;
    await expect(flow.notifyMailbox(id, false)).rejects.toBeDefined();
    sync.offline = false;
    expect(notifying(await flow.restore())).toStrictEqual([true]);

    // Another device turns them off first: this write changes nothing and reports the conflict.
    const policy = policyOf(sync);
    await flow.notifyMailbox(id, false);
    sync.beforePut = () => {
      sync.beforePut = undefined;
      storeProfile(sync, account, { ...policy, version: 3, enabled: false });
    };
    await expect(flow.notifyMailbox(id, true)).rejects.toMatchObject({
      code: 'profile-changed',
    });
    expect(notifying(await flow.refreshPrivateSync())).toStrictEqual([false]);

    // A policy record this device can no longer open turns its notifications off.
    await flow.notifyMailbox(id, true);
    forgetKeys(sync, 'notifications');
    expect(notifying(await flow.refreshPrivateSync())).toStrictEqual([false]);

    // Removed and added again, the connection's notifications start off.
    await flow.removeMailbox(id);
    await flow.addMailbox('gmail', false);
    expect(notifying(await flow.restore())).toStrictEqual([false]);
  });

  it('chooses an IMAP connection’s Spam and Trash folders only through Product Sync, for one incarnation', async () => {
    expect.hasAssertions();
    const { flow, relaunch, sync, imap: server, mailboxId, records } = setup();
    await flow.signIn('google');
    const imap = {
      address: 'alex@example.invalid',
      host: 'imap.example.invalid',
      port: 993,
      username: 'alex',
      password: server.password,
      smtp: {
        host: 'smtp.example.invalid',
        port: 465,
        security: 'tls',
        username: 'alex',
      },
    } as const;
    await flow.connectImap(imap);
    const id = await mailboxId();
    const chosen = (snapshot: unknown) =>
      mailboxesOf(decode(snapshot)).map(({ folders }) => folders);
    // None until chosen.
    expect(chosen(await flow.restore())).toStrictEqual([undefined]);

    const saved = await flow.chooseFolders(id, { junk: 'Junk', trash: 'Bin' });
    expect(chosen(saved)).toStrictEqual([{ junk: 'Junk', trash: 'Bin' }]);
    expect(choiceOf(sync)).toStrictEqual({
      kind: 'folders',
      record: expect.any(String),
      epoch: expect.any(String),
      version: 1,
      junk: 'Junk',
      trash: 'Bin',
    });
    await expect(relaunch().restore()).resolves.toStrictEqual(saved);

    // One folder cannot be both, and a choice that does not commit leaves the stored one.
    await expect(
      flow.chooseFolders(id, { junk: 'Bin', trash: 'Bin' }),
    ).rejects.toMatchObject({ code: 'unavailable' });
    sync.offline = true;
    await expect(
      flow.chooseFolders(id, { junk: 'Junk', trash: 'Trash' }),
    ).rejects.toBeDefined();
    sync.offline = false;
    expect(chosen(await flow.restore())).toStrictEqual([
      { junk: 'Junk', trash: 'Bin' },
    ]);

    // Another device chooses first: this write changes nothing and reports the conflict, and the
    // other device's choice is adopted.
    const choice = choiceOf(sync);
    sync.beforePut = () => {
      sync.beforePut = undefined;
      storeProfile(sync, account, {
        ...choice,
        version: 2,
        trash: 'Deleted',
      });
    };
    await expect(
      flow.chooseFolders(id, { junk: 'Junk', trash: 'Trash' }),
    ).rejects.toMatchObject({ code: 'profile-changed' });
    expect(chosen(await flow.refreshPrivateSync())).toStrictEqual([
      { junk: 'Junk', trash: 'Deleted' },
    ]);

    // Unreadable ciphertext cannot authorize overwriting the last confirmed choice.
    const sealed = new Map(sync.sealedProfiles);
    forgetKeys(sync, 'folders');
    const before = new Map(records());
    await expect(
      flow.chooseFolders(id, { junk: 'Junk', trash: 'Trash' }),
    ).rejects.toMatchObject({ code: 'unavailable' });
    expect(records()).toStrictEqual(before);
    expect(chosen(await flow.snapshot())).toStrictEqual([
      { junk: 'Junk', trash: 'Deleted' },
    ]);
    for (const [ciphertext, record] of sealed) {
      sync.sealedProfiles.set(ciphertext, record);
    }

    // Removed and connected again, the connection starts without a choice.
    await flow.removeMailbox(id);
    await flow.connectImap(imap);
    expect(chosen(await flow.restore())).toStrictEqual([undefined]);
  });

  it('chooses Spam and Trash folders only for an IMAP connection', async () => {
    expect.hasAssertions();
    const { flow, records, mailboxId } = await connected();
    const before = [...records().entries()];
    await expect(
      flow.chooseFolders(await mailboxId(), { junk: 'Junk', trash: 'Bin' }),
    ).rejects.toMatchObject({ code: 'unavailable' });
    expect([...records().entries()]).toStrictEqual(before);
  });

  it('keeps unreadable notification policies off and read-only across older saved state', async () => {
    expect.hasAssertions();
    const { flow, device, sync, records, mailboxId } = await connected();
    const id = await mailboxId();
    await flow.notifyMailbox(id, true);
    forgetPolicyIdentifiers(device);
    const sealed = new Map(sync.sealedProfiles);
    forgetKeys(sync, 'notifications');
    const before = [...records().entries()];
    const refreshed = decode(await flow.refreshPrivateSync());
    expect(mailboxesOf(refreshed)[0]?.notifications).not.toBe(true);
    await expect(flow.notifyMailbox(id, true)).rejects.toMatchObject({
      code: 'unavailable',
    });
    expect([...records().entries()]).toStrictEqual(before);

    for (const [ciphertext, policy] of sealed) {
      sync.sealedProfiles.set(ciphertext, policy);
    }
    expect(
      mailboxesOf(decode(await flow.refreshPrivateSync()))[0]?.notifications,
    ).toBe(true);

    // A mapped policy also stays read-only, for both switch directions.
    forgetKeys(sync, 'notifications');
    expect(
      mailboxesOf(decode(await flow.refreshPrivateSync()))[0]?.notifications,
    ).not.toBe(true);
    await expect(flow.notifyMailbox(id, true)).rejects.toMatchObject({
      code: 'unavailable',
    });
    await expect(flow.notifyMailbox(id, false)).rejects.toMatchObject({
      code: 'unavailable',
    });
    expect([...records().entries()]).toStrictEqual(before);
  });

  it('publishes a learned notification opt-out when an unreadable policy refuses a change', async () => {
    expect.hasAssertions();
    const { flow, sync, vault, mailboxId } = await connected();
    const id = await mailboxId();
    await flow.notifyMailbox(id, true);
    const store = createRegistration(vault);
    await store.restore();
    forgetKeys(sync, 'notifications');
    vi.spyOn(console, 'error').mockReturnValue(undefined);
    await store.notifyMailbox(id, false);
    const state = store.getSnapshot();
    expect(state).toMatchObject({ notificationFailure: id });
    expect(mailboxesOf(state.snapshot)[0]?.notifications).not.toBe(true);
  });

  it('quietly reports a refused notification change on its connection, not as a Profile failure', async () => {
    expect.hasAssertions();
    const { flow, sync, vault, mailboxId } = await connected();
    const id = await mailboxId();
    await flow.notifyMailbox(id, true);
    const policy = policyOf(sync);
    const store = createRegistration(vault);
    await store.restore();
    sync.beforePut = () => {
      sync.beforePut = undefined;
      storeProfile(sync, account, { ...policy, version: 2 });
    };
    const errors = vi.spyOn(console, 'error').mockReturnValue(undefined);
    await store.notifyMailbox(id, false);
    expect(store.getSnapshot()).toMatchObject({ notificationFailure: id });
    expect(store.getSnapshot()).not.toHaveProperty('profileFailure');
    expect(errors).not.toHaveBeenCalled();
  });

  it('never edits the display of a connection another device removed and added again', async () => {
    expect.hasAssertions();
    const { flow, sync, put, record, mailboxId } = await connected();
    const id = await mailboxId();
    // Another device removes and adds the connection again, then colors the new incarnation.
    put({ epoch: 'another-incarnation' });
    storeProfile(sync, account, {
      kind: 'display',
      record: record(),
      epoch: 'another-incarnation',
      version: 1,
      color: 'teal',
    });
    await expect(flow.colorMailbox(id, 'pink')).rejects.toMatchObject({
      code: 'profile-changed',
    });
    await expect(
      flow.arrangeMailboxes(defaultProfile, [id]),
    ).rejects.toMatchObject({ code: 'profile-changed' });
    await expect(
      flow.arrangeMailboxes(defaultProfile, []),
    ).rejects.toMatchObject({ code: 'profile-changed' });
    expect(displayColored(sync, 'teal')).toMatchObject({
      epoch: 'another-incarnation',
      version: 1,
    });
  });

  it('never changes the notifications or owner of a connection another device removed and added again', async () => {
    expect.hasAssertions();
    const { flow, sync, vault, put, record, mailboxId } = await connected();
    const id = await mailboxId();
    const work = profileNamed(await flow.createProfile('Work'), 'Work').id;
    const home = profileNamed(await flow.createProfile('Home'), 'Home').id;
    const store = createRegistration(vault);
    await store.restore();
    // Another device removes and adds the connection again, then turns on the new incarnation's
    // notifications and moves it into Work.
    put({ epoch: 'another-incarnation' });
    const incarnation = { record: record(), epoch: 'another-incarnation' };
    const policy = {
      kind: 'notifications',
      ...incarnation,
      version: 1,
      enabled: true,
    } as const;
    const owner = {
      kind: 'mailbox',
      ...incarnation,
      version: 1,
      profile: work,
    } as const;
    storeProfile(sync, account, policy);
    storeProfile(sync, account, owner);
    await expect(flow.notifyMailbox(id, false)).rejects.toMatchObject({
      code: 'profile-changed',
    });
    await expect(flow.moveMailbox(id, home)).rejects.toMatchObject({
      code: 'profile-changed',
    });
    await store.notifyMailbox(id, false);
    expect(store.getSnapshot()).toMatchObject({ notificationFailure: id });
    await store.moveMailbox(id, home);
    expect(store.getSnapshot()).toMatchObject({
      profileFailure: 'profile-changed',
    });
    expect(policyOf(sync)).toStrictEqual(policy);
    expect(ownershipOf(sync)).toStrictEqual(owner);
  });

  it('never changes the folder choice of an IMAP connection another device removed and added again', async () => {
    expect.hasAssertions();
    const { flow, sync, vault, imap: server, mailboxId } = setup();
    await flow.signIn('google');
    await flow.connectImap({
      address: 'alex@example.invalid',
      host: 'imap.example.invalid',
      port: 993,
      username: 'alex',
      password: server.password,
      smtp: {
        host: 'smtp.example.invalid',
        port: 465,
        security: 'tls',
        username: 'alex',
      },
    });
    const id = await mailboxId();
    await flow.chooseFolders(id, { junk: 'Junk', trash: 'Bin' });
    const { record } = choiceOf(sync);
    const store = createRegistration(vault);
    await store.restore();
    // Another device removes and adds the connection again, then chooses its folders.
    storeDescriptor(sync, {
      account,
      record,
      descriptor: {
        provider: 'imap',
        address: 'alex@example.invalid',
        epoch: 'another-incarnation',
      },
    });
    const choice = {
      kind: 'folders',
      record,
      epoch: 'another-incarnation',
      version: 1,
      junk: 'Spam',
      trash: 'Deleted',
    } as const;
    storeProfile(sync, account, choice);
    await expect(
      flow.chooseFolders(id, { junk: 'Junk', trash: 'Trash' }),
    ).rejects.toMatchObject({ code: 'profile-changed' });
    await expect(
      store.chooseFolders(id, { junk: 'Junk', trash: 'Trash' }),
    ).resolves.toBe(false);
    expect(store.getSnapshot()).toMatchObject({ foldersFailure: id });
    expect(choiceOf(sync)).toStrictEqual(choice);
  });

  it("keeps a re-added incarnation's display when the re-add lands after this device checked", async () => {
    expect.hasAssertions();
    const { flow, sync, put, mailboxId } = await connected();
    const id = await mailboxId();
    // The re-add lands between the descriptor check and the write: the write commits under the
    // old epoch, which the new incarnation reads as no record.
    sync.beforePut = () => {
      sync.beforePut = undefined;
      put({ epoch: 'another-incarnation' });
    };
    await flow.colorMailbox(id, 'pink');
    expect(displayColored(sync, 'pink').epoch).not.toBe('another-incarnation');

    // The re-add and the new incarnation's Color land first: the stale compare-and-set loses.
    const other = await connected();
    other.sync.beforePut = () => {
      other.sync.beforePut = undefined;
      other.put({ epoch: 'another-incarnation' });
      storeProfile(other.sync, account, {
        kind: 'display',
        record: other.record(),
        epoch: 'another-incarnation',
        version: 1,
        color: 'teal',
      });
    };
    await expect(
      other.flow.colorMailbox(await other.mailboxId(), 'green'),
    ).rejects.toMatchObject({ code: 'profile-changed' });
    expect(displayColored(other.sync, 'teal')).toMatchObject({
      epoch: 'another-incarnation',
      version: 1,
    });
  });

  it('arranges and colors connections per Profile only through Product Sync, for one incarnation', async () => {
    expect.hasAssertions();
    const { flow, relaunch, sync, records, google } = await connected();
    const added = async (address: string) => {
      google.subject = `synthetic-${address}`;
      google.addresses[google.subject] = address;
      const snapshot = await flow.addMailbox('gmail', false);
      return mailboxesOf(decode(snapshot)).find(
        (item) => item.address === address,
      )!.id;
    };
    const [first] = mailboxesOf(decode(await flow.restore()));
    const a = first!.address;
    const b = 'b@example.invalid';
    const c = 'c@example.invalid';
    const ids = { a: first!.id, b: await added(b), c: await added(c) };
    const work = profileNamed(await flow.createProfile('Work'), 'Work').id;
    await flow.moveMailbox(ids.c, work);
    // Until arranged, connections stay in the order they were added and without a Color.
    expect(arrangement(await flow.restore())).toStrictEqual([
      [a, defaultProfile],
      [b, defaultProfile],
      [c, work],
    ]);

    const arranged = await flow.arrangeMailboxes(defaultProfile, [
      ids.b,
      ids.a,
    ]);
    expect(arrangement(arranged)).toStrictEqual([
      [b, defaultProfile],
      [a, defaultProfile],
      [c, work],
    ]);
    const colored = await flow.colorMailbox(ids.a, 'teal');
    expect(arrangement(colored)).toStrictEqual([
      [b, defaultProfile],
      [a, defaultProfile, 'teal'],
      [c, work],
    ]);
    await expect(relaunch().restore()).resolves.toStrictEqual(colored);

    // An order dragged from one that has changed since, as another device reordered, writes nothing.
    await flow.moveMailbox(ids.c, defaultProfile);
    const reordered = new Map(records());
    await flow.arrangeMailboxes(
      defaultProfile,
      [ids.c, ids.a, ids.b],
      [ids.a, ids.b, ids.c],
    );
    expect(records()).toStrictEqual(reordered);
    await flow.moveMailbox(ids.c, work);

    // An order must place every connection of the Profile and no other, and one that does not
    // commit leaves the stored order.
    const before = new Map(records());
    for (const order of [[ids.a], [ids.b, ids.a, ids.c], [ids.a, ids.a]]) {
      await expect(
        flow.arrangeMailboxes(defaultProfile, order),
      ).rejects.toMatchObject({ code: 'unavailable' });
    }
    sync.offline = true;
    await expect(
      flow.arrangeMailboxes(defaultProfile, [ids.a, ids.b]),
    ).rejects.toBeDefined();
    await expect(flow.colorMailbox(ids.b, 'pink')).rejects.toBeDefined();
    sync.offline = false;
    expect(records()).toStrictEqual(before);
    expect(arrangement(await flow.restore())).toStrictEqual(
      arrangement(colored),
    );

    // Another device recolors first: this write changes nothing and reports the conflict, and the
    // other device's Color is adopted.
    const colorOfA = displayColored(sync, 'teal');
    sync.beforePut = () => {
      sync.beforePut = undefined;
      storeProfile(sync, account, { ...colorOfA, version: 3, color: 'green' });
    };
    await expect(flow.colorMailbox(ids.a, 'pink')).rejects.toMatchObject({
      code: 'profile-changed',
    });
    expect(arrangement(await flow.refreshPrivateSync())).toStrictEqual([
      [b, defaultProfile],
      [a, defaultProfile, 'green'],
      [c, work],
    ]);

    // An unknown Color key, and a position arranged in another Profile, neither recolor nor
    // reorder a connection.
    storeProfile(sync, account, {
      ...colorOfA,
      version: 4,
      color: 'ultraviolet',
    });
    await flow.moveMailbox(ids.b, work);
    expect(arrangement(await flow.refreshPrivateSync())).toStrictEqual([
      [a, defaultProfile],
      [b, work],
      [c, work],
    ]);
    expect(displayColored(sync, 'ultraviolet')).toMatchObject({
      profile: defaultProfile,
    });

    // Unreadable ciphertext cannot authorize overwriting the last confirmed arrangement.
    const sealed = new Map(sync.sealedProfiles);
    forgetKeys(sync, 'display');
    const unreadable = new Map(records());
    await expect(
      flow.arrangeMailboxes(work, [ids.c, ids.b]),
    ).rejects.toMatchObject({ code: 'unavailable' });
    expect(records()).toStrictEqual(unreadable);
    for (const [ciphertext, sealedRecord] of sealed) {
      sync.sealedProfiles.set(ciphertext, sealedRecord);
    }

    // Resetting returns a Profile's connections to the order they were added and keeps Colors.
    await flow.colorMailbox(ids.a, 'pink');
    await flow.arrangeMailboxes(work, [ids.c, ids.b]);
    await flow.moveMailbox(ids.a, work);
    await flow.arrangeMailboxes(work, [ids.b, ids.c, ids.a]);
    expect(arrangement(await flow.restore())).toStrictEqual([
      [b, work],
      [c, work],
      [a, work, 'pink'],
    ]);
    // Moved away and back, a connection is unarranged in the Profile it left.
    await flow.moveMailbox(ids.b, defaultProfile);
    await flow.moveMailbox(ids.b, work);
    expect(arrangement(await flow.restore())).toStrictEqual([
      [c, work],
      [a, work, 'pink'],
      [b, work],
    ]);
    // Another device unarranges a connection that this arrangement leaves in place: the
    // arrangement still conflicts, so the two never combine into an order neither chose.
    const pink = displayColored(sync, 'pink');
    sync.beforePut = () => {
      sync.beforePut = undefined;
      storeProfile(sync, account, {
        kind: 'display',
        record: pink.record,
        epoch: pink.epoch,
        version: pink.version + 1,
        color: 'pink',
      });
    };
    await expect(
      flow.arrangeMailboxes(work, [ids.c, ids.b, ids.a]),
    ).rejects.toMatchObject({ code: 'profile-changed' });
    expect(arrangement(await flow.refreshPrivateSync())).toStrictEqual([
      [c, work],
      [a, work, 'pink'],
      [b, work],
    ]);
    expect(displayColored(sync, 'pink')).not.toHaveProperty('position');
    expect(arrangement(await flow.arrangeMailboxes(work, []))).toStrictEqual([
      [a, work, 'pink'],
      [b, work],
      [c, work],
    ]);
    await flow.colorMailbox(ids.a, undefined);

    // Removed and connected again, the connection starts unarranged and without a Color.
    await flow.colorMailbox(ids.b, 'indigo');
    await flow.arrangeMailboxes(work, [ids.c, ids.b, ids.a]);
    await flow.removeMailbox(ids.b);
    google.subject = `synthetic-${b}`;
    await flow.addMailbox('gmail', false);
    expect(arrangement(await flow.restore())).toStrictEqual([
      [c, work],
      [a, work],
      [b, defaultProfile],
    ]);
    // Convex holds only opaque identifiers and ciphertext.
    expect(JSON.stringify([...records().values()])).not.toMatch(
      /teal|pink|indigo/u,
    );
  });

  it('gives every Trusted Device the same order when one arranges only the connections it has', async () => {
    expect.hasAssertions();
    const { flow, google, sync, keys, createKeys, recovered } =
      trustedDevices();
    const key = await createKeys();
    const addresses = (snapshot: unknown) =>
      mailboxesOf(decode(snapshot)).map(({ address }) => address);
    const add = async (target: RegistrationFlow, address: string) => {
      google.subject = `synthetic-${address}`;
      google.addresses[google.subject] = address;
      const snapshot = await target.addMailbox('gmail', false);
      google.subject = trustedSubject;
      return mailboxesOf(decode(snapshot)).find(
        (mailbox) => mailbox.address === address,
      )!.id;
    };
    const a = 'a@example.invalid';
    const b = 'b@example.invalid';
    const c = 'c@example.invalid';
    const ids = {
      a: await add(flow, a),
      b: await add(flow, b),
      c: await add(flow, c),
    };
    await flow.arrangeMailboxes(defaultProfile, [ids.a, ids.b, ids.c]);
    // The other device has only A and C, and moves C above A.
    const subset = await recovered(key);
    const local = {
      a: await add(subset.flow, a),
      c: await add(subset.flow, c),
    };
    // B's descriptor does not open while it arranges: B still keeps its place.
    const stored = keys().records.get(
      mailboxRecord(sync, keys().ring!.id, `gmail:synthetic-${b}`),
    )!.encryptedPayload.ciphertextBase64;
    const sealed = sync.sealed.get(stored)!;
    sync.sealed.delete(stored);
    await subset.flow.arrangeMailboxes(defaultProfile, [local.c, local.a]);
    sync.sealed.set(stored, sealed);
    expect(addresses(await subset.flow.refreshPrivateSync())).toStrictEqual([
      c,
      a,
    ]);
    // B keeps its place between them on the device that has all three, wherever it was added.
    expect(addresses(await flow.refreshPrivateSync())).toStrictEqual([c, b, a]);
    const later = await recovered(key);
    for (const address of [b, c, a]) {
      await add(later.flow, address);
    }
    expect(addresses(await later.flow.refreshPrivateSync())).toStrictEqual([
      c,
      b,
      a,
    ]);
  });

  it('reports a refused arrangement on its Profile and a refused Color on its connection', async () => {
    expect.hasAssertions();
    const { sync, vault, mailboxId } = await connected();
    const id = await mailboxId();
    const store = createRegistration(vault);
    await store.restore();
    sync.offline = true;
    // Product Sync is unreachable: each refusal is logged and kept on what it was for.
    vi.spyOn(console, 'error').mockReturnValue(undefined);
    await store.arrangeMailboxes(defaultProfile, [id]);
    expect(store.getSnapshot()).toMatchObject({ orderFailure: defaultProfile });
    await store.colorMailbox(id, 'teal');
    expect(store.getSnapshot()).toMatchObject({ colorFailure: id });
    await store.chooseSendingDefault(defaultProfile, id);
    expect(store.getSnapshot()).toMatchObject({
      sendingFailure: defaultProfile,
    });
    await store.chooseSignature(id, signed('Alex'));
    expect(store.getSnapshot()).toMatchObject({ signatureFailure: id });
    expect(store.getSnapshot()).not.toHaveProperty('profileFailure');
    sync.offline = false;
    await store.resetMailboxOrder(defaultProfile);
    expect(store.getSnapshot()).not.toHaveProperty('orderFailure');
  });

  it('chooses each Profile’s Default Sending Identity only through Product Sync, for one incarnation', async () => {
    expect.hasAssertions();
    const { flow, relaunch, sync, records, google } = await connected();
    const [first] = mailboxesOf(decode(await flow.restore()));
    const a = first!.address;
    const b = 'b@example.invalid';
    google.subject = `synthetic-${b}`;
    google.addresses[google.subject] = b;
    const ids = {
      a: first!.id,
      b: mailboxesOf(decode(await flow.addMailbox('gmail', false))).find(
        ({ address }) => address === b,
      )!.id,
    };
    const work = profileNamed(await flow.createProfile('Work'), 'Work').id;
    await flow.moveMailbox(ids.b, work);
    // Until chosen, no Profile has a Default Sending Identity.
    expect(sendingDefaults(await flow.restore())).toStrictEqual([]);

    await flow.chooseSendingDefault(defaultProfile, ids.a);
    const chosen = await flow.chooseSendingDefault(work, ids.b);
    expect(sendingDefaults(chosen)).toStrictEqual([a, b]);
    expect(sendingOf(sync, work)).toStrictEqual({
      kind: 'sending',
      profile: work,
      version: 1,
      identity: {
        record: expect.any(String),
        epoch: expect.any(String),
        address: b,
      },
    });
    await expect(relaunch().restore()).resolves.toStrictEqual(chosen);

    // A connection another Profile owns is refused, and a choice that does not commit leaves the
    // stored one.
    const before = new Map(records());
    await expect(flow.chooseSendingDefault(work, ids.a)).rejects.toMatchObject({
      code: 'unavailable',
    });
    sync.offline = true;
    await expect(
      flow.chooseSendingDefault(defaultProfile, undefined),
    ).rejects.toBeDefined();
    sync.offline = false;
    expect(records()).toStrictEqual(before);
    expect(sendingDefaults(await flow.restore())).toStrictEqual([a, b]);

    // Another device clears it first: this write changes nothing and reports the conflict, and
    // the other device's choice is adopted.
    const workSending = sendingOf(sync, work);
    sync.beforePut = () => {
      sync.beforePut = undefined;
      storeProfile(sync, account, {
        kind: 'sending',
        profile: work,
        version: workSending.version + 1,
      });
    };
    await expect(
      flow.chooseSendingDefault(work, undefined),
    ).rejects.toMatchObject({ code: 'profile-changed' });
    expect(sendingDefaults(await flow.refreshPrivateSync())).toStrictEqual([a]);
    await flow.chooseSendingDefault(work, ids.b);

    // Unreadable ciphertext cannot authorize overwriting the last confirmed choice.
    const sealed = new Map(sync.sealedProfiles);
    forgetKeys(sync, 'sending');
    const unreadable = new Map(records());
    await expect(
      flow.chooseSendingDefault(work, undefined),
    ).rejects.toMatchObject({ code: 'unavailable' });
    expect(records()).toStrictEqual(unreadable);
    // A default this device cannot open marks no connection, not the one it last read.
    expect(sendingDefaults(await flow.restore())).toStrictEqual([]);
    for (const [ciphertext, sealedRecord] of sealed) {
      sync.sealedProfiles.set(ciphertext, sealedRecord);
    }
    expect(sendingDefaults(await flow.refreshPrivateSync())).toStrictEqual([
      a,
      b,
    ]);

    // A default naming another address, or a connection that moved to another Profile, marks no
    // connection: no other identity stands in for it.
    const current = sendingOf(sync, work);
    storeProfile(sync, account, {
      ...current,
      version: current.version + 1,
      identity: { ...current.identity!, address: 'alias@example.invalid' },
    });
    expect(sendingDefaults(await flow.refreshPrivateSync())).toStrictEqual([a]);
    await flow.chooseSendingDefault(work, ids.b);
    await flow.moveMailbox(ids.a, work);
    expect(sendingDefaults(await flow.restore())).toStrictEqual([b]);
    await flow.moveMailbox(ids.a, defaultProfile);
    expect(sendingDefaults(await flow.restore())).toStrictEqual([a, b]);

    // Removed and connected again, the connection is no Profile's Default Sending Identity.
    await flow.removeMailbox(ids.b);
    google.subject = `synthetic-${b}`;
    await flow.addMailbox('gmail', false);
    expect(sendingDefaults(await flow.restore())).toStrictEqual([a]);
    // Convex holds only opaque identifiers and ciphertext.
    expect(JSON.stringify([...records().values()])).not.toContain(b);

    // Cleared, the Profile has no Default Sending Identity after relaunch either.
    await flow.chooseSendingDefault(defaultProfile, undefined);
    expect(sendingOf(sync, defaultProfile)).not.toHaveProperty('identity');
    expect(sendingDefaults(await relaunch().restore())).toStrictEqual([]);
  });

  it('refuses a Default Sending Identity on a connection that needs authorization', async () => {
    expect.hasAssertions();
    const { flow, vault, records, mailboxId } = await connected();
    const id = await mailboxId();
    await vault.markMailbox(id, 'authorization');
    const before = new Map(records());
    await expect(
      flow.chooseSendingDefault(defaultProfile, id),
    ).rejects.toMatchObject({ code: 'unavailable' });
    expect(records()).toStrictEqual(before);
  });

  it('refuses a Default Sending Identity on a receive-only IMAP connection', async () => {
    expect.hasAssertions();
    const { flow, device, imap: server, mailboxId, records } = setup();
    await flow.signIn('google');
    await flow.connectImap({
      address: 'alex@example.invalid',
      host: 'imap.example.invalid',
      port: 993,
      username: 'alex',
      password: server.password,
      smtp: {
        host: 'smtp.example.invalid',
        port: 465,
        security: 'tls',
        username: 'alex',
      },
    });
    // A connection saved before SMTP was required receives only.
    for (const connection of device.record!.connections) {
      delete connection.smtp;
    }
    const before = new Map(records());
    await expect(
      flow.chooseSendingDefault(defaultProfile, await mailboxId()),
    ).rejects.toMatchObject({ code: 'unavailable' });
    expect(records()).toStrictEqual(before);
  });

  it('gives each Sending Identity its signature only through Product Sync, for one incarnation', async () => {
    expect.hasAssertions();
    const { flow, relaunch, sync, records, google, device } = await connected();
    const [first] = mailboxesOf(decode(await flow.restore()));
    const a = first!.address;
    const b = 'b@example.invalid';
    google.subject = `synthetic-${b}`;
    google.addresses[google.subject] = b;
    const ids = {
      a: first!.id,
      b: mailboxesOf(decode(await flow.addMailbox('gmail', false))).find(
        ({ address }) => address === b,
      )!.id,
    };
    // Until chosen, no connection has a signature.
    expect(signatures(await flow.restore())).toStrictEqual([
      [a, undefined],
      [b, undefined],
    ]);

    await flow.chooseSignature(ids.a, signed('Alex', 'Example Ltd'));
    const chosen = await flow.chooseSignature(ids.b, signed('Bea'));
    expect(signatures(chosen)).toStrictEqual([
      [a, ['Alex', 'Example Ltd']],
      [b, ['Bea']],
    ]);
    expect(signatureOf(sync, b)).toStrictEqual({
      kind: 'signature',
      record: expect.any(String),
      epoch: expect.any(String),
      address: b,
      version: 1,
      signature: JSON.stringify(signed('Bea')),
    });
    await expect(relaunch().restore()).resolves.toStrictEqual(chosen);

    // A signature with an Inline Image is refused, and an edit that does not commit leaves the
    // stored one.
    const before = new Map(records());
    const image = document([
      {
        kind: 'paragraph',
        spans: [
          {
            text: '\uFFFC',
            image: {
              id: 'logo0001',
              name: 'logo.png',
              type: 'image/png',
              state: 'importing',
            },
          },
        ],
      },
    ]);
    await expect(flow.chooseSignature(ids.a, image)).rejects.toMatchObject({
      code: 'unavailable',
    });
    sync.offline = true;
    await expect(flow.chooseSignature(ids.a, undefined)).rejects.toBeDefined();
    sync.offline = false;
    expect(records()).toStrictEqual(before);

    // Another device writes first: this edit changes nothing and reports the conflict, and the
    // other device's signature is adopted.
    const stored = signatureOf(sync, b);
    sync.beforePut = () => {
      sync.beforePut = undefined;
      storeProfile(sync, account, {
        ...stored,
        version: stored.version + 1,
        signature: JSON.stringify(signed('Bea B.')),
      });
    };
    await expect(flow.chooseSignature(ids.b, undefined)).rejects.toMatchObject({
      code: 'profile-changed',
    });
    expect(signatures(await flow.refreshPrivateSync())).toStrictEqual([
      [a, ['Alex', 'Example Ltd']],
      [b, ['Bea B.']],
    ]);

    // Unreadable ciphertext cannot authorize overwriting the last confirmed signature.
    const sealed = new Map(sync.sealedProfiles);
    forgetKeys(sync, 'signature');
    const unreadable = new Map(records());
    await expect(flow.chooseSignature(ids.b, undefined)).rejects.toMatchObject({
      code: 'unavailable',
    });
    expect(records()).toStrictEqual(unreadable);
    // Records that no longer open read as unreadable, whether or not this device read them before.
    expect(signatures(await flow.refreshPrivateSync())).toStrictEqual([
      [a, 'unreadable'],
      [b, 'unreadable'],
    ]);
    const cached = device.record!.profiles;
    forgetSignatures(device);
    expect(signatures(await relaunch().refreshPrivateSync())).toStrictEqual([
      [a, 'unreadable'],
      [b, 'unreadable'],
    ]);
    device.record!.profiles = cached;
    for (const [ciphertext, sealedRecord] of sealed) {
      sync.sealedProfiles.set(ciphertext, sealedRecord);
    }
    expect(signatures(await flow.refreshPrivateSync())).toStrictEqual([
      [a, ['Alex', 'Example Ltd']],
      [b, ['Bea B.']],
    ]);

    // Removed and connected again, the connection has no signature.
    await flow.removeMailbox(ids.b);
    google.subject = `synthetic-${b}`;
    await flow.addMailbox('gmail', false);
    expect(signatures(await flow.restore())).toStrictEqual([
      [a, ['Alex', 'Example Ltd']],
      [b, undefined],
    ]);
    // The old incarnation's signature, confirmed here before, gives none even once it no longer
    // opens; the current one's reads as unreadable.
    const confirmedRows = new Map(sync.sealedProfiles);
    forgetKeys(sync, 'signature');
    expect(signatures(await flow.refreshPrivateSync())).toStrictEqual([
      [a, 'unreadable'],
      [b, undefined],
    ]);
    for (const [ciphertext, sealedRecord] of confirmedRows) {
      sync.sealedProfiles.set(ciphertext, sealedRecord);
    }
    expect(signatures(await flow.refreshPrivateSync())).toStrictEqual([
      [a, ['Alex', 'Example Ltd']],
      [b, undefined],
    ]);

    // A signature naming another address gives none: no other identity's stands in.
    await flow.chooseSignature(ids.b, signed('Bea'));
    const current = signatureOf(sync, b);
    storeProfile(sync, account, {
      ...current,
      version: current.version + 1,
      address: 'alias@example.invalid',
    });
    expect(signatures(await flow.refreshPrivateSync())).toStrictEqual([
      [a, ['Alex', 'Example Ltd']],
      [b, undefined],
    ]);
    // Convex holds only opaque identifiers and ciphertext.
    expect(JSON.stringify([...records().values()])).not.toMatch(/Bea|Alex/u);

    // A stored signature that does not decode, or unreadable Profile state or keys, read as
    // unreadable, never as no signature.
    storeProfile(sync, account, {
      ...current,
      version: current.version + 2,
      signature: '"damaged"',
    });
    expect(signatures(await flow.refreshPrivateSync())).toStrictEqual([
      [a, ['Alex', 'Example Ltd']],
      [b, 'unreadable'],
    ]);
    // A record that opens but is not a signature record reads the same, and marks only its own
    // connection, whether or not this device read it before.
    storeProfile(sync, account, {
      ...current,
      version: current.version + 3,
      signature: '',
    });
    expect(signatures(await flow.refreshPrivateSync())).toStrictEqual([
      [a, ['Alex', 'Example Ltd']],
      [b, 'unreadable'],
    ]);
    const known = device.record!.profiles;
    forgetSignatures(device);
    expect(signatures(await relaunch().refreshPrivateSync())).toStrictEqual([
      [a, ['Alex', 'Example Ltd']],
      [b, 'unreadable'],
    ]);
    // An unreadable mailbox descriptor does not hide which connection the record signs.
    device.record!.profiles = known;
    forgetSignatures(device);
    const descriptors = new Map(sync.sealed);
    sync.sealed.clear();
    expect(signatures(await flow.refreshPrivateSync())).toStrictEqual([
      [a, ['Alex', 'Example Ltd']],
      [b, 'unreadable'],
    ]);
    for (const [ciphertext, descriptor] of descriptors) {
      sync.sealed.set(ciphertext, descriptor);
    }
    device.record!.profiles = known;
    const confirmed = device.record!.profiles;
    device.record!.profiles = 'unreadable';
    expect(signatures(await relaunch().restore())).toStrictEqual([
      [a, 'unreadable'],
      [b, 'unreadable'],
    ]);
    // Saved Profile state that does not decode reads the same, without failing the registration.
    Reflect.set(device.record!, 'profiles', {
      profiles: [],
      owners: 'damaged',
    });
    expect(signatures(await relaunch().restore())).toStrictEqual([
      [a, 'unreadable'],
      [b, 'unreadable'],
    ]);
    device.record!.profiles = confirmed;
    const held = device.productSync.vault;
    device.productSync.vault = undefined;
    expect(signatures(await relaunch().restore())).toStrictEqual([
      [a, 'unreadable'],
      [b, 'unreadable'],
    ]);
    // Keys lost before this device saved any Profile state.
    delete device.record!.profiles;
    expect(signatures(await relaunch().restore())).toStrictEqual([
      [a, 'unreadable'],
      [b, 'unreadable'],
    ]);
    device.record!.profiles = confirmed;
    device.productSync.vault = held;
    storeProfile(sync, account, {
      ...current,
      version: current.version + 4,
      address: 'alias@example.invalid',
    });

    // Cleared, the connection has no signature after relaunch either.
    await flow.chooseSignature(ids.a, undefined);
    expect(signatureOf(sync, a)).not.toHaveProperty('signature');
    expect(signatures(await relaunch().restore())).toStrictEqual([
      [a, undefined],
      [b, undefined],
    ]);
  });

  it('never writes the signature of a connection another device removed and added again', async () => {
    expect.hasAssertions();
    const { flow, put, records, mailboxId } = await connected();
    const id = await mailboxId();
    put({ epoch: 'another-incarnation' });
    const before = new Map(records());
    await expect(
      flow.chooseSignature(id, signed('Alex')),
    ).rejects.toMatchObject({ code: 'profile-changed' });
    expect(records()).toStrictEqual(before);
  });

  it('stores a signature chosen during foreground verification once it finishes', async () => {
    expect.hasAssertions();
    const { vault, mailboxId } = await connected();
    const id = await mailboxId();
    let beforeRead: (() => Promise<void>) | undefined = undefined;
    const store = createRegistration({
      ...vault,
      registration: async () => {
        const hook = beforeRead;
        beforeRead = undefined;
        await hook?.();
        return vault.registration();
      },
    });
    await store.restore();
    const entered = Promise.withResolvers<undefined>();
    const release = Promise.withResolvers<undefined>();
    beforeRead = async () => {
      entered.resolve(undefined);
      await release.promise;
    };
    const resuming = store.resume();
    await entered.promise;
    const choosing = store.chooseSignature(id, signed('Alex'));
    release.resolve(undefined);
    await Promise.all([resuming, choosing]);
    expect(signatures(store.getSnapshot().snapshot)).toStrictEqual([
      [expect.any(String), ['Alex']],
    ]);
    expect(store.getSnapshot().signatureFailure).toBeUndefined();
  });

  it('arranges a Profile dropped during foreground verification once it finishes, and reports its refusal', async () => {
    expect.hasAssertions();
    const { sync, vault, mailboxId } = await connected();
    const id = await mailboxId();
    let beforeRead: (() => Promise<void>) | undefined = undefined;
    const store = createRegistration({
      ...vault,
      registration: async () => {
        const hook = beforeRead;
        beforeRead = undefined;
        await hook?.();
        return vault.registration();
      },
    });
    await store.restore();
    const entered = Promise.withResolvers<undefined>();
    const release = Promise.withResolvers<undefined>();
    beforeRead = async () => {
      entered.resolve(undefined);
      await release.promise;
    };
    const resuming = store.resume();
    await entered.promise;
    // Product Sync is unreachable, so the arrangement is refused rather than lost.
    sync.offline = true;
    vi.spyOn(console, 'error').mockReturnValue(undefined);
    const arranging = store.arrangeMailboxes(defaultProfile, [id]);
    release.resolve(undefined);
    await Promise.all([resuming, arranging]);
    expect(store.getSnapshot()).toMatchObject({ orderFailure: defaultProfile });
  });

  it('refuses a signature on a receive-only IMAP connection', async () => {
    expect.hasAssertions();
    const { flow, device, imap: server, mailboxId, records } = setup();
    await flow.signIn('google');
    await flow.connectImap({
      address: 'alex@example.invalid',
      host: 'imap.example.invalid',
      port: 993,
      username: 'alex',
      password: server.password,
      smtp: {
        host: 'smtp.example.invalid',
        port: 465,
        security: 'tls',
        username: 'alex',
      },
    });
    // A connection saved before SMTP was required receives only.
    for (const connection of device.record!.connections) {
      delete connection.smtp;
    }
    const before = new Map(records());
    await expect(
      flow.chooseSignature(await mailboxId(), signed('Alex')),
    ).rejects.toMatchObject({ code: 'unavailable' });
    expect(records()).toStrictEqual(before);
  });

  it('removes only a Profile that owns no live connection', async () => {
    expect.hasAssertions();
    const { flow, sync, mailboxId } = await connected();
    const id = await mailboxId();
    const work = profileNamed(await flow.createProfile('Work'), 'Work').id;
    await flow.moveMailbox(id, work);

    await expect(flow.removeProfile(work)).rejects.toMatchObject({
      code: 'profile-in-use',
    });
    await expect(flow.removeProfile(defaultProfile)).rejects.toMatchObject({
      code: 'unavailable',
    });
    await flow.moveMailbox(id, defaultProfile);
    await expect(flow.removeProfile(work)).resolves.not.toHaveProperty(
      'profiles',
    );
    // Moving the connection in rewrote Work's definition; its removal is the third write.
    expect(storedProfiles(sync, account)).toContainEqual({
      kind: 'profile',
      id: work,
      version: 3,
    });

    // Another device removes the Profile that owns this connection: it belongs to the Default
    // Profile again.
    const home = profileNamed(await flow.createProfile('Home'), 'Home').id;
    await flow.moveMailbox(id, home);
    storeProfile(sync, account, { kind: 'profile', id: home, version: 2 });
    expect(owners(await flow.refreshPrivateSync())).toStrictEqual([
      defaultProfile,
    ]);
  });

  it('keeps a removed offline Profile removed when its unanswered first publication arrives later', async () => {
    expect.hasAssertions();
    const { flow, vault } = await connected();
    const { flow: interrupted, publish } = delayPublication(vault);
    const { id } = profileNamed(
      await interrupted.createProfile('Work'),
      'Work',
    );
    await expect(flow.removeProfile(id)).resolves.not.toHaveProperty(
      'profiles',
    );
    await publish();
    await expect(flow.refreshPrivateSync()).resolves.not.toHaveProperty(
      'profiles',
    );
  });

  it('keeps an offline Profile identity through authorized re-enrollment after losing the device key', async () => {
    expect.hasAssertions();
    const { flow, relaunch, sync, device, confirmHeldKey } = await connected();
    confirmHeldKey();
    sync.offline = true;
    const { id } = profileNamed(await flow.createProfile('Work'), 'Work');
    sync.offline = false;
    device.productSync.deviceKey = false;
    await expect(relaunch().signIn('google')).resolves.toMatchObject({
      kind: 'device-pending',
    });
    sync.approves = true;
    expect(listed(await relaunch().signIn('google'))).toStrictEqual([
      { id, name: 'Work' },
    ]);
  });

  it('refuses removal when it cannot determine whether an owned connection is live', async () => {
    expect.hasAssertions();
    const context = await connected();
    const { flow, mailboxId, put, descriptor, records, record } = context;
    const work = profileNamed(await flow.createProfile('Work'), 'Work').id;
    await flow.moveMailbox(await mailboxId(), work);
    const before = descriptor();
    put(undefined);
    await expect(flow.removeProfile(work)).rejects.toMatchObject({
      code: 'unavailable',
    });
    // Nor does a descriptor Product Sync no longer lists at all.
    const stored = records().get(record());
    records().delete(record());
    await expect(flow.removeProfile(work)).rejects.toMatchObject({
      code: 'unavailable',
    });
    records().set(record(), stored!);
    expect(listed(await flow.restore())).toStrictEqual([
      { id: work, name: 'Work' },
    ]);
    put(before);
    unreadableOwnership(context);
    await expect(flow.removeProfile(work)).rejects.toMatchObject({
      code: 'unavailable',
    });
  });

  it('reports a move or removal only once the stored winner opens as this write', async () => {
    expect.hasAssertions();
    const { flow, vault, mailboxId, sync } = await connected();
    const id = await mailboxId();
    const work = profileNamed(await flow.createProfile('Work'), 'Work').id;
    const home = profileNamed(await flow.createProfile('Home'), 'Home').id;
    const altered = alterProfileReplies(vault);
    await expect(altered.moveMailbox(id, work)).rejects.toMatchObject({
      code: 'unavailable',
    });
    await expect(altered.removeProfile(home)).rejects.toMatchObject({
      code: 'unavailable',
    });
    // Product Sync did store both writes; a later pass reads them back authenticated.
    const later = await flow.refreshPrivateSync();
    expect(owners(later)).toStrictEqual([work]);
    expect(listed(later)).toStrictEqual([{ id: work, name: 'Work' }]);
    expect(storedProfiles(sync, account)).toContainEqual({
      kind: 'profile',
      id: home,
      version: 2,
    });
  });

  it('refuses a claimed atomic move when its reply repeats the Profile instead of proving ownership', async () => {
    expect.hasAssertions();
    const { flow, vault, mailboxId } = await connected();
    const id = await mailboxId();
    const work = profileNamed(await flow.createProfile('Work'), 'Work').id;
    const altered = repeatProfileFenceReply(vault);
    await expect(altered.moveMailbox(id, work)).rejects.toMatchObject({
      code: 'unavailable',
    });
    expect(owners(await flow.refreshPrivateSync())).toStrictEqual([
      defaultProfile,
    ]);
  });

  it('never commits both a move into a Profile and that Profile’s removal', async () => {
    expect.hasAssertions();
    const { flow, sync, mailboxId } = await connected();
    const id = await mailboxId();
    const work = profileNamed(await flow.createProfile('Work'), 'Work').id;
    const home = profileNamed(await flow.createProfile('Home'), 'Home').id;

    // Another device removes Work between this move's read and its write: nothing is written.
    sync.beforePut = () => {
      sync.beforePut = undefined;
      storeProfile(sync, account, { kind: 'profile', id: work, version: 2 });
    };
    await expect(flow.moveMailbox(id, work)).rejects.toMatchObject({
      code: 'profile-changed',
    });
    expect(
      storedProfiles(sync, account).filter(({ kind }) => kind === 'mailbox'),
    ).toStrictEqual([]);
    expect(owners(await flow.restore())).toStrictEqual([defaultProfile]);

    // Another device moves the connection into Home between this removal's read and its write.
    await flow.moveMailbox(id, home);
    await flow.moveMailbox(id, defaultProfile);
    const ownership = ownershipOf(sync);
    sync.beforePut = () => {
      sync.beforePut = undefined;
      storeProfile(sync, account, { ...ownership, version: 3, profile: home });
      storeProfile(sync, account, {
        kind: 'profile',
        id: home,
        version: 3,
        name: 'Home',
      });
    };
    await expect(flow.removeProfile(home)).rejects.toMatchObject({
      code: 'profile-changed',
    });
    const after = await flow.refreshPrivateSync();
    expect(listed(after)).toStrictEqual([{ id: home, name: 'Home' }]);
    expect(owners(after)).toStrictEqual([home]);
  });

  it('keeps a pending rename of the Profile a connection moves into', async () => {
    expect.hasAssertions();
    const { flow, sync, mailboxId } = await connected();
    const id = await mailboxId();
    const work = profileNamed(await flow.createProfile('Work'), 'Work').id;
    sync.offline = true;
    await flow.renameProfile(work, 'Office');
    sync.offline = false;
    // The move rewrites the definition it read, and the new name stays pending until published.
    expect(listed(await flow.moveMailbox(id, work))).toStrictEqual([
      { id: work, name: 'Office', pending: true },
    ]);
    expect(storedProfiles(sync, account)).toContainEqual({
      kind: 'profile',
      id: work,
      version: 2,
      name: 'Work',
    });
    const published = await flow.refreshPrivateSync();
    expect(listed(published)).toStrictEqual([{ id: work, name: 'Office' }]);
    expect(owners(published)).toStrictEqual([work]);
  });

  it('synchronizes a Profile’s Color and Icon and keeps a style this client does not know', async () => {
    expect.hasAssertions();
    const { flow, sync, mailboxId } = await connected();
    const { id } = profileNamed(
      await flow.createProfile('Work', { color: 'teal', icon: 'laptop' }),
      'Work',
    );
    expect(storedProfiles(sync, account)).toStrictEqual([
      {
        kind: 'profile',
        id,
        version: 1,
        name: 'Work',
        color: 'teal',
        icon: 'laptop',
      },
    ]);
    // A new style replaces the old one; First Letter is stored as no icon.
    expect(
      listed(await flow.restyleProfile(id, { color: 'blue' })),
    ).toStrictEqual([{ id, name: 'Work', color: 'blue' }]);
    expect(storedProfiles(sync, account)).toStrictEqual([
      { kind: 'profile', id, version: 2, name: 'Work', color: 'blue' },
    ]);

    // A newer client's style reads as the default here and survives this client's rewrites.
    storeProfile(sync, account, {
      kind: 'profile',
      id,
      version: 3,
      name: 'Work',
      color: 'sunset',
      icon: 'rocket',
    });
    await flow.renameProfile(id, 'Office');
    expect(listed(await flow.moveMailbox(await mailboxId(), id))).toStrictEqual(
      [{ id, name: 'Office' }],
    );
    expect(storedProfiles(sync, account)).toContainEqual({
      kind: 'profile',
      id,
      version: 5,
      name: 'Office',
      color: 'sunset',
      icon: 'rocket',
    });
  });

  it('omits the default style from the Profile snapshot while retaining the stored key', async () => {
    expect.hasAssertions();
    const { flow, sync } = await connected();
    const snapshot = await flow.createProfile('Work', { color: 'graphite' });
    const { id } = profileNamed(snapshot, 'Work');
    expect(listed(snapshot)).toStrictEqual([{ id, name: 'Work' }]);
    expect(storedProfiles(sync, account)).toStrictEqual([
      { kind: 'profile', id, version: 1, name: 'Work', color: 'graphite' },
    ]);
  });

  it('keeps an unpublished Profile’s edited style when its delayed first publication arrives', async () => {
    expect.hasAssertions();
    const { flow, vault, sync, relaunch } = await connected();
    const { flow: interrupted, publish } = delayPublication(vault);
    const { id } = profileNamed(
      await interrupted.createProfile('Work', {
        color: 'teal',
        icon: 'laptop',
      }),
      'Work',
    );
    sync.offline = true;
    await flow.restyleProfile(id, { color: 'green' });
    sync.offline = false;
    await publish();
    // A competing write during retry must not discard the still-unpublished edit either.
    sync.beforePut = () => {
      sync.beforePut = undefined;
      storeProfile(sync, account, {
        kind: 'profile',
        id,
        version: 2,
        name: 'Work',
        color: 'indigo',
        icon: 'star',
      });
    };
    const reopened = relaunch();
    expect(listed(await reopened.restore())).toStrictEqual([
      { id, name: 'Work', color: 'green' },
    ]);
    await reopened.refreshPrivateSync();
    await reopened.refreshPrivateSync();
    expect(storedProfiles(sync, account)).toStrictEqual([
      { kind: 'profile', id, version: 3, name: 'Work', color: 'green' },
    ]);
  });

  it('keeps the style chosen for a Profile named offline and publishes it with the name', async () => {
    expect.hasAssertions();
    const { flow, sync } = await connected();
    sync.offline = true;
    const { id } = profileNamed(
      await flow.createProfile('Home', { icon: 'airplane' }),
      'Home',
    );
    expect(
      listed(await flow.restyleProfile(id, { color: 'green' })),
    ).toStrictEqual([{ id, name: 'Home', color: 'green', pending: true }]);
    sync.offline = false;
    expect(listed(await flow.refreshPrivateSync())).toStrictEqual([
      { id, name: 'Home', color: 'green' },
    ]);
    expect(storedProfiles(sync, account)).toStrictEqual([
      { kind: 'profile', id, version: 1, name: 'Home', color: 'green' },
    ]);
  });

  it('keeps a removal it read when the ownership listing then fails', async () => {
    expect.hasAssertions();
    const { flow, vault, sync, records, relaunch } = await connected();
    const work = profileNamed(await flow.createProfile('Work'), 'Work').id;
    const [identifier, published] = [...records()].find(([name]) =>
      name.startsWith('profile.'),
    )!;
    storeProfile(sync, account, { kind: 'profile', id: work, version: 2 });
    const failing = failOwnershipListing(vault);
    await failing.refreshPrivateSync();
    // Convex then serves the earlier definition again; the removal this device read stays.
    records().set(identifier, published);
    await expect(relaunch().refreshPrivateSync()).resolves.not.toHaveProperty(
      'profiles',
    );
  });

  it('keeps a removal from an earlier Profile page when a later page fails', async () => {
    expect.hasAssertions();
    const { flow, vault, sync, records, relaunch } = await connected();
    await flow.createProfile('Work');
    await flow.createProfile('Home');
    const [first, published] = [...records()]
      .filter(([identifier]) => identifier.startsWith('profile.'))
      .toSorted(([left], [right]) => left.localeCompare(right))[0]!;
    const removed = profileRecordOf(
      sync,
      published.encryptedPayload.ciphertextBase64,
    );
    storeProfile(sync, account, {
      kind: 'profile',
      id: removed.id,
      version: 2,
    });
    sync.pageSize = 1;
    await failProfileContinuation(vault).refreshPrivateSync();
    records().set(first, published);
    expect(listed(await relaunch().refreshPrivateSync())).not.toContainEqual({
      id: removed.id,
      name: removed.name,
    });
  });

  it('shows a moved connection in no Profile while this device cannot read its keys or Profile state', async () => {
    expect.hasAssertions();
    const { flow, relaunch, device, mailboxId, google } = await connected();
    const id = await mailboxId();
    const work = profileNamed(await flow.createProfile('Work'), 'Work').id;
    await flow.moveMailbox(id, work);
    google.subject = 'synthetic-default-mailbox';
    google.addresses[google.subject] = 'default@example.invalid';
    await flow.addMailbox('gmail', false);
    const confirmed = device.record!.profiles;
    device.productSync.unreadable = true;
    const locked = await relaunch().restore();
    expect(locked).toMatchObject({
      kind: 'connected',
      privateSync: 'unavailable',
    });
    expect(owners(locked)).toStrictEqual([
      unavailableProfile,
      unavailableProfile,
    ]);
    // A link cannot select connections whose Profile is unknown.
    expect(readingProfile(unavailableProfile)).toBe('');
    device.productSync.unreadable = false;
    expect(owners(await relaunch().restore())).toStrictEqual([
      work,
      defaultProfile,
    ]);
    const held = device.productSync.vault;
    device.productSync.vault = undefined;
    expect(owners(await relaunch().restore())).toStrictEqual([
      unavailableProfile,
      unavailableProfile,
    ]);
    device.productSync.vault = held;
    device.record!.profiles = 'unreadable';
    expect(owners(await relaunch().restore())).toStrictEqual([
      unavailableProfile,
      unavailableProfile,
    ]);
    await expect(
      relaunch().renameProfile(work, 'Office'),
    ).rejects.toMatchObject({
      code: 'unavailable',
    });
    device.record!.profiles = confirmed;
    expect(owners(await relaunch().restore())).toStrictEqual([
      work,
      defaultProfile,
    ]);
  });

  it('does not revive a removed Profile or regress connection ownership from replayed authenticated records', async () => {
    expect.hasAssertions();
    const { flow, sync, mailboxId, records } = await connected();
    const work = profileNamed(await flow.createProfile('Work'), 'Work').id;
    const home = profileNamed(await flow.createProfile('Home'), 'Home').id;
    const id = await mailboxId();
    await flow.moveMailbox(id, work);
    const first = ownershipOf(sync);
    await flow.moveMailbox(id, home);
    await flow.removeProfile(work);

    // Missing ciphertext must not erase a confirmed owner or its authenticated version floor.
    [...records().keys()]
      .filter((record) => record.startsWith('mailbox-profile.'))
      .forEach((record) => records().delete(record));
    expect(owners(await flow.refreshPrivateSync())).toStrictEqual([home]);

    // Row revisions do not authenticate the record's write count.
    storeProfile(sync, account, {
      kind: 'profile',
      id: work,
      version: 1,
      name: 'Work',
    });
    storeProfile(sync, account, first);
    const refreshed = await flow.refreshPrivateSync();
    expect(listed(refreshed)).toStrictEqual([{ id: home, name: 'Home' }]);
    expect(owners(refreshed)).toStrictEqual([home]);
    await expect(flow.moveMailbox(id, defaultProfile)).rejects.toMatchObject({
      code: 'unavailable',
    });
  });

  it('keeps confirmed remote removals when an unrelated pending publication fails', async () => {
    expect.hasAssertions();
    const { flow, relaunch, sync } = await connected();
    const work = profileNamed(await flow.createProfile('Work'), 'Work').id;
    sync.offline = true;
    const home = profileNamed(await flow.createProfile('Home'), 'Home').id;
    sync.offline = false;
    storeProfile(sync, account, { kind: 'profile', id: work, version: 2 });
    sync.beforePut = () => {
      throw new Error('Synthetic publication failure');
    };
    await flow.refreshPrivateSync();
    sync.beforePut = undefined;

    // Relaunch must retain the removal and reject an older authenticated definition.
    storeProfile(sync, account, {
      kind: 'profile',
      id: work,
      version: 1,
      name: 'Work',
    });
    // A valid newer record in the same listing still becomes durable when replay refuses the pass.
    storeProfile(sync, account, {
      kind: 'profile',
      id: home,
      version: 1,
      name: 'Home',
    });
    expect(listed(await relaunch().refreshPrivateSync())).toStrictEqual([
      { id: home, name: 'Home' },
    ]);
  });

  it('keeps confirmed CAS winners when a later pending publication fails', async () => {
    expect.hasAssertions();
    const { flow, relaunch, sync } = await connected();
    const work = profileNamed(await flow.createProfile('Work'), 'Work').id;
    sync.offline = true;
    await flow.renameProfile(work, 'Office');
    const home = profileNamed(await flow.createProfile('Home'), 'Home').id;
    sync.offline = false;
    sync.beforePut = () => {
      sync.beforePut = () => {
        throw new Error('Synthetic publication failure');
      };
    };
    expect(listed(await flow.refreshPrivateSync())).toStrictEqual([
      { id: work, name: 'Office' },
      { id: home, name: 'Home', pending: true },
    ]);
    sync.beforePut = undefined;
    storeProfile(sync, account, {
      kind: 'profile',
      id: work,
      version: 1,
      name: 'Work',
    });
    expect(listed(await relaunch().refreshPrivateSync())).toStrictEqual([
      { id: work, name: 'Office' },
      { id: home, name: 'Home', pending: true },
    ]);
  });
});

describe('mail profile capability fence', () => {
  // The account's other Trusted Device, still running a client from before Mail Profiles.
  const withOlderClient = async () => {
    const context = await connected();
    const older: {
      installation: string;
      registeredAt: number;
      epoch: number;
      mailProfiles?: number;
    } = {
      installation: 'older-client',
      registeredAt: 0,
      epoch: 1,
    };
    context.keysOf().devices.set('device-older-client', older);
    return { ...context, older, store: createRegistration(context.vault) };
  };

  it('keeps Profiles unpublished until every Trusted Device can keep them apart, and reports each refusal', async () => {
    expect.hasAssertions();
    const { store, older, sync, mailboxId, keysOf } = await withOlderClient();
    const errors = vi.spyOn(console, 'error').mockReturnValue(undefined);

    await store.createProfile('Work');
    expect(store.getSnapshot().profileFailure).toBe('upgrade-required');
    expect(listed(store.getSnapshot().snapshot)).toStrictEqual([]);
    expect(storedProfiles(sync, account)).toStrictEqual([]);

    // Once the other device upgrades, the Profile publishes and the store reports later refusals
    // by their reason.
    older.mailProfiles = 1;
    await store.createProfile('Work');
    expect(store.getSnapshot().profileFailure).toBeUndefined();
    const { id } = profileNamed(store.getSnapshot().snapshot, 'Work');
    expect(storedProfiles(sync, account)).toStrictEqual([
      { kind: 'profile', id, version: 1, name: 'Work' },
    ]);
    await store.moveMailbox(await mailboxId(), id);
    expect(owners(store.getSnapshot().snapshot)).toStrictEqual([id]);
    await store.removeProfile(id);
    expect(store.getSnapshot().profileFailure).toBe('profile-in-use');
    // A returning older build and a newly joined incompatible device do not block undo.
    older.mailProfiles = 0;
    keysOf().devices.set('device-new-client', {
      installation: 'new-client',
      registeredAt: 0,
      epoch: 1,
    });
    await store.moveMailbox(await mailboxId(), defaultProfile);
    expect(owners(store.getSnapshot().snapshot)).toStrictEqual([
      defaultProfile,
    ]);
    await store.removeProfile(id);
    expect(store.getSnapshot().profileFailure).toBeUndefined();
    expect(listed(store.getSnapshot().snapshot)).toStrictEqual([]);
    expect(errors).not.toHaveBeenCalled();
  });

  it('retains fenced removal through relaunch and a delayed first publication', async () => {
    expect.hasAssertions();
    const { flow, vault, keysOf, relaunch, sync } = await connected();
    const { flow: interrupted, publish } = delayPublication(vault);
    const { id } = profileNamed(
      await interrupted.createProfile('Work'),
      'Work',
    );
    const older = { installation: 'older-client', registeredAt: 0, epoch: 1 };
    keysOf().devices.set('device-older-client', older);

    await flow.removeProfile(id);
    const reopened = relaunch();
    expect(listed(await reopened.restore())).toStrictEqual([]);
    keysOf().devices.delete('device-older-client');
    await publish();
    expect(listed(await reopened.refreshPrivateSync())).toStrictEqual([]);
    expect(listed(await reopened.refreshPrivateSync())).toStrictEqual([]);
    expect(storedProfiles(sync, account)).toContainEqual({
      kind: 'profile',
      id,
      version: 2,
    });
  });

  it('keeps a raced first publication pending without logging an expected fence as an error', async () => {
    expect.hasAssertions();
    const { store, older, sync } = await withOlderClient();
    const errors = vi.spyOn(console, 'error').mockReturnValue(undefined);
    older.mailProfiles = 1;
    sync.beforePut = () => {
      older.mailProfiles = 0;
      sync.beforePut = undefined;
    };
    await store.createProfile('Work');
    expect(profileNamed(store.getSnapshot().snapshot, 'Work').pending).toBe(
      true,
    );
    expect(storedProfiles(sync, account)).toStrictEqual([]);
    expect(errors).not.toHaveBeenCalled();
  });

  const latePublicationAfterRemoval = async () => {
    const context = await connected();
    const { flow, vault, keysOf, sync, connection } = context;
    const { flow: interrupted, publish } = delayPublication(vault);
    const { id } = profileNamed(
      await interrupted.createProfile('Work'),
      'Work',
    );
    keysOf().devices.set('device-older-client', {
      installation: 'older-client',
      registeredAt: 0,
      epoch: 1,
    });
    await flow.removeProfile(id);
    keysOf().devices.delete('device-older-client');
    await publish();
    const { epoch } = connection();
    if (epoch === undefined) {
      throw new Error('No connection epoch');
    }
    // Another device's move also rewrites the delayed Profile in the same transaction.
    storeProfile(sync, account, {
      kind: 'profile',
      id,
      name: 'Work',
      version: 2,
    });
    return { ...context, id, epoch };
  };

  it('cancels a fenced removal for a live connection despite unrelated unreadable records', async () => {
    expect.hasAssertions();
    const { relaunch, sync, record, records, mailboxId, put, id, epoch } =
      await latePublicationAfterRemoval();
    storeProfile(sync, account, {
      kind: 'mailbox',
      record: record(),
      epoch,
      profile: id,
      version: 1,
    });
    const unrelated = unreadableProfile(sync);
    put(undefined, 'other-subject');
    const reopened = relaunch();
    const refreshed = await reopened.refreshPrivateSync();
    expect(owners(refreshed)).toStrictEqual([id]);
    expect(listed(refreshed)).toStrictEqual([{ id, name: 'Work' }]);
    expect(storedProfiles(sync, account)).toContainEqual({
      kind: 'profile',
      id,
      name: 'Work',
      version: 2,
    });
    // The cancelled intent must not delete the Profile when the connection later leaves it.
    await reopened.moveMailbox(await mailboxId(), defaultProfile);
    records().delete(unrelated);
    records().delete(record('other-subject'));
    expect(listed(await relaunch().refreshPrivateSync())).toStrictEqual([
      { id, name: 'Work' },
    ]);
  });

  it('cancels a fenced removal when a delayed Profile owns an unknown connection', async () => {
    expect.hasAssertions();
    const { relaunch, sync, id, epoch } = await latePublicationAfterRemoval();
    storeProfile(sync, account, {
      kind: 'mailbox',
      record: 'mailbox.remote-unknown',
      epoch,
      profile: id,
      version: 1,
    });
    expect(listed(await relaunch().refreshPrivateSync())).toStrictEqual([
      { id, name: 'Work' },
    ]);
    expect(storedProfiles(sync, account)).toContainEqual({
      kind: 'profile',
      id,
      name: 'Work',
      version: 2,
    });
  });

  it('keeps a fenced removal while unrelated records cannot be read, then removes the Profile', async () => {
    expect.hasAssertions();
    const { relaunch, sync, put, records, record, id } =
      await latePublicationAfterRemoval();
    // Another connection's description that this device cannot open says nothing about this Profile.
    put(undefined, 'other-subject');
    expect(listed(await relaunch().refreshPrivateSync())).toStrictEqual([]);
    records().delete(record('other-subject'));
    expect(listed(await relaunch().refreshPrivateSync())).toStrictEqual([]);
    expect(storedProfiles(sync, account)).toContainEqual({
      kind: 'profile',
      id,
      version: 3,
    });
  });

  it('drops a Profile named offline that the fence never let publish', async () => {
    expect.hasAssertions();
    const { store, sync } = await withOlderClient();
    sync.offline = true;
    await store.createProfile('Work');
    const { id } = profileNamed(store.getSnapshot().snapshot, 'Work');
    sync.offline = false;

    await store.removeProfile(id);
    expect(store.getSnapshot().profileFailure).toBeUndefined();
    expect(listed(store.getSnapshot().snapshot)).toStrictEqual([]);
    expect(storedProfiles(sync, account)).toStrictEqual([]);
  });
});

describe('removing a Mail Profile with its mailboxes', () => {
  it('names offline as the cause when a move cannot reach Private Sync', async () => {
    expect.hasAssertions();
    const context = await connected();
    const store = createRegistration(context.vault);
    await store.createProfile('Work');
    const work = profileNamed(store.getSnapshot().snapshot, 'Work').id;
    const mailbox = await context.mailboxId();
    context.sync.offline = true;
    await store.moveMailbox(mailbox, work);
    expect(store.getSnapshot().profileFailure).toBe('offline');
    expect(owners(store.getSnapshot().snapshot)).toStrictEqual([
      defaultProfile,
    ]);
  });

  it('keeps the Primary Profile mailboxes when its removal is refused', async () => {
    expect.hasAssertions();
    const context = await connected();
    const store = createRegistration(context.vault);
    await store.restore();
    const before = mailboxesOf(store.getSnapshot().snapshot);
    expect(before).toHaveLength(1);
    await store.removeProfile(
      defaultProfile,
      before.map(({ id }) => id),
    );
    expect(store.getSnapshot().profileFailure).toBe('failed');
    expect(mailboxesOf(store.getSnapshot().snapshot)).toStrictEqual(before);
  });

  it('publishes completed mailbox removals when a later removal fails, so retry can finish', async () => {
    expect.hasAssertions();
    const context = await connected();
    const store = createRegistration(context.vault);
    await store.createProfile('Work');
    const work = profileNamed(store.getSnapshot().snapshot, 'Work').id;
    const mailbox = await context.mailboxId();
    await store.moveMailbox(mailbox, work);
    await store.createProfile('Family');
    const family = profileNamed(store.getSnapshot().snapshot, 'Family').id;
    // A local read can fail after the confirmed connection has already been removed.
    const failing = createRegistration({
      ...context.vault,
      removeMailbox: async (id) => {
        await context.vault.removeMailbox(id);
        throw new Error('Synthetic lost removal reply');
      },
    });
    await failing.restore();
    await failing.removeProfile(work, [mailbox]);
    expect(failing.getSnapshot().profileFailure).toBe('failed');
    expect(mailboxesOf(failing.getSnapshot().snapshot)).toStrictEqual([]);
    expect(listed(failing.getSnapshot().snapshot)).toContainEqual({
      id: work,
      name: 'Work',
    });
    await failing.removeProfile(work, [mailbox]);
    expect(failing.getSnapshot().profileFailure).toBeUndefined();
    expect(listed(failing.getSnapshot().snapshot)).toStrictEqual([
      { id: family, name: 'Family' },
    ]);
  });

  it('removes the confirmed mailboxes, then the Profile, and keeps one moved away meanwhile', async () => {
    expect.hasAssertions();
    const context = await connected();
    const store = createRegistration(context.vault);
    await store.createProfile('Work');
    const work = profileNamed(store.getSnapshot().snapshot, 'Work').id;
    const mailbox = await context.mailboxId();

    // Confirmed while Work owned it, then moved back before the removal ran.
    await store.moveMailbox(mailbox, work);
    await store.moveMailbox(mailbox, defaultProfile);
    await store.removeProfile(work, [mailbox]);
    expect(store.getSnapshot().profileFailure).toBeUndefined();
    expect(listed(store.getSnapshot().snapshot)).toStrictEqual([]);
    expect(owners(store.getSnapshot().snapshot)).toStrictEqual([
      defaultProfile,
    ]);

    // A mailbox moved in unconfirmed keeps the Profile and its mailbox.
    await store.createProfile('Home');
    const home = profileNamed(store.getSnapshot().snapshot, 'Home').id;
    await store.moveMailbox(mailbox, home);
    await store.removeProfile(home);
    expect(store.getSnapshot().profileFailure).toBe('profile-in-use');
    expect(owners(store.getSnapshot().snapshot)).toStrictEqual([home]);

    await store.removeProfile(home, [mailbox]);
    expect(store.getSnapshot().profileFailure).toBeUndefined();
    expect(listed(store.getSnapshot().snapshot)).toStrictEqual([]);
    expect(mailboxesOf(decode(store.getSnapshot().snapshot))).toStrictEqual([]);
  });
});
