import { setTimeout as sleep } from 'node:timers/promises';

import { english as t } from '@private-email/localization';
import { createGmailSearch } from '@private-email/mail-core/mailboxes';
import * as Effect from 'effect/Effect';
import * as Schema from 'effect/Schema';

import type {
  ImapInboxState,
  ImapMessage,
  ImapSearchPage,
  NativeImapMailbox,
  ImapFolderView,
} from '../src/imap-inbox.ts';

import {
  imapActionCopy,
  imapMoveTargets,
  imapQuickActions,
  searchedFolders,
} from '../src/imap-actions.ts';
import { createImapInbox, createImapReceipts } from '../src/imap-inbox.ts';
import { createMailboxes, searchGmail } from '../src/mailboxes.ts';
import { syntheticConnections } from '../src/testing/gmail-mailbox.ts';
import { createSyntheticImap } from '../src/testing/imap-mailbox.ts';

const ready = (state: ImapInboxState) => {
  if (state.kind !== 'ready') {
    throw new Error(`Expected a ready IMAP Inbox, received ${state.kind}`);
  }
  return state;
};

const foundMessages = (page: ImapSearchPage) => {
  if (page.kind !== 'found') {
    throw new Error(`Expected search results, received ${page.reason}`);
  }
  return page.messages;
};

const first = <T>(items: readonly T[]) => {
  const [item] = items;
  if (item === undefined) {
    throw new Error('Expected an item');
  }
  return item;
};

const blockedId = (state: ImapInboxState) => {
  const { blocked } = ready(state);
  if (blocked === undefined) {
    throw new Error('Expected a blocked move');
  }
  return blocked;
};
const folderMessages = (view: ImapFolderView) => {
  if (view.kind !== 'ready') {
    throw new Error('Expected a ready folder');
  }
  return view.messages;
};
const interruption = () =>
  Object.assign(new Error('Synthetic interruption'), {
    code: 'imap-interrupted',
  });
// Refuses the next writes over the current cache revision, by default with storage first
// unavailable, then locked.
const failingRecovery = (imap: ReturnType<typeof createSyntheticImap>) => {
  const refusals: string[] = [];
  return {
    fail: (...codes: string[]) => {
      refusals.push(...(codes.length > 0 ? codes : ['unavailable', 'locked']));
    },
    pending: () => refusals.length,
    commitMailbox: async (
      ...args: Parameters<NativeImapMailbox['commitMailbox']>
    ) => {
      const code =
        args[1] === imap.cache.revision ? refusals.shift() : undefined;
      if (code !== undefined) {
        throw Object.assign(new Error(`Synthetic ${code}`), { code });
      }
      return imap.native.commitMailbox(...args);
    },
  };
};
// Moves the first message of an open folder, read from another window, with no MOVE command and
// an interrupted EXPUNGE, so the copy stays pending with its COPYUID saved.
const copyElsewhere = async (
  imap: ReturnType<typeof createSyntheticImap>,
  folder: string,
  destination: string,
) => {
  const other = createImapInbox({
    ...imap.native,
    imapExpunge: () => Promise.reject(interruption()),
  });
  imap.server.copyOnly = true;
  await other.load();
  await other.discardPending(blockedId(other.getSnapshot()));
  await other.openFolder(folder);
  await other.organize(first(folderMessages(other.folder(folder))), {
    kind: 'move',
    destination,
  });
  other.forget();
};
const decodeRelocations = Schema.decodeUnknownSync(
  Schema.fromJsonString(
    Schema.Struct({
      relocations: Schema.optionalKey(
        Schema.Array(
          Schema.Struct({
            from: Schema.String,
            to: Schema.optionalKey(Schema.String),
          }),
        ),
      ),
    }),
  ),
);
const savedRelocations = (imap: ReturnType<typeof createSyntheticImap>) =>
  decodeRelocations(imap.cache.document).relocations;
// A Pin that follows each relocation Pin storage keeps: none while `keeps` is false.
const pinFollower = (pinned: string) => {
  const state = { pinned, keeps: false };
  return {
    state,
    relocated: (from: string, to: string | undefined) => {
      if (state.keeps && from === state.pinned) {
        state.pinned = to ?? '';
      }
      return Promise.resolve(state.keeps);
    },
  };
};
const heldCommit = (native: NativeImapMailbox) => {
  const entered = Promise.withResolvers<undefined>();
  const release = Promise.withResolvers<undefined>();
  let remaining = 0;
  return {
    entered,
    release,
    hold: (count: number) => {
      remaining = count;
    },
    commitMailbox: async (
      ...args: Parameters<NativeImapMailbox['commitMailbox']>
    ) => {
      if (remaining > 0) {
        remaining -= 1;
        if (remaining === 0) {
          entered.resolve(undefined);
          await release.promise;
        }
      }
      return native.commitMailbox(...args);
    },
  };
};
// Once armed, pauses a refresh after it chose the move to send and before it sends it.
const pausedDispatch = () => {
  const base = createImapReceipts();
  const entered = Promise.withResolvers<undefined>();
  const release = Promise.withResolvers<undefined>();
  let armed = false;
  return {
    entered,
    release,
    arm: () => {
      armed = true;
    },
    receipts: {
      ...base,
      answer: <A, E, R>(move: Effect.Effect<A, E, R>) =>
        Effect.promise(async () => {
          if (armed) {
            entered.resolve(undefined);
            await release.promise;
          }
        }).pipe(Effect.andThen(base.answer(move))),
    },
  };
};
const lossyCommit = (native: NativeImapMailbox) => {
  let loseReply = false;
  return {
    lose: (value: boolean) => {
      loseReply = value;
    },
    commitMailbox: async (
      ...args: Parameters<NativeImapMailbox['commitMailbox']>
    ) => {
      const result = await native.commitMailbox(...args);
      if (loseReply) {
        loseReply = false;
        throw Object.assign(new Error('Synthetic lost save reply'), {
          code: 'unavailable',
        });
      }
      return result;
    },
  };
};
const interruptDeletion = (native: NativeImapMailbox) => {
  let interrupted = false;
  return async (...args: Parameters<NativeImapMailbox['imapExpunge']>) => {
    if (!interrupted) {
      interrupted = true;
      throw interruption();
    }
    return native.imapExpunge(...args);
  };
};
// The server opens Archive only read-only, so SELECT there is refused.
const readOnlyArchive =
  (native: NativeImapMailbox) =>
  async (...[scope, request]: Parameters<NativeImapMailbox['imapSelect']>) => {
    if (request.folder === 'Archive') {
      throw Object.assign(new Error('Read-only'), { code: 'imap-unsupported' });
    }
    return native.imapSelect(scope, request);
  };
const interruptIdle = (native: NativeImapMailbox) => {
  let interrupted = false;
  return async (
    scope: Parameters<NativeImapMailbox['imapIdle']>[0],
    request: Parameters<NativeImapMailbox['imapIdle']>[1],
  ) => {
    if (!interrupted) {
      interrupted = true;
      throw Object.assign(new Error('Synthetic outage'), { code: 'offline' });
    }
    return native.imapIdle(scope, request);
  };
};

// One IMAP connection through `createMailboxes`, whose registration can close its Inbox for
// authorization, as a single mailbox does by needing a mailbox, and reopen it, with Pins following moves. The first move the server applies
// waits to answer until `release`.
const reauthorizedMailboxes = (
  imap: ReturnType<typeof createSyntheticImap>,
  pin: ReturnType<typeof pinFollower>,
) => {
  const registeredKinds = {
    connected: 'connected',
    authorization: 'mailbox-needed',
  } as const;
  const registered = (state: 'connected' | 'authorization') => ({
    busy: false,
    failed: false,
    snapshot: {
      kind: registeredKinds[state],
      productAccountId: 'account',
      signInProvider: 'apple' as const,
      mailboxes: JSON.stringify([
        {
          id: 'imap-connection',
          address: 'alex@example.invalid',
          provider: 'imap',
          imap: { host: 'imap.example.invalid', port: 993, username: 'alex' },
          state,
        },
      ]),
    },
  });
  let current = registered('connected');
  const changed = new Set<() => void>();
  const applied = Promise.withResolvers<undefined>();
  const release = Promise.withResolvers<undefined>();
  let move: NativeImapMailbox['imapMove'] = async (...args) => {
    move = imap.native.imapMove;
    const receipt = await imap.native.imapMove(...args);
    applied.resolve(undefined);
    await release.promise;
    return receipt;
  };
  const mailboxes = createMailboxes(
    syntheticConnections(
      {},
      {
        'imap-connection': {
          ...imap.native,
          imapMove: (...args) => move(...args),
        },
      },
    ),
    {
      getSnapshot: () => current,
      subscribe: (listener) => {
        changed.add(listener);
        return () => changed.delete(listener);
      },
    },
    { relocated: (_connection, from, to) => pin.relocated(from, to) },
  );
  return {
    mailboxes,
    applied: applied.promise,
    release: () => {
      release.resolve(undefined);
    },
    register: (state: 'connected' | 'authorization') => {
      current = registered(state);
      for (const listener of changed) {
        listener();
      }
    },
  };
};

// The only connection's IMAP Inbox store.
const imapInbox = (mailboxes: Readonly<ReturnType<typeof createMailboxes>>) => {
  const { inbox } = first(mailboxes.getConnections());
  if (!('watch' in inbox)) {
    throw new Error('Expected an IMAP connection');
  }
  return inbox;
};

const subjects = (state: ImapInboxState) =>
  ready(state).messages.map(({ subject }) => subject);

const inboxMessage = (state: ImapInboxState, subject: string) => {
  const message = ready(state).messages.find(
    (item) => item.subject === subject,
  );
  if (message === undefined) {
    throw new Error(`Expected ${subject} in the Inbox`);
  }
  return message;
};

// A connection with Archive, Trash and Junk declared by role, and a folder of the person's own.
const organizedServer = () => {
  const imap = createSyntheticImap();
  imap.addFolder('Archive', ['archive']);
  imap.addFolder('Deleted Messages', ['trash']);
  imap.addFolder('Junk', ['junk']);
  imap.addFolder('Projects');
  return imap;
};

const action = (state: ImapInboxState, message: ImapMessage, name: string) => {
  const found = imapQuickActions(t, message, ready(state)).find(
    (item) => item.name === name,
  );
  if (found === undefined) {
    throw new Error(`Expected the ${name} action`);
  }
  return found.action;
};

