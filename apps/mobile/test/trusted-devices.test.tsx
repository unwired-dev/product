import { createMessageDateFormats, english } from '@private-email/localization';
import { createRegistration } from '@private-email/mail-core/registration';
import { createRegistrationScenario } from '@private-email/mail-core/testing/registration-scenarios';
import {
  fireEvent,
  render,
  screen,
  within,
} from '@testing-library/react-native';
import { Text } from 'react-native';

import { Action } from '../src/action.tsx';
import { localization } from '../src/localization.ts';
import {
  TrustedDevices,
  useTrustedDeviceDetail,
} from '../src/trusted-devices.tsx';

const settingsButton = (label: string, action: () => Promise<void>) => (
  <Action
    label={label}
    onPress={() => {
      void action();
    }}
  />
);

type Store = ReturnType<typeof createRegistration>;

// Account & Devices as Settings composes it: the list, with the opened device's detail over it.
function Devices({
  account,
  store,
}: {
  readonly account: Parameters<typeof TrustedDevices>[0]['account'];
  readonly store: Store;
}) {
  const detail = useTrustedDeviceDetail({
    approves: true,
    button: settingsButton,
    store,
  });
  return (
    <>
      <TrustedDevices
        account={account}
        approves
        busy={false}
        button={settingsButton}
        detail={detail}
        failure={undefined}
        store={store}
      />
      {detail.shown === undefined ? null : (
        <>
          <Text accessibilityRole="header">{detail.shown.title}</Text>
          <Action
            label="Back"
            onPress={() => {
              detail.shown?.onBack();
            }}
          />
          {detail.shown.content}
        </>
      )}
    </>
  );
}

describe('trusted devices', () => {
  const now = new Date(2026, 10, 21, 9, 30).getTime();

  /* oxlint-disable vitest/max-expects -- One journey covers the list and each kind of detail. */
  it('shows the device in hand, a device that reported its activity and one that has not, each read by VoiceOver as one element that opens its detail', async () => {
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
    const signedIn = createRegistration(synthetic.vault);
    await signedIn.register('google');
    const today = new Date(2026, 10, 21, 9, 12);
    const earlier = new Date(2026, 10, 13, 8, 0);
    const registeredAt = Date.UTC(2026, 8, 1);
    const account = {
      privateSync: 'ready' as const,
      trustedDevices: JSON.stringify([
        {
          id: 'mac',
          name: 'Mara’s MacBook Pro',
          registeredAt,
          kind: 'mac',
          activeAt: today.getTime(),
        },
        {
          id: 'iphone',
          name: 'Mara’s iPhone',
          registeredAt,
          current: true,
          kind: 'iphone',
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
    };
    const state = signedIn.getSnapshot();
    // One snapshot, since an open confirmation ends when it changes.
    const snapshot = { ...state, snapshot: { ...state.snapshot, ...account } };
    const store = { ...signedIn, getSnapshot: () => snapshot } as Store;
    await render(
      <Devices
        account={account}
        store={store}
      />,
    );
    const { locale, timeZone } = localization.getSnapshot();
    const dates = createMessageDateFormats(locale, timeZone);
    const added = new Intl.DateTimeFormat(locale, {
      dateStyle: 'medium',
    }).format(registeredAt);
    expect(screen.getByText(english('revocation.footer'))).toBeVisible();
    for (const label of [
      `Mac, Mara’s MacBook Pro, ${english('revocation.lastActiveToday', {
        time: dates.time.format(today),
      })}`,
      `iPhone, Mara’s iPhone, Current Device, ${english('revocation.thisIphone')}`,
      `iPad, iPad Air, ${english('revocation.lastActive', {
        date: dates.header(english, earlier, now),
      })}`,
      `Old iPhone, ${english('revocation.added', { date: added })}`,
    ]) {
      expect(screen.getByRole('button', { name: label })).toHaveProp(
        'accessibilityHint',
        english('revocation.showsDetails'),
      );
    }
    expect(screen.queryByRole('button', { name: /^Remove/u })).toBeNull();
    const row = (name: RegExp) => screen.getByRole('button', { name });
    const back = () =>
      fireEvent.press(screen.getByRole('button', { name: 'Back' }));
    const fact = (title: string, value: string) =>
      screen.getByLabelText(`${title}, ${value}`);
    // Another device: its kind, when it was added, its exact last activity, and Remove.
    await fireEvent.press(row(/^iPad, iPad Air/u));
    expect(screen.getByRole('header', { name: 'iPad Air' })).toBeVisible();
    expect(screen.getByLabelText('iPad Air, iPad')).toBeVisible();
    expect(fact(english('revocation.addedLabel'), added)).toBeVisible();
    expect(
      fact(
        english('revocation.lastActiveLabel'),
        dates.header(english, earlier, now),
      ),
    ).toBeVisible();
    expect(row(/^Remove iPad Air$/u)).toBeVisible();
    await back();
    // The row that opened the detail stays selected.
    expect(row(/^iPad, iPad Air/u)).toBeSelected();
    expect(row(/^Mac, Mara/u)).not.toBeSelected();
    expect(screen.queryByRole('button', { name: /^Remove/u })).toBeNull();
    // The device in hand: Current Device, no activity and no Remove.
    await fireEvent.press(row(/^iPhone, Mara’s iPhone/u));
    expect(
      screen.getByLabelText(
        `Mara’s iPhone, ${english('revocation.thisIphone')}`,
      ),
    ).toBeVisible();
    expect(
      fact(english('revocation.status'), english('revocation.currentDevice')),
    ).toBeVisible();
    expect(fact(english('revocation.addedLabel'), added)).toBeVisible();
    expect(screen.getByText(english('revocation.signOutIphone'))).toBeVisible();
    expect(screen.queryByLabelText(/^Last active, /u)).toBeNull();
    expect(screen.queryByRole('button', { name: /^Remove/u })).toBeNull();
    await back();
    // A device that has not reported: Added alone.
    await fireEvent.press(row(/^Old iPhone/u));
    expect(screen.getByLabelText('Old iPhone')).toBeVisible();
    expect(fact(english('revocation.addedLabel'), added)).toBeVisible();
    expect(screen.queryByLabelText(/^Last active, /u)).toBeNull();
    expect(screen.getByText(english('revocation.notReported'))).toBeVisible();
    await fireEvent.press(row(/^Remove Old iPhone$/u));
    const dialog = within(screen.getByTestId('device-removal-confirmation'));
    expect(
      dialog.getByText(
        english('revocation.confirmPhone', { name: 'Old iPhone' }),
      ),
    ).toBeVisible();
    await fireEvent.press(
      dialog.getByRole('button', { name: english('revocation.cancel') }),
    );
    expect(screen.queryByTestId('device-removal-confirmation')).toBeNull();
    // The system closing the confirmation without a choice cancels it, so it opens again.
    await fireEvent.press(row(/^Remove Old iPhone$/u));
    await fireEvent(
      screen.getByTestId('device-removal-confirmation'),
      'accessibilityEscape',
    );
    expect(screen.queryByTestId('device-removal-confirmation')).toBeNull();
    await fireEvent.press(row(/^Remove Old iPhone$/u));
    expect(screen.getByTestId('device-removal-confirmation')).toBeVisible();
    await fireEvent.press(
      within(screen.getByTestId('device-removal-confirmation')).getByRole(
        'button',
        { name: english('revocation.cancel') },
      ),
    );
    expect(row(/^Remove Old iPhone$/u)).toBeVisible();
    jest.useRealTimers();
  });
  /* oxlint-enable vitest/max-expects */
});
