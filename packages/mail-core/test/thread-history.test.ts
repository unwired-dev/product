import assert from 'node:assert/strict';

import type { GmailInboxState } from '@private-email/mail-core/inbox-store';

import {
  createInboxStore,
  threadMessages,
} from '@private-email/mail-core/inbox-store';
import { createSyntheticGmail } from '@private-email/mail-core/testing/gmail-mailbox';
import { createSyntheticGraph } from '@private-email/mail-core/testing/graph-mailbox';

const ready = (state: GmailInboxState) => {
  if (state.kind !== 'ready') {
    throw new Error(`Expected a ready Inbox, received ${state.kind}`);
  }
  return state;
};

type Inbox = ReturnType<typeof createInboxStore>;

const threadOf = (inbox: Inbox, id: string) =>
  threadMessages(inbox.getSnapshot(), id).map((message) => message.id);

const notesOf = (inbox: Inbox, id: string) => {
  const notes = inbox
    .messageAttachments(id)
    ?.find(({ name }) => name === 'notes.txt');
  if (notes === undefined) {
    throw new Error('Expected notes.txt');
  }
  return notes.locator;
};

const heldMessage = (inbox: Inbox, id: string) =>
  ready(inbox.getSnapshot()).found?.find((message) => message.id === id);

const failNextLookup = (
  gmail: ReturnType<typeof createSyntheticGmail>,
  id: string,
) => {
  const request = gmail.native.gmailRequest;
  gmail.native.gmailRequest = (path, query, owner) => {
    if (path === `messages/${id}`) {
      gmail.native.gmailRequest = request;
      gmail.fail({ status: 503 });
    }
    return request(path, query, owner);
  };
};

const microsoftThreadWithEmptyPages = async () => {
  const graph = createSyntheticGraph();
  const conversation = 'AAQk-p=';
  const sent = graph.deliver({ conversation, folder: 'sentitems' });
  const opened = graph.deliver({ conversation });
  const inbox = createInboxStore(graph.native, {
    provider: 'microsoft-graph',
  });
  await inbox.load();

  const request = graph.native.graphRequest;
  const read = async (emptyPages: number) => {
    let pages = 0;
    graph.native.graphRequest = (url, owner) => {
      const next = new URL(url);
      if (next.searchParams.get('$filter')?.startsWith('conversationId')) {
        pages += 1;
        if (pages <= emptyPages) {
          next.searchParams.set('$skiptoken', String(pages));
          graph.fail({
            status: 200,
            body: JSON.stringify({ value: [], '@odata.nextLink': next.href }),
          });
        }
      }
      return request(url, owner);
    };
    const status = await inbox.findThread(opened);
    return { status, pages, messages: threadOf(inbox, opened) };
  };
  return { read, opened, sent };
};

const onNextThreadContinuation = (
  graph: ReturnType<typeof createSyntheticGraph>,
  before: () => void | Promise<void>,
) => {
  const request = graph.native.graphRequest;
  graph.native.graphRequest = async (url, owner) => {
    const { searchParams } = new URL(url);
    if (
      searchParams.has('$skip') &&
      searchParams.get('$filter')?.startsWith('conversationId')
    ) {
      graph.native.graphRequest = request;
      await before();
    }
    return request(url, owner);
  };
};

