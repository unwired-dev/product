import { createImapInbox } from '@private-email/mail-core/imap-inbox';
import { createInboxStore } from '@private-email/mail-core/inbox-store';
import { singleMailbox } from '@private-email/mail-core/mailboxes';
import { createSyntheticGmail } from '@private-email/mail-core/testing/gmail-mailbox';
import { createSyntheticImap } from '@private-email/mail-core/testing/imap-mailbox';
import { syntheticMailboxes } from '@private-email/mail-core/testing/registration-vault';
import {
  act,
  fireEvent,
  render,
  screen,
  waitFor,
  within,
} from '@testing-library/react-native';
import { Dimensions, ScrollView, StyleSheet } from 'react-native';

import { CommandPaletteProvider } from '../src/command-palette.tsx';
import { errorReporting } from '../src/host.ts';
import { createWindowBar, WindowBarContext } from '../src/inbox-bar.tsx';
import { InboxProvider } from '../src/mailbox.tsx';
import { ThreadView } from '../src/message-detail.tsx';

// oxlint-disable-next-line vitest/prefer-import-in-mock -- Jest's host adapter boundary.
jest.mock('../src/private-storage.ts', () => ({
  __esModule: true,
  mailboxes: undefined,
}));

// oxlint-disable-next-line vitest/prefer-import-in-mock -- Jest requires a module name, not a dynamic import.
jest.mock('react-native-screens/experimental', () => ({
  SafeAreaView: jest.requireActual('react-native').View,
}));

// oxlint-disable-next-line vitest/prefer-import-in-mock -- The palette sheet clears the status bar itself; the host has no inset here.
jest.mock('react-native-safe-area-context', () => ({
  useSafeAreaInsets: () => ({ top: 0, left: 0, right: 0, bottom: 0 }),
}));

const alex = syntheticMailboxes['alex@example.invalid'];

// One Gmail thread of three messages, the newest a plain-text reply and the middle one an HTML
// reply quoting with Gmail's markup, beside an unrelated message.
function threadMailbox() {
  const gmail = createSyntheticGmail();
  const first = gmail.deliver({
    from: 'Maya Chen <maya@example.invalid>',
    subject: 'Planning',
    content: { text: 'Can we meet on Tuesday?' },
  });
  const middle = gmail.deliver({
    from: 'Alex Rivera <alex@example.invalid>',
    subject: 'Re: Planning',
    thread: first,
    content: {
      html:
        '<p>Tuesday works for me. <a href="https://example.invalid/agenda">Agenda</a></p>' +
        '<div class="gmail_quote">' +
        '<div class="gmail_attr">On Monday, Maya Chen wrote:</div>' +
        '<blockquote class="gmail_quote"><p>Original agenda</p></blockquote></div>',
    },
  });
  gmail.deliver({
    from: 'Sam Lee <sam@example.invalid>',
    subject: 'Re: Planning',
    thread: first,
    content: {
      text: 'See you then.\n\nOn Monday, Alex Rivera wrote:\n> Earlier reply\n>\n> > Older quote',
    },
  });
  gmail.deliver({
    from: 'Pat Doe <pat@example.invalid>',
    subject: 'Elsewhere',
  });
  return { gmail, native: gmail.native, middle };
}

// Six messages of one thread, Sender 0 the newest; Gmail answers each body download only when the
// test answers it, recording the order the downloads started in.
function longThread() {
  const gmail = createSyntheticGmail();
  const ids: string[] = [];
  for (const index of [5, 4, 3, 2, 1, 0]) {
    ids[index] = gmail.deliver({
      from: `Sender ${index} <sender${index}@example.invalid>`,
      subject: 'Long thread',
      content: { text: `Body ${index}` },
      ...(index === 5 ? {} : { thread: ids[5] }),
    });
  }
  const started: string[] = [];
  const replies = new Map<string, () => void>();
  const { gmailRequest } = gmail.native;
  gmail.native.gmailRequest = async (...request) => {
    if (
      request[1].some(([key, value]) => key === 'format' && value === 'full')
    ) {
      const id = request[0].slice('messages/'.length);
      started.push(id);
      const answered = Promise.withResolvers<undefined>();
      replies.set(id, () => {
        answered.resolve(undefined);
      });
      await answered.promise;
    }
    return gmailRequest(...request);
  };
  const answer = async (index: number) => {
    const id = ids[index] ?? '';
    await waitFor(() => {
      expect(replies.has(id)).toBe(true);
    });
    await act(() => {
      replies.get(id)?.();
    });
  };
  return { gmail, ids, started, answer };
}

