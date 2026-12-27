import { ok } from 'node:assert/strict';

import type { NativeGmailMailbox } from '@private-email/mail-core/inbox-store';
import type { NativePins, Pins } from '@private-email/mail-core/pins';
import type { Registration } from '@private-email/mail-core/registration';
import type {
  SentUnsubscribeRequest,
  Unsubscribe,
  UnsubscribeOffer,
  UnsubscribeOutcome,
} from '@private-email/mail-core/unsubscribe';

import { ownerOf } from '@private-email/mail-core/drafts';
import { gmailAction } from '@private-email/mail-core/gmail-actions';
import { createImapInbox } from '@private-email/mail-core/imap-inbox';
import { createInboxStore } from '@private-email/mail-core/inbox-store';
import {
  createMailboxes,
  singleMailbox,
} from '@private-email/mail-core/mailboxes';
import { createPersistentInbox } from '@private-email/mail-core/persistent-inbox';
import { createPins } from '@private-email/mail-core/pins';
import {
  createRegistration,
  defaultProfile,
} from '@private-email/mail-core/registration';
import {
  createSyntheticGmail,
  syntheticConnections,
} from '@private-email/mail-core/testing/gmail-mailbox';
import { createSyntheticGraph } from '@private-email/mail-core/testing/graph-mailbox';
import { createSyntheticImap } from '@private-email/mail-core/testing/imap-mailbox';
import { createMockMailSession } from '@private-email/mail-core/testing/mock-session';
import { makeMockInboxStorage } from '@private-email/mail-core/testing/mock-storage';
import { createRegistrationScenario } from '@private-email/mail-core/testing/registration-scenarios';
import { syntheticMailboxes } from '@private-email/mail-core/testing/registration-vault';
import {
  act,
  cleanup,
  fireEvent,
  render,
  screen,
  waitFor,
  within,
} from '@testing-library/react-native';
import { setStringAsync } from 'expo-clipboard';
import { useMemo, useState } from 'react';
import {
  AccessibilityInfo,
  Alert,
  AppState,
  Dimensions,
  Keyboard,
  Linking,
  SectionList,
  StyleSheet,
  useWindowDimensions,
  View,
} from 'react-native';
import { useReanimatedKeyboardAnimation } from 'react-native-keyboard-controller';
import { makeMutable } from 'react-native-reanimated';

import type { ipad } from '../src/inbox-styles.ts';
import type { Selection } from '../src/inbox.tsx';
import type { mailboxes } from '../src/private-storage.ts';
import type { MailboxView } from '../src/sidebar.tsx';

import { CommandPaletteProvider } from '../src/command-palette.tsx';
import {
  createWindowBar,
  WindowBarContext,
  WindowBarHost,
} from '../src/inbox-bar.tsx';
import { Inbox } from '../src/inbox.tsx';
import { InboxProvider, ProfileScope } from '../src/mailbox.tsx';
import { MessageDetail } from '../src/message-detail.tsx';
import { PinsContext } from '../src/pins.tsx';
import {
  createReaderSteps,
  ReaderStepsContext,
} from '../src/reader-chrome.tsx';
import { RegistrationGate } from '../src/registration-gate.tsx';
import { SelectionPaneHost } from '../src/selection-pane.tsx';
import { Mailboxes } from '../src/sidebar.tsx';
import { UnsubscribeContext } from '../src/unsubscribe.tsx';
import { started } from './started.ts';

// oxlint-disable-next-line vitest/prefer-import-in-mock -- Jest's host adapter boundary.
jest.mock('../src/private-storage.ts', () => ({
  __esModule: true,
  mailboxes: undefined,
}));

// oxlint-disable-next-line vitest/prefer-import-in-mock -- Jest requires string module names.
jest.mock('expo-clipboard', () => ({ setStringAsync: jest.fn() }));

// oxlint-disable-next-line vitest/prefer-import-in-mock -- Only the external animation completion and cross-runtime queue are controlled.
jest.mock('react-native-reanimated', () => {
  const actual = jest.requireActual('react-native-reanimated');
  return {
    ...actual,
    __esModule: true,
    withTiming: jest.fn(actual.withTiming),
  };
});

// oxlint-disable-next-line vitest/prefer-import-in-mock -- Keep real Worklets except the controllable RN completion queue.
jest.mock('react-native-worklets', () => {
  const actual = jest.requireActual('react-native-worklets');
  return {
    ...actual,
    __esModule: true,
    scheduleOnRN: jest.fn(actual.scheduleOnRN),
  };
});

// oxlint-disable-next-line vitest/prefer-import-in-mock -- Jest requires a module name, not a dynamic import.
jest.mock('react-native-screens/experimental', () => ({
  SafeAreaView: jest.requireActual('react-native').View,
}));

// oxlint-disable-next-line vitest/prefer-import-in-mock -- The palette sheet clears the status bar itself; the host has no inset here.
jest.mock('react-native-safe-area-context', () => ({
  useSafeAreaInsets: () => ({ top: 0, left: 0, right: 0, bottom: 0 }),
}));

const preview = 'preview';
const alex = syntheticMailboxes['alex@example.invalid'];

function InboxJourney() {
  const [selected, setSelected] = useState<Selection>();
  return (
    <InboxProvider>
      <Inbox
        onSelect={setSelected}
        selected={selected}
      />
      <MessageDetail
        id={selected?.id}
        mailbox={selected?.mailbox}
      />
    </InboxProvider>
  );
}

describe('preview Inbox', () => {
  // oxlint-disable-next-line vitest/no-hooks -- Each test owns a fresh native-boundary store.
  beforeEach(() => {
    const fixture = createPersistentInbox(
      makeMockInboxStorage(),
      createMockMailSession('open-read-relaunch').mail.list,
    );
    jest.replaceProperty(
      jest.requireMock<{ mailboxes: typeof mailboxes }>(
        '../src/private-storage.ts',
      ),
      'mailboxes',
      singleMailbox(fixture, preview),
    );
  });

  it('keeps refreshing until every shown mailbox settles after one rejects', async () => {
    expect.hasAssertions();
    const first = createPersistentInbox(makeMockInboxStorage());
    const storage = makeMockInboxStorage();
    let held = Promise.resolve();
    const second = createPersistentInbox({
      ...storage,
      open: async (seed) => {
        await held;
        return storage.open(seed);
      },
    });
    await Promise.all([first.load(), second.load()]);
    const one = singleMailbox(first, 'first');
    const two = singleMailbox(second, 'second');
    const snapshot = [...one.getSnapshot(), ...two.getSnapshot()];
    await render(
      <InboxProvider mailboxes={{ ...one, getSnapshot: () => snapshot }}>
        <Inbox
          selected={undefined}
          onSelect={() => undefined}
        />
      </InboxProvider>,
    );
    let release: () => void = () => undefined;
    // oxlint-disable-next-line promise/avoid-new -- Explicitly hold one action past the other's rejection.
    held = new Promise<void>((resolve) => {
      release = resolve;
    });
    // Provider failures become state. A broken subscriber rejects the real store action instead.
    const unsubscribe = first.subscribe(() => {
      throw new Error('Mailbox subscriber failed');
    });
    try {
      await act(async () => {
        fireEvent(screen.getByLabelText('Inbox messages'), 'refresh');
      });
      expect(screen.getByLabelText('Inbox messages')).toHaveProp(
        'refreshing',
        true,
      );
      await act(async () => {
        release();
      });
      expect(screen.getByLabelText('Inbox messages')).toHaveProp(
        'refreshing',
        false,
      );
    } finally {
      release();
      unsubscribe();
    }
  });

  /* oxlint-disable vitest/max-expects -- Each journey proves one search or filter flow end to end. */
  it('opens search over a blank list, marks matches under Top Results, keeps search through edits and closes back to the Inbox', async () => {
    expect.hasAssertions();
    await render(<InboxJourney />);
    const row = await screen.findByRole('button', {
      name: 'Unread. Oliver Park. Saturday, by the river?',
    });
    // Jest's window reports fontScale 2, an accessibility text size, where the preview takes two
    // lines.
    expect(
      within(row).getByText(
        'The forecast looks good. Coffee first, then the long way home.',
      ),
    ).toHaveProp('numberOfLines', 2);
    const field = screen.getByLabelText('Search senders and subjects');
    await fireEvent(field, 'focus');
    // Before typing, search shows neither the Inbox heading nor its rows.
    expect(screen.queryByRole('header', { name: 'Inbox' })).toBeNull();
    expect(screen.queryByRole('button', { name: /Oliver Park/u })).toBeNull();
    await fireEvent.changeText(field, 'MAYA room');
    const results = await screen.findByRole('header', {
      name: 'Top Results. 1 result in Preview mailbox',
    });
    expect(results).toHaveTextContent('Top Results');
    const maya = screen.getByRole('button', {
      name: 'Unread. Maya Chen. A little more room to think. Saved on this device',
    });
    // Each matched word is bold where search found it, ignoring case.
    expect(within(maya).getByText('Maya')).toHaveStyle({ fontWeight: '600' });
    expect(within(maya).getByText('room')).toHaveStyle({ fontWeight: '600' });
    // Unread must not give the surrounding text the same weight as a match.
    expect(within(maya).getByText('Maya Chen')).toHaveStyle({
      fontWeight: '400',
    });
    expect(within(maya).getByText('A little more room to think')).toHaveStyle({
      fontWeight: '400',
    });
    // Clearing the query keeps search open rather than flashing the Inbox.
    await fireEvent.changeText(field, '');
    await waitFor(() => {
      expect(
        screen.queryByRole('header', { name: /^Top Results/u }),
      ).toBeNull();
    });
    expect(screen.queryByRole('header', { name: 'Inbox' })).toBeNull();
    expect(screen.queryByRole('button', { name: /Oliver Park/u })).toBeNull();
    await fireEvent.changeText(field, 'nothing like this');
    await expect(
      screen.findByText(
        'No mail saved on this device matches “nothing like this”.',
      ),
    ).resolves.toBeVisible();
    await fireEvent.press(screen.getByRole('button', { name: 'Close Search' }));
    expect(screen.getByRole('header', { name: 'Inbox' })).toBeVisible();
    expect(
      screen.getByRole('button', {
        name: 'Unread. Oliver Park. Saturday, by the river?',
      }),
    ).toBeVisible();
    const restored = within(
      screen.getByRole('button', {
        name: 'Unread. Maya Chen. A little more room to think',
      }),
    );
    // Unread emphasises the sender; the frames keep its subject regular.
    expect(restored.getByText('Maya Chen')).toHaveStyle({ fontWeight: '600' });
    expect(restored.getByText('A little more room to think')).toHaveStyle({
      fontWeight: '400',
    });
  });

  it('filters the Inbox by Unread and Today, leaves search unfiltered and turns off when nothing narrows', async () => {
    expect.hasAssertions();
    const clock = jest
      .spyOn(Date, 'now')
      .mockReturnValue(Date.parse('2026-09-28T12:00:00Z'));
    try {
      await render(<InboxJourney />);
      const fieldNotes = { name: 'Field Notes. Things worth keeping' };
      await expect(
        screen.findByRole('button', fieldNotes),
      ).resolves.toBeVisible();
      const filter = screen.getByRole('togglebutton', { name: 'Filter' });
      expect(filter).toHaveProp('accessibilityState', { checked: false });
      // Filtering starts from Unread.
      await fireEvent.press(filter);
      expect(screen.getByRole('togglebutton', { name: 'Filter' })).toHaveProp(
        'accessibilityState',
        { checked: true },
      );
      expect(screen.queryByRole('button', fieldNotes)).toBeNull();
      expect(
        screen.getByRole('button', {
          name: 'Unread. Maya Chen. A little more room to think',
        }),
      ).toBeVisible();

      // The sheet edits a copy: Today instead of Unread keeps today's mail, read or not.
      await fireEvent.press(
        screen.getByRole('button', { name: 'Filtered by Unread' }),
      );
      const sheet = within(screen.getByTestId('bottom-sheet'));
      expect(sheet.getByRole('header', { name: 'Filters' })).toBeVisible();
      // A single mailbox offers no mailboxes to leave out.
      expect(sheet.queryByText('Include Mail From')).toBeNull();
      const unread = sheet.getByRole('button', { name: 'Unread' });
      expect(unread).toBeSelected();
      // Leaving the sheet discards its edits and restores the applied criterion.
      await fireEvent.press(unread);
      await fireEvent(
        screen.getByTestId('bottom-sheet'),
        'accessibilityEscape',
      );
      expect(screen.queryByTestId('bottom-sheet')).toBeNull();
      await fireEvent.press(
        screen.getByRole('button', { name: 'Filtered by Unread' }),
      );
      const reopened = within(screen.getByTestId('bottom-sheet'));
      expect(reopened.getByRole('button', { name: 'Unread' })).toBeSelected();
      await fireEvent.press(reopened.getByRole('button', { name: 'Unread' }));
      await fireEvent(
        reopened.getByLabelText('Only Mail from Today'),
        'valueChange',
        true,
      );
      expect(screen.queryByRole('button', fieldNotes)).toBeNull();
      await fireEvent.press(
        reopened.getByRole('button', { name: 'Apply Filters' }),
      );
      expect(screen.queryByTestId('bottom-sheet')).toBeNull();
      expect(
        screen.getByRole('button', { name: 'Filtered by Today' }),
      ).toBeVisible();
      expect(
        screen.getAllByRole('button', { name: /^Unread\. /u }),
      ).toHaveLength(2);
      expect(screen.queryByRole('button', fieldNotes)).toBeNull();

      // Search reaches mail the filter leaves out, and Close returns to the filtered Inbox.
      await fireEvent.press(screen.getByRole('button', { name: 'Search' }));
      await fireEvent.changeText(
        screen.getByLabelText('Search senders and subjects'),
        'field notes',
      );
      await expect(
        screen.findByRole('button', {
          name: `${fieldNotes.name}. Saved on this device`,
        }),
      ).resolves.toBeVisible();
      await fireEvent.press(
        screen.getByRole('button', { name: 'Close Search' }),
      );
      expect(screen.queryByRole('button', fieldNotes)).toBeNull();

      // Applying a filter that leaves nothing out turns filtering off.
      await fireEvent.press(
        screen.getByRole('button', { name: 'Filtered by Today' }),
      );
      await fireEvent(
        within(screen.getByTestId('bottom-sheet')).getByLabelText(
          'Only Mail from Today',
        ),
        'valueChange',
        false,
      );
      await fireEvent.press(
        screen.getByRole('button', { name: 'Apply Filters' }),
      );
      expect(screen.getByRole('togglebutton', { name: 'Filter' })).toHaveProp(
        'accessibilityState',
        { checked: false },
      );
      expect(screen.getByRole('button', fieldNotes)).toBeVisible();
      // Turning it on again starts from Unread.
      await fireEvent.press(
        screen.getByRole('togglebutton', { name: 'Filter' }),
      );
      expect(
        screen.getByRole('button', { name: 'Filtered by Unread' }),
      ).toBeVisible();
    } finally {
      clock.mockRestore();
    }
  });

  it('spans a regular-width window with its bar and opens Filters as a popover on the Filter control', async () => {
    expect.hasAssertions();
    const window = Dimensions.get('window');
    function WindowJourney({
      keyboardLift = 0,
    }: {
      readonly keyboardLift?: number;
    }) {
      const { width } = useWindowDimensions();
      const windowBar = useMemo(() => createWindowBar(), []);
      return (
        // oxlint-disable-next-line vitest/no-conditional-in-test -- Like the app, only a regular-width window has the bar.
        <WindowBarContext value={width >= 600 ? windowBar : undefined}>
          <InboxJourney />
          <WindowBarHost
            windowBar={windowBar}
            readerWidth={500}
            bottom={20 + keyboardLift}
            keyboardLift={keyboardLift}
          />
        </WindowBarContext>
      );
    }
    try {
      const app = await render(<WindowJourney />);
      await screen.findByRole('button', {
        name: 'Unread. Maya Chen. A little more room to think',
      });
      const bar = within(screen.getByTestId('window-bar'));
      expect(
        screen.getAllByLabelText('Search senders and subjects'),
      ).toStrictEqual([bar.getByLabelText('Search senders and subjects')]);
      // Filtered, the window keeps its search field beside what the Inbox is filtered by.
      await fireEvent.press(bar.getByRole('togglebutton', { name: 'Filter' }));
      expect(bar.getByLabelText('Search senders and subjects')).toBeVisible();
      expect(screen.queryByRole('button', { name: 'Search' })).toBeNull();
      await fireEvent.press(
        bar.getByRole('button', { name: 'Filtered by Unread' }),
      );
      expect(screen.queryByTestId('bottom-sheet')).toBeNull();
      const popover = within(screen.getByTestId('popover'));
      expect(popover.getByTestId('filters')).toHaveStyle({ width: 420 });
      expect(popover.getByRole('header', { name: 'Filters' })).toBeVisible();
      // Resizing the window keeps the popover and its edits; iOS keeps it on the control.
      await fireEvent.press(popover.getByRole('button', { name: 'Unread' }));
      await act(() => {
        Dimensions.set({ window: { ...window, width: 1024, height: 768 } });
      });
      expect(
        within(screen.getByTestId('popover')).getByRole('button', {
          name: 'Unread',
        }),
      ).not.toBeSelected();
      // Dismissing it discards the edits.
      await fireEvent(screen.getByTestId('popover'), 'accessibilityEscape');
      expect(screen.queryByTestId('popover')).toBeNull();
      expect(
        bar.getByRole('button', { name: 'Filtered by Unread' }),
      ).toBeVisible();
      // Crossing into a compact window closes Filters without applying their edits.
      await fireEvent.press(
        bar.getByRole('button', { name: 'Filtered by Unread' }),
      );
      await fireEvent.press(
        within(screen.getByTestId('popover')).getByRole('button', {
          name: 'Unread',
        }),
      );
      await act(() => {
        Dimensions.set({ window: { ...window, width: 500, height: 768 } });
      });
      expect(screen.queryByTestId('popover')).toBeNull();
      expect(screen.queryByTestId('bottom-sheet')).toBeNull();
      await act(() => {
        Dimensions.set({ window: { ...window, width: 1024, height: 768 } });
      });
      expect(
        within(screen.getByTestId('window-bar')).getByRole('button', {
          name: 'Filtered by Unread',
        }),
      ).toBeVisible();
      await fireEvent(
        bar.getByLabelText('Search senders and subjects'),
        'focus',
      );
      const keyboard = jest.mocked(useReanimatedKeyboardAnimation);
      keyboard.mockReturnValue({
        height: makeMutable(-280),
        progress: makeMutable(1),
      });
      await app.rerender(<WindowJourney keyboardLift={280} />);
      expect(screen.getByTestId('window-bar')).toHaveStyle({ bottom: 300 });
      // Sync status over the list rises with the bar, 12 pt above it.
      expect(screen.getByTestId('list-notice')).toHaveStyle({ bottom: 356 });
      // The keyboard must not move the bar on top of the window bar's own lift.
      // Reanimated's test renderer applies animated styles to `jestAnimatedStyle` on the next frame.
      const sticky = screen.getByTestId('keyboard-bar');
      await waitFor(() => {
        expect(sticky.props.jestAnimatedStyle).toMatchObject({
          value: { top: 0 },
        });
      });
      expect(screen.getByLabelText('Inbox messages')).toHaveProp(
        'automaticallyAdjustKeyboardInsets',
        true,
      );
      const edge = screen
        .getAllByTestId('scroll-edge')
        .find((view) => StyleSheet.flatten(view.props.style)?.width === 500);
      expect(edge).toHaveStyle({ bottom: 280 });
      await app.rerender(<WindowJourney />);
      expect(screen.getByTestId('list-notice')).toHaveStyle({ bottom: 76 });
      await act(() => {
        Dimensions.set({ window: { ...window, width: 500, height: 768 } });
      });
      // The compact bar tracks the keyboard 12pt above it, 8pt more than its 4pt bottom padding.
      await waitFor(() => {
        expect(sticky.props.jestAnimatedStyle).toMatchObject({
          value: { top: -288, bottom: 288 },
        });
      });
      expect(screen.getByLabelText('Inbox messages')).toHaveProp(
        'automaticallyAdjustKeyboardInsets',
        true,
      );
    } finally {
      jest.mocked(useReanimatedKeyboardAnimation).mockReturnValue({
        height: makeMutable(0),
        progress: makeMutable(0),
      });
      await act(() => {
        Dimensions.set({ window });
      });
    }
  });

  it('keeps a closed query empty after the window bar remounts and mailbox readiness returns', async () => {
    expect.hasAssertions();
    const storage = makeMockInboxStorage();
    const { open: openStorage } = storage;
    let open = openStorage;
    const fixture = createPersistentInbox(
      {
        ...storage,
        open: (...args) => open(...args),
      },
      createMockMailSession('open-read-relaunch').mail.list,
    );
    const mailboxes = singleMailbox(fixture, preview);
    const bar = createWindowBar();
    function Layout({
      windowBar,
    }: {
      readonly windowBar?: ReturnType<typeof createWindowBar>;
    }) {
      const [selected, setSelected] = useState<Selection>();
      return (
        <InboxProvider mailboxes={mailboxes}>
          <WindowBarContext value={windowBar}>
            <Inbox
              onSelect={setSelected}
              selected={selected}
            />
            <WindowBarHost
              windowBar={bar}
              readerWidth={500}
              bottom={20}
              keyboardLift={0}
            />
          </WindowBarContext>
        </InboxProvider>
      );
    }
    const app = await render(<Layout />);
    await screen.findByRole('button', { name: /Maya Chen/u });
    await fireEvent(
      screen.getByLabelText('Search senders and subjects'),
      'focus',
    );
    await fireEvent.changeText(
      screen.getByLabelText('Search senders and subjects'),
      'Maya',
    );
    await app.rerender(<Layout windowBar={bar} />);
    expect(
      screen.getByLabelText('Search senders and subjects'),
    ).toHaveDisplayValue('Maya');
    open = () =>
      Promise.reject(Object.assign(new Error('locked'), { code: 'locked' }));
    await act(fixture.load);
    await fireEvent.press(screen.getByRole('button', { name: 'Close Search' }));
    expect(screen.queryByLabelText('Search senders and subjects')).toBeNull();
    open = openStorage;
    await act(fixture.load);
    expect(
      screen.getByLabelText('Search senders and subjects'),
    ).toHaveDisplayValue('');
  });

  /* oxlint-enable vitest/max-expects */

  it('groups rows under the day they arrived and names today by the clock', async () => {
    expect.hasAssertions();
    const clock = jest
      .spyOn(Date, 'now')
      .mockReturnValue(Date.parse('2026-09-28T12:00:00Z'));
    try {
      await render(<InboxJourney />);
      const today = await screen.findByRole('header', { name: 'Today' });
      expect(today).toBeVisible();
      expect(screen.getByRole('header', { name: 'Yesterday' })).toBeVisible();
      expect(
        within(
          screen.getByRole('button', {
            name: 'Unread. Oliver Park. Saturday, by the river?',
          }),
        ).getByText(/^0?8:15/u),
      ).toBeVisible();
      expect(screen.getAllByText('Yesterday')).toHaveLength(3);
      expect(screen.getByText(/No unread messages|unread$/u)).toBeVisible();
    } finally {
      clock.mockRestore();
    }
  });

  it('moves selection to the next activated message without mixing message bodies', async () => {
    expect.hasAssertions();
    await render(<InboxJourney />);
    const first = await screen.findByRole('button', {
      name: 'Unread. Maya Chen. A little more room to think',
    });
    await fireEvent.press(first);
    await fireEvent.press(
      screen.getByRole('button', {
        name: 'Unread. Oliver Park. Saturday, by the river?',
      }),
    );
    expect(first).not.toBeSelected();
    expect(
      screen.getByRole('header', { name: 'Saturday, by the river?' }),
    ).toBeVisible();
    expect(
      screen.queryByText(/Could we spend the first ten minutes/u),
    ).toBeNull();
  });

  it('does not show another message when a route contains an unknown identifier', async () => {
    expect.hasAssertions();
    await render(
      <InboxProvider>
        <MessageDetail
          id="not-in-this-mailbox"
          mailbox={preview}
        />
      </InboxProvider>,
    );
    await expect(
      screen.findByRole('header', { name: 'Message unavailable' }),
    ).resolves.toBeVisible();
    expect(screen.queryByText('maya@example.com')).toBeNull();
  });

  it('shows a reused reader only in the Profile that owns its mailbox', async () => {
    expect.hasAssertions();
    const link = (profileId: unknown) => (
      <InboxProvider>
        <ProfileScope profile={profileId}>
          <MessageDetail
            id="weekend-walk"
            mailbox={preview}
          />
        </ProfileScope>
      </InboxProvider>
    );
    // The preview mailbox, like every mailbox listed before Profiles, belongs to the Default Profile.
    const app = await render(link(defaultProfile));
    await expect(
      screen.findByRole('header', { name: 'Saturday, by the river?' }),
    ).resolves.toBeVisible();
    // The same link targeted at another Profile, or one unknown here, finds nothing.
    await app.rerender(link('work'));
    await expect(
      screen.findByRole('header', { name: 'Message unavailable' }),
    ).resolves.toBeVisible();
    expect(screen.queryByText('oliver@example.com')).toBeNull();
    await app.rerender(link([defaultProfile, 'work']));
    expect(
      screen.getByRole('header', { name: 'Message unavailable' }),
    ).toBeVisible();
  });

  it('reads an opened message, keeps Mark as Unread while it stays open, and recovers after the view remounts', async () => {
    expect.hasAssertions();
    const app = await render(<InboxJourney />);
    await fireEvent.press(
      await screen.findByRole('button', {
        name: 'Unread. Maya Chen. A little more room to think',
      }),
    );
    await fireEvent.press(
      await screen.findByRole('button', { name: 'Mark as Unread' }),
    );
    await expect(
      screen.findByRole('button', {
        name: 'Unread. Maya Chen. A little more room to think',
      }),
    ).resolves.toBeVisible();
    await fireEvent.press(screen.getByRole('button', { name: 'Mark as Read' }));
    await expect(
      screen.findByRole('button', { name: 'Mark as Unread' }),
    ).resolves.toBeVisible();
    const readRow = screen.getByRole('button', {
      name: 'Maya Chen. A little more room to think',
    });
    // iPhone's frames keep a read sender semibold; the dot alone marks unread.
    expect(within(readRow).getByText('Maya Chen')).toHaveStyle({
      fontWeight: '600',
    });
    expect(
      within(readRow).getByText('A little more room to think'),
    ).toHaveStyle({ fontWeight: '400' });
    await app.unmount();
    await render(<InboxJourney />);
    await fireEvent.press(
      await screen.findByRole('button', {
        name: 'Maya Chen. A little more room to think',
      }),
    );
    expect(
      screen.getByRole('button', { name: 'Mark as Unread' }),
    ).toBeVisible();
  });

  it('offers recovery from locked storage on the compact message screen', async () => {
    expect.hasAssertions();
    const storage = makeMockInboxStorage();
    let currentOpen: () => Promise<unknown> = () =>
      Promise.reject(Object.assign(new Error('locked'), { code: 'locked' }));
    const store = createPersistentInbox({
      ...storage,
      open: () => currentOpen(),
    });
    await render(
      <InboxProvider mailboxes={singleMailbox(store, preview)}>
        <MessageDetail
          id="studio-review"
          mailbox={preview}
        />
      </InboxProvider>,
    );
    await expect(screen.findByRole('alert')).resolves.toHaveTextContent(
      /Private storage is locked/u,
    );
    expect(screen.queryByText('maya@example.com')).toBeNull();
    currentOpen = () => storage.open('[]');
    await fireEvent.press(screen.getByRole('button', { name: 'Try Again' }));
    await expect(screen.findByText('maya@example.com')).resolves.toBeVisible();
  });
});

