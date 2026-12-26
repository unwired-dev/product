import type {
  MailboxConnection,
  MailProvider,
} from '@private-email/mail-core/registration';
import type { ReactNode } from 'react';

import { createImapInbox } from '@private-email/mail-core/imap-inbox';
import { createInboxStore } from '@private-email/mail-core/inbox-store';
import { createSyntheticGmail } from '@private-email/mail-core/testing/gmail-mailbox';
import { createSyntheticGraph } from '@private-email/mail-core/testing/graph-mailbox';
import { createSyntheticImap } from '@private-email/mail-core/testing/imap-mailbox';
import { act, fireEvent, render, screen } from '@testing-library/react-native';
import { AccessibilityInfo, Dimensions, View } from 'react-native';

import { ImapMessageBody } from '../src/imap-message-body.tsx';
import { OpenMessageContext } from '../src/invitation.tsx';
import { InboxProvider, MailboxScope, ProfileScope } from '../src/mailbox.tsx';
import { GmailMessageBody } from '../src/message-body.tsx';
import { AccountContext } from '../src/registration-gate.tsx';

// The application callback that a queued native button event would deliver.
const pressHandler = (
  element: Parameters<typeof fireEvent.press>[0],
): (() => void) => {
  let fiber = element.unstable_fiber;
  while (fiber !== null) {
    const handler = fiber.memoizedProps?.onPress;
    if (typeof handler === 'function') {
      return () => {
        handler();
      };
    }
    fiber = fiber.return;
  }
  throw new Error('Expected a rendered press handler');
};

const me = 'alex@example.invalid';
const outlook = 'alex@outlook.com';

const invitation = (attendee: string, extra: readonly string[] = []) =>
  [
    'BEGIN:VCALENDAR',
    'VERSION:2.0',
    'METHOD:REQUEST',
    'BEGIN:VEVENT',
    'UID:roadmap-42@northwind.example',
    'SEQUENCE:0',
    'SUMMARY:Q4 roadmap review',
    'DTSTART:20261106T130000Z',
    'DTEND:20261106T140000Z',
    'LOCATION:Room 4',
    'ORGANIZER;CN=Lena Fischer:mailto:lena@northwind.example',
    `ATTENDEE;CN=Alex;PARTSTAT=NEEDS-ACTION;RSVP=TRUE:mailto:${attendee}`,
    ...extra,
    'END:VEVENT',
    'END:VCALENDAR',
  ].join('\r\n');

// The reader showing a received invitation from a synthetic Gmail mailbox. Only WebKit and the
// SwiftUI controls are substituted.
async function opened(
  calendar: string,
  authorizeMailbox: (connection: string) => Promise<void> = () =>
    Promise.resolve(),
  // Every connected mailbox besides the opened Gmail one, by owning Profile.
  others: ReadonlyArray<
    Readonly<{ provider: MailProvider; address: string; profile: string }>
  > = [],
) {
  const gmail = createSyntheticGmail();
  const id = gmail.deliver({
    from: 'Lena Fischer <lena@northwind.example>',
    subject: 'Invitation: Q4 roadmap review',
    content: {
      text: 'Join us.',
      attachments: [
        {
          filename: 'invite.ics',
          mimeType: 'text/calendar',
          bytes: [...Buffer.from(calendar)],
        },
      ],
    },
  });
  const inbox = createInboxStore(gmail.native);
  await inbox.load();
  return {
    gmail,
    ...(await reader(inbox, id, {
      owner: { provider: 'gmail', address: me },
      authorizeMailbox,
      others,
    })),
  };
}

