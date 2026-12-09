import { ok } from 'node:assert/strict';

import type { MailProfile } from '@private-email/mail-core/registration';
import type { SemanticDocument } from '@private-email/mail-core/semantic-document';
import type { AppStateStatus, TurboModule } from 'react-native';

import { createMailTemplates } from '@private-email/mail-core/mail-templates';
import { defaultProfile } from '@private-email/mail-core/registration';
import {
  emptyDocument,
  plainText,
} from '@private-email/mail-core/semantic-document';
import {
  act,
  fireEvent,
  render,
  screen,
  waitFor,
} from '@testing-library/react-native';
import { useRef, useState } from 'react';
import {
  AppState,
  DeviceEventEmitter,
  TurboModuleRegistry,
} from 'react-native';

import type { Leave, SettingsDestination } from '../src/settings.tsx';

import { CommandPaletteProvider } from '../src/command-palette.tsx';
import { MailTemplatesContext } from '../src/mail-templates-context.ts';
import { SettingsWindow } from '../src/settings.tsx';
import { TemplateSettings } from '../src/template-settings.tsx';
import { documentStorage } from './document-storage.ts';
import { chooseSheetButton, sheetShown } from './native-alert.ts';
import { chooseMenuItem, menuItems } from './native-menu.ts';

const registration = {
  getSnapshot: () => ({
    snapshot: {
      kind: 'connected' as const,
      productAccountId: 'synthetic-product-account',
      signInProvider: 'google' as const,
      mailboxes: '[]',
    },
    busy: false,
    failed: false,
  }),
};

const paragraph = (text: string): SemanticDocument => [
  { kind: 'paragraph', spans: [{ text }] },
];
const lease = {
  id: 'lease',
  name: 'Lease follow-up',
  subject: 'Your lease',
  body: paragraph('Hi there,'),
};
const pilot = {
  id: 'pilot',
  name: 'Pilot follow-up',
  subject: 'Next steps',
  body: paragraph('Best,'),
};

// The Settings window on Templates over one device's template storage, which `other`, a second
// store on the same storage, changes as another device's synchronize would; app activation reaches
// the pane's listeners, and the window's close requests reach AppKit's stand-in.
async function templatesPane(profiles: readonly MailProfile[] = []) {
  jest.restoreAllMocks();
  const storage = documentStorage();
  const native = {
    openMailTemplates: storage.open,
    commitMailTemplates: storage.commit,
  };
  const store = createMailTemplates(native, registration);
  const other = createMailTemplates(native, registration);
  const listeners = new Set<(state: AppStateStatus) => void>();
  jest
    .spyOn(AppState, 'addEventListener')
    .mockImplementation((_type, listener) => {
      listeners.add(listener);
      return {
        remove: () => {
          listeners.delete(listener);
        },
      };
    });
  const finishClose = jest.fn();
  const host: TurboModule & Readonly<Record<string, unknown>> = {
    addListener: () => undefined,
    removeListeners: () => undefined,
    guardClose: () => undefined,
    finishClose,
  };
  const get = TurboModuleRegistry.get.bind(TurboModuleRegistry);
  jest
    .spyOn(TurboModuleRegistry, 'get')
    .mockImplementation((name) =>
      name === 'UnwiredCommands' ? host : get(name),
    );
  const destinations: SettingsDestination[] = [];
  function Window({ shown = profiles }: { shown?: readonly MailProfile[] }) {
    const [destination, setDestination] =
      useState<SettingsDestination>('templates');
    const leave = useRef<Leave>(undefined);
    return (
      <CommandPaletteProvider
        windowId="settings"
        identifier="settings-window">
        <MailTemplatesContext value={store}>
          <SettingsWindow
            account="Mara Novak"
            destination={destination}
            leave={leave}
            onDestination={(next) => {
              destinations.push(next);
              setDestination(next);
            }}>
            {destination === 'templates' ? (
              <TemplateSettings profiles={shown} />
            ) : null}
          </SettingsWindow>
        </MailTemplatesContext>
      </CommandPaletteProvider>
    );
  }
  const show = async () => {
    await render(<Window />);
  };
  const showProfiles = async (shown: readonly MailProfile[]) => {
    await screen.rerender(<Window shown={shown} />);
  };
  const activate = async () => {
    await act(async () => {
      for (const listener of listeners) {
        listener('active');
      }
      await Promise.resolve();
    });
  };
  const close = async () => {
    await act(async () => {
      DeviceEventEmitter.emit('windowShouldClose', {
        window: 'settings-window',
      });
    });
  };
  return {
    storage,
    store,
    other,
    show,
    showProfiles,
    activate,
    close,
    destinations,
    finishClose,
  };
}

