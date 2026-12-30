import { english } from '@private-email/localization';
import { decodeBodyDocument } from '@private-email/mail-core/message-body';
import * as Option from 'effect/Option';

import type { GmailInboxState } from '../src/inbox-store.ts';

import { sendingMailboxes } from '../src/drafts.ts';
import { quickActions } from '../src/gmail-actions.ts';
import { createInboxStore, threadMessages } from '../src/inbox-store.ts';
import {
  createGmailSearch,
  createMailboxes,
  inboxMessages,
} from '../src/mailboxes.ts';
import {
  createRegistration,
  defaultProfile,
  mailboxesOf,
  registrationScreen,
} from '../src/registration.ts';
import { forwardedAttachments } from '../src/responses.ts';
import {
  createSyntheticGmail,
  syntheticConnections,
} from '../src/testing/gmail-mailbox.ts';
import { createSyntheticGraph } from '../src/testing/graph-mailbox.ts';
import { createRegistrationScenario } from '../src/testing/registration-scenarios.ts';
import { syntheticMailboxes } from '../src/testing/registration-vault.ts';
import { pair, ready, rich } from './expectations.ts';
import { png } from './remote-content-fixture.ts';

const microsoftInbox = (graph: ReturnType<typeof createSyntheticGraph>) =>
  createInboxStore(graph.native, { provider: 'microsoft-graph' });

const interceptGraph = (
  graph: ReturnType<typeof createSyntheticGraph>,
  reply: (url: string) => { status: number; body: string } | undefined,
) => ({
  ...graph.native,
  graphRequest: (
    url: string,
    scope: Parameters<typeof graph.native.graphRequest>[1],
  ) => {
    const intercepted = reply(url);
    return intercepted === undefined
      ? graph.native.graphRequest(url, scope)
      : Promise.resolve(intercepted);
  },
});

// Graph refuses every read outside a delta round as gone.
const goneOutsideDelta = (url: string) =>
  url.includes('/delta?') ? undefined : { status: 410, body: '{}' };

const deltaReply = (url: string, value: readonly unknown[] | undefined) =>
  value !== undefined && url.includes('$deltatoken')
    ? {
        status: 200,
        body: JSON.stringify({
          value,
          '@odata.deltaLink':
            "https://graph.microsoft.com/v1.0/me/mailfolders('inbox')/messages/delta?$deltatoken=4",
        }),
      }
    : undefined;

const unavailableMetadata = (url: string, status: number) =>
  /\/attachments(?:\?|$)/u.test(url) ? { status, body: '{}' } : undefined;

const unavailableMessage = (id: string) => (url: string) =>
  url.includes(`/messages/${id}?`) ? { status: 503, body: '{}' } : undefined;

const threadWithAttachments = () => {
  const graph = createSyntheticGraph({ pageSize: 1 });
  const conversation = 'plans';
  const notes = { name: 'notes.txt', contentType: 'text/plain', bytes: [65] };
  const opened = graph.deliver({ conversation, attachments: [notes] });
  const sent = graph.deliver({
    conversation,
    folder: 'sentitems',
    body: { contentType: 'text', content: 'Updated notes attached.' },
    attachments: [
      { ...notes, bytes: [66] },
      { ...notes, name: 'agenda.txt' },
    ],
  });
  return { graph, opened, sent, notes };
};

const failSecondAttachmentPageOnce = (id: string) => {
  let failed = false;
  return (url: string) => {
    if (failed || !url.endsWith(`/${id}/attachments?$skip=1`)) {
      return undefined;
    }
    failed = true;
    return { status: 503, body: '{}' };
  };
};

const holdSecondAttachmentPage = (
  graph: ReturnType<typeof createSyntheticGraph>,
  sent: string,
) => {
  const request = graph.native.graphRequest;
  const secondPage = Promise.withResolvers<number>();
  const release = Promise.withResolvers<undefined>();
  graph.native.graphRequest = async (url, owner) => {
    const page = await request(url, owner);
    if (url.endsWith(`/${sent}/attachments?$skip=1`)) {
      secondPage.resolve(page.status);
      await release.promise;
    }
    return page;
  };
  return {
    status: secondPage.promise,
    release: () => release.resolve(undefined),
  };
};

const metadataSync = (status: number) =>
  status === 401 ? 'authentication' : 'current';

const unavailableImage = (url: string) =>
  url.includes('/attachments/') ? { status: 503, body: '{}' } : undefined;

// Message reads in order; the folders organizing lists with each synchronization are left out.
const messageReads = (graph: ReturnType<typeof createSyntheticGraph>) =>
  graph.requests.filter(
    (url) => !/\/mailfolders(?:\/[^/]+)?$/u.test(url.pathname.toLowerCase()),
  );
// The Graph reads by kind: Inbox lists, delta rounds from the start, and delta links.
const reads = (graph: ReturnType<typeof createSyntheticGraph>) =>
  messageReads(graph).map((url) => {
    if (url.pathname.toLowerCase().endsWith('/mailfolders/inbox/messages')) {
      return 'list';
    }
    if (url.searchParams.has('$deltatoken')) {
      return 'changes';
    }
    return url.pathname.includes('/delta') ? 'delta' : 'message';
  });

const repeatingDelta = (
  graph: ReturnType<typeof createSyntheticGraph>,
  state: { pages: number; repeated: boolean; requested: string[] },
  link: string,
) =>
  interceptGraph(graph, (url) => {
    if (!url.includes('/delta')) {
      return undefined;
    }
    state.requested.push(url);
    if (!state.repeated) {
      return {
        status: 200,
        body: JSON.stringify({
          value: [],
          '@odata.deltaLink': link.replace(
            '$skiptoken=repeated',
            '$deltatoken=done',
          ),
        }),
      };
    }
    state.pages += 1;
    // A final refusal makes the unfenced implementation settle rather than hang this regression.
    return state.pages > 200
      ? { status: 503, body: '{}' }
      : {
          status: 200,
          body: JSON.stringify({ value: [], '@odata.nextLink': link }),
        };
  });

// The MIME of message `id`, which alone holds its invitation, cannot be read.
const unavailableInvitation = (id: string) => (url: string) =>
  url.endsWith(`/messages/${id}/$value`)
    ? { status: 503, body: '{}' }
    : undefined;

