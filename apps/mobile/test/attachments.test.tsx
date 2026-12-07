import type { ReactNode } from 'react';

import { createImapInbox } from '@private-email/mail-core/imap-inbox';
import { createInboxStore } from '@private-email/mail-core/inbox-store';
import { createSyntheticGmail } from '@private-email/mail-core/testing/gmail-mailbox';
import { createSyntheticImap } from '@private-email/mail-core/testing/imap-mailbox';
import { act, fireEvent, render, screen } from '@testing-library/react-native';
import { useLayoutEffect } from 'react';
import { AccessibilityInfo, Linking, Text } from 'react-native';

import {
  SaveFailedNotice,
  SaveOutcomeToast,
  useSaveOutcome,
} from '../src/attachment-save.tsx';
import { ImapMessageBody } from '../src/imap-message-body.tsx';
import { languageStorage } from '../src/language-storage.ts';
import { localization } from '../src/localization.ts';
import { GmailMessageBody, SaveOutcomeContext } from '../src/message-body.tsx';

// The application callback behind a rendered control, as delayed native input would invoke it.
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

// The native context menu around a rendered control.
const contextMenuOf = (element: Parameters<typeof fireEvent.press>[0]) => {
  let node = element.parent;
  while (node !== null && node.type !== 'UnwiredContextMenu') {
    node = node.parent;
  }
  if (node === null) {
    throw new Error('Expected a context menu');
  }
  return node;
};

function CommitProbe({ inspect }: { readonly inspect: () => void }) {
  useLayoutEffect(inspect, [inspect]);
  return null;
}

