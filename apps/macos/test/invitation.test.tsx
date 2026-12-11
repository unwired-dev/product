import type {
  MailboxConnection,
  MailProvider,
} from '@private-email/mail-core/registration';

import { createImapInbox } from '@private-email/mail-core/imap-inbox';
import { createInboxStore } from '@private-email/mail-core/inbox-store';
import { createSyntheticGmail } from '@private-email/mail-core/testing/gmail-mailbox';
import { createSyntheticImap } from '@private-email/mail-core/testing/imap-mailbox';
import { act, fireEvent, render, screen } from '@testing-library/react-native';

import { OpenMessageContext } from '../src/invitation.tsx';
import { InboxProvider, MailboxScope, ProfileScope } from '../src/mailbox.tsx';
import { MessageBody } from '../src/message-body.tsx';
import { AccountContext } from '../src/registration-gate.tsx';
import { chooseSheetButton, sheetShown } from './native-alert.ts';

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
// AppKit controls are substituted.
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
  // The messages the reader's window opened in its place.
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
              <MessageBody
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
      <MessageBody
        inbox={inbox}
        id={`7.${uid}.INBOX`}
        connection="imap-connection"
      />
    </AccountContext>,
  );
  return { app, settings };
}

describe('meeting invitations in the Mac reader', () => {
  it('gives the organizer’s own time beneath the When time', async () => {
    expect.hasAssertions();
    // Kiritimati's clock, 14 hours ahead of UTC, differs from any test runner's.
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
      // Nothing is sent before the person chooses.
      expect(gmail.sends).toHaveLength(0);

      await fireEvent.press(screen.getByRole('button', { name: 'Accept' }));
      await expect(screen.findByText('Accepted')).resolves.toBeOnTheScreen();

      expect(gmail.sends).toHaveLength(1);
      expect(screen.getByRole('button', { name: 'Accepted' }).props.text).toBe(
        '✓ Accept',
      );

      await fireEvent.press(screen.getByRole('button', { name: 'Accepted' }));

      expect(gmail.sends).toHaveLength(1);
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

      expect(sheetShown()).toMatchObject({
        title: 'Respond again?',
        buttons: ['Respond Again', 'Cancel'],
      });

      await act(async () => {
        chooseSheetButton('Cancel');
        await Promise.resolve();
      });

      expect(gmail.sends).toHaveLength(0);

      await fireEvent.press(
        screen.getByRole('button', { name: 'Respond Again…' }),
      );
      await act(async () => {
        chooseSheetButton('Respond Again');
        await Promise.resolve();
      });
      await expect(screen.findByText('Declined')).resolves.toBeOnTheScreen();

      expect(gmail.sends).toHaveLength(1);
    } finally {
      await app.unmount();
    }
  });
  /* oxlint-enable vitest/max-expects */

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
      expect(
        ['Accept', 'Maybe', 'Decline'].map((name) =>
          screen.queryByRole('button', { name }),
        ),
      ).toStrictEqual([null, null, null]);
      await fireEvent.press(
        screen.getByRole('button', { name: 'Mailbox Settings…' }),
      );
      expect(settings).toStrictEqual(['mailboxes']);
    } finally {
      await app.unmount();
    }
  });
});
