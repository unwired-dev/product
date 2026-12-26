import type { ImapInboxState } from '@private-email/mail-core/imap-inbox';

import { createImapInbox } from '@private-email/mail-core/imap-inbox';
import { createMailboxes } from '@private-email/mail-core/mailboxes';
import { syntheticConnections } from '@private-email/mail-core/testing/gmail-mailbox';
import { createSyntheticImap } from '@private-email/mail-core/testing/imap-mailbox';

const now = Date.UTC(2026, 9, 20, 12);
const day = 24 * 60 * 60 * 1000;

const ready = (state: ImapInboxState) => {
  if (state.kind !== 'ready') {
    throw new Error(`Expected a ready IMAP Inbox, received ${state.kind}`);
  }
  return state;
};
const named = (state: ImapInboxState, subject: string) => {
  const message = ready(state).messages.find(
    (candidate) => candidate.subject === subject,
  );
  if (message === undefined) {
    throw new Error(`Expected an Inbox message named ${subject}`);
  }
  return message;
};

const rawWith = (subject: string, headers: string, body: string) =>
  [
    'From: Synthetic Sender <sender@example.invalid>',
    `Subject: ${subject}`,
    'MIME-Version: 1.0',
    headers,
    '',
    body,
  ].join('\r\n');

const withAttachment = rawWith(
  'Invoice attached',
  'Content-Type: multipart/mixed;\r\n boundary="part"',
  [
    '--part',
    'Content-Type: text/plain; charset=utf-8',
    '',
    'The invoice is attached.',
    '--part',
    'Content-Type: application/pdf; name="invoice.pdf"',
    'Content-Disposition: attachment; filename="invoice.pdf"',
    'Content-Transfer-Encoding: base64',
    '',
    'JVBERi0xLjQK',
    '--part--',
  ].join('\r\n'),
);

const rejection = (code: string) =>
  Object.assign(new Error(`Synthetic ${code}`), { code });

// A controlled IMAP Inbox at a fixed instant, with mail inside and outside the recent window.
const recentInbox = () => {
  vi.useFakeTimers({ toFake: ['Date'] });
  vi.setSystemTime(now);
  onTestFinished(() => {
    vi.useRealTimers();
  });
  const imap = createSyntheticImap();
  const uids = {
    plain: imap.deliver('INBOX', {
      subject: 'Plain',
      body: 'Plain body',
      received: now - day,
    }),
    html: imap.deliver('INBOX', {
      subject: 'Styled',
      raw: rawWith(
        'Styled',
        'Content-Type: text/html; charset=utf-8',
        '<p>Styled body</p>',
      ),
      received: now - 2 * day,
    }),
    attached: imap.deliver('INBOX', {
      subject: 'Invoice attached',
      raw: withAttachment,
      received: now - 3 * day,
    }),
    old: imap.deliver('INBOX', {
      subject: 'Old',
      body: 'Old body',
      received: now - 31 * day,
    }),
    future: imap.deliver('INBOX', {
      subject: 'Future',
      body: 'Future body',
      received: now + day,
    }),
  };
  const ids = {
    plain: `7.${uids.plain}.INBOX`,
    html: `7.${uids.html}.INBOX`,
    attached: `7.${uids.attached}.INBOX`,
    old: `7.${uids.old}.INBOX`,
    future: `7.${uids.future}.INBOX`,
  };
  return { imap, uids, ids };
};

// Loads the Inbox and waits for its first prefetch pass to save both bodies and the marker.
const prefetched = async () => {
  const setup = recentInbox();
  const mailboxes = createMailboxes(
    syntheticConnections({}, { 'imap-connection': setup.imap.native }),
    {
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
      subscribe: () => () => undefined,
    },
  );
  onTestFinished(() => {
    for (const { inbox } of mailboxes.getConnections()) {
      inbox.forget();
    }
  });
  await mailboxes.load();
  const [mailbox] = mailboxes.getConnections();
  if (mailbox?.provider !== 'imap') {
    throw new Error('Expected an IMAP connection');
  }
  const { inbox } = mailbox;
  await vi.waitFor(() => {
    expect([...setup.imap.tiers]).toStrictEqual([
      [setup.ids.plain, 'prefetched'],
      [setup.ids.html, 'prefetched'],
      [setup.ids.attached, 'excluded'],
    ]);
  });
  return { ...setup, inbox };
};