// The reader showing message `id` of `inbox`, the opened `owner` mailbox.
async function reader(
  inbox: ReturnType<typeof createInboxStore>,
  id: string,
  {
    owner,
    authorizeMailbox = () => Promise.resolve(),
    others = [],
  }: Readonly<{
    owner: Readonly<{ provider: MailProvider; address: string }>;
    authorizeMailbox?: (connection: string) => Promise<void>;
    others?: ReadonlyArray<
      Readonly<{ provider: MailProvider; address: string; profile: string }>
    >;
  }>,
) {
  // The messages the reader's route opened in its place.
  const shown: string[] = [];
  const mailboxes = [{ ...owner, profile: 'default' }, ...others].map(
    (mailbox, index) => ({
      ...mailbox,
      id: index === 0 ? 'gmail-connection' : `connection-${index}`,
      inbox,
      state: inbox.getSnapshot(),
    }),
  );
  const app = await render(
    <AccountContext
      value={{
        mailboxes: [],
        openAccount: () => undefined,
        authorizeMailbox,
        refreshInbox: (load) => load(),
        account: 'synthetic-product-account',
        profiles: [],
        createProfile: () => Promise.resolve(undefined),
        chooseFolders: () => Promise.resolve(true),
      }}>
      <InboxProvider
        mailboxes={{
          getSnapshot: () => mailboxes,
          subscribe: () => () => undefined,
          load: () => Promise.resolve(),
        }}>
        <ProfileScope profile="default">
          <OpenMessageContext
            value={(opened) => {
              shown.push(opened);
            }}>
            <MailboxScope id="gmail-connection">
              <GmailMessageBody
                inbox={inbox}
                id={id}
                connection="gmail-connection"
              />
            </MailboxScope>
          </OpenMessageContext>
        </ProfileScope>
      </InboxProvider>
    </AccountContext>,
  );
  return { inbox, id, app, shown };
}

// The reader showing a meeting request received by a synthetic Outlook.com mailbox.
async function openedOutlook() {
  const graph = createSyntheticGraph({ address: outlook });
  const id = graph.deliver({
    from: { name: 'Lena Fischer', address: 'lena@northwind.example' },
    subject: 'Q4 roadmap review',
    calendar: invitation(outlook),
  });
  const inbox = createInboxStore(graph.native, {
    provider: 'microsoft-graph',
  });
  await inbox.load();
  return {
    graph,
    ...(await reader(inbox, id, {
      owner: { provider: 'microsoft-graph', address: outlook },
    })),
  };
}

// An IMAP invitation for the opened mailbox, whose connection is `connection`. Records where each
// press of a Settings button opens it.
async function openedImap(connection: Partial<MailboxConnection>) {
  const imap = createSyntheticImap({ address: me });
  const uid = imap.deliver('INBOX', {
    subject: 'Invited',
    raw: [
      'From: Lena Fischer <lena@northwind.example>',
      `To: ${me}`,
      'Subject: Invited',
      'MIME-Version: 1.0',
      'Content-Type: multipart/alternative; boundary="alt"',
      '',
      '--alt',
      'Content-Type: text/plain; charset=utf-8',
      '',
      'Invited body',
      '--alt',
      'Content-Type: text/calendar; charset=utf-8',
      '',
      invitation(me),
      '--alt--',
    ].join('\r\n'),
  });
  const inbox = createImapInbox(imap.native);
  await inbox.load();
  const settings: Array<string | undefined> = [];
  const app = await render(
    <AccountContext
      value={{
        mailboxes: [
          {
            id: 'imap-connection',
            provider: 'imap',
            address: me,
            state: 'connected',
            profile: 'default',
            ...connection,
          },
        ],
        openAccount: (destination) => {
          settings.push(destination);
        },
        authorizeMailbox: () => Promise.resolve(),
        refreshInbox: (load) => load(),
        account: 'synthetic-product-account',
        profiles: [],
        createProfile: () => Promise.resolve(undefined),
        chooseFolders: () => Promise.resolve(true),
      }}>
      <ImapMessageBody
        inbox={inbox}
        id={`7.${uid}.INBOX`}
        connection="imap-connection"
      />
    </AccountContext>,
  );
  return { app, settings };
}

// The SwiftUI host that draws an invitation's responses, and the room it has.
const responses = async () => {
  const maybe = await screen.findByRole('button', { name: 'Maybe' });
  let host = maybe.parent;
  while (host !== null && host.props.testID !== 'host') {
    host = host.parent;
  }
  const room = host?.parent;
  if (!host || !room) {
    throw new Error('Expected the responses’ host');
  }
  return { host, room };
};