// A rendered host/store test of received attachments. Only WebKit is substituted.
describe('received attachments in the reader', () => {
  it('formats attachment sizes by the selected locale, then downloads, opens and shares only when asked', async () => {
    expect.hasAssertions();
    jest.spyOn(languageStorage, 'getSettings').mockResolvedValueOnce({
      preference: null,
      language: 'en',
      locale: 'en-u-nu-arab',
      timeZone: 'UTC',
    });
    await localization.refresh();
    const gmail = createSyntheticGmail();
    const id = gmail.deliver({
      content: {
        text: 'Report attached.',
        attachments: [
          {
            filename: 'report.pdf',
            mimeType: 'application/pdf',
            bytes: [...Buffer.from('%PDF-1.7 synthetic')],
          },
          { filename: 'one-byte.txt', mimeType: 'text/plain', bytes: [65] },
        ],
      },
    });
    const inbox = createInboxStore(gmail.native);
    await inbox.load();
    const app = await render(
      <GmailMessageBody
        inbox={inbox}
        id={id}
      />,
    );
    try {
      await expect(
        screen.findByText('3 attachments'),
      ).resolves.toBeOnTheScreen();
      expect([
        screen.getByText('١٨ bytes').props.children,
        screen.getByText('١ byte').props.children,
      ]).toStrictEqual(['١٨ bytes', '١ byte']);
      await act(async () => {
        await localization.setLanguage('en');
      });
      expect({
        sizes: [
          screen.getByText('18 bytes').props.children,
          screen.getByText('1 byte').props.children,
        ],
        downloads: gmail.requests.filter(({ path }) =>
          path.includes('/attachments/'),
        ),
      }).toStrictEqual({ sizes: ['18 bytes', '1 byte'], downloads: [] });

      // Its context menu offers nothing until the attachment is on this device.
      const unavailableMenu: unknown = contextMenuOf(
        screen.getByLabelText('Download report.pdf'),
      ).props.sections;
      await fireEvent.press(screen.getByLabelText('Download report.pdf'));
      const open = await screen.findByLabelText('Open report.pdf');
      await fireEvent.press(open);
      await fireEvent.press(screen.getByLabelText('Share report.pdf'));
      // The context menu's Quick Look and Share… present it the same way.
      const menu = contextMenuOf(open);
      const sections: ReadonlyArray<{
        items: ReadonlyArray<{ id: string; title: string }>;
      }> = menu.props.sections;
      const items = sections.flatMap((section) => section.items);
      for (const { id: item } of items) {
        await fireEvent(menu, 'select', { nativeEvent: { id: item } });
      }
      expect({
        unavailableMenu,
        // Selectable native text installs a competing long-press Copy menu on the filename.
        selectableName:
          screen.getByText('report.pdf').props.selectable === true,
        titles: items.map(({ title }) => title),
        presentations: gmail.presentations,
      }).toStrictEqual({
        unavailableMenu: [],
        selectableName: false,
        titles: ['Quick Look', 'Share…'],
        presentations: [
          { name: 'report.pdf', action: 'open' },
          { name: 'report.pdf', action: 'share' },
          { name: 'report.pdf', action: 'open' },
          { name: 'report.pdf', action: 'share' },
        ],
      });
      // The other attachment was never downloaded.
      expect(screen.getByLabelText('Download notes.txt')).toBeOnTheScreen();
    } finally {
      await app.unmount();
      await localization.setLanguage('en');
      jest.restoreAllMocks();
    }
    // Closing the reader deletes the Downloaded Attachment.
    expect(gmail.savedFiles.size).toBe(0);
  });

  it('renders a message with many attachments in bounded batches', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail();
    const id = gmail.deliver({
      content: {
        text: 'Many files.',
        attachments: Array.from({ length: 44 }, (_, index) => ({
          filename: `file-${index}.txt`,
          mimeType: 'text/plain',
          bytes: [index],
        })),
      },
    });
    const inbox = createInboxStore(gmail.native);
    await inbox.load();
    const app = await render(
      <GmailMessageBody
        key={id}
        inbox={inbox}
        id={id}
      />,
    );
    try {
      // 44 files plus the default notes.txt.
      await expect(
        screen.findByText('45 attachments'),
      ).resolves.toBeOnTheScreen();
      const more = screen.getByRole('button', {
        name: 'Show more attachments, 25 not shown',
      });
      expect({
        rows: screen.getAllByRole('button', { name: /^Download /u }).length,
        hidden: screen.queryByLabelText('Download file-43.txt'),
      }).toStrictEqual({ rows: 20, hidden: null });
      screen.getAllByText('Show 20 More', { includeHiddenElements: true });
      await fireEvent.press(more);
      expect(
        screen.getAllByRole('button', { name: /^Download /u }),
      ).toHaveLength(40);
      screen.getAllByText('Show 5 More', { includeHiddenElements: true });
      await fireEvent.press(
        screen.getByRole('button', {
          name: 'Show more attachments, 5 not shown',
        }),
      );
      screen.getByLabelText('Download file-43.txt');
      expect({
        rows: screen.getAllByRole('button', { name: /^Download /u }).length,
        more: screen.queryByRole('button', { name: /^Show more/u }),
      }).toStrictEqual({ rows: 45, more: null });
      // A replacement message starts with a fresh batch, even near the MIME part limit.
      const next = gmail.deliver({
        content: {
          text: 'Thousands of files.',
          attachments: Array.from({ length: 9995 }, (_, index) => ({
            filename: `many-${index}.txt`,
            mimeType: 'text/plain',
            bytes: [index % 256],
          })),
        },
      });
      await act(async () => {
        await inbox.load();
      });
      await app.rerender(
        <GmailMessageBody
          key={next}
          inbox={inbox}
          id={next}
        />,
      );
      await screen.findByText('9996 attachments');
      screen.getByRole('button', {
        name: 'Show more attachments, 9976 not shown',
      });
      expect({
        rows: screen.getAllByRole('button', { name: /^Download /u }).length,
        hidden: screen.queryByLabelText('Download many-9994.txt'),
        downloads: gmail.requests.filter(({ path }) =>
          path.includes('/attachments/'),
        ),
        saved: gmail.savedFiles.size,
      }).toStrictEqual({ rows: 20, hidden: null, downloads: [], saved: 0 });
    } finally {
      await app.unmount();
    }
  });

  it('ignores an Open press from the previous message delivered after the reader changed', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail();
    const first = gmail.deliver({ content: { text: 'First.' } });
    const second = gmail.deliver({ content: { text: 'Second.' } });
    const inbox = createInboxStore(gmail.native);
    await inbox.load();
    const app = await render(
      <GmailMessageBody
        inbox={inbox}
        id={first}
      />,
    );
    try {
      await fireEvent.press(await screen.findByLabelText('Download notes.txt'));
      // Native input queued against the first message's Open control.
      const staleOpen = pressHandler(
        await screen.findByLabelText('Open notes.txt'),
      );
      // Delivered during the switch's commit, before the previous reader's passive cleanup.
      await app.rerender(
        <>
          <GmailMessageBody
            inbox={inbox}
            id={second}
          />
          <CommitProbe inspect={staleOpen} />
        </>,
      );
      await act(async () => {
        await Promise.resolve();
      });
      expect(gmail.presentations).toStrictEqual([]);
    } finally {
      await app.unmount();
    }
  });

  it('ignores a Cancel press from the previous reader while a new reader downloads the same attachment', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail();
    const id = gmail.deliver({ content: { text: 'Notes attached.' } });
    const inbox = createInboxStore(gmail.native);
    await inbox.load();
    const app = await render(
      <GmailMessageBody
        key="previous"
        inbox={inbox}
        id={id}
      />,
    );
    const save = gmail.native.saveAttachment;
    let release: () => void = () => undefined;
    // oxlint-disable-next-line promise/avoid-new -- Keep both saves pending until the stale Cancel is delivered.
    const held = new Promise<void>((resolve) => {
      release = resolve;
    });
    gmail.native.saveAttachment = async (...args) => {
      await held;
      return save(...args);
    };
    try {
      await fireEvent.press(await screen.findByLabelText('Download notes.txt'));
      const staleCancel = pressHandler(
        await screen.findByLabelText('Cancel downloading notes.txt'),
      );
      // Closing the previous reader cancels its attempt; the replacement owns a new one.
      await app.rerender(
        <GmailMessageBody
          key="replacement"
          inbox={inbox}
          id={id}
        />,
      );
      await fireEvent.press(await screen.findByLabelText('Download notes.txt'));
      await act(async () => {
        staleCancel();
      });
      expect(
        screen.getByLabelText('Cancel downloading notes.txt'),
      ).toBeOnTheScreen();
      await act(async () => {
        release();
      });
      await expect(
        screen.findByLabelText('Open notes.txt'),
      ).resolves.toBeOnTheScreen();
    } finally {
      release();
      await app.unmount();
    }
    expect(gmail.savedFiles.size).toBe(0);
  });

  it('cancels a slow download and offers Try again after Gmail fails', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail();
    const id = gmail.deliver({ content: { text: 'Notes attached.' } });
    const inbox = createInboxStore(gmail.native);
    await inbox.load();
    const app = await render(
      <GmailMessageBody
        inbox={inbox}
        id={id}
      />,
    );
    try {
      const request = gmail.native.gmailRequest;
      let release: () => void = () => undefined;
      // oxlint-disable-next-line promise/avoid-new -- Hold Gmail's answer until the download is cancelled.
      const held = new Promise<void>((resolve) => {
        release = resolve;
      });
      gmail.native.gmailRequest = async (...args) => {
        await held;
        return request(...args);
      };
      const download = await screen.findByLabelText('Download notes.txt');
      await fireEvent.press(download);
      expect(screen.getByText('Downloading…')).toBeOnTheScreen();
      await fireEvent.press(
        screen.getByLabelText('Cancel downloading notes.txt'),
      );
      await act(async () => {
        release();
        await Promise.resolve();
      });
      expect(screen.getByLabelText('Download notes.txt')).toBeOnTheScreen();
      gmail.native.gmailRequest = request;

      gmail.fail({ code: 'unavailable' });
      await fireEvent.press(screen.getByLabelText('Download notes.txt'));
      await expect(
        screen.findByText(
          'Gmail could not be reached to download this attachment.',
        ),
      ).resolves.toBeOnTheScreen();
      await fireEvent.press(
        screen.getByLabelText('Try Again to download notes.txt'),
      );
      await expect(
        screen.findByLabelText('Open notes.txt'),
      ).resolves.toBeOnTheScreen();
      expect(gmail.savedFiles.size).toBe(1);
    } finally {
      await app.unmount();
    }
  });

  it('says an attachment did not download when saving it fails, and Try Again downloads it', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail();
    const id = gmail.deliver({ content: { text: 'Notes attached.' } });
    const inbox = createInboxStore(gmail.native);
    await inbox.load();
    const app = await render(
      <GmailMessageBody
        inbox={inbox}
        id={id}
      />,
    );
    const save = gmail.native.saveAttachment;
    gmail.native.saveAttachment = () => {
      gmail.native.saveAttachment = save;
      return Promise.reject(new Error('Synthetic save failure'));
    };
    try {
      await fireEvent.press(await screen.findByLabelText('Download notes.txt'));
      await expect(
        screen.findByText(
          'This attachment didn’t download. Choose Try Again to download it.',
        ),
      ).resolves.toBeOnTheScreen();
      expect(gmail.savedFiles.size).toBe(0);
      await fireEvent.press(
        screen.getByLabelText('Try Again to download notes.txt'),
      );
      await expect(
        screen.findByLabelText('Open notes.txt'),
      ).resolves.toBeOnTheScreen();
      expect(gmail.savedFiles.size).toBe(1);
    } finally {
      await app.unmount();
    }
  });
});