const press = async (name: string) => {
  await fireEvent.press(screen.getByRole('button', { name }));
};
const subject = () => screen.getByLabelText('Subject');
const body = (name: string) => screen.getByLabelText(`Body of ${name}`);
const answer = async (button: string) => {
  await act(async () => {
    chooseSheetButton(button);
  });
};
const stored = async (
  store: ReturnType<typeof createMailTemplates>,
  profile = defaultProfile,
) => {
  const templates = await store.templates(profile);
  return templates?.map(({ name, subject, body }) => ({
    name,
    subject,
    body: plainText(body),
  }));
};

describe('the Settings window’s Templates pane (#3739)', () => {
  it('opens the first template, writes a variable at the caret and saves it, asking before leaving changes', async () => {
    expect.hasAssertions();
    const pane = await templatesPane();
    await pane.store.save(defaultProfile, lease);
    await pane.store.save(defaultProfile, pilot);
    await pane.show();

    await screen.findByText('Edit “Lease follow-up”');
    await press('Pilot follow-up');
    await screen.findByText('Edit “Pilot follow-up”');
    screen.getByDisplayValue('Next steps');

    await fireEvent.changeText(subject(), 'Next steps for the pilot');
    await fireEvent(body('Pilot follow-up'), 'selectionChange', {
      nativeEvent: { selection: { start: 4, end: 4 } },
    });
    await press('Insert Variable');
    expect(menuItems().map(({ title }) => title)).toStrictEqual([
      'First Name',
      'Full Name',
      'My Name',
      'Profile Email',
      'Today’s Date',
    ]);
    await chooseMenuItem('My Name');

    // The open template's own row and Templates itself keep the changes without asking.
    await press('Pilot follow-up');
    await press('Templates');
    expect({
      sheet: sheetShown(),
      subject: subject().props.value,
    }).toStrictEqual({ sheet: undefined, subject: 'Next steps for the pilot' });

    // Choosing another template, another destination or closing Settings asks first.
    await press('Lease follow-up');
    expect(sheetShown()).toMatchObject({
      title: 'Do you want to save the changes to “Pilot follow-up”?',
      buttons: ['Save', 'Don’t Save', 'Cancel'],
    });
    await answer('Cancel');
    await pane.close();
    await answer('Cancel');
    expect(pane.finishClose).toHaveBeenCalledWith('settings-window', false);
    await press('Signatures');
    await answer('Save');

    await waitFor(() => {
      expect(pane.destinations).toStrictEqual(['templates', 'signatures']);
    });
    await expect(stored(pane.store)).resolves.toStrictEqual([
      { name: 'Lease follow-up', subject: 'Your lease', body: 'Hi there,' },
      {
        name: 'Pilot follow-up',
        subject: 'Next steps for the pilot',
        body: 'Best{My Name},',
      },
    ]);
  });

  it('shows another device’s version until there are changes, then refuses to save over it once', async () => {
    expect.hasAssertions();
    const pane = await templatesPane();
    await pane.store.save(defaultProfile, lease);
    await pane.show();
    await screen.findByText('Edit “Lease follow-up”');

    await pane.other.save(defaultProfile, { ...lease, subject: 'Renewal' });
    await pane.activate();
    await waitFor(() => {
      expect(subject().props.value).toBe('Renewal');
    });

    await fireEvent.changeText(subject(), 'Renewal terms');
    await pane.other.save(defaultProfile, { ...lease, subject: 'Moved out' });
    await pane.activate();
    expect(subject().props.value).toBe('Renewal terms');
    await press('Save Template');
    await waitFor(() => {
      expect(sheetShown()).toMatchObject({
        title: 'Template not saved',
        detail:
          'This template changed on another device. Your changes are kept here; choose Save Template to replace that version with them.',
      });
    });
    await answer('OK');
    await expect(stored(pane.store)).resolves.toStrictEqual([
      { name: 'Lease follow-up', subject: 'Moved out', body: 'Hi there,' },
    ]);
    // Undone, the changes give way to that version; made again, Save Template replaces it.
    await fireEvent.changeText(subject(), 'Renewal');
    expect(subject().props.value).toBe('Moved out');
    await fireEvent.changeText(subject(), 'Renewal terms');

    await press('Save Template');
    await waitFor(async () => {
      await expect(stored(pane.store)).resolves.toStrictEqual([
        {
          name: 'Lease follow-up',
          subject: 'Renewal terms',
          body: 'Hi there,',
        },
      ]);
    });
    expect(sheetShown()).toBeUndefined();

    // Changes undone show the version that arrived meanwhile.
    await fireEvent.changeText(subject(), 'Renewal terms, signed');
    await pane.other.save(defaultProfile, { ...lease, subject: 'Signed' });
    await pane.activate();
    await fireEvent.changeText(subject(), 'Renewal terms');
    expect(subject().props.value).toBe('Signed');
  });

  it('writes a variable where the caret stays when another device changes the body', async () => {
    expect.hasAssertions();
    const pane = await templatesPane();
    await pane.store.save(defaultProfile, lease);
    await pane.show();
    await screen.findByText('Edit “Lease follow-up”');

    const select = async (at: number, text: string) => {
      await fireEvent(body('Lease follow-up'), 'selectionChange', {
        nativeEvent: { selection: { start: at, end: at }, text },
      });
    };
    await select(9, 'Hi there,');
    await pane.other.save(defaultProfile, {
      ...lease,
      body: paragraph('Hello there,'),
    });
    await pane.activate();
    await waitFor(() => {
      expect(body('Lease follow-up').props.selection).toStrictEqual({
        start: 12,
        end: 12,
      });
    });
    // A typed change undone takes the next version; its selection event, measured in the text
    // before, follows the caret there.
    await fireEvent.changeText(body('Lease follow-up'), 'Hello there,X');
    await select(13, 'Hello there,X');
    await pane.other.save(defaultProfile, {
      ...lease,
      body: paragraph('Hello there, all'),
    });
    await pane.activate();
    await fireEvent.changeText(body('Lease follow-up'), 'Hello there,');
    await select(12, 'Hello there,');
    await press('Insert Variable');
    await chooseMenuItem('First Name');
    await press('Save Template');
    await waitFor(async () => {
      await expect(stored(pane.store)).resolves.toStrictEqual([
        {
          name: 'Lease follow-up',
          subject: 'Your lease',
          body: 'Hello there, all{First Name}',
        },
      ]);
    });

    // Forward Delete leaves the caret, so the next event is a click in the version taken.
    await fireEvent.changeText(
      body('Lease follow-up'),
      'XHello there, all{First Name}',
    );
    await select(0, 'XHello there, all{First Name}');
    await pane.other.save(defaultProfile, {
      ...lease,
      body: paragraph('Hello there, all{First Name}!'),
    });
    await pane.activate();
    await fireEvent.changeText(
      body('Lease follow-up'),
      'Hello there, all{First Name}',
    );
    await select(5, 'Hello there, all{First Name}!');
    await press('Insert Variable');
    await chooseMenuItem('Full Name');
    await press('Save Template');
    await waitFor(async () => {
      await expect(stored(pane.store)).resolves.toStrictEqual([
        {
          name: 'Lease follow-up',
          subject: 'Your lease',
          body: 'Hello{Full Name} there, all{First Name}!',
        },
      ]);
    });
  });

  it('keeps a synced body that typing reaches first, and Forward Delete removes what follows', async () => {
    expect.hasAssertions();
    const pane = await templatesPane();
    await pane.store.save(defaultProfile, {
      ...lease,
      body: [
        {
          kind: 'paragraph',
          spans: [
            { text: 'x', marks: ['bold'] },
            { text: 'x', marks: ['italic'] },
          ],
        },
      ],
    });
    await pane.show();
    await screen.findByText('Edit “Lease follow-up”');
    const field = body('Lease follow-up');

    await fireEvent(field, 'selectionChange', {
      nativeEvent: { selection: { start: 1, end: 1 } },
    });
    await fireEvent(field, 'keyDown', { nativeEvent: { key: 'Delete' } });
    await fireEvent.changeText(field, 'x');
    await press('Save Template');
    await waitFor(async () => {
      await expect(pane.store.templates(defaultProfile)).resolves.toMatchObject(
        [
          {
            body: [
              { kind: 'paragraph', spans: [{ text: 'x', marks: ['bold'] }] },
            ],
          },
        ],
      );
    });

    // Undoing a change takes the synced body, which the field has not shown when X arrives.
    await fireEvent.changeText(field, 'xQ');
    await pane.other.save(defaultProfile, {
      ...lease,
      body: paragraph('x all'),
    });
    await pane.activate();
    await fireEvent.changeText(field, 'x');
    await fireEvent.changeText(field, 'xX');
    await press('Save Template');
    await waitFor(async () => {
      await expect(stored(pane.store)).resolves.toStrictEqual([
        { name: 'Lease follow-up', subject: 'Your lease', body: 'x allX' },
      ]);
    });
  });

  it('discards the changes on Don’t Save for the latest version, even when the editor stays open', async () => {
    expect.hasAssertions();
    const pane = await templatesPane();
    await pane.store.save(defaultProfile, lease);
    await pane.store.save(defaultProfile, pilot);
    await pane.show();
    await screen.findByText('Edit “Lease follow-up”');

    await fireEvent.changeText(subject(), 'Renewal terms');
    await pane.other.save(defaultProfile, { ...lease, subject: 'Renewal' });
    await pane.activate();
    // Another version also lands while the question is open.
    await press('New Template');
    await pane.other.save(defaultProfile, {
      ...lease,
      name: 'Lease renewal',
      subject: 'Renewal 2',
    });
    await pane.activate();
    // Even when the read after Don't Save fails.
    pane.storage.state.unreadable = true;
    await answer('Don’t Save');
    await answer('Cancel');
    await waitFor(() => {
      expect(subject().props.value).toBe('Renewal 2');
    });

    // Nothing is left to ask about.
    await press('Signatures');
    await waitFor(() => {
      expect(pane.destinations).toStrictEqual(['signatures']);
    });
  });

  it('closes a template removed on another device when its changes are not saved', async () => {
    expect.hasAssertions();
    const pane = await templatesPane();
    await pane.store.save(defaultProfile, lease);
    await pane.store.save(defaultProfile, pilot);
    await pane.show();
    await screen.findByText('Edit “Lease follow-up”');

    await fireEvent.changeText(subject(), 'Renewal terms');
    await pane.other.remove(defaultProfile, lease.id);
    await press('Save Template');
    await waitFor(() => {
      expect(sheetShown()).toMatchObject({ title: 'Template not saved' });
    });
    await answer('OK');
    pane.storage.state.unreadable = true;
    await press('New Template');
    await answer('Don’t Save');
    await answer('Cancel');
    await screen.findByText('Edit “Pilot follow-up”');
  });

  it('keeps unsaved changes of a removed Profile’s template without saving them', async () => {
    expect.hasAssertions();
    const work = { id: 'work', name: 'Work' } as MailProfile;
    const pane = await templatesPane([work]);
    await pane.store.save('work', lease);
    await pane.show();
    await screen.findByText('Edit “Lease follow-up”');

    await fireEvent.changeText(subject(), 'Renewal terms');
    await pane.showProfiles([]);
    await press('Save Template');
    await waitFor(() => {
      expect(sheetShown()).toMatchObject({
        title: 'Template not saved',
        detail:
          'This template’s Profile was removed. Your changes are kept here, but they can’t be saved.',
      });
    });
    await answer('OK');

    // Back again, the changes save; without changes, removing it closes the template.
    await pane.showProfiles([work]);
    await press('Save Template');
    await waitFor(async () => {
      await expect(stored(pane.store, 'work')).resolves.toStrictEqual([
        {
          name: 'Lease follow-up',
          subject: 'Renewal terms',
          body: 'Hi there,',
        },
      ]);
    });
    await pane.showProfiles([]);
    await waitFor(() => {
      expect(screen.queryByText('Edit “Lease follow-up”')).toBeNull();
    });
  });

  it('writes nothing to a removed Profile and reads it afresh when it returns', async () => {
    expect.hasAssertions();
    const work = { id: 'work', name: 'Work' } as MailProfile;
    const pane = await templatesPane([work]);
    await pane.store.save('work', lease);
    await pane.show();
    await screen.findByText('Edit “Lease follow-up”');

    // The open Work template's New Template.
    const newTemplate = screen
      .getAllByRole('button', { name: 'New Template' })
      .at(-1);
    ok(newTemplate);
    await fireEvent.press(newTemplate);
    await pane.showProfiles([]);
    await act(async () => {
      chooseSheetButton('Save Template', 'Welcome');
    });
    await waitFor(() => {
      expect(sheetShown()).toMatchObject({ title: 'Template not saved' });
    });
    await answer('OK');
    await expect(stored(pane.store, 'work')).resolves.toHaveLength(1);

    await pane.other.remove('work', lease.id);
    pane.storage.state.unreadable = true;
    await pane.showProfiles([work]);
    // Neither Profile can be read, and Work shows no template it read before.
    await waitFor(() => {
      expect(screen.getAllByText('Templates unavailable')).toHaveLength(2);
    });
    expect(screen.queryByText('Lease follow-up')).toBeNull();
  });

  it('keeps each Profile apart, starts a named empty template in it and says when none can be read', async () => {
    expect.hasAssertions();
    const pane = await templatesPane([
      { id: 'work', name: 'Work' } as MailProfile,
    ]);
    await pane.store.save('work', lease);
    pane.storage.state.unreadable = true;
    await pane.show();
    await waitFor(() => {
      expect(screen.getAllByRole('button', { name: 'Try Again' })).toHaveLength(
        2,
      );
    });

    pane.storage.state.unreadable = false;
    const [tryAgain] = screen.getAllByRole('button', { name: 'Try Again' });
    ok(tryAgain);
    await fireEvent.press(tryAgain);
    await screen.findByText('Edit “Lease follow-up”');
    expect(
      screen.getAllByText(/^(?:Primary Profile|Work|No templates)$/u),
    ).toHaveLength(3);

    // A refresh that fails keeps Work's templates, but no longer says the Primary Profile has none.
    pane.storage.state.unreadable = true;
    await pane.activate();
    await waitFor(() => {
      expect(screen.getAllByRole('button', { name: 'Try Again' })).toHaveLength(
        1,
      );
    });
    pane.storage.state.unreadable = false;
    await press('Try Again');
    await screen.findByText('No templates');

    // The Primary Profile's own New Template, before the open Work template's.
    const [newTemplate] = screen.getAllByRole('button', {
      name: 'New Template',
    });
    ok(newTemplate);
    await fireEvent.press(newTemplate);
    expect(sheetShown()).toMatchObject({
      title: 'New Template',
      detail: 'Starts an empty template for this Profile.',
      field: 'Template name',
    });
    await act(async () => {
      chooseSheetButton('Save Template', 'Welcome');
    });
    await screen.findByText('Edit “Welcome”');
    const templates = await pane.store.templates(defaultProfile);
    ok(templates);
    const [welcome] = templates;
    expect(welcome).toMatchObject({
      name: 'Welcome',
      subject: '',
      body: emptyDocument,
    });
    await expect(stored(pane.store, 'work')).resolves.toStrictEqual([
      { name: 'Lease follow-up', subject: 'Your lease', body: 'Hi there,' },
    ]);
  });
});
