import type {
  MarkRead,
  NativeInboxPreferences,
} from '@private-email/mail-core/inbox-preferences';
import type { AppStateStatus } from 'react-native';

import { createInboxPreferences } from '@private-email/mail-core/inbox-preferences';
import { createInboxStore } from '@private-email/mail-core/inbox-store';
import { singleMailbox } from '@private-email/mail-core/mailboxes';
import { defaultProfile } from '@private-email/mail-core/registration';
import { createSyntheticGmail } from '@private-email/mail-core/testing/gmail-mailbox';
import {
  act,
  fireEvent,
  render,
  screen,
  within,
} from '@testing-library/react-native';
import { AccessibilityInfo, AppState, View } from 'react-native';

import { InboxProvider } from '../src/mailbox.tsx';
import {
  MarkReadSettings,
  ReadingPreferencesContext,
} from '../src/mark-read.tsx';
import { MessageDetail } from '../src/message-detail.tsx';
import { chooseMenuItem, menuItems } from './native-menu.ts';

// oxlint-disable-next-line vitest/prefer-import-in-mock -- Jest's host adapter boundary.
jest.mock('../src/private-storage.ts', () => ({
  __esModule: true,
  mailboxes: undefined,
}));

// Inbox preferences kept in memory for one signed-in Product Account, without Private Sync. While
// `refusing`, storage refuses each write.
const preferences = (storage?: { refusing: boolean }) => {
  const kept = { revision: 0, document: null as string | null };
  const native: NativeInboxPreferences = {
    openInboxPreferences: async () => ({ owner: 'account-1', ...kept }),
    commitInboxPreferences: async (owner, revision, document) => {
      if (storage?.refusing === true) {
        throw Object.assign(new Error('locked'), { code: 'locked' });
      }
      Object.assign(kept, { revision: revision + 1, document });
      return { owner, revision: kept.revision };
    },
  };
  return createInboxPreferences(native, {
    getSnapshot: () => ({
      snapshot: {
        kind: 'connected',
        productAccountId: 'account-1',
        signInProvider: 'google',
        mailboxes: '[]',
      },
      busy: false,
      failed: false,
    }),
  });
};

