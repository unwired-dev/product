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
import { ScrollView } from 'react-native';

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
  return { ids, started, answerAll, open };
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
      mailbox: screen.getByText(/^In alex@example\.invalid/u).props.children,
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

  it('loads the opened body first, then the others by distance, and keeps the opened message in view until the person scrolls', async () => {
    expect.hasAssertions();
    const scrollTo = jest
      .spyOn(ScrollView.prototype, 'scrollTo')
      .mockReturnValue(undefined);
    const { ids, started, answerAll, open } = await threadMailbox();
    await open(2);
    await waitFor(async () => {
      await answerAll();
      expect(started).toHaveLength(6);
    });
    expect(started.map((id) => ids.indexOf(id))).toStrictEqual([
      2, 1, 3, 0, 4, 5,
    ]);

    const { reader, section } = openedIn('Sender 2');
    const layOut = async (y: number) => {
      await act(async () => {
        await fireEvent(section, 'layout', {
          nativeEvent: { layout: { x: 0, y, width: 600, height: 300 } },
        });
      });
    };
    await layOut(480);
    await layOut(900);
    // The person scrolls elsewhere; later layout leaves the reader where they put it.
    await act(async () => {
      await fireEvent(reader, 'scroll', {
        nativeEvent: {
          contentOffset: { y: 200 },
          layoutMeasurement: { height: 700 },
        },
      });
    });
    await layOut(1200);
    expect(scrollTo.mock.calls).toStrictEqual([
      [{ y: 480, animated: false }],
      [{ y: 900, animated: false }],
    ]);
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
