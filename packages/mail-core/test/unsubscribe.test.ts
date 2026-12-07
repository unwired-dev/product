import assert from 'node:assert/strict';

import type { GmailInboxState } from '@private-email/mail-core/inbox-store';
import type { BodyDocument } from '@private-email/mail-core/message-body';
import type { RegistrationSnapshot } from '@private-email/mail-core/registration';
import type {
  NativeUnsubscribe,
  NativeUnsubscribeRequests,
} from '@private-email/mail-core/unsubscribe';

import { createImapInbox } from '@private-email/mail-core/imap-inbox';
import { createInboxStore } from '@private-email/mail-core/inbox-store';
import { createSyntheticGmail } from '@private-email/mail-core/testing/gmail-mailbox';
import { createSyntheticGraph } from '@private-email/mail-core/testing/graph-mailbox';
import { createSyntheticImap } from '@private-email/mail-core/testing/imap-mailbox';
import {
  createUnsubscribe,
  requestUnsubscribe,
  unsubscribeOf,
  unsubscribeOfferReturnsAfter,
} from '@private-email/mail-core/unsubscribe';
import * as Schema from 'effect/Schema';

import { present } from './draft-sync-fixture.ts';

const oneClick = {
  'List-Id': 'Alza.cz newsletter <newsletter.alza.example>',
  'List-Unsubscribe':
    '<mailto:leave@alza.example?subject=unsubscribe>, <https://alza.example/u/42>',
  'List-Unsubscribe-Post': 'List-Unsubscribe=One-Click',
};
const offer = {
  kind: 'one-click',
  list: 'Alza.cz newsletter',
  identity: 'newsletter.alza.example',
  url: 'https://alza.example/u/42',
};

const offerOf = (headers: NonNullable<BodyDocument['headers']>) =>
  unsubscribeOf({ headers });

