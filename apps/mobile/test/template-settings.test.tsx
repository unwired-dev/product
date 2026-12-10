import { ok } from 'node:assert/strict';

import type { MailProfile } from '@private-email/mail-core/registration';
import type { SemanticDocument } from '@private-email/mail-core/semantic-document';
import type { AlertButton, AppStateStatus } from 'react-native';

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
import { Alert, AppState } from 'react-native';

import { MailTemplatesContext } from '../src/mail-templates-context.ts';
import { TemplateSettings } from '../src/template-settings.tsx';
import { documentStorage } from './document-storage.ts';

// The signed-in Product Account, which a test can replace or sign out.
const signedIn: { account: string | undefined } = {
  account: 'synthetic-product-account',
};
const signedInListeners = new Set<() => void>();
const registration = {
  getSnapshot: () => ({
    snapshot:
      signedIn.account === undefined
        ? { kind: 'signed-out' as const }
        : {
            kind: 'connected' as const,
            productAccountId: signedIn.account,
            signInProvider: 'google' as const,
            mailboxes: '[]',
          },
    busy: false,
    failed: false,
  }),
  subscribe: (listener: () => void) => {
    signedInListeners.add(listener);
    return () => {
      signedInListeners.delete(listener);
    };
  },
};
const signIn = (account: string | undefined) => {
  signedIn.account = account;
  for (const listener of signedInListeners) {
    listener();
  }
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

// iPhone Settings › Templates over one device's template storage, which `other`, a second store on
// the same storage, changes as another device's synchronize would; app activation reaches the
// destination's listeners, and the system alerts it shows wait for an answer.
async function templatesDestination(profiles: readonly MailProfile[] = []) {
  jest.restoreAllMocks();
  signedIn.account = 'synthetic-product-account';
  const { state, open, commit } = documentStorage();
  const native = { openMailTemplates: open, commitMailTemplates: commit };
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
  const alert = jest.spyOn(Alert, 'alert').mockReturnValue(undefined);
  const prompt = jest.spyOn(Alert, 'prompt').mockReturnValue(undefined);
  function Destination({ open = true }: { readonly open?: boolean }) {
    return (
      <MailTemplatesContext value={store}>
        {open ? (
          <TemplateSettings
            profiles={profiles}
            registration={registration}
          />
        ) : null}
      </MailTemplatesContext>
    );
  }
  const show = async () => {
    await render(<Destination />);
  };
  // Back to the list of Settings destinations.
  const leave = async () => {
    await screen.rerender(<Destination open={false} />);
  };
  const activate = async () => {
    await act(async () => {
      for (const listener of listeners) {
        listener('active');
      }
      await Promise.resolve();
    });
  };
  return {
    state,
    store,
    other,
    alert,
    prompt,
    show,
    leave,
    activate,
  };
}

const press = async (name: string) => {
  await fireEvent.press(screen.getByRole('button', { name }));
};
const subject = () => screen.getByLabelText('Subject');
const body = (name: string) => screen.getByLabelText(`Body of ${name}`);
// The last system alert as its title, message and buttons.
const shownAlert = (alert: jest.SpyInstance) => {
  const [title, message, buttons]: [string?, string?, AlertButton[]?] =
    alert.mock.lastCall ?? [];
  return { title, message, buttons: buttons?.map(({ text }) => text) };
};
const answer = async (
  alert: jest.SpyInstance,
  text: string,
  entry?: string,
) => {
  const buttons: AlertButton[] = alert.mock.lastCall?.[2] ?? [];
  const button = buttons.find((each) => each.text === text);
  ok(button);
  await act(async () => {
    // oxlint-disable-next-line typescript/no-unsafe-type-assertion -- React Native types the value per prompt type.
    (button.onPress as ((value?: string) => void) | undefined)?.(entry);
    await Promise.resolve();
  });
};
// Chooses `title` from the Insert Variable menu, as the system presents it.
const insertVariable = async (title: string) => {
  const menu = screen.getByLabelText('Insert Variable');
  const sections: ReadonlyArray<{
    items: ReadonlyArray<{ id: string; title: string }>;
  }> = menu.props.sections;
  const items = sections.flatMap(({ items: each }) => each);
  const item = items.find((each) => each.title === title);
  ok(item);
  await act(async () => {
    await fireEvent(menu, 'select', { nativeEvent: { id: item.id } });
  });
  return items.map((each) => each.title);
};
const stored = async (
  store: Awaited<ReturnType<typeof templatesDestination>>['store'],
  profile = defaultProfile,
) => {
  const templates = await store.templates(profile);
  return templates?.map(({ name, subject, body, bcc }) => ({
    name,
    subject,
    body: plainText(body),
    ...(bcc === undefined ? {} : { bcc }),
  }));
};

describe('iPhone Settings › Templates (#3790)', () => {
  it('opens the first template, writes a variable at the caret and saves it, asking before leaving changes', async () => {
    expect.hasAssertions();
    const destination = await templatesDestination();
    const bcc = [{ address: 'landlord@example.invalid' }];
    await destination.store.save(defaultProfile, lease);
    await destination.store.save(defaultProfile, { ...pilot, bcc });
    await destination.show();

    await screen.findByText('Edit “Lease follow-up”');
    await press('Pilot follow-up');
    await screen.findByText('Edit “Pilot follow-up”');

    await fireEvent.changeText(subject(), 'Next steps for the pilot');
    await fireEvent(body('Pilot follow-up'), 'selectionChange', {
      nativeEvent: { selection: { start: 4, end: 4 } },
    });
    await expect(insertVariable('My Name')).resolves.toStrictEqual([
      'First Name',
      'Full Name',
      'My Name',
      'Profile Email',
      'Today’s Date',
    ]);

    // The open template's own row keeps the changes without asking.
    await press('Pilot follow-up');

    // Another template or New Template asks first: the only question asked.
    await press('Lease follow-up');
    expect({
      asked: destination.alert.mock.calls.length,
      ...shownAlert(destination.alert),
    }).toStrictEqual({
      asked: 1,
      title: 'Do you want to save the changes to “Pilot follow-up”?',
      message: 'If you don’t save, your changes are lost.',
      buttons: ['Save', 'Don’t Save', 'Cancel'],
    });
    await answer(destination.alert, 'Cancel');
    expect(subject()).toHaveDisplayValue('Next steps for the pilot');
    await press('Lease follow-up');
    await answer(destination.alert, 'Save');

    await screen.findByText('Edit “Lease follow-up”');
    await expect(stored(destination.store)).resolves.toStrictEqual([
      { name: 'Lease follow-up', subject: 'Your lease', body: 'Hi there,' },
      {
        name: 'Pilot follow-up',
        subject: 'Next steps for the pilot',
        body: 'Best{My Name},',
        // Settings edits no recipients, so the save keeps the template's own.
        bcc,
      },
    ]);
    // Leaving after Save stores nothing more, so nothing is refused.
    expect(destination.alert.mock.calls.map(([title]) => title)).not.toContain(
      'Template not saved',
    );
  });

  it('refuses once to save over another device’s change, keeping the changes, then replaces it', async () => {
    expect.hasAssertions();
    const destination = await templatesDestination();
    await destination.store.save(defaultProfile, lease);
    await destination.show();
    await screen.findByText('Edit “Lease follow-up”');

    // Without changes, another device's version shows.
    await destination.other.save(defaultProfile, {
      ...lease,
      subject: 'Renewal',
    });
    await destination.activate();
    await waitFor(() => {
      expect(subject()).toHaveDisplayValue('Renewal');
    });

    await fireEvent.changeText(subject(), 'Renewal terms');
    await destination.other.save(defaultProfile, {
      ...lease,
      subject: 'Moved out',
    });
    await press('Save Template');
    await waitFor(() => {
      expect(shownAlert(destination.alert)).toStrictEqual({
        title: 'Template not saved',
        message:
          'This template changed on another device. Your changes are kept here; choose Save Template to replace that version with them.',
        buttons: ['OK'],
      });
    });
    // Back keeps the changes without replacing that version; they return with the template.
    await destination.leave();
    await destination.show();
    await screen.findByText('Edit “Lease follow-up”');
    const kept = await stored(destination.store);
    expect({
      stored: kept?.[0]?.subject,
      shown: subject().props.value,
    }).toStrictEqual({ stored: 'Moved out', shown: 'Renewal terms' });

    await press('Save Template');
    // Stored without another refusal.
    await waitFor(async () => {
      expect({
        stored: await stored(destination.store),
        alerts: destination.alert.mock.calls.length,
      }).toStrictEqual({
        stored: [
          {
            name: 'Lease follow-up',
            subject: 'Renewal terms',
            body: 'Hi there,',
          },
        ],
        alerts: 2,
      });
    });
  });

  it('stores the changes on leaving the destination, and says when that save is refused', async () => {
    expect.hasAssertions();
    const destination = await templatesDestination();
    await destination.store.save(defaultProfile, lease);
    await destination.show();
    await screen.findByText('Edit “Lease follow-up”');

    await fireEvent.changeText(subject(), 'Renewal terms');
    await destination.leave();
    await waitFor(async () => {
      await expect(stored(destination.store)).resolves.toStrictEqual([
        {
          name: 'Lease follow-up',
          subject: 'Renewal terms',
          body: 'Hi there,',
        },
      ]);
    });

    await destination.show();
    await screen.findByText('Edit “Lease follow-up”');
    await fireEvent.changeText(subject(), 'Renewal');
    destination.state.refusing = true;
    await destination.leave();
    await waitFor(() => {
      expect(shownAlert(destination.alert)).toMatchObject({
        title: 'Template not saved',
        message:
          'Your changes are kept here. Choose Save Template to try again.',
      });
    });

    // The refused changes open with the template again.
    destination.state.refusing = false;
    await destination.show();
    await waitFor(() => {
      expect(subject()).toHaveDisplayValue('Renewal');
    });

    // Another Product Account signed in meanwhile receives nothing.
    const save = jest.spyOn(destination.store, 'save');
    signedIn.account = 'replacement';
    await destination.leave();
    expect(save).not.toHaveBeenCalled();

    // Sign-out keeps nothing of the account: signed in again, the template opens as stored.
    signIn(undefined);
    signIn('synthetic-product-account');
    await destination.show();
    await screen.findByText('Edit “Lease follow-up”');
    expect(subject()).toHaveDisplayValue('Renewal terms');
  });

  it('keeps nothing of a session that signs out while a question is open or a save waits', async () => {
    expect.hasAssertions();
    const destination = await templatesDestination();
    await destination.store.save(defaultProfile, lease);
    await destination.store.save(defaultProfile, pilot);
    await destination.show();
    await screen.findByText('Edit “Lease follow-up”');

    // Save answered after sign-out keeps and stores nothing.
    await fireEvent.changeText(subject(), 'Renewal');
    await press('Pilot follow-up');
    signIn(undefined);
    await answer(destination.alert, 'Save');
    signIn('synthetic-product-account');
    await destination.leave();
    await destination.show();
    await screen.findByText('Edit “Lease follow-up”');
    expect(subject()).toHaveDisplayValue('Your lease');

    // A save on leaving that waits across sign-out neither holds the next session's editor nor
    // reports its refusal there.
    const save = destination.store.save.bind(destination.store);
    const held = Promise.withResolvers<undefined>();
    const saving = jest
      .spyOn(destination.store, 'save')
      .mockImplementationOnce(async (...args: Parameters<typeof save>) => {
        await held.promise;
        return save(...args);
      });
    await fireEvent.changeText(subject(), 'Renewal');
    await destination.leave();
    signIn(undefined);
    signIn('synthetic-product-account');
    await destination.show();
    await screen.findByText('Edit “Lease follow-up”');
    expect(subject()).toBeEnabled();
    destination.state.refusing = true;
    await act(async () => {
      held.resolve(undefined);
      await saving.mock.results[0]?.value;
    });
    expect(destination.alert.mock.calls.map(([title]) => title)).not.toContain(
      'Template not saved',
    );

    // Don't Save answered after sign-out opens no New Template.
    await fireEvent.changeText(subject(), 'Renewal');
    await press('New Template');
    signIn(undefined);
    await answer(destination.alert, 'Don’t Save');
    expect(destination.prompt).not.toHaveBeenCalled();
  });

  it('takes no save that succeeds after sign-out, and opens no New Template it waited for', async () => {
    expect.hasAssertions();
    const destination = await templatesDestination();
    await destination.store.save(defaultProfile, lease);
    await destination.show();
    await screen.findByText('Edit “Lease follow-up”');
    const synchronize = jest.spyOn(destination.store, 'synchronize');
    const held = Promise.withResolvers<undefined>();
    // Each save waits until released, then succeeds as storage did before sign-out.
    jest.spyOn(destination.store, 'save').mockImplementation(async () => {
      await held.promise;
      return true;
    });

    // Reopened while the save on leaving waits, the editor takes nothing once signed out.
    await fireEvent.changeText(subject(), 'Renewal');
    await destination.leave();
    await destination.show();
    await screen.findByText('Edit “Lease follow-up”');
    synchronize.mockClear();
    signIn(undefined);
    await act(async () => {
      held.resolve(undefined);
      await Promise.resolve();
    });
    expect(synchronize).not.toHaveBeenCalled();

    // New Template waiting for Save Template opens no prompt once signed out.
    signIn('synthetic-product-account');
    await destination.leave();
    await destination.show();
    await screen.findByText('Edit “Lease follow-up”');
    const second = Promise.withResolvers<undefined>();
    jest.spyOn(destination.store, 'save').mockImplementation(async () => {
      await second.promise;
      return true;
    });
    await fireEvent.changeText(subject(), 'Renewal terms');
    await press('Save Template');
    await press('New Template');
    synchronize.mockClear();
    signIn(undefined);
    await act(async () => {
      second.resolve(undefined);
      await Promise.resolve();
    });
    expect({
      prompted: destination.prompt.mock.calls.length,
      synchronized: synchronize.mock.calls.length,
    }).toStrictEqual({ prompted: 0, synchronized: 0 });
  });

  it('reopens a template whose changes still save once that save ends, then stores a revert over them', async () => {
    expect.hasAssertions();
    const destination = await templatesDestination();
    await destination.store.save(defaultProfile, pilot);
    await destination.show();
    await screen.findByText('Edit “Pilot follow-up”');
    // The first save on leaving waits until released.
    const save = destination.store.save.bind(destination.store);
    const held = Promise.withResolvers<undefined>();
    jest
      .spyOn(destination.store, 'save')
      .mockImplementationOnce(async (...args: Parameters<typeof save>) => {
        await held.promise;
        return save(...args);
      });

    await fireEvent.changeText(subject(), 'Renewal');
    await destination.leave();
    await destination.show();
    await screen.findByText('Edit “Pilot follow-up”');
    expect(subject()).toHaveDisplayValue('Renewal');
    expect(subject()).not.toBeEnabled();
    await act(async () => {
      held.resolve(undefined);
      await Promise.resolve();
    });
    await waitFor(() => {
      expect(subject()).toBeEnabled();
    });

    // Back to the version before: a change from the stored one, saved over it.
    await fireEvent.changeText(subject(), 'Next steps');
    await destination.leave();
    await waitFor(async () => {
      await expect(stored(destination.store)).resolves.toStrictEqual([
        { name: 'Pilot follow-up', subject: 'Next steps', body: 'Best,' },
      ]);
    });
    expect(destination.alert).not.toHaveBeenCalled();
  });

  it('stores a change made after Save once New Template is cancelled, even back to that Save', async () => {
    expect.hasAssertions();
    const destination = await templatesDestination();
    await destination.store.save(defaultProfile, pilot);
    await destination.show();
    await screen.findByText('Edit “Pilot follow-up”');

    await fireEvent.changeText(subject(), 'Renewal');
    await press('New Template');
    await answer(destination.alert, 'Save');
    await waitFor(() => {
      expect(shownAlert(destination.prompt).title).toBe('New Template');
    });
    await answer(destination.prompt, 'Cancel');
    await fireEvent.changeText(subject(), 'Renewal terms');
    await press('Save Template');
    await waitFor(async () => {
      await expect(stored(destination.store)).resolves.toStrictEqual([
        { name: 'Pilot follow-up', subject: 'Renewal terms', body: 'Best,' },
      ]);
    });
    await fireEvent.changeText(subject(), 'Renewal');
    await destination.leave();

    await waitFor(async () => {
      await expect(stored(destination.store)).resolves.toStrictEqual([
        { name: 'Pilot follow-up', subject: 'Renewal', body: 'Best,' },
      ]);
    });
  });

  it('leaves a template reopened while its changes save to that save, which alone reports a refusal', async () => {
    expect.hasAssertions();
    const destination = await templatesDestination();
    await destination.store.save(defaultProfile, pilot);
    await destination.show();
    await screen.findByText('Edit “Pilot follow-up”');
    const save = destination.store.save.bind(destination.store);
    const held = Promise.withResolvers<undefined>();
    jest
      .spyOn(destination.store, 'save')
      .mockImplementationOnce(async (...args: Parameters<typeof save>) => {
        await held.promise;
        return save(...args);
      });

    await fireEvent.changeText(subject(), 'Renewal');
    await destination.leave();
    await destination.other.save(defaultProfile, {
      ...pilot,
      subject: 'Moved',
    });
    await destination.show();
    await screen.findByText('Edit “Pilot follow-up”');
    await destination.leave();
    await act(async () => {
      held.resolve(undefined);
      await Promise.resolve();
    });

    await waitFor(() => {
      expect(
        destination.alert.mock.calls.map(([title]) => title),
      ).toStrictEqual(['Template not saved']);
    });
    await expect(stored(destination.store)).resolves.toStrictEqual([
      { name: 'Pilot follow-up', subject: 'Moved', body: 'Best,' },
    ]);
  });

  it('leaves a template reopened while its changes save for another only once that save stores them', async () => {
    expect.hasAssertions();
    const offer = {
      id: 'offer',
      name: 'Offer follow-up',
      subject: 'Your offer',
      body: paragraph('Thanks,'),
    };
    const destination = await templatesDestination();
    await destination.store.save(defaultProfile, offer);
    await destination.store.save(defaultProfile, pilot);
    await destination.show();
    await screen.findByText('Edit “Offer follow-up”');
    const save = destination.store.save.bind(destination.store);
    const held = Promise.withResolvers<undefined>();
    jest
      .spyOn(destination.store, 'save')
      .mockImplementationOnce(async (...args: Parameters<typeof save>) => {
        await held.promise;
        return save(...args);
      });

    await fireEvent.changeText(subject(), 'Revised offer');
    await destination.leave();
    await destination.other.save(defaultProfile, {
      ...offer,
      subject: 'Withdrawn',
    });
    await destination.show();
    await screen.findByText('Edit “Offer follow-up”');
    await press('Pilot follow-up');
    await act(async () => {
      held.resolve(undefined);
      await Promise.resolve();
    });

    // The refused save reports itself; nothing asks to save the changes again.
    await waitFor(() => {
      expect(shownAlert(destination.alert).title).toBe('Template not saved');
    });
    expect(destination.alert.mock.calls.map(([title]) => title)).toStrictEqual([
      'Template not saved',
    ]);
    expect(screen.getByText('Edit “Offer follow-up”')).toBeOnTheScreen();
  });

  it('keeps each Profile apart and names a new empty template in the Profile', async () => {
    expect.hasAssertions();
    const destination = await templatesDestination([
      { id: 'work', name: 'Work' } as MailProfile,
    ]);
    await destination.store.save('work', lease);
    destination.state.unreadable = true;
    await destination.show();
    await waitFor(() => {
      expect(screen.getAllByRole('button', { name: 'Try Again' })).toHaveLength(
        2,
      );
    });

    destination.state.unreadable = false;
    const [tryAgain] = screen.getAllByRole('button', { name: 'Try Again' });
    ok(tryAgain);
    await fireEvent.press(tryAgain);
    await screen.findByText('Edit “Lease follow-up”');
    expect(
      screen.getAllByText(/^(?:Primary Profile|Work|No templates)$/u),
    ).toHaveLength(3);

    // The Primary Profile's own New Template, before the open Work template's.
    const [newTemplate] = screen.getAllByRole('button', {
      name: 'New Template',
    });
    ok(newTemplate);
    await fireEvent.press(newTemplate);
    await waitFor(() => {
      expect(shownAlert(destination.prompt)).toStrictEqual({
        title: 'New Template',
        message: 'Starts an empty template for this Profile.',
        buttons: ['Cancel', 'Save Template'],
      });
    });
    await answer(destination.prompt, 'Save Template', 'Welcome');
    await screen.findByText('Edit “Welcome”');
    await expect(
      destination.store.templates(defaultProfile),
    ).resolves.toMatchObject([
      { name: 'Welcome', subject: '', body: emptyDocument },
    ]);
    await expect(stored(destination.store, 'work')).resolves.toStrictEqual([
      { name: 'Lease follow-up', subject: 'Your lease', body: 'Hi there,' },
    ]);
  });
});
