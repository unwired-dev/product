import type {
  ImapInbox,
  NativeImapMailbox,
} from '@private-email/mail-core/imap-inbox';

import { createImapInbox } from '@private-email/mail-core/imap-inbox';
import { createSyntheticImap } from '@private-email/mail-core/testing/imap-mailbox';
import * as Base64 from 'effect/encoding/Base64';

const pdf = new TextEncoder().encode('%PDF-1.4\n');

// A plain-text message with one attached file, as the controlled server stores it.
const withAttachment = (subject: string, name: string) =>
  [
    'From: Synthetic Sender <sender@example.invalid>',
    'To: alex@example.invalid',
    `Subject: ${subject}`,
    'MIME-Version: 1.0',
    'Content-Type: multipart/mixed; boundary="mixed"',
    '',
    '--mixed',
    'Content-Type: text/plain; charset=utf-8',
    '',
    'The report is attached.',
    '--mixed',
    `Content-Type: application/pdf; name="${name}"`,
    `Content-Disposition: attachment; filename="${name}"`,
    'Content-Transfer-Encoding: base64',
    '',
    Base64.encode(pdf),
    '--mixed--',
  ].join('\r\n');

// The connection's server, with source reads that wait for `release` while `held`; with
// `endsOnAbort`, a held read also ends when its signal aborts, as native cancellation does.
const setup = async () => {
  const imap = createSyntheticImap();
  imap.deliver('INBOX', {
    subject: 'Report',
    raw: withAttachment('Report', 'report.pdf'),
  });
  imap.deliver('INBOX', {
    subject: 'Invoice',
    raw: withAttachment('Invoice', 'invoice.pdf'),
  });
  const gate: {
    held: boolean;
    waiting: Array<() => void>;
    started?: () => void;
    endsOnAbort: boolean;
    signals: AbortSignal[];
  } = { held: false, waiting: [], endsOnAbort: false, signals: [] };
  const native: NativeImapMailbox = {
    ...imap.native,
    imapMessage: async (mailbox, message) => {
      const { signal } = mailbox;
      if (signal !== undefined) {
        gate.signals.push(signal);
      }
      const reply = await imap.native.imapMessage(mailbox, message);
      if (gate.held) {
        gate.started?.();
        // oxlint-disable-next-line promise/avoid-new -- Hold the server's answer until the test releases it.
        await new Promise<void>((resolve, reject) => {
          gate.waiting.push(resolve);
          if (gate.endsOnAbort) {
            signal?.addEventListener('abort', () => {
              reject(new Error('cancelled'));
            });
          }
        });
      }
      return reply;
    },
  };
  const inbox = createImapInbox(native, { connection: 'imap-1' });
  await inbox.load();
  const idOf = (subject: string, folder: string) => {
    const state =
      folder === 'INBOX' ? inbox.getSnapshot() : inbox.folder(folder);
    const found =
      state.kind === 'ready'
        ? state.messages.find((message) => message.subject === subject)
        : undefined;
    if (found === undefined) {
      throw new Error(`No listed message ${subject}`);
    }
    return found.id;
  };
  // Opens the message in one reader, as the IMAP reader view does.
  const open = async (subject: string, folder = 'INBOX') => {
    const id = idOf(subject, folder);
    const release = inbox.retainMessage(id, Symbol('reader'));
    await inbox.readMessage(id);
    return { id, release };
  };
  return {
    imap,
    native,
    inbox,
    idOf,
    open,
    signals: gate.signals,
    endOnAbort: () => {
      gate.endsOnAbort = true;
    },
    hold: () => {
      gate.held = true;
      // oxlint-disable-next-line promise/avoid-new -- Observe the held source read before changing the server.
      return new Promise<void>((resolve) => {
        gate.started = resolve;
      });
    },
    release: () => {
      gate.held = false;
      for (const resume of gate.waiting.splice(0)) {
        resume();
      }
    },
  };
};

const stateOf = (inbox: ImapInbox, id: string) =>
  inbox.messageAttachments(id)?.[0]?.state;