describe('unsubscribe offers', () => {
  it('finds the one-click offer in a message opened from Gmail, Graph or IMAP', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail();
    const gmailId = gmail.deliver({ headers: oneClick });
    const gmailInbox = createInboxStore(gmail.native);

    const graph = createSyntheticGraph();
    const graphId = graph.deliver({
      headers: Object.entries(oneClick).map(([name, value]) => ({
        name,
        value,
      })),
    });
    const graphInbox = createInboxStore(graph.native, {
      provider: 'microsoft-graph',
    });

    const imap = createSyntheticImap();
    imap.deliver('INBOX', {
      subject: 'Deals',
      raw: [
        'From: Alza <news@alza.example>',
        ...Object.entries(oneClick).map(([name, value]) => `${name}: ${value}`),
        'Subject: Deals',
        'Content-Type: text/plain; charset=utf-8',
        '',
        'This week only.',
      ].join('\r\n'),
    });
    const imapInbox = createImapInbox(imap.native);
    await imapInbox.load();
    const imapState = imapInbox.getSnapshot();
    assert.equal(imapState.kind, 'ready');
    const [imapMessage] = imapState.messages;
    const imapId = present(imapMessage, 'the IMAP message').id;

    for (const [inbox, id] of [
      [gmailInbox, gmailId],
      [graphInbox, graphId],
      [imapInbox, imapId],
    ] as const) {
      await inbox.load();
      const close = inbox.retainMessage(id);
      await inbox.readMessage(id);
      expect(unsubscribeOf(inbox.responseSource(id))).toStrictEqual(offer);
      close();
    }
  });

  it('prefers one-click HTTPS, then mailto, and offers nothing else', () => {
    expect.hasAssertions();
    const listUnsubscribe = oneClick['List-Unsubscribe'];
    const mailto = {
      kind: 'mailto',
      list: 'Alza.cz newsletter',
      identity: 'newsletter.alza.example',
      address: 'leave@alza.example',
      subject: 'unsubscribe',
    };
    const base = { listId: oneClick['List-Id'], listUnsubscribe };
    const oneClickPost = { listUnsubscribePost: 'List-Unsubscribe=One-Click' };

    expect(offerOf({ ...base, ...oneClickPost })).toStrictEqual(offer);
    // Without the RFC 8058 header the HTTPS link is only a page, which is not offered.
    expect(offerOf(base)).toStrictEqual(mailto);
    expect(
      offerOf({ ...base, listUnsubscribePost: 'List-Unsubscribe=Yes' }),
    ).toStrictEqual(mailto);
    expect(
      offerOf({
        listId: base.listId,
        listUnsubscribe: '<https://alza.example/page>',
      }),
    ).toBeUndefined();
    for (const url of [
      'http://alza.example/u/42',
      'https://user:secret@alza.example/u/42',
      'https://alza.example@elsewhere.example/u/42',
      'https://alza.example:bad/u/42',
      'https://[bad-host/u/42',
      'https://alza.example:99999/u/42',
      'https://alza.example:0/u/42',
      'https://[2001:db8::1]/u/42',
      'ftp://alza.example/u/42',
    ]) {
      expect(
        offerOf({
          ...oneClickPost,
          listId: base.listId,
          listUnsubscribe: `<mailto:leave@alza.example?subject=unsubscribe>, <${url}>`,
        }),
      ).toStrictEqual(mailto);
    }
  });

  it('offers nothing without a bracketed List-Unsubscribe URI', () => {
    expect.hasAssertions();
    const listId = oneClick['List-Id'];
    const listUnsubscribePost = oneClick['List-Unsubscribe-Post'];

    expect(
      offerOf({
        listId,
        listUnsubscribePost,
        listUnsubscribe: 'https://alza.example/u/42',
      }),
    ).toBeUndefined();
    expect(offerOf({ listId, listUnsubscribePost })).toBeUndefined();
    // A URI inside a comment is explanation, not the unsubscribe command.
    expect(
      offerOf({
        listId,
        listUnsubscribePost,
        listUnsubscribe:
          '<mailto:leave@alza.example> (Help: <https://alza.example/help>)',
      }),
    ).toStrictEqual({
      kind: 'mailto',
      list: 'Alza.cz newsletter',
      identity: 'newsletter.alza.example',
      address: 'leave@alza.example',
    });
    // Parentheses inside a commented URI still open and close comments.
    expect(
      offerOf({
        listId,
        listUnsubscribePost,
        listUnsubscribe:
          '(help <https://alza.example/(details> here) <https://alza.example/faq>), <mailto:leave@alza.example>',
      }),
    ).toStrictEqual({
      kind: 'mailto',
      list: 'Alza.cz newsletter',
      identity: 'newsletter.alza.example',
      address: 'leave@alza.example',
    });
    expect(unsubscribeOf(undefined)).toBeUndefined();
  });

  it('reads one mailto address with only its subject and body', () => {
    expect.hasAssertions();
    const listId = 'Club <club.example>';

    expect(
      offerOf({
        listId,
        listUnsubscribe:
          '<mailto:leave%2Bme@club.example?%73ubject=Stop%20please&cc=boss@club.example&BODY=bye>',
      }),
    ).toStrictEqual({
      kind: 'mailto',
      list: 'Club',
      identity: 'club.example',
      address: 'leave+me@club.example',
      subject: 'Stop please',
      body: 'bye',
    });
    // Whitespace inside the brackets is ignored, as RFC 2369 asks.
    expect(
      offerOf({ listId, listUnsubscribe: '< mailto:leave@club.example >' }),
    ).toStrictEqual({
      kind: 'mailto',
      list: 'Club',
      identity: 'club.example',
      address: 'leave@club.example',
    });
    for (const listUnsubscribe of [
      '<mailto:a@club.example,b@club.example>',
      '<mailto:not-an-address>',
      '<mailto:leave@club.example?subject=%E0>',
      'mailto:leave@club.example',
    ]) {
      expect(offerOf({ listId, listUnsubscribe })).toBeUndefined();
    }
  });

  it('keeps every = after the first in a mailto subject and body', () => {
    expect.hasAssertions();

    expect(
      offerOf({
        listId: 'Club <club.example>',
        listUnsubscribe:
          '<mailto:leave@club.example?subject=a=b&body=token=dGVzdA==>',
      }),
    ).toStrictEqual({
      kind: 'mailto',
      list: 'Club',
      identity: 'club.example',
      address: 'leave@club.example',
      subject: 'a=b',
      body: 'token=dGVzdA==',
    });
  });

  it('identifies the list only by its List-Id identifier', () => {
    expect.hasAssertions();
    const listUnsubscribe = '<mailto:leave@club.example>';
    const identityOf = (headers: NonNullable<BodyDocument['headers']>) =>
      offerOf({ listUnsubscribe, from: 'team@club.example', ...headers })
        ?.identity;

    expect(identityOf({ listId: 'Club <Weekly.Club.Example>' })).toBe(
      'weekly.club.example',
    );
    expect(identityOf({ listId: 'Club <weekly.\r\n club.example>' })).toBe(
      'weekly.club.example',
    );
    // Lists that share a sender are told apart only by their List-Id.
    expect(identityOf({})).toBeUndefined();
    for (const listId of [
      'Club <https://club.example/u/42>',
      'Club <club>',
      'Club <week(note)ly.club.example>',
      'Club <weekly club.example>',
      'club.example',
    ]) {
      expect(identityOf({ listId })).toBeUndefined();
    }
  });

  it('names the list by its List-Id phrase, else by the sender', () => {
    expect.hasAssertions();
    const listUnsubscribe = '<mailto:leave@club.example>';
    const listOf = (headers: NonNullable<BodyDocument['headers']>) =>
      offerOf({ listUnsubscribe, ...headers })?.list;

    expect(
      listOf({ listId: String.raw`"Club \"Weekly\"" <club.example>` }),
    ).toBe('Club "Weekly"');
    expect(
      listOf({
        listId: '<club.example>',
        from: '"Club Team" <team@club.example>',
      }),
    ).toBe('Club Team');
    expect(listOf({ from: 'team@club.example (Club)' })).toBe(
      'team@club.example',
    );
    expect(listOf({})).toBeUndefined();
  });
});

describe('one-click unsubscribe requests', () => {
  it('reports the native outcome, and uncertain when the answer is unusable', async () => {
    expect.hasAssertions();
    const urls: string[] = [];
    const native = (answer: () => Promise<unknown>) => ({
      requestUnsubscribe: (url: string) => {
        urls.push(url);
        return answer();
      },
    });
    const send = (answer: () => Promise<unknown>) =>
      requestUnsubscribe(native(answer), {
        kind: 'one-click',
        list: 'Alza.cz newsletter',
        identity: 'newsletter.alza.example',
        url: 'https://alza.example/u/42',
      });

    for (const outcome of ['sent', 'failed', 'uncertain']) {
      await expect(send(async () => ({ outcome }))).resolves.toBe(outcome);
    }
    // The request may have arrived before the bridge failed, so neither counts as failed.
    await expect(
      send(async () => {
        throw Object.assign(new Error('https://alza.example/u/42'), {
          code: 'unavailable',
        });
      }),
    ).resolves.toBe('uncertain');
    await expect(send(async () => ({ outcome: 'accepted' }))).resolves.toBe(
      'uncertain',
    );
    // One request per call: nothing is retried.
    expect(urls).toStrictEqual(
      Array.from({ length: 5 }, () => 'https://alza.example/u/42'),
    );
  });
});

