import type { ReactElement } from 'react';

import { createImapInbox } from '@private-email/mail-core/imap-inbox';
import { createInboxStore } from '@private-email/mail-core/inbox-store';
import { createSyntheticGmail } from '@private-email/mail-core/testing/gmail-mailbox';
import { createSyntheticImap } from '@private-email/mail-core/testing/imap-mailbox';
import { fireEvent, render, screen } from '@testing-library/react-native';
import { AccessibilityInfo } from 'react-native';

import { ImapMessageBody } from '../src/imap-message-body.tsx';
import {
  AnnouncedFailuresContext,
  GmailMessageBody,
} from '../src/message-body.tsx';

// Rendered host/store tests.
describe('unavailable message body', () => {
  it('says a body that failed for an unnamed reason didn’t open, and opens it on Try Again', async () => {
    expect.hasAssertions();
    const logged = jest.spyOn(console, 'error').mockReturnValue(undefined);
    const imap = createSyntheticImap({ address: 'alex@example.invalid' });
    const uid = imap.deliver('INBOX', {
      subject: 'Report',
      body: 'Quarterly numbers.',
    });
    const inbox = createImapInbox(imap.native);
    await inbox.load();
    imap.server.failure = 'imap-rejected';
    const app = await render(
      <ImapMessageBody
        inbox={inbox}
        id={`7.${uid}.INBOX`}
      />,
    );
    try {
      await expect(
        screen.findByRole('alert', {
          name: 'This message didn’t open. Your saved mail has been kept. Choose Try Again to open it again.',
        }),
      ).resolves.toBeOnTheScreen();
      expect(screen.getByText('Couldn’t load this message')).toBeOnTheScreen();
      imap.server.failure = undefined;
      await fireEvent.press(screen.getByRole('button', { name: 'Try Again' }));
      await expect(
        screen.findByText('Quarterly numbers.'),
      ).resolves.toBeOnTheScreen();
    } finally {
      await app.unmount();
      logged.mockRestore();
    }
  });

  it('leaves no empty row above an IMAP body without a summary or translation to offer', async () => {
    expect.hasAssertions();
    const imap = createSyntheticImap({ address: 'alex@example.invalid' });
    const uid = imap.deliver('INBOX', {
      subject: 'Report',
      body: 'Quarterly numbers.',
    });
    const inbox = createImapInbox(imap.native);
    await inbox.load();
    const app = await render(
      <ImapMessageBody
        inbox={inbox}
        id={`7.${uid}.INBOX`}
      />,
    );
    await screen.findByText('Quarterly numbers.');
    // The reader's column gives each child a gap, an empty one too.
    expect(app.root?.children[0]).not.toHaveProperty('children', []);
  });

  it('says what the device frame says for a Gmail body that could not be downloaded, once', async () => {
    expect.hasAssertions();
    const sentence =
      'It’s still in Gmail. Check your connection, then try again.';
    const announce = jest.mocked(
      AccessibilityInfo.announceForAccessibilityWithOptions,
    );
    announce.mockClear();
    const gmail = createSyntheticGmail();
    const id = gmail.deliver({ subject: 'Not downloaded yet' });
    const inbox = createInboxStore(gmail.native);
    await inbox.load();
    gmail.fail({ code: 'unavailable' }, { code: 'unavailable' });
    const app = await render(
      <GmailMessageBody
        inbox={inbox}
        id={id}
      />,
    );
    try {
      await expect(
        screen.findByRole('alert', { name: sentence }),
      ).resolves.toBeOnTheScreen();
      expect(
        screen.getByRole('button', { name: 'Try Again' }),
      ).toBeOnTheScreen();
      expect(announce.mock.calls).toStrictEqual([[sentence, { queue: true }]]);
    } finally {
      await app.unmount();
    }
  });

  it('announces a Thread message’s failure once as it scrolls away and back, announces a new failure reason, and repeats after Try Again', async () => {
    expect.hasAssertions();
    const sentence =
      'It’s still in Gmail. Check your connection, then try again.';
    const permission =
      'Gmail needs your permission again to download this message.';
    const announce = jest.mocked(
      AccessibilityInfo.announceForAccessibilityWithOptions,
    );
    announce.mockClear();
    const gmail = createSyntheticGmail();
    const id = gmail.deliver({ subject: 'Not downloaded yet' });
    const inbox = createInboxStore(gmail.native);
    await inbox.load();
    const offline = () => {
      gmail.fail({ code: 'unavailable' });
    };
    const announced = new Map<string, string>();
    const body = (
      <GmailMessageBody
        inbox={inbox}
        id={id}
      />
    );
    const thread = (message: ReactElement | null) => (
      <AnnouncedFailuresContext value={announced}>
        {message}
      </AnnouncedFailuresContext>
    );
    offline();
    const app = await render(thread(body));
    try {
      await screen.findByRole('alert', { name: sentence });
      offline();
      await app.rerender(thread(null));
      await app.rerender(thread(body));
      await screen.findByRole('alert', { name: sentence });
      expect(announce.mock.calls).toStrictEqual([[sentence, { queue: true }]]);
      gmail.fail({ status: 401 });
      await app.rerender(thread(null));
      await app.rerender(thread(body));
      await screen.findByRole('alert', { name: permission });
      expect(announce.mock.calls).toStrictEqual([
        [sentence, { queue: true }],
        [permission, { queue: true }],
      ]);
      offline();
      await fireEvent.press(screen.getByRole('button', { name: 'Try Again' }));
      await screen.findByRole('alert', { name: sentence });
      expect(announce.mock.calls).toStrictEqual([
        [sentence, { queue: true }],
        [permission, { queue: true }],
        [sentence, { queue: true }],
      ]);
    } finally {
      await app.unmount();
    }
  });

  it('offers no Try Again for an IMAP message gone from its folder', async () => {
    expect.hasAssertions();
    const imap = createSyntheticImap({ address: 'alex@example.invalid' });
    const uid = imap.deliver('INBOX', { subject: 'Moved elsewhere' });
    const inbox = createImapInbox(imap.native);
    await inbox.load();
    imap.expunge('INBOX', uid);
    const app = await render(
      <ImapMessageBody
        inbox={inbox}
        id={`7.${uid}.INBOX`}
      />,
    );
    try {
      await expect(
        screen.findByRole('alert', {
          name: 'This message is no longer in this folder on the mail server.',
        }),
      ).resolves.toBeOnTheScreen();
      expect(screen.queryByRole('button', { name: 'Try Again' })).toBeNull();
    } finally {
      await app.unmount();
    }
  });
});
