import type { Draft } from '../src/drafts.ts';
import type { RegistrationSnapshot } from '../src/registration.ts';
import type { SyntheticProductSync } from '../src/testing/drafts.ts';

import { createMailboxes } from '../src/mailboxes.ts';
import { createOutbox } from '../src/outbox.ts';
import { boundaryOf } from '../src/outgoing-message.ts';
import { applyText, textOf } from '../src/semantic-document.ts';
import { createSyntheticProductSync } from '../src/testing/drafts.ts';
import {
  createSyntheticGmail,
  syntheticConnections,
} from '../src/testing/gmail-mailbox.ts';
import { alex, device } from './draft-sync-fixture.ts';
import { present } from './expectations.ts';

export type Device = Awaited<ReturnType<typeof device>>;

export const account = 'account-a';

// Two Standards-Based Mailbox Connections; each has its own IMAP and SMTP server.
export const work = {
  id: 'connection-work',
  address: 'alex@work.example.invalid',
};
export const home = {
  id: 'connection-home',
  address: 'alex@home.example.invalid',
};

// An IMAP connection as registration lists it, without a submission server unless `smtp`.
export const imapListed = (mailbox: Readonly<typeof work>, smtp: boolean) => {
  const { address: username } = mailbox;
  return {
    ...mailbox,
    provider: 'imap',
    state: 'connected',
    imap: { host: 'imap.example.invalid', port: 993, username },
    ...(smtp
      ? {
          smtp: {
            host: 'smtp.example.invalid',
            port: 465,
            security: 'tls',
            username,
          },
        }
      : {}),
  };
};
export const imapSnapshot = (
  smtp = true,
  mailboxes: ReadonlyArray<Readonly<typeof work>> = [work, home],
): RegistrationSnapshot => ({
  kind: 'connected',
  productAccountId: account,
  signInProvider: 'google',
  mailboxes: JSON.stringify(mailboxes.map((each) => imapListed(each, smtp))),
});

// The Outbox of a device that sends through `connections`, disposed once the test finishes.
export async function sendingFrom(
  // oxlint-disable-next-line typescript/prefer-readonly-parameter-types -- The device's synthetic storage is mutable.
  phone: Device,
  connections: Parameters<typeof createMailboxes>[0],
) {
  const mailboxes = createMailboxes(connections, phone.registration);
  await mailboxes.load();
  const open = () =>
    createOutbox({
      drafts: phone.drafts,
      mailboxes,
      registration: phone.registration,
      claims: phone.storage.delivery,
    });
  let outbox = open();
  onTestFinished(() => {
    outbox.dispose();
  });
  return {
    ...phone,
    mailboxes,
    get drafts() {
      return phone.drafts;
    },
    get outbox() {
      return outbox;
    },
    // A relaunch reopens storage and starts a new Outbox over it.
    relaunch: async () => {
      outbox.dispose();
      await phone.relaunch();
      outbox = open();
    },
  };
}

// A Trusted Device that sends through `gmail`, the mailbox every device of the account connects.
export const sender = async (
  server: Readonly<SyntheticProductSync>,
  gmail: Parameters<typeof syntheticConnections>[0][string],
  name: string,
) =>
  sendingFrom(
    await device(server, account, name),
    syntheticConnections({ [alex.id]: gmail }),
  );

// The clock every journey of a suite runs on, set to `start` before each test. Call it at the top
// of the file.
export const controlledClock = (start: number) => {
  const clock = { now: start };
  // oxlint-disable-next-line vitest/no-hooks -- Every journey runs on the same controlled clock.
  beforeEach(() => {
    vi.useFakeTimers({ toFake: ['Date'] });
    clock.now = start;
    vi.setSystemTime(start);
  });
  // oxlint-disable-next-line vitest/no-hooks -- Every journey runs on the same controlled clock.
  afterEach(() => {
    vi.useRealTimers();
  });
  const later = (milliseconds: number) => {
    clock.now += milliseconds;
    vi.setSystemTime(clock.now);
  };
  return { clock, later };
};

// Synthetic Gmail and Product Sync shared by the account's devices. Gmail reads each sent file's
// bytes from whichever device's Draft storage holds them, as that device's native code would.
export function sharedAccount(
  ...devices: ReadonlyArray<() => Readonly<Device> | undefined>
) {
  // oxlint-disable-next-line node/no-sync -- This synchronous in-memory fixture performs no I/O.
  const server = createSyntheticProductSync();
  const gmail = createSyntheticGmail({
    assets: (id, digest) =>
      devices
        .map((each) => each()?.storage.bytesOf(account, id, digest))
        .find((bytes) => bytes !== undefined),
  });
  return { server, gmail };
}

export const write = (draft: Draft, text: string): Draft => ({
  ...draft,
  body: applyText(textOf(draft.body), text).document,
});

// A Draft with recipients and a subject, ready to send.
export async function addressed(
  phone: Readonly<{
    draft: Device['draft'];
    drafts: Readonly<Pick<Device['drafts'], 'create' | 'update'>>;
  }>,
  text = 'See you there',
) {
  const id = present(await phone.drafts.create(alex), 'a new Draft');
  const created = phone.draft(id);
  await phone.drafts.update(
    {
      ...write(created, text),
      to: [{ name: 'Sam Lee', address: 'sam@example.invalid' }],
      subject: 'Lunch',
    },
    created,
  );
  return id;
}

// Gives the Draft one imported file, notes.txt, and returns it.
export async function attachNotes(
  phone: Readonly<{
    draft: Device['draft'];
    drafts: Readonly<
      Pick<Device['drafts'], 'importAsset' | 'prepare' | 'update'>
    >;
    storage: Readonly<Pick<Device['storage'], 'addFile'>>;
  }>,
  id: string,
) {
  const draft = phone.draft(id);
  phone.storage.addFile('file:///notes.txt', 'notes');
  const notes = phone.drafts.prepare({ name: 'notes.txt', type: 'text/plain' });
  await phone.drafts.update({ ...draft, attachments: [notes] }, draft);
  await phone.drafts.importAsset(notes, {
    kind: 'file',
    uri: 'file:///notes.txt',
  });
  return notes;
}

type Gmail = ReturnType<typeof sharedAccount>['gmail'];

// A second Sent copy with the marker of the admitted message, which makes the evidence that Gmail
// accepted it ambiguous.
export function conflictingSent(
  gmail: Readonly<Pick<Gmail, 'deliver' | 'label'>>,
  drafts: Readonly<Pick<Device['drafts'], 'getOutbox'>>,
) {
  const { message } = present(drafts.getOutbox()[0], 'admitted message');
  const boundary = present(boundaryOf(message.segments), 'MIME boundary');
  const other = gmail.deliver({
    headers: {
      'Content-Type': `multipart/alternative; boundary="${boundary}"`,
    },
  });
  gmail.label(other, 'SENT');
  return other;
}

// How many times Gmail was asked for its newest Sent messages.
export const sentLists = (
  gmail: Readonly<{
    requests: ReadonlyArray<
      Readonly<{ path: string; query: Readonly<Pick<URLSearchParams, 'get'>> }>
    >;
  }>,
) =>
  gmail.requests.filter(
    ({ path, query }) =>
      path === 'messages' && query.get('labelIds') === 'SENT',
  ).length;
