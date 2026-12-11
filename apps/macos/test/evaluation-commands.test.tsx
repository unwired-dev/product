import { createDrafts, draftsOf } from '@private-email/mail-core/drafts';
import { createMailboxes } from '@private-email/mail-core/mailboxes';
import { createOutbox } from '@private-email/mail-core/outbox';
import { createSyntheticDrafts } from '@private-email/mail-core/testing/drafts';
import {
  createSyntheticGmail,
  syntheticConnections,
} from '@private-email/mail-core/testing/gmail-mailbox';
import {
  act,
  fireEvent,
  render,
  screen,
  waitFor,
  within,
} from '@testing-library/react-native';

import { CommandBar, CommandPaletteProvider } from '../src/command-palette.tsx';
import { App, alex, registration } from './evaluation-app.tsx';
import { lastAdded, press, simulatedPage } from './evaluation-page.ts';
import { chooseMenuItem, menuItems } from './native-menu.ts';

// What a `registration-draft-editor` build substitutes; the page itself runs only in WebKit.
// oxlint-disable-next-line vitest/prefer-import-in-mock -- Jest requires a module name, not a dynamic import.
jest.mock('@private-email/draft-editor/page', () => ({
  editorPage: '<!doctype html><title>Tiptap evaluation page</title>',
}));

const discardQuestion = 'Discard this Draft? It is deleted from this device.';

// A New Message in the page composer of a window with a Command Palette, once the page is ready.
// With `sending`, Send queues in an Outbox of Alex's Gmail, which the caller disposes, rather
// than being refused.
async function compose(sending = false) {
  const storage = createSyntheticDrafts(() => 'synthetic-product-account');
  const drafts = createDrafts(storage.native, registration);
  let outbox: ReturnType<typeof createOutbox> | undefined = undefined;
  if (sending) {
    const mailboxes = createMailboxes(
      syntheticConnections({ [alex]: createSyntheticGmail({ messages: 1 }) }),
      registration,
    );
    await mailboxes.load();
    outbox = createOutbox({
      drafts,
      mailboxes,
      registration: { ...registration, resume: () => Promise.resolve() },
      claims: storage.delivery,
    });
  }
  await render(
    <CommandPaletteProvider windowId="composer">
      <CommandBar />
      <App
        drafts={drafts}
        {...(outbox === undefined ? {} : { outbox })}
      />
    </CommandPaletteProvider>,
  );
  await press('New Message');
  await simulatedPage().report({});
  return { storage, drafts, outbox };
}

// Adds a recipient in To, which Send needs.
const addRecipient = async () => {
  await act(async () => {
    fireEvent.changeText(screen.getByLabelText('To'), 'sam@example.invalid');
    fireEvent(screen.getByLabelText('To'), 'submitEditing');
  });
};

const openPalette = async () => {
  await press('Open Command Palette');
  return within(screen.getByTestId('command-palette'));
};
const draftTitles = new Set([
  'Send, Command Return',
  'Attach File…',
  'Add Cc and Bcc',
  'Discard Draft',
]);
// The palette's Draft commands, which come before every other section's.
const draftCommands = (palette: ReturnType<typeof within>) => {
  const titles = palette
    .getAllByRole('button')
    .map((item) => String(item.props.accessibilityLabel));
  const others = titles.findIndex((title) => !draftTitles.has(title));
  return others === -1 ? titles : titles.slice(0, others);
};
const run = async (palette: ReturnType<typeof within>, name: string) => {
  await act(async () => {
    await fireEvent.press(palette.getByRole('button', { name }));
  });
};

