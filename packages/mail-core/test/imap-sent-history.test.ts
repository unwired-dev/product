import type { ImapInboxState } from '@private-email/mail-core/imap-inbox';

import { createImapInbox } from '@private-email/mail-core/imap-inbox';
import { createSyntheticImap } from '@private-email/mail-core/testing/imap-mailbox';

type Imap = ReturnType<typeof createSyntheticImap>;
type Native = Imap['native'];
type Inbox = ReturnType<typeof createImapInbox>;

const day = (index: number) => Date.UTC(2020, 8, index);
const sentOn = (index: number) => new Date(day(index)).toISOString();
const maya = 'maya@example.invalid';
const ben = 'ben@example.invalid';
const me = 'me@example.invalid';
const alias = 'alias@example.invalid';
const none = { kind: 'read' };
const failed = { kind: 'failed' };
const found = (from: string, sentAt: string) => ({
  kind: 'read',
  latest: { from, sentAt },
});

const createServer = (sentRoles = ['sent']) => {
  const imap = createSyntheticImap();
  imap.addFolder('Sent', sentRoles);
  imap.addFolder('Archive', ['archive']);
  return imap;
};
// A message in Sent, by `me` to Maya unless told otherwise.
const filed = (
  imap: Imap,
  at: number,
  message: Readonly<Partial<Parameters<Imap['deliver']>[1]>> = {},
) =>
  imap.deliver('Sent', {
    subject: 'Sent',
    address: me,
    recipients: [maya],
    received: at,
    ...message,
  });
const createInbox = (native: Native) => {
  const inbox = createImapInbox(native);
  onTestFinished(() => inbox.forget());
  return inbox;
};
const ready = (state: ImapInboxState) => {
  if (state.kind !== 'ready') {
    throw new Error(`Expected a ready IMAP Inbox, received ${state.kind}`);
  }
  return state;
};
const opened = async (native: Native, ...folders: readonly string[]) => {
  const inbox = createInbox(native);
  await inbox.load();
  for (const folder of folders) {
    await inbox.openFolder(folder);
  }
  return inbox;
};
// Opened, with every folder's history downloaded.
const synchronized = async (native: Native, ...folders: readonly string[]) => {
  const inbox = await opened(native, ...folders);
  await vi.waitFor(() => {
    expect(ready(inbox.getSnapshot()).history?.complete).toBe(true);
  });
  return inbox;
};
// An Inbox that opens from what is saved, with the server out of reach.
const offline = async (imap: Imap, native: Native = imap.native) => {
  imap.server.failure = 'offline';
  return opened(native);
};
const listed = (inbox: Inbox, folder: string) => {
  const view = inbox.folder(folder);
  if (view.kind !== 'ready') {
    throw new Error(`Expected a ready folder, received ${view.kind}`);
  }
  return view.messages;
};
// Moves Sent's message with this UID to Archive.
const archived = async (inbox: Inbox, uid: number) => {
  const message = listed(inbox, 'Sent').find((item) => item.uid === uid);
  if (message === undefined) {
    throw new Error('Expected a Sent message');
  }
  await inbox.organize(message, { kind: 'move', destination: 'Archive' });
};
const quiet = () => {
  const logged = vi.spyOn(console, 'error').mockReturnValue(undefined);
  onTestFinished(() => {
    logged.mockRestore();
  });
  return logged;
};
// What the device saved, as it was stored before rows kept `field`.
const without = (text: string, field: RegExp) => text.replaceAll(field, '');
const recipients = /,"recipients":\[[^\]]*\]/gu;
const sentAt = /,"sentAt":"[^"]*"/gu;
const ageCache = (imap: Imap, ...fields: readonly RegExp[]) => {
  for (const field of fields) {
    imap.cache.document = without(String(imap.cache.document), field);
  }
};
const ageSegments = (imap: Imap, ...fields: readonly RegExp[]) => {
  for (const [name, text] of imap.segments) {
    imap.segments.set(
      name,
      fields.reduce((segment, field) => without(segment, field), text),
    );
  }
};
// Takes Sent out of the saved cached folders, as opening many others does.
const evictSent = (imap: Imap) => {
  imap.cache.document = String(imap.cache.document).replace(
    '"name":"Sent","cache"',
    '"name":"Other","cache"',
  );
};
// Native code, which refuses to read a segment for an earlier generation.
const guarded = (imap: Imap): Native => ({
  ...imap.native,
  openMailboxSegment: (owner, name) =>
    owner.generation === imap.cache.generation
      ? imap.native.openMailboxSegment(owner, name)
      : Promise.reject(
          Object.assign(new Error('Refused'), { code: 'mailbox-invalidated' }),
        ),
});
// Refuses segment reads with `code` while it is set, as native code does for a damaged one
// (`unavailable`) or while the store is locked.
const refusing = (native: Native) => {
  const refusal = { code: undefined as string | undefined };
  return {
    refusal,
    native: {
      ...native,
      openMailboxSegment: (owner, name) =>
        refusal.code === undefined
          ? native.openMailboxSegment(owner, name)
          : Promise.reject(
              Object.assign(new Error('Refused'), { code: refusal.code }),
            ),
    } satisfies Native,
  };
};
// Runs `before` ahead of the first segment read once armed.
const interrupting = (native: Native) => {
  let before: (() => Promise<void>) | undefined = undefined;
  return {
    arm: (run: () => Promise<void>) => {
      before = run;
    },
    native: {
      ...native,
      openMailboxSegment: async (owner, name) => {
        const run = before;
        before = undefined;
        await run?.();
        return native.openMailboxSegment(owner, name);
      },
    } satisfies Native,
  };
};

