import type { TurboModule } from 'react-native';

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
} from '@testing-library/react-native';
import { ScrollView, TurboModuleRegistry, View } from 'react-native';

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

// AppKit's report of the opened section's layout, which may come late, from an earlier layout;
// the reader measures where it lies in the layout committed last, `current`, 16 pt below what
// lies above it.
const sectionAt = async (
  section: ReturnType<typeof openedIn>['section'],
  y: number,
  current = y,
) => {
  Object.defineProperties(View.prototype, {
    offsetTop: { configurable: true, value: current },
    previousElementSibling: {
      configurable: true,
      value: { getBoundingClientRect: () => ({ bottom: current - 16 }) },
    },
  });
  await fireEvent(section, 'layout', {
    nativeEvent: { layout: { x: 0, y, width: 600, height: 300 } },
  });
};

// AppKit's report of the reader's content height, which may come late; the reader measures the
// content's height in the layout committed last, `current`, in its 700 pt viewport scrolled to
// `scrollTop`.
const contentOf = async (
  reader: ReturnType<typeof openedIn>['reader'],
  extent: number,
  { current = extent, scrollTop = 0 } = {},
) => {
  Object.defineProperty(View.prototype, 'offsetParent', {
    configurable: true,
    value: {
      getBoundingClientRect: () => ({ top: 0, height: current }),
      parentElement: {
        getBoundingClientRect: () => ({ height: 700 }),
        scrollTop,
      },
    },
  });
  await fireEvent(reader, 'contentSizeChange', 600, extent);
};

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
    const extent = async (value: number) => contentOf(reader, value);
    const at = async (y: number) => sectionAt(section, y);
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
        await contentOf(reader, 5000);
        await sectionAt(section, y);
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

// An IMAP Inbox message whose Thread has a reply in Sent and one in Trash, beside a message of no
// Thread, with every folder's history downloaded; opened in the Mac reader.
async function imapThread() {
  const imap = createSyntheticImap();
  imap.addFolder('Sent', ['sent']);
  imap.addFolder('Trash', ['trash']);
  const root = '<lisbon@example.invalid>';
  const id = (folder: string, uid: number) =>
    `${folder === 'INBOX' ? 7 : 3}.${uid}.${folder}`;
  const at = (day: number) => Date.UTC(2026, 10, day);
  const opened = id(
    'INBOX',
    imap.deliver('INBOX', {
      subject: 'Lisbon weekend',
      received: at(1),
      address: 'ana@example.invalid',
      messageId: root,
    }),
  );
  imap.deliver('Sent', {
    subject: 'Re: Lisbon weekend',
    received: at(2),
    address: 'mara@example.invalid',
    inReplyTo: root,
    body: 'See you at the station.',
  });
  imap.deliver('Trash', {
    subject: 'Re: Lisbon weekend',
    received: at(3),
    address: 'deleted@example.invalid',
    inReplyTo: root,
  });
  const lone = id(
    'INBOX',
    imap.deliver('INBOX', { subject: 'Elsewhere', received: at(4) }),
  );
  const inbox = await downloadedImap(imap);
  return { open: imapReader(inbox), inbox, opened, lone };
}

async function downloadedImap(imap: ReturnType<typeof createSyntheticImap>) {
  const inbox = createImapInbox(imap.native);
  await inbox.load();
  await waitFor(() => {
    const state = inbox.getSnapshot();
    expect(state.kind === 'ready' && state.history?.complete).toBe(true);
  });
  return inbox;
}

// Opens a message of this IMAP Inbox in the Mac reader.
function imapReader(inbox: ReturnType<typeof createImapInbox>) {
  const single = singleMailbox(inbox, 'mailbox');
  let listed = single.getSnapshot();
  let shown = listed;
  const mailboxes = {
    ...single,
    getSnapshot: () => {
      const next = single.getSnapshot();
      if (next !== listed) {
        listed = next;
        shown = next.map((each) => ({
          ...each,
          provider: 'imap' as const,
          address: 'mara@example.invalid',
        }));
      }
      return shown;
    },
  };
  return async (id: string) =>
    render(
      <InboxProvider mailboxes={mailboxes}>
        <MessageDetail
          mailbox="mailbox"
          id={id}
        />
      </InboxProvider>,
    );
}