// An iPhone reader's Save to Files outcomes around one message body.
function SavingReader({
  inbox,
  id,
  readable = true,
  other,
}: {
  readonly inbox: ReturnType<typeof createInboxStore>;
  readonly id: string;
  // False while storage is locked.
  readonly readable?: boolean;
  // Another reader toast sharing the place, such as an Unsubscribe request's Undo Send.
  readonly other?: ReactNode;
}) {
  const saving = useSaveOutcome(id, readable);
  return (
    <SaveOutcomeContext value={saving.start}>
      <SaveFailedNotice shown={saving.shown} />
      <GmailMessageBody
        inbox={inbox}
        id={id}
      />
      <SaveOutcomeToast
        shown={saving.shown}
        bottom={0}
        other={other}
      />
    </SaveOutcomeContext>
  );
}

// Renders a reader around one downloaded notes.txt, with its context menu and Save to Files… item.
const openSaving = async (other?: ReactNode) => {
  const gmail = createSyntheticGmail();
  const id = gmail.deliver({ content: { text: 'Notes attached.' } });
  const inbox = createInboxStore(gmail.native);
  await inbox.load();
  const app = await render(
    <SavingReader
      inbox={inbox}
      id={id}
      other={other}
    />,
  );
  await fireEvent.press(await screen.findByLabelText('Download notes.txt'));
  const menu = contextMenuOf(await screen.findByLabelText('Open notes.txt'));
  const sections: ReadonlyArray<{
    items: ReadonlyArray<{ id: string; title: string }>;
  }> = menu.props.sections;
  const items = sections.flatMap((section) => section.items);
  const save = async () => {
    const item = items.find(({ title }) => title === 'Save to Files…');
    await fireEvent(menu, 'select', { nativeEvent: { id: item?.id } });
  };
  return { gmail, inbox, id, app, menu, items, save };
};