// 8 Nov 2026, as the approved Sent state dates the request.
const sentOn = Date.UTC(2026, 10, 8, 9);

// Native storage as the store sees it: one document for the signed-in account, replaced only from
// the revision read, and a one-click endpoint that answers `state.outcome`.
const storage = () => {
  const state: {
    account: string;
    outcome: string;
    revision: number;
    owner?: string;
    document?: string;
    // The next commit's rejection code, as when storage refuses a write.
    refuse?: string;
    // Runs while the request awaits its answer, as another sign-in would.
    pending?: () => void;
  } = { account: 'account-1', outcome: 'sent', revision: 0 };
  const native: NativeUnsubscribe & NativeUnsubscribeRequests = {
    requestUnsubscribe: async () => {
      state.pending?.();
      return { outcome: state.outcome };
    },
    openUnsubscribeRequests: async () => ({
      owner: state.account,
      revision: state.revision,
      document: state.owner === state.account ? state.document : null,
    }),
    commitUnsubscribeRequests: async (owner, expectedRevision, document) => {
      const code = state.refuse;
      if (code !== undefined) {
        throw Object.assign(new Error(code), { code });
      }
      Object.assign(state, { revision: expectedRevision + 1, owner, document });
      return { owner, revision: state.revision };
    },
  };
  const registration = {
    getSnapshot: () => ({
      snapshot: {
        kind: 'connected',
        productAccountId: state.account,
        signInProvider: 'google',
        mailboxes: '[]',
      } satisfies RegistrationSnapshot,
      busy: false,
      failed: false,
    }),
  };
  return {
    state,
    native,
    relaunch: () => createUnsubscribe(native, registration),
  };
};

describe('sent unsubscribe requests', () => {
  const oneClickOffer = {
    kind: 'one-click',
    list: 'Alza.cz',
    identity: 'newsletter.alza.example',
    url: 'https://alza.example/u/42',
  } as const;

  const sent = {
    profile: 'work',
    identity: 'newsletter.alza.example',
    list: 'Alza.cz',
    sentAt: sentOn,
  };
  const later = (days: number) => sentOn + days * 86_400_000;

  it('dates a sent request for its Profile only, without the URI', async () => {
    expect.hasAssertions();
    const { state, relaunch } = storage();
    await expect(
      relaunch().request('work', oneClickOffer, () => sentOn),
    ).resolves.toBe('sent');
    const unsubscribe = relaunch();

    await expect(
      unsubscribe.sentRequest('work', oneClickOffer, later(3)),
    ).resolves.toStrictEqual(sent);
    await expect(
      unsubscribe.sentRequest('home', oneClickOffer, later(3)),
    ).resolves.toBeUndefined();
    await expect(
      unsubscribe.sentRequest(
        'work',
        { ...oneClickOffer, identity: 'club.example' },
        later(3),
      ),
    ).resolves.toBeUndefined();
    // The record names the list, never how to leave it.
    expect(state.document).toBe(JSON.stringify({ requests: [sent] }));
  });

  it('offers Unsubscribe again after 14 days, and dates a new request', async () => {
    expect.hasAssertions();
    const { state, relaunch } = storage();
    const unsubscribe = relaunch();
    await unsubscribe.request('work', oneClickOffer, () => sentOn);

    await expect(
      unsubscribe.sentRequest(
        'work',
        oneClickOffer,
        sentOn + unsubscribeOfferReturnsAfter,
      ),
    ).resolves.toStrictEqual(sent);
    await expect(
      unsubscribe.sentRequest('work', oneClickOffer, later(15)),
    ).resolves.toBeUndefined();
    // Sending again replaces the Profile's earlier request for the list.
    await unsubscribe.request('work', oneClickOffer, () => later(15));
    await expect(
      unsubscribe.sentRequest('work', oneClickOffer, later(16)),
    ).resolves.toStrictEqual({ ...sent, sentAt: later(15) });
    expect(state.document).toBe(
      JSON.stringify({ requests: [{ ...sent, sentAt: later(15) }] }),
    );
  });

  it('records nothing for an offer without a List-Id, or after another sign-in', async () => {
    expect.hasAssertions();
    const { state, relaunch } = storage();
    const unsubscribe = relaunch();
    const { identity: _, ...withoutIdentity } = oneClickOffer;
    await expect(
      unsubscribe.request('work', withoutIdentity, () => sentOn),
    ).resolves.toBe('sent');
    await expect(
      unsubscribe.sentRequest('work', withoutIdentity, sentOn),
    ).resolves.toBeUndefined();

    // The answer arrives after another Product Account signed in: neither account records it.
    state.pending = () => {
      state.account = 'account-2';
    };
    await expect(
      unsubscribe.request('work', oneClickOffer, () => sentOn),
    ).resolves.toBe('sent');
    expect(state.document).toBeUndefined();
  });

  it('records nothing that could show a false Sent state', async () => {
    expect.hasAssertions();
    const { state, relaunch } = storage();
    const unsubscribe = relaunch();
    for (const outcome of ['failed', 'uncertain']) {
      state.outcome = outcome;
      await expect(
        unsubscribe.request('work', oneClickOffer, () => sentOn),
      ).resolves.toBe(outcome);
    }
    expect(state.document).toBeUndefined();

    // A write storage refuses leaves the outcome as it was and records nothing.
    state.outcome = 'sent';
    state.refuse = 'locked';
    await expect(
      unsubscribe.request('work', oneClickOffer, () => sentOn),
    ).resolves.toBe('sent');
    await expect(
      unsubscribe.sentRequest('work', oneClickOffer, sentOn),
    ).resolves.toBeUndefined();

    // A record storage cannot read, or another account's, reads as not sent.
    state.refuse = undefined;
    await unsubscribe.request('work', oneClickOffer, () => sentOn);
    state.document = '{"requests":[{"profile":"work"}]}';
    await expect(
      unsubscribe.sentRequest('work', oneClickOffer, sentOn),
    ).resolves.toBeUndefined();
    await unsubscribe.request('work', oneClickOffer, () => sentOn);
    state.account = 'account-2';
    await expect(
      unsubscribe.sentRequest('work', oneClickOffer, sentOn),
    ).resolves.toBeUndefined();
  });
});

