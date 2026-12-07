import assert from 'node:assert/strict';
import { setTimeout as sleep } from 'node:timers/promises';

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
import { createNotifications } from '@private-email/mail-core/notifications';
import {
  createRegistration,
  defaultProfile,
  mailboxesOf,
  profilesOf,
} from '@private-email/mail-core/registration';
import { createRemoteContentSettings } from '@private-email/mail-core/remote-content';
import {
  createSyntheticGmail,
  syntheticConnections,
} from '@private-email/mail-core/testing/gmail-mailbox';
import { createSyntheticGraph } from '@private-email/mail-core/testing/graph-mailbox';
import { createSyntheticImap } from '@private-email/mail-core/testing/imap-mailbox';
import {
  createRegistrationScenario,
  syntheticSecondTrustedDevice,
  syntheticTrustedDevice,
} from '@private-email/mail-core/testing/registration-scenarios';
import {
  removeTrustedDevice,
  syntheticMailboxes,
} from '@private-email/mail-core/testing/registration-vault';
import { palette } from '@private-email/mail-core/theme';
import {
  act,
  fireEvent,
  render,
  screen,
  waitFor,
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
import type { MailboxList } from '../src/private-storage.ts';
import type { MailboxView } from '../src/sidebar.tsx';

import { BlockedSendersContext } from '../src/blocked-senders.tsx';
import { CommandBar, CommandPaletteProvider } from '../src/command-palette.tsx';
import { Inbox } from '../src/inbox.tsx';
import { InboxProvider } from '../src/mailbox.tsx';
import { MessageDetail } from '../src/message-detail.tsx';
import { NotificationsContext } from '../src/notification-settings.tsx';
import { AccountContext, RegistrationGate } from '../src/registration-gate.tsx';
import { openSettings } from '../src/settings-window.ts';
import { Mailboxes } from '../src/sidebar.tsx';
import { chooseSheetButton, sheetShown } from './native-alert.ts';
import {
  chooseMenuItem,
  dismissMenu,
  menuItems,
  menuSections,
} from './native-menu.ts';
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

// The Enrollment Code a Pending Device shows.
const enrollmentCodeOf = (store: Registration) => {
  const { snapshot } = store.getSnapshot();
  assert.ok(snapshot.kind === 'device-pending');
  assert.ok(snapshot.enrollmentCode !== undefined);
  return snapshot.enrollmentCode;
};

// The replacement Recovery Key a prepared removal shows.
const replacementKeyOf = (store: Registration) => {
  const { snapshot } = store.getSnapshot();
  assert.ok(snapshot.kind !== 'signed-out');
  assert.ok(snapshot.revocationRecoveryKey !== undefined);
  return snapshot.revocationRecoveryKey;
};

// A connection saved before SMTP receives only.
const savedBeforeSmtp = ({ device }: SyntheticRegistrationScenario) => {
  for (const connection of device.record?.connections ?? []) {
    delete connection.smtp;
  }
};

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

// Whether a synthetic Gmail request from `connection` is an online search of Alex's mailbox.
const asksAlex = (
  connection: string,
  query: ReadonlyArray<readonly [string, string]>,
) => connection === alex && query.some(([name]) => name === 'q');

// Whether a synthetic Gmail request downloads a full message, as recent-body prefetch does.
const downloadsBody = (query: ReadonlyArray<readonly [string, string]>) =>
  query.some(([name, value]) => name === 'format' && value === 'full');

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

  it('keeps IMAP provider navigation blocked while another mailbox authorization is pending', async () => {
    expect.hasAssertions();
    const account = await signedIn();
    await account.setup.addMailbox();
    const { vault } = account.synthetic;
    let finish: () => void = () => undefined;
    // oxlint-disable-next-line promise/avoid-new -- Hold native authorization while trying the IMAP provider row.
    const authorization = new Promise<void>((resolve) => {
      finish = resolve;
    });
    const store = createRegistration({
      ...vault,
      signInMailbox: async (...request) => {
        await authorization;
        return vault.signInMailbox(...request);
      },
    });
    const view = await render(
      <MacWindows store={store}>
        <RegistrationGate
          store={started(store)}
          preview={false}>
          <ConnectedInbox />
        </RegistrationGate>
      </MacWindows>,
    );
    const press = async (name: string) => {
      await act(async () => {
        await fireEvent.press(await screen.findByRole('button', { name }));
      });
    };
    try {
      await openAccount();
      await settings('Email Accounts');
      await press('Add an IMAP Mailbox');
      await press('Add Another Gmail Mailbox');
      await press('iCloud Mail');
      expect(screen.queryByRole('header', { name: 'iCloud Mail' })).toBeNull();
      expect(
        screen.getByRole('button', { name: 'iCloud Mail' }),
      ).toBeDisabled();
      await act(async () => {
        finish();
      });
      await press('iCloud Mail');
      expect(screen.getByRole('header', { name: 'iCloud Mail' })).toBeVisible();
    } finally {
      await act(async () => {
        finish();
      });
      await view.unmount();
    }
  });

  it("fills in a catalogued or discovered provider's servers from the address until the person changes one (#2200)", async () => {
    expect.hasAssertions();
    const { synthetic, setup } = await signedIn();
    await setup.addMailbox();
    const setups: unknown[] = [];
    const lookups: string[] = [];
    const store = createRegistration({
      ...synthetic.vault,
      connectImap: (imap) => {
        setups.push(imap);
        return synthetic.vault.connectImap(imap);
      },
      // posteo.de names its servers in SRV records; example.org names none.
      discoverImap: (domain) => {
        lookups.push(domain);
        return Promise.resolve(
          (
            {
              'posteo.de': {
                imap: { host: 'posteo.de', port: 993 },
                smtp: { host: 'posteo.de', port: 465, security: 'tls' },
              },
              'example.org': null,
            } as Readonly<Record<string, unknown>>
          )[domain],
        );
      },
    });
    await render(
      <MacWindows store={store}>
        <RegistrationGate
          store={started(store)}
          preview={false}>
          <ConnectedInbox />
        </RegistrationGate>
      </MacWindows>,
    );
    const press = async (name: string) => {
      await act(async () => {
        await fireEvent.press(await screen.findByRole('button', { name }));
      });
    };
    const type = async (label: string, value: string) => {
      await fireEvent.changeText(screen.getByLabelText(label), value);
    };
    // The form's server settings and the note that says they were found.
    const form = () => ({
      ...Object.fromEntries(
        [
          'User name',
          'IMAP server',
          'Port',
          'SMTP server',
          'SMTP port',
          'SMTP user name, same as incoming if blank',
        ].map((label) => [label, screen.getByLabelText(label).props.value]),
      ),
      security: screen.getByRole('button', { name: 'SMTP security' }).props
        .accessibilityValue?.text,
      found: screen
        .queryAllByText(/^Found server settings for/u)
        .map(({ props }) => props.children),
    });
    await openAccount();
    await settings('Email Accounts');
    await press('Add an IMAP Mailbox');
    await press('Other IMAP Account');
    // Longer than the form waits before it looks an address up.
    const pause = () => act(() => sleep(600));
    await type('Email address', 'mara@Seznam.cz');
    const seznam = form();
    // The lookup waits until the address stops changing.
    await type('Email address', 'mara@posteo.de');
    await type('Email address', 'mara@example.org');
    await pause();
    const manual = form();
    await type('Email address', 'mara@posteo.de');
    await pause();
    const discovered = form();
    await type('Email address', 'mara@icloud.com');
    const icloud = form();
    await type('SMTP port', '465');
    await type('Email address', 'mara@posteo.de');
    await pause();
    const edited = form();
    await type('Password', synthetic.imap.password);
    await press('Connect');
    expect({
      seznam,
      manual,
      discovered,
      icloud,
      edited,
      lookups,
      setups,
    }).toStrictEqual({
      seznam: {
        'User name': 'mara@Seznam.cz',
        'IMAP server': 'imap.seznam.cz',
        Port: '993',
        'SMTP server': 'smtp.seznam.cz',
        'SMTP port': '465',
        'SMTP user name, same as incoming if blank': '',
        security: 'SSL/TLS',
        found: [
          'Found server settings for seznam.cz. Port and security are filled in for you.',
        ],
      },
      manual: {
        'User name': '',
        'IMAP server': '',
        Port: '993',
        'SMTP server': '',
        'SMTP port': '465',
        'SMTP user name, same as incoming if blank': '',
        security: 'SSL/TLS',
        found: [],
      },
      discovered: {
        'User name': 'mara@posteo.de',
        'IMAP server': 'posteo.de',
        Port: '993',
        'SMTP server': 'posteo.de',
        'SMTP port': '465',
        'SMTP user name, same as incoming if blank': '',
        security: 'SSL/TLS',
        found: [
          'Found server settings for posteo.de. Port and security are filled in for you.',
        ],
      },
      icloud: {
        'User name': 'mara',
        'IMAP server': 'imap.mail.me.com',
        Port: '993',
        'SMTP server': 'smtp.mail.me.com',
        'SMTP port': '587',
        'SMTP user name, same as incoming if blank': 'mara@icloud.com',
        security: 'STARTTLS',
        found: [
          'Found server settings for icloud.com. Port and security are filled in for you.',
        ],
      },
      // A changed port keeps every server setting, whatever the address becomes, and security
      // still follows the port.
      edited: {
        'User name': 'mara',
        'IMAP server': 'imap.mail.me.com',
        Port: '993',
        'SMTP server': 'smtp.mail.me.com',
        'SMTP port': '465',
        'SMTP user name, same as incoming if blank': 'mara@icloud.com',
        security: 'SSL/TLS',
        found: [],
      },
      // Only an uncatalogued address the person stopped at is looked up, and not once a server
      // setting changed.
      lookups: ['example.org', 'posteo.de'],
      setups: [
        {
          address: 'mara@posteo.de',
          host: 'imap.mail.me.com',
          port: 993,
          username: 'mara',
          password: synthetic.imap.password,
          smtp: {
            host: 'smtp.mail.me.com',
            port: 465,
            security: 'tls',
            username: 'mara@icloud.com',
          },
        },
      ],
    });
  });

  it.each([
    {
      host: 'imap.example.invalid',
      saved: savedBeforeSmtp,
      smtpPassword: '',
      sendingPassword: {},
      canConnect: false,
      confirmKey: true,
      inboxActions: [],
    },
    {
      host: 'imap.fastmail.com',
      saved: () => undefined,
      smtpPassword: 'separate-smtp-password',
      sendingPassword: { password: 'separate-smtp-password' },
      canConnect: true,
      confirmKey: false,
      inboxActions: ['Open Inbox'],
    },
  ])(
    'repairs $host from its Inbox refusal, retaining separate SMTP setup',
    async ({
      host,
      saved,
      smtpPassword,
      sendingPassword,
      canConnect: expectedConnect,
      confirmKey,
      inboxActions,
    }) => {
      expect.hasAssertions();
      const imap = createSyntheticImap();
      imap.deliver('INBOX', { subject: 'Saved IMAP message' });
      imap.addFolder('Archive');
      imap.deliver('Archive', { subject: 'Private archived message' });
      const account = await signedIn({ confirmKey });
      const { synthetic } = account;
      const connection = await connectImap(account, {
        address: 'alex@example.invalid',
        host,
        username: 'alex',
      });
      saved(synthetic);
      const setups: unknown[] = [];
      const store = createRegistration({
        ...synthetic.vault,
        connectImap: (setup) => {
          setups.push(setup);
          return synthetic.vault.connectImap(setup);
        },
      });
      const connections = createMailboxes(
        syntheticConnections({}, { [connection]: imap.native }),
        store,
      );
      const mailboxes = {
        ...connections,
        getSnapshot: connections.getConnections,
      };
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
      // The Inbox remains usable with setup deferred; repair must still open Email Accounts.
      for (const name of inboxActions) {
        await act(async () => {
          await fireEvent.press(await screen.findByRole('button', { name }));
        });
      }
      await expect(
        screen.findByText('Saved IMAP message'),
      ).resolves.toBeVisible();
      await act(async () => {
        await fireEvent.press(
          screen.getByRole('button', {
            name: 'Archive. In alex@example.invalid',
          }),
        );
      });
      await expect(
        screen.findByText('Private archived message'),
      ).resolves.toBeVisible();
      imap.server.failure = 'locked';
      await act(async () => {
        await mailboxes.load();
      });
      expect(screen.queryByText('Private archived message')).toBeNull();
      imap.server.failure = undefined;
      await act(async () => {
        await mailboxes.load();
      });
      await expect(
        screen.findByText('Private archived message'),
      ).resolves.toBeVisible();
      imap.server.failure = 'gmail-unavailable';
      await act(async () => {
        await mailboxes.load();
      });
      const repair = 'Enter the Password for alex@example.invalid Again';
      await act(async () => {
        await fireEvent.press(screen.getByRole('button', { name: repair }));
      });
      // The Inbox's repair opens Settings on Email Accounts, where its form is.
      await screen.findByRole('header', { name: 'Email Accounts' });
      await act(async () => {
        await fireEvent.press(
          settingsWindow().getByRole('button', { name: repair }),
        );
      });
      await fireEvent.changeText(
        screen.getByLabelText('Password'),
        'replacement-password',
      );
      // A manual server saved before SMTP sets up sending as its password is entered again.
      const canConnect =
        screen.queryByRole('button', { name: 'Connect' }) !== null;
      await fireEvent.changeText(
        screen.getByLabelText('SMTP server'),
        'smtp.example.invalid',
      );
      await fireEvent.changeText(
        screen.getByLabelText('SMTP password, same as incoming if blank'),
        smtpPassword,
      );
      await act(async () => {
        await fireEvent.press(
          screen.getByRole('button', { name: 'SMTP security' }),
        );
      });
      const checkedSecurity = menuItems()
        .filter(({ checked }) => checked)
        .map(({ title }) => title);
      await chooseMenuItem('STARTTLS');
      const chosenSecurity: unknown = screen.getByRole('button', {
        name: 'SMTP security',
      }).props.accessibilityValue?.text;
      const credentialGuidance = screen.getAllByText(
        'Same as incoming if blank.',
      ).length;
      // The person changed the password at the mail server, and any separate SMTP password.
      synthetic.imap.password = 'replacement-password';
      Object.assign(synthetic.imap.smtp, sendingPassword);
      imap.server.failure = undefined;
      await act(async () => {
        await fireEvent.press(screen.getByRole('button', { name: 'Connect' }));
      });
      expect({
        canConnect,
        checkedSecurity,
        chosenSecurity,
        credentialGuidance,
        setups,
        failure: store.getSnapshot().imapFailure,
        password: screen.queryByLabelText('Password'),
        state: mailboxesOf(store.getSnapshot().snapshot)[0]?.state,
        security: mailboxesOf(store.getSnapshot().snapshot)[0]?.smtp?.security,
      }).toStrictEqual({
        canConnect: expectedConnect,
        checkedSecurity: ['SSL/TLS'],
        chosenSecurity: 'STARTTLS',
        credentialGuidance: 2,
        setups: [
          expect.objectContaining({
            password: 'replacement-password',
            smtp: {
              host: 'smtp.example.invalid',
              port: 465,
              security: 'starttls',
              username: 'alex',
              ...sendingPassword,
            },
          }),
        ],
        failure: undefined,
        password: null,
        state: 'connected',
        security: 'starttls',
      });
    },
  );

  it('labels only INBOX as the Inbox and keeps preset guidance when repairing an iCloud password', async () => {
    expect.hasAssertions();
    const imap = createSyntheticImap({
      address: 'alex@icloud.example.invalid',
    });
    imap.deliver('INBOX', { subject: 'Saved IMAP message' });
    imap.addFolder('Primary', ['inbox']);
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
    const mailboxes = {
      ...connections,
      getSnapshot: connections.getConnections,
    };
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
    // A folder with the inbox role keeps its own name beside the reserved INBOX.
    await expect(
      screen.findByRole('button', {
        name: 'Primary. In alex@icloud.example.invalid',
      }),
    ).resolves.toBeVisible();
    expect(
      screen.getAllByRole('button', {
        name: 'Inbox. In alex@icloud.example.invalid',
      }),
    ).toHaveLength(1);
    await openAccount();
    await settings('Email Accounts');
    await act(async () => {
      await fireEvent.press(
        screen.getByRole('button', {
          name: 'Enter the Password for alex@icloud.example.invalid Again',
        }),
      );
    });
    // Repair names the provider and its app-specific password while keeping the saved endpoint.
    expect(screen.getByRole('header', { name: 'iCloud Mail' })).toBeVisible();
    expect(
      screen.getByText(
        "iCloud Mail requires an app-specific password, which you create in your account's security settings. Your usual password does not work.",
      ),
    ).toBeVisible();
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

  it('chooses Spam and Trash folders for an IMAP server that marks none in a sheet from the All Mail notice, keeping the sheet open when saving fails', async () => {
    /* oxlint-disable vitest/max-expects -- One journey proves the choice, Cancel/reopen during Save, failure recovery and inclusion. */
    expect.hasAssertions();
    const imap = createSyntheticImap();
    imap.deliver('INBOX', { subject: 'Kept IMAP message' });
    imap.addFolder('Sent Messages', ['sent']);
    imap.addFolder('Bulk Mail');
    imap.addFolder('Deleted Messages');
    imap.deliver('Bulk Mail', { subject: 'Unwanted offer' });
    const account = await signedIn();
    const connection = await connectImap(account, {
      address: 'alex@example.invalid',
      host: 'imap.example.invalid',
      username: 'alex',
    });
    const { vault } = account.synthetic;
    let beforeFolders: (() => Promise<void>) | undefined = undefined;
    const store = createRegistration({
      ...vault,
      sealProfileRecord: async (record) => {
        await beforeFolders?.();
        return vault.sealProfileRecord(record);
      },
    });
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
    const notice = 'alex@example.invalid isn’t included';
    await expect(screen.findByText(notice)).resolves.toBeVisible();
    const open = async () => {
      await act(async () => {
        await fireEvent.press(
          screen.getByRole('button', { name: 'Choose Folders…' }),
        );
      });
      return folderChoiceSheet();
    };
    let sheet = await open();
    const save = () => sheet.getByRole('button', { name: 'Save' });
    const choose = async (role: string, folder: string) => {
      await act(async () => {
        await fireEvent.press(sheet.getByRole('button', { name: role }));
      });
      // An unavailable folder is dimmed, naming any role it already holds.
      const menu = menuSections().map(({ items }) =>
        items.map(({ title, subtitle, disabled }) => [
          title,
          subtitle,
          disabled,
        ]),
      );
      await chooseMenuItem(folder);
      return menu;
    };
    // Nothing is chosen for the person, and Save waits for both.
    expect(
      sheet.getByRole('header', { name: 'Choose Spam and Trash Folders' }),
    ).toBeVisible();
    expect(sheet.getAllByText('Not marked by its server')).toHaveLength(2);
    expect(save()).toBeDisabled();
    await choose('Spam', 'Bulk Mail');
    expect(save()).toBeDisabled();
    // Cancel closes the sheet without saving, and reopening starts over.
    await act(async () => {
      await fireEvent.press(sheet.getByRole('button', { name: 'Cancel' }));
    });
    expect(folderChoice()).toBeNull();
    sheet = await open();
    expect(
      sheet
        .getAllByRole('button', { name: /^(?:Spam|Trash)$/u })
        .map((button): unknown => button.props.accessibilityValue?.text),
    ).toStrictEqual(['Choose a Folder', 'Choose a Folder']);
    const spamMenu = await choose('Spam', 'Bulk Mail');
    // A folder chosen for Spam, or holding another role, is not offered for Trash.
    const trashMenu = await choose('Trash', 'Deleted Messages');
    expect(save()).toBeEnabled();
    account.synthetic.backend.offline = true;
    await act(async () => {
      await fireEvent.press(save());
    });
    await expect(
      sheet.findByText(
        'Couldn’t save your folder choices. Check your connection and try again. Your previous folders are still in use.',
      ),
    ).resolves.toBeVisible();
    expect(folderChoice()).toBeVisible();
    expect(screen.getByText(notice)).toBeVisible();
    account.synthetic.backend.offline = false;
    let savingFolders: () => void = () => undefined;
    let finishSaving: () => void = () => undefined;
    // oxlint-disable-next-line promise/avoid-new -- Observe the real vault operation starting.
    const entered = new Promise<void>((resolve) => {
      savingFolders = resolve;
    });
    // oxlint-disable-next-line promise/avoid-new -- Hold the external vault boundary during Save.
    const held = new Promise<void>((resolve) => {
      finishSaving = resolve;
    });
    beforeFolders = () => {
      savingFolders();
      return held;
    };
    await act(async () => {
      await fireEvent.press(save());
      await entered;
    });
    try {
      expect(sheet.getByText(/^Updating All Mail…/u)).toBeVisible();
      expect(save()).toBeDisabled();
      // A cancelled sheet's pending save must not close a replacement sheet in this window.
      await act(async () => {
        await fireEvent.press(sheet.getByRole('button', { name: 'Cancel' }));
      });
      sheet = await open();
      await choose('Spam', 'Deleted Messages');
    } finally {
      await act(async () => {
        finishSaving();
      });
    }
    // The completed save includes the connection, while the new sheet keeps its unsaved pick.
    await waitFor(() => {
      expect(screen.queryByText(notice)).toBeNull();
    });
    expect(folderChoice()).toBeVisible();
    expect(
      sheet.getByRole('button', { name: 'Spam' }).props.accessibilityValue
        ?.text,
    ).toBe('Deleted Messages');
    // The new sheet can still save normally, closing only after its own choices are committed.
    beforeFolders = undefined;
    await choose('Trash', 'Bulk Mail');
    await act(async () => {
      await fireEvent.press(save());
    });
    await waitFor(() => {
      expect(folderChoice()).toBeNull();
    });
    await expect(screen.findByText('Kept IMAP message')).resolves.toBeVisible();
    expect({
      spamMenu,
      trashMenu,
      chosen: mailboxesOf(store.getSnapshot().snapshot)[0]?.folders,
      spam: screen.queryByText('Unwanted offer'),
    }).toStrictEqual({
      spamMenu: [
        [
          ['Inbox', undefined, true],
          ['Sent Messages', 'Sent', true],
        ],
        [
          ['Bulk Mail', undefined, false],
          ['Deleted Messages', undefined, false],
        ],
      ],
      trashMenu: [
        [
          ['Inbox', undefined, true],
          ['Sent Messages', 'Sent', true],
          ['Bulk Mail', 'Spam', true],
        ],
        [['Deleted Messages', undefined, false]],
      ],
      chosen: { junk: 'Deleted Messages', trash: 'Bulk Mail' },
      spam: null,
    });
  });
  /* oxlint-enable vitest/max-expects */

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
    await act(async () => {
      await fireEvent.press(
        folderChoiceSheet().getByRole('button', { name: 'Save' }),
      );
    });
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

  it('keeps a failed folder warning on its exact sidebar row through navigation and recovery, and retires removed folders', async () => {
    /* oxlint-disable vitest/max-expects -- One journey proves the warning, the fallback and a recreated folder. */
    expect.hasAssertions();
    const imap = createSyntheticImap();
    imap.deliver('INBOX', { subject: 'Saved IMAP message' });
    imap.addFolder('Archive');
    imap.addFolder('2026');
    imap.addFolder('Archive\n2026');
    imap.deliver('Archive\n2026', { subject: 'Private archived message' });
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
    await act(async () => {
      await fireEvent.press(
        await screen.findByRole('button', {
          name: 'Archive\n2026. In alex@example.invalid',
        }),
      );
    });
    await expect(
      screen.findByText('Private archived message'),
    ).resolves.toBeVisible();
    // The list heading names the chosen folder, which matters where the sidebar is hidden.
    expect(screen.getByRole('header', { name: 'Archive\n2026' })).toBeVisible();
    await act(async () => {
      await fireEvent.press(
        screen.getByRole('button', { name: 'Inbox. In alex@example.invalid' }),
      );
    });
    const [mailbox] = mailboxes.getSnapshot();
    assert.ok(mailbox);
    assert.ok('openFolder' in mailbox.inbox);
    const { inbox } = mailbox;
    const beforeFolderFailure = inbox.getSnapshot();
    imap.server.failure = 'offline';
    // A folder update must reach the sidebar even when its Inbox snapshot is unchanged.
    await act(async () => {
      await inbox.openFolder('Archive\n2026');
    });
    expect(inbox.getSnapshot()).toBe(beforeFolderFailure);
    expect(
      screen.getByRole('button', {
        name: 'Archive\n2026. In alex@example.invalid',
      }).props.accessibilityValue?.text,
    ).toBe(
      'Folders could not be listed. Try again when the mail server can be reached.',
    );
    // An unreachable server keeps the cached folder visible and says it could not be refreshed.
    imap.server.failure = 'offline';
    await act(async () => {
      await fireEvent.press(
        screen.getByRole('button', {
          name: 'Archive\n2026. In alex@example.invalid',
        }),
      );
    });
    expect(screen.getByText('Private archived message')).toBeVisible();
    const unlisted =
      'Folders could not be listed. Try again when the mail server can be reached.';
    expect(screen.getByRole('alert')).toHaveTextContent(unlisted);
    // The failed folder keeps its warning in the sidebar after the person moves to the Inbox.
    await act(async () => {
      await fireEvent.press(
        screen.getByRole('button', { name: 'Inbox. In alex@example.invalid' }),
      );
    });
    expect([
      screen.queryByRole('alert'),
      screen.getByRole('button', {
        name: 'Archive\n2026. In alex@example.invalid',
      }).props.accessibilityValue?.text,
      screen.getByRole('button', { name: 'Archive. In alex@example.invalid' })
        .props.accessibilityValue?.text,
      screen.getByRole('button', { name: '2026. In alex@example.invalid' })
        .props.accessibilityValue?.text,
    ]).toStrictEqual([null, unlisted, undefined, undefined]);
    // A first read that fails has no cached rows, but its warning must survive an Inbox reload.
    await act(async () => {
      await inbox.openFolder('2026');
      await mailboxes.load();
    });
    expect(
      screen.getByRole('button', { name: '2026. In alex@example.invalid' })
        .props.accessibilityValue?.text,
    ).toBe(unlisted);
    // A successful read clears that folder's warning without hiding its cached mail.
    imap.server.failure = undefined;
    await act(async () => {
      await fireEvent.press(
        screen.getByRole('button', {
          name: 'Archive\n2026. In alex@example.invalid',
        }),
      );
    });
    expect([
      screen.queryByRole('alert'),
      screen.getByRole('button', {
        name: 'Archive\n2026. In alex@example.invalid',
      }).props.accessibilityValue?.text,
    ]).toStrictEqual([null, undefined]);
    expect(screen.getByText('Private archived message')).toBeVisible();
    // A folder the refreshed listing no longer offers is not shown from its stale cache.
    imap.server.failure = undefined;
    imap.removeFolder('Archive\n2026');
    await act(async () => {
      await mailboxes.load();
    });
    await expect(
      screen.findByText('Saved IMAP message'),
    ).resolves.toBeVisible();
    expect(screen.queryByText('Private archived message')).toBeNull();
    // Recreating that name does not restore a discarded choice or expose the old cached rows.
    imap.addFolder('Archive\n2026');
    imap.renumber('Archive\n2026');
    imap.deliver('Archive\n2026', { subject: 'New archived message' });
    await act(async () => {
      await mailboxes.load();
    });
    expect(screen.getByText('Saved IMAP message')).toBeVisible();
    expect(screen.queryByText('Private archived message')).toBeNull();
    expect(screen.queryByText('New archived message')).toBeNull();
    await act(async () => {
      await fireEvent.press(
        screen.getByRole('button', {
          name: 'Archive\n2026. In alex@example.invalid',
        }),
      );
    });
    await expect(
      screen.findByText('New archived message'),
    ).resolves.toBeVisible();
    expect(screen.queryByText('Private archived message')).toBeNull();
  });
  /* oxlint-enable vitest/max-expects */

  it('organizes IMAP mail from the reader with Undo and Move to, and searches its folders at the server', async () => {
    /* oxlint-disable vitest/max-expects -- One journey proves flags, archive with Undo, restore, Move to and search. */
    expect.hasAssertions();
    const imap = createSyntheticImap();
    const invoice = imap.deliver('INBOX', { subject: 'Quarterly invoice' });
    const lunch = imap.deliver('INBOX', { subject: 'Team lunch' });
    imap.addFolder('Archived Mail', ['archive']);
    imap.addFolder('Deleted Messages', ['trash']);
    const deleted = imap.deliver('Deleted Messages', {
      subject: 'Recovered message',
    });
    imap.addFolder('Projects');
    imap.deliver('Projects', { subject: 'Filed invoice' });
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
    function Organizing() {
      const [selected, setSelected] = useState<Selection>();
      return (
        <CommandPaletteProvider windowId="organizing">
          <InboxProvider mailboxes={mailboxes}>
            <Shell
              onClose={() => {
                setSelected(undefined);
              }}
              onSelect={setSelected}
              selected={selected}
            />
            <MessageDetail
              id={selected?.id}
              mailbox={selected?.mailbox}
              onClose={() => {
                setSelected(undefined);
              }}
            />
            <CommandBar />
          </InboxProvider>
        </CommandPaletteProvider>
      );
    }
    await render(
      <RegistrationGate
        store={started(store)}
        preview={false}>
        <Organizing />
      </RegistrationGate>,
    );
    const press = async (name: string | RegExp) => {
      await act(async () => {
        await fireEvent.press(await screen.findByRole('button', { name }));
      });
    };

    // Opening a message marks it read, at the server.
    await press(/Quarterly invoice/u);
    await expect(
      screen.findByRole('header', { name: 'Quarterly invoice' }),
    ).resolves.toBeVisible();
    await waitFor(() => {
      expect(imap.server.changes).toStrictEqual([`read INBOX ${invoice}`]);
    });
    // IMAP folders have no labels, and the toolbar's own buttons mark read state and move, so More
    // holds only Print…, Export as PDF… and Message Zoom….
    await fireEvent.press(screen.getByRole('button', { name: 'More' }));
    expect(menuItems().map(({ title }) => title)).toStrictEqual([
      'Print…',
      'Export as PDF…',
      'Message Zoom…',
    ]);
    await dismissMenu();
    // The star is offered only by the Command Palette (#2084): Star sets the server's \Flagged
    // flag and keeps the reader open, and the toolbar shows no star either way.
    expect(screen.queryByRole('button', { name: 'Star' })).toBeNull();
    await press('Open Command Palette');
    await press('Star');
    await waitFor(() => {
      expect(imap.server.changes.at(-1)).toBe(`flag INBOX ${invoice}`);
    });
    expect(
      screen.getByRole('header', { name: 'Quarterly invoice' }),
    ).toBeVisible();
    expect(screen.queryByRole('button', { name: 'Remove Star' })).toBeNull();
    await press('Open Command Palette');
    await press('Remove Star');
    await waitFor(() => {
      expect(imap.server.changes.at(-1)).toBe(`unflag INBOX ${invoice}`);
    });

    // Archive moves it to the folder the server declares, closes the reader and offers Undo.
    await press('Archive');
    await waitFor(() => {
      expect(
        screen.queryByRole('header', { name: 'Quarterly invoice' }),
      ).toBeNull();
    });
    expect(imap.server.changes.at(-1)).toBe(
      `move INBOX ${invoice} Archived Mail`,
    );
    await expect(
      screen.findByText('Archived: “Quarterly invoice”.'),
    ).resolves.toBeVisible();
    expect(
      screen.queryByRole('button', { name: /Quarterly invoice/u }),
    ).toBeNull();
    await press('Undo');
    // The row grows back into view as it returns.
    await waitFor(() => {
      expect(
        screen.getByRole('button', { name: /Quarterly invoice/u }),
      ).toBeVisible();
    });
    expect(imap.server.changes.at(-1)).toBe('move Archived Mail 1 INBOX');

    // Trash offers Move to Inbox, which closes the reader and offers no Undo.
    await press('Deleted Messages. In alex@example.invalid');
    await press(/Recovered message/u);
    for (const name of ['Archive', 'Delete', 'Move to Spam']) {
      expect(screen.queryByRole('button', { name })).toBeNull();
    }
    await press('Move to Inbox');
    await waitFor(() => {
      expect(imap.server.changes.at(-1)).toBe(
        `move Deleted Messages ${deleted} INBOX`,
      );
      expect(
        screen.queryByRole('header', { name: 'Recovered message' }),
      ).toBeNull();
    });
    await expect(
      screen.findByText('Moved back to the Inbox: “Recovered message”.'),
    ).resolves.toBeVisible();
    expect(screen.queryByRole('button', { name: 'Undo' })).toBeNull();
    await press('Inbox. In alex@example.invalid');
    await expect(
      screen.findByRole('button', { name: /Recovered message/u }),
    ).resolves.toBeVisible();

    // Move's system menu lists the mailbox's other folders; dismissing it moves nothing.
    await press(/Team lunch/u);
    await press('Folders');
    expect(menuItems()).toMatchObject([
      { title: 'Archived Mail', accessibilityLabel: 'Move to Archived Mail' },
      {
        title: 'Deleted Messages',
        accessibilityLabel: 'Move to Deleted Messages',
      },
      { title: 'Projects', accessibilityLabel: 'Move to Projects' },
    ]);
    await dismissMenu();
    // Only opening it changed it.
    expect(imap.server.changes.at(-1)).toBe(`read INBOX ${lunch}`);
    await press('Folders');
    imap.server.loseReply = true;
    await chooseMenuItem('Projects');
    await waitFor(() => {
      expect(imap.server.changes.at(-1)).toBe(`move INBOX ${lunch} Projects`);
    });
    expect(screen.queryByRole('header', { name: 'Team lunch' })).toBeNull();

    await expect(
      screen.findByText(
        'The mail server has not confirmed where “Team lunch” moved. Check its folders, then discard this change to continue. It will not be sent again.',
      ),
    ).resolves.toBeVisible();
    await press('Discard Change');
    expect(
      imap.server.changes.filter(
        (change) => change === `move INBOX ${lunch} Projects`,
      ),
    ).toHaveLength(1);

    // The server searches the Inbox and the other folders once typing pauses.
    await act(async () => {
      await fireEvent.changeText(
        await screen.findByLabelText('Search senders and subjects'),
        'invoice',
      );
    });
    await expect(
      screen.findByRole('header', { name: 'From mail servers' }),
    ).resolves.toBeVisible();
    await waitFor(() => {
      expect(
        screen.getAllByRole('button', { name: /Filed invoice/u }),
      ).toHaveLength(1);
    });
    expect(
      imap.server.reads.filter((read) => read.startsWith('search ')),
    ).toStrictEqual([
      'search INBOX',
      'search Archived Mail',
      'search Projects',
    ]);
  });
  /* oxlint-enable vitest/max-expects */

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

  it('turns a mailbox’s New Mail Notifications on from Settings, asking for permission the first time', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail({ messages: 1 });
    const { synthetic, setup } = await signedIn();
    await setup.addMailbox();
    await setup.addMailbox('microsoft-graph');
    const store = createRegistration(synthetic.vault);
    const mailboxes = gmailMailboxes(store, {
      [alex]: { native: gmail.native },
      [syntheticMailboxes['casey@example.invalid']]: createSyntheticGraph(),
    });
    const device = {
      authorization: 'undetermined',
      previews: false,
      badge: 'off',
      sound: 'default',
    };
    const requests: string[] = [];
    const notifications = createNotifications(
      {
        notificationSettings: () => Promise.resolve({ ...device }),
        requestNotifications: () => {
          requests.push('permission');
          device.authorization = 'authorized';
          return Promise.resolve({ ...device });
        },
        setNotificationPreviews: (previews) => {
          device.previews = previews;
          return Promise.resolve({ ...device });
        },
        setNotificationBadge: () => Promise.resolve({ ...device }),
        setNotificationSound: () => Promise.resolve({ ...device }),
        setNotificationProfile: () => Promise.resolve({ ...device }),
        setBadgeCount: () => Promise.resolve(null),
        openNotificationSettings: () => Promise.resolve(null),
        postNotifications: () => Promise.resolve(null),
      },
      () => english,
    );
    await render(
      <NotificationsContext value={notifications}>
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
      </NotificationsContext>,
    );
    await openAccount();
    await settings('Notifications');
    const mailbox = await settingsWindow().findByRole('switch', {
      name: 'Gmail · alex@example.invalid',
    });
    // Off until turned on, with generic content by default; every provider has its own switch.
    expect({
      mailbox: mailbox.props.value,
      microsoft: settingsWindow().getByRole('switch', {
        name: 'Microsoft · casey@example.invalid',
      }).props.value,
      previews: settingsWindow().getByRole('switch', {
        name: 'Show Sender and Subject',
      }).props.value,
      // Each Profile's Badge and sound switch waits until notifications are allowed.
      profiles: settingsWindow().queryByRole('switch', {
        name: 'Badge and sound for Primary Profile',
      }),
    }).toStrictEqual({
      mailbox: false,
      microsoft: false,
      previews: false,
      profiles: null,
    });
    await act(async () => {
      await fireEvent(mailbox, 'valueChange', true);
    });
    await expect(settingsWindow().findByText('Allowed')).resolves.toBeVisible();
    expect({
      requests,
      notifying: mailboxesOf(store.getSnapshot().snapshot).map(
        ({ notifications: on }) => on,
      ),
      shown: settingsWindow().getByRole('switch', {
        name: 'Gmail · alex@example.invalid',
      }).props.value,
    }).toStrictEqual({
      requests: ['permission'],
      notifying: [true, undefined],
      shown: true,
    });
  });

  it('keeps the saved Dock badge, New mail sound and Profile switch, dimmed, while notifications are denied and saves new ones once they are allowed', async () => {
    expect.hasAssertions();
    const { synthetic, setup } = await signedIn();
    await setup.addMailbox();
    const store = createRegistration(synthetic.vault);
    const mailboxes = gmailMailboxes(store, {
      [alex]: { native: createSyntheticGmail({ messages: 1 }).native },
    });
    // Unread in Inbox and Glass were chosen on this Mac before notifications were turned off.
    const device = {
      authorization: 'denied',
      previews: false,
      badge: 'inbox',
      sound: 'Glass',
      badgeSoundOff: [] as string[],
    };
    const profileChoices: unknown[] = [];
    const notifications = createNotifications(
      {
        notificationSettings: () => Promise.resolve({ ...device }),
        requestNotifications: () => Promise.resolve({ ...device }),
        setNotificationPreviews: () => Promise.resolve({ ...device }),
        setNotificationBadge: (badge) => {
          device.badge = badge;
          return Promise.resolve({ ...device });
        },
        setNotificationSound: (sound) => {
          device.sound = sound;
          return Promise.resolve({ ...device });
        },
        setNotificationProfile: (owner, profile, on) => {
          profileChoices.push({ owner, profile, on });
          // The test only switches a Profile off.
          device.badgeSoundOff = [profile];
          return Promise.resolve({ ...device });
        },
        setBadgeCount: () => Promise.resolve(null),
        openNotificationSettings: () => Promise.resolve(null),
        postNotifications: () => Promise.resolve(null),
      },
      () => english,
    );
    await render(
      <NotificationsContext value={notifications}>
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
      </NotificationsContext>,
    );
    await openAccount();
    await settings('Notifications');
    const badge = () =>
      settingsWindow().getByRole('button', { name: 'Dock badge' });
    await settingsWindow().findByText(
      'Your choices are kept and apply as soon as notifications are allowed.',
    );
    const sound = () =>
      settingsWindow().getByRole('button', { name: 'New mail sound' });
    const profile = () =>
      settingsWindow().getByRole('switch', {
        name: 'Badge and sound for Primary Profile',
      });
    const shown = () => ({
      badge: badge().props.accessibilityValue?.text,
      sound: sound().props.accessibilityValue?.text,
      profile: profile().props.value,
      disabled: [
        badge().props.accessibilityState?.disabled,
        sound().props.accessibilityState?.disabled,
        profile().props.disabled,
      ],
    });
    const denied = shown();
    // The person allows notifications in System Settings and comes back.
    device.authorization = 'authorized';
    await act(() => notifications.load());
    await act(async () => {
      await fireEvent(badge(), 'select', { nativeEvent: { id: 'off' } });
    });
    await act(async () => {
      await fireEvent(sound(), 'select', { nativeEvent: { id: 'Tink' } });
    });
    await act(async () => {
      await fireEvent(profile(), 'valueChange', false);
    });
    expect({
      denied,
      allowed: shown(),
      saved: { badge: device.badge, sound: device.sound, profileChoices },
      footer:
        settingsWindow().queryByText(
          'Counts unread mail in Inbox. Sounds play only for notifications that are shown.',
        ) !== null,
    }).toStrictEqual({
      denied: {
        badge: 'Unread in Inbox',
        sound: 'Glass',
        profile: true,
        disabled: [true, true, true],
      },
      allowed: {
        badge: 'Off',
        sound: 'Tink',
        profile: false,
        disabled: [false, false, false],
      },
      saved: {
        badge: 'off',
        sound: 'Tink',
        profileChoices: [
          {
            owner: ownerOf(store.getSnapshot().snapshot),
            profile: 'default',
            on: false,
          },
        ],
      },
      footer: true,
    });
  });

  it('lists the Profile’s Blocked Senders in Settings, newest first with their moves, and unblocks the selected one', async () => {
    expect.hasAssertions();
    const { synthetic, setup } = await signedIn();
    await setup.addMailbox();
    const store = createRegistration(synthetic.vault);
    await store.restoreOnce();
    // Blocked Sender storage on this device, which always accepts a write.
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
    await blocked.block(defaultProfile, 'offers@growthleads.io');
    await blocked.screen(defaultProfile, { id: alex, moves: true }, [
      {
        id: 'offer',
        address: 'offers@growthleads.io',
        receivedAt: '2026-11-13T09:00:00Z',
      },
    ]);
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
    const offers = await settingsWindow().findByRole('button', {
      name: 'offers@growthleads.io',
    });
    expect({
      group: settingsWindow().getByText('Primary Profile').props.children,
      moved: settingsWindow().queryByText(/^Blocked .+ · 1 moved to Trash$/u)
        ?.props.children,
    }).toStrictEqual({ group: 'Primary Profile', moved: expect.any(String) });
    // A sender blocked from a reader while Settings is open joins the list, newest first.
    const noreplyBlockedAt = Date.now() + 1000;
    const blockedLater = jest
      .spyOn(Date, 'now')
      .mockReturnValue(noreplyBlockedAt);
    await act(async () => {
      await blocked.block(defaultProfile, 'noreply@crypto-daily.co');
    });
    blockedLater.mockRestore();
    await expect(
      settingsWindow().findByText(/^Blocked .+ · 0 since$/u),
    ).resolves.toBeVisible();
    const unblock = settingsWindow().getByRole('button', { name: 'Unblock' });
    // − unblocks nothing until a row is selected.
    expect({
      rows: settingsWindow()
        .getAllByRole('button', { name: /@/u })
        .map((row) => row.props.accessibilityLabel),
      unblock: unblock.props.accessibilityState?.disabled,
    }).toStrictEqual({
      rows: ['noreply@crypto-daily.co', 'offers@growthleads.io'],
      unblock: true,
    });
    // A selected address unblocked elsewhere leaves − nothing to unblock.
    await fireEvent.press(
      settingsWindow().getByRole('button', { name: 'noreply@crypto-daily.co' }),
    );
    await act(async () => {
      await blocked.unblock(defaultProfile, 'noreply@crypto-daily.co');
    });
    await waitFor(() => {
      expect(unblock).toBeDisabled();
    });
    // Blocked again, even at the same instant, it is a new block that is not selected.
    const clock = jest.spyOn(Date, 'now').mockReturnValue(noreplyBlockedAt);
    await act(async () => {
      await blocked.block(defaultProfile, 'noreply@crypto-daily.co');
    });
    clock.mockRestore();
    await expect(
      settingsWindow().findByRole('button', {
        name: 'noreply@crypto-daily.co',
      }),
    ).resolves.toHaveProp('accessibilityState', { selected: false });
    await fireEvent.press(offers);
    await act(async () => {
      await fireEvent.press(unblock);
      await blocked.unblock(defaultProfile, 'noreply@crypto-daily.co');
    });
    await expect(
      settingsWindow().findByText(
        'No Blocked Senders. Block one from the sender’s name in a message.',
      ),
    ).resolves.toBeVisible();
  });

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

  it('lists the Profile’s Blocked Domains in Settings before its addresses, with their choices, and unblocks the selected one', async () => {
    expect.hasAssertions();
    const { synthetic, setup } = await signedIn();
    await setup.addMailbox();
    const store = createRegistration(synthetic.vault);
    await store.restoreOnce();
    // Blocked Sender storage on this device, which always accepts a write.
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
    await blocked.block(defaultProfile, 'offers@growthleads.io');
    await blocked.blockDomain(defaultProfile, 'mail.nw-deals.com', {
      subdomains: true,
      exempt: ['eva@mail.nw-deals.com'],
    });
    const later = jest.spyOn(Date, 'now').mockReturnValue(Date.now() + 1000);
    await blocked.blockDomain(defaultProfile, 'xn--pple-43d.com', {
      subdomains: false,
      exempt: [],
    });
    later.mockRestore();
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
    const nwDeals = await settingsWindow().findByRole('button', {
      name: 'mail.nw-deals.com',
    });
    // Domains come first, newest first, each with its choices or the characters it shows.
    expect({
      groups: settingsWindow()
        .getAllByText(/^(?:Domains|Addresses)$/u)
        .map((title) => title.props.children),
      rows: settingsWindow()
        .getAllByRole('button', { name: /\./u })
        .map((row) => row.props.accessibilityLabel),
      exempt: settingsWindow().getByText('With subdomains · 1 exemption').props
        .children,
      shown: settingsWindow().getAllByText(/^Shown as /u).length,
    }).toStrictEqual({
      groups: ['Domains', 'Addresses'],
      rows: ['xn--pple-43d.com', 'mail.nw-deals.com', 'offers@growthleads.io'],
      exempt: 'With subdomains · 1 exemption',
      shown: 1,
    });
    // The Domains group's − unblocks the selected domain and leaves the address blocked.
    const [unblockDomain, unblockAddress] = settingsWindow().getAllByRole(
      'button',
      { name: 'Unblock' },
    );
    assert.ok(unblockDomain);
    assert.ok(unblockAddress);
    await fireEvent.press(nwDeals);
    expect(unblockAddress).toBeDisabled();
    await act(async () => {
      await fireEvent.press(unblockDomain);
    });
    await waitFor(() => {
      expect(
        settingsWindow().queryByRole('button', { name: 'mail.nw-deals.com' }),
      ).toBeNull();
    });
    await expect(blocked.blockedDomains(defaultProfile)).resolves.toMatchObject(
      [{ domain: 'xn--pple-43d.com' }],
    );
    await expect(blocked.blockedSenders(defaultProfile)).resolves.toMatchObject(
      [{ address: 'offers@growthleads.io' }],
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

  it('retains setup after declined consent and connects a reselected Gmail account after remount', async () => {
    expect.hasAssertions();
    const synthetic = await createRegistrationScenario('registration-declined');
    const first = await render(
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
    await expect(
      screen.findByRole('header', { name: 'Connect your mail' }),
    ).resolves.toBeVisible();
    expect(
      screen.queryByRole('header', { name: 'Account & Devices' }),
    ).toBeNull();
    // A build that cannot authorize Microsoft mail never offers it.
    expect(
      screen.queryByRole('button', { name: 'Microsoft 365 and Outlook' }),
    ).toBeNull();
    await first.unmount();
    await render(
      <RegistrationGate
        store={started(createRegistration(synthetic.vault))}
        preview={false}>
        {null}
      </RegistrationGate>,
    );
    await act(async () => {
      await fireEvent.press(
        await screen.findByRole('button', {
          name: 'Choose Another Google Mailbox',
        }),
      );
    });
    await expect(
      screen.findByRole('header', { name: 'Account & Devices' }),
    ).resolves.toBeVisible();
    expect(
      screen.getByText('other@example.invalid is connected on this device.'),
    ).toBeVisible();
  });

  it('offers interactive sign-in to recover a retained account after interruption', async () => {
    expect.hasAssertions();
    const synthetic = await createRegistrationScenario(
      'registration-interrupted',
    );
    await createRegistration(synthetic.vault).register('google');
    // The relaunched host's first mailbox authorization is interrupted.
    const store = createRegistration(synthetic.relaunch());
    await render(
      <RegistrationGate
        store={started(store)}
        preview={false}>
        {null}
      </RegistrationGate>,
    );
    await act(async () => {
      await fireEvent.press(
        await screen.findByRole('button', { name: 'Gmail' }),
      );
    });
    await act(async () => {
      await fireEvent.press(
        await screen.findByRole('button', {
          name: 'Sign In Again with Google',
        }),
      );
    });
    await act(async () => {
      await fireEvent.press(
        await screen.findByRole('button', { name: 'Gmail' }),
      );
    });
    await expect(
      screen.findByText('alex@example.invalid is connected on this device.'),
    ).resolves.toBeVisible();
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

  it('continues Apple sign-in into separate Gmail authorization and keeps the relay address as contact information', async () => {
    /* oxlint-disable vitest/max-expects -- One journey proves the provider choice and the Gmail grant. */
    expect.hasAssertions();
    const synthetic = await createRegistrationScenario('registration-declined');
    await render(
      <RegistrationGate
        store={started(createRegistration(synthetic.vault))}
        preview={false}>
        {null}
      </RegistrationGate>,
    );
    await continueToSignIn();
    await act(async () => {
      await fireEvent.press(await screen.findByTestId('sign-in-with-apple'));
    });
    await expect(
      screen.findByRole('header', { name: 'Connect your mail' }),
    ).resolves.toBeVisible();
    expect(
      screen.getByText(/Signing in with Apple does not give access to mail/u),
    ).toBeVisible();
    expect(
      screen.getByText(
        'Signed in with Apple. Contact email: relay@privaterelay.example.invalid.',
      ),
    ).toBeVisible();
    // A provider row opens its IMAP form in place; Cancel returns to the providers.
    await act(async () => {
      await fireEvent.press(
        screen.getByRole('button', { name: 'iCloud Mail' }),
      );
    });
    expect(screen.getByRole('header', { name: 'iCloud Mail' })).toBeVisible();
    await act(async () => {
      await fireEvent.press(screen.getByRole('button', { name: 'Cancel' }));
    });
    expect(screen.queryByRole('header', { name: 'iCloud Mail' })).toBeNull();
    await act(async () => {
      await fireEvent.press(
        await screen.findByRole('button', {
          name: 'Choose Another Google Mailbox',
        }),
      );
    });
    // The connected mailbox comes from the Gmail grant, never the Apple address.
    await expect(
      screen.findByText('other@example.invalid is connected on this device.'),
    ).resolves.toBeVisible();
    await settings('Email Accounts');
    expect(
      screen.getByRole('button', { name: 'Add Another Gmail Mailbox' }),
    ).toBeVisible();
    expect(
      screen.queryByRole('button', { name: 'Add a Microsoft Mailbox' }),
    ).toBeNull();
  });

  it('connects Microsoft mail as the first mailbox after Apple sign-in, without Gmail, and reads its Inbox', async () => {
    /* oxlint-disable vitest/max-expects -- One journey proves the provider choice, connection and Inbox. */
    expect.hasAssertions();
    const synthetic = await createRegistrationScenario('registration-success');
    const store = createRegistration(synthetic.vault);
    const graph = createSyntheticGraph();
    graph.deliver({
      from: { name: 'Rowan Hale', address: 'rowan@example.invalid' },
      subject: 'Garden plans',
    });
    const mailboxes = gmailMailboxes(store, {
      [syntheticMailboxes['casey@example.invalid']]: graph,
    });
    await render(
      <RegistrationGate
        store={started(store)}
        microsoft
        preview={false}>
        <InboxProvider mailboxes={mailboxes}>
          <Shell
            onSelect={() => undefined}
            selected={undefined}
          />
        </InboxProvider>
      </RegistrationGate>,
    );
    const press = async (name: string) => {
      await act(async () => {
        await fireEvent.press(await screen.findByRole('button', { name }));
      });
    };
    await press('Continue');
    await act(async () => {
      await fireEvent.press(await screen.findByTestId('sign-in-with-apple'));
    });
    // Sign-in alone asks no provider for mail; the person chooses one.
    await expect(
      screen.findByRole('header', { name: 'Connect your mail' }),
    ).resolves.toBeVisible();
    expect(screen.getByRole('button', { name: 'Gmail' })).toBeVisible();
    await press('Microsoft 365 and Outlook');
    await expect(
      screen.findByText('casey@example.invalid is connected on this device.'),
    ).resolves.toBeVisible();
    await settings('Email Accounts');
    expect(
      screen.getByRole('button', { name: 'Add a Microsoft Mailbox' }),
    ).toBeVisible();
    await settings('Account & Devices');
    await act(async () => {
      await fireEvent.changeText(
        await screen.findByLabelText('Last four characters'),
        lastFour(recoveryKeyOf(synthetic)),
      );
    });
    await press('Confirm Recovery Key');
    await expect(
      screen.findByRole('button', {
        name: 'Unread. Rowan Hale. Garden plans',
      }),
    ).resolves.toBeVisible();
    expect(screen.getByText('Encrypted on this device')).toBeVisible();
    expect(screen.queryByText('Gmail · Encrypted on this device')).toBeNull();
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

  // Opens the Garden plans reader of a connected Microsoft mailbox and its Move menu.
  const openMicrosoftMove = async (
    graph: ReturnType<typeof createSyntheticGraph>,
  ) => {
    const synthetic = await createRegistrationScenario('registration-success');
    const store = createRegistration(synthetic.vault);
    await store.register('apple');
    await store.addMailbox('microsoft-graph');
    await store.confirmRecoveryKey(lastFour(recoveryKeyOf(synthetic)));
    const plans = graph.deliver({ subject: 'Garden plans' });
    const mailboxes = gmailMailboxes(store, {
      [syntheticMailboxes['casey@example.invalid']]: graph,
    });
    function Reading() {
      const [selected, setSelected] = useState<Selection>();
      const close = () => {
        setSelected(undefined);
      };
      return (
        <InboxProvider mailboxes={mailboxes}>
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
    for (const name of [/Garden plans/u, 'Folders']) {
      await act(async () => {
        await fireEvent.press(await screen.findByRole('button', { name }));
      });
    }
    return plans;
  };

  it('moves Microsoft mail to a nested folder from the reader’s system Move menu', async () => {
    expect.hasAssertions();
    const graph = createSyntheticGraph();
    const lisbon = graph.createFolder('Lisbon', graph.createFolder('Travel'));
    const plans = await openMicrosoftMove(graph);
    // Each folder is named by its path, so a nested one stays apart from its parent.
    expect(menuItems()).toMatchObject([
      { title: 'Travel', accessibilityLabel: 'Move to Travel' },
      {
        title: 'Travel / Lisbon',
        accessibilityLabel: 'Move to Travel / Lisbon',
      },
    ]);
    // A Microsoft message is in one folder: it moves from the Move menu.
    await chooseMenuItem('Travel / Lisbon');
    await waitFor(() => {
      expect(graph.folderOf(plans)).toBe(lisbon);
    });
    expect(screen.queryByRole('header', { name: 'Garden plans' })).toBeNull();
  });

  it('shows a Microsoft mailbox without folders as a disabled note in its Move menu', async () => {
    expect.hasAssertions();
    const graph = createSyntheticGraph();
    const plans = await openMicrosoftMove(graph);
    expect(menuItems()).toMatchObject([
      {
        title: 'This Microsoft mailbox has no folders of its own yet.',
        disabled: true,
      },
    ]);
    await dismissMenu();
    expect(graph.folderOf(plans)).toBe('inbox');
  });

  it('chooses remote image policies for this device and each mailbox, explains a refused choice, and clears remote content', async () => {
    expect.hasAssertions();
    const synthetic = await createRegistrationScenario('registration-declined');
    const saved: string[] = [];
    const setRemoteContentSettings = jest.fn((settings: string) => {
      saved.push(settings);
      return Promise.resolve(null);
    });
    let cleared: () => void = () => undefined;
    // oxlint-disable-next-line promise/avoid-new -- Hold the native clear while Clearing… shows.
    const clearing = new Promise<null>((resolve) => {
      cleared = () => {
        resolve(null);
      };
    });
    const clearRemoteContent = jest.fn(() => clearing);
    const remoteContent = createRemoteContentSettings({
      remoteContentSettings: () => Promise.resolve({ settings: null }),
      setRemoteContentSettings,
      clearRemoteContent,
    });
    await remoteContent.load();
    const announce = jest.mocked(AccessibilityInfo.announceForAccessibility);
    announce.mockClear();
    await render(
      <RegistrationGate
        store={started(createRegistration(synthetic.vault))}
        preview={false}
        remoteContent={remoteContent}>
        {null}
      </RegistrationGate>,
    );
    const press = async (name: string) => {
      await act(async () => {
        await fireEvent.press(await screen.findByRole('button', { name }));
      });
    };
    await press('Continue');
    await act(async () => {
      await fireEvent.press(await screen.findByTestId('sign-in-with-apple'));
    });
    await press('Choose Another Google Mailbox');
    await settings('Privacy & Data');
    // Each pop-up shows its policy, and its menu checks the same one.
    const policy = (name: string) => screen.getByRole('button', { name });
    const device = 'On this device';
    const mailbox = 'Remote images for other@example.invalid';
    expect(policy(device)).toHaveAccessibilityValue({ text: 'Ask' });
    expect(policy(mailbox)).toHaveAccessibilityValue({
      text: 'Use Device Setting',
    });
    await press(device);
    expect(menuItems().filter(({ checked }) => checked)).toMatchObject([
      { title: 'Ask' },
    ]);
    await chooseMenuItem('Always Load');
    // Storage refuses the next choice: the pop-up keeps the saved one and says so.
    setRemoteContentSettings.mockRejectedValueOnce(
      Object.assign(new Error('Synthetic failure'), { code: 'locked' }),
    );
    await press(mailbox);
    await chooseMenuItem('Never');
    const refusal =
      'Couldn’t save this change. Remote images for other@example.invalid is still set to Use Device Setting. Try again.';
    expect(policy(mailbox)).toHaveAccessibilityValue({
      text: 'Use Device Setting',
    });
    expect(screen.getByText(refusal)).toBeVisible();
    expect(announce).toHaveBeenCalledWith(refusal);
    // The next choice clears the warning.
    await press(mailbox);
    await chooseMenuItem('Never');
    expect(policy(mailbox)).toHaveAccessibilityValue({ text: 'Never' });
    expect(screen.queryByText(refusal)).toBeNull();
    expect(saved.at(-1)).toBe(
      '{"policy":"always","overrides":{"synthetic-connection-other":"never"}}',
    );
    await press('Clear Remote Content');
    // Clearing stays disabled until the native clear resolves; its result then replaces it.
    expect(screen.getByRole('button', { name: 'Clearing…' })).toBeDisabled();
    await act(async () => {
      cleared();
      await clearing;
    });
    expect(
      screen.getByText('Remote content saved on this device was removed.'),
    ).toBeVisible();
    expect(
      screen.getByRole('button', { name: 'Clear Remote Content' }),
    ).toBeEnabled();
    // A refused clear may have removed part of the cache, so it says what may remain.
    clearRemoteContent.mockRejectedValueOnce(new Error('Synthetic failure'));
    await press('Clear Remote Content');
    await expect(
      screen.findByText(
        'Some remote content may still be saved on this device. Your mail isn’t affected. Try clearing it again.',
      ),
    ).resolves.toBeVisible();
  });

  it('keeps a mailbox removal open while it runs and names an offline failure', async () => {
    expect.hasAssertions();
    const synthetic = await createRegistrationScenario('registration-declined');
    const announce = jest.mocked(AccessibilityInfo.announceForAccessibility);
    announce.mockClear();
    await render(
      <RegistrationGate
        store={started(createRegistration(synthetic.vault))}
        preview={false}>
        {null}
      </RegistrationGate>,
    );
    const press = async (name: string) => {
      await act(async () => {
        await fireEvent.press(await screen.findByRole('button', { name }));
      });
    };
    const button = (name: string) => screen.getByRole('button', { name });
    await press('Continue');
    await act(async () => {
      await fireEvent.press(await screen.findByTestId('sign-in-with-apple'));
    });
    await press('Choose Another Google Mailbox');
    await settings('Email Accounts');
    const remove = 'Remove other@example.invalid';
    await press(remove);
    // Removal stays pending until the native removal answers, here that the Mac is offline.
    let answer: () => void = () => undefined;
    // oxlint-disable-next-line promise/avoid-new -- Hold the native removal while Removing… shows.
    const answered = new Promise<void>((resolve) => {
      answer = resolve;
    });
    const { removeMailbox } = synthetic.vault;
    jest
      .spyOn(synthetic.vault, 'removeMailbox')
      .mockImplementationOnce(async (id) => {
        await answered;
        return removeMailbox(id);
      });
    synthetic.backend.mailboxRemovalFailure = 'offline';
    await press(remove);
    expect([
      button('Removing…').props.accessibilityState?.disabled,
      button('Cancel').props.accessibilityState?.disabled,
    ]).toStrictEqual([true, true]);
    await act(async () => {
      answer();
      await answered;
    });
    const failure =
      'Couldn’t remove other@example.invalid because this Mac is offline. It is still connected here and on your other devices. Try again when you’re online.';
    await expect(screen.findByText(failure)).resolves.toBeVisible();
    expect(announce).toHaveBeenCalledWith(failure);
    expect(screen.queryByText(/deletes its Gmail access/u)).toBeNull();
    expect(button(remove)).toBeEnabled();
    expect(button('Cancel')).toBeEnabled();
    // A removal that applied before its reply was lost is not reported as still connected.
    synthetic.backend.mailboxRemovalFailure = undefined;
    synthetic.backend.loseReply = true;
    await press(remove);
    synthetic.backend.loseReply = false;
    expect(screen.queryByText('other@example.invalid')).toBeNull();
    expect(screen.queryByText(failure)).toBeNull();
  });

  it('keeps an unconfirmed mailbox removal open without claiming it is connected', async () => {
    expect.hasAssertions();
    const synthetic = await createRegistrationScenario('registration-declined');
    const readRegistration = synthetic.vault.registration;
    const registration = jest.spyOn(synthetic.vault, 'registration');
    const announce = jest.mocked(AccessibilityInfo.announceForAccessibility);
    announce.mockClear();
    await render(
      <RegistrationGate
        store={started(createRegistration(synthetic.vault))}
        preview={false}>
        {null}
      </RegistrationGate>,
    );
    const press = async (name: string) => {
      await act(async () => {
        await fireEvent.press(await screen.findByRole('button', { name }));
      });
    };
    const button = (name: string) => screen.getByRole('button', { name });
    await press('Continue');
    await act(async () => {
      await fireEvent.press(await screen.findByTestId('sign-in-with-apple'));
    });
    await press('Choose Another Google Mailbox');
    await settings('Email Accounts');
    const remove = 'Remove other@example.invalid';
    await press(remove);
    const { removeMailbox } = synthetic.vault;
    jest
      .spyOn(synthetic.vault, 'removeMailbox')
      .mockImplementationOnce(async (id) => {
        try {
          return await removeMailbox(id);
        } finally {
          registration.mockRejectedValue(
            Object.assign(new Error('Synthetic read failure'), {
              code: 'unavailable',
            }),
          );
        }
      });
    synthetic.backend.loseReply = true;
    await press(remove);
    const unconfirmed =
      'other@example.invalid may already be removed, but this device couldn’t check. Choose Remove again to finish.';
    await expect(screen.findByText(unconfirmed)).resolves.toBeVisible();
    expect(announce).toHaveBeenCalledWith(unconfirmed);
    expect([
      button(remove).props.accessibilityState?.disabled,
      button('Cancel').props.accessibilityState?.disabled,
    ]).toStrictEqual([false, false]);
    registration.mockImplementation(readRegistration);
    synthetic.backend.loseReply = false;
    await press(remove);
    expect(screen.queryByText('other@example.invalid')).toBeNull();
    expect(screen.queryByText(unconfirmed)).toBeNull();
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

  /* oxlint-disable vitest/max-expects -- One journey proves search, saved bodies, the reader's wheel routing and stale answers. */
  it('searches saved senders and subjects across mailboxes, shows saved bodies, and keeps only the current answer', async () => {
    expect.hasAssertions();
    const synthetic = await createRegistrationScenario('registration-success');
    const store = createRegistration(synthetic.vault);
    const gmail = {
      alex: createSyntheticGmail({ address: 'alex@example.invalid' }),
      other: createSyntheticGmail({ address: 'other@example.invalid' }),
    };
    // Recent mail, so prefetch saves single-part bodies and leaves the multipart one on demand.
    const now = Date.now();
    gmail.alex.deliver({
      from: 'Maya Chen <maya@example.invalid>',
      subject: 'Studio review',
      at: now - 120_000,
      content: { text: 'Notes', single: true },
    });
    const cafe = gmail.alex.deliver({
      from: 'Oliver Park <oliver@example.invalid>',
      subject: 'Café on Saturday',
      at: now - 180_000,
      content: { text: 'Coffee', html: '<p>Coffee</p>' },
    });
    gmail.other.deliver({
      from: 'Maya Chen <maya@example.invalid>',
      subject: 'Invoice',
      at: now - 60_000,
      content: { text: 'Invoice', single: true },
    });
    // Holds Alex's next saved-body lookup until released.
    let holding: Promise<void> | undefined = undefined;
    let release: () => void = () => undefined;
    const connections = syntheticConnections({
      [alex]: gmail.alex,
      [syntheticMailboxes['other@example.invalid']]: gmail.other,
    });
    // Holds Alex's recent-body prefetch download until released.
    let releasePrefetch: () => void = () => undefined;
    // oxlint-disable-next-line promise/avoid-new -- Explicit prefetch suspension, released by the journey.
    const prefetch = new Promise<void>((resolve) => {
      releasePrefetch = resolve;
    });
    const mailboxes = createMailboxes(
      {
        ...connections,
        gmailRequest: async (path, query, mailbox) => {
          // oxlint-disable-next-line vitest/no-conditional-in-test -- Only Alex's body download waits.
          if (mailbox.connection === alex && downloadsBody(query)) {
            await prefetch;
          }
          return connections.gmailRequest(path, query, mailbox);
        },
        listMessageBodies: async (mailbox, ids) => {
          const held = holding;
          // oxlint-disable-next-line vitest/no-conditional-in-test -- Only a held lookup waits.
          if (held !== undefined && mailbox.connection === alex) {
            holding = undefined;
            await held;
          }
          return connections.listMessageBodies(mailbox, ids);
        },
      },
      store,
    );
    const opened: Selection[] = [];
    function Searching({ list }: { readonly list: MailboxList }) {
      const [selected, setSelected] = useState<Selection>();
      return (
        <InboxProvider mailboxes={list}>
          <Shell
            onSelect={(selection) => {
              opened.push(selection);
              setSelected(selection);
            }}
            selected={selected}
          />
          <MessageDetail
            id={selected?.id}
            mailbox={selected?.mailbox}
          />
          <Pressable
            accessibilityRole="button"
            onPress={() => {
              setSelected(undefined);
            }}>
            <Text>Close reader</Text>
          </Pressable>
        </InboxProvider>
      );
    }
    await render(
      <MacWindows store={store}>
        <RegistrationGate
          store={started(store)}
          preview={false}>
          <Searching list={mailboxes} />
        </RegistrationGate>
      </MacWindows>,
    );
    const press = async (name: string) => {
      await act(async () => {
        await fireEvent.press(await screen.findByRole('button', { name }));
      });
    };
    const search = async (query: string) => {
      await act(async () => {
        await fireEvent.changeText(
          await screen.findByLabelText('Search senders and subjects'),
          query,
        );
      });
    };
    // Saved rows only: the mail servers' answers, listed once typing pauses, name no saved state.
    const rows = () =>
      screen
        .queryAllByRole('button', {
          name: /^Unread.*\. (?:Saved on this device|Downloads from the mail server when opened)$/u,
        })
        .map((row) => row.props.accessibilityLabel);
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
    await openAccount();
    await settings('Email Accounts');
    await press('Add Another Gmail Mailbox');
    await closeSettings();
    // A result searched while prefetch is still downloading its body becomes saved once the body
    // is, without a new query or selection.
    await search('studio');
    await waitFor(() => {
      expect(rows()).toStrictEqual([
        'Unread. Maya Chen. Studio review. In alex@example.invalid. Downloads from the mail server when opened',
      ]);
    });
    await act(async () => {
      releasePrefetch();
      await prefetch;
    });
    await waitFor(() => {
      expect(rows()).toStrictEqual([
        'Unread. Maya Chen. Studio review. In alex@example.invalid. Saved on this device',
      ]);
    });
    await waitFor(() => {
      expect(gmail.alex.bodyCommits).toHaveLength(2);
    });
    await waitFor(() => {
      expect(gmail.other.bodyCommits).toHaveLength(1);
    });
    // Only the mail server search asks Gmail, once typing pauses.
    const others = () =>
      [...gmail.alex.requests, ...gmail.other.requests].filter(
        ({ query }) => !query.has('q'),
      ).length;
    const requests = others();

    // Every word matches a sender name, address or subject, ignoring case and accents, across
    // both mailboxes newest first; each result says whether its body is on this device.
    await search('maya');
    await waitFor(() => {
      expect(rows()).toStrictEqual([
        'Unread. Maya Chen. Invoice. In other@example.invalid. Saved on this device',
        'Unread. Maya Chen. Studio review. In alex@example.invalid. Saved on this device',
      ]);
    });
    await search('CAFE oliver');
    await waitFor(() => {
      expect(rows()).toStrictEqual([
        'Unread. Oliver Park. Café on Saturday. Attachment. In alex@example.invalid. Downloads from the mail server when opened',
      ]);
    });
    await search('nothing like this');
    await expect(screen.findByText('No Results')).resolves.toBeVisible();
    expect(
      screen.getByText(
        'No saved mail in All Inboxes matches “nothing like this”. Check the spelling or search for fewer words.',
      ),
    ).toBeVisible();
    expect(screen.getByText('No results · All Mailboxes')).toBeVisible();
    // VoiceOver hears the outcome once for each query the mail servers answered, not while one is typed.
    await search('nothing like this either');
    expect(screen.queryByText('No Results')).toBeNull();
    await expect(screen.findByText('No Results')).resolves.toBeVisible();
    expect(
      jest
        .mocked(AccessibilityInfo.announceForAccessibilityWithOptions)
        .mock.calls.filter(([words]) => words === 'No Results'),
    ).toStrictEqual([
      ['No Results', { queue: true }],
      ['No Results', { queue: true }],
    ]);
    // Searching saved mail asks Gmail nothing else.
    expect(others()).toBe(requests);

    // A slower answer for an earlier query never replaces the current one.
    // oxlint-disable-next-line promise/avoid-new -- Hold one lookup, released by the journey.
    holding = new Promise((resolve) => {
      release = resolve;
    });
    const stale = holding;
    await search('studio');
    await search('invoice');
    await waitFor(() => {
      expect(rows()).toStrictEqual([
        'Unread. Maya Chen. Invoice. In other@example.invalid. Saved on this device',
      ]);
    });
    await act(async () => {
      release();
      await stale;
    });
    expect(rows()).toStrictEqual([
      'Unread. Maya Chen. Invoice. In other@example.invalid. Saved on this device',
    ]);

    // One mailbox's view searches only its own mail.
    await search('maya');
    await press('Inbox. In alex@example.invalid');
    await waitFor(() => {
      expect(rows()).toStrictEqual([
        'Unread. Maya Chen. Studio review. In alex@example.invalid. Saved on this device',
      ]);
    });
    await press('All Inboxes');

    // A result opens through the reader; once its body is saved, the result says so.
    await search('cafe');
    await press(
      'Unread. Oliver Park. Café on Saturday. Attachment. In alex@example.invalid. Downloads from the mail server when opened',
    );
    expect(opened).toStrictEqual([{ mailbox: alex, id: cafe }]);
    await screen.findByRole('header', { name: 'Café on Saturday' });
    const body = await screen.findByTestId('message-webview');
    await act(async () => {
      await fireEvent(body, 'contentSizeChange', {
        nativeEvent: { contentSize: { width: 320, height: 120 } },
      });
    });
    await waitFor(() => {
      expect(
        screen.getByRole('header', { name: 'Café on Saturday' }),
      ).toBeVisible();
      expect(body.props.source.html).toContain('Coffee');
      expect(screen.getByLabelText('Message')).toBeVisible();
    });
    expect(body.props).toMatchObject({ scrollEnabled: false });
    // Wider content, such as unwrappable text, scrolls sideways inside the view. Without bounce,
    // the native view passes vertical wheel scrolling of a normal-height document to the reader;
    // a document above the height cap keeps every wheel direction inside the view.
    await act(async () => {
      await fireEvent(body, 'contentSizeChange', {
        nativeEvent: { contentSize: { width: 686, height: 120 } },
      });
    });
    // A wide document may be measured before the container's first layout.
    expect(body.props).toMatchObject({ scrollEnabled: false });
    await act(async () => {
      await fireEvent(body, 'layout', {
        nativeEvent: { layout: { width: 320 } },
      });
    });
    expect(body.props).toMatchObject({ scrollEnabled: true, bounces: false });
    await act(async () => {
      await fireEvent(body, 'contentSizeChange', {
        nativeEvent: { contentSize: { width: 320, height: 120 } },
      });
    });
    expect(body.props).toMatchObject({ scrollEnabled: false, bounces: false });
    // Later measurements recompute overflow against the known layout.
    await act(async () => {
      await fireEvent(body, 'contentSizeChange', {
        nativeEvent: { contentSize: { width: 686, height: 120 } },
      });
    });
    expect(body.props).toMatchObject({ scrollEnabled: true, bounces: false });
    await act(async () => {
      await fireEvent(body, 'contentSizeChange', {
        nativeEvent: { contentSize: { width: 320, height: 25_000 } },
      });
    });
    expect(body.props).toMatchObject({ scrollEnabled: true, bounces: true });
    // Opening it read it.
    await press('Close reader');
    await expect(
      screen.findByRole('button', {
        name: 'Oliver Park. Café on Saturday. Attachment. In alex@example.invalid. Saved on this device',
      }),
    ).resolves.toBeVisible();
    expect(rows()).toStrictEqual([]);

    // A removed mailbox's mail leaves the results.
    await openAccount();
    await settings('Email Accounts');
    await press('Remove other@example.invalid');
    await press('Remove other@example.invalid');
    await closeSettings();
    await search('maya');
    await waitFor(() => {
      expect(rows()).toStrictEqual([
        'Unread. Maya Chen. Studio review. Saved on this device',
      ]);
    });
  });
  /* oxlint-enable vitest/max-expects */

  /* oxlint-disable vitest/max-expects -- One journey proves asking, reading, failures and stale answers. */
  it('searches Gmail online once typing pauses, opens a result, keeps saved results through an outage, and drops a stale answer', async () => {
    expect.hasAssertions();
    const synthetic = await createRegistrationScenario('registration-success');
    const store = createRegistration(synthetic.vault);
    const gmail = {
      alex: createSyntheticGmail({ address: 'alex@example.invalid' }),
      other: createSyntheticGmail({ address: 'other@example.invalid' }),
    };
    gmail.alex.deliver({
      from: 'Maya Chen <maya@example.invalid>',
      subject: 'Studio review',
      at: Date.UTC(2026, 8, 3),
    });
    // Only Gmail still has this one: it left the Inbox.
    const archived = gmail.alex.deliver({
      from: 'Maya Chen <maya@example.invalid>',
      subject: 'Studio archive',
      at: Date.UTC(2026, 8, 1),
      content: { text: 'Archived studio notes' },
    });
    gmail.alex.archive(archived);
    gmail.other.deliver({
      from: 'Oliver Park <oliver@example.invalid>',
      subject: 'Plans',
      at: Date.UTC(2026, 8, 2),
      content: { text: 'Meet Maya at the studio', single: true },
    });
    const connections = syntheticConnections({
      [alex]: gmail.alex,
      [syntheticMailboxes['other@example.invalid']]: gmail.other,
    });
    // Holds Alex's next online search until released.
    let holding: Promise<void> | undefined = undefined;
    const mailboxes = createMailboxes(
      {
        ...connections,
        gmailRequest: async (path, query, mailbox) => {
          const held = holding;
          // oxlint-disable-next-line vitest/no-conditional-in-test -- Only a held search waits.
          if (held !== undefined && asksAlex(mailbox.connection, query)) {
            holding = undefined;
            await held;
          }
          return connections.gmailRequest(path, query, mailbox);
        },
      },
      store,
    );
    function Searching() {
      const [selected, setSelected] = useState<Selection>();
      return (
        <InboxProvider mailboxes={mailboxes}>
          <Shell
            onSelect={setSelected}
            selected={selected}
          />
          <MessageDetail
            id={selected?.id}
            mailbox={selected?.mailbox}
          />
        </InboxProvider>
      );
    }
    await render(
      <MacWindows store={store}>
        <RegistrationGate
          store={started(store)}
          preview={false}>
          <Searching />
        </RegistrationGate>
      </MacWindows>,
    );
    const press = async (name: string) => {
      await act(async () => {
        await fireEvent.press(await screen.findByRole('button', { name }));
      });
    };
    const search = async (query: string) => {
      await act(async () => {
        await fireEvent.changeText(
          await screen.findByLabelText('Search senders and subjects'),
          query,
        );
      });
    };
    const rows = () =>
      screen
        .queryAllByRole('button', { name: /^Unread/u })
        .map((row) => row.props.accessibilityLabel);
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
    await openAccount();
    await settings('Email Accounts');
    await press('Add Another Gmail Mailbox');
    await closeSettings();

    // Saved results come first; Gmail is searched once typing pauses, across both mailboxes.
    await search('studio');
    await expect(
      screen.findByRole('header', { name: 'From mail servers' }),
    ).resolves.toBeVisible();
    await waitFor(() => {
      expect(rows().slice(1)).toStrictEqual([
        'Unread. Maya Chen. Studio review. Attachment. In alex@example.invalid',
        'Unread. Oliver Park. Plans. In other@example.invalid',
        'Unread. Maya Chen. Studio archive. Attachment. In alex@example.invalid',
      ]);
    });
    expect(rows()[0]).toMatch(/^Unread\. Maya Chen\. Studio review\./u);

    // Changing to one mailbox and back asks the mail servers again even with the same query.
    await press('Inbox. In alex@example.invalid');
    await waitFor(() => {
      expect(rows()).toHaveLength(3);
    });
    expect(
      rows().filter((row) => row.includes('other@example.invalid')),
    ).toHaveLength(0);
    await press('All Inboxes');
    await waitFor(() => {
      expect(rows()).toHaveLength(4);
    });

    // A result outside the Inbox opens through the reader without being saved.
    await press(
      'Unread. Maya Chen. Studio archive. Attachment. In alex@example.invalid',
    );
    await expect(
      screen.findByRole('header', { name: 'Studio archive' }),
    ).resolves.toBeVisible();
    // Its More menu offers only Print…, Export as PDF… and Message Zoom…, dimmed for plain text.
    await press('More');
    expect(menuItems()).toMatchObject([
      { title: 'Print…', disabled: false },
      { title: 'Export as PDF…', disabled: false },
      { title: 'Message Zoom…', disabled: true },
    ]);
    await dismissMenu();
    await waitFor(() => {
      expect(
        gmail.alex.requests
          .filter(({ path }) => path === `messages/${archived}`)
          .map(({ query }) => query.get('format')),
      ).toContain('full');
    });
    expect([...gmail.alex.cachedBodies().keys()]).not.toContain(archived);
    await press('Download notes.txt');
    await expect(
      screen.findByRole('button', { name: 'Open notes.txt' }),
    ).resolves.toBeVisible();
    await press('Open notes.txt');
    await press('Share notes.txt');
    expect(gmail.alex.presentations).toStrictEqual([
      { name: 'notes.txt', action: 'open' },
      { name: 'notes.txt', action: 'share' },
    ]);
    expect(gmail.other.savedFiles.size).toBe(0);

    // A new query drops the earlier answer and asks Gmail again. One mailbox's outage leaves the
    // other's results and every saved result.
    gmail.other.fail({ code: 'unavailable' });
    await search('maya');
    await expect(
      screen.findByText(
        'other@example.invalid: The mail server could not be reached. Mail saved on this device is still shown.',
      ),
    ).resolves.toBeVisible();
    await waitFor(() => {
      expect(rows()).toHaveLength(3);
    });
    // The header reports the unreachable server instead of a result count.
    expect(screen.getByText(/ · Offline$/u)).toBeVisible();
    // Asking again searches every mailbox afresh.
    await press('Try Again');
    await waitFor(() => {
      expect(rows()).toHaveLength(4);
    });
    expect(screen.queryByText(/Gmail could not be reached/u)).toBeNull();
    expect(screen.queryByText(/ · Offline$/u)).toBeNull();

    // A reply for a query that changed meanwhile is never shown.
    let release: () => void = () => undefined;
    // oxlint-disable-next-line promise/avoid-new -- Hold one search, released by the journey.
    holding = new Promise((resolve) => {
      release = resolve;
    });
    const stale = holding;
    await search('archive');
    await expect(
      screen.findByLabelText('Searching mail servers'),
    ).resolves.toBeVisible();
    // Skeleton rows hold the answer's place while the subtitle names what is searched.
    expect(screen.getByText('Searching All Mailboxes…')).toBeVisible();
    // Once typing pauses, Alex's search for the query is held while the next query is typed.
    await waitFor(() => {
      expect(holding).toBeUndefined();
    });
    await search('plans');
    await act(async () => {
      release();
      await stale;
    });
    // Only the current query's saved result and mail server result are listed.
    await waitFor(() => {
      expect(rows()).toStrictEqual([
        'Unread. Oliver Park. Plans. In other@example.invalid. Downloads from the mail server when opened',
        'Unread. Oliver Park. Plans. In other@example.invalid',
      ]);
    });
    await press(
      'Unread. Oliver Park. Plans. In other@example.invalid. Downloads from the mail server when opened',
    );
    await waitFor(() => {
      expect(gmail.alex.savedFiles.size).toBe(0);
    });
  });
  /* oxlint-enable vitest/max-expects */

  it('links Google from account settings and keeps both sign-in methods after remount', async () => {
    expect.hasAssertions();
    const synthetic = await createRegistrationScenario('registration-link');
    // Apple suggests no Google account; the person chooses Alex's.
    synthetic.choose('alex@example.invalid');
    const first = await render(
      <RegistrationGate
        store={started(createRegistration(synthetic.vault))}
        preview={false}>
        {null}
      </RegistrationGate>,
    );
    await continueToSignIn();
    await act(async () => {
      await fireEvent.press(await screen.findByTestId('sign-in-with-apple'));
    });
    await act(async () => {
      await fireEvent.press(
        await screen.findByRole('button', { name: 'Gmail' }),
      );
    });
    await expect(
      screen.findByText('alex@example.invalid is connected on this device.'),
    ).resolves.toBeVisible();
    // The Gmail grant is a Mailbox Connection, not a Linked Sign-In.
    expect(
      screen.getByText(/Only Apple opens this Unwired account/u),
    ).toBeVisible();
    await act(async () => {
      await fireEvent.press(
        screen.getByRole('button', { name: 'Link Google Sign-In' }),
      );
    });
    const linked = 'Sign in with Apple or Google to open this Unwired account.';
    await expect(screen.findByText(linked)).resolves.toBeVisible();
    await first.unmount();
    await render(
      <RegistrationGate
        store={started(createRegistration(synthetic.vault))}
        preview={false}>
        {null}
      </RegistrationGate>,
    );
    await expect(screen.findByText(linked)).resolves.toBeVisible();
    expect(
      screen.queryByRole('button', { name: /^Link .* sign-in$/u }),
    ).toBeNull();
  });

  it('explains that an Apple identity owned by another Product Account is not linked', async () => {
    expect.hasAssertions();
    const synthetic = await createRegistrationScenario('registration-success');
    const store = createRegistration(synthetic.vault);
    await render(
      <RegistrationGate
        store={started(store)}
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
    expect(
      screen.getByText(/First verify Google, then sign in with Apple\./u),
    ).toBeVisible();
    await act(async () => {
      await fireEvent.press(
        await screen.findByRole('button', { name: 'Link Apple Sign-In' }),
      );
    });
    await expect(
      screen.findByRole('alert', {
        name: /That Apple sign-in already belongs to another Unwired account/u,
      }),
    ).resolves.toBeVisible();
  });

  it('recovers an unverifiable Apple account through a Google link made on another device without new Gmail consent', async () => {
    expect.hasAssertions();
    const synthetic = await createRegistrationScenario('registration-link');
    synthetic.choose('alex@example.invalid');
    const setup = createRegistration(synthetic.vault);
    await setup.register('apple');
    await setup.confirmRecoveryKey(lastFour(recoveryKeyOf(synthetic)));
    await setup.addMailbox();
    // Another Trusted Device of the account links Google; this device's saved receipt predates it.
    const other = synthetic.otherDevice();
    const elsewhere = createRegistration(other.vault);
    await elsewhere.register('apple');
    await elsewhere.recoverWithRecoveryKey(recoveryKeyOf(synthetic));
    await elsewhere.link('google');
    // Apple can no longer verify this device's sign-in.
    synthetic.apple.state = 'revoked';
    const store = createRegistration({
      ...synthetic.vault,
      signInMailbox: () =>
        Promise.reject(new Error('Gmail consent must not restart')),
    });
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
      await fireEvent.press(
        await screen.findByRole('button', {
          name: 'Sign In with Google Instead',
        }),
      );
    });
    await openAccount();
    await expect(
      screen.findByText('alex@example.invalid is connected on this device.'),
    ).resolves.toBeVisible();
    expect(screen.queryByRole('alert')).toBeNull();
    expect(store.getSnapshot().snapshot).toMatchObject({
      productAccountId: 'account-synthetic-apple-subject',
      signInProvider: 'google',
    });
  });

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
  /* oxlint-disable vitest/max-expects -- One journey proves setup confirmation and the Inbox it opens. */
  it('presents the Recovery Key until its final group is confirmed, then shows the encrypted mailbox list', async () => {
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
      screen.findByText('Encrypted mailbox list: alex@example.invalid.'),
    ).resolves.toBeVisible();
    const entry = screen.getByLabelText('Last four characters');
    await act(async () => {
      await fireEvent.changeText(entry, '0000');
    });
    await act(async () => {
      await fireEvent.press(
        screen.getByRole('button', { name: 'Confirm Recovery Key' }),
      );
    });
    expect(screen.getByRole('alert')).toHaveTextContent(
      /does not match the end of your Recovery Key/u,
    );
    expect(screen.getByText(recoveryKeyOf(synthetic))).toBeVisible();
    await act(async () => {
      await fireEvent.changeText(
        entry,
        // Separators and case are ignored, as in native confirmation.
        [...lastFour(recoveryKeyOf(synthetic)).toLowerCase()].join(' '),
      );
    });
    // A failure the store doesn't name keeps the key shown and names the button to choose again.
    jest
      .spyOn(synthetic.vault, 'confirmRecoveryKey')
      .mockRejectedValueOnce(
        Object.assign(new Error('Synthetic'), { code: 'unavailable' }),
      );
    const announce = jest.mocked(AccessibilityInfo.announceForAccessibility);
    announce.mockClear();
    await act(async () => {
      await fireEvent.press(
        screen.getByRole('button', { name: 'Confirm Recovery Key' }),
      );
    });
    const failure =
      'Confirming your Recovery Key didn’t finish. Choose Confirm Recovery Key to try again.';
    expect(screen.getByRole('alert')).toHaveTextContent(failure);
    expect(announce).toHaveBeenCalledWith(failure);
    expect(screen.getByText(recoveryKeyOf(synthetic))).toBeVisible();
    await act(async () => {
      await fireEvent.press(
        screen.getByRole('button', { name: 'Confirm Recovery Key' }),
      );
    });
    // Confirmed setup opens the synchronized Gmail Inbox; Settings stays reachable.
    await expect(
      screen.findByRole('button', {
        name: 'Unread. Maya Chen. Synthetic message 0. Attachment',
      }),
    ).resolves.toBeVisible();
    // The heading's subtitle names the connected mailbox beside its unread count and
    // when it was last brought up to date.
    expect(
      screen.getByText(
        /^alex@example\.invalid · \d+ unread · Updated just now$/u,
      ),
    ).toBeVisible();
    await openAccount();
    await expect(
      screen.findByRole('header', { name: 'Sync is on' }),
    ).resolves.toBeVisible();
    expect(screen.queryByText(recoveryKeyOf(synthetic))).toBeNull();
    await closeSettings();
    await expect(
      screen.findByRole('button', { name: 'Settings' }),
    ).resolves.toBeVisible();
  });

  /* oxlint-enable vitest/max-expects */
  /* oxlint-disable vitest/max-expects -- One journey proves both devices' sides of an approval. */
  it('unlocks a new device only after a trusted device approves the code it shows', async () => {
    expect.hasAssertions();
    const synthetic = await createRegistrationScenario('registration-success');
    const trusted = createRegistration(synthetic.vault);
    // Another installation of the same account, with its own Keychain.
    const other = synthetic.otherDevice();
    const added = createRegistration(other.vault);
    const enrollmentCode = () => enrollmentCodeOf(added);
    const show = (store: typeof trusted) =>
      render(
        <RegistrationGate
          store={started(store)}
          preview={false}>
          {null}
        </RegistrationGate>,
      );
    const press = async (name: string) => {
      await act(async () => {
        await fireEvent.press(await screen.findByRole('button', { name }));
      });
    };
    // The first device creates the account keys and synchronizes its mailbox.
    let view = await show(trusted);
    await press('Continue');
    await press('Sign in with Google');
    await press('Gmail');
    await expect(
      screen.findByText('Encrypted mailbox list: alex@example.invalid.'),
    ).resolves.toBeVisible();
    await view.unmount();

    // Signing in on another device makes it a Pending Device: no private data, mailbox or links.
    view = await show(added);
    await press('Continue');
    await press('Sign in with Google');
    await expect(
      screen.findByRole('header', { name: 'Add this device' }),
    ).resolves.toBeVisible();
    expect(
      screen.getByRole('header', { name: 'Approve this device' }),
    ).toBeVisible();
    expect(screen.getByTestId('enrollment-code')).toHaveTextContent(
      enrollmentCode().replaceAll('-', ' '),
    );
    expect(screen.getByTestId('enrollment-code')).toHaveProp(
      'accessibilityLabel',
      enrollmentCode(),
    );
    for (const name of [
      'Check for Approval',
      'Unlock with Recovery Key',
      english('accountRemoval.signOut'),
      english('accountRemoval.delete'),
    ]) {
      expect(screen.getByRole('button', { name })).toBeVisible();
    }
    expect(screen.queryByText(/Encrypted mailbox list/u)).toBeNull();
    expect(screen.queryByLabelText('Last four characters')).toBeNull();
    for (const name of ['Link Apple Sign-In', 'Check for a New Device']) {
      expect(screen.queryByRole('button', { name })).toBeNull();
    }
    await view.unmount();

    // The trusted device approves only with that code; a mistyped one changes nothing.
    view = await show(trusted);
    await press('Check for a New Device');
    await expect(
      screen.findByRole('header', { name: 'Approve a new device' }),
    ).resolves.toBeVisible();
    expect(screen.getByText(/Your iPad asked to unlock/u)).toBeVisible();
    const entry = screen.getByLabelText('Code from the new device');
    await act(async () => {
      await fireEvent.changeText(entry, 'H4KP-9QWE-3TRM-7XB3');
    });
    await press('Approve Device');
    expect(screen.getByRole('alert')).toHaveTextContent(/code is not valid/u);
    await act(async () => {
      await fireEvent.changeText(
        entry,
        enrollmentCode().toLowerCase().replaceAll('-', ' '),
      );
    });
    // A Decline or approval that fails for a cause the store doesn't name keeps the request and
    // names the button to choose again.
    const failing = new Set([
      'productSyncEnrollment:decline',
      'productSyncEnrollment:approve',
    ]);
    const { call } = synthetic.vault;
    const backend = jest
      .spyOn(synthetic.vault, 'call')
      .mockImplementation((request) =>
        // oxlint-disable-next-line vitest/no-conditional-in-test -- Only the two named mutations fail, once each.
        failing.delete(request.path)
          ? Promise.reject(
              Object.assign(new Error('Synthetic'), { code: 'unavailable' }),
            )
          : call(request),
      );
    const announce = jest.mocked(AccessibilityInfo.announceForAccessibility);
    for (const [button, failure] of [
      [
        'Decline',
        'Declining the new device didn’t finish. Choose Decline to try again.',
      ],
      [
        'Approve Device',
        'Approving the new device didn’t finish. Choose Approve Device to try again.',
      ],
    ] as const) {
      announce.mockClear();
      await press(button);
      expect(screen.getByRole('alert')).toHaveTextContent(failure);
      expect(announce).toHaveBeenCalledWith(failure);
      expect(
        screen.getByRole('header', { name: 'Approve a new device' }),
      ).toBeVisible();
    }
    expect(failing.size).toBe(0);
    backend.mockRestore();
    await press('Approve Device');
    expect(
      screen.queryByRole('header', { name: 'Approve a new device' }),
    ).toBeNull();
    expect(screen.queryByRole('alert')).toBeNull();
    await view.unmount();

    // The approved device reads the synchronized mailbox list; Gmail still needs its own grant.
    await show(added);
    await press('Check for Approval');
    await expect(
      screen.findByRole('header', { name: 'Sync is on' }),
    ).resolves.toBeVisible();
    expect(
      screen.getByText('Encrypted mailbox list: alex@example.invalid.'),
    ).toBeVisible();
    expect(screen.queryByTestId('enrollment-code')).toBeNull();
    expect(
      screen.getByRole('header', { name: 'Connect your mail' }),
    ).toBeVisible();
    expect(screen.getByRole('button', { name: 'Gmail' })).toBeVisible();
  });

  it('unlocks a new device with the Recovery Key after a wrong key changes nothing, and offers no reset', async () => {
    expect.hasAssertions();
    const synthetic = await createRegistrationScenario('registration-success');
    const lost = createRegistration(synthetic.vault);
    // Another installation of the same account, with its own Keychain.
    const other = synthetic.otherDevice();
    const added = createRegistration(other.vault);
    const show = (store: typeof lost) =>
      render(
        <RegistrationGate
          store={started(store)}
          preview={false}>
          {null}
        </RegistrationGate>,
      );
    const press = async (name: string) => {
      await act(async () => {
        await fireEvent.press(await screen.findByRole('button', { name }));
      });
    };
    // The device that created the account keys and saved a mailbox is later lost.
    let view = await show(lost);
    await press('Continue');
    await press('Sign in with Google');
    await press('Gmail');
    await expect(
      screen.findByText('Encrypted mailbox list: alex@example.invalid.'),
    ).resolves.toBeVisible();
    await view.unmount();

    // A new device offers the Recovery Key beside approval, and explains that losing both
    // leaves the encrypted data locked; nothing offers to reset it.
    view = await show(added);
    await press('Continue');
    await press('Sign in with Google');
    await expect(
      screen.findByRole('header', { name: 'Use your Recovery Key' }),
    ).resolves.toBeVisible();
    expect(screen.getByTestId('enrollment-code')).toBeVisible();
    expect(
      screen.getByText(/encrypted product data cannot be recovered/u),
    ).toBeVisible();
    expect(screen.queryByRole('button', { name: /reset/iu })).toBeNull();
    const entry = screen.getByLabelText('Recovery Key');
    await act(async () => {
      // The code this device shows is not the Recovery Key.
      await fireEvent.changeText(entry, enrollmentCodeOf(added));
    });
    await press('Unlock with Recovery Key');
    expect(screen.getByRole('alert')).toHaveTextContent(
      /does not unlock this Unwired account/u,
    );
    expect(
      screen.getByRole('header', { name: 'Approve this device' }),
    ).toBeVisible();
    await act(async () => {
      await fireEvent.changeText(
        entry,
        recoveryKeyOf(synthetic).toLowerCase().replaceAll('-', ' '),
      );
    });
    await press('Unlock with Recovery Key');

    // The device reads the synchronized mailbox list; Gmail still needs its own grant.
    await expect(
      screen.findByRole('header', { name: 'Sync is on' }),
    ).resolves.toBeVisible();
    expect(
      screen.getByText('Encrypted mailbox list: alex@example.invalid.'),
    ).toBeVisible();
    expect(screen.queryByTestId('enrollment-code')).toBeNull();
    expect(screen.queryByLabelText('Recovery Key')).toBeNull();
    expect(screen.queryByRole('alert')).toBeNull();
    expect(screen.getByRole('button', { name: 'Gmail' })).toBeVisible();
    await view.unmount();
    await show(added);
    await expect(
      screen.findByRole('header', { name: 'Sync is on' }),
    ).resolves.toBeVisible();
  });

  /* oxlint-enable vitest/max-expects */

  it('replaces a request that is no longer available and clears the code typed for it', async () => {
    expect.hasAssertions();
    const { synthetic, setup } = await signedIn();
    await setup.addMailbox();
    const store = createRegistration(synthetic.vault);
    // A minute later, another device of the account signs in and waits for approval.
    const requestFrom = async () => {
      synthetic.sync.clock += 60_000;
      const other = synthetic.otherDevice();
      const requesting = createRegistration(other.vault);
      await requesting.register('google');
      return requesting;
    };
    await store.restoreOnce();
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
    const press = async (name: string) => {
      await act(async () => {
        await fireEvent.press(
          await settingsWindow().findByRole('button', { name }),
        );
      });
    };
    const requesting = await requestFrom();
    await press('Check for a New Device');
    await act(async () => {
      await fireEvent.changeText(
        settingsWindow().getByLabelText('Code from the new device'),
        enrollmentCodeOf(requesting),
      );
    });
    // Meanwhile that device was unlocked with the Recovery Key, which handled its request.
    await requesting.recoverWithRecoveryKey(recoveryKeyOf(synthetic));
    await press('Approve Device');
    expect(settingsWindow().getByRole('alert')).toHaveTextContent(
      /no longer available/u,
    );
    await requestFrom();
    await press('Check for a New Device');
    expect(
      settingsWindow().getByLabelText('Code from the new device'),
    ).toHaveProp('value', '');
  });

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

  // Mocked journey: the deterministic Mock Mail Session stands in for native preparation and
  // activation; native and Convex evidence of the protocol is separate.
  /* oxlint-disable vitest/max-expects -- One journey proves the explanation, cancellation, renewal and removal. */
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

  it('removes another trusted device only after its replacement Recovery Key is confirmed', async () => {
    expect.hasAssertions();
    const synthetic = await createRegistrationScenario(
      'registration-revocation',
    );
    const store = createRegistration(synthetic.vault);
    const announce = jest.mocked(AccessibilityInfo.announceForAccessibility);
    announce.mockClear();
    await render(
      <RegistrationGate
        store={started(store)}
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
    expect(screen.queryByRole('button', { name: 'Remove iPad' })).toBeNull();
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
    await expect(
      screen.findByRole('header', { name: english('revocation.title') }),
    ).resolves.toBeVisible();
    const added = english('revocation.added', {
      date: new Intl.DateTimeFormat('en', { dateStyle: 'medium' }).format(
        syntheticTrustedDevice.registeredAt,
      ),
    });
    expect(screen.getByText(added)).toBeVisible();
    const { name } = syntheticTrustedDevice;
    const remove = english('revocation.remove', { name });
    // The list removes nothing; the device's detail does.
    expect(screen.queryByRole('button', { name: remove })).toBeNull();
    await openDevice(name);
    expect(
      screen.queryByRole('header', { name: english('revocation.title') }),
    ).toBeNull();
    const entry = english('revocation.label');
    const proposal = english('revocation.proposal', { name });
    const prepare = async () => {
      // The first press only explains what removal does and cannot do.
      await act(async () => {
        await fireEvent.press(screen.getByRole('button', { name: remove }));
      });
      expect(sheetShown()).toMatchObject({
        title: english('revocation.confirmTitle', { name }),
        detail: expect.stringMatching(
          /only then is iPad removed.*cannot be erased remotely/u,
        ),
        // Cancel is the default button that Return and Escape answer.
        buttons: [english('revocation.cancel'), remove],
        cancel: 0,
        destructive: 1,
      });
      await act(async () => {
        chooseSheetButton(remove);
      });
    };
    const confirm = async (text: string) => {
      await act(async () => {
        await fireEvent.changeText(screen.getByLabelText(entry), text);
      });
      await act(async () => {
        await fireEvent.press(screen.getByRole('button', { name: remove }));
      });
    };
    const replacementKey = () => replacementKeyOf(store);
    // Each failed step names itself and the button to choose again, and keeps the list or proposal.
    const failed = (text: string) => {
      expect(screen.getByRole('alert')).toHaveTextContent(text);
      expect(announce).toHaveBeenLastCalledWith(text);
    };
    synthetic.sync.offline = true;
    await prepare();
    failed(english('revocation.prepare-failed'));
    const back = async () => {
      await act(async () => {
        await fireEvent.press(
          screen.getByRole('button', { name: english('settings.back') }),
        );
      });
    };
    // The warning returns with the detail it answers.
    await back();
    await openDevice(name);
    failed(english('revocation.prepare-failed'));
    synthetic.sync.offline = false;
    await prepare();
    // Prepared, not removed: the replacement key waits for confirmation in the detail.
    expect(screen.getByRole('header', { name: proposal })).toBeVisible();
    expect(screen.getByTestId('revocation-recovery-key')).toHaveTextContent(
      replacementKey(),
    );
    // Back keeps the list, whose row reopens the proposal.
    await back();
    expect(screen.queryByTestId('revocation-recovery-key')).toBeNull();
    await openDevice(name);
    expect(screen.getByTestId('revocation-recovery-key')).toHaveTextContent(
      replacementKey(),
    );
    const cancel = async () => {
      await act(async () => {
        await fireEvent.press(
          screen.getByRole('button', { name: english('revocation.cancel') }),
        );
      });
    };
    jest
      .spyOn(synthetic.vault, 'discardRevocation')
      .mockRejectedValueOnce(
        Object.assign(new Error('Synthetic'), { code: 'unavailable' }),
      );
    await cancel();
    failed(english('revocation.cancel-failed'));
    expect(screen.getByRole('header', { name: proposal })).toBeVisible();
    await cancel();
    // Cancellation changes nothing: the detail stays open and no key is offered.
    expect(screen.queryByTestId('revocation-recovery-key')).toBeNull();
    expect(screen.getByRole('header', { name })).toBeVisible();
    expect(
      screen.queryByText(english('revocation.confirm', { name })),
    ).toBeNull();
    // Back returns to the list, whose row opens the detail again.
    await back();
    expect(screen.getByText(added)).toBeVisible();
    await openDevice(name);
    await prepare();
    const replacement = replacementKey();
    // Convex refuses the activation, so the proposal stays.
    synthetic.sync.activationReply = {
      status: 400,
      body: JSON.stringify({ code: 'KEY_ROTATION_INVALID' }),
    };
    await confirm(lastFour(replacement));
    failed(english('revocation.failed', { name }));
    expect(screen.getByTestId('revocation-recovery-key')).toHaveTextContent(
      replacement,
    );
    await confirm(lastFour(recoveryKeyOf(synthetic)));
    expect(screen.getByRole('alert')).toHaveTextContent(
      english('revocation.mismatch'),
    );
    // VoiceOver hears the refusal at once, since iOS and macOS ignore the alert role.
    expect(announce).toHaveBeenLastCalledWith(english('revocation.mismatch'));
    expect(screen.getByTestId('revocation-recovery-key')).toHaveTextContent(
      replacement,
    );
    // Another device changed the account: a fresh key must be saved and confirmed again.
    synthetic.changeAccount();
    await confirm(lastFour(replacement));
    expect(screen.getByRole('alert')).toHaveTextContent(
      english('revocation.renewed'),
    );
    expect(announce).toHaveBeenLastCalledWith(english('revocation.renewed'));
    const renewed = replacementKey();
    expect(renewed).not.toBe(replacement);
    expect(screen.getByTestId('revocation-recovery-key')).toHaveTextContent(
      renewed,
    );
    expect(screen.getByLabelText(entry)).toHaveProp('value', '');
    await confirm(lastFour(renewed));
    await expect(
      screen.findByText(english('revocation.removed')),
    ).resolves.toBeVisible();
    expect(announce).toHaveBeenLastCalledWith(english('revocation.removed'));
    expect(screen.queryByText(added)).toBeNull();
    expect(screen.queryByTestId('revocation-recovery-key')).toBeNull();
    // The replacement key was confirmed before removal, so nothing else waits for it.
    expect(screen.queryByTestId('recovery-key')).toBeNull();
    expect(screen.getByRole('header', { name: 'Sync is on' })).toBeVisible();
  });

  /* oxlint-enable vitest/max-expects */

  // Mocked presentation evidence; hosted native tests prove actual epoch catch-up and key custody.
  /* oxlint-disable vitest/max-expects -- One journey covers successive removals, relaunch and lost-key recovery. */
  it('continues through successive removals and requires fresh enrollment after losing this device key', async () => {
    expect.hasAssertions();
    const { synthetic } = await signedIn({
      scenario: 'registration-revocation',
    });
    const firstKey = recoveryKeyOf(synthetic);
    synthetic.addSecondTrustedDevice();
    const store = createRegistration(synthetic.vault);
    const show = () =>
      render(
        <RegistrationGate
          store={started(store)}
          preview={false}>
          {null}
        </RegistrationGate>,
      );
    let view = await show();
    await expect(
      screen.findByRole('header', { name: 'Sync is on' }),
    ).resolves.toBeVisible();
    const removals = [
      syntheticTrustedDevice.name,
      syntheticSecondTrustedDevice.name,
    ];
    // Each removal's replacement Recovery Key, which becomes the account's current one.
    let latestKey = firstKey;
    for (const name of removals) {
      const remove = english('revocation.remove', { name });
      await openDevice(name);
      await act(async () => {
        await fireEvent.press(screen.getByRole('button', { name: remove }));
      });
      await act(async () => {
        chooseSheetButton(remove);
      });
      const key = replacementKeyOf(store);
      expect(key).not.toBe(latestKey);
      latestKey = key;
      expect(screen.getByTestId('revocation-recovery-key')).toHaveTextContent(
        key,
      );
      await act(async () => {
        await fireEvent.changeText(
          screen.getByLabelText(english('revocation.label')),
          lastFour(key),
        );
      });
      await act(async () => {
        await fireEvent.press(screen.getByRole('button', { name: remove }));
      });
      expect(screen.getByText(english('revocation.removed'))).toBeVisible();
      expect(screen.queryByRole('button', { name: remove })).toBeNull();
    }
    // A native restore that already adopted the complete latest ring needs no Recovery Key screen.
    await view.unmount();
    view = await show();
    await expect(
      screen.findByRole('header', { name: 'Sync is on' }),
    ).resolves.toBeVisible();
    expect(screen.queryByLabelText('Recovery Key')).toBeNull();
    synthetic.loseDeviceKey();
    await act(async () => {
      await store.resume();
    });
    await expect(
      screen.findByTestId('enrollment-code'),
    ).resolves.toHaveTextContent(enrollmentCodeOf(store).replaceAll('-', ' '));
    expect(
      screen.getByRole('header', { name: 'Approve this device' }),
    ).toBeVisible();
    expect(screen.queryByRole('header', { name: 'Sync is on' })).toBeNull();
    await act(async () => {
      await fireEvent.changeText(
        screen.getByLabelText('Recovery Key'),
        firstKey,
      );
    });
    await act(async () => {
      await fireEvent.press(
        screen.getByRole('button', { name: 'Unlock with Recovery Key' }),
      );
    });
    expect(screen.getByRole('alert')).toHaveTextContent(
      /does not unlock this Unwired account/u,
    );
    await act(async () => {
      await fireEvent.changeText(
        screen.getByLabelText('Recovery Key'),
        latestKey,
      );
    });
    await act(async () => {
      await fireEvent.press(
        screen.getByRole('button', { name: 'Unlock with Recovery Key' }),
      );
    });
    await expect(
      screen.findByRole('header', { name: 'Sync is on' }),
    ).resolves.toBeVisible();
    expect(screen.queryByTestId('enrollment-code')).toBeNull();
    await view.unmount();
  });
  /* oxlint-enable vitest/max-expects */

  // Mocked presentation: native separately proves exact replay and retention without a receipt.
  /* oxlint-disable vitest/max-expects -- One journey covers keyless routing, Cancel retention and Confirm settlement. */
  it.each([
    { kind: 'mailbox-needed', mailbox: () => Promise.resolve() },
    {
      kind: 'connected',
      mailbox: async ({ setup }: Awaited<ReturnType<typeof signedIn>>) => {
        await setup.addMailbox();
      },
    },
    {
      kind: 'cached',
      // Gmail cannot be reached, so the mailbox opens from what this device saved.
      mailbox: async ({
        synthetic,
        setup,
      }: Awaited<ReturnType<typeof signedIn>>) => {
        await setup.addMailbox();
        synthetic.google.refreshFailure = 'offline';
      },
    },
  ])(
    'keeps a retained removal proposal confirmable after this device loses its key ($kind)',
    async ({ kind, mailbox }) => {
      expect.hasAssertions();
      const account = await signedIn({ scenario: 'registration-revocation' });
      const { synthetic, setup } = account;
      await mailbox(account);
      await setup.revokeTrustedDevice(syntheticTrustedDevice.id);
      const replacement = replacementKeyOf(setup);
      // The removal was sent but never reached the backend, so it stays to be sent again.
      synthetic.sync.failActivationBeforeCommit = true;
      await setup.confirmRevocation(lastFour(replacement));
      // This device then loses its encryption key.
      synthetic.device.productSync.deviceKey = false;
      synthetic.device.productSync.deviceKeyName = undefined;
      const store = createRegistration(synthetic.vault);
      await render(
        <RegistrationGate
          store={started(store)}
          preview={false}>
          {null}
        </RegistrationGate>,
      );
      await expect(
        screen.findByTestId('revocation-recovery-key'),
      ).resolves.toHaveTextContent(replacement);
      expect(store.getSnapshot().snapshot).toMatchObject({
        kind,
        privateSync: 'enrollment-needed',
      });
      const remove = english('revocation.remove', {
        name: english('revocation.device'),
      });
      expect(screen.getByRole('button', { name: remove })).toBeOnTheScreen();
      expect(
        screen.queryByRole('button', {
          name: english('revocation.remove', {
            name: syntheticTrustedDevice.name,
          }),
        }),
      ).toBeNull();
      expect(
        screen.getByRole('button', { name: english('recovery.unlock') }),
      ).toBeOnTheScreen();
      await act(async () => {
        await fireEvent.press(
          screen.getByRole('button', { name: english('revocation.cancel') }),
        );
      });
      expect(screen.getByRole('alert')).toHaveTextContent(
        english('revocation.unconfirmed'),
      );
      expect(screen.getByTestId('revocation-recovery-key')).toHaveTextContent(
        replacement,
      );
      await act(async () => {
        await fireEvent.changeText(
          screen.getByLabelText(english('revocation.label')),
          lastFour(replacement),
        );
      });
      await act(async () => {
        await fireEvent.press(screen.getByRole('button', { name: remove }));
      });
      await expect(
        screen.findByTestId('enrollment-code'),
      ).resolves.toHaveTextContent(
        enrollmentCodeOf(store).replaceAll('-', ' '),
      );
      expect(screen.queryByTestId('revocation-recovery-key')).toBeNull();
    },
  );
  /* oxlint-enable vitest/max-expects */

  // Mocked journey: native outcomes after a lost reply and after another device's removal.
  it('keeps an unconfirmed removal proposal, then explains a superseded one without its key', async () => {
    expect.hasAssertions();
    const { synthetic, setup } = await signedIn({
      scenario: 'registration-revocation',
    });
    await setup.revokeTrustedDevice(syntheticTrustedDevice.id);
    const replacement = replacementKeyOf(setup);
    const { snapshot } = setup.getSnapshot();
    assert.ok(snapshot.kind !== 'signed-out');
    // The removal's request is lost before it reaches the backend, so no reply confirms it.
    synthetic.sync.failActivationBeforeCommit = true;
    await render(
      <RegistrationGate
        store={started(createRegistration(synthetic.vault))}
        preview={false}>
        {null}
      </RegistrationGate>,
    );
    const remove = english('revocation.remove', {
      name: syntheticTrustedDevice.name,
    });
    const confirm = async () => {
      await act(async () => {
        await fireEvent.changeText(
          screen.getByLabelText(english('revocation.label')),
          lastFour(replacement),
        );
      });
      await act(async () => {
        await fireEvent.press(screen.getByRole('button', { name: remove }));
      });
    };
    await expect(
      screen.findByTestId('revocation-recovery-key'),
    ).resolves.toHaveTextContent(replacement);
    await confirm();
    expect(screen.getByRole('alert')).toHaveTextContent(
      english('revocation.unconfirmed'),
    );
    expect(screen.getByTestId('revocation-recovery-key')).toHaveTextContent(
      replacement,
    );
    // Another device removes the iPad first.
    removeTrustedDevice(
      synthetic.sync,
      snapshot.productAccountId,
      syntheticTrustedDevice.id,
    );
    await confirm();
    expect(screen.getByRole('alert')).toHaveTextContent(
      english('revocation.superseded'),
    );
    expect(screen.queryByTestId('revocation-recovery-key')).toBeNull();
  });

  /* oxlint-disable vitest/max-expects -- One journey proves removal, the next sign-in and leaving it. */
  it('explains on the next activation that this device was removed, then admits a new sign-in only as a Pending Device', async () => {
    expect.hasAssertions();
    const synthetic = await createRegistrationScenario('registration-revoked');
    const store = createRegistration(synthetic.vault);
    await render(
      <RegistrationGate
        store={started(store)}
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
    await expect(
      screen.findByText('Signed in with Google.'),
    ).resolves.toBeVisible();
    await act(async () => {
      await store.resume();
    });
    await expect(
      screen.findByRole('header', { name: 'This device was removed' }),
    ).resolves.toBeVisible();
    expect(screen.getByText(/cannot be erased remotely/u)).toBeVisible();
    expect(screen.queryByText('Signed in with Google.')).toBeNull();
    // A fresh sign-in is a new device, which waits for approval instead of being refused.
    await act(async () => {
      await fireEvent.press(
        screen.getByRole('button', { name: 'Sign in with Google' }),
      );
    });
    await expect(
      screen.findByRole('header', { name: 'Add this device' }),
    ).resolves.toBeVisible();
    const code = enrollmentCodeOf(store);
    expect(screen.getByTestId('enrollment-code')).toHaveTextContent(
      code.replaceAll('-', ' '),
    );
    expect(screen.getByTestId('enrollment-code')).toHaveProp(
      'accessibilityLabel',
      code,
    );
    expect(screen.queryByRole('button', { name: 'Gmail' })).toBeNull();
    // Leaving the Pending Device returns to Welcome.
    const signOut = { name: english('accountRemoval.signOut') };
    await act(async () => {
      await fireEvent.press(screen.getByRole('button', signOut));
    });
    await act(async () => {
      await fireEvent.press(screen.getByRole('button', signOut));
    });
    await expect(
      screen.findByRole('header', { name: 'Your mail,\non your devices.' }),
    ).resolves.toBeVisible();
    expect(screen.queryByTestId('enrollment-code')).toBeNull();
  });

  /* oxlint-enable vitest/max-expects */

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

  it.each([
    {
      removalPending: 'sign-out',
      // The backend cannot be reached to unregister this device.
      interrupt: async ({
        synthetic,
        setup,
      }: Awaited<ReturnType<typeof signedIn>>) => {
        synthetic.backend.unregisterFailure = 'offline';
        await setup.signOut();
        synthetic.backend.unregisterFailure = undefined;
      },
      title: 'Finish signing out',
      action: english('accountRemoval.signOut'),
      result: 'Your mail,\non your devices.',
    },
    {
      removalPending: 'deletion',
      // The backend deletes the account, but its reply is lost.
      interrupt: async ({
        synthetic,
        setup,
      }: Awaited<ReturnType<typeof signedIn>>) => {
        synthetic.backend.loseReply = true;
        await setup.deleteProductAccount();
        synthetic.backend.loseReply = false;
      },
      title: 'Confirm account deletion',
      action: english('accountRemoval.deletePermanently'),
      result: 'Unwired account deleted',
    },
  ])(
    'resumes a pending $removalPending after relaunch without offering mailbox or sign-in work',
    async ({ removalPending, interrupt, title, action, result }) => {
      expect.hasAssertions();
      const account = await signedIn();
      await interrupt(account);
      const store = createRegistration(account.synthetic.relaunch());
      await render(
        <RegistrationGate
          store={started(store)}
          preview={false}>
          {null}
        </RegistrationGate>,
      );
      await expect(
        screen.findByRole('header', {
          name: title,
        }),
      ).resolves.toBeVisible();
      expect(store.getSnapshot().snapshot).toMatchObject({ removalPending });
      expect(screen.queryByRole('button', { name: 'Gmail' })).toBeNull();
      expect(
        screen.queryByRole('button', { name: 'Sign In Again with Google' }),
      ).toBeNull();
      expect(
        screen.queryByRole('button', {
          name: english('accountRemoval.cancel'),
        }),
      ).toBeNull();
      await act(async () => {
        await fireEvent.press(
          screen.getByRole('button', {
            name: action,
          }),
        );
      });
      await expect(
        screen.findByRole('header', {
          name: result,
        }),
      ).resolves.toBeVisible();
    },
  );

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