describe('reading the rest of a Thread from its provider', () => {
  it('holds a Gmail Thread’s messages from outside the Inbox, Sent replies included', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail();
    const first = gmail.deliver({ subject: 'Plan', thread: 'a1' });
    const reply = gmail.deliver({
      from: 'Alex <alex@example.invalid>',
      subject: 'Re: Plan',
      unread: false,
      thread: 'a1',
      headers: { To: 'Maya Chen <maya@example.invalid>' },
    });
    const latest = gmail.deliver({ subject: 'Re: Plan', thread: 'a1' });
    const other = gmail.deliver({ subject: 'Plan' });
    const trashed = gmail.deliver({ subject: 'Re: Plan', thread: 'a1' });
    const spam = gmail.deliver({ subject: 'Re: Plan', thread: 'a1' });
    gmail.setLabel(trashed, 'INBOX', false);
    gmail.setLabel(trashed, 'TRASH', true);
    gmail.setLabel(spam, 'INBOX', false);
    gmail.setLabel(spam, 'SPAM', true);
    gmail.archive(first);
    gmail.setLabel(reply, 'INBOX', false);
    gmail.setLabel(reply, 'SENT', true);
    const inbox = createInboxStore(gmail.native);
    await inbox.load();
    expect(threadOf(inbox, latest)).toStrictEqual([latest]);

    await expect(inbox.findThread(latest)).resolves.toBe('complete');

    expect(threadOf(inbox, latest)).toStrictEqual([latest, reply, first]);
    expect(heldMessage(inbox, reply)).toMatchObject({
      threadId: 'a1',
      labels: ['SENT'],
      recipients: ['maya@example.invalid'],
    });
    // Another Thread with the same subject stays apart.
    expect(threadOf(inbox, other)).toStrictEqual([other]);
  });

  it('marks an archived Gmail message read once when two readers open the same unread copy', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail();
    const archived = gmail.deliver({ thread: 'a1' });
    gmail.archive(archived);
    const reply = gmail.deliver({ thread: 'a1' });
    const inbox = createInboxStore(gmail.native);
    await inbox.load();
    await inbox.findThread(reply);
    const unread = heldMessage(inbox, archived);
    assert.ok(unread?.unread);

    await inbox.readOpened(unread);
    await inbox.readOpened(unread);

    expect(gmail.modifies).toStrictEqual([
      { id: archived, add: [], remove: ['UNREAD'] },
    ]);
    await expect(inbox.findThread(reply)).resolves.toBe('complete');
    expect(threadMessages(inbox.getSnapshot(), reply)).toMatchObject([
      { id: reply, unread: true },
      { id: archived, unread: false },
    ]);
  });

  it('finds a new Gmail reply in Spam only for a Thread opened there', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail();
    const deliver = (label: string) => {
      const id = gmail.deliver({ thread: 'a1' });
      gmail.archive(id);
      gmail.setLabel(id, label, true);
      return id;
    };
    const opened = deliver('SPAM');
    const inbox = createInboxStore(gmail.native);
    await inbox.load();
    await inbox.openView('SPAM');
    const reply = deliver('SPAM');
    const trashed = deliver('TRASH');

    await expect(inbox.findThread(opened)).resolves.toBe('complete');

    expect(threadOf(inbox, opened)).toStrictEqual([reply, opened]);
    expect(heldMessage(inbox, trashed)).toBeUndefined();
  });

  it('finds a new reply in Microsoft Deleted Items without adding Junk Email or archived mail', async () => {
    expect.hasAssertions();
    const graph = createSyntheticGraph({ pageSize: 50 });
    const conversation = 'AAQk-t=';
    const opened = graph.deliver({ conversation, folder: 'deleteditems' });
    const inbox = createInboxStore(graph.native, {
      provider: 'microsoft-graph',
    });
    await inbox.load();
    await inbox.openView('TRASH');
    const reply = graph.deliver({ conversation, folder: 'deleteditems' });
    const junk = graph.deliver({ conversation, folder: 'junkemail' });
    const archived = graph.deliver({ conversation, folder: 'archive' });

    await expect(inbox.findThread(opened)).resolves.toBe('complete');

    expect(threadOf(inbox, opened)).toStrictEqual([reply, opened]);
    expect(heldMessage(inbox, junk)).toBeUndefined();
    expect(heldMessage(inbox, archived)).toBeUndefined();
  });

  it.each([
    { id: 'b2', threadId: 'c3' },
    { id: 'c3', threadId: 'b2' },
    { id: undefined, threadId: 'b2' },
  ])(
    'keeps held replies when Gmail answers for b2 with id $id and message threadId $threadId',
    async ({ id, threadId }) => {
      expect.hasAssertions();
      const gmail = createSyntheticGmail();
      const reply = gmail.deliver({ thread: 'b2' });
      gmail.archive(reply);
      const opened = gmail.deliver({ thread: 'b2' });
      const inbox = createInboxStore(gmail.native);
      await inbox.load();
      await inbox.findThread(opened);
      expect(threadOf(inbox, opened)).toStrictEqual([opened, reply]);

      gmail.remove(reply);
      const answer = {
        status: 200,
        body: JSON.stringify({
          id,
          messages: [{ id: 'stranger', threadId, internalDate: '1' }],
        }),
      };
      gmail.fail(answer, answer);
      const result = await inbox.findThread(opened);
      const pinned = await inbox.readPinnedThread('b2');
      expect(threadOf(inbox, opened)).toStrictEqual([opened, reply]);
      expect([result, pinned]).toStrictEqual([undefined, 'failed']);
      expect(heldMessage(inbox, 'stranger')).toBeUndefined();

      await inbox.findThread(opened);
      expect(threadOf(inbox, opened)).toStrictEqual([opened]);
    },
  );

  it('rejects a Microsoft Thread when message 101 belongs to another Thread', async () => {
    expect.hasAssertions();
    const graph = createSyntheticGraph({ pageSize: 60 });
    const inbox = createInboxStore(graph.native, {
      provider: 'microsoft-graph',
    });
    await inbox.load();
    for (let index = 0; index < 100; index += 1) {
      graph.deliver({ conversation: 'plan' });
    }
    const last = graph.deliver({ conversation: 'plan' });
    const request = graph.native.graphRequest;
    graph.native.graphRequest = async (url, owner) => {
      const response = await request(url, owner);
      return {
        ...response,
        body: response.body.replace(
          `"id":"${last}","conversationId":"plan"`,
          `"id":"${last}","conversationId":"other"`,
        ),
      };
    };

    await expect(inbox.readPinnedThread('plan')).resolves.toBe('failed');
    expect(ready(inbox.getSnapshot()).found).toBeUndefined();
  });

  it('reads nothing for a message it does not hold, and holds nothing when Gmail has no such Thread or fails', async () => {
    expect.hasAssertions();
    vi.spyOn(console, 'error').mockReturnValue(undefined);
    const gmail = createSyntheticGmail();
    const removed = gmail.deliver({ thread: 'd4' });
    const kept = gmail.deliver({ thread: 'e5' });
    const inbox = createInboxStore(gmail.native);
    await inbox.load();
    const threadReads = () =>
      gmail.requests.filter(({ path }) => path.startsWith('threads/')).length;

    const unknown = await inbox.findThread('ffff');
    const unknownReads = threadReads();
    gmail.remove(removed);
    const gone = await inbox.findThread(removed);
    gmail.fail({ status: 503 });
    const failed = await inbox.findThread(kept);

    expect([unknown, gone, failed]).toStrictEqual([
      undefined,
      undefined,
      undefined,
    ]);
    expect([unknownReads, threadReads()]).toStrictEqual([0, 2]);
    expect(ready(inbox.getSnapshot()).found).toBeUndefined();
  });

  it('keeps held replies until a complete Gmail Thread confirms a move to Trash or deletion', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail();
    const deleted = gmail.deliver({ thread: 'f6' });
    const earlier = gmail.deliver({ thread: 'f6' });
    const opened = gmail.deliver({ thread: 'f6' });
    gmail.archive(deleted);
    gmail.archive(earlier);
    const inbox = createInboxStore(gmail.native);
    await inbox.load();
    await inbox.findThread(opened);
    expect(threadOf(inbox, opened)).toStrictEqual([opened, earlier, deleted]);

    gmail.fail(
      { status: 200, body: '{"id":"f6"}' },
      { status: 200, body: '{"id":"f6","messages":[]}' },
    );
    await expect(inbox.findThread(opened)).resolves.toBeUndefined();
    await expect(inbox.readPinnedThread('f6')).resolves.toBe('failed');
    expect(threadOf(inbox, opened)).toStrictEqual([opened, earlier, deleted]);

    gmail.setLabel(earlier, 'TRASH', true);
    gmail.remove(deleted);
    await inbox.findThread(opened);

    expect(threadOf(inbox, opened)).toStrictEqual([opened]);
  });

  it('keeps a Sent reply readable when Gmail refuses access and retries the Thread after authorization', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail();
    const opened = gmail.deliver({ thread: 'a1' });
    const sent = gmail.deliver({
      thread: 'a1',
      unread: false,
      content: { text: 'At noon.' },
    });
    gmail.archive(sent);
    gmail.setLabel(sent, 'SENT', true);
    const inbox = createInboxStore(gmail.native);
    await inbox.load();
    await inbox.findThread(opened);
    await inbox.readMessage(sent);
    const refresh = async () => ({
      result: await inbox.findThread(opened),
      sync: ready(inbox.getSnapshot()).sync,
      thread: threadOf(inbox, opened),
    });
    expect(inbox.messageBody(sent)?.kind).toBe('ready');

    const latest = gmail.deliver({ thread: 'a1' });
    gmail.archive(latest);
    gmail.fail({ status: 401 });
    await expect(refresh()).resolves.toStrictEqual({
      result: undefined,
      sync: 'authentication',
      thread: [sent, opened],
    });
    expect(inbox.messageBody(sent)).toMatchObject({
      kind: 'ready',
      presentation: { readable: { paragraphs: [[{ text: 'At noon.' }]] } },
    });

    await inbox.load();
    expect(threadOf(inbox, opened)).toStrictEqual([sent, opened]);
    await expect(refresh()).resolves.toStrictEqual({
      result: 'complete',
      sync: 'current',
      thread: [latest, sent, opened],
    });
  });

  it('keeps a Sent reply readable when its lookup fails after Gmail history expires', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail();
    const archived = gmail.deliver({ thread: 'a1' });
    const sent = gmail.deliver({ thread: 'a1', unread: false });
    const opened = gmail.deliver({ thread: 'a1' });
    gmail.archive(archived);
    gmail.archive(sent);
    gmail.setLabel(sent, 'SENT', true);
    const inbox = createInboxStore(gmail.native);
    const snapshot = () => ({
      thread: threadOf(inbox, opened),
      archived: inbox.messageBody(archived)?.kind,
      sent: inbox.messageBody(sent)?.kind,
    });
    await inbox.load();
    await inbox.findThread(opened);
    await inbox.readMessage(archived);
    await inbox.readMessage(sent);
    expect(snapshot()).toStrictEqual({
      thread: [opened, sent, archived],
      archived: 'ready',
      sent: 'ready',
    });

    gmail.expireHistory();
    gmail.remove(archived);
    gmail.remove(sent);
    failNextLookup(gmail, sent);
    const before = gmail.requests.length;
    await inbox.load();
    expect(gmail.requests.slice(before).map(({ path }) => path)).toContain(
      `messages/${sent}`,
    );
    expect(snapshot()).toStrictEqual({
      thread: [opened, sent],
      archived: undefined,
      sent: 'ready',
    });

    const refresh = await inbox.findThread(opened);
    expect({ refresh, ...snapshot() }).toStrictEqual({
      refresh: 'complete',
      thread: [opened],
      archived: undefined,
      sent: undefined,
    });
    expect(ready(inbox.getSnapshot()).messages).toMatchObject([{ id: opened }]);
  });

  it('discards attachments of deleted Gmail replies even when a save finishes after the Thread refresh', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail();
    const reply = gmail.deliver({ thread: 'h8' });
    const pending = gmail.deliver({ thread: 'h8' });
    const opened = gmail.deliver({ thread: 'h8' });
    gmail.archive(reply);
    gmail.archive(pending);
    const inbox = createInboxStore(gmail.native);
    await inbox.load();
    await inbox.findThread(opened);
    const close = inbox.retainMessage(reply);
    const closePending = inbox.retainMessage(pending);
    await inbox.readMessage(reply);
    await inbox.readMessage(pending);
    await inbox.downloadAttachment(reply, notesOf(inbox, reply));

    // The second file exists, but the store has not received its handle yet.
    const save = gmail.native.saveAttachment;
    const saved = Promise.withResolvers<undefined>();
    const release = Promise.withResolvers<undefined>();
    gmail.native.saveAttachment = async (...args) => {
      const result = await save(...args);
      saved.resolve(undefined);
      await release.promise;
      return result;
    };
    const download = inbox.downloadAttachment(pending, notesOf(inbox, pending));
    await saved.promise;
    expect(gmail.savedFiles.size).toBe(2);

    gmail.remove(reply);
    gmail.remove(pending);
    const refresh = await inbox.findThread(opened);
    expect([refresh, threadOf(inbox, opened)]).toStrictEqual([
      'complete',
      [opened],
    ]);
    expect(gmail.savedFiles.size).toBe(1);

    release.resolve(undefined);
    await download;
    expect(gmail.savedFiles.size).toBe(0);
    expect(inbox.messageAttachments(pending)).toBeUndefined();
    closePending();
    close();
  });

  it('holds nothing from a Thread read that answers after the Inbox closed', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail();
    const earlier = gmail.deliver({ thread: 'g7' });
    const opened = gmail.deliver({ thread: 'g7' });
    gmail.archive(earlier);
    const { promise: released, resolve: release } =
      Promise.withResolvers<undefined>();
    const inbox = createInboxStore({
      ...gmail.native,
      gmailRequest: async (path, query, request) => {
        const answer = await gmail.native.gmailRequest(path, query, request);
        // oxlint-disable-next-line vitest/no-conditional-in-test -- Only the Thread read waits.
        if (path === 'threads/g7') {
          await released;
        }
        return answer;
      },
    });
    await inbox.load();

    const reading = inbox.findThread(opened);
    await vi.waitFor(() => {
      expect(gmail.requests.map(({ path }) => path)).toContain('threads/g7');
    });
    inbox.forget();
    release(undefined);

    await expect(reading).resolves.toBeUndefined();
  });

  const interruptMicrosoftThread = async (
    code: 'locked' | 'mailbox-revoked',
  ) => {
    const graph = createSyntheticGraph({ pageSize: 3 });
    const conversation = 'AAQk-v=';
    const opened = graph.deliver({ conversation });
    const sent = graph.deliver({ conversation, folder: 'sentitems' });
    const removals: GmailInboxState[] = [];
    const inbox = createInboxStore(graph.native, {
      provider: 'microsoft-graph',
      removed: () => removals.push(inbox.getSnapshot()),
    });
    await inbox.load();
    await inbox.findThread(opened);
    await inbox.readMessage(sent);
    expect(threadOf(inbox, opened)).toStrictEqual([sent, opened]);
    expect(inbox.messageBody(sent)?.kind).toBe('ready');

    const firstPageReply = graph.deliver({ conversation, folder: 'archive' });
    const latest = graph.deliver({ conversation, folder: 'archive' });
    onNextThreadContinuation(graph, () => graph.fail({ code }));
    const shown: string[] = [];
    const stop = inbox.subscribe(() => shown.push(...threadOf(inbox, opened)));
    await expect(inbox.findThread(opened)).resolves.toBeUndefined();
    stop();

    expect(shown).not.toContain(firstPageReply);
    return { graph, inbox, opened, sent, firstPageReply, latest, removals };
  };

  it('clears the open Microsoft Thread and reply body when a later page reports device revocation', async () => {
    expect.hasAssertions();
    const { inbox, sent, removals } =
      await interruptMicrosoftThread('mailbox-revoked');
    expect(removals).toStrictEqual([{ kind: 'loading' }]);
    expect(inbox.messageBody(sent)).toBeUndefined();
  });

  it('hides a Microsoft Thread when storage locks mid-read and refreshes it after unlock', async () => {
    expect.hasAssertions();
    const { graph, inbox, opened, sent, firstPageReply, latest, removals } =
      await interruptMicrosoftThread('locked');
    expect(inbox.getSnapshot()).toStrictEqual({ kind: 'locked' });
    expect(removals).toStrictEqual([]);

    graph.move(sent, 'deleteditems');
    await inbox.load();
    await expect(inbox.findThread(opened)).resolves.toBe('complete');
    expect(threadOf(inbox, opened)).toStrictEqual([
      latest,
      firstPageReply,
      opened,
    ]);
    expect(threadMessages(inbox.getSnapshot(), sent)).toMatchObject([
      { id: sent, labels: expect.arrayContaining(['TRASH']) },
    ]);
  });

  it('reads nothing of a Microsoft conversation Graph no longer has', async () => {
    expect.hasAssertions();
    const graph = createSyntheticGraph({ pageSize: 50 });
    const opened = graph.deliver({ conversation: 'AAQk-z=' });
    const inbox = createInboxStore(graph.native, {
      provider: 'microsoft-graph',
    });
    await inbox.load();
    graph.purge(opened);

    await expect(inbox.findThread(opened)).resolves.toBeUndefined();
  });

  it('reads no unnamed Microsoft conversation and stops on a gone read or a repeated empty page', async () => {
    expect.hasAssertions();
    vi.spyOn(console, 'error').mockReturnValue(undefined);
    const graph = createSyntheticGraph({ pageSize: 50 });
    const unnamed = graph.deliver({ conversation: 'AAQk-n=' });
    const gone = graph.deliver({ conversation: 'AAQk-g=' });
    const continued = graph.deliver({ conversation: 'AAQk-c=' });
    const inbox = createInboxStore(
      {
        ...graph.native,
        graphRequest: async (url, owner) => {
          const answer = await graph.native.graphRequest(url, owner);
          const next = new URL(url);
          const filter = next.searchParams.get('$filter');
          next.searchParams.set('$skiptoken', '1');
          const answers: Record<string, typeof answer> = {
            "conversationId eq 'AAQk-g='": { status: 410, body: '{}' },
            "conversationId eq 'AAQk-c='": {
              status: 200,
              body: JSON.stringify({
                value: [],
                '@odata.nextLink': next.toString(),
              }),
            },
          };
          // A listing that names no conversation for one message.
          return (
            // oxlint-disable-next-line vitest/no-conditional-in-test -- Two conversations answer otherwise.
            answers[filter ?? ''] ?? {
              ...answer,
              body: answer.body.replaceAll(
                /"conversationId":"AAQk-n=",?/gu,
                '',
              ),
            }
          );
        },
      },
      { provider: 'microsoft-graph' },
    );
    await inbox.load();
    const conversationReads = () =>
      graph.requests.filter((url) =>
        url.searchParams.get('$filter')?.startsWith('conversationId'),
      );

    const results = [
      await inbox.findThread(unnamed),
      await inbox.findThread(gone),
      await inbox.findThread(continued),
    ];

    expect(results).toStrictEqual([undefined, undefined, 'incomplete']);
    expect(conversationReads()).toHaveLength(3);
    expect(threadOf(inbox, continued)).toStrictEqual([continued]);
  });

  it('reads the 100th distinct Microsoft message when Thread pages overlap', async () => {
    expect.hasAssertions();
    const graph = createSyntheticGraph({ pageSize: 50 });
    const conversation = 'AAQk-o=';
    const opened = graph.deliver({ conversation });
    const archived = Array.from({ length: 98 }, () =>
      graph.deliver({ conversation, folder: 'archive' }),
    );
    const sent = graph.deliver({ conversation, folder: 'sentitems' });
    const inbox = createInboxStore(graph.native, {
      provider: 'microsoft-graph',
    });
    await inbox.load();

    // Page two repeats the last message of page one, leaving the reply on page three.
    const request = graph.native.graphRequest;
    graph.native.graphRequest = (url, owner) =>
      request(url.replace('%24skip=50', '%24skip=49'), owner);
    const expected = [sent, ...archived.toReversed(), opened];
    const read = async () => ({
      status: await inbox.findThread(opened),
      messages: threadOf(inbox, opened),
    });
    await expect(read()).resolves.toStrictEqual({
      status: 'complete',
      messages: expected,
    });
    expect(
      graph.requests.some((url) => url.searchParams.get('$skip') === '99'),
    ).toBe(true);

    graph.deliver({ conversation, folder: 'archive' });
    await expect(read()).resolves.toStrictEqual({
      status: 'incomplete',
      messages: expected,
    });
  });

  it('reads a Sent reply on Microsoft Thread page 100 but stops before page 101', async () => {
    expect.hasAssertions();
    const { read, opened, sent } = await microsoftThreadWithEmptyPages();

    await expect(read(100)).resolves.toStrictEqual({
      status: 'incomplete',
      pages: 100,
      messages: [opened],
    });
    await expect(read(99)).resolves.toStrictEqual({
      status: 'complete',
      pages: 100,
      messages: [opened, sent],
    });
  });

  it('holds a Microsoft conversation’s messages across short pages and folders', async () => {
    expect.hasAssertions();
    const graph = createSyntheticGraph({ pageSize: 1 });
    const archived = graph.deliver({
      subject: 'Plan',
      folder: 'archive',
      conversation: 'AAQk-x=',
    });
    const sent = graph.deliver({
      subject: 'Re: Plan',
      folder: 'sentitems',
      conversation: 'AAQk-x=',
      recipients: { to: ['maya@example.invalid'] },
    });
    const latest = graph.deliver({
      subject: 'Re: Plan',
      conversation: 'AAQk-x=',
    });
    const inbox = createInboxStore(graph.native, {
      provider: 'microsoft-graph',
    });
    await inbox.load();

    const expectSentReply = async () => {
      await expect(inbox.findThread(latest)).resolves.toBe('complete');
      expect(threadOf(inbox, latest)).toStrictEqual([latest, sent, archived]);
      expect(heldMessage(inbox, archived)?.labels).toContain('ARCHIVE');
      expect(heldMessage(inbox, sent)).toMatchObject({
        labels: expect.arrayContaining(['SENT']),
        recipients: ['maya@example.invalid'],
      });
    };
    await expectSentReply();

    graph.move(sent, 'deleteditems');
    await expect(inbox.findThread(latest)).resolves.toBe('complete');
    expect(threadOf(inbox, latest)).toStrictEqual([latest, archived]);
    expect(threadOf(inbox, sent)).toStrictEqual([sent]);
    expect(heldMessage(inbox, sent)?.labels).toContain('TRASH');
    expect(heldMessage(inbox, sent)?.recipients).toBeUndefined();

    graph.move(sent, 'sentitems');
    await expectSentReply();
  });

  it('keeps a newer move to Deleted Items when a Microsoft Thread finishes loading', async () => {
    expect.hasAssertions();
    const graph = createSyntheticGraph({ pageSize: 1 });
    const conversation = 'AAQk-m=';
    const sent = graph.deliver({
      conversation,
      folder: 'sentitems',
      subject: 'Itinerary',
    });
    const archived = graph.deliver({ conversation, folder: 'archive' });
    const opened = graph.deliver({ conversation });
    const inbox = createInboxStore(graph.native, {
      provider: 'microsoft-graph',
    });
    await inbox.load();

    // The first page still places the reply in Sent Items.
    onNextThreadContinuation(graph, async () => {
      graph.move(sent, 'deleteditems');
      await inbox.searchGmail('itinerary');
      expect(heldMessage(inbox, sent)?.labels).toContain('TRASH');
    });
    await expect(inbox.findThread(opened)).resolves.toBe('complete');
    expect(threadOf(inbox, opened)).toStrictEqual([opened, archived]);
    expect(heldMessage(inbox, sent)?.labels).toContain('TRASH');

    graph.move(sent, 'sentitems');
    await inbox.findThread(opened);
    expect(threadOf(inbox, opened)).toStrictEqual([opened, archived, sent]);
    expect(heldMessage(inbox, sent)?.labels).toContain('SENT');
  });

  it('keeps the previous Microsoft Thread until a failed second page succeeds on retry', async () => {
    expect.hasAssertions();
    const graph = createSyntheticGraph({ pageSize: 2 });
    const conversation = 'AAQk-r=';
    const sent = graph.deliver({ folder: 'sentitems', conversation });
    const opened = graph.deliver({ conversation });
    const inbox = createInboxStore(graph.native, {
      provider: 'microsoft-graph',
    });
    await inbox.load();
    await inbox.findThread(opened);
    expect(threadOf(inbox, opened)).toStrictEqual([opened, sent]);

    graph.purge(sent);
    const first = graph.deliver({ folder: 'archive', conversation });
    const second = graph.deliver({ folder: 'archive', conversation });
    onNextThreadContinuation(graph, () => graph.fail({ status: 503 }));

    const shown: string[][] = [];
    const stop = inbox.subscribe(() => shown.push(threadOf(inbox, opened)));
    const unavailable = await inbox.findThread(opened);

    // A continuation on the Graph host can still point outside this mailbox.
    const request = graph.native.graphRequest;
    graph.native.graphRequest = async (url, owner) => {
      const page = await request(url, owner);
      return {
        ...page,
        body: page.body.replace('/me/messages?', '/users/other/messages?'),
      };
    };
    const wrongMailbox = await inbox.findThread(opened);
    graph.native.graphRequest = request;
    expect([unavailable, wrongMailbox]).toStrictEqual([undefined, undefined]);
    expect(graph.requests.map(({ pathname }) => pathname)).not.toContain(
      '/v1.0/users/other/messages',
    );
    stop();
    for (const messages of [...shown, threadOf(inbox, opened)]) {
      expect(messages).toStrictEqual([opened, sent]);
    }

    await expect(inbox.findThread(opened)).resolves.toBe('complete');
    expect(threadOf(inbox, opened)).toStrictEqual([second, first, opened]);
  });

  it('keeps a pinned Microsoft Thread when Graph cannot find the next page', async () => {
    expect.hasAssertions();
    const graph = createSyntheticGraph({ pageSize: 2 });
    const inbox = createInboxStore(graph.native, {
      provider: 'microsoft-graph',
    });
    await inbox.load();
    const conversation = 'plan';
    const read = async () => {
      const status = await inbox.readPinnedThread(conversation);
      const mail = await inbox.savedThreadMail([conversation]);
      assert.ok(mail?.kind === 'read');
      return { status, ids: mail.messages.map(({ id }) => id) };
    };
    const received = graph.deliver({ conversation });
    const sent = graph.deliver({ conversation, folder: 'sentitems' });
    await expect(read()).resolves.toStrictEqual({
      status: 'read',
      ids: [sent, received],
    });

    graph.purge(sent);
    const first = graph.deliver({ conversation });
    const second = graph.deliver({ conversation });
    onNextThreadContinuation(graph, () => graph.fail({ status: 404 }));
    await expect(read()).resolves.toStrictEqual({
      status: 'failed',
      ids: [sent, received],
    });
    expect(heldMessage(inbox, first)).toBeUndefined();

    await expect(read()).resolves.toStrictEqual({
      status: 'read',
      ids: [second, first, received],
    });

    for (const id of [received, first, second]) {
      graph.purge(id);
    }
    await expect(read()).resolves.toStrictEqual({ status: 'read', ids: [] });
  });

  it.each([50, 60])(
    'keeps a Sent reply opened from search readable through incomplete Microsoft Thread reads with pages of %i',
    async (pageSize) => {
      expect.hasAssertions();
      const graph = createSyntheticGraph({ pageSize });
      const conversation = 'AAQk-y=';
      const sent = graph.deliver({ folder: 'sentitems', conversation });
      const older = Array.from({ length: 99 }, () =>
        graph.deliver({ folder: 'archive', conversation }),
      ).toReversed();
      const archived = graph.deliver({ folder: 'archive', conversation });
      const received = graph.deliver({ conversation });
      const reply = graph.deliver({
        conversation,
        folder: 'sentitems',
        subject: 'Re: Lunch',
        body: { contentType: 'text', content: 'Noon works.' },
      });
      const inbox = createInboxStore(graph.native, {
        provider: 'microsoft-graph',
      });
      await inbox.load();
      await inbox.searchGmail('Lunch');
      expect(threadOf(inbox, reply)).toStrictEqual([reply, received]);
      const reader = Symbol('Sent reply');
      const close = inbox.retainMessage(reply, reader);
      await inbox.readMessage(reply);
      const expectReply = () =>
        expect(inbox.messageBody(reply, reader)).toMatchObject({
          kind: 'ready',
          presentation: {
            readable: { paragraphs: [[{ text: 'Noon works.' }]] },
          },
        });

      const read = async () => ({
        status: await inbox.findThread(reply),
        messages: threadOf(inbox, received),
      });

      expectReply();
      // Neither the listed Inbox message nor the opened search result is in the first 100.
      await expect(read()).resolves.toStrictEqual({
        status: 'incomplete',
        messages: [reply, received, ...older, sent],
      });
      expectReply();

      graph.purge(sent);
      graph.purge(reply);
      await expect(read()).resolves.toStrictEqual({
        status: 'incomplete',
        messages: [reply, received, archived, ...older, sent],
      });
      expectReply();

      graph.purge(archived);
      await expect(read()).resolves.toStrictEqual({
        status: 'complete',
        messages: [received, ...older],
      });
      expect(inbox.messageBody(reply, reader)).toBeUndefined();
      close();
    },
  );
});
