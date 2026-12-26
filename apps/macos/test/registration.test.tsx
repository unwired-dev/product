import assert from 'node:assert/strict';

import type {
  Registration,
  SignInProvider,
} from '@private-email/mail-core/registration';
import type {
  RegistrationScenario,
  SyntheticRegistrationScenario,
} from '@private-email/mail-core/testing/registration-scenarios';
import type { TurboModule } from 'react-native';

import { english } from '@private-email/localization';
import { createBlockedSenders } from '@private-email/mail-core/blocked-senders';
import { ownerOf } from '@private-email/mail-core/drafts';
import { createInboxStore } from '@private-email/mail-core/inbox-store';
import { createMailboxes } from '@private-email/mail-core/mailboxes';
import {
  createRegistration,
  defaultProfile,
  mailboxesOf,
  profilesOf,
} from '@private-email/mail-core/registration';
import {
  createSyntheticGmail,
  syntheticConnections,
} from '@private-email/mail-core/testing/gmail-mailbox';
import { createSyntheticImap } from '@private-email/mail-core/testing/imap-mailbox';
import {
  createRegistrationScenario,
  createTwoProfileRegistration,
  syntheticTrustedDevice,
} from '@private-email/mail-core/testing/registration-scenarios';
import { syntheticMailboxes } from '@private-email/mail-core/testing/registration-vault';
import { connectionPalette, palette } from '@private-email/mail-core/theme';
import {
  act,
  fireEvent,
  render,
  screen,
  waitFor,
  within,
} from '@testing-library/react-native';
import { useContext, useLayoutEffect, useMemo, useState } from 'react';
import {
  AccessibilityInfo,
  AppState,
  DeviceEventEmitter,
  Pressable,
  ScrollView,
  StyleSheet,
  Text,
  TurboModuleRegistry,
  View,
} from 'react-native';

import type { Selection } from '../src/inbox.tsx';
import type { MailboxView } from '../src/sidebar.tsx';

import { BlockedSendersContext } from '../src/blocked-senders.tsx';
import { CommandBar, CommandPaletteProvider } from '../src/command-palette.tsx';
import { Inbox } from '../src/inbox.tsx';
import { InboxProvider } from '../src/mailbox.tsx';
import { MessageDetail } from '../src/message-detail.tsx';
import { AccountContext, RegistrationGate } from '../src/registration-gate.tsx';
import { openSettings } from '../src/settings-window.ts';
import { Mailboxes } from '../src/sidebar.tsx';
import { sheetShown } from './native-alert.ts';
import { chooseMenuItem } from './native-menu.ts';
import {
  MacWindows,
  closeSettings,
  commandComma,
  folderChoice,
  folderChoiceParent,
  folderChoiceSheet,
  inboxFocused,
  reopenSettingsWhileClosing,
  settingsOpen,
  settingsOpenings,
  settingsWindow,
} from './settings-window.tsx';
import { started } from './started.ts';

// Observe sheet withdrawal at commit, before React flushes passive unmount cleanup.
function ConfirmationCommitProbe({
  inspect,
}: {
  readonly inspect: () => void;
}) {
  useLayoutEffect(inspect, [inspect]);
  return null;
}

// A connected Inbox's account page lists none of this list's IMAP folders.
// oxlint-disable-next-line vitest/prefer-import-in-mock -- Jest's host adapter boundary.
jest.mock('../src/private-storage.ts', () => {
  const none: readonly never[] = [];
  return {
    __esModule: true,
    mailboxes: {
      getSnapshot: () => none,
      subscribe: () => () => undefined,
      load: async () => undefined,
    },
  };
});

// The four characters of a Recovery Key that confirm it: its end, without separators.
const lastFour = (key: string) => key.replaceAll('-', '').slice(-4);

// The Recovery Key this device holds for its Product Account's current keys.
const recoveryKeyOf = (synthetic: SyntheticRegistrationScenario) => {
  const key = synthetic.device.productSync.vault?.recoveryKey;
  assert.ok(key !== undefined);
  return key;
};

// A Google Product Account another window of this process signed in to, before the test's store
// opens it; its Recovery Key is confirmed unless the journey needs it pending.
const signedIn = async ({
  scenario = 'registration-success',
  confirmKey = true,
}: Readonly<{
  scenario?: RegistrationScenario;
  confirmKey?: boolean;
}> = {}) => {
  const synthetic = await createRegistrationScenario(scenario);
  const setup = createRegistration(synthetic.vault);
  await setup.register('google');
  if (confirmKey) {
    await setup.confirmRecoveryKey(lastFour(recoveryKeyOf(synthetic)));
  }
  return { synthetic, setup };
};

// Connects an IMAP mailbox with the password the synthetic server accepts, sending through
// smtp.example.invalid; returns its connection.
const connectImap = async (
  { synthetic, setup }: Awaited<ReturnType<typeof signedIn>>,
  mailbox: Readonly<{ address: string; host: string; username: string }>,
) => {
  await setup.connectImap({
    ...mailbox,
    port: 993,
    password: synthetic.imap.password,
    smtp: {
      host: 'smtp.example.invalid',
      port: 465,
      security: 'tls',
      username: mailbox.username,
    },
  });
  const connection = mailboxesOf(setup.getSnapshot().snapshot).find(
    ({ address }) => address === mailbox.address,
  )?.id;
  assert.ok(connection !== undefined);
  return connection;
};

const alex = syntheticMailboxes['alex@example.invalid'];

// The app's Inbox composition: one controlled Gmail mailbox per connection of `registration`.
const gmailMailboxes = (
  registration: Pick<Registration, 'subscribe' | 'getSnapshot'>,
  connections: Parameters<typeof syntheticConnections>[0],
) => createMailboxes(syntheticConnections(connections), registration);

// The Inbox a connected account opens, over a synthetic Gmail mailbox per connection.
function ConnectedInbox() {
  const account = useContext(AccountContext);
  const listed = JSON.stringify(account?.mailboxes ?? []);
  const mailboxes = useMemo(() => {
    const connections = mailboxesOf({ mailboxes: listed });
    return gmailMailboxes(
      {
        subscribe: () => () => undefined,
        getSnapshot: () => ({
          snapshot: {
            kind: 'connected',
            productAccountId: 'synthetic-product-account',
            signInProvider: 'google',
            mailboxes: listed,
          },
          busy: false,
          failed: false,
        }),
      },
      Object.fromEntries(
        connections.map(({ id, address }) => [
          id,
          createSyntheticGmail({ address, messages: 2 }),
        ]),
      ),
    );
  }, [listed]);
  return (
    <InboxProvider mailboxes={mailboxes}>
      <Shell
        onSelect={() => undefined}
        selected={undefined}
      />
    </InboxProvider>
  );
}

// The Mailboxes column beside the message list, as the window composes them.
function Shell(props: Omit<Parameters<typeof Inbox>[0], 'view' | 'onView'>) {
  const [view, setView] = useState<MailboxView>({});
  return (
    <>
      <Mailboxes
        view={view}
        onView={setView}
        onProfile={() => undefined}
      />
      <Inbox
        {...props}
        onView={setView}
        view={view}
      />
    </>
  );
}

// The native Commands… menu, whose Command-K names the key window to every window's JavaScript.
const commandMenu = () => {
  const get = TurboModuleRegistry.get.bind(TurboModuleRegistry);
  // The windows whose first responder the palette asked AppKit to keep, and to restore.
  const focus = { saved: [] as string[], restored: [] as string[] };
  const menu: TurboModule &
    Readonly<{
      addListener: () => void;
      removeListeners: () => void;
      saveFocus: (window: string) => void;
      restoreFocus: (window: string) => void;
    }> = {
    addListener: () => undefined,
    removeListeners: () => undefined,
    saveFocus: (window) => {
      focus.saved.push(window);
    },
    restoreFocus: (window) => {
      focus.restored.push(window);
    },
  };
  const module = jest
    .spyOn(TurboModuleRegistry, 'get')
    // The Settings window's methods of the same module stay as the test host provides them.
    .mockImplementation((name) =>
      name === 'UnwiredCommands' ? { ...get(name), ...menu } : get(name),
    );
  return {
    choose: async (windowId: string) => {
      await act(async () => {
        DeviceEventEmitter.emit('openCommandPalette', {
          window: `inbox-window-${windowId}`,
        });
        await Promise.resolve();
      });
    },
    focus,
    restore: () => {
      module.mockRestore();
    },
  };
};

// A window's gate whose screens show only its Command Palette bar, as the window composes them.
// Another window of the app signs in or out; this one learns of it at its next restore.
const renderBarWindow = async (initially: 'connected' | 'signed-out') => {
  const synthetic = await createRegistrationScenario('registration-success');
  const elsewhere = createRegistration(synthetic.vault);
  const connect = async (provider: SignInProvider) => {
    await elsewhere.register(provider);
    await elsewhere.confirmRecoveryKey(lastFour(recoveryKeyOf(synthetic)));
    await elsewhere.addMailbox();
  };
  if (initially === 'connected') {
    await connect('google');
  }
  const store = createRegistration(synthetic.vault);
  await render(
    <CommandPaletteProvider windowId="bar">
      <RegistrationGate
        store={started(store)}
        preview={false}>
        <CommandBar />
      </RegistrationGate>
    </CommandPaletteProvider>,
  );
  const restore = async () => {
    await act(async () => {
      await store.restore();
    });
  };
  return {
    connect: async (provider: SignInProvider) => {
      await connect(provider);
      await restore();
    },
    signOut: async () => {
      await elsewhere.signOut();
      await restore();
    },
  };
};

// Presses a Trusted Device's row, which opens its detail.
const openDevice = async (name: string) => {
  const row = await screen.findByRole('button', {
    name: new RegExp(`^(?:[a-z]+, )?${name}, `, 'iu'),
  });
  await act(async () => {
    await fireEvent.press(row);
  });
};

// Welcome comes first; its Continue opens Sign In and its sign-in actions.
const continueToSignIn = async () => {
  await act(async () => {
    await fireEvent.press(
      await screen.findByRole('button', { name: 'Continue' }),
    );
  });
};

const openAccount = async () => {
  const account = await screen.findByRole('button', { name: 'Settings' });
  await act(async () => {
    await fireEvent.press(account);
  });
};

// Opens a destination from the account page's Settings sidebar.
const settings = async (destination: string) => {
  const item = await screen.findByRole('button', { name: destination });
  await act(async () => {
    await fireEvent.press(item);
  });
};

