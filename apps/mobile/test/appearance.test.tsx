import { fireEvent, render } from '@testing-library/react-native';
import { Appearance } from 'react-native';

import {
  AppearanceSettings,
  restoreAppearance,
} from '../src/appearance-settings.tsx';

// The selected rows of Settings › Appearance.
const checked = (app: Awaited<ReturnType<typeof render>>) =>
  app
    .getAllByRole('button')
    .filter((row) => row.props.accessibilityState?.selected === true)
    .map((row) => row.props.accessibilityLabel);

describe('settings › Appearance', () => {
  it('starts on System, applies a choice, restores it at the next launch and follows the system again', async () => {
    expect.hasAssertions();
    const applied = jest.spyOn(Appearance, 'setColorScheme');
    restoreAppearance();
    const first = await render(<AppearanceSettings />);
    const initial = checked(first);
    const footer = first.queryByText(
      'System follows iOS. Increase Contrast and Reduce Transparency apply in every choice.',
    );
    await fireEvent.press(first.getByRole('button', { name: 'Dark' }));
    const chosen = checked(first);
    await first.unmount();
    restoreAppearance();
    const relaunched = await render(<AppearanceSettings />);
    const kept = checked(relaunched);
    await fireEvent.press(relaunched.getByRole('button', { name: 'System' }));
    expect({
      initial,
      footer: footer !== null,
      chosen,
      kept,
      system: checked(relaunched),
      applied: applied.mock.calls,
    }).toStrictEqual({
      initial: ['System'],
      footer: true,
      chosen: ['Dark'],
      kept: ['Dark'],
      system: ['System'],
      // Launch on System applies nothing; Dark, its restore at relaunch, then System.
      applied: [['dark'], ['dark'], ['auto']],
    });
  });
});