describe('organizing IMAP mail', () => {
  it('maps archive, Trash and Spam to declared folder roles and offers moves only when the server can move', async () => {
    expect.hasAssertions();
    const imap = organizedServer();
    imap.deliver('INBOX', { subject: 'Hello' });
    const inbox = createImapInbox(imap.native);
    await inbox.load();
    const state = ready(inbox.getSnapshot());
    const message = inboxMessage(state, 'Hello');
    expect(
      imapQuickActions(t, message, state).map(({ action: change }) => change),
    ).toStrictEqual([
      { kind: 'read' },
      { kind: 'star' },
      { kind: 'archive', destination: 'Archive' },
      { kind: 'trash', destination: 'Deleted Messages' },
      { kind: 'spam', destination: 'Junk' },
    ]);
    expect(
      imapMoveTargets(message, state).map(({ name }) => name),
    ).toStrictEqual(['Archive', 'Deleted Messages', 'Junk', 'Projects']);

    // A server without MOVE and UIDPLUS, or without declared roles, offers only flag changes.
    imap.server.capabilities = { moves: false, idle: false };
    await inbox.load();
    const limited = ready(inbox.getSnapshot());
    expect(
      imapQuickActions(t, message, limited).map(({ name }) => name),
    ).toStrictEqual(['read', 'star']);
    expect(imapMoveTargets(message, limited)).toStrictEqual([]);
    expect(
      imapQuickActions(t, message, {
        folders: [],
        capabilities: { moves: true, idle: true },
      }).map(({ name }) => name),
    ).toStrictEqual(['read', 'star']);
  });

  it('stars with the server flag, keeps it across synchronization and follows a star set elsewhere', async () => {
    /* oxlint-disable vitest/max-expects -- One journey proves each step of the star's life. */
    expect.hasAssertions();
    const imap = organizedServer();
    const uid = imap.deliver('INBOX', { subject: 'Hello' });
    const other = imap.deliver('INBOX', {
      subject: 'Starred elsewhere',
      flags: [String.raw`\Flagged`],
    });
    const inbox = createImapInbox(imap.native);
    await inbox.load();
    const message = inboxMessage(inbox.getSnapshot(), 'Hello');
    expect(message.flagged).toBe(false);
    expect(inboxMessage(inbox.getSnapshot(), 'Starred elsewhere').flagged).toBe(
      true,
    );
    const starred = inbox.organize(
      message,
      action(inbox.getSnapshot(), message, 'star'),
    );
    // The star shows at once, without leaving the Inbox or offering Undo.
    expect(inbox.message(message.id)?.flagged).toBe(true);
    expect(inboxMessage(inbox.getSnapshot(), 'Hello').flagged).toBe(true);
    await starred;
    expect(imap.server.changes).toStrictEqual([`flag INBOX ${uid}`]);
    expect(ready(inbox.getSnapshot())).toMatchObject({
      pending: 0,
      undo: false,
      notice: { kind: 'done', action: { kind: 'star' } },
    });
    await inbox.load();
    const kept = inboxMessage(inbox.getSnapshot(), 'Hello');
    expect(kept).toMatchObject({ flagged: true, unread: true });
    expect(
      imapQuickActions(t, kept, ready(inbox.getSnapshot()))[1]?.action,
    ).toStrictEqual({ kind: 'unstar' });

    await inbox.organize(kept, { kind: 'unstar' });
    expect(imap.server.changes).toStrictEqual([
      `flag INBOX ${uid}`,
      `unflag INBOX ${uid}`,
    ]);
    // Another client's change arrives with the next synchronization.
    imap.setFlags('INBOX', other, []);
    await inbox.load();
    expect(subjects(inbox.getSnapshot())).toHaveLength(2);
    expect(
      ready(inbox.getSnapshot()).messages.map(({ flagged }) => flagged),
    ).toStrictEqual([false, false]);
  });

  /* oxlint-enable vitest/max-expects */

  it('moves mail in Trash or Spam back to the Inbox instead of archiving, trashing or reporting it', async () => {
    expect.hasAssertions();
    const imap = organizedServer();
    imap.deliver('Deleted Messages', { subject: 'Deleted' });
    imap.deliver('Junk', { subject: 'Not spam' });
    const inbox = createImapInbox(imap.native);
    await inbox.load();
    for (const [folder, subject] of [
      ['Deleted Messages', 'Deleted'],
      ['Junk', 'Not spam'],
    ] as const) {
      await inbox.openFolder(folder);
      const message = first(folderMessages(inbox.folder(folder)));
      expect(message.subject).toBe(subject);
      expect(
        imapQuickActions(t, message, ready(inbox.getSnapshot())).map(
          ({ action: change }) => change,
        ),
      ).toStrictEqual([
        { kind: 'read' },
        { kind: 'star' },
        { kind: 'restore', destination: 'INBOX' },
      ]);
      await inbox.organize(
        message,
        action(inbox.getSnapshot(), message, 'restore'),
      );
      expect(imap.server.changes.at(-1)).toBe(
        `move ${folder} ${message.uid} INBOX`,
      );
      // Not Spam offers Undo; Move to Inbox from Trash offers none, as for Gmail.
      expect(ready(inbox.getSnapshot())).toMatchObject({
        notice: { kind: 'done', action: { kind: 'restore' } },
        undo: folder === 'Junk',
      });
    }
    await inbox.load();
    expect(subjects(inbox.getSnapshot()).toSorted()).toStrictEqual([
      'Deleted',
      'Not spam',
    ]);
  });

  it.each([
    { junk: [] },
    // The server marks another Junk folder, so Spam has no one destination.
    { junk: ['junk'] },
  ])(
    'moves mail back to its Spam folder on Undo of Not Spam, which offers no Undo of its own, with another folder marked $junk',
    async ({ junk }) => {
      expect.hasAssertions();
      const imap = organizedServer();
      imap.addFolder('Other Junk', junk);
      imap.deliver('Junk', { subject: 'Not spam' });
      const inbox = createImapInbox(imap.native);
      await inbox.load();
      await inbox.openFolder('Junk');
      const message = first(folderMessages(inbox.folder('Junk')));
      await inbox.organize(
        message,
        action(inbox.getSnapshot(), message, 'restore'),
      );
      expect(subjects(inbox.getSnapshot())).toStrictEqual(['Not spam']);
      const returned = inboxMessage(inbox.getSnapshot(), 'Not spam');
      await inbox.undo();
      expect(imap.server.changes.at(-1)).toBe(
        `move INBOX ${returned.uid} Junk`,
      );
      expect(
        folderMessages(inbox.folder('Junk')).map(({ subject }) => subject),
      ).toStrictEqual(['Not spam']);
      expect(ready(inbox.getSnapshot())).toMatchObject({
        undo: false,
        notice: { kind: 'done', action: { kind: 'spam' }, undoing: true },
      });
      expect(
        imapActionCopy(
          t,
          {
            kind: 'done',
            action: { kind: 'spam' },
            message,
            undoing: true,
          },
          'Example',
        ),
      ).toBe('Moved back to Spam: “Not spam”.');
    },
  );

  it('restores a move out of Spam on Undo, and withdraws Not Spam offline without leaving it under way', async () => {
    expect.hasAssertions();
    const imap = organizedServer();
    imap.deliver('Junk', { subject: 'Filed' });
    const inbox = createImapInbox(imap.native);
    await inbox.load();
    await inbox.openFolder('Junk');
    const message = first(folderMessages(inbox.folder('Junk')));
    await inbox.organize(message, { kind: 'move', destination: 'Projects' });
    await inbox.undo();
    // Only Undo of Not Spam is the spam outcome, which the phone's toast would offer to undo.
    expect(ready(inbox.getSnapshot())).toMatchObject({
      undo: false,
      notice: { action: { kind: 'restore' }, undoing: true },
    });
    imap.server.failure = 'offline';
    const back = first(folderMessages(inbox.folder('Junk')));
    await inbox.organize(back, action(inbox.getSnapshot(), back, 'restore'));
    expect(ready(inbox.getSnapshot())).toMatchObject({
      undo: true,
      organizing: expect.arrayContaining([back.id]) as unknown,
    });
    await inbox.undo();
    expect(ready(inbox.getSnapshot())).not.toHaveProperty('organizing.0');
  });

  it('shows read state at once, applies it at the server and keeps it after the next synchronization', async () => {
    expect.hasAssertions();
    const imap = organizedServer();
    const uid = imap.deliver('INBOX', { subject: 'Hello' });
    const inbox = createImapInbox(imap.native);
    await inbox.load();
    const message = inboxMessage(inbox.getSnapshot(), 'Hello');
    const read = inbox.organize(message, { kind: 'read' });
    expect(inbox.message(message.id)?.unread).toBe(false);
    await read;
    expect(imap.server.changes).toStrictEqual([`read INBOX ${uid}`]);
    expect(ready(inbox.getSnapshot()).pending).toBe(0);
    await inbox.load();
    expect(inboxMessage(inbox.getSnapshot(), 'Hello').unread).toBe(false);
    expect(ready(inbox.getSnapshot()).notice).toMatchObject({
      kind: 'done',
      action: { kind: 'read' },
      message: { subject: 'Hello' },
    });
  });

  it('marks an opened message read without announcing it, keeping the Undo of an earlier archive', async () => {
    expect.hasAssertions();
    const imap = organizedServer();
    const archivedUid = imap.deliver('INBOX', { subject: 'Archived' });
    const openedUid = imap.deliver('INBOX', { subject: 'Opened' });
    const refusedUid = imap.deliver('INBOX', { subject: 'Refused' });
    const inbox = createImapInbox(imap.native);
    await inbox.load();
    const state = inbox.getSnapshot();
    const archived = inboxMessage(state, 'Archived');
    await inbox.organize(archived, action(state, archived, 'archive'));
    const archiving = ready(inbox.getSnapshot()).notice;
    // Two readers opening the same unread copy ask once.
    const opened = inboxMessage(inbox.getSnapshot(), 'Opened');
    const reading = Promise.all([
      inbox.readOpened(opened),
      inbox.readOpened(opened),
    ]);
    expect(inbox.message(opened.id)?.unread).toBe(false);
    await reading;
    // A message already read is left alone, even by a reader still holding the unread copy.
    await inbox.readOpened(opened);
    await inbox.readOpened(inboxMessage(inbox.getSnapshot(), 'Opened'));
    expect(imap.server.changes).toStrictEqual([
      `move INBOX ${archivedUid} Archive`,
      `read INBOX ${openedUid}`,
    ]);
    expect(ready(inbox.getSnapshot())).toMatchObject({
      notice: archiving,
      undo: true,
    });

    // A refused read is not announced either.
    const refused = inboxMessage(inbox.getSnapshot(), 'Refused');
    imap.server.failure = 'offline';
    await inbox.readOpened(refused);
    imap.expunge('INBOX', refusedUid);
    imap.server.failure = undefined;
    await inbox.load();
    expect(ready(inbox.getSnapshot())).toMatchObject({
      pending: 0,
      notice: archiving,
      undo: true,
    });
  });

  it('archives at once and Undo moves the message back to the Inbox from where the server put it', async () => {
    /* oxlint-disable vitest/max-expects -- One journey proves each step of the change's life. */
    expect.hasAssertions();
    const imap = organizedServer();
    const uid = imap.deliver('INBOX', { subject: 'Hello' });
    imap.deliver('INBOX', { subject: 'Stays' });
    const inbox = createImapInbox(imap.native);
    await inbox.load();
    const state = inbox.getSnapshot();
    const message = inboxMessage(state, 'Hello');
    const archived = inbox.organize(message, action(state, message, 'archive'));
    expect(subjects(inbox.getSnapshot())).toStrictEqual(['Stays']);
    await archived;
    expect(imap.server.changes).toStrictEqual([`move INBOX ${uid} Archive`]);
    expect(ready(inbox.getSnapshot()).undo).toBe(true);
    await inbox.undo();
    expect(imap.server.changes).toStrictEqual([
      `move INBOX ${uid} Archive`,
      'move Archive 1 INBOX',
    ]);
    // The Inbox reads the returned message as the server numbered it.
    expect(subjects(inbox.getSnapshot()).toSorted()).toStrictEqual([
      'Hello',
      'Stays',
    ]);
    expect(ready(inbox.getSnapshot())).toMatchObject({
      notice: { kind: 'done', action: { kind: 'restore' } },
      undo: false,
    });
  });
  /* oxlint-enable vitest/max-expects */

  it('saves a change made offline across relaunch, withdraws it on Undo before it is sent, and sends the rest once', async () => {
    /* oxlint-disable vitest/max-expects -- One journey proves each step of the change's life. */
    expect.hasAssertions();
    const imap = organizedServer();
    const uid = imap.deliver('INBOX', { subject: 'Hello' });
    const other = imap.deliver('INBOX', { subject: 'Other' });
    const inbox = createImapInbox(imap.native);
    await inbox.load();
    imap.server.failure = 'offline';
    const state = inbox.getSnapshot();
    const hello = inboxMessage(state, 'Hello');
    await inbox.organize(hello, action(state, hello, 'trash'));
    expect(ready(inbox.getSnapshot())).toMatchObject({
      pending: 1,
      undo: true,
      status: 'retry',
    });
    await inbox.undo();
    expect(subjects(inbox.getSnapshot()).toSorted()).toStrictEqual([
      'Hello',
      'Other',
    ]);
    const otherMessage = inboxMessage(inbox.getSnapshot(), 'Other');
    await inbox.organize(otherMessage, {
      kind: 'move',
      destination: 'Projects',
    });
    inbox.forget();

    // A relaunch reads the saved change from the encrypted cache and sends it once reachable.
    const relaunched = createImapInbox(imap.native);
    await relaunched.load();
    expect(subjects(relaunched.getSnapshot())).toStrictEqual(['Hello']);
    expect(ready(relaunched.getSnapshot()).pending).toBe(1);
    imap.server.failure = undefined;
    await relaunched.load();
    expect(imap.server.changes).toStrictEqual([`move INBOX ${other} Projects`]);
    expect(ready(relaunched.getSnapshot()).pending).toBe(0);
    await relaunched.load();
    expect(imap.server.changes).toHaveLength(1);
    expect(subjects(relaunched.getSnapshot())).toStrictEqual(['Hello']);
    expect(imap.server.changes).not.toContain(
      `move INBOX ${uid} Deleted Messages`,
    );
  });
  /* oxlint-enable vitest/max-expects */

  it('moves an applied change back when another message is starred while Undo starts', async () => {
    expect.hasAssertions();
    const imap = organizedServer();
    const uid = imap.deliver('INBOX', { subject: 'First' });
    const other = imap.deliver('INBOX', { subject: 'Second' });
    const inbox = createImapInbox(imap.native);
    await inbox.load();
    const second = inboxMessage(inbox.getSnapshot(), 'Second');
    const firstMessage = inboxMessage(inbox.getSnapshot(), 'First');
    await inbox.organize(
      firstMessage,
      action(inbox.getSnapshot(), firstMessage, 'archive'),
    );
    await Promise.all([inbox.undo(), inbox.organize(second, { kind: 'star' })]);
    expect(imap.server.changes).toStrictEqual([
      `move INBOX ${uid} Archive`,
      'move Archive 1 INBOX',
      `flag INBOX ${other}`,
    ]);
    expect(subjects(inbox.getSnapshot()).toSorted()).toStrictEqual([
      'First',
      'Second',
    ]);
  });

  it.each(['received', 'lost'])(
    'withdraws Undo durably during a pending-action save whose reply is %s',
    async (reply) => {
      expect.hasAssertions();
      const imap = organizedServer();
      imap.deliver('INBOX', { subject: 'Hello' });
      const replies = lossyCommit(imap.native);
      const held = heldCommit({
        ...imap.native,
        commitMailbox: replies.commitMailbox,
      });
      const inbox = createImapInbox({
        ...imap.native,
        commitMailbox: held.commitMailbox,
      });
      await inbox.load();
      replies.lose(reply === 'lost');
      held.hold(1);
      const organizing = inbox.organize(
        inboxMessage(inbox.getSnapshot(), 'Hello'),
        {
          kind: 'archive',
          destination: 'Archive',
        },
      );
      try {
        await held.entered.promise;
        const undoing = inbox.undo();
        expect(subjects(inbox.getSnapshot())).toStrictEqual(['Hello']);
        held.release.resolve(undefined);
        await Promise.all([organizing, undoing]);
        inbox.forget();
        const reopened = createImapInbox(imap.native);
        await reopened.load();
        expect(subjects(reopened.getSnapshot())).toStrictEqual(['Hello']);
        expect(ready(reopened.getSnapshot()).pending).toBe(0);
        expect(imap.server.changes).toStrictEqual([]);
      } finally {
        held.release.resolve(undefined);
        await organizing;
        inbox.forget();
      }
    },
  );

  it('ends withdrawal eligibility before move dispatch persistence begins', async () => {
    expect.hasAssertions();
    const imap = organizedServer();
    imap.deliver('INBOX', { subject: 'Hello' });
    const held = heldCommit(imap.native);
    const inbox = createImapInbox({
      ...imap.native,
      commitMailbox: held.commitMailbox,
    });
    await inbox.load();
    held.hold(2);
    const organizing = inbox.organize(
      inboxMessage(inbox.getSnapshot(), 'Hello'),
      {
        kind: 'archive',
        destination: 'Archive',
      },
    );
    try {
      await held.entered.promise;
      expect(ready(inbox.getSnapshot()).undo).toBe(false);
      await inbox.undo();
      held.release.resolve(undefined);
      await organizing;
      expect(ready(inbox.getSnapshot()).undo).toBe(true);
      await inbox.undo();
      expect(subjects(inbox.getSnapshot())).toStrictEqual(['Hello']);
    } finally {
      held.release.resolve(undefined);
      await organizing;
      inbox.forget();
    }
  });

  it.each([
    { kind: 'archive', destination: 'Archive' },
    { kind: 'trash', destination: 'Deleted Messages' },
    { kind: 'spam', destination: 'Junk' },
    { kind: 'move', destination: 'Projects' },
  ] as const)(
    'withdraws an offline $kind whose Undo comes while a refresh is about to send it',
    async (made) => {
      expect.hasAssertions();
      const imap = organizedServer();
      imap.deliver('INBOX', { subject: 'Hello' });
      const dispatch = pausedDispatch();
      const inbox = createImapInbox(imap.native, {
        receipts: dispatch.receipts,
      });
      await inbox.load();
      imap.server.failure = 'offline';
      await inbox.organize(inboxMessage(inbox.getSnapshot(), 'Hello'), made);
      imap.server.failure = undefined;
      dispatch.arm();
      const refreshing = inbox.load();
      try {
        await dispatch.entered.promise;
        expect(ready(inbox.getSnapshot()).undo).toBe(true);
        const undoing = inbox.undo();
        dispatch.release.resolve(undefined);
        await Promise.all([refreshing, undoing]);
        expect(imap.server.changes).toStrictEqual([]);
        expect(subjects(inbox.getSnapshot())).toStrictEqual(['Hello']);
        expect(ready(inbox.getSnapshot()).pending).toBe(0);
      } finally {
        dispatch.release.resolve(undefined);
        await refreshing;
        inbox.forget();
      }
    },
  );

  it('blocks a lost move reply across relaunch until it is explicitly discarded, without replaying', async () => {
    expect.hasAssertions();
    const imap = organizedServer();
    const uid = imap.deliver('INBOX', { subject: 'Hello' });
    const inbox = createImapInbox(imap.native);
    await inbox.load();
    const state = inbox.getSnapshot();
    const message = inboxMessage(state, 'Hello');
    imap.server.loseReply = true;
    await inbox.organize(message, action(state, message, 'archive'));
    expect(ready(inbox.getSnapshot()).pending).toBe(1);
    await inbox.load();
    expect(imap.server.changes).toStrictEqual([`move INBOX ${uid} Archive`]);
    expect(ready(inbox.getSnapshot())).toMatchObject({
      pending: 1,
      notice: { kind: 'blocked', action: { kind: 'archive' } },
    });
    const blocked = blockedId(inbox.getSnapshot());
    inbox.forget();
    const reopened = createImapInbox(imap.native);
    await reopened.load();
    await reopened.discardPending(blocked);
    expect(ready(reopened.getSnapshot()).pending).toBe(0);
    expect(imap.server.changes).toHaveLength(1);
  });

  it('sends a move later when its presence check is refused as too large', async () => {
    expect.hasAssertions();
    const imap = organizedServer();
    const uid = imap.deliver('INBOX', { subject: 'Hello' });
    const inbox = createImapInbox(imap.native);
    await inbox.load();
    const state = inbox.getSnapshot();
    const message = inboxMessage(state, 'Hello');
    vi.spyOn(imap.native, 'imapFlags').mockRejectedValueOnce({
      code: 'too-large',
    });
    await inbox.organize(message, action(state, message, 'archive'));
    expect(imap.server.changes).toStrictEqual([]);
    expect(ready(inbox.getSnapshot()).notice?.kind).not.toBe('blocked');
    await inbox.load();
    expect(imap.server.changes).toStrictEqual([`move INBOX ${uid} Archive`]);
    expect(ready(inbox.getSnapshot()).pending).toBe(0);
    inbox.forget();
  });

  it('repeats relocations that were not kept, in order, after relaunch', async () => {
    expect.hasAssertions();
    const imap = organizedServer();
    imap.deliver('INBOX', { subject: 'Hello' });
    let keeps = false;
    const relocated = vi.fn<
      (from: string, to: string | undefined) => Promise<boolean>
    >(() => Promise.resolve(keeps));
    const inbox = createImapInbox(imap.native, { relocated });
    await inbox.load();
    const state = inbox.getSnapshot();
    const message = inboxMessage(state, 'Hello');
    await inbox.organize(message, action(state, message, 'archive'));
    await inbox.undo();
    const [from, archived] = first(relocated.mock.calls);
    expect(archived).toMatch(/\.Archive$/u);
    // Undo's relocation waits behind the one not kept.
    expect(relocated.mock.calls).toStrictEqual([
      [from, archived],
      [from, archived],
    ]);
    const restored = inboxMessage(inbox.getSnapshot(), 'Hello').id;
    inbox.forget();

    keeps = true;
    relocated.mockClear();
    const reopened = createImapInbox(imap.native, { relocated });
    await reopened.load();
    await vi.waitFor(() => {
      expect(relocated.mock.calls).toStrictEqual([
        [from, archived],
        [archived, restored],
      ]);
    });
    reopened.forget();
  });

  it('keeps where a move left its message when access closes while the server answers, also after relaunch, and reports nothing once forgotten', async () => {
    expect.hasAssertions();
    const imap = organizedServer();
    imap.deliver('INBOX', { subject: 'Forgotten' });
    imap.deliver('INBOX', { subject: 'Locked' });
    imap.deliver('INBOX', { subject: 'Other' });
    // While the server moves a message, `during` runs before it answers.
    let during = () => Promise.resolve();
    let { imapMessage, commitMailbox } = imap.native;
    const native: NativeImapMailbox = {
      ...imap.native,
      imapMessage: (...args) => imapMessage(...args),
      commitMailbox: (...args) => commitMailbox(...args),
      imapMove: async (...args) => {
        const receipt = await imap.native.imapMove(...args);
        await during();
        return receipt;
      },
    };
    let keeps = false;
    const relocated = vi.fn<
      (from: string, to: string | undefined) => Promise<boolean>
    >(() => Promise.resolve(keeps));
    const earlier = createImapInbox(native, { relocated });
    await earlier.load();
    const forgotten = inboxMessage(earlier.getSnapshot(), 'Forgotten');
    during = async () => {
      earlier.forget();
    };
    await earlier.organize(
      forgotten,
      action(earlier.getSnapshot(), forgotten, 'archive'),
    );
    expect(imap.server.changes).toHaveLength(1);
    expect(relocated).not.toHaveBeenCalled();

    const inbox = createImapInbox(native, { relocated });
    await inbox.load();
    await inbox.discardPending(blockedId(inbox.getSnapshot()));
    const state = inbox.getSnapshot();
    const locked = inboxMessage(state, 'Locked');
    const other = inboxMessage(state, 'Other');
    // A concurrent read finds storage locked, which closes the Inbox's access.
    during = async () => {
      imapMessage = () =>
        Promise.reject(
          Object.assign(new Error('Synthetic locked'), { code: 'locked' }),
        );
      inbox.retainMessage(other.id, Symbol('reader'));
      await inbox.readMessage(other.id);
      ({ imapMessage } = imap.native);
      expect(inbox.getSnapshot()).toStrictEqual({ kind: 'locked' });
    };
    await inbox.organize(locked, action(state, locked, 'archive'));
    const [from, archived] = first(relocated.mock.calls);
    expect(from).toBe(locked.id);
    expect(archived).toMatch(/\.Archive$/u);
    // Reopening while the server cannot be reached saves the receipt for a relaunch, also when
    // another window committed the cache first.
    imap.server.failure = 'retry';
    commitMailbox = () => {
      ({ commitMailbox } = imap.native);
      return Promise.reject(
        Object.assign(new Error('Synthetic conflict'), { code: 'conflict' }),
      );
    };
    await inbox.load();
    imap.server.failure = undefined;
    inbox.forget();

    keeps = true;
    relocated.mockClear();
    const relaunched = createImapInbox(native, { relocated });
    await relaunched.load();
    await vi.waitFor(() => {
      expect(relocated).toHaveBeenCalledWith(locked.id, archived);
    });
    relaunched.forget();
  });

  it('hands a receipt only memory held before the later move another window saved from where it left the message', async () => {
    expect.hasAssertions();
    const imap = organizedServer();
    imap.deliver('INBOX', { subject: 'Locked' });
    imap.deliver('INBOX', { subject: 'Other' });
    let during = () => Promise.resolve();
    let { imapMessage } = imap.native;
    const native: NativeImapMailbox = {
      ...imap.native,
      imapMessage: (...args) => imapMessage(...args),
      imapMove: async (...args) => {
        const receipt = await imap.native.imapMove(...args);
        await during();
        return receipt;
      },
    };
    let keeps = false;
    const relocated = vi.fn<
      (from: string, to: string | undefined) => Promise<boolean>
    >(() => Promise.resolve(keeps));
    const inbox = createImapInbox(native, { relocated });
    await inbox.load();
    const state = inbox.getSnapshot();
    const locked = inboxMessage(state, 'Locked');
    const other = inboxMessage(state, 'Other');
    // A concurrent read finds storage locked while the server moves the message.
    during = async () => {
      imapMessage = () =>
        Promise.reject(
          Object.assign(new Error('Synthetic locked'), { code: 'locked' }),
        );
      inbox.retainMessage(other.id, Symbol('reader'));
      await inbox.readMessage(other.id);
      ({ imapMessage } = imap.native);
    };
    await inbox.organize(locked, action(state, locked, 'archive'));
    during = () => Promise.resolve();
    const [from, archived] = first(relocated.mock.calls);

    // Another window discards the blocked move and moves the message on to Trash.
    const window = createImapInbox(native, { relocated });
    await window.load();
    await window.discardPending(blockedId(window.getSnapshot()));
    await window.openFolder('Archive');
    const moved = first(folderMessages(window.folder('Archive')));
    expect(moved.id).toBe(archived);
    await window.organize(moved, action(window.getSnapshot(), moved, 'trash'));
    const trashed = relocated.mock.calls.at(-1)?.[1];
    window.forget();

    keeps = true;
    relocated.mockClear();
    await inbox.load();
    await vi.waitFor(() => {
      expect(relocated.mock.calls).toStrictEqual([
        [from, archived],
        [archived, trashed],
      ]);
    });
    inbox.forget();
  });

  it('hands receipts only memory held after the moves that brought their message and before the moves that followed', async () => {
    expect.hasAssertions();
    const imap = createSyntheticImap();
    imap.addFolder('Archive', ['archive']);
    imap.addFolder('Trash', ['trash']);
    imap.addFolder('Later');
    imap.deliver('INBOX', { subject: 'Move me' });
    const recovery = failingRecovery(imap);
    let keeps = false;
    const relocated = vi.fn<
      (from: string, to: string | undefined) => Promise<boolean>
    >(() => Promise.resolve(keeps));
    const inbox = createImapInbox(
      {
        ...imap.native,
        commitMailbox: recovery.commitMailbox,
        // While the server answers, another window moves the message on, and the reopen that
        // settles both moves cannot save either receipt.
        imapMove: async (...args) => {
          const receipt = await imap.native.imapMove(...args);
          await copyElsewhere(imap, 'Archive', 'Trash');
          recovery.fail();
          return receipt;
        },
      },
      { relocated },
    );
    await inbox.load();
    const message = first(ready(inbox.getSnapshot()).messages);
    await inbox.organize(message, { kind: 'archive', destination: 'Archive' });
    expect(inbox.getSnapshot().kind).toBe('locked');
    expect(recovery.pending()).toBe(0);
    expect(savedRelocations(imap)).toBeUndefined();
    const [, archived] = first(relocated.mock.calls);

    // A third window moves the message on once more and saves only that receipt.
    const third = createImapInbox(imap.native, {
      relocated: (from) => Promise.resolve(from === archived),
    });
    await third.load();
    await third.openFolder('Trash');
    const trashed = first(folderMessages(third.folder('Trash')));
    await third.organize(trashed, { kind: 'move', destination: 'Later' });
    await third.openFolder('Later');
    const later = first(folderMessages(third.folder('Later'))).id;
    expect(savedRelocations(imap)).toStrictEqual([
      { from: trashed.id, to: later },
    ]);
    third.forget();

    keeps = true;
    relocated.mockClear();
    await inbox.load();
    await vi.waitFor(() => {
      expect(relocated.mock.calls).toStrictEqual([
        [message.id, archived],
        [archived, trashed.id],
        [trashed.id, later],
      ]);
    });
    inbox.forget();
  });

  it('hands a receipt only memory held after the move that brought its message, whatever moved other mail', async () => {
    expect.hasAssertions();
    const imap = createSyntheticImap();
    imap.addFolder('Archive', ['archive']);
    for (const folder of ['B', 'X', 'Y', 'Z']) {
      imap.addFolder(folder);
    }
    imap.deliver('INBOX', { subject: 'Pinned' });
    imap.deliver('X', { subject: 'Other' });
    const recovery = failingRecovery(imap);
    let keeps = false;
    const relocated = vi.fn<
      (from: string, to: string | undefined) => Promise<boolean>
    >(() => Promise.resolve(keeps));
    const local = createImapInbox(
      {
        ...imap.native,
        commitMailbox: recovery.commitMailbox,
        // While the server answers, another window moves other mail on, and the reopen that settles
        // both moves cannot save either receipt.
        imapMove: async (...args) => {
          const receipt = await imap.native.imapMove(...args);
          await copyElsewhere(imap, 'X', 'Y');
          recovery.fail();
          return receipt;
        },
      },
      { relocated },
    );
    let [archived, other, x] = ['', '', ''];
    // An earlier window archives the message; while the server answers, this window moves it on
    // from Archive and a later window moves the other mail on and saves that receipt.
    const earlier = createImapInbox(
      {
        ...imap.native,
        imapMove: async (...args) => {
          const receipt = await imap.native.imapMove(...args);
          await local.load();
          await local.discardPending(blockedId(local.getSnapshot()));
          await local.openFolder('Archive');
          await local.openFolder('X');
          x = first(folderMessages(local.folder('X'))).id;
          const filed = first(folderMessages(local.folder('Archive')));
          archived = filed.id;
          await local.organize(filed, { kind: 'move', destination: 'B' });
          expect(local.getSnapshot().kind).toBe('locked');
          expect(savedRelocations(imap)).toBeUndefined();

          const later = createImapInbox(imap.native, {
            relocated: (from) => Promise.resolve(from === x),
          });
          await later.load();
          await later.openFolder('Y');
          const moved = first(folderMessages(later.folder('Y')));
          other = moved.id;
          await later.organize(moved, { kind: 'move', destination: 'Z' });
          later.forget();
          return receipt;
        },
      },
      { relocated: () => Promise.resolve(false) },
    );
    await earlier.load();
    const message = first(ready(earlier.getSnapshot()).messages);
    await earlier.organize(message, { kind: 'move', destination: 'Archive' });
    expect(savedRelocations(imap)).toStrictEqual(
      expect.arrayContaining([
        { from: other, to: expect.any(String) },
        { from: message.id, to: archived },
      ]),
    );
    earlier.forget();

    keeps = true;
    relocated.mockClear();
    await local.load();
    await vi.waitFor(() => {
      const handed = relocated.mock.calls.map(([from]) => from);
      expect(handed).toStrictEqual(
        expect.arrayContaining([message.id, archived]),
      );
      expect(handed.indexOf(message.id)).toBeLessThan(handed.indexOf(archived));
    });
    local.forget();
  });

  it('carries a Pin through a move whose answer came after another window moved the message on', async () => {
    expect.hasAssertions();
    const imap = createSyntheticImap();
    for (const folder of ['B', 'C', 'D']) {
      imap.addFolder(folder);
    }
    imap.deliver('INBOX', { subject: 'Pinned' });
    const pin = pinFollower('');
    const { relocated } = pin;

    // Pin storage refuses the first move, which the cache keeps.
    const earliest = createImapInbox(imap.native, { relocated });
    await earliest.load();
    const message = first(ready(earliest.getSnapshot()).messages);
    pin.state.pinned = message.id;
    await earliest.organize(message, { kind: 'move', destination: 'B' });
    await earliest.openFolder('B');
    const inB = first(folderMessages(earliest.folder('B')));
    expect(savedRelocations(imap)).toStrictEqual([
      { from: message.id, to: inB.id },
    ]);
    earliest.forget();

    // A second window's move to C waits for its answer while a third moves the message on to D;
    // the third's first save of that receipt fails.
    const applied = Promise.withResolvers<undefined>();
    const release = Promise.withResolvers<undefined>();
    const second = createImapInbox(
      {
        ...imap.native,
        imapMove: async (...args) => {
          const receipt = await imap.native.imapMove(...args);
          applied.resolve(undefined);
          await release.promise;
          return receipt;
        },
      },
      { relocated },
    );
    await second.load();
    await second.openFolder('B');
    const moving = second.organize(inB, { kind: 'move', destination: 'C' });
    await applied.promise;
    const recovery = failingRecovery(imap);
    const third = createImapInbox(
      {
        ...imap.native,
        commitMailbox: recovery.commitMailbox,
        imapMove: async (...args) => {
          const receipt = await imap.native.imapMove(...args);
          recovery.fail('locked');
          return receipt;
        },
      },
      { relocated },
    );
    await third.load();
    await third.discardPending(blockedId(third.getSnapshot()));
    await third.openFolder('C');
    await third.organize(first(folderMessages(third.folder('C'))), {
      kind: 'move',
      destination: 'D',
    });
    expect(third.getSnapshot().kind).toBe('locked');
    await third.load();
    await third.openFolder('D');
    const inD = first(folderMessages(third.folder('D')));
    third.forget();
    release.resolve(undefined);
    await moving;
    second.forget();

    pin.state.keeps = true;
    const relaunched = createImapInbox(imap.native, { relocated });
    await relaunched.load();
    await vi.waitFor(() => {
      expect(pin.state.pinned).toBe(inD.id);
    });
    relaunched.forget();
  });

  it('carries a Pin through a move held while the cache was locked and a later move another window made first', async () => {
    expect.hasAssertions();
    const imap = createSyntheticImap();
    imap.addFolder('B');
    imap.addFolder('C');
    imap.deliver('INBOX', { subject: 'Pinned' });
    const pin = pinFollower('');
    const receipts = createImapReceipts(pin.relocated);
    const recovery = failingRecovery(imap);

    // Pin storage refuses the first move, answered while the cache was locked.
    const locked = createImapInbox(
      {
        ...imap.native,
        commitMailbox: recovery.commitMailbox,
        imapMove: async (...args) => {
          const receipt = await imap.native.imapMove(...args);
          recovery.fail('locked');
          return receipt;
        },
      },
      { receipts },
    );
    await locked.load();
    const message = first(ready(locked.getSnapshot()).messages);
    pin.state.pinned = message.id;
    await locked.organize(message, { kind: 'move', destination: 'B' });
    expect(locked.getSnapshot().kind).toBe('locked');
    expect(savedRelocations(imap)).toBeUndefined();

    // Another window opens first and moves the message on, with Pin storage accepting.
    pin.state.keeps = true;
    const window = createImapInbox(imap.native, { receipts });
    await window.load();
    await window.discardPending(blockedId(window.getSnapshot()));
    await window.openFolder('B');
    await window.organize(first(folderMessages(window.folder('B'))), {
      kind: 'move',
      destination: 'C',
    });
    await window.openFolder('C');
    const inC = first(folderMessages(window.folder('C')));
    window.forget();

    await locked.load();
    await vi.waitFor(() => {
      expect(pin.state.pinned).toBe(inC.id);
    });
    locked.forget();
  });

  it('carries a Pin through a move whose answer comes after its Inbox closed and the reopened Inbox moved the message on', async () => {
    expect.hasAssertions();
    const imap = createSyntheticImap();
    imap.addFolder('C');
    imap.addFolder('D');
    imap.deliver('INBOX', { subject: 'Pinned' });
    const pin = pinFollower('');
    pin.state.keeps = true;
    const { mailboxes, applied, release, register } = reauthorizedMailboxes(
      imap,
      pin,
    );
    await mailboxes.load();
    const closing = imapInbox(mailboxes);
    const message = first(ready(closing.getSnapshot()).messages);
    pin.state.pinned = message.id;

    // The server applies the move to C, whose answer waits while authorization closes the Inbox
    // and its replacement moves the message on to D.
    const moving = closing.organize(message, {
      kind: 'move',
      destination: 'C',
    });
    await applied;
    register('authorization');
    register('connected');
    const reopened = imapInbox(mailboxes);
    expect(reopened).not.toBe(closing);
    await reopened.load();
    await reopened.discardPending(blockedId(reopened.getSnapshot()));
    await reopened.openFolder('C');
    await reopened.organize(first(folderMessages(reopened.folder('C'))), {
      kind: 'move',
      destination: 'D',
    });
    await reopened.openFolder('D');
    const inD = first(folderMessages(reopened.folder('D')));

    release();
    await moving;
    await vi.waitFor(() => {
      expect(pin.state.pinned).toBe(inD.id);
    });
    register('authorization');
  });

  it('carries a Pin through a move answered while its connection needed authorization and Pin storage was locked', async () => {
    expect.hasAssertions();
    const imap = createSyntheticImap();
    imap.addFolder('C');
    imap.addFolder('D');
    imap.deliver('INBOX', { subject: 'Pinned' });
    const pin = pinFollower('');
    const { mailboxes, applied, release, register } = reauthorizedMailboxes(
      imap,
      pin,
    );
    await mailboxes.load();
    const closing = imapInbox(mailboxes);
    const message = first(ready(closing.getSnapshot()).messages);
    pin.state.pinned = message.id;

    // The move to C answers after authorization closed the Inbox, while Pin storage refuses.
    const moving = closing.organize(message, {
      kind: 'move',
      destination: 'C',
    });
    await applied;
    register('authorization');
    release();
    await moving;
    expect(pin.state.pinned).toBe(message.id);

    // The reopened Inbox hands it once storage accepts, then moves the message on to D.
    pin.state.keeps = true;
    register('connected');
    const reopened = imapInbox(mailboxes);
    await reopened.load();
    await reopened.discardPending(blockedId(reopened.getSnapshot()));
    await reopened.openFolder('C');
    await reopened.organize(first(folderMessages(reopened.folder('C'))), {
      kind: 'move',
      destination: 'D',
    });
    await reopened.openFolder('D');
    const inD = first(folderMessages(reopened.folder('D')));
    await vi.waitFor(() => {
      expect(pin.state.pinned).toBe(inD.id);
    });
    register('authorization');
  });

  it('repeats a relocation not kept once an opening asked again while it was answering', async () => {
    expect.hasAssertions();
    const imap = organizedServer();
    imap.deliver('INBOX', { subject: 'Hello' });
    const answers: Array<(kept: boolean) => void> = [];
    const relocated = vi.fn<
      (from: string, to: string | undefined) => Promise<boolean>
    >(
      () =>
        // oxlint-disable-next-line promise/avoid-new -- Answer each relocation when the test says.
        new Promise((resolve) => {
          answers.push(resolve);
        }),
    );
    const inbox = createImapInbox(imap.native, { relocated });
    await inbox.load();
    const state = inbox.getSnapshot();
    const message = inboxMessage(state, 'Hello');
    await inbox.organize(message, action(state, message, 'archive'));
    expect(answers).toHaveLength(1);
    await inbox.load();
    first(answers)(false);
    await vi.waitFor(() => {
      expect(relocated).toHaveBeenCalledTimes(2);
    });
    answers[1]?.(true);
    inbox.forget();
  });

  it('settles read state and removal in an opened non-Inbox folder', async () => {
    expect.hasAssertions();
    const imap = organizedServer();
    imap.deliver('Archive', { subject: 'Filed' });
    const inbox = createImapInbox(imap.native);
    await inbox.load();
    await inbox.openFolder('Archive');
    const message = first(folderMessages(inbox.folder('Archive')));
    await inbox.organize(message, { kind: 'read' });
    expect(inbox.folder('Archive')).toMatchObject({
      messages: [{ unread: false }],
    });
    await inbox.organize(message, { kind: 'move', destination: 'Projects' });
    expect(inbox.folder('Archive')).toMatchObject({ messages: [] });
    expect(ready(inbox.getSnapshot()).pending).toBe(0);
  });

  it('withholds ambiguous roles and refuses queued actions whose role mapping changed', async () => {
    expect.hasAssertions();
    const imap = organizedServer();
    imap.deliver('INBOX', { subject: 'Hello' });
    const inbox = createImapInbox(imap.native);
    await inbox.load();
    const message = inboxMessage(inbox.getSnapshot(), 'Hello');
    const state = ready(inbox.getSnapshot());
    expect(
      imapQuickActions(t, message, {
        ...state,
        folders: [
          ...state.folders,
          { name: 'Other Archive', selectable: true, roles: ['archive'] },
        ],
      }).map(({ name }) => name),
    ).not.toContain('archive');
    imap.server.failure = 'offline';
    await inbox.organize(message, { kind: 'archive', destination: 'Archive' });
    imap.removeFolder('Archive');
    imap.addFolder('Archive', ['trash']);
    imap.addFolder('New Archive', ['archive']);
    imap.server.failure = undefined;
    await inbox.load();
    expect(imap.server.changes).toStrictEqual([]);
    expect(ready(inbox.getSnapshot())).toMatchObject({
      pending: 0,
      notice: { kind: 'rejected' },
    });
  });

  // A connection whose server marks Junk but no Trash, with folders named like Spam and Trash
  // that are not marked as them, so neither is ever guessed to be one.
  const unmarkedTrash = async () => {
    const imap = createSyntheticImap();
    imap.addFolder('Archive', ['archive']);
    imap.addFolder('Junk', ['junk']);
    imap.addFolder('Spam');
    imap.addFolder('Bin');
    imap.addFolder('Old Bin');
    imap.deliver('INBOX', { subject: 'Hello' });
    imap.deliver('Bin', { subject: 'Deleted' });
    const inbox = createImapInbox(imap.native);
    await inbox.load();
    await inbox.openFolder('Bin');
    const changes = (message: ImapMessage) =>
      imapQuickActions(t, message, ready(inbox.getSnapshot())).map(
        ({ action: change }) => change,
      );
    return { imap, inbox, changes };
  };

  it('takes chosen Spam and Trash folders only where the server marks none, without reading mail again', async () => {
    expect.hasAssertions();
    const { imap, inbox, changes } = await unmarkedTrash();
    const message = inboxMessage(inbox.getSnapshot(), 'Hello');
    const deleted = first(folderMessages(inbox.folder('Bin')));

    // The server's Junk folder keeps its role over the chosen Spam folder, and mail already read
    // from the chosen Trash folder moves back to the Inbox without the folder being read again.
    const reads = imap.server.reads.length;
    inbox.choose({ junk: 'Spam', trash: 'Bin' });
    expect(imap.server.reads).toHaveLength(reads);
    expect(changes(message)).toStrictEqual([
      { kind: 'read' },
      { kind: 'star' },
      { kind: 'archive', destination: 'Archive' },
      { kind: 'trash', destination: 'Bin' },
      { kind: 'spam', destination: 'Junk' },
    ]);
    expect(changes(deleted)).toStrictEqual([
      { kind: 'read' },
      { kind: 'star' },
      { kind: 'restore', destination: 'INBOX' },
    ]);
    expect(searchedFolders(ready(inbox.getSnapshot()).folders)).toStrictEqual([
      'INBOX',
      'Archive',
      'Spam',
      'Old Bin',
    ]);
  });

  it('refuses a queued move after another Trash folder is chosen, and offers none while the chosen one is gone or unselectable', async () => {
    expect.hasAssertions();
    const { imap, inbox, changes } = await unmarkedTrash();
    const message = inboxMessage(inbox.getSnapshot(), 'Hello');
    inbox.choose({ trash: 'Bin' });

    imap.server.failure = 'offline';
    await inbox.organize(
      message,
      action(inbox.getSnapshot(), message, 'trash'),
    );
    inbox.choose({ trash: 'Old Bin' });
    imap.server.failure = undefined;
    await inbox.load();
    expect(imap.server.changes).toStrictEqual([]);
    expect(ready(inbox.getSnapshot())).toMatchObject({
      pending: 0,
      notice: { kind: 'rejected' },
    });

    imap.removeFolder('Old Bin');
    await inbox.load();
    expect(changes(message).map(({ kind }) => kind)).not.toContain('trash');
    imap.addFolder('Old Bin', [], false);
    await inbox.load();
    // The unselectable chosen folder gets no role, so no consumer can take it for Trash.
    expect({
      kinds: changes(message).map(({ kind }) => kind),
      roles: ready(inbox.getSnapshot()).folders.find(
        ({ name }) => name === 'Old Bin',
      )?.roles,
    }).toStrictEqual({
      kinds: expect.not.arrayContaining(['trash']),
      roles: [],
    });
  });

  it('ignores a chosen Trash folder where the server marks several, and offers Move to Inbox in each', async () => {
    expect.hasAssertions();
    const { imap, inbox, changes } = await unmarkedTrash();
    imap.addFolder('Trash', ['trash']);
    imap.addFolder('Deleted Messages', ['trash']);
    imap.deliver('Deleted Messages', { subject: 'Removed' });
    await inbox.load();
    await inbox.openFolder('Deleted Messages');
    inbox.choose({ trash: 'Bin' });
    expect(
      ready(inbox.getSnapshot())
        .folders.filter(({ roles }) => roles.includes('trash'))
        .map(({ name }) => name),
    ).toStrictEqual(['Trash', 'Deleted Messages']);
    expect(
      changes(first(folderMessages(inbox.folder('Deleted Messages')))),
    ).toStrictEqual([
      { kind: 'read' },
      { kind: 'star' },
      { kind: 'restore', destination: 'INBOX' },
    ]);
  });

  it.each([
    {
      source: 'present',
      external: () => undefined,
      deletion: ['delete INBOX 1'],
    },
    {
      source: 'absent',
      external: (imap: ReturnType<typeof organizedServer>) => {
        imap.expunge('INBOX', 1);
      },
      deletion: [],
    },
  ])(
    'reuses a durable COPYUID after interrupted deletion with the source $source instead of copying again',
    async ({ external, deletion }) => {
      expect.hasAssertions();
      const imap = organizedServer();
      imap.server.copyOnly = true;
      imap.deliver('INBOX', { subject: 'Hello' });
      const inbox = createImapInbox({
        ...imap.native,
        imapExpunge: interruptDeletion(imap.native),
      });
      await inbox.load();
      const message = inboxMessage(inbox.getSnapshot(), 'Hello');
      await inbox.organize(message, {
        kind: 'archive',
        destination: 'Archive',
      });
      expect(ready(inbox.getSnapshot()).pending).toBe(1);
      inbox.forget();
      external(imap);
      const reopened = createImapInbox(imap.native);
      await reopened.load();
      await reopened.openFolder('Archive');
      expect(imap.server.changes).toStrictEqual([
        'copy INBOX 1 Archive',
        ...deletion,
      ]);
      expect(reopened.folder('Archive')).toMatchObject({
        messages: [{ subject: 'Hello' }],
      });
      expect(ready(reopened.getSnapshot()).pending).toBe(0);
    },
  );

  it('finishes a copied move into a destination the server opens only read-only', async () => {
    expect.hasAssertions();
    const imap = organizedServer();
    imap.server.copyOnly = true;
    imap.deliver('INBOX', { subject: 'Hello' });
    const inbox = createImapInbox({
      ...imap.native,
      imapExpunge: interruptDeletion(imap.native),
    });
    await inbox.load();
    await inbox.organize(inboxMessage(inbox.getSnapshot(), 'Hello'), {
      kind: 'archive',
      destination: 'Archive',
    });
    inbox.forget();
    const reopened = createImapInbox({
      ...imap.native,
      imapSelect: readOnlyArchive(imap.native),
    });
    await reopened.load();
    expect(imap.server.changes).toStrictEqual([
      'copy INBOX 1 Archive',
      'delete INBOX 1',
    ]);
    expect(ready(reopened.getSnapshot()).pending).toBe(0);
  });

  it.each([
    {
      changed: 'destination UIDVALIDITY changed',
      external: (imap: ReturnType<typeof organizedServer>) => {
        imap.renumber('Archive');
      },
    },
    {
      changed: 'copied UID disappeared',
      external: (imap: ReturnType<typeof organizedServer>) => {
        imap.expunge('Archive', 1);
      },
    },
    {
      changed: 'source UIDVALIDITY changed',
      external: (imap: ReturnType<typeof organizedServer>) => {
        imap.renumber('INBOX');
      },
    },
  ])(
    'preserves the source when resuming a copied move after $changed',
    async ({ external }) => {
      expect.hasAssertions();
      const imap = organizedServer();
      imap.server.copyOnly = true;
      imap.deliver('INBOX', { subject: 'Hello' });
      const inbox = createImapInbox({
        ...imap.native,
        imapExpunge: interruptDeletion(imap.native),
      });
      await inbox.load();
      await inbox.organize(inboxMessage(inbox.getSnapshot(), 'Hello'), {
        kind: 'archive',
        destination: 'Archive',
      });
      expect(ready(inbox.getSnapshot()).pending).toBe(1);
      inbox.forget();
      external(imap);

      const reopened = createImapInbox(imap.native);
      await reopened.load();
      expect(ready(reopened.getSnapshot())).toMatchObject({
        pending: 0,
        notice: { kind: 'rejected' },
      });
      expect(subjects(reopened.getSnapshot())).toStrictEqual(['Hello']);
      expect(imap.server.changes).toStrictEqual(['copy INBOX 1 Archive']);
      expect(imap.server.sessions.size).toBe(0);
      reopened.forget();
    },
  );

  it('never treats an external deletion after an interrupted move as proof of its destination', async () => {
    expect.hasAssertions();
    const imap = organizedServer();
    const uid = imap.deliver('INBOX', { subject: 'Hello' });
    const inbox = createImapInbox({
      ...imap.native,
      imapMove: () => Promise.reject(interruption()),
    });
    await inbox.load();
    await inbox.organize(inboxMessage(inbox.getSnapshot(), 'Hello'), {
      kind: 'archive',
      destination: 'Archive',
    });
    imap.expunge('INBOX', uid);
    await inbox.load();
    expect(ready(inbox.getSnapshot())).toMatchObject({
      pending: 1,
      notice: { kind: 'blocked' },
    });
    expect(imap.server.changes).toStrictEqual([]);
  });

  it.each([
    {
      change: 'another client removed the message',
      external: (imap: ReturnType<typeof organizedServer>, uid: number) => {
        imap.expunge('INBOX', uid);
      },
    },
    {
      change: 'the folder was recreated with a new UIDVALIDITY',
      external: (imap: ReturnType<typeof organizedServer>) => {
        imap.renumber('INBOX');
      },
    },
    {
      change: 'the destination folder was removed',
      external: (imap: ReturnType<typeof organizedServer>) => {
        imap.removeFolder('Archive');
      },
    },
  ])(
    'refuses a change when $change before it was sent, and shows the message as the server has it',
    async ({ external }) => {
      expect.hasAssertions();
      const imap = organizedServer();
      const uid = imap.deliver('INBOX', { subject: 'Hello' });
      const inbox = createImapInbox(imap.native);
      await inbox.load();
      const state = inbox.getSnapshot();
      const message = inboxMessage(state, 'Hello');
      imap.server.failure = 'offline';
      await inbox.organize(message, action(state, message, 'archive'));
      external(imap, uid);
      imap.server.failure = undefined;
      await inbox.load();
      expect(imap.server.changes).toStrictEqual([]);
      expect(ready(inbox.getSnapshot())).toMatchObject({
        pending: 0,
        notice: { kind: 'rejected', action: { kind: 'archive' } },
        undo: false,
      });
      await inbox.load();
      expect(imap.server.changes).toStrictEqual([]);
    },
  );
});