describe('saving a received attachment to Files', () => {
  it('titles the menu with the file name and names the saved copy and its folder with Show', async () => {
    expect.hasAssertions();
    const show = jest.spyOn(Linking, 'openURL').mockResolvedValue(undefined);
    const { app, menu, items, save } = await openSaving();
    try {
      expect({
        title: menu.props.menuTitle,
        titles: items.map(({ title }) => title),
      }).toStrictEqual({
        title: 'notes.txt',
        titles: ['Quick Look', 'Save to Files…', 'Share…'],
      });
      await save();
      await expect(
        screen.findByText('Saved to Downloads'),
      ).resolves.toBeOnTheScreen();
      expect(screen.getByText('notes 2.txt')).toBeOnTheScreen();
      await fireEvent.press(screen.getByLabelText('Show notes 2.txt in Files'));
      expect(show).toHaveBeenCalledWith(
        'shareddocuments:///Downloads/notes%202.txt',
      );
    } finally {
      await app.unmount();
      show.mockRestore();
    }
  });

  // #3628: Show opens Files links only; the reader's link opening never takes a saved copy.
  it('opens nothing from Show for a saved copy reported by a file URL', async () => {
    expect.hasAssertions();
    const show = jest.spyOn(Linking, 'openURL').mockResolvedValue(undefined);
    const { gmail, app, save } = await openSaving();
    jest.spyOn(gmail.native, 'presentAttachment').mockResolvedValueOnce({
      name: 'notes 2.txt',
      folder: 'Downloads',
      show: 'file:///Downloads/notes%202.txt',
    });
    try {
      await save();
      await fireEvent.press(
        await screen.findByLabelText('Show notes 2.txt in Files'),
      );
      expect(show).not.toHaveBeenCalled();
    } finally {
      await app.unmount();
      jest.restoreAllMocks();
    }
  });

  it('gives its place back to the reader’s other toast once the saved toast closes', async () => {
    expect.hasAssertions();
    // Only the saved toast's timer is controlled.
    jest.useFakeTimers({
      doNotFake: ['nextTick', 'setImmediate', 'queueMicrotask'],
    });
    const { app, save } = await openSaving(<Text>Undo Send toast</Text>);
    try {
      await save();
      await expect(
        screen.findByText('Saved to Downloads'),
      ).resolves.toBeOnTheScreen();
      expect(screen.queryByText('Undo Send toast')).toBeNull();
      await act(async () => {
        jest.advanceTimersByTime(6000);
      });
      expect(screen.getByText('Undo Send toast')).toBeOnTheScreen();
    } finally {
      await app.unmount();
      jest.useRealTimers();
    }
  });

  it('says nothing when the person cancels the picker', async () => {
    expect.hasAssertions();
    const { gmail, app, save } = await openSaving();
    try {
      gmail.cancelSave();
      await save();
      expect({
        presentations: gmail.presentations,
        failed: screen.queryByText('Couldn’t save “notes.txt”'),
        saved: screen.queryByText('Saved to Downloads'),
      }).toStrictEqual({
        presentations: [{ name: 'notes.txt', action: 'save' }],
        failed: null,
        saved: null,
      });
    } finally {
      await app.unmount();
    }
  });

  it('reports nothing for a save that finishes after storage locked and unlocked again', async () => {
    expect.hasAssertions();
    const { gmail, inbox, id, app, save } = await openSaving();
    const announce = jest.spyOn(AccessibilityInfo, 'announceForAccessibility');
    const picker = Promise.withResolvers<unknown>();
    jest
      .spyOn(gmail.native, 'presentAttachment')
      .mockReturnValueOnce(picker.promise);
    try {
      await save();
      await app.rerender(
        <SavingReader
          inbox={inbox}
          id={id}
          readable={false}
        />,
      );
      await app.rerender(
        <SavingReader
          inbox={inbox}
          id={id}
        />,
      );
      await act(async () => {
        picker.resolve({
          name: 'notes 2.txt',
          folder: 'Downloads',
          show: 'shareddocuments:///Downloads/notes%202.txt',
        });
      });
      expect({
        saved: screen.queryByText('Saved to Downloads'),
        announced: announce.mock.calls,
      }).toStrictEqual({ saved: null, announced: [] });
    } finally {
      await app.unmount();
      jest.restoreAllMocks();
    }
  });

  it('leaves the reader’s other toast in place beside a failed save’s notice', async () => {
    expect.hasAssertions();
    const { gmail, app, save } = await openSaving(<Text>Undo Send toast</Text>);
    try {
      gmail.failPresent('unavailable');
      await save();
      await expect(
        screen.findByText('Couldn’t save “notes.txt”'),
      ).resolves.toBeOnTheScreen();
      expect(screen.getByText('Undo Send toast')).toBeOnTheScreen();
    } finally {
      await app.unmount();
    }
  });

  it('says a failed save saved nothing and offers Save to Files… again', async () => {
    expect.hasAssertions();
    const { gmail, app, save } = await openSaving();
    try {
      gmail.failPresent('unavailable');
      await save();
      await expect(
        screen.findByText('Couldn’t save “notes.txt”'),
      ).resolves.toBeOnTheScreen();
      expect(screen.getByText('The file was not saved.')).toBeOnTheScreen();
      await fireEvent.press(screen.getByLabelText('Save notes.txt to Files'));
      await expect(
        screen.findByText('Saved to Downloads'),
      ).resolves.toBeOnTheScreen();
      expect(
        screen.queryByText('Couldn’t save “notes.txt”'),
      ).not.toBeOnTheScreen();
    } finally {
      await app.unmount();
    }
  });
});