describe('the latest saved IMAP Sent message to an address', () => {
  it('matches exact addresses ignoring case, in Sent alone, and asks neither server nor backend', async () => {
    expect.hasAssertions();
    const imap = createServer();
    filed(imap, day(1));
    filed(imap, day(2), { recipients: ['MAYA@example.invalid', ben] });
    filed(imap, day(3), {
      recipients: ['secret@example.invalid'],
      address: alias,
    });
    filed(imap, day(4), { recipients: ['xmaya@example.invalid'] });
    filed(imap, day(5), { flags: [String.raw`\Draft`] });
    imap.deliver('INBOX', {
      subject: 'In',
      recipients: [maya],
      received: day(6),
    });
    imap.deliver('Archive', {
      subject: 'Filed',
      recipients: [maya],
      received: day(7),
    });
    const open = vi.fn<Native['openMailbox']>(imap.native.openMailbox);
    const inbox = await synchronized({ ...imap.native, openMailbox: open });
    open.mockClear();
    const reads = imap.server.reads.length;
    imap.server.failure = 'offline';
    const answers = await Promise.all(
      [
        'Maya@Example.invalid',
        'secret@example.invalid',
        'Maya',
        '@example.invalid',
      ].map((address) => inbox.latestSentTo(address)),
    );
    expect(answers).toStrictEqual([
      found(me, sentOn(2)),
      found(alias, sentOn(3)),
      none,
      none,
    ]);
    expect(imap.server.reads).toHaveLength(reads);
    // Its native open asks the product backend whether this device was removed.
    expect(open).not.toHaveBeenCalled();
  });

  it('reads the cached folder before its history, and history no window has revealed', async () => {
    expect.hasAssertions();
    const imap = createServer();
    filed(imap, day(1));
    imap.server.historyFailure = 'offline';
    const cached = await opened(imap.native);
    const answers = [await cached.latestSentTo(maya)];
    await cached.openFolder('Sent');
    answers.push(await cached.latestSentTo(maya));
    cached.forget();
    imap.server.historyFailure = undefined;
    for (let uid = 0; uid < 250; uid += 1) {
      filed(imap, day(2), { recipients: [ben] });
    }
    const inbox = await synchronized(imap.native, 'Sent');
    expect(
      listed(inbox, 'Sent').some(({ recipients: to }) => to?.includes(maya)),
    ).toBe(false);
    answers.push(await inbox.latestSentTo(maya));
    inbox.forget();
    const relaunched = await offline(imap);
    answers.push(await relaunched.latestSentTo(maya));
    expect(answers).toStrictEqual([
      none,
      found(me, sentOn(1)),
      found(me, sentOn(1)),
      found(me, sentOn(1)),
    ]);
  });

  it.each([
    {},
    { sent: Date.UTC(10_000, 0, 1) },
    { sent: Number.MAX_VALUE },
    { sent: -1 },
  ])(
    'orders by the envelope’s date, or by receipt where it names %o',
    async (unusable) => {
      expect.hasAssertions();
      const imap = createServer();
      const both = { recipients: [maya, ben] };
      filed(imap, day(9), { ...both, sent: day(1), address: alias });
      filed(imap, day(1), { ...both, sent: day(3) });
      filed(imap, day(4), { address: alias, ...unusable });
      const inbox = await synchronized(imap.native);
      await expect(
        Promise.all([ben, maya].map((address) => inbox.latestSentTo(address))),
      ).resolves.toStrictEqual([found(me, sentOn(3)), found(alias, sentOn(4))]);
    },
  );

  it('dates a row kept without its time of sending by receipt, unless another row of it knows more', async () => {
    expect.hasAssertions();
    const imap = createServer();
    filed(imap, day(9), { sent: day(1) });
    const first = await synchronized(imap.native, 'Sent');
    first.forget();
    ageCache(imap, sentAt);
    const known = await offline(imap);
    const answers = [await known.latestSentTo(maya)];
    known.forget();
    ageSegments(imap, sentAt);
    const old = await offline(imap);
    answers.push(await old.latestSentTo(maya));
    expect(answers).toStrictEqual([found(me, sentOn(1)), found(me, sentOn(9))]);
  });

  it('says when a newer Sent row has unknown recipients, unless another row of it knows them', async () => {
    expect.hasAssertions();
    const imap = createServer();
    filed(imap, day(2));
    const first = await synchronized(imap.native, 'Sent');
    first.forget();
    ageCache(imap, recipients, sentAt);
    const known = await offline(imap);
    const answers = [await known.latestSentTo(maya)];
    known.forget();
    ageSegments(imap, recipients, sentAt);
    const old = await offline(imap);
    answers.push(await old.latestSentTo(maya));
    old.forget();
    imap.server.failure = undefined;
    filed(imap, day(3));
    const later = await synchronized(imap.native, 'Sent');
    answers.push(await later.latestSentTo(maya), await later.latestSentTo(ben));
    expect(answers).toStrictEqual([
      found(me, sentOn(2)),
      { kind: 'read', unknownSince: sentOn(2) },
      found(me, sentOn(3)),
      { kind: 'read', unknownSince: sentOn(2) },
    ]);
  });

  it('follows the Draft flag the cached folder read last', async () => {
    expect.hasAssertions();
    const imap = createServer();
    const uid = filed(imap, day(1));
    const inbox = await synchronized(imap.native, 'Sent');
    imap.setFlags('Sent', uid, [String.raw`\Draft`]);
    await inbox.openFolder('Sent');
    const answers = [await inbox.latestSentTo(maya)];
    imap.setFlags('Sent', uid, []);
    await inbox.openFolder('Sent');
    answers.push(await inbox.latestSentTo(maya));
    expect(answers).toStrictEqual([none, found(me, sentOn(1))]);
  });

  it('keeps in its history the Draft flag a read of the folder changed', async () => {
    expect.hasAssertions();
    const imap = createServer();
    const uid = filed(imap, day(1));
    const inbox = await synchronized(imap.native, 'Sent');
    const answers: unknown[] = [];
    for (const flags of [[String.raw`\Draft`], []]) {
      imap.setFlags('Sent', uid, flags);
      await inbox.openFolder('Sent');
      const { document } = imap.cache;
      evictSent(imap);
      answers.push(await inbox.latestSentTo(maya));
      imap.cache.document = document;
    }
    expect(answers).toStrictEqual([none, found(me, sentOn(1))]);
  });

  it('takes no downloaded row that was gone or flagged Draft for one with unknown recipients', async () => {
    expect.hasAssertions();
    const imap = createServer();
    const [gone, draft] = [filed(imap, day(1)), filed(imap, day(2))];
    const first = await synchronized(imap.native, 'Sent');
    first.forget();
    ageCache(imap, recipients, sentAt, /,"addressed":true/gu);
    ageSegments(imap, recipients, sentAt);
    const inbox = await opened(imap.native);
    const answers = [await inbox.latestSentTo(maya)];
    imap.expunge('Sent', gone);
    imap.setFlags('Sent', draft, [String.raw`\Draft`]);
    imap.server.historyFailure = 'offline';
    await inbox.openFolder('Sent');
    evictSent(imap);
    answers.push(await inbox.latestSentTo(maya));
    expect(answers).toStrictEqual([
      { kind: 'read', unknownSince: sentOn(2) },
      none,
    ]);
  });

  it('counts no message its history flags Draft, though the cached folder is yet to read that', async () => {
    expect.hasAssertions();
    const imap = createServer();
    const uid = filed(imap, day(1));
    imap.server.historyFailure = 'offline';
    const first = await opened(imap.native, 'Sent');
    first.forget();
    imap.server.historyFailure = undefined;
    imap.setFlags('Sent', uid, [String.raw`\Draft`]);
    const inbox = await synchronized(imap.native);
    await expect(inbox.latestSentTo(maya)).resolves.toStrictEqual(none);
  });

  it('counts no downloaded message once a read of the folder found it gone', async () => {
    expect.hasAssertions();
    const imap = createServer();
    filed(imap, day(1), { address: alias });
    const gone = [filed(imap, day(2))];
    const first = await synchronized(imap.native);
    first.forget();
    gone.push(filed(imap, day(3)));
    const inbox = await opened(imap.native, 'Sent');
    // Each in a segment of its own.
    await vi.waitFor(() => {
      expect(imap.segments.size).toBe(2);
    });
    for (const uid of gone) {
      imap.expunge('Sent', uid);
    }
    imap.server.historyFailure = 'offline';
    await inbox.openFolder('Sent');
    await expect(inbox.latestSentTo(maya)).resolves.toStrictEqual(
      found(alias, sentOn(1)),
    );
    evictSent(imap);
    await expect(inbox.latestSentTo(maya)).resolves.toStrictEqual(
      found(alias, sentOn(1)),
    );
  });

  it('neither matches a message moved out of Sent nor takes it for one with unknown recipients', async () => {
    expect.hasAssertions();
    const imap = createServer();
    filed(imap, day(1));
    const inbox = await synchronized(imap.native, 'Sent');
    await archived(inbox, 1);
    await expect(inbox.latestSentTo(maya)).resolves.toStrictEqual(none);
  });

  it.each([
    { kind: 'move', destination: 'Archive' },
    { kind: 'star' },
  ] as const)(
    'counts no downloaded message a $kind found gone',
    async (action) => {
      expect.hasAssertions();
      const imap = createServer();
      const uid = filed(imap, day(1));
      const inbox = await synchronized(imap.native, 'Sent');
      const [message] = listed(inbox, 'Sent');
      imap.expunge('Sent', uid);
      await inbox.organize(message!, action);
      await expect(inbox.latestSentTo(maya)).resolves.toStrictEqual(none);
    },
  );

  it('counts no row of a Sent folder that was made anew', async () => {
    expect.hasAssertions();
    const imap = createServer();
    const gone = filed(imap, day(5), { address: alias });
    const inbox = await synchronized(imap.native);
    imap.expunge('Sent', gone);
    imap.renumber('Sent');
    filed(imap, day(3), { recipients: [ben] });
    imap.server.historyFailure = 'offline';
    await inbox.openFolder('Sent');
    await expect(
      Promise.all([maya, ben].map((address) => inbox.latestSentTo(address))),
    ).resolves.toStrictEqual([none, found(me, sentOn(3))]);
  });

  it('counts no cached row once the history of a Sent folder made anew is downloaded', async () => {
    expect.hasAssertions();
    const imap = createServer();
    const gone = filed(imap, day(5), { address: alias });
    const first = await synchronized(imap.native, 'Sent');
    first.forget();
    imap.expunge('Sent', gone);
    imap.renumber('Sent');
    filed(imap, day(3), { recipients: [ben] });
    const inbox = await opened(imap.native);
    await vi.waitFor(async () => {
      await expect(inbox.latestSentTo(ben)).resolves.toStrictEqual(
        found(me, sentOn(3)),
      );
    });
    expect(listed(inbox, 'Sent')).toHaveLength(1);
    await expect(inbox.latestSentTo(maya)).resolves.toStrictEqual(none);
  });

  it.each([
    ['no folder is marked Sent', [], []],
    ['the Sent folder also holds all mail', ['sent', 'all'], []],
    ['two folders are marked Sent', ['sent'], ['sent']],
  ])('answers nothing while %s', async (_, roles, others) => {
    expect.hasAssertions();
    const imap = createServer(roles);
    imap.addFolder('Outgoing', others);
    filed(imap, day(1));
    const inbox = await synchronized(imap.native);
    await expect(inbox.latestSentTo(maya)).resolves.toBeUndefined();
  });

  it.each(['openCachedMailbox', 'openMailboxSegment'] as const)(
    'fails when %s cannot read, and logs no address',
    async (operation) => {
      expect.hasAssertions();
      const logged = quiet();
      const imap = createServer();
      filed(imap, day(1));
      const read = vi.fn<() => Promise<unknown>>();
      const inbox = await synchronized(imap.native);
      inbox.forget();
      read.mockRejectedValue({ code: 'unavailable', message: maya });
      const refused = await offline(imap, {
        ...imap.native,
        [operation]: read,
      });
      logged.mockClear();
      await expect(refused.latestSentTo(maya)).resolves.toStrictEqual(failed);
      const lines = JSON.stringify(logged.mock.calls);
      expect(lines).toContain('The latest Sent message could not be looked up');
      expect(lines).not.toContain(maya);
    },
  );

  it.each([null, '"unreadable"'])(
    'fails when a segment the current document names holds %s',
    async (document) => {
      expect.hasAssertions();
      quiet();
      const imap = createServer();
      filed(imap, day(1));
      const inbox = await synchronized(imap.native);
      inbox.forget();
      const unreadable = await offline(imap, {
        ...imap.native,
        openMailboxSegment: () => Promise.resolve({ document }),
      });
      await expect(unreadable.latestSentTo(maya)).resolves.toStrictEqual(
        failed,
      );
    },
  );

  it('fails when the saved mail could never be read', async () => {
    expect.hasAssertions();
    const imap = createServer();
    const inbox = await opened({
      ...imap.native,
      openMailbox: () =>
        Promise.reject(Object.assign(new Error('Locked'), { code: 'locked' })),
    });
    expect(inbox.getSnapshot().kind).toBe('locked');
    await expect(inbox.latestSentTo(maya)).resolves.toStrictEqual(failed);
  });

  it('reads again a segment another store replaced while it read', async () => {
    expect.hasAssertions();
    const imap = createServer();
    filed(imap, day(1));
    const moved = filed(imap, day(2), { address: alias });
    const other = await synchronized(imap.native, 'Sent');
    const reads = interrupting(imap.native);
    const inbox = await synchronized(reads.native);
    const replaced = [...imap.segments.keys()];
    reads.arm(async () => {
      await other.load();
      await archived(other, moved);
    });
    await expect(inbox.latestSentTo(maya)).resolves.toStrictEqual(
      found(me, sentOn(1)),
    );
    expect([...imap.segments.keys()]).not.toStrictEqual(
      expect.arrayContaining(replaced),
    );
  });

  it('reads on when a foreground restore renews the generation of the same mailbox', async () => {
    expect.hasAssertions();
    const imap = createServer();
    imap.cache.owner = 'mailbox';
    filed(imap, day(1));
    const reads = interrupting(guarded(imap));
    const inbox = await synchronized(reads.native);
    reads.arm(async () => {
      imap.cache.generation = 'renewed';
    });
    await expect(inbox.latestSentTo(maya)).resolves.toStrictEqual(
      found(me, sentOn(1)),
    );
  });

  it('reads a folder that lost mail though its history is damaged', async () => {
    expect.hasAssertions();
    const imap = createServer();
    const gone = filed(imap, day(1));
    const { native, refusal } = refusing(imap.native);
    const inbox = await synchronized(native, 'Sent');
    imap.expunge('Sent', gone);
    refusal.code = 'unavailable';
    await inbox.openFolder('Sent');
    expect(listed(inbox, 'Sent')).toStrictEqual([]);
  });

  it('moves a message though the history it is in is damaged', async () => {
    expect.hasAssertions();
    const imap = createServer();
    filed(imap, day(1));
    const { native, refusal } = refusing(imap.native);
    const inbox = await synchronized(native, 'Sent');
    refusal.code = 'unavailable';
    await archived(inbox, 1);
    expect(listed(inbox, 'Sent')).toStrictEqual([]);
    expect(imap.cache.document).not.toContain('"pending":[{');
  });

  it('keeps what a read found for the next one while the store is locked', async () => {
    expect.hasAssertions();
    const imap = createServer();
    const gone = filed(imap, day(1));
    const { native, refusal } = refusing(imap.native);
    const inbox = await synchronized(native, 'Sent');
    imap.expunge('Sent', gone);
    imap.server.historyFailure = 'offline';
    refusal.code = 'locked';
    await inbox.openFolder('Sent');
    refusal.code = undefined;
    await inbox.load();
    await inbox.openFolder('Sent');
    evictSent(imap);
    await expect(inbox.latestSentTo(maya)).resolves.toStrictEqual(none);
  });

  it('answers nothing before the Inbox opens or once it is forgotten', async () => {
    expect.hasAssertions();
    const imap = createServer();
    filed(imap, day(1));
    const reads = interrupting(imap.native);
    const closed = createInbox(reads.native);
    const answers = [await closed.latestSentTo(maya)];
    const inbox = await synchronized(reads.native);
    const forget = vi.fn<() => Promise<void>>(async () => {
      inbox.forget();
    });
    reads.arm(forget);
    answers.push(await inbox.latestSentTo(maya));
    expect(answers).toStrictEqual([undefined, undefined]);
    expect(forget).toHaveBeenCalledExactlyOnceWith();
  });

  it('answers nothing from another mailbox that took its place', async () => {
    expect.hasAssertions();
    const imap = createServer();
    imap.cache.owner = 'first';
    filed(imap, day(1));
    const inbox = await synchronized(imap.native);
    imap.cache.owner = 'second';
    await expect(inbox.latestSentTo(maya)).resolves.toBeUndefined();
  });
});
