import { ok } from 'node:assert/strict';

import type { Command } from '@private-email/draft-editor/messages';
import type { Draft } from '@private-email/mail-core/drafts';
import type { SemanticDocument } from '@private-email/mail-core/semantic-document';
import type { Component } from 'react';
import type { KeyboardEvent, TextInputProps } from 'react-native';

import { commandScript } from '@private-email/draft-editor/messages';
import { rewriteInput } from '@private-email/mail-core/assistance';
import { createDrafts, draftsOf } from '@private-email/mail-core/drafts';
import { createMailTemplates } from '@private-email/mail-core/mail-templates';
import { defaultProfile } from '@private-email/mail-core/registration';
import { typedBody } from '@private-email/mail-core/responses';
import { imagesOf, textOf } from '@private-email/mail-core/semantic-document';
import { createSyntheticDrafts } from '@private-email/mail-core/testing/drafts';
import { createSyntheticGmail } from '@private-email/mail-core/testing/gmail-mailbox';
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
import {
  AccessibilityInfo,
  Alert,
  DeviceEventEmitter,
  Dimensions,
  Keyboard,
  ScrollView,
  StyleSheet,
  TextInput,
} from 'react-native';

import { ComposerLayoutContext } from '../src/composer.tsx';
import { MailAssistanceProfileContext } from '../src/mail-assistance-lifetime.ts';
import { AssistanceContext } from '../src/message-summary.tsx';
import { TranslationContext } from '../src/translation.tsx';
import { appleContacts } from './contacts.ts';
import { App, alex, registration } from './evaluation-app.tsx';
import {
  commandReturn,
  lastAdded,
  lastCommand,
  chooseClose,
  lastFreeze,
  lastSent,
  press,
  simulatedPage,
} from './evaluation-page.ts';
import {
  answerAlert,
  choose as chooseFrom,
  queuedChoice,
} from './system-menu.tsx';
import {
  chooseTemplateItem,
  saveAsTemplate,
  templateGroups,
} from './templates-menu.tsx';
import { translateInto } from './translation-menu.tsx';
import { injectedScripts } from './webview.tsx';
import { chooseWritingTool, menuGroups } from './writing-tools.ts';

// oxlint-disable-next-line vitest/prefer-import-in-mock -- Jest requires a module name, not a dynamic import.
jest.mock('react-native-screens/experimental', () => ({
  SafeAreaView: jest.requireActual('react-native').View,
}));
// oxlint-disable-next-line vitest/prefer-import-in-mock -- The Inbox's keyboard avoidance reads the inset; the host has none here.
jest.mock('react-native-safe-area-context', () => ({
  useSafeAreaInsets: () => ({ top: 0, left: 0, right: 0, bottom: 0 }),
}));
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
  const sections: ReadonlyArray<{
    items: ReadonlyArray<{ id: string; title: string }>;
  }> = menu.props.sections;
  const item = sections
    .flatMap(({ items }) => items)
    .find((each) => each.title === title);
  ok(item, `Expected ${title}`);
  const select: (event: { nativeEvent: { id: string } }) => void =
    menu.props.onSelect;
  await act(async () => {
    select({ nativeEvent: { id: item.id } });
  });
};
// The native view taking a hardware keyboard's arrow keys around a rendered field.
const arrowKeysAround = (element: Parameters<typeof fireEvent>[0]) => {
  let node = element.parent;
  while (node !== null && node.type !== 'UnwiredArrowKeys') {
    node = node.parent;
  }
  ok(node, 'Expected the field’s key view');
  return node;
};

// Mail Templates stored on this device for the synthetic account.
function templateStore(readable = () => true) {
  const state = { revision: 0, document: null as string | null };
  return createMailTemplates(
    {
      openMailTemplates: () =>
        readable()
          ? Promise.resolve({ owner: 'synthetic-product-account', ...state })
          : Promise.reject(new Error('locked')),
      commitMailTemplates: (owner, expectedRevision, document) => {
        Object.assign(state, { revision: expectedRevision + 1, document });
        return Promise.resolve({ owner, revision: state.revision });
      },
    },
    registration,
  );
}
const lease = {
  id: 'lease',
  name: 'Lease confirmation',
  subject: 'Lease signing on Thursday',
  body: [
    { kind: 'paragraph', spans: [{ text: 'Thursday works', marks: ['bold'] }] },
  ],
} as const;
// fallow-ignore-start code-duplication -- The current composer's suite signs its mailboxes the same way.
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
  await (action === 'unchanged'
    ? press('Close')
    : chooseClose(action === 'save' ? 'Save Draft' : 'Delete Draft'));
  return { drafts, id };
}

type Element = ReturnType<typeof screen.getByText>;
// The scroll view holding `element`, if one does.
function scrollViewOf(element: Element | null): Element | undefined {
  if (element === null || element.type === 'RCTScrollView') {
    return element ?? undefined;
  }
  return scrollViewOf(element.parent);
}