type Host = Parameters<typeof fireEvent>[0];

// A list's cell, which reports its layout and focus to the list.
const isCell = (node: Host) =>
  typeof node.type === 'string' &&
  node.props.onFocusCapture !== undefined &&
  node.props.onLayout !== undefined;

const cellsOf = (node: Host): Host[] =>
  isCell(node)
    ? [node]
    : node.children.flatMap((child) =>
        typeof child === 'string' ? [] : cellsOf(child),
      );

// Lays out the cells `list` has mounted 40 points tall in order, after the spacers that stand in
// for the cells it has not, as AppKit would.
const layOutCells = (list: Host) => {
  let y = 0;
  for (const child of cellsOf(list)[0]?.parent?.children ?? []) {
    if (typeof child !== 'string' && isCell(child)) {
      fireEvent(child, 'layout', {
        nativeEvent: { layout: { x: 0, y, width: 600, height: 40 } },
      });
      y += 40;
    } else if (typeof child !== 'string') {
      y += Number(StyleSheet.flatten(child.props.style)?.height ?? 0);
    }
  }
};

// The scroll view `node` scrolls in.
const scrollViewOf = (
  node: Parameters<typeof fireEvent.scroll>[0],
): Parameters<typeof fireEvent.scroll>[0] =>
  node.props.onScroll === undefined && node.parent !== null
    ? scrollViewOf(node.parent)
    : node;

