import { gmailAction } from '@private-email/mail-core/gmail-actions';
import { createImapInbox } from '@private-email/mail-core/imap-inbox';
import { createInboxStore } from '@private-email/mail-core/inbox-store';
import { singleMailbox } from '@private-email/mail-core/mailboxes';
import { createSyntheticGmail } from '@private-email/mail-core/testing/gmail-mailbox';
import { createSyntheticGraph } from '@private-email/mail-core/testing/graph-mailbox';
import { createSyntheticImap } from '@private-email/mail-core/testing/imap-mailbox';
import {
  act,
  fireEvent,
  render,
  screen,
  waitFor,
  within,
} from '@testing-library/react-native';
import { View } from 'react-native';

import { InboxProvider, MailboxScope } from '../src/mailbox.tsx';
import { MessageDetail } from '../src/message-detail.tsx';
import { OrganizeStatus, OrganizeToast } from '../src/organize.tsx';
import { chooseMenuItem, dismissMenu, menuItems } from './native-menu.ts';

// oxlint-disable-next-line vitest/prefer-import-in-mock -- Jest's host adapter boundary.
jest.mock('../src/private-storage.ts', () => ({
  __esModule: true,
  mailboxes: undefined,
}));

// A mailbox with one message in its Inbox and one already in Spam, opened in each.
const gmailMailbox = async () => {
  const gmail = createSyntheticGmail({ messages: 0 });
  const inboxMessage = gmail.deliver({ subject: 'Lunch on Friday' });
  const spam = gmail.deliver({ subject: 'Seed catalogue' });
  gmail.setLabel(spam, 'SPAM', true);
  gmail.setLabel(spam, 'INBOX', false);
  const inbox = createInboxStore(gmail.native);
  await inbox.load();
  return {
    inbox,
    provider: 'gmail' as const,
    inboxMessage,
    spam,
    folder: 'SPAM',
    openSpam: () => inbox.openView('SPAM'),
    reported: () => gmail.labelsOf(inboxMessage).includes('SPAM'),
    returned: () => gmail.labelsOf(spam).includes('INBOX'),
  };
};

const microsoftMailbox = async () => {
  const graph = createSyntheticGraph({ messages: 0 });
  const inboxMessage = graph.deliver({ subject: 'Lunch on Friday' });
  const spam = graph.deliver({ subject: 'Seed catalogue' });
  graph.move(spam, 'junkemail');
  const inbox = createInboxStore(graph.native, { provider: 'microsoft-graph' });
  await inbox.load();
  return {
    inbox,
    provider: 'microsoft-graph' as const,
    inboxMessage,
    spam,
    folder: 'SPAM',
    openSpam: () => inbox.openView('SPAM'),
    reported: () => graph.folderOf(inboxMessage) === 'junkemail',
    returned: () => graph.folderOf(spam) === 'inbox',
  };
};

const imapMailbox = async (roles: string[]) => {
  const imap = createSyntheticImap();
  imap.addFolder('Junk', roles);
  const uid = imap.deliver('INBOX', { subject: 'Lunch on Friday' });
  const junk = imap.deliver('Junk', { subject: 'Seed catalogue' });
  const inbox = createImapInbox(imap.native);
  await inbox.load();
  await inbox.openFolder('Junk');
  return {
    inbox,
    provider: 'imap' as const,
    inboxMessage: `7.${uid}.INBOX`,
    spam: `3.${junk}.Junk`,
    folder: 'Junk',
    openSpam: () => inbox.openFolder('Junk'),
    reported: () => imap.server.changes.at(-1) === `move INBOX ${uid} Junk`,
    returned: () => imap.server.changes.at(-1) === `move Junk ${junk} INBOX`,
  };
};

type Mailbox = Awaited<
  ReturnType<typeof gmailMailbox | typeof microsoftMailbox | typeof imapMailbox>
>;

type Opened = Pick<Mailbox, 'inbox' | 'provider'>;

// The connection the reader belongs to, with its provider.
const connected = ({ inbox, provider }: Opened) => {
  const single = singleMailbox(inbox, 'mailbox');
  let shown = single.getSnapshot().map((each) => ({ ...each, provider }));
  return {
    ...single,
    getSnapshot: () => {
      const next = single.getSnapshot();
      if (next.some(({ state }, index) => state !== shown[index]?.state)) {
        shown = next.map((each) => ({ ...each, provider }));
      }
      return shown;
    },
  };
};

const messageIn = (inbox: ReturnType<typeof createInboxStore>, id: string) => {
  const state = inbox.getSnapshot();
  const found =
    state.kind === 'ready'
      ? state.messages.find((message) => message.id === id)
      : undefined;
  if (found === undefined) {
    throw new Error(`Message ${id} is not in the Inbox`);
  }
  return found;
};

