import type { RegistrationSnapshot } from '@private-email/mail-core/registration';
import type { AppStateStatus } from 'react-native';

import { createDrafts } from '@private-email/mail-core/drafts';
import { createMailboxes } from '@private-email/mail-core/mailboxes';
import { createSendReminders } from '@private-email/mail-core/send-reminders';
import { createSyntheticDrafts } from '@private-email/mail-core/testing/drafts';
import { syntheticConnections } from '@private-email/mail-core/testing/gmail-mailbox';
import { act, render } from '@testing-library/react-native';
import { AppState } from 'react-native';

import { InboxProvider } from '../src/mailbox.tsx';
import { AccountContext } from '../src/registration-gate.tsx';

const account = 'synthetic-product-account';
const snapshot: RegistrationSnapshot = {
  kind: 'connected',
  productAccountId: account,
  signInProvider: 'google',
  mailboxes: '[]',
};
const registration = {
  getSnapshot: () => ({ snapshot, busy: false, failed: false }),
  resume: () => Promise.resolve(),
  subscribe: () => () => undefined,
};

type Refresh = (load: () => Promise<void>) => Promise<void>;

// The stores every window shares, app activation delivered only to current listeners, and windows
// rendered as separate roots as AppKit's windows are. A window given `refresh` sits under an
// account, as Inbox windows do; one without sits outside, as the Settings window does.
function app() {
  const listeners = new Set<(state: AppStateStatus) => void>();
  jest
    .spyOn(AppState, 'addEventListener')
    .mockImplementation((_type, listener) => {
      listeners.add(listener);
      return {
        remove: () => {
          listeners.delete(listener);
        },
      };
    });
  const drafts = createDrafts(
    createSyntheticDrafts(() => account).native,
    registration,
  );
  const mailboxes = createMailboxes(syntheticConnections({}), registration);
  const load = jest.spyOn(mailboxes, 'load');
  const reminders = () => {
    const created = createSendReminders(
      {
        openSendReminders: () =>
          Promise.resolve({ owner: account, revision: 0, document: null }),
        commitSendReminders: (owner, revision) =>
          Promise.resolve({ owner, revision: revision + 1 }),
      },
      registration,
    );
    return { created, synchronize: jest.spyOn(created, 'synchronize') };
  };
  const window = (refresh?: Refresh, sendReminders = reminders().created) => {
    const inbox = (
      <InboxProvider
        drafts={drafts}
        mailboxes={mailboxes}
        sendReminders={sendReminders}>
        {null}
      </InboxProvider>
    );
    return refresh === undefined ? (
      inbox
    ) : (
      <AccountContext
        value={{
          mailboxes: [],
          openAccount: () => undefined,
          authorizeMailbox: () => Promise.resolve(),
          refreshInbox: refresh,
          account,
          profiles: [],
          createProfile: () => Promise.resolve(undefined),
          chooseFolders: () => Promise.resolve(true),
        }}>
        {inbox}
      </AccountContext>
    );
  };
  const change = async (state: AppStateStatus) => {
    await act(async () => {
      for (const listener of listeners) {
        listener(state);
      }
      await Promise.resolve();
    });
  };
  return { listeners, load, reminders, window, change };
}

const refresher = () =>
  jest.fn<ReturnType<Refresh>, Parameters<Refresh>>((load) => load());

describe('activation with several Mac windows (#3456)', () => {
  // oxlint-disable-next-line vitest/no-hooks -- Each case replaces AppState's listeners.
  afterEach(() => {
    jest.restoreAllMocks();
  });

  it('verifies registration through an Inbox window opened after Settings, and only Settings loads directly', async () => {
    expect.hasAssertions();
    const { load, window, change } = app();
    const refresh = refresher();
    const settings = await render(window());
    const inbox = await render(window(refresh));
    const activations = async () => {
      refresh.mockClear();
      load.mockClear();
      await change('active');
      return [refresh.mock.calls.length, load.mock.calls.length];
    };
    try {
      // The Inbox window's refresh verifies registration, then loads.
      await expect(activations()).resolves.toStrictEqual([1, 1]);
      // With the Inbox window closed, Settings loads the mailboxes itself.
      await inbox.unmount();
      await expect(activations()).resolves.toStrictEqual([0, 1]);
    } finally {
      await settings.unmount();
    }
  });

  it('keeps the Inbox window’s refresh when Settings opens after it', async () => {
    expect.hasAssertions();
    const { load, window, change } = app();
    const refresh = refresher();
    const inbox = await render(window(refresh));
    const settings = await render(window());
    try {
      await change('active');
      expect(refresh.mock.calls).toStrictEqual([[load]]);
    } finally {
      await settings.unmount();
      await inbox.unmount();
    }
  });

  it('runs a window’s current callbacks after they change while another window stays open, with one subscription per store', async () => {
    expect.hasAssertions();
    const { listeners, reminders, window, change } = app();
    const first = refresher();
    const earlier = reminders();
    const one = await render(window(first, earlier.created));
    const two = await render(window(first, earlier.created));
    const second = refresher();
    const later = reminders();
    const calls = () => ({
      first: first.mock.calls.length,
      second: second.mock.calls.length,
      earlier: earlier.synchronize.mock.calls.length,
      later: later.synchronize.mock.calls.length,
    });
    try {
      await one.rerender(window(second, later.created));
      // The Draft and mailbox stores each keep one listener, however many windows show them.
      expect(listeners.size).toBe(2);
      earlier.synchronize.mockClear();
      later.synchronize.mockClear();
      await change('active');
      expect(calls()).toStrictEqual({
        first: 0,
        second: 1,
        earlier: 0,
        later: 1,
      });
      // Leaving publishes through the same current callbacks.
      await change('background');
      expect(calls()).toStrictEqual({
        first: 0,
        second: 1,
        earlier: 0,
        later: 2,
      });
    } finally {
      await one.unmount();
      await two.unmount();
    }
    // The last window to close removes both.
    expect(listeners.size).toBe(0);
  });
});