// The IMAP Inbox's only listed message.
const imapMessageId = (inbox: ReturnType<typeof createImapInbox>) => {
  const state = inbox.getSnapshot();
  const id = state.kind === 'ready' ? state.messages[0]?.id : undefined;
  if (id === undefined) {
    throw new Error('Expected the delivered IMAP message');
  }
  return id;
};

// The IMAP reader lists the same rows from the message source it downloaded.
describe('received attachments in IMAP mail', () => {
  it('downloads, opens and shares an IMAP attachment, and says when the mail server cannot be reached', async () => {
    expect.hasAssertions();
    const imap = createSyntheticImap();
    imap.deliver('INBOX', {
      subject: 'Report',
      raw: [
        'From: Synthetic Sender <sender@example.invalid>',
        'To: alex@example.invalid',
        'Subject: Report',
        'MIME-Version: 1.0',
        'Content-Type: multipart/mixed; boundary="mixed"',
        '',
        '--mixed',
        'Content-Type: text/plain; charset=utf-8',
        '',
        'Report attached.',
        '--mixed',
        'Content-Type: application/pdf; name="report.pdf"',
        'Content-Disposition: attachment; filename="report.pdf"',
        'Content-Transfer-Encoding: base64',
        '',
        Buffer.from('%PDF-1.7 synthetic').toString('base64'),
        '--mixed--',
      ].join('\r\n'),
    });
    const inbox = createImapInbox(imap.native, { connection: 'imap-a' });
    await inbox.load();
    const id = imapMessageId(inbox);
    const app = await render(
      <ImapMessageBody
        inbox={inbox}
        id={id}
      />,
    );
    try {
      await expect(
        screen.findByText('1 attachment'),
      ).resolves.toBeOnTheScreen();
      expect(screen.getByText('18 bytes')).toBeOnTheScreen();

      imap.server.failure = 'offline';
      await fireEvent.press(screen.getByLabelText('Download report.pdf'));
      await expect(
        screen.findByText(
          'The mail server could not be reached to download this attachment.',
        ),
      ).resolves.toBeOnTheScreen();
      imap.server.failure = undefined;
      await fireEvent.press(
        screen.getByLabelText('Try Again to download report.pdf'),
      );
      await fireEvent.press(await screen.findByLabelText('Open report.pdf'));
      await fireEvent.press(screen.getByLabelText('Share report.pdf'));
      expect({
        saved: [...imap.files.savedFiles.values()].map(({ name }) => name),
        presentations: imap.files.presentations,
      }).toStrictEqual({
        saved: ['report.pdf'],
        presentations: [
          { name: 'report.pdf', action: 'open' },
          { name: 'report.pdf', action: 'share' },
        ],
      });
    } finally {
      await app.unmount();
    }
    // Closing the reader deletes the Downloaded Attachment.
    expect(imap.files.savedFiles.size).toBe(0);
  });
});