describe('moving to Spam from the Mac reader', () => {
  const reader = async (mailbox: Opened, id: string, folder?: string) => {
    const onClose = jest.fn<undefined, []>();
    const app = await render(
      <InboxProvider mailboxes={connected(mailbox)}>
        <MessageDetail
          mailbox="mailbox"
          id={id}
          folder={folder}
          onClose={onClose}
        />
        <MailboxScope id="mailbox">
          <View testID="list">
            <OrganizeStatus />
          </View>
          <View testID="pill">
            <OrganizeToast />
          </View>
        </MailboxScope>
      </InboxProvider>,
    );
    const more = async () => {
      await fireEvent.press(
        await screen.findByRole('button', { name: 'More' }),
      );
    };
    return { app, more, onClose };
  };
  // The pill says what happened with Undo, and the list's notices say nothing.
  const undoInPill = async (message: string) => {
    const pill = within(screen.getByTestId('pill'));
    await expect(pill.findByText(message)).resolves.toBeVisible();
    expect(within(screen.getByTestId('list')).queryByText(message)).toBeNull();
    await fireEvent.press(await pill.findByRole('button', { name: 'Undo' }));
  };
  const titles = () => menuItems().map(({ title }) => title);

  /* oxlint-disable vitest/max-expects -- Each journey proves one connection's way to Spam and back. */
  it.each([
    {
      provider: 'Gmail',
      mailbox: gmailMailbox,
      rest: ['Labels', 'Message Zoom…'],
    },
    {
      provider: 'Microsoft',
      mailbox: microsoftMailbox,
      rest: ['Message Zoom…'],
    },
    {
      provider: 'IMAP',
      mailbox: () => imapMailbox(['junk']),
      rest: ['Message Zoom…'],
    },
  ])(
    'lists Move to Spam first after Print… and Export as PDF… in More for $provider, and Not Spam in Spam',
    async ({ mailbox, rest }) => {
      expect.hasAssertions();
      const first = await mailbox();
      const open = await reader(first, first.inboxMessage);
      await open.more();
      expect(titles()).toStrictEqual([
        'Print…',
        'Export as PDF…',
        'Move to Spam',
        ...rest,
      ]);
      expect(menuItems()[2]).toMatchObject({ symbol: 'xmark.bin' });
      expect(screen.queryByRole('button', { name: 'Move to Spam' })).toBeNull();
      await chooseMenuItem('Move to Spam');
      await waitFor(() => {
        expect(first.reported()).toBe(true);
      });
      // oxlint-disable-next-line vitest/prefer-called-once -- Jest has no toHaveBeenCalledOnce matcher.
      expect(open.onClose).toHaveBeenCalledTimes(1);
      await undoInPill('Reported as spam: “Lunch on Friday”.');
      await waitFor(() => {
        expect({ reported: first.reported() }).toStrictEqual({
          reported: false,
        });
      });
      await open.app.unmount();

      const second = await mailbox();
      await act(async () => {
        await second.openSpam();
      });
      const spam = await reader(second, second.spam, second.folder);
      await spam.more();
      expect(titles()).toStrictEqual([
        'Print…',
        'Export as PDF…',
        'Not Spam',
        ...rest,
      ]);
      expect(
        screen.queryByRole('button', { name: 'Move to Inbox' }),
      ).toBeNull();
      await chooseMenuItem('Not Spam');
      await waitFor(() => {
        expect(second.returned()).toBe(true);
      });
      // oxlint-disable-next-line vitest/prefer-called-once -- Jest has no toHaveBeenCalledOnce matcher.
      expect(spam.onClose).toHaveBeenCalledTimes(1);
      await undoInPill('Moved back to the Inbox: “Seed catalogue”.');
      await waitFor(() => {
        expect({ returned: second.returned() }).toStrictEqual({
          returned: false,
        });
      });
      // An Undo says so in the pill too, and offers none of its own.
      await expect(
        within(screen.getByTestId('pill')).findByText(
          'Moved back to Spam: “Seed catalogue”.',
        ),
      ).resolves.toBeVisible();
      expect(screen.queryByRole('button', { name: 'Undo' })).toBeNull();
      await spam.app.unmount();
    },
  );

  /* oxlint-enable vitest/max-expects */

  it('leaves the list silent while a move is being saved, and only then', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail({ messages: 0 });
    const id = gmail.deliver({ subject: 'Lunch on Friday' });
    const other = gmail.deliver({ subject: 'Seed catalogue' });
    const { commitMailbox } = gmail.native;
    let saved = Promise.resolve();
    let save: () => void = () => undefined;
    const inbox = createInboxStore({
      ...gmail.native,
      commitMailbox: async (...change) => {
        await saved;
        return commitMailbox(...change);
      },
    });
    await inbox.load();
    const hold = () => {
      // oxlint-disable-next-line promise/avoid-new -- Hold the save to see the list during it.
      saved = new Promise((resolve) => {
        save = resolve;
      });
    };
    const { app, more } = await reader({ inbox, provider: 'gmail' }, id);
    await more();
    hold();
    await chooseMenuItem('Move to Spam');
    expect(inbox.getSnapshot()).toMatchObject({ saving: 1 });
    const list = within(screen.getByTestId('list'));
    expect(list.queryByText(/Saving/u)).toBeNull();
    await act(async () => {
      save();
      await saved;
    });
    await waitFor(() => {
      expect(inbox.getSnapshot()).toMatchObject({ saving: 0 });
    });
    // The move's toast is still up while another message is marked as read.
    hold();
    await act(async () => {
      void inbox.organize(messageIn(inbox, other), gmailAction.read, {
        quiet: true,
      });
      await Promise.resolve();
    });
    expect(list.getByText(/Saving/u)).toBeVisible();
    save();
    await app.unmount();
  });

  it('leaves Move to Spam out where the connection has no Spam folder', async () => {
    expect.hasAssertions();
    const mailbox = await imapMailbox([]);
    const { app, more } = await reader(mailbox, mailbox.inboxMessage);
    await more();
    expect(titles()).toStrictEqual([
      'Print…',
      'Export as PDF…',
      'Message Zoom…',
    ]);
    await dismissMenu();
    await app.unmount();
  });
});
