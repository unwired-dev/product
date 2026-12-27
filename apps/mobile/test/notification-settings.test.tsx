import { english } from '@private-email/localization';
import { createNotifications } from '@private-email/mail-core/notifications';
import { act, fireEvent, render, screen } from '@testing-library/react-native';
import { AccessibilityInfo } from 'react-native';

import {
  NotificationsContext,
  NotificationSettings,
} from '../src/notification-settings.tsx';
import { registration } from '../src/registration.ts';

// A Keychain that is locked refuses the write.
const refuseWhen = (refusing: boolean) => {
  if (refusing) {
    throw Object.assign(new Error('locked'), { code: 'locked' });
  }
};

describe('settings › Notifications on iPhone and iPad', () => {
  it('says a Profile’s Badge and sound was not saved on this device and saves it on Try Again', async () => {
    expect.hasAssertions();
    jest.spyOn(console, 'error').mockReturnValue(undefined);
    const announce = jest.mocked(AccessibilityInfo.announceForAccessibility);
    announce.mockClear();
    let refused = ['default'];
    const device = {
      authorization: 'authorized',
      previews: false,
      badge: 'inbox',
      sound: 'default',
      badgeSoundOff: [] as readonly string[],
    };
    const read = () => Promise.resolve({ ...device });
    const nothing = () => Promise.resolve(null);
    const notifications = createNotifications(
      {
        notificationSettings: read,
        requestNotifications: read,
        setNotificationPreviews: read,
        setNotificationBadge: read,
        setNotificationSound: read,
        setNotificationProfile: async (_owner, profile) => {
          refuseWhen(refused.includes(profile));
          device.badgeSoundOff = [...device.badgeSoundOff, profile];
          return read();
        },
        setBadgeCount: nothing,
        openNotificationSettings: nothing,
        postNotifications: nothing,
      },
      () => english,
    );
    await render(
      <NotificationsContext value={notifications}>
        <NotificationSettings
          button={() => null}
          account="account-1"
          profiles={[{ id: 'work', name: 'Work' }]}
          mailboxes={[]}
          store={registration}
        />
      </NotificationsContext>,
    );
    await act(notifications.load);
    const primary = () =>
      screen.getByRole('switch', {
        name: 'Badge and sound for Primary Profile',
      });
    await fireEvent(primary(), 'valueChange', false);
    const unsaved =
      'Your change wasn’t saved on this device. Choose Try Again.';
    await expect(screen.findByText(unsaved)).resolves.toBeOnTheScreen();
    expect(announce.mock.calls).toStrictEqual([[unsaved]]);
    expect(primary()).toHaveProp('value', true);
    // Saving another Profile's leaves this one's refusal and its Try Again.
    await fireEvent(
      screen.getByRole('switch', { name: 'Badge and sound for Work' }),
      'valueChange',
      false,
    );
    expect({
      saved: device.badgeSoundOff,
      unsaved: screen.queryAllByText(unsaved).length,
    }).toStrictEqual({ saved: ['work'], unsaved: 1 });
    // Notifications turned off and on again in the system's settings hide the group meanwhile.
    device.authorization = 'denied';
    await act(notifications.load);
    const whileOff = screen.queryAllByRole('switch', {
      name: /^Badge and sound for /u,
    }).length;
    device.authorization = 'authorized';
    await act(notifications.load);
    refused = [];
    await fireEvent.press(screen.getByRole('button', { name: 'Try Again' }));
    expect({
      whileOff,
      on: primary().props.value,
      unsaved: screen.queryAllByText(unsaved).length,
    }).toStrictEqual({ whileOff: 0, on: false, unsaved: 0 });
  });
});
