import { ok } from 'node:assert/strict';

import type { RegistrationSnapshot } from '@private-email/mail-core/registration';
import type { NativeSavedSearches } from '@private-email/mail-core/saved-searches';

import { createMailboxes } from '@private-email/mail-core/mailboxes';
import { mailboxesOf } from '@private-email/mail-core/registration';
import {
  createSavedSearches,
  watchedSavedSearches,
} from '@private-email/mail-core/saved-searches';
import {
  createSyntheticGmail,
  syntheticConnections,
} from '@private-email/mail-core/testing/gmail-mailbox';
import { syntheticMailboxes } from '@private-email/mail-core/testing/registration-vault';
import { act, fireEvent, render, screen } from '@testing-library/react-native';
import { useState } from 'react';
import { Alert } from 'react-native';

import type { MailboxView } from '../src/sidebar.tsx';

import { CommandPaletteProvider } from '../src/command-palette.tsx';
import { Inbox } from '../src/inbox.tsx';
import { InboxProvider } from '../src/mailbox.tsx';
import { AccountContext } from '../src/registration-gate.tsx';
import {
  SavedSearchesContext,
  useOpenedSavedSearch,
} from '../src/saved-searches.tsx';
import { Mailboxes } from '../src/sidebar.tsx';

// oxlint-disable-next-line vitest/prefer-import-in-mock -- Jest's host adapter boundary.
jest.mock('../src/private-storage.ts', () => ({
  __esModule: true,
  mailboxes: undefined,
}));

// oxlint-disable-next-line vitest/prefer-import-in-mock -- Jest requires a module name, not a dynamic import.
jest.mock('react-native-screens/experimental', () => ({
  SafeAreaView: jest.requireActual('react-native').View,
}));

// oxlint-disable-next-line vitest/prefer-import-in-mock -- Mailboxes clears the status bar itself; this host has no inset.
jest.mock('react-native-safe-area-context', () => ({
  useSafeAreaInsets: () => ({ top: 0, left: 0, right: 0, bottom: 0 }),
}));

const ignore = () => undefined;
const alex = syntheticMailboxes['alex@example.invalid'];
const other = syntheticMailboxes['other@example.invalid'];
const snapshot = {
  kind: 'connected',
  productAccountId: 'synthetic-product-account',
  signInProvider: 'google',
  mailboxes: JSON.stringify([
    { id: alex, address: 'alex@example.invalid', state: 'connected' },
    { id: other, address: 'other@example.invalid', state: 'connected' },
  ]),
} satisfies RegistrationSnapshot;

const account = {
  mailboxes: mailboxesOf(snapshot),
  openAccount: ignore,
  authorizeMailbox: () => Promise.resolve(),
  refreshInbox: (load: () => Promise<void>) => load(),
  account: 'synthetic-product-account',
  profiles: [],
  createProfile: () => Promise.resolve(undefined),
  chooseFolders: () => Promise.resolve(true),
};

// Saved Searches in native storage, which refuses every read and write while `locked`.
const storage = () => {
  const state = {
    locked: false,
    revision: 0,
    document: null as string | null,
  };
  const refuse = () =>
    Promise.reject(Object.assign(new Error('locked'), { code: 'locked' }));
  const native: NativeSavedSearches = {
    openSavedSearches: () =>
      state.locked
        ? refuse()
        : Promise.resolve({
            owner: 'account-1',
            revision: state.revision,
            document: state.document,
          }),
    commitSavedSearches: (owner, expectedRevision, document) => {
      if (state.locked) {
        return refuse();
      }
      Object.assign(state, { revision: expectedRevision + 1, document });
      return Promise.resolve({ owner, revision: state.revision });
    },
  };
  const registration = {
    getSnapshot: () => ({
      snapshot: {
        kind: 'connected',
        productAccountId: 'account-1',
        signInProvider: 'google',
        mailboxes: '[]',
      } satisfies RegistrationSnapshot,
      busy: false,
      failed: false,
    }),
  };
  return { state, store: createSavedSearches(native, registration) };
};

// Mailboxes beside the message list, wired as the app's window wires them.
function Window() {
  const saved = useOpenedSavedSearch();
  const [view, setView] = useState<MailboxView>({});
  const handleSavedSearchEnded = () => {
    saved.end();
  };
  const handleView = (next: MailboxView) => {
    saved.end();
    setView(next);
  };
  return (
    <>
      <Mailboxes
        view={view}
        onView={handleView}
        onProfile={ignore}
        savedSearches={saved.searches}
        savedSearch={saved.shown}
        onSavedSearch={(search) => {
          setView(search.view);
          saved.open(search);
        }}
      />
      <Inbox
        onClose={ignore}
        onSelect={ignore}
        onView={handleView}
        selected={undefined}
        view={view}
        openedSearch={saved.opened}
        savedSearch={saved.shown}
        onSavedSearchEnded={handleSavedSearchEnded}
      />
    </>
  );
}