// Makes the store's body read for one message throw, as a body that fails while it is drawn
// does, until healed.
function failBody(store: ReturnType<typeof createInboxStore>, failing: string) {
  const fault = new TypeError('Cannot read properties of undefined');
  const { messageBody } = store;
  const read = jest
    .spyOn(store, 'messageBody')
    .mockImplementation((id, reader) => {
      if (id === failing) {
        throw fault;
      }
      return messageBody(id, reader);
    });
  return {
    fault,
    heal: () => {
      read.mockRestore();
    },
  };
}

// A Thread message's section, found by its sender header: the nearest ancestor that reports
// its layout for scrolling. The open Command Palette hides it from accessibility.
const messageBy = (sender: string) => {
  let section = screen.getByText(sender, {
    includeHiddenElements: true,
  }).parent;
  while (section !== null && section.props.onLayout === undefined) {
    section = section.parent;
  }
  if (section === null) {
    throw new Error(`Expected the message from ${sender}`);
  }
  return section;
};

// A Thread message's sender header: the one accessibility element its sender details make up.
const headerBy = (sender: string) => {
  let header = screen.getByText(sender).parent;
  while (header !== null && header.props.accessible !== true) {
    header = header.parent;
  }
  if (header === null) {
    throw new Error(`Expected the header of ${sender}`);
  }
  return header;
};

// The reader's scroll view, found from the opened message.
const reader = (sender = 'Alex Rivera') => {
  let scroll = messageBy(sender).parent;
  while (scroll !== null && scroll.props.contentContainerStyle === undefined) {
    scroll = scroll.parent;
  }
  if (scroll === null) {
    throw new Error('Expected the reader');
  }
  return scroll;
};

const readerContent = () =>
  StyleSheet.flatten(reader().props.contentContainerStyle);

// Scrolls the reader to show this range of its content.
const scrollReader = async (
  offset: number,
  height: number,
  sender = 'Alex Rivera',
) => {
  await act(async () => {
    await fireEvent(reader(sender), 'scroll', {
      nativeEvent: {
        contentOffset: { y: offset },
        layoutMeasurement: { height },
      },
    });
  });
};

// Lays the Thread's messages out 300 points apart in a reader one viewport tall, showing them all.
const layOut = async (senders: readonly string[]) => {
  await act(async () => {
    for (const [index, sender] of senders.entries()) {
      await fireEvent(messageBy(sender), 'layout', {
        nativeEvent: {
          layout: { x: 0, y: index * 300, width: 320, height: 280 },
        },
      });
    }
  });
  await scrollReader(0, senders.length * 300, senders[0]);
};

