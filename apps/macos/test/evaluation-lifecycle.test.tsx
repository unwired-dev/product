import { ok } from 'node:assert/strict';

import type { TableDocument } from '@private-email/mail-core/semantic-document';
import type { ComponentProps } from 'react';
import type { TurboModule } from 'react-native';

import { commandScript } from '@private-email/draft-editor/messages';
import { createDrafts, draftsOf } from '@private-email/mail-core/drafts';
import { createSyntheticDrafts } from '@private-email/mail-core/testing/drafts';
import {
  act,
  fireEvent,
  render,
  screen,
  waitFor,
  within,
} from '@testing-library/react-native';
import { act as commit, useLayoutEffect, useState } from 'react';
import { DeviceEventEmitter, TurboModuleRegistry, View } from 'react-native';

import type { OpenDraft } from '../src/composer.tsx';
import type { useComposerNavigation } from '../src/mailbox.tsx';

import {
  CommandPaletteProvider,
  useCloseGuard,
} from '../src/command-palette.tsx';
import { App, alex, registration } from './evaluation-app.tsx';
import { answer, lastFreeze, press, simulatedPage } from './evaluation-page.ts';
import { chooseSheetButton, sheetShown } from './native-alert.ts';
import { injectedScripts } from './webview.tsx';

// What a `registration-draft-editor` build substitutes; the page itself runs only in WebKit.
// oxlint-disable-next-line vitest/prefer-import-in-mock -- Jest requires a module name, not a dynamic import.
jest.mock('@private-email/draft-editor/page', () => ({
  editorPage: '<!doctype html><title>Tiptap evaluation page</title>',
}));

// Substitute only the native menu boundary; other native lookups keep their host behavior.
const commandModule = (menu: TurboModule) => {
  const get = TurboModuleRegistry.get.bind(TurboModuleRegistry);
  return jest
    .spyOn(TurboModuleRegistry, 'get')
    .mockImplementation((name) =>
      name === 'UnwiredCommands' ? menu : get(name),
    );
};

function CloseGuardProbe({
  leave,
}: {
  readonly leave: () => Promise<boolean>;
}) {
  useCloseGuard(leave);
  return null;
}

function RetiringApp({
  drafts,
  onReady,
}: {
  readonly drafts: ReturnType<typeof createDrafts>;
  readonly onReady: (retire: () => void) => void;
}) {
  const [present, setPresent] = useState(true);
  useLayoutEffect(() => {
    onReady(() => {
      setPresent(false);
    });
  }, [onReady]);
  return present ? <App drafts={drafts} /> : null;
}