// Message `id` open from a copy saved without its inline images, which the next refresh loads.
const openedWithoutImages = async (
  graph: ReturnType<typeof createSyntheticGraph>,
  id: string,
  online: Parameters<typeof interceptGraph>[1] = () => undefined,
) => {
  const earlier = microsoftInbox(graph);
  await earlier.load();
  const release = earlier.retainMessage(id);
  await earlier.readMessage(id);
  release();
  earlier.forget();
  const { images: _, ...copy } = Option.getOrThrow(
    decodeBodyDocument(graph.cachedBodies().get(id)),
  );
  graph.cachedBodies().set(id, JSON.stringify(copy));
  let answer: Parameters<typeof interceptGraph>[1] = unavailableMessage(id);
  const inbox = createInboxStore(
    {
      ...interceptGraph(graph, (url) => answer(url)),
      openMessageBody: async () => ({ document: JSON.stringify(copy) }),
    },
    { provider: 'microsoft-graph' },
  );
  await inbox.load();
  const close = inbox.retainMessage(id);
  await inbox.readMessage(id);
  answer = online;
  return { inbox, close };
};

describe('reading Microsoft mail through Graph', () => {
  /* oxlint-disable vitest/max-expects -- Each journey proves one synchronization path end to end. */
  it('keeps messages without a conversation identity separate and orders shared conversations after relaunch', async () => {
    expect.hasAssertions();
    const graph = createSyntheticGraph({ messages: 4 });
    const native = {
      ...graph.native,
      graphRequest: async (
        url: string,
        scope: Parameters<typeof graph.native.graphRequest>[1],
      ) => {
        const reply = await graph.native.graphRequest(url, scope);
        return {
          ...reply,
          body: reply.body
            .replaceAll(
              '"conversationId":"conversation-1"',
              '"conversationId":""',
            )
            .replaceAll(
              '"conversationId":"conversation-2"',
              '"conversationId":""',
            )
            .replaceAll(
              '"conversationId":"conversation-4"',
              '"conversationId":"conversation-3"',
            ),
        };
      },
    };
    const inbox = createInboxStore(native, { provider: 'microsoft-graph' });
    await inbox.load();
    const state = ready(inbox.getSnapshot());
    const [newest, earlier] = pair(state.messages);
    expect(threadMessages(state, newest.id).map(({ id }) => id)).toStrictEqual([
      newest.id,
      earlier.id,
    ]);
    for (const message of state.messages.slice(2)) {
      expect(threadMessages(state, message.id)).toStrictEqual([message]);
    }
    // An older cache may already contain blank identities; offline reopening must isolate them too.
    const reopened = createInboxStore(
      {
        ...native,
        openMailbox: async () => {
          const cached = await native.openMailbox();
          return {
            ...cached,
            availability: 'retry',
            document: cached.document?.replaceAll(
              /"threadId":"AAMk[^"]+"/gu,
              '"threadId":""',
            ),
          };
        },
      },
      { provider: 'microsoft-graph' },
    );
    await reopened.load();
    expect(threadMessages(reopened.getSnapshot(), newest.id)).toStrictEqual(
      threadMessages(state, newest.id),
    );
    for (const message of ready(reopened.getSnapshot()).messages.slice(2)) {
      expect(threadMessages(reopened.getSnapshot(), message.id)).toStrictEqual([
        message,
      ]);
    }
  });

  it('bounds repeated delta continuation pages and resumes the saved checkpoint on retry', async () => {
    expect.hasAssertions();
    const graph = createSyntheticGraph({ messages: 1 });
    const link =
      'https://graph.microsoft.com/v1.0/me/mailFolders/inbox/messages/delta?$skiptoken=repeated';
    const requested: string[] = [];
    const state = { pages: 0, repeated: true, requested };
    const native = repeatingDelta(graph, state, link);
    const inbox = createInboxStore(native, { provider: 'microsoft-graph' });
    await inbox.load();
    expect(state.pages).toBeLessThanOrEqual(200);
    expect(ready(inbox.getSnapshot())).toMatchObject({
      sync: 'retry',
      messages: [{ subject: 'Synthetic message 0' }],
    });
    expect(graph.commits.at(-1)).toContain(link);
    const completed = state.requested.length;
    state.repeated = false;
    const resumed = createInboxStore(native, { provider: 'microsoft-graph' });
    await resumed.load();
    expect(state.requested[completed]).toBe(link);
    expect(ready(resumed.getSnapshot())).toMatchObject({
      sync: 'current',
      messages: [{ subject: 'Synthetic message 0' }],
    });
  });

  it('lists the Inbox, completes its delta round and applies later changes after relaunch', async () => {
    expect.hasAssertions();
    const graph = createSyntheticGraph({ messages: 4, pageSize: 2 });
    const latest = graph.deliver({
      from: { name: 'Maya Chen', address: 'maya@example.invalid' },
      subject: 'Studio review',
      preview: 'Bring your notes',
    });
    const inbox = microsoftInbox(graph);
    await inbox.load();

    const synced = ready(inbox.getSnapshot());
    expect(synced).toMatchObject({
      address: 'casey@example.invalid',
      sync: 'current',
    });
    expect(synced.messages).toHaveLength(5);
    expect(synced.messages[0]).toStrictEqual({
      id: latest,
      threadId: 'conversation-5',
      sender: 'Maya Chen',
      address: 'maya@example.invalid',
      subject: 'Studio review',
      preview: 'Bring your notes',
      receivedAt: expect.stringMatching(/^2026-09-01T\d\d:\d\d:00\.000Z$/u),
      unread: true,
      labels: ['INBOX', 'UNREAD'],
      list: '',
    });
    // Microsoft mail offers Graph's actions, without Gmail's star.
    expect(
      synced.messages
        .slice(0, 1)
        .flatMap((message) =>
          quickActions(english, message, { provider: 'microsoft-graph' }),
        )
        .map(({ name }) => name),
    ).toStrictEqual(['read', 'archive', 'trash', 'spam']);
    // The Inbox shows after one list; the delta round walks every page, then the Inbox is
    // listed again so nothing changed during the round is missed, and the round's link finds
    // nothing newer.
    expect(reads(graph)).toStrictEqual([
      'list',
      'list',
      'list',
      'delta',
      'delta',
      'delta',
      'list',
      'list',
      'list',
      'changes',
    ]);
    expect(graph.commits.at(-1)).toContain('"kind":"graph-current"');

    const arrived = graph.deliver({ subject: 'New arrival' });
    const [, read = '', removed = ''] = synced.messages.map(({ id }) => id);
    graph.markRead(read);
    graph.remove(removed);
    graph.requests.length = 0;
    inbox.forget();

    const relaunched = microsoftInbox(graph);
    await relaunched.load();
    const updated = ready(relaunched.getSnapshot());
    // One delta page carries every change; its new link then finds nothing newer.
    expect(reads(graph)).toStrictEqual([
      'changes',
      'message',
      'message',
      'message',
      'changes',
    ]);
    expect(updated.messages.map(({ id }) => id)).toContain(arrived);
    expect(updated.messages.map(({ id }) => id)).not.toContain(removed);
    expect(updated.messages.find(({ id }) => id === read)?.unread).toBe(false);
    expect(updated.messages).toHaveLength(5);

    // An unchanged Inbox returning the same link commits only its synchronization time.
    const commits = graph.commits.length;
    await relaunched.load();
    expect(graph.commits).toHaveLength(commits + 1);
    expect(ready(relaunched.getSnapshot()).messages).toStrictEqual(
      updated.messages,
    );
    expect(ready(relaunched.getSnapshot()).sync).toBe('current');

    // A fresh link from an empty round is saved, once per synchronization beside its time, and
    // used next time.
    graph.rotateDelta();
    graph.requests.length = 0;
    await relaunched.load();
    expect(reads(graph)).toStrictEqual(['changes']);
    expect(graph.commits).toHaveLength(commits + 3);
    expect(graph.commits.at(-1)).toContain('$deltatoken=');
    expect(graph.commits.at(-1)).toContain('r1');
    await relaunched.load();
    expect(reads(graph)).toStrictEqual(['changes', 'changes']);
    expect(messageReads(graph).at(-1)?.searchParams.get('$deltatoken')).toMatch(
      /r1$/u,
    );
    expect(graph.commits).toHaveLength(commits + 5);
    expect(ready(relaunched.getSnapshot()).sync).toBe('current');
  });

  it('lists again when Graph expires the delta link, showing saved mail meanwhile', async () => {
    expect.hasAssertions();
    const graph = createSyntheticGraph({ messages: 3, pageSize: 2 });
    const inbox = microsoftInbox(graph);
    await inbox.load();
    const saved = ready(inbox.getSnapshot()).messages;
    graph.expireDelta();
    const arrived = graph.deliver({ subject: 'After expiry' });
    graph.requests.length = 0;
    const published: GmailInboxState[] = [];
    inbox.subscribe(() => {
      published.push(inbox.getSnapshot());
    });

    await inbox.load();
    expect(reads(graph)).toStrictEqual([
      'changes',
      'list',
      'list',
      'delta',
      'delta',
      'list',
      'list',
      'changes',
    ]);
    expect(published[0]).toMatchObject({ messages: saved, sync: 'syncing' });
    const relisted = ready(inbox.getSnapshot());
    expect(relisted.sync).toBe('current');
    expect(relisted.messages.map(({ id }) => id)).toStrictEqual([
      arrived,
      ...saved.map(({ id }) => id),
    ]);
  });

  it('fails a 410 Gone on a read outside a delta round for a later synchronization', async () => {
    expect.hasAssertions();
    const graph = createSyntheticGraph();
    const id = graph.deliver({ subject: 'Listed after the refusal' });
    const inbox = createInboxStore(interceptGraph(graph, goneOutsideDelta), {
      provider: 'microsoft-graph',
    });

    await inbox.load();
    expect(ready(inbox.getSnapshot())).toMatchObject({
      sync: 'retry',
      messages: [],
    });
    inbox.forget();
    const relaunched = microsoftInbox(graph);
    await relaunched.load();
    expect(ready(relaunched.getSnapshot())).toMatchObject({
      sync: 'current',
      messages: [{ id }],
    });
  });

  it('fills a full cache again from Graph when a cached message leaves the Inbox', async () => {
    expect.hasAssertions();
    const graph = createSyntheticGraph({ messages: 201, pageSize: 100 });
    const inbox = microsoftInbox(graph);
    await inbox.load();
    const listed = ready(inbox.getSnapshot()).messages;
    expect(listed).toHaveLength(200);
    const [{ id: first } = { id: '' }] = listed;
    graph.remove(first);
    graph.requests.length = 0;

    await inbox.load();
    const refilled = ready(inbox.getSnapshot()).messages;
    expect(reads(graph)).toStrictEqual([
      'changes',
      'message',
      'list',
      'changes',
    ]);
    expect(refilled).toHaveLength(200);
    expect(refilled.map(({ id }) => id)).not.toContain(first);
    // The oldest Inbox message, beyond the cache before, now fits.
    expect(refilled.at(-1)?.subject).toBe('Synthetic message 0');
  });

  it('reconciles partial and repeated delta identities against their current Inbox state', async () => {
    expect.hasAssertions();
    const graph = createSyntheticGraph({ messages: 2 });
    let delta: readonly unknown[] | undefined = undefined;
    const inbox = createInboxStore(
      interceptGraph(graph, (url) => {
        const reply = deltaReply(url, delta);
        delta = undefined;
        return reply;
      }),
      { provider: 'microsoft-graph' },
    );
    await inbox.load();
    const [read, removed] = pair(ready(inbox.getSnapshot()).messages);
    graph.markRead(read.id);
    graph.remove(removed.id);
    delta = [
      { id: read.id, isRead: true },
      {
        id: removed.id,
        receivedDateTime: removed.receivedAt,
        subject: 'Stale change',
      },
      { id: removed.id, '@removed': { reason: 'deleted' } },
    ];
    await inbox.load();
    expect(ready(inbox.getSnapshot())).toMatchObject({ sync: 'current' });
    expect(ready(inbox.getSnapshot()).messages).toStrictEqual([
      { ...read, unread: false },
    ]);
  });

  it('marks listed, changed and found messages with an attachment, but not one with only an inline image', async () => {
    expect.hasAssertions();
    const graph = createSyntheticGraph({ messages: 0 });
    const file = { name: 'notes.txt', contentType: 'text/plain', bytes: [1] };
    const listed = graph.deliver({ subject: 'Listed', attachments: [file] });
    const inline = graph.deliver({
      subject: 'Inline',
      attachments: [{ ...file, isInline: true, contentId: 'logo@example' }],
    });
    const inbox = microsoftInbox(graph);
    await inbox.load();
    const changed = graph.deliver({ subject: 'Changed', attachments: [file] });
    graph.requests.length = 0;
    await inbox.load();
    expect(reads(graph)).toContain('changes');
    expect(
      ready(inbox.getSnapshot()).messages.map(({ id, attachment }) => [
        id,
        attachment,
      ]),
    ).toStrictEqual([
      [changed, true],
      [inline, undefined],
      [listed, true],
    ]);
    await expect(
      inbox.searchGmail('Changed', undefined),
    ).resolves.toMatchObject({
      kind: 'found',
      messages: [{ id: changed, attachment: true }],
    });
  });

  it('retries a Sent reply’s body without reopening the Microsoft Thread', async () => {
    expect.hasAssertions();
    const graph = createSyntheticGraph();
    const conversation = 'plans';
    const body = { contentType: 'text', content: 'Lunch at noon?' } as const;
    const opened = graph.deliver({ conversation, body });
    const sent = graph.deliver({
      conversation,
      folder: 'sentitems',
      recipients: { to: ['rowan@example.invalid'] },
      body: { contentType: 'text', content: 'Noon works.' },
    });
    const inbox = microsoftInbox(graph);
    const thread = () =>
      threadMessages(inbox.getSnapshot(), opened).map(({ id }) => id);
    const readable = (text: string) => ({
      kind: 'ready',
      presentation: { readable: { paragraphs: [[{ text }]] } },
    });
    await inbox.load();
    await inbox.readMessage(opened);
    expect(thread()).toStrictEqual([opened]);
    await expect(inbox.findThread(opened)).resolves.toBe('complete');

    for (const response of [
      { status: 503 },
      { status: 200, body: JSON.stringify({ id: opened, body }) },
    ]) {
      graph.fail(response);
      await inbox.readMessage(sent);
      expect(inbox.messageBody(sent)).toStrictEqual({
        kind: 'unavailable',
        reason: 'download',
      });
      expect(inbox.messageBody(opened)).toMatchObject(readable(body.content));
      expect(thread()).toStrictEqual([sent, opened]);
    }

    await inbox.readMessage(sent);
    expect(inbox.messageBody(sent)).toMatchObject(readable('Noon works.'));
    expect(thread()).toStrictEqual([sent, opened]);
  });

  it('collapses history after an Original Message separator only in plain-text Graph replies', async () => {
    expect.hasAssertions();
    const graph = createSyntheticGraph();
    const conversation = 'lunch';
    const opened = graph.deliver({
      conversation,
      body: { contentType: 'text', content: 'Lunch at noon?' },
    });
    const sent = {
      conversation,
      folder: 'sentitems',
      recipients: { to: ['rowan@example.invalid'] },
    };
    const history = '-----Original Message-----\nLunch at noon?';
    const plain = graph.deliver({
      ...sent,
      body: { contentType: 'text', content: `Yes.\n\n${history}` },
    });
    const html = graph.deliver({
      ...sent,
      body: {
        contentType: 'html',
        content: `<p>See you there.</p><pre>${history}</pre>`,
      },
    });
    const inbox = microsoftInbox(graph);
    await inbox.load();
    await expect(inbox.findThread(opened)).resolves.toBe('complete');
    await inbox.readMessage(plain);
    await inbox.readMessage(html);

    expect(
      threadMessages(inbox.getSnapshot(), opened).map(({ id }) => id),
    ).toStrictEqual([html, plain, opened]);
    expect(inbox.messageBody(plain)).toMatchObject({
      kind: 'ready',
      presentation: {
        readable: { paragraphs: [[{ text: 'Yes.' }], [{ text: history }]] },
        withoutQuotedHistory: {
          readable: { paragraphs: [[{ text: 'Yes.' }]] },
        },
      },
    });
    const reply = inbox.messageBody(html);
    const { document } = rich(reply);
    expect(document).toContain('See you there.');
    expect(document).toContain(history);
    expect(reply).not.toHaveProperty('presentation.withoutQuotedHistory');
  });

  it('reads an HTML body with its inline image, answers it, and downloads an attachment by its own size', async () => {
    expect.hasAssertions();
    const graph = createSyntheticGraph();
    const logo = [...Buffer.from(png(40, 30), 'base64')];
    const notes = [...Buffer.from('Notes here.\n')];
    const id = graph.deliver({
      subject: 'Plans',
      body: {
        contentType: 'html',
        content: '<p>Garden plans ✿</p><img src="cid:logo@example" alt="Logo">',
      },
      attachments: [
        {
          name: 'logo.png',
          contentType: 'image/png',
          bytes: logo,
          isInline: true,
          contentId: 'logo@example',
        },
        { name: 'notes.txt', contentType: 'text/plain', bytes: notes },
      ],
      headers: [{ name: 'References', value: '<earlier@example.invalid>' }],
    });
    const inbox = microsoftInbox(graph);
    await inbox.load();
    const close = inbox.retainMessage(id);
    await inbox.readMessage(id);

    const body = rich(inbox.messageBody(id));
    expect(body.document).toContain('Garden plans ✿');
    expect(body.document).toContain('src="data:image/png;base64,');
    // The inline image is not offered as a file; Graph's approximate size is shown until download.
    expect(inbox.messageAttachments(id)).toStrictEqual([
      {
        locator: '0.1',
        name: 'notes.txt',
        mimeType: 'text/plain',
        size: notes.length + 120,
        state: { kind: 'available' },
      },
    ]);
    expect(inbox.responseSource(id)?.headers).toStrictEqual({
      from: '"Rowan Hale" <rowan@example.invalid>',
      to: '"Casey" <casey@example.invalid>',
      messageId: `<${id}@example.invalid>`,
      references: '<earlier@example.invalid>',
    });

    // Graph's base64 answer reports its progress as file bytes of the listed size.
    const request = graph.native.graphRequest;
    graph.native.graphRequest = async (url, mailbox) => {
      // oxlint-disable-next-line vitest/no-conditional-in-test -- Only the attachment read reports progress.
      if (url.includes('/attachments/')) {
        mailbox.progress?.(16);
      }
      return request(url, mailbox);
    };
    const progress = vi.fn<(received: number, size: number) => void>();
    await inbox.downloadAttachment(id, '0.1', { progress });
    expect(progress).toHaveBeenCalledWith(12, notes.length + 120);
    expect(inbox.messageAttachments(id)?.[0]?.state).toStrictEqual({
      kind: 'downloaded',
    });
    expect([...graph.savedFiles.values()]).toStrictEqual([
      { name: 'notes.txt', bytes: Uint8Array.from(notes) },
    ]);
    close();
  });

  it('pages attachment metadata and downloads only visible inline references', async () => {
    expect.hasAssertions();
    const graph = createSyntheticGraph({ pageSize: 1 });
    const image = [...Buffer.from(png(40, 30), 'base64')];
    const id = graph.deliver({
      body: {
        contentType: 'html',
        content:
          '<p>Visible</p><img hidden src="cid:hidden"><img src="cid:shown">',
      },
      attachments: [
        {
          name: 'hidden.png',
          contentType: 'image/png',
          bytes: image,
          isInline: true,
          contentId: 'hidden',
        },
        {
          name: 'unused.png',
          contentType: 'image/png',
          bytes: image,
          isInline: true,
          contentId: 'unused',
        },
        {
          name: 'shown.png',
          contentType: 'image/png',
          bytes: image,
          isInline: true,
          contentId: 'shown',
        },
        { name: 'notes.txt', contentType: 'text/plain', bytes: [65] },
      ],
    });
    const inbox = microsoftInbox(graph);
    await inbox.load();
    const close = inbox.retainMessage(id);
    await inbox.readMessage(id);
    expect(rich(inbox.messageBody(id)).document).toContain(
      'data:image/png;base64,',
    );
    expect(
      graph.requests
        .filter((url) => /\/attachments\//u.test(url.pathname))
        .map((url) => url.pathname),
    ).toStrictEqual([`/v1.0/me/messages/${id}/attachments/${id}-attachment-2`]);
    expect(inbox.messageAttachments(id)?.map(({ name }) => name)).toStrictEqual(
      ['notes.txt'],
    );
    close();
  });

  it('keeps readable body text when an optional inline image is temporarily unavailable', async () => {
    expect.hasAssertions();
    const graph = createSyntheticGraph();
    const id = graph.deliver({
      body: {
        contentType: 'html',
        content: '<p>Important text</p><img src="cid:logo">',
      },
      attachments: [
        {
          name: 'logo.png',
          contentType: 'image/png',
          bytes: [...Buffer.from(png(40, 30), 'base64')],
          isInline: true,
          contentId: 'logo',
        },
      ],
    });
    const inbox = createInboxStore(interceptGraph(graph, unavailableImage), {
      provider: 'microsoft-graph',
    });
    await inbox.load();
    const close = inbox.retainMessage(id);
    await inbox.readMessage(id);
    expect(rich(inbox.messageBody(id)).document).toContain('Important text');
    expect(rich(inbox.messageBody(id)).document).not.toContain(
      'data:image/png;base64,',
    );
    close();
  });

  it('retries a Sent reply’s attachment pages without mixing files in the Thread', async () => {
    expect.hasAssertions();
    const { graph, opened, sent, notes } = threadWithAttachments();
    const inbox = createInboxStore(
      interceptGraph(graph, failSecondAttachmentPageOnce(sent)),
      { provider: 'microsoft-graph' },
    );
    await inbox.load();
    const close = inbox.retainMessage(opened);
    await inbox.readMessage(opened);
    await expect(inbox.findThread(opened)).resolves.toBe('complete');
    expect(
      threadMessages(inbox.getSnapshot(), opened).map(({ id }) => id),
    ).toStrictEqual([sent, opened]);
    const closeReply = inbox.retainMessage(sent);
    await inbox.readMessage(sent);
    expect(inbox.messageBody(sent)).toMatchObject({
      kind: 'ready',
      presentation: {
        readable: { paragraphs: [[{ text: 'Updated notes attached.' }]] },
      },
    });
    expect(inbox.messageAttachments(sent)).toBeUndefined();
    const available = { name: notes.name, state: { kind: 'available' } };
    expect(inbox.messageAttachments(opened)).toMatchObject([available]);
    closeReply();

    const release = inbox.retainMessage(sent);
    await inbox.readMessage(sent);
    const files = inbox.messageAttachments(sent);
    expect(files).toMatchObject([available, { name: 'agenda.txt' }]);
    await inbox.downloadAttachment(sent, files![0]!.locator);
    expect([...graph.savedFiles.values()]).toStrictEqual([
      { name: notes.name, bytes: Uint8Array.of(66) },
    ]);
    expect(inbox.messageAttachments(sent)?.[0]?.state.kind).toBe('downloaded');
    expect(inbox.messageAttachments(opened)).toMatchObject([available]);
    release();
    close();
  });

  it('discards a Sent reply deleted while Graph lists its attachments', async () => {
    expect.hasAssertions();
    const { graph, opened, sent, notes } = threadWithAttachments();
    const inbox = microsoftInbox(graph);
    await inbox.load();
    const close = inbox.retainMessage(opened);
    await inbox.readMessage(opened);
    await inbox.findThread(opened);
    const thread = () =>
      threadMessages(inbox.getSnapshot(), opened).map(({ id }) => id);
    expect(thread()).toStrictEqual([sent, opened]);

    const closeReply = inbox.retainMessage(sent);
    const page = holdSecondAttachmentPage(graph, sent);
    const reading = inbox.readMessage(sent);
    await expect(Promise.race([page.status, reading])).resolves.toBe(200);
    graph.purge(sent);
    await expect(inbox.findThread(opened)).resolves.toBe('complete');
    expect(thread()).toStrictEqual([opened]);

    page.release();
    await reading;
    expect(thread()).toStrictEqual([opened]);
    expect(inbox.messageBody(sent)).toBeUndefined();
    expect(inbox.messageAttachments(sent)).toBeUndefined();
    await inbox.downloadAttachment(
      opened,
      inbox.messageAttachments(opened)![0]!.locator,
    );
    expect([...graph.savedFiles.values()]).toStrictEqual([
      { name: notes.name, bytes: Uint8Array.of(65) },
    ]);
    closeReply();
    close();
  });

  it.each([503, 401])(
    'keeps text and retries attachment metadata after Graph responds %s',
    async (status) => {
      expect.hasAssertions();
      vi.useFakeTimers({ now: Date.UTC(2026, 8, 1, 1), toFake: ['Date'] });
      try {
        const graph = createSyntheticGraph();
        const id = graph.deliver({
          body: {
            contentType: 'text',
            content: 'Readable despite metadata failure',
          },
          attachments: [
            { name: 'notes.txt', contentType: 'text/plain', bytes: [65] },
          ],
        });
        const inbox = createInboxStore(
          interceptGraph(graph, (url) => unavailableMetadata(url, status)),
          { provider: 'microsoft-graph' },
        );
        await inbox.load();
        const close = inbox.retainMessage(id);
        await inbox.readMessage(id);
        expect(inbox.messageBody(id)).toMatchObject({
          kind: 'ready',
          presentation: {
            readable: {
              paragraphs: [[{ text: 'Readable despite metadata failure' }]],
            },
          },
        });
        expect(ready(inbox.getSnapshot()).sync).toBe(metadataSync(status));
        close();
        inbox.forget();

        const relaunched = microsoftInbox(graph);
        await relaunched.load();
        const release = relaunched.retainMessage(id);
        await relaunched.readMessage(id);
        expect(relaunched.messageBody(id)).toMatchObject({
          kind: 'ready',
          presentation: {
            readable: {
              paragraphs: [[{ text: 'Readable despite metadata failure' }]],
            },
          },
        });
        expect(relaunched.messageAttachments(id)).toMatchObject([
          { name: 'notes.txt' },
        ]);
        release();
        relaunched.forget();
      } finally {
        vi.useRealTimers();
      }
    },
  );

  const html = '<p>Hi</p><img src="cid:logo">';
  it.each([
    { saved: 'no copy', copy: () => null },
    {
      saved: 'a copy without a list',
      copy: (id: string) => JSON.stringify({ version: 2, id, html }),
    },
    {
      saved: 'a copy with a complete list',
      copy: (id: string) =>
        JSON.stringify({ version: 2, id, html, attachments: [] }),
    },
    {
      saved: 'a copy with an image that its draft can have had',
      copy: (id: string) =>
        JSON.stringify({
          version: 2,
          id,
          html,
          listed: [],
          images: { admitted: [], refused: ['logo'] },
        }),
    },
  ])(
    'keeps that a message has no files when the metadata of its inline image does not load, with $saved',
    async ({ copy }) => {
      expect.hasAssertions();
      const graph = createSyntheticGraph();
      const id = graph.deliver({
        body: { contentType: 'html', content: html },
        attachments: [
          {
            name: 'logo.png',
            contentType: 'image/png',
            bytes: [1],
            isInline: true,
            contentId: 'logo',
          },
        ],
      });
      const native = interceptGraph(graph, (url) =>
        unavailableMetadata(url, 503),
      );
      const inbox = createInboxStore(
        { ...native, openMessageBody: async () => ({ document: copy(id) }) },
        { provider: 'microsoft-graph' },
      );
      await inbox.load();
      const close = inbox.retainMessage(id);
      await inbox.readMessage(id);
      // The Swift apps show no notice for `listed`, and the next open still reads the image.
      const saved = Option.getOrThrow(
        decodeBodyDocument(graph.cachedBodies().get(id)),
      );
      const { attachments, listed, images } = saved;
      expect({ attachments, listed, images }).toStrictEqual({
        attachments: undefined,
        listed: [],
        images: undefined,
      });
      close();
      inbox.forget();
    },
  );

  it.each([
    { metadata: 'loads', status: 200, key: 'attachments' },
    { metadata: 'does not load', status: 503, key: 'listed' },
  ])(
    'drops a file that was removed from a draft before it was sent, when the metadata $metadata',
    async ({ status, key }) => {
      expect.hasAssertions();
      const graph = createSyntheticGraph();
      const id = graph.deliver({
        body: { contentType: 'html', content: html },
        attachments: [
          {
            name: 'logo.png',
            contentType: 'image/png',
            bytes: [1],
            isInline: true,
            contentId: 'logo',
          },
        ],
      });
      const native = interceptGraph(graph, (url) =>
        // oxlint-disable-next-line vitest/no-conditional-in-test -- One case refuses the metadata.
        status === 200 ? undefined : unavailableMetadata(url, status),
      );
      const document = JSON.stringify({
        version: 2,
        id,
        html,
        listed: [
          {
            locator: '0.1',
            name: 'plan.pdf',
            mimeType: 'application/pdf',
            size: 3,
          },
        ],
      });
      const inbox = createInboxStore(
        { ...native, openMessageBody: async () => ({ document }) },
        { provider: 'microsoft-graph' },
      );
      await inbox.load();
      const close = inbox.retainMessage(id);
      await inbox.readMessage(id);
      const { attachments, listed } = Option.getOrThrow(
        decodeBodyDocument(graph.cachedBodies().get(id)),
      );
      expect({ attachments, listed }).toStrictEqual({
        attachments: undefined,
        listed: undefined,
        [key]: [],
      });
      close();
      inbox.forget();
    },
  );

  it.each([{ status: 200 }, { status: 503 }])(
    'does not put the recipients of a sent message beside the text of its draft, with status $status for the metadata',
    async ({ status }) => {
      expect.hasAssertions();
      const graph = createSyntheticGraph();
      const id = graph.deliver({
        body: { contentType: 'html', content: html },
        attachments: [
          {
            name: 'logo.png',
            contentType: 'image/png',
            bytes: [1],
            isInline: true,
            contentId: 'logo',
          },
        ],
      });
      const native = interceptGraph(graph, (url) =>
        // oxlint-disable-next-line vitest/no-conditional-in-test -- One case refuses the metadata.
        status === 200 ? undefined : unavailableMetadata(url, status),
      );
      const document = JSON.stringify({
        version: 2,
        id,
        html: `<p>Unsent</p>${html}`,
        attachments: [],
        headers: { to: 'Alice <alice@example.invalid>' },
      });
      const inbox = createInboxStore(
        { ...native, openMessageBody: async () => ({ document }) },
        { provider: 'microsoft-graph' },
      );
      await inbox.load();
      const close = inbox.retainMessage(id);
      await inbox.readMessage(id);
      const saved = Option.getOrThrow(
        decodeBodyDocument(graph.cachedBodies().get(id)),
      );
      expect(saved.headers?.to).toContain('casey@example.invalid');
      expect(saved.html).toBe(html);
      close();
      inbox.forget();
    },
  );

  it.each([{ status: 200 }, { status: 503 }])(
    'does not put the recipients of a sent message beside the invitation of its draft, with status $status for the metadata',
    async ({ status }) => {
      expect.hasAssertions();
      const graph = createSyntheticGraph();
      const id = graph.deliver({
        body: { contentType: 'html', content: html },
        attachments: [
          {
            name: 'logo.png',
            contentType: 'image/png',
            bytes: [1],
            isInline: true,
            contentId: 'logo',
          },
        ],
      });
      const native = interceptGraph(graph, (url) =>
        // oxlint-disable-next-line vitest/no-conditional-in-test -- One case refuses the metadata.
        status === 200 ? undefined : unavailableMetadata(url, status),
      );
      const document = JSON.stringify({
        version: 2,
        id,
        html,
        calendar: 'BEGIN:VCALENDAR\r\nEND:VCALENDAR',
        attachments: [],
        headers: { to: 'Alice <alice@example.invalid>' },
      });
      const inbox = createInboxStore(
        { ...native, openMessageBody: async () => ({ document }) },
        { provider: 'microsoft-graph' },
      );
      await inbox.load();
      const close = inbox.retainMessage(id);
      await inbox.readMessage(id);
      const saved = Option.getOrThrow(
        decodeBodyDocument(graph.cachedBodies().get(id)),
      );
      expect(saved.headers?.to).toContain('casey@example.invalid');
      expect(saved.calendar).toBeUndefined();
      close();
      inbox.forget();
    },
  );

  it('closes the draft in every reader when a refresh finds the sent message', async () => {
    expect.hasAssertions();
    const graph = createSyntheticGraph();
    const id = graph.deliver({
      body: {
        contentType: 'html',
        content: '<p>Sent</p><img src="https://sent.example/a">',
      },
    });
    let answer: Parameters<typeof interceptGraph>[1] = unavailableMessage(id);
    const draft = JSON.stringify({
      version: 2,
      id,
      html: '<p>Unsent</p><img src="https://draft.example/a">',
    });
    let saved = () => draft;
    const inbox = createInboxStore(
      {
        ...interceptGraph(graph, (url) => answer(url)),
        openMessageBody: async () => ({ document: saved() }),
      },
      { provider: 'microsoft-graph' },
    );
    const [first, second] = [Symbol('first'), Symbol('second')];
    const body = (reader: symbol) =>
      JSON.stringify(inbox.messageBody(id, reader));
    await inbox.load();
    const closeFirst = inbox.retainMessage(id, first);
    await inbox.readMessage(id);
    expect(body(first)).toContain('draft.example');

    answer = () => undefined;
    const refresh = inbox.readMessage(id, { refresh: true });
    const closeSecond = inbox.retainMessage(id, second);
    await refresh;
    const sent = graph.cachedBodies().get(id)!;
    expect(sent).toContain('sent.example');
    expect([body(first), body(second)]).toStrictEqual([
      '{"kind":"unavailable","reason":"download"}',
      '{"kind":"unavailable","reason":"download"}',
    ]);

    saved = () => sent;
    await inbox.readMessage(id);
    expect(body(first)).toContain('sent.example');
    expect(body(second)).toContain('sent.example');
    closeFirst();
    closeSecond();
    inbox.forget();
  });

  it.each([
    {
      sent: 'a file of the same name',
      name: 'notes.txt',
      downloaded: 1,
      body: 'ready',
      added: 'received',
    },
    {
      sent: 'another file',
      name: 'private.txt',
      downloaded: 1,
      body: 'unavailable',
      added: 'received',
    },
    {
      sent: 'another file before a download',
      name: 'private.txt',
      downloaded: 0,
      body: 'unavailable',
      added: 'unavailable',
    },
    {
      sent: 'a file of the same name before a download',
      name: 'notes.txt',
      downloaded: 0,
      body: 'ready',
      added: 'unavailable',
    },
  ])(
    'forwards no other file of a draft sent with $sent, and keeps no download',
    async ({ name, downloaded, body, added }) => {
      expect.hasAssertions();
      const graph = createSyntheticGraph();
      const notes = { name: 'notes.txt', contentType: 'text/plain' };
      const id = graph.deliver({
        isDraft: true,
        body: {
          contentType: 'html',
          content: '<p>Same</p><img src="cid:logo">',
        },
        attachments: [{ ...notes, bytes: [65] }],
      });
      const { inbox, close } = await openedWithoutImages(graph, id);
      const files = inbox.messageAttachments(id)!.slice(0, downloaded);
      for (const { locator } of files) {
        await inbox.downloadAttachment(id, locator);
      }
      expect(graph.savedFiles.size).toBe(downloaded);
      const forward = await forwardedAttachments(inbox, {
        mailbox: 'mailbox',
        id,
        keep: true,
      });

      graph.sendDraft(id, { attachments: [{ ...notes, name, bytes: [66] }] });
      await inbox.readMessage(id, { refresh: true });
      expect(inbox.messageBody(id)?.kind).toBe(body);
      await inbox.readMessage(id);
      expect(inbox.messageAttachments(id)).toMatchObject([
        { name, state: { kind: 'available' } },
      ]);
      const imported = await forward.files[0]!.download!();
      expect(imported.source.kind).toBe(added);
      expect(
        [...graph.savedFiles.values()].map((file) => [...file.bytes]),
      ).toStrictEqual(files.map(() => [65]));
      const again = await forward.files[0]!.download!();
      expect(again.source.kind).toBe('unavailable');
      imported.release();
      forward.release();
      expect(graph.savedFiles.size).toBe(0);
      close();
      inbox.forget();
    },
  );

  it('keeps a download and the invitation when only the images of a received message load later', async () => {
    expect.hasAssertions();
    const graph = createSyntheticGraph();
    const id = graph.deliver({
      body: { contentType: 'html', content: '<p>Text</p><img src="cid:logo">' },
      calendar: 'BEGIN:VCALENDAR\r\nEND:VCALENDAR',
      attachments: [
        { name: 'notes.txt', contentType: 'text/plain', bytes: [65] },
      ],
    });
    const { inbox, close } = await openedWithoutImages(
      graph,
      id,
      unavailableInvitation(id),
    );
    await inbox.downloadAttachment(
      id,
      inbox.messageAttachments(id)![0]!.locator,
    );
    await inbox.readMessage(id, { refresh: true });
    expect(
      Option.getOrThrow(decodeBodyDocument(graph.cachedBodies().get(id))),
    ).toMatchObject({
      calendar: 'BEGIN:VCALENDAR\r\nEND:VCALENDAR',
      images: { admitted: [] },
    });
    expect(inbox.messageAttachments(id)?.[0]?.state.kind).toBe('downloaded');
    close();
    inbox.forget();
  });

  it.each([
    { saved: 'no copy', copy: () => null },
    {
      saved: 'a copy without a list',
      copy: (id: string) => JSON.stringify({ version: 2, id, html }),
    },
    {
      saved: 'a complete copy of an earlier invitation',
      copy: (id: string) =>
        JSON.stringify({
          version: 2,
          id,
          html,
          attachments: [],
          calendar: 'BEGIN:VCALENDAR\r\nEND:VCALENDAR',
        }),
    },
  ])(
    'does not read the MIME of a meeting while the sizes of its images are unknown, with $saved',
    async ({ copy }) => {
      expect.hasAssertions();
      const graph = createSyntheticGraph();
      const id = graph.deliver({
        body: { contentType: 'html', content: html },
        calendar: 'BEGIN:VCALENDAR\r\nEND:VCALENDAR',
        attachments: [
          {
            name: 'logo.png',
            contentType: 'image/png',
            bytes: Array.from({ length: 5 * 1024 * 1024 }, () => 1),
            isInline: true,
            contentId: 'logo',
          },
        ],
      });
      const urls: string[] = [];
      const native = interceptGraph(graph, (url) => {
        urls.push(url);
        return unavailableMetadata(url, 503);
      });
      const inbox = createInboxStore(
        { ...native, openMessageBody: async () => ({ document: copy(id) }) },
        { provider: 'microsoft-graph' },
      );
      await inbox.load();
      const close = inbox.retainMessage(id);
      await inbox.readMessage(id);
      expect(urls.some((url) => url.includes('/attachments'))).toBe(true);
      expect(urls.filter((url) => url.includes('$value'))).toStrictEqual([]);
      const saved = Option.getOrThrow(
        decodeBodyDocument(graph.cachedBodies().get(id)),
      );
      expect(saved.listed).toStrictEqual([]);
      close();
      inbox.forget();
    },
  );

  it.each([
    { status: 200, reason: 'failed', reply: () => undefined },
    {
      status: 401,
      reason: 'authentication',
      reply: (url: string) => unavailableMetadata(url, 401),
    },
  ])(
    'rejects oversized Graph metadata and preserves an attachment grant refusal ($status)',
    async ({ status, reason, reply }) => {
      expect.hasAssertions();
      const graph = createSyntheticGraph();
      const id = graph.deliver({
        body: { contentType: 'text', content: 'Over metadata budget' },
        headers: [{ name: 'References', value: 'x'.repeat(256 * 1024 + 1) }],
        attachments: [
          { name: 'notes.txt', contentType: 'text/plain', bytes: [65] },
        ],
      });
      const inbox = createInboxStore(interceptGraph(graph, reply), {
        provider: 'microsoft-graph',
      });
      await inbox.load();
      const close = inbox.retainMessage(id);
      await inbox.readMessage(id);
      expect(inbox.messageBody(id)).toStrictEqual({
        kind: 'unavailable',
        reason,
      });
      expect(ready(inbox.getSnapshot()).sync).toBe(metadataSync(status));
      expect(graph.cachedBodies().has(id)).toBe(false);
      close();
      inbox.forget();
    },
  );

  it('asks for Microsoft authorization again when Graph refuses the grant', async () => {
    expect.hasAssertions();
    const graph = createSyntheticGraph({ messages: 2 });
    const inbox = microsoftInbox(graph);
    await inbox.load();
    graph.fail({ status: 401 });
    await inbox.load();
    expect(ready(inbox.getSnapshot())).toMatchObject({
      sync: 'authentication',
    });
    expect(ready(inbox.getSnapshot()).messages).toHaveLength(2);
  });

  it('reports a refused Microsoft grant of the only connection as Microsoft mail being unavailable', async () => {
    expect.hasAssertions();
    const synthetic = await createRegistrationScenario('registration-success');
    const registration = createRegistration(synthetic.vault);
    await registration.register('apple');
    await registration.addMailbox('microsoft-graph');
    synthetic.expire('casey@example.invalid');
    await registration.restore();
    expect(registration.getSnapshot().snapshot).toMatchObject({
      kind: 'mailbox-needed',
      reason: 'microsoft-unavailable',
    });
  });

  it('reads, searches and sends Microsoft mail in work beside Gmail', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail({ address: 'other@example.invalid' });
    const graph = createSyntheticGraph();
    gmail.deliver({ subject: 'From Gmail', at: Date.UTC(2026, 8, 1, 9) });
    graph.deliver({ subject: 'From Outlook', at: Date.UTC(2026, 8, 1, 10) });
    const synthetic = await createRegistrationScenario('registration-success');
    const registration = createRegistration(synthetic.vault);
    await registration.register('apple');
    // Microsoft mail can be the first mailbox, without any Gmail grant.
    await registration.addMailbox('microsoft-graph');
    expect(mailboxesOf(registration.getSnapshot().snapshot)).toStrictEqual([
      {
        id: syntheticMailboxes['casey@example.invalid'],
        provider: 'microsoft-graph',
        address: 'casey@example.invalid',
        epoch: 'synthetic-epoch-1',
        state: 'connected',
        profile: defaultProfile,
      },
    ]);
    expect(
      registrationScreen(english, registration.getSnapshot(), undefined).copy
        .title,
    ).toBe('Mail connected');
    await registration.addMailbox('gmail', true);
    expect(
      sendingMailboxes(
        mailboxesOf(registration.getSnapshot().snapshot),
        defaultProfile,
      ).map(({ address }) => address),
    ).toStrictEqual(['casey@example.invalid', 'other@example.invalid']);
    const mailboxes = createMailboxes(
      syntheticConnections({
        [syntheticMailboxes['other@example.invalid']]: gmail,
        [syntheticMailboxes['casey@example.invalid']]: graph,
      }),
      {
        ...registration,
        getSnapshot: () => {
          const current = registration.getSnapshot();
          const profiles = {
            gmail: defaultProfile,
            'microsoft-graph': 'work',
            imap: defaultProfile,
          };
          return {
            ...current,
            snapshot: {
              ...current.snapshot,
              mailboxes: JSON.stringify(
                mailboxesOf(current.snapshot).map((connection) => ({
                  ...connection,
                  profile: profiles[connection.provider],
                })),
              ),
            },
          };
        },
      },
    );
    await mailboxes.load();

    const shown = mailboxes.getSnapshot();
    expect(
      shown.map(({ provider, address }) => [provider, address]),
    ).toStrictEqual([
      ['microsoft-graph', 'casey@example.invalid'],
      ['gmail', 'other@example.invalid'],
    ]);
    expect(
      inboxMessages(shown, { profile: defaultProfile }).map(
        ({ message }) => message.subject,
      ),
    ).toStrictEqual(['From Gmail']);
    expect(
      inboxMessages(shown, {
        profile: 'work',
        mailbox: syntheticMailboxes['casey@example.invalid'],
      }).map(({ message }) => message.subject),
    ).toStrictEqual(['From Outlook']);
    expect(inboxMessages(shown, { profile: 'unknown' })).toStrictEqual([]);
    const providers = async (profile: string) => {
      const search = createGmailSearch(shown, 'From', { profile });
      await search.search();
      const result = search.getSnapshot().found;
      return {
        available: search.available,
        failures: result?.failures,
        found: result?.results.map(({ mailbox }) => mailbox.provider),
      };
    };
    await expect(providers('work')).resolves.toStrictEqual({
      available: true,
      failures: [],
      found: ['microsoft-graph'],
    });
    await expect(providers(defaultProfile)).resolves.toStrictEqual({
      available: true,
      failures: [],
      found: ['gmail'],
    });
    // Graph searches every folder, once, for the quoted query.
    expect(graph.searches).toStrictEqual(['"From"']);
  });
});