describe('product registration', () => {
  it('opens a New Message window on the Inbox while setup waits, and closes it on sign-out', async () => {
    expect.hasAssertions();
    const { synthetic, setup } = await signedIn({ confirmKey: false });
    await setup.addMailbox();
    const store = createRegistration(synthetic.vault);
    const close = jest.fn<undefined, []>();
    await render(
      <RegistrationGate
        store={started(store)}
        preview={false}
        onClose={close}>
        <Text>Composer</Text>
      </RegistrationGate>,
    );
    // An Inbox window would show the account page first; this window never does.
    await expect(screen.findByText('Composer')).resolves.toBeVisible();
    expect(close).not.toHaveBeenCalled();
    await setup.signOut();
    await act(async () => {
      await store.restore();
    });
    expect(screen.queryByText('Composer')).toBeNull();
    expect(close.mock.calls).toStrictEqual([[]]);
  });

  it('closes a Draft window when foreground verification replaces its Product Account', async () => {
    expect.hasAssertions();
    const { synthetic, setup } = await signedIn();
    await setup.addMailbox();
    const store = createRegistration(synthetic.vault);
    const close = jest.fn<undefined, []>();
    await render(
      <RegistrationGate
        store={started(store)}
        preview={false}
        onClose={close}>
        <Text>Original account Draft</Text>
      </RegistrationGate>,
    );
    await screen.findByText('Original account Draft');
    // Another window replaced the native account while this window was inactive.
    await setup.signOut();
    await setup.register('apple');
    await setup.addMailbox();
    await act(async () => {
      await store.resume();
    });
    expect(screen.queryByText('Original account Draft')).toBeNull();
    expect(close.mock.calls).toStrictEqual([[]]);
  });

  it("opens a named IMAP mailbox's password entry in Email Accounts (#2463)", async () => {
    /* oxlint-disable vitest/max-expects -- One journey checks the form, its scroll and Settings navigation. */
    /* oxlint-disable typescript/no-unsafe-type-assertion -- Untyped React Native native-method stubs. */
    expect.hasAssertions();
    const imap = createSyntheticImap({
      address: 'alex@icloud.example.invalid',
    });
    const account = await signedIn();
    const connection = await connectImap(account, {
      address: 'alex@icloud.example.invalid',
      host: 'imap.mail.me.com',
      username: 'alex@icloud.example.invalid',
    });
    const store = createRegistration(account.synthetic.vault);
    const connections = createMailboxes(
      syntheticConnections({}, { [connection]: imap.native }),
      store,
    );
    await render(
      <MacWindows store={store}>
        <RegistrationGate
          store={started(store)}
          preview={false}>
          <InboxProvider
            mailboxes={{
              ...connections,
              getSnapshot: connections.getConnections,
            }}>
            <Shell
              onSelect={() => undefined}
              selected={undefined}
            />
          </InboxProvider>
        </RegistrationGate>
      </MacWindows>,
    );
    const repair = {
      name: 'Enter the Password for alex@icloud.example.invalid Again',
    };
    // The form sits 640 points down the Settings content; the request scrolls to it.
    const scrolled = jest
      .spyOn(ScrollView.prototype, 'scrollTo')
      .mockReturnValue(undefined);
    jest.spyOn(View.prototype as never, 'measureLayout').mockImplementation(((
      _relative: unknown,
      success: (...values: number[]) => void,
    ) => {
      success(0, 640, 320, 400);
    }) as never);
    const request = async () => {
      await act(async () => {
        openSettings(
          'account-synthetic-product-subject',
          'mailboxes',
          connection,
        );
      });
    };
    // From another destination, Email Accounts opens with that mailbox's entry.
    await openAccount();
    await request();
    expect(scrolled).toHaveBeenCalledWith({ y: 640 });
    expect(
      settingsWindow().getByRole('header', { name: 'iCloud Mail' }),
    ).toBeVisible();
    expect(settingsWindow().queryByRole('button', repair)).toBeNull();
    // Once closed, another request opens it again in the open Email Accounts.
    await act(async () => {
      await fireEvent.press(
        settingsWindow().getByRole('button', { name: 'Cancel' }),
      );
    });
    expect(settingsWindow().getByRole('button', repair)).toBeVisible();
    // Moving to another page and back leaves it closed.
    for (const name of ['Language', 'Email Accounts']) {
      await act(async () => {
        await fireEvent.press(settingsWindow().getByRole('button', { name }));
      });
    }
    expect(settingsWindow().getByRole('button', repair)).toBeVisible();
    await request();
    expect(
      settingsWindow().getByRole('header', { name: 'iCloud Mail' }),
    ).toBeVisible();
  });

  /* oxlint-enable vitest/max-expects */

  it('chooses Spam and Trash folders for an IMAP connection from the All Mail Inbox notice', async () => {
    expect.hasAssertions();
    const imap = createSyntheticImap();
    imap.deliver('INBOX', { subject: 'Kept IMAP message' });
    imap.addFolder('Bulk Mail');
    imap.addFolder('Deleted Messages');
    const account = await signedIn();
    const connection = await connectImap(account, {
      address: 'alex@example.invalid',
      host: 'imap.example.invalid',
      username: 'alex',
    });
    const store = createRegistration(account.synthetic.vault);
    const connections = createMailboxes(
      syntheticConnections({}, { [connection]: imap.native }),
      store,
    );
    const mailboxes = {
      ...connections,
      getSnapshot: connections.getConnections,
    };
    await render(
      <MacWindows
        store={store}
        mailboxes={mailboxes}>
        <RegistrationGate
          store={started(store)}
          preview={false}>
          <InboxProvider mailboxes={mailboxes}>
            <Shell
              onSelect={() => undefined}
              selected={undefined}
            />
          </InboxProvider>
        </RegistrationGate>
      </MacWindows>,
    );
    await act(async () => {
      await fireEvent.press(
        await screen.findByRole('button', {
          name: 'All Mail. In All Mailboxes',
        }),
      );
    });
    await expect(
      screen.findByText('alex@example.invalid isn’t included'),
    ).resolves.toBeVisible();
    await act(async () => {
      await fireEvent.press(
        screen.getByRole('button', { name: 'Choose Folders…' }),
      );
    });
    expect(
      folderChoiceSheet().getByRole('header', {
        name: 'Choose Spam and Trash Folders',
      }),
    ).toBeVisible();
    const choose = async (role: string, folder: string) => {
      await act(async () => {
        await fireEvent.press(
          folderChoiceSheet().getByRole('button', { name: role }),
        );
      });
      await chooseMenuItem(folder);
    };
    await choose('Spam', 'Bulk Mail');
    await choose('Trash', 'Deleted Messages');
    await act(async () => {
      await fireEvent.press(
        folderChoiceSheet().getByRole('button', { name: 'Save' }),
      );
    });
    await waitFor(() => {
      expect(folderChoice()).toBeNull();
    });
    expect(mailboxesOf(store.getSnapshot().snapshot)[0]?.folders).toStrictEqual(
      { junk: 'Bulk Mail', trash: 'Deleted Messages' },
    );
  });

  it('chooses and changes Spam and Trash folders for an IMAP connection in a sheet from Settings › Email Accounts, asking again for a removed folder', async () => {
    /* oxlint-disable vitest/max-expects -- One journey proves the needed row, the sheet on Settings, the chosen row and a removed folder. */
    expect.hasAssertions();
    const imap = createSyntheticImap();
    imap.deliver('INBOX', { subject: 'Kept IMAP message' });
    imap.addFolder('Bulk Mail');
    imap.addFolder('Deleted Messages');
    const account = await signedIn();
    const connection = await connectImap(account, {
      address: 'alex@example.invalid',
      host: 'imap.example.invalid',
      username: 'alex',
    });
    const store = createRegistration(account.synthetic.vault);
    const connections = createMailboxes(
      syntheticConnections({}, { [connection]: imap.native }),
      store,
    );
    const mailboxes = {
      ...connections,
      getSnapshot: connections.getConnections,
    };
    await render(
      <MacWindows
        store={store}
        mailboxes={mailboxes}>
        <RegistrationGate
          store={started(store)}
          preview={false}>
          <InboxProvider mailboxes={mailboxes}>
            <Shell
              onSelect={() => undefined}
              selected={undefined}
            />
          </InboxProvider>
        </RegistrationGate>
      </MacWindows>,
    );
    await openAccount();
    await settings('Email Accounts');
    await expect(
      settingsWindow().findByRole('header', { name: 'Spam and Trash Folders' }),
    ).resolves.toBeVisible();
    const button = (label: string) =>
      settingsWindow().getByRole('button', {
        name: `${label} alex@example.invalid`,
      });
    expect(
      settingsWindow().getByText('Spam and Trash not chosen · not in All Mail'),
    ).toBeVisible();
    expect(
      settingsWindow().getByText(
        'Its server doesn’t mark which folders hold Spam and Trash. Until you choose both, this account isn’t included in All Mail.',
      ),
    ).toBeVisible();
    expect(button('Choose Folders…')).toBeVisible();
    const choose = async (role: string, folder: string) => {
      await act(async () => {
        await fireEvent.press(
          folderChoiceSheet().getByRole('button', { name: role }),
        );
      });
      await chooseMenuItem(folder);
    };
    // The sheet opens on the Settings window.
    await act(async () => {
      await fireEvent.press(button('Choose Folders…'));
    });
    expect(folderChoiceParent()).toBe('settings-window');
    await choose('Spam', 'Bulk Mail');
    await choose('Trash', 'Deleted Messages');
    // A save that fails keeps the sheet open, with the reason announced.
    account.synthetic.backend.offline = true;
    const save = async () => {
      await act(async () => {
        await fireEvent.press(
          folderChoiceSheet().getByRole('button', { name: 'Save' }),
        );
      });
    };
    await save();
    await waitFor(() => {
      expect(
        AccessibilityInfo.announceForAccessibility,
      ).toHaveBeenLastCalledWith(
        'Couldn’t save your folder choices. Check your connection and try again. Your previous folders are still in use.',
      );
    });
    account.synthetic.backend.offline = false;
    await save();
    await waitFor(() => {
      expect(folderChoice()).toBeNull();
    });
    // Saved, the row names the chosen folders and offers to change them.
    await waitFor(() => {
      expect(button('Change…')).toBeVisible();
    });
    expect(
      settingsWindow().getByText(
        'Spam: Bulk Mail · Trash: Deleted Messages · chosen by you',
      ),
    ).toBeVisible();
    expect(
      settingsWindow().getByText(
        'Its server doesn’t mark these folders, so you chose them. All Mail leaves out messages in Spam and Trash.',
      ),
    ).toBeVisible();
    expect(mailboxesOf(store.getSnapshot().snapshot)[0]?.folders).toStrictEqual(
      { junk: 'Bulk Mail', trash: 'Deleted Messages' },
    );
    // Change… reopens the sheet with the saved folders, ready to save again.
    await act(async () => {
      await fireEvent.press(button('Change…'));
    });
    expect(
      folderChoiceSheet()
        .getAllByRole('button', { name: /^(?:Spam|Trash)$/u })
        .map((choice): unknown => choice.props.accessibilityValue?.text),
    ).toStrictEqual(['Bulk Mail', 'Deleted Messages']);
    expect(
      folderChoiceSheet().getByRole('button', { name: 'Save' }),
    ).toBeEnabled();
    await act(async () => {
      await fireEvent.press(
        folderChoiceSheet().getByRole('button', { name: 'Cancel' }),
      );
    });
    expect(folderChoice()).toBeNull();
    // A chosen folder removed at the server leaves the connection out of All Mail again.
    imap.removeFolder('Bulk Mail');
    await act(connections.load);
    expect(
      settingsWindow().getByText('Spam not chosen · not in All Mail'),
    ).toBeVisible();
    expect(button('Choose Folders…')).toBeVisible();
    // Once its server marks both, the group leaves Settings.
    imap.addFolder('Junk', ['junk']);
    imap.addFolder('Trash', ['trash']);
    await act(connections.load);
    expect(
      settingsWindow().queryByRole('header', {
        name: 'Spam and Trash Folders',
      }),
    ).toBeNull();
  });
  /* oxlint-enable vitest/max-expects */

  it('colors each Profile’s accounts in Settings › Accounts, their unread dots take it, and a failed save keeps the last color with Try Again', async () => {
    /* oxlint-disable vitest/max-expects -- One journey proves the per-Profile rows, a saved color in the list and a failed save retried. */
    expect.hasAssertions();
    const { sync, vault, work } = await createTwoProfileRegistration();
    const store = createRegistration(vault);
    const other = syntheticMailboxes['other@example.invalid'];
    const mailboxes = gmailMailboxes(store, {
      [alex]: createSyntheticGmail({ messages: 1 }),
      [other]: createSyntheticGmail({
        address: 'other@example.invalid',
        messages: 1,
      }),
    });
    await render(
      <MacWindows store={store}>
        <RegistrationGate
          store={started(store)}
          preview={false}>
          <InboxProvider mailboxes={mailboxes}>
            <Shell
              onSelect={() => undefined}
              selected={undefined}
            />
          </InboxProvider>
        </RegistrationGate>
      </MacWindows>,
    );
    const unreadDot = async () =>
      StyleSheet.flatten(
        within(
          await screen.findByRole('button', { name: /Synthetic message 0/u }),
        ).getByTestId('unread-dot').props.style,
      ).backgroundColor;
    // Without a color, the unread dot keeps the accent.
    await expect(unreadDot()).resolves.toBe(palette.light.accentUnread);
    await openAccount();
    await settings('Accounts');
    const page = settingsWindow();
    // Each Profile lists its own accounts, each naming its color in words.
    await expect(
      page.findByRole('header', { name: 'Primary Profile' }),
    ).resolves.toBeVisible();
    expect(page.getByRole('header', { name: 'Work' })).toBeVisible();
    expect(
      page.getByLabelText('Gmail, alex@example.invalid, No color'),
    ).toBeVisible();
    expect(
      page.getByLabelText('Gmail, other@example.invalid, No color'),
    ).toBeVisible();
    const choose = async (address: string, color: string) => {
      await act(async () => {
        await fireEvent.press(
          page.getByRole('button', { name: `Color for ${address}` }),
        );
      });
      await chooseMenuItem(color);
    };
    await choose('alex@example.invalid', 'Teal');
    await expect(
      page.findByLabelText('Gmail, alex@example.invalid, Teal'),
    ).resolves.toBeVisible();
    expect(
      page.getByLabelText('Gmail, other@example.invalid, No color'),
    ).toBeVisible();
    // The color syncs with the connection, and its unread dot takes it.
    const colors = () =>
      mailboxesOf(store.getSnapshot().snapshot).map(({ profile, color }) => [
        profile,
        color,
      ]);
    expect(colors()).toStrictEqual([
      [defaultProfile, 'teal'],
      [work, undefined],
    ]);
    await expect(unreadDot()).resolves.toBe(connectionPalette.light.teal);
    // Offline, a new color is not saved: the row keeps Teal and the toast offers Try Again.
    sync.offline = true;
    await choose('alex@example.invalid', 'Green');
    await expect(
      page.findByLabelText(
        'Couldn’t save Green. alex@example.invalid stays Teal.',
      ),
    ).resolves.toBeOnTheScreen();
    expect(
      page.getByText('Couldn’t save Green. Gmail stays Teal.'),
    ).toBeOnTheScreen();
    expect(AccessibilityInfo.announceForAccessibility).toHaveBeenLastCalledWith(
      'Couldn’t save Green. alex@example.invalid stays Teal.',
    );
    expect(
      page.getByLabelText('Gmail, alex@example.invalid, Teal'),
    ).toBeVisible();
    expect(colors()[0]).toStrictEqual([defaultProfile, 'teal']);
    sync.offline = false;
    await act(async () => {
      await fireEvent.press(page.getByRole('button', { name: 'Try Again' }));
    });
    await expect(
      page.findByLabelText('Gmail, alex@example.invalid, Green'),
    ).resolves.toBeVisible();
    expect(colors()[0]).toStrictEqual([defaultProfile, 'green']);
    await expect(unreadDot()).resolves.toBe(connectionPalette.light.green);
    /* oxlint-enable vitest/max-expects */
  });

  it('reorders each Profile’s accounts in Settings › Accounts by dragging, the keyboard and VoiceOver, returns them to the standard order, and retries a failed save', async () => {
    /* oxlint-disable vitest/max-expects -- One journey proves the per-Profile order, each way to move, the standard order and a failed save retried. */
    expect.hasAssertions();
    const { registration, sync, vault, work } =
      await createTwoProfileRegistration();
    await registration.addMailbox('microsoft-graph');
    const store = createRegistration(vault);
    await render(
      <MacWindows store={store}>
        <RegistrationGate
          store={started(store)}
          preview={false}>
          <InboxProvider
            mailboxes={gmailMailboxes(store, {
              [alex]: createSyntheticGmail({ messages: 0 }),
            })}>
            <Shell
              onSelect={() => undefined}
              selected={undefined}
            />
          </InboxProvider>
        </RegistrationGate>
      </MacWindows>,
    );
    const order = (profile: string) =>
      mailboxesOf(store.getSnapshot().snapshot)
        .filter((mailbox) => mailbox.profile === profile)
        .map(({ address }) => address);
    await openAccount();
    await settings('Accounts');
    const page = settingsWindow();
    const row = async (label: string) => page.findByLabelText(label);
    const alexRow = 'Gmail, alex@example.invalid, No color';
    const caseyRow = 'Microsoft, casey@example.invalid, No color';
    await expect(row(caseyRow)).resolves.toBeVisible();
    expect(
      page.getByText(
        'Drag a connection to reorder it within its Profile. Order and colors sync to your other devices.',
      ),
    ).toBeVisible();
    expect(order(defaultProfile)).toStrictEqual([
      'alex@example.invalid',
      'casey@example.invalid',
    ]);
    // Work's only account has nowhere to move.
    const otherRow = await row('Gmail, other@example.invalid, No color');
    expect(otherRow.props.accessibilityActions).toStrictEqual([]);
    // Dragged a row's height down, Gmail moves below Microsoft.
    const alexText = await row(alexRow);
    await fireEvent(alexText, 'responderGrant', {
      nativeEvent: { pageY: 100 },
    });
    await fireEvent(alexText, 'responderMove', { nativeEvent: { pageY: 160 } });
    await fireEvent(alexText, 'responderRelease', {
      nativeEvent: { pageY: 160 },
    });
    await waitFor(() => {
      expect(order(defaultProfile)).toStrictEqual([
        'casey@example.invalid',
        'alex@example.invalid',
      ]);
    });
    expect(order(work)).toStrictEqual(['other@example.invalid']);
    // Option-Command-Up on the row's focusable view, around its Settings row, moves it back up.
    const alexMoved = await row(alexRow);
    const keyed = alexMoved.parent?.parent;
    assert.ok(keyed);
    expect(keyed.props.focusable).toBe(true);
    await fireEvent(keyed, 'keyDown', {
      nativeEvent: { key: 'ArrowUp', altKey: true, metaKey: true },
    });
    await waitFor(() => {
      expect(order(defaultProfile)).toStrictEqual([
        'alex@example.invalid',
        'casey@example.invalid',
      ]);
    });
    // VoiceOver's Move Down moves it down again.
    let moved = await row(alexRow);
    await waitFor(async () => {
      moved = await row(alexRow);
      expect(moved.props.accessibilityActions).toStrictEqual([
        { name: 'Move Down' },
      ]);
    });
    await fireEvent(moved, 'accessibilityAction', {
      nativeEvent: { actionName: 'Move Down' },
    });
    await waitFor(() => {
      expect(order(defaultProfile)).toStrictEqual([
        'casey@example.invalid',
        'alex@example.invalid',
      ]);
    });
    // Offline, Use Standard Order changes nothing and offers Try Again.
    sync.offline = true;
    const standard = await page.findByRole('button', {
      name: 'Use Standard Order',
    });
    await waitFor(() => {
      expect(standard).toBeEnabled();
    });
    await act(async () => {
      await fireEvent.press(standard);
    });
    await expect(
      page.findByText('The accounts couldn’t be reordered'),
    ).resolves.toBeOnTheScreen();
    expect(AccessibilityInfo.announceForAccessibility).toHaveBeenLastCalledWith(
      'The accounts couldn’t be reordered',
    );
    expect(order(defaultProfile)).toStrictEqual([
      'casey@example.invalid',
      'alex@example.invalid',
    ]);
    sync.offline = false;
    await act(async () => {
      await fireEvent.press(page.getByRole('button', { name: 'Try Again' }));
    });
    await waitFor(() => {
      expect(order(defaultProfile)).toStrictEqual([
        'alex@example.invalid',
        'casey@example.invalid',
      ]);
    });
    /* oxlint-enable vitest/max-expects */
  });

  // #3562: verification that starts while a signature is typed, as on activation, keeps taking keys,
  // and a save still pending keeps the text typed after it.
  it('keeps taking keys in a signature while the account is verified and an earlier save is pending', async () => {
    expect.hasAssertions();
    const { synthetic, setup } = await signedIn();
    await setup.addMailbox();
    const vault = synthetic.relaunch();
    let beforeRead: (() => Promise<void>) | undefined = undefined;
    const store = createRegistration({
      ...vault,
      registration: async () => {
        const hook = beforeRead;
        beforeRead = undefined;
        await hook?.();
        return vault.registration();
      },
    });
    // Holds the store's next native read until resolved; `entered` once it waits there.
    const hold = () => {
      let release: () => void = () => undefined;
      // oxlint-disable-next-line promise/avoid-new -- Hold the read until the test releases it.
      const held = new Promise<void>((resolve) => {
        release = resolve;
      });
      // oxlint-disable-next-line promise/avoid-new -- Tell the test that the read waits.
      const entered = new Promise<void>((resolve) => {
        beforeRead = async () => {
          resolve();
          await held;
        };
      });
      return { entered, release };
    };
    await render(
      <MacWindows store={store}>
        <RegistrationGate
          store={started(store)}
          preview={false}>
          <ConnectedInbox />
        </RegistrationGate>
      </MacWindows>,
    );
    await openAccount();
    await settings('Signatures');
    const page = settingsWindow();
    await page.findByLabelText('Signature for alex@example.invalid');
    const editor = () =>
      page.getByLabelText('Signature for alex@example.invalid');
    const row = () =>
      page.getByRole('button', { name: 'alex@example.invalid' });
    const leave = async () => {
      await act(async () => {
        await fireEvent(editor(), 'blur');
      });
    };
    await fireEvent(editor(), 'focus');
    await fireEvent.changeText(editor(), 'Alex');
    const verification = hold();
    let resuming = Promise.resolve();
    await act(async () => {
      resuming = store.resume();
      await verification.entered;
    });
    expect(store.getSnapshot().busy).toBe(true);
    await fireEvent.changeText(editor(), 'Alex Example');
    expect(within(editor()).getByText('Alex Example')).toBeVisible();
    await act(async () => {
      verification.release();
      await resuming;
    });
    await leave();
    await waitFor(() => {
      expect(row()).toHaveAccessibilityValue({ text: 'Alex Example' });
    });

    // A refused Bold keeps the text typed while it was saving.
    await fireEvent(editor(), 'focus');
    await fireEvent(editor(), 'selectionChange', {
      nativeEvent: { selection: { start: 0, end: 4 } },
    });
    synthetic.backend.offline = true;
    const bold = hold();
    await fireEvent.press(page.getByRole('button', { name: 'Bold' }));
    await fireEvent.changeText(editor(), 'Alex Example Ltd');
    await act(async () => {
      bold.release();
    });
    await waitFor(() => {
      expect(store.getSnapshot().signatureFailure).toBeDefined();
    });
    expect(within(editor()).getByText(/Example Ltd/u)).toBeVisible();
    synthetic.backend.offline = false;

    // A clear made before that text's save finishes still clears the signature.
    const typed = hold();
    await leave();
    await fireEvent(editor(), 'focus');
    await fireEvent.changeText(editor(), '');
    await leave();
    await act(async () => {
      typed.release();
    });
    await waitFor(() => {
      expect(row()).toHaveAccessibilityValue({ text: 'None' });
    });

    // Opened again before a save is refused, the editor shows the stored signature again, or the
    // text typed since.
    const refuseReopened = async (typeSince: () => Promise<unknown>) => {
      synthetic.backend.offline = true;
      const refused = hold();
      await fireEvent(editor(), 'focus');
      await fireEvent.changeText(editor(), 'Pat');
      await leave();
      await settings('Appearance');
      await settings('Signatures');
      expect(within(editor()).getByText('Pat')).toBeVisible();
      await typeSince();
      await act(async () => {
        refused.release();
      });
      await waitFor(() => {
        expect(store.getSnapshot().signatureFailure).toBeDefined();
      });
      synthetic.backend.offline = false;
    };
    await refuseReopened(() => Promise.resolve());
    const refused = within(editor()).queryByText('Pat');
    await refuseReopened(async () => {
      await fireEvent(editor(), 'focus');
      await fireEvent.changeText(editor(), 'Pat Example');
    });
    expect({
      refused,
      typed: within(editor()).queryByText('Pat Example') !== null,
    }).toStrictEqual({ refused: null, typed: true });
  });

  it('opens saved Gmail mail offline and verifies registration before retrying', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail({ messages: 2 });
    await createInboxStore(gmail.native).load();
    const other = createSyntheticGmail({
      address: 'other@example.invalid',
      messages: 0,
    });
    const { synthetic, setup } = await signedIn();
    await setup.addMailbox();
    await setup.addMailbox('gmail', true);
    const connected = setup.getSnapshot().snapshot;
    // Google cannot be reached, so both mailboxes open from what this device saved.
    synthetic.google.refreshFailure = 'offline';
    let openMailbox: () => Promise<unknown> = async () => ({
      ...(await gmail.native.openMailbox()),
      availability: 'retry',
    });
    const store = createRegistration(synthetic.vault);
    const mailboxes = gmailMailboxes(store, {
      [alex]: { native: { ...gmail.native, openMailbox: () => openMailbox() } },
      [syntheticMailboxes['other@example.invalid']]: other,
    });
    await render(
      <MacWindows store={store}>
        <RegistrationGate
          store={started(store)}
          preview={false}>
          <InboxProvider mailboxes={mailboxes}>
            <Shell
              onSelect={() => undefined}
              selected={undefined}
            />
          </InboxProvider>
        </RegistrationGate>
      </MacWindows>,
    );
    await expect(
      screen.findByText('Synthetic message 1'),
    ).resolves.toBeVisible();
    const unreachable =
      'Gmail could not be reached. Showing mail saved on this device.';
    await act(async () => {
      await fireEvent.press(
        screen.getByRole('button', { name: 'Inbox. In other@example.invalid' }),
      );
    });
    // The unselected mailbox still explains its problem beside its header, expanded and collapsed,
    // and its Inbox row keeps its unread count.
    const header = `Gmail · alex@example.invalid, ${unreachable}`;
    // The header's state and symbols; colour is not the only signal, since its name carries the
    // problem.
    const shown = () => {
      const button = screen.getByRole('button', { name: header });
      return {
        expanded: button.props.accessibilityState?.expanded,
        symbols: button.children
          .filter((node) => typeof node !== 'string')
          .map(({ props }) => [props.name, props.color]),
        inbox: screen.queryByRole('button', {
          name: 'Inbox. In alex@example.invalid',
        })?.props,
      };
    };
    const expanded = shown();
    await act(async () => {
      await fireEvent.press(screen.getByRole('button', { name: header }));
    });
    const collapsed = shown();
    const symbols = (chevron: string) => [
      expect.anything(),
      ['exclamationmark.triangle.fill', palette.light.statusWarning],
      [chevron, palette.light.textSecondary],
    ];
    expect({
      expanded: {
        ...expanded,
        inbox: [
          expanded.inbox?.accessibilityState?.selected,
          expanded.inbox?.accessibilityValue?.text,
        ],
      },
      collapsed,
      notice: screen.queryByText(/Gmail could not be reached/u),
    }).toStrictEqual({
      expanded: {
        expanded: true,
        symbols: symbols('chevron.down'),
        inbox: [false, '1 unread'],
      },
      collapsed: {
        expanded: false,
        symbols: symbols('chevron.right'),
        inbox: undefined,
      },
      notice: null,
    });
    await act(async () => {
      await fireEvent.press(screen.getByRole('button', { name: header }));
    });
    await act(async () => {
      await fireEvent.press(
        screen.getByRole('button', { name: 'Inbox. In alex@example.invalid' }),
      );
    });
    await openAccount();
    expect(
      settingsWindow().getByText(
        /could not be verified\. Mail saved on this device is available/u,
      ),
    ).toBeVisible();
    await closeSettings();
    gmail.deliver({ subject: 'After verification' });
    synthetic.google.refreshFailure = undefined;
    ({ openMailbox } = gmail.native);
    await act(async () => {
      await fireEvent.press(screen.getByRole('button', { name: 'Try Again' }));
    });
    await expect(
      screen.findByText('After verification'),
    ).resolves.toBeVisible();
    expect({
      snapshot: store.getSnapshot().snapshot,
      problem: screen.getByRole('button', {
        name: 'Inbox. In alex@example.invalid',
      }).props.accessibilityValue?.text,
    }).toStrictEqual({ snapshot: connected, problem: '2 unread' });
  });

  /* oxlint-disable vitest/max-expects -- One journey proves the palette bar, Settings navigation and the way back. */
  it('opens one Settings window from the Inbox and its palette, and returns to the Inbox from it', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail({ messages: 2 });
    const { synthetic, setup } = await signedIn();
    await setup.addMailbox();
    const store = createRegistration(synthetic.vault);
    const mailboxes = gmailMailboxes(store, {
      [alex]: { native: gmail.native },
    });
    const menu = commandMenu();
    try {
      await render(
        <MacWindows store={store}>
          <CommandPaletteProvider windowId="account">
            <RegistrationGate
              store={started(store)}
              preview={false}>
              <InboxProvider mailboxes={mailboxes}>
                <Shell
                  onSelect={() => undefined}
                  selected={undefined}
                />
                <CommandBar />
              </InboxProvider>
            </RegistrationGate>
          </CommandPaletteProvider>
        </MacWindows>,
      );
      await expect(
        screen.findByText('Synthetic message 1'),
      ).resolves.toBeVisible();
      await openAccount();
      const selected = () =>
        settingsWindow()
          .getAllByRole('button', { selected: true })
          .map(({ props }) => props.accessibilityLabel);
      // Settings opens on Account & Devices; another sidebar destination selects itself and shows
      // only its title and groups, beneath the window's own Command Palette bar.
      expect(selected()).toStrictEqual(['Account & Devices']);
      await settings('Email Accounts');
      expect({
        selected: selected(),
        headers: settingsWindow()
          .getAllByRole('header')
          .map(({ props }) => props.accessibilityLabel),
        // The Inbox window keeps its mail beside Settings.
        inbox: screen.getByText('Synthetic message 1'),
      }).toStrictEqual({
        selected: ['Email Accounts'],
        headers: [
          'Accounts',
          'Mail',
          'Composing',
          'Automation',
          'Application',
          'Email Accounts',
          'Accounts',
        ],
        inbox: expect.anything(),
      });
      expect(
        settingsWindow().queryByRole('button', { name: 'Open Inbox' }),
      ).toBeNull();
      // The Inbox palette's Account command reaches the same window, which keeps its place.
      await menu.choose('account');
      expect(screen.getByPlaceholderText('Type a command')).toBeVisible();
      const openings = settingsOpenings();
      await act(async () => {
        await fireEvent.press(screen.getByRole('button', { name: 'Account' }));
      });
      expect({
        opened: settingsOpenings() - openings,
        windows: screen.getAllByTestId('settings-window'),
        selected: selected(),
      }).toStrictEqual({
        opened: 1,
        windows: [expect.anything()],
        selected: ['Email Accounts'],
      });
      // Command-K in the Settings window opens its own palette, whose Inbox command brings an
      // Inbox window forward.
      await act(async () => {
        DeviceEventEmitter.emit('openCommandPalette', {
          window: 'settings-window',
        });
        await Promise.resolve();
      });
      await act(async () => {
        await fireEvent.press(
          settingsWindow().getByRole('button', { name: 'Inbox' }),
        );
      });
      expect({
        palette: screen.queryByPlaceholderText('Type a command'),
        focused: inboxFocused(),
        settings: settingsOpen(),
      }).toStrictEqual({ palette: null, focused: 1, settings: true });
      await closeSettings();
      expect(screen.getByText('Synthetic message 1')).toBeVisible();
    } finally {
      menu.restore();
    }
  });
  /* oxlint-enable vitest/max-expects */

  it('mounts a long Blocked Senders list near its visible part and unblocks a selected row scrolled out of view', async () => {
    expect.hasAssertions();
    const { synthetic, setup } = await signedIn();
    await setup.addMailbox();
    const store = createRegistration(synthetic.vault);
    await store.restoreOnce();
    await store.createProfile('Travel');
    const [travel] = profilesOf(store.getSnapshot().snapshot);
    assert.ok(travel !== undefined);
    const saved = { revision: 0, document: null as string | null };
    const blocked = createBlockedSenders(
      {
        openBlockedSenders: () =>
          Promise.resolve({
            owner: ownerOf(store.getSnapshot().snapshot),
            ...saved,
          }),
        commitBlockedSenders: (owner, revision, document) => {
          Object.assign(saved, { revision: revision + 1, document });
          return Promise.resolve({ owner, revision: saved.revision });
        },
      },
      store,
    );
    const now = Date.now();
    const clock = jest.spyOn(Date, 'now');
    for (let at = 0; at < 200; at += 1) {
      clock.mockReturnValue(now + at);
      await blocked.block(defaultProfile, `sender${at}@example.invalid`);
    }
    clock.mockRestore();
    // The oldest address is blocked in another Mail Profile too, listed after the first.
    await blocked.block(travel.id, 'sender0@example.invalid');
    const mailboxes = gmailMailboxes(store, {
      [alex]: { native: createSyntheticGmail({ messages: 1 }).native },
    });
    await render(
      <BlockedSendersContext value={blocked}>
        <MacWindows store={store}>
          <CommandPaletteProvider windowId="account">
            <RegistrationGate
              store={started(store)}
              preview={false}>
              <InboxProvider mailboxes={mailboxes}>
                <Shell
                  onSelect={() => undefined}
                  selected={undefined}
                />
              </InboxProvider>
            </RegistrationGate>
          </CommandPaletteProvider>
        </MacWindows>
      </BlockedSendersContext>,
    );
    await openAccount();
    await settings('Blocked Senders');
    await expect(
      settingsWindow().findByRole('button', {
        name: 'sender199@example.invalid',
      }),
    ).resolves.toBeVisible();
    // Only the rows near the top are mounted; the oldest block waits below.
    expect({
      mounted:
        settingsWindow().getAllByRole('button', { name: /^sender\d+@/u })
          .length < 200,
      oldest: settingsWindow().queryByRole('button', {
        name: 'sender0@example.invalid',
      }),
    }).toStrictEqual({ mounted: true, oldest: null });
    const scroll = scrollViewOf(settingsWindow().getByText('Primary Profile'));
    // 208 items 40 points tall: Primary Profile's name, header, 200 rows and −, then Travel's.
    const scrollTo = async (y: number) => {
      await act(() => {
        fireEvent(scroll, 'layout', {
          nativeEvent: { layout: { x: 0, y: 0, width: 600, height: 600 } },
        });
        fireEvent(scroll, 'contentSizeChange', 600, 8320);
        layOutCells(scroll);
        fireEvent.scroll(scroll, {
          nativeEvent: {
            contentOffset: { x: 0, y },
            contentSize: { width: 600, height: 8320 },
            layoutMeasurement: { width: 600, height: 600 },
          },
        });
      });
      await act(() => {
        layOutCells(scroll);
      });
    };
    const middle = () =>
      settingsWindow().queryByRole('button', {
        name: 'sender101@example.invalid',
      });
    // A row in the middle, selected, then scrolled out of view, is the one its card's − unblocks.
    await scrollTo(4000);
    await fireEvent.press(
      await settingsWindow().findByRole('button', {
        name: 'sender101@example.invalid',
      }),
    );
    await scrollTo(7720);
    await waitFor(() => {
      expect({
        middle: middle(),
        oldest: settingsWindow().getAllByRole('button', {
          name: 'sender0@example.invalid',
        }).length,
      }).toStrictEqual({ middle: null, oldest: 2 });
    });
    await act(async () => {
      // The first Mail Profile's − ends its addresses, above the other Profile's.
      const [unblock] = settingsWindow().getAllByRole('button', {
        name: 'Unblock',
      });
      assert.ok(unblock !== undefined);
      await fireEvent.press(unblock);
    });
    await expect(
      Promise.all([
        blocked.blockedSenders(defaultProfile),
        blocked.blockedSenders(travel.id),
      ]),
    ).resolves.toStrictEqual([
      expect.not.arrayContaining([
        expect.objectContaining({ address: 'sender101@example.invalid' }),
      ]),
      [expect.objectContaining({ address: 'sender0@example.invalid' })],
    ]);
    await expect(blocked.blockedSenders(defaultProfile)).resolves.toHaveLength(
      199,
    );
  });

  it('brings the open Settings window to a requested destination and opens afresh after closing', async () => {
    expect.hasAssertions();
    const { synthetic, setup } = await signedIn();
    await setup.addMailbox();
    const store = createRegistration(synthetic.vault);
    // A repair, such as an IMAP password, names its destination.
    function Repair() {
      const account = useContext(AccountContext);
      return (
        <Pressable
          accessibilityRole="button"
          onPress={() => {
            account?.openAccount('mailboxes');
          }}>
          <Text>Repair</Text>
        </Pressable>
      );
    }
    await render(
      <MacWindows store={store}>
        <RegistrationGate
          store={started(store)}
          preview={false}>
          <ConnectedInbox />
          <Repair />
        </RegistrationGate>
      </MacWindows>,
    );
    const title = () =>
      settingsWindow()
        .getAllByRole('header')
        .map(({ props }) => props.accessibilityLabel)
        .find((header) =>
          ['Account & Devices', 'Email Accounts', 'Language'].includes(
            String(header),
          ),
        );
    await openAccount();
    await settings('Language');
    await act(async () => {
      await fireEvent.press(screen.getByRole('button', { name: 'Repair' }));
    });
    const repaired = title();
    await openAccount();
    const kept = title();
    await closeSettings();
    await commandComma();
    expect({ repaired, kept, reopened: title() }).toStrictEqual({
      repaired: 'Email Accounts',
      kept: 'Email Accounts',
      reopened: 'Account & Devices',
    });
  });

  it('keeps a replacement Settings destination after the closing root renders it and tears down', async () => {
    expect.hasAssertions();
    const { synthetic, setup } = await signedIn();
    await setup.addMailbox();
    const store = started(createRegistration(synthetic.vault));
    await store.restoreOnce();
    await render(<MacWindows store={store}>{null}</MacWindows>);
    await act(async () => {
      openSettings('account-synthetic-product-subject', 'language');
    });
    await reopenSettingsWhileClosing(() => {
      openSettings('account-synthetic-product-subject', 'mailboxes');
    });
    expect(
      settingsWindow().getByRole('header', { name: 'Email Accounts' }),
    ).toBeVisible();
  });

  it("asks AppKit to keep the window's focused control on opening and restore it on closing", async () => {
    expect.hasAssertions();
    const menu = commandMenu();
    try {
      await renderBarWindow('connected');
      await fireEvent.press(
        await screen.findByRole('button', { name: 'Open Command Palette' }),
      );
      expect(menu.focus.saved).toStrictEqual(['inbox-window-bar']);
      await fireEvent(
        screen.getByPlaceholderText('Type a command'),
        'keyPress',
        {
          nativeEvent: { key: 'Escape' },
        },
      );
      expect(screen.queryByPlaceholderText('Type a command')).toBeNull();
      expect(menu.focus.restored).toStrictEqual(['inbox-window-bar']);
    } finally {
      menu.restore();
    }
  });

  it('hands focus back to the Command Palette button that opened the palette', async () => {
    expect.hasAssertions();
    const menu = commandMenu();
    const focus = jest.spyOn(View.prototype, 'focus');
    try {
      await renderBarWindow('connected');
      const button = await screen.findByRole('button', {
        name: 'Open Command Palette',
      });
      await fireEvent(button, 'focus');
      await fireEvent.press(button);
      focus.mockClear();
      await fireEvent(
        screen.getByPlaceholderText('Type a command'),
        'keyPress',
        {
          nativeEvent: { key: 'Escape' },
        },
      );
      expect(menu.focus.restored).toStrictEqual([]);
      expect(
        focus.mock.contexts.map((view: View) => view.props.accessibilityLabel),
      ).toStrictEqual(['Open Command Palette']);
    } finally {
      focus.mockRestore();
      menu.restore();
    }
  });

  it('leaves Command-K without effect while setup shows no Command Palette bar', async () => {
    expect.hasAssertions();
    const menu = commandMenu();
    try {
      const window = await renderBarWindow('signed-out');
      await expect(
        screen.findByRole('header', { name: 'Your mail,\non your devices.' }),
      ).resolves.toBeVisible();
      await menu.choose('bar');
      expect(screen.queryByPlaceholderText('Type a command')).toBeNull();
      // Nor does the Inbox's bar open later with the commands of that press.
      await window.connect('google');
      await expect(
        screen.findByRole('button', { name: 'Open Command Palette' }),
      ).resolves.toBeVisible();
      expect(screen.queryByPlaceholderText('Type a command')).toBeNull();
    } finally {
      menu.restore();
    }
  });

  it('drops an open Command Palette when the gate replaces the screen of its window', async () => {
    expect.hasAssertions();
    const menu = commandMenu();
    try {
      const window = await renderBarWindow('connected');
      await expect(
        screen.findByRole('button', { name: 'Open Command Palette' }),
      ).resolves.toBeVisible();
      await menu.choose('bar');
      expect(screen.getByPlaceholderText('Type a command')).toBeVisible();
      await window.signOut();
      await expect(
        screen.findByRole('header', { name: 'Your mail,\non your devices.' }),
      ).resolves.toBeVisible();
      // This device gave up the Google account's keys, so the Apple account opens here instead.
      await window.connect('apple');
      await expect(
        screen.findByRole('button', { name: 'Open Command Palette' }),
      ).resolves.toBeVisible();
      expect(screen.queryByPlaceholderText('Type a command')).toBeNull();
    } finally {
      menu.restore();
    }
  });

  it('waits for registration verification before loading Gmail on activation', async () => {
    expect.hasAssertions();
    const listenersBeforeRender = jest.mocked(AppState.addEventListener).mock
      .calls.length;
    const { synthetic, setup } = await signedIn();
    await setup.addMailbox();
    const { vault } = synthetic;
    let finish: () => void = () => undefined;
    // oxlint-disable-next-line promise/avoid-new -- Hold the native restore read to prove foreground ordering.
    const resumed = new Promise<void>((resolve) => {
      finish = resolve;
    });
    // The next verification waits on its first native read until released.
    let hold: Promise<void> | undefined = undefined;
    let prematureReads = 0;
    const gmail = createSyntheticGmail({ messages: 1 });
    let openMailbox = () => gmail.native.openMailbox();
    const store = createRegistration({
      ...vault,
      registration: async () => {
        const held = hold;
        hold = undefined;
        await held;
        return vault.registration();
      },
    });
    const mailboxes = gmailMailboxes(store, {
      [alex]: { native: { ...gmail.native, openMailbox: () => openMailbox() } },
    });
    await render(
      <RegistrationGate
        store={started(store)}
        preview={false}>
        <InboxProvider mailboxes={mailboxes}>
          <Shell
            onSelect={() => undefined}
            selected={undefined}
          />
        </InboxProvider>
      </RegistrationGate>,
    );
    await expect(
      screen.findByText('Synthetic message 0'),
    ).resolves.toBeVisible();
    gmail.deliver({ subject: 'After foreground verification' });
    hold = resumed;
    openMailbox = () => {
      prematureReads += 1;
      return Promise.reject(
        Object.assign(new Error('Not verified'), { code: 'gmail-unavailable' }),
      );
    };
    await act(async () => {
      for (const [, activate] of jest
        .mocked(AppState.addEventListener)
        .mock.calls.slice(listenersBeforeRender)) {
        activate('active');
      }
      await Promise.resolve();
    });
    expect(prematureReads).toBe(0);
    await act(async () => {
      ({ openMailbox } = gmail.native);
      finish();
    });
    await expect(
      screen.findByText('After foreground verification'),
    ).resolves.toBeVisible();
  });

  it('announces a sign-in that could not finish', async () => {
    expect.hasAssertions();
    jest.spyOn(console, 'error').mockReturnValue(undefined);
    const synthetic = await createRegistrationScenario('registration-success');
    await render(
      <RegistrationGate
        store={started(
          createRegistration({
            ...synthetic.vault,
            signInIdentity: () =>
              Promise.reject(
                Object.assign(new Error('Synthetic'), { code: 'unavailable' }),
              ),
          }),
        )}
        preview={false}>
        {null}
      </RegistrationGate>,
    );
    await continueToSignIn();
    const announce = jest.mocked(AccessibilityInfo.announceForAccessibility);
    announce.mockClear();
    await act(async () => {
      await fireEvent.press(
        await screen.findByRole('button', { name: 'Sign in with Google' }),
      );
    });
    const failure =
      'Setup could not finish. Try again to resume your saved setup.';
    await expect(screen.findByText(failure)).resolves.toBeVisible();
    expect(announce.mock.calls).toStrictEqual([[failure]]);
  });

  it('turns off the system Sign in with Apple button and Google while a sign-in runs (#1127)', async () => {
    expect.hasAssertions();
    const synthetic = await createRegistrationScenario('registration-declined');
    let answer: () => void = () => undefined;
    // oxlint-disable-next-line promise/avoid-new -- Hold Apple's answer until checked.
    const held = new Promise<void>((resolve) => {
      answer = resolve;
    });
    await render(
      <RegistrationGate
        store={started(
          createRegistration({
            ...synthetic.vault,
            signInIdentity: async (...request) => {
              await held;
              return synthetic.vault.signInIdentity(...request);
            },
          }),
        )}
        preview={false}>
        {null}
      </RegistrationGate>,
    );
    await continueToSignIn();
    const apple = await screen.findByTestId('sign-in-with-apple');
    expect(apple).toHaveProp('enabled', true);
    await act(async () => {
      await fireEvent.press(apple);
    });
    expect(screen.getByTestId('sign-in-with-apple')).toHaveProp(
      'enabled',
      false,
    );
    expect(
      screen.getByRole('button', { name: 'Sign in with Google' }),
    ).toBeDisabled();
    await act(async () => {
      answer();
      await held;
    });
    await expect(
      screen.findByRole('header', { name: 'Connect your mail' }),
    ).resolves.toBeVisible();
  });

  it('runs nothing for a held Move choice after the reader switches to another mailbox', async () => {
    expect.hasAssertions();
    // Two IMAP mailboxes whose messages and folders share IDs and names.
    const servers = [0, 1].map((index) =>
      createSyntheticImap({ address: `mailbox${index}@example.invalid` }),
    );
    for (const imap of servers) {
      imap.deliver('INBOX', { subject: 'Team lunch' });
      imap.addFolder('Projects');
    }
    const account = await signedIn();
    const connections: Record<string, (typeof servers)[number]['native']> = {};
    for (const [index, imap] of servers.entries()) {
      const connection = await connectImap(account, {
        address: `mailbox${index}@example.invalid`,
        host: 'imap.example.invalid',
        username: `mailbox${index}`,
      });
      connections[connection] = imap.native;
    }
    const store = createRegistration(account.synthetic.vault);
    const mailboxes = createMailboxes(
      syntheticConnections({}, connections),
      store,
    );
    function Reading() {
      const [selected, setSelected] = useState<Selection>();
      const close = () => {
        setSelected(undefined);
      };
      return (
        <InboxProvider
          mailboxes={{ ...mailboxes, getSnapshot: mailboxes.getConnections }}>
          <Shell
            onClose={close}
            onSelect={setSelected}
            selected={selected}
          />
          <MessageDetail
            id={selected?.id}
            mailbox={selected?.mailbox}
            onClose={close}
          />
        </InboxProvider>
      );
    }
    await render(
      <RegistrationGate
        store={started(store)}
        preview={false}>
        <Reading />
      </RegistrationGate>,
    );
    const press = async (name: string | RegExp) => {
      await act(async () => {
        await fireEvent.press(await screen.findByRole('button', { name }));
      });
    };
    await press('Inbox. In mailbox0@example.invalid');
    await press(/Team lunch/u);
    await press('Folders');
    // The menu stays open while the reader moves to the other mailbox's equal message.
    await press('Inbox. In mailbox1@example.invalid');
    await press(/Team lunch/u);
    await chooseMenuItem('Projects');
    // Each opening read its message; nothing moved.
    expect(servers.map(({ server }) => server.changes)).toStrictEqual([
      ['read INBOX 1'],
      ['read INBOX 1'],
    ]);
  });

  /* oxlint-disable vitest/max-expects -- One journey proves adding, switching, reauthorizing and removing mailboxes. */
  it('adds, switches, reauthorizes and removes Gmail mailboxes without mixing their mail', async () => {
    expect.hasAssertions();
    const synthetic = await createRegistrationScenario('registration-success');
    const store = createRegistration(synthetic.vault);
    const gmail = {
      alex: createSyntheticGmail({ address: 'alex@example.invalid' }),
      other: createSyntheticGmail({ address: 'other@example.invalid' }),
    };
    gmail.alex.deliver({ subject: 'Only for Alex', at: Date.UTC(2026, 8, 2) });
    gmail.other.deliver({
      subject: 'Only for Other',
      at: Date.UTC(2026, 8, 1),
    });
    const mailboxes = gmailMailboxes(store, {
      [alex]: gmail.alex,
      [syntheticMailboxes['other@example.invalid']]: gmail.other,
    });
    await render(
      <MacWindows store={store}>
        <RegistrationGate
          store={started(store)}
          preview={false}>
          <InboxProvider mailboxes={mailboxes}>
            <Shell
              onSelect={() => undefined}
              selected={undefined}
            />
          </InboxProvider>
        </RegistrationGate>
      </MacWindows>,
    );
    const press = async (name: string) => {
      await act(async () => {
        await fireEvent.press(await screen.findByRole('button', { name }));
      });
    };
    await press('Continue');
    await press('Sign in with Google');
    await press('Gmail');
    await act(async () => {
      await fireEvent.changeText(
        await screen.findByLabelText('Last four characters'),
        lastFour(recoveryKeyOf(synthetic)),
      );
    });
    await press('Confirm Recovery Key');
    // One mailbox: its rows need no mailbox name.
    await expect(
      screen.findByRole('button', {
        name: 'Unread. Maya Chen. Only for Alex. Attachment',
      }),
    ).resolves.toBeVisible();
    await openAccount();
    await settings('Email Accounts');
    await press('Add Another Gmail Mailbox');
    await settings('Account & Devices');
    expect(
      screen.getByText(
        'alex@example.invalid, other@example.invalid are connected on this device.',
      ),
    ).toBeVisible();
    // Adding a mailbox that is already connected authorizes it again; nothing is duplicated.
    synthetic.choose('alex@example.invalid');
    await settings('Email Accounts');
    await press('Add Another Gmail Mailbox');
    expect(settingsWindow().getAllByText('alex@example.invalid')).toHaveLength(
      1,
    );
    await closeSettings();
    // Both mailboxes together, newest first, each row naming its own mailbox.
    const unified = await screen.findAllByRole('button', { name: /^Unread/u });
    expect(unified.map((row) => row.props.accessibilityLabel)).toStrictEqual([
      'Unread. Maya Chen. Only for Alex. Attachment. In alex@example.invalid',
      'Unread. Maya Chen. Only for Other. Attachment. In other@example.invalid',
    ]);
    await press('Inbox. In other@example.invalid');
    expect(
      screen.getByRole('button', { name: 'Inbox. In other@example.invalid' }),
    ).toBeSelected();
    expect(screen.queryByText('Only for Alex')).toBeNull();
    expect(screen.getByText('Only for Other')).toBeVisible();
    await press('All Inboxes');

    // Alex's grant is refused at the next verification; Other's mail stays available.
    synthetic.expire('alex@example.invalid');
    await act(store.resume);
    expect(screen.queryByText('Only for Alex')).toBeNull();
    expect(screen.getByText('Only for Other')).toBeVisible();
    expect(
      screen.getByText(
        'alex@example.invalid: Gmail needs your permission again to show new mail.',
      ),
    ).toBeVisible();
    // Mac standalone text exposes its live-region semantics on the accessible wrapper.
    expect(
      screen.getByLabelText(
        'alex@example.invalid: Gmail needs your permission again to show new mail.',
      ),
    ).toHaveProp('accessibilityLiveRegion', 'polite');
    // The sidebar keeps the connection listed with its problem beside its header, and offers the
    // grant from its Inbox row.
    expect(
      screen.getByRole('button', {
        name: 'Allow Gmail Access for alex@example.invalid',
      }),
    ).toBeVisible();
    expect(
      screen.getByRole('header', {
        name: 'Gmail · alex@example.invalid, Gmail needs your permission again',
      }),
    ).toBeVisible();
    const alexRow = () =>
      screen.getByRole('button', { name: 'Inbox. In alex@example.invalid' });
    expect(alexRow().props.accessibilityValue?.text).toBeUndefined();
    await press('Inbox. In alex@example.invalid');
    await expect(screen.findByText('Only for Alex')).resolves.toBeVisible();
    expect(alexRow()).toHaveAccessibilityValue({ text: '1 unread' });
    // A chosen mailbox stays chosen while its grant lapses, so nothing else is shown or sent from.
    await press('Inbox. In alex@example.invalid');
    synthetic.expire('alex@example.invalid');
    await act(store.resume);
    expect([
      alexRow().props.accessibilityState?.selected,
      screen.getByRole('button', { name: 'All Inboxes' }).props
        .accessibilityState?.selected,
      screen.queryByText('Only for Other'),
    ]).toStrictEqual([true, false, null]);
    await press('Allow Gmail Access for alex@example.invalid');
    await expect(screen.findByText('Only for Alex')).resolves.toBeVisible();
    expect(alexRow().props.accessibilityState?.selected).toBe(true);
    await press('All Inboxes');

    // Removal asks first, then removes only that mailbox's mail from this device.
    await openAccount();
    await settings('Email Accounts');
    await press('Remove other@example.invalid');
    expect(
      screen.getByText(
        /Removing other@example\.invalid deletes its Gmail access/u,
      ),
    ).toBeVisible();
    await press('Remove other@example.invalid');
    expect(screen.queryByText('other@example.invalid')).toBeNull();
    await closeSettings();
    await expect(
      screen.findByRole('button', {
        name: 'Unread. Maya Chen. Only for Alex. Attachment',
      }),
    ).resolves.toBeVisible();
    expect(screen.queryByText('Only for Other')).toBeNull();
    expect(gmail.other.modifies).toStrictEqual([]);
  });
  /* oxlint-enable vitest/max-expects */

  /* oxlint-disable vitest/max-expects -- One step proves each action's outcomes. */
  it('copies and prints the Recovery Key without confirming it', async () => {
    expect.hasAssertions();
    const synthetic = await createRegistrationScenario('registration-success');
    const store = createRegistration(synthetic.vault);
    const copyRecoveryKey = jest.fn().mockResolvedValue(null);
    const printRecoveryKey = jest.fn().mockResolvedValue(null);
    const getEnforcing =
      TurboModuleRegistry.getEnforcing.bind(TurboModuleRegistry);
    const module = jest
      .spyOn(TurboModuleRegistry, 'getEnforcing')
      .mockImplementation((name) => ({
        ...getEnforcing(name),
        copyRecoveryKey,
        printRecoveryKey,
      }));
    try {
      await render(
        <MacWindows store={store}>
          <RegistrationGate
            store={started(store)}
            preview={false}>
            <ConnectedInbox />
          </RegistrationGate>
        </MacWindows>,
      );
      await continueToSignIn();
      const press = async (name: string) => {
        await act(async () => {
          await fireEvent.press(await screen.findByRole('button', { name }));
        });
      };
      await press('Sign in with Google');
      await expect(
        screen.findByRole('button', { name: 'Copy' }),
      ).resolves.toBeVisible();
      const recoveryKey = recoveryKeyOf(synthetic);
      const announce = jest.mocked(AccessibilityInfo.announceForAccessibility);
      announce.mockClear();
      await press('Copy');
      expect(copyRecoveryKey).toHaveBeenCalledWith(recoveryKey);
      const copied =
        'Recovery Key copied. It stays on this device and leaves the clipboard in 2 minutes.';
      expect(screen.getByRole('alert')).toHaveTextContent(copied);
      expect(announce).toHaveBeenCalledWith(copied);
      // A closed panel says nothing, and a second press while it is open opens no other.
      let close: (outcome: unknown) => void = () => undefined;
      printRecoveryKey.mockReturnValueOnce(
        // oxlint-disable-next-line promise/avoid-new -- Hold the panel open across a second press.
        new Promise((resolve) => {
          close = resolve;
        }),
      );
      await press('Print…');
      await press('Print…');
      // oxlint-disable-next-line vitest/prefer-called-once -- Jest has no toHaveBeenCalledOnce matcher.
      expect(printRecoveryKey).toHaveBeenCalledTimes(1);
      expect(printRecoveryKey).toHaveBeenCalledWith(
        `Unwired Mail Recovery Key\n\n${recoveryKey}\n`,
      );
      await act(async () => {
        close(null);
      });
      expect(screen.queryByRole('alert')).toBeNull();
      printRecoveryKey.mockRejectedValueOnce(new Error('Synthetic'));
      await press('Print…');
      expect(screen.getByRole('alert')).toHaveTextContent(
        'Printing your Recovery Key didn’t finish. Choose Print… to try again.',
      );
      copyRecoveryKey.mockRejectedValueOnce(new Error('Synthetic'));
      await press('Copy');
      expect(screen.getByRole('alert')).toHaveTextContent(
        'Copying your Recovery Key didn’t finish. Choose Copy to try again.',
      );
      // Neither action confirms the key: an entry without the last four is still refused.
      await press('Confirm Recovery Key');
      expect(
        screen.getByText(/does not match the end of your Recovery Key/u),
      ).toBeVisible();
      expect(screen.getByText(recoveryKey)).toBeVisible();
    } finally {
      module.mockRestore();
    }
  });

  /* oxlint-enable vitest/max-expects */

  it("starts the open Settings window afresh on the replacement Product Account's pending setup", async () => {
    expect.hasAssertions();
    const { synthetic, setup } = await signedIn();
    await setup.addMailbox();
    const store = createRegistration(synthetic.vault);
    await render(
      <MacWindows store={store}>
        <RegistrationGate
          store={started(store)}
          preview={false}>
          <ConnectedInbox />
        </RegistrationGate>
      </MacWindows>,
    );
    await act(async () => {
      openSettings('account-synthetic-product-subject', 'mailboxes');
    });
    expect(
      screen.getByRole('header', { name: 'Email Accounts' }),
    ).toBeVisible();
    // Foreground verification discovers another Product Account with an unconfirmed key, which
    // another window signed in to after signing out.
    await setup.signOut();
    await setup.register('apple');
    await setup.addMailbox();
    await act(async () => {
      await store.resume();
    });
    // The Inbox window opens the pending setup too.
    expect({
      settings: settingsWindow().getByRole('header', {
        name: 'Account & Devices',
      }),
      keys: screen
        .getAllByTestId('recovery-key')
        .map((key) => key.props.children),
    }).toStrictEqual({
      settings: expect.anything(),
      keys: [expect.anything(), expect.anything()],
    });
    expect(settingsWindow().getByTestId('recovery-key')).toHaveTextContent(
      recoveryKeyOf(synthetic),
    );
    expect(screen.queryByRole('header', { name: 'Email Accounts' })).toBeNull();
  });

  it('verifies activation with only Settings open and closes it after account removal', async () => {
    expect.hasAssertions();
    const { synthetic, setup } = await signedIn();
    await setup.addMailbox();
    const store = started(createRegistration(synthetic.vault));
    await store.restoreOnce();
    const listenersBeforeRender = jest.mocked(AppState.addEventListener).mock
      .calls.length;
    await render(<MacWindows store={store}>{null}</MacWindows>);
    await commandComma();
    expect(
      settingsWindow().getByRole('header', { name: 'Account & Devices' }),
    ).toBeVisible();
    await setup.signOut();
    await act(async () => {
      for (const [, activate] of jest
        .mocked(AppState.addEventListener)
        .mock.calls.slice(listenersBeforeRender)) {
        activate('active');
      }
      await Promise.resolve();
    });
    await waitFor(() => {
      expect(screen.queryByTestId('settings-window')).toBeNull();
    });
  });

  it('shows only launch progress until it reads a configured installation, then its Inbox (#1070)', async () => {
    expect.hasAssertions();
    const { synthetic, setup } = await signedIn();
    await setup.addMailbox();
    const vault = synthetic.relaunch();
    let answer: () => void = () => undefined;
    // oxlint-disable-next-line promise/avoid-new -- Hold launch's registration read until checked.
    const read = new Promise<void>((resolve) => {
      answer = resolve;
    });
    await render(
      <RegistrationGate
        store={started(
          createRegistration({
            ...vault,
            registration: async () => {
              await read;
              return vault.registration();
            },
          }),
        )}
        preview={false}>
        <ConnectedInbox />
      </RegistrationGate>,
    );
    // Only launch progress shows before the read answers: no Welcome, header or control.
    expect(
      screen.getByRole('progressbar', { name: 'Opening your mail…' }),
    ).toBeVisible();
    expect([
      screen.queryByText('Your mail,\non your devices.'),
      screen.queryByRole('header'),
      screen.queryByRole('button'),
    ]).toStrictEqual([null, null, null]);
    // Keep the real controls' text metrics without admitting invisible keyboard actions.
    for (const name of ['Continue', 'Privacy & Data']) {
      expect(
        screen.getByRole('button', { name, includeHiddenElements: true }),
      ).toBeDisabled();
    }
    await act(async () => {
      answer();
      await read;
    });
    await expect(
      screen.findByRole('button', { name: 'Settings' }),
    ).resolves.toBeVisible();
  });

  it('shows a locked state instead of onboarding after a locked launch and restores the account once active', async () => {
    expect.hasAssertions();
    const listenersBeforeRender = jest.mocked(AppState.addEventListener).mock
      .calls.length;
    const { synthetic, setup } = await signedIn({ confirmKey: false });
    await setup.addMailbox();
    const { vault } = synthetic;
    // Protected storage cannot be read until the device is unlocked.
    let registration: typeof vault.registration = () =>
      Promise.reject(Object.assign(new Error('locked'), { code: 'locked' }));
    await render(
      <RegistrationGate
        store={started(
          createRegistration({
            ...vault,
            registration: () => registration(),
          }),
        )}
        preview={false}>
        {null}
      </RegistrationGate>,
    );
    await expect(
      screen.findByRole('header', { name: 'Unlock your device' }),
    ).resolves.toBeVisible();
    expect([
      screen.queryByText('Your mail,\non your devices.'),
      screen.queryByRole('button'),
      screen.queryByRole('alert'),
    ]).toStrictEqual([null, null, null]);
    ({ registration } = vault);
    // The React Native Jest preset records AppState listeners on its mock.
    await act(async () => {
      for (const [, activate] of jest
        .mocked(AppState.addEventListener)
        .mock.calls.slice(listenersBeforeRender)) {
        activate('active');
      }
      await Promise.resolve();
    });
    await expect(
      screen.findByText('alex@example.invalid is connected on this device.'),
    ).resolves.toBeVisible();
    // Google now refuses the saved grant, so the next verification cannot open the account.
    synthetic.google.refreshFailure = 'invalid-grant';
    await act(async () => {
      for (const [, activate] of jest
        .mocked(AppState.addEventListener)
        .mock.calls.slice(listenersBeforeRender)) {
        activate('active');
      }
      await Promise.resolve();
    });
    await expect(
      screen.findByRole('header', { name: 'Connect your mail' }),
    ).resolves.toBeVisible();
    expect(
      screen.queryByText('alex@example.invalid is connected on this device.'),
    ).toBeNull();
  });

  it('retires a native device-removal confirmation when its account view closes', async () => {
    expect.hasAssertions();
    const { synthetic } = await signedIn({
      scenario: 'registration-revocation',
    });
    const store = createRegistration(synthetic.vault);
    const view = await render(
      <RegistrationGate
        store={started(store)}
        preview={false}>
        {null}
      </RegistrationGate>,
    );
    const remove = english('revocation.remove', {
      name: syntheticTrustedDevice.name,
    });
    await openDevice(syntheticTrustedDevice.name);
    await act(async () => {
      await fireEvent.press(screen.getByRole('button', { name: remove }));
    });
    expect(sheetShown()?.buttons).toContain(remove);
    const before = store.getSnapshot();
    const atCommit: Array<ReturnType<typeof sheetShown>> = [];
    await view.rerender(
      <ConfirmationCommitProbe
        inspect={() => {
          atCommit.push(sheetShown());
        }}
      />,
    );
    // Closing the account view closes its sheet, so the removal can no longer be chosen.
    expect(atCommit).toStrictEqual([undefined]);
    expect(sheetShown()).toBeUndefined();
    expect(store.getSnapshot()).toBe(before);
  });

  /* oxlint-disable vitest/max-expects -- Each journey proves the explanation, cancellation and outcome. */
  it('signs this device out only after confirmation and keeps nothing of the account', async () => {
    expect.hasAssertions();
    const synthetic = await createRegistrationScenario('registration-success');
    const store = createRegistration(synthetic.vault);
    await render(
      <MacWindows store={store}>
        <RegistrationGate
          store={started(store)}
          preview={false}>
          <ConnectedInbox />
        </RegistrationGate>
      </MacWindows>,
    );
    await continueToSignIn();
    await act(async () => {
      await fireEvent.press(
        await screen.findByRole('button', { name: 'Sign in with Google' }),
      );
    });
    await act(async () => {
      await fireEvent.press(
        await screen.findByRole('button', { name: 'Gmail' }),
      );
    });
    await expect(
      screen.findByRole('header', { name: english('accountRemoval.title') }),
    ).resolves.toBeVisible();
    await act(async () => {
      await fireEvent.changeText(
        screen.getByLabelText('Last four characters'),
        lastFour(recoveryKeyOf(synthetic)),
      );
    });
    await act(async () => {
      await fireEvent.press(
        screen.getByRole('button', { name: 'Confirm Recovery Key' }),
      );
    });
    const recoveryKey = recoveryKeyOf(synthetic);
    await openAccount();
    const signOut = { name: english('accountRemoval.signOut') };
    // The first press explains what sign-out removes; cancelling keeps the account.
    await act(async () => {
      await fireEvent.press(screen.getByRole('button', signOut));
    });
    expect(
      screen.getByText(english('accountRemoval.signOutConfirm')),
    ).toBeVisible();
    expect(
      screen.queryByRole('button', { name: english('accountRemoval.delete') }),
    ).toBeNull();
    await act(async () => {
      await fireEvent.press(
        screen.getByRole('button', { name: english('accountRemoval.cancel') }),
      );
    });
    expect(
      screen.queryByText(english('accountRemoval.signOutConfirm')),
    ).toBeNull();
    expect(screen.getByText('Signed in with Google.')).toBeVisible();
    await act(async () => {
      await fireEvent.press(screen.getByRole('button', signOut));
    });
    await act(async () => {
      await fireEvent.press(screen.getByRole('button', signOut));
    });
    // Settings closes with the account it showed.
    await expect(
      screen.findByRole('header', { name: 'Your mail,\non your devices.' }),
    ).resolves.toBeVisible();
    expect(screen.queryByTestId('settings-window')).toBeNull();
    expect(screen.queryByText('Signed in with Google.')).toBeNull();
    expect(screen.queryByText(recoveryKey)).toBeNull();
  });

  it('deletes the Product Account only after explicit confirmation, keeping it when deletion fails', async () => {
    expect.hasAssertions();
    const synthetic = await createRegistrationScenario('registration-success');
    await render(
      <RegistrationGate
        store={started(createRegistration(synthetic.vault))}
        preview={false}>
        {null}
      </RegistrationGate>,
    );
    await continueToSignIn();
    await act(async () => {
      await fireEvent.press(
        await screen.findByRole('button', { name: 'Sign in with Google' }),
      );
    });
    await act(async () => {
      await fireEvent.press(
        await screen.findByRole('button', {
          name: english('accountRemoval.delete'),
        }),
      );
    });
    expect(
      screen.getByText(english('accountRemoval.deleteConfirm')),
    ).toBeVisible();
    const permanently = { name: english('accountRemoval.deletePermanently') };
    // The backend cannot be reached for the first deletion.
    synthetic.backend.offline = true;
    await act(async () => {
      await fireEvent.press(screen.getByRole('button', permanently));
    });
    await expect(
      screen.findByRole('alert', { name: english('accountRemoval.deletion') }),
    ).resolves.toBeVisible();
    expect(screen.getByText('Signed in with Google.')).toBeVisible();
    synthetic.backend.offline = false;
    await act(async () => {
      await fireEvent.press(screen.getByRole('button', permanently));
    });
    await expect(
      screen.findByRole('header', { name: 'Unwired account deleted' }),
    ).resolves.toBeVisible();
    expect(
      screen.getByText(/Your mail in Gmail is not affected/u),
    ).toBeVisible();
    // A deleted account cannot be reopened.
    await act(async () => {
      await fireEvent.press(
        screen.getByRole('button', { name: 'Sign in with Google' }),
      );
    });
    expect(
      screen.getByRole('header', { name: 'Unwired account deleted' }),
    ).toBeVisible();
  });

  /* oxlint-enable vitest/max-expects */
});