describe('settings › Reading › Mark as Read on the Mac', () => {
  it("chooses each Profile's Mark as Read from its pop-up, Immediately by default", async () => {
    expect.hasAssertions();
    const store = preferences();
    await render(
      <ReadingPreferencesContext value={store}>
        <MarkReadSettings profiles={[{ id: 'work', name: 'Work' }]} />
      </ReadingPreferencesContext>,
    );
    await act(store.load);
    await fireEvent.press(
      screen.getByRole('button', { name: 'Mark as Read for Work' }),
    );
    const offered = menuItems().map(({ title, subtitle, checked }) => ({
      title,
      subtitle,
      checked,
    }));
    await chooseMenuItem('After 2 seconds');
    expect({
      offered,
      stored: [store.markRead(defaultProfile), store.markRead('work')],
    }).toStrictEqual({
      offered: [
        {
          title: 'Immediately',
          subtitle: 'As soon as you open a message',
          checked: true,
        },
        {
          title: 'After 2 seconds',
          subtitle: 'If a message stays open for 2 seconds',
          checked: false,
        },
        {
          title: 'Manually',
          subtitle: 'Mail stays unread until you mark it read',
          checked: false,
        },
      ],
      stored: ['immediately', 'afterTwoSeconds'],
    });
  });

  it('says and announces each time that a choice was not saved on this device', async () => {
    expect.hasAssertions();
    jest.spyOn(console, 'error').mockReturnValue(undefined);
    const announce = jest.mocked(AccessibilityInfo.announceForAccessibility);
    announce.mockClear();
    const storage = { refusing: true };
    const store = preferences(storage);
    await render(
      <ReadingPreferencesContext value={store}>
        <MarkReadSettings profiles={[{ id: 'work', name: 'Work' }]} />
      </ReadingPreferencesContext>,
    );
    await act(store.load);
    await fireEvent.press(
      screen.getByRole('button', { name: 'Mark as Read for Primary Profile' }),
    );
    await chooseMenuItem('Manually');
    const unsaved =
      'Your change wasn’t saved on this device. Choose Try Again.';
    await expect(screen.findByText(unsaved)).resolves.toBeOnTheScreen();
    expect(announce.mock.calls).toStrictEqual([[unsaved]]);
    await fireEvent.press(screen.getByRole('button', { name: 'Try Again' }));
    expect(announce.mock.calls).toStrictEqual([[unsaved], [unsaved]]);
    // Saving another Profile's leaves this one's refusal and its Try Again.
    storage.refusing = false;
    await fireEvent.press(
      screen.getByRole('button', { name: 'Mark as Read for Work' }),
    );
    await chooseMenuItem('After 2 seconds');
    await fireEvent.press(screen.getByRole('button', { name: 'Try Again' }));
    expect({
      stored: [store.markRead(defaultProfile), store.markRead('work')],
      unsaved: screen.queryByText(unsaved),
    }).toStrictEqual({
      stored: ['manually', 'afterTwoSeconds'],
      unsaved: null,
    });
  });

  it('marks an opened message read only as its Profile chose', async () => {
    expect.hasAssertions();
    const initial = AppState.currentState;
    // The Mac is using Unwired.
    AppState.currentState = 'active';
    jest.useFakeTimers({
      doNotFake: ['nextTick', 'setImmediate', 'queueMicrotask'],
    });
    const wait = async (milliseconds: number) => {
      await act(async () => {
        await jest.advanceTimersByTimeAsync(milliseconds);
      });
    };
    const readAfter = async (choice: MarkRead, open: number) => {
      const store = preferences();
      await store.setMarkRead(defaultProfile, choice);
      const gmail = createSyntheticGmail();
      const id = gmail.deliver({ subject: 'Report' });
      const inbox = createInboxStore(gmail.native);
      await inbox.load();
      const app = await render(
        <ReadingPreferencesContext value={store}>
          <InboxProvider mailboxes={singleMailbox(inbox, 'mailbox')}>
            <MessageDetail
              mailbox="mailbox"
              id={id}
            />
          </InboxProvider>
        </ReadingPreferencesContext>,
      );
      await wait(open);
      const read = gmail.modifies.some(({ remove }) =>
        remove.includes('UNREAD'),
      );
      await app.unmount();
      return read;
    };
    try {
      const outcome = {
        immediately: await readAfter('immediately', 0),
        manually: await readAfter('manually', 5000),
      };
      expect(outcome).toStrictEqual({
        immediately: true,
        manually: false,
      });
    } finally {
      jest.useRealTimers();
      AppState.currentState = initial;
    }
  });

  // How many times Gmail was asked to read an unread message opened with After 2 seconds in a first
  // window, then in a second as `steps` say. Gmail answers the first change only once `release`
  // runs.
  const readsInTwoWindows = async (
    steps: (
      control: Readonly<{
        wait: (milliseconds: number) => Promise<void>;
        openSecond: () => Promise<void>;
        markUnread: () => Promise<void>;
        release: () => void;
        // The person leaves Unwired, or returns to it.
        switchTo: (state: 'active' | 'background') => Promise<void>;
      }>,
    ) => Promise<void>,
  ) => {
    const initial = AppState.currentState;
    AppState.currentState = 'active';
    const listeners: Array<(state: AppStateStatus) => void> = [];
    const listening = jest
      .spyOn(AppState, 'addEventListener')
      .mockImplementation((_type, listener) => {
        listeners.push(listener);
        return { remove: () => undefined };
      });
    jest.useFakeTimers({
      doNotFake: ['nextTick', 'setImmediate', 'queueMicrotask'],
    });
    const wait = async (milliseconds: number) => {
      await act(async () => {
        await jest.advanceTimersByTimeAsync(milliseconds);
      });
    };
    const store = preferences();
    await store.setMarkRead(defaultProfile, 'afterTwoSeconds');
    const gmail = createSyntheticGmail();
    const id = gmail.deliver({ subject: 'Report' });
    let release: () => void = () => undefined;
    // oxlint-disable-next-line promise/avoid-new -- Hold Gmail's answer until the test releases it.
    const answered = new Promise<void>((resolve) => {
      release = resolve;
    });
    const held = [answered];
    const inbox = createInboxStore({
      ...gmail.native,
      gmailModify: async (change, owner) => {
        await held.shift();
        return gmail.native.gmailModify(change, owner);
      },
    });
    await inbox.load();
    // A reader window for each test ID.
    const windows = (ids: readonly string[]) => (
      <ReadingPreferencesContext value={store}>
        <InboxProvider mailboxes={singleMailbox(inbox, 'mailbox')}>
          {ids.map((testID) => (
            <View
              key={testID}
              testID={testID}>
              <MessageDetail
                mailbox="mailbox"
                id={id}
              />
            </View>
          ))}
        </InboxProvider>
      </ReadingPreferencesContext>
    );
    const app = await render(windows(['first']));
    await steps({
      wait,
      openSecond: async () => {
        await app.rerender(windows(['first', 'second']));
      },
      markUnread: async () => {
        await fireEvent.press(
          within(app.getByTestId('first')).getByRole('button', {
            name: 'Mark as Unread',
          }),
        );
      },
      release,
      switchTo: async (state) => {
        await act(async () => {
          AppState.currentState = state;
          for (const listener of listeners) {
            listener(state);
          }
        });
      },
    });
    release();
    await wait(100);
    const reads = gmail.modifies.filter(({ remove }) =>
      remove.includes('UNREAD'),
    ).length;
    await app.unmount();
    jest.useRealTimers();
    listening.mockRestore();
    AppState.currentState = initial;
    return reads;
  };

  it('leaves a Mark as Unread alone when another window opened the message earlier', async () => {
    expect.hasAssertions();
    const reads = await readsInTwoWindows(
      async ({ wait, openSecond, markUnread }) => {
        await wait(1000);
        await openSecond();
        // The first window reads it at 2 seconds; while Gmail has not answered, the person marks
        // it unread before the second window's wait ends.
        await wait(1100);
        await markUnread();
        await wait(1500);
      },
    );
    expect(reads).toBe(1);
  });

  it('leaves a Mark as Unread alone when the other window waits again after the app returns', async () => {
    expect.hasAssertions();
    const reads = await readsInTwoWindows(
      async ({ wait, openSecond, markUnread, release, switchTo }) => {
        await wait(1000);
        await openSecond();
        // The first window reads it at 2 seconds, which Gmail saves, and the person marks it
        // unread, leaves and returns, so the second window waits 2 seconds again.
        await wait(1000);
        release();
        await wait(50);
        await markUnread();
        await switchTo('background');
        await wait(50);
        await switchTo('active');
        await wait(2500);
      },
    );
    expect(reads).toBe(1);
  });

  it('leaves a Mark as Unread alone when another window opened the message already read', async () => {
    expect.hasAssertions();
    const reads = await readsInTwoWindows(
      async ({ wait, openSecond, markUnread, release }) => {
        // The first window reads it at 2 seconds, which Gmail saves.
        await wait(2000);
        release();
        await wait(50);
        await openSecond();
        await markUnread();
        await wait(2500);
      },
    );
    expect(reads).toBe(1);
  });
});