describe('imap received attachments', () => {
  /* oxlint-disable vitest/max-expects -- Each journey proves one download and ownership contract end to end. */
  it('downloads, opens and shares an attachment from the message source, then deletes it with the last reader', async () => {
    expect.hasAssertions();
    const { imap, inbox, open } = await setup();
    const { id, release } = await open('Report');
    expect(inbox.messageAttachments(id)).toStrictEqual([
      {
        locator: '0.1',
        name: 'report.pdf',
        mimeType: 'application/pdf',
        size: pdf.length,
        state: { kind: 'available' },
      },
    ]);

    // Download reads the message's source again at its UIDVALIDITY and keeps its exact bytes.
    imap.server.reads.length = 0;
    await inbox.downloadAttachment(id, '0.1');
    expect(stateOf(inbox, id)).toStrictEqual({ kind: 'downloaded' });
    expect(imap.server.reads).toStrictEqual(['message INBOX 1']);
    expect([...imap.files.savedFiles.values()]).toStrictEqual([
      { name: 'report.pdf', bytes: pdf },
    ]);
    // A second Download reads nothing more.
    await inbox.downloadAttachment(id, '0.1');
    expect(imap.server.reads).toStrictEqual(['message INBOX 1']);
    await inbox.load();
    expect(stateOf(inbox, id)).toStrictEqual({ kind: 'downloaded' });

    await inbox.presentAttachment(id, '0.1', 'open');
    await inbox.presentAttachment(id, '0.1', 'share');
    expect(imap.files.presentations).toStrictEqual([
      { name: 'report.pdf', action: 'open' },
      { name: 'report.pdf', action: 'share' },
    ]);
    // A Draft can copy the saved file through the connection's open generation.
    const held = inbox.holdAttachmentFile(id, '0.1');
    expect(held).toStrictEqual({
      name: 'report.pdf',
      type: 'application/pdf',
      address: 'alex@example.invalid',
      generation: 'generation-1',
      file: [...imap.files.savedFiles.keys()][0],
      release: expect.any(Function),
    });
    held?.release();

    // A file the device no longer has offers Download again.
    imap.files.savedFiles.clear();
    await inbox.presentAttachment(id, '0.1', 'open');
    expect(stateOf(inbox, id)).toStrictEqual({ kind: 'available' });
    await inbox.downloadAttachment(id, '0.1');
    expect(imap.files.savedFiles.size).toBe(1);

    release();
    expect(imap.files.savedFiles.size).toBe(0);
  });

  it('downloads an attachment whose saved body names it as an earlier version read it', async () => {
    expect.hasAssertions();
    const { imap, inbox, idOf, open } = await setup();
    const listed = {
      locator: '0.1',
      name: 'attachment',
      mimeType: 'application/pdf',
      size: pdf.length,
    };
    const saved = idOf('Report', 'INBOX');
    imap.bodies.set(
      saved,
      JSON.stringify({
        version: 2,
        id: saved,
        text: 'The report is attached.',
        attachments: [listed],
        headers: {},
      }),
    );
    const { id, release } = await open('Report');
    expect(inbox.messageAttachments(id)).toStrictEqual([
      { ...listed, state: { kind: 'available' } },
    ]);
    await inbox.downloadAttachment(id, '0.1');
    expect(stateOf(inbox, id)).toStrictEqual({ kind: 'downloaded' });
    release();
  });

  it('downloads again a file saved before the mailbox reopened in a new generation', async () => {
    expect.hasAssertions();
    const { imap, inbox, open } = await setup();
    const { id, release } = await open('Report');
    await inbox.downloadAttachment(id, '0.1');
    const [old] = imap.files.savedFiles.keys();
    // Mailbox access was renewed, as after the vault locked, so the open generation changed.
    imap.cache.generation = 'generation-2';
    await inbox.load();

    // Forward downloads before it reads the saved file; a stale file is not current.
    await inbox.downloadAttachment(id, '0.1');
    const held = inbox.holdAttachmentFile(id, '0.1');
    expect(held).toMatchObject({ generation: 'generation-2' });
    held?.release();
    expect([...imap.files.savedFiles.keys()]).not.toContain(old);
    release();
  });

  it('shows one preview when Open is tapped again before the first preview appears', async () => {
    expect.hasAssertions();
    const { imap, native, inbox, open } = await setup();
    const { id, release } = await open('Report');
    await inbox.downloadAttachment(id, '0.1');
    // The system is still presenting the first preview, as on a device under heavy load.
    const show = native.presentAttachment;
    const shown: Array<() => void> = [];
    const presenting = vi
      .spyOn(native, 'presentAttachment')
      .mockImplementation(async (...request) => {
        // oxlint-disable-next-line promise/avoid-new -- Hold the presentation until the test shows it.
        await new Promise<void>((resolve) => {
          shown.push(resolve);
        });
        return show(...request);
      });
    const first = inbox.presentAttachment(id, '0.1', 'open');
    await vi.waitFor(() => {
      expect(shown).toHaveLength(1);
    });
    const again = inbox.presentAttachment(id, '0.1', 'open');
    const share = inbox.presentAttachment(id, '0.1', 'share');
    for (const resume of shown.splice(0)) {
      resume();
    }
    await Promise.all([first, again, share]);
    expect(imap.files.presentations).toStrictEqual([
      { name: 'report.pdf', action: 'open' },
    ]);
    expect(stateOf(inbox, id)).toStrictEqual({ kind: 'downloaded' });

    // Once the preview is shown, Open presents the file again.
    presenting.mockRestore();
    await inbox.presentAttachment(id, '0.1', 'open');
    expect(imap.files.presentations).toHaveLength(2);
    release();
  });

  it('says why a download failed and downloads after Try Again', async () => {
    expect.hasAssertions();
    const { imap, inbox, open } = await setup();
    const { id } = await open('Report');

    imap.server.failure = 'offline';
    await inbox.downloadAttachment(id, '0.1');
    expect(stateOf(inbox, id)).toStrictEqual({
      kind: 'unavailable',
      reason: 'download',
    });

    // A refused password also asks for it again in the Inbox.
    imap.server.failure = 'imap-refused';
    await inbox.downloadAttachment(id, '0.1');
    expect(stateOf(inbox, id)).toStrictEqual({
      kind: 'unavailable',
      reason: 'authentication',
    });
    expect(inbox.getSnapshot()).toMatchObject({ status: 'authentication' });

    imap.server.failure = undefined;
    imap.files.failSave('locked');
    await inbox.downloadAttachment(id, '0.1');
    expect(stateOf(inbox, id)).toStrictEqual({
      kind: 'unavailable',
      reason: 'locked',
    });
    expect(imap.files.savedFiles.size).toBe(0);

    await inbox.downloadAttachment(id, '0.1');
    expect(stateOf(inbox, id)).toStrictEqual({ kind: 'downloaded' });
  });

  it('reports a message the server no longer has', async () => {
    expect.hasAssertions();
    const { imap, inbox, open } = await setup();
    const { id } = await open('Report');
    imap.expunge('INBOX', 1);
    await inbox.downloadAttachment(id, '0.1');
    expect(stateOf(inbox, id)).toStrictEqual({
      kind: 'unavailable',
      reason: 'missing',
    });
  });

  it('cancels a download and deletes a file saved for it', async () => {
    expect.hasAssertions();
    const { imap, inbox, open, hold, release } = await setup();
    const { id } = await open('Report');
    const started = hold();
    const download = inbox.downloadAttachment(id, '0.1');
    await started;
    expect(stateOf(inbox, id)).toStrictEqual({ kind: 'downloading' });
    inbox.cancelAttachment(id, '0.1');
    expect(stateOf(inbox, id)).toStrictEqual({ kind: 'available' });
    release();
    await download;
    expect(stateOf(inbox, id)).toStrictEqual({ kind: 'available' });
    expect(imap.files.savedFiles.size).toBe(0);
  });

  it('cancels the source read of a cancelled download and keeps its load until native code ends the read', async () => {
    expect.hasAssertions();
    const { imap, inbox, open, hold, release, signals } = await setup();
    const { id } = await open('Report');
    imap.server.reads.length = 0;
    signals.length = 0;
    const downloads: Array<Promise<void>> = [];
    // Control Effect's continuation scheduler without freezing setup or the held provider replies.
    vi.useFakeTimers({ toFake: ['setImmediate', 'clearImmediate'] });
    try {
      const started = hold();
      downloads.push(inbox.downloadAttachment(id, '0.1'));
      await vi.runAllTimersAsync();
      await started;
      // Drain every runnable continuation; a third read must wait for a held read to settle.
      for (let attempt = 0; attempt < 2; attempt += 1) {
        inbox.cancelAttachment(id, '0.1');
        downloads.push(inbox.downloadAttachment(id, '0.1'));
        await vi.runAllTimersAsync();
      }
      expect(imap.server.reads).toStrictEqual([
        'message INBOX 1',
        'message INBOX 1',
      ]);
      expect(signals.map(({ aborted }) => aborted)).toStrictEqual([true, true]);
    } finally {
      release();
      vi.useRealTimers();
      await Promise.all(downloads);
    }
    expect(stateOf(inbox, id)).toStrictEqual({ kind: 'downloaded' });
    expect(imap.files.savedFiles.size).toBe(1);
  });

  it('frees the load of a cancelled download once native code ends its source read', async () => {
    expect.hasAssertions();
    const { imap, inbox, open, hold, release, endOnAbort } = await setup();
    const { id } = await open('Report');
    imap.server.reads.length = 0;
    endOnAbort();
    const started = hold();
    const cancelled = inbox.downloadAttachment(id, '0.1');
    await started;
    inbox.cancelAttachment(id, '0.1');
    // Settles without `release`: the aborted read ended, so its load is free.
    await cancelled;
    expect(stateOf(inbox, id)).toStrictEqual({ kind: 'available' });
    release();
    await inbox.downloadAttachment(id, '0.1');
    expect(stateOf(inbox, id)).toStrictEqual({ kind: 'downloaded' });
    expect(imap.server.reads).toStrictEqual([
      'message INBOX 1',
      'message INBOX 1',
    ]);
  });

  it('a new UIDVALIDITY deletes saved attachments and drops downloads in flight', async () => {
    expect.hasAssertions();
    const { imap, inbox, open, hold, release } = await setup();
    const report = await open('Report');
    const invoice = await open('Invoice');
    await inbox.downloadAttachment(report.id, '0.1');
    expect(imap.files.savedFiles.size).toBe(1);
    const held = hold();
    const pending = inbox.downloadAttachment(invoice.id, '0.1');
    await held;

    imap.renumber('INBOX');
    await inbox.load();
    // Readers keep showing the earlier messages, whose attachments are gone from this folder.
    expect(imap.files.savedFiles.size).toBe(0);
    for (const { id } of [report, invoice]) {
      expect(stateOf(inbox, id)).toStrictEqual({
        kind: 'unavailable',
        reason: 'missing',
      });
    }
    release();
    await pending;
    expect(stateOf(inbox, invoice.id)).toStrictEqual({
      kind: 'unavailable',
      reason: 'missing',
    });
    expect(imap.files.savedFiles.size).toBe(0);
    // A superseded message downloads nothing more.
    imap.server.reads.length = 0;
    await inbox.downloadAttachment(report.id, '0.1');
    expect(imap.server.reads).toStrictEqual([]);
  });

  it('deletes saved attachments when the connection leaves the Inbox', async () => {
    expect.hasAssertions();
    const { imap, inbox, open } = await setup();
    const { id } = await open('Report');
    await inbox.downloadAttachment(id, '0.1');
    expect(imap.files.savedFiles.size).toBe(1);
    inbox.forget();
    expect(imap.files.savedFiles.size).toBe(0);
  });

  it('marks attachments missing when an old body arrives after a committed UIDVALIDITY change', async () => {
    expect.hasAssertions();
    const { imap, inbox, idOf, hold, release } = await setup();
    const id = idOf('Report', 'INBOX');
    const close = inbox.retainMessage(id, Symbol('reader'));
    const held = hold();
    const body = inbox.readMessage(id);
    await held;

    imap.renumber('INBOX');
    await inbox.load();
    release();
    await body;

    expect(stateOf(inbox, id)).toStrictEqual({
      kind: 'unavailable',
      reason: 'missing',
    });
    imap.server.reads.length = 0;
    await inbox.downloadAttachment(id, '0.1');
    expect(imap.server.reads).toStrictEqual([]);
    expect(imap.files.savedFiles.size).toBe(0);
    close();
  });

  it('closing a reader preserves another folder whose name contains the download key delimiter', async () => {
    expect.hasAssertions();
    const { imap, inbox, open } = await setup();
    for (const folder of ['Reports', 'Reports\n0.1']) {
      imap.addFolder(folder);
      imap.deliver(folder, {
        subject: folder,
        raw: withAttachment('Report', 'report.pdf'),
      });
      await inbox.openFolder(folder);
    }
    const report = await open('Reports', 'Reports');
    const separate = await open('Reports\n0.1', 'Reports\n0.1');
    await inbox.downloadAttachment(report.id, '0.1');
    await inbox.downloadAttachment(separate.id, '0.1');
    expect(imap.files.savedFiles.size).toBe(2);

    report.release();
    expect(imap.files.savedFiles.size).toBe(1);
    expect(stateOf(inbox, separate.id)).toStrictEqual({ kind: 'downloaded' });
    await inbox.presentAttachment(separate.id, '0.1', 'open');
    expect(imap.files.presentations).toStrictEqual([
      { name: 'report.pdf', action: 'open' },
    ]);
    separate.release();
    expect(imap.files.savedFiles.size).toBe(0);
  });

  it('retires saved and in-flight attachments after an evicted folder changes UIDVALIDITY', async () => {
    expect.hasAssertions();
    const { imap, inbox, open, hold, release } = await setup();
    imap.addFolder('Reports');
    for (const subject of ['Report', 'Invoice']) {
      imap.deliver('Reports', {
        subject,
        raw: withAttachment(subject, `${subject}.pdf`),
      });
    }
    await inbox.load();
    await inbox.openFolder('Reports');
    const report = await open('Report', 'Reports');
    const invoice = await open('Invoice', 'Reports');
    await inbox.downloadAttachment(report.id, '0.1');
    // A dotted folder suffix must not make another folder's files belong to Reports.
    imap.addFolder('0.Reports');
    imap.deliver('0.Reports', {
      subject: 'Separate report',
      raw: withAttachment('Separate report', 'separate.pdf'),
    });
    await inbox.openFolder('0.Reports');
    const separate = await open('Separate report', '0.Reports');
    await inbox.downloadAttachment(separate.id, '0.1');
    // Eight newer folders evict Reports' checkpoint, while its reader stays open.
    for (let index = 0; index < 8; index += 1) {
      const name = `Folder ${index}`;
      imap.addFolder(name);
      await inbox.openFolder(name);
    }
    const held = hold();
    const pending = inbox.downloadAttachment(invoice.id, '0.1');
    await held;
    imap.renumber('Reports');
    await inbox.openFolder('Reports');
    release();
    await pending;

    expect(
      [...imap.files.savedFiles.values()].map(({ name }) => name),
    ).toStrictEqual(['separate.pdf']);
    expect(stateOf(inbox, separate.id)).toStrictEqual({ kind: 'downloaded' });
    for (const { id } of [report, invoice]) {
      expect(stateOf(inbox, id)).toStrictEqual({
        kind: 'unavailable',
        reason: 'missing',
      });
      expect(inbox.holdAttachmentFile(id, '0.1')).toBeUndefined();
    }
  });
  /* oxlint-enable vitest/max-expects */
});