// The connected Inbox and reader, as the app composes them, over a controlled Gmail mailbox.
function connectedMessage(store: ReturnType<typeof createInboxStore>) {
  const state = store.getSnapshot();
  if (state.kind !== 'ready' || state.messages[0] === undefined) {
    throw new Error('Expected connected mail');
  }
  return state.messages[0];
}

// Gmail that never answers a mail server search, so a test of saved results is not raced by the
// search that starts once typing pauses.
const savedOnly = (native: NativeGmailMailbox): NativeGmailMailbox => ({
  ...native,
  gmailRequest: async (path, query, mailbox) =>
    query.some(([name]) => name === 'q')
      ? Promise.withResolvers<never>().promise
      : native.gmailRequest(path, query, mailbox),
});

// Several single-mailbox stores listed together, as All Inboxes lists their connections.
function listedTogether<
  M extends ReturnType<
    typeof singleMailbox<ReturnType<typeof createImapInbox>>
  >,
>(listed: readonly M[]) {
  let shown: Array<ReturnType<M['getSnapshot']>[number]> = [];
  return {
    getSnapshot: () => {
      const next = listed.flatMap((each) => each.getSnapshot());
      if (next.some((each, index) => each !== shown[index])) {
        shown = next;
      }
      return shown;
    },
    subscribe: (listener: () => void) => {
      const stops = listed.map((each) => each.subscribe(listener));
      return () => {
        for (const stop of stops) {
          stop();
        }
      };
    },
    load: async () => {
      await Promise.all(listed.map((each) => each.load()));
    },
  };
}

async function renderConnected(
  native: NativeGmailMailbox,
  provider: 'gmail' | 'microsoft-graph' = 'gmail',
  {
    windowBar,
    readerSteps,
    pinsFor,
    unsubscribe,
    toolbar = false,
    covered = false,
  }: Readonly<{
    windowBar?: ReturnType<typeof createWindowBar>;
    // iPhone's reader steps through the list, as the app shares them over its collapsed columns.
    readerSteps?: ReturnType<typeof createReaderSteps>;
    // The composer, expanded to the regular-width window, covers the list.
    covered?: boolean;
    // iPhone's system toolbar in place of the floating bar.
    toolbar?: boolean;
    // Pin storage for the registered Product Account, instead of the host's.
    pinsFor?: (registration: Registration) => Pins;
    // Unsubscribe's native request and record, instead of the host's.
    unsubscribe?: Unsubscribe;
  }> = {},
) {
  const synthetic = await createRegistrationScenario('registration-success');
  // The mailbox connections the person authorizes, by connection.
  const authorized: Array<string | null> = [];
  const registration = createRegistration({
    ...synthetic.vault,
    signInMailbox: (connection, suggest, grant) => {
      authorized.push(connection);
      return synthetic.vault.signInMailbox(connection, suggest, grant);
    },
  });
  if (provider === 'gmail') {
    await registration.register('google');
    await registration.addMailbox();
  } else {
    await registration.register('apple');
    await registration.addMailbox('microsoft-graph');
  }
  // A confirmed Recovery Key lets the gate open the Inbox.
  await registration.confirmRecoveryKey(
    synthetic.device.productSync.vault?.recoveryKey?.slice(-4) ?? '',
  );
  const id =
    provider === 'gmail' ? alex : syntheticMailboxes['casey@example.invalid'];
  // As the app composes them: the Inbox hands a removal to the registration store.
  const mailboxes = createMailboxes(
    syntheticConnections({ [id]: { native } }),
    registration,
    {
      removed: () => {
        void registration.deviceRemoved();
      },
    },
  );
  const store = started(registration);
  const pins = pinsFor?.(registration);
  function Connected() {
    const [selected, setSelected] = useState<Selection>();
    const [view, setView] = useState<MailboxView>({});
    const gate = (
      <RegistrationGate
        store={store}
        preview={false}>
        <InboxProvider mailboxes={mailboxes}>
          <CommandPaletteProvider>
            <View testID="list-column">
              <Mailboxes
                view={view}
                onView={setView}
                onProfile={() => undefined}
              />
              <Inbox
                onClose={() => {
                  setSelected(undefined);
                }}
                onSelect={setSelected}
                onView={setView}
                selected={selected}
                view={view}
                covered={covered}
                {...(toolbar ? { bar: true, onCompose: () => undefined } : {})}
              />
            </View>
            {/* The reading column, where the app shows the list's selection over the reader. */}
            <View>
              <MessageDetail
                id={selected?.id}
                mailbox={selected?.mailbox}
                folder={selected?.folder}
                onClose={() => {
                  setSelected(undefined);
                }}
              />
              {windowBar === undefined ? null : (
                <SelectionPaneHost windowBar={windowBar} />
              )}
            </View>
            {/* As in the app, the window's bar stands within the Inbox's providers. */}
            {windowBar === undefined ? null : (
              <WindowBarHost
                windowBar={windowBar}
                readerWidth={500}
                bottom={20}
                keyboardLift={0}
              />
            )}
          </CommandPaletteProvider>
        </InboxProvider>
      </RegistrationGate>
    );
    const pinned =
      pins === undefined ? (
        gate
      ) : (
        <PinsContext value={pins}>{gate}</PinsContext>
      );
    return unsubscribe === undefined ? (
      pinned
    ) : (
      <UnsubscribeContext value={unsubscribe}>{pinned}</UnsubscribeContext>
    );
  }
  await render(
    <WindowBarContext value={windowBar}>
      <ReaderStepsContext value={readerSteps}>
        <Connected />
      </ReaderStepsContext>
    </WindowBarContext>,
  );
  return {
    synthetic,
    authorized,
    // The connected mailbox's Gmail Inbox, once registration has opened it.
    store: () => {
      const inbox = mailboxes.getSnapshot()[0]?.inbox;
      if (inbox === undefined) {
        throw new Error('Expected the connected mailbox');
      }
      return inbox;
    },
  };
}

// Holds one listing page until the journey releases it.
function holdingPage(
  native: ReturnType<typeof createSyntheticGmail>['native'],
  pageToken: string,
) {
  let release: () => void = () => undefined;
  // oxlint-disable-next-line promise/avoid-new -- Explicit provider suspension, released by the journey.
  const held = new Promise<void>((resolve) => {
    release = resolve;
  });
  return {
    release,
    native: {
      ...native,
      gmailRequest: async (...args: Parameters<typeof native.gmailRequest>) => {
        if (
          args[1].some(
            ([name, value]) => name === 'pageToken' && value === pageToken,
          )
        ) {
          await held;
        }
        return native.gmailRequest(...args);
      },
    },
  };
}

function holdingListing(
  native: ReturnType<typeof createSyntheticGmail>['native'],
) {
  let cacheOnly = false;
  let release: () => void = () => undefined;
  // oxlint-disable-next-line promise/avoid-new -- Explicit provider suspension, released by the journey.
  const listing = new Promise<void>((resolve) => {
    release = resolve;
  });
  return {
    release,
    becomeCacheOnly: () => {
      cacheOnly = true;
    },
    native: {
      ...native,
      openMailbox: async () => ({
        ...(await native.openMailbox()),
        ...(cacheOnly ? { availability: 'retry' } : {}),
      }),
      gmailRequest: async (...args: Parameters<typeof native.gmailRequest>) => {
        if (args[0] === 'messages') {
          await listing;
        }
        return native.gmailRequest(...args);
      },
    },
  };
}

// The native context menu around a rendered control, and what choosing an item sends back.
type MenuNode = ReturnType<typeof screen.getByText>;
interface RenderedMenuItem {
  readonly id: string;
  readonly title: string;
  readonly items?: readonly RenderedMenuItem[];
}
const contextMenuOf = (element: MenuNode) => {
  let node = element.parent;
  while (node !== null && node.type !== 'UnwiredContextMenu') {
    node = node.parent;
  }
  if (node === null) {
    throw new Error('Expected a context menu');
  }
  return node;
};
const menuSections = (menu: MenuNode) => {
  const sections: ReadonlyArray<{ items: readonly RenderedMenuItem[] }> =
    menu.props.sections;
  const titles = ({ title, items }: RenderedMenuItem) =>
    items === undefined ? title : [title, items.map((each) => each.title)];
  return sections.map(({ items }) => items.map(titles));
};
const chooseFromMenu = async (menu: MenuNode, ...path: readonly string[]) => {
  const sections: ReadonlyArray<{ items: readonly RenderedMenuItem[] }> =
    menu.props.sections;
  let items: readonly RenderedMenuItem[] = sections.flatMap(
    (section) => section.items,
  );
  let chosen: RenderedMenuItem | undefined = undefined;
  for (const title of path) {
    chosen = items.find((item) => item.title === title);
    items = chosen?.items ?? [];
  }
  if (chosen === undefined) {
    throw new Error(`Expected ${path.join(' › ')} in the menu`);
  }
  const { id } = chosen;
  await act(async () => {
    await fireEvent(menu, 'select', { nativeEvent: { id } });
  });
};

// Opens the palette as VoiceOver does, through the header's accessibility action.
const openPalette = (header: ReturnType<typeof screen.getByRole>) =>
  fireEvent(header, 'accessibilityAction', {
    nativeEvent: { actionName: 'openCommandPalette' },
  });
// The open palette, apart from the reader's own buttons beneath it.
const openedPalette = () => within(screen.getByTestId('command-palette'));
// The native view taking a hardware keyboard's keys around a rendered field.
const arrowKeysAround = (element: ReturnType<typeof screen.getByRole>) => {
  let node = element.parent;
  while (node !== null && node.type !== 'UnwiredArrowKeys') {
    node = node.parent;
  }
  ok(node !== null);
  return node;
};

