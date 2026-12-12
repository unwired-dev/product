import { ok } from 'node:assert/strict';

import type { Command } from '@private-email/draft-editor/messages';
import type { NativeAssistance } from '@private-email/mail-core/assistance';
import type { Draft } from '@private-email/mail-core/drafts';
import type { SemanticDocument } from '@private-email/mail-core/semantic-document';

import { commandScript } from '@private-email/draft-editor/messages';
import { rewriteInput } from '@private-email/mail-core/assistance';
import { createDrafts, draftsOf } from '@private-email/mail-core/drafts';
import { createMailboxes } from '@private-email/mail-core/mailboxes';
import { createOutbox } from '@private-email/mail-core/outbox';
import { typedBody } from '@private-email/mail-core/responses';
import { imagesOf, textOf } from '@private-email/mail-core/semantic-document';
import { createSyntheticDrafts } from '@private-email/mail-core/testing/drafts';
import {
  createSyntheticGmail,
  syntheticConnections,
} from '@private-email/mail-core/testing/gmail-mailbox';
import {
  createMockMailSession,
  syntheticReply,
  syntheticRewrite,
  syntheticTranslation,
} from '@private-email/mail-core/testing/mock-session';
import { syntheticMailboxes } from '@private-email/mail-core/testing/registration-vault';
import {
  act,
  fireEvent,
  render,
  screen,
  waitFor,
  within,
} from '@testing-library/react-native';
import { AccessibilityInfo, StyleSheet } from 'react-native';

import { MailAssistanceProfileContext } from '../src/mail-assistance-lifetime.ts';
import { AssistanceContext } from '../src/message-summary.tsx';
import { offerReview } from '../src/thank-and-reply.tsx';
import { TranslationContext } from '../src/translation.tsx';
import { App, alex, registration } from './evaluation-app.tsx';
import {
  answer,
  lastAdded,
  lastCommand,
  lastSent,
  press,
  simulatedPage,
} from './evaluation-page.ts';
import { chooseSheetButton, sheetShown } from './native-alert.ts';
import { appleContacts } from './native-contacts.ts';
import { chooseMenuItem, chooseSubmenuItem, menuItems } from './native-menu.ts';
import { focusRequests, injectedScripts } from './webview.tsx';

// What a `registration-draft-editor` build substitutes; the page itself runs only in WebKit.
// oxlint-disable-next-line vitest/prefer-import-in-mock -- Jest requires a module name, not a dynamic import.
jest.mock('@private-email/draft-editor/page', () => ({
  editorPage: '<!doctype html><title>Tiptap evaluation page</title>',
}));

// Chooses `title` in the system context menu around `element`.
const choose = async (
  element: ReturnType<typeof screen.getByText>,
  title: string,
) => {
  let menu = element.parent;
  while (menu !== null && menu.type !== 'UnwiredContextMenu') {
    menu = menu.parent;
  }
  ok(menu, 'Expected a context menu');
  interface Item {
    id: string;
    title: string;
    items?: readonly Item[];
  }
  const sections: ReadonlyArray<{ items: readonly Item[] }> =
    menu.props.sections;
  // A submenu's items, such as Image Size's, are chosen the same way.
  const item = sections
    .flatMap(({ items }) => items)
    .flatMap((each) => [each, ...(each.items ?? [])])
    .find((each) => each.title === title);
  ok(item, `Expected ${title}`);
  const select: (event: { nativeEvent: { id: string } }) => void =
    menu.props.onSelect;
  await act(async () => {
    select({ nativeEvent: { id: item.id } });
  });
};
// Drops `files` on the element labelled `label`, as AppKit delivers a drop to the nearest view
// that takes file drags.
const drop = async (
  label: string,
  files: ReadonlyArray<{ name: string; type: string; uri: string }>,
) => {
  let fiber = screen.getByLabelText(label).unstable_fiber;
  while (fiber !== null && fiber.memoizedProps?.onDrop === undefined) {
    fiber = fiber.return;
  }
  ok(fiber, 'Expected a view that takes file drops');
  const handler: (event: object) => void = fiber.memoizedProps.onDrop;
  await act(async () => {
    handler({ nativeEvent: { dataTransfer: { files } } });
  });
};
// The scrolling area holding `element`.
function scrollOf(
  element: ReturnType<typeof screen.getByText> | null,
): ReturnType<typeof screen.getByText> | null {
  return element === null || element.type === 'RCTScrollView'
    ? element
    : scrollOf(element.parent);
}
// fallow-ignore-start code-duplication -- The iPhone and iPad page composer's suite signs its mailboxes the same way.
// Alex's and Other's mailboxes, each with its own signature.
const signedAccount = {
  ...registration,
  getSnapshot: () => ({
    ...registration.getSnapshot(),
    snapshot: {
      ...registration.getSnapshot().snapshot,
      mailboxes: JSON.stringify([
        {
          id: alex,
          address: 'alex@example.invalid',
          state: 'connected',
          signature: typedBody('Alex Morgan'),
        },
        {
          id: syntheticMailboxes['other@example.invalid'],
          address: 'other@example.invalid',
          state: 'connected',
          signature: typedBody('Other Person'),
        },
      ]),
    },
  }),
};
const signatureKept = 'You edited this signature, so it wasn’t replaced.';
// fallow-ignore-end code-duplication
const saveBlocked =
  'This Draft could not be saved, so it stays open. Try again, or discard it.';
// Reopens a saved Draft while its native import is pending, then completes it before an exit.
async function settledImport(action: 'save' | 'delete' | 'unchanged') {
  const storage = createSyntheticDrafts(() => 'synthetic-product-account');
  const drafts = createDrafts(storage.native, registration);
  await drafts.load();
  const id = await drafts.create({ id: alex, address: 'alex@example.invalid' });
  ok(id, 'Expected a Draft');
  const [original] = draftsOf(drafts.getSnapshot());
  ok(original, 'Expected the created Draft');
  storage.addFile('file:///pending.png', 'pending');
  const asset = drafts.prepare({ name: 'pending.png', type: 'image/png' });
  await drafts.update({ ...original, attachments: [asset] }, original);
  storage.holdImports();
  const importing = drafts.importAsset(asset, {
    kind: 'file',
    uri: 'file:///pending.png',
  });
  await render(<App drafts={drafts} />);
  await press(/^Draft\./u);
  await act(async () => {
    storage.releaseImports();
    await importing;
  });
  if (action !== 'unchanged') {
    await act(async () => {
      fireEvent.changeText(
        screen.getByLabelText('Subject'),
        'Edited after import',
      );
    });
  }
  await press('Close');
  if (action !== 'unchanged') {
    await answer(action === 'save' ? 'Save' : 'Don’t Save');
  }
  return { drafts, id };
}