// The rendered Thread view over the real Gmail store; only native scrolling is observed.
describe('thread view', () => {
  /* oxlint-disable vitest/max-expects -- One Thread journey checks membership, order, highlight, scrolling and quoted history. */
  it('stacks the thread newest first, keeps the opened message in place until the reader is dragged, and collapses quoted history', async () => {
    expect.hasAssertions();
    const scrollTo = jest
      .spyOn(ScrollView.prototype, 'scrollTo')
      .mockReturnValue(undefined);
    const { native, middle } = threadMailbox();
    const store = createInboxStore(native);
    await render(
      <InboxProvider mailboxes={singleMailbox(store, alex)}>
        <WindowBarContext value={createWindowBar()}>
          <ThreadView
            id={middle}
            mailbox={alex}
          />
        </WindowBarContext>
      </InboxProvider>,
    );
    await act(store.load);

    // The opened message stays scrolled into place as content above it lays out, until the
    // person drags the reader.
    const opened = messageBy('Alex Rivera');
    const layOutOpened = async (y: number) => {
      await act(async () => {
        await fireEvent(opened, 'layout', {
          nativeEvent: { layout: { x: 0, y, width: 320, height: 300 } },
        });
      });
    };
    await layOutOpened(480);
    await layOutOpened(900);
    await act(async () => {
      await fireEvent(reader(), 'scrollBeginDrag');
    });
    await layOutOpened(1200);
    expect(scrollTo.mock.calls).toStrictEqual([
      [{ y: 480, animated: false }],
      [{ y: 900, animated: false }],
    ]);

    await layOut(['Sam Lee', 'Alex Rivera', 'Maya Chen']);
    await expect(screen.findByText('See you then.')).resolves.toBeVisible();
    expect(screen.getByRole('header', { name: 'Re: Planning' })).toBeVisible();
    await expect(
      screen.findByText('Can we meet on Tuesday?'),
    ).resolves.toBeVisible();
    expect(
      screen
        .getAllByText(/^(?:Maya Chen|Alex Rivera|Sam Lee|Pat Doe)$/u)
        .map((sender) => sender.props.children),
    ).toStrictEqual(['Sam Lee', 'Alex Rivera', 'Maya Chen']);

    // The opened message is highlighted.
    // The final Thread body must scroll clear of the window's floating bar, which brings its own
    // scroll edge.
    expect(readerContent()).toMatchObject({ paddingBottom: 84 });
    expect(
      screen.queryByTestId('scroll-edge', { includeHiddenElements: true }),
    ).toBeNull();
    expect(headerBy('Alex Rivera')).toHaveProp('accessibilityState', {
      selected: true,
    });
    expect(headerBy('Sam Lee')).not.toHaveProp('accessibilityState', {
      selected: true,
    });
    // iPhone's flat Thread draws it as every other message, without a card or bar.
    expect(opened).not.toHaveStyle({ borderLeftWidth: 4 });

    // Quoted history starts collapsed in both replies, and the original has none to show.
    expect(screen.queryByText(/Earlier reply/u)).toBeNull();
    const document = await screen.findByTestId('message-webview');
    expect(document.props.source.html).toContain('Tuesday works for me.');
    expect(document.props.source.html).not.toContain('Original agenda');
    expect(
      screen.getAllByRole('button', { name: 'Show Quoted Text' }),
    ).toHaveLength(2);
    expect(
      within(messageBy('Maya Chen')).queryByRole('button', {
        name: 'Show Quoted Text',
      }),
    ).toBeNull();

    await act(async () => {
      await fireEvent.press(
        within(messageBy('Sam Lee')).getByRole('button', {
          name: 'Show Quoted Text',
        }),
      );
    });
    expect(screen.getByText(/On Monday, Alex Rivera wrote:/u)).toBeVisible();
    expect(screen.getByText(/Earlier reply/u)).toBeVisible();
    expect(
      screen.getByRole('button', { name: 'Hide Quoted Text' }),
    ).toHaveAccessibilityValue({ text: 'Expanded' });
    expect(
      screen.getByRole('button', { name: 'Show Quoted Text' }),
    ).toHaveAccessibilityValue({ text: 'Collapsed' });

    await act(async () => {
      await fireEvent.press(
        screen.getByRole('button', { name: 'Show Quoted Text' }),
      );
    });
    const expanded = await screen.findByTestId('message-webview');
    expect(expanded.props.source.html).toContain('Original agenda');
  });
  /* oxlint-enable vitest/max-expects */

  it('marks only the opened message of a Thread read', async () => {
    expect.hasAssertions();
    const { gmail, native, middle } = threadMailbox();
    const store = createInboxStore(native);
    await render(
      <InboxProvider mailboxes={singleMailbox(store, alex)}>
        <ThreadView
          id={middle}
          mailbox={alex}
        />
      </InboxProvider>,
    );
    await act(store.load);
    await waitFor(() => {
      expect(gmail.modifies).toStrictEqual([
        { id: middle, add: [], remove: ['UNREAD'] },
      ]);
    });
  });

  it('keeps a link confirmation while another message of the thread toggles its quoted text', async () => {
    expect.hasAssertions();
    const { native, middle } = threadMailbox();
    const store = createInboxStore(native);
    await render(
      <InboxProvider mailboxes={singleMailbox(store, alex)}>
        <ThreadView
          id={middle}
          mailbox={alex}
        />
      </InboxProvider>,
    );
    await act(store.load);
    await layOut(['Sam Lee', 'Alex Rivera', 'Maya Chen']);
    await screen.findByTestId('message-webview');
    // The system alert is modal, so the toggles are found before it opens.
    const toggle = (sender: string) =>
      within(messageBy(sender)).getByRole('button', {
        name: 'Show Quoted Text',
      });
    const otherToggle = toggle('Sam Lee');
    const ownToggle = toggle('Alex Rivera');
    await act(async () => {
      await fireEvent.press(
        within(messageBy('Alex Rivera')).getByRole('link', {
          name: 'Agenda',
        }),
      );
    });
    expect(screen.getByText('Open this link in your browser?')).toBeVisible();

    await act(async () => {
      await fireEvent.press(otherToggle);
    });
    expect(screen.getByText('Open this link in your browser?')).toBeVisible();

    // Collapsing or expanding the link's own message discards it.
    await act(async () => {
      await fireEvent.press(ownToggle);
    });
    expect(screen.queryByText('Open this link in your browser?')).toBeNull();
  });

  it('loads the opened and visible bodies first, reorders on scrolling, and mounts only bodies near the viewport', async () => {
    expect.hasAssertions();
    const { gmail, ids, started, answer } = longThread();
    const senders = ids.map((_, index) => `Sender ${index}`);
    const store = createInboxStore(gmail.native);
    await render(
      <InboxProvider mailboxes={singleMailbox(store, alex)}>
        <ThreadView
          id={ids[4]}
          mailbox={alex}
        />
      </InboxProvider>,
    );
    await act(store.load);
    // Before any layout, the opened message and its nearest neighbor take the two loads.
    await waitFor(() => {
      expect(started).toStrictEqual([ids[4], ids[3]]);
    });

    // With Sender 1 and 2 visible, the one nearer the opened message overtakes the offscreen ones.
    await act(async () => {
      for (const [index, sender] of senders.entries()) {
        await fireEvent(messageBy(sender), 'layout', {
          nativeEvent: {
            layout: { x: 0, y: index * 300, width: 320, height: 280 },
          },
        });
      }
    });
    await scrollReader(310, 560, 'Sender 0');
    await answer(4);
    await waitFor(() => {
      expect(started).toStrictEqual([ids[4], ids[3], ids[2]]);
    });
    await expect(screen.findByText('Body 4')).resolves.toBeVisible();

    // Scrolling to the oldest message reprioritizes what still waits.
    await scrollReader(1210, 560, 'Sender 0');
    await answer(3);
    await waitFor(() => {
      expect(started).toStrictEqual([ids[4], ids[3], ids[2], ids[5]]);
    });

    // Every body still reaches this device, but only those within one viewport are shown.
    for (const index of [2, 5, 1, 0]) {
      await answer(index);
    }
    await waitFor(() => {
      expect(gmail.cachedBodies().size).toBe(6);
    });
    for (const index of [2, 3, 4, 5]) {
      await expect(screen.findByText(`Body ${index}`)).resolves.toBeVisible();
    }
    expect(screen.queryByText('Body 0')).toBeNull();
    expect(screen.queryByText('Body 1')).toBeNull();
    expect(started).toHaveLength(6);
  });

  it('ranks a newly visible body ahead of the opened message after dragging away', async () => {
    expect.hasAssertions();
    const { gmail, ids, started, answer } = longThread();
    const store = createInboxStore(gmail.native);
    await store.load();
    const held = ids.slice(0, 2).map((id) => store.readMessage(id));
    await waitFor(() => {
      expect(started).toStrictEqual(ids.slice(0, 2));
    });
    await render(
      <InboxProvider mailboxes={singleMailbox(store, alex)}>
        <ThreadView
          id={ids[4]}
          mailbox={alex}
        />
      </InboxProvider>,
    );
    await act(async () => {
      for (const [index] of ids.entries()) {
        await fireEvent(messageBy(`Sender ${index}`), 'layout', {
          nativeEvent: {
            layout: { x: 0, y: index * 300, width: 320, height: 280 },
          },
        });
      }
      await fireEvent(reader('Sender 0'), 'scrollBeginDrag');
    });
    await scrollReader(610, 200, 'Sender 0');
    await answer(0);
    await waitFor(() => {
      expect(started).toStrictEqual([ids[0], ids[1], ids[2]]);
    });
    for (const index of [1, 2, 3, 4, 5]) {
      await answer(index);
    }
    await Promise.all(held);
  });

  it('opens the Command Palette from the thread header beside its system Back', async () => {
    expect.hasAssertions();
    const { native, middle } = threadMailbox();
    const store = createInboxStore(native);
    await render(
      <InboxProvider mailboxes={singleMailbox(store, alex)}>
        <CommandPaletteProvider>
          <ThreadView
            id={middle}
            mailbox={alex}
          />
        </CommandPaletteProvider>
      </InboxProvider>,
    );
    await act(store.load);
    expect(screen.queryByTestId('system-back')).not.toBeNull();
    // The Thread's text fades out at the bottom edge, as the reader's does, and its last line
    // scrolls clear of the fade.
    expect(
      screen.getByTestId('scroll-edge', { includeHiddenElements: true }),
    ).toHaveStyle({ height: 140 });
    expect(readerContent()).toMatchObject({ paddingBottom: 140 });
    await fireEvent(
      await screen.findByRole('header', { name: 'Re: Planning' }),
      'accessibilityAction',
      { nativeEvent: { actionName: 'openCommandPalette' } },
    );
    const palette = within(screen.getByTestId('command-palette'));
    expect(
      palette.getByRole('header', {
        name: 'Selected Message · Re: Planning',
      }),
    ).toBeVisible();
    expect(
      palette.getByRole('button', {
        name: 'Reply. Not available for this message',
      }),
    ).toBeDisabled();
  });

  it('shows the message as unavailable when it is not cached', async () => {
    expect.hasAssertions();
    const { native } = threadMailbox();
    const store = createInboxStore(native);
    await render(
      <InboxProvider mailboxes={singleMailbox(store, alex)}>
        <ThreadView
          id="ffff"
          mailbox={alex}
        />
      </InboxProvider>,
    );
    await act(store.load);
    await expect(
      screen.findByText('Message unavailable'),
    ).resolves.toBeVisible();
  });

  it('shows Try Again in place of a body that fails to render, reports it, and renders it again', async () => {
    expect.hasAssertions();
    const { native, middle } = threadMailbox();
    const store = createInboxStore(native);
    const { fault, heal } = failBody(store, middle);
    const capture = jest
      .spyOn(errorReporting, 'capture')
      .mockReturnValue(undefined);
    // React logs the caught failure.
    const logged = jest.spyOn(console, 'error').mockReturnValue(undefined);
    try {
      await render(
        <InboxProvider mailboxes={singleMailbox(store, alex)}>
          <ThreadView
            id={middle}
            mailbox={alex}
          />
        </InboxProvider>,
      );
      await act(store.load);
      await layOut(['Sam Lee', 'Alex Rivera', 'Maya Chen']);

      // Only the failing message's body is replaced; its header and the Thread's other messages stay.
      await expect(
        within(messageBy('Alex Rivera')).findByText(
          'This message didn’t open. Your saved mail has been kept. Choose Try Again to open it again.',
        ),
      ).resolves.toBeVisible();
      expect(capture).toHaveBeenCalledWith(fault);
      await expect(screen.findByText('See you then.')).resolves.toBeVisible();

      heal();
      await act(async () => {
        await fireEvent.press(
          within(messageBy('Alex Rivera')).getByRole('button', {
            name: 'Try Again',
          }),
        );
      });
      const document = await screen.findByTestId('message-webview');
      expect(document.props.source.html).toContain('Tuesday works for me.');
      expect(screen.queryByText(/This message didn’t open/u)).toBeNull();
    } finally {
      capture.mockRestore();
      logged.mockRestore();
    }
  });

  it('keeps Back and the cached unread count on a landscape iPhone', async () => {
    expect.hasAssertions();
    const window = Dimensions.get('window');
    // At the default text size: Jest's window reports an accessibility size, which wraps the subject.
    Dimensions.set({
      window: { ...window, width: 844, height: 390, fontScale: 1 },
    });
    try {
      const { native, middle } = threadMailbox();
      const store = createInboxStore(native);
      await render(
        <InboxProvider mailboxes={singleMailbox(store, alex)}>
          <ThreadView
            id={middle}
            mailbox={alex}
          />
        </InboxProvider>,
      );
      await act(store.load);
      await expect(
        screen.findByRole('header', { name: 'Re: Planning' }),
      ).resolves.toBeVisible();
      expect(screen.getByText('3 Messages')).toBeVisible();
      // Every delivered message but the opened one is unread, including the one outside the
      // Thread. The reader names and badges the system Back.
      expect(screen.getByTestId('system-back').props).toMatchObject({
        backLabel: 'Back, 3 unread',
        backCount: '3',
      });
    } finally {
      Dimensions.set({ window });
    }
  });
});

