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
    expect(within(row('Reply All')).getByText('⇧R')).toBeVisible();
    expect(row('Reply All')).toHaveAccessibleName('Reply All');
    expect(row('Reply All').props.accessibilityHint).toBe('Shift R');
    expect(within(row('Forward')).getByText('F')).toBeVisible();
    // The frames write Return out.
    expect(within(row('Send')).getByText('⌘ Return')).toBeVisible();
    expect(row('Send').props.accessibilityHint).toBe('Command Return');
    expect(within(row('New Message')).getByText('⌘N')).toBeVisible();
    expect(row('New Message').props.accessibilityHint).toBe('Command N');
    // Move to… chooses its folder first, so its shortcut sits before the chevron.
    expect(within(row('Move to…')).getByText('V')).toBeVisible();
    // Archive cannot run, so its row gives the reason and no shortcut.
    const archive = row('Archive. Select a Thread');
    expect(within(archive).queryByText('E')).toBeNull();
    expect(archive.props.accessibilityHint).toBeUndefined();
  });
});
