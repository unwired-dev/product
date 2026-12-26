import type { createSyntheticGmail } from '@private-email/mail-core/testing/gmail-mailbox';

/* oxlint-disable typescript/prefer-readonly-parameter-types -- Helpers drive the live Inbox and its synthetic mailbox. */
import { createImapInbox } from '@private-email/mail-core/imap-inbox';
import { createInboxStore } from '@private-email/mail-core/inbox-store';
import { createSyntheticImap } from '@private-email/mail-core/testing/imap-mailbox';

import { ready } from './expectations.ts';

type Inbox = ReturnType<typeof createInboxStore>;
type InboxStoreInput = Parameters<typeof createInboxStore>;
type NativeImap = Parameters<typeof createImapInbox>[0];

// Stop background work before the signed storage process's earlier-registered teardown closes it.
export const createInbox = (...args: InboxStoreInput) => {
  const inbox = createInboxStore(...args);
  onTestFinished(() => {
    inbox.forget();
  });
  return inbox;
};
export const createMicrosoft = (native: InboxStoreInput[0]) =>
  createInbox(native, { provider: 'microsoft-graph' });

export const backfilled = async (inbox: Inbox) => {
  await vi.waitFor(
    () => {
      expect(ready(inbox.getSnapshot()).history?.complete).toBe(true);
    },
    { timeout: 60_000, interval: 1 },
  );
};

// Loaded, with its history downloaded.
export const synchronized = async (inbox: Inbox) => {
  await inbox.load();
  await backfilled(inbox);
  return inbox;
};

// Mail from `start` on, so the Inbox's cached messages leave older mail to the history segments.
export const filler = (
  gmail: ReturnType<typeof createSyntheticGmail>,
  count: number,
  start: number,
) =>
  Array.from({ length: count }, (_, index) =>
    gmail.deliver({ at: start + index * 1000 }),
  );

// An IMAP server with a Sent folder in `sentRoles` and an Archive folder.
export const createServer = (sentRoles = ['sent']) => {
  const imap = createSyntheticImap();
  imap.addFolder('Sent', sentRoles);
  imap.addFolder('Archive', ['archive']);
  return imap;
};
export const createImap = (native: NativeImap) => {
  const inbox = createImapInbox(native);
  onTestFinished(() => {
    inbox.forget();
  });
  return inbox;
};
export const opened = async (
  native: NativeImap,
  ...folders: readonly string[]
) => {
  const inbox = createImap(native);
  await inbox.load();
  for (const folder of folders) {
    await inbox.openFolder(folder);
  }
  return inbox;
};
