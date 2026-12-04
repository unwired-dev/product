import type { TurboModule } from 'react-native';

import { createInboxStore } from '@private-email/mail-core/inbox-store';
import { singleMailbox } from '@private-email/mail-core/mailboxes';
import { createSyntheticGmail } from '@private-email/mail-core/testing/gmail-mailbox';
import { syntheticMailboxes } from '@private-email/mail-core/testing/registration-vault';
import {
  act,
  fireEvent,
  render,
  screen,
  waitFor,
} from '@testing-library/react-native';
import { ScrollView, TurboModuleRegistry } from 'react-native';

import { errorReporting } from '../src/host.ts';
import { InboxProvider } from '../src/mailbox.tsx';
import { MessageDetail } from '../src/message-detail.tsx';
import { sheetShown } from './native-alert.ts';

// oxlint-disable-next-line vitest/prefer-import-in-mock -- Jest's host adapter boundary.
jest.mock('../src/private-storage.ts', () => ({
  __esModule: true,
  mailboxes: undefined,
}));

const alex = syntheticMailboxes['alex@example.invalid'];

// Six messages of one Thread, Sender 0 the newest, beside an unrelated message. Gmail answers each
// body download only when the test answers it, recording the order the downloads started in.
async function threadMailbox() {
  const gmail = createSyntheticGmail({ messages: 0 });
  const ids: string[] = [];
  for (const index of [5, 4, 3, 2, 1, 0]) {
    ids[index] = gmail.deliver({
      from: `Sender ${index} <sender${index}@example.invalid>`,
      subject: 'Lisbon weekend',
      content:
        index === 3
          ? {
              html: '<p>Body 3 <a href="https://example.invalid/map">map</a></p>',
            }
          : { text: `Body ${index}` },
      ...(index === 5 ? {} : { thread: ids[5] }),
    });
  }
  const lone = gmail.deliver({
    from: 'Pat Doe <pat@example.invalid>',
    subject: 'Elsewhere',
    content: { text: 'Lone body' },
  });
  const started: string[] = [];
  const replies = new Map<string, () => void>();
  const { gmailRequest } = gmail.native;
  gmail.native.gmailRequest = async (...request) => {
    if (
      request[1].some(([key, value]) => key === 'format' && value === 'full')
    ) {
      const id = request[0].slice('messages/'.length);
      started.push(id);
      // oxlint-disable-next-line promise/avoid-new -- Hold Gmail's answer until the test gives it.
      await new Promise<void>((resolve) => {
        replies.set(id, resolve);
      });
    }
    return gmailRequest(...request);
  };
  const answerAll = async () => {
    await act(async () => {
      for (const reply of replies.values()) {
        reply();
      }
      await Promise.resolve();
    });
  };
  const store = createInboxStore(gmail.native);
  await store.load();
  // The connection, with the address the reader's mailbox line names.
  const single = singleMailbox(store, alex);
  let listed = single.getSnapshot();
  let shown = listed.map((each) => ({
    ...each,
    address: 'alex@example.invalid',
  }));
  const mailboxes = {
    ...single,
    getSnapshot: () => {
      const next = single.getSnapshot();
      if (next !== listed) {
        listed = next;
        shown = next.map((each) => ({
          ...each,
          address: 'alex@example.invalid',
        }));
      }
      return shown;
    },
  };
  // Opens Sender `index`'s message, or the unrelated one.
  const open = async (index: number | 'lone') =>
    render(
      <InboxProvider mailboxes={mailboxes}>
        <MessageDetail
          mailbox={alex}
          id={index === 'lone' ? lone : (ids[index] ?? '')}
        />
      </InboxProvider>,
    );
  // Delivers a reply to the unrelated message, and syncs it.
  const arrive = async () => {
    gmail.deliver({
      from: 'Sender 9 <sender9@example.invalid>',
      subject: 'Elsewhere',
      content: { text: 'Body 9' },
      thread: lone,
    });
    await act(async () => {
      await store.load();
    });
  };
  return { ids, started, answerAll, open, arrive, store };
}