const ready = (state: GmailInboxState) => {
  assert.equal(state.kind, 'ready');
  return state;
};

describe("a list's messages in the Inbox", () => {
  const day = 86_400_000;
  const now = Date.now();
  const listId = (identity: string) => ({ 'List-Id': `Shop <${identity}>` });

  it('counts the Gmail Inbox messages each list sent in the last 30 days', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail();
    const from = 'Shop <news@shop.example>';
    gmail.deliver({
      from,
      at: now - day,
      headers: listId('deals.shop.example'),
    });
    gmail.deliver({
      from,
      at: now - 29 * day,
      headers: listId('Deals . Shop.Example'),
    });
    gmail.deliver({
      from,
      at: now - 31 * day,
      headers: listId('deals.shop.example'),
    });
    // A receipt dated after `now` is outside the period too.
    gmail.deliver({
      from,
      at: now + day,
      headers: listId('deals.shop.example'),
    });
    // Another list from the same address is counted apart.
    gmail.deliver({
      from,
      at: now - 2 * day,
      headers: listId('news.shop.example'),
    });
    gmail.deliver({ at: now - day });
    const inbox = createInboxStore(gmail.native);
    await inbox.load();

    expect(inbox.listCount('deals.shop.example', now)).toBe(2);
    expect(inbox.listCount('news.shop.example', now)).toBe(1);
    expect(inbox.listCount('other.example', now)).toBe(0);
  });

  it('counts nothing when the listing does not cover the 30 days', async () => {
    expect.hasAssertions();
    // The Inbox keeps its 200 newest messages; more in the period leave its start unlisted.
    const full = createSyntheticGmail();
    for (let index = 0; index < 201; index += 1) {
      full.deliver({
        at: now - day - index * 60_000,
        headers: listId('a.example'),
      });
    }
    const fullInbox = createInboxStore(full.native);
    await fullInbox.load();
    expect(fullInbox.listCount('a.example', now)).toBeUndefined();

    // Rows saved before List-Id was kept don't know their list.
    const gmail = createSyntheticGmail();
    gmail.deliver({ at: now - day, headers: listId('a.example') });
    const earlier = createInboxStore(gmail.native);
    await earlier.load();
    expect(earlier.listCount('a.example', now)).toBe(1);
    // The saved document keeps its other keys, such as its version and checkpoint.
    const saved = Schema.decodeSync(
      Schema.fromJsonString(
        Schema.StructWithRest(
          Schema.Struct({
            messages: Schema.Array(
              Schema.Record(Schema.String, Schema.Unknown),
            ),
          }),
          [Schema.Record(Schema.String, Schema.Unknown)],
        ),
      ),
    )(String(gmail.commits.at(-1)));
    await gmail.native.commitMailbox(
      { address: 'alex@example.invalid', generation: '0' },
      gmail.commits.length,
      JSON.stringify({
        ...saved,
        messages: saved.messages.map(({ list: _list, ...row }) => row),
      }),
    );
    const upgraded = createInboxStore(gmail.native);
    await upgraded.load();
    expect(upgraded.listCount('a.example', now)).toBeUndefined();
  });

  const graphListId = (identity: string) => [
    { name: 'Received', value: 'from mx.shop.example' },
    { name: 'list-id', value: `Shop <${identity}>` },
  ];

  const microsoft = (graph: ReturnType<typeof createSyntheticGraph>) =>
    createInboxStore(graph.native, { provider: 'microsoft-graph' });

  it('counts the Microsoft Inbox messages each list sent in the last 30 days', async () => {
    expect.hasAssertions();
    const graph = createSyntheticGraph();
    const from = { name: 'Shop', address: 'news@shop.example' };
    graph.deliver({
      from,
      at: now - day,
      headers: graphListId('deals.shop.example'),
    });
    graph.deliver({
      from,
      at: now - 29 * day,
      headers: graphListId('Deals . Shop.Example'),
    });
    graph.deliver({
      from,
      at: now - 31 * day,
      headers: graphListId('deals.shop.example'),
    });
    // Another list from the same address is counted apart.
    graph.deliver({
      from,
      at: now - 2 * day,
      headers: graphListId('news.shop.example'),
    });
    graph.deliver({ at: now - day });
    // Mail in another folder is not in this Inbox.
    graph.deliver({
      from,
      at: now - day,
      folder: 'archive',
      headers: graphListId('deals.shop.example'),
    });
    const inbox = microsoft(graph);
    await inbox.load();

    expect(inbox.listCount('deals.shop.example', now)).toBe(2);
    expect(inbox.listCount('news.shop.example', now)).toBe(1);
    expect(inbox.listCount('other.example', now)).toBe(0);

    // A later arrival, read for its delta change, keeps its list too.
    graph.deliver({
      from,
      at: now - 3 * day,
      headers: graphListId('deals.shop.example'),
    });
    await inbox.load();
    expect(inbox.listCount('deals.shop.example', now)).toBe(3);
  });

  it('asks Graph for headers only in the Inbox listing and its changes', async () => {
    expect.hasAssertions();
    const graph = createSyntheticGraph();
    graph.deliver({ at: now - day, headers: graphListId('a.example') });
    const inbox = microsoft(graph);
    await inbox.load();
    graph.deliver({ at: now - day, headers: graphListId('a.example') });
    await inbox.load();
    graph.deliver({
      at: now - day,
      folder: 'archive',
      headers: graphListId('a.example'),
    });
    await inbox.openView('ARCHIVE');
    const listings = graph.requests.filter(({ pathname }) =>
      pathname.startsWith('/v1.0/me/mailFolders/'),
    );
    const folders = (asking: boolean) =>
      new Set(
        listings
          .filter(
            ({ searchParams }) =>
              String(searchParams.get('$select')).includes(
                'internetMessageHeaders',
              ) === asking,
          )
          .map(({ pathname }) => pathname.split('/')[4]),
      );
    expect(folders(true)).toStrictEqual(new Set(['inbox']));
    expect(folders(false)).toContain('archive');
  });

  it('counts nothing when the Microsoft cache does not reach back over the 30 days', async () => {
    expect.hasAssertions();
    // The Inbox keeps its 200 newest messages; more in the period leave its start unlisted.
    const graph = createSyntheticGraph();
    for (let index = 0; index < 201; index += 1) {
      graph.deliver({
        at: now - day - index * 60_000,
        headers: graphListId('a.example'),
      });
    }
    const inbox = microsoft(graph);
    await inbox.load();
    expect(inbox.listCount('a.example', now)).toBeUndefined();

    // Mail moved in from before the period doesn't make the cache reach back past it: the Inbox
    // is listed again, so the recent message the cache had dropped returns in its place.
    const older = graph.deliver({
      at: now - 60 * day,
      folder: 'archive',
      headers: graphListId('a.example'),
    });
    const [newest] = ready(inbox.getSnapshot()).messages;
    assert.ok(newest);
    graph.remove(newest.id);
    graph.move(older, 'inbox');
    await inbox.load();
    const moved = ready(inbox.getSnapshot());
    expect(moved.sync).toBe('current');
    expect(moved.messages.map(({ id }) => id)).not.toContain(older);
    expect(inbox.listCount('a.example', now)).toBeUndefined();
  });

  it('counts nothing for Microsoft mail listed without its headers', async () => {
    expect.hasAssertions();
    const graph = createSyntheticGraph();
    graph.deliver({ at: now - day, headers: graphListId('a.example') });
    const request = graph.native.graphRequest;
    graph.native.graphRequest = async (url, scope) => {
      const answer = await request(url, scope);
      return {
        ...answer,
        body: answer.body.replaceAll(
          /"internetMessageHeaders":\[[^\]]*\]/gu,
          '"internetMessageHeaders":null',
        ),
      };
    };
    const inbox = microsoft(graph);
    await inbox.load();
    expect(ready(inbox.getSnapshot())).toMatchObject({
      sync: 'current',
      messages: [{ subject: 'A note' }],
    });
    expect(inbox.listCount('a.example', now)).toBeUndefined();
  });

  it('counts nothing for saved Microsoft rows without their list or awaiting a refill', async () => {
    expect.hasAssertions();
    const graph = createSyntheticGraph();
    graph.deliver({ at: now - day, headers: graphListId('a.example') });
    const earlier = microsoft(graph);
    await earlier.load();
    expect(earlier.listCount('a.example', now)).toBe(1);
    const saved = Schema.decodeSync(
      Schema.fromJsonString(
        Schema.StructWithRest(
          Schema.Struct({
            messages: Schema.Array(
              Schema.Record(Schema.String, Schema.Unknown),
            ),
            checkpoint: Schema.Record(Schema.String, Schema.Unknown),
          }),
          [Schema.Record(Schema.String, Schema.Unknown)],
        ),
      ),
    )(String(graph.commits.at(-1)));
    const mailbox = { address: 'casey@example.invalid', generation: '0' };

    // Rows saved before List-Id was kept don't know their list.
    await graph.native.commitMailbox(
      mailbox,
      graph.commits.length,
      JSON.stringify({
        ...saved,
        messages: saved.messages.map(({ list: _list, ...row }) => row),
      }),
    );
    const upgraded = microsoft(graph);
    await upgraded.load();
    expect(upgraded.listCount('a.example', now)).toBeUndefined();

    // A cache an action shortened awaits its refill, so older recent mail may be missing from it,
    // even when the cache reaches back past the period.
    const [recent] = saved.messages;
    await graph.native.commitMailbox(
      mailbox,
      graph.commits.length,
      JSON.stringify({
        ...saved,
        messages: [
          ...saved.messages,
          {
            ...recent,
            id: 'older',
            receivedAt: new Date(now - 60 * day).toISOString(),
          },
        ],
        checkpoint: {
          ...saved.checkpoint,
          refillUntil: '2026-01-01T00:00:00Z',
        },
      }),
    );
    const refilling = microsoft(graph);
    await refilling.load();
    expect(refilling.listCount('a.example', now)).toBeUndefined();
  });

  it('counts nothing for a Microsoft Inbox cached before listings kept lists until it is listed again', async () => {
    expect.hasAssertions();
    const graph = createSyntheticGraph();
    graph.deliver({ at: now - day, headers: graphListId('a.example') });
    graph.deliver({ at: now - 2 * day, headers: graphListId('a.example') });
    const earlier = microsoft(graph);
    await earlier.load();
    const saved = Schema.decodeSync(
      Schema.fromJsonString(
        Schema.StructWithRest(
          Schema.Struct({
            messages: Schema.Array(
              Schema.Record(Schema.String, Schema.Unknown),
            ),
            checkpoint: Schema.Record(Schema.String, Schema.Unknown),
          }),
          [Schema.Record(Schema.String, Schema.Unknown)],
        ),
      ),
    )(String(graph.commits.at(-1)));
    // An older refill rule could keep mail moved in from before the period and skip a recent row.
    const [missing, kept] = saved.messages;
    const { lists: _lists, ...checkpoint } = saved.checkpoint;
    await graph.native.commitMailbox(
      { address: 'casey@example.invalid', generation: '0' },
      graph.commits.length,
      JSON.stringify({
        ...saved,
        messages: [
          kept,
          {
            ...kept,
            id: 'older',
            receivedAt: new Date(now - 60 * day).toISOString(),
          },
        ],
        checkpoint,
      }),
    );
    // Delta reads keep counting off, however many rows they give a list.
    const upgraded = microsoft(graph);
    graph.deliver({ at: now - day, headers: graphListId('a.example') });
    await upgraded.load();
    expect(upgraded.listCount('a.example', now)).toBeUndefined();

    // The next full listing replaces the cache, including the row it lacked.
    graph.expireDelta();
    graph.deliver({ at: now - day, headers: graphListId('a.example') });
    await upgraded.load();
    expect(
      ready(upgraded.getSnapshot()).messages.map(({ id }) => id),
    ).toContain(missing?.id);
    expect(upgraded.listCount('a.example', now)).toBe(4);
  });

  it('counts nothing after a failed Inbox synchronization', async () => {
    expect.hasAssertions();
    const failing = createSyntheticGmail();
    failing.deliver({ at: now - day, headers: listId('a.example') });
    const failingInbox = createInboxStore(failing.native);
    await failingInbox.load();
    expect(failingInbox.listCount('a.example', now)).toBe(1);
    failing.deliver({ at: now - day, headers: listId('a.example') });
    // A failed synchronization may have missed newer mail from the list.
    failing.fail({ status: 500 });
    await failingInbox.load();
    expect(failingInbox.listCount('a.example', now)).toBeUndefined();

    // Nor while the next synchronization is under way.
    const request = failing.native.gmailRequest;
    const requesting = Promise.withResolvers<undefined>();
    const answer = Promise.withResolvers<undefined>();
    failing.native.gmailRequest = async (path, query, scope) => {
      requesting.resolve(undefined);
      await answer.promise;
      return request(path, query, scope);
    };
    const retrying = failingInbox.load();
    await requesting.promise;
    expect(failingInbox.listCount('a.example', now)).toBeUndefined();
    answer.resolve(undefined);
    await retrying;
    expect(failingInbox.listCount('a.example', now)).toBe(2);
  });
  // An IMAP list message, received `at`, with the List-Id of `identity`.
  const listRaw = (identity: string) =>
    [
      'From: Shop <news@shop.example>',
      `List-Id: Shop <${identity}>`,
      'Subject: Deals',
      'Content-Type: text/plain; charset=utf-8',
      '',
      'This week only.',
    ].join('\r\n');
  const deliverList = (
    imap: ReturnType<typeof createSyntheticImap>,
    identity: string,
    at: number,
  ) =>
    imap.deliver('INBOX', {
      subject: 'Deals',
      raw: listRaw(identity),
      received: at,
    });

  // Rewrites the rows each saved IMAP folder cache holds, keeping the document's other keys.
  const reviseSavedRows = (
    imap: ReturnType<typeof createSyntheticImap>,
    revise: (
      rows: ReadonlyArray<Record<string, unknown>>,
    ) => ReadonlyArray<Record<string, unknown>>,
  ) => {
    const saved = Schema.decodeSync(
      Schema.fromJsonString(
        Schema.StructWithRest(
          Schema.Struct({
            mailboxes: Schema.Array(
              Schema.Struct({
                name: Schema.String,
                cache: Schema.StructWithRest(
                  Schema.Struct({
                    messages: Schema.Array(
                      Schema.Record(Schema.String, Schema.Unknown),
                    ),
                  }),
                  [Schema.Record(Schema.String, Schema.Unknown)],
                ),
              }),
            ),
          }),
          [Schema.Record(Schema.String, Schema.Unknown)],
        ),
      ),
    )(String(imap.cache.document));
    imap.cache.document = JSON.stringify({
      ...saved,
      mailboxes: saved.mailboxes.map(({ name, cache }) => ({
        name,
        cache: { ...cache, messages: revise(cache.messages) },
      })),
    });
  };

  it('counts the IMAP Inbox messages each list sent in the last 30 days', async () => {
    expect.hasAssertions();
    // The cache holds the whole Inbox.
    const imap = createSyntheticImap();
    imap.deliver('INBOX', { subject: 'Old' });
    deliverList(imap, 'deals.shop.example', now - day);
    deliverList(imap, 'Deals . Shop.Example', now - 29 * day);
    deliverList(imap, 'deals.shop.example', now - 31 * day);
    deliverList(imap, 'deals.shop.example', now + day);
    // Another list from the same address is counted apart.
    deliverList(imap, 'news.shop.example', now - 2 * day);
    imap.deliver('INBOX', { subject: 'Hello', received: now - day });
    const inbox = createImapInbox(imap.native);
    await inbox.load();

    expect(inbox.listCount('deals.shop.example', now)).toBe(2);
    expect(inbox.listCount('news.shop.example', now)).toBe(1);
    expect(inbox.listCount('other.example', now)).toBe(0);
  });

  it('counts nothing when the IMAP cache does not cover the 30 days', async () => {
    expect.hasAssertions();
    // The newest UIDs of a larger Inbox: an old message moved in, now its lowest cached UID, does
    // not show that the recent mail below it is cached.
    const recent = createSyntheticImap();
    deliverList(recent, 'a.example', now - day);
    recent.deliver('INBOX', { subject: 'Old' });
    for (let index = 0; index < 199; index += 1) {
      deliverList(recent, 'a.example', now - day);
    }
    const recentInbox = createImapInbox(recent.native);
    await recentInbox.load();
    expect(recentInbox.listCount('a.example', now)).toBeUndefined();

    // Mail arriving after the examination doesn't stand in for older mail the cache lacks.
    const racing = createSyntheticImap();
    deliverList(racing, 'a.example', now - 2 * day);
    const uids = Array.from({ length: 200 }, () =>
      racing.deliver('INBOX', { subject: 'Hello', received: now - day }),
    );
    const racingInbox = createImapInbox(racing.native);
    await racingInbox.load();
    for (const uid of uids.slice(0, 2)) {
      racing.expunge('INBOX', uid);
    }
    racing.deliver('INBOX', { subject: 'Hello', received: now - day });
    const examineRacing = racing.native.imapExamine;
    vi.spyOn(racing.native, 'imapExamine').mockImplementationOnce(
      async (...request) => {
        const selection = await examineRacing(...request);
        racing.deliver('INBOX', { subject: 'Hello', received: now - day });
        return selection;
      },
    );
    await racingInbox.load();
    expect(racingInbox.listCount('a.example', now)).toBeUndefined();

    // A read that left out the header fields doesn't know the list.
    const unread = createSyntheticImap();
    unread.deliver('INBOX', { subject: 'Old' });
    deliverList(unread, 'a.example', now - day);
    const envelopes = unread.native.imapEnvelopes;
    vi.spyOn(unread.native, 'imapEnvelopes').mockImplementation(
      async (...request) => {
        const reply = Schema.decodeUnknownSync(
          Schema.Struct({
            messages: Schema.Array(
              Schema.Record(Schema.String, Schema.Unknown),
            ),
          }),
        )(await envelopes(...request));
        return {
          messages: reply.messages.map(
            ({ listIds: _listIds, ...message }) => message,
          ),
        };
      },
    );
    const unreadInbox = createImapInbox(unread.native);
    await unreadInbox.load();
    expect(unreadInbox.listCount('a.example', now)).toBeUndefined();

    // Rows saved before List-Id was kept don't know their list.
    const imap = createSyntheticImap();
    imap.deliver('INBOX', { subject: 'Old' });
    deliverList(imap, 'a.example', now - day);
    const earlier = createImapInbox(imap.native);
    await earlier.load();
    expect(earlier.listCount('a.example', now)).toBe(1);
    reviseSavedRows(imap, (rows) => rows.map(({ list: _list, ...row }) => row));
    const upgraded = createImapInbox(imap.native);
    await upgraded.load();
    expect(upgraded.listCount('a.example', now)).toBeUndefined();
  });

  it('counts nothing while a message moves back to the IMAP Inbox', async () => {
    expect.hasAssertions();
    const imap = createSyntheticImap();
    imap.addFolder('Archive', ['archive']);
    imap.deliver('INBOX', { subject: 'Old' });
    deliverList(imap, 'a.example', now - day);
    deliverList(imap, 'a.example', now - 2 * day);
    const inbox = createImapInbox(imap.native);
    await inbox.load();
    const state = inbox.getSnapshot();
    assert.ok(state.kind === 'ready');
    const message = state.messages.find(({ subject }) => subject === 'Deals');
    assert.ok(message);
    await inbox.organize(message, { kind: 'archive', destination: 'Archive' });
    expect(inbox.listCount('a.example', now)).toBe(1);

    // Undo moves it back; the Inbox counts it once read again.
    const examine = imap.native.imapExamine;
    const examining = Promise.withResolvers<undefined>();
    const answer = Promise.withResolvers<undefined>();
    vi.spyOn(imap.native, 'imapExamine').mockImplementationOnce(
      async (...request) => {
        examining.resolve(undefined);
        await answer.promise;
        return examine(...request);
      },
    );
    const undoing = inbox.undo();
    await examining.promise;
    expect(inbox.listCount('a.example', now)).toBeUndefined();
    answer.resolve(undefined);
    await undoing;
    expect(inbox.listCount('a.example', now)).toBe(2);

    // So does Move to Inbox, once the server has moved it.
    deliverList(imap, 'a.example', now - day);
    imap.deliver('Archive', {
      subject: 'Deals',
      raw: listRaw('a.example'),
      received: now - day,
    });
    await inbox.openFolder('Archive');
    const archived = inbox.folder('Archive');
    assert.ok(archived.kind === 'ready');
    const filed = archived.messages.find(({ subject }) => subject === 'Deals');
    assert.ok(filed);
    // Every count the Inbox shows meanwhile, from the saved move to the Inbox read.
    const counts = new Set<number | undefined>();
    const unsubscribe = inbox.subscribe(() =>
      counts.add(inbox.listCount('a.example', now)),
    );
    await inbox.organize(filed, { kind: 'move', destination: 'INBOX' });
    unsubscribe();
    expect(counts).toStrictEqual(new Set([undefined, 4]));
    expect(inbox.listCount('a.example', now)).toBe(4);
  });

  it('counts nothing after a move copied into the IMAP Inbox keeps its source', async () => {
    expect.hasAssertions();
    const imap = createSyntheticImap();
    imap.addFolder('Archive', ['archive']);
    imap.server.copyOnly = true;
    imap.deliver('INBOX', { subject: 'Old' });
    deliverList(imap, 'a.example', now - day);
    imap.deliver('Archive', {
      subject: 'Filed',
      raw: listRaw('a.example'),
      received: now - day,
    });
    const inbox = createImapInbox(imap.native);
    await inbox.load();
    await inbox.openFolder('Archive');
    const archived = inbox.folder('Archive');
    assert.ok(archived.kind === 'ready');
    const filed = archived.messages.find(({ subject }) => subject === 'Filed');
    assert.ok(filed);
    // The server copies the message into the Inbox but refuses to delete the source.
    vi.spyOn(imap.native, 'imapExpunge').mockRejectedValueOnce(
      Object.assign(new Error('Synthetic rejected'), { code: 'imap-rejected' }),
    );
    await inbox.organize(filed, { kind: 'move', destination: 'INBOX' });
    expect(inbox.listCount('a.example', now)).toBeUndefined();
    await inbox.load();
    expect(inbox.listCount('a.example', now)).toBe(2);
  });

  it('counts nothing when the IMAP server reports a message twice', async () => {
    expect.hasAssertions();
    // A message reported twice doesn't stand in for one the server left out.
    const repeated = createSyntheticImap();
    repeated.deliver('INBOX', { subject: 'Old' });
    deliverList(repeated, 'a.example', now - day);
    const listed = repeated.native.imapEnvelopes;
    vi.spyOn(repeated.native, 'imapEnvelopes').mockImplementation(
      async (...request) => {
        const reply = Schema.decodeUnknownSync(
          Schema.Struct({
            messages: Schema.Array(
              Schema.Record(Schema.String, Schema.Unknown),
            ),
          }),
        )(await listed(...request));
        const old = reply.messages.filter(({ subject }) => subject === 'Old');
        return { messages: [...old, ...old] };
      },
    );
    const repeatedInbox = createImapInbox(repeated.native);
    await repeatedInbox.load();
    expect(repeatedInbox.listCount('a.example', now)).toBeUndefined();

    // Nor does a row an earlier version saved twice.
    const imap = createSyntheticImap();
    imap.deliver('INBOX', { subject: 'Old' });
    const dropped = deliverList(imap, 'a.example', now - 2 * day);
    deliverList(imap, 'a.example', now - day);
    const earlier = createImapInbox(imap.native);
    await earlier.load();
    expect(earlier.listCount('a.example', now)).toBe(2);
    reviseSavedRows(imap, (rows) => {
      const old = rows.find(({ subject }) => subject === 'Old');
      assert.ok(old);
      return [...rows.filter(({ uid }) => uid !== dropped), old];
    });
    const upgraded = createImapInbox(imap.native);
    await upgraded.load();
    expect(upgraded.listCount('a.example', now)).toBeUndefined();
  });

  it('counts nothing after a failed IMAP synchronization', async () => {
    expect.hasAssertions();
    const imap = createSyntheticImap();
    imap.deliver('INBOX', { subject: 'Old' });
    deliverList(imap, 'a.example', now - day);
    const inbox = createImapInbox(imap.native);
    await inbox.load();
    expect(inbox.listCount('a.example', now)).toBe(1);
    deliverList(imap, 'a.example', now - day);
    // A failed synchronization may have missed newer mail from the list.
    imap.server.failure = 'offline';
    await inbox.load();
    expect(inbox.listCount('a.example', now)).toBeUndefined();

    // Nor while the next synchronization is under way.
    imap.server.failure = undefined;
    const examine = imap.native.imapExamine;
    const examining = Promise.withResolvers<undefined>();
    const answer = Promise.withResolvers<undefined>();
    vi.spyOn(imap.native, 'imapExamine').mockImplementationOnce(
      async (...request) => {
        examining.resolve(undefined);
        await answer.promise;
        return examine(...request);
      },
    );
    const retrying = inbox.load();
    await examining.promise;
    expect(inbox.listCount('a.example', now)).toBeUndefined();
    answer.resolve(undefined);
    await retrying;
    expect(inbox.listCount('a.example', now)).toBe(2);
  });
});
