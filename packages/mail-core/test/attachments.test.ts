import * as Option from 'effect/Option';
import * as Predicate from 'effect/Predicate';
import * as Schema from 'effect/Schema';

import type { GmailInbox } from '../src/inbox-store.ts';

import { gmailAction } from '../src/gmail-actions.ts';
import { createInboxStore } from '../src/inbox-store.ts';
import {
  attachmentLimit,
  decodeBodyDocument,
  missesAttachments,
  receivedAttachments,
  safeFilename,
} from '../src/message-body.ts';
import {
  createSyntheticGmail,
  notesText,
} from '../src/testing/gmail-mailbox.ts';
import { present } from './expectations.ts';
import { pauseGate } from './pause-gate-fixture.ts';

const report = [...Buffer.from('%PDF-1.7 synthetic report')];

const available = { kind: 'available' };
const downloaded = { kind: 'downloaded' };

const attachmentRequests = (gmail: ReturnType<typeof createSyntheticGmail>) =>
  gmail.requests.filter(({ path }) => path.includes('/attachments/'));

const cachedBody = (
  gmail: ReturnType<typeof createSyntheticGmail>,
  id: string,
) => {
  const document = gmail.cachedBodies().get(id);
  if (document === undefined) {
    throw new Error('Expected a cached body');
  }
  return document;
};

const listed = (inbox: GmailInbox, id: string) =>
  present(inbox.messageAttachments(id), 'attachment metadata');

const listedMessage = (inbox: GmailInbox, id: string) => {
  const state = inbox.getSnapshot();
  const message =
    state.kind === 'ready'
      ? state.messages.find((candidate) => candidate.id === id)
      : undefined;
  if (message === undefined) {
    throw new Error('Expected the listed Inbox message');
  }
  return message;
};

const stateOf = (inbox: GmailInbox, id: string, name: string) =>
  listed(inbox, id).find((attachment) => attachment.name === name)?.state;

const locatorOf = (inbox: GmailInbox, id: string, name: string) => {
  const found = listed(inbox, id).find(
    (attachment) => attachment.name === name,
  );
  if (found === undefined) {
    throw new Error(`Expected attachment ${name}`);
  }
  return found.locator;
};

// An Inbox with one opened message carrying `attachments`, its reader kept open.
async function opened(
  attachments: Parameters<
    ReturnType<typeof createSyntheticGmail>['deliver']
  >[0] = {},
) {
  const gmail = createSyntheticGmail();
  const id = gmail.deliver(attachments);
  const inbox = createInboxStore(gmail.native);
  await inbox.load();
  const close = inbox.retainMessage(id);
  await inbox.readMessage(id);
  return { gmail, id, inbox, close };
}

