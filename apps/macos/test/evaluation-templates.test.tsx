import type { Table } from '@private-email/mail-core/semantic-document';

import { commandScript } from '@private-email/draft-editor/messages';
import { createDrafts } from '@private-email/mail-core/drafts';
import { defaultProfile } from '@private-email/mail-core/registration';
import { createSyntheticDrafts } from '@private-email/mail-core/testing/drafts';
import {
  act,
  fireEvent,
  render,
  screen,
  waitFor,
} from '@testing-library/react-native';

import { templateStorage } from './document-storage.ts';
import { App, registration } from './evaluation-app.tsx';
import { press, simulatedPage } from './evaluation-page.ts';
import { chooseSheetButton, sheetShown } from './native-alert.ts';
import { chooseMenuItem, menuSections } from './native-menu.ts';
import { injectedScripts } from './webview.tsx';

// What a `registration-draft-editor` build substitutes; the page itself runs only in WebKit.
// oxlint-disable-next-line vitest/prefer-import-in-mock -- Jest requires a module name, not a dynamic import.
jest.mock('@private-email/draft-editor/page', () => ({
  editorPage: '<!doctype html><title>Tiptap evaluation page</title>',
}));

const paragraph = (text: string) =>
  ({ kind: 'paragraph', spans: [{ text }] }) as const;
const lease = {
  id: 'lease',
  name: 'Lease confirmation',
  subject: 'Lease signing on Thursday',
  body: [
    { kind: 'paragraph', spans: [{ text: 'Thursday works', marks: ['bold'] }] },
  ],
} as const;
const greeting = paragraph('Hi Tomáš, see you');
const inserted = {
  kind: 'paragraph',
  spans: [
    { text: 'Hi Tomáš, ' },
    { text: 'Thursday works', marks: ['bold'] },
    { text: 'see you' },
  ],
} as const;
const rota: Table = {
  kind: 'table',
  rows: [[{ blocks: [paragraph('Keys')] }]],
};

// A New Message in the page composer, beside Mail Template storage holding `lease` and a body-only
// template for the default Profile, one for another Profile, and any `more` for the default Profile.
async function compose(
  more: ReadonlyArray<
    Parameters<ReturnType<typeof templateStorage>['store']['save']>[1]
  > = [],
) {
  const templates = templateStorage(registration);
  for (const each of more) {
    await templates.store.save(defaultProfile, each);
  }
  await templates.store.save(defaultProfile, lease);
  await templates.store.save(defaultProfile, {
    ...lease,
    id: 'address',
    name: 'Shipping address',
    subject: '',
  });
  await templates.store.save('work', { ...lease, id: 'work', name: 'Work' });
  const storage = createSyntheticDrafts(() => 'synthetic-product-account');
  await render(
    <App
      drafts={createDrafts(storage.native, registration)}
      mailTemplates={templates.store}
    />,
  );
  await press('New Message');
  const page = simulatedPage();
  await page.report({});
  // The format bar reads its templates once it shows.
  await act(async () => {
    await templates.store.templates(defaultProfile);
  });
  return { ...page, templates };
}

const subject = () => screen.getByLabelText('Subject');
// The replacements the host sent its page.
const replacements = () =>
  injectedScripts.filter((each) => each.includes('"type":"replace"'));