describe('connected Gmail Inbox', () => {
  it('keeps synchronization attention over the list column beside a window-wide bar', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail({ address: 'alex@example.invalid' });
    gmail.deliver({ subject: 'Saved mail remains available' });
    const connected = await renderConnected(gmail.native, 'gmail', {
      windowBar: createWindowBar(),
    });
    await screen.findByText('Saved mail remains available');
    gmail.fail({ code: 'unavailable' });
    await act(connected.store().load);
    const list = within(screen.getByTestId('list-column'));
    expect(
      list.getByRole('button', { name: '1 account needs attention' }),
    ).toBeVisible();
    expect(list.getByRole('button', { name: 'Try Again' })).toBeVisible();
    expect(
      within(screen.getByTestId('window-bar')).getByLabelText(
        'Search senders and subjects',
      ),
    ).toBeVisible();
    await fireEvent.press(list.getByRole('button', { name: 'Try Again' }));
    await waitFor(() => {
      expect(
        list.queryByRole('button', { name: '1 account needs attention' }),
      ).toBeNull();
    });
  });

  it('says saved mail can’t be shown when the mailbox fails to open, and Try Again shows it', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail({ address: 'alex@example.invalid' });
    gmail.deliver({ subject: 'Saved mail remains available' });
    const connected = await renderConnected(gmail.native);
    await screen.findByText('Saved mail remains available');
    gmail.failOpen('unavailable');
    await act(connected.store().load);
    expect(
      screen.getByRole('alert', {
        name: /Mail saved on this device can’t be shown\. It has been kept\. Choose Try Again to show it again\.$/u,
      }),
    ).toBeVisible();
    expect(screen.queryByText('Saved mail remains available')).toBeNull();
    await fireEvent.press(screen.getByRole('button', { name: 'Try Again' }));
    await expect(
      screen.findByText('Saved mail remains available'),
    ).resolves.toBeVisible();
    expect(screen.queryByRole('alert')).toBeNull();
  });

  it('searches the iPad unified Sent list', async () => {
    expect.hasAssertions();
    const platform = jest.replaceProperty(
      jest.requireActual<{ ipad: typeof ipad }>('../src/inbox-styles.ts'),
      'ipad',
      true,
    );
    try {
      const gmail = createSyntheticGmail({ address: 'alex@example.invalid' });
      gmail.deliver({ subject: 'Saved mail remains available' });
      for (const subject of ['Flight to Zagreb', 'Lunch in Split']) {
        const sent = gmail.deliver({ subject });
        gmail.setLabel(sent, 'INBOX', false);
        gmail.setLabel(sent, 'SENT', true);
      }
      await renderConnected(gmail.native);
      await act(async () => {
        await fireEvent.press(
          await screen.findByRole('button', { name: 'Sent. In All Mailboxes' }),
        );
      });
      await expect(
        screen.findByRole('button', { name: /Lunch in Split/u }),
      ).resolves.toBeVisible();
      await fireEvent.changeText(
        screen.getByLabelText('Search senders and subjects'),
        'zagreb',
      );
      // Once the mail server search answers, its copy follows the saved row, under a heading.
      await waitFor(() => {
        const rows = screen.getAllByRole('button', {
          name: /Flight to Zagreb/u,
        });
        expect(rows).toHaveLength(2);
        const [saved, heading, server] = screen.getAllByText(
          /^(?:Flight to Zagreb|From mail servers)$/u,
        );
        expect(rows[0]).toContainElement(saved!);
        expect(heading).toHaveTextContent('From mail servers');
        expect(rows[1]).toContainElement(server!);
        expect(rows[0]).toBeVisible();
      });
      expect(
        screen.queryByRole('button', { name: /Lunch in Split/u }),
      ).toBeNull();
    } finally {
      platform.restore();
    }
  });

  it.each([false])(
    'shows one Top Results header for provider-only matches (isPad=%s)',
    async (isPad) => {
      expect.hasAssertions();
      const platform = jest.replaceProperty(
        jest.requireActual<{ ipad: typeof ipad }>('../src/inbox-styles.ts'),
        'ipad',
        isPad,
      );
      try {
        const gmail = createSyntheticGmail({ address: 'alex@example.invalid' });
        gmail.deliver({ subject: 'Saved Inbox message' });
        const archived = gmail.deliver({ subject: 'Studio archive' });
        gmail.archive(archived);
        await renderConnected(gmail.native);
        await screen.findByRole('button', { name: /Saved Inbox message/u });
        const field = screen.getByLabelText('Search senders and subjects');
        await fireEvent(field, 'focus');
        await fireEvent.changeText(field, 'Studio archive');
        await expect(
          screen.findByRole('header', { name: /Top Results\. 1 result/u }),
        ).resolves.toBeVisible();
        expect(screen.getAllByText('Top Results')).toHaveLength(1);
        expect(
          screen.getByRole('button', { name: /Studio archive/u }),
        ).toBeVisible();
        // A server result outside the Inbox offers All Mail's actions: no Archive.
        const row = screen.getByRole('button', { name: /Studio archive/u });
        expect(row).toHaveProp('accessibilityActions', [
          { name: 'pin', label: 'Pin' },
          { name: 'read', label: 'Mark as Read' },
          { name: 'trash', label: 'Delete' },
          { name: 'spam', label: 'Move to Spam' },
        ]);
        // Delete reaches Gmail, and the deleted result leaves the search.
        await act(async () => {
          await fireEvent(row, 'accessibilityAction', {
            nativeEvent: { actionName: 'trash' },
          });
        });
        await waitFor(() => {
          expect(gmail.labelsOf(archived)).toContain('TRASH');
        });
        await waitFor(() => {
          expect(
            screen.queryByRole('button', { name: /Studio archive/u }),
          ).toBeNull();
        });
      } finally {
        platform.restore();
      }
    },
  );

  it('says what stays shown when a mail server search fails for an unnamed reason, and Try Again searches again', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail({ address: 'alex@example.invalid' });
    gmail.deliver({ subject: 'Saved Inbox message' });
    gmail.archive(gmail.deliver({ subject: 'Saved in archive' }));
    await renderConnected(gmail.native);
    await screen.findByRole('button', { name: /Saved Inbox message/u });
    const field = screen.getByLabelText('Search senders and subjects');
    await fireEvent(field, 'focus');
    // Gmail answers the search with Not Found, a failure the app can't name.
    gmail.fail({ status: 404 });
    await fireEvent.changeText(field, 'Saved');
    await expect(
      screen.findByText(
        'The mail server search didn’t finish. Mail saved on this device is still shown. Choose Try Again to search again.',
      ),
    ).resolves.toBeVisible();
    expect(
      jest
        .mocked(AccessibilityInfo.announceForAccessibilityWithOptions)
        .mock.calls.filter(([words]) =>
          words.startsWith('The mail server search didn’t finish.'),
        ),
    ).toHaveLength(1);
    // The saved result stays above the failure.
    expect(
      screen.getByRole('button', { name: /Saved Inbox message/u }),
    ).toBeVisible();
    await fireEvent.press(screen.getByRole('button', { name: 'Try Again' }));
    await expect(
      screen.findByRole('button', { name: /\. Saved in archive/u }),
    ).resolves.toBeVisible();
  });

  it('announces No Results once, and a failed mail server search replaces it until Try Again answers', async () => {
    expect.hasAssertions();
    const announced = () =>
      jest
        .mocked(AccessibilityInfo.announceForAccessibilityWithOptions)
        .mock.calls.filter(([words]) => words === 'No Results');
    const gmail = createSyntheticGmail({ address: 'alex@example.invalid' });
    gmail.deliver({ subject: 'Saved Inbox message' });
    await renderConnected(gmail.native);
    await screen.findByRole('button', { name: /Saved Inbox message/u });
    const field = screen.getByLabelText('Search senders and subjects');
    await fireEvent(field, 'focus');
    const before = announced().length;
    await fireEvent.changeText(field, 'Lisbon ferry');
    await screen.findByRole('header', { name: 'No Results' });
    expect(announced()).toHaveLength(before + 1);
    // Gmail's failure is no answer, so No Results gives way to it.
    gmail.fail({ status: 404 });
    await fireEvent.changeText(field, 'Lisbon ferries');
    await screen.findByRole('button', { name: 'Try Again' });
    expect(screen.queryByRole('header', { name: 'No Results' })).toBeNull();
    await fireEvent.press(screen.getByRole('button', { name: 'Try Again' }));
    await expect(
      screen.findByRole('header', { name: 'No Results' }),
    ).resolves.toBeVisible();
    // No Results alone says that the mail servers found nothing, as the frames draw it.
    expect(screen.queryByText(/^Mail servers found no mail/u)).toBeNull();
  });

  it('lists saved mail whose saved body holds every word of the query', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail({ address: 'alex@example.invalid' });
    const lunch = gmail.deliver({
      subject: 'Lunch',
      content: { text: 'We met at the Café on Friday.' },
    });
    gmail.deliver({ subject: 'Not saved', content: { text: 'Café' } });
    // Its body was saved on this device by an earlier open.
    const earlier = createInboxStore(gmail.native);
    await earlier.load();
    await earlier.readMessage(lunch);
    earlier.forget();
    await renderConnected(savedOnly(gmail.native));
    await screen.findByRole('button', { name: /Not saved/u });
    const field = screen.getByLabelText('Search senders and subjects');
    await fireEvent(field, 'focus');
    await fireEvent.changeText(field, 'friday cafe');
    await expect(
      screen.findByRole('button', { name: /Lunch/u }),
    ).resolves.toBeVisible();
    expect(screen.queryByRole('button', { name: /Not saved/u })).toBeNull();
  });

  it('lists matching mail from the downloaded history below the listed Inbox (#3787)', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail({ address: 'alex@example.invalid' });
    gmail.deliver({ subject: 'Café by the river' });
    for (const index of Array.from({ length: 220 }, (_, at) => at)) {
      gmail.deliver({ subject: `Message ${index}` });
    }
    await renderConnected(savedOnly(gmail.native));
    await screen.findByRole('button', { name: /Message 219/u });
    const field = screen.getByLabelText('Search senders and subjects');
    await fireEvent(field, 'focus');
    await fireEvent.changeText(field, 'cafe river');
    // Older than the 200 listed messages, it is found in the history this device downloaded.
    await expect(
      screen.findByRole(
        'button',
        { name: /Café by the river/u },
        { timeout: 3000 },
      ),
    ).resolves.toBeVisible();
  });

  it.each([
    { scope: 'folder', view: { mailbox: 'home-mailbox', folder: 'Filed' } },
    { scope: 'unified Archive', view: { unified: 'ARCHIVE' } },
  ] as const)(
    'keeps IMAP matches in $scope search-only until the ordinary list scrolls',
    async ({ view }) => {
      expect.hasAssertions();
      const imap = createSyntheticImap();
      imap.addFolder('Filed', ['archive']);
      // Outside the recent UID window, but dated to sort first if it leaks into the list.
      imap.deliver('Filed', {
        subject: 'Café by the river',
        received: Date.UTC(2021, 0, 1),
      });
      for (const index of Array.from({ length: 220 }, (_, at) => at)) {
        imap.deliver('Filed', { subject: `Filed ${index}` });
      }
      const inbox = createImapInbox(imap.native);
      try {
        await inbox.load();
        await inbox.openFolder('Filed');
        await waitFor(() => {
          expect(inbox.getSnapshot()).toMatchObject({
            history: { complete: true },
          });
        });
        await render(
          <InboxProvider mailboxes={singleMailbox(inbox, 'home-mailbox')}>
            <Inbox
              onSelect={() => undefined}
              selected={undefined}
              view={view}
            />
          </InboxProvider>,
        );
        await screen.findByRole('button', { name: /Filed 219/u });
        const field = screen.getByLabelText('Search senders and subjects');
        await fireEvent(field, 'focus');
        // Only saved search folds accents and matches these nonadjacent words.
        await fireEvent.changeText(field, 'cafe river');
        await screen.findByRole('button', { name: /Café by the river/u });
        expect(inbox.folder('Filed')).toHaveProperty('searchOnly.length', 21);
        await fireEvent(screen.getByLabelText('Inbox messages'), 'endReached');

        await fireEvent.changeText(field, '');
        await waitFor(() => {
          expect(inbox.folder('Filed')).not.toHaveProperty('searchOnly');
        });
        expect(inbox.folder('Filed')).toHaveProperty('messages.length', 200);
        await fireEvent.press(
          screen.getByRole('button', { name: 'Close Search' }),
        );
        expect(
          screen.getByRole('button', { name: /Filed 219/u }),
        ).toBeVisible();
        expect(
          screen.queryByRole('button', { name: /Café by the river/u }),
        ).toBeNull();
        await fireEvent(screen.getByLabelText('Inbox messages'), 'endReached');
        await expect(
          screen.findByRole('button', { name: /Café by the river/u }),
        ).resolves.toBeVisible();
      } finally {
        await cleanup();
        inbox.forget();
      }
    },
  );

  it('leaves out of a search the mail it leaves out, which the list shows (#3958)', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail({ address: 'alex@example.invalid' });
    const left = gmail.deliver({ subject: 'Café by the river' });
    gmail.deliver({ subject: 'Café on the hill' });
    const store = createInboxStore(savedOnly(gmail.native));
    const inbox = searchLeaving(store, left);
    try {
      await inbox.load();
      await render(
        <InboxProvider mailboxes={singleMailbox(inbox, 'work-mailbox')}>
          <Inbox
            selected={undefined}
            onSelect={() => undefined}
          />
        </InboxProvider>,
      );
      await screen.findByRole('button', { name: /Café by the river/u });
      const field = screen.getByLabelText('Search senders and subjects');
      await fireEvent(field, 'focus');
      await fireEvent.changeText(field, 'cafe');
      await expect(
        screen.findByRole('button', { name: /Café on the hill/u }),
      ).resolves.toBeVisible();
      expect(
        screen.queryByRole('button', { name: /Café by the river/u }),
      ).toBeNull();
    } finally {
      await cleanup();
      store.forget();
    }
  });

  it('never shows a delayed online answer for a query the person has since replaced', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail({ address: 'alex@example.invalid' });
    gmail.deliver({ subject: 'Saved Inbox message' });
    gmail.archive(gmail.deliver({ subject: 'Studio archive' }));
    gmail.archive(gmail.deliver({ subject: 'Studio budget' }));
    await renderConnected(gmail.native);
    await screen.findByRole('button', { name: /Saved Inbox message/u });
    const field = screen.getByLabelText('Search senders and subjects');
    await fireEvent(field, 'focus');
    const request = gmail.native.gmailRequest;
    let release: () => void = () => undefined;
    // oxlint-disable-next-line promise/avoid-new -- Hold Gmail's answer until the query has changed.
    const held = new Promise<void>((resolve) => {
      release = resolve;
    });
    // Every answer, so the late search has fully arrived before the list is checked.
    const answers: Array<Promise<unknown>> = [];
    gmail.native.gmailRequest = async (...args) => {
      const answer = (async () => {
        await held;
        return request(...args);
      })();
      answers.push(answer);
      return answer;
    };
    await fireEvent.changeText(field, 'Studio archive');
    expect(screen.getByText('Searching alex@example.invalid…')).toBeVisible();
    // Once typing pauses, the search for the first query is held while the next one is typed.
    await waitFor(() => {
      expect(answers).not.toHaveLength(0);
    });
    await fireEvent.changeText(field, 'Studio budget');
    await act(async () => {
      release();
      // Later requests join the list while earlier ones settle.
      for (const answer of answers) {
        await answer;
      }
    });
    // The late answer belongs to the replaced query; the current one gets its own.
    await expect(
      screen.findByRole('button', { name: /\. Studio budget/u }),
    ).resolves.toBeVisible();
    expect(
      screen.queryByRole('button', { name: /\. Studio archive/u }),
    ).toBeNull();
  });

  /* oxlint-disable vitest/max-expects -- One journey proves the synchronized list and its recovery states. */
  it('shows synchronized metadata and recovers from lost Gmail permission and connectivity', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail({ address: 'alex@example.invalid' });
    gmail.deliver({
      from: 'Oliver Park <oliver@example.invalid>',
      subject: 'Saturday, by the river?',
      snippet: 'Coffee first, then the long way home?',
    });
    const connected = await renderConnected(gmail.native);
    const store = connected.store();
    await fireEvent.press(
      await screen.findByRole('button', {
        name: 'Unread. Oliver Park. Saturday, by the river?. Attachment',
      }),
    );
    expect(screen.getByText(/^alex@example\.invalid ·/u)).toBeVisible();
    expect(screen.getByText('oliver@example.invalid')).toBeVisible();
    // The detail downloads the body; the row keeps Gmail's snippet.
    await expect(screen.findByText('Synthetic body.')).resolves.toBeVisible();
    expect(
      screen.getAllByText('Coffee first, then the long way home?'),
    ).toHaveLength(2);

    gmail.fail({ status: 401 });
    gmail.deliver({ subject: 'Arrives after permission returns' });
    await act(store.load);
    // The notice arrives while the list is shown and retains its live-region semantics.
    expect(
      screen.getByText('Gmail needs your permission again to show new mail.'),
    ).toBeVisible();
    expect(
      screen.getByText('Gmail needs your permission again to show new mail.'),
    ).toHaveProp('accessibilityLiveRegion', 'polite');
    expect(screen.queryByText(/Arrives after permission/u)).toBeNull();
    await act(async () => {
      await fireEvent.press(
        screen.getByRole('button', { name: 'Allow Gmail Access' }),
      );
    });
    expect(connected.authorized).toContain(alex);
    await expect(
      screen.findByText('Arrives after permission returns'),
    ).resolves.toBeVisible();

    // Automatic synchronization shows its progress only after a second.
    const request = gmail.native.gmailRequest;
    let release: () => void = () => undefined;
    // oxlint-disable-next-line promise/avoid-new -- Hold Gmail until the capsule has been checked.
    const held = new Promise<void>((resolve) => {
      release = resolve;
    });
    gmail.native.gmailRequest = async (...args) => {
      await held;
      return request(...args);
    };
    let synchronized = Promise.resolve();
    await act(async () => {
      synchronized = store.load();
      await Promise.resolve();
    });
    expect(screen.queryByRole('button', { name: /^Updating/u })).toBeNull();
    // The capsule mounts transparent and fades in once its motion starts.
    await waitFor(
      () => {
        expect(
          screen.getByRole('button', { name: 'Updating 1 account' }),
        ).toBeVisible();
      },
      { timeout: 3000 },
    );
    gmail.native.gmailRequest = request;
    await act(async () => {
      release();
      await synchronized;
    });

    // A failure replaces the progress with Try Again, above the saved mail.
    gmail.fail({ code: 'unavailable' });
    await act(store.load);
    expect(
      screen.getByRole('button', { name: '1 account needs attention' }),
    ).toBeVisible();
    expect(screen.queryByRole('button', { name: /^Updating/u })).toBeNull();
    expect(
      screen.getByRole('header', { name: 'Saturday, by the river?' }),
    ).toBeVisible();
    await act(async () => {
      await fireEvent.press(screen.getByRole('button', { name: 'Try Again' }));
    });
    expect(
      screen.queryByRole('button', { name: '1 account needs attention' }),
    ).toBeNull();
  });

  it('lists each connection’s sync status from the capsule, where it is authorized or tried again on its own', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail({ address: 'alex@example.invalid' });
    gmail.deliver({ subject: 'Saturday, by the river?' });
    const connected = await renderConnected(gmail.native);
    const store = connected.store();
    await screen.findByRole('button', { name: /Saturday, by the river\?/u });
    const openDetails = async () => {
      await fireEvent.press(
        screen.getByRole('button', { name: '1 account needs attention' }),
      );
      return within(screen.getByTestId('sync-status-details'));
    };

    // On iPhone the details are a sheet with Done, naming the connection and why it failed.
    gmail.fail({ status: 401 });
    await act(store.load);
    let details = await openDetails();
    expect(screen.getByTestId('bottom-sheet')).toBeVisible();
    expect(details.getByRole('header', { name: 'Sync Status' })).toBeVisible();
    expect(details.getByText('Gmail · alex@example.invalid')).toBeVisible();
    expect(
      details.getByText('Gmail needs your permission again to show new mail.'),
    ).toBeVisible();
    expect(details.getByText(/Pull down to refresh$/u)).toBeVisible();
    await fireEvent.press(details.getByRole('button', { name: 'Done' }));
    await waitFor(() => {
      expect(screen.queryByTestId('sync-status-details')).toBeNull();
    });
    details = await openDetails();
    // A refused connection offers the Inbox's authorization, which closes the sheet first.
    await act(async () => {
      await fireEvent.press(
        details.getByRole('button', {
          name: 'Allow Gmail Access for alex@example.invalid',
        }),
      );
    });
    expect(connected.authorized).toContain(alex);
    await waitFor(() => {
      expect(screen.queryByTestId('sync-status-details')).toBeNull();
    });

    // A connection that could not be reached is tried again on its own.
    gmail.fail({ code: 'unavailable' });
    await act(store.load);
    details = await openDetails();
    expect(
      details.getByText(
        'Gmail could not be reached. Showing mail saved on this device.',
      ),
    ).toBeVisible();
    gmail.deliver({ subject: 'Arrives after Try Again' });
    await act(async () => {
      await fireEvent.press(
        details.getByRole('button', {
          name: 'Try Again for Gmail · alex@example.invalid',
        }),
      );
    });
    await expect(
      screen.findByText('Arrives after Try Again'),
    ).resolves.toBeVisible();
    // The details close with the capsule.
    await waitFor(() => {
      expect(screen.queryByTestId('sync-status-details')).toBeNull();
    });
    expect(
      screen.queryByRole('button', { name: '1 account needs attention' }),
    ).toBeNull();
  });

  it('pauses a Gmail connection at its usage limit until Gmail’s time, then offers one attempt without a time', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail({ address: 'alex@example.invalid' });
    gmail.deliver({ subject: 'Saturday, by the river?' });
    const connected = await renderConnected(gmail.native);
    const store = connected.store();
    await screen.findByRole('button', { name: /Saturday, by the river\?/u });

    // Gmail named a time two hours ahead: the capsule says so, and saved mail stays shown.
    const until = new Date(Date.now() + 2 * 3_600_000).toISOString();
    gmail.fail({
      status: 429,
      body: JSON.stringify({
        error: {
          errors: [{ reason: 'rateLimitExceeded' }],
          message: `Rate limit exceeded. Retry after ${until}`,
        },
      }),
    });
    await act(store.load);
    const capsule = await screen.findByRole('button', {
      name: /^Gmail paused, until \d{1,2}:\d{2}/u,
    });
    expect(
      screen.queryByRole('button', { name: '1 account needs attention' }),
    ).toBeNull();
    // Paused is not offline: the heading keeps its unread count.
    expect(screen.queryByText('Offline')).toBeNull();
    expect(
      screen.getByRole('button', { name: /Saturday, by the river\?/u }),
    ).toBeVisible();
    await fireEvent.press(capsule);
    let details = within(screen.getByTestId('sync-status-details'));
    expect(
      details.getByText(
        /^Gmail is limiting requests from this account and asked Unwired to wait until \d{1,2}:\d{2}/u,
      ),
    ).toBeVisible();
    // Try Again stays unavailable until then, and Gmail is not asked.
    const tryAgain = details.getByRole('button', {
      name: 'Try Again for Gmail · alex@example.invalid',
    });
    expect(tryAgain).toBeDisabled();
    expect(details.getByText(/^Available at \d{1,2}:\d{2}/u)).toBeVisible();
    expect(
      details.getByText(
        'Mail already on this iPhone stays readable. Sending has its own status in Outbox.',
      ),
    ).toBeVisible();
    const reached = gmail.requests.length;
    await act(async () => {
      await fireEvent.press(tryAgain);
    });
    expect(gmail.requests).toHaveLength(reached);
    await fireEvent.press(details.getByRole('button', { name: 'Done' }));
    await waitFor(() => {
      expect(screen.queryByTestId('sync-status-details')).toBeNull();
    });

    // Closing the Inbox ends the pause; a limit without a time leaves Try Again as one attempt.
    store.forget();
    await act(store.load);
    gmail.fail({ status: 429 });
    await act(store.load);
    await fireEvent.press(
      await screen.findByRole('button', { name: 'Gmail paused' }),
    );
    details = within(screen.getByTestId('sync-status-details'));
    expect(
      details.getByText(
        'Limited by Gmail, 1st time today. Gmail didn’t say for how long; trying again automatically, waiting longer each time.',
      ),
    ).toBeVisible();
    expect(details.queryByText(/^Available at/u)).toBeNull();
    gmail.deliver({ subject: 'Arrives after Try Again' });
    await act(async () => {
      await fireEvent.press(
        details.getByRole('button', {
          name: 'Try Again for Gmail · alex@example.invalid',
        }),
      );
    });
    await expect(
      screen.findByText('Arrives after Try Again'),
    ).resolves.toBeVisible();
    await waitFor(() => {
      expect(
        screen.queryByRole('button', { name: /^Gmail paused/u }),
      ).toBeNull();
    });
  });

  it('shows the paused capsule in place of Filter in iPhone’s system toolbar, which opens the details', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail({ address: 'alex@example.invalid' });
    gmail.deliver({ subject: 'Saturday, by the river?' });
    const connected = await renderConnected(gmail.native, 'gmail', {
      toolbar: true,
    });
    await screen.findByRole('button', { name: /Saturday, by the river\?/u });
    const until = new Date(Date.now() + 2 * 3_600_000).toISOString();
    gmail.fail({
      status: 429,
      body: JSON.stringify({
        error: { message: `Rate limit exceeded. Retry after ${until}` },
      }),
    });
    await act(connected.store().load);
    const [toolbar] = screen.container.queryAll(
      ({ type }) => type === 'UnwiredSearchToolbar',
    );
    ok(toolbar);
    await waitFor(() => {
      expect(toolbar.props).toMatchObject({
        pausedCaption: 'Gmail paused',
        pausedDetail: expect.stringMatching(/^until \d{1,2}:\d{2}/u),
      });
    });
    // The floating capsule gives way to the toolbar's.
    expect(screen.queryByRole('button', { name: /^Gmail paused/u })).toBeNull();
    await fireEvent(toolbar, 'pausedOpen');
    expect(
      within(screen.getByTestId('sync-status-details')).getByText(
        'Gmail · alex@example.invalid',
      ),
    ).toBeVisible();

    // Synchronized again, the details close with the pause, and Filter returns without the capsule.
    const store = connected.store();
    store.forget();
    await act(store.load);
    await waitFor(() => {
      expect(screen.queryByTestId('sync-status-details')).toBeNull();
    });
    expect(toolbar.props).toMatchObject({ pausedCaption: undefined });
    expect(screen.queryByRole('button', { name: /^Gmail paused/u })).toBeNull();

    // The next pause waits for a tap before opening them.
    gmail.fail({ status: 429 });
    await act(store.load);
    await waitFor(() => {
      expect(toolbar.props).toMatchObject({ pausedCaption: 'Gmail paused' });
    });
    expect(screen.queryByTestId('sync-status-details')).toBeNull();
    // Closing the Inbox ends the pause and its wait.
    store.forget();
  });

  it('selects messages from iPhone’s Inbox More menu and archives them with one toast and one Undo', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail({ address: 'alex@example.invalid' });
    const lunch = gmail.deliver({ subject: 'Lunch on Friday' });
    const lisbon = gmail.deliver({ subject: 'Tickets for Lisbon' });
    gmail.deliver({ subject: 'Saturday, by the river?', unread: false });
    await renderConnected(gmail.native, 'gmail', { toolbar: true });
    await screen.findByRole('button', { name: /Lunch on Friday/u });
    // The Inbox's kept bar, which names its Back.
    const chrome = screen.container
      .queryAll(({ type }) => type === 'UnwiredNavigationChrome')
      .find(({ props }) => props.backLabel !== undefined);
    const [toolbar] = screen.container.queryAll(
      ({ type }) => type === 'UnwiredSearchToolbar',
    );
    ok(chrome);
    ok(toolbar);
    expect(chrome.props.menuSections).toMatchObject([
      { items: [{ title: 'Select Messages' }] },
    ]);
    await act(async () => {
      await fireEvent(chrome, 'menuSelect', { nativeEvent: { id: 'select' } });
    });

    // Select All and Done take Back and More; the toolbar offers nothing until a message is chosen.
    expect(chrome.props).toMatchObject({
      selectAllLabel: 'Select All',
      doneLabel: 'Done',
    });
    expect(screen.getByText('0 Selected')).toBeVisible();
    expect(toolbar.props.selectionItems).toStrictEqual([
      expect.objectContaining({ label: 'Mark as Read', enabled: false }),
      expect.objectContaining({ label: 'Archive', enabled: false }),
      expect.objectContaining({ label: 'Delete', enabled: false }),
    ]);

    // A tap selects a row instead of opening it.
    for (const subject of [/Lunch on Friday/u, /Tickets for Lisbon/u]) {
      await fireEvent.press(screen.getByRole('button', { name: subject }));
    }
    expect(screen.getByText('2 Selected')).toBeVisible();
    expect(
      screen.getByRole('button', { name: /Lunch on Friday/u }),
    ).toBeSelected();
    expect(screen.getByText('No Thread Selected')).toBeVisible();
    expect(
      toolbar.props.selectionItems.map(
        ({ enabled }: { enabled: boolean }) => enabled,
      ),
    ).toStrictEqual([true, true, true]);

    // iPhone's selection offers no Pin, so a hardware keyboard's Shift-L does nothing; its E
    // presses Archive, which asks Gmail once, ends selecting, and one toast reports both with one
    // Undo.
    const organizeKey = async (kind: 'archive' | 'pin') => {
      await act(async () => {
        await screen
          .getByTestId('selection-organize-keys')
          .props.onOrganize({ nativeEvent: { kind } });
      });
    };
    await organizeKey('pin');
    expect(screen.getByText('2 Selected')).toBeVisible();
    await organizeKey('archive');
    expect(chrome.props.doneLabel).toBeUndefined();
    await waitFor(() => {
      expect(gmail.labelsOf(lunch)).not.toContain('INBOX');
    });
    expect(gmail.labelsOf(lisbon)).not.toContain('INBOX');
    const notice = within(screen.getByTestId('list-notice'));
    expect(notice.getByText('Archived 2 Messages')).toBeVisible();
    expect(notice.getAllByRole('button', { name: 'Undo' })).toHaveLength(1);
    await act(async () => {
      await fireEvent.press(notice.getByRole('button', { name: 'Undo' }));
    });
    await waitFor(() => {
      expect(gmail.labelsOf(lunch)).toContain('INBOX');
    });
    expect(gmail.labelsOf(lisbon)).toContain('INBOX');
    // The returned row mounts a fresh view once its motion settles, so a row found earlier may
    // already be gone.
    await waitFor(() => {
      expect(
        screen.getByRole('button', { name: /Tickets for Lisbon/u }),
      ).toBeOnTheScreen();
    });
  });

  it('selects every message with a hardware keyboard’s Command-A and ends selecting with its Escape, only while selecting and uncovered', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail({ address: 'alex@example.invalid' });
    gmail.deliver({ subject: 'Lunch on Friday' });
    gmail.deliver({ subject: 'Tickets for Lisbon' });
    gmail.deliver({ subject: 'Saturday, by the river?', unread: false });
    await renderConnected(gmail.native, 'gmail', { toolbar: true });
    await screen.findByRole('button', { name: /Lunch on Friday/u });
    const chrome = screen.container
      .queryAll(({ type }) => type === 'UnwiredNavigationChrome')
      .find(({ props }) => props.backLabel !== undefined);
    ok(chrome);
    const keys = () =>
      screen.getByTestId('selection-keys', { includeHiddenElements: true });
    const key = async (name: 'selectAll' | 'done') => {
      await act(async () => {
        await keys().props.onSelectionKey({ nativeEvent: { key: name } });
      });
    };
    // Outside selecting the window leaves both keys to a field, popover or sheet.
    expect(keys().props).toMatchObject({ selectionKeys: false });
    await act(async () => {
      await fireEvent(chrome, 'menuSelect', { nativeEvent: { id: 'select' } });
    });
    expect(keys().props).toMatchObject({ selectionKeys: true });
    await fireEvent.press(
      screen.getByRole('button', { name: /Tickets for Lisbon/u }),
    );
    expect(screen.getByText('1 Selected')).toBeVisible();
    // Command-A selects every message, and again never deselects them, unlike Deselect All.
    await key('selectAll');
    expect(screen.getByText('3 Selected')).toBeVisible();
    expect(chrome.props.selectAllLabel).toBe('Deselect All');
    await key('selectAll');
    expect(screen.getByText('3 Selected')).toBeVisible();
    // The open Command Palette keeps both keys.
    await openPalette(screen.getByRole('header', { name: '3 Selected' }));
    expect(screen.getByTestId('command-palette')).toBeVisible();
    expect(keys().props).toMatchObject({ selectionKeys: false });
    await act(async () => {
      await fireEvent.press(
        openedPalette().getByRole('button', { name: 'Close commands' }),
      );
    });
    expect(screen.queryByTestId('command-palette')).toBeNull();
    // Escape ends selecting, as Done does.
    await key('done');
    expect(chrome.props.doneLabel).toBeUndefined();
    expect(screen.queryByText('3 Selected')).toBeNull();
    expect(keys().props).toMatchObject({ selectionKeys: false });
  });

  it('extends the selection down and up with a hardware keyboard’s Shift-Down and Shift-Up, from the row last tapped or extended to, and scrolls to it', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail({ address: 'alex@example.invalid' });
    gmail.deliver({ subject: 'Lunch on Friday' });
    gmail.deliver({ subject: 'Tickets for Lisbon' });
    gmail.deliver({ subject: 'Saturday, by the river?', unread: false });
    await renderConnected(gmail.native, 'gmail', { toolbar: true });
    await screen.findByRole('button', { name: /Lunch on Friday/u });
    const chrome = screen.container
      .queryAll(({ type }) => type === 'UnwiredNavigationChrome')
      .find(({ props }) => props.backLabel !== undefined);
    ok(chrome);
    const key = async (name: 'extendDown' | 'extendUp' | 'done') => {
      await act(async () => {
        await screen
          .getByTestId('selection-keys', { includeHiddenElements: true })
          .props.onSelectionKey({ nativeEvent: { key: name } });
      });
    };
    const startSelecting = async () => {
      await act(async () => {
        await fireEvent(chrome, 'menuSelect', {
          nativeEvent: { id: 'select' },
        });
      });
    };
    // The subject of the row each scroll targets, read from the list as it stood then.
    const scrolled: unknown[] = [];
    const scroll = jest
      .spyOn(SectionList.prototype, 'scrollToLocation')
      .mockImplementation(function (
        this: SectionList,
        { sectionIndex, itemIndex },
      ) {
        scrolled.push(
          this.props.sections[sectionIndex]?.data[itemIndex - 1]?.message
            ?.subject,
        );
      });
    try {
      // With no row tapped, Shift-Down selects the first message row.
      await startSelecting();
      await key('extendDown');
      expect(screen.getByText('1 Selected')).toBeVisible();
      expect(
        screen.getByRole('button', { name: /Saturday, by the river\?/u }),
      ).toBeSelected();
      await key('done');

      // From a tapped row Shift-Down selects the row below; at the list's end it changes nothing.
      await startSelecting();
      await fireEvent.press(
        screen.getByRole('button', { name: /Tickets for Lisbon/u }),
      );
      await key('extendDown');
      await key('extendDown');
      expect(screen.getByText('2 Selected')).toBeVisible();
      expect(
        screen.getByRole('button', { name: /Lunch on Friday/u }),
      ).toBeSelected();
      // Shift-Up passes back over a selected row, which stays selected, to the one above it.
      await key('extendUp');
      await key('extendUp');
      expect(screen.getByText('3 Selected')).toBeVisible();
      await key('extendUp');
      expect(screen.getByText('3 Selected')).toBeVisible();
      await key('done');

      // With no row tapped, Shift-Up selects the last message row.
      await startSelecting();
      await key('extendUp');
      expect(screen.getByText('1 Selected')).toBeVisible();
      expect(
        screen.getByRole('button', { name: /Lunch on Friday/u }),
      ).toBeSelected();
      // Command-A keeps that last row, so Shift-Down at the list's end still changes nothing.
      await act(async () => {
        await screen
          .getByTestId('selection-keys', { includeHiddenElements: true })
          .props.onSelectionKey({ nativeEvent: { key: 'selectAll' } });
      });
      await key('extendDown');
      expect(screen.getByText('3 Selected')).toBeVisible();
      expect(scrolled).toStrictEqual([
        'Saturday, by the river?',
        'Lunch on Friday',
        'Tickets for Lisbon',
        'Saturday, by the river?',
        'Lunch on Friday',
      ]);
      await key('done');

      // A row not measured yet is tried again while its extension lasts; a tap or Escape stops that.
      const fail = () =>
        act(() => {
          scrolled.length = 0;
          screen.container
            .queryAll(
              ({ props }) => props.onScrollToIndexFailed !== undefined,
            )[0]
            ?.props.onScrollToIndexFailed({
              averageItemLength: 80,
              highestMeasuredFrameIndex: 0,
              index: 3,
            });
        });
      const retried = async () => {
        await act(() => jest.advanceTimersByTimeAsync(150));
        return scrolled;
      };
      await startSelecting();
      await key('extendUp');
      jest.useFakeTimers();
      await fail();
      await expect(retried()).resolves.toStrictEqual(['Lunch on Friday']);
      await fail();
      await fireEvent.press(
        screen.getByRole('button', { name: /Tickets for Lisbon/u }),
      );
      await expect(retried()).resolves.toStrictEqual([]);
      await key('extendDown');
      await fail();
      await key('done');
      await expect(retried()).resolves.toStrictEqual([]);
    } finally {
      jest.useRealTimers();
      scroll.mockRestore();
    }
  });

  it('opens the next and previous message beside iPad’s reader with a hardware keyboard’s J and K', async () => {
    expect.hasAssertions();
    const platform = jest.replaceProperty(
      jest.requireActual<{ ipad: typeof ipad }>('../src/inbox-styles.ts'),
      'ipad',
      true,
    );
    // iPad's Settings covers the Inbox, which stays mounted beneath it.
    const columns = jest.replaceProperty(
      jest.requireActual<{ settingsColumns: boolean }>('../src/settings.tsx'),
      'settingsColumns',
      true,
    );
    try {
      const gmail = createSyntheticGmail({ address: 'alex@example.invalid' });
      for (const subject of ['Lunch on Friday', 'Tickets for Lisbon']) {
        gmail.deliver({ subject });
      }
      gmail.deliver({ subject: 'Saturday, by the river?', unread: false });
      await renderConnected(gmail.native, 'gmail', {
        windowBar: createWindowBar(),
      });
      await screen.findByRole('button', { name: /Lunch on Friday/u });
      // The native view taking J and K, which the Inbox shows only while they work.
      const press = async (next: boolean) => {
        const keys = screen.getByTestId('message-keys');
        await act(() => {
          keys.props.onMessage({ nativeEvent: { next } });
        });
      };
      const opened = () =>
        within(screen.getByTestId('inbox-surface'))
          .queryAllByRole('button', { selected: true })
          .map(({ props }) => props.accessibilityLabel);

      // K with nothing open does nothing; J opens the first message, then the one below it.
      await press(false);
      expect(opened()).toStrictEqual([]);
      await press(true);
      await expect(
        screen.findByRole('header', { name: 'Saturday, by the river?' }),
      ).resolves.toBeVisible();
      await press(true);
      await expect(
        screen.findByRole('header', { name: 'Tickets for Lisbon' }),
      ).resolves.toBeVisible();
      expect(opened()).toStrictEqual([
        expect.stringContaining('Tickets for Lisbon'),
      ]);

      // At the list's end J changes nothing; K opens the message above.
      await press(true);
      await press(true);
      await expect(
        screen.findByRole('header', { name: 'Lunch on Friday' }),
      ).resolves.toBeVisible();
      await press(false);
      await expect(
        screen.findByRole('header', { name: 'Tickets for Lisbon' }),
      ).resolves.toBeVisible();

      // While Settings, the Command Palette or selecting is open, the keys are not offered.
      await fireEvent.press(screen.getByRole('button', { name: 'Account' }));
      await expect(
        screen.findByRole('button', { name: 'Open Inbox' }),
      ).resolves.toBeVisible();
      expect(
        screen.queryByTestId('message-keys', { includeHiddenElements: true }),
      ).toBeNull();
      await fireEvent.press(screen.getByRole('button', { name: 'Open Inbox' }));
      await expect(
        screen.findByTestId('message-keys'),
      ).resolves.toBeOnTheScreen();
      await openPalette(
        screen.getByRole('header', { name: 'Tickets for Lisbon' }),
      );
      expect(screen.queryByTestId('message-keys')).toBeNull();
      await fireEvent.press(
        screen.getByRole('button', { name: 'Close commands' }),
      );
      await expect(
        screen.findByTestId('message-keys'),
      ).resolves.toBeOnTheScreen();
      await fireEvent.press(screen.getByRole('button', { name: 'Select' }));
      expect(screen.queryByTestId('message-keys')).toBeNull();
    } finally {
      columns.restore();
      platform.restore();
    }
  });

  it('opens the previous and next message from iPhone’s reader, each disabled at the list’s end', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail({ address: 'alex@example.invalid' });
    for (const subject of ['Lunch on Friday', 'Tickets for Lisbon']) {
      gmail.deliver({ subject });
    }
    await renderConnected(gmail.native, 'gmail', {
      toolbar: true,
      readerSteps: createReaderSteps(),
    });
    await fireEvent.press(
      await screen.findByRole('button', { name: /Tickets for Lisbon/u }),
    );
    await expect(
      screen.findByRole('header', { name: 'Tickets for Lisbon' }),
    ).resolves.toBeVisible();
    // The reader's kept bar, which names Previous and Next.
    const steps = () => {
      const chrome = screen.container
        .queryAll(({ type }) => type === 'UnwiredNavigationChrome')
        .find(({ props }) => props.nextLabel !== undefined);
      ok(chrome);
      return chrome;
    };
    expect(steps().props).toMatchObject({
      previousLabel: 'Previous Message',
      nextLabel: 'Next Message',
      previousEnabled: false,
      nextEnabled: true,
    });

    await act(async () => {
      await fireEvent(steps(), 'step', { nativeEvent: { next: true } });
    });
    await expect(
      screen.findByRole('header', { name: 'Lunch on Friday' }),
    ).resolves.toBeVisible();
    await waitFor(() => {
      expect(steps().props).toMatchObject({
        previousEnabled: true,
        nextEnabled: false,
      });
    });
    await act(async () => {
      await fireEvent(steps(), 'step', { nativeEvent: { next: false } });
    });
    await expect(
      screen.findByRole('header', { name: 'Tickets for Lisbon' }),
    ).resolves.toBeVisible();
  });

  it('opens the next and previous search result beside iPad’s reader with Down and Up Arrow in the search field', async () => {
    expect.hasAssertions();
    const platform = jest.replaceProperty(
      jest.requireActual<{ ipad: typeof ipad }>('../src/inbox-styles.ts'),
      'ipad',
      true,
    );
    try {
      const gmail = createSyntheticGmail({ address: 'alex@example.invalid' });
      for (const subject of [
        'Tickets for Lisbon',
        'Lunch on Friday',
        'Lisbon hotel',
      ]) {
        gmail.deliver({ subject });
      }
      await renderConnected(gmail.native, 'gmail', {
        windowBar: createWindowBar(),
      });
      await screen.findByRole('button', { name: /Lunch on Friday/u });
      const field = screen.getByLabelText('Search senders and subjects');
      await fireEvent(field, 'focus');
      await fireEvent.changeText(field, 'Lisbon');
      // The saved results, then Gmail's own below them once typing pauses.
      await waitFor(() => {
        expect(screen.getAllByRole('button', { name: /Lisbon/u })).toHaveLength(
          4,
        );
      });
      // The native view around the field taking its Down and Up Arrow.
      const keys = () =>
        screen.getByTestId('search-keys', { includeHiddenElements: true });
      const press = async (key: 'ArrowDown' | 'ArrowUp') => {
        await act(() => {
          keys().props.onArrow({ nativeEvent: { key } });
        });
      };
      const opened = () =>
        within(screen.getByTestId('inbox-surface'))
          .queryAllByRole('button', { selected: true })
          .map(({ props }) => props.accessibilityLabel);
      expect(keys()).toHaveProp('enabled', true);
      // Opening a result keeps the field focused, so the next arrow reaches it.
      const dismiss = jest.spyOn(Keyboard, 'dismiss');

      // Up with nothing open does nothing; Down opens the first result, then the one below it,
      // passing over the Inbox rows search does not list, and Up opens the one above again.
      await press('ArrowUp');
      expect(opened()).toStrictEqual([]);
      await press('ArrowDown');
      await expect(
        screen.findByRole('header', { name: 'Lisbon hotel' }),
      ).resolves.toBeVisible();
      await press('ArrowDown');
      await expect(
        screen.findByRole('header', { name: 'Tickets for Lisbon' }),
      ).resolves.toBeVisible();
      // Gmail's own result for the open message is selected with it.
      expect(opened()).toStrictEqual([
        expect.stringContaining('Tickets for Lisbon'),
        expect.stringContaining('Tickets for Lisbon'),
      ]);
      await press('ArrowUp');
      await expect(
        screen.findByRole('header', { name: 'Lisbon hotel' }),
      ).resolves.toBeVisible();
      expect(dismiss).not.toHaveBeenCalled();
      dismiss.mockRestore();
      // Search stays open with its results, so typing continues.
      expect(screen.getAllByRole('button', { name: /Lisbon/u })).toHaveLength(
        4,
      );
      expect(
        screen.queryByRole('button', { name: /Lunch on Friday/u }),
      ).toBeNull();

      // While the Command Palette is open, the arrows edit the field again.
      await openPalette(screen.getByRole('header', { name: 'Lisbon hotel' }));
      expect(keys()).toHaveProp('enabled', false);
    } finally {
      platform.restore();
    }
  });

  it('selects messages beside iPad’s reader with Select and archives them from the selection pane with one toast and one Undo', async () => {
    expect.hasAssertions();
    const platform = jest.replaceProperty(
      jest.requireActual<{ ipad: typeof ipad }>('../src/inbox-styles.ts'),
      'ipad',
      true,
    );
    try {
      const gmail = createSyntheticGmail({ address: 'alex@example.invalid' });
      const lunch = gmail.deliver({
        subject: 'Lunch on Friday',
        from: 'Ana Kovač <ana@example.invalid>',
      });
      const lisbon = gmail.deliver({
        subject: 'Tickets for Lisbon',
        from: 'Jonas Weber <jonas@example.invalid>',
      });
      gmail.deliver({ subject: 'Saturday, by the river?', unread: false });
      await renderConnected(gmail.native, 'gmail', {
        windowBar: createWindowBar(),
      });
      await fireEvent.press(
        await screen.findByRole('button', { name: /Lunch on Friday/u }),
      );
      await expect(
        screen.findByRole('header', { name: 'Lunch on Friday' }),
      ).resolves.toBeVisible();

      // Select closes the reader, whose place the selection pane takes.
      await fireEvent.press(screen.getByRole('button', { name: 'Select' }));
      expect(
        screen.queryByRole('header', { name: 'Lunch on Friday' }),
      ).toBeNull();
      expect(screen.getByRole('button', { name: 'Done' })).toBeVisible();
      expect(screen.getByRole('button', { name: 'Select All' })).toBeVisible();
      expect(screen.getByText('0 of 3 selected')).toBeVisible();
      const pane = within(screen.getByTestId('selection-pane'));
      expect(pane.getByText('0 Messages Selected')).toBeVisible();
      expect(pane.getByText('Tap a row to add or remove it')).toBeVisible();
      for (const name of ['Mark as Read', 'Archive', 'Delete']) {
        expect(pane.getByRole('button', { name })).toBeDisabled();
      }

      // A tap selects a row instead of opening it; Select All then deselects every row.
      for (const subject of [/Lunch on Friday/u, /Tickets for Lisbon/u]) {
        await fireEvent.press(screen.getByRole('button', { name: subject }));
      }
      expect(
        screen.getByRole('button', { name: /Lunch on Friday/u }),
      ).toBeSelected();
      expect(screen.getByText('2 of 3 selected')).toBeVisible();
      expect(pane.getByText('2 Messages Selected')).toBeVisible();
      expect(pane.getByText('Jonas Weber, Ana Kovač')).toBeVisible();
      await fireEvent.press(screen.getByRole('button', { name: 'Select All' }));
      expect(screen.getByText('3 of 3 selected')).toBeVisible();
      // A row the Unread filter hides leaves the selection and does not come back selected.
      const filter = () => screen.getByRole('togglebutton', { name: 'Filter' });
      await fireEvent.press(filter());
      // Opening Lunch on Friday read it, so Unread lists Tickets for Lisbon alone.
      expect(screen.getByText('1 of 1 selected')).toBeVisible();
      await fireEvent.press(filter());
      expect(screen.getByText('1 of 3 selected')).toBeVisible();
      await fireEvent.press(screen.getByRole('button', { name: 'Select All' }));
      await fireEvent.press(
        screen.getByRole('button', { name: 'Deselect All' }),
      );
      expect(screen.getByText('0 of 3 selected')).toBeVisible();
      for (const subject of [/Lunch on Friday/u, /Tickets for Lisbon/u]) {
        await fireEvent.press(screen.getByRole('button', { name: subject }));
      }

      // Archive asks Gmail once, ends selecting, and one toast reports both with one Undo.
      await act(async () => {
        await fireEvent.press(pane.getByRole('button', { name: 'Archive' }));
      });
      expect(screen.queryByTestId('selection-pane')).toBeNull();
      expect(screen.getByRole('button', { name: 'Select' })).toBeVisible();
      await waitFor(() => {
        expect(gmail.labelsOf(lunch)).not.toContain('INBOX');
      });
      expect(gmail.labelsOf(lisbon)).not.toContain('INBOX');
      expect(screen.getByText('Archived 2 Messages')).toBeVisible();
      expect(screen.getAllByRole('button', { name: 'Undo' })).toHaveLength(1);
      await act(async () => {
        await fireEvent.press(screen.getByRole('button', { name: 'Undo' }));
      });
      await waitFor(() => {
        expect(gmail.labelsOf(lunch)).toContain('INBOX');
      });
      expect(gmail.labelsOf(lisbon)).toContain('INBOX');
    } finally {
      platform.restore();
    }
  });

  it('deletes the messages selected beside iPad’s reader with a hardware keyboard’s Delete, and takes E and Delete only while the selection offers them', async () => {
    expect.hasAssertions();
    const platform = jest.replaceProperty(
      jest.requireActual<{ ipad: typeof ipad }>('../src/inbox-styles.ts'),
      'ipad',
      true,
    );
    try {
      const gmail = createSyntheticGmail({ address: 'alex@example.invalid' });
      const lunch = gmail.deliver({ subject: 'Lunch on Friday' });
      gmail.deliver({ subject: 'Tickets for Lisbon' });
      await renderConnected(gmail.native, 'gmail', {
        windowBar: createWindowBar(),
      });
      await screen.findByRole('button', { name: /Lunch on Friday/u });
      // The native view taking E, Delete and Shift-L, which the Inbox shows only while selecting.
      const keys = () => screen.queryByTestId('selection-organize-keys');
      const press = async (kind: 'archive' | 'trash') => {
        const view = keys();
        ok(view !== null);
        await act(async () => {
          await view.props.onOrganize({ nativeEvent: { kind } });
        });
      };
      expect(keys()).toBeNull();
      await fireEvent.press(screen.getByRole('button', { name: 'Select' }));

      // With nothing selected the selection offers neither, so the keys do nothing.
      await press('archive');
      await press('trash');
      expect(screen.getByText('0 of 2 selected')).toBeVisible();

      // The Command Palette over the Inbox takes the keys away.
      const [heading] = screen.container.queryAll(({ props }) =>
        props.accessibilityActions?.some(
          ({ name }: { name: string }) => name === 'openCommandPalette',
        ),
      );
      ok(heading);
      await openPalette(heading);
      expect(keys()).toBeNull();
      await fireEvent.press(
        openedPalette().getByRole('button', { name: 'Cancel' }),
      );

      // Delete moves the selection to Trash, as the pane's Delete does, and ends selecting.
      await fireEvent.press(
        screen.getByRole('button', { name: /Lunch on Friday/u }),
      );
      await press('trash');
      expect(keys()).toBeNull();
      await waitFor(() => {
        expect(gmail.labelsOf(lunch)).toContain('TRASH');
      });
      expect(screen.getByText('Moved 1 Message to Trash')).toBeVisible();
    } finally {
      platform.restore();
    }
  });

  it('refreshes the shown Inbox when the list is pulled down and settles the indicator after a failure', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail({ address: 'alex@example.invalid' });
    gmail.deliver({ subject: 'Saturday, by the river?' });
    await renderConnected(gmail.native);
    await screen.findByRole('button', { name: /Saturday, by the river\?/u });
    gmail.deliver({ subject: 'Arrives with the pull' });
    const request = gmail.native.gmailRequest;
    let release: () => void = () => undefined;
    // oxlint-disable-next-line promise/avoid-new -- Hold Gmail until the indicator has been checked.
    const held = new Promise<void>((resolve) => {
      release = resolve;
    });
    gmail.native.gmailRequest = async (...args) => {
      await held;
      return request(...args);
    };
    const pull = () =>
      act(async () => {
        fireEvent(screen.getByLabelText('Inbox messages'), 'refresh');
        await Promise.resolve();
      });
    const indicator = () => screen.getByLabelText('Inbox messages').props;
    await pull();
    expect(indicator()).toMatchObject({ refreshing: true });
    // A refresh the person started shows its progress at once.
    expect(
      screen.getByRole('button', { name: 'Updating 1 account' }),
    ).toBeVisible();
    expect(screen.queryByText('Arrives with the pull')).toBeNull();
    await act(async () => {
      release();
    });
    await expect(
      screen.findByText('Arrives with the pull'),
    ).resolves.toBeVisible();
    await waitFor(() => {
      expect(indicator()).toMatchObject({ refreshing: false });
    });

    // Offline, the pull ends with the cached list and the documented retry.
    gmail.fail({ code: 'unavailable' });
    await pull();
    await expect(
      screen.findByRole('button', { name: '1 account needs attention' }),
    ).resolves.toBeVisible();
    expect(screen.getByText('Arrives with the pull')).toBeVisible();
    expect(screen.getByRole('button', { name: 'Try Again' })).toBeVisible();
    await waitFor(() => {
      expect(indicator()).toMatchObject({ refreshing: false });
    });
  });

  it('clears an IMAP connection’s attention when a pull or Try Again succeeds while another folder is listed', async () => {
    expect.hasAssertions();
    const imap = createSyntheticImap();
    imap.addFolder('Archive', ['archive']);
    imap.deliver('Archive', { subject: 'Filed invoice' });
    const inbox = createImapInbox(imap.native);
    await render(
      <InboxProvider mailboxes={singleMailbox(inbox, 'home-mailbox')}>
        <Inbox
          onSelect={() => undefined}
          selected={undefined}
          view={{ mailbox: 'home-mailbox', folder: 'Archive' }}
        />
      </InboxProvider>,
    );
    try {
      // The sidebar opens a chosen folder; this test opens it directly.
      await act(inbox.load);
      await act(() => inbox.openFolder('Archive'));
      await screen.findByText('Filed invoice');
      const fail = async () => {
        imap.server.failure = 'offline';
        await act(inbox.load);
        expect(
          screen.getByRole('button', { name: '1 account needs attention' }),
        ).toBeVisible();
        imap.server.failure = undefined;
      };

      await fail();
      imap.deliver('Archive', { subject: 'Filed with the pull' });
      await act(async () => {
        fireEvent(screen.getByLabelText('Inbox messages'), 'refresh');
        await Promise.resolve();
      });
      await expect(
        screen.findByText('Filed with the pull'),
      ).resolves.toBeVisible();
      await waitFor(() => {
        expect(
          screen.queryByRole('button', { name: '1 account needs attention' }),
        ).toBeNull();
      });

      await fail();
      imap.deliver('Archive', { subject: 'Filed after Try Again' });
      await act(async () => {
        await fireEvent.press(
          screen.getByRole('button', { name: 'Try Again' }),
        );
      });
      await expect(
        screen.findByText('Filed after Try Again'),
      ).resolves.toBeVisible();
      await waitFor(() => {
        expect(
          screen.queryByRole('button', { name: '1 account needs attention' }),
        ).toBeNull();
      });
    } finally {
      await cleanup();
      inbox.forget();
    }
  });

  it('keeps the saved body of a listed folder the cache evicted when the list is pulled down', async () => {
    expect.hasAssertions();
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
        fireEvent(screen.getByLabelText('Inbox messages'), 'refresh');
        await Promise.resolve();
      });
      // The folder was already current, so wait for the refresh itself to settle.
      await waitFor(() => {
        expect(imap.server.reads.slice(readsBefore)).toStrictEqual(
          expect.arrayContaining(['examine INBOX', 'examine Folder 0']),
        );
        expect(screen.getByLabelText('Inbox messages')).toHaveProp(
          'refreshing',
          false,
        );
        expect(inbox.folder('Folder 0')).toMatchObject({ status: 'current' });
      });
      expect(imap.bodies.has(shown.id)).toBe(true);
    } finally {
      await cleanup();
      inbox.forget();
    }
  });

  it('mounts only the first folders of a long list in the Move sheet, and its search reaches the rest', async () => {
    expect.hasAssertions();
    const imap = createSyntheticImap();
    for (let index = 0; index < 60; index += 1) {
      imap.addFolder(`Project ${index}`);
    }
    const uid = imap.deliver('INBOX', { subject: 'Project plans' });
    const inbox = createImapInbox(imap.native);
    await inbox.load();
    await render(
      <InboxProvider mailboxes={singleMailbox(inbox, 'imap-reader')}>
        <CommandPaletteProvider>
          <MessageDetail
            mailbox="imap-reader"
            id={`7.${uid}.INBOX`}
          />
        </CommandPaletteProvider>
      </InboxProvider>,
    );
    await fireEvent.press(screen.getByRole('button', { name: 'Folders' }));
    const sheet = within(screen.getByTestId('move-sheet'));
    expect(sheet.getByText('Project plans')).toBeVisible();
    expect(
      sheet.getByRole('button', { name: 'Move to Project 0' }),
    ).toBeVisible();
    expect(
      sheet.queryByRole('button', { name: 'Move to Project 59' }),
    ).toBeNull();
    await fireEvent.changeText(sheet.getByLabelText('Search'), 'project 59');
    await act(async () => {
      await fireEvent.press(
        sheet.getByRole('button', { name: 'Move to Project 59' }),
      );
    });
    await waitFor(() => {
      expect(
        imap.server.changes.filter((change) => change.startsWith('move ')),
      ).toStrictEqual([`move INBOX ${uid} Project 59`]);
    });
  });

  it('keeps an IMAP archive’s Undo toast while the move is sent, and Undo pressed then waits for it, even as iPad moves the bar', async () => {
    expect.hasAssertions();
    const imap = createSyntheticImap();
    imap.addFolder('Archive', ['archive']);
    imap.deliver('INBOX', { subject: 'Lunch on Friday' });
    // The server holds the move until the test lets it answer.
    const held = Promise.withResolvers<undefined>();
    let moving = false;
    const inbox = createImapInbox({
      ...imap.native,
      imapMove: async (...request) => {
        moving = true;
        await held.promise;
        return imap.native.imapMove(...request);
      },
    });
    const mailboxes = singleMailbox(inbox, 'home-mailbox');
    const windowBar = createWindowBar();
    // A regular-width window shows the bar, and the toast, across its bottom edge.
    function Layout({ bar }: { readonly bar: typeof windowBar | undefined }) {
      return (
        <InboxProvider mailboxes={mailboxes}>
          <WindowBarContext value={bar}>
            <Inbox
              onSelect={() => undefined}
              selected={undefined}
            />
            <WindowBarHost
              windowBar={windowBar}
              readerWidth={500}
              bottom={20}
              keyboardLift={0}
            />
          </WindowBarContext>
        </InboxProvider>
      );
    }
    const app = await render(<Layout bar={undefined} />);
    try {
      await act(inbox.load);
      await act(async () => {
        await fireEvent(
          await screen.findByRole('button', { name: /Lunch on Friday/u }),
          'accessibilityAction',
          { nativeEvent: { actionName: 'archive' } },
        );
      });
      await waitFor(() => {
        expect(moving).toBe(true);
      });
      const toast = within(screen.getByTestId('list-notice'));
      expect(toast.getByText('Archived: “Lunch on Friday”.')).toBeVisible();
      await act(async () => {
        await fireEvent.press(toast.getByRole('button', { name: 'Undo' }));
      });
      expect(screen.queryByText('Lunch on Friday')).toBeNull();
      await app.rerender(<Layout bar={windowBar} />);
      expect(screen.getByTestId('window-bar')).toBeVisible();
      expect(screen.getByRole('button', { name: 'Undo' })).toBeVisible();

      // Once the server says where it moved the message, the waiting Undo moves it back.
      held.resolve(undefined);
      await waitFor(() => {
        expect(
          screen.getByRole('button', { name: /Lunch on Friday/u }),
        ).toBeVisible();
        expect(imap.server.changes).toStrictEqual([
          expect.stringMatching(/^move INBOX \d+ Archive$/u),
          expect.stringMatching(/^move Archive \d+ INBOX$/u),
        ]);
      });
    } finally {
      held.resolve(undefined);
      await cleanup();
      inbox.forget();
    }
  });

  it('undoes the newest Undo toast’s change with a hardware keyboard’s Command-Z', async () => {
    expect.hasAssertions();
    const subjects = ['Lunch on Friday', 'Tickets for Lisbon'];
    const servers = subjects.map((subject) => {
      const imap = createSyntheticImap();
      imap.addFolder('Archive', ['archive']);
      imap.deliver('INBOX', { subject });
      return imap;
    });
    servers[0]?.deliver('INBOX', { subject: 'Receipt from Lisbon' });
    const inboxes = servers.map((imap) => createImapInbox(imap.native));
    const mailboxes = listedTogether(
      inboxes.map((inbox, index) => singleMailbox(inbox, `mailbox-${index}`)),
    );
    await render(
      <InboxProvider mailboxes={mailboxes}>
        <Inbox
          bar
          onCompose={() => undefined}
          onSelect={() => undefined}
          selected={undefined}
        />
      </InboxProvider>,
    );
    const undoKey = async () => {
      await act(async () => {
        await screen
          .getByTestId('inbox-keys', { includeHiddenElements: true })
          .props.onInboxKey({ nativeEvent: { key: 'undo' } });
      });
    };
    const listedSubjects = () =>
      subjects.filter(
        (subject) =>
          screen.queryByRole('button', { name: new RegExp(subject, 'u') }) !==
          null,
      );
    try {
      await act(mailboxes.load);
      await screen.findByRole('button', { name: /Tickets for Lisbon/u });
      // Without an Undo toast, Command-Z changes nothing.
      await undoKey();
      expect(listedSubjects()).toStrictEqual(subjects);
      for (const subject of subjects) {
        await act(async () => {
          await fireEvent(
            screen.getByRole('button', { name: new RegExp(subject, 'u') }),
            'accessibilityAction',
            { nativeEvent: { actionName: 'archive' } },
          );
        });
        await waitFor(() => {
          expect(screen.getByText(`Archived: “${subject}”.`)).toBeVisible();
        });
      }
      await waitFor(() => {
        expect(screen.getAllByRole('button', { name: 'Undo' })).toHaveLength(2);
      });
      expect(listedSubjects()).toStrictEqual([]);
      // Each press undoes the newest change a toast still offers.
      await undoKey();
      await waitFor(() => {
        expect(listedSubjects()).toStrictEqual(['Tickets for Lisbon']);
      });
      await undoKey();
      await waitFor(() => {
        expect(listedSubjects()).toStrictEqual(subjects);
      });
      expect(servers.map((imap) => imap.server.changes)).toStrictEqual([
        [
          expect.stringMatching(/^move INBOX \d+ Archive$/u),
          expect.stringMatching(/^move Archive \d+ INBOX$/u),
        ],
        [
          expect.stringMatching(/^move INBOX \d+ Archive$/u),
          expect.stringMatching(/^move Archive \d+ INBOX$/u),
        ],
      ]);
      // After a selection's archive across both mailboxes, a later archive in the first is newer
      // than the second's part, which its own toast shows again.
      const [chrome] = screen.container.queryAll(
        ({ type }) => type === 'UnwiredNavigationChrome',
      );
      ok(chrome);
      await fireEvent(chrome, 'menuSelect', { nativeEvent: { id: 'select' } });
      for (const subject of subjects) {
        await fireEvent.press(
          screen.getByRole('button', { name: new RegExp(subject, 'u') }),
        );
      }
      const [toolbar] = screen.container.queryAll(
        ({ type }) => type === 'UnwiredSearchToolbar',
      );
      ok(toolbar);
      await act(async () => {
        await fireEvent(toolbar, 'selectionItem', {
          nativeEvent: { id: 'archive' },
        });
      });
      await waitFor(() => {
        expect(screen.getByText('Archived 2 Messages')).toBeVisible();
      });
      await act(async () => {
        await fireEvent(
          screen.getByRole('button', { name: /Receipt from Lisbon/u }),
          'accessibilityAction',
          { nativeEvent: { actionName: 'archive' } },
        );
      });
      await waitFor(() => {
        expect(screen.getAllByRole('button', { name: 'Undo' })).toHaveLength(2);
      });
      await undoKey();
      await screen.findByRole('button', { name: /Receipt from Lisbon/u });
      expect(listedSubjects()).toStrictEqual([]);
    } finally {
      await cleanup();
      for (const inbox of inboxes) {
        inbox.forget();
      }
    }
  });

  // As the Mac's notice does, Undo after Not Spam moves the message back to Spam (#3853).
  it.each([
    {
      provider: 'gmail' as const,
      spam: 'Spam',
      setUp: () => {
        const gmail = createSyntheticGmail({ address: 'alex@example.invalid' });
        const offer = gmail.deliver({ subject: 'Seed catalogue' });
        gmail.setLabel(offer, 'SPAM', true);
        gmail.setLabel(offer, 'INBOX', false);
        return {
          native: gmail.native,
          address: 'alex@example.invalid',
          place: () =>
            gmail
              .labelsOf(offer)
              .filter((label) => ['INBOX', 'SPAM'].includes(label))
              .join(','),
          inbox: 'INBOX',
          spam: 'SPAM',
        };
      },
    },
    {
      provider: 'microsoft-graph' as const,
      spam: 'Junk Email',
      setUp: () => {
        const graph = createSyntheticGraph({
          address: 'casey@example.invalid',
        });
        const offer = graph.deliver({
          subject: 'Seed catalogue',
          folder: 'junkemail',
        });
        return {
          native: graph.native,
          address: 'casey@example.invalid',
          place: () => graph.folderOf(offer),
          inbox: 'inbox',
          spam: 'junkemail',
        };
      },
    },
  ])(
    'offers Undo after $provider Not Spam, which moves the message back to $spam',
    async ({ provider, spam, setUp }) => {
      expect.hasAssertions();
      const { native, address, place, ...where } = setUp();
      await renderConnected(native, provider);
      await act(async () => {
        await fireEvent.press(
          await screen.findByRole('button', { name: `${spam}. In ${address}` }),
        );
      });
      await fireEvent.press(
        await screen.findByRole('button', { name: /Seed catalogue/u }),
      );
      await chooseFromMenu(screen.getByLabelText('More'), 'Not Spam');
      await waitFor(() => {
        expect(place()).toBe(where.inbox);
      });
      const toast = within(screen.getByTestId('list-notice'));
      expect(
        toast.getByText('Moved back to the Inbox: “Seed catalogue”.'),
      ).toBeVisible();
      await act(async () => {
        await fireEvent.press(toast.getByRole('button', { name: 'Undo' }));
      });
      await waitFor(() => {
        expect(place()).toBe(where.spam);
      });
      expect(
        screen.getByText('Moved back to Spam: “Seed catalogue”.'),
      ).toBeVisible();
      // An Undo is final.
      expect(screen.queryByRole('button', { name: 'Undo' })).toBeNull();
    },
  );

  it('offers Undo after IMAP Not Spam, which moves the message back to Junk', async () => {
    expect.hasAssertions();
    const imap = createSyntheticImap();
    imap.addFolder('Junk', ['junk']);
    imap.deliver('INBOX', { subject: 'Lunch on Friday' });
    imap.deliver('Junk', { subject: 'Seed catalogue' });
    const inbox = createImapInbox(imap.native);
    try {
      await render(
        <InboxProvider mailboxes={singleMailbox(inbox, 'home-mailbox')}>
          <Inbox
            onSelect={() => undefined}
            selected={undefined}
            view={{ mailbox: 'home-mailbox', folder: 'Junk' }}
          />
        </InboxProvider>,
      );
      await act(inbox.load);
      await act(() => inbox.openFolder('Junk'));
      const row = await screen.findByRole('button', {
        name: /Seed catalogue/u,
      });
      // Not Spam, which the row's actions call Move to Inbox.
      await act(async () => {
        await fireEvent(row, 'accessibilityAction', {
          nativeEvent: { actionName: 'restore' },
        });
      });
      const toast = within(screen.getByTestId('list-notice'));
      expect(
        toast.getByText('Moved back to the Inbox: “Seed catalogue”.'),
      ).toBeVisible();
      await act(async () => {
        await fireEvent.press(toast.getByRole('button', { name: 'Undo' }));
      });
      await waitFor(() => {
        expect(imap.server.changes).toStrictEqual([
          expect.stringMatching(/^move Junk \d+ INBOX$/u),
          expect.stringMatching(/^move INBOX \d+ Junk$/u),
        ]);
      });
      expect(
        screen.getByText('Moved back to Spam: “Seed catalogue”.'),
      ).toBeVisible();
      expect(screen.queryByRole('button', { name: 'Undo' })).toBeNull();
    } finally {
      await cleanup();
      inbox.forget();
    }
  });

  it('shows an IMAP archive’s outcome in the Inbox while the composer hides the bar', async () => {
    expect.hasAssertions();
    const imap = createSyntheticImap();
    imap.addFolder('Archive', ['archive']);
    imap.deliver('INBOX', { subject: 'Lunch on Friday' });
    const inbox = createImapInbox(imap.native);
    await render(
      <InboxProvider mailboxes={singleMailbox(inbox, 'home-mailbox')}>
        <Inbox
          onSelect={() => undefined}
          selected={undefined}
          composing="draft"
        />
      </InboxProvider>,
    );
    try {
      await act(inbox.load);
      await act(async () => {
        await fireEvent(
          await screen.findByRole('button', { name: /Lunch on Friday/u }),
          'accessibilityAction',
          { nativeEvent: { actionName: 'archive' } },
        );
      });
      await screen.findByText('Archived: “Lunch on Friday”.');
      expect(screen.getByText('Archived: “Lunch on Friday”.')).toBeVisible();
    } finally {
      await cleanup();
      inbox.forget();
    }
  });

  it('organizes mail from the reader and the row, keeping an offline archive until Undo', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail({ address: 'alex@example.invalid' });
    const travel = gmail.createLabel('Travel');
    gmail.createLabel('INBOX/Receipts');
    const other = gmail.deliver({ subject: 'Tickets for Lisbon' });
    const oliver = gmail.deliver({
      from: 'Oliver Park <oliver@example.invalid>',
      subject: 'Saturday, by the river?',
    });
    // The legacy cache stays readable while its missing labels are fetched again.
    await createInboxStore(gmail.native).load();
    await gmail.native.commitMailbox(
      { address: 'alex@example.invalid', generation: '0' },
      gmail.commits.length,
      String(gmail.commits.at(-1)).replaceAll(/,"labels":\[[^\]]*\]/gu, ''),
    );
    const held = holdingListing(gmail.native);
    const connected = await renderConnected(held.native);
    const store = connected.store();
    await fireEvent.press(
      await screen.findByRole('button', {
        name: 'Unread. Oliver Park. Saturday, by the river?. Attachment',
      }),
    );
    expect(screen.getByText('oliver@example.invalid')).toBeVisible();
    expect(screen.queryByRole('button', { name: 'Mark as Read' })).toBeNull();
    expect(screen.queryByRole('button', { name: 'Folders' })).toBeNull();
    // Pin is product state, so it does not wait for Gmail access.
    expect(
      screen.getByRole('button', {
        name: 'Unread. Oliver Park. Saturday, by the river?. Attachment',
      }),
    ).toHaveProp('accessibilityActions', [{ name: 'pin', label: 'Pin' }]);
    // Search answers from saved mail while the cached Inbox is synchronizing; its mail server
    // search, held with the listing, claims no matches meanwhile.
    await fireEvent.changeText(
      screen.getByLabelText('Search senders and subjects'),
      'No saved match',
    );
    expect(screen.getByText(/^Searching .+…$/u)).toBeVisible();
    expect(
      screen.queryByText(
        'No mail saved on this device matches “No saved match”.',
      ),
    ).toBeNull();
    await fireEvent.changeText(
      screen.getByLabelText('Search senders and subjects'),
      '',
    );
    await act(async () => {
      held.release();
      await store.load();
    });
    expect(screen.getByRole('button', { name: 'Folders' })).toBeVisible();
    // Once Gmail access verifies, the open message is read, without announcing it.
    await expect(
      screen.findByRole('button', {
        name: 'Oliver Park. Saturday, by the river?. Attachment',
      }),
    ).resolves.toBeVisible();
    expect(
      screen.queryByText('Marked as read: “Saturday, by the river?”.'),
    ).toBeNull();
    // On iPhone, More is the system menu iPad's frames draw, starting with Pin, then Delete and
    // Message Zoom….
    expect(menuSections(screen.getByLabelText('More'))).toStrictEqual([
      ['Pin', 'Mark as Unread', 'Move to Spam', 'Move to…'],
      ['Labels'],
      ['Delete'],
      ['Message Zoom…'],
    ]);
    // The provider's star is offered only by the Command Palette (#2084).
    await openPalette(
      screen.getByRole('header', { name: 'Saturday, by the river?' }),
    );
    await act(async () => {
      await fireEvent.press(
        openedPalette().getByRole('button', { name: 'Star' }),
      );
    });
    // Every outcome is stated, not only removals that can be undone.
    expect(
      screen.getByText('Starred: “Saturday, by the river?”.'),
    ).toBeVisible();
    // On iPhone, More's Labels opens the labels to add or remove in a system sheet, since Move is a
    // picker.
    await chooseFromMenu(screen.getByLabelText('More'), 'Labels');
    expect(
      within(screen.getByTestId('bottom-sheet')).getByRole('header', {
        name: 'Labels',
      }),
    ).toBeVisible();
    await act(async () => {
      await fireEvent.press(
        screen.getByRole('button', { name: 'Travel', selected: false }),
      );
    });
    expect(
      screen.getByRole('button', { name: 'Travel', selected: true }),
    ).toBeVisible();
    expect(screen.getByText('Labels: Travel')).toBeVisible();
    expect(gmail.labelsOf(oliver)).toStrictEqual(['INBOX', 'STARRED', travel]);
    // On iPhone, Gmail moves through the same picker as other mail; applied labels are its own.
    await fireEvent.press(screen.getByRole('button', { name: 'Folders' }));
    expect(
      within(screen.getByTestId('move-sheet')).getByRole('button', {
        name: 'Travel',
        selected: true,
      }),
    ).toBeDisabled();
    // A user label's first segment is its name, not the system Inbox's identity.
    expect(
      within(
        screen.getByRole('button', { name: 'Move to INBOX / Receipts' }),
      ).getByText('INBOX / Receipts', { includeHiddenElements: true }),
    ).toBeOnTheScreen();
    await fireEvent(screen.getByTestId('move-sheet'), 'accessibilityEscape');
    expect(gmail.labelsOf(oliver)).toStrictEqual(['INBOX', 'STARRED', travel]);

    // Offline, the archive shows at once and closes the reader; Undo puts the message back.
    gmail.failModify({ code: 'unavailable' });
    await act(async () => {
      await fireEvent.press(screen.getByRole('button', { name: 'Archive' }));
    });
    expect(screen.queryByText('Saturday, by the river?')).toBeNull();
    expect(
      screen.getByText('Archived: “Saturday, by the river?”.'),
    ).toBeVisible();
    expect(
      screen.getByText(
        'One change is saved on this device and waits for Gmail.',
      ),
    ).toBeVisible();
    expect(gmail.labelsOf(oliver)).toContain('INBOX');
    await act(async () => {
      await fireEvent.press(screen.getByRole('button', { name: 'Undo' }));
    });
    await waitFor(() => {
      expect(
        screen.getByRole('button', {
          name: 'Oliver Park. Saturday, by the river?. Attachment',
        }),
      ).toBeVisible();
    });
    expect(gmail.labelsOf(oliver).toSorted()).toStrictEqual(
      ['STARRED', travel, 'INBOX'].toSorted(),
    );
    expect(screen.queryByText(/waits for Gmail/u)).toBeNull();

    // VoiceOver offers the same actions on each row; removing the open message closes the reader.
    const lisbon = screen.getByRole('button', {
      name: 'Unread. Maya Chen. Tickets for Lisbon. Attachment',
    });
    await fireEvent.press(lisbon);
    expect(
      screen.getByRole('header', { name: 'Tickets for Lisbon' }),
    ).toBeVisible();
    await act(async () => {
      await fireEvent(lisbon, 'accessibilityAction', {
        nativeEvent: { actionName: 'trash' },
      });
    });
    expect(screen.queryByText('Tickets for Lisbon')).toBeNull();
    expect(screen.getByText('No Thread Selected')).toBeVisible();
    expect(
      screen.getByText('Moved to Trash: “Tickets for Lisbon”.'),
    ).toBeVisible();
    // Opening it read it first.
    await waitFor(() => {
      expect(gmail.labelsOf(other)).toStrictEqual(['TRASH']);
    });
    // The outcome and its Undo are the toast above the search bar, not an alert (#3141).
    expect(
      within(screen.getByTestId('list-notice')).getByText(
        'Moved to Trash: “Tickets for Lisbon”.',
      ),
    ).not.toHaveProp('accessibilityRole', 'alert');
    expect(
      within(screen.getByTestId('list-notice')).getByRole('button', {
        name: 'Undo',
      }),
    ).toBeVisible();
    expect(
      screen.getByText('Moved to Trash: “Tickets for Lisbon”.'),
    ).not.toHaveProp('accessibilityLiveRegion');

    // Refusal semantics survive the single explicit announcement path on mobile too.
    gmail.failModify({ status: 400 });
    await act(async () => {
      await fireEvent(
        screen.getByRole('button', {
          name: 'Oliver Park. Saturday, by the river?. Attachment',
        }),
        'accessibilityAction',
        { nativeEvent: { actionName: 'archive' } },
      );
    });
    const refusal =
      'Gmail could not archive “Saturday, by the river?”. The Inbox shows it as Gmail has it.';
    const status = screen.getByRole('alert', { name: refusal });
    expect(status).toBeVisible();
    expect(status).not.toHaveProp('accessibilityLiveRegion');
    expect(
      jest
        .mocked(AccessibilityInfo.announceForAccessibility)
        .mock.calls.filter(([message]) => message === refusal),
    ).toStrictEqual([[refusal]]);

    // Foreground verification can close saving after the reader offered Archive.
    await fireEvent.press(
      screen.getByRole('button', {
        name: 'Oliver Park. Saturday, by the river?. Attachment',
      }),
    );
    held.becomeCacheOnly();
    await act(async () => {
      await fireEvent.press(screen.getByRole('button', { name: 'Archive' }));
    });
    const unsaved =
      'The request to archive “Saturday, by the river?” could not be saved. Showing mail saved on this device. Try again to reconnect, then repeat the change.';
    expect(screen.getByRole('alert', { name: unsaved })).toBeVisible();
    expect(screen.getByText('No Thread Selected')).toBeVisible();
    expect(screen.queryByRole('button', { name: 'Undo' })).toBeNull();
    expect(
      jest
        .mocked(AccessibilityInfo.announceForAccessibility)
        .mock.calls.filter(([message]) => message === unsaved),
    ).toStrictEqual([[unsaved]]);
  });

  it.each([{ title: 'Archive', label: 'STARRED' }])(
    'keeps Gmail reader actions available from unified $title',
    async ({ title, label }) => {
      expect.hasAssertions();
      const gmail = createSyntheticGmail();
      const id = gmail.deliver({
        subject: 'Saved receipt',
        content: { text: 'Paid in full.' },
      });
      gmail.archive(id);
      gmail.setLabel(id, label, true);
      await renderConnected(gmail.native);
      await fireEvent.press(
        await screen.findByRole('button', {
          name: `${title}. In All Mailboxes`,
        }),
      );
      const receipt = await screen.findByRole('button', {
        name: /Saved receipt\..* In alex@example\.invalid/u,
      });
      expect(
        within(receipt).getByText('In alex@example.invalid'),
      ).toBeVisible();
      await fireEvent.press(receipt);
      await expect(screen.findByText('Paid in full.')).resolves.toBeVisible();
      expect(menuSections(screen.getByLabelText('More')).flat()).toContain(
        'Delete',
      );
    },
  );

  it('creates a nested Gmail label from Labels, applies an existing name, offers one differing in case and explains a refusal', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail({ address: 'alex@example.invalid' });
    gmail.createLabel('Clients');
    const northwind = gmail.createLabel('Clients/Northwind');
    const receipts = gmail.createLabel('Receipts');
    const invoice = gmail.deliver({
      from: 'Acme Studio <billing@example.invalid>',
      subject: 'Invoice 2026-114 for October',
    });
    // Gmail answers each label it creates once released, to show Labels while it creates.
    const answers = [
      Promise.withResolvers<undefined>(),
      Promise.withResolvers<undefined>(),
      Promise.withResolvers<undefined>(),
      Promise.withResolvers<undefined>(),
    ];
    const [created, refused, refusedClosed, createdReopened] = answers;
    refused?.resolve(undefined);
    await renderConnected({
      ...gmail.native,
      gmailCreateLabel: async (name, owner) => {
        await answers.shift()?.promise;
        return gmail.native.gmailCreateLabel(name, owner);
      },
    });
    await fireEvent.press(
      await screen.findByRole('button', {
        name: /Invoice 2026-114 for October/u,
      }),
    );
    await screen.findByRole('button', { name: 'Folders' });
    const alert = jest.spyOn(Alert, 'alert').mockReturnValue(undefined);
    const openLabels = async () => {
      await chooseFromMenu(screen.getByLabelText('More'), 'Labels');
      await fireEvent.press(screen.getByRole('button', { name: 'New Label…' }));
      return within(screen.getByTestId('new-label'));
    };
    const swipeAway = async () => {
      const sheet = screen
        .getAllByTestId('bottom-sheet')
        .find((shown) => within(shown).queryByTestId('new-label') !== null);
      ok(sheet);
      await fireEvent(sheet, 'accessibilityEscape');
    };

    // A slash nests the new label; it is created in Gmail, then applied.
    let labels = await openLabels();
    expect(labels.getByRole('header', { name: 'Labels' })).toBeVisible();
    expect(labels.getByText('Gmail · alex@example.invalid')).toBeVisible();
    expect(labels.getByRole('button', { name: 'Apply' })).toBeDisabled();
    await fireEvent.changeText(
      labels.getByLabelText('Label name'),
      'Clients/Acme',
    );
    expect(
      labels.getByRole('button', {
        name: 'Create “Acme” inside “Clients”, Created in Gmail, then applied',
      }),
    ).toBeVisible();
    expect(
      labels.getByRole('header', { name: 'Matching labels' }),
    ).toBeVisible();
    expect(
      labels.getByRole('button', { name: 'Clients/Northwind' }),
    ).toBeVisible();
    expect(labels.getByRole('button', { name: 'Receipts' })).toBeVisible();
    await fireEvent.press(labels.getByRole('button', { name: 'Apply' }));
    // While Gmail creates the label, which is then applied, Labels cannot be cancelled
    // and its rows are unavailable.
    expect(labels.getByRole('button', { name: 'Cancel' })).toBeDisabled();
    expect(labels.getByRole('button', { name: 'Receipts' })).toBeDisabled();
    await act(async () => {
      created?.resolve(undefined);
    });
    expect(screen.queryByTestId('new-label')).toBeNull();
    expect(screen.getByText('Labels: Clients/Acme')).toBeVisible();
    // The fake numbers labels as Gmail's `Label_` identifiers, after the three above.
    expect(gmail.labelsOf(invoice)).toContain('Label_4');

    // A name another label already has applies that label without creating one.
    labels = await openLabels();
    await fireEvent.changeText(
      labels.getByLabelText('Label name'),
      'Clients/Northwind',
    );
    expect(labels.queryByRole('button', { name: /^Create/u })).toBeNull();
    await act(async () => {
      await fireEvent(labels.getByLabelText('Label name'), 'submitEditing');
    });
    expect(gmail.labelsOf(invoice)).toContain(northwind);

    // The same name in a different case offers the existing label; nothing is applied until chosen.
    labels = await openLabels();
    await fireEvent.changeText(labels.getByLabelText('Label name'), 'receipts');
    expect(labels.queryByRole('button', { name: /^Create/u })).toBeNull();
    await fireEvent.press(labels.getByRole('button', { name: 'Apply' }));
    expect(alert).toHaveBeenLastCalledWith(
      '“receipts” wasn’t created',
      'Gmail already has a label with this name in a different case. Nothing was applied.',
      [
        expect.objectContaining({ text: 'Use “Receipts”', isPreferred: true }),
        expect.objectContaining({ text: 'Edit Name', style: 'cancel' }),
      ],
    );
    expect(gmail.labelsOf(invoice)).not.toContain(receipts);
    await act(async () => {
      alert.mock.lastCall?.[2]?.[0]?.onPress?.();
    });
    expect(screen.queryByTestId('new-label')).toBeNull();
    expect(gmail.labelsOf(invoice)).toContain(receipts);

    // A name Gmail refuses applies nothing and is explained, leaving the name to edit.
    gmail.failCreateLabel({ status: 403 });
    const before = gmail.labelsOf(invoice);
    labels = await openLabels();
    await fireEvent.changeText(labels.getByLabelText('Label name'), 'Travel');
    await act(async () => {
      await fireEvent.press(
        labels.getByRole('button', {
          name: 'Create “Travel”, Created in Gmail, then applied',
        }),
      );
    });
    expect(alert).toHaveBeenLastCalledWith(
      '“Travel” could not be created in Gmail',
      'Gmail may already have a label with this name, or it could not be reached. Try another name, or try again later.',
    );
    expect(labels.getByLabelText('Label name')).toHaveProp('value', 'Travel');
    expect(gmail.labelsOf(invoice)).toStrictEqual(before);
    await fireEvent.press(labels.getByRole('button', { name: 'Cancel' }));
    expect(screen.queryByTestId('new-label')).toBeNull();

    // Labels swiped away while Gmail answers still explains a refusal.
    gmail.failCreateLabel({ status: 403 });
    alert.mockClear();
    labels = await openLabels();
    await fireEvent.changeText(labels.getByLabelText('Label name'), 'Travel');
    await fireEvent.press(labels.getByRole('button', { name: 'Apply' }));
    await swipeAway();
    expect(screen.queryByTestId('new-label')).toBeNull();
    await act(async () => {
      refusedClosed?.resolve(undefined);
    });
    expect(alert).toHaveBeenLastCalledWith(
      '“Travel” could not be created in Gmail',
      'Gmail may already have a label with this name, or it could not be reached. Try another name, or try again later.',
    );
    expect(gmail.labelsOf(invoice)).toStrictEqual(before);

    // Labels reopened while Gmail answers stays open once the earlier label is created and applied.
    labels = await openLabels();
    await fireEvent.changeText(labels.getByLabelText('Label name'), 'Trips');
    await fireEvent.press(labels.getByRole('button', { name: 'Apply' }));
    await swipeAway();
    labels = await openLabels();
    await act(async () => {
      createdReopened?.resolve(undefined);
    });
    expect(gmail.labelsOf(invoice)).toContain('Label_5');
    expect(labels.getByRole('button', { name: 'Cancel' })).toBeEnabled();
  });

  it('browses a Gmail label, Trash and Spam from Mailboxes and moves their mail back to the Inbox', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail({ address: 'alex@example.invalid' });
    const travel = gmail.createLabel('Travel');
    const flight = gmail.deliver({ subject: 'Flight to Zagreb' });
    gmail.setLabel(flight, travel, true);
    gmail.archive(flight);
    gmail.deliver({ subject: 'Lunch on Friday' });
    const receipt = gmail.deliver({ subject: 'Old receipt' });
    gmail.setLabel(receipt, 'TRASH', true);
    gmail.setLabel(receipt, 'INBOX', false);
    const offer = gmail.deliver({ subject: 'Seed catalogue' });
    gmail.setLabel(offer, 'SPAM', true);
    gmail.setLabel(offer, 'INBOX', false);
    await renderConnected(gmail.native);
    await screen.findByRole('button', { name: /Lunch on Friday/u });
    // Each label follows the Inbox, then All Mail, Spam and Trash.
    expect(
      screen.getByRole('button', { name: 'All Mail. In alex@example.invalid' }),
    ).toBeVisible();
    await act(async () => {
      await fireEvent.press(
        screen.getByRole('button', { name: 'Travel. In alex@example.invalid' }),
      );
    });
    // An archived message stays in its label.
    await expect(
      screen.findByRole('button', { name: /Flight to Zagreb/u }),
    ).resolves.toBeVisible();
    expect(screen.getByRole('header', { name: 'Travel' })).toBeVisible();
    expect(screen.queryByText('Lunch on Friday')).toBeNull();
    // Archived mail in a label has nothing for Archive to remove.
    await fireEvent.press(
      screen.getByRole('button', { name: /Flight to Zagreb/u }),
    );
    expect(screen.queryByRole('button', { name: 'Archive' })).toBeNull();

    // Mail in Spam goes back with Not Spam, where Move to Spam sits (#2662).
    await act(async () => {
      await fireEvent.press(
        screen.getByRole('button', { name: 'Spam. In alex@example.invalid' }),
      );
    });
    await fireEvent.press(
      await screen.findByRole('button', { name: /Seed catalogue/u }),
    );
    expect(menuSections(screen.getByLabelText('More'))[0]).toStrictEqual([
      'Pin',
      'Mark as Unread',
      'Not Spam',
      'Move to…',
    ]);
    await chooseFromMenu(screen.getByLabelText('More'), 'Not Spam');
    expect(
      screen.getByText('Moved back to the Inbox: “Seed catalogue”.'),
    ).toBeVisible();
    expect(
      screen.queryByRole('button', { name: /Seed catalogue/u }),
    ).toBeNull();
    expect(gmail.labelsOf(offer)).toContain('INBOX');
    expect(gmail.labelsOf(offer)).not.toContain('SPAM');

    await act(async () => {
      await fireEvent.press(
        screen.getByRole('button', { name: 'Trash. In alex@example.invalid' }),
      );
    });
    const trashed = await screen.findByRole('button', { name: /Old receipt/u });
    // Downloaded history leaves out Spam and Trash, so their older mail stays in Gmail.
    expect(
      screen.getByText(
        'Only the newest mail here is saved on this device. Older mail stays in Gmail.',
      ),
    ).toBeVisible();
    await fireEvent.press(trashed);
    // Trashed mail moves back to the Inbox instead of being archived again.
    expect(screen.queryByRole('button', { name: 'Archive' })).toBeNull();
    await chooseFromMenu(screen.getByLabelText('More'), 'Move to Inbox');
    expect(
      screen.getByText('Moved back to the Inbox: “Old receipt”.'),
    ).toBeVisible();
    expect(screen.queryByRole('button', { name: /Old receipt/u })).toBeNull();
    expect(gmail.labelsOf(receipt)).toContain('INBOX');
    expect(gmail.labelsOf(receipt)).not.toContain('TRASH');

    // Online search from Trash still returns ordinary Inbox mail with Inbox actions.
    const field = screen.getByLabelText('Search senders and subjects');
    await fireEvent(field, 'focus');
    await fireEvent.changeText(field, 'Lunch');
    await fireEvent.press(
      await screen.findByRole('button', { name: /Lunch on Friday/u }),
    );
    expect(screen.getByRole('button', { name: 'Archive' })).toBeVisible();

    // Search widened from Trash to every Inbox opens Inbox mail with Inbox actions.
    await act(async () => {
      await fireEvent.press(
        screen.getByRole('radio', { name: 'All Mailboxes' }),
      );
    });
    // The mail servers' copy of this message may be listed too, without this label.
    await fireEvent.press(
      await screen.findByRole('button', {
        name: /Lunch on Friday.*Saved on this device/u,
      }),
    );
    expect(screen.getByRole('button', { name: 'Archive' })).toBeVisible();
    expect(menuSections(screen.getByLabelText('More')).flat()).not.toContain(
      'Move to Inbox',
    );

    // A cached label-only message found online offers All Mail's organizing actions, without
    // Archive; opening it marked it read.
    await fireEvent.changeText(field, 'Flight');
    await fireEvent.press(
      await screen.findByRole('button', { name: /Flight to Zagreb/u }),
    );
    expect(screen.queryByRole('button', { name: 'Archive' })).toBeNull();
    expect(menuSections(screen.getByLabelText('More'))).toStrictEqual([
      ['Pin', 'Mark as Unread', 'Move to Spam', 'Move to…'],
      ['Labels'],
      ['Delete'],
      ['Message Zoom…'],
    ]);
  });

  it('shows how much of All Mail has downloaded and asks to try again when its download pauses', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail({ address: 'alex@example.invalid' });
    for (const index of Array.from({ length: 250 }, (_, at) => at)) {
      gmail.archive(gmail.deliver({ subject: `Message ${index}` }));
    }
    gmail.deliver({ subject: 'Lunch on Friday' });
    // Gmail holds, then refuses, the third history page.
    gmail.failPage('200', { code: 'unavailable' });
    const { native, release } = holdingPage(gmail.native, '200');
    await renderConnected(native);
    await screen.findByRole('button', { name: /Lunch on Friday/u });
    await act(async () => {
      await fireEvent.press(
        screen.getByRole('button', {
          name: 'All Mail. In alex@example.invalid',
        }),
      );
    });
    await expect(
      screen.findByText('alex@example.invalid · 200 of 251 downloaded'),
    ).resolves.toBeVisible();
    expect(
      screen.getByRole('progressbar', {
        name: /^Downloading older mail… Mail from before \S.* appears here as it arrives\./u,
      }),
    ).toBeVisible();
    expect(
      screen.queryByText(
        'Only the newest mail here is saved on this device. Older mail stays in Gmail.',
      ),
    ).toBeNull();
    // The capsule measures the same download.
    await expect(
      screen.findByRole(
        'button',
        { name: 'Updating 1 account · 79%' },
        { timeout: 3000 },
      ),
    ).resolves.toHaveProp('accessibilityValue', { text: '79%' });
    // The failed read pauses the download, so the capsule asks for attention instead of progress.
    await act(async () => {
      release();
      await Promise.resolve();
    });
    await expect(
      screen.findByRole('button', { name: '1 account needs attention' }),
    ).resolves.toBeVisible();
    expect(screen.queryByRole('button', { name: /^Updating/u })).toBeNull();
    await act(async () => {
      await fireEvent.press(screen.getByRole('button', { name: 'Try Again' }));
    });
    // Try Again resumes the download, which finishes the older mail.
    await waitFor(
      () => {
        expect(
          screen.queryByRole('progressbar', {
            name: /^Downloading older mail/u,
          }),
        ).toBeNull();
      },
      { timeout: 3000 },
    );
    expect(
      screen.queryByRole('button', { name: '1 account needs attention' }),
    ).toBeNull();
  });

  it('keeps a paused history download in Attention when metadata refresh loses authorization', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail({ address: 'alex@example.invalid' });
    for (const index of Array.from({ length: 250 }, (_, at) => at)) {
      gmail.archive(gmail.deliver({ subject: `Message ${index}` }));
    }
    gmail.deliver({ subject: 'Cached Inbox message' });
    gmail.failPage('200', { code: 'unavailable' });
    const connected = await renderConnected(gmail.native);
    await screen.findByRole('button', { name: '1 account needs attention' });
    gmail.fail({ status: 401 });
    await act(connected.store().load);
    expect(
      screen.getByRole('button', { name: '1 account needs attention' }),
    ).toBeVisible();
    expect(
      screen.getByRole('button', { name: 'Allow Gmail Access' }),
    ).toBeVisible();
    await fireEvent.press(
      screen.getByRole('button', { name: 'Allow Gmail Access' }),
    );
    await waitFor(() => {
      expect(
        screen.queryByRole('button', { name: '1 account needs attention' }),
      ).toBeNull();
    });
    expect(screen.getByText('Cached Inbox message')).toBeVisible();
  });

  it('keeps organizing a message whose label Gmail removed while it was open', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail({ address: 'alex@example.invalid' });
    const travel = gmail.createLabel('Travel');
    const flight = gmail.deliver({ subject: 'Flight to Zagreb' });
    gmail.setLabel(flight, travel, true);
    const connected = await renderConnected(gmail.native);
    await act(async () => {
      await fireEvent.press(
        await screen.findByRole('button', {
          name: 'Travel. In alex@example.invalid',
        }),
      );
    });
    await fireEvent.press(
      await screen.findByRole('button', { name: /Flight to Zagreb/u }),
    );
    gmail.deleteLabel(travel);
    await act(connected.store().load);
    // The message is still in the Inbox, so the reader keeps the Inbox's actions.
    expect(
      screen.getByRole('header', { name: 'Flight to Zagreb' }),
    ).toBeVisible();
    expect(screen.getByRole('button', { name: 'Archive' })).toBeVisible();
  });

  it.each([['Travel', 'Inbox', true]] as const)(
    'keeps the %s reader according to its own view when archiving from %s',
    async (opened, browsing, remains) => {
      expect.hasAssertions();
      const gmail = createSyntheticGmail({ address: 'alex@example.invalid' });
      const travel = gmail.createLabel('Travel');
      const flight = gmail.deliver({ subject: 'Flight to Zagreb' });
      gmail.setLabel(flight, travel, true);
      await renderConnected(gmail.native);
      await act(async () => {
        await fireEvent.press(
          await screen.findByRole('button', {
            name: `${opened}. In alex@example.invalid`,
          }),
        );
      });
      await fireEvent.press(
        await screen.findByRole('button', { name: /Flight to Zagreb/u }),
      );
      await act(async () => {
        await fireEvent.press(
          screen.getByRole('button', {
            name: `${browsing}. In alex@example.invalid`,
          }),
        );
      });
      await act(async () => {
        await fireEvent(
          await screen.findByRole('button', { name: /Flight to Zagreb/u }),
          'accessibilityAction',
          { nativeEvent: { actionName: 'archive' } },
        );
      });
      const reader = screen.queryByRole('header', { name: 'Flight to Zagreb' });
      expect(reader !== null).toBe(remains);
    },
  );

  it('hides Archive from Microsoft reader and row actions when its folder is absent', async () => {
    expect.hasAssertions();
    const graph = createSyntheticGraph({
      address: 'casey@example.invalid',
      messages: 1,
    });
    graph.withoutFolder('archive');
    await renderConnected(graph.native, 'microsoft-graph');
    const row = await screen.findByRole('button', {
      name: /Synthetic message 0/u,
    });
    expect(row.props.accessibilityActions).not.toContainEqual(
      expect.objectContaining({ name: 'archive' }),
    );
    await fireEvent.press(row);
    expect(screen.queryByRole('button', { name: 'Archive' })).toBeNull();
    expect(menuSections(screen.getByLabelText('More')).flat()).toContain(
      'Delete',
    );
    await fireEvent.press(screen.getByRole('button', { name: 'Folders' }));
    expect(
      screen.getByText('This Microsoft mailbox has no folders of its own yet.'),
    ).toBeVisible();
  });

  it('shows a Microsoft row’s Outlook categories before its preview, and only its preview without them', async () => {
    expect.hasAssertions();
    const graph = createSyntheticGraph({ address: 'casey@example.invalid' });
    graph.deliver({
      subject: 'Q4 planning offsite',
      preview: 'The offsite is confirmed',
      categories: ['Travel', 'Planning'],
    });
    graph.deliver({ subject: 'Budget', preview: '', categories: ['Finance'] });
    graph.deliver({ subject: 'Laptop', preview: 'Ready for pickup' });
    await renderConnected(graph.native, 'microsoft-graph');
    await expect(
      screen.findByText('Travel · Planning — The offsite is confirmed'),
    ).resolves.toBeVisible();
    expect(screen.getByText('Finance')).toBeVisible();
    expect(screen.getByText('Ready for pickup')).toBeVisible();
    expect(
      screen.getByRole('button', {
        name: /Q4 planning offsite\. Categories: Travel, Planning$/u,
      }),
    ).toBeVisible();
  });

  it('offers one-click Unsubscribe in the reader’s banner and More, confirms it and shows each outcome', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail({ address: 'alex@example.invalid' });
    gmail.deliver({
      from: 'Oliver Park <oliver@example.invalid>',
      subject: 'Saturday, by the river?',
    });
    gmail.deliver({
      from: 'Alza.cz <news@alza.example>',
      subject: 'Black Friday',
      headers: {
        'List-Id': 'Alza.cz newsletter <newsletter.alza.example>',
        'List-Unsubscribe': '<https://alza.example/u/42>',
        'List-Unsubscribe-Post': 'List-Unsubscribe=One-Click',
      },
      content: { text: 'This week only.' },
    });
    // The first request fails and the second is sent.
    const request = jest
      .fn<Promise<UnsubscribeOutcome>, [string]>()
      .mockResolvedValueOnce('failed')
      .mockResolvedValueOnce('sent');
    const requests = () => request.mock.calls.map(([owner]) => owner);
    await renderConnected(gmail.native, 'gmail', {
      unsubscribe: {
        sentRequest: () => Promise.resolve(undefined),
        request,
        record: () => Promise.resolve(true),
      },
    });
    const press = async (name: string) => {
      await act(async () => {
        await fireEvent.press(await screen.findByRole('button', { name }));
      });
    };
    await press('Unread. Alza.cz. Black Friday. Attachment');
    await screen.findByText('This week only.');
    // The banner names the list, and More offers the same request.
    expect(screen.getByText('Alza.cz newsletter')).toBeVisible();
    expect(menuSections(screen.getByLabelText('More')).flat()).toContain(
      'Unsubscribe…',
    );
    const confirmation = 'Unsubscribe from Alza.cz newsletter?';
    await press('Unsubscribe…');
    expect({
      title: screen.getByRole('header', { name: confirmation }),
      message: screen.getByText(
        'Unwired sends Alza.cz an unsubscribe request from alex@example.invalid. It can take a few days to stop. Mail you already have stays.',
      ),
    }).toStrictEqual({ title: expect.anything(), message: expect.anything() });
    await press('Cancel');
    expect(screen.queryByRole('header', { name: confirmation })).toBeNull();
    expect(requests()).toStrictEqual([]);
    await chooseFromMenu(screen.getByLabelText('More'), 'Unsubscribe…');
    await press('Unsubscribe');
    await expect(
      screen.findByText('Couldn’t send the request'),
    ).resolves.toBeVisible();
    expect(
      screen.getByText(
        'Alza.cz didn’t accept it. Try again later, or block the sender instead.',
      ),
    ).toBeVisible();
    expect(requests()).toStrictEqual(['default']);
    // Try Again sends without asking again, and Sent never says the mail has stopped.
    await press('Try Again');
    await expect(
      screen.findByText('Unsubscribe request sent'),
    ).resolves.toBeVisible();
    expect(
      screen.getByText(
        /^To Alza\.cz on .+\. If their mail keeps coming after 14 days, you can try again\.$/u,
      ),
    ).toBeVisible();
    expect(requests()).toStrictEqual(['default', 'default']);
    expect(screen.queryByRole('button', { name: 'Try Again' })).toBeNull();
    expect(menuSections(screen.getByLabelText('More')).flat()).not.toContain(
      'Unsubscribe…',
    );
    // A message without an offer shows neither.
    await press('Unread. Oliver Park. Saturday, by the river?. Attachment');
    await screen.findByText('oliver@example.invalid');
    expect(screen.queryByText('Unsubscribe request sent')).toBeNull();
    expect(menuSections(screen.getByLabelText('More')).flat()).not.toContain(
      'Unsubscribe…',
    );
  });

  it('shows a list the Profile asked to leave as sent on that date, even after a failed request', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail({ address: 'alex@example.invalid' });
    // Delivered first, the newsletter takes another id than the previous journey's, whose outcome
    // stays for the app's lifetime.
    gmail.deliver({
      from: 'Alza.cz <news@alza.example>',
      subject: 'Black Friday',
      headers: {
        'List-Id': 'Alza.cz newsletter <newsletter.alza.example>',
        'List-Unsubscribe': '<https://alza.example/u/42>',
        'List-Unsubscribe-Post': 'List-Unsubscribe=One-Click',
      },
      content: { text: 'This week only.' },
    });
    gmail.deliver({
      from: 'Oliver Park <oliver@example.invalid>',
      subject: 'Saturday, by the river?',
    });
    // The request the Profile sent to the list from another of its messages, once the journey sends
    // it.
    let stored: SentUnsubscribeRequest | undefined = undefined;
    const sentRequest = jest.fn((_profile: string, _offer: UnsubscribeOffer) =>
      Promise.resolve(stored),
    );
    await renderConnected(gmail.native, 'gmail', {
      unsubscribe: {
        sentRequest,
        request: () => Promise.resolve('failed'),
        record: () => Promise.resolve(true),
      },
    });
    const press = async (name: string) => {
      await act(async () => {
        await fireEvent.press(await screen.findByRole('button', { name }));
      });
    };
    await press('Unread. Alza.cz. Black Friday. Attachment');
    await press('Unsubscribe…');
    await press('Unsubscribe');
    await expect(
      screen.findByText('Couldn’t send the request'),
    ).resolves.toBeVisible();
    stored = {
      profile: 'default',
      identity: 'newsletter.alza.example',
      list: 'Alza.cz newsletter',
      sentAt: Date.UTC(2026, 10, 8, 9),
    };
    // Opened again, the message shows the stored request in place of the failure.
    await press('Unread. Oliver Park. Saturday, by the river?. Attachment');
    await press('Alza.cz. Black Friday. Attachment');
    await expect(
      screen.findByText(
        'To Alza.cz on Nov 8. If their mail keeps coming after 14 days, you can try again.',
      ),
    ).resolves.toBeVisible();
    expect(screen.getByText('Unsubscribe request sent')).toBeVisible();
    expect(
      sentRequest.mock.calls.map(([profile, { identity }]) => [
        profile,
        identity,
      ]),
    ).toContainEqual(['default', 'newsletter.alza.example']);
    expect(screen.queryByRole('button', { name: 'Try Again' })).toBeNull();
    expect(menuSections(screen.getByLabelText('More')).flat()).not.toContain(
      'Unsubscribe…',
    );
  });

  it('organizes Microsoft mail with its folders, without Gmail labels or star', async () => {
    expect.hasAssertions();
    const graph = createSyntheticGraph({
      address: 'casey@example.invalid',
      inboxName: 'Posteingang',
    });
    const travel = graph.createFolder('Travel');
    graph.createFolder('Lisbon', travel);
    graph.createFolder('Receipts', 'inbox');
    const literalInbox = graph.createFolder('INBOX');
    graph.createFolder('Taxes', literalInbox);
    const namedInbox = graph.createFolder('Inbox');
    graph.createFolder('Statements', namedInbox);
    const year = graph.createFolder('Travel / 2026');
    graph.createFolder('Porto', year);
    const gone = graph.deliver({ subject: 'Old notes' });
    const plans = graph.deliver({
      from: { name: 'Rowan Hale', address: 'rowan@example.invalid' },
      subject: 'Garden plans',
    });
    await renderConnected(graph.native, 'microsoft-graph');
    await fireEvent.press(
      await screen.findByRole('button', {
        name: 'Unread. Rowan Hale. Garden plans',
      }),
    );
    expect(
      ['Archive', 'Folders'].map((name) =>
        screen.getByRole('button', { name }),
      ),
    ).toHaveLength(2);
    expect(screen.queryByRole('button', { name: 'Labels' })).toBeNull();
    expect(menuSections(screen.getByLabelText('More'))).toStrictEqual([
      ['Pin', 'Mark as Unread', 'Move to Spam', 'Move to…'],
      ['Delete'],
      ['Message Zoom…'],
    ]);

    // A Microsoft message is in one folder: it moves, with no label to add.
    await fireEvent.press(screen.getByRole('button', { name: 'Folders' }));
    expect(
      within(screen.getByTestId('move-sheet')).getByRole('header', {
        name: 'casey@example.invalid',
      }),
    ).toBeVisible();
    expect(
      within(screen.getByTestId('move-sheet')).getByRole('button', {
        name: 'Inbox',
        selected: true,
      }),
    ).toBeDisabled();
    expect(screen.queryByRole('button', { name: 'Travel' })).toBeNull();
    await fireEvent.changeText(
      within(screen.getByTestId('move-sheet')).getByLabelText('Search'),
      'no such folder',
    );
    expect(screen.getByText('No folders match your search.')).toBeVisible();
    await fireEvent(screen.getByTestId('move-sheet'), 'accessibilityEscape');
    expect(screen.queryByTestId('move-sheet')).toBeNull();
    expect(graph.folderOf(plans)).toBe('inbox');
    await fireEvent.press(screen.getByRole('button', { name: 'Folders' }));
    // A nested folder sits under its parent, named on its own and announced with its path.
    expect(
      within(
        screen.getByRole('button', { name: 'Move to Travel / Lisbon' }),
      ).getByText('Lisbon', { includeHiddenElements: true }),
    ).toBeOnTheScreen();
    // A slash in Graph's display name does not create another level of nesting.
    expect(
      within(
        screen.getByRole('button', { name: 'Move to Travel / 2026' }),
      ).getByText('Travel / 2026', { includeHiddenElements: true }),
    ).toBeOnTheScreen();
    expect(
      within(
        screen.getByRole('button', { name: 'Move to Travel / 2026 / Porto' }),
      ).getByText('Porto', { includeHiddenElements: true }),
    ).toBeOnTheScreen();
    // A folder inside the Inbox nests beneath the Inbox row, whatever Graph calls the Inbox.
    expect(
      within(
        screen.getByRole('button', { name: 'Move to Inbox / Receipts' }),
      ).getByText('Receipts', { includeHiddenElements: true }),
    ).toBeOnTheScreen();
    // A custom Graph folder named INBOX is not the well-known Inbox, nor are its children.
    expect(
      within(screen.getByRole('button', { name: 'Move to INBOX' })).getByText(
        'INBOX',
        { includeHiddenElements: true },
      ),
    ).toBeOnTheScreen();
    expect(
      within(
        screen.getByRole('button', { name: 'Move to INBOX / Taxes' }),
      ).getByText('Taxes', { includeHiddenElements: true }),
    ).toBeOnTheScreen();
    const sheet = within(screen.getByTestId('move-sheet'));
    // Equal display names must not attach a custom folder's child to the system Inbox.
    const rows = sheet.getAllByRole('button');
    expect(
      rows.indexOf(sheet.getByRole('button', { name: 'Move to Inbox' })),
    ).toBeLessThan(
      rows.indexOf(
        sheet.getByRole('button', { name: 'Move to Inbox / Statements' }),
      ),
    );
    // Back lists only this account, since mail moves within it; Cancel moves nothing.
    await fireEvent.press(sheet.getByRole('button', { name: 'Back' }));
    expect(sheet.getByRole('header', { name: 'Accounts' })).toBeVisible();
    await fireEvent.press(
      sheet.getByRole('button', { name: 'casey@example.invalid' }),
    );
    expect(
      sheet.getByRole('header', { name: 'casey@example.invalid' }),
    ).toBeVisible();
    await fireEvent.press(sheet.getByRole('button', { name: 'Back' }));
    await fireEvent.press(sheet.getByRole('button', { name: 'Cancel' }));
    expect(screen.queryByTestId('move-sheet')).toBeNull();
    expect(graph.folderOf(plans)).toBe('inbox');
    await fireEvent.press(screen.getByRole('button', { name: 'Folders' }));
    await act(async () => {
      await fireEvent.press(
        screen.getByRole('button', { name: 'Move to Travel' }),
      );
    });
    expect(graph.folderOf(plans)).toBe(travel);
    expect(screen.getByText('Moved: “Garden plans”.')).toBeVisible();
    await act(async () => {
      await fireEvent.press(screen.getByRole('button', { name: 'Undo' }));
    });
    expect(graph.folderOf(plans)).toBe('inbox');

    // Copy names Microsoft, not Gmail.
    graph.purge(gone);
    await act(async () => {
      await fireEvent(
        screen.getByRole('button', { name: 'Unread. Rowan Hale. Old notes' }),
        'accessibilityAction',
        { nativeEvent: { actionName: 'read' } },
      );
    });
    expect(
      screen.getByRole('alert', {
        name: 'Microsoft could not mark as read “Old notes”. The Inbox shows it as Microsoft has it.',
      }),
    ).toBeVisible();
  });

  it('names the exhausted action and resolves it through Retry and Discard controls', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail({ messages: 1 });
    const connected = await renderConnected(gmail.native);
    const store = connected.store();
    const target = connectedMessage(store);
    gmail.failModify(
      ...Array.from({ length: 5 }, () => ({ code: 'unavailable' })),
    );
    await act(async () => {
      await store.organize(target, gmailAction.star);
    });
    for (let attempt = 0; attempt < 4; attempt += 1) {
      await act(store.load);
    }
    expect(
      screen.getByText(
        /request to star “Synthetic message 0” after five attempts/u,
      ),
    ).toBeVisible();
    // The change's Try Again comes before the sync status's for the unreachable mailbox.
    const change = screen.getAllByRole('button', { name: 'Try Again' }).at(0);
    ok(change);
    await act(async () => {
      await fireEvent.press(change);
    });
    await waitFor(() => {
      expect(gmail.labelsOf(target.id)).toContain('STARRED');
    });
    expect(screen.queryByRole('button', { name: 'Try Again' })).toBeNull();
    gmail.failModify(
      ...Array.from({ length: 5 }, () => ({ code: 'unavailable' })),
    );
    const starred = connectedMessage(store);
    await act(async () => {
      await store.organize(starred, gmailAction.unstar);
    });
    for (let attempt = 0; attempt < 4; attempt += 1) {
      await act(store.load);
    }
    await act(async () => {
      await fireEvent.press(
        screen.getByRole('button', { name: 'Discard Change' }),
      );
    });
    await waitFor(() => {
      expect(
        screen.queryByRole('button', { name: 'Discard Change' }),
      ).toBeNull();
    });
    expect(gmail.labelsOf(target.id)).toContain('STARRED');
  });

  it('hands a device found removed while organizing to the account page explanation', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail({ address: 'alex@example.invalid' });
    gmail.deliver({
      from: 'Oliver Park <oliver@example.invalid>',
      subject: 'Saturday, by the river?',
    });
    const { synthetic } = await renderConnected(gmail.native);
    const row = await screen.findByRole('button', {
      name: 'Unread. Oliver Park. Saturday, by the river?. Attachment',
    });
    // Native code purges this device when the write's Trusted Device check finds it removed.
    await synthetic.vault.purge('revoked');
    gmail.failModify({ code: 'mailbox-revoked' });
    await act(async () => {
      await fireEvent(row, 'accessibilityAction', {
        nativeEvent: { actionName: 'archive' },
      });
    });
    await expect(
      screen.findByText('This device was removed'),
    ).resolves.toBeVisible();
    expect(screen.queryByText('Saturday, by the river?')).toBeNull();
    expect(screen.queryByText(/can’t be shown\. It has been kept/u)).toBeNull();
  });

  it('reads message bodies from Gmail or this device and opens links only after confirmation', async () => {
    expect.hasAssertions();
    const openURL = jest.spyOn(Linking, 'openURL').mockResolvedValue(undefined);
    const gmail = createSyntheticGmail();
    gmail.deliver({
      from: 'Maya Chen <maya@example.invalid>',
      subject: 'Garden plan',
      content: {
        html: '<p>See <a href="https://example.invalid/plan">the plan</a>.</p><img src="https://example.invalid/pixel.gif">',
      },
    });
    const store = createInboxStore(gmail.native);
    const mailboxes = singleMailbox(store, alex);
    function Journey() {
      const [selected, setSelected] = useState<Selection>();
      return (
        <InboxProvider mailboxes={mailboxes}>
          <Inbox
            onSelect={setSelected}
            selected={selected}
          />
          <MessageDetail
            id={selected?.id}
            mailbox={selected?.mailbox}
          />
        </InboxProvider>
      );
    }
    await render(<Journey />);
    await fireEvent.press(
      await screen.findByRole('button', { name: /Garden plan/u }),
    );
    // The sanitized document renders in an isolated WebKit view, hidden until measured.
    const webview = await screen.findByTestId('message-webview');
    expect(webview.props).toMatchObject({
      javaScriptEnabled: false,
      incognito: true,
      allowsLinkPreview: false,
      cacheEnabled: false,
      originWhitelist: ['*'],
      setSupportMultipleWindows: false,
    });
    expect(webview.props.source.html).toContain("default-src 'none'");
    expect(screen.getByLabelText('Opening message')).toBeVisible();
    await act(async () => {
      fireEvent(webview, 'contentSizeChange', {
        nativeEvent: { contentSize: { width: 320, height: 480 } },
      });
      await Promise.resolve();
    });
    expect(screen.queryByLabelText('Opening message')).toBeNull();
    expect(webview.props).toMatchObject({ scrollEnabled: false });
    // Content wider than its view, such as unwrappable text, scrolls sideways instead of being
    // clipped, even when WebKit measures it before the view's first layout; without bounce, the
    // normal-height document stays pinned to the reader's scroll.
    await act(async () => {
      fireEvent(webview, 'contentSizeChange', {
        nativeEvent: { contentSize: { width: 686, height: 480 } },
      });
      await Promise.resolve();
    });
    expect(webview.props).toMatchObject({ scrollEnabled: false });
    await act(async () => {
      fireEvent(webview, 'layout', { nativeEvent: { layout: { width: 320 } } });
      await Promise.resolve();
    });
    expect(webview.props).toMatchObject({
      scrollEnabled: true,
      bounces: false,
    });
    // The remote image waits for consent, which the notice explains before offering to load it.
    expect(
      screen.getByText(
        'Images in this message are not loaded. Loading them shows the sender your device’s IP address and when you opened this message.',
      ),
    ).toBeVisible();
    expect(screen.getByRole('button', { name: 'Load Images' })).toBeVisible();
    // Only the app's own initial document loads; a chosen link is cancelled and confirmed.
    expect(
      webview.props.onShouldStartLoadWithRequest({
        url: 'about:blank',
        navigationType: 'other',
      }),
    ).toBe(true);
    let started: unknown = undefined;
    await act(async () => {
      started = webview.props.onShouldStartLoadWithRequest({
        url: 'about:blank#unwired-link-0',
        navigationType: 'click',
      });
      await Promise.resolve();
    });
    expect([started]).toStrictEqual([false]);
    expect(screen.getByText('Open this link in your browser?')).toBeVisible();
    expect(screen.getByText('https://example.invalid/plan')).toBeVisible();
    expect(openURL).not.toHaveBeenCalled();
    await fireEvent.press(screen.getByRole('button', { name: 'Open Link' }));
    expect(openURL).toHaveBeenCalledWith('https://example.invalid/plan');
    expect(screen.queryByText('Open this link in your browser?')).toBeNull();
    // Keyboard access reaches the same confirmation.
    const keyboardLink = screen.getByRole('link', {
      name: 'the plan',
    });
    await fireEvent.press(keyboardLink);
    expect(screen.getByText('Open this link in your browser?')).toBeVisible();
    await fireEvent.press(screen.getByRole('button', { name: 'Cancel' }));
    // Its context menu opens the same confirmation, or copies the destination.
    const linkMenu = contextMenuOf(keyboardLink);
    expect(menuSections(linkMenu)).toStrictEqual([['Open Link', 'Copy Link']]);
    await chooseFromMenu(linkMenu, 'Copy Link');
    expect(setStringAsync).toHaveBeenLastCalledWith(
      'https://example.invalid/plan',
    );
    await chooseFromMenu(linkMenu, 'Open Link');
    expect(screen.getByText('Open this link in your browser?')).toBeVisible();
    expect(openURL.mock.calls).toStrictEqual([
      ['https://example.invalid/plan'],
    ]);
    await fireEvent.press(screen.getByRole('button', { name: 'Cancel' }));
    // A WebKit failure falls back to the readable text, never to unsanitized HTML.
    await act(async () => {
      fireEvent(webview, 'error', { nativeEvent: {} });
      await Promise.resolve();
    });
    expect(screen.queryByTestId('message-webview')).toBeNull();
    // The readable text's link and its keyboard control share the link's name.
    expect(screen.getAllByRole('link', { name: 'the plan' })).toHaveLength(2);

    // Without Gmail, a saved body still opens and another one says it needs downloading.
    gmail.deliver({ subject: 'Not downloaded yet' });
    await act(store.load);
    // Opening it also tries to send its read change.
    gmail.fail(
      { code: 'unavailable' },
      { code: 'unavailable' },
      { code: 'unavailable' },
    );
    await fireEvent.press(
      screen.getByRole('button', { name: /Not downloaded yet/u }),
    );
    await expect(
      screen.findByText(
        'It’s still in Gmail. Check your connection, then try again.',
      ),
    ).resolves.toBeVisible();
    await fireEvent.press(screen.getByRole('button', { name: /Garden plan/u }));
    await expect(
      screen.findByTestId('message-webview'),
    ).resolves.toBeOnTheScreen();
    await fireEvent.press(
      screen.getByRole('button', { name: /Not downloaded yet/u }),
    );
    // The reader's Try Again follows the list notice's.
    const reader = screen.getAllByRole('button', { name: 'Try Again' }).at(-1);
    ok(reader);
    await act(async () => {
      await fireEvent.press(reader);
    });
    await expect(screen.findByText('Synthetic body.')).resolves.toBeVisible();

    // A queued confirmation must not hand off the previous owner's destination.
    await fireEvent.press(screen.getByRole('button', { name: /Garden plan/u }));
    await fireEvent.press(screen.getByRole('link', { name: 'the plan' }));
    const previousOwnerConfirmation = screen.getByRole('button', {
      name: 'Open Link',
    });
    openURL.mockClear();
    await act(async () => {
      store.forget();
      await fireEvent.press(previousOwnerConfirmation);
    });
    expect(openURL).not.toHaveBeenCalled();

    // Input queued for one message and delivered after another opens reveals nothing, and a
    // confirmation hides when its message is replaced.
    await act(store.load);
    await fireEvent.press(
      await screen.findByRole('button', { name: /Garden plan/u }),
    );
    const gardenView = await screen.findByTestId('message-webview');
    const queuedChoice = gardenView.props.onShouldStartLoadWithRequest;
    await fireEvent.press(
      await screen.findByRole('link', { name: 'the plan' }),
    );
    expect(screen.getByText('https://example.invalid/plan')).toBeVisible();
    await fireEvent.press(
      screen.getByRole('button', { name: /Not downloaded yet/u }),
    );
    await expect(screen.findByText('Synthetic body.')).resolves.toBeVisible();
    expect(screen.queryByText('https://example.invalid/plan')).toBeNull();
    await act(async () => {
      queuedChoice({
        url: 'about:blank#unwired-link-0',
        navigationType: 'click',
      });
      await Promise.resolve();
    });
    expect(screen.queryByText('Open this link in your browser?')).toBeNull();
    expect(screen.queryByText('https://example.invalid/plan')).toBeNull();
  });

  it('explains a deceptive link and offers copying it instead of opening it', async () => {
    expect.hasAssertions();
    const openURL = jest.spyOn(Linking, 'openURL').mockResolvedValue(undefined);
    const copy = jest.mocked(setStringAsync).mockResolvedValue(true);
    const gmail = createSyntheticGmail();
    const id = gmail.deliver({
      subject: 'Account notice',
      content: {
        html: '<p>Sign in at <a href="https://PHISH.invalid:443">https://bank.invalid</a></p>',
      },
    });
    const store = createInboxStore(gmail.native);
    await render(
      <InboxProvider mailboxes={singleMailbox(store, alex)}>
        <MessageDetail
          id={id}
          mailbox={alex}
        />
      </InboxProvider>,
    );
    await act(store.load);
    const webview = await screen.findByTestId('message-webview');
    await act(async () => {
      webview.props.onShouldStartLoadWithRequest({
        url: 'about:blank#unwired-link-0',
        navigationType: 'click',
      });
      await Promise.resolve();
    });
    // The system alert's message lists every warning above the full destination.
    expect(
      within(screen.getByTestId('link-confirmation')).getByRole('header', {
        name: 'This link may not be what it seems',
      }),
    ).toBeVisible();
    expect(
      screen.getByText(
        'Check this link before opening it:\n• The link text shows a different address.\n\nhttps://PHISH.invalid:443',
      ),
    ).toBeVisible();
    expect(screen.queryByRole('button', { name: 'Open Link' })).toBeNull();
    await fireEvent.press(screen.getByRole('button', { name: 'Copy Link' }));
    expect(copy).toHaveBeenCalledWith('https://PHISH.invalid:443');
    expect(openURL).not.toHaveBeenCalled();
  });
  /* oxlint-enable vitest/max-expects */
});