describe('received attachments', () => {
  /* oxlint-disable vitest/max-expects -- Each journey proves one attachment path end to end. */
  it('downloads and presents an archived search result without caching its body, and preserves reader cleanup', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail();
    const id = gmail.deliver({ subject: 'Archived attachment' });
    gmail.setLabel(id, 'INBOX', false);
    const inbox = createInboxStore(gmail.native);
    await inbox.load();
    await inbox.searchGmail?.('Archived attachment');
    const close = inbox.retainMessage(id);
    await inbox.readMessage(id);
    const notes = locatorOf(inbox, id, 'notes.txt');
    expect(stateOf(inbox, id, 'notes.txt')).toStrictEqual(available);
    expect(attachmentRequests(gmail)).toStrictEqual([]);
    expect(gmail.cachedBodies().has(id)).toBe(false);

    await inbox.downloadAttachment(id, notes);
    expect(stateOf(inbox, id, 'notes.txt')).toStrictEqual(downloaded);
    await inbox.presentAttachment(id, notes, 'open');
    await inbox.presentAttachment(id, notes, 'share');
    expect(gmail.presentations).toStrictEqual([
      { name: 'notes.txt', action: 'open' },
      { name: 'notes.txt', action: 'share' },
    ]);
    // Synchronization does not end an already archived result's reader or download.
    await inbox.load();
    expect(gmail.savedFiles.size).toBe(1);
    expect(gmail.cachedBodies().has(id)).toBe(false);

    // Search membership must not bypass the existing cleanup when listed mail leaves the Inbox.
    gmail.setLabel(id, 'INBOX', true);
    await inbox.load();
    gmail.setLabel(id, 'INBOX', false);
    await inbox.load();
    expect(gmail.savedFiles.size).toBe(0);
    expect(stateOf(inbox, id, 'notes.txt')).toStrictEqual(available);
    await inbox.downloadAttachment(id, notes);
    expect(gmail.savedFiles.size).toBe(1);
    gmail.setLabel(id, 'INBOX', true);
    await inbox.load();
    // Optimistic hiding precedes durable settlement, so cleanup cannot compare only UI snapshots.
    await inbox.organize(listedMessage(inbox, id), gmailAction.archive);
    expect(gmail.savedFiles.size).toBe(0);
    await inbox.downloadAttachment(id, notes);
    expect(gmail.savedFiles.size).toBe(1);
    close();
    expect(gmail.savedFiles.size).toBe(0);

    // A later open downloads again; closing the whole Inbox clears search and file ownership.
    const closeAgain = inbox.retainMessage(id);
    await inbox.readMessage(id);
    await inbox.downloadAttachment(id, notes);
    expect(gmail.savedFiles.size).toBe(1);
    inbox.forget();
    expect(gmail.savedFiles.size).toBe(0);
    expect(inbox.getSnapshot().kind).toBe('loading');
    expect(inbox.messageAttachments(id)).toBeUndefined();
    closeAgain();
  });

  it.each(['listed', 'unconfirmed'])(
    'adds the files that a Swift app kept as %s when the invitation loads after a rollback',
    async (key) => {
      expect.hasAssertions();
      const gmail = createSyntheticGmail();
      const id = gmail.deliver({
        content: {
          text: 'Join us.',
          attachments: [
            {
              filename: 'invite.ics',
              mimeType: 'text/calendar',
              bytes: [...Buffer.from('BEGIN:VCALENDAR')],
            },
          ],
        },
      });
      const plan = {
        locator: '0.9',
        name: 'plan.pdf',
        mimeType: 'application/pdf',
        size: report.length,
      };
      const notes = {
        locator: '0.1',
        name: 'notes.txt',
        mimeType: 'text/plain',
        size: notesText.length,
      };
      const opened = gmail.native.openMessageBody;
      const swift = JSON.stringify({
        version: 2,
        id,
        text: 'Join us.',
        headers: {},
        // An earlier invitation, which can be out of date.
        calendar: 'BEGIN:VCALENDAR\r\nMETHOD:REQUEST',
        // Swift can read another type for a file, and miss one, here `invite.ics`.
        [key]: [{ ...notes, mimeType: 'application/octet-stream' }, plan],
      });
      gmail.native.openMessageBody = async (...args) => {
        const saved = await opened(...args);
        // oxlint-disable-next-line vitest/no-conditional-in-test -- The copy stands until this app saves its own.
        return { ...saved, document: saved.document ?? swift };
      };
      const request = gmail.native.gmailRequest;
      gmail.native.gmailRequest = async (path, ...rest) => {
        const reply = await request(path, ...rest);
        // oxlint-disable-next-line vitest/no-conditional-in-test -- Refuses only the invitation.
        return path.includes('/attachments/')
          ? { ...reply, status: 503 }
          : reply;
      };
      const inbox = createInboxStore(gmail.native);
      await inbox.load();
      const first = inbox.retainMessage(id);
      await inbox.readMessage(id);
      expect(inbox.messageAttachments(id)).toBeUndefined();
      const saved = () =>
        decodeBodyDocument(cachedBody(gmail, id)).pipe(Option.getOrThrow);
      expect(saved().calendar).toContain('REQUEST');
      // The files are known while only the invitation is missing.
      expect(saved().attachments).toBeUndefined();
      expect(saved().listed?.map(({ name }) => name)).toStrictEqual([
        'notes.txt',
        'invite.ics',
        'plan.pdf',
      ]);
      first();

      // Gmail names the invitation without its body, so no earlier list counts as complete.
      gmail.native.gmailRequest = async (path, ...rest) => {
        const reply = await request(path, ...rest);
        return {
          ...reply,
          body: reply.body.replace(
            /(?<="filename":"invite\.ics".*?),"body":\{[^}]*\}/u,
            '',
          ),
        };
      };
      const unlisted = inbox.retainMessage(id);
      await inbox.readMessage(id);
      expect(inbox.messageAttachments(id)).toBeUndefined();
      expect(saved().unconfirmed).toHaveLength(3);
      expect(saved()).not.toHaveProperty('listed');
      unlisted();

      gmail.native.gmailRequest = request;
      const second = inbox.retainMessage(id);
      await inbox.readMessage(id);
      expect(listed(inbox, id)).toStrictEqual([
        { ...notes, state: available },
        expect.objectContaining({ name: 'invite.ics' }),
        { ...plan, state: available },
      ]);
      expect(saved().calendar).toBe('BEGIN:VCALENDAR');
      second();
    },
  );

  const savedNotes = [
    {
      locator: '0.1',
      name: 'notes.txt',
      mimeType: 'text/plain',
      size: notesText.length,
    },
  ];
  const bothFiles = [
    ...savedNotes,
    {
      locator: '0.2',
      name: 'attachment',
      mimeType: 'text/calendar',
      size: 15,
    },
  ];
  // Leaves out the body of the parts with this type.
  const withoutBody =
    (type: string, rest: object = {}) =>
    (body: string) =>
      JSON.stringify(
        Schema.decodeSync(Schema.fromJsonString(Schema.Unknown))(body),
        (_key, value: unknown) =>
          Predicate.hasProperty(value, 'mimeType') && value.mimeType === type
            ? { ...value, ...rest, body: undefined }
            : value,
      );
  it.each([
    {
      name: 'keeps the files listed beside an unnamed invitation without a body',
      copy: { text: 'Hi', headers: {}, listed: [] },
      reply: withoutBody('text/calendar', { filename: '', headers: [] }),
      lists: { listed: savedNotes },
    },
    {
      name: 'does not keep a complete list when only images were missing and a file has no body',
      copy: {
        html: '<img src="cid:logo">',
        headers: {},
        attachments: savedNotes,
      },
      reply: withoutBody('text/plain', { filename: 'notes.txt' }),
      lists: { unconfirmed: savedNotes },
    },
    {
      name: 'adds a file that an earlier list lacks when only images were missing',
      copy: { html: '<img src="cid:logo">', headers: {}, attachments: [] },
      reply: (body: string) => body,
      lists: { listed: bothFiles },
    },
    {
      name: 'reads the invitation again when it did not load beside a list without headers',
      copy: { text: 'Hi', attachments: savedNotes },
      reply: (body: string) => body,
      // The earlier list lacks the invitation's own file.
      lists: { listed: bothFiles },
    },
  ])('$name', async ({ copy, reply: change, lists }) => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail();
    const id = gmail.deliver({
      content: {
        text: 'Hi',
        attachments: [
          {
            filename: '',
            mimeType: 'text/calendar',
            bytes: [...Buffer.from('BEGIN:VCALENDAR')],
          },
        ],
      },
    });
    const swift = JSON.stringify({ version: 2, id, ...copy });
    const { openMessageBody, gmailRequest } = gmail.native;
    gmail.native.openMessageBody = async (...args) => {
      const saved = await openMessageBody(...args);
      // oxlint-disable-next-line vitest/no-conditional-in-test -- The copy stands until this app saves its own.
      return { ...saved, document: saved.document ?? swift };
    };
    gmail.native.gmailRequest = async (path, ...rest) => {
      const answer = await gmailRequest(path, ...rest);
      // oxlint-disable-next-line vitest/no-conditional-in-test -- Refuses only the invitation.
      return path.includes('/attachments/')
        ? { ...answer, status: 503 }
        : { ...answer, body: change(answer.body) };
    };
    const inbox = createInboxStore(gmail.native);
    await inbox.load();
    const close = inbox.retainMessage(id);
    await inbox.readMessage(id);
    const {
      attachments,
      listed: found,
      unconfirmed,
    } = decodeBodyDocument(cachedBody(gmail, id)).pipe(Option.getOrThrow);
    expect({ attachments, listed: found, unconfirmed }).toStrictEqual({
      attachments: undefined,
      listed: undefined,
      unconfirmed: undefined,
      ...lists,
    });
    expect(inbox.messageAttachments(id)).toBeUndefined();
    close();
  });

  it('does not save a body again when its images still do not load', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail();
    const id = gmail.deliver({
      content: {
        html: '<p>Hi</p><img src="cid:logo">',
        images: [{ contentId: 'logo', mimeType: 'image/png', bytes: [1] }],
      },
    });
    const { commitMessageBody, gmailRequest } = gmail.native;
    let saves = 0;
    let refusals = 0;
    gmail.native.commitMessageBody = async (...args) => {
      saves += 1;
      return commitMessageBody(...args);
    };
    gmail.native.gmailRequest = async (path, ...rest) => {
      const answer = await gmailRequest(path, ...rest);
      // oxlint-disable-next-line vitest/no-conditional-in-test -- Refuses only the image.
      if (!path.includes('/attachments/')) {
        return answer;
      }
      refusals += 1;
      return { ...answer, status: 503 };
    };
    const inbox = createInboxStore(gmail.native);
    await inbox.load();
    const close = inbox.retainMessage(id);
    await inbox.readMessage(id);
    const [saved, refused] = [saves, refusals];
    expect(saved).toBeGreaterThan(0);
    await inbox.readMessage(id, { refresh: true });
    expect(refusals).toBeGreaterThan(refused);
    expect(saves).toBe(saved);
    close();
  });

  it('does not know the files of a message whose named inline image has no body', () => {
    expect.hasAssertions();
    const payload = (mimeType: string, body?: { size: number }) => ({
      mimeType: 'multipart/related',
      parts: [
        {
          mimeType: 'text/html',
          body: { size: 24, data: 'PGltZyBzcmM9ImNpZDpsb2dvIj4' },
        },
        {
          mimeType,
          filename: 'logo.png',
          headers: [
            { name: 'Content-ID', value: '<logo>' },
            { name: 'Content-Type', value: 'image/png' },
          ],
          body,
        },
      ],
    });
    expect(missesAttachments(payload('image/png', { size: 3 }))).toBe(false);
    expect(missesAttachments(payload('image/png'))).toBe(true);
    // The Swift apps take an image with contradictory types for a file.
    expect(missesAttachments(payload('application/octet-stream'))).toBe(true);
    // Swift also finds a file that only its MIME header names.
    const unnamed = (value: string) => ({
      mimeType: 'application/pdf',
      headers: [{ name: 'Content-Type', value }],
    });
    expect(missesAttachments(unnamed('application/pdf; name=plan.pdf'))).toBe(
      true,
    );
    expect(missesAttachments(unnamed('application/pdf'))).toBe(false);
    // A name on the other header marks a file only when that header is malformed.
    const alternative = (value: string) => ({
      mimeType: 'text/x-amp-html',
      headers: [{ name: 'Content-Disposition', value }],
    });
    expect(missesAttachments(alternative('inline; name=body'))).toBe(false);
    expect(missesAttachments(alternative('inline; filename=body'))).toBe(true);
    expect(missesAttachments(alternative("inline; filename*=utf-8''b"))).toBe(
      true,
    );
    expect(missesAttachments(alternative('inline; name=my body'))).toBe(true);
  });

  it('lists names, sizes and availability without downloading, then downloads, opens, shares and cleans up', async () => {
    expect.hasAssertions();
    const { gmail, id, inbox, close } = await opened({
      content: {
        text: 'See attached.',
        attachments: [
          {
            filename: '../Q3\u202Efdp.exe/report.pdf',
            mimeType: 'application/pdf',
            bytes: report,
          },
          {
            filename: 'archive.zip',
            mimeType: 'application/zip',
            bytes: [],
            size: attachmentLimit + 1,
          },
          {
            filename: 'forwarded.eml',
            mimeType: 'message/rfc822',
            bytes: [1, 2, 3],
          },
        ],
      },
    });

    expect(listed(inbox, id)).toStrictEqual([
      {
        locator: '0.1',
        name: 'notes.txt',
        mimeType: 'text/plain',
        size: notesText.length,
        state: { kind: 'available' },
      },
      {
        locator: '0.2',
        name: '_Q3fdp.exe_report.pdf',
        mimeType: 'application/pdf',
        size: report.length,
        state: { kind: 'available' },
      },
      {
        locator: '0.3',
        name: 'archive.zip',
        mimeType: 'application/zip',
        size: attachmentLimit + 1,
        state: { kind: 'oversized' },
      },
    ]);
    // Opening the message read only its readable body.
    expect(attachmentRequests(gmail)).toStrictEqual([]);

    const pdf = locatorOf(inbox, id, '_Q3fdp.exe_report.pdf');
    await inbox.downloadAttachment(id, pdf);
    await inbox.downloadAttachment(id, locatorOf(inbox, id, 'archive.zip'));

    expect(stateOf(inbox, id, '_Q3fdp.exe_report.pdf')).toStrictEqual(
      downloaded,
    );
    expect(stateOf(inbox, id, 'archive.zip')).toStrictEqual({
      kind: 'oversized',
    });
    // Only the requested attachment was downloaded, and its exact bytes were saved.
    expect(attachmentRequests(gmail).map(({ path }) => path)).toStrictEqual([
      `messages/${id}/attachments/file-0`,
    ]);
    expect([...gmail.savedFiles.values()]).toStrictEqual([
      { name: '_Q3fdp.exe_report.pdf', bytes: Uint8Array.from(report) },
    ]);

    await inbox.presentAttachment(id, pdf, 'open');
    await inbox.presentAttachment(id, pdf, 'share');
    expect(gmail.presentations).toStrictEqual([
      { name: '_Q3fdp.exe_report.pdf', action: 'open' },
      { name: '_Q3fdp.exe_report.pdf', action: 'share' },
    ]);

    // Closing the message deletes its Downloaded Attachments.
    close();
    expect(gmail.savedFiles.size).toBe(0);
  });

  it('rejects incomplete or undecodable downloads and saves nothing', async () => {
    expect.hasAssertions();
    const { gmail, id, inbox } = await opened({
      content: {
        text: 'Two damaged files.',
        attachments: [
          {
            filename: 'short.bin',
            mimeType: 'application/octet-stream',
            bytes: [1, 2, 3],
            size: 4,
          },
          {
            filename: 'garbled.bin',
            mimeType: 'application/octet-stream',
            bytes: [1, 2, 3],
            data: '***',
          },
        ],
      },
    });

    await inbox.downloadAttachment(id, locatorOf(inbox, id, 'short.bin'));
    await inbox.downloadAttachment(id, locatorOf(inbox, id, 'garbled.bin'));

    expect(stateOf(inbox, id, 'short.bin')).toStrictEqual({
      kind: 'unavailable',
      reason: 'damaged',
    });
    expect(stateOf(inbox, id, 'garbled.bin')).toStrictEqual({
      kind: 'unavailable',
      reason: 'damaged',
    });
    expect(gmail.savedFiles.size).toBe(0);
  });

  it('offers Download again when the mailbox generation changed during a download', async () => {
    expect.hasAssertions();
    const { gmail, id, inbox } = await opened();
    const notes = locatorOf(inbox, id, 'notes.txt');
    // A foreground verification renewed the mailbox while the file was being saved.
    gmail.failSave('mailbox-invalidated');
    await inbox.downloadAttachment(id, notes);
    expect(stateOf(inbox, id, 'notes.txt')).toStrictEqual(available);
    expect(gmail.savedFiles.size).toBe(0);
    await inbox.downloadAttachment(id, notes);
    expect(stateOf(inbox, id, 'notes.txt')).toStrictEqual(downloaded);
    expect(gmail.savedFiles.size).toBe(1);
  });

  it('retries an interrupted download and reports refused grants and removed messages', async () => {
    expect.hasAssertions();
    const { gmail, id, inbox } = await opened();
    const notes = locatorOf(inbox, id, 'notes.txt');

    gmail.fail({ code: 'unavailable' });
    await inbox.downloadAttachment(id, notes);
    expect(stateOf(inbox, id, 'notes.txt')).toStrictEqual({
      kind: 'unavailable',
      reason: 'download',
    });
    expect(gmail.savedFiles.size).toBe(0);

    await inbox.downloadAttachment(id, notes);
    expect(stateOf(inbox, id, 'notes.txt')).toStrictEqual(downloaded);
    expect([...gmail.savedFiles.values()]).toStrictEqual([
      { name: 'notes.txt', bytes: new TextEncoder().encode(notesText) },
    ]);

    const second = await opened();
    second.gmail.fail({ status: 401 });
    await second.inbox.downloadAttachment(
      second.id,
      locatorOf(second.inbox, second.id, 'notes.txt'),
    );
    expect(stateOf(second.inbox, second.id, 'notes.txt')).toStrictEqual({
      kind: 'unavailable',
      reason: 'authentication',
    });
    expect(second.inbox.getSnapshot()).toMatchObject({
      sync: 'authentication',
    });

    const third = await opened();
    third.gmail.remove(third.id);
    await third.inbox.downloadAttachment(
      third.id,
      locatorOf(third.inbox, third.id, 'notes.txt'),
    );
    expect(stateOf(third.inbox, third.id, 'notes.txt')).toStrictEqual({
      kind: 'unavailable',
      reason: 'missing',
    });
  });

  it('cancels a searched message download, including one already being saved, without keeping its file', async () => {
    expect.hasAssertions();
    const { gmail, id, inbox, close } = await opened({
      subject: 'Cancellation',
    });
    await inbox.searchGmail?.('Cancellation');
    gmail.setLabel(id, 'INBOX', false);
    await inbox.load();
    const notes = locatorOf(inbox, id, 'notes.txt');

    // Gmail is slow to answer: cancelling drops the download.
    const request = gmail.native.gmailRequest;
    const requesting = Promise.withResolvers<undefined>();
    const interrupted = Promise.withResolvers<undefined>();
    gmail.native.gmailRequest = async (path, query, scope) => {
      const { signal } = scope;
      requesting.resolve(undefined);
      // oxlint-disable-next-line promise/avoid-new -- The transport waits for cancellation, not a timer.
      await new Promise<void>((_resolve, reject) => {
        signal?.addEventListener(
          'abort',
          () => {
            interrupted.resolve(undefined);
            reject(new Error('synthetic cancellation'));
          },
          { once: true },
        );
      });
      return request(path, query, scope);
    };
    const first = inbox.downloadAttachment(id, notes);
    expect(stateOf(inbox, id, 'notes.txt')).toStrictEqual({
      kind: 'downloading',
    });
    await requesting.promise;
    inbox.cancelAttachment(id, notes);
    await interrupted.promise;
    expect(stateOf(inbox, id, 'notes.txt')).toStrictEqual(available);
    await first;
    expect(attachmentRequests(gmail)).toStrictEqual([]);
    gmail.native.gmailRequest = request;

    // Native code is still writing the file when the person cancels: the file is deleted.
    const save = gmail.native.saveAttachment;
    const saveGate = pauseGate();
    gmail.native.saveAttachment = async (...args) => {
      await saveGate.pass();
      return save(...args);
    };
    const second = inbox.downloadAttachment(id, notes);
    await saveGate.reached;
    inbox.cancelAttachment(id, notes);
    saveGate.open();
    await second;
    await Promise.resolve();

    expect(stateOf(inbox, id, 'notes.txt')).toStrictEqual(available);
    expect(gmail.savedFiles.size).toBe(0);

    // Last-reader closure also deletes files while a body refresh is still pending.
    gmail.native.saveAttachment = save;
    await inbox.downloadAttachment(id, notes);
    const open = gmail.native.openMessageBody;
    const openGate = pauseGate();
    gmail.native.openMessageBody = async (...args) => {
      await openGate.pass();
      return open(...args);
    };
    const refresh = inbox.readMessage(id, { refresh: true });
    await openGate.reached;
    // This journey's only reader ends before the body refresh can settle.
    close();
    expect(gmail.savedFiles.size).toBe(0);
    openGate.open();
    await refresh;
  });

  it('shares a running download with every caller until its file is saved', async () => {
    expect.hasAssertions();
    const { gmail, id, inbox } = await opened();
    const notes = locatorOf(inbox, id, 'notes.txt');
    const save = gmail.native.saveAttachment;
    const gate = pauseGate();
    gmail.native.saveAttachment = async (...args) => {
      await gate.pass();
      return save(...args);
    };
    // A subscriber asking again as the download starts receives the running operation.
    let reentered: Promise<void> | undefined = undefined;
    const unsubscribe = inbox.subscribe(() => {
      reentered ??= inbox.downloadAttachment(id, notes);
    });
    const first = inbox.downloadAttachment(id, notes);
    unsubscribe();
    const second = inbox.downloadAttachment(id, notes);
    expect(reentered).toBe(first);
    expect(second).toBe(first);

    let settled = false;
    const waiting = (async () => {
      await second;
      settled = true;
    })();
    await gate.reached;
    expect(settled).toBe(false);
    gate.open();
    await waiting;
    expect(stateOf(inbox, id, 'notes.txt')).toStrictEqual(downloaded);
    expect(attachmentRequests(gmail)).toHaveLength(1);
    expect(gmail.savedFiles.size).toBe(1);
  });

  it('keeps a download started after a cancellation when the cancelled one finishes saving', async () => {
    expect.hasAssertions();
    const { gmail, id, inbox } = await opened();
    const notes = locatorOf(inbox, id, 'notes.txt');
    const save = gmail.native.saveAttachment;
    // Each save waits until the journey releases it.
    const saves = [
      Promise.withResolvers<undefined>(),
      Promise.withResolvers<undefined>(),
    ];
    const saving = [
      Promise.withResolvers<undefined>(),
      Promise.withResolvers<undefined>(),
    ];
    let count = 0;
    gmail.native.saveAttachment = async (...args) => {
      const index = count;
      count += 1;
      saving[index]?.resolve(undefined);
      await saves[index]?.promise;
      return save(...args);
    };
    const cancelled = inbox.downloadAttachment(id, notes);
    await saving[0]?.promise;
    inbox.cancelAttachment(id, notes);
    const again = inbox.downloadAttachment(id, notes);
    expect(again).not.toBe(cancelled);
    await saving[1]?.promise;

    // The cancelled save finishes first: its file is deleted, and the new download is untouched.
    saves[0]?.resolve(undefined);
    await cancelled;
    expect(stateOf(inbox, id, 'notes.txt')).toStrictEqual({
      kind: 'downloading',
    });
    expect(inbox.downloadAttachment(id, notes)).toBe(again);
    saves[1]?.resolve(undefined);
    await again;
    expect(stateOf(inbox, id, 'notes.txt')).toStrictEqual(downloaded);
    expect([...gmail.savedFiles.values()]).toStrictEqual([
      { name: 'notes.txt', bytes: new TextEncoder().encode(notesText) },
    ]);
  });

  it('drops a downloaded file when a refresh changes its attachment at the same position', async () => {
    expect.hasAssertions();
    const { gmail, id, inbox } = await opened({
      content: {
        text: 'Report attached.',
        attachments: [
          {
            filename: 'report.pdf',
            mimeType: 'application/pdf',
            bytes: report,
          },
        ],
      },
    });
    const notes = locatorOf(inbox, id, 'notes.txt');
    const pdf = locatorOf(inbox, id, 'report.pdf');
    await inbox.downloadAttachment(id, notes);
    await inbox.downloadAttachment(id, pdf);
    expect(gmail.savedFiles.size).toBe(2);
    expect(stateOf(inbox, id, 'report.pdf')).toStrictEqual(downloaded);

    // The refreshed body names another file at the report's position.
    await gmail.native.commitMessageBody(
      { address: 'alex@example.invalid', generation: '0' },
      id,
      {
        document: cachedBody(gmail, id).replace(
          '"name":"report.pdf"',
          '"name":"report-v2.pdf"',
        ),
        tier: 'opened',
        protectedIds: [],
      },
    );
    await inbox.readMessage(id, { refresh: true });

    expect(stateOf(inbox, id, 'report-v2.pdf')).toStrictEqual(available);
    expect(stateOf(inbox, id, 'notes.txt')).toStrictEqual(downloaded);
    expect(
      [...gmail.savedFiles.values()].map(({ name }) => name),
    ).toStrictEqual(['notes.txt']);
  });

  it('downloads again when the saved file is gone, and forgets downloads with the Inbox', async () => {
    expect.hasAssertions();
    const { gmail, id, inbox } = await opened();
    const notes = locatorOf(inbox, id, 'notes.txt');
    await inbox.downloadAttachment(id, notes);
    // No window can show the preview: the valid file stays for the next try.
    gmail.failPresent('unavailable');
    await inbox.presentAttachment(id, notes, 'open');
    expect(stateOf(inbox, id, 'notes.txt')).toStrictEqual(downloaded);
    expect(gmail.savedFiles.size).toBe(1);
    // The system cleared the temporary file.
    gmail.savedFiles.clear();

    await inbox.presentAttachment(id, notes, 'open');
    expect(gmail.presentations).toStrictEqual([]);
    expect(stateOf(inbox, id, 'notes.txt')).toStrictEqual(available);

    await inbox.downloadAttachment(id, notes);
    expect(gmail.savedFiles.size).toBe(1);
    inbox.forget();
    expect(gmail.savedFiles.size).toBe(0);
  });

  it('saves a copy through Save to Files and reports what was saved, a cancellation or a failure', async () => {
    expect.hasAssertions();
    const { gmail, id, inbox } = await opened();
    const notes = locatorOf(inbox, id, 'notes.txt');
    await inbox.downloadAttachment(id, notes);

    await expect(inbox.saveAttachmentCopy(id, notes)).resolves.toStrictEqual({
      name: 'notes 2.txt',
      folder: 'Downloads',
      show: 'shareddocuments:///Downloads/notes%202.txt',
    });
    gmail.cancelSave();
    await expect(inbox.saveAttachmentCopy(id, notes)).resolves.toBe(
      'cancelled',
    );
    // A reply that names no Files location saved nothing the reader can show.
    vi.spyOn(gmail.native, 'presentAttachment').mockResolvedValueOnce({
      name: 'notes.txt',
      folder: 'Downloads',
      show: 'https://example.com/notes.txt',
    });
    await expect(inbox.saveAttachmentCopy(id, notes)).resolves.toBe('failed');
    // No window can show the picker: the temporary copy stays for the next try.
    gmail.failPresent('unavailable');
    await expect(inbox.saveAttachmentCopy(id, notes)).resolves.toBe('failed');
    expect(stateOf(inbox, id, 'notes.txt')).toStrictEqual(downloaded);
    // The system cleared the temporary copy: it downloads again.
    gmail.savedFiles.clear();
    await expect(inbox.saveAttachmentCopy(id, notes)).resolves.toBe('failed');
    expect(stateOf(inbox, id, 'notes.txt')).toStrictEqual(available);
    expect(gmail.presentations).toStrictEqual([
      { name: 'notes.txt', action: 'save' },
      { name: 'notes.txt', action: 'save' },
    ]);
  });

  it('saves, opens and shares a file downloaded before a foreground restore renewed the mailbox', async () => {
    expect.hasAssertions();
    const { gmail, id, inbox } = await opened();
    const notes = locatorOf(inbox, id, 'notes.txt');
    await inbox.downloadAttachment(id, notes);
    await inbox.saveAttachmentCopy(id, notes);
    // Show opened Files; returning to the app renewed the mailbox's generation. A save asked
    // before the Inbox opens the renewed generation waits for it, then saves.
    gmail.restore();
    const present = vi.spyOn(gmail.native, 'presentAttachment');
    const again = inbox.saveAttachmentCopy(id, notes);
    // Another request meanwhile is not presented, so the waiting one keeps its window.
    await expect(inbox.saveAttachmentCopy(id, notes)).resolves.toBe('failed');
    await inbox.load();

    await expect(again).resolves.toMatchObject({ name: 'notes 2.txt' });
    // Native code keeps a refused request's window by its name, which the repeat reuses.
    const [waiting, other, repeated] = present.mock.calls.map(
      (call) => call[3],
    );
    expect([repeated, other === waiting]).toStrictEqual([waiting, false]);
    await inbox.presentAttachment(id, notes, 'open');
    await inbox.presentAttachment(id, notes, 'share');
    expect(stateOf(inbox, id, 'notes.txt')).toStrictEqual(downloaded);
    expect(gmail.presentations.map(({ action }) => action)).toStrictEqual([
      'save',
      'save',
      'open',
      'share',
    ]);
    expect(attachmentRequests(gmail)).toHaveLength(1);
  });

  it('keeps the file when the Inbox cannot open the renewed mailbox a save waits for', async () => {
    expect.hasAssertions();
    const { gmail, id, inbox } = await opened();
    const notes = locatorOf(inbox, id, 'notes.txt');
    await inbox.downloadAttachment(id, notes);
    gmail.restore();
    const again = inbox.saveAttachmentCopy(id, notes);
    gmail.failOpen('unavailable');
    await inbox.load();

    await expect(again).resolves.toBe('failed');
    // One asked after the reopen failed settles too.
    await expect(inbox.saveAttachmentCopy(id, notes)).resolves.toBe('failed');
    expect(stateOf(inbox, id, 'notes.txt')).toStrictEqual(downloaded);
    // The next load opens the renewed mailbox, and Save to Files presents the kept file.
    await inbox.load();
    await expect(inbox.saveAttachmentCopy(id, notes)).resolves.toMatchObject({
      name: 'notes 2.txt',
    });
  });

  it("saves a file downloaded before a foreground restore while Gmail's usage limit pauses the Inbox", async () => {
    expect.hasAssertions();
    const { gmail, id, inbox } = await opened();
    const notes = locatorOf(inbox, id, 'notes.txt');
    await inbox.downloadAttachment(id, notes);
    const until = new Date(Date.now() + 3_600_000).toISOString();
    gmail.fail({
      status: 429,
      body: JSON.stringify({
        error: {
          errors: [{ reason: 'rateLimitExceeded' }],
          message: `Rate limit exceeded. Retry after ${until}`,
        },
      }),
    });
    await inbox.load();
    expect(inbox.getSnapshot()).toMatchObject({ sync: 'retry' });
    const requests = gmail.requests.length;
    gmail.restore();
    // While the paused Inbox cannot open its cache, a save fails and keeps the file.
    gmail.failOpen('unavailable');
    await inbox.load();
    await expect(inbox.saveAttachmentCopy(id, notes)).resolves.toBe('failed');
    expect(stateOf(inbox, id, 'notes.txt')).toStrictEqual(downloaded);
    const again = inbox.saveAttachmentCopy(id, notes);
    // Returning to the app reloads the paused Inbox from its cache, asking Gmail nothing.
    await inbox.load();

    await expect(again).resolves.toMatchObject({ name: 'notes 2.txt' });
    expect(gmail.requests).toHaveLength(requests);
  });

  it('lists attachments for a body cached before their metadata was kept, once Gmail answers', async () => {
    expect.hasAssertions();
    const { gmail, id, inbox, close } = await opened();
    const legacy = cachedBody(gmail, id).replace(
      /,"attachments":\[[^\]]*\]/u,
      '',
    );
    expect(legacy).not.toContain('attachments');
    await gmail.native.commitMessageBody(
      { address: 'alex@example.invalid', generation: '0' },
      id,
      { document: legacy, tier: 'opened', protectedIds: [] },
    );
    close();

    gmail.fail({ code: 'unavailable' });
    const offline = inbox.retainMessage(id);
    await inbox.readMessage(id);
    expect(inbox.messageAttachments(id)).toBeUndefined();
    offline();

    const online = inbox.retainMessage(id);
    await inbox.readMessage(id);
    expect(listed(inbox, id).map(({ name }) => name)).toStrictEqual([
      'notes.txt',
    ]);
    expect(cachedBody(gmail, id)).toContain('"name":"notes.txt"');
    online();
  });
  /* oxlint-enable vitest/max-expects */

  it('never lists files inside attached messages or contradictory containers', () => {
    expect.hasAssertions();
    const file = (filename: string) => ({
      mimeType: 'application/pdf',
      filename,
      headers: [{ name: 'Content-Disposition', value: 'attachment' }],
      body: { size: 3, attachmentId: 'synthetic' },
    });
    const payload = {
      mimeType: 'multipart/mixed',
      parts: [
        { mimeType: 'text/plain', body: { size: 2, data: 'aGk' } },
        // Gmail names an attached message, but its repeated headers disagree.
        {
          mimeType: 'message/rfc822',
          headers: [
            { name: 'Content-Type', value: 'message/rfc822' },
            { name: 'Content-Type', value: 'text/plain' },
          ],
          parts: [file('inside-message.pdf')],
        },
        // A container whose declarations contradict each other.
        {
          mimeType: 'multipart/mixed',
          headers: [
            { name: 'Content-Type', value: 'multipart/mixed' },
            { name: 'Content-Type', value: 'multipart/alternative' },
          ],
          parts: [file('inside-container.pdf')],
        },
        // Gmail's type disagrees with the only Content-Type header.
        {
          mimeType: 'application/octet-stream',
          headers: [{ name: 'Content-Type', value: 'multipart/mixed' }],
          parts: [file('inside-ambiguous.pdf')],
        },
        file('outer.pdf'),
        // A named message leaf stays excluded even when its headers disagree.
        {
          ...file('forwarded.eml'),
          mimeType: 'message/rfc822',
          headers: [
            { name: 'Content-Type', value: 'application/pdf' },
            { name: 'Content-Type', value: 'text/plain' },
          ],
        },
        // Any attached-message header counts, including a later repeated one.
        {
          ...file('header-message.eml'),
          headers: [
            { name: 'Content-Type', value: 'application/pdf' },
            { name: 'Content-Type', value: '(forwarded) MESSAGE/RFC822' },
          ],
        },
        // A contradictory ordinary leaf needs no subtree interpretation.
        {
          ...file('ambiguous.pdf'),
          headers: [
            { name: 'Content-Type', value: 'application/pdf' },
            { name: 'Content-Type', value: 'text/plain' },
          ],
        },
        // Case, comments and parameters do not contradict the media type.
        {
          mimeType: 'MULTIPART/MIXED',
          headers: [
            {
              name: 'cOnTeNt-TyPe',
              value: '(mail) Multipart/Mixed; boundary="synthetic"',
            },
          ],
          parts: [file('consistent.pdf')],
        },
        // A container needs only one source of a non-empty media type.
        {
          headers: [{ name: 'Content-Type', value: 'multipart/mixed' }],
          parts: [file('header-only.pdf')],
        },
        // A present but empty Gmail type is not an absent declaration.
        {
          mimeType: '',
          headers: [{ name: 'Content-Type', value: 'multipart/mixed' }],
          parts: [file('empty-type.pdf')],
        },
      ],
    };
    expect(
      receivedAttachments(payload).map(({ name, mimeType }) => ({
        name,
        mimeType,
      })),
    ).toStrictEqual([
      { name: 'outer.pdf', mimeType: 'application/pdf' },
      { name: 'ambiguous.pdf', mimeType: 'application/octet-stream' },
      { name: 'consistent.pdf', mimeType: 'application/pdf' },
      { name: 'header-only.pdf', mimeType: 'application/pdf' },
    ]);
  });

  it('bounds the work done for a sender-supplied file name of any length', () => {
    expect.hasAssertions();
    // A name as large as a Gmail response allows still yields a short, extension-keeping name.
    expect(safeFilename(`${'a'.repeat(8_000_000)}.pdf`)).toBe(
      `${'a'.repeat(116)}.pdf`,
    );
    // Only the first 960 and last 64 UTF-16 units are read: a middle padded past the
    // first window never reaches the cleaned name.
    expect(
      safeFilename(`${'\u0000'.repeat(960)}${'x'.repeat(200)}end.pdf`),
    ).toBe(`${'x'.repeat(57)}end.pdf`);
    // A discarded suffix never makes a dot in the retained head the file's extension,
    // including when removing padding leaves a name below the output bounds.
    expect([
      safeFilename(
        `${'a'.repeat(956)}.pdf${'x'.repeat(200)}${'\u0000'.repeat(64)}`,
      ),
      safeFilename(
        `invoice.pdf${'\u0000'.repeat(1000)}.exe${'\u0000'.repeat(64)}`,
      ),
    ]).toStrictEqual(['a'.repeat(120), 'invoice_pdf']);
    // Splitting either end of a surrogate pair leaves no lone surrogate, even when the
    // cleaned prefix is short enough that the split character would reach the output.
    expect([
      safeFilename(`${'\u0000'.repeat(959)}📎${'x'.repeat(200)}end.pdf`),
      safeFilename(
        `${'\u0000'.repeat(960)}${'x'.repeat(200)}📎${'y'.repeat(59)}.pdf`,
      ),
    ]).toStrictEqual([`${'x'.repeat(57)}end.pdf`, `${'y'.repeat(59)}.pdf`]);
    // Names through the window bound retain ordinary Unicode normalization and suffixes.
    expect(safeFilename(`Re\u0301sume\u0301.${'a'.repeat(1011)}.pdf`)).toBe(
      `Résumé.${'a'.repeat(109)}.pdf`,
    );
  });

  it('keeps file names safe to show and save', () => {
    expect.hasAssertions();
    expect(safeFilename(String.raw`..\..\etc/passwd`)).toBe('_.._etc_passwd');
    expect(safeFilename(' .hidden ')).toBe('hidden');
    expect(safeFilename('in\u0000voice\u200F.pdf')).toBe('invoice.pdf');
    expect(safeFilename('...')).toBe('attachment');
    expect([
      safeFilename(`${'a'.repeat(200)}.docx`),
      safeFilename(`${'📎'.repeat(100)}.pdf`),
      // A real extension too long to keep never exposes an earlier one.
      safeFilename(`${'a'.repeat(116)}.pdf${'b'.repeat(10)}.${'x'.repeat(17)}`),
      // The byte bound can require shortening even below 120 characters.
      safeFilename(
        `${'文'.repeat(83)}ab.pdf${'b'.repeat(10)}.${'x'.repeat(17)}`,
      ),
    ]).toStrictEqual([
      `${'a'.repeat(115)}.docx`,
      `${'📎'.repeat(62)}.pdf`,
      `${'a'.repeat(116)}_pdf`,
      `${'文'.repeat(83)}ab_pdf`,
    ]);
  });
});
