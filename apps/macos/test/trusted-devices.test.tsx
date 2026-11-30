import type { Registration } from '@private-email/mail-core/registration';

import { createMessageDateFormats, english } from '@private-email/localization';
import {
  createRegistration,
  registrationScreen,
} from '@private-email/mail-core/registration';
import { createRegistrationScenario } from '@private-email/mail-core/testing/registration-scenarios';
import { act, fireEvent, render, screen } from '@testing-library/react-native';

import { localization } from '../src/localization.ts';
import { DetailTitle, settingsButton } from '../src/settings.tsx';
import {
  TrustedDevices,
  useTrustedDeviceDetail,
} from '../src/trusted-devices.tsx';

// UTC, as the test formatter is, so today stays today in every host time zone.
const now = Date.UTC(2026, 10, 21, 9, 30);
const today = new Date(Date.UTC(2026, 10, 21, 9, 12));
const earlier = new Date(Date.UTC(2026, 10, 13, 8, 0));
const registeredAt = Date.UTC(2026, 8, 1);

const trustedDevices = JSON.stringify([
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
]);

function Devices({ store }: { readonly store: Registration }) {
  const state = store.getSnapshot();
  const detail = useTrustedDeviceDetail({
    screen: registrationScreen(english, state, undefined),
    store,
  });
  return detail.shown === undefined ? (
    <TrustedDevices
      account={{ privateSync: 'ready', trustedDevices }}
      approves
      button={settingsButton(false)}
      detail={detail}
      failure={undefined}
      store={store}
    />
  ) : (
    <>
      <DetailTitle detail={detail.shown} />
      {detail.shown.content}
    </>
  );
}

const fakeNow = () => {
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
};

// The account's four devices, on the Mac in hand.
const showDevices = async () => {
  fakeNow();
  const synthetic = await createRegistrationScenario('registration-success');
  const store = createRegistration(synthetic.vault);
  await store.register('google');
  const state = store.getSnapshot();
  const devices = {
    ...state,
    snapshot: { ...state.snapshot, privateSync: 'ready', trustedDevices },
  } as typeof state;
  await render(<Devices store={{ ...store, getSnapshot: () => devices }} />);
};

describe('trusted devices', () => {
  it('lists the Mac in hand, a device that reported its activity and one that has not, each read by VoiceOver as one element', async () => {
    expect.hasAssertions();
    await showDevices();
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
    const activeToday = english('revocation.lastActiveToday', {
      time: dates.time.format(today),
    });
    const activeEarlier = english('revocation.lastActive', {
      date: dates.header(english, earlier, now),
    });
    const addedLine = english('revocation.added', { date: added });
    for (const label of [
      `Mac, Mara’s MacBook Pro, Current Device, ${english('revocation.thisMac')}`,
      `iPhone, Mara’s iPhone, ${activeToday}`,
      `iPad, iPad Air, ${activeEarlier}`,
      `Old iPhone, ${addedLine}`,
    ]) {
      expect(screen.getByLabelText(label)).toBeVisible();
    }
    // Each row draws its second line, not only its label.
    for (const line of [activeToday, activeEarlier, addedLine]) {
      expect(screen.getByText(line)).toBeOnTheScreen();
    }
    // A row only opens its detail, which removes the device.
    expect(screen.queryByRole('button', { name: /^Remove/u })).toBeNull();
    jest.useRealTimers();
  });

  it.each([
    {
      row: /^iPad, iPad Air, /u,
      name: 'iPad Air',
      facts: [/^Added, /u, /^Last active, /u],
      footers: [],
      removals: 1,
    },
    {
      row: /^Old iPhone, /u,
      name: 'Old iPhone',
      facts: [/^Added, /u],
      footers: [english('revocation.notReported')],
      removals: 1,
    },
    {
      row: /^Mac, Mara’s MacBook Pro, /u,
      name: 'Mara’s MacBook Pro',
      facts: [/^Added, /u],
      footers: [english('revocation.signOutMac')],
      removals: 0,
    },
  ])(
    'opens the detail of $name from its row, and Back returns to the list',
    async ({ row, name, facts, footers, removals }) => {
      expect.hasAssertions();
      await showDevices();
      await act(async () => {
        await fireEvent.press(screen.getByRole('button', { name: row }));
      });
      expect(screen.getByRole('header', { name })).toBeVisible();
      for (const fact of facts) {
        expect(screen.getByLabelText(fact)).toBeVisible();
      }
      // Only what the device reported is shown.
      expect(screen.queryAllByLabelText(/^Last active, /u)).toHaveLength(
        facts.length - 1,
      );
      expect(
        screen
          .queryAllByText(/^(?:Its kind|To remove this Mac)/u)
          .map(({ children: [text] }) => text),
      ).toStrictEqual(footers);
      // The Mac in hand signs out instead.
      expect(
        screen.queryAllByRole('button', {
          name: english('revocation.remove', { name }),
        }),
      ).toHaveLength(removals);
      await act(async () => {
        await fireEvent.press(
          screen.getByRole('button', { name: english('settings.back') }),
        );
      });
      // The row that opened it stays selected.
      expect(screen.getByRole('button', { name: row })).toBeSelected();
      jest.useRealTimers();
    },
  );
});