describe('imap recent-body prefetch', () => {
  it('keeps history queued while recent-body prefetch owns the speculative lane', async () => {
    expect.hasAssertions();
    const { imap } = recentInbox();
    vi.useFakeTimers();
    const release = Promise.withResolvers<undefined>();
    const requested = Promise.withResolvers<undefined>();
    const read = imap.native.imapHeaders;
    vi.spyOn(imap.native, 'imapHeaders').mockImplementationOnce(
      async (...args) => {
        requested.resolve(undefined);
        await release.promise;
        return read(...args);
      },
    );
    const inbox = createImapInbox(imap.native);
    try {
      const loading = inbox.load();
      await vi.runAllTimersAsync();
      await loading;
      await requested.promise;
      expect(
        imap.server.reads.filter((value) => value.startsWith('history ')),
      ).toStrictEqual([]);

      release.resolve(undefined);
      await vi.runAllTimersAsync();
      expect(ready(inbox.getSnapshot()).history?.complete).toBe(true);
    } finally {
      release.resolve(undefined);
      inbox.forget();
      vi.useRealTimers();
    }
  });

  it.each(['offline', 'imap-refused'])(
    'pauses queued history after prefetch fails with %s until the next synchronization',
    async (code) => {
      expect.hasAssertions();
      const { imap } = recentInbox();
      vi.useFakeTimers();
      const release = Promise.withResolvers<undefined>();
      const requested = Promise.withResolvers<undefined>();
      vi.spyOn(imap.native, 'imapHeaders').mockImplementationOnce(async () => {
        requested.resolve(undefined);
        await release.promise;
        throw rejection(code);
      });
      const inbox = createImapInbox(imap.native);
      try {
        const loading = inbox.load();
        await vi.runAllTimersAsync();
        await loading;
        await requested.promise;
        release.resolve(undefined);
        await vi.runAllTimersAsync();
        expect(
          imap.server.reads.filter((value) => value.startsWith('history ')),
        ).toStrictEqual([]);

        const refreshing = inbox.load();
        await vi.runAllTimersAsync();
        await refreshing;
        expect(ready(inbox.getSnapshot()).history?.complete).toBe(true);
      } finally {
        release.resolve(undefined);
        inbox.forget();
        vi.useRealTimers();
      }
    },
  );

  it('saves recent single-part bodies after synchronization without reading the source of a message with an attachment', async () => {
    expect.hasAssertions();
    const { imap, inbox, uids, ids } = await prefetched();
    // One body-free read chooses the sources; mail outside the 30 days is not read. Historical
    // Metadata Backfill reads only envelopes.
    expect(
      imap.server.reads.filter((read) => !read.startsWith('history ')),
    ).toStrictEqual([
      'login',
      'folders',
      'login',
      'examine INBOX',
      `headers INBOX ${uids.plain},${uids.html},${uids.attached}`,
      `message INBOX ${uids.plain}`,
      `message INBOX ${uids.html}`,
    ]);
    await expect(inbox.savedBodies(Object.values(ids))).resolves.toStrictEqual(
      new Set([ids.plain, ids.html]),
    );
  });

  it.each([
    `filename="report.txt"; filename*=UTF-8''`,
    'filename="=?UTF-8?B?A?="',
  ])(
    'leaves an inline file on demand when its name decodes to nothing: %s',
    async (parameters) => {
      expect.hasAssertions();
      const { imap } = recentInbox();
      const uid = imap.deliver('INBOX', {
        subject: 'Report',
        raw: rawWith(
          'Report',
          `Content-Type: text/plain\r\nContent-Disposition: inline; ${parameters}`,
          'Report file',
        ),
        received: now - 60_000,
      });
      const inbox = createImapInbox(imap.native);
      onTestFinished(() => {
        inbox.forget();
      });
      await inbox.load();
      await vi.waitFor(() => {
        expect(imap.tiers.size).toBe(4);
      });
      expect(imap.tiers.get(`7.${uid}.INBOX`)).toBe('excluded');
      expect(imap.server.reads).not.toContain(`message INBOX ${uid}`);
    },
  );

  it('opens prefetched bodies offline and reads nothing again at the next synchronization', async () => {
    expect.hasAssertions();
    const { imap, inbox, ids } = await prefetched();
    imap.server.failure = 'offline';
    const releases = [ids.plain, ids.html].map((id) => inbox.retainMessage(id));
    await Promise.all([ids.plain, ids.html].map(inbox.readMessage));
    expect(
      [ids.plain, ids.html].map((id) => inbox.messageBody(id)?.kind),
    ).toStrictEqual(['ready', 'ready']);
    for (const release of releases) {
      release();
    }

    // Saved bodies and exclusion markers are not read again; the excluded message still
    // opens on demand and keeps the prefetched tier.
    imap.server.failure = undefined;
    imap.server.reads.length = 0;
    await inbox.load();
    expect(imap.server.reads).toStrictEqual([
      'login',
      'folders',
      'login',
      'examine INBOX',
    ]);
    const release = inbox.retainMessage(ids.attached);
    await inbox.readMessage(ids.attached);
    expect([
      inbox.messageBody(ids.attached)?.kind,
      imap.tiers.get(ids.attached),
    ]).toStrictEqual(['ready', 'prefetched']);
    release();

    // An older on-demand body is protected while open, but retains the opened eviction tier.
    const releaseOld = inbox.retainMessage(ids.old);
    await inbox.readMessage(ids.old);
    expect([
      inbox.messageBody(ids.old)?.kind,
      imap.tiers.get(ids.old),
    ]).toStrictEqual(['ready', 'opened']);
    releaseOld();
  });

  it('pauses while the server cannot be reached or refuses the password, and resumes at the next synchronization', async () => {
    expect.hasAssertions();
    const { imap, ids } = recentInbox();
    const headers = vi
      .spyOn(imap.native, 'imapHeaders')
      .mockRejectedValueOnce(rejection('offline'));
    const inbox = createImapInbox(imap.native);
    onTestFinished(() => inbox.forget());
    await inbox.load();
    // An unreachable server pauses prefetch; the Inbox stays current and nothing is saved.
    await vi.waitFor(() => {
      expect([
        headers.mock.settledResults.map(({ type }) => type),
        imap.bodies.size,
        ready(inbox.getSnapshot()).status,
      ]).toStrictEqual([['rejected'], 0, 'current']);
    });

    const message = vi
      .spyOn(imap.native, 'imapMessage')
      .mockRejectedValueOnce(rejection('imap-refused'));
    await inbox.load();
    await vi.waitFor(() => {
      expect(ready(inbox.getSnapshot()).status).toBe('authentication');
    });
    // The refusal stops the lane before any other message is read.
    expect([message.mock.calls.length, imap.bodies.size]).toStrictEqual([1, 0]);

    await inbox.load();
    await vi.waitFor(() => {
      expect([
        imap.bodies.has(ids.plain),
        imap.bodies.has(ids.html),
        ready(inbox.getSnapshot()).status,
      ]).toStrictEqual([true, true, 'current']);
    });
  });

  it('keeps messages on demand without reading their sources when their header fields are too large to read', async () => {
    expect.hasAssertions();
    const { imap, ids } = recentInbox();
    vi.spyOn(imap.native, 'imapHeaders').mockRejectedValueOnce(
      rejection('too-large'),
    );
    const inbox = createImapInbox(imap.native);
    onTestFinished(() => inbox.forget());
    await inbox.load();
    await vi.waitFor(() => {
      expect([...imap.tiers]).toStrictEqual([
        [ids.plain, 'excluded'],
        [ids.html, 'excluded'],
        [ids.attached, 'excluded'],
      ]);
    });
    expect(
      imap.server.reads.filter((read) => read.startsWith('message ')),
    ).toStrictEqual([]);
  });

  it('shares an in-flight prefetch with an explicit open of the same message', async () => {
    expect.hasAssertions();
    const { imap, uids, ids } = recentInbox();
    const requested = Promise.withResolvers<undefined>();
    const answer = Promise.withResolvers<unknown>();
    const read = imap.native.imapMessage;
    const message = vi
      .spyOn(imap.native, 'imapMessage')
      .mockImplementationOnce(async (...args) => {
        requested.resolve(undefined);
        await answer.promise;
        return read(...args);
      });
    const inbox = createImapInbox(imap.native);
    onTestFinished(() => {
      answer.resolve(undefined);
      inbox.forget();
    });
    await inbox.load();
    await requested.promise;

    const release = inbox.retainMessage(ids.plain);
    const opened = inbox.readMessage(ids.plain);
    answer.resolve(undefined);
    await opened;
    expect(inbox.messageBody(ids.plain)).toMatchObject({ kind: 'ready' });
    expect(
      message.mock.calls.filter(([, request]) => request.uid === uids.plain),
    ).toHaveLength(1);
    release();
  });

  it('preserves bodies opened while the header preflight was pending', async () => {
    expect.hasAssertions();
    const { imap, uids, ids } = recentInbox();
    const last = imap.deliver('INBOX', {
      subject: 'Last selected body',
      body: 'The prefetch pass reached its end.',
      received: now - 4 * day,
    });
    const requested = Promise.withResolvers<undefined>();
    const held = Promise.withResolvers<undefined>();
    const read = imap.native.imapHeaders;
    vi.spyOn(imap.native, 'imapHeaders').mockImplementationOnce(
      async (...args) => {
        const reply = await read(...args);
        requested.resolve(undefined);
        await held.promise;
        return reply;
      },
    );
    const inbox = createImapInbox(imap.native);
    onTestFinished(() => {
      held.resolve(undefined);
      inbox.forget();
    });
    await inbox.load();
    await requested.promise;
    for (const id of [ids.plain, ids.attached]) {
      const release = inbox.retainMessage(id);
      await inbox.readMessage(id);
      release();
    }
    held.resolve(undefined);
    await vi.waitFor(() => {
      expect(imap.bodies.has(`7.${last}.INBOX`)).toBe(true);
    });
    await expect(
      inbox.savedBodies([ids.plain, ids.attached]),
    ).resolves.toStrictEqual(new Set([ids.plain, ids.attached]));
    expect(
      imap.server.reads.filter(
        (request) => request === `message INBOX ${uids.plain}`,
      ),
    ).toHaveLength(1);
  });

  it('retains a prefetch authentication refusal through an overlapping synchronization and its conflict retry', async () => {
    expect.hasAssertions();
    const { imap } = recentInbox();
    const requested = Promise.withResolvers<undefined>();
    const answer = Promise.withResolvers<unknown>();
    vi.spyOn(imap.native, 'imapMessage').mockImplementationOnce(() => {
      requested.resolve(undefined);
      return answer.promise;
    });
    const inbox = createImapInbox(imap.native);
    onTestFinished(() => inbox.forget());
    await inbox.load();
    await requested.promise;
    const synchronizing = Promise.withResolvers<undefined>();
    const synchronized = Promise.withResolvers<undefined>();
    const examine = imap.native.imapExamine;
    vi.spyOn(imap.native, 'imapExamine').mockImplementationOnce(
      async (...args) => {
        synchronizing.resolve(undefined);
        await synchronized.promise;
        return examine(...args);
      },
    );
    onTestFinished(() => synchronized.resolve(undefined));
    const loading = inbox.load();
    await synchronizing.promise;
    answer.reject(rejection('imap-refused'));
    await vi.waitFor(() => {
      expect(ready(inbox.getSnapshot()).status).toBe('authentication');
    });
    // Another writer commits while this synchronization waits, requiring its bounded retry.
    imap.cache.revision += 1;
    synchronized.resolve(undefined);
    await loading;
    expect(ready(inbox.getSnapshot()).status).toBe('authentication');
    await inbox.load();
    expect(ready(inbox.getSnapshot()).status).toBe('current');
  });

  it('protects the current recent bodies when reopening before prefetch starts', async () => {
    expect.hasAssertions();
    const { imap, inbox: previous, ids } = await prefetched();
    previous.forget();
    // Model native reconciliation of an over-budget directory: an unprotected readable
    // body can be evicted, while an older eligible body supplies enough space otherwise.
    const retain = imap.native.retainMessageBodies;
    vi.spyOn(imap.native, 'retainMessageBodies').mockImplementation(
      (scope, kept, protectedIds) => {
        const eligible = [...imap.bodies.keys()].filter(
          (id) => !protectedIds.includes(id),
        );
        for (const id of eligible.slice(0, 1)) {
          imap.bodies.delete(id);
        }
        return retain(scope, kept, protectedIds);
      },
    );
    const headerRead = vi
      .spyOn(imap.native, 'imapHeaders')
      .mockRejectedValue(rejection('offline'));
    const inbox = createImapInbox(imap.native);
    onTestFinished(() => inbox.forget());
    await inbox.load();
    await expect(
      inbox.savedBodies([ids.plain, ids.html]),
    ).resolves.toStrictEqual(new Set([ids.plain, ids.html]));
    expect(headerRead).not.toHaveBeenCalled();
  });

  it('keeps no body a prefetch read before the folder got a new UIDVALIDITY', async () => {
    expect.hasAssertions();
    const { imap } = recentInbox();
    const requested = Promise.withResolvers<undefined>();
    const held = Promise.withResolvers<undefined>();
    const read = imap.native.imapMessage;
    vi.spyOn(imap.native, 'imapMessage').mockImplementationOnce(
      async (...args) => {
        requested.resolve(undefined);
        // The source as read before the folder changed, answered only after it changed.
        const source = await read(...args);
        await held.promise;
        return source;
      },
    );
    const inbox = createImapInbox(imap.native);
    onTestFinished(() => {
      held.resolve(undefined);
      inbox.forget();
    });
    await inbox.load();
    await requested.promise;
    imap.renumber('INBOX');
    await inbox.load();
    held.resolve(undefined);

    const plain = named(inbox.getSnapshot(), 'Plain');
    expect(plain.uidValidity).toBe(8);
    await vi.waitFor(() => {
      expect(imap.bodies.has(plain.id)).toBe(true);
    });
    expect([...imap.bodies.keys()].every((id) => id.startsWith('8.'))).toBe(
      true,
    );
  });

  it('keeps no stale prefetched body after another store commits a new UIDVALIDITY', async () => {
    expect.hasAssertions();
    const { imap, ids } = recentInbox();
    const requested = Promise.withResolvers<undefined>();
    const held = Promise.withResolvers<undefined>();
    const read = imap.native.imapMessage;
    vi.spyOn(imap.native, 'imapMessage').mockImplementationOnce(
      async (...args) => {
        const reply = await read(...args);
        requested.resolve(undefined);
        await held.promise;
        return reply;
      },
    );
    const inbox = createImapInbox(imap.native);
    const other = createImapInbox(imap.native);
    onTestFinished(() => {
      held.resolve(undefined);
      inbox.forget();
      other.forget();
    });
    await inbox.load();
    await requested.promise;
    const release = inbox.retainMessage(ids.plain);
    const opening = inbox.readMessage(ids.plain);
    imap.renumber('INBOX');
    await other.load();
    held.resolve(undefined);
    await opening;
    release();
    expect(imap.bodies.has(ids.plain)).toBe(false);
  });
});