// Makes the store's body read for one message throw, as a body that fails while it is drawn
// does, until healed.
function failBody(
  store: ReturnType<typeof createInboxStore>,
  failing: string | undefined,
) {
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

// The reader, and the opened message's section in it: the outermost view under the reader's
// content that lays out and holds the opened sender.
const openedIn = (sender: string) => {
  let section = undefined;
  let reader = screen.getByText(sender).parent;
  while (reader !== null && reader.props.contentContainerStyle === undefined) {
    if (typeof reader.type === 'string' && reader.props.onLayout) {
      section = reader;
    }
    reader = reader.parent;
  }
  if (reader === null || section === undefined) {
    throw new Error('Expected the reader and the opened message');
  }
  return { reader, section };
};

// The window host, as the reader's zoom control sees it.
const commandModule = (host: TurboModule) => {
  const get = TurboModuleRegistry.get.bind(TurboModuleRegistry);
  jest
    .spyOn(TurboModuleRegistry, 'get')
    .mockImplementation((name) =>
      name === 'UnwiredCommands' ? host : get(name),
    );
};

const senders = () =>
  screen
    .getAllByText(/^(?:Sender \d|Pat Doe)$/u)
    .map((sender) => sender.props.children);

describe('mac thread reader', () => {
  it('shows every message of the Thread newest first, counting them on the mailbox line', async () => {
    expect.hasAssertions();
    const { answerAll, open } = await threadMailbox();
    await open(0);
    await waitFor(async () => {
      await answerAll();
      expect(screen.getAllByText(/^Body \d$/u)).toHaveLength(5);
    });
    expect({
      html: screen.getAllByRole('link', { name: 'map' }).length,
      subject: screen.getAllByRole('header', { name: 'Lisbon weekend' }).length,
      senders: senders(),
      bodies: screen
        .getAllByText(/^Body \d$/u)
        .map((body) => String(body.props.children)),
      // As VoiceOver reads it.
      mailbox: screen.getByLabelText(/^In alex@example\.invalid/u).props
        .accessibilityLabel,
    }).toStrictEqual({
      html: 1,
      subject: 1,
      senders: [
        'Sender 0',
        'Sender 1',
        'Sender 2',
        'Sender 3',
        'Sender 4',
        'Sender 5',
      ],
      // Body 3 is formatted.
      bodies: ['Body 0', 'Body 1', 'Body 2', 'Body 4', 'Body 5'],
      mailbox: 'In alex@example.invalid · 6 messages',
    });
  });

  it('shows Try Again in place of a body that fails to render, reports it, and renders it again', async () => {
    expect.hasAssertions();
    const { answerAll, open, ids, store } = await threadMailbox();
    const { fault, heal } = failBody(store, ids[1]);
    const capture = jest
      .spyOn(errorReporting, 'capture')
      .mockReturnValue(undefined);
    // React logs the caught failure.
    const logged = jest.spyOn(console, 'error').mockReturnValue(undefined);
    try {
      await open(0);
      await waitFor(async () => {
        await answerAll();
        expect(screen.getAllByText(/^Body \d$/u)).toHaveLength(4);
      });
      expect(
        screen.getByText(
          'This message didn’t open. Your saved mail has been kept. Choose Try Again to open it again.',
        ),
      ).toBeOnTheScreen();
      expect(capture).toHaveBeenCalledWith(fault);
      // The Thread's other messages, and the failing message's sender, stay.
      expect(senders()).toHaveLength(6);

      heal();
      await act(async () => {
        await fireEvent.press(
          screen.getByRole('button', { name: 'Try Again' }),
        );
      });
      await waitFor(async () => {
        await answerAll();
        expect(screen.getByText('Body 1')).toBeOnTheScreen();
      });
      expect(screen.queryByText(/This message didn’t open/u)).toBeNull();
    } finally {
      capture.mockRestore();
      logged.mockRestore();
    }
  });

  it('shows a message without other Thread messages alone, as before', async () => {
    expect.hasAssertions();
    const { answerAll, open } = await threadMailbox();
    await open('lone');
    await waitFor(async () => {
      await answerAll();
      expect(screen.getByText('Lone body')).toBeOnTheScreen();
    });
    expect({
      senders: senders(),
      mailbox: screen.getByText(/^In alex@example\.invalid/u).props.children,
    }).toStrictEqual({
      senders: ['Pat Doe'],
      mailbox: 'In alex@example.invalid',
    });
  });

  it('loads the opened body first, then the others by distance, and scrolls to the opened message once', async () => {
    expect.hasAssertions();
    const scrollTo = jest
      .spyOn(ScrollView.prototype, 'scrollTo')
      .mockReturnValue(undefined);
    // React Native's Jest ScrollView keeps one scrollTo mock across tests.
    scrollTo.mockClear();
    const { ids, started, answerAll, open } = await threadMailbox();
    await open(2);
    await waitFor(async () => {
      await answerAll();
      expect(started).toHaveLength(6);
    });
    expect(started.map((id) => ids.indexOf(id))).toStrictEqual([
      2, 1, 3, 0, 4, 5,
    ]);

    // AppKit's reports of one layout, in its order: the reader's height, its content's, then
    // where the opened section lies in it.
    const { reader, section } = openedIn('Sender 2');
    const height = async (value: number) =>
      fireEvent(reader, 'layout', {
        nativeEvent: { layout: { x: 0, y: 0, width: 600, height: value } },
      });
    const extent = async (value: number) =>
      fireEvent(reader, 'contentSizeChange', 600, value);
    const at = async (y: number) =>
      fireEvent(section, 'layout', {
        nativeEvent: { layout: { x: 0, y, width: 600, height: 300 } },
      });
    const report = async (
      ...reports: ReadonlyArray<() => Promise<unknown>>
    ) => {
      await act(async () => {
        for (const each of reports) {
          await each();
        }
        // oxlint-disable-next-line promise/avoid-new -- Let the reader weigh the reports.
        await new Promise((resolve) => {
          setTimeout(resolve, 0);
        });
      });
    };
    // The content reaches a viewport beyond the opened message before the reader scrolls to it,
    // however short the messages from it on are, and wherever a body above it moves it first.
    await report(
      async () => height(700),
      async () => extent(900),
      async () => at(480),
    );
    await report(
      async () => extent(1820),
      async () => at(1400),
    );
    expect(scrollTo).not.toHaveBeenCalled();
    await report(async () => extent(2100));
    // The messages above it laying out later leave the scrolling to AppKit, which keeps what the
    // reader shows in place.
    await report(
      async () => extent(2300),
      async () => at(1600),
    );
    expect(scrollTo.mock.calls).toStrictEqual([[{ y: 1400, animated: false }]]);
    expect(reader).toHaveProp(
      'contentContainerStyle',
      expect.arrayContaining([{ minHeight: 2300 }]),
    );
    jest.restoreAllMocks();
  });

  it('leaves the reader where the person read when a reply arrives', async () => {
    expect.hasAssertions();
    const scrollTo = jest
      .spyOn(ScrollView.prototype, 'scrollTo')
      .mockReturnValue(undefined);
    scrollTo.mockClear();
    const { answerAll, open, arrive } = await threadMailbox();
    await open('lone');
    await answerAll();
    const layOut = async (y: number) => {
      const { reader, section } = openedIn('Pat Doe');
      await act(async () => {
        await fireEvent(reader, 'layout', {
          nativeEvent: { layout: { x: 0, y: 0, width: 600, height: 700 } },
        });
        await fireEvent(reader, 'contentSizeChange', 600, 5000);
        await fireEvent(section, 'layout', {
          nativeEvent: { layout: { x: 0, y, width: 600, height: 300 } },
        });
        // oxlint-disable-next-line promise/avoid-new -- Let the reader weigh the reports.
        await new Promise((resolve) => {
          setTimeout(resolve, 0);
        });
      });
    };
    await layOut(80);
    await arrive();
    await waitFor(async () => {
      await answerAll();
      expect(screen.getByText('Body 9')).toBeOnTheScreen();
    });
    await layOut(400);
    expect(scrollTo.mock.calls).toStrictEqual([]);
    expect(
      openedIn('Pat Doe').reader.props.maintainVisibleContentPosition,
    ).toStrictEqual({ minIndexForVisible: 0 });
    jest.restoreAllMocks();
  });

  it("keeps an opened plain-text message's zoom off when another Thread message is formatted", async () => {
    expect.hasAssertions();
    const host: TurboModule &
      Readonly<{
        addListener: () => void;
        removeListeners: () => void;
        setMessageZoomable: ReturnType<typeof jest.fn>;
        setMessagePrintable: () => void;
      }> = {
      addListener: () => undefined,
      removeListeners: () => undefined,
      setMessageZoomable: jest.fn(),
      setMessagePrintable: () => undefined,
    };
    commandModule(host);
    const { answerAll, open } = await threadMailbox();
    await open(0);
    await waitFor(async () => {
      await answerAll();
      expect(screen.getByRole('link', { name: 'map' })).toBeOnTheScreen();
    });
    expect(host.setMessageZoomable).not.toHaveBeenCalled();
    jest.restoreAllMocks();
  });

  it("confirms a link in another Thread message's body", async () => {
    expect.hasAssertions();
    const { answerAll, open } = await threadMailbox();
    await open(0);
    await waitFor(async () => {
      await answerAll();
      expect(screen.getByRole('link', { name: 'map' })).toBeOnTheScreen();
    });
    await fireEvent.press(screen.getByRole('link', { name: 'map' }));
    expect(sheetShown()).toMatchObject({
      title: 'Open this link in your browser?',
      passage: 'https://example.invalid/map',
    });
  });
});
