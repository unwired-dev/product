import { format } from 'node:util';

import type { SendCheck } from '@private-email/mail-core/outbox';

import * as Schema from 'effect/Schema';
import PostalMime from 'postal-mime';

import type { Draft } from '../src/drafts.ts';
import type { Device } from './outbox-fixture.ts';

import { createDrafts, draftsOf, profileDrafts } from '../src/drafts.ts';
import { threadMessages } from '../src/inbox-store.ts';
import { createMailboxes } from '../src/mailboxes.ts';
import { createOutbox, undoSendWindow } from '../src/outbox.ts';
import {
  insertImage,
  plainText,
  textOf,
  toggleMark,
} from '../src/semantic-document.ts';
import { syntheticConnections } from '../src/testing/gmail-mailbox.ts';
import { alex, device, present } from './draft-sync-fixture.ts';
import {
  account,
  addressed,
  sender,
  sharedAccount,
  write,
} from './outbox-fixture.ts';

const parseJson = Schema.decodeSync(
  Schema.fromJsonString(Schema.Record(Schema.String, Schema.Unknown)),
);

// Places a mailbox change at one controlled external boundary of delivery.
async function renameDuring(
  phase: 'queued' | 'claim' | 'handoff',
  sending: Awaited<ReturnType<typeof sender>>,
  rename: () => Promise<void>,
) {
  const delivery = present(sending.storage.delivery, 'delivery claims');
  const claim = delivery.claimDraftDelivery;
  const claims = vi
    .spyOn(delivery, 'claimDraftDelivery')
    .mockImplementation(async (...args) => {
      const reply = await claim(...args);
      if (phase === 'claim') {
        await rename();
      }
      return reply;
    });
  if (phase === 'queued') {
    await rename();
  }
  if (phase === 'handoff') {
    const commit = sending.storage.native.commitDrafts;
    vi.spyOn(sending.storage.native, 'commitDrafts').mockImplementation(
      async (...args) => {
        const reply = await commit(...args);
        if (args[2].document.includes('"state":"sending"')) {
          await rename();
        }
        return reply;
      },
    );
  }
  return claims;
}

// The controlled clock every journey runs on.
const clock = { now: 0 };
const later = (milliseconds: number) => {
  clock.now += milliseconds;
  vi.setSystemTime(clock.now);
};