describe('meeting invitations in the iPhone and iPad reader', () => {
  it('gives the organizer’s own time beneath the When time', async () => {
    expect.hasAssertions();
    // Kiritimati's clock, 14 hours ahead, differs from the fixture's UTC.
    const { app } = await opened(
      invitation('alex@example.invalid')
        .replace(
          'DTSTART:20261106T130000Z',
          'DTSTART;TZID=Pacific/Kiritimati:20261107T030000',
        )
        .replace(
          'DTEND:20261106T140000Z',
          'DTEND;TZID=Pacific/Kiritimati:20261107T040000',
        ),
    );
    try {
      await expect(
        screen.findByText(
          /^Your time \(.+\)\. For Lena in Kiritimati: .*3:00.*4:00.*\.$/u,
        ),
      ).resolves.toBeOnTheScreen();
    } finally {
      await app.unmount();
    }
  });

  it('returns the stacked responses to one row once a smaller text size fits them', async () => {
    expect.hasAssertions();
    const swiftUi =
      jest.requireMock<Record<string, unknown>>('@expo/ui/swift-ui');
    const { Host, VStack } = swiftUi;
    // The native views' measured sizes and column, which the shared mock leaves out.
    Object.assign(swiftUi, {
      Host: ({ children, ...props }: { readonly children: ReactNode }) => (
        <View
          testID="host"
          {...props}>
          {children}
        </View>
      ),
      VStack: ({ children }: { readonly children: ReactNode }) => (
        <View testID="column">{children}</View>
      ),
    });
    const window = Dimensions.get('window');
    const { app } = await opened(invitation(me));
    const resize = (fontScale: number) =>
      act(() => {
        Dimensions.set({ window: { ...window, fontScale } });
      });
    const measure = async (row: number) => {
      const { host } = await responses();
      await fireEvent(host, 'layoutContent', { nativeEvent: { width: row } });
    };
    try {
      await resize(1.35);
      const { room } = await responses();
      await fireEvent(room, 'layout', {
        nativeEvent: { layout: { width: 300 } },
      });
      await measure(340);
      expect(screen.getByTestId('column')).toBeOnTheScreen();
      await resize(1);
      await measure(280);
      expect(screen.queryByTestId('column')).toBeNull();
    } finally {
      await app.unmount();
      Object.assign(swiftUi, { Host, VStack });
      Dimensions.set({ window });
    }
  });

  it('ignores a queued response after the reader closes', async () => {
    expect.hasAssertions();
    const { gmail, app } = await opened(invitation('alex@example.invalid'));
    const staleAccept = pressHandler(
      await screen.findByRole('button', { name: 'Accept' }),
    );
    await app.unmount();
    await act(async () => {
      staleAccept();
    });
    expect(gmail.sends).toHaveLength(0);
  });

  /* oxlint-disable vitest/max-expects -- The journey proves each visible response step. */
  it('sends the chosen response once and shows that Gmail sent it', async () => {
    expect.hasAssertions();
    const announce = jest.spyOn(
      AccessibilityInfo,
      'announceForAccessibilityWithOptions',
    );
    const { gmail, app } = await opened(invitation('alex@example.invalid'));
    try {
      await expect(
        screen.findByText('Invitation from Lena Fischer'),
      ).resolves.toBeOnTheScreen();
      expect(screen.getByText('Q4 roadmap review')).toBeOnTheScreen();
      expect(screen.getByText('Room 4')).toBeOnTheScreen();
      expect(screen.getByText('Not answered yet')).toBeOnTheScreen();
      expect(
        screen.getByText(
          'Your response goes to Lena Fischer from alex@example.invalid.',
        ),
      ).toBeOnTheScreen();
      // Nothing is sent, or announced, before the person chooses.
      expect(gmail.sends).toHaveLength(0);
      expect(announce).not.toHaveBeenCalled();

      await fireEvent.press(screen.getByRole('button', { name: 'Accept' }));
      await expect(screen.findByText('Accepted')).resolves.toBeOnTheScreen();

      expect(gmail.sends).toHaveLength(1);
      expect(announce).toHaveBeenLastCalledWith(
        expect.stringMatching(/^Accepted\. /u),
        { queue: true },
      );
      expect(screen.getByText('Accept')).toBeOnTheScreen();

      await fireEvent.press(screen.getByRole('button', { name: 'Accepted' }));

      expect(gmail.sends).toHaveLength(1);
    } finally {
      announce.mockRestore();
      await app.unmount();
    }
  });

  it('answers an Outlook.com invitation and shows that Outlook.com sent it', async () => {
    expect.hasAssertions();
    const { graph, app } = await openedOutlook();
    try {
      await expect(
        screen.findByText('alex@outlook.com · Outlook.com'),
      ).resolves.toBeOnTheScreen();

      await fireEvent.press(screen.getByRole('button', { name: 'Accept' }));
      await expect(screen.findByText('Accepted')).resolves.toBeOnTheScreen();

      expect(graph.sends).toHaveLength(1);
      expect(
        screen.getByText(
          /^Outlook\.com confirmed it sent your response to Lena Fischer at /u,
        ),
      ).toBeOnTheScreen();
    } finally {
      await app.unmount();
    }
  });

  it('asks for Microsoft permission when Outlook.com refuses the response', async () => {
    expect.hasAssertions();
    const { graph, app } = await openedOutlook();
    try {
      graph.failSend({ status: 403 });
      await fireEvent.press(
        await screen.findByRole('button', { name: 'Accept' }),
      );

      await expect(
        screen.findByText('Outlook.com needs your permission'),
      ).resolves.toBeOnTheScreen();
      expect(
        screen.getByText(
          'Sign in to alex@outlook.com again and allow sending mail. Nothing has been sent.',
        ),
      ).toBeOnTheScreen();
      expect(
        screen.getByRole('button', { name: 'Sign In…' }),
      ).toBeOnTheScreen();
      expect(graph.sends).toHaveLength(0);
    } finally {
      await app.unmount();
    }
  });

  it('sends nothing more once the mailbox is removed while sending', async () => {
    expect.hasAssertions();
    const { gmail, app } = await opened(invitation('alex@example.invalid'));
    try {
      gmail.failSend({ code: 'mailbox-revoked' });
      await fireEvent.press(
        await screen.findByRole('button', { name: 'Accept' }),
      );

      await expect(screen.findByText('Not sent')).resolves.toBeOnTheScreen();
      expect(
        screen.getByText(
          'alex@example.invalid was removed from Unwired before your response was sent. Unwired won’t send it from another address.',
        ),
      ).toBeOnTheScreen();
      for (const name of ['Accept', 'Maybe', 'Decline']) {
        expect(screen.queryByRole('button', { name })).toBeNull();
      }
      expect(gmail.sends).toHaveLength(0);
    } finally {
      await app.unmount();
    }
  });

  it('offers responses again only once Gmail accepts the sign-in', async () => {
    expect.hasAssertions();
    const authorizations: string[] = [];
    const { gmail, app } = await opened(
      invitation('alex@example.invalid'),
      (connection) => {
        authorizations.push(connection);
        return Promise.resolve();
      },
    );
    try {
      gmail.failSend({ status: 401 });
      await fireEvent.press(
        await screen.findByRole('button', { name: 'Accept' }),
      );
      await expect(
        screen.findByText('Gmail needs you to sign in again'),
      ).resolves.toBeOnTheScreen();

      // The person cancels signing in, so Gmail still refuses the mailbox.
      gmail.fail({ status: 401 });
      await fireEvent.press(screen.getByRole('button', { name: 'Sign In…' }));

      expect(authorizations).toStrictEqual(['gmail-connection']);
      expect(screen.queryByRole('button', { name: 'Accept' })).toBeNull();

      await fireEvent.press(screen.getByRole('button', { name: 'Sign In…' }));

      await expect(
        screen.findByRole('button', { name: 'Accept' }),
      ).resolves.toBeOnTheScreen();
      expect(gmail.sends).toHaveLength(0);
    } finally {
      await app.unmount();
    }
  });

  it('asks before responding again after an unknown delivery', async () => {
    expect.hasAssertions();
    const { gmail, app } = await opened(invitation('alex@example.invalid'));
    gmail.failSend({ code: 'delivery-unknown' });
    try {
      await fireEvent.press(
        await screen.findByRole('button', { name: 'Decline' }),
      );
      await expect(
        screen.findByText('Delivery unknown'),
      ).resolves.toBeOnTheScreen();

      expect(screen.queryByRole('button', { name: 'Decline' })).toBeNull();

      await fireEvent.press(
        screen.getByRole('button', { name: 'Respond Again…' }),
      );

      expect(screen.getByTestId('respond-again')).toHaveTextContent(
        /^Respond again\?/u,
      );

      await fireEvent.press(screen.getByRole('button', { name: 'Cancel' }));

      expect(screen.queryByTestId('respond-again')).toBeNull();
      expect(gmail.sends).toHaveLength(0);

      await fireEvent.press(
        screen.getByRole('button', { name: 'Respond Again…' }),
      );
      await fireEvent.press(
        screen.getByRole('button', { name: 'Respond Again' }),
      );
      await expect(screen.findByText('Declined')).resolves.toBeOnTheScreen();

      expect(gmail.sends).toHaveLength(1);
    } finally {
      await app.unmount();
    }
  });
  /* oxlint-enable vitest/max-expects */

  it('announces an unchanged unknown outcome after checking a reopened invitation', async () => {
    expect.hasAssertions();
    const { gmail, inbox, id, app } = await opened(
      invitation('alex@example.invalid'),
    );
    gmail.failSend({ code: 'delivery-unknown' });
    try {
      await fireEvent.press(
        await screen.findByRole('button', { name: 'Accept' }),
      );
      await screen.findByText('Delivery unknown');
    } finally {
      await app.unmount();
    }

    const announce = jest.spyOn(
      AccessibilityInfo,
      'announceForAccessibilityWithOptions',
    );
    announce.mockClear();
    const reopened = await render(
      <GmailMessageBody
        inbox={inbox}
        id={id}
        connection="gmail-connection"
      />,
    );
    try {
      await screen.findByText('Delivery unknown');
      expect(announce).not.toHaveBeenCalled();

      await fireEvent.press(
        screen.getByRole('button', { name: 'Check Again' }),
      );
      await screen.findByText('Delivery unknown');

      expect(announce).toHaveBeenLastCalledWith(
        expect.stringMatching(/^Delivery unknown\. /u),
        { queue: true },
      );
      expect(announce).toHaveBeenCalledTimes(2);
      expect(gmail.sends).toHaveLength(0);
    } finally {
      announce.mockRestore();
      await reopened.unmount();
    }
  });

  it('responds only for the opened address when the Profile is invited at two', async () => {
    expect.hasAssertions();
    const { gmail, app } = await opened(
      invitation(me, [
        'ATTENDEE;CN=Alex:mailto:Alex@iCloud.example',
        'ATTENDEE;CN=Alex:mailto:alex@work.example',
      ]),
      undefined,
      [
        {
          provider: 'imap',
          address: 'alex@icloud.example',
          profile: 'default',
        },
        { provider: 'gmail', address: 'alex@work.example', profile: 'work' },
      ],
    );
    try {
      await expect(
        screen.findByLabelText(
          `Responding as ${me}. You’re invited at two of your addresses. This copy responds only for ${me}.`,
        ),
      ).resolves.toBeOnTheScreen();
      expect(screen.getByText('alex@icloud.example · IMAP')).toBeOnTheScreen();
      // Another Profile's mailbox is never listed, though the invitation names it.
      expect(
        screen.getByLabelText(
          `Invited, ${me} · Gmail, alex@icloud.example · IMAP`,
        ),
      ).toBeOnTheScreen();

      await fireEvent.press(screen.getByRole('button', { name: 'Accept' }));
      await expect(screen.findByText('Accepted')).resolves.toBeOnTheScreen();

      expect(gmail.sends.map(({ raw }) => raw)).toStrictEqual([
        expect.stringContaining(`From: ${me}`),
      ]);
    } finally {
      await app.unmount();
    }
  });

  it('offers no response for an address the invitation does not name', async () => {
    expect.hasAssertions();
    const { app } = await opened(invitation('team@northwind.example'));
    try {
      await expect(
        screen.findByText('You can’t respond from here'),
      ).resolves.toBeOnTheScreen();

      expect(screen.queryByRole('button', { name: 'Accept' })).toBeNull();
    } finally {
      await app.unmount();
    }
  });

  // Opens a revision that moved the meeting, then records an answer to the earlier time.
  const answeredBeforeMove = async () => {
    const opening = await opened(
      invitation('alex@example.invalid')
        .replace('SEQUENCE:0', 'SEQUENCE:1')
        .replace('DTSTART:20261106T130000Z', 'DTSTART:20261107T090000Z')
        .replace('DTEND:20261106T140000Z', 'DTEND:20261107T100000Z'),
    );
    await screen.findByText('Not answered yet');
    const uid = 'roadmap-42@northwind.example';
    await act(async () => {
      await opening.inbox.recordResponse(
        { uid, sequence: 0 },
        {
          kind: 'sent',
          zoned: true,
          uid,
          sequence: 0,
          choice: 'accepted',
          at: Date.UTC(2026, 10, 2, 9, 52),
          start: { at: Date.UTC(2026, 10, 6, 13), allDay: false },
          end: { at: Date.UTC(2026, 10, 6, 14), allDay: false },
        },
      );
    });
    return opening;
  };

  it('shows an updated invitation that moved the meeting after an earlier answer', async () => {
    expect.hasAssertions();
    const { app } = await answeredBeforeMove();
    try {
      expect(
        screen.getByLabelText('Invitation from Lena Fischer, Updated'),
      ).toBeOnTheScreen();
      expect(screen.getByText(/^Was /u)).toBeOnTheScreen();
      expect(
        screen.getByText('Lena Fischer changed the time'),
      ).toBeOnTheScreen();
      expect(
        screen.getByText(
          'You accepted the earlier time. Respond to the new time.',
        ),
      ).toBeOnTheScreen();
      // The earlier answer was for the old time, so none is chosen.
      expect(screen.queryByRole('button', { name: 'Accepted' })).toBeNull();
    } finally {
      await app.unmount();
    }
  });

  it('keeps the update marks after responding to the moved meeting', async () => {
    expect.hasAssertions();
    const { gmail, app } = await answeredBeforeMove();
    try {
      await fireEvent.press(screen.getByRole('button', { name: 'Decline' }));
      await expect(screen.findByText('Declined')).resolves.toBeOnTheScreen();

      expect(gmail.sends).toHaveLength(1);
      expect(screen.getByText('Updated')).toBeOnTheScreen();
      expect(screen.getByText(/^Was /u)).toBeOnTheScreen();
    } finally {
      await app.unmount();
    }
  });

  it('shows an older revision with nothing to respond to once a newer one was answered', async () => {
    expect.hasAssertions();
    const opening = await opened(invitation('alex@example.invalid'));
    const { app } = opening;
    try {
      await screen.findByText('Not answered yet');
      const uid = 'roadmap-42@northwind.example';
      await act(async () => {
        await opening.inbox.recordResponse(
          { uid, sequence: 1 },
          {
            kind: 'sent',
            uid,
            sequence: 1,
            choice: 'accepted',
            at: Date.UTC(2026, 10, 2, 9, 52),
            start: { at: Date.UTC(2026, 10, 6, 13), allDay: false },
          },
        );
      });

      expect(
        screen.getByLabelText('Invitation from Lena Fischer, Older version'),
      ).toBeOnTheScreen();
      expect(
        screen.getByLabelText(
          'There’s a newer version of this invitation. Respond from the latest invitation so your answer matches it.',
        ),
      ).toBeOnTheScreen();
      expect(screen.queryByText('Invited')).toBeNull();
      // A response recorded before it kept its message names none to show.
      expect(
        ['Accept', 'Maybe', 'Decline', 'Show Latest'].map((name) =>
          screen.queryByRole('button', { name }),
        ),
      ).toStrictEqual([null, null, null, null]);
    } finally {
      await app.unmount();
    }
  });

  it('opens the newer invitation it answered from an older revision', async () => {
    expect.hasAssertions();
    const { app, gmail, inbox, shown } = await opened(
      invitation('alex@example.invalid'),
    );
    try {
      await screen.findByText('Not answered yet');
      const newer = gmail.deliver({
        from: 'Lena Fischer <lena@northwind.example>',
        subject: 'Updated invitation: Q4 roadmap review',
        content: { text: 'Moved.' },
      });
      const uid = 'roadmap-42@northwind.example';
      await act(async () => {
        await inbox.load();
        await inbox.recordResponse(
          { uid, sequence: 1 },
          {
            kind: 'sent',
            uid,
            sequence: 1,
            choice: 'accepted',
            at: Date.UTC(2026, 10, 2, 9, 52),
            start: { at: Date.UTC(2026, 10, 6, 13), allDay: false },
            message: newer,
          },
        );
      });

      await fireEvent.press(
        screen.getByRole('button', { name: 'Show Latest' }),
      );

      expect(shown).toStrictEqual([newer]);
    } finally {
      await app.unmount();
    }
  });

  it('shows a cancelled meeting with nothing to respond to', async () => {
    expect.hasAssertions();
    const { app } = await opened(
      invitation('alex@example.invalid', ['STATUS:CANCELLED'])
        .replace('METHOD:REQUEST', 'METHOD:CANCEL')
        .replace('SEQUENCE:0', 'SEQUENCE:1'),
    );
    try {
      await expect(
        screen.findByText('This meeting was cancelled'),
      ).resolves.toBeOnTheScreen();

      expect(
        screen.getByLabelText('Cancelled by Lena Fischer'),
      ).toBeOnTheScreen();
      expect(screen.getByText('Q4 roadmap review')).toHaveStyle({
        textDecorationLine: 'line-through',
      });
      expect(screen.queryByText('Invited')).toBeNull();
      for (const action of ['Accept', 'Maybe', 'Decline', 'Add to Calendar']) {
        expect(screen.queryByRole('button', { name: action })).toBeNull();
      }
    } finally {
      await app.unmount();
    }
  });

  it('answers only the one meeting of a series it invites to', async () => {
    expect.hasAssertions();
    // The device's zone in the language settings fixture.
    const zone = 'UTC';
    const { gmail, app } = await opened(
      invitation('alex@example.invalid', [
        `RECURRENCE-ID;TZID=${zone}:20261106T120000`,
      ])
        .replace(
          'DTSTART:20261106T130000Z',
          `DTSTART;TZID=${zone}:20261106T120000`,
        )
        .replace(
          'DTEND:20261106T140000Z',
          `DTEND;TZID=${zone}:20261106T130000`,
        ),
    );
    try {
      await expect(
        screen.findByText('Invitation from Lena Fischer · one meeting'),
      ).resolves.toBeOnTheScreen();

      expect(
        screen.getByLabelText(/^When, Fri, .+, One meeting in a series$/u),
      ).toBeOnTheScreen();
      expect(
        screen.getByText('Your response applies only to Fri, Nov 6.'),
      ).toBeOnTheScreen();

      await fireEvent.press(screen.getByRole('button', { name: 'Decline' }));
      await expect(screen.findByText('Declined')).resolves.toBeOnTheScreen();

      expect(gmail.sends).toHaveLength(1);
    } finally {
      await app.unmount();
    }
  });

  it('offers nothing for a series update that names no one meeting', async () => {
    expect.hasAssertions();
    // The device's zone in the language settings fixture.
    const zone = 'UTC';
    const { app } = await opened(
      invitation('alex@example.invalid', [
        'RRULE:FREQ=WEEKLY;COUNT=7',
        `RECURRENCE-ID;TZID=${zone}:20261113T120000`,
      ])
        .replace(
          'DTSTART:20261106T130000Z',
          `DTSTART;TZID=${zone}:20261106T120000`,
        )
        .replace(
          'DTEND:20261106T140000Z',
          `DTEND;TZID=${zone}:20261106T130000`,
        ),
    );
    try {
      await expect(
        screen.findByText('Unwired can’t tell which meeting this is'),
      ).resolves.toBeOnTheScreen();

      expect(
        screen.getByText(
          'This update doesn’t identify one meeting in the series, so you can’t respond to it or add it here. Ask Lena Fischer to send it again.',
        ),
      ).toBeOnTheScreen();
      expect(
        screen.getByLabelText('Invitation from Lena Fischer'),
      ).toBeOnTheScreen();
      expect(
        screen.getByLabelText(/^When, Fridays, [^,]+$/u),
      ).toBeOnTheScreen();
      expect(screen.queryByText('Invited')).toBeNull();
      for (const action of ['Accept', 'Maybe', 'Decline', 'Add to Calendar']) {
        expect(screen.queryByRole('button', { name: action })).toBeNull();
      }
    } finally {
      await app.unmount();
    }
  });

  it('says when it cannot read an invitation', async () => {
    expect.hasAssertions();
    const { app } = await opened(
      invitation('alex@example.invalid', ['RRULE:FREQ=WEEKLY']),
    );
    try {
      await expect(
        screen.findByText('Unwired can’t read this invitation'),
      ).resolves.toBeOnTheScreen();

      expect(screen.getByText('invite.ics')).toBeOnTheScreen();
    } finally {
      await app.unmount();
    }
  });

  it('shows an IMAP cancellation and offers no response to an IMAP invitation yet', async () => {
    expect.hasAssertions();
    const imap = createSyntheticImap({ address: me });
    // An IMAP message carrying `calendar` as its text/calendar alternative.
    const deliver = (subject: string, calendar: string) =>
      imap.deliver('INBOX', {
        subject,
        raw: [
          'From: Lena Fischer <lena@northwind.example>',
          `To: ${me}`,
          `Subject: ${subject}`,
          'MIME-Version: 1.0',
          'Content-Type: multipart/alternative; boundary="alt"',
          '',
          '--alt',
          'Content-Type: text/plain; charset=utf-8',
          '',
          `${subject} body`,
          '--alt',
          'Content-Type: text/calendar; charset=utf-8',
          '',
          calendar,
          '--alt--',
        ].join('\r\n'),
      });
    const cancelled = deliver(
      'Cancelled',
      invitation(me, ['STATUS:CANCELLED'])
        .replace('METHOD:REQUEST', 'METHOD:CANCEL')
        .replace('SEQUENCE:0', 'SEQUENCE:1'),
    );
    const invited = deliver('Invited', invitation(me));
    const inbox = createImapInbox(imap.native);
    await inbox.load();
    const first = await render(
      <ImapMessageBody
        inbox={inbox}
        id={`7.${cancelled}.INBOX`}
      />,
    );
    try {
      await expect(
        screen.findByText('This meeting was cancelled'),
      ).resolves.toBeOnTheScreen();
      expect(
        screen.getByLabelText('Cancelled by Lena Fischer'),
      ).toBeOnTheScreen();
    } finally {
      await first.unmount();
    }
    const second = await render(
      <ImapMessageBody
        inbox={inbox}
        id={`7.${invited}.INBOX`}
      />,
    );
    try {
      await expect(
        screen.findByText('Invited body'),
      ).resolves.toBeOnTheScreen();
      expect(screen.queryByText('Q4 roadmap review')).toBeNull();
      expect(screen.queryByRole('button', { name: 'Accept' })).toBeNull();
      expect(imap.smtp.accepted).toHaveLength(0);
    } finally {
      await second.unmount();
    }
  });

  it('says a receive-only IMAP mailbox cannot respond and opens its settings', async () => {
    expect.hasAssertions();
    const { app, settings } = await openedImap({});
    try {
      await expect(
        screen.findByText(
          `${me} has no outgoing server, so Unwired can’t respond from it. It won’t use another address.`,
        ),
      ).resolves.toBeOnTheScreen();
      expect(screen.getByText('This mailbox can’t send')).toBeOnTheScreen();
      expect(screen.getByText(`${me} · Receive only`)).toBeOnTheScreen();
      expect(screen.queryByRole('button', { name: 'Accept' })).toBeNull();
      await fireEvent.press(
        screen.getByRole('button', { name: 'Mailbox Settings…' }),
      );
      expect(settings).toStrictEqual(['mailboxes']);
    } finally {
      await app.unmount();
    }
  });
});