// An IMAP Inbox message whose Thread has a reply in Sent and one in Trash, beside a message of no
// Thread, with every folder's history downloaded.
async function imapThread() {
  const imap = createSyntheticImap();
  imap.addFolder('Sent', ['sent']);
  imap.addFolder('Trash', ['trash']);
  const root = '<lisbon@example.invalid>';
  const at = (day: number) => Date.UTC(2026, 10, day);
  const opened = `7.${imap.deliver('INBOX', {
    subject: 'Lisbon weekend',
    received: at(1),
    sender: 'Ana',
    address: 'ana@example.invalid',
    messageId: root,
    body: 'Shall we take the early train?',
  })}.INBOX`;
  const reply = `3.${imap.deliver('Sent', {
    subject: 'Re: Lisbon weekend',
    received: at(2),
    sender: 'Mara',
    address: 'mara@example.invalid',
    inReplyTo: root,
    body: 'See you at the station.',
  })}.Sent`;
  const trashed = `3.${imap.deliver('Trash', {
    subject: 'Re: Lisbon weekend',
    received: at(3),
    sender: 'Deleted',
    address: 'deleted@example.invalid',
    inReplyTo: root,
    body: 'Never mind.',
  })}.Trash`;
  const newest = `7.${imap.deliver('INBOX', {
    subject: 'Re: Lisbon weekend',
    received: at(3),
    sender: 'Ines',
    address: 'ines@example.invalid',
    inReplyTo: root,
    body: 'I will bring snacks.',
  })}.INBOX`;
  const lone = `7.${imap.deliver('INBOX', {
    subject: 'Elsewhere',
    received: at(4),
  })}.INBOX`;
  const inbox = createImapInbox(imap.native);
  await inbox.load();
  await waitFor(() => {
    const state = inbox.getSnapshot();
    expect(state.kind === 'ready' && state.history?.complete).toBe(true);
  });
  const open = async (id: string) =>
    render(
      <InboxProvider mailboxes={singleMailbox(inbox, 'imap')}>
        <ThreadView
          id={id}
          mailbox="imap"
        />
      </InboxProvider>,
    );
  return { inbox, open, opened, reply, newest, trashed, lone };
}