describe('the Tiptap evaluation composer’s Templates', () => {
  it('inserts a template after the page’s selection as one page edit and fills an empty Subject once the page made it', async () => {
    expect.hasAssertions();
    injectedScripts.length = 0;
    const { report, revision } = await compose();
    await report({
      document: [greeting],
      selection: { start: 10, end: 10 },
    });
    // Only the Draft's Profile's templates are offered, as in the current composer.
    await press('Templates');
    expect(menuSections()).toStrictEqual([
      {
        items: [
          {
            id: 'heading',
            title: 'Insert Template',
            disabled: true,
            header: true,
          },
          {
            id: 'template-lease',
            title: 'Lease confirmation',
            subtitle: 'Subject: Lease signing on Thursday',
          },
          {
            id: 'template-address',
            title: 'Shipping address',
            subtitle: 'No subject · body only',
          },
        ],
      },
      {
        items: [
          { id: 'save', title: 'New Template from This Message…' },
          { id: 'manage', title: 'Manage Templates…' },
        ],
      },
    ]);
    await chooseMenuItem('Lease confirmation');
    const replace = commandScript({
      type: 'replace',
      revision: revision(),
      document: [inserted],
      selection: { start: 24, end: 24 },
    });
    expect(subject()).toHaveProp('value', '');

    // Another template chosen before the page's report is not inserted.
    await press('Templates');
    await chooseMenuItem('Shipping address');
    expect(replacements()).toStrictEqual([replace]);

    await report({
      document: [inserted],
      selection: { start: 24, end: 24 },
      replaced: revision(),
    });
    expect(subject()).toHaveProp('value', 'Lease signing on Thursday');
  });

  it('clears the Subject a template gave on the page’s Undo of its insertion, gives it again on Redo, and keeps a Subject edited by hand since', async () => {
    expect.hasAssertions();
    injectedScripts.length = 0;
    const { report, revision } = await compose();
    await report({
      document: [greeting],
      selection: { start: 10, end: 10 },
    });
    await press('Templates');
    await chooseMenuItem('Lease confirmation');
    const insertion = revision();
    await report({
      document: [inserted],
      selection: { start: 24, end: 24 },
      replaced: insertion,
    });
    expect(subject()).toHaveProp('value', 'Lease signing on Thursday');
    await report({ document: [greeting], restored: true, replacements: [] });
    expect(subject()).toHaveProp('value', '');
    await report({
      document: [inserted],
      restored: true,
      replacements: [insertion],
    });
    expect(subject()).toHaveProp('value', 'Lease signing on Thursday');
    // A Subject cleared by hand stays empty through the next Undo and Redo.
    await act(async () => {
      fireEvent.changeText(subject(), '');
    });
    await report({ document: [greeting], restored: true, replacements: [] });
    await report({
      document: [inserted],
      restored: true,
      replacements: [insertion],
    });
    expect(subject()).toHaveProp('value', '');
  });

  it('keeps the Subject a Draft has', async () => {
    expect.hasAssertions();
    injectedScripts.length = 0;
    const { report, typed, revision } = await compose();
    await act(async () => {
      fireEvent.changeText(subject(), 'Keys');
    });
    await typed('Hi');
    await press('Templates');
    await chooseMenuItem('Lease confirmation');
    expect(replacements()).toHaveLength(1);
    await report({ document: [paragraph('Hi')], replaced: revision() });
    expect(subject()).toHaveProp('value', 'Keys');
  });

  it('changes nothing when the page refuses the insertion as stale', async () => {
    expect.hasAssertions();
    injectedScripts.length = 0;
    const { report, typed, revision } = await compose();
    await typed('Hi');
    await press('Templates');
    await chooseMenuItem('Lease confirmation');
    // Typing reached the page first, so it refused the replacement made from the older revision.
    await report({ document: [paragraph('Hi!')] });
    expect(subject()).toHaveProp('value', '');
    // The next template goes in, from the revision the page reported.
    await press('Templates');
    await chooseMenuItem('Lease confirmation');
    expect(replacements()).toHaveLength(2);
    expect(replacements().at(-1)).toContain(`"revision":${revision()}`);
    await report({ document: [paragraph('Hi!')], replaced: revision() });
    expect(subject()).toHaveProp('value', 'Lease signing on Thursday');
  });

  it('waits for another replacement’s report, which the page could not tell from the insertion’s', async () => {
    expect.hasAssertions();
    injectedScripts.length = 0;
    const { report, revision } = await compose();
    const linked = [
      {
        kind: 'paragraph',
        spans: [{ text: 'lease', link: 'https://docs.example.invalid' }],
      },
    ] as const;
    await report({ document: linked, selection: { start: 2, end: 2 } });
    await press('Edit Link');
    await press('Remove Link');
    // The page would refuse an insertion made from the revision the link edit replaces.
    await press('Templates');
    await chooseMenuItem('Lease confirmation');
    expect(replacements()).toHaveLength(1);
    await report({
      document: [paragraph('lease')],
      selection: { start: 2, end: 2 },
      replaced: revision(),
    });
    expect(subject()).toHaveProp('value', '');
    await press('Templates');
    await chooseMenuItem('Lease confirmation');
    expect(replacements()).toHaveLength(2);
  });

  it('does not open the Slash Command Menu for a template that inserts a /', async () => {
    expect.hasAssertions();
    const { report, revision } = await compose([
      {
        ...lease,
        id: 'slash',
        name: 'Slash',
        subject: '',
        body: [paragraph('/')],
      },
    ]);
    await press('Templates');
    await chooseMenuItem('Slash');
    await report({
      document: [paragraph('/')],
      selection: { start: 1, end: 1 },
      caret: { top: 30, bottom: 52, left: 16 },
      replaced: revision(),
    });
    expect(screen.queryByLabelText('Slash commands')).toBeNull();
  });

  it('is unavailable while the selection is in a table', async () => {
    expect.hasAssertions();
    const { report } = await compose();
    await report({ document: [greeting, rota], table: true });
    expect(screen.getByRole('button', { name: 'Templates' })).toBeDisabled();
    await report({ selection: { start: 0, end: 0 } });
    expect(screen.getByRole('button', { name: 'Templates' })).toBeEnabled();
  });

  it('saves the Draft as the page reported it, and refuses one with a table', async () => {
    expect.hasAssertions();
    const { report, templates } = await compose();
    await act(async () => {
      fireEvent.changeText(subject(), 'Rent reminder');
    });
    await report({ document: [paragraph('Rent is due')] });
    await press('Templates');
    await chooseMenuItem('New Template from This Message…');
    await act(async () => {
      chooseSheetButton('Save Template', 'Rent');
    });
    await waitFor(async () => {
      await expect(
        templates.store.templates(defaultProfile),
      ).resolves.toContainEqual({
        id: expect.any(String),
        profile: defaultProfile,
        name: 'Rent',
        subject: 'Rent reminder',
        body: [paragraph('Rent is due')],
        pending: true,
      });
    });

    // A table refuses the save before it asks for a name.
    await report({ document: [paragraph('Rent is due'), rota] });
    await press('Templates');
    await chooseMenuItem('New Template from This Message…');
    expect(sheetShown()).toMatchObject({
      title: 'Template not saved',
      detail: expect.stringContaining('table'),
      buttons: ['OK'],
    });
  });
});