describe('the Tiptap evaluation composer’s Draft commands', () => {
  it('discards from the Compose actions menu after asking', async () => {
    expect.hasAssertions();
    const { drafts } = await compose();
    await simulatedPage().typed('Never mind');
    await press('Compose actions');
    expect(menuItems()).toMatchObject([
      { title: 'Discard', destructive: true, disabled: false },
    ]);
    await chooseMenuItem('Discard');
    expect(
      screen.getByRole('alert', { name: discardQuestion }),
    ).toBeOnTheScreen();
    await press('Discard Draft');
    expect(screen.queryByTestId('message-webview')).toBeNull();
    expect(draftsOf(drafts.getSnapshot())).toStrictEqual([]);
  });

  it('keeps the Draft open when Discard’s question is answered with Keep Editing', async () => {
    expect.hasAssertions();
    const { drafts } = await compose();
    await press('Compose actions');
    await chooseMenuItem('Discard');
    await press('Keep Editing');
    expect(screen.queryByRole('alert', { name: discardQuestion })).toBeNull();
    expect(screen.getByTestId('message-webview')).toBeOnTheScreen();
    expect(draftsOf(drafts.getSnapshot())).toHaveLength(1);
  });

  it('lists the Draft’s commands first in the Command Palette and offers Add Cc and Bcc until they show', async () => {
    expect.hasAssertions();
    const { outbox } = await compose(true);
    try {
      let palette = await openPalette();
      expect(
        palette
          .getAllByRole('header')
          .map((item) => String(item.props.accessibilityLabel))[0],
      ).toBe('Draft');
      // Send waits for a recipient, as the Send button does (#3909).
      expect(draftCommands(palette)).toStrictEqual([
        'Attach File…',
        'Add Cc and Bcc',
        'Discard Draft',
      ]);
      expect(screen.queryByLabelText('Cc')).toBeNull();
      await run(palette, 'Add Cc and Bcc');
      expect(screen.getByLabelText('Cc')).toBeOnTheScreen();
      await addRecipient();
      palette = await openPalette();
      expect(draftCommands(palette)).toStrictEqual([
        'Send, Command Return',
        'Attach File…',
        'Discard Draft',
      ]);
    } finally {
      outbox?.dispose();
    }
  });

  it('attaches and sends from the Command Palette with the controls’ handlers', async () => {
    expect.hasAssertions();
    const { storage, drafts, outbox } = await compose(true);
    try {
      // Attach File… adds the chosen file as an Attachment through the page.
      storage.addFile('file:///plan.pdf', 'plan');
      storage.pickNext('files', [
        { uri: 'file:///plan.pdf', name: 'plan.pdf', type: 'application/pdf' },
      ]);
      await run(await openPalette(), 'Attach File…');
      expect(lastAdded()).toMatchObject({
        images: [],
        attachments: [{ name: 'plan.pdf' }],
      });
      // Send queues the shown version in the Undo Send Window, as the Send button does.
      await simulatedPage().typed('Hello');
      await addRecipient();
      await run(await openPalette(), 'Send, Command Return');
      await simulatedPage().report({ frozen: true, undo: false });
      await waitFor(() => {
        expect(screen.queryByTestId('message-webview')).toBeNull();
      });
      expect(drafts.getOutbox()).toStrictEqual([
        expect.objectContaining({
          state: 'waiting',
          draft: expect.objectContaining({
            body: [{ kind: 'paragraph', spans: [{ text: 'Hello' }] }],
          }),
        }),
      ]);
    } finally {
      outbox?.dispose();
    }
  });

  it('asks before Discard Draft from the Command Palette deletes the Draft', async () => {
    expect.hasAssertions();
    const { drafts } = await compose();
    await run(await openPalette(), 'Discard Draft');
    expect(
      screen.getByRole('alert', { name: discardQuestion }),
    ).toBeOnTheScreen();
    await press('Discard Draft');
    expect(screen.queryByTestId('message-webview')).toBeNull();
    expect(draftsOf(drafts.getSnapshot())).toStrictEqual([]);
  });

  it('offers to try discarding again when storage rejects the confirmed Discard', async () => {
    expect.hasAssertions();
    const { drafts } = await compose();
    jest
      .spyOn(drafts, 'discard')
      .mockRejectedValueOnce(new Error('Storage refused'));
    await press('Compose actions');
    await chooseMenuItem('Discard');
    await press('Discard Draft');
    expect(
      screen.getByText(
        'This Draft wasn’t discarded, so it stays open. Choose Try again to discard it, or keep editing.',
      ),
    ).toBeOnTheScreen();
    await press('Try Again');
    expect(screen.queryByTestId('message-webview')).toBeNull();
    expect(draftsOf(drafts.getSnapshot())).toStrictEqual([]);
  });
});