// The title the system navigation bar shows over the pushed Settings page, once it is pushed.
const pushedSettings = async () => {
  const page = await screen.findByTestId('settings-destination');
  const bar = page.children.find(
    (child) => typeof child !== 'string' && child.props.title !== undefined,
  );
  return typeof bar === 'string' ? undefined : bar?.props.title;
};

// A message the connected Inbox lists, as the reader's actions receive it.
const listedMessage = (
  store: ReturnType<Awaited<ReturnType<typeof renderConnected>>['store']>,
  id: string,
) => {
  const state = store.getSnapshot();
  const message =
    state.kind === 'ready'
      ? state.messages.find((item) => item.id === id)
      : undefined;
  if (message === undefined) {
    throw new Error(`Expected ${id} to be listed`);
  }
  return message;
};

describe('scroll position', () => {
  // A scroll event at offset y in a 2000 pt list showing 800 pt.
  const at = (y: number) => ({
    nativeEvent: {
      contentOffset: { x: 0, y },
      contentSize: { width: 390, height: 2000 },
      layoutMeasurement: { width: 390, height: 800 },
    },
  });

  it('lets new mail appear above once scrolling stops at the top, though no scroll event reported it (#3689)', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail({ address: 'alex@example.invalid' });
    gmail.deliver({ subject: 'Lunch on Friday' });
    await renderConnected(gmail.native);
    await screen.findByRole('button', { name: /Lunch on Friday/u });
    const list = () => screen.getByLabelText('Inbox messages');
    // Whether synchronization keeps the topmost visible row in place, rather than showing new mail
    // above it.
    const kept = () =>
      (list().props as { maintainVisibleContentPosition?: object })
        .maintainVisibleContentPosition !== undefined;

    const states = [];
    for (const [event, y] of [
      ['scroll', 40],
      ['momentumScrollEnd', 0],
      ['scroll', 40],
      ['scrollEndDrag', 0],
      ['scroll', 40],
      ['scrollToTop', 0],
    ] as const) {
      await fireEvent(list(), event, at(y));
      states.push(kept());
    }

    expect(states).toStrictEqual([true, false, true, false, true, false]);
  });

  it('shows older mail once scrolling stops at the end, though no scroll event reported it (#3689)', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail({ address: 'alex@example.invalid' });
    for (const index of Array.from({ length: 220 }, (_, at) => at)) {
      gmail.deliver({ subject: `Message ${index}` });
    }
    // Older mail below the cached messages is read from the stored history, a segment at a time.
    const read = jest.fn(gmail.native.openMailboxSegment);
    await renderConnected({ ...gmail.native, openMailboxSegment: read });
    await screen.findByRole('button', { name: /Message 219/u });
    const list = screen.getByLabelText('Inbox messages');

    const before = read.mock.calls.length;
    await fireEvent(list, 'momentumScrollEnd', at(1200));

    await waitFor(() => {
      expect(read.mock.calls.length).toBeGreaterThan(before);
    });
  });
});