describe('organizing several IMAP messages at once', () => {
  it('saves one change per message behind pending ones, sends them in order, and one Undo moves every message back', async () => {
    /* oxlint-disable vitest/max-expects -- One journey proves each step of the batch's life. */
    expect.hasAssertions();
    const imap = organizedServer();
    const keptUid = imap.deliver('INBOX', { subject: 'Kept' });
    const uids = ['First', 'Second', 'Third'].map((subject) =>
      imap.deliver('INBOX', { subject }),
    );
    const inbox = createImapInbox(imap.native);
    await inbox.load();
    // The server cannot be reached: an earlier change waits, and the batch is saved behind it.
    imap.server.failure = 'offline';
    await inbox.organize(inboxMessage(inbox.getSnapshot(), 'Kept'), {
      kind: 'star',
    });
    const batch = ['Third', 'First', 'Second'].map((subject) =>
      inboxMessage(inbox.getSnapshot(), subject),
    );
    const archive = action(inbox.getSnapshot(), first(batch), 'archive');
    const archiving = inbox.organizeAll(batch, archive);
    expect(subjects(inbox.getSnapshot())).toStrictEqual(['Kept']);
    expect(ready(inbox.getSnapshot()).notice).toStrictEqual({
      kind: 'done',
      action: archive,
      message: first(batch),
      batch,
      undoable: true,
    });
    await archiving;
    expect(ready(inbox.getSnapshot())).toMatchObject({
      pending: 4,
      undo: true,
    });

    // The server receives each message's own move, in order, behind the earlier change.
    imap.server.failure = undefined;
    await inbox.load();
    const [firstUid, secondUid, thirdUid] = uids;
    expect(imap.server.changes).toStrictEqual([
      `flag INBOX ${keptUid}`,
      ...[thirdUid, firstUid, secondUid].map(
        (uid) => `move INBOX ${uid} Archive`,
      ),
    ]);
    expect(ready(inbox.getSnapshot())).toMatchObject({
      pending: 0,
      undo: true,
    });

    // One Undo moves each message back from where the server put it, and offers no Undo of its own.
    await inbox.undo();
    expect(imap.server.changes.slice(4)).toStrictEqual(
      ['1', '2', '3'].map((uid) => `move Archive ${uid} INBOX`),
    );
    expect(subjects(inbox.getSnapshot()).toSorted()).toStrictEqual([
      'First',
      'Kept',
      'Second',
      'Third',
    ]);
    expect(ready(inbox.getSnapshot())).toMatchObject({
      pending: 0,
      notice: {
        kind: 'done',
        action: { kind: 'restore' },
        batch: ['Third', 'First', 'Second'].map((subject) => ({ subject })),
        undoing: true,
      },
      undo: false,
    });
    await inbox.undo();
    expect(imap.server.changes).toHaveLength(7);
  });
  /* oxlint-enable vitest/max-expects */

  it('withdraws the moves the server has not received and moves back the ones it applied', async () => {
    expect.hasAssertions();
    const imap = organizedServer();
    const uids = ['First', 'Second', 'Third'].map((subject) =>
      imap.deliver('INBOX', { subject }),
    );
    // The connection drops once the server applied the first move.
    const drops = ['offline'];
    const inbox = createImapInbox({
      ...imap.native,
      imapMove: async (...args) => {
        const moved = await imap.native.imapMove(...args);
        imap.server.failure ??= drops.shift();
        return moved;
      },
    });
    await inbox.load();
    const batch = ['First', 'Second', 'Third'].map((subject) =>
      inboxMessage(inbox.getSnapshot(), subject),
    );
    await inbox.organizeAll(
      batch,
      action(inbox.getSnapshot(), first(batch), 'trash'),
    );
    expect(ready(inbox.getSnapshot())).toMatchObject({
      pending: 2,
      undo: true,
    });
    await inbox.undo();
    imap.server.failure = undefined;
    await inbox.load();
    expect(imap.server.changes).toStrictEqual([
      `move INBOX ${uids[0]} Deleted Messages`,
      'move Deleted Messages 1 INBOX',
    ]);
    expect(subjects(inbox.getSnapshot()).toSorted()).toStrictEqual([
      'First',
      'Second',
      'Third',
    ]);
    expect(ready(inbox.getSnapshot())).toMatchObject({
      pending: 0,
      notice: { action: { kind: 'restore' }, undoing: true },
      undo: false,
    });
  });

  it('sends neither the withdrawn moves nor the moves back while their save fails', async () => {
    expect.hasAssertions();
    const imap = organizedServer();
    const uid = imap.deliver('INBOX', { subject: 'First' });
    imap.deliver('INBOX', { subject: 'Second' });
    const drops = ['offline'];
    const recovery = failingRecovery(imap);
    const inbox = createImapInbox({
      ...imap.native,
      commitMailbox: recovery.commitMailbox,
      imapMove: async (...args) => {
        const moved = await imap.native.imapMove(...args);
        imap.server.failure ??= drops.shift();
        return moved;
      },
    });
    await inbox.load();
    const batch = ['First', 'Second'].map((subject) =>
      inboxMessage(inbox.getSnapshot(), subject),
    );
    await inbox.organizeAll(
      batch,
      action(inbox.getSnapshot(), first(batch), 'archive'),
    );
    imap.server.failure = undefined;
    recovery.fail('unavailable');
    await inbox.undo();
    expect(imap.server.changes).toStrictEqual([`move INBOX ${uid} Archive`]);
    // The next save keeps both, so only the move back reaches the server.
    await inbox.load();
    expect(imap.server.changes).toStrictEqual([
      `move INBOX ${uid} Archive`,
      'move Archive 1 INBOX',
    ]);
    expect(subjects(inbox.getSnapshot()).toSorted()).toStrictEqual([
      'First',
      'Second',
    ]);
    expect(ready(inbox.getSnapshot()).pending).toBe(0);
  });

  it('keeps withdrawn moves pending until their save succeeds', async () => {
    expect.hasAssertions();
    const imap = organizedServer();
    imap.deliver('INBOX', { subject: 'First' });
    imap.deliver('INBOX', { subject: 'Second' });
    const recovery = failingRecovery(imap);
    const inbox = createImapInbox({
      ...imap.native,
      commitMailbox: recovery.commitMailbox,
    });
    await inbox.load();
    imap.server.failure = 'offline';
    const batch = ['First', 'Second'].map((subject) =>
      inboxMessage(inbox.getSnapshot(), subject),
    );
    await inbox.organizeAll(
      batch,
      action(inbox.getSnapshot(), first(batch), 'archive'),
    );
    recovery.fail('unavailable');
    await inbox.undo();
    expect(ready(inbox.getSnapshot()).pending).toBe(2);
    imap.server.failure = undefined;
    await inbox.load();
    expect(imap.server.changes).toStrictEqual([]);
    expect(subjects(inbox.getSnapshot()).toSorted()).toStrictEqual([
      'First',
      'Second',
    ]);
    expect(ready(inbox.getSnapshot()).pending).toBe(0);
  });

  it('settles the other messages of a batch when the server refuses one', async () => {
    expect.hasAssertions();
    const imap = organizedServer();
    const [firstUid, secondUid, thirdUid] = ['First', 'Second', 'Third'].map(
      (subject) => imap.deliver('INBOX', { subject }),
    );
    const inbox = createImapInbox({
      ...imap.native,
      imapMove: async (scope, request) =>
        // oxlint-disable-next-line vitest/no-conditional-in-test -- The server refuses only the middle message's move.
        request.uid === secondUid
          ? Promise.reject(
              Object.assign(new Error('Refused'), { code: 'imap-rejected' }),
            )
          : imap.native.imapMove(scope, request),
    });
    await inbox.load();
    const batch = ['First', 'Second', 'Third'].map((subject) =>
      inboxMessage(inbox.getSnapshot(), subject),
    );
    await inbox.organizeAll(
      batch,
      action(inbox.getSnapshot(), first(batch), 'archive'),
    );
    await inbox.load();
    expect(imap.server.changes).toStrictEqual([
      `move INBOX ${firstUid} Archive`,
      `move INBOX ${thirdUid} Archive`,
    ]);
    expect(subjects(inbox.getSnapshot())).toStrictEqual(['Second']);
    expect(ready(inbox.getSnapshot())).toMatchObject({
      pending: 0,
      notice: {
        kind: 'rejected',
        action: { kind: 'archive' },
        message: { subject: 'Second' },
      },
      undo: false,
    });
  });

  it('moves a batch back to Spam on Undo of Not Spam', async () => {
    expect.hasAssertions();
    const imap = organizedServer();
    imap.deliver('Junk', { subject: 'Seed catalogue' });
    imap.deliver('Junk', { subject: 'Garden offer' });
    const inbox = createImapInbox(imap.native);
    await inbox.load();
    await inbox.openFolder('Junk');
    const spam = folderMessages(inbox.folder('Junk'));
    await inbox.organizeAll(
      spam,
      action(inbox.getSnapshot(), first(spam), 'restore'),
    );
    expect(folderMessages(inbox.folder('Junk'))).toStrictEqual([]);
    expect(ready(inbox.getSnapshot()).undo).toBe(true);
    await inbox.undo();
    expect(
      folderMessages(inbox.folder('Junk'))
        .map(({ subject }) => subject)
        .toSorted(),
    ).toStrictEqual(['Garden offer', 'Seed catalogue']);
    expect(subjects(inbox.getSnapshot())).toStrictEqual([]);
  });

  it('changes nothing for no messages or once the Inbox is forgotten', async () => {
    expect.hasAssertions();
    const imap = organizedServer();
    imap.deliver('INBOX', { subject: 'Hello' });
    const inbox = createImapInbox(imap.native);
    await inbox.load();
    const hello = inboxMessage(inbox.getSnapshot(), 'Hello');
    const archive = action(inbox.getSnapshot(), hello, 'archive');
    await inbox.organizeAll([], archive);
    expect(ready(inbox.getSnapshot())).toMatchObject({
      pending: 0,
      undo: false,
    });
    expect(ready(inbox.getSnapshot())).not.toHaveProperty('notice');
    inbox.forget();
    await inbox.organizeAll([hello], archive);
    expect(imap.server.changes).toStrictEqual([]);
  });
});

