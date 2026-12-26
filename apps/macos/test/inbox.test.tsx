import { ok } from 'node:assert/strict';

import type { TurboModule } from 'react-native';

import { gmailAction } from '@private-email/mail-core/gmail-actions';
import { createImapInbox } from '@private-email/mail-core/imap-inbox';
import { createInboxStore } from '@private-email/mail-core/inbox-store';
import { singleMailbox } from '@private-email/mail-core/mailboxes';
import { createSyntheticGmail } from '@private-email/mail-core/testing/gmail-mailbox';
import { createSyntheticImap } from '@private-email/mail-core/testing/imap-mailbox';
import {
  act,
  cleanup,
  fireEvent,
  render,
  screen,
  waitFor,
  within,
} from '@testing-library/react-native';
import * as Deferred from 'effect/Deferred';
import * as Effect from 'effect/Effect';
import { useState } from 'react';
import {
  AccessibilityInfo,
  DeviceEventEmitter,
  TurboModuleRegistry,
  View,
} from 'react-native';

import type { Selection } from '../src/inbox.tsx';
import type { MailboxView } from '../src/sidebar.tsx';

import { Inbox } from '../src/inbox.tsx';
import { InboxProvider } from '../src/mailbox.tsx';
import { Mailboxes } from '../src/sidebar.tsx';

// Only the native menu boundary is substituted; its events arrive as the host sends them.
const commandEvents = () => {
  const get = TurboModuleRegistry.get.bind(TurboModuleRegistry);
  const menu: TurboModule = {};
  return jest
    .spyOn(TurboModuleRegistry, 'get')
    .mockImplementation((name) =>
      name === 'UnwiredCommands' ? menu : get(name),
    );
};

// Holds the first listing of `label` (a non-search `messages` request) until released, and
// answers online search (`q`) with an empty page so only the folder-loading guard prevents
// `No Results` before `label` finishes listing.
const holdFolderListing = (
  gmail: ReturnType<typeof createSyntheticGmail>,
  label: string,
) => {
  const listingStarted = Deferred.makeUnsafe<undefined>();
  const releaseListing = Deferred.makeUnsafe<undefined>();
  let held = false;
  const { gmailRequest } = gmail.native;
  gmail.native.gmailRequest = async (path, query, owner) => {
    const isSearch = query.some(([key]) => key === 'q');
    const isLabelListing =
      path === 'messages' &&
      !isSearch &&
      query.some(([key, value]) => key === 'labelIds' && value === label);
    if (isLabelListing && !held) {
      held = true;
      Effect.runSync(Deferred.succeed(listingStarted, undefined));
      await Effect.runPromise(Deferred.await(releaseListing));
    }
    if (isSearch) {
      return { status: 200, body: '{}' };
    }
    return gmailRequest(path, query, owner);
  };
  return {
    listingStarted: () => Effect.runPromise(Deferred.await(listingStarted)),
    release: () => {
      Effect.runSync(Deferred.succeed(releaseListing, undefined));
    },
  };
};

// A connected Gmail Inbox with one saved message.
const renderGmailInbox = async () => {
  const gmail = createSyntheticGmail({ address: 'alex@example.invalid' });
  gmail.deliver({ subject: 'Saved mail remains available' });
  const inbox = createInboxStore(gmail.native);
  await render(
    <InboxProvider mailboxes={singleMailbox(inbox, 'work-mailbox')}>
      <Inbox
        onSelect={() => undefined}
        selected={undefined}
      />
    </InboxProvider>,
  );
  await screen.findByText('Saved mail remains available');
  return { gmail, inbox };
};

// An Inbox whose selection follows the message it opens.
const renderSelecting = async (inbox: ReturnType<typeof createInboxStore>) => {
  const mailboxes = singleMailbox(inbox, 'work-mailbox');
  function Selecting() {
    const [selected, setSelected] = useState<Selection>();
    return (
      <InboxProvider mailboxes={mailboxes}>
        <Inbox
          onSelect={setSelected}
          selected={selected}
        />
      </InboxProvider>
    );
  }
  await render(<Selecting />);
};

// View › Next Message or Previous Message, sent to `window`.
const move = async (direction: string, window = 'inbox-window-') => {
  await act(async () => {
    DeviceEventEmitter.emit('moveSelection', { window, direction });
    await Promise.resolve();
  });
};

// Whether a Gmail request lists an All Mail page for Historical Metadata Backfill.
const historyPage = (path: string, query: ReadonlyArray<readonly string[]>) =>
  path === 'messages' &&
  query.every(([key]) => key !== 'q' && key !== 'labelIds');

// Holds Historical Metadata Backfill's All Mail page with this page token, '' for the first,
// until released.
const holdHistoryPage = (
  gmail: ReturnType<typeof createSyntheticGmail>,
  pageToken: string,
) => {
  const asked = Deferred.makeUnsafe<undefined>();
  const released = Deferred.makeUnsafe<undefined>();
  const { gmailRequest } = gmail.native;
  gmail.native.gmailRequest = async (path, query, owner) => {
    const token = query.find(([key]) => key === 'pageToken')?.[1] ?? '';
    if (historyPage(path, query) && token === pageToken) {
      Effect.runSync(Deferred.succeed(asked, undefined));
      await Effect.runPromise(Deferred.await(released));
    }
    return gmailRequest(path, query, owner);
  };
  return {
    asked: () => Effect.runPromise(Deferred.await(asked)),
    release: () => {
      Effect.runSync(Deferred.succeed(released, undefined));
    },
  };
};