const show = async () => {
  const { state, store } = storage();
  await store.save('default', {
    id: 'search-1',
    name: 'Contracts 2026',
    query: 'contract',
    view: {},
  });
  await store.save('default', {
    id: 'search-2',
    name: 'Alex’s contracts',
    query: 'contract',
    view: { mailbox: alex },
  });
  await store.save('work', {
    id: 'search-3',
    name: 'Work leases',
    query: 'lease',
    view: {},
  });
  const gmail = createSyntheticGmail();
  gmail.deliver({ subject: 'Signed contract' });
  gmail.deliver({ subject: 'Lunch on Friday' });
  const otherGmail = createSyntheticGmail({ address: 'other@example.invalid' });
  otherGmail.deliver({ subject: 'Draft contract' });
  const registration = {
    getSnapshot: () => ({ snapshot, busy: false, failed: false }),
    subscribe: () => () => undefined,
  };
  const mailboxes = createMailboxes(
    syntheticConnections({ [alex]: gmail, [other]: otherGmail }),
    registration,
  );
  await mailboxes.load();
  await render(
    <AccountContext value={account}>
      <SavedSearchesContext value={watchedSavedSearches(store)}>
        <InboxProvider mailboxes={mailboxes}>
          <CommandPaletteProvider>
            <Window />
          </CommandPaletteProvider>
        </InboxProvider>
      </SavedSearchesContext>
    </AccountContext>,
  );
  await screen.findByRole('button', { name: /Lunch on Friday/u });
  return state;
};

// The Saved Search row's context menu item titled `title`, chosen.
const choose = async (name: string, title: string) => {
  let node = screen.getByRole('button', { name }).parent;
  while (node !== null && node.type !== 'UnwiredContextMenu') {
    node = node.parent;
  }
  ok(node !== null);
  const sections: ReadonlyArray<{
    items: ReadonlyArray<{ id: string; title: string }>;
  }> = node.props.sections;
  const item = sections
    .flatMap(({ items }) => items)
    .find((each) => each.title === title);
  ok(item !== undefined);
  await fireEvent(node, 'select', { nativeEvent: { id: item.id } });
};

// Chooses Rename… on `name`'s row and answers the prompt with `entered`.
const rename = async (name: string, entered: string) => {
  const prompt = jest.spyOn(Alert, 'prompt').mockReturnValue(undefined);
  await choose(name, 'Rename…');
  const [title, detail, buttons, , value] = prompt.mock.calls[0] ?? [];
  prompt.mockRestore();
  expect([title, detail, value]).toStrictEqual([
    'Rename Search',
    `Enter a new name for “${name}”.`,
    name,
  ]);
  ok(Array.isArray(buttons));
  await act(async () => {
    buttons[1]?.onPress?.(entered);
  });
};

describe('iPhone Saved Searches', () => {
  it('lists the Profile’s Saved Searches and opens one headed with its name, until the text changes', async () => {
    expect.hasAssertions();
    await show();
    await screen.findByRole('header', { name: 'Saved Searches' });
    // Another Profile's Saved Search is never listed.
    expect(screen.queryByText('Work leases')).toBeNull();

    await fireEvent.press(
      screen.getByRole('button', { name: 'Contracts 2026' }),
    );
    await screen.findByText('Contracts 2026 · Saved search · 2 results');
    const field = screen.getByLabelText('Search senders and subjects');
    expect(field.props.defaultValue).toBe('contract');
    expect(
      screen.queryByRole('button', { name: /Lunch on Friday/u }),
    ).toBeNull();

    // Other text makes it an ordinary search.
    await fireEvent.changeText(field, 'contracts');
    expect(screen.queryByText(/Saved search ·/u)).toBeNull();
    await screen.unmount();
  });

  it('searches only a Saved Search’s own mailbox, even after a search widened to every mailbox, and widening it ends the Saved Search', async () => {
    expect.hasAssertions();
    await show();
    const scoped = await screen.findByRole('button', {
      name: 'Alex’s contracts',
    });
    await fireEvent.press(scoped);
    await screen.findByText('Alex’s contracts · Saved search · 1 result');
    expect(
      screen.queryByRole('button', { name: /Draft contract/u }),
    ).toBeNull();

    // All Mailboxes makes it an ordinary search of every mailbox.
    await fireEvent.press(screen.getByRole('radio', { name: 'All Mailboxes' }));
    await screen.findByRole('button', { name: /Draft contract/u });
    expect(screen.queryByText(/Saved search ·/u)).toBeNull();

    // Choosing it again searches its mailbox alone.
    await fireEvent.press(scoped);
    await screen.findByText('Alex’s contracts · Saved search · 1 result');
    expect(
      screen.queryByRole('button', { name: /Draft contract/u }),
    ).toBeNull();
    await screen.unmount();
  });

  it('renames and deletes from the row’s context menu; a blank name or a refused write changes nothing and says so', async () => {
    expect.hasAssertions();
    const state = await show();
    await screen.findByRole('button', { name: 'Contracts 2026' });
    const alert = jest.spyOn(Alert, 'alert').mockReturnValue(undefined);

    await rename('Contracts 2026', '   ');
    state.locked = true;
    await rename('Contracts 2026', 'Leases');
    await choose('Contracts 2026', 'Delete Search');
    await act(async () => {
      await Promise.resolve();
    });
    expect(
      screen.getByRole('button', { name: 'Contracts 2026' }),
    ).toBeVisible();

    state.locked = false;
    await rename('Contracts 2026', 'Leases');
    await screen.findByRole('button', { name: 'Leases' });
    await choose('Leases', 'Delete Search');
    await act(async () => {
      await Promise.resolve();
    });
    expect(screen.queryByRole('button', { name: 'Leases' })).toBeNull();
    // Without any, the section is absent.
    await choose('Alex’s contracts', 'Delete Search');
    await act(async () => {
      await Promise.resolve();
    });
    expect(screen.queryByRole('header', { name: 'Saved Searches' })).toBeNull();
    expect(alert.mock.calls).toStrictEqual([
      ['Search Not Renamed', 'Enter a name for the search.'],
      [
        'Search Not Renamed',
        'This iPhone couldn’t rename the search. Try again.',
      ],
      [
        'Search Not Deleted',
        'This iPhone couldn’t delete the search. Try again.',
      ],
    ]);
    alert.mockRestore();
    await screen.unmount();
  });
});
