import { ok } from 'node:assert/strict';

import type {
  Table,
  TableDocument,
} from '@private-email/mail-core/semantic-document';

import { commandScript } from '@private-email/draft-editor/messages';
import { createDrafts, draftsOf } from '@private-email/mail-core/drafts';
import { createMailboxes } from '@private-email/mail-core/mailboxes';
import { createOutbox } from '@private-email/mail-core/outbox';
import { createSyntheticDrafts } from '@private-email/mail-core/testing/drafts';
import {
  createSyntheticGmail,
  syntheticConnections,
} from '@private-email/mail-core/testing/gmail-mailbox';
import {
  createMockMailSession,
  syntheticRewrite,
} from '@private-email/mail-core/testing/mock-session';
import { act, fireEvent, render, screen } from '@testing-library/react-native';

import { ComposerLayoutContext } from '../src/composer.tsx';
import { AssistanceContext } from '../src/message-summary.tsx';
import { TranslationContext } from '../src/translation.tsx';
import { App, alex, registration } from './evaluation-app.tsx';
import { lastCommand, press, simulatedPage } from './evaluation-page.ts';
import { injectedScripts } from './webview.tsx';
import { chooseWritingTool, writingToolChoice } from './writing-tools.ts';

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

const paragraph = (text: string) =>
  ({ kind: 'paragraph', spans: [{ text }] }) as const;
const cell = (text: string) => ({ blocks: [paragraph(text)] }) as const;
const rota = (day: string): Table => ({
  kind: 'table',
  rows: [
    [
      { ...cell('Item'), header: true },
      { ...cell('Date'), header: true },
    ],
    [cell('Keys'), cell(day)],
  ],
});
// A table the page shows but does not edit.
const ragged: Table = {
  kind: 'table',
  rows: [[cell('a'), cell('b')], [cell('c')]],
};
const body: TableDocument = [
  paragraph('Plan'),
  rota('1 Dec'),
  paragraph('meet friday'),
  ragged,
];

// A stored Draft holding `body`.
const storedDraft = async () => {
  const storage = createSyntheticDrafts(() => 'synthetic-product-account');
  const drafts = createDrafts(storage.native, registration);
  await drafts.load();
  await drafts.create({ id: alex, address: 'alex@example.invalid' });
  const [created] = draftsOf(drafts.getSnapshot());
  ok(created, 'Expected the created Draft');
  await drafts.update(
    { ...created, to: [{ address: 'sam@example.invalid' }], body },
    created,
  );
  return { drafts, storage };
};
// Opens the stored Draft and waits until its page is ready.
const openDraft = async (
  drafts: ReturnType<typeof createDrafts>,
  {
    size = 'compact',
    outbox,
    rewrite = () => Promise.resolve(syntheticRewrite),
  }: Readonly<{
    size?: 'compact' | 'regular';
    outbox?: ReturnType<typeof createOutbox>;
    rewrite?: () => Promise<string>;
  }> = {},
) => {
  const mock = createMockMailSession('open-read-relaunch');
  injectedScripts.length = 0;
  const app = await render(
    <ComposerLayoutContext
      value={{ size, avoidKeyboard: size === 'compact', top: 0 }}>
      <AssistanceContext value={{ ...mock.assistance, rewrite }}>
        <TranslationContext value={mock.translation}>
          <App
            drafts={drafts}
            {...(outbox === undefined ? {} : { outbox })}
          />
        </TranslationContext>
      </AssistanceContext>
    </ComposerLayoutContext>,
  );
  await press(/^Draft\./u);
  const page = simulatedPage();
  await page.report({});
  return { app, page };
};
const opened = (): unknown =>
  screen.getByTestId('message-webview').props
    .injectedJavaScriptBeforeContentLoaded;
const replaced = (revision: number, document: TableDocument, caret: number) =>
  commandScript({
    type: 'replace',
    revision,
    document,
    selection: { start: caret, end: caret },
  });