describe('evaluation composer lifetime', () => {
  it('refuses a rejected native close and permits a later close attempt', async () => {
    expect.hasAssertions();
    const menu: TurboModule &
      Readonly<{
        addListener: () => void;
        removeListeners: () => void;
        guardClose: ReturnType<typeof jest.fn>;
        finishClose: ReturnType<typeof jest.fn>;
      }> = {
      addListener: () => undefined,
      removeListeners: () => undefined,
      guardClose: jest.fn(),
      finishClose: jest.fn(),
    };
    const registry = commandModule(menu);
    try {
      const leave = jest
        .fn<Promise<boolean>, []>()
        .mockRejectedValueOnce(new Error('Synthetic close failure'))
        .mockResolvedValue(true);
      await render(
        <CommandPaletteProvider windowId="rejected-close">
          <CloseGuardProbe leave={leave} />
        </CommandPaletteProvider>,
      );
      await act(async () => {
        DeviceEventEmitter.emit('windowShouldClose', {
          window: 'inbox-window-rejected-close',
        });
      });
      await waitFor(() => {
        expect(menu.finishClose).toHaveBeenLastCalledWith(
          'inbox-window-rejected-close',
          false,
        );
      });
      await act(async () => {
        DeviceEventEmitter.emit('windowShouldClose', {
          window: 'inbox-window-rejected-close',
        });
      });
      await waitFor(() => {
        expect(menu.finishClose.mock.calls).toStrictEqual([
          ['inbox-window-rejected-close', false],
          ['inbox-window-rejected-close', true],
        ]);
      });
    } finally {
      registry.mockRestore();
    }
  });

  it('answers navigation at once when Close fails without asking', async () => {
    expect.hasAssertions();
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    const drafts = createDrafts(storage.native, registration);
    const navigation: {
      current: ReturnType<typeof useComposerNavigation> | undefined;
    } = { current: undefined };
    await render(
      <App
        drafts={drafts}
        onNavigation={(value) => {
          navigation.current = value;
        }}
      />,
    );
    await press('New Message');
    await simulatedPage().report({});
    ok(navigation.current, 'Expected navigation');
    const leaving = navigation.current.leave;
    let allowed: boolean | undefined = undefined;
    await act(async () => {
      void leaving().then((result) => {
        allowed = result;
        return result;
      });
    });
    // The page stops before acknowledging the freeze, so Close neither finishes nor asks.
    await act(async () => {
      screen.getByTestId('message-webview').props.onError();
    });
    await waitFor(() => {
      expect({ allowed }).toStrictEqual({ allowed: false });
    });
    // A later Close finishes without running the abandoned navigation.
    allowed = undefined;
    await press('Close');
    await waitFor(() => {
      expect(screen.queryByText(/evaluation editor stopped/u)).toBeNull();
    });
    expect(allowed).toBeUndefined();
  });

  it('fails Close when the page never confirms its freeze, and a later Close finishes (#3461)', async () => {
    expect.hasAssertions();
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    const drafts = createDrafts(storage.native, registration);
    const navigation: {
      current: ReturnType<typeof useComposerNavigation> | undefined;
    } = { current: undefined };
    await render(
      <App
        drafts={drafts}
        onNavigation={(value) => {
          navigation.current = value;
        }}
      />,
    );
    await press('New Message');
    await simulatedPage().report({});
    ok(navigation.current, 'Expected navigation');
    const leaving = navigation.current.leave;
    const results: boolean[] = [];
    const close = async () =>
      act(async () => {
        void (async () => {
          results.push(await leaving());
        })();
      });
    jest.useFakeTimers();
    try {
      // The page, alive but hung, confirms neither freeze in time; the first never reaches it.
      await close();
      const first = lastFreeze();
      await act(async () => {
        jest.advanceTimersByTime(4999);
      });
      expect(results).toStrictEqual([]);
      await act(async () => {
        jest.advanceTimersByTime(1);
      });
      expect(results).toStrictEqual([false]);
      await close();
      expect(lastFreeze()).not.toBe(first);
      await act(async () => {
        jest.advanceTimersByTime(5000);
      });
    } finally {
      jest.useRealTimers();
    }
    // Editing resumes with Try Again offered.
    expect({
      results,
      resumed: injectedScripts.slice(-2),
      offered: screen.queryByRole('button', { name: 'Try Again' }) !== null,
    }).toStrictEqual({
      results: [false, false],
      resumed: [
        commandScript({ type: 'editable', editable: true }),
        commandScript({ type: 'focus' }),
      ],
      offered: true,
    });
    // The second freeze's late report brings the page's last edit and changes nothing else.
    const second = lastFreeze();
    ok(second !== undefined, 'Expected the second freeze');
    await simulatedPage().report({
      frozen: true,
      request: second,
      document: [{ kind: 'paragraph', spans: [{ text: 'Late edit' }] }],
    });
    expect(screen.getByRole('button', { name: 'Try Again' })).toBeOnTheScreen();
    // The next Close finishes on its own confirmation rather than an earlier one.
    await close();
    await simulatedPage().report({ frozen: true, request: second });
    expect({ asked: sheetShown(), results }).toStrictEqual({
      asked: undefined,
      results: [false, false],
    });
    await simulatedPage().report({ frozen: true });
    await answer('Save');
    await waitFor(() => {
      expect(results).toStrictEqual([false, false, true]);
    });
    expect({
      page: screen.queryByTestId('message-webview'),
      body: draftsOf(drafts.getSnapshot())[0]?.body,
    }).toStrictEqual({
      page: null,
      body: [{ kind: 'paragraph', spans: [{ text: 'Late edit' }] }],
    });
  });

  it('continues pending navigation after the current Draft is saved', async () => {
    expect.hasAssertions();
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    const drafts = createDrafts(storage.native, registration);
    const navigation: {
      current: ReturnType<typeof useComposerNavigation> | undefined;
    } = { current: undefined };
    await render(
      <App
        drafts={drafts}
        onNavigation={(value) => {
          navigation.current = value;
        }}
      />,
    );
    await press('New Message');
    await simulatedPage().typed('Keep this Draft');
    ok(navigation.current, 'Expected navigation');
    const leaving = navigation.current.leave;
    let allowed: boolean | undefined = undefined;
    await act(async () => {
      void leaving().then((result) => {
        allowed = result;
        return result;
      });
    });
    expect(allowed).toBeUndefined();
    await simulatedPage().report({ frozen: true });
    await answer('Cancel');
    await waitFor(() => {
      expect({ allowed }).toStrictEqual({ allowed: false });
    });
    allowed = undefined;
    await act(async () => {
      void leaving().then((result) => {
        allowed = result;
        return result;
      });
    });
    await simulatedPage().report({ frozen: true });
    await answer('Save');
    await waitFor(() => {
      expect(allowed).toBe(true);
    });
    expect(screen.queryByTestId('message-webview')).toBeNull();
  });

  it('finishes deleting its conflict copy after the composer unmounts', async () => {
    expect.hasAssertions();
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    const drafts = createDrafts(storage.native, registration);
    const app = await render(<App drafts={drafts} />);
    await press('New Message');
    const [before] = draftsOf(drafts.getSnapshot());
    ok(before, 'Expected the created Draft');
    const other = createDrafts(storage.native, registration);
    await other.load();
    await simulatedPage().report({});
    await fireEvent.changeText(screen.getByLabelText('Subject'), 'Discard me');
    storage.setLocked(true);
    await press('Close');
    await answer('Save');
    await screen.findByText(/This Draft could not be saved/u);
    storage.setLocked(false);
    await other.update({ ...before, subject: 'Other writer' }, before);
    storage.hold();
    await press('Close');
    await answer('Don’t Save');
    await app.unmount();
    await act(async () => {
      storage.release();
      await drafts.save();
    });
    const reopened = createDrafts(storage.native, registration);
    await reopened.load();
    expect(draftsOf(reopened.getSnapshot())).toMatchObject([
      { id: before.id, subject: 'Other writer' },
    ]);
  });

  it.each([
    {
      transition: 'opens locked, then unlocks',
      refusals: ['locked'],
      kind: 'locked',
    },
    { transition: 'opens', refusals: [], kind: 'ready' },
  ])(
    'retires an open editor for good, storing nothing from it, once another Product Account $transition',
    async ({ refusals, kind }) => {
      expect.hasAssertions();
      let productAccount = 'synthetic-product-account';
      const listeners = new Set<() => void>();
      let snapshot = registration.getSnapshot();
      const session = {
        getSnapshot: () => snapshot,
        subscribe: (listener: () => void) => {
          listeners.add(listener);
          return () => {
            listeners.delete(listener);
          };
        },
      };
      const storage = createSyntheticDrafts(() => productAccount);
      const open = jest.spyOn(storage.native, 'openDrafts');
      const drafts = createDrafts(storage.native, session);
      await render(<App drafts={drafts} />);
      await press('New Message');
      const [created] = draftsOf(drafts.getSnapshot());
      ok(created, 'Expected the created Draft');
      await simulatedPage().typed('Written before the account changed');
      // A locked device refuses to open Drafts until it is unlocked.
      for (const code of refusals) {
        open.mockRejectedValue(Object.assign(new Error(code), { code }));
      }
      // Another Product Account signs in on this device while the editor is open.
      productAccount = 'next-product-account';
      snapshot = {
        ...snapshot,
        snapshot: { ...snapshot.snapshot, productAccountId: productAccount },
      };
      await act(async () => {
        for (const listener of listeners) {
          listener();
        }
        await drafts.load();
      });
      expect(drafts.getSnapshot()).toMatchObject({ kind });
      expect(screen.queryByTestId('message-webview')).toBeNull();
      // Unlocking shows the new account's Drafts, never the editor's version.
      open.mockRestore();
      await act(() => drafts.load());
      expect(drafts.getSnapshot()).toMatchObject({ kind: 'ready', drafts: [] });
      expect(
        screen.getByText('This Draft is not available.'),
      ).toBeOnTheScreen();
      const next = createDrafts(storage.native, session);
      await next.load();
      productAccount = 'synthetic-product-account';
      const previous = createDrafts(storage.native, registration);
      await previous.load();
      expect([
        draftsOf(next.getSnapshot()),
        draftsOf(previous.getSnapshot()),
      ]).toStrictEqual([[], [created]]);
    },
  );

  it('ignores Save when its editor retires after the native answer is decoded', async () => {
    expect.hasAssertions();
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    const drafts = createDrafts(storage.native, registration);
    let retire: () => void = () => undefined;
    await render(
      <RetiringApp
        drafts={drafts}
        onReady={(remove) => {
          retire = remove;
        }}
      />,
    );
    await press('New Message');
    const [created] = draftsOf(drafts.getSnapshot());
    ok(created, 'Expected the created Draft');
    // No page-ready report: the native Subject can be edited before WebKit loads.
    await fireEvent.changeText(
      screen.getByLabelText('Subject'),
      'Unsaved subject',
    );
    await press('Close');
    chooseSheetButton('Save');
    // The bridge helper decodes first; retire before the effect consumes that result.
    await Promise.resolve();
    await commit(retire);
    await drafts.save();
    const reopened = createDrafts(storage.native, registration);
    await reopened.load();
    expect(draftsOf(reopened.getSnapshot())).toStrictEqual([created]);
  });

  const later = [
    { kind: 'paragraph', spans: [{ text: 'Window B, later' }] },
  ] as const;
  const windowA = [
    { kind: 'paragraph', spans: [{ text: 'Window A' }] },
  ] as const;

  it('moves a stale window and its mounted page to a conflicting copy, then chooses Save there', async () => {
    expect.hasAssertions();
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    const drafts = createDrafts(storage.native, registration);
    await drafts.load();
    const id = await drafts.create({
      id: alex,
      address: 'alex@example.invalid',
    });
    ok(id, 'Expected a Draft');
    // Two windows of the app share its Draft store and open the same Draft.
    await render(
      <>
        <View testID="window-a">
          <App drafts={drafts} />
        </View>
        <View testID="window-b">
          <App drafts={drafts} />
        </View>
      </>,
    );
    const inWindow = (name: string) => within(screen.getByTestId(name));
    const pageOf = (name: string) =>
      simulatedPage(() => inWindow(name).getByTestId('message-webview'));
    // Close and the sheet's choice each wait for that window's page to acknowledge its last edit.
    const finish = async (name: string, choice: string) => {
      const close = await inWindow(name).findByRole('button', {
        name: 'Close',
      });
      await act(async () => {
        await fireEvent.press(close);
      });
      await pageOf(name).report({ frozen: true });
      await act(async () => {
        chooseSheetButton(choice);
      });
      await pageOf(name).report({ frozen: true });
    };
    for (const name of ['window-a', 'window-b']) {
      const row = await inWindow(name).findByRole('button', {
        name: /^Draft\./u,
      });
      await act(async () => {
        await fireEvent.press(row);
      });
    }
    await pageOf('window-a').typed('Window A');
    await finish('window-a', 'Save');
    expect(inWindow('window-a').queryByTestId('message-webview')).toBeNull();
    // Window B still edits the version it opened; its save keeps it as a conflicting copy.
    const stale = pageOf('window-b');
    await stale.typed('Window B');
    const page = inWindow('window-b').getByTestId('message-webview');
    storage.setLocked(true);
    await finish('window-b', 'Save');
    await inWindow('window-b').findByText(/This Draft could not be saved/u);
    const copy = draftsOf(drafts.getSnapshot()).find(
      (draft) => draft.id !== id,
    );
    ok(copy, 'Expected the conflicting copy');
    expect(copy).toMatchObject({
      conflict: true,
      body: [{ kind: 'paragraph', spans: [{ text: 'Window B' }] }],
    });
    // The same page now edits the copy; the page/store integration checks Undo and Redo.
    expect(inWindow('window-b').getByTestId('message-webview')).toBe(page);
    await stale.report({ document: later });
    storage.setLocked(false);
    await finish('window-b', 'Save');
    expect(inWindow('window-b').queryByTestId('message-webview')).toBeNull();
    const reopened = createDrafts(storage.native, registration);
    await reopened.load();
    const stored = draftsOf(reopened.getSnapshot()).map((draft) => [
      draft.id,
      draft.body,
    ]);
    expect(Object.fromEntries(stored)).toStrictEqual({
      [id]: windowA,
      [copy.id]: later,
    });
  });

  it('asks again on Close after Cancel, including Close while the page finishes', async () => {
    expect.hasAssertions();
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    await render(<App drafts={createDrafts(storage.native, registration)} />);
    await press('New Message');
    const page = simulatedPage();
    await page.typed('A changed message');
    await press('Close');
    await answer('Cancel');
    expect(sheetShown()).toBeUndefined();
    expect(screen.getByRole('button', { name: 'Send' })).toBeOnTheScreen();
    await press('Close');
    expect(sheetShown()?.buttons).toStrictEqual([
      'Save',
      'Don’t Save',
      'Cancel',
    ]);
    await answer('Cancel');
    await press('Close', false);
    await page.report({ frozen: true });
    expect(sheetShown()).toBeDefined();
  });

  it('journals unsaved edits and restores them in the page (#2933)', async () => {
    expect.hasAssertions();
    jest.useFakeTimers({
      doNotFake: ['nextTick', 'setImmediate', 'queueMicrotask'],
    });
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    const drafts = createDrafts(storage.native, registration);
    try {
      const first = await render(<App drafts={drafts} />);
      await press('New Message');
      await fireEvent.changeText(
        screen.getByLabelText('Subject'),
        'Unsaved plan',
      );
      await simulatedPage().typed('Typed before the app ended');
      // A few seconds after the edits, the editor journals them without storing the Draft.
      await act(async () => {
        await jest.advanceTimersByTimeAsync(4000);
      });
      expect(storage.recoveryRecords().size).toBe(1);
      // The app ends without Close.
      await first.unmount();
    } finally {
      jest.useRealTimers();
    }
    const reopened = createDrafts(storage.native, registration);
    await reopened.load();
    const records = await reopened.recovered();
    ok(records, 'Expected storage to read the recovery records');
    const [record] = records;
    ok(record?.base, 'Expected a recovery record with its stored version');
    expect(record.base.subject).toBe('');
    // Restore, as the window's offer answers it, opens the page on the recovered edits.
    reopened.take(record.version.id);
    await render(
      <App
        drafts={reopened}
        restore={{ version: record.version, base: record.base }}
      />,
    );
    expect(
      screen.getByTestId('message-webview').props
        .injectedJavaScriptBeforeContentLoaded,
    ).toContain('"spans":[{"text":"Typed before the app ended"}]');
    expect(screen.getByLabelText('Subject')).toHaveProp(
      'value',
      'Unsaved plan',
    );
    // Close asks to save them, and Save stores them and removes the record.
    await press('Close');
    await answer('Save');
    await waitFor(() => {
      expect(storage.recoveryRecords().size).toBe(0);
    });
    expect(draftsOf(reopened.getSnapshot())).toMatchObject([
      {
        subject: 'Unsaved plan',
        body: [
          {
            kind: 'paragraph',
            spans: [{ text: 'Typed before the app ended' }],
          },
        ],
      },
    ]);
  });

  it('asks before Command-W closes a window with unsaved edits', async () => {
    expect.hasAssertions();
    // Substitute only the native menu boundary that Command-W and Quit reach.
    const menu: TurboModule &
      Readonly<{
        addListener: () => void;
        removeListeners: () => void;
        saveFocus: () => void;
        restoreFocus: () => void;
        setComposerIndents: () => void;
        guardClose: ReturnType<typeof jest.fn>;
        finishClose: ReturnType<typeof jest.fn>;
      }> = {
      addListener: () => undefined,
      removeListeners: () => undefined,
      saveFocus: () => undefined,
      restoreFocus: () => undefined,
      setComposerIndents: () => undefined,
      guardClose: jest.fn(),
      finishClose: jest.fn(),
    };
    const registry = commandModule(menu);
    try {
      const storage = createSyntheticDrafts(() => 'synthetic-product-account');
      const drafts = createDrafts(storage.native, registration);
      await render(<App drafts={drafts} />);
      await press('New Message');
      await simulatedPage().typed('Keep this Draft');
      expect(menu.guardClose).toHaveBeenLastCalledWith('inbox-window-', true);
      const closeWindow = async () => {
        await act(async () => {
          DeviceEventEmitter.emit('windowShouldClose', {
            window: 'inbox-window-',
          });
        });
      };
      await act(async () => {
        DeviceEventEmitter.emit('windowShouldClose', {
          window: 'inbox-window-other',
        });
      });
      expect({
        sheet: sheetShown(),
        answers: menu.finishClose.mock.calls,
      }).toStrictEqual({ sheet: undefined, answers: [] });
      // The window stays open while the save question is answered.
      await closeWindow();
      await simulatedPage().report({ frozen: true });
      // A repeated native request (including Quit during Command-W) keeps the same choice.
      await closeWindow();
      expect(menu.finishClose).not.toHaveBeenCalled();
      await answer('Cancel');
      await waitFor(() => {
        expect(menu.finishClose).toHaveBeenLastCalledWith(
          'inbox-window-',
          false,
        );
      });
      menu.finishClose.mockClear();
      await closeWindow();
      await simulatedPage().report({ frozen: true });
      storage.setLocked(true);
      await answer('Save');
      await waitFor(() => {
        expect(menu.finishClose).toHaveBeenLastCalledWith(
          'inbox-window-',
          false,
        );
      });
      storage.setLocked(false);
      menu.finishClose.mockClear();
      await closeWindow();
      await simulatedPage().report({ frozen: true });
      await answer('Save');
      await waitFor(() => {
        expect(menu.finishClose).toHaveBeenCalledWith('inbox-window-', true);
      });
      expect(draftsOf(drafts.getSnapshot())[0]?.body).toStrictEqual([
        { kind: 'paragraph', spans: [{ text: 'Keep this Draft' }] },
      ]);
      expect(menu.guardClose).toHaveBeenLastCalledWith('inbox-window-', false);
    } finally {
      registry.mockRestore();
    }
  });

  it('offers Format › Increase Indent and Decrease Indent as the page reports, for this page only', async () => {
    expect.hasAssertions();
    const indents = jest.fn<undefined, [string, boolean, boolean]>();
    const menu: TurboModule &
      Readonly<{
        addListener: () => void;
        removeListeners: () => void;
        guardClose: () => void;
        setComposerIndents: typeof indents;
      }> = {
      addListener: () => undefined,
      removeListeners: () => undefined,
      guardClose: () => undefined,
      setComposerIndents: indents,
    };
    const registry = commandModule(menu);
    try {
      const storage = createSyntheticDrafts(() => 'synthetic-product-account');
      const drafts = createDrafts(storage.native, registration);
      await render(<App drafts={drafts} />);
      await press('New Message');
      const offered = () => indents.mock.calls.at(-1);
      expect(offered()?.slice(1)).toStrictEqual([false, false]);
      const { report } = simulatedPage();
      await report({
        kind: 'bulleted',
        indents: { outdent: true, indent: false },
      });
      // The identifier that native code finds around the focused web view.
      const body: unknown = screen.getByTestId(/^composer-body/u).props.testID;
      expect(offered()).toStrictEqual([body, true, false]);
      const choose = async (target: unknown) => {
        await act(async () => {
          DeviceEventEmitter.emit('indent', {
            body: target,
            direction: 'outdent',
          });
        });
      };
      injectedScripts.length = 0;
      await choose('composer-body-another');
      expect(injectedScripts).toStrictEqual([]);
      await choose(body);
      expect(injectedScripts).toStrictEqual([
        commandScript({ type: 'indent', direction: 'outdent' }),
      ]);
      // A stopped page takes no command, so neither item is offered.
      await act(async () => {
        await fireEvent(
          screen.getByTestId('message-webview'),
          'contentProcessDidTerminate',
        );
      });
      expect(offered()?.slice(1)).toStrictEqual([false, false]);
    } finally {
      registry.mockRestore();
    }
  });
});

