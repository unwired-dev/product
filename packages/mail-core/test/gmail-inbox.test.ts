import { inspect } from 'node:util';

import type { GmailInboxState, GmailMessage } from '../src/inbox-store.ts';

import { blockedAddress } from '../src/blocked-senders.ts';
import { gmailAction } from '../src/gmail-actions.ts';
import { createInboxStore, threadMessages } from '../src/inbox-store.ts';
import { createSyntheticGmail } from '../src/testing/gmail-mailbox.ts';

const ready = (state: GmailInboxState) => {
  if (state.kind !== 'ready') {
    throw new Error(`Expected a ready Inbox, received ${state.kind}`);
  }
  return state;
};

const listRequests = (gmail: ReturnType<typeof createSyntheticGmail>) =>
  gmail.requests.filter(({ path }) => path === 'messages');

describe('synchronizing a Gmail Inbox', () => {
  /* oxlint-disable vitest/max-expects -- Each journey proves one synchronization path end to end. */
  it('lists the Inbox in pages and applies later changes incrementally after relaunch', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail({ messages: 120 });
    const latest = gmail.deliver({
      from: '"Chen, Maya" <maya@example.invalid>',
      subject: 'Studio review',
      snippet:
        'Bring the &quot;quiet&quot; layout &amp; your notes &#8212; it&#39;s ready',
    });
    const inbox = createInboxStore(gmail.native);
    const published: GmailInboxState[] = [];
    inbox.subscribe(() => {
      published.push(inbox.getSnapshot());
    });
    await inbox.load();

    const synced = ready(inbox.getSnapshot());
    expect(synced).toMatchObject({
      address: 'alex@example.invalid',
      sync: 'current',
    });
    expect(synced.messages).toHaveLength(121);
    expect(synced.messages[0]).toStrictEqual({
      id: latest,
      threadId: latest,
      sender: 'Chen, Maya',
      address: 'maya@example.invalid',
      subject: 'Studio review',
      preview: 'Bring the "quiet" layout & your notes — it\'s ready',
      receivedAt: expect.stringMatching(/^2026-09-01T\d\d:\d\d:00\.000Z$/u),
      unread: true,
      labels: ['INBOX', 'UNREAD'],
      // The synthetic message attaches notes.txt, so its top-level type is multipart/mixed.
      attachment: true,
      // It names no mailing list.
      list: '',
    });
    // Each page reached the interface as it was committed, before the listing finished.
    expect(listRequests(gmail)).toHaveLength(3);
    expect(published).toContainEqual({
      kind: 'ready',
      address: 'alex@example.invalid',
      messages: synced.messages.slice(0, 50),
      sync: 'syncing',
      labels: [],
      pending: 0,
      saving: 0,
      savingKinds: [],
      blocked: false,
      organize: true,
    });
    // Every page was committed with the checkpoint that resumes after it.
    expect(gmail.commits.length).toBeGreaterThanOrEqual(4);

    gmail.deliver({ from: 'oliver@example.invalid', subject: 'New arrival' });
    const [, archived = '', read = '', removed = ''] = synced.messages.map(
      ({ id }) => id,
    );
    gmail.archive(archived);
    gmail.markRead(read);
    gmail.remove(removed);

    const relaunched = createInboxStore(gmail.native);
    const opening = relaunched.load();
    await opening;
    const updated = ready(relaunched.getSnapshot());
    expect(updated.sync).toBe('current');
    expect(updated.messages).toHaveLength(120);
    expect(updated.messages[0]).toMatchObject({
      sender: 'oliver@example.invalid',
      address: 'oliver@example.invalid',
      subject: 'New arrival',
    });
    const ids = updated.messages.map(({ id }) => id);
    expect(new Set(ids).size).toBe(ids.length);
    expect(ids).not.toContain(archived);
    expect(ids).not.toContain(removed);
    expect(updated.messages).toContainEqual(
      expect.objectContaining({ id: read, unread: false }),
    );
    // The relaunch read history only; it never listed the Inbox again.
    expect(listRequests(gmail)).toHaveLength(3);
  });

  it('marks listed, arriving, found and Thread messages whose top-level type is multipart/mixed', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail();
    const single = { text: 'Plain text.', single: true } as const;
    const attached = gmail.deliver({ subject: 'Attached' });
    const plain = gmail.deliver({ subject: 'Plain', content: single });
    const archived = gmail.deliver({ subject: 'Budget', thread: 'a1' });
    gmail.archive(archived);
    const reply = gmail.deliver({
      subject: 'Re: Budget',
      thread: 'a1',
      content: single,
    });
    const inbox = createInboxStore(gmail.native);
    await inbox.load();
    const arrived = gmail.deliver({ subject: 'Arrived' });
    gmail.requests.length = 0;
    await inbox.load();
    expect(gmail.requests.map(({ path }) => path)).toContain('history');
    // Listing and history ask for no more than the envelope, the top-level Content-Type and the
    // List-Id.
    expect(
      new Set(
        gmail.requests
          .filter(({ path }) => path.startsWith('messages/'))
          .map(({ query }) => query.getAll('metadataHeaders').join(',')),
      ),
    ).toStrictEqual(new Set(['From,Subject,To,Cc,Bcc,Content-Type,List-Id']));
    const flags = (messages: readonly GmailMessage[]) =>
      messages.map(({ id, attachment }) => [id, attachment]);
    expect(flags(ready(inbox.getSnapshot()).messages)).toStrictEqual([
      [arrived, true],
      [reply, undefined],
      [plain, undefined],
      [attached, true],
    ]);

    // The older message of a Thread keeps its own flag; the Thread's newest has none.
    await expect(inbox.findThread(reply)).resolves.toBe('complete');
    expect(flags(threadMessages(inbox.getSnapshot(), reply))).toStrictEqual([
      [reply, undefined],
      [archived, true],
    ]);
    await inbox.searchGmail('Budget');
    const { found } = ready(inbox.getSnapshot());
    assert.ok(found);
    expect(flags(found)).toContainEqual([archived, true]);
  });

  it('reads sender names when regular expression results carry no named groups, as on Hermes', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail({ messages: 0 });
    gmail.deliver({ from: 'oliver@example.invalid' });
    gmail.deliver({ from: '"Chen, Maya" <maya@example.invalid>' });
    const inbox = createInboxStore(gmail.native);
    const nativeExec = RegExp.prototype.exec;
    const spy = vi
      .spyOn(RegExp.prototype, 'exec')
      .mockImplementation(function withoutNamedGroups(this: RegExp, text) {
        const result = nativeExec.call(this, text);
        // oxlint-disable-next-line vitest/no-conditional-in-test -- Only a match carries groups to drop.
        if (result !== null) {
          delete result.groups;
        }
        return result;
      });
    await inbox.load();
    spy.mockRestore();
    expect(
      ready(inbox.getSnapshot()).messages.map(({ sender, address }) => ({
        sender,
        address,
      })),
    ).toStrictEqual([
      { sender: 'Chen, Maya', address: 'maya@example.invalid' },
      { sender: 'oliver@example.invalid', address: 'oliver@example.invalid' },
    ]);
  });

  it('reads long malformed sender headers in linear time', async () => {
    expect.hasAssertions();
    // Whitespace the name and the space before an address could share took cubic time.
    const spaces = ' '.repeat(100_000);
    const gmail = createSyntheticGmail({ messages: 0 });
    gmail.deliver({ from: `Maya${spaces}<maya@example.invalid>` });
    gmail.deliver({ from: `Oliver${spaces}x` });
    // Escaped quotes that never close.
    const quotes = 50_000;
    gmail.deliver({
      from: `"${String.raw`\"`.repeat(quotes)}\\<oliver@example.invalid>`,
    });
    const inbox = createInboxStore(gmail.native);
    await inbox.load();
    expect(
      ready(inbox.getSnapshot()).messages.map(({ sender, address }) => ({
        sender,
        address,
      })),
    ).toStrictEqual([
      { sender: '"'.repeat(quotes), address: 'oliver@example.invalid' },
      { sender: `Oliver${spaces}x`, address: `Oliver${spaces}x` },
      { sender: 'Maya', address: 'maya@example.invalid' },
    ]);
  });

  it('finds the address a block matches behind any display name', async () => {
    expect.hasAssertions();
    const address = 'maya@example.invalid';
    const senders = [
      [String.raw`"Maya \"MC\" Chen" <${address}>`, 'Maya "MC" Chen'],
      [`"Studio <support>" <${address}>`, 'Studio <support>'],
      [`Maya "MC" Chen <${address}>`, 'Maya MC Chen'],
      [`"Maya" (work) <${address}>`, 'Maya (work)'],
      [`"Maya" <${address}> (work)`, 'Maya'],
      [`${address} (Maya Chen)`, address],
      [`"Maya <${address}>`, 'Maya'],
    ] as const;
    const gmail = createSyntheticGmail({ messages: 0 });
    for (const [from] of senders) {
      gmail.deliver({ from });
    }
    const inbox = createInboxStore(gmail.native);
    await inbox.load();
    expect(
      ready(inbox.getSnapshot()).messages.map((message) => ({
        sender: message.sender,
        blocked: blockedAddress(message.address),
      })),
    ).toStrictEqual(
      senders.map(([, sender]) => ({ sender, blocked: address })).toReversed(),
    );
  });

  it('names no single address to block for a sender header with several mailboxes', async () => {
    expect.hasAssertions();
    const other = 'Other <other@example.invalid>';
    const several = [
      `"Company" <real@example.invalid>, ${other}`,
      `Company <real@example.invalid>, ${other} (work)`,
      `real@example.invalid, ${other}`,
      `real@example.invalid; ${other}`,
      `real@example.invalid (a, b), ${other}`,
      `"real"@example.invalid, ${other}`,
      `real(comment)@example.invalid, ${other}`,
      `real@\r\n example.invalid, ${other}`,
      `real (a) @ (b) example (c).invalid, ${other}`,
      `"Company <real@example.invalid>, ${other}`,
      `Company (work <real@example.invalid>, ${other}`,
      `Company <real@example.invalid> ${other}`,
      // A domain literal, or a space or comment after the `@` or a dot of the domain.
      `real(comment)@[IPv6:2001:db8::1], ${other}`,
      `real @ [192.0.2.1], ${other}`,
      `real@\r\n example.\r\n invalid, ${other}`,
      `real@ example. invalid, ${other}`,
      `real(a)@example.(b) invalid, ${other}`,
      `real @\r\n example.\r\n invalid, ${other}`,
      `real(comment)@localhost, ${other}`,
      `"real" @localhost, ${other}`,
      `"real" @ localhost; ${other}`,
      `real(comment)@[IPv6:2001:db8::1], "Acme <support>" ${other.slice(6)}`,
    ];
    // A comma in a name, a quoted name or a comment separates nothing.
    const single = [
      `"Company, real@example.invalid" ${other.slice(6)}`,
      `Company (a, real@example.invalid) ${other.slice(6)}`,
      `Company, Other ${other.slice(6)}`,
      `real@example.invalid ${other.slice(6)}`,
      `Company @ Work, Inc. ${other.slice(6)}`,
      `Company @ St. Marks, London ${other.slice(6)}`,
      `Company @ St. Marks, London\r\n ${other.slice(6)}`,
      `Company @Work, Inc. ${other.slice(6)}`,
    ];
    const gmail = createSyntheticGmail({ messages: 0 });
    for (const from of [...several, ...single]) {
      gmail.deliver({ from });
    }
    const inbox = createInboxStore(gmail.native);
    await inbox.load();
    expect(
      ready(inbox.getSnapshot())
        .messages.map((message) => blockedAddress(message.address))
        .toReversed(),
    ).toStrictEqual([
      ...several.map(() => undefined),
      ...single.map(() => 'other@example.invalid'),
    ]);
  });

  it('fills the bounded Inbox when a listed message leaves before metadata arrives', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail({ messages: 300 });
    let disappeared = false;
    const inbox = createInboxStore({
      ...gmail.native,
      gmailRequest: (path, query, mailbox) => {
        // oxlint-disable-next-line vitest/no-conditional-in-test -- The provider race occurs only at the first metadata read.
        if (!disappeared && path.startsWith('messages/')) {
          disappeared = true;
          gmail.archive(path.slice('messages/'.length));
        }
        return gmail.native.gmailRequest(path, query, mailbox);
      },
    });
    await inbox.load();
    expect(ready(inbox.getSnapshot())).toMatchObject({ sync: 'current' });
    expect(ready(inbox.getSnapshot()).messages).toHaveLength(200);
    const relaunched = createInboxStore(gmail.native);
    await relaunched.load();
    expect(ready(relaunched.getSnapshot()).messages).toHaveLength(200);
  });

  it('resumes an interrupted listing from its committed checkpoint without duplicates', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail({ messages: 120 });
    const inbox = createInboxStore(gmail.native);
    // The connection drops on the second page, after the first was committed.
    gmail.failPage('50', { code: 'unavailable' });
    await inbox.load();
    const partial = ready(inbox.getSnapshot());
    expect(partial.sync).toBe('retry');
    expect(partial.messages).toHaveLength(50);

    await inbox.load();
    const resumed = ready(inbox.getSnapshot());
    expect(resumed.sync).toBe('current');
    expect(new Set(resumed.messages.map(({ id }) => id)).size).toBe(120);
    // The retry asked for the second page again, never the first.
    expect(
      listRequests(gmail).map(({ query }) => query.get('pageToken')),
    ).toStrictEqual([null, '50', '50', '100']);

    // A commit that fails leaves the previous checkpoint, so the change is applied once later.
    const arrived = gmail.deliver({
      subject: 'Arrived during a failed commit',
    });
    gmail.failCommit('unavailable');
    await inbox.load();
    expect(inbox.getSnapshot()).toStrictEqual({ kind: 'failed' });
    await inbox.load();
    const recovered = ready(inbox.getSnapshot());
    expect(recovered.messages).toHaveLength(121);
    expect(recovered.messages.filter(({ id }) => id === arrived)).toHaveLength(
      1,
    );

    const expired = createSyntheticGmail({ messages: 120 });
    const interrupted = createInboxStore(expired.native);
    expired.failPage('50', { code: 'unavailable' });
    await interrupted.load();
    expired.failPage('50', { status: 400 });
    const relaunched = createInboxStore(expired.native);
    await relaunched.load();
    expect(ready(relaunched.getSnapshot()).sync).toBe('current');
    expect(ready(relaunched.getSnapshot()).messages).toHaveLength(120);
  });

  it('reports only unread mail newly arriving in the Inbox, once each, after its commit', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail({ messages: 3 });
    const arrivals: string[][] = [];
    const inbox = createInboxStore(gmail.native, {
      arrived: (messages) => {
        arrivals.push(messages.map(({ subject }) => subject));
      },
    });
    // The first listing is historical.
    await inbox.load();
    expect(arrivals).toStrictEqual([]);

    const [moved = ''] = ready(inbox.getSnapshot()).messages.map(
      ({ id }) => id,
    );
    gmail.archive(moved);
    await inbox.load();
    gmail.deliver({ subject: 'New arrival' });
    gmail.deliver({ subject: 'Read elsewhere', unread: false });
    gmail.archive(gmail.deliver({ subject: 'Archived elsewhere' }));
    // A message moved back into the Inbox is not new mail.
    gmail.setLabel(moved, 'INBOX', true);
    await inbox.load();
    expect(arrivals).toStrictEqual([['New arrival']]);
    // Synchronizing again reports nothing twice.
    await inbox.load();
    expect(arrivals).toHaveLength(1);

    // A page whose commit fails reports nothing until a later synchronization commits it.
    gmail.deliver({ subject: 'Committed later' });
    gmail.failCommit('locked');
    await inbox.load();
    expect(arrivals).toHaveLength(1);
    await inbox.load();
    expect(arrivals).toStrictEqual([['New arrival'], ['Committed later']]);

    // Mail found by listing again after Gmail expired the history is not reported.
    gmail.expireHistory();
    gmail.deliver({ subject: 'Arrived while history expired' });
    await inbox.load();
    expect(arrivals).toHaveLength(2);
  });

  it('lists again after Gmail expires the history, keeping cached mail visible', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail({ messages: 4 });
    const inbox = createInboxStore(gmail.native);
    await inbox.load();
    const [, ...kept] = ready(inbox.getSnapshot()).messages;
    const [left = ''] = ready(inbox.getSnapshot()).messages.map(({ id }) => id);
    gmail.expireHistory();
    gmail.archive(left);
    const arrived = gmail.deliver({ subject: 'Arrived while history expired' });

    const published: GmailInboxState[] = [];
    inbox.subscribe(() => {
      published.push(inbox.getSnapshot());
    });
    await inbox.load();
    const recovered = ready(inbox.getSnapshot());
    expect(recovered.sync).toBe('current');
    expect(recovered.messages.map(({ id }) => id)).toContain(arrived);
    expect(recovered.messages.map(({ id }) => id)).not.toContain(left);
    expect(recovered.messages).toHaveLength(4);
    // The cached messages stayed visible throughout the new listing.
    for (const state of published) {
      expect(state).toMatchObject({
        kind: 'ready',
        messages: expect.arrayContaining(kept),
      });
    }
    expect(listRequests(gmail)).toHaveLength(2);
  });

  it('never organizes a search result of the mailbox the Inbox showed before another one', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail({ address: 'alex@example.invalid' });
    const archived = gmail.deliver({ subject: 'Invoice archived' });
    gmail.archive(archived);
    const modified: string[] = [];
    const inbox = createInboxStore({
      ...gmail.native,
      gmailModify: (change, owner) => {
        modified.push(owner.address);
        return gmail.native.gmailModify(change, owner);
      },
    });
    await inbox.load();
    await inbox.searchGmail('Invoice');
    const { found } = ready(inbox.getSnapshot());
    assert.ok(found);
    const [result] = found;
    assert.ok(result);

    // Another Gmail mailbox replaces this one; its Inbox holds no result of the one before.
    gmail.reselect('other@example.invalid');
    await inbox.load();
    expect(ready(inbox.getSnapshot()).found).toBeUndefined();
    await inbox.organize(result, gmailAction.star);
    expect(modified).toStrictEqual([]);
  });

  it('keeps a search result a change settled while an older search answer was on its way', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail();
    const archived = gmail.deliver({ subject: 'Invoice archived' });
    gmail.archive(archived);
    const search = { answered: Promise.resolve() };
    const inbox = createInboxStore({
      ...gmail.native,
      gmailRequest: async (path, query, request) => {
        const answer = gmail.native.gmailRequest(path, query, request);
        const searching = query.some(([name]) => name === 'q');
        // oxlint-disable-next-line vitest/no-conditional-in-test -- Only the search waits.
        await (searching ? search.answered : undefined);
        return answer;
      },
    });
    await inbox.load();
    await inbox.searchGmail('Invoice');
    const { found } = ready(inbox.getSnapshot());
    assert.ok(found);
    const [result] = found;
    assert.ok(result);

    // The search is asked again; before Gmail's answer arrives, the result is sent to Trash.
    const held = Promise.withResolvers<undefined>();
    search.answered = held.promise;
    const again = inbox.searchGmail('Invoice');
    await inbox.organize(result, gmailAction.trash);
    expect(gmail.labelsOf(archived)).toContain('TRASH');
    expect(ready(inbox.getSnapshot()).found?.[0]?.labels).toContain('TRASH');
    held.resolve(undefined);
    await again;
    expect(ready(inbox.getSnapshot()).found?.[0]?.labels).toContain('TRASH');
  });

  it('leaves a result out of a search while its change cannot reach Gmail', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail();
    gmail.deliver({ subject: 'Invoice waiting' });
    const inbox = createInboxStore(gmail.native);
    await inbox.load();
    const [message] = ready(inbox.getSnapshot()).messages;
    assert.ok(message);
    gmail.failModify({ code: 'unavailable' });
    await inbox.organize(message, gmailAction.archive);
    expect(ready(inbox.getSnapshot()).pending).toBe(1);

    await expect(inbox.searchGmail('Invoice')).resolves.toMatchObject({
      kind: 'found',
      messages: [],
    });
  });

  it('answers a search whose result another Inbox of the mailbox is changing, without waiting for it', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail();
    gmail.deliver({ subject: 'Invoice waiting' });
    const dispatching = Promise.withResolvers<undefined>();
    const released = Promise.withResolvers<undefined>();
    const first = createInboxStore({
      ...gmail.native,
      gmailModify: async (change, owner) => {
        dispatching.resolve(undefined);
        await released.promise;
        return gmail.native.gmailModify(change, owner);
      },
    });
    const second = createInboxStore(gmail.native);
    await first.load();
    const [message] = ready(first.getSnapshot()).messages;
    assert.ok(message);
    const changing = first.organize(message, gmailAction.archive);
    await dispatching.promise;
    await second.load();
    expect(ready(second.getSnapshot()).pending).toBe(1);

    // Only the first Inbox sends the change; the second leaves the result out.
    const searching = second.searchGmail('Invoice');
    released.resolve(undefined);
    await changing;
    await expect(searching).resolves.toMatchObject({
      kind: 'found',
      messages: [],
    });
  });

  it('asks Gmail again for a search page once one of its changes settles, leaving out a result whose change cannot', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail();
    const archived = gmail.deliver({ subject: 'Invoice archived' });
    const retried = gmail.deliver({ subject: 'Invoice to retry' });
    const queued = gmail.deliver({ subject: 'Invoice queued later' });
    const writing = Promise.withResolvers<undefined>();
    const release = Promise.withResolvers<undefined>();
    const listed = Promise.withResolvers<undefined>();
    const inbox = createInboxStore({
      ...gmail.native,
      gmailRequest: (path, query, owner) => {
        // oxlint-disable-next-line vitest/no-conditional-in-test -- Only the search resolves it.
        if (query.some(([name]) => name === 'q')) {
          listed.resolve(undefined);
        }
        return gmail.native.gmailRequest(path, query, owner);
      },
      gmailModify: async (change, owner) => {
        // oxlint-disable-next-line vitest/no-conditional-in-test -- The first archive waits.
        if (change.message === archived) {
          writing.resolve(undefined);
          await release.promise;
        }
        // oxlint-disable-next-line vitest/no-conditional-in-test -- The second archive fails.
        if (change.message === retried) {
          gmail.failModify({ code: 'unavailable' });
        }
        return gmail.native.gmailModify(change, owner);
      },
    });
    await inbox.load();
    const row = (id: string) => {
      const found = ready(inbox.getSnapshot()).messages.find(
        (each) => each.id === id,
      );
      assert.ok(found);
      return found;
    };
    const changes = [inbox.organize(row(archived), gmailAction.archive)];
    await writing.promise;
    changes.push(inbox.organize(row(retried), gmailAction.archive));
    await vi.waitFor(() => {
      expect(ready(inbox.getSnapshot()).pending).toBe(2);
    });
    const searching = inbox.searchGmail('Invoice');
    await listed.promise;
    changes.push(inbox.organize(row(queued), gmailAction.read));
    release.resolve(undefined);
    const page = await searching;
    await Promise.all(changes);
    assert.ok(page?.kind === 'found');
    expect(page.messages.map(({ id }) => id)).toStrictEqual([archived]);
  });

  it('asks Gmail again of the restored generation once a change settles', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail();
    const id = gmail.deliver({ subject: 'Invoice archived' });
    const applied = Promise.withResolvers<undefined>();
    const confirmed = Promise.withResolvers<undefined>();
    const listed = Promise.withResolvers<undefined>();
    const generations: string[] = [];
    const owner = 'same-verified-mailbox';
    const inbox = createInboxStore({
      ...gmail.native,
      openMailbox: async () => ({
        ...(await gmail.native.openMailbox()),
        owner,
      }),
      commitMailbox: async (...args) => ({
        ...(await gmail.native.commitMailbox(...args)),
        owner,
      }),
      gmailRequest: (path, query, scope) => {
        // oxlint-disable-next-line vitest/no-conditional-in-test -- Only searches are recorded.
        if (query.some(([name]) => name === 'q')) {
          generations.push(scope.generation);
          listed.resolve(undefined);
        }
        return gmail.native.gmailRequest(path, query, scope);
      },
      gmailModify: async (change, scope) => {
        const answer = await gmail.native.gmailModify(change, scope);
        applied.resolve(undefined);
        await confirmed.promise;
        return answer;
      },
    });
    await inbox.load();
    const [message] = ready(inbox.getSnapshot()).messages;
    assert.ok(message);
    const archiving = inbox.organize(message, gmailAction.archive);
    await applied.promise;
    const searching = inbox.searchGmail('Invoice');
    await listed.promise;
    gmail.restore();
    confirmed.resolve(undefined);
    await archiving;
    const page = await searching;
    assert.ok(page?.kind === 'found');
    expect(page.messages.map((each) => each.id)).toStrictEqual([id]);
    expect(generations).toStrictEqual(['0', '1']);
  });

  it('answers a search while a change waits behind mailbox verification, leaving its result out', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail();
    const archived = gmail.deliver({ subject: 'Invoice to archive' });
    const kept = gmail.deliver({ subject: 'Invoice to keep' });
    const read = Promise.withResolvers<undefined>();
    const release = Promise.withResolvers<undefined>();
    let verifying = false;
    let searching = false;
    const inbox = createInboxStore({
      ...gmail.native,
      gmailRequest: async (path, query, scope) => {
        const answer = await gmail.native.gmailRequest(path, query, scope);
        // oxlint-disable-next-line vitest/no-conditional-in-test -- Only the search's read waits.
        if (searching && path === `messages/${archived}`) {
          read.resolve(undefined);
          await release.promise;
        }
        return answer;
      },
      openMailbox: async () => {
        // oxlint-disable-next-line vitest/no-conditional-in-test -- Verification is under way.
        if (verifying) {
          throw Object.assign(new Error('Verification under way'), {
            code: 'mailbox-invalidated',
          });
        }
        return gmail.native.openMailbox();
      },
    });
    await inbox.load();
    const message = ready(inbox.getSnapshot()).messages.find(
      ({ id }) => id === archived,
    );
    assert.ok(message);
    searching = true;
    const answer = inbox.searchGmail('Invoice');
    await read.promise;
    verifying = true;
    await inbox.organize(message, gmailAction.archive);
    expect(ready(inbox.getSnapshot()).saving).toBe(1);
    release.resolve(undefined);
    const page = await answer;
    assert.ok(page?.kind === 'found');
    expect(page.messages.map(({ id }) => id)).toStrictEqual([kept]);
  });

  it('asks Gmail again for a search result whose change another Inbox settled, once this Inbox adopts it', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail();
    const id = gmail.deliver({ subject: 'Invoice to trash' });
    const dispatching = Promise.withResolvers<undefined>();
    const write = Promise.withResolvers<undefined>();
    const opening = Promise.withResolvers<undefined>();
    const open = Promise.withResolvers<undefined>();
    const read = Promise.withResolvers<undefined>();
    let gated = false;
    const writer = createInboxStore({
      ...gmail.native,
      gmailModify: async (change, scope) => {
        dispatching.resolve(undefined);
        await write.promise;
        return gmail.native.gmailModify(change, scope);
      },
    });
    const reader = createInboxStore({
      ...gmail.native,
      openMailbox: async () => {
        // oxlint-disable-next-line vitest/no-conditional-in-test -- Only the reload waits.
        if (gated) {
          opening.resolve(undefined);
          await open.promise;
        }
        return gmail.native.openMailbox();
      },
      gmailRequest: async (path, query, scope) => {
        const answer = await gmail.native.gmailRequest(path, query, scope);
        // oxlint-disable-next-line vitest/no-conditional-in-test -- Resolves once the search reads it.
        if (path === `messages/${id}`) {
          read.resolve(undefined);
        }
        return answer;
      },
    });
    await writer.load();
    const [message] = ready(writer.getSnapshot()).messages;
    assert.ok(message);
    const change = writer.organize(message, gmailAction.trash);
    await dispatching.promise;
    await reader.load();
    expect(ready(reader.getSnapshot()).pending).toBe(1);

    // The reader reloads while its search waits; the writer's Delete lands meanwhile.
    gated = true;
    const reload = reader.load();
    await opening.promise;
    const searching = reader.searchGmail('Invoice');
    await read.promise;
    write.resolve(undefined);
    await change;
    open.resolve(undefined);
    await reload;
    expect(ready(reader.getSnapshot()).pending).toBe(0);
    await expect(searching).resolves.toMatchObject({
      kind: 'found',
      messages: [],
    });
  });

  it('asks Gmail again for a search result whose change another Inbox settled before the answer arrived', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail();
    const id = gmail.deliver({ subject: 'Invoice to trash' });
    const dispatching = Promise.withResolvers<undefined>();
    const write = Promise.withResolvers<undefined>();
    const read = Promise.withResolvers<undefined>();
    const answer = Promise.withResolvers<undefined>();
    let searching = false;
    const writer = createInboxStore({
      ...gmail.native,
      gmailModify: async (change, scope) => {
        dispatching.resolve(undefined);
        await write.promise;
        return gmail.native.gmailModify(change, scope);
      },
    });
    const reader = createInboxStore({
      ...gmail.native,
      gmailRequest: async (path, query, scope) => {
        const reply = await gmail.native.gmailRequest(path, query, scope);
        // oxlint-disable-next-line vitest/no-conditional-in-test -- Only the first search's read waits.
        if (searching && path === `messages/${id}`) {
          searching = false;
          read.resolve(undefined);
          await answer.promise;
        }
        return reply;
      },
    });
    await writer.load();
    const [message] = ready(writer.getSnapshot()).messages;
    assert.ok(message);
    const change = writer.organize(message, gmailAction.trash);
    await dispatching.promise;
    await reader.load();
    expect(ready(reader.getSnapshot()).pending).toBe(1);

    // The writer's Delete lands and the reader adopts it before Gmail's answer arrives.
    searching = true;
    const page = reader.searchGmail('Invoice');
    await read.promise;
    write.resolve(undefined);
    await change;
    await reader.load();
    expect(ready(reader.getSnapshot()).pending).toBe(0);
    answer.resolve(undefined);
    await expect(page).resolves.toMatchObject({ kind: 'found', messages: [] });
  });

  it('answers a search after organizing failed to show its change', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail();
    gmail.deliver({ subject: 'Invoice archived' });
    const kept = gmail.deliver({ subject: 'Invoice kept' });
    const inbox = createInboxStore(gmail.native);
    await inbox.load();
    const message = ready(inbox.getSnapshot()).messages.find(
      ({ id }) => id !== kept,
    );
    assert.ok(message);
    const unsubscribe = inbox.subscribe(() => {
      throw new Error('Subscriber failed');
    });
    await expect(inbox.organize(message, gmailAction.archive)).rejects.toThrow(
      'Subscriber failed',
    );
    unsubscribe();
    await expect(inbox.searchGmail('Invoice')).resolves.toMatchObject({
      kind: 'found',
      messages: [expect.objectContaining({ id: kept })],
    });
  });

  const delayedInvoiceSearch = () => {
    const gmail = createSyntheticGmail();
    const deleted = gmail.deliver({ subject: 'Invoice deleted' });
    gmail.archive(deleted);
    const read = Promise.withResolvers<undefined>();
    const held = Promise.withResolvers<undefined>();
    const refresh = {
      wait: false,
      started: Promise.withResolvers<undefined>(),
      resume: Promise.withResolvers<undefined>(),
    };
    const inbox = createInboxStore({
      ...gmail.native,
      gmailRequest: async (path, query, request) => {
        if (refresh.wait && path.startsWith('threads/')) {
          refresh.started.resolve(undefined);
          await refresh.resume.promise;
        }
        const answer = await gmail.native.gmailRequest(path, query, request);
        // The search reads the result, then answers only after `held`.
        if (path === `messages/${deleted}`) {
          read.resolve(undefined);
          await held.promise;
        }
        return answer;
      },
    });
    return { gmail, inbox, deleted, read, held, refresh };
  };

  it('keeps a result Gmail confirmed deleted out when a search answer read before the deletion arrives afterwards', async () => {
    expect.hasAssertions();
    const { gmail, inbox, deleted, read, held } = delayedInvoiceSearch();
    await inbox.load();
    const searching = inbox.searchGmail('Invoice');
    await read.promise;

    // Gmail's history confirms the deletion before the search answers.
    gmail.remove(deleted);
    await inbox.load();
    held.resolve(undefined);
    await searching;
    expect(ready(inbox.getSnapshot()).found).toBeUndefined();
  });

  it('keeps a deleted reply out when a search started during the refresh answers late', async () => {
    expect.hasAssertions();
    const { gmail, inbox, deleted, read, held, refresh } =
      delayedInvoiceSearch();
    const opened = gmail.deliver({ thread: deleted });
    const thread = () =>
      threadMessages(inbox.getSnapshot(), opened).map(({ id }) => id);
    await inbox.load();
    await inbox.findThread(opened);
    expect(thread()).toStrictEqual([opened, deleted]);

    refresh.wait = true;
    const refreshing = inbox.findThread(opened);
    await refresh.started.promise;
    const searching = inbox.searchGmail('Invoice');
    await read.promise;
    gmail.remove(deleted);
    refresh.resume.resolve(undefined);
    await expect(refreshing).resolves.toBe('complete');
    expect(thread()).toStrictEqual([opened]);

    held.resolve(undefined);
    await searching;
    expect(thread()).toStrictEqual([opened]);
    const { found } = ready(inbox.getSnapshot());
    expect(found?.find(({ id }) => id === deleted)).toBeUndefined();
  });

  it('keeps a deleted reply out when the older search was the first to find it', async () => {
    expect.hasAssertions();
    const { gmail, inbox, deleted, read, held } = delayedInvoiceSearch();
    const opened = gmail.deliver({ thread: deleted });
    const other = gmail.deliver({ subject: 'Invoice unrelated' });
    gmail.archive(other);
    await inbox.load();

    const searching = inbox.searchGmail('Invoice');
    await read.promise;
    gmail.remove(deleted);
    await expect(inbox.findThread(opened)).resolves.toBe('complete');
    const fresh = gmail.deliver({ thread: deleted, subject: 'New reply' });
    gmail.archive(fresh);
    await inbox.searchGmail('New reply');
    held.resolve(undefined);
    await searching;

    const state = ready(inbox.getSnapshot());
    expect(threadMessages(state, opened).map(({ id }) => id)).toStrictEqual([
      fresh,
      opened,
    ]);
    const found = state.found?.map(({ id }) => id);
    expect(found).toContain(other);
    expect(found).not.toContain(deleted);
  });

  it.each(['TRASH', 'SPAM'])(
    'keeps a reply moved to %s out of its Thread when an older search found it first',
    async (label) => {
      expect.hasAssertions();
      const {
        gmail,
        inbox,
        deleted: reply,
        read,
        held,
      } = delayedInvoiceSearch();
      const opened = gmail.deliver({ thread: reply });
      await inbox.load();

      const searching = inbox.searchGmail('Invoice');
      await read.promise;
      gmail.setLabel(reply, label, true);
      await expect(inbox.findThread(opened)).resolves.toBe('complete');
      held.resolve(undefined);
      await searching;

      const thread = () =>
        threadMessages(inbox.getSnapshot(), opened).map(({ id }) => id);
      expect(thread()).toStrictEqual([opened]);

      gmail.setLabel(reply, label, false);
      await inbox.searchGmail('Invoice');
      expect(thread()).toStrictEqual([opened, reply]);
    },
  );

  it('holds a result sent to Trash through a read of its Thread, so Undo returns it', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail();
    const original = gmail.deliver();
    const reply = gmail.deliver({
      subject: 'Invoice reply',
      thread: original,
      unread: false,
    });
    gmail.archive(reply);
    gmail.setLabel(reply, 'SENT', true);
    const inbox = createInboxStore(gmail.native);
    await inbox.load();
    await inbox.searchGmail('Invoice');
    const thread = (opened: string) =>
      threadMessages(inbox.getSnapshot(), opened).map(({ id }) => id);
    const held = () =>
      ready(inbox.getSnapshot()).found?.find(({ id }) => id === reply);
    const result = held();
    assert.ok(result);
    expect(thread(original)).toStrictEqual([reply, original]);

    await inbox.organize(result, gmailAction.trash);
    await expect(inbox.findThread(reply)).resolves.toBe('complete');
    expect(gmail.labelsOf(reply)).toContain('TRASH');
    expect(held()?.labels).toContain('TRASH');
    expect(thread(reply)).toStrictEqual([reply]);
    expect(thread(original)).toStrictEqual([original]);
    expect(gmail.labelsOf(original)).toContain('INBOX');

    await inbox.undo();
    expect(gmail.labelsOf(reply)).toStrictEqual(['SENT']);
    expect(held()?.labels).toStrictEqual(['SENT']);
    expect(thread(original)).toStrictEqual([reply, original]);
    await expect(inbox.findThread(original)).resolves.toBe('complete');
    expect(gmail.labelsOf(original)).toContain('INBOX');
    expect(thread(original)).toStrictEqual([reply, original]);
  });

  it('rolls back a change to a search result a pinned Thread listed when the change cannot be saved', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail();
    const id = gmail.deliver({ subject: 'Invoice archived', thread: 'plan' });
    gmail.archive(id);
    let holding = false;
    const opening = Promise.withResolvers<undefined>();
    const release = Promise.withResolvers<undefined>();
    const inbox = createInboxStore({
      ...gmail.native,
      openMailbox: async () => {
        const cache = await gmail.native.openMailbox();
        // oxlint-disable-next-line vitest/no-conditional-in-test -- Only the save's reopen waits.
        if (!holding) {
          return cache;
        }
        opening.resolve(undefined);
        await release.promise;
        return { ...cache, availability: 'retry' };
      },
    });
    try {
      await inbox.load();
      await vi.waitFor(() => {
        expect(ready(inbox.getSnapshot()).history?.complete).toBe(true);
      });
      await inbox.searchGmail('Invoice');
      const held = () =>
        ready(inbox.getSnapshot()).found?.find((message) => message.id === id);
      const result = held();
      assert.ok(result);
      holding = true;
      const starring = inbox.organize(result, gmailAction.star);
      await opening.promise;
      // Pins lists the starred result while its change waits to be saved.
      await inbox.savedThreadMail(['plan']);
      release.resolve(undefined);
      await starring;
      expect(ready(inbox.getSnapshot()).notice?.kind).toBe('unsaved');
      expect(gmail.labelsOf(id)).not.toContain('STARRED');
      expect(held()?.labels).not.toContain('STARRED');
    } finally {
      release.resolve(undefined);
      inbox.forget();
    }
  });

  it('keeps a search result in Trash when a pinned Thread read its saved mail before the move', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail();
    const id = gmail.deliver({ subject: 'Invoice archived', thread: 'plan' });
    gmail.archive(id);
    let holding = false;
    const reading = Promise.withResolvers<undefined>();
    const release = Promise.withResolvers<undefined>();
    const inbox = createInboxStore({
      ...gmail.native,
      openMailboxSegment: async (...args) => {
        const segment = await gmail.native.openMailboxSegment(...args);
        // oxlint-disable-next-line vitest/no-conditional-in-test -- Only the Pins read waits.
        if (holding) {
          holding = false;
          reading.resolve(undefined);
          await release.promise;
        }
        return segment;
      },
    });
    try {
      await inbox.load();
      await vi.waitFor(() => {
        expect(ready(inbox.getSnapshot()).history?.complete).toBe(true);
      });
      await inbox.searchGmail('Invoice');
      const held = () =>
        ready(inbox.getSnapshot()).found?.find((message) => message.id === id);
      const result = held();
      assert.ok(result);
      holding = true;
      const pins = inbox.savedThreadMail(['plan']);
      await reading.promise;
      await inbox.organize(result, gmailAction.trash);
      release.resolve(undefined);
      await pins;
      expect(held()?.labels).toContain('TRASH');
    } finally {
      release.resolve(undefined);
      inbox.forget();
    }
  });

  it('keeps cached mail through authentication and retry states, and hides it when storage fails', async () => {
    expect.hasAssertions();
    const logged: unknown[] = [];
    for (const method of ['log', 'info', 'warn', 'error'] as const) {
      vi.spyOn(console, method).mockImplementation((...values) => {
        logged.push(...values);
      });
    }
    const gmail = createSyntheticGmail();
    gmail.deliver({
      from: 'Sealed Sender <sealed-address@example.invalid>',
      subject: 'sealed-subject',
      snippet: 'sealed-snippet',
    });
    const inbox = createInboxStore(gmail.native);
    await inbox.load();
    const cached = ready(inbox.getSnapshot()).messages;
    expect(cached).toHaveLength(1);
    // Failures keep the last successful synchronization.
    const { synchronizedAt } = ready(inbox.getSnapshot());
    expect(synchronizedAt).toStrictEqual(expect.any(String));

    for (const [failure, sync] of [
      [{ status: 401 }, 'authentication'],
      [{ code: 'gmail-unavailable' }, 'authentication'],
      [
        {
          status: 403,
          body: '{"error":{"errors":[{"reason":"insufficientPermissions"}]}}',
        },
        'authentication',
      ],
      [{ status: 500 }, 'retry'],
      [{ code: 'unavailable' }, 'retry'],
      // Malformed provider data never reaches the cache.
      [
        { status: 200, body: '{"history":"sealed-snippet","historyId":7}' },
        'retry',
      ],
    ] as const) {
      gmail.fail(failure);
      await inbox.load();
      expect(inbox.getSnapshot()).toStrictEqual({
        kind: 'ready',
        address: 'alex@example.invalid',
        messages: cached,
        sync,
        synchronizedAt,
        labels: [],
        pending: 0,
        saving: 0,
        savingKinds: [],
        blocked: false,
        organize: true,
      });
    }
    await inbox.load();
    expect(ready(inbox.getSnapshot()).sync).toBe('current');

    gmail.failOpen('locked');
    await inbox.load();
    expect(inbox.getSnapshot()).toStrictEqual({ kind: 'locked' });
    gmail.failOpen('unavailable');
    await inbox.load();
    expect(inbox.getSnapshot()).toStrictEqual({ kind: 'failed' });
    // Without a connected mailbox, nothing is cached or shown.
    const disconnected = createInboxStore(gmail.native);
    gmail.failOpen('gmail-unavailable');
    await disconnected.load();
    expect(disconnected.getSnapshot()).toStrictEqual({
      kind: 'ready',
      messages: [],
      sync: 'authentication',
      labels: [],
      pending: 0,
      saving: 0,
      savingKinds: [],
      blocked: false,
      organize: false,
    });
    await inbox.load();
    expect(ready(inbox.getSnapshot()).messages).toStrictEqual(cached);

    // A synchronization restarts after an invalidation, but not indefinitely; the saved mail
    // stays shown for the next one.
    gmail.fail(
      { code: 'mailbox-invalidated' },
      { code: 'mailbox-invalidated' },
      { code: 'mailbox-invalidated' },
    );
    await inbox.load();
    expect(ready(inbox.getSnapshot()).messages).toStrictEqual(cached);
    await inbox.load();
    gmail.deliver({ subject: 'Competing commit' });
    // Each commit rebases twice over a newer revision and the synchronization restarts twice, so
    // a conflict that never clears still ends as a failure.
    for (let attempt = 0; attempt < 9; attempt += 1) {
      gmail.failCommit('conflict');
    }
    await inbox.load();
    expect(inbox.getSnapshot()).toStrictEqual({ kind: 'failed' });

    expect(inspect(logged, { depth: 10 })).not.toMatch(/sealed-|alex@/u);
    expect(logged).toStrictEqual(
      expect.arrayContaining([
        'status 500',
        'code unavailable',
        'invalid at history',
        'code conflict',
        'code mailbox-invalidated',
      ]),
    );
  });

  it('replaces stale bounded entries with the actual Inbox after history expires', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail({ messages: 400 });
    const inbox = createInboxStore(gmail.native);
    await inbox.load();
    const stale = ready(inbox.getSnapshot()).messages;
    expect(stale).toHaveLength(200);
    gmail.expireHistory();
    for (const message of stale) {
      gmail.archive(message.id);
    }
    await inbox.load();
    const actual = ready(inbox.getSnapshot());
    expect(actual.sync).toBe('current');
    expect(actual.messages).toHaveLength(200);
    expect(actual.messages.map(({ id }) => id)).not.toStrictEqual(
      expect.arrayContaining(stale.map(({ id }) => id)),
    );
    expect(new Set(actual.messages.map(({ id }) => id)).size).toBe(200);
    // Removing a cached entry must admit an unchanged older Inbox entry.
    const larger = createSyntheticGmail({ messages: 201 });
    const bounded = createInboxStore(larger.native);
    await bounded.load();
    const [removed = ''] = ready(bounded.getSnapshot()).messages.map(
      ({ id }) => id,
    );
    expect(removed).not.toBe('');
    larger.remove(removed);
    await bounded.load();
    expect(ready(bounded.getSnapshot()).messages).toHaveLength(200);
    expect(
      ready(bounded.getSnapshot()).messages.map(({ id }) => id),
    ).not.toContain(removed);
  });

  it('preserves an unreadable persisted document without provider work or replacement writes', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail({ messages: 1 });
    const malformedDocument = JSON.stringify({
      version: 1,
      messages: 'private-mail',
    });
    const cache = await gmail.native.commitMailbox(
      { address: 'alex@example.invalid', generation: '0' },
      0,
      malformedDocument,
    );
    const inbox = createInboxStore(gmail.native);
    await inbox.load();
    expect(inbox.getSnapshot()).toStrictEqual({ kind: 'failed' });
    expect(gmail.requests).toHaveLength(0);
    await expect(gmail.native.openMailbox()).resolves.toStrictEqual(cache);
    expect(gmail.commits).toStrictEqual([malformedDocument]);
  });

  it('rejects a stale synchronization commit after same-address mailbox reselection', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail({ messages: 1 });
    const inbox = createInboxStore({
      ...gmail.native,
      commitMailbox: (mailbox, revision, document) => {
        gmail.reselect(mailbox.address);
        gmail.deliver({ subject: 'Replacement mailbox' });
        return gmail.native.commitMailbox(mailbox, revision, document);
      },
    });
    await inbox.load();
    // The Inbox keeps synchronizing its first mail for the next load.
    expect(ready(inbox.getSnapshot())).toMatchObject({
      messages: [],
      sync: 'syncing',
    });
    expect(gmail.commits).toHaveLength(0);
    await expect(gmail.native.openMailbox()).resolves.toMatchObject({
      revision: 0,
      document: null,
    });
    const replacement = createInboxStore(gmail.native);
    await replacement.load();
    expect(
      ready(replacement.getSnapshot()).messages.map(({ subject }) => subject),
    ).toStrictEqual(['Replacement mailbox']);
  });

  it('opens a cache-only mailbox without using unverified provider access', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail({ messages: 2 });
    const live = createInboxStore(gmail.native);
    await live.load();
    const { messages: cached, synchronizedAt } = ready(live.getSnapshot());
    gmail.requests.length = 0;
    const commits = [...gmail.commits];
    const snapshot = await gmail.native.openMailbox();
    const offline = createInboxStore({
      ...gmail.native,
      openMailbox: () =>
        Promise.resolve({ ...snapshot, availability: 'retry' }),
    });
    await offline.load();
    expect(offline.getSnapshot()).toStrictEqual({
      kind: 'ready',
      address: 'alex@example.invalid',
      messages: cached,
      sync: 'retry',
      // The last successful synchronization survives relaunch.
      synchronizedAt,
      labels: [],
      pending: 0,
      saving: 0,
      savingKinds: [],
      blocked: false,
      // Nothing can be saved before Gmail access verifies again.
      organize: false,
    });
    expect(gmail.requests).toHaveLength(0);
    expect(gmail.commits).toStrictEqual(commits);
  });

  it('clears saved mail when the mailbox changes between synchronization requests', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail({ messages: 1 });
    let reselect = () => undefined;
    const inbox = createInboxStore({
      ...gmail.native,
      gmailRequest: (path, query, mailbox) => {
        reselect();
        return gmail.native.gmailRequest(path, query, mailbox);
      },
    });
    await inbox.load();
    reselect = () => {
      gmail.reselect('new@example.invalid');
      gmail.deliver({ subject: 'New mailbox' });
      reselect = () => undefined;
    };
    const published: GmailInboxState[] = [];
    inbox.subscribe(() => {
      published.push(inbox.getSnapshot());
    });
    // The invalidated synchronization starts again for the selected mailbox only.
    await inbox.load();
    expect(inbox.getSnapshot()).toMatchObject({
      address: 'new@example.invalid',
      messages: [expect.objectContaining({ subject: 'New mailbox' })],
      sync: 'current',
    });
    expect(ready(inbox.getSnapshot()).messages).toHaveLength(1);
    expect(published).not.toContainEqual(
      expect.objectContaining({
        address: 'new@example.invalid',
        messages: expect.arrayContaining([
          expect.objectContaining({ subject: 'Synthetic message 0' }),
        ]),
      }),
    );
  });

  it('reconciles competing stores and never shows another mailbox cache', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail({ messages: 60 });
    const first = createInboxStore(gmail.native);
    const second = createInboxStore(gmail.native);
    await Promise.all([first.load(), second.load()]);
    gmail.deliver({ subject: 'After both' });
    await Promise.all([first.load(), second.load()]);
    for (const store of [first, second]) {
      const { messages } = ready(store.getSnapshot());
      expect(messages).toHaveLength(61);
      expect(new Set(messages.map(({ id }) => id)).size).toBe(61);
    }

    gmail.reselect('other@example.invalid');
    gmail.deliver({ subject: 'Only in the other mailbox' });
    await first.load();
    expect(ready(first.getSnapshot())).toMatchObject({
      address: 'other@example.invalid',
      messages: [{ subject: 'Only in the other mailbox' }],
      sync: 'current',
    });
  });
  /* oxlint-enable vitest/max-expects */
});