describe('sending a Draft through the Outbox', () => {
  // oxlint-disable-next-line vitest/no-hooks -- Every journey runs on the same controlled clock.
  beforeEach(() => {
    vi.useFakeTimers({ toFake: ['Date'] });
    clock.now = Date.UTC(2026, 9, 9, 12);
    vi.setSystemTime(clock.now);
  });
  // oxlint-disable-next-line vitest/no-hooks -- Every journey runs on the same controlled clock.
  afterEach(() => {
    vi.useRealTimers();
  });

  /* oxlint-disable vitest/max-expects -- Each journey proves one delivery path end to end. */
  it('sends a formatted reply with its files once after the Undo Send Window, claimed by this device', async () => {
    expect.hasAssertions();
    let phone: Device | undefined = undefined;
    let mac: Device | undefined = undefined;
    const { server, gmail } = sharedAccount(
      () => phone,
      () => mac,
    );
    const subject = 'Plán na říjen';
    const thread = 'a7';
    const original = gmail.deliver({
      from: 'Sam Lee <sam@example.invalid>',
      subject,
      thread,
      headers: { 'Message-ID': '<m-1@example.invalid>' },
    });
    const other = gmail.deliver({ subject });
    const sending = await sender(server, gmail, 'phone');
    const { inbox } = present(sending.mailboxes.getSnapshot()[0], 'the Inbox');
    phone = sending;
    mac = await device(server, account, 'mac');
    const id = present(await sending.drafts.create(alex), 'a new Draft');
    const created = sending.draft(id);
    sending.storage.addFile('file:///plan.pdf', 'quarterly plan bytes');
    sending.storage.addFile('file:///chart.png', 'chart bytes');
    const plan = sending.drafts.prepare({
      name: 'plán.pdf',
      type: 'application/pdf',
    });
    const chart = sending.drafts.prepare({
      name: 'chart.png',
      type: 'image/png',
    });
    const written = write(created, 'Numbers attached');
    const body = toggleMark(
      insertImage(textOf(written.body), { start: 16, end: 16 }, chart).document,
      { start: 0, end: 7 },
      'bold',
    );
    await sending.drafts.update(
      {
        ...written,
        to: [{ name: 'Sam Lee', address: 'sam@example.invalid' }],
        cc: [{ name: 'Žofie', address: 'zofie@example.invalid' }],
        bcc: [{ address: 'audit@example.invalid' }],
        subject: `Re: ${subject}`,
        body,
        attachments: [plan],
        response: {
          kind: 'reply',
          message: original,
          thread: { connection: alex.id, id: thread },
          inReplyTo: '<m-1@example.invalid>',
          references: ['<m-0@example.invalid>', '<m-1@example.invalid>'],
        },
        quoted: [
          { kind: 'paragraph', spans: [{ text: 'On Monday Sam wrote:' }] },
          { kind: 'quote', spans: [{ text: 'Can you send the numbers?' }] },
        ],
      },
      created,
    );
    await sending.drafts.importAsset(plan, {
      kind: 'file',
      uri: 'file:///plan.pdf',
    });
    await sending.drafts.importAsset(chart, {
      kind: 'file',
      uri: 'file:///chart.png',
    });
    await sending.drafts.sync();
    await mac.drafts.sync();
    expect(mac.list().map((draft) => draft.id)).toStrictEqual([id]);
    const shown = sending.draft(id);

    await expect(
      sending.outbox.send(() => sending.draft(id)),
    ).resolves.toBeUndefined();

    // Admission removes the Draft and keeps the exact message in the Outbox, cancellable.
    expect(sending.list()).toStrictEqual([]);
    expect(sending.drafts.getOutbox()).toStrictEqual([
      {
        id,
        draft: shown,
        message: expect.objectContaining({
          segments: expect.any(Array),
          size: expect.any(Number),
          threadId: thread,
        }),
        sendAt: clock.now + undoSendWindow,
        state: 'waiting',
        epoch: 'legacy',
      },
    ]);
    expect(
      parseJson(present(sending.storage.stored(), 'stored Drafts').document)
        .outbox,
    ).toStrictEqual(sending.drafts.getOutbox());
    later(undoSendWindow - 1);
    await sending.outbox.process();
    expect(gmail.sends).toStrictEqual([]);
    expect(server.claimsOf(account).size).toBe(0);
    await expect(inbox.findThread(original)).resolves.toBe('complete');
    expect(threadMessages(inbox.getSnapshot(), original)).toMatchObject([
      { id: original },
    ]);

    later(1);
    await sending.outbox.process();

    // One send, claimed by this device under an identifier that names no content.
    expect(gmail.sends).toHaveLength(1);
    expect([...server.claimsOf(account)]).toStrictEqual([
      [`draft-delivery.${id}`, 'phone'],
    ]);
    const [sent] = gmail.sends;
    expect(sent?.threadId).toBe(thread);
    expect(sent?.raw).toContain('Date: Fri, 09 Oct 2026 12:00:00 +0000');
    expect(sending.drafts.getOutbox()).toStrictEqual([]);
    expect(
      parseJson(present(sending.storage.stored(), 'stored Drafts').document),
    ).toMatchObject({ sent: [{ id, message: sent?.id, sentAt: clock.now }] });
    expect(sending.storage.stored()?.document).not.toContain('"outbox"');
    expect(sending.storage.assets()).toStrictEqual([]);

    await expect(inbox.findThread(original)).resolves.toBe('complete');
    const refreshed = inbox.getSnapshot();
    expect(threadMessages(refreshed, original)).toMatchObject([
      { id: sent?.id, labels: ['SENT'] },
      { id: original },
    ]);
    expect(refreshed).toMatchObject({
      messages: [{ id: other }, { id: original }],
    });

    const message = await PostalMime.parse(present(sent, 'a send').raw, {
      attachmentEncoding: 'utf8',
    });
    expect(message.from).toStrictEqual({ address: alex.address, name: '' });
    expect(message.to).toStrictEqual([
      { address: 'sam@example.invalid', name: 'Sam Lee' },
    ]);
    expect(message.cc).toStrictEqual([
      { address: 'zofie@example.invalid', name: 'Žofie' },
    ]);
    expect(message.bcc).toStrictEqual([
      { address: 'audit@example.invalid', name: '' },
    ]);
    expect(message.subject).toBe('Re: Plán na říjen');
    expect(message.inReplyTo).toBe('<m-1@example.invalid>');
    expect(message.references).toBe(
      '<m-0@example.invalid> <m-1@example.invalid>',
    );
    expect(message.html).toContain('<strong>Numbers</strong>');
    expect(message.html).toContain(
      `<img src="cid:${chart.id}@unwired.invalid" alt="chart.png">`,
    );
    expect(message.html).toContain(
      '<blockquote><p>Can you send the numbers?</p></blockquote>',
    );
    expect(message.text).toBe(
      'Numbers attached[chart.png]\nOn Monday Sam wrote:\n> Can you send the numbers?',
    );
    const files = message.attachments.map((file) => ({
      filename: file.filename,
      mimeType: file.mimeType,
      disposition: file.disposition,
      contentId: file.contentId,
      content: file.content,
    }));
    expect(files).toStrictEqual([
      {
        filename: 'chart.png',
        mimeType: 'image/png',
        disposition: 'inline',
        contentId: `<${chart.id}@unwired.invalid>`,
        content: 'chart bytes',
      },
      {
        filename: 'plán.pdf',
        mimeType: 'application/pdf',
        disposition: 'attachment',
        contentId: undefined,
        content: 'quarterly plan bytes',
      },
    ]);

    // The sent Draft is gone on every device, and a later pass sends nothing again.
    await sending.drafts.sync();
    await mac.drafts.sync();
    expect(mac.list()).toStrictEqual([]);
    await sending.outbox.process();
    expect(gmail.sends).toHaveLength(1);
    sending.outbox.dispose();
  });

  it('writes a full-length MIME boundary when the random value is short', async () => {
    expect.hasAssertions();
    let phone: Device | undefined = undefined;
    const { server, gmail } = sharedAccount(() => phone);
    const sending = await sender(server, gmail, 'phone');
    phone = sending;
    const id = await addressed(sending);
    // 0.5 is "0.i" in base 36: a boundary sliced from it would be one character long.
    const random = vi.spyOn(Math, 'random').mockReturnValue(0.5);
    await sending.outbox.send(() => sending.draft(id));
    random.mockRestore();
    later(undoSendWindow);
    await sending.outbox.process();
    expect(gmail.sends[0]?.raw).toContain('boundary="=_iiiiiiiiiiii_');
    sending.outbox.dispose();
  });

  it('returns the same usable Draft with Undo before anything is claimed or sent', async () => {
    expect.hasAssertions();
    let phone: Device | undefined = undefined;
    let mac: Device | undefined = undefined;
    const { server, gmail } = sharedAccount(
      () => phone,
      () => mac,
    );
    const sending = await sender(server, gmail, 'phone');
    phone = sending;
    mac = await device(server, account, 'mac');
    const id = await addressed(sending);
    await sending.drafts.sync();
    const shown = sending.draft(id);
    await sending.outbox.send(() => sending.draft(id));
    // Another device stops listing the Draft once this one synchronizes.
    await sending.drafts.sync();
    await mac.drafts.sync();
    expect(mac.list()).toStrictEqual([]);

    later(undoSendWindow - 1);
    await expect(sending.outbox.undo(id)).resolves.toBe(id);
    later(undoSendWindow);
    await sending.outbox.process();

    expect(gmail.sends).toStrictEqual([]);
    expect(server.claimsOf(account).size).toBe(0);
    expect(sending.drafts.getOutbox()).toStrictEqual([]);
    expect(sending.draft(id)).toStrictEqual({
      ...shown,
      updatedAt: clock.now - undoSendWindow,
    });
    // The returned Draft continues everywhere and can be edited and sent again.
    await sending.drafts.sync();
    await mac.drafts.sync();
    expect(mac.list().map((draft) => draft.id)).toStrictEqual([id]);
    await sending.relaunch();
    expect(sending.draft(id).subject).toBe('Lunch');
    await expect(
      sending.outbox.send(() => sending.draft(id)),
    ).resolves.toBeUndefined();
    later(undoSendWindow);
    await sending.outbox.process();
    expect(gmail.sends).toHaveLength(1);
    sending.outbox.dispose();
  });

  it('lets only one of two devices sending the same Draft submit it', async () => {
    expect.hasAssertions();
    let phone: Device | undefined = undefined;
    let mac: Device | undefined = undefined;
    const { server, gmail } = sharedAccount(
      () => phone,
      () => mac,
    );
    const first = await sender(server, gmail, 'phone');
    const second = await sender(server, gmail, 'mac');
    phone = first;
    mac = second;
    const id = await addressed(first);
    await first.drafts.sync();
    await second.drafts.sync();
    // Each device sends before learning of the other's Send.
    await first.outbox.send(() => first.draft(id));
    await second.outbox.send(() => second.draft(id));
    later(undoSendWindow);

    await Promise.all([first.outbox.process(), second.outbox.process()]);

    expect(gmail.sends).toHaveLength(1);
    const outboxes = [first.drafts.getOutbox(), second.drafts.getOutbox()];
    const refused = present(
      outboxes.find((outbox) => outbox.length > 0),
      'the refused device',
    );
    expect(outboxes.filter((outbox) => outbox.length === 0)).toHaveLength(1);
    expect(refused).toMatchObject([
      { id, state: 'failed', problem: 'claimed' },
    ]);
    // Its content returns as a new Draft, apart from the claimed identity.
    const loser = present(
      [first, second].find((each) => each.drafts.getOutbox().length > 0),
      'the refused device',
    );
    // Try Again never sends what the other device may have sent.
    await expect(loser.outbox.retry(id)).resolves.toStrictEqual({
      refusal: 'unavailable',
    });
    const restored = await loser.outbox.undo(id);
    expect(restored).not.toBe(id);
    expect(loser.draft(String(restored)).subject).toBe('Lunch');
    await loser.outbox.process();
    expect(gmail.sends).toHaveLength(1);
    first.outbox.dispose();
    second.outbox.dispose();
  });

  it('admits the editor conflict copy when synchronization rebinds it during asset verification', async () => {
    expect.hasAssertions();
    const { server, gmail } = sharedAccount();
    const sending = await sender(server, gmail, 'phone');
    const checked = Promise.withResolvers<undefined>();
    const resume = Promise.withResolvers<undefined>();
    try {
      const mac = await device(server, account, 'mac');
      const id = await addressed(sending);
      const created = sending.draft(id);
      sending.storage.addFile('file:///notes.txt', 'notes');
      const notes = sending.drafts.prepare({
        name: 'notes.txt',
        type: 'text/plain',
      });
      await sending.drafts.update(
        { ...created, attachments: [notes] },
        created,
      );
      await sending.drafts.importAsset(notes, {
        kind: 'file',
        uri: 'file:///notes.txt',
      });
      await sending.drafts.sync();
      await mac.drafts.sync();
      const original = sending.draft(id);
      let shown = { ...original, subject: 'Phone version' };
      await sending.drafts.update(shown, original, (moved) => {
        shown = { ...shown, id: moved, conflict: true };
      });
      await mac.drafts.update(
        { ...mac.draft(id), subject: 'Mac version' },
        mac.draft(id),
      );
      await mac.drafts.sync();
      const read = sending.storage.native.readDraftAsset;
      vi.spyOn(sending.storage.native, 'readDraftAsset').mockImplementationOnce(
        async (...args) => {
          checked.resolve(undefined);
          await resume.promise;
          return read(...args);
        },
      );
      const pending = sending.outbox.send(() => shown);
      await checked.promise;
      await sending.drafts.sync();
      expect(shown.id).not.toBe(id);
      resume.resolve(undefined);

      await expect(pending).resolves.toBeUndefined();

      expect(sending.list()).toMatchObject([{ id, subject: 'Mac version' }]);
      expect(sending.drafts.getOutbox()).toMatchObject([
        { id: shown.id, draft: { id: shown.id, subject: 'Phone version' } },
      ]);
      expect(sending.drafts.getOutbox()[0]?.message.segments).toContainEqual(
        expect.objectContaining({
          text: expect.stringContaining('Subject: Phone version'),
        }),
      );
      await sending.relaunch();
      expect(sending.list()).toMatchObject([{ id, subject: 'Mac version' }]);
      expect(sending.drafts.getOutbox()).toMatchObject([
        { id: shown.id, draft: { subject: 'Phone version' } },
      ]);
      expect(gmail.sends).toStrictEqual([]);
    } finally {
      resume.resolve(undefined);
      sending.outbox.dispose();
    }
  });

  it('keeps Undo retryable when its cancellation cannot be saved', async () => {
    expect.hasAssertions();
    const { server, gmail } = sharedAccount();
    const sending = await sender(server, gmail, 'phone');
    const id = await addressed(sending);
    await sending.outbox.send(() => sending.draft(id));
    sending.storage.failNextCommit('locked');

    await expect(sending.outbox.undo(id)).resolves.toBe(false);
    expect(sending.drafts.getOutbox()).toMatchObject([
      { id, state: 'waiting' },
    ]);
    expect(sending.list()).toStrictEqual([]);
    await expect(sending.outbox.undo(id)).resolves.toBe(id);
    await sending.relaunch();
    later(undoSendWindow);
    await sending.outbox.process();
    expect(gmail.sends).toStrictEqual([]);
    expect(sending.draft(id).subject).toBe('Lunch');
    sending.outbox.dispose();
  });

  it('timestamps Undo after rebasing onto a competing local writer', async () => {
    expect.hasAssertions();
    const { server, gmail } = sharedAccount();
    const sending = await sender(server, gmail, 'phone');
    try {
      const id = await addressed(sending);
      await sending.outbox.send(() => sending.draft(id));
      const other = createDrafts(sending.storage.native, sending.registration);
      await other.load();
      later(1000);
      const independent = present(await other.create(alex), 'another Draft');
      const open = sending.storage.native.openDrafts;
      vi.spyOn(sending.storage.native, 'openDrafts').mockImplementationOnce(
        () => {
          later(1000);
          return open();
        },
      );

      await expect(sending.outbox.undo(id)).resolves.toBe(id);

      expect(sending.draft(id).updatedAt).toBe(clock.now);
      expect(sending.list().map((draft) => draft.id)).toContain(independent);
      await sending.relaunch();
      expect(sending.draft(id).updatedAt).toBe(clock.now);
      expect(sending.drafts.getOutbox()).toStrictEqual([]);
      expect(gmail.sends).toStrictEqual([]);
    } finally {
      sending.outbox.dispose();
    }
  });

  it('lets only one local storage writer hand the same claimed message to Gmail', async () => {
    expect.hasAssertions();
    const { server, gmail } = sharedAccount();
    const sending = await sender(server, gmail, 'phone');
    const id = await addressed(sending);
    await sending.outbox.send(() => sending.draft(id));
    const drafts = createDrafts(sending.storage.native, sending.registration);
    await drafts.load();
    const mailboxes = createMailboxes(
      syntheticConnections({ [alex.id]: gmail }),
      sending.registration,
    );
    await mailboxes.load();
    const other = createOutbox({
      drafts,
      mailboxes,
      registration: sending.registration,
      claims: sending.storage.delivery,
    });
    later(undoSendWindow);

    await Promise.all([sending.outbox.process(), other.process()]);

    expect(gmail.sends).toHaveLength(1);
    await sending.relaunch();
    expect(sending.drafts.getOutbox()).toStrictEqual([]);
    sending.outbox.dispose();
    other.dispose();
  });

  it('keeps a message queued while its claim is unreachable or uncertain, then sends it once', async () => {
    expect.hasAssertions();
    let phone: Device | undefined = undefined;
    const { server, gmail } = sharedAccount(() => phone);
    const submit = vi.spyOn(gmail.native, 'gmailSend');
    const sending = await sender(server, gmail, 'phone');
    phone = sending;
    const id = await addressed(sending);
    await sending.outbox.send(() => sending.draft(id));
    const admitted = present(
      sending.drafts.getOutbox()[0],
      'the admitted message',
    ).message;
    server.setReachable(false);
    later(undoSendWindow);

    await sending.outbox.process();
    expect(sending.drafts.getOutbox()).toMatchObject([
      { id, state: 'queued', claim: 'requested', problem: 'offline' },
    ]);
    expect(gmail.sends).toStrictEqual([]);

    server.setReachable(true);
    server.loseNextClaimReply();
    await sending.outbox.process();
    // Convex took the claim but the reply was lost: nothing is sent without a confirmed claim.
    expect(gmail.sends).toStrictEqual([]);
    expect(sending.drafts.getOutbox()).toMatchObject([{ id, state: 'queued' }]);

    await sending.outbox.process();
    expect(gmail.sends).toHaveLength(1);
    expect(submit).toHaveBeenCalledWith(admitted, expect.anything());
    expect(sending.drafts.getOutbox()).toStrictEqual([]);
    sending.outbox.dispose();
  });

  it('keeps a message queued after an unexpected claim failure, logging only its diagnostic', async () => {
    expect.hasAssertions();
    const { server, gmail } = sharedAccount();
    const sending = await sender(server, gmail, 'phone');
    const id = await addressed(sending);
    await sending.outbox.send(() => sending.draft(id));
    const delivery = present(sending.storage.delivery, 'delivery claims');
    vi.spyOn(delivery, 'claimDraftDelivery').mockRejectedValueOnce(
      Object.assign(new Error('Claim failed for alex@example.com'), {
        code: 'synthetic-claim-failure',
      }),
    );
    const errors = vi.spyOn(console, 'error').mockReturnValue(undefined);
    later(undoSendWindow);

    await sending.outbox.process();
    expect(sending.drafts.getOutbox()).toMatchObject([
      { id, state: 'queued', claim: 'requested', problem: 'offline' },
    ]);
    expect(gmail.sends).toStrictEqual([]);
    const logged = errors.mock.calls.map((call) => format(...call)).join('\n');
    errors.mockRestore();
    expect(logged).toContain('Delivery claim failed:');
    expect(logged).toContain('unrecognized code');
    expect(logged).not.toContain('alex@example.com');

    await sending.outbox.process();
    expect(gmail.sends).toHaveLength(1);
    expect(sending.drafts.getOutbox()).toStrictEqual([]);
    sending.outbox.dispose();
  });

  it('does not resurrect a confirmed send when a stale recovery writer saves', async () => {
    expect.hasAssertions();
    const { server, gmail } = sharedAccount();
    const sending = await sender(server, gmail, 'phone');
    const id = await addressed(sending);
    await sending.outbox.send(() => sending.draft(id));
    const reply = Promise.withResolvers<undefined>();
    const submit = gmail.native.gmailSend;
    gmail.native.gmailSend = async (...args) => {
      await reply.promise;
      return submit(...args);
    };
    later(undoSendWindow);
    const processing = sending.outbox.process();
    await vi.waitFor(() => {
      expect(sending.drafts.getOutbox()).toMatchObject([{ state: 'sending' }]);
    });
    const recovering = createDrafts(
      sending.storage.native,
      sending.registration,
    );
    await recovering.load();
    expect(recovering.getOutbox()).toMatchObject([{ state: 'unknown' }]);
    reply.resolve(undefined);
    await processing;

    await expect(recovering.save()).resolves.toBe(true);
    expect(recovering.getOutbox()).toStrictEqual([]);
    await sending.relaunch();
    await sending.outbox.process();
    expect(sending.drafts.getOutbox()).toStrictEqual([]);
    expect(gmail.sends).toHaveLength(1);
    sending.outbox.dispose();
  });

  it('processes the Undo Send deadline automatically and stops scheduled work on disposal', async () => {
    expect.hasAssertions();
    vi.useFakeTimers();
    const { server, gmail } = sharedAccount();
    const sending = await sender(server, gmail, 'phone');
    const first = await addressed(sending);
    await sending.outbox.send(() => sending.draft(first));
    await vi.advanceTimersByTimeAsync(undoSendWindow - 1);
    expect(gmail.sends).toStrictEqual([]);
    await vi.advanceTimersByTimeAsync(1);
    expect(gmail.sends).toHaveLength(1);
    const second = await addressed(sending);
    await sending.outbox.send(() => sending.draft(second));
    sending.outbox.dispose();
    await vi.advanceTimersByTimeAsync(undoSendWindow);
    expect(gmail.sends).toHaveLength(1);
    expect(sending.drafts.getOutbox()).toMatchObject([
      { id: second, state: 'waiting' },
    ]);
  });

  it('hands a Send Now message to Gmail without the Undo Send Window', async () => {
    expect.hasAssertions();
    vi.useFakeTimers();
    const { server, gmail } = sharedAccount();
    const sending = await sender(server, gmail, 'phone');
    const id = await addressed(sending);
    await expect(
      sending.outbox.send(() => sending.draft(id), undefined, 0),
    ).resolves.toBeUndefined();
    expect(sending.drafts.getOutbox().map(({ state }) => state)).toStrictEqual([
      'queued',
    ]);
    await vi.advanceTimersByTimeAsync(0);
    expect(gmail.sends).toHaveLength(1);
    expect(sending.drafts.getOutbox()).toStrictEqual([]);
    sending.outbox.dispose();
  });

  it('delays retries when storage cannot record a deadline or claim refusal', async () => {
    expect.hasAssertions();
    vi.useFakeTimers();
    const { server, gmail } = sharedAccount();
    const sending = await sender(server, gmail, 'phone');
    const id = await addressed(sending);
    await sending.outbox.send(() => sending.draft(id));
    let writes = 0;
    const commit = sending.storage.native.commitDrafts;
    vi.spyOn(sending.storage.native, 'commitDrafts').mockImplementation(
      (...args) => {
        writes += 1;
        return commit(...args);
      },
    );
    sending.storage.setLocked(true);

    await vi.advanceTimersByTimeAsync(undoSendWindow + 10);

    expect(writes).toBe(1);
    expect(sending.drafts.getOutbox()).toMatchObject([
      { id, state: 'waiting' },
    ]);
    expect(gmail.sends).toStrictEqual([]);
    sending.storage.setLocked(false);
    await vi.advanceTimersByTimeAsync(29_989);
    expect(writes).toBe(1);
    await vi.advanceTimersByTimeAsync(1);
    expect(gmail.sends).toHaveLength(1);
    expect(sending.drafts.getOutbox()).toStrictEqual([]);

    // A refused claim also remains queued if storage cannot record its final state.
    const second = await addressed(sending);
    await sending.outbox.send(() => sending.draft(second));
    server.claim(account, `draft-delivery.${second}`, 'mac');
    const delivery = present(sending.storage.delivery, 'delivery claims');
    const claim = delivery.claimDraftDelivery;
    let requests = 0;
    const claims = vi
      .spyOn(delivery, 'claimDraftDelivery')
      .mockImplementation(async (...args) => {
        requests += 1;
        const reply = await claim(...args);
        sending.storage.setLocked(true);
        return reply;
      });
    await vi.advanceTimersByTimeAsync(undoSendWindow + 10);
    expect(requests).toBe(1);
    expect(sending.drafts.getOutbox()).toMatchObject([
      { id: second, state: 'queued', claim: 'requested' },
    ]);
    claims.mockRestore();
    sending.storage.setLocked(false);
    await vi.advanceTimersByTimeAsync(29_990);
    expect(sending.drafts.getOutbox()).toMatchObject([
      { id: second, state: 'failed', problem: 'claimed' },
    ]);
    expect(gmail.sends).toHaveLength(1);
    sending.outbox.dispose();
  });

  it.each([
    ['queued', 0],
    ['claim', 1],
    ['handoff', 1],
  ] as const)(
    'refuses a mailbox renamed during %s without submitting its frozen sender',
    async (phase, expectedClaims) => {
      expect.hasAssertions();
      const { server, gmail } = sharedAccount();
      const sending = await sender(server, gmail, 'phone');
      try {
        const id = await addressed(sending);
        const shown = sending.draft(id);
        await sending.outbox.send(() => shown);
        const rename = async () => {
          gmail.reselect('renamed@example.invalid');
          sending.change({
            kind: 'connected',
            productAccountId: account,
            signInProvider: 'google',
            mailboxes: JSON.stringify([
              {
                ...alex,
                address: 'renamed@example.invalid',
                state: 'connected',
              },
            ]),
          });
          await sending.mailboxes.load();
          await vi.waitFor(() => {
            expect(sending.mailboxes.getSnapshot()[0]?.state).toMatchObject({
              kind: 'ready',
              address: 'renamed@example.invalid',
            });
          });
        };
        const claims = await renameDuring(phase, sending, rename);
        later(undoSendWindow);
        await sending.outbox.process();
        expect(sending.drafts.getOutbox()).toMatchObject([
          {
            id,
            state: 'failed',
            problem: 'mailbox',
            draft: { from: shown.from },
          },
        ]);
        expect(gmail.sends).toStrictEqual([]);
        expect(claims).toHaveBeenCalledTimes(expectedClaims);
        const restored = await sending.outbox.undo(id);
        expect(restored).not.toBe(false);
        expect(sending.draft(String(restored)).from).toBe(shown.from);
      } finally {
        sending.outbox.dispose();
      }
    },
  );

  it.each(['queued', 'claim', 'handoff'] as const)(
    'sends a message once when its connection moves to another Mail Profile during %s',
    async (phase) => {
      expect.hasAssertions();
      const { server, gmail } = sharedAccount();
      const sending = await sender(server, gmail, 'phone');
      try {
        const id = await addressed(sending);
        await sending.outbox.send(() => sending.draft(id));
        const move = async () => {
          sending.change({
            kind: 'connected',
            productAccountId: account,
            signInProvider: 'google',
            mailboxes: JSON.stringify([
              { ...alex, state: 'connected', profile: 'work' },
            ]),
          });
          await sending.mailboxes.load();
          const listed = (profile: string) =>
            profileDrafts({
              drafts: draftsOf(sending.drafts.getSnapshot()),
              outbox: sending.outbox.getSnapshot(),
              account: { mailboxes: sending.mailboxes.getSnapshot() },
              profile,
            });
          expect(listed('default').outbox).toStrictEqual([]);
          expect(
            listed('work').outbox.map(({ draft }) => draft.id),
          ).toStrictEqual([id]);
        };
        await renameDuring(phase, sending, move);
        later(undoSendWindow);
        await sending.outbox.process();
        expect(sending.mailboxes.getSnapshot()).toMatchObject([
          { profile: 'work' },
        ]);

        // The move changes neither the queued message nor its claim, which stays this device's.
        expect(gmail.sends).toHaveLength(1);
        expect([...server.claimsOf(account)]).toStrictEqual([
          [`draft-delivery.${id}`, 'phone'],
        ]);
        expect(sending.drafts.getOutbox()).toStrictEqual([]);
      } finally {
        sending.outbox.dispose();
      }
    },
  );

  it.each([
    ['its epoch', 'first', 'first'],
    ['no epoch', undefined, 'legacy'],
  ] as const)(
    'admits a Send stored while its last mailbox, listed with %s, is removed and added again, and refuses it from the new connection',
    async (_listed, first, recorded) => {
      expect.hasAssertions();
      const { server, gmail } = sharedAccount();
      const sending = await sender(server, gmail, 'phone');
      const connectedAs = (epoch: string | undefined) => {
        sending.change({
          kind: 'connected',
          productAccountId: account,
          signInProvider: 'google',
          mailboxes: JSON.stringify([{ ...alex, state: 'connected', epoch }]),
        });
      };
      try {
        connectedAs(first);
        const id = await addressed(sending);
        const shown = sending.draft(id);
        // The Draft is saved, so the next write is its admission.
        const admitting = Promise.withResolvers<undefined>();
        const commit = sending.storage.native.commitDrafts;
        vi.spyOn(sending.storage.native, 'commitDrafts').mockImplementationOnce(
          (...args) => {
            admitting.resolve(undefined);
            return commit(...args);
          },
        );
        sending.storage.hold();
        const sent = sending.outbox.send(() => shown);
        await admitting.promise;
        // Removing the last mailbox closes the Drafts; adding it again reopens them.
        sending.change({
          kind: 'mailbox-needed',
          productAccountId: account,
          signInProvider: 'google',
        });
        connectedAs('second');
        sending.storage.release();
        await expect(sent).resolves.toBeUndefined();
        await sending.drafts.load();
        expect(sending.drafts.getOutbox()).toMatchObject([
          { id, state: 'waiting', epoch: recorded },
        ]);

        await sending.mailboxes.load();
        later(undoSendWindow);
        await sending.outbox.process();
        expect(sending.drafts.getOutbox()).toMatchObject([
          { id, state: 'failed', problem: 'mailbox' },
        ]);
        expect(gmail.sends).toStrictEqual([]);
      } finally {
        sending.outbox.dispose();
      }
    },
  );

  it("records a definite refusal apart from a lost answer, which Gmail's Sent mailbox confirms without sending again", async () => {
    expect.hasAssertions();
    let phone: Device | undefined = undefined;
    const { server, gmail } = sharedAccount(() => phone);
    const sending = await sender(server, gmail, 'phone');
    phone = sending;
    const refusedId = await addressed(sending, 'First');
    const lostId = await addressed(sending, 'Second');
    gmail.failSend({ status: 400, body: '{}' }, { lost: true });
    await sending.outbox.send(() => sending.draft(refusedId));
    await sending.outbox.send(() => sending.draft(lostId));
    later(undoSendWindow);

    await sending.outbox.process();

    // Gmail accepted the second message although its reply was lost; its Sent copy confirms it.
    expect(gmail.sends).toHaveLength(1);
    expect(sending.drafts.getOutbox()).toMatchObject([
      { id: refusedId, state: 'failed', problem: 'refused' },
    ]);
    expect(sending.storage.stored()?.document).toContain(
      `"id":"${lostId}","message":"${gmail.sends[0]?.id}"`,
    );
    await sending.relaunch();
    await sending.outbox.process();
    expect(gmail.sends).toHaveLength(1);
    // A refused message returns to the Drafts to correct, apart from its claimed identity.
    const restored = await sending.outbox.undo(refusedId);
    expect(restored).not.toBe(refusedId);
    expect(plainText(textOf(sending.draft(String(restored)).body))).toBe(
      'First',
    );
    sending.outbox.dispose();
  });

  it('sends a refused message again as a new attempt with Try Again, and deletes another with Delete', async () => {
    expect.hasAssertions();
    let phone: Device | undefined = undefined;
    const { server, gmail } = sharedAccount(() => phone);
    const sending = await sender(server, gmail, 'phone');
    phone = sending;
    const retriedId = await addressed(sending, 'First');
    const deletedId = await addressed(sending, 'Second');
    const waitingId = await addressed(sending, 'Third');
    gmail.failSend({ status: 400, body: '{}' }, { status: 400, body: '{}' });
    await sending.outbox.send(() => sending.draft(retriedId));
    await sending.outbox.send(() => sending.draft(deletedId));
    later(undoSendWindow);
    await sending.outbox.process();
    await sending.outbox.send(() => sending.draft(waitingId));
    expect(sending.drafts.getOutbox()).toMatchObject([
      { id: retriedId, state: 'failed', problem: 'refused' },
      { id: deletedId, state: 'failed', problem: 'refused' },
      { id: waitingId, state: 'waiting' },
    ]);

    // Neither acts on a message that has not failed.
    await expect(sending.outbox.retry(waitingId)).resolves.toStrictEqual({
      refusal: 'unavailable',
    });
    await expect(sending.outbox.discard(waitingId)).resolves.toBe(false);

    // Try Again admits the message again, under its new identity, with its Undo Send Window.
    await expect(sending.outbox.retry(retriedId)).resolves.toBeUndefined();
    await expect(sending.outbox.discard(deletedId)).resolves.toBe(true);
    const [waiting, retried] = sending.drafts.getOutbox();
    expect(waiting).toMatchObject({ id: waitingId, state: 'waiting' });
    expect(retried).toMatchObject({ state: 'waiting' });
    expect(retried?.id).not.toBe(retriedId);
    expect(plainText(textOf(present(retried, 'the retry').draft.body))).toBe(
      'First',
    );
    expect(sending.list()).toStrictEqual([]);
    await sending.outbox.process();
    expect(gmail.sends).toHaveLength(0);

    later(undoSendWindow);
    await sending.outbox.process();
    expect(gmail.sends).toHaveLength(2);
    expect(sending.drafts.getOutbox()).toStrictEqual([]);
    expect(sending.list()).toStrictEqual([]);
    sending.outbox.dispose();
  });

  it('leaves a message Try Again cannot send in the Drafts with why, and an Invitation Response to its reader', async () => {
    expect.hasAssertions();
    let phone: Device | undefined = undefined;
    const { server, gmail } = sharedAccount(() => phone);
    const sending = await sender(server, gmail, 'phone');
    phone = sending;
    const id = await addressed(sending);
    const draft = sending.draft(id);
    sending.storage.addFile('file:///notes.txt', 'notes');
    const notes = sending.drafts.prepare({
      name: 'notes.txt',
      type: 'text/plain',
    });
    await sending.drafts.update({ ...draft, attachments: [notes] }, draft);
    await sending.drafts.importAsset(notes, {
      kind: 'file',
      uri: 'file:///notes.txt',
    });
    gmail.failSend({ status: 400, body: '{}' }, { status: 400, body: '{}' });
    await sending.outbox.send(() => sending.draft(id));
    const [admitted] = sending.drafts.getOutbox();
    const { draft: sent, message } = present(admitted, 'the message');
    await sending.outbox.respond({
      draft: { ...sent, id: 'response', attachments: [] },
      message,
      invitation: {
        uid: 'meeting',
        sequence: 0,
        choice: 'accepted',
        message: 'invitation',
      },
    });
    later(undoSendWindow);
    await sending.outbox.process();
    expect(sending.drafts.getOutbox()).toMatchObject([
      { id, state: 'failed' },
      { id: 'response', state: 'failed' },
    ]);

    // An Invitation Response is never a Draft: its reader responds again.
    await expect(sending.outbox.retry('response')).resolves.toStrictEqual({
      refusal: 'unavailable',
    });
    await expect(sending.outbox.discard('response')).resolves.toBe(false);

    // A refused Send leaves the message in the Drafts, under its new identity, with why.
    sending.storage.damage(notes.id);
    const refused = await sending.outbox.retry(id);
    expect(refused).toMatchObject({ refusal: 'assets' });
    expect(refused?.draft).not.toBe(id);
    expect(sending.drafts.getOutbox().map((each) => each.id)).toStrictEqual([
      'response',
    ]);
    expect(sending.list().map((each) => each.id)).toStrictEqual([
      refused?.draft,
    ]);
    expect(gmail.sends).toHaveLength(0);
    sending.outbox.dispose();
  });

  it('neither sends nor deletes an edit made while Try Again or Delete returns the message to the Drafts', async () => {
    expect.hasAssertions();
    let phone: Device | undefined = undefined;
    const { server, gmail } = sharedAccount(() => phone);
    const sending = await sender(server, gmail, 'phone');
    phone = sending;
    const retriedId = await addressed(sending, 'First');
    const deletedId = await addressed(sending, 'Second');
    gmail.failSend({ status: 400, body: '{}' }, { status: 400, body: '{}' });
    await sending.outbox.send(() => sending.draft(retriedId));
    await sending.outbox.send(() => sending.draft(deletedId));
    later(undoSendWindow);
    await sending.outbox.process();
    // Another editor changes the message as soon as it is a Draft again.
    const editing = sending.drafts.subscribe(() => {
      for (const returned of sending.list()) {
        // oxlint-disable-next-line vitest/no-conditional-in-test -- Edit each returned Draft once.
        if (returned.subject !== 'Edited') {
          void sending.drafts.update(
            { ...returned, subject: 'Edited' },
            returned,
          );
        }
      }
    });

    const retried = await sending.outbox.retry(retriedId);
    expect(retried).toMatchObject({ refusal: 'changed' });
    await expect(sending.outbox.discard(deletedId)).resolves.toBe(false);
    editing();
    expect(sending.drafts.getOutbox()).toStrictEqual([]);
    expect(sending.list().map(({ subject }) => subject)).toStrictEqual([
      'Edited',
      'Edited',
    ]);
    sending.outbox.dispose();
  });

  it('reads a message as unknown after the app stops while Gmail has it', async () => {
    expect.hasAssertions();
    let phone: Device | undefined = undefined;
    const { server, gmail } = sharedAccount(() => phone);
    const sending = await sender(server, gmail, 'phone');
    phone = sending;
    const id = await addressed(sending);
    await sending.outbox.send(() => sending.draft(id));
    later(undoSendWindow);
    // The handoff never answers, as when the app is stopped meanwhile.
    gmail.native.gmailSend = () =>
      // oxlint-disable-next-line promise/avoid-new -- A request that never settles.
      new Promise(() => {
        // Never settles.
      });
    void sending.outbox.process();
    await vi.waitFor(() => {
      expect(sending.storage.stored()?.document).toContain('"state":"sending"');
    });

    await sending.relaunch();

    expect(sending.drafts.getOutbox()).toMatchObject([
      { id, state: 'unknown' },
    ]);
    await sending.outbox.process();
    expect(gmail.sends).toStrictEqual([]);
    sending.outbox.dispose();
  });

  it('refuses to send without recipients, with unfinished recipient text or files, or from a sender that cannot send', async () => {
    expect.hasAssertions();
    let phone: Device | undefined = undefined;
    const { server, gmail } = sharedAccount(() => phone);
    const sending = await sender(server, gmail, 'phone');
    phone = sending;
    const id = await addressed(sending);
    const draft = sending.draft(id);
    sending.storage.addFile('file:///notes.txt', 'notes');
    const notes = sending.drafts.prepare({
      name: 'notes.txt',
      type: 'text/plain',
    });

    const send = (next: Draft) => sending.outbox.send(() => next);
    await expect(send({ ...draft, to: [] })).resolves.toBe('recipients');
    await expect(send({ ...draft, entries: { to: 'sam@' } })).resolves.toBe(
      'entries',
    );
    // Native code sends ASCII only; such an address would otherwise wait forever.
    await expect(
      send({ ...draft, to: [{ address: 'žofie@example.invalid' }] }),
    ).resolves.toBe('addresses');
    // An address carries no whitespace, controls or syntax that would delimit or quote another.
    for (const address of [
      'sam@example.invalid, jo@example.invalid',
      'sam@example.invalid,jo@example.invalid',
      'sam@example.invalid;jo@example.invalid',
      'sam@example.invalid>',
      '"sam"@example.invalid',
      'sam@example.invalid\njo@example.invalid',
      'sam\u0007@example.invalid',
      'sam@jo@example.invalid',
      'sam..lee@example.invalid',
      'sam@.example.invalid',
      'sam@example.invalid.',
      `${'s'.repeat(310)}@example.invalid`,
    ]) {
      await expect(send({ ...draft, to: [{ address }] })).resolves.toBe(
        'addresses',
      );
      await expect(send({ ...draft, from: address })).resolves.toBe(
        'addresses',
      );
    }
    await expect(
      send({ ...draft, connection: 'connection-gone' }),
    ).resolves.toBe('sender');
    // A connection renamed since the Draft chose it must be chosen again.
    await expect(
      send({ ...draft, from: 'old-name@example.invalid' }),
    ).resolves.toBe('sender');
    await expect(send({ ...draft, attachments: [notes] })).resolves.toBe(
      'assets',
    );
    await sending.drafts.update({ ...draft, attachments: [notes] }, draft);
    await sending.drafts.importAsset(notes, {
      kind: 'file',
      uri: 'file:///notes.txt',
    });
    sending.storage.damage(notes.id);
    const checks: SendCheck[] = [];
    await expect(
      sending.outbox.send(
        () => sending.draft(id),
        (check) => checks.push(check),
      ),
    ).resolves.toBe('assets');
    // The file reads as checking, then as what its read found.
    expect(checks).toStrictEqual([
      new Map([[notes.id, undefined]]),
      new Map([[notes.id, 'damaged']]),
    ]);
    // A version another editor changed since is not sent.
    await expect(send({ ...draft, subject: 'Stale' })).resolves.toBe('changed');
    expect(sending.drafts.getOutbox()).toStrictEqual([]);
    expect(sending.list().map((each) => each.id)).toStrictEqual([id]);
    sending.outbox.dispose();
  });
});
