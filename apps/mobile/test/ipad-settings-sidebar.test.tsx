import type { Platform } from 'react-native';

import { fireEvent, render, screen } from '@testing-library/react-native';

import { SettingsWorkspace } from '../src/settings.tsx';

// Set the device boundary before Settings' platform-specific layout loads.
// oxlint-disable-next-line vitest/prefer-import-in-mock -- Jest's platform adapter boundary.
jest.mock('react-native/Libraries/Utilities/Platform', () => {
  const { default: platform } = jest.requireActual<{
    default: typeof Platform;
  }>('react-native/Libraries/Utilities/Platform');
  return { __esModule: true, default: { ...platform, isPad: true } };
});

// oxlint-disable-next-line vitest/prefer-import-in-mock -- This host has no inset.
jest.mock('react-native-safe-area-context', () => ({
  useSafeAreaInsets: () => ({ top: 0, left: 0, right: 0, bottom: 0 }),
}));

describe('iPad Settings sidebar', () => {
  it('reads each row as a system button, the shown destination as selected, and opens the chosen one', async () => {
    expect.hasAssertions();
    const onDestination = jest.fn<undefined, [string | undefined]>();
    const sidebar = (destination?: 'appearance') => (
      <SettingsWorkspace
        account="alex@example.invalid"
        destination={destination}
        onDestination={onDestination}>
        {null}
      </SettingsWorkspace>
    );
    await render(sidebar('appearance'));
    const row = (name: string) => screen.getByRole('button', { name });

    expect(row('Appearance')).toBeSelected();
    expect(row('Account & Devices')).not.toBeSelected();
    expect(row('Profiles')).not.toBeSelected();

    await fireEvent.press(row('Profiles'));
    await fireEvent.press(row('Account & Devices'));

    expect(onDestination.mock.calls).toStrictEqual([['profiles'], ['account']]);

    // Without a destination, Settings shows Account & Devices.
    await screen.rerender(sidebar());

    expect(row('Account & Devices')).toBeSelected();
    expect(row('Appearance')).not.toBeSelected();
  });
});