describe('the Tiptap evaluation composer', () => {
  /* oxlint-disable vitest/max-expects -- The journey proves one evaluation path end to end. */

  it('keeps edits in the editor until Save Draft, and reopens them after relaunch', async () => {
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
      'window.draftEditor = {"document":[{"kind":"paragraph","spans":[]}],"attachments":[],"label":"Message body"}; document.documentElement.style.cssText = \'--draft-inset-top: 4px; --draft-inset-x: 20px; --draft-line-height: calc(22 / 17); --draft-display: flex; --draft-end-space: max(0px, calc(100vh - 126px)); --draft-paragraph-gap: 0; --draft-text: light-dark(rgba(0, 0, 0, 0.85), rgba(255, 255, 255, 0.85)); --draft-caret: light-dark(#3A3D44, #6A6E78)\'; document.documentElement.toggleAttribute(\'data-draft-flush-end\', false); true;',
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
    // Close's menu saves at once; a Save Draft that storage refuses keeps the editor open.
    storage.setLocked(true);
    await chooseClose('Save Draft');
    expect(screen.getByText(saveBlocked)).toBeOnTheScreen();
    expect(page).toBeOnTheScreen();
    // Editing again clears the notice, and the unsaved edit still asks on Close.
    await typed('Hello from Tiptap, again');
    expect(screen.queryByText(saveBlocked)).not.toBeOnTheScreen();
    storage.setLocked(false);
    await chooseClose('Save Draft');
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
    // An unchanged Draft closes without asking, also after an edit is undone by hand.
    const subject: unknown = screen.getByLabelText('Subject').props.value;
    ok(typeof subject === 'string', 'Expected the Subject');
    await act(async () => {
      fireEvent.changeText(screen.getByLabelText('Subject'), 'Temporary');
    });
    await act(async () => {
      fireEvent.changeText(screen.getByLabelText('Subject'), subject);
    });
    await press('Close');
    expect(screen.queryByTestId('message-webview')).toBeNull();
    expect(draftsOf(reopened.getSnapshot())).toHaveLength(1);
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
    await chooseClose('Save Draft', false);
    // WebKit may still have a text update queued when the native Save control is pressed.
    await page.typed('Last queued edit');
    await page.report({ frozen: true });
    expect(screen.getByLabelText('Subject')).toHaveProp('editable', false);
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

  it.each([
    ['Delete Draft', []],
    [
      'Save Draft',
      [[{ kind: 'paragraph', spans: [{ text: 'Queued before Close' }] }]],
    ],
  ] as const)(
    'asks in a system alert about a queued edit instead of discarding an apparently empty Draft, then chooses %s',
    async (answer, bodies) => {
      expect.hasAssertions();
      const storage = createSyntheticDrafts(() => 'synthetic-product-account');
      const drafts = createDrafts(storage.native, registration);
      await render(<App drafts={drafts} />);
      await press('New Message');
      const page = simulatedPage();
      await page.report({});
      const alert = answerAlert(answer);
      await press('Close', false);
      await page.typed('Queued before Close');
      await page.report({ frozen: true });
      // The answer freezes the page again before it finishes.
      await page.report({ frozen: true });
      await waitFor(() => {
        expect(screen.queryByTestId('message-webview')).toBeNull();
      });
      expect(alert).toHaveBeenCalledWith(
        'Do you want to save this message as a draft?',
        'If you don’t save, this draft is deleted.',
        expect.any(Array),
        expect.any(Object),
      );
      expect(
        draftsOf(drafts.getSnapshot()).map(({ body }) => body),
      ).toStrictEqual(bodies);
    },
  );

  it.each([['save', ['Edited after import']]] as const)(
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

  it('removes an empty Draft on Close, deletes an edited one, and says Send waits for a recipient', async () => {
    expect.hasAssertions();
    injectedScripts.length = 0;
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    const drafts = createDrafts(storage.native, registration);
    await render(<App drafts={drafts} />);
    await press('New Message');
    await screen.findByTestId('message-webview');
    expect(draftsOf(drafts.getSnapshot())).toHaveLength(1);
    await press('Close');
    expect(screen.queryByRole('button', { name: 'Save Draft' })).toBeNull();
    expect(draftsOf(drafts.getSnapshot())).toStrictEqual([]);

    await press('New Message');
    await simulatedPage().typed('Never mind');
    await chooseClose('Delete Draft');
    expect(screen.queryByTestId('message-webview')).toBeNull();
    expect(draftsOf(drafts.getSnapshot())).toStrictEqual([]);

    // Send waits for a recipient, as in the current composer: To says so, and VoiceOver reads
    // why with Send.
    await press('New Message');
    await simulatedPage().typed('Hello');
    const send = screen.getByRole('button', { name: 'Send' });
    expect(send).toHaveProp('accessibilityHint', 'Add a recipient to send.');
    expect(screen.getByText('Add a recipient to send.')).toBeOnTheScreen();
    await act(async () => {
      await fireEvent.changeText(
        screen.getByLabelText('To'),
        'sam@example.invalid',
      );
      await fireEvent(screen.getByLabelText('To'), 'submitEditing');
    });
    // Send no longer waits for a recipient; this host's mailbox cannot send, so Send says that.
    expect(screen.queryByText('Add a recipient to send.')).toBeNull();
    expect(screen.getByRole('button', { name: 'Send' })).toHaveProp(
      'accessibilityHint',
      'This mailbox cannot send now. Choose another mailbox to send from.',
    );
  });

  it('takes a Send that waits for a recipient to the field it waits for on iPhone, as the current composer does', async () => {
    expect.hasAssertions();
    const focus = jest.spyOn(TextInput.prototype, 'focus');
    // The fields focused, by name: each call's receiver is the mocked input.
    const focused = () =>
      focus.mock.contexts.map(
        (input: Component<TextInputProps>) => input.props.accessibilityLabel,
      );
    try {
      const storage = createSyntheticDrafts(() => 'synthetic-product-account');
      const drafts = createDrafts(storage.native, registration);
      await render(<App drafts={drafts} />);
      await press('New Message');
      await simulatedPage().typed('Hello');
      const send = () => screen.getByRole('button', { name: 'Send' });
      // Send stays pressable and names the reason; pressing it focuses To, which says it too.
      expect(send()).toBeEnabled();
      expect(send()).toHaveProp(
        'accessibilityHint',
        'Add a recipient to send.',
      );
      focus.mockClear();
      await act(async () => {
        await fireEvent.press(send());
      });
      expect(focused()).toStrictEqual(['To']);
      expect(screen.getByText('Add a recipient to send.')).toBeOnTheScreen();
      // Command-Return from the page does the same, and sends nothing.
      const freeze = lastFreeze();
      focus.mockClear();
      await commandReturn(false);
      expect(focused()).toStrictEqual(['To']);
      expect(lastFreeze()).toBe(freeze);
      // Unfinished text still being typed in Cc: Send focuses Cc, which then says why.
      await fireEvent.changeText(
        screen.getByLabelText('To'),
        'sam@example.invalid',
      );
      await fireEvent(screen.getByLabelText('To'), 'submitEditing');
      await press('Show Cc and Bcc');
      await fireEvent.changeText(screen.getByLabelText('Cc'), 'kim@example');
      // A valid address still being typed in To leaves Cc the field Send waits for.
      await fireEvent.changeText(
        screen.getByLabelText('To'),
        'lee@example.invalid',
      );
      const incomplete =
        '“kim@example” is not a complete address. Correct it to send.';
      expect(screen.queryByText(incomplete)).toBeNull();
      focus.mockClear();
      await act(async () => {
        await fireEvent.press(send());
      });
      expect(focused()).toStrictEqual(['Cc']);
      expect(screen.getByText(incomplete)).toBeOnTheScreen();
    } finally {
      focus.mockRestore();
    }
  });

  it('shows Cc for text a Draft opens with there, so a blocked Send can focus it on iPhone', async () => {
    expect.hasAssertions();
    const focus = jest.spyOn(TextInput.prototype, 'focus');
    try {
      const storage = createSyntheticDrafts(() => 'synthetic-product-account');
      const drafts = createDrafts(storage.native, registration);
      await drafts.load();
      await drafts.create({ id: alex, address: 'alex@example.invalid' });
      const [created] = draftsOf(drafts.getSnapshot());
      ok(created, 'Expected the created Draft');
      // As a mailto link with an incomplete Cc address opens it.
      await drafts.update(
        {
          ...created,
          to: [{ address: 'sam@example.invalid' }],
          entries: { cc: 'kim@example' },
        },
        created,
      );
      await render(<App drafts={drafts} />);
      await press(/^Draft\./u);
      await simulatedPage().report({});
      expect(screen.getByLabelText('Cc')).toHaveProp('value', 'kim@example');
      focus.mockClear();
      await act(async () => {
        await fireEvent.press(screen.getByRole('button', { name: 'Send' }));
      });
      expect(
        focus.mock.contexts.map(
          (input: Component<TextInputProps>) => input.props.accessibilityLabel,
        ),
      ).toStrictEqual(['Cc']);
    } finally {
      focus.mockRestore();
    }
  });

  it('keeps Cc and Bcc shown after an edit removes their last recipient (#3982)', async () => {
    expect.hasAssertions();
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    const drafts = createDrafts(storage.native, registration);
    await drafts.load();
    await drafts.create({ id: alex, address: 'alex@example.invalid' });
    const [created] = draftsOf(drafts.getSnapshot());
    ok(created, 'Expected the created Draft');
    // As Reply All opens it, with Cc shown for its recipient alone.
    await drafts.update(
      {
        ...created,
        to: [{ address: 'sam@example.invalid' }],
        cc: [{ address: 'kim@example.invalid' }],
      },
      created,
    );
    await render(<App drafts={drafts} />);
    await press(/^Draft\./u);
    await simulatedPage().report({});
    await press('Cc: kim@example.invalid');
    expect(
      screen.queryByRole('button', { name: 'Cc: kim@example.invalid' }),
    ).toBeNull();
    expect(screen.getByLabelText('Cc')).toBeOnTheScreen();
    expect(screen.getByLabelText('Bcc')).toBeOnTheScreen();
    expect(
      screen.queryByRole('button', { name: 'Show Cc and Bcc' }),
    ).toBeNull();
  });

  it('keeps Send unavailable without a recipient in the regular layout', async () => {
    expect.hasAssertions();
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    const drafts = createDrafts(storage.native, registration);
    await render(
      <ComposerLayoutContext
        value={{ size: 'regular', avoidKeyboard: false, top: 0 }}>
        <App drafts={drafts} />
      </ComposerLayoutContext>,
    );
    await press('New Message');
    await simulatedPage().typed('Hello');
    const send = screen.getByRole('button', { name: 'Send' });
    expect(send).toBeDisabled();
    expect(send).toHaveProp('accessibilityHint', 'Add a recipient to send.');
  });

  it('offers to try deleting again when storage rejects Delete Draft', async () => {
    expect.hasAssertions();
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    const drafts = createDrafts(storage.native, registration);
    await render(<App drafts={drafts} />);
    await press('New Message');
    await simulatedPage().typed('Never mind');
    jest
      .spyOn(drafts, 'discard')
      .mockRejectedValueOnce(new Error('Storage refused'));
    const scrollTo = jest.mocked(ScrollView.prototype.scrollTo);
    scrollTo.mockClear();
    await chooseClose('Delete Draft');
    expect(
      screen.getByText(
        'This Draft wasn’t discarded, so it stays open. Choose Try again to discard it, or keep editing.',
      ),
    ).toBeOnTheScreen();
    // The notice heads the content, which scrolls back to show it (#3421).
    expect(scrollTo).toHaveBeenCalledWith({ y: 0 });
    await press('Try Again');
    expect(screen.queryByTestId('message-webview')).toBeNull();
    expect(draftsOf(drafts.getSnapshot())).toStrictEqual([]);
  });

  it('retires a reviewed rewrite on a Profile change without losing the page’s unsaved body', async () => {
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
    await chooseWritingTool('Rewrite the message body');
    await screen.findByText(syntheticRewrite);
    await app.rerender(view('personal'));
    expect(screen.queryByText(syntheticRewrite)).toBeNull();
    expect(screen.getByTestId('message-webview')).toBeOnTheScreen();
    await chooseClose('Save Draft', false);
    await page.report({ frozen: true });
    expect(draftsOf(drafts.getSnapshot())[0]?.body).toStrictEqual([
      { kind: 'paragraph', spans: [{ text: 'Keep this unsaved body' }] },
    ]);
  });

  it('says when a page edit drops a rewrite and rewrites the current text again', async () => {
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
    // A report that leaves the body as it was, as adding an attachment does, closes the review
    // without the card.
    await chooseWritingTool('Proofread the message body');
    await screen.findByText(syntheticRewrite);
    await typed('lets meet friday');
    expect(screen.queryByText(syntheticRewrite)).toBeNull();
    expect(screen.queryByText(dropped)).toBeNull();
    // An edit in the page while the result waits to be used drops it, and the review says so.
    await chooseWritingTool('Proofread the message body');
    await screen.findByText(syntheticRewrite);
    await typed('lets meet saturday');
    expect(screen.queryByText(syntheticRewrite)).toBeNull();
    expect(screen.getByText(dropped)).toBeOnTheScreen();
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
    // With no text left to rewrite, Rewrite Again is unavailable, as in the menu.
    await typed(' ');
    expect(
      screen.getByLabelText('Rewrite your current text again'),
    ).toBeDisabled();
    await typed('lets meet monday');
    await press('Close this notice');
    expect(screen.queryByText(dropped)).toBeNull();
    // A rewrite already closed, and a translation, close without the card.
    await chooseWritingTool('Rewrite the message body');
    await screen.findByText(syntheticRewrite);
    await press('Keep your text and close this suggestion');
    await typed('lets meet tuesday');
    await report({ selection: { start: 0, end: 4 } });
    await chooseWritingTool('Translate the selected text');
    await translateInto('German');
    await screen.findByText(syntheticTranslation);
    await typed('lets meet wednesday');
    expect(screen.queryByText(syntheticTranslation)).toBeNull();
    expect(screen.queryByText(dropped)).toBeNull();
  });

  it('cancels a rewrite still being made when the page edits the body and says so', async () => {
    expect.hasAssertions();
    const mock = createMockMailSession('open-read-relaunch');
    const drafts = createDrafts(
      createSyntheticDrafts(() => 'synthetic-product-account').native,
      registration,
    );
    // The model holds its answer until the test gives it.
    const answer = Promise.withResolvers<unknown>();
    const asked = jest.fn((_request: string, _input: string) => answer.promise);
    const cancel = jest.fn((_request: string) => Promise.resolve(null));
    await render(
      <AssistanceContext value={{ ...mock.assistance, rewrite: asked, cancel }}>
        <TranslationContext value={mock.translation}>
          <App drafts={drafts} />
        </TranslationContext>
      </AssistanceContext>,
    );
    await press('New Message');
    const { report, typed } = simulatedPage();
    await report({});
    await typed('lets meet friday');
    await chooseWritingTool('Rewrite the message body');
    await typed('lets meet saturday');
    expect(
      screen.getByText(
        'Your Draft changed while this rewrite was being made, so it wasn’t used. Your text is as you left it.',
      ),
    ).toBeOnTheScreen();
    expect(cancel).toHaveBeenCalledWith(asked.mock.lastCall?.[0]);
    // Its late answer is never offered, and the edited body is kept.
    await act(async () => {
      answer.resolve(syntheticRewrite);
      await answer.promise;
    });
    expect(screen.queryByText(syntheticRewrite)).toBeNull();
    await chooseClose('Save Draft', false);
    await report({ frozen: true });
    expect(draftsOf(drafts.getSnapshot())[0]?.body).toStrictEqual([
      { kind: 'paragraph', spans: [{ text: 'lets meet saturday' }] },
    ]);
  });

  it('formats through the Format panel and applies reviewed writing tools as one page edit', async () => {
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
    expect(screen.queryByRole('button', { name: 'Format' })).toBeNull();
    const focused = () =>
      injectedScripts.filter((script) => script === sent({ type: 'focus' }))
        .length;
    expect(focused()).toBe(0);
    await report({});
    // The opened Draft's body takes keyboard focus once the page is ready (#3871).
    expect(focused()).toBe(1);
    // Format replaces the keyboard with the panel; each control sends one command.
    await press('Format');
    expect(lastCommand()).toBe(sent({ type: 'blur' }));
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
    // A later report never moves focus again.
    expect(focused()).toBe(1);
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
    // Closing the panel returns to typing in the page.
    await press('Close Format');
    expect(lastCommand()).toBe(sent({ type: 'focus' }));
    expect(screen.queryByRole('button', { name: 'Bold' })).toBeNull();
    // Tapping into the body brings the keyboard back in place of the panel.
    const listen = jest.spyOn(Keyboard, 'addListener');
    await press('Format');
    const keyboard: KeyboardEvent = {
      duration: 0,
      easing: 'keyboard',
      isEventFromThisApp: true,
      startCoordinates: { screenX: 0, screenY: 874, width: 402, height: 0 },
      endCoordinates: { screenX: 0, screenY: 542, width: 402, height: 332 },
    };
    await act(async () => {
      for (const [, listener] of listen.mock.calls.filter(
        ([event]) => event === 'keyboardWillShow',
      )) {
        listener(keyboard);
      }
    });
    listen.mockRestore();
    expect(screen.queryByRole('button', { name: 'Bold' })).toBeNull();

    // Rewrite without a selection captures the whole body; the result replaces it in the page,
    // for the body revision it was captured from.
    await chooseWritingTool('Rewrite the message body');
    // The page stops editing so the software keyboard does not cover the review.
    expect(lastCommand()).toBe(sent({ type: 'blur' }));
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
    // An edit retires a pending capture: its result is never offered.
    await report({ selection: { start: 9, end: 13 } });
    await chooseWritingTool('Translate the selected text');
    await translateInto('German');
    await screen.findByText(syntheticTranslation);
    await typed('Plan B');
    expect(screen.queryByText(syntheticTranslation)).toBeNull();

    // A selected translation replaces exactly the selected text in the reported body.
    const latest: SemanticDocument = [
      { kind: 'quote', spans: [{ text: 'Hola amigos' }] },
    ];
    await report({ document: latest, selection: { start: 5, end: 11 } });
    await chooseWritingTool('Translate the selected text');
    await translateInto('German');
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
    // The page's next update carries the replacement, which Save Draft stores like any edit.
    await report({
      document: [{ kind: 'quote', spans: [{ text: replaced }] }],
    });
    await chooseClose('Save Draft');
    expect(draftsOf(drafts.getSnapshot())[0]?.body).toStrictEqual([
      { kind: 'quote', spans: [{ text: replaced }] },
    ]);
  });

  // iPhone keeps the Link control in the Format panel; iPad keeps it in the format bar.
  it.each([['compact', 'bottom-sheet', ['Format']]] as const)(
    'adds, edits and removes a link through the Link Editor on %s as one page edit each',
    async (size, presenter, controls) => {
      expect.hasAssertions();
      injectedScripts.length = 0;
      const storage = createSyntheticDrafts(() => 'synthetic-product-account');
      await render(
        <ComposerLayoutContext value={{ size, avoidKeyboard: false, top: 0 }}>
          <App drafts={createDrafts(storage.native, registration)} />
        </ComposerLayoutContext>,
      );
      await press('New Message');
      const { report, revision } = simulatedPage();
      const lease = 'https://docs.example.invalid/lease';
      const spans: SemanticDocument[number]['spans'] = [
        { text: 'Read ' },
        { text: 'the lease', marks: ['bold'], link: lease },
        { text: ' today' },
      ];
      await report({
        document: [{ kind: 'paragraph', spans }],
        selection: { start: 2, end: 2 },
      });
      for (const control of controls) {
        await press(control);
      }
      // Away from a link there is nothing to edit.
      expect(screen.getByRole('button', { name: 'Edit Link' })).toBeDisabled();
      await report({ selection: { start: 8, end: 8 } });
      await press('Edit Link');
      // Typing in the editor shows the keyboard, which leaves the editor open.
      await act(async () => {
        DeviceEventEmitter.emit('keyboardWillShow', {
          duration: 0,
          easing: 'keyboard',
          isEventFromThisApp: true,
          startCoordinates: { screenX: 0, screenY: 874, width: 402, height: 0 },
          endCoordinates: { screenX: 0, screenY: 542, width: 402, height: 332 },
        });
      });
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
      await press('Apply');
      expect(injectedScripts.slice(before)).toStrictEqual([
        commandScript({
          type: 'replace',
          revision: revision(),
          document: [
            {
              kind: 'paragraph',
              spans: [
                { text: 'Read ' },
                { text: 'revised lease', marks: ['bold'], link: `${lease}-v3` },
                { text: ' today' },
              ],
            },
          ],
          selection: { start: 18, end: 18 },
        }),
      ]);

      // Closing the editor sends nothing; Remove Link keeps the text without its link.
      await press('Edit Link');
      const closed = injectedScripts.length;
      await act(async () => {
        await fireEvent(screen.getByTestId(presenter), 'accessibilityEscape');
      });
      expect(injectedScripts).toHaveLength(closed);
      await press('Edit Link');
      await press('Remove Link');
      expect(lastCommand()).toBe(
        commandScript({
          type: 'replace',
          revision: revision(),
          document: [
            {
              kind: 'paragraph',
              spans: [
                { text: 'Read ' },
                { text: 'the lease', marks: ['bold'] },
                { text: ' today' },
              ],
            },
          ],
          selection: { start: 14, end: 14 },
        }),
      );

      // A link the page has moved since the editor opened stays as it is.
      await press('Edit Link');
      await fireEvent.changeText(
        screen.getByLabelText('Text'),
        'revised lease',
      );
      await report({
        document: [{ kind: 'paragraph', spans: [{ text: 'New ' }, ...spans] }],
        selection: { start: 12, end: 12 },
      });
      const moved = injectedScripts.length;
      await press('Apply');
      expect(injectedScripts).toHaveLength(moved);

      // Selected unlinked text opens Add Link, titled so on iPhone, with nothing to remove.
      await report({ selection: { start: 19, end: 24 } });
      await press('Add Link');
      expect(screen.getByLabelText('Text')).toHaveProp('value', 'today');
      expect(screen.getByLabelText('Link')).toHaveProp('value', '');
      expect(screen.queryByText('Remove Link')).toBeNull();
      expect(screen.queryByRole('header', { name: 'Add Link' }) !== null).toBe(
        size === 'compact',
      );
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
      const linked: SemanticDocument = [
        {
          kind: 'paragraph',
          spans: [
            { text: 'New Read ' },
            { text: 'the lease', marks: ['bold'], link: lease },
            { text: ' ' },
            { text: 'today', link: lease },
          ],
        },
      ];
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
      await chooseClose('Save Draft');
      const reopened = createDrafts(storage.native, registration);
      await reopened.load();
      expect(draftsOf(reopened.getSnapshot())[0]?.body).toStrictEqual(linked);
    },
  );

  // iPhone keeps the Link control in the Format panel.
  it.each([['regular', 'compact', []]] as const)(
    'keeps an open Link Editor with its edits through a resize from %s to %s',
    async (from, to, controls) => {
      expect.hasAssertions();
      injectedScripts.length = 0;
      const presenters = { compact: 'bottom-sheet', regular: 'popover' };
      const storage = createSyntheticDrafts(() => 'synthetic-product-account');
      const drafts = createDrafts(storage.native, registration);
      const view = (size: 'compact' | 'regular') => (
        <ComposerLayoutContext value={{ size, avoidKeyboard: false, top: 0 }}>
          <App drafts={drafts} />
        </ComposerLayoutContext>
      );
      await render(view(from));
      await press('New Message');
      const { report, revision } = simulatedPage();
      const lease = 'https://docs.example.invalid/lease';
      await report({
        document: [
          {
            kind: 'paragraph',
            spans: [{ text: 'Read ' }, { text: 'the lease', link: lease }],
          },
        ],
        selection: { start: 8, end: 8 },
      });
      for (const control of controls) {
        await press(control);
      }
      await press('Edit Link');
      await fireEvent.changeText(screen.getByLabelText('Text'), 'new lease');
      await fireEvent.changeText(screen.getByLabelText('Link'), `${lease}-v3`);
      await screen.rerender(view(to));
      expect(screen.getByTestId(presenters[to])).toBeOnTheScreen();
      expect(screen.getByLabelText('Text')).toHaveDisplayValue('new lease');
      expect(screen.getByLabelText('Link')).toHaveDisplayValue(`${lease}-v3`);
      await press('Apply');
      expect(lastCommand()).toBe(
        commandScript({
          type: 'replace',
          revision: revision(),
          document: [
            {
              kind: 'paragraph',
              spans: [
                { text: 'Read ' },
                { text: 'new lease', link: `${lease}-v3` },
              ],
            },
          ],
          selection: { start: 14, end: 14 },
        }),
      );
    },
  );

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
      await chooseWritingTool('Rewrite the message body');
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
      await chooseClose('Save Draft');
      expect(draftsOf(drafts.getSnapshot())[0]?.body).toStrictEqual([
        { kind: 'paragraph', spans: [{ text: 'Keep this body' }] },
      ]);
    },
  );

  it('opens the Slash Command Menu from the page and applies its choice as one page edit', async () => {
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
    // The page reports each typed character with the caret after it, and the caret's line.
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
    const key = async (name: string) => {
      await act(async () => {
        await fireEvent(screen.getByTestId('message-webview'), 'message', {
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

    // A / first in a block opens the Basic Blocks, Insert and the Writing tools, and the page hands
    // the menu its keys.
    await typeEach('', 'Hi\n/');
    expect(rows()).toStrictEqual([
      'Text',
      'Heading 1',
      'Heading 2',
      'Heading 3',
      'Bulleted List',
      'Numbered List',
      'Quote',
      'Code Block',
      'Attach File…',
      'Insert Image…',
      'Generate a Draft…',
      'Rewrite',
      'Proofread',
      'Break into Paragraphs',
      'Translate to…',
      'Expand Text',
      'Shorten Text',
      'Make More Friendly',
      'Make More Neutral',
    ]);
    expect(lastCommand()).toBe(sent({ type: 'menu', open: true }));

    // Typing filters it; Down Arrow moves the highlight and Return chooses it, removing the query
    // and setting the block as one replacement of the reported revision.
    await typeEach('Hi\n/', 'he');
    expect(rows()).toStrictEqual(['Heading 1', 'Heading 2', 'Heading 3']);
    await key('ArrowDown');
    expect(rows({ selected: true })).toStrictEqual(['Heading 2']);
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

    // Escape closes it, keeping the text, and typing on does not reopen it; so does moving the caret.
    await typeEach('', 'Hi\n/');
    await key('Escape');
    expect(menu()).toBeNull();
    await typeEach('Hi\n/', 'he');
    expect(menu()).toBeNull();
    await typeEach('', 'Hi\n/he');
    expect(menu()).not.toBeNull();
    await report({ selection: { start: 5, end: 5 }, caret });
    expect(menu()).toBeNull();

    // A / typed over selected text opens it too.
    await report({ selection: { start: 3, end: 6 }, caret });
    await report({
      document: lines('Hi\n/'),
      selection: { start: 4, end: 4 },
      caret,
    });
    expect(menu()).not.toBeNull();

    // Choosing from it, then Undo restoring the /, does not reopen it.
    await press('Heading 2');
    await report({
      document: [paragraph('Hi'), { kind: 'heading2', spans: [] }],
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

    // Attach File… removes the query and, once the page reports that edit, opens the Files picker.
    storage.addFile('file:///plan.pdf', 'plan');
    storage.pickNext('files', [
      { uri: 'file:///plan.pdf', name: 'plan.pdf', type: 'application/pdf' },
    ]);
    await typeEach('', 'Hi\n/att');
    await press('Attach File…');
    await report({
      document: lines('Hi\n'),
      selection: { start: 3, end: 3 },
      replaced: revision(),
    });
    await waitFor(() => {
      expect(
        injectedScripts.filter((script) => script.includes('"plan.pdf"')),
      ).toHaveLength(1);
    });

    // A text tool whose removal the page refused for an edit made first never runs, even when
    // that edit leaves the same text.
    await typeEach('', 'Hi\n/rew');
    await press('Rewrite');
    await report({
      document: lines('Hi\n'),
      selection: { start: 3, end: 3 },
    });
    expect(screen.queryByText(syntheticRewrite)).toBeNull();

    // A text tool removes the query and, once the page reports that edit, runs as from the format
    // bar.
    await typeEach('', 'Hi\n/rew');
    await press('Rewrite');
    expect(injectedScripts.slice(-2)).toStrictEqual([
      sent({
        type: 'replace',
        revision: revision(),
        document: lines('Hi\n'),
        selection: { start: 3, end: 3 },
      }),
      sent({ type: 'menu', open: false }),
    ]);
    await report({
      document: lines('Hi\n'),
      selection: { start: 3, end: 3 },
      replaced: revision(),
    });
    await expect(
      screen.findByText(syntheticRewrite),
    ).resolves.toBeOnTheScreen();
    await press('Keep your text and close this suggestion');

    // Translate to… does the same, then replaces the whole body with the accepted translation.
    await typeEach('', 'Hi\n/tra');
    await press('Translate to…');
    await report({
      document: lines('Hi\n'),
      selection: { start: 3, end: 3 },
      replaced: revision(),
    });
    await translateInto('German');
    await screen.findByText(syntheticTranslation);
    await press('Replace your text with this translation');
    const translated = lines(`${syntheticTranslation}\n`);
    expect(lastCommand()).toBe(
      sent({
        type: 'replace',
        revision: revision(),
        document: translated,
        selection: {
          start: syntheticTranslation.length + 1,
          end: syntheticTranslation.length + 1,
        },
      }),
    );
  });

  it('opens Recipient Suggestions for @ from the page’s report and adds the chosen person with one page edit', async () => {
    expect.hasAssertions();
    injectedScripts.length = 0;
    const gmail = createSyntheticGmail();
    gmail.deliver({ from: 'Ana Kovač <ana@example.invalid>' });
    gmail.deliver({ from: 'Anders Berg <anders@example.invalid>' });
    appleContacts.granted = true;
    appleContacts.contacts = [
      {
        id: 'ana',
        fullName: 'Ana Kovač',
        givenName: 'Ana',
        emails: [{ id: 'ana-home', address: 'ana@example.invalid' }],
      },
      {
        id: 'andrea',
        fullName: 'Andrea Novak',
        givenName: 'Andrea',
        emails: [{ id: 'andrea-work', address: 'andrea@northwind.invalid' }],
      },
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
      const caret = { top: 30, bottom: 52, left: 20 };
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
      const row = (name: string) => screen.getByRole('button', { name });
      const to = () =>
        screen.queryByRole('button', {
          name: 'To: Ana Kovač <ana@example.invalid>',
        });

      // A bare @ lists recent correspondents under it, as in the current composer, without asking
      // for Contacts access, and the page hands the suggestions its keys.
      await typeEach('', '@');
      await expect(
        screen.findByRole('button', {
          name: 'Anders Berg, anders@example.invalid',
        }),
      ).resolves.toBeOnTheScreen();
      expect(screen.queryByText('Contacts')).toBeNull();
      expect(lastCommand()).toBe(sent({ type: 'menu', open: true }));
      expect(appleContacts.requests).toBe(requests);

      // Typed text adds readable contacts; No Matches takes Escape alone, so Return and Tab still
      // edit. Escape closes them, keeping the text, and typing on does not reopen them.
      await typeEach('@', 'an');
      await expect(screen.findByText('Contacts')).resolves.toBeOnTheScreen();
      expect(row('Andrea Novak, andrea@northwind.invalid')).toBeOnTheScreen();
      await typeEach('@an', 'z');
      expect(screen.getByText('No Matches')).toBeOnTheScreen();
      expect(lastCommand()).toBe(sent({ type: 'menu', open: 'escape' }));
      await key('Escape');
      expect(menu()).toBeNull();
      expect(lastCommand()).toBe(sent({ type: 'menu', open: false }));
      await typeEach('@anz', 'a');
      expect(menu()).toBeNull();

      // An @ inside a word opens nothing, a space closes them, and moving the caret closes them.
      await clear();
      await typeEach('', 'Hi@');
      expect(menu()).toBeNull();
      await clear();
      await typeEach('', '@an ');
      expect(menu()).toBeNull();
      await clear();
      await typeEach('', '@');
      await expect(
        screen.findByLabelText('Recipient suggestions'),
      ).resolves.toBeOnTheScreen();
      await report({ selection: { start: 0, end: 0 } });
      expect(menu()).toBeNull();

      // A hardware keyboard's Down and Up move the highlight, and Return chooses: the query becomes
      // the greeting, an empty paragraph and the caret, as one replacement of the reported
      // revision, and the person joins To once the page reports that edit.
      await clear();
      await typeEach('', '@an');
      await key('ArrowDown');
      await key('ArrowDown');
      await key('ArrowUp');
      expect(row('Ana Kovač, ana@example.invalid')).toHaveProp(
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
          revision: ana,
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

      // The page's Undo of that replacement restores the query and removes the person, without
      // reopening the suggestions; its Redo adds them again.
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

      // A tap chooses in written text: the query becomes the given name, else the display name,
      // and its Undo removes only that person.
      const anders = () =>
        screen.queryByRole('button', {
          name: 'To: Anders Berg <anders@example.invalid>',
        });
      await typeEach('', 'Thanks @and');
      const chosen = revision();
      await press('Anders Berg, anders@example.invalid');
      expect(injectedScripts.at(-2)).toBe(
        sent({
          type: 'replace',
          revision: chosen,
          document: [paragraph('Thanks Anders Berg')],
          selection: { start: 18, end: 18 },
        }),
      );
      await report({
        document: [paragraph('Thanks Anders Berg')],
        selection: { start: 18, end: 18 },
        replaced: chosen,
      });
      expect(anders()).toBeOnTheScreen();
      await report({
        document: [paragraph('Thanks @and')],
        selection: { start: 11, end: 11 },
        restored: true,
        replacements: [ana],
      });
      expect(anders()).toBeNull();
      expect(to()).toBeOnTheScreen();

      // Tab chooses too; choosing a person already on the Draft keeps their role and adds nobody.
      await typeEach('', 'Hi @an');
      const present = revision();
      await key('ArrowDown');
      await key('Tab');
      await report({
        document: [paragraph('Hi Ana')],
        selection: { start: 6, end: 6 },
        replaced: present,
      });
      expect(announce).toHaveBeenLastCalledWith('Inserted Ana');
      expect(
        screen.getAllByRole('button', { name: /^To: Ana Kovač/u }),
      ).toHaveLength(1);

      // A choice the page refused as stale changes nothing.
      await typeEach('', 'Hi Ana, @');
      await press('Anders Berg, anders@example.invalid');
      expect(injectedScripts.at(-2)).toContain('"type":"replace"');
      await typeEach('Hi Ana, @', 'x');
      expect(anders()).toBeNull();
    } finally {
      appleContacts.granted = false;
      appleContacts.contacts = [];
    }
  });

  it('inserts no template while a recipient choice waits, and a template’s or link’s @ opens no suggestions', async () => {
    expect.hasAssertions();
    injectedScripts.length = 0;
    const gmail = createSyntheticGmail();
    gmail.deliver({ from: 'Ana Kovač <ana@example.invalid>' });
    const templates = templateStore();
    await templates.save(defaultProfile, {
      id: 'at',
      name: 'At',
      subject: 'Hello',
      body: [{ kind: 'paragraph', spans: [{ text: '@' }] }],
    });
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    await render(
      <App
        drafts={createDrafts(storage.native, registration)}
        gmail={gmail}
        mailTemplates={templates}
      />,
    );
    await press('New Message');
    const { report, revision } = simulatedPage();
    const paragraph = (text: string) => ({
      kind: 'paragraph' as const,
      spans: [{ text }].filter((span) => span.text !== ''),
    });
    const caret = { top: 30, bottom: 52, left: 20 };
    const typed = async (text: string) => {
      await report({
        document: [paragraph(text)],
        selection: { start: text.length, end: text.length },
        caret,
      });
    };
    const menu = () => screen.queryByLabelText('Recipient suggestions');
    await typed('');
    await waitFor(() => {
      expect(templateGroups()?.[0]?.at(-1)).toStrictEqual([
        'At',
        'Subject: Hello',
        false,
      ]);
    });

    // A template chosen while a recipient choice waits for the page's report is not sent, so that
    // report fills no Subject.
    await typed('@');
    await typed('@a');
    await press('Ana Kovač, ana@example.invalid');
    const chosen = revision();
    const pending = lastCommand();
    await chooseTemplateItem('At');
    expect(lastCommand()).toBe(pending);
    await report({
      document: [paragraph('Hi Ana,'), paragraph(''), paragraph('')],
      selection: { start: 9, end: 9 },
      replaced: chosen,
    });
    expect(screen.getByLabelText('Subject')).toHaveProp('value', '');

    // A template's @ is not typed, so its insertion opens no Recipient Suggestions.
    await typed('');
    const inserted = revision();
    await chooseTemplateItem('At');
    expect(lastCommand()).toBe(
      commandScript({
        type: 'replace',
        revision: inserted,
        document: [paragraph('@')],
        selection: { start: 1, end: 1 },
      }),
    );
    await report({
      document: [paragraph('@')],
      selection: { start: 1, end: 1 },
      caret,
      replaced: inserted,
    });
    expect(screen.getByLabelText('Subject')).toHaveProp('value', 'Hello');
    expect(menu()).toBeNull();

    // Nor does a link's @.
    await report({
      document: [paragraph('Read today')],
      selection: { start: 5, end: 10 },
    });
    // iPhone keeps the Link control in the Format panel.
    await press('Format');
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
  });

  it.each([
    {
      size: 'compact',
      presenter: 'bottom-sheet',
      otherSize: 'regular',
      otherPresenter: 'popover',
    },
  ] as const)(
    'generates a draft on $size from Writing tools and the Slash Command Menu and inserts it at the caret',
    async ({ size, presenter, otherSize, otherPresenter }) => {
      expect.hasAssertions();
      injectedScripts.length = 0;
      const mock = createMockMailSession('open-read-relaunch');
      const storage = createSyntheticDrafts(() => 'synthetic-product-account');
      const drafts = createDrafts(storage.native, registration);
      const ui = (layout: 'compact' | 'regular') => (
        <ComposerLayoutContext
          value={{ size: layout, avoidKeyboard: false, top: 0 }}>
          <AssistanceContext value={mock.assistance}>
            <App drafts={drafts} />
          </AssistanceContext>
        </ComposerLayoutContext>
      );
      await render(ui(size));
      await press('New Message');
      const { report, revision } = simulatedPage();
      const sent = (command: Command) => commandScript(command);
      const shown = () => screen.queryByTestId(presenter);
      const prompt = () => screen.getByLabelText('What to write');
      const body = (text: string): SemanticDocument => [
        {
          kind: 'paragraph',
          spans: [{ text }].filter((span) => span.text !== ''),
        },
      ];
      await report({
        document: body('Hi Maya,  Best'),
        selection: { start: 9, end: 9 },
      });
      // A selection in a table leaves Writing tools unavailable.
      await report({ table: true });
      expect(screen.getByLabelText('Writing tools')).toBeDisabled();
      await report({ selection: { start: 9, end: 9 } });

      // Generate a Draft opens the current composer's prompt; the Draft stays as it is during
      // review, and Insert places the draft at the caret as one replacement of the reported body.
      await chooseWritingTool(
        'Generate a draft from a description of what to write',
      );
      expect(shown()).toBeOnTheScreen();
      await fireEvent.changeText(prompt(), 'thank Maya');
      // An open prompt keeps its text through a resize to the other layout and back.
      await act(async () => {
        await screen.rerender(ui(otherSize));
      });
      expect(screen.queryByTestId(otherPresenter)).toBeOnTheScreen();
      expect(prompt()).toHaveDisplayValue('thank Maya');
      await act(async () => {
        await screen.rerender(ui(size));
      });
      expect(shown()).toBeOnTheScreen();
      expect(prompt()).toHaveDisplayValue('thank Maya');
      await press('Generate a draft from this description');
      expect(shown()).toBeNull();
      // The page stops editing so the software keyboard does not cover the review.
      expect(lastCommand()).toBe(sent({ type: 'blur' }));
      await screen.findByText(syntheticRewrite);
      await press('Insert this draft at the cursor');
      const inserted = `Hi Maya, ${syntheticRewrite} Best`;
      expect(lastCommand()).toBe(
        sent({
          type: 'replace',
          revision: revision(),
          document: body(inserted),
          selection: {
            start: 9 + syntheticRewrite.length,
            end: 9 + syntheticRewrite.length,
          },
        }),
      );

      // The Slash Command Menu's Generate a Draft… removes the query, then opens the same prompt.
      await report({
        document: body(inserted),
        selection: { start: inserted.length, end: inserted.length },
      });
      for (const query of ['', '/', '/g']) {
        const end = inserted.length + 1 + query.length;
        await report({
          document: [...body(inserted), ...body(query)],
          selection: { start: end, end },
          caret: { top: 30, bottom: 52, left: 16 },
        });
      }
      await press('Generate a Draft…');
      const line = inserted.length + 1;
      expect(injectedScripts.slice(-2)).toStrictEqual([
        sent({
          type: 'replace',
          revision: revision(),
          document: [...body(inserted), ...body('')],
          selection: { start: line, end: line },
        }),
        sent({ type: 'menu', open: false }),
      ]);
      // The prompt opens once the page reports that the removal made the edit.
      expect(shown()).toBeNull();
      await report({
        document: [...body(inserted), ...body('')],
        selection: { start: line, end: line },
        replaced: revision(),
      });
      expect(shown()).toBeOnTheScreen();
      expect(prompt()).toHaveDisplayValue('');
      await fireEvent.changeText(prompt(), 'thank Maya again');
      await press('Generate a draft from this description');
      await screen.findByText(syntheticRewrite);
      await press('Insert this draft at the cursor');
      expect(lastCommand()).toBe(
        sent({
          type: 'replace',
          revision: revision(),
          document: [...body(inserted), ...body(syntheticRewrite)],
          selection: {
            start: line + syntheticRewrite.length,
            end: line + syntheticRewrite.length,
          },
        }),
      );
    },
  );

  // iPhone's submenu carries the heading as its title; iPad's menu section has it as its title.
  it.each([['regular', [['Insert Template']]]] as const)(
    'inserts a template of the Draft’s Profile after the page’s selection as one page edit on %s',
    async (size, heading) => {
      expect.hasAssertions();
      injectedScripts.length = 0;
      const templates = templateStore();
      await templates.save(defaultProfile, lease);
      await templates.save(defaultProfile, {
        id: 'steps',
        name: 'Steps',
        subject: '',
        body: [
          { kind: 'paragraph', spans: [{ text: 'One' }] },
          { kind: 'paragraph', spans: [{ text: 'Two' }] },
        ],
      });
      await templates.save('work', { ...lease, id: 'work', name: 'Work' });
      const storage = createSyntheticDrafts(() => 'synthetic-product-account');
      await render(
        <ComposerLayoutContext value={{ size, avoidKeyboard: false, top: 0 }}>
          <App
            drafts={createDrafts(storage.native, registration)}
            mailTemplates={templates}
          />
        </ComposerLayoutContext>,
      );
      await press('New Message');
      const { report, revision } = simulatedPage();
      await report({
        document: [{ kind: 'paragraph', spans: [{ text: 'Hi Tomáš, ' }] }],
        selection: { start: 10, end: 10 },
      });
      // Only the Draft's Profile's templates are offered.
      await waitFor(() => {
        expect(templateGroups()).toStrictEqual([
          [
            ...heading,
            ['Lease confirmation', 'Subject: Lease signing on Thursday', false],
            ['Steps', 'No subject · body only', false],
          ],
          [
            ['New Template from This Message…', undefined, undefined],
            ['Manage Templates…', undefined, undefined],
          ],
        ]);
      });
      await chooseTemplateItem('Lease confirmation');
      expect(lastCommand()).toBe(
        commandScript({
          type: 'replace',
          revision: revision(),
          document: [
            {
              kind: 'paragraph',
              spans: [
                { text: 'Hi Tomáš, ' },
                { text: 'Thursday works', marks: ['bold'] },
              ],
            },
          ],
          selection: { start: 24, end: 24 },
        }),
      );
      // A page that refused the insertion as stale reports its own edit; the Subject stays empty.
      const inserted = revision();
      await report({
        document: [{ kind: 'paragraph', spans: [{ text: 'Hi Tomáš, and' }] }],
      });
      expect(screen.getByLabelText('Subject')).toHaveProp('value', '');
      // The Subject fills once the page reports that the insertion made the edit; another
      // template chosen before that report is not sent.
      await chooseTemplateItem('Lease confirmation');
      const pending = lastCommand();
      await chooseTemplateItem('Steps');
      expect(lastCommand()).toBe(pending);
      await report({
        document: [
          {
            kind: 'paragraph',
            spans: [
              { text: 'Hi Tomáš, ' },
              { text: 'Thursday works', marks: ['bold'] },
            ],
          },
        ],
        replaced: inserted + 1,
      });
      expect(screen.getByLabelText('Subject')).toHaveProp(
        'value',
        'Lease signing on Thursday',
      );
      // The page's Undo of the insertion clears the Subject it gave, and its Redo gives it again.
      await report({
        document: [{ kind: 'paragraph', spans: [{ text: 'Hi Tomáš, and' }] }],
        restored: true,
        replacements: [],
      });
      expect(screen.getByLabelText('Subject')).toHaveProp('value', '');
      await report({
        document: [
          {
            kind: 'paragraph',
            spans: [
              { text: 'Hi Tomáš, ' },
              { text: 'Thursday works', marks: ['bold'] },
            ],
          },
        ],
        restored: true,
        replacements: [inserted + 1],
      });
      expect(screen.getByLabelText('Subject')).toHaveProp(
        'value',
        'Lease signing on Thursday',
      );
      // A Subject cleared while an insertion into a Draft with one waits stays empty, and no
      // other template is inserted meanwhile.
      const filled = revision();
      await chooseTemplateItem('Steps');
      await fireEvent.changeText(screen.getByLabelText('Subject'), '');
      const steps = lastCommand();
      await chooseTemplateItem('Lease confirmation');
      expect(lastCommand()).toBe(steps);
      await report({
        document: [
          {
            kind: 'paragraph',
            spans: [
              { text: 'Hi Tomáš, ' },
              { text: 'Thursday works', marks: ['bold'] },
            ],
          },
          { kind: 'paragraph', spans: [{ text: 'One' }] },
          { kind: 'paragraph', spans: [{ text: 'Two' }] },
        ],
        replaced: filled,
      });
      expect(screen.getByLabelText('Subject')).toHaveProp('value', '');
      // Nor does the page's Undo and Redo of the earlier insertion give it the template's again.
      await report({
        document: [{ kind: 'paragraph', spans: [{ text: 'Hi Tomáš, and' }] }],
        restored: true,
        replacements: [],
      });
      await report({
        document: [
          {
            kind: 'paragraph',
            spans: [
              { text: 'Hi Tomáš, ' },
              { text: 'Thursday works', marks: ['bold'] },
            ],
          },
        ],
        restored: true,
        replacements: [inserted + 1],
      });
      expect(screen.getByLabelText('Subject')).toHaveProp('value', '');
      // A table after the selection stays after the inserted text.
      const table = {
        kind: 'table',
        rows: [[{ blocks: [{ kind: 'paragraph', spans: [{ text: 'Due' }] }] }]],
      } as const;
      await report({
        document: [{ kind: 'paragraph', spans: [{ text: 'Hi' }] }, table],
        selection: { start: 2, end: 2 },
      });
      await chooseTemplateItem('Steps');
      expect(lastSent()).toMatchObject({ type: 'replace' });
      expect(lastCommand()).toContain(
        JSON.stringify([
          { kind: 'paragraph', spans: [{ text: 'Hi' }] },
          { kind: 'paragraph', spans: [{ text: 'One' }] },
          { kind: 'paragraph', spans: [{ text: 'Two' }] },
          table,
        ]),
      );
      // Templates are unavailable while the selection is in a table.
      await report({ table: true });
      expect(templateGroups()?.[0]?.at(-1)).toStrictEqual([
        'Steps',
        'No subject · body only',
        true,
      ]);
    },
  );

  const save = [
    ['New Template from This Message…', undefined, undefined],
    ['Manage Templates…', undefined, undefined],
  ];

  // A Profile without templates keeps Insert Template, with New Template from This Message… and Manage Templates… under it.
  it.each([
    [
      'a template',
      [lease],
      [
        [
          ['Insert Template'],
          ['Lease confirmation', 'Subject: Lease signing on Thursday', true],
        ],
        save,
      ],
    ],
  ] as const)(
    'offers Try Again for templates it cannot read, even while the selection is in a table, then lists %s',
    async (_, stored, listed) => {
      expect.hasAssertions();
      let readable = true;
      const templates = templateStore(() => readable);
      for (const template of stored) {
        await templates.save(defaultProfile, template);
      }
      readable = false;
      const storage = createSyntheticDrafts(() => 'synthetic-product-account');
      await render(
        <ComposerLayoutContext
          value={{ size: 'regular', avoidKeyboard: false, top: 0 }}>
          <App
            drafts={createDrafts(storage.native, registration)}
            mailTemplates={templates}
          />
        </ComposerLayoutContext>,
      );
      await press('New Message');
      const { report } = simulatedPage();
      await report({ table: true });
      await waitFor(() => {
        expect(templateGroups()).toStrictEqual([
          [['Templates unavailable'], ['Try Again', undefined, false]],
          save,
        ]);
      });
      readable = true;
      await chooseTemplateItem('Try Again');
      await waitFor(() => {
        expect(templateGroups()).toStrictEqual(listed);
      });
    },
  );

  it('saves the body the page reported as a template and refuses one with a table', async () => {
    expect.hasAssertions();
    const templates = templateStore();
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    await render(
      <ComposerLayoutContext
        value={{ size: 'compact', avoidKeyboard: true, top: 0 }}>
        <App
          drafts={createDrafts(storage.native, registration)}
          mailTemplates={templates}
        />
      </ComposerLayoutContext>,
    );
    await press('New Message');
    await act(async () => {
      fireEvent.changeText(screen.getByLabelText('Subject'), 'Rent reminder');
    });
    const body = [
      { kind: 'paragraph', spans: [{ text: 'Rent is due', marks: ['bold'] }] },
    ] as const;
    const { report } = simulatedPage();
    await report({ document: body });
    await saveAsTemplate('Rent');
    await waitFor(async () => {
      await expect(templates.templates(defaultProfile)).resolves.toMatchObject([
        { name: 'Rent', subject: 'Rent reminder', body },
      ]);
    });
    const notSaved = jest.spyOn(Alert, 'alert').mockReturnValue(undefined);
    await report({
      document: [
        ...body,
        {
          kind: 'table',
          rows: [
            [{ blocks: [{ kind: 'paragraph', spans: [{ text: 'Due' }] }] }],
          ],
        },
      ],
    });
    await saveAsTemplate();
    expect(notSaved.mock.calls).toStrictEqual([
      [
        'Template not saved',
        expect.stringContaining('table'),
        [{ text: 'OK' }],
      ],
    ]);
    notSaved.mockRestore();
    await expect(templates.templates(defaultProfile)).resolves.toHaveLength(1);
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
    // The current composer's Writing tools; a new message offers no reply to suggest.
    expect(menuGroups('Writing tools')).toStrictEqual([
      [
        ['Generate a Draft…', 'square.and.pencil', undefined],
        ['Rewrite', 'pencil', true],
      ],
      [
        ['Proofread', 'text.badge.checkmark', true],
        ['Break into Paragraphs', 'text.alignleft', true],
      ],
      [
        ['Expand Text', 'arrow.up.and.down.text.horizontal', true],
        ['Shorten Text', 'arrow.down.and.line.horizontal.and.arrow.up', true],
      ],
      [
        ['Make More Friendly', 'face.smiling', true],
        ['Make More Neutral', 'face.dashed', true],
      ],
    ]);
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
    await chooseWritingTool('Suggest a reply to the quoted message');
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
    await chooseClose('Save Draft');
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
    expect(menuGroups('Add files')).toStrictEqual([
      [
        ['Attach File', 'doc', false],
        ['Attach Photo', 'photo', false],
        ['Insert Image', 'photo.on.rectangle', false],
        ['Paste Image', 'doc.on.doc', false],
      ],
      [['Insert Template…', 'doc.on.doc', undefined]],
    ]);
    const pick = async (label: string) => {
      await chooseFrom('Add files', label);
    };
    // The photo goes inline at the page's selection; native code imports it meanwhile.
    storage.holdImports();
    storage.addFile('file:///chart.png', 'chart');
    storage.pickNext('photos', [
      { uri: 'file:///chart.png', name: 'chart.png', type: 'image/png' },
    ]);
    await pick('Insert Image');
    const [chart] = lastAdded().images;
    ok(chart, 'Expected the inline photo');
    const body = (...spans: SemanticDocument[number]['spans']) =>
      [{ kind: 'paragraph', spans }] as const;
    await report({
      document: body({ text: 'Hi ' }, { text: '￼', image: chart }),
      attachments: [],
    });
    await screen.findByLabelText('chart.png, Importing…');
    // Send waits for the file and says so.
    const send = screen.getByRole('button', { name: 'Send' });
    expect(send).toHaveProp(
      'accessibilityHint',
      'Add a recipient to send. “chart.png” is still importing. Wait for it, or remove it, to send.',
    );
    // Command-Return sends nothing while Send waits, as a tap does.
    const freeze = lastFreeze();
    await commandReturn(false);
    expect(lastFreeze()).toBe(freeze);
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
    await pick('Attach File');
    const attached = lastAdded();
    const [plan] = attached.attachments;
    ok(plan, 'Expected the attached file');
    // Long-pressing the image offers Attach Instead, and VoiceOver offers it as an action.
    const chip = screen.getByLabelText(/^chart\.png, /u);
    // Its sizes are page edits too.
    await choose(chip, 'Large');
    const resized = lastCommand();
    await choose(chip, 'Attach Instead');
    const converted = lastSent();
    await act(async () => {
      await fireEvent(chip, 'accessibilityAction', {
        nativeEvent: { actionName: 'convert' },
      });
    });
    expect(lastSent()).toStrictEqual(converted);
    // A paste carrying images is read from the pasteboard by native code.
    storage.addFile('file:///pasted.png', 'pasted');
    storage.pickNext('paste', [
      { uri: 'file:///pasted.png', name: 'Pasted image', type: 'image/png' },
    ]);
    await act(async () => {
      await fireEvent(screen.getByTestId('message-webview'), 'message', {
        nativeEvent: { data: '{"type":"paste"}' },
      });
    });
    const pasted = lastAdded();
    // Native code cannot read files dropped on the page here, so a drop adds nothing.
    storage.addFile('file:///scan.png', 'scan');
    storage.pickNext('drop', [
      { uri: 'file:///scan.png', name: 'scan.png', type: 'image/png' },
    ]);
    const beforeDrop = lastSent();
    await act(async () => {
      await fireEvent(screen.getByTestId('message-webview'), 'message', {
        nativeEvent: { data: '{"type":"drop"}' },
      });
    });
    expect(lastSent()).toStrictEqual(beforeDrop);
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
    await chooseClose('Save Draft');
    expect({
      attached: attached.images,
      converted,
      resized,
      pasted: pasted.images.map(({ name }) => name),
      removed,
      stored: draftsOf(drafts.getSnapshot())[0],
    }).toMatchObject({
      attached: [],
      converted: { type: 'convert', id: chart.id },
      resized: commandScript({ type: 'resize', id: chart.id, width: 1024 }),
      pasted: ['Pasted image'],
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

  it('cancels imports, shows damaged bytes and completes an import after Save Draft', async () => {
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
      await chooseFrom('Add files', 'Insert Image');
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
    await chooseClose('Save Draft');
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
    await chooseFrom('Add files', 'Insert Image');
    const [chart] = lastAdded().images;
    ok(chart, 'Expected the inline photo');
    await report({
      document: [
        { kind: 'paragraph', spans: [{ text: '\uFFFC', image: chart }] },
      ],
      attachments: [],
    });
    await chooseClose('Save Draft');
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
    await chooseFrom('Add files', 'Insert Image');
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
    // A Cancel queued before React disables the row arrives after Save has started.
    const queued: (event: object) => void = cancel.props.onClick;
    const save = queuedChoice('Close', 'Save Draft');
    await act(async () => {
      save();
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

  it.each(['compact', 'regular'] as const)(
    'keeps the Authorization Needed banner under From in a %s window, among the notices at an accessibility text size',
    async (size) => {
      expect.hasAssertions();
      const storage = createSyntheticDrafts(() => 'synthetic-product-account');
      const drafts = createDrafts(storage.native, registration);
      await drafts.load();
      await drafts.create({ id: alex, address: 'alex@example.invalid' });
      // The mailbox needs sign-in only after the Draft is made, which it would refuse.
      const signedOut = {
        ...registration,
        getSnapshot: () => ({
          ...registration.getSnapshot(),
          snapshot: {
            ...registration.getSnapshot().snapshot,
            mailboxes: JSON.stringify([
              {
                id: alex,
                address: 'alex@example.invalid',
                state: 'authorization',
              },
            ]),
          },
        }),
      };
      const authorizeMailbox = jest.fn(() => Promise.resolve());
      const ui = (account: typeof registration) => (
        <ComposerLayoutContext value={{ size, avoidKeyboard: false, top: 0 }}>
          <App
            drafts={drafts}
            account={account}
            authorizeMailbox={authorizeMailbox}
          />
        </ComposerLayoutContext>
      );
      const reason =
        'Gmail needs you to sign in again before this address can send.';
      const window = Dimensions.get('window');
      // Jest's window reports fontScale 2, an accessibility text size.
      Dimensions.set({ window: { ...window, fontScale: 1 } });
      try {
        const app = await render(ui(signedOut));
        await press(/^Draft\./u);
        const { report } = simulatedPage();
        await screen.findByTestId('message-webview');
        await report({});
        // At the default text size the banner stays in view under From, and only there.
        expect(screen.getAllByText(reason)).toHaveLength(1);
        expect(scrollViewOf(screen.getByText(reason))).toBeUndefined();
        await press('Sign In…');
        expect(authorizeMailbox).toHaveBeenCalledWith(alex);
        // At an accessibility text size it scrolls with the Draft among the notices instead.
        await act(async () => {
          Dimensions.set({ window });
        });
        expect(screen.getAllByText(reason)).toHaveLength(1);
        expect(scrollViewOf(screen.getByText(reason))).toBeDefined();
        // Signed in again, the banner goes.
        await app.rerender(ui(registration));
        expect(screen.queryByText(reason)).toBeNull();
      } finally {
        Dimensions.set({ window });
      }
    },
  );

  it("starts a Draft with its From identity's signature after the page body and follows From changes", async () => {
    expect.hasAssertions();
    injectedScripts.length = 0;
    const platform = jest.replaceProperty(
      jest.requireActual<{ ipad: boolean }>('../src/inbox-styles.ts'),
      'ipad',
      true,
    );
    try {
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
      await screen.findByTestId('message-webview');
      await report({});
      // S1: the signature follows the page body under a caption naming its identity.
      const first = screen.getByLabelText('Signature for alex@example.invalid');
      expect(first).toHaveTextContent('Alex Morgan');
      // The page ends where it reports its last line does, so the signature follows that line; on
      // iPhone a short page, as one a regular window left, still ends its last line 122pt down.
      const webview = screen.getByTestId('message-webview');
      await act(async () => {
        await fireEvent(webview, 'message', {
          nativeEvent: { data: JSON.stringify({ type: 'height', height: 60 }) },
        });
      });
      expect(StyleSheet.flatten(webview.parent?.props.style)).toMatchObject({
        flexBasis: 135,
      });
      // A signature holds no Inline Image, so Insert Image waits until it loses the caret.
      const insertImage = () => menuGroups('Add files')?.[0]?.[2];
      await fireEvent(first, 'focus');
      expect(insertImage()).toStrictEqual([
        'Insert Image',
        'photo.on.rectangle',
        true,
      ]);
      await fireEvent(first, 'blur');
      expect(insertImage()).toStrictEqual([
        'Insert Image',
        'photo.on.rectangle',
        false,
      ]);
      // S2: changing From swaps an unedited signature.
      await chooseFrom(
        'Send from alex@example.invalid',
        'Send from other@example.invalid',
      );
      const signature = screen.getByLabelText(
        'Signature for other@example.invalid',
      );
      expect(signature).toHaveTextContent('Other Person');
      // On iPad, Shift-Tab in the signature returns to the page body.
      const keys = arrowKeysAround(signature);
      expect(keys.props).toMatchObject({ backTab: true, undo: false });
      await act(async () => {
        keys.props.onTab({ nativeEvent: { shift: true } });
      });
      expect(lastCommand()).toBe(commandScript({ type: 'focus' }));
      // S3: an edited signature stays through a From change, which offers the identity's instead.
      await fireEvent.changeText(signature, 'Other');
      expect(screen.getByLabelText('Edited signature')).toBeOnTheScreen();
      expect(screen.queryByText(signatureKept)).not.toBeOnTheScreen();
      await chooseFrom(
        'Send from other@example.invalid',
        'Send from alex@example.invalid',
      );
      expect(screen.getByText(signatureKept)).toBeOnTheScreen();
      expect(screen.getByLabelText('Edited signature')).toHaveTextContent(
        'Other',
      );
      await press('Replace Signature');
      expect(screen.queryByText(signatureKept)).not.toBeOnTheScreen();
      expect(
        screen.getByLabelText('Signature for alex@example.invalid'),
      ).toHaveTextContent('Alex Morgan');
      // A page body edit keeps the signature, and Save Draft stores both.
      await typed('Hello');
      await chooseClose('Save Draft');
      const [saved] = draftsOf(drafts.getSnapshot());
      expect(saved?.body).toStrictEqual([
        { kind: 'paragraph', spans: [{ text: 'Hello' }] },
      ]);
      expect(saved?.signature).toStrictEqual(typedBody('Alex Morgan'));
      expect(saved?.from).toBe('alex@example.invalid');
    } finally {
      platform.restore();
    }
  });
});
