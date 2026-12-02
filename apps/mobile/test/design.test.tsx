import { palette } from '@private-email/mail-core/theme';
import {
  act,
  fireEvent,
  render,
  screen,
  within,
} from '@testing-library/react-native';
import { Animated, StyleSheet } from 'react-native';

import type { usePalette } from '../src/theme.ts';

import { Action } from '../src/action.tsx';
import {
  Button,
  Glass,
  GlassGroup,
  GlassPanel,
  ToolbarButton,
} from '../src/design.tsx';

// The component's outermost host element.
const renderedRoot = () => {
  const { root } = screen;
  if (root === null) {
    throw new Error('Expected the component to render');
  }
  return root;
};

// A touch that starts a press, leaving the control pressed until it ends.
const touch = {
  persist: () => undefined,
  currentTarget: 1,
  nativeEvent: {
    pageX: 0,
    pageY: 0,
    locationX: 0,
    locationY: 0,
    timestamp: 0,
  },
};

describe('design components', () => {
  it.each(['light', 'dark'] as const)(
    'draws the primary fill with legible text in %s appearance',
    async (appearance) => {
      expect.hasAssertions();
      const colors = palette[appearance];
      const paletteSpy = jest
        .spyOn(
          jest.requireActual<{ usePalette: typeof usePalette }>(
            '../src/theme.ts',
          ),
          'usePalette',
        )
        .mockReturnValue(colors);
      try {
        await render(
          <Button
            label="Allow Gmail access"
            fill="accent"
            onPress={() => undefined}
          />,
        );
        const label = within(
          screen.getByRole('button', { name: 'Allow Gmail access' }),
          // The system button's label is hidden; the button reads it.
        ).getByText('Allow Gmail access', { includeHiddenElements: true });
        expect(label).toHaveStyle({ color: colors.accentOnFill });
        expect(label.parent).toHaveStyle({
          backgroundColor: colors.accentFill,
        });
      } finally {
        paletteSpy.mockRestore();
      }
    },
  );

  it('ignores presses on a disabled push button', async () => {
    expect.hasAssertions();
    const onPress = jest.fn();
    await render(
      <Button
        disabled
        label="Retry"
        onPress={onPress}
      />,
    );
    await fireEvent.press(screen.getByRole('button', { name: 'Retry' }));
    expect(onPress).not.toHaveBeenCalled();
  });

  it('claims a push button touch, so a scroll view keeps the keyboard up', async () => {
    expect.hasAssertions();
    await render(
      <Button
        label="Remove Reminder"
        onPress={() => undefined}
      />,
    );
    const { root } = screen;
    expect(root?.props.onStartShouldSetResponder()).toBe(true);
  });

  it('ignores presses on a disabled text action and shows its grey label', async () => {
    expect.hasAssertions();
    const onPress = jest.fn();
    await render(
      <Action
        disabled
        label="Retry"
        onPress={onPress}
      />,
    );
    const button = screen.getByRole('button', { name: 'Retry' });
    await fireEvent.press(button);
    expect(onPress).not.toHaveBeenCalled();
    expect(button).toBeDisabled();
    // The system would dim the button's own label, so the copy beneath it shows instead.
    const [beneath, hosted] = screen.getAllByText('Retry', {
      includeHiddenElements: true,
    });
    expect(beneath?.parent).not.toHaveStyle({ opacity: 0 });
    expect(hosted?.parent).toHaveStyle({ opacity: 0 });
  });

  it('claims a text action touch, so a scroll view keeps the keyboard up', async () => {
    expect.hasAssertions();
    await render(
      <Action
        label="Summarize"
        onPress={() => undefined}
      />,
    );
    expect(screen.root?.props.onStartShouldSetResponder()).toBe(true);
  });

  it('retires closing menu controls immediately and keeps an interrupted exit open', async () => {
    expect.hasAssertions();
    let finishExit: Parameters<ReturnType<typeof Animated.timing>['start']>[0] =
      undefined;
    const timing = jest.spyOn(Animated, 'timing').mockImplementation(() => ({
      start: (complete) => {
        finishExit = complete;
      },
      stop: () => {
        finishExit?.({ finished: false });
      },
      reset: () => undefined,
    }));
    try {
      const panel = (open: boolean) => (
        <GlassPanel open={open}>
          <Button
            label="Menu action"
            onPress={() => undefined}
          />
        </GlassPanel>
      );
      const app = await render(panel(true));
      expect(
        screen.getByRole('button', { name: 'Menu action' }),
      ).toBeOnTheScreen();
      await app.rerender(panel(false));
      expect(screen.queryByRole('button', { name: 'Menu action' })).toBeNull();
      expect(
        screen.getByRole('button', {
          name: 'Menu action',
          includeHiddenElements: true,
        }),
      ).toBeOnTheScreen();
      await app.rerender(panel(true));
      expect(
        screen.getByRole('button', { name: 'Menu action' }),
      ).toBeOnTheScreen();
      await app.rerender(panel(false));
      await act(() => {
        finishExit?.({ finished: true });
      });
      expect(
        screen.queryByRole('button', {
          name: 'Menu action',
          includeHiddenElements: true,
        }),
      ).toBeNull();
    } finally {
      timing.mockRestore();
    }
  });

  it('puts grouped controls inside interactive glass that content shows through', async () => {
    expect.hasAssertions();
    const archive = jest.fn();
    await render(
      <GlassGroup>
        <ToolbarButton
          icon="archivebox"
          label="Archive"
          onPress={archive}
        />
      </GlassGroup>,
    );
    const material = renderedRoot();
    expect(material).toHaveProp('isInteractive', true);
    expect(StyleSheet.flatten(material.props.style)).not.toHaveProperty(
      'backgroundColor',
    );
    await fireEvent.press(
      within(material).getByRole('button', { name: 'Archive' }),
    );
    // oxlint-disable-next-line vitest/prefer-called-once -- Jest has no toHaveBeenCalledOnce matcher.
    expect(archive).toHaveBeenCalledTimes(1);
  });

  it('keeps only the native glass press for toolbar buttons inside interactive glass', async () => {
    expect.hasAssertions();
    await render(
      <>
        <ToolbarButton
          icon="arrow.uturn.backward"
          label="Undo"
          onPress={() => undefined}
        />
        <GlassGroup>
          <ToolbarButton
            icon="archivebox"
            label="Archive"
            onPress={() => undefined}
          />
        </GlassGroup>
      </>,
    );
    const undo = screen.getByRole('button', { name: 'Undo' });
    const archive = screen.getByRole('button', { name: 'Archive' });
    await fireEvent(undo, 'responderGrant', touch);
    await fireEvent(archive, 'responderGrant', touch);
    expect(undo).not.toHaveStyle({ backgroundColor: 'transparent' });
    expect(archive).toHaveStyle({ backgroundColor: 'transparent' });
  });

  it('keeps structural glass passive', async () => {
    expect.hasAssertions();
    await render(<Glass cornerRadius={22} />);
    expect(screen.root).toHaveProp('isInteractive', false);
  });
});