// The palette's Archive for the open message, listed before Go To's Archive.
const messageArchive = () =>
  openedPalette().getAllByRole('button', { name: 'Archive' })[0]!;

describe('command palette', () => {
  it('opens by swipe and accessibility action while search replaces the Inbox heading', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail({ address: 'alex@example.invalid' });
    gmail.deliver({
      from: 'Oliver Park <oliver@example.invalid>',
      subject: 'Saturday, by the river?',
    });
    await renderConnected(gmail.native);
    const field = await screen.findByLabelText('Search senders and subjects');
    await act(async () => {
      await fireEvent(field, 'focus');
    });
    expect(screen.queryByRole('header', { name: 'Inbox' })).toBeNull();
    await fireEvent(field, 'touchStart', {
      nativeEvent: { pageX: 10, pageY: 10 },
    });
    await expect(
      fireEvent(field, 'moveShouldSetResponder', {
        nativeEvent: { pageX: 14, pageY: 60 },
      }),
    ).resolves.toBe(true);
    await fireEvent(field, 'responderGrant');
    expect(
      openedPalette().getByRole('button', { name: 'Search Mail' }),
    ).toBeVisible();
    await fireEvent.press(
      openedPalette().getByRole('button', { name: 'Cancel' }),
    );
    await openPalette(field);
    expect(
      openedPalette().getByRole('button', { name: 'Search Mail' }),
    ).toBeVisible();
  });

  it('keeps the search field palette action when private storage locks', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail({ address: 'alex@example.invalid' });
    const connected = await renderConnected(gmail.native);
    const field = await screen.findByLabelText('Search senders and subjects');
    await act(async () => {
      await fireEvent(field, 'focus');
    });
    gmail.failOpen('locked');
    await act(async () => {
      await connected.store().load();
    });
    await openPalette(screen.getByLabelText('Search senders and subjects'));
    expect(
      openedPalette().getByRole('button', { name: 'Cancel' }),
    ).toBeVisible();
  });

  /* oxlint-disable vitest/max-expects -- One journey proves each entry, the fixed order, narrowing and the picker. */
  it('lists contextual commands first, narrows by typing and moves the open message from its picker', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail({ address: 'alex@example.invalid' });
    const travel = gmail.createLabel('Travel');
    const oliver = gmail.deliver({
      from: 'Oliver Park <oliver@example.invalid>',
      subject: 'Saturday, by the river?',
    });
    await renderConnected(gmail.native);
    const row = await screen.findByRole('button', {
      name: 'Unread. Oliver Park. Saturday, by the river?. Attachment',
    });
    // Nothing open: the mail commands stay listed, disabled, with the reason.
    await openPalette(screen.getByRole('header', { name: 'Inbox' }));
    expect(
      openedPalette().getByRole('button', {
        name: 'Reply. Select a Thread',
      }),
    ).toBeDisabled();
    expect(
      openedPalette().getByRole('button', { name: 'Search Mail' }),
    ).toBeVisible();
    await fireEvent.press(
      openedPalette().getByRole('button', { name: 'Cancel' }),
    );
    expect(screen.queryByPlaceholderText('Type a command')).toBeNull();

    // A downward swipe on the reader's header opens it for the open message, once the reader
    // offers its labels.
    await fireEvent.press(row);
    const subject = await screen.findByRole('header', {
      name: 'Saturday, by the river?',
    });
    await screen.findByRole('button', { name: 'Folders' });
    await fireEvent(subject, 'touchStart', {
      nativeEvent: { pageX: 10, pageY: 10 },
    });
    await expect(
      fireEvent(subject, 'moveShouldSetResponder', {
        nativeEvent: { pageX: 14, pageY: 60 },
      }),
    ).resolves.toBe(true);
    await fireEvent(subject, 'responderGrant');
    const headers = openedPalette()
      .getAllByRole('header')
      .map((item) => String(item.props.children));
    expect(
      headers.indexOf('Selected Message · Saturday, by the river?'),
    ).toBeLessThan(headers.indexOf('App'));
    expect(headers.indexOf('App')).toBeLessThan(headers.indexOf('Go To'));
    const input = screen.getByPlaceholderText('Type a command');
    await fireEvent.changeText(input, 'arch');
    expect(messageArchive()).toBeVisible();
    expect(openedPalette().queryByRole('button', { name: 'Reply' })).toBeNull();
    await fireEvent.changeText(input, '');

    // Move to… chooses inside the palette; Back returns; nothing moves until chosen.
    await fireEvent.press(
      openedPalette().getByRole('button', { name: 'Move to…' }),
    );
    expect(openedPalette().getByText('Move 1 message')).toBeVisible();
    await fireEvent.press(
      openedPalette().getByRole('button', { name: 'Back to commands' }),
    );
    expect(openedPalette().queryByText('Move 1 message')).toBeNull();
    expect(gmail.labelsOf(oliver)).toContain('INBOX');
    await fireEvent.press(
      openedPalette().getByRole('button', { name: 'Move to…' }),
    );
    await fireEvent.changeText(
      screen.getByPlaceholderText('Choose a folder'),
      'tra',
    );
    await act(async () => {
      await fireEvent.press(
        openedPalette().getByRole('button', { name: 'Travel' }),
      );
    });
    expect(gmail.labelsOf(oliver)).toContain(travel);
    expect(gmail.labelsOf(oliver)).not.toContain('INBOX');
    expect(screen.queryByPlaceholderText('Type a command')).toBeNull();
    expect(screen.queryByText('Saturday, by the river?')).toBeNull();
  });

  it('mounts only the first folders of a long folder choice in the palette, and its query reaches the rest', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail({ address: 'alex@example.invalid' });
    const labels = Array.from({ length: 60 }, (_, index) =>
      gmail.createLabel(`Project ${index}`),
    );
    const oliver = gmail.deliver({
      from: 'Oliver Park <oliver@example.invalid>',
      subject: 'Saturday, by the river?',
    });
    await renderConnected(gmail.native);
    await fireEvent.press(
      await screen.findByRole('button', {
        name: 'Unread. Oliver Park. Saturday, by the river?. Attachment',
      }),
    );
    await screen.findByRole('button', { name: 'Folders' });
    await openPalette(
      await screen.findByRole('header', { name: 'Saturday, by the river?' }),
    );
    await fireEvent.press(
      openedPalette().getByRole('button', { name: 'Move to…' }),
    );
    expect(
      openedPalette().getByRole('button', { name: 'Project 0' }),
    ).toBeVisible();
    expect(
      openedPalette().queryByRole('button', { name: 'Project 59' }),
    ).toBeNull();
    await fireEvent.changeText(
      screen.getByPlaceholderText('Choose a folder'),
      'project 59',
    );
    await act(async () => {
      await fireEvent.press(
        openedPalette().getByRole('button', { name: 'Project 59' }),
      );
    });
    expect(gmail.labelsOf(oliver)).toContain(labels[59]);
    expect(gmail.labelsOf(oliver)).not.toContain('INBOX');
  });

  it('leaves the folder choice, then closes the palette, with a hardware Escape', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail({ address: 'alex@example.invalid' });
    gmail.createLabel('Travel');
    const oliver = gmail.deliver({
      from: 'Oliver Park <oliver@example.invalid>',
      subject: 'Saturday, by the river?',
    });
    await renderConnected(gmail.native);
    await fireEvent.press(
      await screen.findByRole('button', {
        name: 'Unread. Oliver Park. Saturday, by the river?. Attachment',
      }),
    );
    await screen.findByRole('button', { name: 'Folders' });
    await openPalette(
      await screen.findByRole('header', { name: 'Saturday, by the river?' }),
    );
    const escape = async (field: string) => {
      const keys = arrowKeysAround(screen.getByPlaceholderText(field));
      expect(keys.props.escape).toBe(true);
      await act(() => {
        keys.props.onEscape();
      });
    };
    await fireEvent.press(
      openedPalette().getByRole('button', { name: 'Move to…' }),
    );
    await escape('Choose a folder');
    expect(openedPalette().queryByText('Move 1 message')).toBeNull();
    expect(screen.getByPlaceholderText('Type a command')).toBeVisible();
    await escape('Type a command');
    expect(screen.queryByPlaceholderText('Type a command')).toBeNull();
    expect(gmail.labelsOf(oliver)).toContain('INBOX');
  });

  it('moves the highlight with a hardware Up and Down Arrow, and Return runs or chooses the highlighted row', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail({ address: 'alex@example.invalid' });
    gmail.createLabel('Travel');
    const work = gmail.createLabel('Work');
    const oliver = gmail.deliver({
      from: 'Oliver Park <oliver@example.invalid>',
      subject: 'Saturday, by the river?',
    });
    await renderConnected(gmail.native);
    await fireEvent.press(
      await screen.findByRole('button', {
        name: 'Unread. Oliver Park. Saturday, by the river?. Attachment',
      }),
    );
    await screen.findByRole('button', { name: 'Folders' });
    await openPalette(
      await screen.findByRole('header', { name: 'Saturday, by the river?' }),
    );
    const press = async (field: string, ...arrows: readonly string[]) => {
      const keys = arrowKeysAround(screen.getByPlaceholderText(field));
      expect(keys.props.enabled).toBe(true);
      for (const key of arrows) {
        await act(() => {
          keys.props.onArrow({ nativeEvent: { key } });
        });
      }
    };
    const enter = async (field: string) => {
      await act(async () => {
        await fireEvent(screen.getByPlaceholderText(field), 'submitEditing');
      });
    };
    // Reply and Forward are unavailable, so Archive is first: Up stays there, three Downs pass
    // Delete and Move to…, and Up comes back to Move to….
    await press(
      'Type a command',
      'ArrowUp',
      'ArrowDown',
      'ArrowDown',
      'ArrowDown',
      'ArrowUp',
    );
    await enter('Type a command');
    expect(screen.getByPlaceholderText('Choose a folder')).toBeVisible();
    // Going back highlights the first command again, wherever the picker's highlight was.
    await press('Choose a folder', 'ArrowDown');
    await act(() => {
      arrowKeysAround(
        screen.getByPlaceholderText('Choose a folder'),
      ).props.onEscape();
    });
    await press('Type a command', 'ArrowDown', 'ArrowDown');
    await enter('Type a command');
    expect(screen.getByPlaceholderText('Choose a folder')).toBeVisible();
    // Typing highlights the first match again: "file" finds Archive, Move to… and Search.
    await act(() => {
      arrowKeysAround(
        screen.getByPlaceholderText('Choose a folder'),
      ).props.onEscape();
    });
    await press('Type a command', 'ArrowDown', 'ArrowDown', 'ArrowDown');
    await fireEvent.changeText(
      screen.getByPlaceholderText('Type a command'),
      'file',
    );
    await press('Type a command', 'ArrowDown');
    await enter('Type a command');
    expect(gmail.labelsOf(oliver)).toContain('INBOX');
    // Travel, then Work, where Down stops at the last folder.
    await press('Choose a folder', 'ArrowDown', 'ArrowDown');
    await enter('Choose a folder');
    expect(gmail.labelsOf(oliver)).toContain(work);
    expect(gmail.labelsOf(oliver)).not.toContain('INBOX');
  });

  it('never runs a command on a message that left the reader after the palette opened', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail({ address: 'alex@example.invalid' });
    const lisbon = gmail.deliver({ subject: 'Tickets for Lisbon' });
    const oliver = gmail.deliver({
      from: 'Oliver Park <oliver@example.invalid>',
      subject: 'Saturday, by the river?',
    });
    const connected = await renderConnected(gmail.native);
    await fireEvent.press(
      await screen.findByRole('button', {
        name: 'Unread. Oliver Park. Saturday, by the river?. Attachment',
      }),
    );
    await openPalette(
      await screen.findByRole('header', { name: 'Saturday, by the river?' }),
    );
    expect(messageArchive()).toBeEnabled();
    // Meanwhile the message is archived elsewhere and the reader closes.
    const store = connected.store();
    await act(async () => {
      await store.organize(listedMessage(store, oliver), gmailAction.archive);
    });
    expect(screen.queryByText('oliver@example.invalid')).toBeNull();
    const organize = jest.spyOn(store, 'organize');
    await fireEvent.press(messageArchive());
    expect(
      openedPalette().getByRole('button', {
        name: 'Archive. No longer available',
      }),
    ).toBeDisabled();
    expect(organize).not.toHaveBeenCalled();
    expect(gmail.labelsOf(lisbon)).toContain('INBOX');
    expect(screen.getByPlaceholderText('Type a command')).toBeVisible();
  });

  it('leaves the reader before Search Mail focuses the Inbox search field', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail({ address: 'alex@example.invalid' });
    gmail.deliver({
      from: 'Oliver Park <oliver@example.invalid>',
      subject: 'Saturday, by the river?',
    });
    await renderConnected(gmail.native);
    await fireEvent.press(
      await screen.findByRole('button', {
        name: 'Unread. Oliver Park. Saturday, by the river?. Attachment',
      }),
    );
    await openPalette(
      await screen.findByRole('header', { name: 'Saturday, by the river?' }),
    );
    await act(async () => {
      await fireEvent.press(
        openedPalette().getByRole('button', { name: 'Search Mail' }),
      );
    });
    expect(screen.queryByPlaceholderText('Type a command')).toBeNull();
    expect(screen.queryByText('oliver@example.invalid')).toBeNull();
    expect(screen.getByRole('search')).toBeVisible();
  });

  it('leaves the reader before Go To a Unified Mailbox shows it', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail({ address: 'alex@example.invalid' });
    gmail.deliver({
      from: 'Oliver Park <oliver@example.invalid>',
      subject: 'Saturday, by the river?',
    });
    await renderConnected(gmail.native);
    await fireEvent.press(
      await screen.findByRole('button', {
        name: 'Unread. Oliver Park. Saturday, by the river?. Attachment',
      }),
    );
    await openPalette(
      await screen.findByRole('header', { name: 'Saturday, by the river?' }),
    );
    await act(async () => {
      await fireEvent.press(
        openedPalette().getByRole('button', { name: 'Sent' }),
      );
    });
    expect(screen.queryByText('oliver@example.invalid')).toBeNull();
    expect(
      screen.getByRole('button', { name: 'Sent. In All Mailboxes' }),
    ).toBeSelected();
  });

  it('keeps the reader beside the list when Go To shows a Unified Mailbox in a regular-width window', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail({ address: 'alex@example.invalid' });
    gmail.deliver({
      from: 'Oliver Park <oliver@example.invalid>',
      subject: 'Saturday, by the river?',
    });
    await renderConnected(gmail.native, 'gmail', {
      windowBar: createWindowBar(),
    });
    await fireEvent.press(
      await screen.findByRole('button', {
        name: 'Unread. Oliver Park. Saturday, by the river?. Attachment',
      }),
    );
    await openPalette(
      await screen.findByRole('header', { name: 'Saturday, by the river?' }),
    );
    await act(async () => {
      await fireEvent.press(
        openedPalette().getByRole('button', { name: 'Sent' }),
      );
    });
    expect(screen.getByText('oliver@example.invalid')).toBeVisible();
    expect(
      screen.getByRole('button', { name: 'Sent. In All Mailboxes' }),
    ).toBeSelected();
  });

  it('leaves the reader when Go To shows a Unified Mailbox behind the expanded composer', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail({ address: 'alex@example.invalid' });
    gmail.deliver({
      from: 'Oliver Park <oliver@example.invalid>',
      subject: 'Saturday, by the river?',
    });
    await renderConnected(gmail.native, 'gmail', {
      windowBar: createWindowBar(),
      covered: true,
    });
    await fireEvent.press(
      await screen.findByRole('button', {
        name: 'Unread. Oliver Park. Saturday, by the river?. Attachment',
      }),
    );
    await openPalette(
      await screen.findByRole('header', { name: 'Saturday, by the river?' }),
    );
    await act(async () => {
      await fireEvent.press(
        openedPalette().getByRole('button', { name: 'Sent' }),
      );
    });
    expect(screen.queryByText('oliver@example.invalid')).toBeNull();
    expect(
      screen.getByRole('button', { name: 'Sent. In All Mailboxes' }),
    ).toBeSelected();
  });

  it('shows All Inboxes with a hardware keyboard’s Command-1 and runs Search Mail with its Command-F', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail({ address: 'alex@example.invalid' });
    gmail.deliver({
      from: 'Oliver Park <oliver@example.invalid>',
      subject: 'Saturday, by the river?',
    });
    await renderConnected(gmail.native);
    const row = await screen.findByRole('button', {
      name: 'Unread. Oliver Park. Saturday, by the river?. Attachment',
    });
    const key = async (name: 'search' | 'allInboxes') => {
      await act(async () => {
        await screen
          .getByTestId('inbox-keys', { includeHiddenElements: true })
          .props.onInboxKey({ nativeEvent: { key: name } });
      });
    };
    await fireEvent.press(row);
    await openPalette(
      await screen.findByRole('header', { name: 'Saturday, by the river?' }),
    );
    // The open palette takes neither key.
    await key('allInboxes');
    await key('search');
    expect(openedPalette().getByRole('button', { name: 'Sent' })).toBeVisible();
    await act(async () => {
      await fireEvent.press(
        openedPalette().getByRole('button', { name: 'Sent' }),
      );
    });
    const sent = () =>
      screen.getByRole('button', { name: 'Sent. In All Mailboxes' });
    expect(sent()).toBeSelected();
    // Settings over the Inbox takes neither key: Sent stays shown behind it, with search closed.
    await act(async () => {
      await fireEvent.press(screen.getByRole('button', { name: 'Account' }));
    });
    await screen.findByRole('header', { name: 'Settings' });
    await key('allInboxes');
    await key('search');
    await act(async () => {
      await fireEvent.press(screen.getByRole('button', { name: 'Back' }));
    });
    expect(screen.queryByRole('header', { name: 'Settings' })).toBeNull();
    expect(sent()).toBeSelected();
    expect(screen.queryByRole('button', { name: 'Close Search' })).toBeNull();
    await key('allInboxes');
    expect(screen.getByRole('button', { name: 'All Inboxes' })).toBeSelected();
    await fireEvent.press(
      await screen.findByRole('button', {
        name: 'Oliver Park. Saturday, by the river?. Attachment',
      }),
    );
    await screen.findByText('oliver@example.invalid');
    // Command-F leaves the reader through the same checks as Search Mail, then opens search.
    await key('search');
    expect(screen.queryByText('oliver@example.invalid')).toBeNull();
    expect(screen.getByRole('search')).toBeVisible();
  });

  it('leaves the archive in place when iPhone’s reader covers the Undo toast and Command-Z is pressed', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail({ address: 'alex@example.invalid' });
    const lunch = gmail.deliver({
      from: 'Ana Kovač <ana@example.invalid>',
      subject: 'Lunch on Friday',
    });
    gmail.deliver({
      from: 'Oliver Park <oliver@example.invalid>',
      subject: 'Saturday, by the river?',
    });
    await renderConnected(gmail.native);
    const undoKey = async () => {
      await act(async () => {
        await screen
          .getByTestId('inbox-keys', { includeHiddenElements: true })
          .props.onInboxKey({ nativeEvent: { key: 'undo' } });
      });
    };
    await fireEvent.press(
      await screen.findByRole('button', { name: /Lunch on Friday/u }),
    );
    await act(async () => {
      await fireEvent.press(screen.getByRole('button', { name: 'Archive' }));
    });
    await waitFor(() => {
      expect(gmail.labelsOf(lunch)).not.toContain('INBOX');
    });
    // Another message's reader covers the toast, so Command-Z leaves the archive in place.
    await fireEvent.press(
      await screen.findByRole('button', { name: /Saturday, by the river\?/u }),
    );
    await screen.findByText('oliver@example.invalid');
    await undoKey();
    expect(gmail.labelsOf(lunch)).not.toContain('INBOX');
    // Back in the Inbox, through Command-1, the toast's Undo is in view again.
    await act(async () => {
      await screen
        .getByTestId('inbox-keys', { includeHiddenElements: true })
        .props.onInboxKey({ nativeEvent: { key: 'allInboxes' } });
    });
    expect(screen.queryByText('oliver@example.invalid')).toBeNull();
    await undoKey();
    await waitFor(() => {
      expect(gmail.labelsOf(lunch)).toContain('INBOX');
    });
  });

  it('navigates Settings from the account page, keeps the palette there and returns to the Inbox from it', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail({ address: 'alex@example.invalid' });
    gmail.deliver({
      from: 'Oliver Park <oliver@example.invalid>',
      subject: 'Saturday, by the river?',
    });
    await renderConnected(gmail.native);
    await screen.findByRole('button', {
      name: 'Unread. Oliver Park. Saturday, by the river?. Attachment',
    });
    const press = async (name: string) => {
      await act(async () => {
        await fireEvent.press(screen.getByRole('button', { name }));
      });
    };
    const destinations = [
      'Account & Devices',
      'Email Accounts',
      'Language',
      'Privacy & Data',
    ];
    // The account page opens on the list of Settings destinations.
    await press('Account');
    await expect(
      screen.findByRole('header', { name: 'Settings' }),
    ).resolves.toBeVisible();
    for (const name of destinations) {
      expect(screen.getByRole('button', { name })).toBeVisible();
    }
    expect(screen.getByRole('button', { name: 'Open Inbox' })).toBeVisible();
    // A destination pushes over the list, and the system Back returns to it.
    await press('Account & Devices');
    await expect(pushedSettings()).resolves.toBe('Account & Devices');
    expect(
      screen.getByText('alex@example.invalid is connected on this device.'),
    ).toBeVisible();
    expect(screen.queryByRole('button', { name: 'Email Accounts' })).toBeNull();
    expect(screen.getByRole('button', { name: 'Open Inbox' })).toBeVisible();
    await act(async () => {
      await fireEvent(screen.getByTestId('settings-destination'), 'dismissed', {
        nativeEvent: { dismissCount: 1 },
      });
    });
    expect(screen.getByRole('header', { name: 'Settings' })).toBeVisible();
    expect(screen.queryByTestId('settings-destination')).toBeNull();
    await press('Email Accounts');
    await expect(pushedSettings()).resolves.toBe('Email Accounts');
    expect(screen.getByRole('header', { name: 'Accounts' })).toBeVisible();
    // The pushed page's system title takes no palette swipe; the list's title keeps it.
    await act(async () => {
      await fireEvent(screen.getByTestId('settings-destination'), 'dismissed', {
        nativeEvent: { dismissCount: 1 },
      });
    });
    await openPalette(screen.getByRole('header', { name: 'Settings' }));
    expect(
      openedPalette().getByRole('button', {
        name: 'Reply. Select a Thread',
      }),
    ).toBeDisabled();
    await act(async () => {
      await fireEvent.press(
        openedPalette().getByRole('button', { name: 'Inbox' }),
      );
    });
    expect(screen.queryByPlaceholderText('Type a command')).toBeNull();
    expect(screen.queryByRole('header', { name: 'Settings' })).toBeNull();
    await expect(
      screen.findByRole('button', {
        name: 'Unread. Oliver Park. Saturday, by the river?. Attachment',
      }),
    ).resolves.toBeVisible();
    // The list's Back closes Settings over what it covered.
    await press('Account');
    await press('Back');
    expect(screen.queryByRole('header', { name: 'Settings' })).toBeNull();
    expect(
      screen.getByRole('button', {
        name: 'Unread. Oliver Park. Saturday, by the river?. Attachment',
      }),
    ).toBeVisible();
  });

  it('drops an open palette when the gate replaces the Inbox', async () => {
    expect.hasAssertions();
    const listenersBeforeRender = jest.mocked(AppState.addEventListener).mock
      .calls.length;
    const gmail = createSyntheticGmail({ address: 'alex@example.invalid' });
    const { synthetic } = await renderConnected(gmail.native);
    await openPalette(await screen.findByRole('header', { name: 'Inbox' }));
    expect(screen.getByPlaceholderText('Type a command')).toBeVisible();
    // Another device removed this one while the app was away with the palette open.
    await synthetic.vault.purge('revoked');
    await act(async () => {
      for (const [, activate] of jest
        .mocked(AppState.addEventListener)
        .mock.calls.slice(listenersBeforeRender)) {
        activate('active');
      }
      await Promise.resolve();
    });
    await expect(
      screen.findByRole('header', { name: 'Your mail,\non your devices.' }),
    ).resolves.toBeVisible();
    expect(screen.queryByPlaceholderText('Type a command')).toBeNull();
  });

  /* oxlint-enable vitest/max-expects */
});