const senders = ['Ines', 'Mara', 'Ana'];

describe('imap thread view', () => {
  it('lists the Thread this device saved, newest first, in Sent too but not in Trash', async () => {
    expect.hasAssertions();
    const { open, opened } = await imapThread();
    await open(opened);
    await expect(screen.findByText('3 Messages')).resolves.toBeVisible();
    expect(
      screen
        .getAllByText(/^(?:Ana|Mara|Ines|Deleted)$/u)
        .map((sender) => sender.props.children),
    ).toStrictEqual(senders);
    await layOut(senders);
    await expect(
      screen.findByText('See you at the station.'),
    ).resolves.toBeVisible();
    await expect(
      screen.findByText('Shall we take the early train?'),
    ).resolves.toBeVisible();
    expect(screen.queryByText('Never mind.')).toBeNull();
  });

  it("names a read message's recipients beneath its sender in place of the address", async () => {
    expect.hasAssertions();
    const { open, opened } = await imapThread();
    await open(opened);
    await layOut(senders);
    await expect(
      screen.findByText('Shall we take the early train?'),
    ).resolves.toBeVisible();
    expect(
      within(headerBy('Ana')).getByText(/^to alex@example\.invalid/u),
    ).toBeVisible();
    expect(screen.queryByText('ana@example.invalid')).toBeNull();
  });

  it('downloads the bodies coming into view nearest the opened message first', async () => {
    expect.hasAssertions();
    const { inbox, open, opened, reply, newest } = await imapThread();
    const read = jest.spyOn(inbox, 'readMessage');
    await open(opened);
    await expect(screen.findByText('3 Messages')).resolves.toBeVisible();
    await layOut(senders);
    await expect(
      screen.findByText('I will bring snacks.'),
    ).resolves.toBeVisible();
    expect([...new Set(read.mock.calls.map(([id]) => id))]).toStrictEqual([
      opened,
      reply,
      newest,
    ]);
  });

  it('marks only the opened message read', async () => {
    expect.hasAssertions();
    const { inbox, open, opened, reply } = await imapThread();
    const read = jest.spyOn(inbox, 'readOpened');
    await open(opened);
    await expect(screen.findByText('3 Messages')).resolves.toBeVisible();
    expect(read.mock.calls.map(([message]) => message.id)).toStrictEqual([
      opened,
    ]);
    expect(inbox.message(reply)?.unread).toBe(true);
  });

  it('lists only Trash when opened from Trash', async () => {
    expect.hasAssertions();
    const { inbox, open, trashed } = await imapThread();
    // The person reads Trash, so its messages open.
    await act(async () => {
      await inbox.openFolder('Trash');
    });
    await open(trashed);
    await expect(screen.findByText('Never mind.')).resolves.toBeVisible();
    expect(screen.getByText('1 Message')).toBeVisible();
    expect(screen.queryByText('See you at the station.')).toBeNull();
  });

  it('shows a message that names no Thread alone', async () => {
    expect.hasAssertions();
    const { inbox, open, lone } = await imapThread();
    const saved = jest.spyOn(inbox, 'savedThread');
    await open(lone);
    await waitFor(() => {
      expect(saved).toHaveBeenCalledWith(lone);
    });
    await expect(screen.findByText('1 Message')).resolves.toBeVisible();
  });

  it('shows a message whose saved mail cannot be read alone', async () => {
    expect.hasAssertions();
    const { inbox, open, opened } = await imapThread();
    const saved = jest
      .spyOn(inbox, 'savedThread')
      .mockResolvedValue({ kind: 'failed' });
    await open(opened);
    await waitFor(() => {
      expect(saved).toHaveBeenCalledWith(opened);
    });
    await expect(screen.findByText('1 Message')).resolves.toBeVisible();
    expect(screen.queryByText('See you at the station.')).toBeNull();
  });
});