describe('pausing at a Gmail usage limit', () => {
  /* oxlint-disable vitest/max-expects -- Each journey follows one pause from limit to resumption. */
  const limitBody = (reason: string, message = 'Rate limit exceeded') =>
    JSON.stringify({ error: { errors: [{ reason }], message } });
  // A synchronized Inbox with one saved message, on a clock the test advances.
  const synchronized = async () => {
    vi.useFakeTimers({ shouldAdvanceTime: true });
    vi.setSystemTime(new Date('2026-11-20T13:00:00.000Z'));
    onTestFinished(() => {
      vi.useRealTimers();
    });
    const gmail = createSyntheticGmail();
    gmail.deliver({ subject: 'Saved before the limit' });
    const inbox = createInboxStore(gmail.native);
    await inbox.load();
    const cached = ready(inbox.getSnapshot()).messages;
    const [message] = cached;
    if (message === undefined) {
      throw new Error('Expected a saved message');
    }
    return { gmail, inbox, cached, message };
  };

  it('waits for a time Gmail named beyond the longest timer', async () => {
    expect.hasAssertions();
    const { gmail, inbox } = await synchronized();
    gmail.fail({
      status: 429,
      body: limitBody(
        'rateLimitExceeded',
        'Rate limit exceeded. Retry after 2027-01-20T13:00:00.000Z',
      ),
    });
    await inbox.load();
    const reached = gmail.requests.length;
    // Past the longest timer Gmail is still not asked; at its time the mailbox synchronizes.
    await vi.advanceTimersByTimeAsync(2 ** 31);
    expect(gmail.requests).toHaveLength(reached);
    await vi.advanceTimersByTimeAsync(61 * 24 * 3_600_000 - 2 ** 31);
    await vi.waitFor(() => {
      expect(ready(inbox.getSnapshot()).sync).toBe('current');
    });
  });

  it('ends a backoff after its wait even when the clock moves back', async () => {
    expect.hasAssertions();
    const { gmail, inbox } = await synchronized();
    gmail.fail({ status: 429 });
    await inbox.load();
    vi.setSystemTime(Date.now() - 3_600_000);
    await vi.advanceTimersByTimeAsync(60_000);
    await vi.waitFor(() => {
      expect(ready(inbox.getSnapshot()).sync).toBe('current');
    });
  });

  it('waits until the time Gmail named, keeping saved mail and changes, then synchronizes again', async () => {
    expect.hasAssertions();
    const { gmail, inbox, cached, message } = await synchronized();
    gmail.fail({
      status: 403,
      body: limitBody(
        'userRateLimitExceeded',
        'User-rate limit exceeded.  Retry after 2026-11-20T13:20:00.000Z',
      ),
    });
    await inbox.load();
    expect(ready(inbox.getSnapshot())).toMatchObject({
      messages: cached,
      sync: 'retry',
      limit: { until: '2026-11-20T13:20:00.000Z', times: 1 },
    });

    // Try Again, a pull or an activation before that time does not reach Gmail; a change made
    // meanwhile is saved on this device and waits.
    const reached = gmail.requests.length;
    await inbox.load();
    await inbox.organize(message, gmailAction.archive);
    expect(gmail.requests).toHaveLength(reached);
    expect(gmail.modifies).toHaveLength(0);
    expect(ready(inbox.getSnapshot())).toMatchObject({
      sync: 'retry',
      pending: 1,
      limit: { until: '2026-11-20T13:20:00.000Z', times: 1 },
    });

    // At Gmail's time the mailbox synchronizes by itself and sends the waiting change.
    await vi.advanceTimersByTimeAsync(20 * 60_000);
    await vi.waitFor(() => {
      expect(ready(inbox.getSnapshot()).sync).toBe('current');
    });
    expect(ready(inbox.getSnapshot())).not.toHaveProperty('limit');
    expect(ready(inbox.getSnapshot()).pending).toBe(0);
    expect(gmail.modifies).toHaveLength(1);
  });

  it("without Gmail's time, tries again with growing waits, counting today's limits", async () => {
    expect.hasAssertions();
    const { gmail, inbox, message } = await synchronized();
    gmail.fail({ status: 429 });
    await inbox.load();
    expect(ready(inbox.getSnapshot())).toMatchObject({
      sync: 'retry',
      limit: { times: 1 },
    });
    expect(ready(inbox.getSnapshot()).limit).not.toHaveProperty('until');

    // A change made meanwhile is saved and waits for the next attempt.
    const before = gmail.requests.length;
    await inbox.organize(message, gmailAction.archive);
    expect(gmail.requests).toHaveLength(before);
    expect(ready(inbox.getSnapshot()).pending).toBe(1);

    // Try Again makes one attempt.
    gmail.fail({ status: 403, body: limitBody('dailyLimitExceeded') });
    let reached = gmail.requests.length;
    await inbox.load();
    expect(gmail.requests.length).toBeGreaterThan(reached);
    expect(ready(inbox.getSnapshot()).limit).toStrictEqual({ times: 2 });

    // The second limit in a row waits two minutes, not one.
    gmail.fail({ status: 403, body: limitBody('rateLimitExceeded') });
    reached = gmail.requests.length;
    await vi.advanceTimersByTimeAsync(60_000);
    expect(gmail.requests).toHaveLength(reached);
    await vi.advanceTimersByTimeAsync(60_000);
    await vi.waitFor(() => {
      expect(ready(inbox.getSnapshot()).limit).toStrictEqual({ times: 3 });
    });

    // The next wait is four minutes; then Gmail answers and the pause ends.
    await vi.advanceTimersByTimeAsync(4 * 60_000);
    await vi.waitFor(() => {
      expect(ready(inbox.getSnapshot()).sync).toBe('current');
    });
    expect(ready(inbox.getSnapshot())).not.toHaveProperty('limit');

    // A new day counts afresh, and a completed synchronization starts the waits again at a minute.
    vi.setSystemTime(new Date('2026-11-21T09:00:00.000Z'));
    gmail.fail({ status: 429 });
    await inbox.load();
    expect(ready(inbox.getSnapshot()).limit).toStrictEqual({ times: 1 });
    reached = gmail.requests.length;
    await vi.advanceTimersByTimeAsync(60_000);
    await vi.waitFor(() => {
      expect(ready(inbox.getSnapshot()).sync).toBe('current');
    });
    expect(gmail.requests.length).toBeGreaterThan(reached);
  });

  it('treats a past or partial time as no time, and a 403 without a usage reason as refused', async () => {
    expect.hasAssertions();
    const { gmail, inbox } = await synchronized();
    gmail.fail({
      status: 429,
      body: limitBody(
        'rateLimitExceeded',
        'Retry after 2026-11-20T12:00:00.000Z',
      ),
    });
    await inbox.load();
    expect(ready(inbox.getSnapshot()).limit).toStrictEqual({ times: 1 });
    gmail.fail({
      status: 429,
      body: limitBody('rateLimitExceeded', 'Retry after 2050'),
    });
    await inbox.load();
    expect(ready(inbox.getSnapshot()).limit).toStrictEqual({ times: 2 });

    gmail.fail({ status: 403, body: '{"error":{"errors":[]}}' });
    await inbox.load();
    expect(ready(inbox.getSnapshot()).sync).toBe('authentication');
    expect(ready(inbox.getSnapshot())).not.toHaveProperty('limit');
  });

  it('ends the pause when Gmail refuses authorization or the Inbox closes', async () => {
    expect.hasAssertions();
    const { gmail, inbox } = await synchronized();
    gmail.fail({ status: 429 });
    await inbox.load();
    gmail.fail({ status: 401 });
    await inbox.load();
    expect(ready(inbox.getSnapshot()).sync).toBe('authentication');
    expect(ready(inbox.getSnapshot())).not.toHaveProperty('limit');
    // The cancelled wait never synchronizes by itself.
    const reached = gmail.requests.length;
    await vi.advanceTimersByTimeAsync(30 * 60_000);
    expect(gmail.requests).toHaveLength(reached);

    await inbox.load();
    gmail.fail({
      status: 429,
      body: limitBody(
        'rateLimitExceeded',
        'Retry after 2026-11-20T14:00:00.000Z',
      ),
    });
    await inbox.load();
    expect(ready(inbox.getSnapshot()).limit).toMatchObject({
      until: '2026-11-20T14:00:00.000Z',
    });
    inbox.forget();
    await inbox.load();
    expect(ready(inbox.getSnapshot())).toMatchObject({ sync: 'current' });
    expect(ready(inbox.getSnapshot())).not.toHaveProperty('limit');
  });
  /* oxlint-enable vitest/max-expects */
});