describe('context menus', () => {
  it("offers a row's, the open message's and its sender's actions in their design order", async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail({ address: 'alex@example.invalid' });
    const travel = gmail.createLabel('Travel');
    const oliver = gmail.deliver({
      from: 'Oliver Park <oliver@example.invalid>',
      subject: 'Saturday, by the river?',
    });
    await renderConnected(gmail.native);
    const row = () =>
      screen.getByRole('button', { name: /Oliver Park\. Saturday/u });
    await screen.findByRole('button', { name: /Oliver Park\. Saturday/u });

    // A row offers its provider's actions, Delete last; Move to Spam stays a row action only.
    await waitFor(() => {
      const listed = contextMenuOf(row());
      expect(menuSections(listed)).toStrictEqual([
        ['Archive'],
        ['Mark as Read', 'Pin'],
        ['Delete'],
      ]);
    });
    // VoiceOver's row actions include Pin and Move to Spam but not the star, which only the
    // Command Palette offers (#2084).
    const rowActions: ReadonlyArray<{ name: string }> =
      row().props.accessibilityActions;
    expect(rowActions.map(({ name }) => name)).toStrictEqual([
      'pin',
      'read',
      'archive',
      'trash',
      'spam',
    ]);

    // The open message's header offers its reader's actions; its sender offers Copy Address,
    // Block Sender… and Block Domain….
    await fireEvent.press(row());
    await screen.findByRole('button', { name: 'Folders' });
    const sender = contextMenuOf(screen.getByText('oliver@example.invalid'));
    const message = contextMenuOf(sender);
    expect({
      sender: menuSections(sender),
      message: menuSections(message),
    }).toStrictEqual({
      sender: [['Copy Address'], ['Block Sender…', 'Block Domain…']],
      message: [
        ['Mark as Unread', 'Pin'],
        [['Move to…', ['Travel']], 'Delete'],
      ],
    });
    await chooseFromMenu(sender, 'Copy Address');
    expect(setStringAsync).toHaveBeenLastCalledWith('oliver@example.invalid');
    jest.mocked(setStringAsync).mockClear();
    await fireEvent(
      within(sender).getByText('Oliver Park'),
      'accessibilityAction',
      { nativeEvent: { actionName: 'copy' } },
    );
    expect(setStringAsync).toHaveBeenCalledWith('oliver@example.invalid');
    await chooseFromMenu(message, 'Move to…', 'Travel');
    expect({
      labels: gmail.labelsOf(oliver),
      shown: screen.queryByText('Saturday, by the river?') !== null,
    }).toStrictEqual({ labels: [travel], shown: false });
  });
});