describe('mac IMAP thread reader', () => {
  it('shows the Thread this device saved, in Sent too, but not its message in Trash', async () => {
    expect.hasAssertions();
    const { open, opened } = await imapThread();
    await open(opened);
    await expect(
      screen.findByText('In mara@example.invalid · 2 messages'),
    ).resolves.toBeOnTheScreen();
    expect(screen.getAllByText('Synthetic Sender')).toHaveLength(2);
    expect(screen.getByText(/mara@example\.invalid$/u)).toBeOnTheScreen();
    await expect(
      screen.findByText('See you at the station.'),
    ).resolves.toBeOnTheScreen();
    expect(screen.queryByText(/deleted@example\.invalid/u)).toBeNull();
  });

  it('shows the message alone when its saved mail cannot be read', async () => {
    expect.hasAssertions();
    const { open, inbox, opened } = await imapThread();
    const read = jest
      .spyOn(inbox, 'savedThread')
      .mockResolvedValue({ kind: 'failed' });
    await open(opened);
    await waitFor(() => {
      expect(read).toHaveBeenCalledWith(expect.any(String));
    });
    await expect(
      screen.findByText('In mara@example.invalid'),
    ).resolves.toBeOnTheScreen();
    expect(screen.getAllByText('Synthetic Sender')).toHaveLength(1);
  });

  it('scrolls to the older opened message once its saved Thread is read, after a layout', async () => {
    expect.hasAssertions();
    const scrollTo = jest
      .spyOn(ScrollView.prototype, 'scrollTo')
      .mockReturnValue(undefined);
    scrollTo.mockClear();
    const { open, inbox, opened } = await imapThread();
    const { savedThread } = inbox;
    let release = (): void => undefined;
    // oxlint-disable-next-line promise/avoid-new -- Hold the saved Thread until the test gives it.
    const held = new Promise<void>((resolve) => {
      release = resolve;
    });
    jest.spyOn(inbox, 'savedThread').mockImplementation(async (id) => {
      await held;
      return savedThread(id);
    });
    await open(opened);
    const { reader, section } = openedIn('Synthetic Sender');
    // `committed` is the layout the reader measures, when the reports come late.
    const report = async (
      extent: number,
      y: number,
      committed: Readonly<{ y?: number; extent?: number }> = {},
    ) => {
      const { y: current = y, extent: content = extent } = committed;
      await act(async () => {
        await fireEvent(reader, 'layout', {
          nativeEvent: { layout: { x: 0, y: 0, width: 600, height: 700 } },
        });
        await contentOf(reader, extent, { current: content });
        await sectionAt(section, y, current);
        // oxlint-disable-next-line promise/avoid-new -- Let the reader weigh the reports.
        await new Promise((resolve) => {
          setTimeout(resolve, 0);
        });
      });
    };
    // The message alone lays out before its Thread is read; the newer reply then lands above it,
    // as a wider reader unwraps the subject above both by more.
    await report(900, 460);
    await act(async () => {
      release();
      await held;
    });
    await expect(
      screen.findByText('In mara@example.invalid · 2 messages'),
    ).resolves.toBeOnTheScreen();
    // A scroll the reader reports before the opened section's new layout places nothing.
    await act(async () => {
      await fireEvent.scroll(reader, {
        nativeEvent: {
          contentOffset: { x: 0, y: 120 },
          layoutMeasurement: { width: 600, height: 700 },
        },
      });
      // oxlint-disable-next-line promise/avoid-new -- Let the reader weigh the report.
      await new Promise((resolve) => {
        setTimeout(resolve, 0);
      });
    });
    // Layouts reported late, from before the reply joined, place it where it lies now, once the
    // content reaches a viewport beyond it there.
    await report(1600, 460, { y: 400, extent: 900 });
    expect(scrollTo).not.toHaveBeenCalled();
    await report(1600, 460, { y: 400 });
    expect(scrollTo.mock.calls).toStrictEqual([[{ y: 400, animated: false }]]);
    jest.restoreAllMocks();
  });

  it.each([
    { at: 900, reported: 900, kept: 1240, scrolls: [] },
    // Past the subject, AppKit keeps the opened message below it in place.
    { at: 52, reported: 52, kept: 392, scrolls: [] },
    // Short of it, AppKit keeps the subject in place instead.
    {
      at: 20,
      reported: 20,
      kept: 20,
      scrolls: [[{ y: 400, animated: false }]],
    },
    // AppKit reports a scroll at most every 100 ms: the reader is where it is.
    { at: 300, reported: 21, kept: 640, scrolls: [] },
    {
      at: 20,
      reported: 90,
      kept: 20,
      scrolls: [[{ y: 400, animated: false }]],
    },
    // The reader's position may be committed late: AppKit, already at 300, keeps the opened
    // message in place.
    { at: 21, reported: 21, kept: 640, scrolls: [] },
    // Short of the subject, it moved, or was committed late, before the reader weighed it.
    {
      at: 20,
      reported: 20,
      kept: 30,
      scrolls: [[{ y: 400, animated: false }]],
    },
    { at: 0, reported: 0, kept: 20, scrolls: [[{ y: 400, animated: false }]] },
  ])(
    'places an older message read on to $at, reported at $reported, before its saved Thread is read as AppKit keeps it, at $kept',
    async ({ at, reported, kept, scrolls }) => {
      expect.hasAssertions();
      const scrollTo = jest
        .spyOn(ScrollView.prototype, 'scrollTo')
        .mockReturnValue(undefined);
      scrollTo.mockClear();
      const { open, inbox, opened } = await imapThread();
      const { savedThread } = inbox;
      let release = (): void => undefined;
      // oxlint-disable-next-line promise/avoid-new -- Hold the saved Thread until the test gives it.
      const held = new Promise<void>((resolve) => {
        release = resolve;
      });
      jest.spyOn(inbox, 'savedThread').mockImplementation(async (id) => {
        await held;
        return savedThread(id);
      });
      await open(opened);
      const { reader, section } = openedIn('Synthetic Sender');
      const report = async (extent: number, y: number, scrollTop = 0) => {
        await act(async () => {
          await fireEvent(reader, 'layout', {
            nativeEvent: { layout: { x: 0, y: 0, width: 600, height: 700 } },
          });
          await contentOf(reader, extent, { scrollTop });
          await sectionAt(section, y);
          // oxlint-disable-next-line promise/avoid-new -- Let the reader weigh the reports.
          await new Promise((resolve) => {
            setTimeout(resolve, 0);
          });
        });
      };
      await report(2060, 60);
      // The Thread is read as the reader scrolls, before the reader weighs anything.
      await act(async () => {
        await fireEvent.scroll(reader, {
          nativeEvent: {
            contentOffset: { x: 0, y: reported },
            layoutMeasurement: { width: 600, height: 700 },
          },
        });
        await contentOf(reader, 2060, { scrollTop: at });
        release();
        await held;
      });
      await expect(
        screen.findByText('In mara@example.invalid · 2 messages'),
      ).resolves.toBeOnTheScreen();
      await report(2400, 400, kept);
      expect(scrollTo.mock.calls).toStrictEqual(scrolls);
      jest.restoreAllMocks();
    },
  );

  it('keeps the opened message in place as a reply joins its Thread', async () => {
    expect.hasAssertions();
    const imap = createSyntheticImap();
    imap.addFolder('Sent', ['sent']);
    imap.addFolder('Archive', ['archive']);
    const root = '<porto@example.invalid>';
    const uid = imap.deliver('Archive', {
      subject: 'Porto trip',
      received: Date.UTC(2026, 10, 1),
      messageId: root,
      body: 'Shall we go in May?',
    });
    const inbox = await downloadedImap(imap);
    // A search result outside the listed folders, whose body this device keeps only in memory.
    await inbox.searchGmail('Porto trip');
    const downloads = () =>
      imap.server.reads.filter((read) => read === `message Archive ${uid}`);
    await imapReader(inbox)(`3.${uid}.Archive`);
    await expect(
      screen.findByText('Shall we go in May?'),
    ).resolves.toBeOnTheScreen();
    imap.deliver('Sent', {
      subject: 'Re: Porto trip',
      received: Date.UTC(2026, 10, 2),
      inReplyTo: root,
      body: 'May works.',
    });
    await act(() => inbox.openFolder('Sent'));
    await expect(screen.findByText('May works.')).resolves.toBeOnTheScreen();
    expect(screen.getByText('Shall we go in May?')).toBeOnTheScreen();
    expect(downloads()).toHaveLength(1);
  });

  it('leaves the reader where it is as a newer reply joins a message first read alone', async () => {
    expect.hasAssertions();
    const scrollTo = jest
      .spyOn(ScrollView.prototype, 'scrollTo')
      .mockReturnValue(undefined);
    scrollTo.mockClear();
    const imap = createSyntheticImap();
    imap.addFolder('Sent', ['sent']);
    imap.addFolder('Archive', ['archive']);
    const root = '<porto@example.invalid>';
    const id = `3.${imap.deliver('Archive', {
      subject: 'Porto trip',
      received: Date.UTC(2026, 10, 1),
      messageId: root,
    })}.Archive`;
    imap.deliver('Sent', {
      subject: 'Re: Porto trip',
      received: Date.UTC(2026, 10, 2),
      inReplyTo: root,
      body: 'May works.',
    });
    const inbox = await downloadedImap(imap);
    await inbox.openFolder('Sent');
    await inbox.searchGmail('Porto trip');
    // The first read finds the message alone; the reply joins at the next.
    const thread = await inbox.savedThread(id);
    expect(thread).toMatchObject({ kind: 'read', messages: [{}, { id }] });
    const answer: { current: typeof thread } = { current: undefined };
    let release = (): void => undefined;
    // oxlint-disable-next-line promise/avoid-new -- Hold the first saved read until the test gives it.
    const held = new Promise<void>((resolve) => {
      release = resolve;
    });
    jest.spyOn(inbox, 'savedThread').mockImplementation(async () => {
      await held;
      return answer.current;
    });
    const listeners: Array<() => void> = [];
    const { subscribe } = inbox;
    jest.spyOn(inbox, 'subscribe').mockImplementation((listener) => {
      listeners.push(listener);
      return subscribe(listener);
    });
    await imapReader(inbox)(id);
    const { reader, section } = openedIn('Synthetic Sender');
    const report = async (extent: number, y: number) => {
      await act(async () => {
        await fireEvent(reader, 'layout', {
          nativeEvent: { layout: { x: 0, y: 0, width: 600, height: 700 } },
        });
        await contentOf(reader, extent);
        await sectionAt(section, y);
        // oxlint-disable-next-line promise/avoid-new -- Let the reader weigh the reports.
        await new Promise((resolve) => {
          setTimeout(resolve, 0);
        });
      });
    };
    // The message lays out before its first read, which finds it alone and leaves its frame be;
    // the reply joins before the reader weighs that.
    await report(900, 60);
    await act(async () => {
      release();
      await held;
    });
    await act(async () => {
      answer.current = thread;
      for (const listener of listeners) {
        listener();
      }
      await Promise.resolve();
    });
    await expect(screen.findByText('May works.')).resolves.toBeOnTheScreen();
    await report(1600, 400);
    expect(scrollTo).not.toHaveBeenCalled();
    jest.restoreAllMocks();
  });

  it('shows a message of no Thread alone', async () => {
    expect.hasAssertions();
    const { open, inbox, lone } = await imapThread();
    const read = jest.spyOn(inbox, 'savedThread');
    await open(lone);
    await waitFor(() => {
      expect(read).toHaveBeenCalledWith(lone);
    });
    await expect(
      screen.findByText('In mara@example.invalid'),
    ).resolves.toBeOnTheScreen();
    expect(screen.getAllByText('Synthetic Sender')).toHaveLength(1);
  });
});