describe('tables in the Tiptap evaluation composer', () => {
  it('opens a Draft with its tables, saves the page’s edits in them and reopens them', async () => {
    expect.hasAssertions();
    const { drafts, storage } = await storedDraft();
    const { app, page } = await openDraft(drafts);
    expect(opened()).toContain(JSON.stringify(body));
    // An edit in a cell, with a table deleted and its deletion undone.
    const edited = [
      paragraph('Plan'),
      rota('2 Dec'),
      ...body.slice(2),
    ] as const;
    await page.report({ document: edited, table: true });
    await page.report({ document: [paragraph('Plan'), ...body.slice(2)] });
    await page.report({ document: edited, table: true });
    await press('Close');
    await press('Save Draft');
    await app.unmount();
    const reopened = createDrafts(storage.native, registration);
    await reopened.load();
    expect(draftsOf(reopened.getSnapshot())[0]?.body).toStrictEqual(edited);
    await render(<App drafts={reopened} />);
    await press(/^Draft\./u);
    expect(opened()).toContain(JSON.stringify(edited));
  });

  it('stores a deleted table as deleted', async () => {
    expect.hasAssertions();
    const { drafts } = await storedDraft();
    const { page } = await openDraft(drafts);
    const left = [paragraph('Plan'), ...body.slice(2)] as const;
    await page.report({ document: left });
    await press('Close');
    await press('Save Draft');
    expect(draftsOf(drafts.getSnapshot())[0]?.body).toStrictEqual(left);
  });

  it('queues the edited tables on Send', async () => {
    expect.hasAssertions();
    const { drafts, storage } = await storedDraft();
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
      const { page } = await openDraft(drafts, { outbox });
      const edited = [
        paragraph('Plan'),
        rota('2 Dec'),
        ...body.slice(2),
      ] as const;
      await page.report({ document: edited, table: true });
      await press('Send');
      expect(drafts.getOutbox().map(({ draft }) => draft.body)).toStrictEqual([
        edited,
      ]);
    } finally {
      outbox.dispose();
    }
  });

  it('rewrites text and edits a link around the tables, leaving them in place', async () => {
    expect.hasAssertions();
    const { drafts } = await storedDraft();
    const { page } = await openDraft(drafts);
    await page.report({ selection: { start: 5, end: 16 } });
    await chooseWritingTool('Rewrite the selected text');
    await screen.findByText(syntheticRewrite);
    await press(
      'Replace your text with this rewrite, including its changed details',
    );
    expect(lastCommand()).toBe(
      replaced(
        page.revision(),
        [paragraph('Plan'), rota('1 Dec'), paragraph(syntheticRewrite), ragged],
        5 + syntheticRewrite.length,
      ),
    );
    const link = 'https://docs.example.invalid/plan';
    const linked = (text: string) =>
      ({ kind: 'paragraph', spans: [{ text, link }] }) as const;
    await page.report({
      document: [paragraph('Plan'), rota('1 Dec'), linked('lease'), ragged],
      selection: { start: 7, end: 7 },
    });
    await press('Format');
    await press('Edit Link');
    await fireEvent.changeText(screen.getByLabelText('Text'), 'the lease');
    await press('Apply');
    expect(lastCommand()).toBe(
      replaced(
        page.revision(),
        [paragraph('Plan'), rota('1 Dec'), linked('the lease'), ragged],
        14,
      ),
    );
  });

  it('keeps a rewrite that repeats its first line on that line’s side of the table', async () => {
    expect.hasAssertions();
    const { drafts } = await storedDraft();
    const rewrite = 'Plan\nConfirm supplies.';
    const { page } = await openDraft(drafts, {
      rewrite: () => Promise.resolve(rewrite),
    });
    await page.report({ selection: { start: 0, end: 4 } });
    await chooseWritingTool('Rewrite the selected text');
    await screen.findByText(rewrite);
    await press(/^Replace your text with this rewrite/u);
    expect(lastCommand()).toBe(
      replaced(
        page.revision(),
        [paragraph('Plan'), paragraph('Confirm supplies.'), ...body.slice(1)],
        rewrite.length,
      ),
    );
  });

  it.each([
    ['compact', ['Format']],
    ['regular', []],
  ] as const)(
    'offers no Link control or Writing tools while the selection is in a table on %s',
    async (size, controls) => {
      expect.hasAssertions();
      const { drafts } = await storedDraft();
      const { page } = await openDraft(drafts, { size });
      const link = 'https://docs.example.invalid/plan';
      await page.report({
        document: [
          { kind: 'paragraph', spans: [{ text: 'Plan', link }] },
          ...body.slice(1),
        ],
        selection: { start: 4, end: 4 },
      });
      const enabled = (name: string) =>
        screen.getByRole('button', { name }).props.accessibilityState
          ?.disabled !== true;
      const toolsAround = enabled('Writing tools');
      const rewrite = writingToolChoice('Rewrite the message body');
      // The caret moves into a cell before the open menu's choice arrives.
      await page.report({ selection: { start: 4, end: 4 }, table: true });
      const toolsInTable = enabled('Writing tools');
      const before = injectedScripts.length;
      await act(async () => {
        rewrite();
      });
      expect(screen.queryByText(syntheticRewrite)).toBeNull();
      expect(injectedScripts.slice(before)).toStrictEqual([]);
      // Marks and block kinds still reach the page.
      for (const control of controls) {
        await press(control);
      }
      await press('Bold');
      expect(lastCommand()).toBe(commandScript({ type: 'mark', mark: 'bold' }));
      const linkInTable = enabled('Edit Link');
      await page.report({ selection: { start: 4, end: 4 } });
      expect([
        toolsAround,
        toolsInTable,
        linkInTable,
        enabled('Edit Link'),
      ]).toStrictEqual([true, false, false, true]);
    },
  );

  it('closes the Slash Command Menu when the caret moves into a table, where it stays closed', async () => {
    expect.hasAssertions();
    const { drafts } = await storedDraft();
    const { page } = await openDraft(drafts);
    const caret = { top: 30, bottom: 52, left: 16 };
    const slash = [paragraph('/'), ...body.slice(1)] as const;
    const at = { start: 1, end: 1 };
    const menu = () => screen.queryByLabelText('Slash commands');
    const key = async (name: string) => {
      await act(async () => {
        await fireEvent(screen.getByTestId('message-webview'), 'message', {
          nativeEvent: { data: JSON.stringify({ type: 'key', key: name }) },
        });
      });
    };
    await page.report({
      document: [{ kind: 'paragraph', spans: [] }, ...body.slice(1)],
    });
    await page.report({ document: slash, selection: at, caret });
    const shown = menu() !== null;
    // The cell reports the offset before its table, where the query still is.
    await page.report({ selection: at, table: true });
    const inTable = menu();
    await page.report({
      document: [paragraph('/'), rota('/'), ...body.slice(2)],
      selection: at,
      table: true,
    });
    expect([shown, inTable, menu(), lastCommand()]).toStrictEqual([
      true,
      null,
      null,
      commandScript({ type: 'menu', open: false }),
    ]);
    await key('Enter');
    expect(lastCommand()).toBe(commandScript({ type: 'menu', open: false }));
  });

  it('applies a Slash Command Menu choice around the tables', async () => {
    expect.hasAssertions();
    const { drafts } = await storedDraft();
    const { page } = await openDraft(drafts);
    const caret = { top: 30, bottom: 52, left: 16 };
    await page.report({
      document: [
        paragraph('Plan'),
        rota('1 Dec'),
        { kind: 'paragraph', spans: [] },
        ragged,
      ],
      selection: { start: 5, end: 5 },
    });
    await page.report({
      document: [paragraph('Plan'), rota('1 Dec'), paragraph('/'), ragged],
      selection: { start: 6, end: 6 },
      caret,
    });
    await press('Heading 1');
    expect(lastCommand()).toBe(commandScript({ type: 'menu', open: false }));
    expect(injectedScripts).toContain(
      replaced(
        page.revision(),
        [
          paragraph('Plan'),
          rota('1 Dec'),
          { kind: 'heading1', spans: [] },
          ragged,
        ],
        5,
      ),
    );
  });
});