describe('pinning', () => {
  const row = 'Oliver Park. Saturday, by the river?. Attachment';
  const replyRow = 'Oliver Park. Re: Saturday, by the river?. Attachment';

  // Pin storage on this device that refuses the next write while `storage.refusing`, and holds its
  // write numbered `storage.held.at` (counted in `storage.writes`) until `storage.held.until`.
  // `another` writes that storage without telling the app's Pins, as storage that was locked for
  // its read.
  function devicePins() {
    const saved = { revision: 0, document: null as string | null };
    const storage: {
      refusing: boolean;
      writes: number;
      held?: Readonly<{ at: number; until: Promise<void> }>;
    } = { refusing: false, writes: 0 };
    const opened: { pins?: Pins; another?: () => Pins } = {};
    const pinsFor = (registration: Registration) => {
      const native: NativePins = {
        openPins: () =>
          Promise.resolve({
            owner: ownerOf(registration.getSnapshot().snapshot),
            ...saved,
          }),
        commitPins: async (owner, revision, document) => {
          storage.writes += 1;
          if (storage.held?.at === storage.writes) {
            await storage.held.until;
          }
          if (storage.refusing) {
            storage.refusing = false;
            throw Object.assign(new Error('conflict'), { code: 'conflict' });
          }
          Object.assign(saved, { revision: revision + 1, document });
          return { owner, revision: saved.revision };
        },
      };
      opened.pins = createPins(native, registration);
      opened.another = () => createPins(native, registration);
      return opened.pins;
    };
    return { storage, pinsFor, opened };
  }

  // A Thread of two Gmail messages, its first open in the reader, with `devicePins` storage.
  async function openThread(
    options: Readonly<{ windowBar?: ReturnType<typeof createWindowBar> }> = {},
  ) {
    const gmail = createSyntheticGmail({ address: 'alex@example.invalid' });
    const first = gmail.deliver({
      from: 'Oliver Park <oliver@example.invalid>',
      subject: 'Saturday, by the river?',
      unread: false,
      at: Date.now() - 60_000,
    });
    const reply = gmail.deliver({
      from: 'Oliver Park <oliver@example.invalid>',
      subject: 'Re: Saturday, by the river?',
      unread: false,
      thread: first,
    });
    const { storage, pinsFor, opened } = devicePins();
    await renderConnected(gmail.native, 'gmail', { ...options, pinsFor });
    const { pins, another } = opened;
    ok(pins !== undefined && another !== undefined);
    await fireEvent.press(await screen.findByRole('button', { name: row }));
    await screen.findByRole('button', { name: 'Folders' });
    return { gmail, first, reply, pins, another, storage };
  }

  it('says when Pin storage refuses a Pin, and changes nothing', async () => {
    expect.hasAssertions();
    const failed = jest.spyOn(Alert, 'alert').mockReturnValue(undefined);
    const { pins, storage } = await openThread();
    storage.refusing = true;
    await chooseFromMenu(screen.getByLabelText('More'), 'Pin');
    await waitFor(() => {
      expect(failed).toHaveBeenCalledWith(
        'This Thread couldn’t be pinned',
        'The change wasn’t saved on this device, so nothing changed. Try again.',
        [{ text: 'OK' }],
      );
    });
    await expect(pins.pins([alex])).resolves.toStrictEqual([]);
    expect(screen.queryByRole('button', { name: `${row}. Pinned` })).toBeNull();
  });

  it('reads Pins again when the app becomes active', async () => {
    expect.hasAssertions();
    const listeners = jest.mocked(AppState.addEventListener).mock.calls.length;
    const { first, another } = await openThread();
    await act(async () => {
      await another().pin(alex, first);
    });
    expect(screen.queryByRole('button', { name: `${row}. Pinned` })).toBeNull();
    await act(async () => {
      for (const [, activate] of jest
        .mocked(AppState.addEventListener)
        .mock.calls.slice(listeners)) {
        activate('active');
      }
      await Promise.resolve();
    });
    await expect(
      screen.findByRole('button', { name: `${row}. Pinned` }),
    ).resolves.toBeVisible();
  });

  // Go To Pins, listed after Inbox and before Sent as Favorites lists them, shows Pins as its row
  // does: on iPhone it leaves the reader first; beside the list on iPad, the reader stays.
  it.each([
    { width: 'compact', options: {}, readerStays: false },
    {
      width: 'regular',
      options: { windowBar: createWindowBar() },
      readerStays: true,
    },
  ])(
    'goes to Pins from the Command Palette in a $width window',
    async ({ options, readerStays }) => {
      expect.hasAssertions();
      const { first, pins } = await openThread(options);
      await act(async () => {
        await pins.pin(alex, first);
      });
      await openPalette(
        await screen.findByRole('header', { name: 'Saturday, by the river?' }),
      );
      const commands = openedPalette()
        .getAllByRole('button')
        .map((item) => String(item.props.accessibilityLabel));
      const inbox = commands.indexOf('Inbox');
      expect(commands.slice(inbox, inbox + 3)).toStrictEqual([
        'Inbox',
        'Pins',
        'Sent',
      ]);
      await fireEvent.changeText(
        screen.getByPlaceholderText('Type a command'),
        'pinned',
      );
      await act(async () => {
        await fireEvent.press(
          openedPalette().getByRole('button', { name: 'Pins' }),
        );
      });
      expect(
        screen.getByRole('button', { name: 'Pins. In All Mailboxes' }),
      ).toBeSelected();
      await expect(
        screen.findByRole('button', {
          name: `${replyRow}. Pinned. In alex@example.invalid`,
        }),
      ).resolves.toBeVisible();
      expect(screen.queryByRole('button', { name: 'Folders' }) !== null).toBe(
        readerStays,
      );
    },
  );

  it('lists a Thread pinned while Pins is open, until it is unpinned', async () => {
    expect.hasAssertions();
    const { first, pins } = await openThread();
    await fireEvent.press(
      screen.getByRole('button', { name: 'Pins. In All Mailboxes' }),
    );
    expect(
      screen.getByRole('button', { name: 'Pins. In All Mailboxes' }),
    ).toBeSelected();
    await act(async () => {
      await pins.pin(alex, first);
    });
    // Each row names its mailbox, as in a Unified Mailbox.
    await expect(
      screen.findByRole('button', {
        name: `${replyRow}. Pinned. In alex@example.invalid`,
      }),
    ).resolves.toBeVisible();
    await act(async () => {
      await pins.unpin(alex, first);
    });
    await waitFor(() => {
      expect(
        screen.queryByRole('button', { name: /Saturday, by the river\?/u }),
      ).toBeNull();
    });
    expect(screen.getByText('Threads you pin will appear here.')).toBeVisible();
  });

  it('tells Pins that could not be read apart from no Pins', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail({ address: 'alex@example.invalid' });
    gmail.deliver({ subject: 'Lunch on Friday', unread: false });
    await renderConnected(gmail.native, 'gmail', {
      pinsFor: (registration) =>
        createPins(
          {
            openPins: () => Promise.reject(new Error('Storage is locked')),
            commitPins: () => Promise.reject(new Error('Storage is locked')),
          },
          registration,
        ),
    });
    await fireEvent.press(
      await screen.findByRole('button', { name: 'Pins. In All Mailboxes' }),
    );
    await expect(
      screen.findByText(
        'Pins couldn’t be read on this device. They’re read again when your mail next updates.',
      ),
    ).resolves.toBeVisible();
    expect({
      lunch: screen.queryByRole('button', { name: /Lunch on Friday/u }),
      empty: screen.queryByText('No Mail'),
    }).toStrictEqual({ lunch: null, empty: null });
  });

  it('pins a Thread from the reader without changing the provider', async () => {
    expect.hasAssertions();
    const { gmail, first, reply, pins } = await openThread();
    await chooseFromMenu(screen.getByLabelText('More'), 'Pin');
    // Both its messages show the marker, and the reader offers Unpin.
    await screen.findByRole('button', { name: `${replyRow}. Pinned` });
    expect(
      screen.getByRole('button', { name: `${row}. Pinned` }),
    ).toBeVisible();
    await expect(pins.pins([alex])).resolves.toMatchObject([
      { connection: alex, thread: first },
    ]);
    expect(menuSections(screen.getByLabelText('More'))[0]).toStrictEqual([
      'Unpin',
      'Mark as Unread',
      'Move to Spam',
      'Move to…',
    ]);
    // The provider's star and labels stay as they were.
    expect([...gmail.labelsOf(first), ...gmail.labelsOf(reply)]).not.toContain(
      'STARRED',
    );
  });

  it('unpins the whole Thread from one of its rows', async () => {
    expect.hasAssertions();
    const { first, pins } = await openThread();
    await act(async () => {
      await pins.pin(alex, first);
    });
    const pinnedReply = await screen.findByRole('button', {
      name: `${replyRow}. Pinned`,
    });
    expect(menuSections(contextMenuOf(pinnedReply))).toStrictEqual([
      ['Archive'],
      ['Mark as Unread', 'Unpin'],
      ['Delete'],
    ]);
    await chooseFromMenu(contextMenuOf(pinnedReply), 'Unpin');
    await expect(
      screen.findByRole('button', { name: row }),
    ).resolves.toBeVisible();
    expect(screen.getByRole('button', { name: replyRow })).toBeVisible();
    await expect(pins.pins([alex])).resolves.toStrictEqual([]);
  });

  it('pins the open message’s Thread from the Command Palette', async () => {
    expect.hasAssertions();
    await openThread();
    await openPalette(
      screen.getByRole('header', { name: 'Saturday, by the river?' }),
    );
    await act(async () => {
      await fireEvent.press(
        openedPalette().getByRole('button', { name: 'Pin' }),
      );
    });
    await expect(
      screen.findByRole('button', { name: `${row}. Pinned` }),
    ).resolves.toBeVisible();
  });

  // Lunch on Friday and Tickets for Lisbon, both selected beside iPad's reader, with `devicePins`
  // storage, after `before` has run on it; `rowsPinned` counts their rows that show a Pin.
  async function selectBesideReader(
    before: (pins: Pins, threads: readonly string[]) => Promise<unknown>,
  ) {
    const gmail = createSyntheticGmail({ address: 'alex@example.invalid' });
    const threads = [
      gmail.deliver({ subject: 'Lunch on Friday' }),
      gmail.deliver({ subject: 'Tickets for Lisbon' }),
    ];
    const { storage, pinsFor, opened } = devicePins();
    await renderConnected(gmail.native, 'gmail', {
      windowBar: createWindowBar(),
      pinsFor,
    });
    const { pins } = opened;
    ok(pins !== undefined);
    const subjects = [/Lunch on Friday/u, /Tickets for Lisbon/u] as const;
    await screen.findByRole('button', { name: subjects[0] });
    await act(async () => {
      await before(pins, threads);
    });
    await fireEvent.press(screen.getByRole('button', { name: 'Select' }));
    const pane = within(screen.getByTestId('selection-pane'));
    const pin = pane.getByRole('button', { name: /^(?:Pin|Unpin)$/u });
    const disabledBeforeSelecting = pin.props.accessibilityState?.disabled;
    for (const subject of subjects) {
      await fireEvent.press(screen.getByRole('button', { name: subject }));
    }
    const rowsPinned = () =>
      subjects.filter((subject) =>
        screen
          .getByRole('button', { name: subject })
          .props.accessibilityLabel.endsWith('. Pinned'),
      ).length;
    return { storage, pins, pane, disabledBeforeSelecting, rowsPinned };
  }

  it('pins the messages selected beside iPad’s reader, keeping those storage refused selected', async () => {
    expect.hasAssertions();
    const platform = jest.replaceProperty(
      jest.requireActual<{ ipad: typeof ipad }>('../src/inbox-styles.ts'),
      'ipad',
      true,
    );
    const failed = jest.spyOn(Alert, 'alert').mockReturnValue(undefined);
    try {
      const { storage, pins, pane, disabledBeforeSelecting, rowsPinned } =
        await selectBesideReader(() => Promise.resolve());
      // Pin follows Mark as Read, and waits for a selected message.
      expect({
        disabledBeforeSelecting,
        buttons: pane
          .getAllByRole('button')
          .map(({ props }) => props.accessibilityLabel),
      }).toStrictEqual({
        disabledBeforeSelecting: true,
        buttons: ['Mark as Read', 'Pin', 'Archive', 'Delete'],
      });

      // Storage refuses one Thread: its message stays selected and one alert counts it.
      storage.refusing = true;
      await act(async () => {
        await fireEvent.press(pane.getByRole('button', { name: 'Pin' }));
      });
      await waitFor(() => {
        expect(failed.mock.calls).toStrictEqual([
          [
            '1 Thread couldn’t be pinned',
            'That change wasn’t saved on this device; the other Threads changed. Try again.',
            [{ text: 'OK' }],
          ],
        ]);
      });
      expect([rowsPinned(), screen.getByText('1 of 2 selected')]).toStrictEqual(
        [1, expect.anything()],
      );

      // Pin again pins the rest and ends selecting.
      await act(async () => {
        await fireEvent.press(pane.getByRole('button', { name: 'Pin' }));
      });
      await waitFor(() => {
        expect([
          rowsPinned(),
          screen.queryByTestId('selection-pane'),
        ]).toStrictEqual([2, null]);
      });
      await expect(pins.pins([alex])).resolves.toHaveLength(2);
    } finally {
      failed.mockRestore();
      platform.restore();
    }
  });

  it('pins the messages selected beside iPad’s reader with a hardware keyboard’s Shift-L', async () => {
    expect.hasAssertions();
    const platform = jest.replaceProperty(
      jest.requireActual<{ ipad: typeof ipad }>('../src/inbox-styles.ts'),
      'ipad',
      true,
    );
    try {
      const { pins, rowsPinned } = await selectBesideReader(() =>
        Promise.resolve(),
      );
      await act(async () => {
        await screen
          .getByTestId('selection-organize-keys')
          .props.onOrganize({ nativeEvent: { kind: 'pin' } });
      });
      await waitFor(() => {
        expect([
          rowsPinned(),
          screen.queryByTestId('selection-pane'),
        ]).toStrictEqual([2, null]);
      });
      await expect(pins.pins([alex])).resolves.toHaveLength(2);
    } finally {
      platform.restore();
    }
  });

  it('unpins every Thread selected beside iPad’s reader, ignoring another press while it writes', async () => {
    expect.hasAssertions();
    const platform = jest.replaceProperty(
      jest.requireActual<{ ipad: typeof ipad }>('../src/inbox-styles.ts'),
      'ipad',
      true,
    );
    try {
      const { storage, pins, pane, rowsPinned } = await selectBesideReader(
        (stored, threads) =>
          stored.changeEach(
            threads.map((thread) => ({ connection: alex, thread })),
            false,
          ),
      );
      // Both Threads are pinned, so the pane offers Unpin. While its second write is pending, the
      // pane keeps Unpin and ignores another press.
      const { promise: until, resolve: release } =
        Promise.withResolvers<undefined>();
      storage.held = { at: storage.writes + 2, until };
      await act(async () => {
        await fireEvent.press(pane.getByRole('button', { name: 'Unpin' }));
      });
      await waitFor(() => {
        expect(rowsPinned()).toBe(1);
      });
      await act(async () => {
        await fireEvent.press(pane.getByRole('button', { name: 'Unpin' }));
      });
      expect(pane.queryByRole('button', { name: 'Pin' })).toBeNull();
      // Command-A with every message selected leaves the selection, and the pending Unpin, as they are.
      await act(async () => {
        await screen
          .getByTestId('selection-keys', { includeHiddenElements: true })
          .props.onSelectionKey({ nativeEvent: { key: 'selectAll' } });
      });
      await act(async () => {
        release(undefined);
        await until;
      });
      await waitFor(() => {
        expect([
          rowsPinned(),
          screen.queryByTestId('selection-pane'),
        ]).toStrictEqual([0, null]);
      });
      await expect(pins.pins([alex])).resolves.toStrictEqual([]);
    } finally {
      platform.restore();
    }
  });
});