// A New Message window's page composer returns its Draft to the Inbox window (#3899).
describe('evaluation composer in a New Message window', () => {
  const menu: TurboModule &
    Readonly<{
      addListener: () => void;
      removeListeners: () => void;
      saveFocus: () => void;
      restoreFocus: () => void;
      setComposerIndents: () => void;
      guardClose: () => void;
      finishClose: ReturnType<typeof jest.fn>;
    }> = {
    addListener: () => undefined,
    removeListeners: () => undefined,
    saveFocus: () => undefined,
    restoreFocus: () => undefined,
    setComposerIndents: () => undefined,
    guardClose: () => undefined,
    finishClose: jest.fn(),
  };
  // Runs `body` with the native menu boundary that Command-W and Quit reach.
  const inWindow = async (body: () => Promise<void>) => {
    menu.finishClose.mockClear();
    const registry = commandModule(menu);
    try {
      await body();
    } finally {
      registry.mockRestore();
    }
  };
  const finalBody: TableDocument = [
    { kind: 'paragraph', spans: [{ text: 'Final words' }] },
  ];
  // Opens a New Message with a Subject and body text in a window that returns its Draft.
  const opened = async (props: Omit<ComponentProps<typeof App>, 'drafts'>) => {
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    const drafts = createDrafts(storage.native, registration);
    await render(
      <App
        drafts={drafts}
        {...props}
      />,
    );
    await press('New Message');
    await simulatedPage().typed('Back to the Inbox');
    await act(async () => {
      fireEvent.changeText(screen.getByLabelText('Subject'), 'Returning');
    });
    return { storage, drafts };
  };
  // Command-W, or Quit with `quitting`, after which the page reports its frozen body.
  const closeWindow = async (event: Readonly<{ quitting?: boolean }> = {}) => {
    await act(async () => {
      DeviceEventEmitter.emit('windowShouldClose', {
        window: 'inbox-window-',
        ...event,
      });
    });
    await simulatedPage().report({ frozen: true });
  };

  it('asks to return the Draft when its window closes, and the usual question on Quit', async () => {
    expect.hasAssertions();
    await inWindow(async () => {
      const returnTo = jest.fn<Promise<undefined>, []>();
      await opened({ returnTo });
      await closeWindow({ quitting: true });
      expect(sheetShown()?.title).toBe(
        'Do you want to save this message as a draft?',
      );
      await answer('Cancel');
      await closeWindow();
      expect(sheetShown()).toStrictEqual({
        title: 'Save this Draft?',
        detail: expect.stringContaining('Returning'),
        buttons: ['Save Draft', 'Discard Draft', 'Cancel'],
        symbol: { name: 'square.and.pencil', color: expect.anything() },
      });
      // Cancel keeps the window open with its Draft.
      await answer('Cancel');
      expect(screen.getByTestId('message-webview')).toBeOnTheScreen();
      expect(returnTo).not.toHaveBeenCalled();
    });
  });

  it('hands the Draft with its final body to the Inbox window, after Try Again when storage refused', async () => {
    expect.hasAssertions();
    await inWindow(async () => {
      const take = jest.fn<undefined, [string]>();
      const { storage, drafts } = await opened({
        returnTo: async () => take,
      });
      await closeWindow();
      storage.setLocked(true);
      await answer('Save Draft');
      expect(screen.getByText(/could not be saved/u)).toBeOnTheScreen();
      expect(take).not.toHaveBeenCalled();
      storage.setLocked(false);
      await press('Try Again', false);
      await simulatedPage().report({ frozen: true, document: finalBody });
      await waitFor(() => {
        expect(screen.queryByTestId('message-webview')).toBeNull();
      });
      const [saved] = draftsOf(drafts.getSnapshot());
      ok(saved);
      expect(take.mock.calls).toStrictEqual([[saved.id]]);
      expect(saved).toMatchObject({ subject: 'Returning', body: finalBody });
    });
  });

  it('keeps the Draft unsaved and refocuses its page when the Inbox window keeps it out', async () => {
    expect.hasAssertions();
    await inWindow(async () => {
      const returnTo = jest.fn(async () => undefined);
      const { drafts } = await opened({ returnTo });
      await closeWindow();
      await answer('Save Draft');
      expect(returnTo.mock.calls).toStrictEqual([[]]);
      expect(screen.getByTestId('message-webview')).toBeOnTheScreen();
      // Editing resumes with the keyboard in the page.
      expect(injectedScripts.slice(-2)).toContain(
        commandScript({ type: 'focus' }),
      );
      expect(draftsOf(drafts.getSnapshot())[0]?.subject).toBe('');
    });
  });

  it('deletes the Draft on Discard Draft without returning it', async () => {
    expect.hasAssertions();
    await inWindow(async () => {
      const returnTo = jest.fn<Promise<undefined>, []>();
      const { drafts } = await opened({ returnTo });
      await closeWindow();
      await answer('Discard Draft');
      await waitFor(() => {
        expect(draftsOf(drafts.getSnapshot())).toStrictEqual([]);
      });
      expect(menu.finishClose).toHaveBeenLastCalledWith('inbox-window-', true);
      expect(returnTo).not.toHaveBeenCalled();
    });
  });

  it('saves the final body of the Inbox window’s open page before a returning Draft takes its place', async () => {
    expect.hasAssertions();
    await inWindow(async () => {
      const shown: Array<OpenDraft | undefined> = [];
      const { drafts } = await opened({
        onOpenDraft: (draft) => {
          shown.push(draft);
        },
      });
      const open = shown.at(-1);
      ok(open);
      expect(open.title()).toBe('Returning');
      let settled: boolean | undefined = undefined;
      let saving: Promise<boolean> = Promise.resolve(false);
      await act(async () => {
        saving = open.save().then((done) => (settled = done));
      });
      // The save waits for the page's final body.
      expect(settled).toBeUndefined();
      await simulatedPage().report({ frozen: true, document: finalBody });
      await expect(saving).resolves.toBe(true);
      expect(draftsOf(drafts.getSnapshot())[0]?.body).toStrictEqual(finalBody);
      expect(shown.at(-1)).toBeUndefined();
    });
  });
});
