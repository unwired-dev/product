import { fireEvent, render } from '@testing-library/react-native';
import { TurboModuleRegistry } from 'react-native';

import { KeyboardShortcutsSheet } from '../src/keyboard-shortcuts.tsx';

describe('the Keyboard Shortcuts sheet (#3694)', () => {
  it('lists only the shortcuts that work, each read with its keys, and Done ends the sheet', async () => {
    expect.hasAssertions();
    const closeSheet = jest.fn<undefined, [string]>();
    const { get } = TurboModuleRegistry;
    Reflect.set(TurboModuleRegistry, 'get', () => ({
      closeSheet,
      fitSheet: () => undefined,
    }));
    try {
      const sheet = await render(
        <KeyboardShortcutsSheet window="inbox-window-1-shortcuts" />,
      );
      expect(sheet.getByLabelText('Reply All, Shift R')).toBeVisible();
      expect(sheet.getByLabelText('Send, Command Return')).toBeVisible();
      expect(sheet.getByLabelText('Clear Selection, Escape')).toBeVisible();
      // #3750: the composer's Slash Command Menu lists the Writing tools.
      expect(sheet.getByLabelText('Writing Tools, /')).toBeVisible();
      expect(
        ['Open Thread', 'Snooze'].filter(
          (row) => sheet.queryByText(row) !== null,
        ),
      ).toStrictEqual([]);
      await fireEvent.press(sheet.getByRole('button', { name: 'Done' }));
      expect(closeSheet).toHaveBeenCalledWith('inbox-window-1-shortcuts');
    } finally {
      Reflect.set(TurboModuleRegistry, 'get', get);
    }
  });
});
