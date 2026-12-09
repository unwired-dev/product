import {
  composeCommand,
  draftCommands,
  expectedCommands,
  organizeCommands,
  responseCommands,
} from '@private-email/mail-core/commands';
import { fireEvent, render, within } from '@testing-library/react-native';

import {
  CommandBar,
  CommandPaletteProvider,
  RegisterCommands,
} from '../src/command-palette.tsx';
import { localization } from '../src/localization.ts';

const target = { id: 'message-1', subject: 'Lisbon weekend' };

describe('the Mac Command Palette’s shortcuts (#3754)', () => {
  it('shows a command’s working shortcut beside it, read after its name, and a reason instead while it cannot run', async () => {
    expect.hasAssertions();
    const { t } = localization.i18n;
    const app = await render(
      <CommandPaletteProvider windowId="1">
        <CommandBar />
        <RegisterCommands
          offer={() => [
            ...draftCommands(t, target, { send: () => undefined }),
            ...responseCommands(t, target, {
              start: async () => undefined,
              starting: false,
            }),
            ...expectedCommands(t, { disabled: 'Select a Thread' }).filter(
              ({ id }) => id === 'archive',
            ),
            ...organizeCommands(t, {
              target,
              actions: [],
              act: () => undefined,
              destinations: [
                { id: 'work', title: 'Work', run: () => undefined },
              ],
            }),
            composeCommand(t, () => undefined),
          ]}
        />
      </CommandPaletteProvider>,
    );
    await fireEvent.press(
      app.getByRole('button', { name: 'Open Command Palette' }),
    );
    const palette = within(app.getByTestId('command-palette'));
    const row = (name: string) => palette.getByRole('button', { name });
    expect(within(row('Reply All, Shift R')).getByText('⇧R')).toBeVisible();
    // The frames write Return out.
    expect(
      within(row('Send, Command Return')).getByText('⌘ Return'),
    ).toBeVisible();
    expect(within(row('New Message, Command N')).getByText('⌘N')).toBeVisible();
    // Move to… chooses its folder first, so its shortcut sits before the chevron.
    expect(within(row('Move to…, V')).getByText('V')).toBeVisible();
    // Archive cannot run, so its row shows the reason and no shortcut.
    expect(row('Archive. Select a Thread')).toHaveTextContent(
      'ArchiveSelect a Thread',
    );
  });
});