describe('searching IMAP mail at the server', () => {
  it('asks the Inbox first, leaves out Trash and Spam, and bounds the folders it asks about', () => {
    expect.hasAssertions();
    const folder = (name: string, roles: string[] = []) => ({
      name,
      roles,
      selectable: true,
    });
    expect(
      searchedFolders([
        folder('Projects'),
        folder('INBOX', ['inbox']),
        folder('Trash', ['trash']),
        folder('Sent', ['sent']),
        folder('Junk', ['junk']),
        { ...folder('Parent'), selectable: false },
      ]),
    ).toStrictEqual(['INBOX', 'Sent', 'Projects']);
  });

  it('offers no move back to the Inbox from the Inbox chosen as Trash', async () => {
    expect.hasAssertions();
    const imap = createSyntheticImap();
    imap.deliver('INBOX', { subject: 'Kept' });
    const inbox = createImapInbox(imap.native, { chosen: { trash: 'INBOX' } });
    await inbox.load();
    const message = first(folderMessages(inbox.folder('INBOX')));
    expect(
      imapQuickActions(t, message, ready(inbox.getSnapshot())).map(
        ({ action: change }) => change,
      ),
    ).toStrictEqual([{ kind: 'read' }, { kind: 'star' }]);
  });

  it('leaves the Inbox out of search when it is chosen as Spam', async () => {
    expect.hasAssertions();
    const imap = createSyntheticImap();
    imap.addFolder('Projects');
    imap.deliver('INBOX', { subject: 'Invoice in Spam' });
    imap.deliver('Projects', { subject: 'Project invoice' });
    const inbox = createImapInbox(imap.native);
    try {
      await inbox.load();
      const mailboxes = [{ id: 'imap', profile: 'default', inbox }];
      const scope = { profile: 'default' };
      const search = createGmailSearch(mailboxes, 'invoice', scope);
      await search.search();
      expect(search.getSnapshot().found?.results).toHaveLength(2);
      await inbox.load();
      expect(search.matches(mailboxes, 'invoice', scope)).toBe(true);
      inbox.choose({ junk: 'INBOX' });
      expect(search.matches(mailboxes, 'invoice', scope)).toBe(false);
      expect(
        foundMessages(await inbox.searchGmail('invoice')).map(
          ({ subject }) => subject,
        ),
      ).toStrictEqual(['Project invoice']);
    } finally {
      inbox.forget();
    }
  });

  it('applies a changed Spam choice to an in-flight search and reports newly searchable folders as missing', async () => {
    expect.hasAssertions();
    const imap = createSyntheticImap();
    imap.addFolder('Projects');
    imap.deliver('INBOX', { subject: 'Inbox invoice' });
    imap.deliver('Projects', { subject: 'Project invoice' });
    const entered = Promise.withResolvers<undefined>();
    const release = Promise.withResolvers<undefined>();
    const inbox = createImapInbox({
      ...imap.native,
      imapSearch: async (...args) => {
        entered.resolve(undefined);
        await release.promise;
        return imap.native.imapSearch(...args);
      },
    });
    try {
      await inbox.load();
      inbox.choose({ junk: 'INBOX' });
      const searching = inbox.searchGmail('invoice');
      await entered.promise;
      inbox.choose({ junk: 'Projects' });
      release.resolve(undefined);
      await expect(searching).resolves.toStrictEqual({
        kind: 'found',
        messages: [],
        limited: true,
      });
      expect(
        foundMessages(await inbox.searchGmail('invoice')).map(
          ({ subject }) => subject,
        ),
      ).toStrictEqual(['Inbox invoice']);
    } finally {
      release.resolve(undefined);
      inbox.forget();
    }
  });

  it('keeps a result moved during a search out of that search', async () => {
    expect.hasAssertions();
    const imap = createSyntheticImap();
    imap.addFolder('Trash', ['trash']);
    imap.deliver('INBOX', { subject: 'Invoice to trash' });
    const reading = Promise.withResolvers<undefined>();
    const release = Promise.withResolvers<undefined>();
    let holding = false;
    const inbox = createImapInbox({
      ...imap.native,
      imapEnvelopes: async (...args) => {
        const envelopes = await imap.native.imapEnvelopes(...args);
        // oxlint-disable-next-line vitest/no-conditional-in-test -- Only the second search waits.
        if (holding) {
          holding = false;
          reading.resolve(undefined);
          await release.promise;
        }
        return envelopes;
      },
    });
    try {
      await inbox.load();
      const [result] = foundMessages(await inbox.searchGmail('invoice'));
      assert.ok(result);
      holding = true;
      const searching = inbox.searchGmail('invoice');
      await reading.promise;
      await inbox.organize(result, { kind: 'trash', destination: 'Trash' });
      release.resolve(undefined);
      expect(foundMessages(await searching)).toStrictEqual([]);
      expect(ready(inbox.getSnapshot()).found).toBeUndefined();
    } finally {
      release.resolve(undefined);
      inbox.forget();
    }
  });

  it('keeps a result the server moved during a search out of that search before the move is saved', async () => {
    expect.hasAssertions();
    const imap = createSyntheticImap();
    imap.addFolder('Trash', ['trash']);
    imap.deliver('INBOX', { subject: 'Invoice to trash' });
    const reading = Promise.withResolvers<undefined>();
    const release = Promise.withResolvers<undefined>();
    const saving = Promise.withResolvers<undefined>();
    const save = Promise.withResolvers<undefined>();
    let holding = false;
    let moved = false;
    const inbox = createImapInbox({
      ...imap.native,
      imapEnvelopes: async (...args) => {
        const envelopes = await imap.native.imapEnvelopes(...args);
        // oxlint-disable-next-line vitest/no-conditional-in-test -- Only the second search waits.
        if (holding) {
          holding = false;
          reading.resolve(undefined);
          await release.promise;
        }
        return envelopes;
      },
      imapMove: async (...args) => {
        const answer = await imap.native.imapMove(...args);
        moved = true;
        return answer;
      },
      commitMailbox: async (...args) => {
        // oxlint-disable-next-line vitest/no-conditional-in-test -- Only saving the move waits.
        if (moved) {
          saving.resolve(undefined);
          await save.promise;
        }
        return imap.native.commitMailbox(...args);
      },
    });
    try {
      await inbox.load();
      const [result] = foundMessages(await inbox.searchGmail('invoice'));
      assert.ok(result);
      holding = true;
      const searching = inbox.searchGmail('invoice');
      await reading.promise;
      const organizing = inbox.organize(result, {
        kind: 'trash',
        destination: 'Trash',
      });
      await saving.promise;
      release.resolve(undefined);
      expect(foundMessages(await searching)).toStrictEqual([]);
      save.resolve(undefined);
      await organizing;
    } finally {
      release.resolve(undefined);
      save.resolve(undefined);
      inbox.forget();
    }
  });

  it('keeps a move the server confirmed out of a search answering while the session closes', async () => {
    expect.hasAssertions();
    const imap = createSyntheticImap();
    imap.addFolder('Trash', ['trash']);
    imap.deliver('INBOX', { subject: 'Invoice to trash' });
    const reading = Promise.withResolvers<undefined>();
    const release = Promise.withResolvers<undefined>();
    const closing = Promise.withResolvers<undefined>();
    const close = Promise.withResolvers<undefined>();
    let holding = false;
    let moved = false;
    const inbox = createImapInbox({
      ...imap.native,
      imapEnvelopes: async (...args) => {
        const envelopes = await imap.native.imapEnvelopes(...args);
        // oxlint-disable-next-line vitest/no-conditional-in-test -- Only the second search waits.
        if (holding) {
          holding = false;
          reading.resolve(undefined);
          await release.promise;
        }
        return envelopes;
      },
      imapMove: async (...args) => {
        const answer = await imap.native.imapMove(...args);
        moved = true;
        return answer;
      },
      imapClose: async (...args) => {
        // oxlint-disable-next-line vitest/no-conditional-in-test -- Only the move's session waits.
        if (moved) {
          moved = false;
          closing.resolve(undefined);
          await close.promise;
        }
        return imap.native.imapClose(...args);
      },
    });
    try {
      await inbox.load();
      const [result] = foundMessages(await inbox.searchGmail('invoice'));
      assert.ok(result);
      holding = true;
      const searching = inbox.searchGmail('invoice');
      await reading.promise;
      const organizing = inbox.organize(result, {
        kind: 'trash',
        destination: 'Trash',
      });
      await closing.promise;
      release.resolve(undefined);
      expect(foundMessages(await searching)).toStrictEqual([]);
      close.resolve(undefined);
      await organizing;
    } finally {
      release.resolve(undefined);
      close.resolve(undefined);
      inbox.forget();
    }
  });

  it('keeps the read state the server confirmed when an older search answers afterwards', async () => {
    expect.hasAssertions();
    const imap = createSyntheticImap();
    imap.addFolder('Cases', ['archive']);
    imap.deliver('Cases', { subject: 'Invoice to mark read' });
    const reading = Promise.withResolvers<undefined>();
    const release = Promise.withResolvers<undefined>();
    let holding = false;
    const inbox = createImapInbox({
      ...imap.native,
      imapEnvelopes: async (...args) => {
        const envelopes = await imap.native.imapEnvelopes(...args);
        // oxlint-disable-next-line vitest/no-conditional-in-test -- Only the second search waits.
        if (holding) {
          holding = false;
          reading.resolve(undefined);
          await release.promise;
        }
        return envelopes;
      },
    });
    try {
      await inbox.load();
      const [result] = foundMessages(await inbox.searchGmail('invoice'));
      assert.ok(result);
      expect(result.unread).toBe(true);
      holding = true;
      const searching = inbox.searchGmail('invoice');
      await reading.promise;
      await inbox.organize(result, { kind: 'read' });
      release.resolve(undefined);
      expect(
        foundMessages(await searching).map(({ unread }) => unread),
      ).toStrictEqual([false]);
      expect(ready(inbox.getSnapshot()).found?.[0]?.unread).toBe(false);
    } finally {
      release.resolve(undefined);
      inbox.forget();
    }
  });

  it('keeps each flag the server confirmed when an older search answers afterwards', async () => {
    expect.hasAssertions();
    const imap = createSyntheticImap();
    imap.addFolder('Cases', ['archive']);
    imap.deliver('Cases', { subject: 'Invoice to mark read and star' });
    const reading = Promise.withResolvers<undefined>();
    const release = Promise.withResolvers<undefined>();
    let holding = false;
    const inbox = createImapInbox({
      ...imap.native,
      imapEnvelopes: async (...args) => {
        const envelopes = await imap.native.imapEnvelopes(...args);
        // oxlint-disable-next-line vitest/no-conditional-in-test -- Only the second search waits.
        if (holding) {
          holding = false;
          reading.resolve(undefined);
          await release.promise;
        }
        return envelopes;
      },
    });
    try {
      await inbox.load();
      const [result] = foundMessages(await inbox.searchGmail('invoice'));
      assert.ok(result);
      holding = true;
      const searching = inbox.searchGmail('invoice');
      await reading.promise;
      // Both changes come from the same unread row.
      await Promise.all([
        inbox.organize(result, { kind: 'read' }),
        inbox.organize(result, { kind: 'star' }),
      ]);
      release.resolve(undefined);
      const flags = ({ unread, flagged }: ImapMessage) => ({ unread, flagged });
      expect(foundMessages(await searching).map(flags)).toStrictEqual([
        { unread: false, flagged: true },
      ]);
      expect(ready(inbox.getSnapshot()).found?.map(flags)).toStrictEqual([
        { unread: false, flagged: true },
      ]);
    } finally {
      release.resolve(undefined);
      inbox.forget();
    }
  });

  it('shows a flag change to a search result at once, before the server confirms it', async () => {
    expect.hasAssertions();
    const imap = organizedServer();
    imap.deliver('Projects', { subject: 'Invoice found only by search' });
    let offline = true;
    const inbox = createImapInbox({
      ...imap.native,
      imapStore: async (...args) => {
        // oxlint-disable-next-line vitest/no-conditional-in-test -- The connection returns later.
        if (offline) {
          throw Object.assign(new Error('Offline'), { code: 'offline' });
        }
        return imap.native.imapStore(...args);
      },
    });
    try {
      await inbox.load();
      const result = first(foundMessages(await inbox.searchGmail('invoice')));
      await inbox.organize(result, { kind: 'read' });
      const waiting = ready(inbox.getSnapshot());
      expect(waiting.pending).toBe(1);
      expect(waiting.found?.map(({ unread }) => unread)).toStrictEqual([false]);
      expect(imap.server.changes).toStrictEqual([]);
      offline = false;
      await inbox.load();
      expect(ready(inbox.getSnapshot()).found?.[0]?.unread).toBe(false);
      expect(imap.server.changes).toHaveLength(1);
    } finally {
      inbox.forget();
    }
  });

  it('leaves the last owner’s results out of an open search once the Inbox opens another owner’s mailbox', async () => {
    expect.hasAssertions();
    const before = createSyntheticImap();
    const after = createSyntheticImap();
    before.cache.owner = 'before';
    after.cache.owner = 'after';
    after.cache.generation = 'generation-2';
    before.addFolder('Cases', ['archive']);
    after.addFolder('Cases', ['archive']);
    before.deliver('Cases', { subject: 'Invoice for the last owner' });
    after.deliver('Cases', { subject: 'Receipt for the next owner' });
    let server = before;
    const inbox = createImapInbox(
      new Proxy(before.native, {
        get: (_native, method: keyof typeof before.native) =>
          server.native[method],
      }),
    );
    try {
      await inbox.load();
      const search = createGmailSearch(
        [{ id: 'imap', profile: 'default', inbox }],
        'invoice',
        { profile: 'default' },
      );
      const stop = search.subscribe(() => undefined);
      await search.search();
      expect(search.getSnapshot().found?.results).toHaveLength(1);
      server = after;
      await inbox.load();
      expect(ready(inbox.getSnapshot()).found).toBeUndefined();
      expect(search.getSnapshot().found?.results).toStrictEqual([]);
      stop();
    } finally {
      inbox.forget();
    }
  });

  it('never organizes a search result of a connection that since changed owner', async () => {
    expect.hasAssertions();
    const imap = organizedServer();
    imap.deliver('Projects', { subject: 'Invoice found by search' });
    let account = 'before';
    const changed = new Set<() => void>();
    const mailboxes = createMailboxes(
      syntheticConnections({}, { 'imap-connection': imap.native }),
      {
        getSnapshot: () => ({
          busy: false,
          failed: false,
          snapshot: {
            kind: 'connected',
            productAccountId: account,
            signInProvider: 'apple' as const,
            mailboxes: JSON.stringify([
              {
                id: 'imap-connection',
                address: 'alex@example.invalid',
                provider: 'imap',
                imap: {
                  host: 'imap.example.invalid',
                  port: 993,
                  username: 'alex',
                },
                state: 'connected',
              },
            ]),
          },
        }),
        subscribe: (listener) => {
          changed.add(listener);
          return () => changed.delete(listener);
        },
      },
    );
    await mailboxes.load();
    const before = imapInbox(mailboxes);
    const result = first(foundMessages(await before.searchGmail('invoice')));
    account = 'after';
    for (const listener of changed) {
      listener();
    }
    const after = imapInbox(mailboxes);
    expect(after).not.toBe(before);
    await before.organize(result, { kind: 'read' });
    expect(imap.server.changes).toStrictEqual([]);
  });

  it('drops a result the server no longer has from the open search, keeping the rest', async () => {
    expect.hasAssertions();
    const imap = organizedServer();
    imap.deliver('Projects', {
      subject: 'Invoice gone',
      received: Date.UTC(2020, 0, 3),
    });
    imap.deliver('Projects', {
      subject: 'Invoice kept',
      received: Date.UTC(2020, 0, 2),
    });
    const inbox = createImapInbox(imap.native);
    try {
      await inbox.load();
      const search = createGmailSearch(
        [{ id: 'imap', profile: 'default', inbox }],
        'invoice',
        { profile: 'default' },
      );
      const stop = search.subscribe(() => undefined);
      await search.search();
      const subjects = () =>
        search
          .getSnapshot()
          .found?.results.map(({ message }) => message.subject);
      expect(subjects()).toStrictEqual(['Invoice gone', 'Invoice kept']);
      const gone = first(
        foundMessages(await inbox.searchGmail('Invoice gone')),
      );
      imap.expunge('Projects', gone.uid);
      // Another client expunged it, so marking it read finds it absent on the server, while
      // nothing listens to the search; the next listener sees it gone.
      stop();
      await inbox.organize(gone, { kind: 'read' });
      const listening = search.subscribe(() => undefined);
      expect(subjects()).toStrictEqual(['Invoice kept']);
      listening();
    } finally {
      inbox.forget();
    }
  });

  it('keeps an online-only reader’s read state current after the server confirms it', async () => {
    expect.hasAssertions();
    const imap = organizedServer();
    imap.deliver('Projects', { subject: 'Online only' });
    const inbox = createImapInbox(imap.native);
    await inbox.load();
    const result = await inbox.searchGmail('Online only');
    const message = first(foundMessages(result));
    await inbox.organize(message, { kind: 'read' });
    expect(inbox.message(message.id)?.unread).toBe(false);
    await inbox.organize(message, { kind: 'unread' });
    expect(inbox.message(message.id)?.unread).toBe(true);
  });

  it('lists every searched folder newest first, says when folders were left out, and opens results without saving them', async () => {
    expect.hasAssertions();
    const imap = organizedServer();
    imap.deliver('INBOX', {
      subject: 'Invoice in Inbox',
      received: Date.UTC(2020, 0, 2),
    });
    imap.deliver('Archive', {
      subject: 'Archived invoice',
      received: Date.UTC(2020, 0, 3),
    });
    imap.deliver('Deleted Messages', { subject: 'Deleted invoice' });
    for (let index = 0; index < 50; index += 1) {
      imap.addFolder(`Folder ${index}`);
    }
    const inbox = createImapInbox(imap.native);
    await inbox.load();
    const page = await inbox.searchGmail('invoice');
    expect(page).toMatchObject({ kind: 'found', limited: true });
    const messages = foundMessages(page);
    expect(messages.map(({ subject }) => subject)).toStrictEqual([
      'Archived invoice',
      'Invoice in Inbox',
    ]);
    const archived = first(messages);
    expect(inbox.message(archived.id)).toStrictEqual(archived);
    const release = inbox.retainMessage(archived.id);
    await inbox.readMessage(archived.id);
    release();
    expect(imap.bodies.size).toBe(0);

    imap.server.failure = 'offline';
    await expect(inbox.searchGmail('invoice')).resolves.toStrictEqual({
      kind: 'unavailable',
      reason: 'offline',
    });
  });

  it('searches each folder in one session, skips a folder the server no longer selects, and fails a query the server cannot search', async () => {
    expect.hasAssertions();
    const imap = organizedServer();
    imap.deliver('INBOX', {
      subject: 'Invoice in Inbox',
      received: Date.UTC(2020, 0, 2),
    });
    imap.deliver('Projects', {
      subject: 'Project invoice',
      received: Date.UTC(2020, 0, 3),
    });
    const inbox = createImapInbox(imap.native);
    await inbox.load();
    imap.removeFolder('Archive');
    const opened = vi.spyOn(imap.native, 'imapOpen');
    const page = await inbox.searchGmail('invoice');
    expect(page).toMatchObject({ kind: 'found', limited: true });
    expect(foundMessages(page).map(({ subject }) => subject)).toStrictEqual([
      'Project invoice',
      'Invoice in Inbox',
    ]);
    expect(
      imap.server.reads.filter((read) => read.startsWith('search ')),
    ).toStrictEqual(['search INBOX', 'search Archive', 'search Projects']);

    vi.spyOn(imap.native, 'imapSearch').mockRejectedValueOnce({
      code: 'imap-unsupported',
    });
    await expect(inbox.searchGmail('invoice')).resolves.toStrictEqual({
      kind: 'unavailable',
      reason: 'failed',
    });
    // Each search opened one session and closed it, even after a failure.
    expect([opened.mock.calls.length, imap.server.sessions.size]).toStrictEqual(
      [2, 0],
    );
  });

  it('joins the unified online search beside other mailboxes and reports a limited IMAP search', async () => {
    expect.hasAssertions();
    const imap = organizedServer();
    imap.deliver('INBOX', { subject: 'Invoice' });
    const inbox = createImapInbox(imap.native);
    await inbox.load();
    const mailbox = { id: 'imap-connection', inbox };
    const found = await searchGmail([mailbox], 'invoice');
    expect(found.results.map(({ message }) => message.subject)).toStrictEqual([
      'Invoice',
    ]);
    expect(found.limited).toStrictEqual([]);
    expect(found.next.size).toBe(0);
    // More matches than one folder lists say the search was limited too.
    for (let index = 0; index < 50; index += 1) {
      imap.deliver('INBOX', { subject: `Invoice ${index}` });
    }
    const more = await searchGmail([mailbox], 'invoice');
    expect(more.limited).toStrictEqual([mailbox]);
  });
});