// Gmail's usage limit, naming the time it asks to wait until two hours ahead.
const limitWithTime = (gmail: ReturnType<typeof createSyntheticGmail>) => {
  const until = new Date(Date.now() + 2 * 3_600_000).toISOString();
  gmail.fail({
    status: 429,
    body: JSON.stringify({
      error: { message: `Rate limit exceeded. Retry after ${until}` },
    }),
  });
};

describe('message list', () => {
  it('keeps a search when the list switches to unified Sent', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail();
    gmail.deliver({ subject: 'Saved mail remains available' });
    for (const subject of ['Flight to Zagreb', 'Lunch in Split']) {
      const sent = gmail.deliver({ subject });
      gmail.setLabel(sent, 'INBOX', false);
      gmail.setLabel(sent, 'SENT', true);
    }
    const inbox = createInboxStore(gmail.native);
    const mailboxes = singleMailbox(inbox, 'work-mailbox');
    const show = (view: MailboxView) => (
      <InboxProvider mailboxes={mailboxes}>
        <Inbox
          onSelect={() => undefined}
          selected={undefined}
          view={view}
        />
      </InboxProvider>
    );
    try {
      const app = await render(show({}));
      await screen.findByRole('button', { name: /Saved mail remains/u });
      await fireEvent.changeText(
        screen.getByLabelText('Search senders and subjects'),
        'zagreb',
      );
      // The Inbox lists only the mail servers' copy, once their search answers. Sent adds the
      // saved row, which alone says where it opens from.
      const server = 'Unread. Maya Chen. Flight to Zagreb. Attachment';
      await screen.findByRole('button', { name: server });
      expect(
        screen.getAllByRole('button', { name: /Flight to Zagreb/u }),
      ).toHaveLength(1);
      await app.rerender(show({ unified: 'SENT' }));
      await expect(
        screen.findByRole('button', {
          name: `${server}. Downloads from the mail server when opened`,
        }),
      ).resolves.toBeVisible();
      expect(
        screen.queryByRole('button', { name: /Lunch in Split/u }),
      ).toBeNull();
    } finally {
      await cleanup();
      inbox.forget();
    }
  });

  it('waits for a folder chosen during a search to list before saying No Results', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail();
    const travel = gmail.createLabel('Travel');
    gmail.deliver({ subject: 'Zagreb itinerary' });
    const flight = gmail.deliver({ subject: 'Flight to Zagreb' });
    gmail.setLabel(flight, 'INBOX', false);
    gmail.setLabel(flight, travel, true);
    const held = holdFolderListing(gmail, travel);
    const inbox = createInboxStore(gmail.native);
    const mailboxes = singleMailbox(inbox, 'work-mailbox');
    const flightRow = /Flight to Zagreb/u;
    const show = (view: MailboxView) => (
      <InboxProvider mailboxes={mailboxes}>
        <Inbox
          onSelect={() => undefined}
          selected={undefined}
          view={view}
        />
      </InboxProvider>
    );
    jest
      .mocked(AccessibilityInfo.announceForAccessibilityWithOptions)
      .mockClear();
    try {
      const app = await render(show({}));
      await screen.findByRole('button', { name: /Zagreb itinerary/u });
      await fireEvent.changeText(
        screen.getByLabelText('Search senders and subjects'),
        'zagreb',
      );
      await app.rerender(show({ mailbox: 'work-mailbox', folder: travel }));
      await held.listingStarted();
      // Wait for the empty online search answer to render while the folder's listing is still held.
      await screen.findByText('Mail servers found no mail matching “zagreb”.');
      expect(screen.queryByRole('button', { name: flightRow })).toBeNull();
      expect(screen.queryByText('No Results')).toBeNull();
      expect(
        AccessibilityInfo.announceForAccessibilityWithOptions,
      ).not.toHaveBeenCalledWith('No Results', expect.anything());
      held.release();
      await expect(
        screen.findByRole('button', { name: flightRow }),
      ).resolves.toBeVisible();
      expect(
        AccessibilityInfo.announceForAccessibilityWithOptions,
      ).not.toHaveBeenCalledWith('No Results', expect.anything());
    } finally {
      held.release();
      await cleanup();
      inbox.forget();
    }
  });

  it('lists saved mail whose saved body holds the query, saying No Results only once the bodies answer', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail();
    const lunch = gmail.deliver({
      subject: 'Lunch',
      content: { text: 'We met at the Café.' },
    });
    const later = gmail.deliver({
      subject: 'Saved later',
      content: { text: 'Café in Lisbon' },
    });
    const inbox = createInboxStore(gmail.native);
    await inbox.load();
    await inbox.readMessage(lunch);
    // Says when a body is saved, as every connection's shared cache does.
    const saved = new Set<() => void>();
    const bodies = {
      getSnapshot: () => saved.size,
      subscribe: (listener: () => void) => {
        saved.add(listener);
        return () => {
          saved.delete(listener);
        };
      },
    };
    const read = gmail.native.readMessageBodies;
    let release: () => void = () => undefined;
    // oxlint-disable-next-line promise/avoid-new -- The cache answers only once the mail servers have.
    let held = new Promise<void>((resolve) => {
      release = resolve;
    });
    jest
      .spyOn(gmail.native, 'readMessageBodies')
      .mockImplementation(async (...args) => {
        await held;
        return read(...args);
      });
    try {
      await render(
        <InboxProvider
          mailboxes={{ ...singleMailbox(inbox, 'work-mailbox'), bodies }}>
          <Inbox
            onSelect={() => undefined}
            selected={undefined}
          />
        </InboxProvider>,
      );
      await screen.findByText('Lunch');
      // The synthetic mail servers ignore accents, so only the saved body matches.
      await fireEvent.changeText(
        screen.getByLabelText('Search senders and subjects'),
        'cafe',
      );
      await expect(
        screen.findByText('Mail servers found no mail matching “cafe”.'),
      ).resolves.toBeVisible();
      expect(screen.queryByText('No Results')).toBeNull();
      await act(async () => {
        release();
      });
      // Found only once its saved body answers.
      await screen.findByText('Lunch');

      await fireEvent.changeText(
        screen.getByLabelText('Search senders and subjects'),
        'cafe lisbon',
      );
      await expect(screen.findByText('No Results')).resolves.toBeVisible();

      // A body saved meanwhile is searched before No Results shows again.
      // oxlint-disable-next-line promise/avoid-new -- The cache answers only once released.
      held = new Promise<void>((resolve) => {
        release = resolve;
      });
      await act(async () => {
        await inbox.readMessage(later);
        for (const listener of saved) {
          listener();
        }
      });
      expect(screen.queryByText('No Results')).toBeNull();
      await act(async () => {
        release();
      });
      await expect(screen.findByText('Saved later')).resolves.toBeVisible();
    } finally {
      await cleanup();
      inbox.forget();
    }
  });

  it('lists matching mail from the downloaded history, saying No Results only once it is read (#3787)', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail();
    gmail.deliver({ subject: 'Café by the river' });
    for (const index of Array.from({ length: 220 }, (_, at) => at)) {
      gmail.deliver({ subject: `Message ${index}` });
    }
    const inbox = createInboxStore(gmail.native);
    await inbox.load();
    await waitFor(() => {
      expect(inbox.getSnapshot()).toMatchObject({
        history: { complete: true },
      });
    });
    const read = gmail.native.openMailboxSegment;
    // The downloaded history answers only once released.
    const held = Deferred.makeUnsafe<undefined>();
    jest
      .spyOn(gmail.native, 'openMailboxSegment')
      .mockImplementation(async (...args) => {
        await Effect.runPromise(Deferred.await(held));
        return read(...args);
      });
    try {
      await render(
        <InboxProvider mailboxes={singleMailbox(inbox, 'work-mailbox')}>
          <Inbox
            onSelect={() => undefined}
            selected={undefined}
          />
        </InboxProvider>,
      );
      await screen.findByText('Message 219');
      // The synthetic mail servers ignore accents, so only saved mail can match.
      await fireEvent.changeText(
        screen.getByLabelText('Search senders and subjects'),
        'cafe lisbon',
      );
      await expect(
        screen.findByText('Mail servers found no mail matching “cafe lisbon”.'),
      ).resolves.toBeVisible();
      expect(screen.queryByText('No Results')).toBeNull();
      await act(async () => {
        Effect.runSync(Deferred.succeed(held, undefined));
      });
      await expect(screen.findByText('No Results')).resolves.toBeVisible();

      // Older than the 200 listed messages, it is found in the downloaded history.
      await fireEvent.changeText(
        screen.getByLabelText('Search senders and subjects'),
        'cafe river',
      );
      await expect(
        screen.findByText('Café by the river'),
      ).resolves.toBeVisible();
    } finally {
      Effect.runSync(Deferred.succeed(held, undefined));
      await cleanup();
      inbox.forget();
    }
  });

  it('searches the downloaded history of a view chosen during a search (#3787)', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail();
    const travel = gmail.createLabel('Travel');
    for (const subject of [
      'Café by the river',
      ...Array.from({ length: 220 }, (_, index) => `Trip ${index}`),
    ]) {
      gmail.setLabel(gmail.deliver({ subject }), travel, true);
    }
    const inbox = createInboxStore(gmail.native);
    await inbox.load();
    await waitFor(() => {
      expect(inbox.getSnapshot()).toMatchObject({
        history: { complete: true },
      });
    });
    const mailboxes = singleMailbox(inbox, 'work-mailbox');
    const show = (view: MailboxView) => (
      <InboxProvider mailboxes={mailboxes}>
        <Inbox
          onSelect={() => undefined}
          selected={undefined}
          view={view}
        />
      </InboxProvider>
    );
    try {
      const app = await render(show({}));
      await screen.findByText('Trip 219');
      // The synthetic mail servers ignore accents, so only saved mail can match.
      await fireEvent.changeText(
        screen.getByLabelText('Search senders and subjects'),
        'cafe river',
      );
      // The view asks for its history before it has listed.
      await app.rerender(show({ mailbox: 'work-mailbox', folder: travel }));
      // Older than the 200 messages the view lists, it is found in the downloaded history.
      await expect(
        screen.findByText('Café by the river'),
      ).resolves.toBeVisible();
    } finally {
      await cleanup();
      inbox.forget();
    }
  });

  it('searches the downloaded history that starts arriving after the query is typed (#3787)', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail();
    gmail.deliver({ subject: 'Café by the river' });
    for (const index of Array.from({ length: 220 }, (_, at) => at)) {
      gmail.deliver({ subject: `Message ${index}` });
    }
    const history = holdHistoryPage(gmail, '');
    const inbox = createInboxStore(gmail.native);
    try {
      await inbox.load();
      await render(
        <InboxProvider mailboxes={singleMailbox(inbox, 'work-mailbox')}>
          <Inbox
            onSelect={() => undefined}
            selected={undefined}
          />
        </InboxProvider>,
      );
      await screen.findByText('Message 219');
      // The synthetic mail servers ignore accents, so only saved mail can match.
      await fireEvent.changeText(
        screen.getByLabelText('Search senders and subjects'),
        'cafe river',
      );
      await act(async () => {
        history.release();
      });
      // Older than the 200 listed messages, it is found once the history downloads.
      await expect(
        screen.findByText('Café by the river', undefined, { timeout: 10_000 }),
      ).resolves.toBeVisible();
    } finally {
      history.release();
      await cleanup();
      inbox.forget();
    }
  });

  it('waits for history stored during a search to be read before saying No Results (#3787)', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail();
    gmail.deliver({ subject: 'Café by the river' });
    for (const index of Array.from({ length: 320 }, (_, at) => at)) {
      gmail.deliver({ subject: `Message ${index}` });
    }
    // The backfill's last All Mail page holds the oldest message.
    const lastPage = holdHistoryPage(gmail, '300');
    // Segment reads answer only once released.
    const segment = Deferred.makeUnsafe<undefined>();
    const inbox = createInboxStore(gmail.native);
    try {
      await inbox.load();
      await lastPage.asked();
      await render(
        <InboxProvider mailboxes={singleMailbox(inbox, 'work-mailbox')}>
          <Inbox
            onSelect={() => undefined}
            selected={undefined}
          />
        </InboxProvider>,
      );
      await screen.findByText('Message 319');
      // The synthetic mail servers ignore accents, so only saved mail can match.
      await fireEvent.changeText(
        screen.getByLabelText('Search senders and subjects'),
        'cafe river',
      );
      await expect(screen.findByText('No Results')).resolves.toBeVisible();

      const read = gmail.native.openMailboxSegment;
      jest
        .spyOn(gmail.native, 'openMailboxSegment')
        .mockImplementation(async (...args) => {
          await Effect.runPromise(Deferred.await(segment));
          return read(...args);
        });
      await act(async () => {
        lastPage.release();
      });
      // The newly stored history is still being read.
      await waitFor(() => {
        expect(screen.queryByText('No Results')).toBeNull();
      });
      await act(async () => {
        Effect.runSync(Deferred.succeed(segment, undefined));
      });
      await expect(
        screen.findByText('Café by the river'),
      ).resolves.toBeVisible();
    } finally {
      lastPage.release();
      Effect.runSync(Deferred.succeed(segment, undefined));
      await cleanup();
      inbox.forget();
    }
  });

  it('searches restored mail older than a paused download, and the list leaves it out once the query is cleared (#3791)', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail();
    const restored = gmail.deliver({ subject: 'Café by the river' });
    for (const index of Array.from({ length: 400 }, (_, at) => at)) {
      gmail.deliver({ subject: `Message ${index}` });
    }
    gmail.archive(restored);
    // The backfill pauses after its first 300 messages, above the archived one.
    gmail.failPage('300', { code: 'unavailable' });
    const inbox = createInboxStore(gmail.native);
    try {
      await inbox.load();
      await waitFor(() => {
        expect(inbox.getSnapshot()).toMatchObject({
          history: { paused: true },
        });
      });
      // Synchronization saves its return to the Inbox, older than the history read so far.
      gmail.setLabel(restored, 'INBOX', true);
      gmail.failPage('300', { code: 'unavailable' });
      await inbox.load();
      // Two windows on the same Inbox: one searches, the other keeps its list.
      await render(
        <InboxProvider mailboxes={singleMailbox(inbox, 'work-mailbox')}>
          <View testID="searching-window">
            <Inbox
              onSelect={() => undefined}
              selected={undefined}
            />
          </View>
          <View testID="listing-window">
            <Inbox
              onSelect={() => undefined}
              selected={undefined}
            />
          </View>
        </InboxProvider>,
      );
      const searching = within(screen.getByTestId('searching-window'));
      const listing = within(screen.getByTestId('listing-window'));
      await listing.findByText('Message 399');
      // The synthetic mail servers ignore accents, so only saved mail can match.
      const field = searching.getByLabelText('Search senders and subjects');
      await fireEvent.changeText(field, 'cafe river');
      await expect(
        searching.findByText('Café by the river'),
      ).resolves.toBeVisible();
      expect(listing.queryByText('Café by the river')).toBeNull();
      expect(listing.getByText(/unread/u)).toHaveTextContent(/ 300 unread /u);

      await fireEvent.changeText(field, '');
      // The list keeps its downloaded mail contiguous above the paused download.
      await waitFor(() => {
        expect(inbox.getSnapshot()).toMatchObject({
          messages: expect.not.arrayContaining([
            expect.objectContaining({ id: restored }),
          ]),
        });
      });
      expect(inbox.getSnapshot()).toHaveProperty('messages.length', 300);
    } finally {
      await cleanup();
      inbox.forget();
    }
  });

  it('leaves out of a search the mail it leaves out, which another window keeps listing (#3958)', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail();
    const left = gmail.deliver({ subject: 'Café by the river' });
    gmail.deliver({ subject: 'Café on the hill' });
    const store = createInboxStore(gmail.native);
    const inbox = searchLeaving(store, left);
    try {
      await inbox.load();
      await render(
        <InboxProvider mailboxes={singleMailbox(inbox, 'work-mailbox')}>
          <View testID="searching-window">
            <Inbox
              onSelect={() => undefined}
              selected={undefined}
            />
          </View>
          <View testID="listing-window">
            <Inbox
              onSelect={() => undefined}
              selected={undefined}
            />
          </View>
        </InboxProvider>,
      );
      const searching = within(screen.getByTestId('searching-window'));
      const listing = within(screen.getByTestId('listing-window'));
      await listing.findByText('Café by the river');
      await fireEvent.changeText(
        searching.getByLabelText('Search senders and subjects'),
        'cafe',
      );
      await expect(
        searching.findByText('Café on the hill'),
      ).resolves.toBeVisible();
      expect(searching.queryByText('Café by the river')).toBeNull();
      expect(listing.getByText('Café by the river')).toBeVisible();
      expect(listing.getByText(/unread/u)).toHaveTextContent(/ 2 unread /u);
    } finally {
      await cleanup();
      store.forget();
    }
  });

  it.each([
    { folder: 'INBOX', view: {} },
    { folder: 'Filed', view: { unified: 'ARCHIVE' } },
  ] as const)(
    'keeps IMAP matches in $folder out of the other window until that window scrolls',
    async ({ folder, view }) => {
      expect.hasAssertions();
      const imap = createSyntheticImap();
      imap.addFolder('Filed', ['archive']);
      // Outside the recent UID window, but dated to sort first if it leaks into the list.
      imap.deliver(folder, {
        subject: 'Café by the river',
        received: Date.UTC(2021, 0, 1),
      });
      for (const index of Array.from({ length: 220 }, (_, at) => at)) {
        imap.deliver(folder, { subject: `Message ${index}` });
      }
      const inbox = createImapInbox(imap.native);
      try {
        await inbox.load();
        await waitFor(() => {
          expect(inbox.getSnapshot()).toMatchObject({
            history: { complete: true },
          });
        });
        await render(
          <InboxProvider mailboxes={singleMailbox(inbox, 'home-mailbox')}>
            <View testID="searching-window">
              <Inbox
                onSelect={() => undefined}
                selected={undefined}
                view={view}
              />
            </View>
            <View testID="listing-window">
              <Inbox
                onSelect={() => undefined}
                selected={undefined}
                view={view}
              />
            </View>
          </InboxProvider>,
        );
        const searching = within(screen.getByTestId('searching-window'));
        const listing = within(screen.getByTestId('listing-window'));
        await listing.findByText('Message 219');
        expect(listing.getByText(/unread/u)).toHaveTextContent(
          /\b200 unread\b/u,
        );
        const reads = imap.server.reads.length;
        // Only saved search folds accents and matches these nonadjacent words.
        await fireEvent.changeText(
          searching.getByLabelText('Search senders and subjects'),
          'cafe river',
        );
        await searching.findByText('Café by the river');
        // The mail server search asks once typing pauses. Its answer comes before every scroll.
        await searching.findByText(
          'Mail servers found no mail matching “cafe river”.',
        );
        await fireEvent(
          searching.getByLabelText('Inbox messages'),
          'endReached',
        );
        expect(listing.queryByText('Café by the river')).toBeNull();
        expect(listing.getByText(/unread/u)).toHaveTextContent(
          /\b200 unread\b/u,
        );
        await fireEvent(listing.getByLabelText('Inbox messages'), 'endReached');
        await expect(
          listing.findByText('Café by the river'),
        ).resolves.toBeVisible();
        // Only the mail server search, in a session of its own, asked the server.
        expect(imap.server.reads.slice(reads)).toStrictEqual([
          'login',
          'search INBOX',
          'search Filed',
        ]);
      } finally {
        await cleanup();
        inbox.forget();
      }
    },
  );

  it('keeps listing a match arrivals push out of the saved Inbox into the downloaded history (#3787)', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail();
    gmail.deliver({ subject: 'Café by the river' });
    // One short of the 200 messages the Inbox keeps saved.
    for (const index of Array.from({ length: 198 }, (_, at) => at)) {
      gmail.deliver({ subject: `Message ${index}` });
    }
    const inbox = createInboxStore(gmail.native);
    // Segment reads after the search answered wait until the test ends.
    const segment = Deferred.makeUnsafe<undefined>();
    try {
      await inbox.load();
      await waitFor(() => {
        expect(inbox.getSnapshot()).toMatchObject({
          history: { complete: true },
        });
      });
      await render(
        <InboxProvider mailboxes={singleMailbox(inbox, 'work-mailbox')}>
          <Inbox
            onSelect={() => undefined}
            selected={undefined}
          />
        </InboxProvider>,
      );
      // No Results says the search read the downloaded history, so later reads can be held.
      await fireEvent.changeText(
        screen.getByLabelText('Search senders and subjects'),
        'lighthouse',
      );
      await expect(screen.findByText('No Results')).resolves.toBeVisible();
      // The synthetic mail servers ignore accents, so only saved mail can match.
      await fireEvent.changeText(
        screen.getByLabelText('Search senders and subjects'),
        'cafe river',
      );
      await expect(
        screen.findByText('Café by the river'),
      ).resolves.toBeVisible();
      const read = gmail.native.openMailboxSegment;
      jest
        .spyOn(gmail.native, 'openMailboxSegment')
        .mockImplementation(async (...args) => {
          await Effect.runPromise(Deferred.await(segment));
          return read(...args);
        });

      // Two arrivals push the match out of the saved Inbox into the downloaded history.
      gmail.deliver({ subject: 'Arrived first' });
      gmail.deliver({ subject: 'Arrived second' });
      await act(async () => {
        await inbox.load();
      });

      expect(screen.getByText('Café by the river')).toBeVisible();
      expect(screen.queryByText('No Results')).toBeNull();
    } finally {
      Effect.runSync(Deferred.succeed(segment, undefined));
      await cleanup();
      inbox.forget();
    }
  });

  it('finishes a leaving row when its owner selects another message directly', async () => {
    expect.hasAssertions();
    const frames = jest
      .spyOn(globalThis, 'requestAnimationFrame')
      .mockReturnValue(0);
    const gmail = createSyntheticGmail();
    gmail.deliver({ subject: 'Leaving' });
    const other = gmail.deliver({ subject: 'Selected directly' });
    const inbox = createInboxStore(gmail.native);
    const mailboxes = singleMailbox(inbox, 'work-mailbox');
    const show = (selected: Selection | undefined) => (
      <InboxProvider mailboxes={mailboxes}>
        <Inbox
          onSelect={() => undefined}
          selected={selected}
        />
      </InboxProvider>
    );
    try {
      const app = await render(show(undefined));
      await screen.findByText('Leaving');
      const state = inbox.getSnapshot();
      ok(state.kind === 'ready');
      const leaving = state.messages.find(
        (message) => message.subject === 'Leaving',
      );
      ok(leaving !== undefined);
      await act(() => inbox.organize(leaving, gmailAction.archive));
      expect(
        screen.queryByText('Leaving', { includeHiddenElements: true }),
      ).not.toBeNull();
      // Notification opens update this prop without invoking the row's onSelect.
      await app.rerender(show({ mailbox: 'work-mailbox', id: other }));
      expect(
        screen.queryByText('Leaving', { includeHiddenElements: true }),
      ).toBeNull();
      expect(
        screen.getByRole('button', { name: /Selected directly/u }),
      ).toBeVisible();
    } finally {
      await cleanup();
      inbox.forget();
      frames.mockRestore();
    }
  });

  it('opens the next and previous message with View › Next Message and Previous Message', async () => {
    expect.hasAssertions();
    const commands = commandEvents();
    const gmail = createSyntheticGmail();
    const now = Date.now();
    gmail.deliver({ subject: 'Oldest', at: now - 3000 });
    gmail.deliver({ subject: 'Middle', at: now - 2000 });
    gmail.deliver({ subject: 'Newest', at: now - 1000 });
    const inbox = createInboxStore(gmail.native);
    // The subject of the selected row after each move.
    const opened: Array<string | undefined> = [];
    const moveAndRead = async (direction: string, window?: string) => {
      await move(direction, window);
      opened.push(
        ['Oldest', 'Middle', 'Newest'].find(
          (subject) =>
            screen.queryByRole('button', {
              selected: true,
              name: new RegExp(subject, 'u'),
            }) !== null,
        ),
      );
    };
    try {
      await renderSelecting(inbox);
      await screen.findByText('Oldest');
      // Without a selection, Previous Message opens nothing and Next Message the first message;
      // another window's command opens nothing here, and at the end of the list nothing changes.
      await moveAndRead('previous');
      await moveAndRead('next', 'inbox-window-other');
      await moveAndRead('next');
      await moveAndRead('next');
      await moveAndRead('next');
      await moveAndRead('next');
      await moveAndRead('previous');
      expect(opened).toStrictEqual([
        undefined,
        undefined,
        'Newest',
        'Middle',
        'Oldest',
        'Oldest',
        'Middle',
      ]);
    } finally {
      await cleanup();
      inbox.forget();
      commands.mockRestore();
    }
  });

  it('opens the next and previous result with Down and Up in the search field', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail();
    const now = Date.now();
    gmail.deliver({ subject: 'Found first', at: now - 3000 });
    gmail.deliver({ subject: 'Found second', at: now - 2000 });
    gmail.deliver({ subject: 'Unrelated', at: now - 1000 });
    const inbox = createInboxStore(gmail.native);
    try {
      await renderSelecting(inbox);
      const field = await screen.findByLabelText('Search senders and subjects');
      await fireEvent.changeText(field, 'Found');
      // Once the mail server search answers, each result is listed twice: saved, then the server's.
      await waitFor(() => {
        expect(
          screen.getAllByRole('button', { name: /Found second/u }),
        ).toHaveLength(2);
      });
      // The field keeps the keys it takes, without modifiers, from the caret.
      expect(field.props.keyDownEvents).toStrictEqual([
        expect.objectContaining({ key: 'ArrowDown', shiftKey: false }),
        expect.objectContaining({ key: 'ArrowUp', shiftKey: false }),
      ]);
      const key = async (name: string, modifiers = {}) => {
        await fireEvent(field, 'keyDown', {
          nativeEvent: { key: name, ...modifiers },
        });
      };
      const opened = () =>
        ['Found first', 'Found second'].find(
          (subject) =>
            screen.queryAllByRole('button', {
              selected: true,
              name: new RegExp(subject, 'u'),
            }).length > 0,
        );
      // Up opens nothing, Down the first result, then the next; other keys and modified
      // arrows open nothing.
      const seen: Array<string | undefined> = [];
      for (const [name, modifiers] of [
        ['ArrowUp', {}],
        ['ArrowDown', { shiftKey: true }],
        ['a', {}],
        ['ArrowDown', {}],
        ['ArrowDown', {}],
        ['ArrowUp', {}],
      ] as const) {
        await key(name, modifiers);
        seen.push(opened());
      }
      expect(seen).toStrictEqual([
        undefined,
        undefined,
        undefined,
        'Found second',
        'Found first',
        'Found second',
      ]);
      expect(field.props.value).toBe('Found');
    } finally {
      await cleanup();
      inbox.forget();
    }
  });

  it('moves past a message listed both saved and from the mail server', async () => {
    expect.hasAssertions();
    const commands = commandEvents();
    const gmail = createSyntheticGmail();
    const now = Date.now();
    gmail.deliver({ subject: 'Saved in Inbox', at: now - 1000 });
    gmail.deliver({ subject: 'Saved second', at: now - 1500 });
    gmail.archive(
      gmail.deliver({ subject: 'Saved in archive', at: now - 2000 }),
    );
    const inbox = createInboxStore(gmail.native);
    try {
      await renderSelecting(inbox);
      await fireEvent.changeText(
        await screen.findByLabelText('Search senders and subjects'),
        'Saved',
      );
      await screen.findByRole('button', { name: /\. Saved in archive/u });
      // Next Message goes on from the server copy clicked, not from its saved copy above.
      await fireEvent.press(
        screen.getAllByRole('button', { name: /\. Saved in Inbox/u })[1]!,
      );
      await move('next');
      await move('next');
      expect(
        screen.getByRole('button', {
          selected: true,
          name: /Saved in archive/u,
        }),
      ).toBeOnTheScreen();
    } finally {
      await cleanup();
      inbox.forget();
      commands.mockRestore();
    }
  });

  it('opens each connection’s sync status from the capsule and tries that connection again', async () => {
    expect.hasAssertions();
    const { gmail, inbox } = await renderGmailInbox();
    try {
      gmail.fail({ code: 'unavailable' });
      await act(inbox.load);
      await fireEvent.press(
        screen.getByRole('button', { name: '1 account needs attention' }),
      );
      const details = within(screen.getByTestId('sync-status-details'));
      expect([
        details.getByRole('header', { name: 'Sync Status' }).props
          .accessibilityLabel,
        details.getByLabelText('Gmail · work-mailbox').props.accessibilityLabel,
        details.getByLabelText(
          'Gmail could not be reached. Showing mail saved on this device.',
        ).props.accessibilityLabel,
      ]).toStrictEqual([
        'Sync Status',
        'Gmail · work-mailbox',
        'Gmail could not be reached. Showing mail saved on this device.',
      ]);
      expect(
        details.getByLabelText(/^Last updated .* · View › Refresh \(⌘R\)$/u),
      ).toBeOnTheScreen();
      // The connection's own Try Again synchronizes it, and the capsule leaves with its failure.
      gmail.deliver({ subject: 'Arrives after Try Again' });
      await act(async () => {
        await fireEvent.press(
          details.getByRole('button', {
            name: 'Try Again for Gmail · work-mailbox',
          }),
        );
      });
      await expect(
        screen.findByText('Arrives after Try Again'),
      ).resolves.toBeOnTheScreen();
      expect(
        screen.queryByRole('button', { name: '1 account needs attention' }),
      ).toBeNull();
    } finally {
      await cleanup();
      inbox.forget();
    }
  });

  it('says Gmail’s pause in the shown sidebar in place of the capsule, and opens Sync Status from it', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail({ address: 'alex@example.invalid' });
    gmail.deliver({ subject: 'Saved mail remains available' });
    const inbox = createInboxStore(gmail.native);
    await render(
      <InboxProvider mailboxes={singleMailbox(inbox, 'work-mailbox')}>
        <Mailboxes
          view={{}}
          onView={() => undefined}
          onProfile={() => undefined}
        />
        <Inbox
          onSelect={() => undefined}
          selected={undefined}
          sidebarShown
        />
      </InboxProvider>,
    );
    try {
      await screen.findByText('Saved mail remains available');
      limitWithTime(gmail);
      await act(inbox.load);
      const warnings = screen.getAllByRole('button', {
        name: /^Gmail paused, until \d{1,2}:\d{2}/u,
      });
      // Only the sidebar says it, and its connection's header warns of no outage.
      expect(warnings).toHaveLength(1);
      expect(
        screen.getByRole('button', { name: /^Gmail · [^,]+$/u }),
      ).toBeOnTheScreen();
      await fireEvent.press(warnings[0]!);
      expect(
        within(screen.getByTestId('sync-status-details')).getByText(
          /^Limited by Gmail until \d{1,2}:\d{2}/u,
        ),
      ).toBeOnTheScreen();
    } finally {
      await cleanup();
      inbox.forget();
    }
  });

  it('says what stays shown when a mail server search fails for an unnamed reason, and Try Again searches again', async () => {
    expect.hasAssertions();
    const { gmail, inbox } = await renderGmailInbox();
    try {
      gmail.archive(gmail.deliver({ subject: 'Saved in archive' }));
      // Gmail answers the search with Not Found, a failure the app can't name.
      gmail.fail({ status: 404 });
      await fireEvent.changeText(
        screen.getByLabelText('Search senders and subjects'),
        'Saved',
      );
      await expect(
        screen.findByText(
          'The mail server search didn’t finish. Mail saved on this device is still shown. Choose Try Again to search again.',
        ),
      ).resolves.toBeOnTheScreen();
      // The saved result stays above the failure.
      expect(
        screen.getByRole('button', { name: /Saved mail remains available/u }),
      ).toBeOnTheScreen();
      await fireEvent.press(screen.getByRole('button', { name: 'Try Again' }));
      await expect(
        screen.findByRole('button', { name: /\. Saved in archive/u }),
      ).resolves.toBeOnTheScreen();
    } finally {
      await cleanup();
      inbox.forget();
    }
  });

  it('synchronizes the Inbox when View › Refresh is chosen in its window', async () => {
    expect.hasAssertions();
    const commands = commandEvents();
    const { gmail, inbox } = await renderGmailInbox();
    try {
      gmail.deliver({ subject: 'Arrives with Refresh' });
      await act(async () => {
        DeviceEventEmitter.emit('refresh', { window: 'inbox-window-other' });
        await Promise.resolve();
      });
      expect(screen.queryByText('Arrives with Refresh')).toBeNull();
      await act(async () => {
        DeviceEventEmitter.emit('refresh', { window: 'inbox-window-' });
        await Promise.resolve();
      });
      await expect(
        screen.findByText('Arrives with Refresh'),
      ).resolves.toBeOnTheScreen();
    } finally {
      await cleanup();
      inbox.forget();
      commands.mockRestore();
    }
  });

  it('keeps the saved body of a listed folder the cache evicted when View › Refresh is chosen', async () => {
    expect.hasAssertions();
    const commands = commandEvents();
    const imap = createSyntheticImap();
    const names = Array.from({ length: 9 }, (_, index) => `Folder ${index}`);
    for (const name of names) {
      imap.addFolder(name);
      imap.deliver(name, { subject: `In ${name}` });
    }
    const inbox = createImapInbox(imap.native);
    await inbox.load();
    await inbox.openFolder('Folder 0');
    // Its body is saved while the folder is cached; opening eight more folders evicts it.
    const folder = inbox.folder('Folder 0');
    ok(folder?.kind === 'ready');
    const [shown] = folder.messages;
    ok(shown !== undefined);
    const release = inbox.retainMessage(shown.id);
    await inbox.readMessage(shown.id);
    release();
    for (const name of names.slice(1)) {
      await inbox.openFolder(name);
    }
    await render(
      <InboxProvider mailboxes={singleMailbox(inbox, 'home-mailbox')}>
        <Inbox
          onSelect={() => undefined}
          selected={undefined}
          view={{ mailbox: 'home-mailbox', folder: 'Folder 0' }}
        />
      </InboxProvider>,
    );
    try {
      await screen.findByText('In Folder 0');
      const readsBefore = imap.server.reads.length;
      await act(async () => {
        DeviceEventEmitter.emit('refresh', { window: 'inbox-window-' });
        await Promise.resolve();
      });
      await waitFor(() => {
        expect(imap.server.reads.slice(readsBefore)).toStrictEqual(
          expect.arrayContaining(['examine INBOX', 'examine Folder 0']),
        );
        expect(inbox.folder('Folder 0')).toMatchObject({ status: 'current' });
      });
      expect(imap.bodies.has(shown.id)).toBe(true);
    } finally {
      await cleanup();
      inbox.forget();
      commands.mockRestore();
    }
  });
});

// `store`, whose Inbox names `left` as mail a search leaves out, as a Microsoft folder's search
// leaves out mail its history saw leave before the cache did.
function searchLeaving(
  store: ReturnType<typeof createInboxStore>,
  left: string,
) {
  let source = store.getSnapshot();
  let shown = source;
  return {
    ...store,
    getSnapshot: () => {
      const state = store.getSnapshot();
      if (state !== source) {
        source = state;
        shown =
          state.kind === 'ready' ? { ...state, searchLeft: [left] } : state;
      }
      return shown;
    },
  };
}