describe('window bar', () => {
  // Bars, reader toasts and selection panes set their value on every render (#3660).
  it('notifies its subscribers only when the bar, reader notice or selection changes', () => {
    expect.hasAssertions();
    const windowBar = createWindowBar();
    const listener = jest.fn();
    windowBar.subscribe(listener);
    const content = <View testID="search" />;
    const toast = <View testID="saved" />;
    // Each setter is given a value twice; only the first call that changes it notifies.
    const notifications = (set: () => void) => {
      listener.mockClear();
      set();
      set();
      return listener.mock.calls.length;
    };
    expect([
      notifications(() => windowBar.show(null)),
      notifications(() => windowBar.showReaderNotice(null)),
      notifications(() => windowBar.showSelection(null)),
      notifications(() => windowBar.show(content)),
      notifications(() => windowBar.show(content, true)),
      notifications(() => windowBar.show(content, true, toast)),
      notifications(() => windowBar.showReaderNotice(toast)),
      notifications(() => windowBar.showSelection(toast)),
      notifications(() => windowBar.show(null)),
      notifications(() => windowBar.showReaderNotice(null)),
      notifications(() => windowBar.showSelection(null)),
    ]).toStrictEqual([0, 0, 0, 1, 1, 1, 1, 1, 1, 1, 1]);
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