describe('keeping IMAP mail fresh with IDLE', () => {
  const registration = {
    getSnapshot: () => ({
      busy: false,
      failed: false,
      snapshot: {
        kind: 'connected' as const,
        productAccountId: 'account',
        signInProvider: 'apple' as const,
        mailboxes: JSON.stringify([
          {
            id: 'imap-connection',
            address: 'alex@example.invalid',
            provider: 'imap',
            imap: { host: 'imap.example.invalid', port: 993, username: 'alex' },
            state: 'connected',
          },
        ]),
      },
    }),
    subscribe: () => () => undefined,
  };

  it('reads the Inbox again when the server reports a change while watched, and stops waiting when unwatched', async () => {
    expect.hasAssertions();
    const imap = createSyntheticImap();
    const mailboxes = createMailboxes(
      syntheticConnections({}, { 'imap-connection': imap.native }),
      registration,
    );
    await mailboxes.load();
    const stop = mailboxes.watch();
    await vi.waitFor(() => {
      expect(imap.idling()).toBe(1);
    });
    imap.deliver('INBOX', { subject: 'Arrived' });
    imap.notify();
    const inbox = imapInbox(mailboxes);
    await vi.waitFor(() => {
      expect(subjects(inbox.getSnapshot())).toStrictEqual(['Arrived']);
    });
    await vi.waitFor(() => {
      expect(imap.idling()).toBe(1);
    });
    stop();
    imap.notify([]);
    await sleep(20);
    expect(imap.idling()).toBe(0);
  });

  it('reconnects after an IDLE interruption and catches up subsequent external mail', async () => {
    expect.hasAssertions();
    vi.useFakeTimers();
    const imap = createSyntheticImap();
    const inbox = createImapInbox({
      ...imap.native,
      imapIdle: interruptIdle(imap.native),
    });
    let stop: (() => void) | undefined = undefined;
    try {
      await inbox.load();
      stop = inbox.watch();
      await vi.advanceTimersByTimeAsync(0);
      expect(imap.idling()).toBe(0);
      await vi.advanceTimersByTimeAsync(5000);
      expect(imap.idling()).toBe(1);
      imap.deliver('INBOX', { subject: 'After reconnect' });
      imap.notify();
      await vi.advanceTimersByTimeAsync(0);
      expect(subjects(inbox.getSnapshot())).toStrictEqual(['After reconnect']);
    } finally {
      stop?.();
      imap.notify([]);
      inbox.forget();
      vi.useRealTimers();
    }
  });

  it('waits on through events that are neither a change nor a closing connection, in one session', async () => {
    expect.hasAssertions();
    const imap = createSyntheticImap();
    const inbox = createImapInbox(imap.native);
    await inbox.load();
    const stop = inbox.watch();
    try {
      await vi.waitFor(() => {
        expect(imap.idling()).toBe(1);
      });
      const [session] = imap.server.sessions;
      imap.deliver('INBOX', { subject: 'Not yet read' });
      imap.notify(['recent', 'flags', 'alert', 'capability']);
      await vi.waitFor(() => {
        expect(imap.idling()).toBe(1);
      });
      expect([...imap.server.sessions]).toStrictEqual([session]);
      expect(subjects(inbox.getSnapshot())).toStrictEqual([]);
      imap.notify(['recent', 'exists']);
      await vi.waitFor(() => {
        expect(subjects(inbox.getSnapshot())).toStrictEqual(['Not yet read']);
      });
    } finally {
      stop();
      inbox.forget();
    }
  });

  it('pauses when the server closes the connection during IDLE, and closes the session when unwatched', async () => {
    expect.hasAssertions();
    vi.useFakeTimers();
    const imap = createSyntheticImap();
    const inbox = createImapInbox(imap.native);
    const open = () => ({
      idling: imap.idling(),
      sessions: imap.server.sessions.size,
    });
    let stop: (() => void) | undefined = undefined;
    try {
      await inbox.load();
      stop = inbox.watch();
      await vi.advanceTimersByTimeAsync(0);
      expect(open()).toStrictEqual({ idling: 1, sessions: 1 });
      imap.notify(['bye']);
      await vi.advanceTimersByTimeAsync(0);
      expect(open()).toStrictEqual({ idling: 0, sessions: 0 });
      await vi.advanceTimersByTimeAsync(5000);
      expect(open()).toStrictEqual({ idling: 1, sessions: 1 });
      stop();
      stop = undefined;
      await vi.advanceTimersByTimeAsync(0);
      expect(open()).toStrictEqual({ idling: 0, sessions: 0 });
    } finally {
      stop?.();
      inbox.forget();
      vi.useRealTimers();
    }
  });

  it('leaves a server without IDLE to polling and foreground catch-up', async () => {
    expect.hasAssertions();
    const imap = createSyntheticImap();
    imap.server.capabilities = { moves: true, idle: false };
    const inbox = createImapInbox(imap.native);
    await inbox.load();
    const stop = inbox.watch();
    await sleep(20);
    expect(
      imap.server.reads.filter((read) => read.startsWith('idle')),
    ).toStrictEqual([]);
    stop();
  });
});
