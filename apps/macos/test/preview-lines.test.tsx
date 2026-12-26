import { setImmediate } from 'node:timers/promises';

import type { NativeInboxPreferences } from '@private-email/mail-core/inbox-preferences';
import type { ReactNode } from 'react';

import { fixtureMessages } from '@private-email/mail-core';
import { createInboxPreferences } from '@private-email/mail-core/inbox-preferences';
import {
  act,
  fireEvent,
  render,
  screen,
  waitFor,
} from '@testing-library/react-native';
import { AccessibilityInfo } from 'react-native';

import { MessageRow } from '../src/inbox-rows.tsx';
import { ProfileScope } from '../src/mailbox.tsx';
import {
  InboxPreferencesContext,
  PreviewLinesSettings,
} from '../src/preview-lines.tsx';
import { deferred } from './deferred.ts';
import { chooseMenuItem, menuItems } from './native-menu.ts';

const [message] = fixtureMessages;

// Inbox preferences kept in memory for one signed-in Product Account, without Private Sync. Storage
// refuses the next `refusals` writes, once `held` lets them go.
const preferences = (storage?: {
  refusals: number;
  held?: Promise<unknown>;
}) => {
  const kept: { revision: number; document: string | null } = {
    revision: 0,
    document: null,
  };
  const native: NativeInboxPreferences = {
    openInboxPreferences: () =>
      Promise.resolve({ owner: 'account-1', ...kept }),
    commitInboxPreferences: async (owner, revision, document) => {
      await storage?.held;
      if (storage !== undefined && storage.refusals > 0) {
        storage.refusals -= 1;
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

describe('settings › Appearance › Message list', () => {
  it('says a choice was not saved on this device and saves it on Try Again', async () => {
    expect.hasAssertions();
    jest.spyOn(console, 'error').mockReturnValue(undefined);
    const announce = jest.mocked(AccessibilityInfo.announceForAccessibility);
    announce.mockClear();
    const store = preferences({ refusals: 1 });
    await render(
      <InboxPreferencesContext value={store}>
        <PreviewLinesSettings profiles={['default']} />
      </InboxPreferencesContext>,
    );
    await fireEvent.press(
      screen.getByRole('button', { name: 'Preview lines' }),
    );
    await chooseMenuItem('3 Lines');
    const unsaved =
      'Your change wasn’t saved on this device. Choose Try Again.';
    await expect(screen.findByText(unsaved)).resolves.toBeOnTheScreen();
    expect(announce.mock.calls).toStrictEqual([[unsaved]]);
    await fireEvent.press(screen.getByRole('button', { name: 'Try Again' }));
    expect(store.previewLines('default')).toBe(3);
    expect(screen.queryByText(unsaved)).toBeNull();
  });

  it('takes back Try Again once a newer choice is made, also when the older one is refused later', async () => {
    expect.hasAssertions();
    jest.spyOn(console, 'error').mockReturnValue(undefined);
    const older = deferred();
    const newer = deferred();
    const storage: Parameters<typeof preferences>[0] = { refusals: 2 };
    const store = preferences(storage);
    await render(
      <InboxPreferencesContext value={store}>
        <PreviewLinesSettings profiles={['default']} />
      </InboxPreferencesContext>,
    );
    const choose = async (title: string) => {
      await fireEvent.press(
        screen.getByRole('button', { name: 'Preview lines' }),
      );
      await chooseMenuItem(title);
    };
    await choose('2 Lines');
    await expect(
      screen.findByRole('button', { name: 'Try Again' }),
    ).resolves.toBeOnTheScreen();
    // The next write is refused while a newer choice waits behind it.
    storage.held = older.promise;
    await choose('None');
    expect(screen.queryByRole('button', { name: 'Try Again' })).toBeNull();
    await choose('3 Lines');
    storage.held = newer.promise;
    await act(async () => {
      older.resolve();
      await setImmediate();
    });
    expect(screen.queryByRole('button', { name: 'Try Again' })).toBeNull();
    newer.resolve();
    await waitFor(() => {
      expect(store.previewLines('default')).toBe(3);
    });
  });

  it("sets every Profile's preview lines, which their rows show", async () => {
    expect.hasAssertions();
    const store = preferences();
    const row = (profile: string) => (
      <ProfileScope profile={profile}>
        <MessageRow
          message={message!}
          mailbox={undefined}
          status={undefined}
          selected={false}
          connection="alex"
          onSelect={jest.fn()}
          now={Date.parse(message!.receivedAt)}
        />
      </ProfileScope>
    );
    const wrapper = ({ children }: { readonly children: ReactNode }) => (
      <InboxPreferencesContext value={store}>
        {children}
      </InboxPreferencesContext>
    );
    const app = await render(
      <>
        <PreviewLinesSettings profiles={['default', 'work']} />
        {row('work')}
        {row('home')}
      </>,
      { wrapper },
    );
    const previews = () =>
      app
        .queryAllByText(message!.preview)
        .map((preview) => preview.props.numberOfLines);
    const initial = previews();
    const footer = app.queryByText(
      'Row height follows the macOS sidebar icon size.',
    );
    await fireEvent.press(app.getByRole('button', { name: 'Preview lines' }));
    const offered = menuItems().map(({ title, checked }) => ({
      title,
      checked,
    }));
    await chooseMenuItem('3 Lines');
    const chosen = previews();
    await fireEvent.press(app.getByRole('button', { name: 'Preview lines' }));
    await chooseMenuItem('None');
    expect({
      initial,
      footer: footer !== null,
      offered,
      chosen,
      none: previews(),
      stored: ['default', 'work', 'home'].map(store.previewLines),
    }).toStrictEqual({
      initial: [1, 1],
      footer: true,
      offered: [
        { title: 'None', checked: false },
        { title: '1 Line', checked: true },
        { title: '2 Lines', checked: false },
        { title: '3 Lines', checked: false },
      ],
      // Home, which has no choice of its own, follows the default Profile's.
      chosen: [3, 3],
      none: [],
      stored: [0, 0, undefined],
    });
  });
});