describe('the Tiptap evaluation composer', () => {
  /* oxlint-disable vitest/max-expects -- The journey proves one evaluation path end to end. */

  it('asks to save in the window’s sheet and withdraws it when the editor goes away', async () => {
    expect.hasAssertions();
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    const drafts = createDrafts(storage.native, registration);
    const app = await render(<App drafts={drafts} />);
    await press('New Message');
    const { typed } = simulatedPage();
    await typed('An unsaved message');
    await press('Close');
    // AppKit owns the sheet's focus, Return, Escape (its last button) and VoiceOver.
    expect(sheetShown()).toStrictEqual({
      title: 'Do you want to save this message as a draft?',
      detail: 'If you don’t save, this draft is deleted.',
      buttons: ['Save', 'Don’t Save', 'Cancel'],
    });
    // Body editing pauses while the sheet asks.
    expect(lastCommand()).toBe(
      commandScript({ type: 'editable', editable: false }),
    );
    injectedScripts.length = 0;
    await answer('Cancel');
    expect(sheetShown()).toBeUndefined();
    // Editing resumes with the body focused again, where AppKit returns the keyboard.
    expect(injectedScripts.slice(0, 2)).toStrictEqual([
      commandScript({ type: 'editable', editable: true }),
      commandScript({ type: 'focus' }),
    ]);
    await press('Close');
    await answer('Save');
    expect(draftsOf(drafts.getSnapshot())[0]?.body).toStrictEqual([
      { kind: 'paragraph', spans: [{ text: 'An unsaved message' }] },
    ]);
    // An editor that unmounts, as when another Product Account opens, withdraws its sheet unanswered.
    await press(/^Draft\./u);
    await typed('An edit nobody answers for');
    await press('Close');
    expect(sheetShown()).toBeDefined();
    await app.unmount();
    expect(sheetShown()).toBeUndefined();
    expect(draftsOf(drafts.getSnapshot())[0]?.body).toStrictEqual([
      { kind: 'paragraph', spans: [{ text: 'An unsaved message' }] },
    ]);
  });

  it('focuses To while the opened Draft has no recipient, and otherwise its body once the page is ready', async () => {
    expect.hasAssertions();
    injectedScripts.length = 0;
    focusRequests.count = 0;
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    const drafts = createDrafts(storage.native, registration);
    await render(<App drafts={drafts} />);
    const focused = () =>
      injectedScripts.filter(
        (script) => script === commandScript({ type: 'focus' }),
      ).length;
    // A New Message has no recipient, so To takes the keyboard and the page body does not.
    await press('New Message');
    await simulatedPage().report({});
    expect(screen.getByLabelText('To')).toHaveProp('autoFocus', true);
    expect([focused(), focusRequests.count]).toStrictEqual([0, 0]);
    // A recipient added while the Draft is open leaves the focus where it opened.
    await fireEvent.changeText(
      screen.getByLabelText('To'),
      'rowan@example.invalid, ',
    );
    expect(
      screen.getByRole('button', { name: 'To: rowan@example.invalid' }),
    ).toBeOnTheScreen();
    expect([focused(), focusRequests.count]).toStrictEqual([0, 0]);
    await press('Close');
    await answer('Save');
    // A Draft with a recipient focuses its body once the page is ready: the web view becomes the
    // window's first responder, then the page focuses its body (#3878).
    await press(/^Draft\./u);
    expect(screen.getByLabelText('To')).toHaveProp('autoFocus', false);
    expect([focused(), focusRequests.count]).toStrictEqual([0, 0]);
    await simulatedPage().report({});
    expect([focused(), focusRequests.count]).toStrictEqual([1, 1]);
    // Later reports never move focus again.
    await simulatedPage().typed('Thanks, Rowan');
    expect([focused(), focusRequests.count]).toStrictEqual([1, 1]);
  });

  // Opens a Draft to sam@example.invalid with `fields`, as a link or Reply All makes it (#3982).
  const openWith = async (fields: Partial<Draft>) => {
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    const drafts = createDrafts(storage.native, registration);
    await drafts.load();
    await drafts.create({ id: alex, address: 'alex@example.invalid' });
    const [created] = draftsOf(drafts.getSnapshot());
    ok(created, 'Expected the created Draft');
    await drafts.update(
      { ...created, to: [{ address: 'sam@example.invalid' }], ...fields },
      created,
    );
    await render(<App drafts={drafts} />);
    await press(/^Draft\./u);
    await simulatedPage().report({});
  };
  const copiesShown = () => [
    screen.queryByLabelText('Cc') !== null,
    screen.queryByLabelText('Bcc') !== null,
    screen.queryByRole('button', { name: 'Show Cc and Bcc' }) !== null,
  ];

  it('shows Cc and Bcc while Cc holds only typed text, with why Send waits (#3982)', async () => {
    expect.hasAssertions();
    // As a mailto link with an incomplete Cc address opens it.
    await openWith({ entries: { cc: 'kim@example' } });
    expect(copiesShown()).toStrictEqual([true, true, false]);
    expect(screen.getByLabelText('Cc')).toHaveProp('value', 'kim@example');
    expect(
      screen.getByText(
        '“kim@example” is not a complete address. Correct it to send.',
      ),
    ).toBeOnTheScreen();
  });

  it('keeps Cc and Bcc shown after an edit removes their last recipient (#3982)', async () => {
    expect.hasAssertions();
    // As Reply All opens it, with Cc shown for its recipient alone.
    await openWith({ cc: [{ address: 'kim@example.invalid' }] });
    await press('Cc: kim@example.invalid');
    expect(
      screen.queryByRole('button', { name: 'Cc: kim@example.invalid' }),
    ).toBeNull();
    expect(copiesShown()).toStrictEqual([true, true, false]);
  });

  it('keeps edits in the editor until Save, and reopens them after relaunch', async () => {
    expect.hasAssertions();
    injectedScripts.length = 0;
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    const drafts = createDrafts(storage.native, registration);
    const first = await render(<App drafts={drafts} />);
    await press('New Message');
    const { typed } = simulatedPage();
    const page = await screen.findByTestId('message-webview');
    // A non-persistent, cache-free WebKit view that never leaves its packaged page.
    expect(page).toHaveProp('incognito', true);
    expect(page).toHaveProp('cacheEnabled', false);
    expect(page).toHaveProp('source', {
      html: '<!doctype html><title>Tiptap evaluation page</title>',
    });
    expect(
      page.props.onShouldStartLoadWithRequest({
        url: 'about:blank',
        navigationType: 'other',
      }),
    ).toBe(true);
    expect([
      page.props.onShouldStartLoadWithRequest({
        url: 'https://example.com/',
        navigationType: 'other',
      }),
    ]).toStrictEqual([false]);
    expect(page.props.injectedJavaScriptBeforeContentLoaded).toBe(
      'window.draftEditor = {"document":[{"kind":"paragraph","spans":[]}],"attachments":[],"label":"Message body"}; document.documentElement.style.cssText = \'--draft-inset-top: 12px; --draft-inset-x: 32px; --draft-font-size: 15px; --draft-line-height: calc(22 / 15); --draft-paragraph-gap: 0; --draft-text: light-dark(rgba(0, 0, 0, 0.85), rgba(255, 255, 255, 0.85))\'; document.documentElement.toggleAttribute(\'data-draft-flush-end\', false); addEventListener(\'keydown\', (event) => { if (event.key === \'Enter\' && event.metaKey && !event.shiftKey && !event.altKey && !event.ctrlKey && !event.isComposing) event.stopPropagation(); }, true); true;',
    );

    // Edits stay in the editor: nothing is saved, and no saving status is shown.
    await typed('Hello from Tiptap');
    expect(screen.queryByText(/^Draft · /u)).toBeNull();
    expect(draftsOf(drafts.getSnapshot())[0]?.body).toStrictEqual([
      { kind: 'paragraph', spans: [] },
    ]);
    // A page message that is not a valid body changes nothing.
    await act(async () => {
      await fireEvent(page, 'message', {
        nativeEvent: {
          data: '{"type":"update","revision":1,"document":[],"selection":{"start":0,"end":0},"marks":[],"kind":"paragraph","undo":true,"redo":false}',
        },
      });
    });
    // Close asks first; a Save Draft that storage refuses keeps the editor open to try again.
    await press('Close');
    storage.setLocked(true);
    await answer('Save');
    expect(screen.getByText(saveBlocked)).toBeOnTheScreen();
    expect(page).toBeOnTheScreen();
    // A refused Save also returns the keyboard to the page that finishing blurred.
    expect(injectedScripts.slice(-2)).toStrictEqual([
      commandScript({ type: 'editable', editable: true }),
      commandScript({ type: 'focus' }),
    ]);
    // Editing again clears the notice, and the unsaved edit still asks on Close.
    await typed('Hello from Tiptap, again');
    expect(screen.queryByText(saveBlocked)).not.toBeOnTheScreen();
    storage.setLocked(false);
    await press('Close');
    await answer('Save');
    expect(screen.queryByTestId('message-webview')).toBeNull();
    // WebKit can queue a callback before Close removes the page. Retired pages cannot edit.
    await act(async () => {
      page.props.onMessage({
        nativeEvent: {
          data: JSON.stringify({
            type: 'update',
            revision: 99,
            document: [
              { kind: 'paragraph', spans: [{ text: 'Late closed page' }] },
            ],
            selection: { start: 0, end: 0 },
            marks: [],
            kind: 'paragraph',
            undo: true,
            redo: false,
            indents: { outdent: false, indent: false },
          }),
        },
      });
    });
    await first.unmount();

    const reopened = createDrafts(storage.native, registration);
    await reopened.load();
    const [saved] = draftsOf(reopened.getSnapshot());
    ok(saved, 'Expected the saved Draft');
    expect(saved.body).toStrictEqual([
      { kind: 'paragraph', spans: [{ text: 'Hello from Tiptap, again' }] },
    ]);
    await render(<App drafts={reopened} />);
    await press(/^Draft\./u);
    expect(
      screen.getByTestId('message-webview').props
        .injectedJavaScriptBeforeContentLoaded,
    ).toContain('"spans":[{"text":"Hello from Tiptap, again"}]');
    // An unchanged Draft closes without asking.
    await press('Close');
    expect(screen.queryByTestId('message-webview')).toBeNull();
    expect(draftsOf(reopened.getSnapshot())).toHaveLength(1);
  });

  it('removes the recovery record and closes without asking once Save Drafts stores the version a refused Save kept open (#3409)', async () => {
    expect.hasAssertions();
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    const drafts = createDrafts(storage.native, registration);
    await render(<App drafts={drafts} />);
    await press('New Message');
    const { typed } = simulatedPage();
    jest.useFakeTimers({
      doNotFake: ['nextTick', 'setImmediate', 'queueMicrotask'],
    });
    try {
      await typed('Unsaved plan');
      await act(async () => {
        await jest.advanceTimersByTimeAsync(2500);
      });
    } finally {
      jest.clearAllTimers();
      jest.useRealTimers();
    }
    await waitFor(() => {
      expect(storage.recoveryRecords().size).toBe(1);
    });
    await press('Close');
    storage.setLocked(true);
    await answer('Save');
    expect(screen.getByText(saveBlocked)).toBeOnTheScreen();
    // Save Drafts in the Inbox stores the version while the editor stays open.
    storage.setLocked(false);
    await act(async () => {
      await drafts.save();
    });
    await waitFor(() => {
      expect(storage.recoveryRecords().size).toBe(0);
    });
    // Storage holds the version shown, so Close asks nothing.
    await press('Close');
    expect(screen.queryByTestId('message-webview')).toBeNull();
    expect(draftsOf(drafts.getSnapshot())[0]?.body).toStrictEqual([
      { kind: 'paragraph', spans: [{ text: 'Unsaved plan' }] },
    ]);
  });

  it('saves unsaved page edits on Expand and hands the Draft to its own window', async () => {
    expect.hasAssertions();
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    const drafts = createDrafts(storage.native, registration);
    const expanded: string[] = [];
    await render(
      <App
        drafts={drafts}
        onExpand={(id) => {
          expanded.push(id);
        }}
      />,
    );
    await press('New Message');
    const { typed } = simulatedPage();
    await typed('Moved by Expand');
    const [original] = draftsOf(drafts.getSnapshot());
    ok(original);
    await act(async () => {
      await drafts.update({ ...original, subject: 'Other editor' }, original);
    });
    // Storage that refuses the save keeps the Draft here to try again.
    storage.setLocked(true);
    await press('Expand');
    expect(screen.getByText(saveBlocked)).toBeOnTheScreen();
    expect(expanded).toStrictEqual([]);
    storage.setLocked(false);
    await press('Expand');
    await waitFor(() => {
      expect(screen.queryByTestId('message-webview')).toBeNull();
    });
    const savedDrafts = draftsOf(drafts.getSnapshot());
    const saved = savedDrafts.find(({ id }) => id === expanded[0]);
    ok(saved, 'Expected the saved conflict copy');
    expect(savedDrafts).toHaveLength(2);
    expect(saved.id).not.toBe(original.id);
    expect(savedDrafts.find(({ id }) => id === original.id)?.subject).toBe(
      'Other editor',
    );
    expect(expanded).toStrictEqual([saved.id]);
    expect(saved.body).toStrictEqual([
      { kind: 'paragraph', spans: [{ text: 'Moved by Expand' }] },
    ]);
  });

  it('does not open a window when its editor unmounts during the Expand save', async () => {
    expect.hasAssertions();
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    const drafts = createDrafts(storage.native, registration);
    const expanded = jest.fn<undefined, [string]>();
    const app = await render(
      <App
        drafts={drafts}
        onExpand={expanded}
      />,
    );
    await press('New Message');
    await simulatedPage().typed('Saved after teardown');
    storage.hold();
    try {
      await press('Expand');
      expect(screen.getByLabelText('Subject')).toHaveProp('editable', false);
      await app.unmount();
    } finally {
      storage.release();
    }
    await act(async () => {
      await drafts.save();
    });
    expect(expanded).not.toHaveBeenCalled();
    const reopened = createDrafts(storage.native, registration);
    await reopened.load();
    expect(draftsOf(reopened.getSnapshot())[0]?.body).toStrictEqual([
      { kind: 'paragraph', spans: [{ text: 'Saved after teardown' }] },
    ]);
  });

  it('includes queued page edits before Save and locks editing until storage finishes', async () => {
    expect.hasAssertions();
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    const drafts = createDrafts(storage.native, registration);
    await render(<App drafts={drafts} />);
    await press('New Message');
    const page = simulatedPage();
    await page.typed('Before Close');
    storage.hold();
    await press('Close');
    await answer('Save', false);
    // WebKit may still have a text update queued when the native Save control is pressed.
    await page.typed('Last queued edit');
    await page.report({ frozen: true });
    expect(screen.getByLabelText('Subject')).toHaveProp('editable', false);
    // A file dropped while saving is not attached or imported.
    const sent = lastSent();
    storage.addFile('file:///brief.txt', 'brief');
    await drop('Subject', [
      { uri: 'file:///brief.txt', name: 'brief.txt', type: 'text/plain' },
    ]);
    expect(lastSent()).toStrictEqual(sent);
    expect(storage.assets()).toHaveLength(0);
    await act(async () => {
      storage.release();
    });
    await waitFor(() => {
      expect(screen.queryByTestId('message-webview')).toBeNull();
    });
    const reopened = createDrafts(storage.native, registration);
    await reopened.load();
    expect(draftsOf(reopened.getSnapshot())[0]?.body).toStrictEqual([
      { kind: 'paragraph', spans: [{ text: 'Last queued edit' }] },
    ]);
  });

  it('asks to save a queued edit instead of discarding an apparently empty Draft', async () => {
    expect.hasAssertions();
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    const drafts = createDrafts(storage.native, registration);
    await render(<App drafts={drafts} />);
    await press('New Message');
    const page = simulatedPage();
    await page.report({});
    await press('Close', false);
    await page.typed('Queued before Close');
    await page.report({ frozen: true });
    expect(sheetShown()).toBeDefined();
    await answer('Don’t Save');
    expect(draftsOf(drafts.getSnapshot())).toStrictEqual([]);
  });

  it.each([
    ['save', ['Edited after import']],
    ['delete', []],
  ] as const)(
    'keeps the saved baseline current when an import finishes before %s',
    async (action, subjects) => {
      expect.hasAssertions();
      const { drafts, id } = await settledImport(action);
      expect(screen.queryByTestId('message-webview')).toBeNull();
      const saved = draftsOf(drafts.getSnapshot());
      expect(saved.map(({ subject }) => subject)).toStrictEqual(subjects);
      expect(
        saved.map(({ id: current, conflict }) => [current, conflict]),
      ).toStrictEqual(subjects.map(() => [id, undefined]));
    },
  );

  it('removes an empty Draft on Close and deletes an edited one', async () => {
    expect.hasAssertions();
    injectedScripts.length = 0;
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    const drafts = createDrafts(storage.native, registration);
    await render(<App drafts={drafts} />);
    await press('New Message');
    await screen.findByTestId('message-webview');
    expect(draftsOf(drafts.getSnapshot())).toHaveLength(1);
    await press('Close');
    expect(sheetShown()).toBeUndefined();
    expect(draftsOf(drafts.getSnapshot())).toStrictEqual([]);

    await press('New Message');
    await simulatedPage().typed('Never mind');
    await press('Close');
    await answer('Don’t Save');
    expect(screen.queryByTestId('message-webview')).toBeNull();
    expect(draftsOf(drafts.getSnapshot())).toStrictEqual([]);
  });

  it('retires a reviewed rewrite and unfinished prompt on a Profile change without losing the page’s unsaved body', async () => {
    expect.hasAssertions();
    const mock = createMockMailSession('open-read-relaunch');
    const drafts = createDrafts(
      createSyntheticDrafts(() => 'synthetic-product-account').native,
      registration,
    );
    const view = (profile: string) => (
      <MailAssistanceProfileContext value={profile}>
        <AssistanceContext value={mock.assistance}>
          <App drafts={drafts} />
        </AssistanceContext>
      </MailAssistanceProfileContext>
    );
    const app = await render(view('work'));
    await press('New Message');
    const page = simulatedPage();
    await page.report({});
    await page.typed('Keep this unsaved body');
    await press('Writing tools');
    await chooseMenuItem('Rewrite');
    await screen.findByText(syntheticRewrite);
    await press('Writing tools');
    await chooseMenuItem('Generate a Draft…');
    await fireEvent.changeText(
      screen.getByLabelText('What to write'),
      'thank Maya',
    );
    await app.rerender(view('personal'));
    expect(screen.queryByText(syntheticRewrite)).toBeNull();
    expect(screen.queryByLabelText('What to write')).toBeNull();
    await press('Writing tools');
    await chooseMenuItem('Generate a Draft…');
    expect(screen.getByLabelText('What to write')).toHaveProp('value', '');
    await press('Close Generate a Draft');
    expect(screen.getByTestId('message-webview')).toBeOnTheScreen();
    await press('Close', false);
    await page.report({ frozen: true });
    await answer('Save');
    expect(draftsOf(drafts.getSnapshot())[0]?.body).toStrictEqual([
      { kind: 'paragraph', spans: [{ text: 'Keep this unsaved body' }] },
    ]);
  });

  it('stops a running Writing tools request on Escape in the page body, but not when the body loses focus', async () => {
    expect.hasAssertions();
    injectedScripts.length = 0;
    const asked: string[] = [];
    const cancelled: string[] = [];
    const native: NativeAssistance = {
      availability: () => Promise.resolve('available'),
      summarize: () => Promise.reject(new Error('unused')),
      // Records the request and never settles, so it keeps running.
      rewrite: (request) =>
        // oxlint-disable-next-line promise/avoid-new -- The request runs until the test cancels it.
        new Promise<unknown>(() => {
          asked.push(request);
        }),
      suggestReply: () => Promise.reject(new Error('unused')),
      cancel: (request) => {
        cancelled.push(request);
        return Promise.resolve(null);
      },
    };
    await render(
      <AssistanceContext value={native}>
        <App
          drafts={createDrafts(
            createSyntheticDrafts(() => 'synthetic-product-account').native,
            registration,
          )}
        />
      </AssistanceContext>,
    );
    await press('New Message');
    const page = simulatedPage();
    await page.report({});
    await page.typed('Keep this body');
    const key = async (data: Readonly<{ key: string; left?: true }>) => {
      await act(async () => {
        await fireEvent(screen.getByTestId('message-webview'), 'message', {
          nativeEvent: { data: JSON.stringify({ type: 'key', ...data }) },
        });
      });
    };
    const card = () => screen.queryByText('Rewriting on this Mac…');
    const handsEscape = commandScript({ type: 'menu', open: 'escape' });
    expect(injectedScripts).not.toContain(handsEscape);
    await press('Writing tools');
    await chooseMenuItem('Rewrite');
    await screen.findByText('Rewriting on this Mac…');
    expect(asked).toHaveLength(1);
    // While it runs, the page hands Escape alone to the host.
    expect(lastCommand()).toBe(handsEscape);

    // The body losing focus stops nothing.
    await key({ key: 'Escape', left: true });
    expect(card()).toBeOnTheScreen();
    expect(cancelled).toStrictEqual([]);

    // Escape in the body stops it as Cancel does, leaving the body as it was.
    await key({ key: 'Escape' });
    await waitFor(() => {
      expect(card()).toBeNull();
    });
    expect(cancelled).toStrictEqual(asked);
    expect(lastCommand()).toBe(commandScript({ type: 'menu', open: false }));
    expect(
      injectedScripts.filter((script) => script.includes('"replace"')),
    ).toStrictEqual([]);
  });

  it('says when a page edit drops a rewrite and rewrites the current text again (#3898)', async () => {
    expect.hasAssertions();
    const mock = createMockMailSession('open-read-relaunch');
    const drafts = createDrafts(
      createSyntheticDrafts(() => 'synthetic-product-account').native,
      registration,
    );
    // The model's input for each Writing tools request.
    const asked = jest.fn((_request: string, _input: string) =>
      mock.assistance.rewrite(),
    );
    await render(
      <AssistanceContext value={{ ...mock.assistance, rewrite: asked }}>
        <TranslationContext value={mock.translation}>
          <App drafts={drafts} />
        </TranslationContext>
      </AssistanceContext>,
    );
    await press('New Message');
    const { report, typed } = simulatedPage();
    await report({});
    await typed('lets meet friday');
    const dropped =
      'Your Draft changed while this rewrite was being made, so it wasn’t used. Your text is as you left it.';
    const writingTool = async (title: string) => {
      await press('Writing tools');
      await chooseMenuItem(title);
    };
    // A report that leaves the body as it was, as adding an attachment does, closes the review
    // without the card.
    await writingTool('Proofread');
    await screen.findByText(syntheticRewrite);
    await typed('lets meet friday');
    expect(screen.queryByText(syntheticRewrite)).toBeNull();
    expect(screen.queryByText(dropped)).toBeNull();
    // An edit in the page while the result waits to be used drops it, and the review says so.
    await writingTool('Proofread');
    await screen.findByText(syntheticRewrite);
    await typed('lets meet saturday');
    expect(screen.queryByText(syntheticRewrite)).toBeNull();
    expect(screen.getByText(dropped)).toBeOnTheScreen();
    expect(screen.getByLabelText('Proofread · On device')).toBeOnTheScreen();
    // Further edits keep the card; Rewrite Again runs the same tool on the page's current text
    // and selection.
    await typed('lets meet sunday');
    await report({ selection: { start: 10, end: 16 } });
    await press('Rewrite your current text again');
    expect(screen.queryByText(dropped)).toBeNull();
    expect(asked).toHaveBeenLastCalledWith(
      expect.any(String),
      rewriteInput('sunday', 'proofread')?.text,
    );
    await screen.findByText(syntheticRewrite);
    await typed('lets meet monday');
    expect(screen.getByText(dropped)).toBeOnTheScreen();
    // With no text left to rewrite, or the selection in a table, Rewrite Again is unavailable,
    // as in the menu.
    await typed(' ');
    expect(
      screen.getByLabelText('Rewrite your current text again'),
    ).toBeDisabled();
    await typed('lets meet monday');
    await report({ table: true });
    expect(
      screen.getByLabelText('Rewrite your current text again'),
    ).toBeDisabled();
    await report({});
    await press('Close this notice');
    expect(screen.queryByText(dropped)).toBeNull();
    // A rewrite already closed, and a translation, close without the card.
    await writingTool('Rewrite');
    await screen.findByText(syntheticRewrite);
    await press('Keep your text and close this suggestion');
    await typed('lets meet tuesday');
    await report({ selection: { start: 0, end: 4 } });
    await press('Writing tools');
    await chooseSubmenuItem('Translate To', 'German');
    await screen.findByText(syntheticTranslation);
    await typed('lets meet wednesday');
    expect(screen.queryByText(syntheticTranslation)).toBeNull();
    expect(screen.queryByText(dropped)).toBeNull();
  });

  it('cancels a rewrite still being made when the page edits the body and says so (#3898)', async () => {
    expect.hasAssertions();
    const mock = createMockMailSession('open-read-relaunch');
    const drafts = createDrafts(
      createSyntheticDrafts(() => 'synthetic-product-account').native,
      registration,
    );
    // The model holds its answer until the test gives it.
    let release: (answer: unknown) => void = () => undefined;
    // oxlint-disable-next-line promise/avoid-new -- Hold the model's answer until the test gives it.
    const held = new Promise<unknown>((resolve) => {
      release = resolve;
    });
    const asked = jest.fn((_request: string, _input: string) => held);
    const cancel = jest.fn((_request: string) => Promise.resolve(null));
    await render(
      <AssistanceContext value={{ ...mock.assistance, rewrite: asked, cancel }}>
        <App drafts={drafts} />
      </AssistanceContext>,
    );
    await press('New Message');
    const { report, typed } = simulatedPage();
    await report({});
    await typed('lets meet friday');
    await press('Writing tools');
    await chooseMenuItem('Rewrite');
    await typed('lets meet saturday');
    expect(
      screen.getByText(
        'Your Draft changed while this rewrite was being made, so it wasn’t used. Your text is as you left it.',
      ),
    ).toBeOnTheScreen();
    expect(cancel).toHaveBeenCalledWith(asked.mock.lastCall?.[0]);
    // Its late answer is never offered, and the edited body is kept.
    await act(async () => {
      release(syntheticRewrite);
      await held;
    });
    expect(screen.queryByText(syntheticRewrite)).toBeNull();
    await press('Close', false);
    await report({ frozen: true });
    await answer('Save');
    expect(draftsOf(drafts.getSnapshot())[0]?.body).toStrictEqual([
      { kind: 'paragraph', spans: [{ text: 'lets meet saturday' }] },
    ]);
  });

  it('formats through page commands and applies reviewed writing tools as one page edit', async () => {
    expect.hasAssertions();
    injectedScripts.length = 0;
    const mock = createMockMailSession('open-read-relaunch');
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    const drafts = createDrafts(storage.native, registration);
    await render(
      <AssistanceContext value={mock.assistance}>
        <TranslationContext value={mock.translation}>
          <App drafts={drafts} />
        </TranslationContext>
      </AssistanceContext>,
    );
    await press('New Message');
    const { report, typed, revision } = simulatedPage();
    const sent = (command: Command) => commandScript(command);
    // No control can send a command before the page reports that it is ready.
    expect(screen.queryByRole('toolbar', { name: 'Formatting' })).toBeNull();
    await report({});
    // Formatting and history controls each send one command; the page reports what is active.
    await press('Bold');
    expect(lastCommand()).toBe(sent({ type: 'mark', mark: 'bold' }));
    await press('Numbered List');
    await press('Numbered List');
    expect(injectedScripts.slice(-2)).toStrictEqual([
      sent({ type: 'block', kind: 'numbered' }),
      sent({ type: 'block', kind: 'numbered' }),
    ]);
    expect(screen.getByRole('button', { name: 'Undo' })).toBeDisabled();
    const body: SemanticDocument = [
      { kind: 'heading1', spans: [{ text: 'Plan' }] },
      {
        kind: 'numbered',
        spans: [{ text: 'lets ', marks: ['bold'] }, { text: 'meet friday' }],
      },
    ];
    for (const name of ['Outdent', 'Indent']) {
      expect(screen.getByRole('button', { name })).toBeDisabled();
    }
    await report({
      document: body,
      marks: ['bold'],
      kind: 'numbered',
      indents: { outdent: false, indent: true },
    });
    // The page says which of them the selected list items allow.
    expect(screen.getByRole('button', { name: 'Outdent' })).toBeDisabled();
    await press('Indent');
    expect(lastCommand()).toBe(sent({ type: 'indent', direction: 'indent' }));
    expect(screen.getByRole('button', { name: 'Bold' })).toBeSelected();
    expect(
      screen.getByRole('button', { name: 'Numbered List' }),
    ).toBeSelected();
    await press('Undo');
    await press('Undo');
    expect(injectedScripts.slice(-2)).toStrictEqual([
      sent({ type: 'undo' }),
      sent({ type: 'undo' }),
    ]);

    // Rewrite without a selection captures the whole body; the result replaces it in the page,
    // for the body revision it was captured from.
    await press('Writing tools');
    expect(menuItems()).toStrictEqual(
      expect.arrayContaining([
        expect.objectContaining({
          title: 'Rewrite',
          accessibilityLabel: 'Rewrite the message body',
        }),
      ]),
    );
    await chooseMenuItem('Rewrite');
    await screen.findByText(syntheticRewrite);
    // The synthetic rewrite drops the original's "friday", so applying it is the explicit choice.
    expect(
      screen.getByLabelText('Date. Original: friday. Rewrite: —. Removed'),
    ).toBeOnTheScreen();
    await press(
      'Replace your text with this rewrite, including its changed details',
    );
    expect(lastCommand()).toBe(
      sent({
        type: 'replace',
        revision: revision(),
        document: [{ kind: 'heading1', spans: [{ text: syntheticRewrite }] }],
        selection: { start: 32, end: 32 },
      }),
    );
    expect(screen.queryByLabelText('Rewrite of your text')).toBeNull();
    // A queued page update can clear the selection before a native submenu choice arrives.
    await report({ selection: { start: 9, end: 13 } });
    await press('Writing tools');
    await report({ selection: { start: 9, end: 9 } });
    await chooseSubmenuItem('Translate To', 'German');
    expect(
      screen.queryByLabelText('Translation of the selected text'),
    ).toBeNull();
    // An edit retires a pending capture: its result is never offered.
    await report({ selection: { start: 9, end: 13 } });
    await press('Writing tools');
    expect(menuItems()).toStrictEqual(
      expect.arrayContaining([
        expect.objectContaining({
          title: 'Rewrite',
          accessibilityLabel: 'Rewrite the selected text',
        }),
        expect.objectContaining({
          title: 'Translate To',
          accessibilityLabel: 'Translate the selected text',
        }),
      ]),
    );
    await chooseSubmenuItem('Translate To', 'German');
    await screen.findByText(syntheticTranslation);
    await typed('Plan B');
    expect(screen.queryByText(syntheticTranslation)).toBeNull();

    // A selected translation replaces exactly the selected text in the reported body.
    const latest: SemanticDocument = [
      { kind: 'quote', spans: [{ text: 'Hola amigos' }] },
    ];
    await report({ document: latest, selection: { start: 5, end: 11 } });
    await press('Writing tools');
    await chooseSubmenuItem('Translate To', 'German');
    await screen.findByText(syntheticTranslation);
    await press('Replace the selected text with this translation');
    const replaced = `Hola ${syntheticTranslation}`;
    expect(lastCommand()).toBe(
      sent({
        type: 'replace',
        revision: revision(),
        document: [{ kind: 'quote', spans: [{ text: replaced }] }],
        selection: { start: replaced.length, end: replaced.length },
      }),
    );
    // Generate inserts after the selection only on Insert, through the same page edit boundary.
    await report({
      document: [{ kind: 'quote', spans: [{ text: replaced }] }],
      selection: { start: 5, end: replaced.length },
    });
    const beforeGenerate = injectedScripts.length;
    await press('Writing tools');
    await chooseMenuItem('Generate a Draft…');
    await fireEvent.changeText(
      screen.getByLabelText('What to write'),
      'thank Maya',
    );
    await press('Generate a draft from this description');
    await screen.findByText(syntheticRewrite);
    // Only the Escape handover while it ran reaches the page before Insert.
    expect(injectedScripts.slice(beforeGenerate)).toStrictEqual([
      sent({ type: 'menu', open: 'escape' }),
      sent({ type: 'menu', open: false }),
    ]);
    await press('Insert this draft at the cursor');
    const inserted = `${replaced}${syntheticRewrite}`;
    expect(lastCommand()).toBe(
      sent({
        type: 'replace',
        revision: revision(),
        document: [{ kind: 'quote', spans: [{ text: inserted }] }],
        selection: { start: inserted.length, end: inserted.length },
      }),
    );
    // The page's next update carries the insertion, which Save Draft stores like any edit.
    await report({
      document: [{ kind: 'quote', spans: [{ text: inserted }] }],
    });
    await press('Close');
    await answer('Save');
    expect(draftsOf(drafts.getSnapshot())[0]?.body).toStrictEqual([
      { kind: 'quote', spans: [{ text: inserted }] },
    ]);
  });

  it('adds, edits and removes a link through the Link Editor as one page edit each', async () => {
    expect.hasAssertions();
    injectedScripts.length = 0;
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    const drafts = createDrafts(storage.native, registration);
    await render(<App drafts={drafts} />);
    await press('New Message');
    const { report, revision } = simulatedPage();
    const lease = 'https://docs.example.invalid/lease';
    const body = (...spans: SemanticDocument[number]['spans']) =>
      [{ kind: 'paragraph', spans }] as const;
    await report({
      document: body(
        { text: 'Read ' },
        { text: 'the lease', marks: ['bold'], link: lease },
        { text: ' today' },
      ),
      selection: { start: 2, end: 2 },
    });
    // Away from a link there is nothing to edit.
    expect(screen.getByRole('button', { name: 'Edit Link' })).toBeDisabled();
    await report({ selection: { start: 8, end: 8 } });
    await press('Edit Link');
    const text = screen.getByLabelText('Text');
    const destination = screen.getByLabelText('Link');
    expect(text).toHaveProp('value', 'the lease');
    expect(destination).toHaveProp('value', lease);
    // Only a destination a person may open can be applied.
    await fireEvent.changeText(destination, 'ftp://docs.example.invalid');
    expect(screen.getByRole('button', { name: 'Apply' })).toBeDisabled();
    await fireEvent.changeText(destination, `${lease}-v3`);
    await fireEvent.changeText(text, 'revised lease');
    const before = injectedScripts.length;
    await fireEvent(destination, 'submitEditing');
    expect(injectedScripts.slice(before)).toStrictEqual([
      commandScript({
        type: 'replace',
        revision: revision(),
        document: body(
          { text: 'Read ' },
          { text: 'revised lease', marks: ['bold'], link: `${lease}-v3` },
          { text: ' today' },
        ),
        selection: { start: 18, end: 18 },
      }),
    ]);

    // Remove Link keeps the text without its link.
    await press('Edit Link');
    await press('Remove Link');
    expect(lastCommand()).toBe(
      commandScript({
        type: 'replace',
        revision: revision(),
        document: body(
          { text: 'Read ' },
          { text: 'the lease', marks: ['bold'] },
          { text: ' today' },
        ),
        selection: { start: 14, end: 14 },
      }),
    );

    // A link the page has moved since the editor opened stays as it is.
    await press('Edit Link');
    await fireEvent.changeText(screen.getByLabelText('Text'), 'revised lease');
    await report({
      document: body(
        { text: 'New Read ' },
        { text: 'the lease', marks: ['bold'], link: lease },
        { text: ' today' },
      ),
      selection: { start: 12, end: 12 },
    });
    const moved = injectedScripts.length;
    await fireEvent(screen.getByLabelText('Link'), 'submitEditing');
    expect(injectedScripts).toHaveLength(moved);

    // Selected unlinked text opens Add Link, with nothing to remove.
    await report({ selection: { start: 19, end: 24 } });
    await press('Add Link');
    expect(screen.getByLabelText('Text')).toHaveProp('value', 'today');
    expect(screen.getByLabelText('Link')).toHaveProp('value', '');
    expect(screen.queryByRole('button', { name: 'Remove Link' })).toBeNull();
    // A selection the page has changed since the editor opened stays unlinked.
    await fireEvent.changeText(screen.getByLabelText('Link'), lease);
    await report({ selection: { start: 19, end: 22 } });
    const changed = injectedScripts.length;
    await press('Apply');
    expect(injectedScripts).toHaveLength(changed);
    await report({ selection: { start: 19, end: 24 } });
    await press('Add Link');
    await fireEvent.changeText(screen.getByLabelText('Link'), lease);
    await press('Apply');
    const linked = body(
      { text: 'New Read ' },
      { text: 'the lease', marks: ['bold'], link: lease },
      { text: ' ' },
      { text: 'today', link: lease },
    );
    expect(lastCommand()).toBe(
      commandScript({
        type: 'replace',
        revision: revision(),
        document: linked,
        selection: { start: 24, end: 24 },
      }),
    );
    // The page's next update carries the link, which Save Draft stores for reopening.
    await report({ document: linked });
    await press('Close');
    await answer('Save');
    const reopened = createDrafts(storage.native, registration);
    await reopened.load();
    expect(draftsOf(reopened.getSnapshot())[0]?.body).toStrictEqual(linked);
  });

  it.each(['onContentProcessDidTerminate'])(
    'retires captures and queued page input when the page reports %s',
    async (event) => {
      expect.hasAssertions();
      injectedScripts.length = 0;
      const mock = createMockMailSession('open-read-relaunch');
      const storage = createSyntheticDrafts(() => 'synthetic-product-account');
      const drafts = createDrafts(storage.native, registration);
      await render(
        <AssistanceContext value={mock.assistance}>
          <App drafts={drafts} />
        </AssistanceContext>,
      );
      await press('New Message');
      const { typed } = simulatedPage();
      await typed('Keep this body');
      await press('Writing tools');
      await chooseMenuItem('Rewrite');
      await screen.findByText(syntheticRewrite);
      const apply = screen.getByRole('button', {
        name: 'Replace your text with this rewrite',
      });
      const page = screen.getByTestId('message-webview');
      const scripts = injectedScripts.length;
      // Failure and already-queued callbacks can arrive before React removes the page/panel.
      await act(async () => {
        page.props[event]();
        await fireEvent.press(apply);
        page.props.onMessage({
          nativeEvent: {
            data: JSON.stringify({
              type: 'update',
              revision: 2,
              document: [
                { kind: 'paragraph', spans: [{ text: 'Late stopped page' }] },
              ],
              selection: { start: 0, end: 0 },
              marks: [],
              kind: 'paragraph',
              undo: true,
              redo: false,
              indents: { outdent: false, indent: false },
            }),
          },
        });
      });
      expect(screen.queryByText(syntheticRewrite)).toBeNull();
      expect(screen.queryByTestId('message-webview')).toBeNull();
      expect(injectedScripts).toHaveLength(scripts);
      // The body the page last reported can still be saved.
      await press('Close');
      await answer('Save');
      expect(draftsOf(drafts.getSnapshot())[0]?.body).toStrictEqual([
        { kind: 'paragraph', spans: [{ text: 'Keep this body' }] },
      ]);
    },
  );

  it('opens the Slash Command Menu from the page’s report and sets a block as one page edit', async () => {
    expect.hasAssertions();
    injectedScripts.length = 0;
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    await render(<App drafts={createDrafts(storage.native, registration)} />);
    await press('New Message');
    const { report, revision } = simulatedPage();
    const sent = (command: Command) => commandScript(command);
    await report({});
    const paragraph = (text: string) => ({
      kind: 'paragraph' as const,
      spans: [{ text }].filter((span) => span.text !== ''),
    });
    const lines = (text: string): SemanticDocument => {
      const [first = '', ...rest] = text.split('\n');
      return [paragraph(first), ...rest.map(paragraph)];
    };
    const caret = { top: 30, bottom: 52, left: 16 };
    // The page reports each typed character with the caret after it, and the /'s line.
    const typeEach = async (before: string, typed: string) => {
      for (let end = 1; end <= typed.length; end += 1) {
        const text = before + typed.slice(0, end);
        await report({
          document: lines(text),
          selection: { start: text.length, end: text.length },
          caret,
        });
      }
    };
    const page = () => screen.getByTestId('message-webview');
    const key = async (name: string) => {
      await act(async () => {
        await fireEvent(page(), 'message', {
          nativeEvent: { data: JSON.stringify({ type: 'key', key: name }) },
        });
      });
    };
    const menu = () => screen.queryByLabelText('Slash commands');
    const rows = (options: Readonly<{ selected?: boolean }> = {}) => {
      const shown = menu();
      ok(shown !== null, 'Expected the Slash Command Menu');
      return within(shown)
        .queryAllByRole('button', options)
        .map(({ props }) => props.accessibilityLabel);
    };

    // A / first in a block opens the Basic Blocks, as in the current composer, 7pt right of the /
    // and 3pt under its line, and the page hands the menu its keys.
    await fireEvent(screen.getByTestId(/^composer-body/u), 'layout', {
      nativeEvent: { layout: { x: 0, y: 40, width: 500, height: 400 } },
    });
    const scroll = scrollOf(page());
    ok(scroll !== null, 'Expected the composer’s scrolling area');
    await fireEvent(scroll, 'layout', {
      nativeEvent: { layout: { x: 0, y: 0, width: 500, height: 600 } },
    });
    await typeEach('', 'Hi\n/');
    expect(rows()).toStrictEqual([
      'Text',
      'Heading 1, #',
      'Heading 2, ##',
      'Heading 3, ###',
      'Bulleted List, -',
      'Numbered List, 1.',
      'Quote, >',
      'Code Block, ```',
      'Attach File…',
      'Insert Image…',
    ]);
    expect(menu()).toHaveStyle({ left: 23, top: 95, height: 345 });
    expect(lastCommand()).toBe(sent({ type: 'menu', open: true }));
    // Over the line when only there is room there.
    await fireEvent(scroll, 'layout', {
      nativeEvent: { layout: { x: 0, y: 0, width: 500, height: 150 } },
    });
    expect(menu()).toHaveStyle({ top: 40 + 30 - 62 - 3, height: 62 });

    // Typing filters it; Down Arrow moves the highlight and Return chooses it, removing the query
    // and setting the block as one replacement of the reported revision.
    await typeEach('Hi\n/', 'he');
    expect(rows()).toStrictEqual([
      'Heading 1, #',
      'Heading 2, ##',
      'Heading 3, ###',
    ]);
    await key('ArrowDown');
    expect(rows({ selected: true })).toStrictEqual(['Heading 2, ##']);
    await key('Enter');
    expect(injectedScripts.slice(-2)).toStrictEqual([
      sent({
        type: 'replace',
        revision: revision(),
        document: [paragraph('Hi'), { kind: 'heading2', spans: [] }],
        selection: { start: 3, end: 3 },
      }),
      sent({ type: 'menu', open: false }),
    ]);
    expect(menu()).toBeNull();

    // Escape closes it, keeping the text, and typing on does not reopen it; so do an empty result,
    // moving the caret and deleting the /.
    await typeEach('', 'Hi\n/');
    await key('Escape');
    expect(menu()).toBeNull();
    await typeEach('Hi\n/', 'he');
    expect(menu()).toBeNull();
    await typeEach('', 'Hi\n/x');
    expect(menu()).toBeNull();
    await typeEach('', 'Hi\n/he');
    expect(menu()).not.toBeNull();
    await report({ selection: { start: 5, end: 5 }, caret });
    expect(menu()).toBeNull();
    await typeEach('', 'Hi\n/');
    await report({ document: lines('Hi\n'), selection: { start: 3, end: 3 } });
    expect(menu()).toBeNull();

    // A click chooses a block too; the Undo that restores the / does not reopen the menu.
    await typeEach('', 'Hi\n/');
    await press('Quote, >');
    expect(injectedScripts.at(-2)).toBe(
      sent({
        type: 'replace',
        revision: revision(),
        document: [paragraph('Hi'), { kind: 'quote', spans: [] }],
        selection: { start: 3, end: 3 },
      }),
    );
    await report({
      document: [paragraph('Hi'), { kind: 'quote', spans: [] }],
      selection: { start: 3, end: 3 },
      replaced: revision(),
    });
    await report({
      document: lines('Hi\n/'),
      selection: { start: 4, end: 4 },
      caret,
      restored: true,
    });
    expect(menu()).toBeNull();

    // Reports and keys can arrive before the host renders: leaving the body, which the page
    // reports as Escape, right after a / closes the menu, and Down Arrow right after filtering moves
    // through the filtered blocks.
    const edit = (at: number, text: string) => ({
      type: 'update',
      revision: revision() + at,
      document: lines(text),
      selection: { start: text.length, end: text.length },
      caret,
      kind: 'paragraph',
      marks: [],
      undo: true,
      redo: false,
      indents: { outdent: false, indent: false },
    });
    const batched = async (...messages: readonly object[]) => {
      const { onMessage } = page().props;
      await act(async () => {
        messages.forEach((message) => {
          onMessage({ nativeEvent: { data: JSON.stringify(message) } });
        });
      });
    };
    await batched(edit(1, 'Hi\n'));
    await batched(edit(2, 'Hi\n/'), { type: 'key', key: 'Escape', left: true });
    expect(menu()).toBeNull();
    await batched(edit(3, 'Hi\n'));
    await batched(edit(4, 'Hi\n/'));
    expect(menu()).not.toBeNull();
    await batched(edit(5, 'Hi\n/h'), edit(6, 'Hi\n/he'), {
      type: 'key',
      key: 'ArrowDown',
    });
    expect(rows({ selected: true })).toStrictEqual(['Heading 2, ##']);
  });

  it('opens Recipient Suggestions for @ from the page’s report and adds the chosen person with one page edit', async () => {
    expect.hasAssertions();
    injectedScripts.length = 0;
    const gmail = createSyntheticGmail();
    gmail.deliver({ from: 'Ana Kovač <ana@example.invalid>' });
    gmail.deliver({ from: 'Anders Berg <anders@example.invalid>' });
    appleContacts.granted = true;
    appleContacts.addresses = [
      { sender: 'Ana Kovač', address: 'ana@example.invalid', given: 'Ana' },
    ];
    const { requests } = appleContacts;
    const announce = jest.mocked(AccessibilityInfo.announceForAccessibility);
    try {
      const storage = createSyntheticDrafts(() => 'synthetic-product-account');
      await render(
        <App
          drafts={createDrafts(storage.native, registration)}
          gmail={gmail}
        />,
      );
      await press('New Message');
      const { report, revision } = simulatedPage();
      const sent = (command: Command) => commandScript(command);
      await report({});
      const paragraph = (text: string) => ({
        kind: 'paragraph' as const,
        spans: [{ text }].filter((span) => span.text !== ''),
      });
      const caret = { top: 30, bottom: 52, left: 16 };
      // The page reports each typed character with the caret after it, and the @'s line.
      const typeEach = async (before: string, typed: string) => {
        for (let end = 1; end <= typed.length; end += 1) {
          const text = before + typed.slice(0, end);
          await report({
            document: [paragraph(text)],
            selection: { start: text.length, end: text.length },
            caret,
          });
        }
      };
      const key = async (name: string) => {
        await act(async () => {
          await fireEvent(screen.getByTestId('message-webview'), 'message', {
            nativeEvent: { data: JSON.stringify({ type: 'key', key: name }) },
          });
        });
      };
      const clear = async () => {
        await report({
          document: [paragraph('')],
          selection: { start: 0, end: 0 },
        });
      };
      const menu = () => screen.queryByLabelText('Recipient suggestions');
      const to = () =>
        screen.queryByRole('button', {
          name: 'To: Ana Kovač <ana@example.invalid>',
        });
      await fireEvent(screen.getByTestId(/^composer-body/u), 'layout', {
        nativeEvent: { layout: { x: 0, y: 40, width: 500, height: 400 } },
      });

      // A bare @ lists recent correspondents under it, as in the current composer, without asking
      // for Contacts access, and the page hands the suggestions its keys.
      await typeEach('', '@');
      await expect(
        screen.findByRole('button', {
          name: 'Anders Berg, anders@example.invalid',
        }),
      ).resolves.toBeOnTheScreen();
      expect(menu()).toHaveStyle({ left: 16 - 8, top: 40 + 52 + 8 });
      expect(lastCommand()).toBe(sent({ type: 'menu', open: true }));
      expect(appleContacts.requests).toBe(requests);

      // No Matches takes Escape alone, so Return and Tab still edit; Escape closes them, keeping
      // the text, and typing on does not reopen them.
      await typeEach('@', 'anz');
      expect(screen.getByText('No Matches')).toBeOnTheScreen();
      expect(lastCommand()).toBe(sent({ type: 'menu', open: 'escape' }));
      await key('Escape');
      expect(menu()).toBeNull();
      expect(lastCommand()).toBe(sent({ type: 'menu', open: false }));
      await typeEach('@anz', 'a');
      expect(menu()).toBeNull();

      // An @ inside a word opens nothing, and moving the caret closes them.
      await clear();
      await typeEach('', 'Hi@');
      expect(menu()).toBeNull();
      await clear();
      await typeEach('', '@');
      await expect(
        screen.findByLabelText('Recipient suggestions'),
      ).resolves.toBeOnTheScreen();
      await report({ selection: { start: 0, end: 0 } });
      expect(menu()).toBeNull();

      // Down then Return chooses: the query becomes the greeting, an empty paragraph and the caret,
      // as one replacement of the reported revision, and the person joins To once the page reports
      // that edit.
      await clear();
      await typeEach('', '@an');
      await key('ArrowDown');
      expect(
        screen.getByRole('button', { name: 'Ana Kovač, ana@example.invalid' }),
      ).toHaveProp(
        'accessibilityState',
        expect.objectContaining({ selected: true }),
      );
      const typed: SemanticDocument = [paragraph('@an')];
      const greeted: SemanticDocument = [
        paragraph('Hi Ana,'),
        paragraph(''),
        paragraph(''),
      ];
      const ana = revision();
      await key('Enter');
      expect(injectedScripts.slice(-2)).toStrictEqual([
        sent({
          type: 'replace',
          revision: revision(),
          document: greeted,
          selection: { start: 9, end: 9 },
        }),
        sent({ type: 'menu', open: false }),
      ]);
      expect(menu()).toBeNull();
      expect(to()).toBeNull();
      await report({
        document: greeted,
        selection: { start: 9, end: 9 },
        replaced: ana,
      });
      expect(to()).toBeOnTheScreen();
      expect(announce).toHaveBeenLastCalledWith('Ana Kovač added to To');

      // The page's Undo of that replacement restores the query and removes the person; its Redo
      // adds them again.
      await report({
        document: typed,
        selection: { start: 3, end: 3 },
        caret,
        restored: true,
        replacements: [],
      });
      expect(to()).toBeNull();
      expect(menu()).toBeNull();
      await report({
        document: greeted,
        selection: { start: 9, end: 9 },
        restored: true,
        replacements: [ana],
      });
      expect(to()).toBeOnTheScreen();

      // A second choice from the same typed body, by Down, Up and Tab: its Undo removes only
      // that person.
      const anders = () =>
        screen.queryByRole('button', {
          name: 'To: Anders Berg <anders@example.invalid>',
        });
      await clear();
      await typeEach('', '@an');
      await key('ArrowDown');
      await key('ArrowUp');
      const chosen = revision();
      await key('Tab');
      const greetedAnders: SemanticDocument = [
        paragraph('Hi Anders,'),
        paragraph(''),
        paragraph(''),
      ];
      await report({
        document: greetedAnders,
        selection: { start: 12, end: 12 },
        replaced: chosen,
      });
      expect(anders()).toBeOnTheScreen();
      await report({
        document: typed,
        selection: { start: 3, end: 3 },
        restored: true,
        replacements: [ana],
      });
      expect(anders()).toBeNull();
      expect(to()).toBeOnTheScreen();
      // An Undo of another edit back to the same query removes nobody.
      await report({
        document: typed,
        selection: { start: 3, end: 3 },
        restored: true,
        replacements: [ana],
      });
      expect(to()).toBeOnTheScreen();

      // A choice the page refused as stale changes nothing.
      await typeEach('', 'Hi Ana, @');
      await press('Anders Berg, anders@example.invalid');
      expect(injectedScripts.at(-2)).toContain('"type":"replace"');
      await typeEach('Hi Ana, @', 'x');
      expect(anders()).toBeNull();

      // A link whose text is @ is the editor's own replacement, not typing, so it opens nothing.
      await report({
        document: [paragraph('Read today')],
        selection: { start: 5, end: 10 },
      });
      await press('Add Link');
      await fireEvent.changeText(screen.getByLabelText('Text'), '@');
      await fireEvent.changeText(
        screen.getByLabelText('Link'),
        'https://docs.example.invalid',
      );
      const linked = revision();
      await press('Apply');
      expect(lastCommand()).toContain(`"revision":${linked}`);
      await report({
        document: [
          {
            kind: 'paragraph',
            spans: [
              { text: 'Read ' },
              { text: '@', link: 'https://docs.example.invalid' },
            ],
          },
        ],
        selection: { start: 6, end: 6 },
        caret,
        replaced: linked,
      });
      expect(menu()).toBeNull();
    } finally {
      appleContacts.granted = false;
      appleContacts.addresses = [];
    }
  });

  it('reviews Thank and Reply, then applies its line as one page edit whose Undo puts the recipients back (#3948)', async () => {
    expect.hasAssertions();
    injectedScripts.length = 0;
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    const drafts = createDrafts(storage.native, registration);
    await drafts.load();
    await drafts.create({
      id: alex,
      address: 'alex@example.invalid',
    });
    const [created] = draftsOf(drafts.getSnapshot());
    ok(created, 'Expected a Draft');
    const introducer = {
      name: 'Ondřej Beneš',
      address: 'ondrej@example.invalid',
    };
    const introduced = {
      name: 'Lena Fischer',
      address: 'lena@example.invalid',
    };
    const paragraph = (text: string) => ({
      kind: 'paragraph' as const,
      spans: [{ text }],
    });
    const reply: SemanticDocument = [paragraph('Sounds good')];
    await drafts.update(
      {
        ...created,
        to: [{ address: 'bob@example.invalid' }, introducer],
        cc: [introduced],
        body: reply,
      },
      created,
    );
    // Thank and Reply's Reply All, as the reader's More opens it.
    offerReview(created.id, { introducer, introduced });
    await render(<App drafts={drafts} />);
    await press(/^Draft\./u);
    const { report, revision } = simulatedPage();
    await report({ selection: { start: 0, end: 0 } });
    const thanks = 'Thanks, Ondřej (moving you to Bcc).';
    const ondrej = 'To: Ondřej Beneš <ondrej@example.invalid>';
    const lena = 'Cc: Lena Fischer <lena@example.invalid>';
    const moved = [
      'To: Lena Fischer <lena@example.invalid>',
      'Bcc: Ondřej Beneš <ondrej@example.invalid>',
    ];
    const recipients = () =>
      [ondrej, lena, ...moved].filter(
        (name) => screen.queryByRole('button', { name }) !== null,
      );

    // The M3 review: nothing changes until Apply Changes.
    expect(screen.getByText('Review these changes')).toBeOnTheScreen();
    expect(
      screen.getByLabelText('Ondřej Beneš, from To to Bcc'),
    ).toBeOnTheScreen();
    expect(screen.getByText(`Adds “${thanks}”`)).toBeOnTheScreen();
    expect(recipients()).toStrictEqual([ondrej, lena]);

    // A page that refused the line, after an edit the host had not seen yet, shows the review again.
    await press('Apply Changes');
    expect(screen.queryByText('Review these changes')).toBeNull();
    await report({ document: reply, selection: { start: 0, end: 0 } });
    expect(screen.getByText('Review these changes')).toBeOnTheScreen();
    expect(recipients()).toStrictEqual([ondrej, lena]);

    // Apply Changes sends the line as one replacement of the reported revision; the recipients
    // move once the page reports that edit, with the Recipients changed toast.
    const thanked: SemanticDocument = [paragraph(thanks), ...reply];
    const applied = revision();
    await press('Apply Changes');
    expect(screen.queryByText('Review these changes')).toBeNull();
    expect(injectedScripts.slice(-2)).toStrictEqual([
      commandScript({
        type: 'replace',
        revision: applied,
        document: thanked,
        selection: { start: thanks.length + 1, end: thanks.length + 1 },
      }),
      commandScript({ type: 'focus' }),
    ]);
    expect(recipients()).toStrictEqual([ondrej, lena]);
    await report({
      document: thanked,
      selection: { start: thanks.length + 1, end: thanks.length + 1 },
      replaced: applied,
    });
    expect(recipients()).toStrictEqual(moved);
    expect(screen.getByText('Recipients changed')).toBeOnTheScreen();
    const acknowledged = revision();

    // The toast's Undo asks the page to undo; the page's Undo puts the recipients back, and its
    // Redo moves them again.
    const [, toastUndo] = screen.getAllByRole('button', { name: 'Undo' });
    await act(async () => {
      await fireEvent.press(toastUndo!);
    });
    expect(lastCommand()).toBe(
      commandScript({ type: 'undo', revision: acknowledged }),
    );
    await report({ document: reply, restored: true, replacements: [] });
    expect(recipients()).toStrictEqual([ondrej, lena]);
    await report({
      document: thanked,
      restored: true,
      replacements: [applied],
    });
    expect(recipients()).toStrictEqual(moved);

    // A recipient added by hand since stays through a later Undo, which still moves both people back.
    await act(async () => {
      await fireEvent.changeText(
        screen.getByLabelText('To'),
        'sam@example.invalid, ',
      );
    });
    await report({ document: reply, restored: true, replacements: [] });
    expect(recipients()).toStrictEqual([ondrej, lena]);
    // Each person goes back to their place among the others.
    expect(
      screen
        .getAllByRole('button', { name: /^To: /u })
        .map((button) => button.props.accessibilityLabel),
    ).toStrictEqual([
      'To: bob@example.invalid',
      ondrej,
      'To: sam@example.invalid',
    ]);

    // Once the person removes and adds back someone Thank and Reply moved, its Undo leaves them be.
    await report({
      document: thanked,
      restored: true,
      replacements: [applied],
    });
    expect(recipients()).toStrictEqual(moved);
    // Removing them leaves Bcc shown, as an edit there does.
    await press(moved[1]!);
    await act(async () => {
      await fireEvent.changeText(
        screen.getByLabelText('Bcc'),
        'Ondřej Beneš <ondrej@example.invalid>, ',
      );
    });
    await report({ document: reply, restored: true, replacements: [] });
    expect(recipients()).toStrictEqual([lena, moved[1]]);
  });

  it('puts the introduced person first in To, as the current composer does, and back with Undo (#3948)', async () => {
    expect.hasAssertions();
    injectedScripts.length = 0;
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    const drafts = createDrafts(storage.native, registration);
    await drafts.load();
    await drafts.create({ id: alex, address: 'alex@example.invalid' });
    const [created] = draftsOf(drafts.getSnapshot());
    ok(created, 'Expected a Draft');
    const introducer = {
      name: 'Ondřej Beneš',
      address: 'ondrej@example.invalid',
    };
    const introduced = {
      name: 'Lena Fischer',
      address: 'lena@example.invalid',
    };
    const reply: SemanticDocument = [
      { kind: 'paragraph', spans: [{ text: 'Sounds good' }] },
    ];
    await drafts.update(
      {
        ...created,
        to: [introducer, { address: 'bob@example.invalid' }, introduced],
        body: reply,
      },
      created,
    );
    offerReview(created.id, { introducer, introduced });
    await render(<App drafts={drafts} />);
    await press(/^Draft\./u);
    const { report, revision } = simulatedPage();
    // A caret in a table, whose offsets leave its cells out, goes to the end of the line.
    await report({ selection: { start: 4, end: 4 }, table: true });
    const thanks = 'Thanks, Ondřej (moving you to Bcc).';
    const thanked: SemanticDocument = [
      { kind: 'paragraph', spans: [{ text: thanks }] },
      ...reply,
    ];
    const applied = revision();
    await press('Apply Changes');
    expect(injectedScripts.at(-2)).toBe(
      commandScript({
        type: 'replace',
        revision: applied,
        document: thanked,
        selection: { start: thanks.length, end: thanks.length },
      }),
    );
    const order = () =>
      screen
        .getAllByRole('button', { name: /^(?:To|Bcc): /u })
        .map((button) => button.props.accessibilityLabel);
    await report({ document: thanked, replaced: applied });
    const moved = order();
    await report({ document: reply, restored: true, replacements: [] });
    expect({ moved, undone: order() }).toStrictEqual({
      moved: [
        'To: Lena Fischer <lena@example.invalid>',
        'To: bob@example.invalid',
        'Bcc: Ondřej Beneš <ondrej@example.invalid>',
      ],
      undone: [
        'To: Ondřej Beneš <ondrej@example.invalid>',
        'To: bob@example.invalid',
        'To: Lena Fischer <lena@example.invalid>',
      ],
    });
  });

  it('runs an Insert command or writing tool from the Slash Command Menu once the page removed its query', async () => {
    expect.hasAssertions();
    injectedScripts.length = 0;
    const mock = createMockMailSession('open-read-relaunch');
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    await render(
      <AssistanceContext value={mock.assistance}>
        <TranslationContext value={mock.translation}>
          <App drafts={createDrafts(storage.native, registration)} />
        </TranslationContext>
      </AssistanceContext>,
    );
    await press('New Message');
    const { report, revision } = simulatedPage();
    await report({});
    const paragraph = (text: string) => ({
      kind: 'paragraph' as const,
      spans: [{ text }].filter((span) => span.text !== ''),
    });
    const lines = (text: string): SemanticDocument => {
      const [first = '', ...rest] = text.split('\n');
      return [paragraph(first), ...rest.map(paragraph)];
    };
    const show = async (text: string) => {
      await report({
        document: lines(text),
        selection: { start: text.length, end: text.length },
        caret: { top: 30, bottom: 52, left: 16 },
      });
    };
    // Types `typed` after `Hi` on a new line, and chooses the row it leaves first with Return.
    const chooseTyped = async (typed: string) => {
      for (let end = 0; end <= typed.length; end += 1) {
        await show(`Hi\n${typed.slice(0, end)}`);
      }
      await act(async () => {
        await fireEvent(screen.getByTestId('message-webview'), 'message', {
          nativeEvent: { data: JSON.stringify({ type: 'key', key: 'Enter' }) },
        });
      });
      expect(injectedScripts).toContain(
        commandScript({
          type: 'replace',
          revision: revision(),
          document: lines('Hi\n'),
          selection: { start: 3, end: 3 },
        }),
      );
    };
    const removed = async () => {
      await report({
        document: lines('Hi\n'),
        selection: { start: 3, end: 3 },
        replaced: revision(),
      });
    };

    // A writing tool runs on the body without the query.
    await chooseTyped('/sho');
    expect(screen.queryByText('Rewrite · Shorter · On device')).toBeNull();
    await removed();
    await screen.findByText('Rewrite · Shorter · On device');
    await press('Keep your text and close this suggestion');

    // A replacement the page refused as stale runs none.
    await chooseTyped('/sho');
    await show('Hi\n/shor');
    expect(screen.queryByText('Rewrite · Shorter · On device')).toBeNull();

    // Generate a Draft… opens the format bar's prompt.
    await chooseTyped('/gen');
    expect(screen.queryByLabelText('What to write')).toBeNull();
    await removed();
    await screen.findByLabelText('What to write');
    await press('Close Generate a Draft');

    // Translate to… opens the languages, and one translates the whole body.
    await chooseTyped('/tra');
    expect(() => menuItems()).toThrow('Expected an open menu');
    await removed();
    await waitFor(() => menuItems());
    await chooseMenuItem('German');
    await screen.findByText(syntheticTranslation);
    await press('Replace your text with this translation');
    const translated = `${syntheticTranslation}\n`;
    expect(lastCommand()).toBe(
      commandScript({
        type: 'replace',
        revision: revision(),
        document: lines(translated),
        selection: { start: translated.length, end: translated.length },
      }),
    );

    // Insert Image… opens the same panel, and the image goes inline where the / was.
    storage.addFile('file:///chart.png', 'chart');
    storage.pickNext('photos', [
      { uri: 'file:///chart.png', name: 'chart.png', type: 'image/png' },
    ]);
    await chooseTyped('/ins');
    await removed();
    await waitFor(() => {
      expect(lastAdded().images.map(({ name }) => name)).toStrictEqual([
        'chart.png',
      ]);
    });
    // The page places it where the / was, in the body without the query.
    const adds = () =>
      injectedScripts.filter((script) => script.includes('"type":"add"'));
    expect(adds().at(-1)).toContain(
      `"at":{"revision":${revision()},"offset":3}`,
    );

    // Text typed while the panel opened leaves the image out.
    const pick = jest.spyOn(storage.native, 'pickDraftFiles');
    let release: (files: readonly unknown[]) => void = () => undefined;
    // oxlint-disable-next-line promise/avoid-new -- The test controls native picker completion.
    const held = new Promise<readonly unknown[]>((resolve) => {
      release = resolve;
    });
    pick.mockReturnValueOnce(held);
    await chooseTyped('/ins');
    await removed();
    const added = adds();
    const discard = jest.spyOn(storage.native, 'discardPickedDraftFiles');
    await show('Hi\nMaya');
    await act(async () => {
      release([
        { uri: 'file:///chart.png', name: 'chart.png', type: 'image/png' },
      ]);
      await held;
    });
    await waitFor(() => {
      expect(discard).toHaveBeenCalledWith(['file:///chart.png']);
    });
    expect(adds()).toStrictEqual(added);

    // Attach File… attaches.
    storage.addFile('file:///plan.pdf', 'plan');
    storage.pickNext('files', [
      { uri: 'file:///plan.pdf', name: 'plan.pdf', type: 'application/pdf' },
    ]);
    await chooseTyped('/att');
    await removed();
    await waitFor(() => {
      expect(lastAdded().attachments.map(({ name }) => name)).toStrictEqual([
        'plan.pdf',
      ]);
    });

    // A removal the page reports once Close started runs none.
    pick.mockClear();
    await chooseTyped('/att');
    await press('Close', false);
    await removed();
    expect(pick).not.toHaveBeenCalled();
    await report({ frozen: true });
    await answer('Don’t Save');
  });

  it('suggests a reply in a reply Draft and replaces the whole authored body', async () => {
    expect.hasAssertions();
    injectedScripts.length = 0;
    const mock = createMockMailSession('open-read-relaunch');
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    const drafts = createDrafts(storage.native, registration);
    await render(
      <AssistanceContext value={mock.assistance}>
        <App drafts={drafts} />
      </AssistanceContext>,
    );
    await press('New Message');
    await simulatedPage().report({});
    await press('Writing tools');
    expect(
      screen.queryByRole('button', {
        name: 'Suggest a reply to the quoted message',
      }),
    ).toBeNull();
    const [draft] = draftsOf(drafts.getSnapshot());
    ok(draft, 'Expected a Draft');
    const reply: Draft = {
      ...draft,
      to: [{ name: 'Rowan Hale', address: 'rowan@example.invalid' }],
      cc: [{ name: 'Oliver Park', address: 'oliver@example.invalid' }],
      bcc: [{ address: 'hidden@example.invalid' }],
      subject: 'Re: Garden plans',
      body: [{ kind: 'paragraph', spans: [{ text: 'Thanks' }] }],
      quoted: [{ kind: 'paragraph', spans: [{ text: 'Can we meet?' }] }],
      response: {
        kind: 'reply',
        message: 'synthetic-message',
        thread: { connection: draft.connection, id: 'synthetic-thread' },
        references: [],
      },
    };
    await act(async () => {
      await drafts.update(reply, draft);
    });
    await press('Close');
    // The reopened page starts again at its first body revision.
    await press(/^Draft\./u);
    await simulatedPage().report({});
    // The quoted text starts collapsed, shows on request and is never part of the page's body.
    expect(screen.queryByText('Can we meet?')).toBeNull();
    await press('Show Quoted Text');
    expect(screen.getByText('Can we meet?')).toBeOnTheScreen();
    await press('Hide Quoted Text');
    expect(screen.queryByText('Can we meet?')).toBeNull();
    await press('Writing tools');
    await chooseMenuItem('Suggest Reply');
    await screen.findByText(syntheticReply);
    await press('Replace your reply with this suggestion');
    expect(lastCommand()).toBe(
      commandScript({
        type: 'replace',
        revision: 0,
        document: [{ kind: 'paragraph', spans: [{ text: syntheticReply }] }],
        selection: { start: syntheticReply.length, end: syntheticReply.length },
      }),
    );
    // The page's authored-body update must retain all excluded content through durable reopen.
    await simulatedPage().report({
      document: [{ kind: 'paragraph', spans: [{ text: syntheticReply }] }],
    });
    await press('Close');
    await answer('Save');
    const reopened = createDrafts(storage.native, registration);
    await reopened.load();
    const [saved] = draftsOf(reopened.getSnapshot());
    ok(saved, 'Expected the saved reply');
    expect(saved).toStrictEqual({
      ...reply,
      body: [{ kind: 'paragraph', spans: [{ text: syntheticReply }] }],
      updatedAt: saved.updatedAt,
    });
  });

  it('adds, converts and removes Inline Images and Attachments through native imports', async () => {
    expect.hasAssertions();
    injectedScripts.length = 0;
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    const drafts = createDrafts(storage.native, registration);
    const first = await render(<App drafts={drafts} />);
    await press('New Message');
    const { report } = simulatedPage();
    await report({});
    const pick = press;
    // The photo goes inline at the page's selection; native code imports it meanwhile.
    storage.holdImports();
    storage.addFile('file:///chart.png', 'chart');
    storage.pickNext('photos', [
      { uri: 'file:///chart.png', name: 'chart.png', type: 'image/png' },
    ]);
    await pick('Insert Image…');
    const [chart] = lastAdded().images;
    ok(chart, 'Expected the inline photo');
    const body = (...spans: SemanticDocument[number]['spans']) =>
      [{ kind: 'paragraph', spans }] as const;
    await report({
      document: body({ text: 'Hi ' }, { text: '￼', image: chart }),
      attachments: [],
    });
    await screen.findByLabelText('chart.png, Importing…');
    // Named above the body while it imports, next to why the Draft cannot send yet (#3909).
    const importing =
      '“chart.png” is still importing. Wait for it, or remove it, to send.';
    expect(screen.getByLabelText(importing)).toBeOnTheScreen();
    // Typing while the import completes keeps the edit, and the page's older copy of the asset
    // cannot undo its completion.
    await report({
      document: body(
        { text: 'Hi ' },
        { text: '￼', image: chart },
        { text: ' there' },
      ),
      attachments: [],
    });
    await act(async () => {
      storage.releaseImports();
    });
    expect(screen.queryByLabelText(importing)).toBeNull();
    await report({
      document: body(
        { text: 'Hi ' },
        { text: '￼', image: chart },
        { text: ' there!' },
      ),
      attachments: [],
    });
    // The page receives only the native thumbnail of verified bytes.
    await waitFor(() => {
      expect(lastSent()).toStrictEqual({
        type: 'previews',
        previews: { [chart.id]: 'data:image/png;base64,Y2hhcnQ=' },
      });
    });
    // A file from the Files picker is attached; converting and removing are page edits.
    storage.addFile('file:///plan.pdf', 'plan');
    storage.pickNext('files', [
      { uri: 'file:///plan.pdf', name: 'plan.pdf', type: 'application/pdf' },
    ]);
    await pick('Attach Files…');
    const attached = lastAdded();
    const [plan] = attached.attachments;
    ok(plan, 'Expected the attached file');
    // Secondary-clicking the image offers Attach Instead, and VoiceOver offers it as an action.
    const chip = screen.getByLabelText(/^chart\.png, /u);
    // Its sizes are page edits too.
    await choose(chip, 'Large · 1024 px');
    const resized = lastCommand();
    await choose(chip, 'Attach Instead');
    const converted = lastSent();
    await act(async () => {
      await fireEvent(chip, 'accessibilityAction', {
        nativeEvent: {
          actionName: 'Attach chart.png instead of showing it inline',
        },
      });
    });
    expect(lastSent()).toStrictEqual(converted);
    // A paste carrying images is read from the pasteboard by native code, and a pasted image
    // without a name of its own is named as in the current composer.
    storage.addFile('file:///image.png', 'pasted');
    storage.pickNext('paste', [
      { uri: 'file:///image.png', name: '', type: 'image/png' },
    ]);
    await act(async () => {
      await fireEvent(screen.getByTestId('message-webview'), 'message', {
        nativeEvent: { data: '{"type":"paste"}' },
      });
    });
    const pasted = lastAdded();
    // Files dropped on the page are read from the drag pasteboard and attached, images too, as on
    // the current composer.
    storage.addFile('file:///scan.png', 'scan');
    storage.pickNext('drop', [
      { uri: 'file:///scan.png', name: 'scan.png', type: 'image/png' },
    ]);
    await act(async () => {
      await fireEvent(screen.getByTestId('message-webview'), 'message', {
        nativeEvent: { data: '{"type":"drop"}' },
      });
    });
    const dropped = lastAdded();
    // Files dropped elsewhere on the composer, such as on Subject, are attached too, as on the
    // current composer.
    storage.addFile('file:///photo.png', 'photo');
    await drop('Subject', [
      { uri: 'file:///photo.png', name: 'photo.png', type: 'image/png' },
    ]);
    const droppedOutside = lastAdded();
    // The page can name only assets the host gave it.
    const forged = {
      id: 'forged000001',
      name: 'forged.png',
      type: 'image/png',
      state: 'complete',
      size: 1,
      digest: 'f'.repeat(64),
    } as const;
    await report({
      document: body({ text: 'Hi ' }, { text: '￼', image: forged }),
      attachments: [plan, chart, forged],
    });
    await press('Remove plan.pdf');
    const removed = lastSent();
    await press('Close');
    await answer('Save');
    expect({
      attached: attached.images,
      converted,
      resized,
      pasted: pasted.images.map(({ name }) => name),
      dropped: {
        images: dropped.images,
        attachments: dropped.attachments.map(({ name }) => name),
      },
      droppedOutside: {
        images: droppedOutside.images,
        attachments: droppedOutside.attachments.map(({ name }) => name),
      },
      removed,
      stored: draftsOf(drafts.getSnapshot())[0],
    }).toMatchObject({
      attached: [],
      converted: { type: 'convert', id: chart.id },
      resized: commandScript({ type: 'resize', id: chart.id, width: 1024 }),
      pasted: ['Pasted image'],
      dropped: { images: [], attachments: ['scan.png'] },
      droppedOutside: { images: [], attachments: ['photo.png'] },
      removed: { type: 'remove', id: plan.id },
      stored: {
        body: body({ text: 'Hi ' }),
        attachments: [
          { name: 'plan.pdf', state: 'complete' },
          { id: chart.id, state: 'complete' },
        ],
      },
    });
    await first.unmount();
    // Reopening gives the page the stored body and Attachments, with the same asset identities.
    const reopened = createDrafts(storage.native, registration);
    await reopened.load();
    await render(<App drafts={reopened} />);
    await press(/^Draft\./u);
    const injected = String(
      screen.getByTestId('message-webview').props
        .injectedJavaScriptBeforeContentLoaded,
    );
    expect(injected).toContain(`"id":"${chart.id}"`);
  });

  it('cancels imports, shows damaged bytes and completes an import after Save', async () => {
    expect.hasAssertions();
    injectedScripts.length = 0;
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    const drafts = createDrafts(storage.native, registration);
    const first = await render(<App drafts={drafts} />);
    await press('New Message');
    const { report } = simulatedPage();
    await report({});
    const insert = async (name: string) => {
      storage.addFile(`file:///${name}`, name);
      storage.pickNext('photos', [
        { uri: `file:///${name}`, name, type: 'image/png' },
      ]);
      await press('Insert Image…');
      const [image] = lastAdded().images;
      ok(image, 'Expected the photo');
      return image;
    };
    storage.holdImports();
    const cancelled = await insert('cancelled.png');
    await report({
      document: [
        {
          kind: 'paragraph',
          spans: [{ text: '￼', image: cancelled }],
        },
      ],
      attachments: [],
    });
    await press('Cancel adding cancelled.png');
    await screen.findByLabelText('cancelled.png, Not added: cancelled');
    const late = await insert('late.png');
    await report({
      document: [
        {
          kind: 'paragraph',
          spans: [
            { text: '￼', image: cancelled },
            { text: '￼', image: late },
          ],
        },
      ],
      attachments: [],
    });
    // Save Draft waits only for the save; the import completes into the stored Draft.
    await press('Close');
    await answer('Save');
    await act(async () => {
      storage.releaseImports();
    });
    await waitFor(() => {
      const [stored] = draftsOf(drafts.getSnapshot());
      ok(stored, 'Expected the stored Draft');
      expect(
        imagesOf(textOf(stored.body)).map(({ state }) => state),
      ).toStrictEqual(['cancelled', 'complete']);
    });
    await first.unmount();
    // Bytes that no longer verify are listed as damaged, and the page gets no thumbnail.
    storage.damage(late.id);
    injectedScripts.length = 0;
    const reopened = createDrafts(storage.native, registration);
    await reopened.load();
    await render(<App drafts={reopened} />);
    await press(/^Draft\./u);
    await simulatedPage().report({});
    await screen.findByLabelText('late.png, 8 bytes · Damaged on this device');
    expect(
      injectedScripts.filter((script) => script.includes('"previews"')),
    ).toStrictEqual([]);
  });

  it('sends the page a thumbnail once a locked image can be read again', async () => {
    expect.hasAssertions();
    injectedScripts.length = 0;
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    const drafts = createDrafts(storage.native, registration);
    await render(<App drafts={drafts} />);
    await press('New Message');
    const { report } = simulatedPage();
    await report({});
    storage.addFile('file:///chart.png', 'chart');
    storage.pickNext('photos', [
      { uri: 'file:///chart.png', name: 'chart.png', type: 'image/png' },
    ]);
    await press('Insert Image…');
    const [chart] = lastAdded().images;
    ok(chart, 'Expected the inline photo');
    await report({
      document: [
        { kind: 'paragraph', spans: [{ text: '\uFFFC', image: chart }] },
      ],
      attachments: [],
    });
    await press('Close');
    await answer('Save');
    // Reopened while private storage is locked, the image cannot be checked yet.
    storage.setLocked(true);
    injectedScripts.length = 0;
    await press(/^Draft\./u);
    await simulatedPage().report({});
    const retry = await screen.findByRole('button', {
      name: 'Try Again to check chart.png',
    });
    expect(
      injectedScripts.filter((script) => script.includes('"previews"')),
    ).toStrictEqual([]);
    // The row's Try again reads it again, and the page shows the same thumbnail.
    storage.setLocked(false);
    await act(async () => {
      await fireEvent.press(retry);
    });
    await waitFor(() => {
      expect(lastSent()).toStrictEqual({
        type: 'previews',
        previews: { [chart.id]: 'data:image/png;base64,Y2hhcnQ=' },
      });
    });
    await choose(screen.getByText('chart.png'), 'Attach Instead');
    const nextPage = simulatedPage();
    await nextPage.report({
      document: [{ kind: 'paragraph', spans: [] }],
      attachments: [chart],
    });
    storage.setLocked(true);
    await choose(screen.getByText('chart.png'), 'Show Inline');
    await nextPage.report({
      document: [
        { kind: 'paragraph', spans: [{ text: '\uFFFC', image: chart }] },
      ],
      attachments: [],
    });
    await screen.findByLabelText(
      'chart.png, 5 bytes · Not checked while private storage is locked',
    );
    expect(lastSent()).toStrictEqual({
      type: 'previews',
      previews: { [chart.id]: null },
    });
    storage.setLocked(false);
    await press('Try Again to check chart.png');
    await waitFor(() => {
      expect(lastSent()).toStrictEqual({
        type: 'previews',
        previews: { [chart.id]: 'data:image/png;base64,Y2hhcnQ=' },
      });
    });
  });

  it('keeps an import that a queued Cancel reaches after Save starts', async () => {
    expect.hasAssertions();
    injectedScripts.length = 0;
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    const drafts = createDrafts(storage.native, registration);
    await render(<App drafts={drafts} />);
    await press('New Message');
    const { report } = simulatedPage();
    await report({});
    storage.holdImports();
    storage.addFile('file:///chart.png', 'chart');
    storage.pickNext('photos', [
      { uri: 'file:///chart.png', name: 'chart.png', type: 'image/png' },
    ]);
    await press('Insert Image…');
    const [chart] = lastAdded().images;
    ok(chart, 'Expected the inline photo');
    await report({
      document: [
        { kind: 'paragraph', spans: [{ text: '\uFFFC', image: chart }] },
      ],
      attachments: [],
    });
    const cancel = await screen.findByRole('button', {
      name: 'Cancel adding chart.png',
    });
    await press('Close');
    // A Cancel queued before React disables the row arrives after Save has started.
    const queued: (event: object) => void = cancel.props.onClick;
    await act(async () => {
      chooseSheetButton('Save');
    });
    await act(async () => {
      queued({ nativeEvent: {} });
    });
    await report({ frozen: true });
    await act(async () => {
      storage.releaseImports();
    });
    await waitFor(() => {
      const [stored] = draftsOf(drafts.getSnapshot());
      ok(stored, 'Expected the stored Draft');
      expect(
        imagesOf(textOf(stored.body)).map(({ state }) => state),
      ).toStrictEqual(['complete']);
    });
  });
  it('shows Checking… on each file Send checks and keeps a damaged one to remove (#3913)', async () => {
    expect.hasAssertions();
    const announce = jest.mocked(AccessibilityInfo.announceForAccessibility);
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    const drafts = createDrafts(storage.native, registration);
    await drafts.load();
    await drafts.create({ id: alex, address: 'alex@example.invalid' });
    const [created] = draftsOf(drafts.getSnapshot());
    ok(created, 'Expected the created Draft');
    const files = ['plan.pdf', 'scan.pdf'].map((name) => {
      storage.addFile(`file:///${name}`, name.slice(0, 4));
      return drafts.prepare({ name, type: 'application/pdf' });
    });
    await drafts.update(
      {
        ...created,
        to: [{ address: 'sam@example.invalid' }],
        attachments: files,
      },
      created,
    );
    for (const file of files) {
      await drafts.importAsset(file, {
        kind: 'file',
        uri: `file:///${file.name}`,
      });
    }
    const mailboxes = createMailboxes(
      syntheticConnections({ [alex]: createSyntheticGmail({ messages: 1 }) }),
      registration,
    );
    await mailboxes.load();
    const outbox = createOutbox({
      drafts,
      mailboxes,
      registration: { ...registration, resume: () => Promise.resolve() },
      claims: storage.delivery,
    });
    try {
      await render(
        <App
          drafts={drafts}
          outbox={outbox}
        />,
      );
      await press(/^Draft\./u);
      await simulatedPage().report({});
      await screen.findByLabelText('plan.pdf, 4 bytes');
      await screen.findByLabelText('scan.pdf, 4 bytes');
      announce.mockClear();
      // Each file's check finishes only when the test lets it.
      const read = storage.native.readDraftAsset;
      const reads: Array<Readonly<{ id: string; finish: () => void }>> = [];
      jest
        .spyOn(storage.native, 'readDraftAsset')
        .mockImplementation(async (...args) => {
          // oxlint-disable-next-line promise/avoid-new -- Hold each check until the test finishes it.
          await new Promise((resolve) => {
            reads.push({ id: args[1].id, finish: () => resolve(undefined) });
          });
          return read(...args);
        });
      const finishRead = async () => {
        const next = reads.shift();
        ok(next, 'Expected a file being checked');
        await act(async () => {
          next.finish();
          await Promise.resolve();
        });
      };

      await press('Send');

      await expect(
        screen.findByLabelText('plan.pdf, Checking…'),
      ).resolves.toBeOnTheScreen();
      expect(screen.getByLabelText('scan.pdf, Checking…')).toBeOnTheScreen();
      for (const name of ['Remove plan.pdf', 'Remove scan.pdf']) {
        expect(screen.getByRole('button', { name })).toBeDisabled();
      }
      expect(announce).toHaveBeenCalledWith('Checking attachments');

      await finishRead();
      await expect(
        screen.findByLabelText('plan.pdf, 4 bytes'),
      ).resolves.toBeOnTheScreen();
      expect(screen.getByLabelText('scan.pdf, Checking…')).toBeOnTheScreen();

      const [scan] = reads;
      ok(scan, 'Expected scan.pdf being checked');
      storage.damage(scan.id);
      await finishRead();
      await expect(
        screen.findByLabelText('scan.pdf, 4 bytes · Damaged on this device'),
      ).resolves.toBeOnTheScreen();
      expect(screen.getByLabelText('plan.pdf, 4 bytes')).toBeOnTheScreen();
      for (const name of ['Remove plan.pdf', 'Remove scan.pdf']) {
        expect(screen.getByRole('button', { name })).toBeEnabled();
      }
      expect(
        announce.mock.calls.filter(
          ([words]) => words === 'Checking attachments',
        ),
      ).toHaveLength(1);
      expect(drafts.getOutbox()).toStrictEqual([]);
    } finally {
      outbox.dispose();
    }
  });

  it("starts a Draft with its From identity's signature after the page body and follows From changes", async () => {
    expect.hasAssertions();
    // As the app's host makes them, Drafts start with their From identity's signature.
    const drafts = createDrafts(
      createSyntheticDrafts(() => 'synthetic-product-account').native,
      signedAccount,
      undefined,
      { signed: true },
    );
    await render(
      <App
        drafts={drafts}
        account={signedAccount}
      />,
    );
    await press('New Message');
    const { typed, report } = simulatedPage();
    await report({});
    // S1: the signature follows the page body under a caption naming its identity, and the page
    // ends 14pt below its last line, flush with that line's block.
    const first = screen.getByLabelText('Signature for alex@example.invalid');
    expect(first).toHaveTextContent('Alex Morgan');
    expect(
      screen.getByTestId('message-webview').props
        .injectedJavaScriptBeforeContentLoaded,
    ).toContain(
      "--draft-inset-bottom: 14px; --draft-inset-x: 32px; --draft-font-size: 15px; --draft-line-height: calc(22 / 15); --draft-paragraph-gap: 0; --draft-text: light-dark(rgba(0, 0, 0, 0.85), rgba(255, 255, 255, 0.85))'; document.documentElement.toggleAttribute('data-draft-flush-end', true);",
    );
    // The page ends where it reports its last line does, so the signature follows that line.
    const webview = screen.getByTestId('message-webview');
    await act(async () => {
      await fireEvent(webview, 'message', {
        nativeEvent: { data: JSON.stringify({ type: 'height', height: 63 }) },
      });
    });
    expect(StyleSheet.flatten(webview.parent?.props.style)).toMatchObject({
      flexBasis: 63,
      minHeight: 63,
    });
    // S2: changing From swaps an unedited signature.
    await press('Send from alex@example.invalid');
    await chooseMenuItem('other@example.invalid');
    const signature = screen.getByLabelText(
      'Signature for other@example.invalid',
    );
    expect(signature).toHaveTextContent('Other Person');
    // Shift-Tab in the signature returns to the page body, as Up Arrow from its first row does
    // through the native Shift-Tab it stands in for, under the page signature's name.
    const backTab = {
      key: 'Tab',
      shiftKey: true,
      altKey: false,
      ctrlKey: false,
      metaKey: false,
    };
    expect(signature.props.keyDownEvents).toStrictEqual([backTab]);
    expect(
      screen.getByTestId(/^page-signature/u).props.accessibilityLabel,
    ).toBe('Signature for other@example.invalid');
    focusRequests.count = 0;
    await fireEvent(signature, 'keyDown', { nativeEvent: backTab });
    expect([focusRequests.count, lastCommand()]).toStrictEqual([
      1,
      commandScript({ type: 'focus' }),
    ]);
    // S3: an edited signature stays through a From change, which offers the identity's instead.
    await act(async () => {
      fireEvent.changeText(signature, 'Other');
    });
    expect(screen.getByLabelText('Edited signature')).toBeOnTheScreen();
    expect(screen.queryByText(signatureKept)).not.toBeOnTheScreen();
    await press('Send from other@example.invalid');
    await chooseMenuItem('alex@example.invalid');
    expect(screen.getByText(signatureKept)).toBeOnTheScreen();
    expect(screen.getByLabelText('Edited signature')).toHaveTextContent(
      'Other',
    );
    await press('Replace Signature');
    expect(screen.queryByText(signatureKept)).not.toBeOnTheScreen();
    expect(
      screen.getByLabelText('Signature for alex@example.invalid'),
    ).toHaveTextContent('Alex Morgan');
    // A page body edit keeps the signature, and Save stores both.
    await typed('Hello');
    await press('Close');
    await answer('Save');
    const [saved] = draftsOf(drafts.getSnapshot());
    expect(saved?.body).toStrictEqual([
      { kind: 'paragraph', spans: [{ text: 'Hello' }] },
    ]);
    expect(saved?.signature).toStrictEqual(typedBody('Alex Morgan'));
    expect(saved?.from).toBe('alex@example.invalid');
    // The saved Draft reopens with its signature; deleting all its text removes it, and the page
    // fills the body again.
    await press(/^Draft\./u);
    const reopened = screen.getByTestId('message-webview');
    await simulatedPage().report({});
    injectedScripts.length = 0;
    await act(async () => {
      fireEvent.changeText(
        screen.getByLabelText('Signature for alex@example.invalid'),
        '',
      );
    });
    expect(screen.queryByLabelText(/^Signature for/u)).not.toBeOnTheScreen();
    expect(injectedScripts).toContainEqual(
      expect.stringContaining(
        "toggleAttribute('data-draft-flush-end', false); true;",
      ),
    );
    expect(StyleSheet.flatten(reopened.parent?.props.style)).toMatchObject({
      flex: 1,
    });
  });

  it('queues an edited signature on Send', async () => {
    expect.hasAssertions();
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    const drafts = createDrafts(storage.native, signedAccount, undefined, {
      signed: true,
    });
    await drafts.load();
    await drafts.create({ id: alex, address: 'alex@example.invalid' });
    const [created] = draftsOf(drafts.getSnapshot());
    ok(created, 'Expected the created Draft');
    await drafts.update(
      { ...created, to: [{ address: 'sam@example.invalid' }] },
      created,
    );
    const mailboxes = createMailboxes(
      syntheticConnections({ [alex]: createSyntheticGmail({ messages: 1 }) }),
      signedAccount,
    );
    await mailboxes.load();
    const outbox = createOutbox({
      drafts,
      mailboxes,
      registration: { ...signedAccount, resume: () => Promise.resolve() },
      claims: storage.delivery,
    });
    try {
      await render(
        <App
          drafts={drafts}
          account={signedAccount}
          outbox={outbox}
        />,
      );
      await press(/^Draft\./u);
      await simulatedPage().report({});
      await act(async () => {
        fireEvent.changeText(
          screen.getByLabelText('Signature for alex@example.invalid'),
          'Alex Morgan, away',
        );
      });
      await press('Send');
      expect(
        drafts.getOutbox().map(({ draft }) => draft.signature),
      ).toStrictEqual([typedBody('Alex Morgan, away')]);
    } finally {
      outbox.dispose();
    }
  });
});
