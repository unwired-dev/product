import type { Draft, DraftsState } from '../src/drafts.ts';
import type { RegistrationSnapshot } from '../src/registration.ts';
import type { SyntheticProductSync } from '../src/testing/drafts.ts';

import { assetsOf, createDrafts, draftOf } from '../src/drafts.ts';
import { createSyntheticDrafts } from '../src/testing/drafts.ts';

export const alex = { id: 'connection-alex', address: 'alex@example.invalid' };

export const connected = (
  productAccountId: string,
  patch: Readonly<{
    address?: string;
    epoch?: string | undefined;
    profile?: string;
  }> = {},
): RegistrationSnapshot => ({
  kind: 'connected',
  productAccountId,
  signInProvider: 'google',
  mailboxes: JSON.stringify([{ ...alex, state: 'connected', ...patch }]),
});

export const ready = (state: DraftsState) => {
  if (state.kind !== 'ready') {
    throw new Error(`Expected ready Drafts, received ${state.kind}`);
  }
  return state;
};

export const present = <T>(value: T | undefined, what: string): T => {
  if (value === undefined) {
    throw new Error(`Expected ${what}`);
  }
  return value;
};

// One enrolled device of `productAccountId` with its own encrypted Draft storage. Automatic
// synchronization waits a minute, so each scenario decides when a device synchronizes.
export async function device(
  server: Readonly<SyntheticProductSync>,
  productAccountId = 'account-a',
  name = 'this-device',
) {
  let snapshot: RegistrationSnapshot = connected(productAccountId);
  const listeners = new Set<() => void>();
  const registration = {
    getSnapshot: () => ({ snapshot, busy: false, failed: false }),
    resume: () => Promise.resolve(),
    subscribe: (listener: () => void) => {
      listeners.add(listener);
      return () => listeners.delete(listener);
    },
  };
  const storage = createSyntheticDrafts(() => productAccountId, {
    server,
    device: name,
  });
  const open = async () => {
    const store = createDrafts(storage.native, registration, {
      native: present(storage.sync, 'Draft sync'),
      delay: 60_000,
    });
    await store.load();
    return store;
  };
  let drafts = await open();
  const change = (next: RegistrationSnapshot) => {
    snapshot = next;
    for (const listener of listeners) {
      listener();
    }
  };
  return {
    storage,
    registration,
    change,
    get drafts() {
      return drafts;
    },
    // A relaunch reopens the same storage in a new process.
    relaunch: async () => {
      storage.relaunch();
      drafts = await open();
    },
    reconnect: async () => {
      change({ kind: 'signed-out' });
      change(connected(productAccountId));
      await drafts.load();
      await drafts.sync();
    },
    list: () => ready(drafts.getSnapshot()).drafts,
    draft: (id: string) =>
      present(draftOf(drafts.getSnapshot(), id), `Draft ${id}`),
  };
}

// Attaches an imported `notes.txt` to a Draft.
export const attachNotes = async (
  // oxlint-disable-next-line typescript/prefer-readonly-parameter-types -- The device's synthetic storage is mutable.
  phone: Awaited<ReturnType<typeof device>>,
  id: string,
  bytes: string,
) => {
  const uri = 'file:///notes.txt';
  phone.storage.addFile(uri, bytes);
  const notes = phone.drafts.prepare({ name: 'notes.txt', type: 'text/plain' });
  await phone.drafts.update(
    { ...phone.draft(id), attachments: [notes] },
    phone.draft(id),
  );
  await phone.drafts.importAsset(notes, { kind: 'file', uri });
  return notes;
};

// The complete asset `id` of a Draft, or a failed test.
export const complete = (draft: Draft, id: string | undefined) => {
  const asset = assetsOf(draft).find((each) => each.id === id);
  if (asset?.state !== 'complete') {
    throw new Error('Expected a complete asset');
  }
  return asset;
};
