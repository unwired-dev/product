import { createMessageDateFormats, english } from '@private-email/localization';
import { createRegistration } from '@private-email/mail-core/registration';
import { createRegistrationScenario } from '@private-email/mail-core/testing/registration-scenarios';
import { render, screen } from '@testing-library/react-native';
import { Pressable, Text } from 'react-native';

import { localization } from '../src/localization.ts';
import { TrustedDevices } from '../src/trusted-devices.tsx';

const settingsButton = (label: string) => (
  <Pressable
    accessibilityLabel={label}
    accessibilityRole="button">
    <Text>{label}</Text>
  </Pressable>
);

describe('trusted devices', () => {
  const now = new Date(2026, 10, 21, 9, 30).getTime();

  it('lists the Mac in hand, a device that reported its activity and one that has not, each read by VoiceOver as one element', async () => {
    expect.hasAssertions();
    jest.useFakeTimers({
      doNotFake: [
        'setTimeout',
        'clearTimeout',
        'setInterval',
        'clearInterval',
        'setImmediate',
        'clearImmediate',
        'queueMicrotask',
        'nextTick',
      ],
    });
    jest.setSystemTime(now);
    const synthetic = await createRegistrationScenario('registration-success');
    const store = createRegistration(synthetic.vault);
    await store.restore();
    const today = new Date(2026, 10, 21, 9, 12);
    const earlier = new Date(2026, 10, 13, 8, 0);
    const registeredAt = Date.UTC(2026, 8, 1);
    await render(
      <TrustedDevices
        account={{
          privateSync: 'ready',
          trustedDevices: JSON.stringify([
            {
              id: 'mac',
              name: 'Mara’s MacBook Pro',
              registeredAt,
              current: true,
              kind: 'mac',
            },
            {
              id: 'iphone',
              name: 'Mara’s iPhone',
              registeredAt,
              kind: 'iphone',
              activeAt: today.getTime(),
            },
            {
              id: 'ipad',
              name: 'iPad Air',
              registeredAt,
              kind: 'ipad',
              activeAt: earlier.getTime(),
            },
            { id: 'old', name: 'Old iPhone', registeredAt },
          ]),
        }}
        approves
        button={settingsButton}
        failure={undefined}
        store={store}
      />,
    );
    const { locale, timeZone } = localization.getSnapshot();
    const dates = createMessageDateFormats(locale, timeZone);
    const added = new Intl.DateTimeFormat(locale, {
      dateStyle: 'medium',
    }).format(registeredAt);
    expect(screen.getByText(english('revocation.footer'))).toBeVisible();
    // Drawn at the row's trailing edge; VoiceOver reads it in the row's own label.
    expect(
      screen.getByText(english('revocation.currentDevice'), {
        includeHiddenElements: true,
      }),
    ).toBeOnTheScreen();
    for (const label of [
      `Mac, Mara’s MacBook Pro, Current Device, ${english('revocation.thisMac')}`,
      `iPhone, Mara’s iPhone, ${english('revocation.lastActiveToday', {
        time: dates.time.format(today),
      })}`,
      `iPad, iPad Air, ${english('revocation.lastActive', {
        date: dates.header(english, earlier, now),
      })}`,
      `Old iPhone, ${english('revocation.added', { date: added })}`,
    ]) {
      expect(screen.getByLabelText(label)).toBeVisible();
    }
    // Only the other devices can be removed.
    for (const name of ['Mara’s iPhone', 'iPad Air', 'Old iPhone']) {
      expect(
        screen.getByRole('button', { name: `Remove ${name}` }),
      ).toBeVisible();
    }
    expect(
      screen.queryByRole('button', { name: 'Remove Mara’s MacBook Pro' }),
    ).toBeNull();
    jest.useRealTimers();
  });
});
