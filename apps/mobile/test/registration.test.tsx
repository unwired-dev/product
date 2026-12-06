import assert from 'node:assert/strict';
import { setTimeout as sleep } from 'node:timers/promises';

import type { Registration } from '@private-email/mail-core/registration';
import type { RegistrationScenario } from '@private-email/mail-core/testing/registration-scenarios';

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
import { syntheticMailboxes } from '@private-email/mail-core/testing/registration-vault';
import {
  act,
  fireEvent,
  render,
  screen,
  waitFor,
  within,
} from '@testing-library/react-native';
import { useContext, useEffect, useMemo, useState } from 'react';
import {
  AccessibilityInfo,
  Alert,
  AppState,
  Dimensions,
  Pressable,
  ScrollView,
  Text,
  TextInput,
  TurboModuleRegistry,
  View,
} from 'react-native';

import type { Selection } from '../src/inbox.tsx';
import type { MailboxList } from '../src/private-storage.ts';
import type { MailboxView } from '../src/sidebar.tsx';

import { BlockedSendersContext } from '../src/blocked-senders.tsx';
import { CommandPaletteProvider } from '../src/command-palette.tsx';
import { Inbox } from '../src/inbox.tsx';
import { MailboxesContext } from '../src/mailbox-state.ts';
import { InboxProvider } from '../src/mailbox.tsx';
import { MessageDetail } from '../src/message-detail.tsx';
import { NotificationsContext } from '../src/notification-settings.tsx';
import { AccountContext, RegistrationGate } from '../src/registration-gate.tsx';
import { Mailboxes } from '../src/sidebar.tsx';
import { appleContacts, Contact } from './contacts.ts';
import { started } from './started.ts';

// oxlint-disable-next-line vitest/prefer-import-in-mock -- Jest requires a module name, not a dynamic import.
jest.mock('react-native-screens/experimental', () => ({
  SafeAreaView: jest.requireActual('react-native').View,
}));

// oxlint-disable-next-line vitest/prefer-import-in-mock -- The Account page header clears the status bar itself; the host has no inset here.
jest.mock('react-native-safe-area-context', () => ({
  useSafeAreaInsets: () => ({ top: 0, left: 0, right: 0, bottom: 0 }),
}));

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
            productAccountId: 'account-synthetic-product-subject',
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

// The Mailboxes column beside the message list, as the app's layout composes them.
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

// Welcome comes first; its Continue opens Sign In and its sign-in actions.
const continueToSignIn = async () => {
  await act(async () => {
    await fireEvent.press(
      await screen.findByRole('button', { name: 'Continue' }),
    );
  });
};

const openAccount = async () => {
  const account = await screen.findByRole('button', { name: 'Account' });
  await act(async () => {
    await fireEvent.press(account);
  });
};

// Pushes a Settings destination, such as Email Accounts, from the account page's list of them.
const openSettings = async (destination: string) => {
  const row = await screen.findByRole('button', { name: destination });
  await act(async () => {
    await fireEvent.press(row);
  });
};

// Chooses `title` from the system context menu that UIKit presents from a long press on `element`.
const chooseFromMenu = async (
  element: ReturnType<typeof screen.getByText>,
  title: string,
) => {
  let menu = element.parent;
  while (menu !== null && menu.type !== 'UnwiredContextMenu') {
    menu = menu.parent;
  }
  assert.ok(menu !== null);
  const sections: ReadonlyArray<{
    items: ReadonlyArray<{ id: string; title: string }>;
  }> = menu.props.sections;
  const item = sections
    .flatMap(({ items }) => items)
    .find((each) => each.title === title);
  await act(async () => {
    await fireEvent(menu, 'select', { nativeEvent: { id: item?.id } });
  });
};

// Returns from a pushed Settings destination to the list of them, as the system Back does.
const backToSettings = () =>
  act(async () => {
    await fireEvent(screen.getByTestId('settings-destination'), 'dismissed', {
      nativeEvent: { dismissCount: 1 },
    });
  });

// The title the system navigation bar shows over the pushed Settings page, once it is pushed.
const pushedSettings = async () => {
  const page = await screen.findByTestId('settings-destination');
  const bar = page.children.find(
    (child) => typeof child !== 'string' && child.props.title !== undefined,
  );
  return typeof bar === 'string' ? undefined : bar?.props.title;
};

// A value the store's snapshot shows, such as the Recovery Key presented for setup.
const shown = (
  store: Pick<Registration, 'getSnapshot'>,
  field:
    | 'recoveryKey'
    | 'revocationRecoveryKey'
    | 'enrollmentCode'
    | 'enrollmentRequest',
) => {
  const { snapshot } = store.getSnapshot();
  const value = snapshot.kind === 'signed-out' ? undefined : snapshot[field];
  assert.ok(value !== undefined);
  return value;
};

// What confirming a Recovery Key asks for: its last four characters, separators aside.
const lastFour = (recoveryKey: string) =>
  recoveryKey.replaceAll('-', '').slice(-4);

// A Product Account that signed in with Google on this device; `setup` drives the flow before a
// host launches over the same device.
async function signedIn(
  scenario: RegistrationScenario = 'registration-success',
) {
  const synthetic = await createRegistrationScenario(scenario);
  const setup = createRegistration(synthetic.vault);
  await setup.register('google');
  return { synthetic, setup };
}

const confirmRecoveryKey = (store: Registration) =>
  store.confirmRecoveryKey(lastFour(shown(store, 'recoveryKey')));

// Alex's suggested Gmail connected and the Recovery Key confirmed, so a launch opens the Inbox.
async function connectedAccount() {
  const account = await signedIn();
  await account.setup.addMailbox();
  await confirmRecoveryKey(account.setup);
  return account;
}

type Account = Awaited<ReturnType<typeof signedIn>>;

// A manual server connected before SMTP existed receives only.
const receiveOnly = ({ synthetic }: Account) => {
  delete synthetic.device.record?.connections[0]?.smtp;
  return Promise.resolve();
};
const confirmSetup = ({ setup }: Account) => confirmRecoveryKey(setup);

// Connects a mailbox at the controlled IMAP server; returns its connection.
async function connectImap(
  store: Registration,
  setup: Partial<Parameters<Registration['connectImap']>[0]> = {},
) {
  await store.connectImap({
    address: 'alex@example.invalid',
    host: 'imap.example.invalid',
    port: 993,
    username: 'alex',
    password: 'synthetic-app-password',
    smtp: {
      host: 'smtp.example.invalid',
      port: 465,
      security: 'tls',
      username: 'alex',
    },
    ...setup,
  });
  const [mailbox] = mailboxesOf(store.getSnapshot().snapshot);
  assert.ok(mailbox);
  return mailbox.id;
}

// Opens a Trusted Device's detail from its row.
const openDevice = async (name: string) => {
  await act(async () => {
    await fireEvent.press(
      await screen.findByRole('button', {
        name: new RegExp(`^${name}, `, 'u'),
      }),
    );
  });
};

describe('product registration', () => {
  it.each([
    { kind: 'connected', gmail: undefined },
    // Gmail cannot be reached, so the saved Inbox opens from its cache.
    { kind: 'cached', gmail: 'offline' },
  ] as const)(
    'opens the $kind Inbox on launch while Recovery Key entry waits in Settings (#1068)',
    async ({ kind, gmail }) => {
      expect.hasAssertions();
      // Apple cannot renew the sign-in at launch, so this device keeps its account and mailbox.
      const synthetic = await createRegistrationScenario(
        'registration-success',
      );
      const setup = createRegistration(synthetic.vault);
      await setup.register('apple');
      synthetic.choose('alex@example.invalid');
      await setup.addMailbox();
      await confirmRecoveryKey(setup);
      // This Trusted Device then lost its encryption key; Recovery Key entry can unlock it later.
      synthetic.device.productSync.deviceKey = false;
      synthetic.device.productSync.deviceKeyName = undefined;
      synthetic.google.refreshFailure = gmail;
      const store = createRegistration(synthetic.relaunch());
      await render(
        <RegistrationGate
          store={started(store)}
          preview={false}>
          <ConnectedInbox />
        </RegistrationGate>,
      );
      await openAccount();
      expect(store.getSnapshot().snapshot).toMatchObject({
        kind,
        privateSync: 'enrollment-needed',
      });
      await openSettings('Account & Devices');
      expect(
        screen.getByRole('button', { name: english('recovery.unlock') }),
      ).toBeOnTheScreen();
    },
  );

  it('keeps IMAP provider navigation blocked while another mailbox authorization is pending', async () => {
    expect.hasAssertions();
    const { synthetic } = await connectedAccount();
    let finish: () => void = () => undefined;
    // oxlint-disable-next-line promise/avoid-new -- Hold native authorization while trying the IMAP provider row.
    const authorization = new Promise<void>((resolve) => {
      finish = resolve;
    });
    const vault = synthetic.relaunch();
    const store = createRegistration({
      ...vault,
      signInMailbox: async (connection, suggest, provider) => {
        await authorization;
        return vault.signInMailbox(connection, suggest, provider);
      },
    });
    const view = await render(
      <RegistrationGate
        store={started(store)}
        preview={false}>
        <ConnectedInbox />
      </RegistrationGate>,
    );
    const press = async (name: string) => {
      await act(async () => {
        await fireEvent.press(await screen.findByRole('button', { name }));
      });
    };
    try {
      await openAccount();
      await openSettings('Email Accounts');
      await press('Add Account…');
      await press('Gmail');
      await press('iCloud Mail');
      expect(screen.queryByRole('header', { name: 'iCloud Mail' })).toBeNull();
      expect(
        screen.getByRole('button', { name: 'iCloud Mail' }),
      ).toBeDisabled();
      await act(async () => {
        finish();
      });
      // The finished authorization returns to Email Accounts.
      await press('Add Account…');
      await press('iCloud Mail');
      expect(screen.getByRole('header', { name: 'iCloud Mail' })).toBeVisible();
    } finally {
      await act(async () => {
        finish();
      });
      await view.unmount();
    }
  });

  // iPad's Add a Mailbox sheet over Email Accounts (#3185).
  const addMailboxTitle = 'Add a Mailbox to Primary Profile';
  const openAddMailboxSheet = async () => {
    const { synthetic } = await connectedAccount();
    const store = createRegistration(synthetic.relaunch());
    const view = await render(
      <RegistrationGate
        store={started(store)}
        preview={false}>
        <ConnectedInbox />
      </RegistrationGate>,
    );
    const press = async (name: string) => {
      await act(async () => {
        await fireEvent.press(await screen.findByRole('button', { name }));
      });
    };
    await openAccount();
    await openSettings('Email Accounts');
    const columns = jest.replaceProperty(
      jest.requireActual<{ settingsColumns: boolean }>('../src/settings.tsx'),
      'settingsColumns',
      true,
    );
    await press('Add Account…');
    await screen.findByRole('header', { name: addMailboxTitle });
    return {
      synthetic,
      press,
      close: async () => {
        columns.restore();
        await view.unmount();
      },
    };
  };

  it("chooses a provider on iPad's Add a Mailbox sheet, where Continue opens an IMAP provider's form in Email Accounts (#3185)", async () => {
    expect.hasAssertions();
    const { press, close } = await openAddMailboxSheet();
    try {
      // Each opening starts at Gmail; a row only chooses, and Continue acts on it.
      expect(screen.getByRole('button', { name: 'Gmail' })).toBeSelected();
      await press('Other IMAP Account');
      expect(
        screen.getByRole('button', { name: 'Other IMAP Account' }),
      ).toBeSelected();
      expect(
        screen.queryByRole('header', { name: 'Other IMAP Account' }),
      ).toBeNull();
      await press('Continue');
      expect(
        screen.getByRole('header', { name: 'Other IMAP Account' }),
      ).toBeVisible();
    } finally {
      await close();
    }
  });

  it("starts an empty form for another IMAP provider chosen on iPad's Add a Mailbox sheet (#3185)", async () => {
    expect.hasAssertions();
    const { press, close } = await openAddMailboxSheet();
    try {
      await press('Other IMAP Account');
      await press('Continue');
      await act(async () => {
        await fireEvent.changeText(
          screen.getByLabelText('Password'),
          'other-provider-password',
        );
      });
      await press('Add Account…');
      await press('iCloud Mail');
      await press('Continue');
      expect(screen.getByLabelText('Password')).toHaveDisplayValue('');
    } finally {
      await close();
    }
  });

  it("connects Gmail from iPad's Add a Mailbox sheet, which a Cancel resets to Gmail (#3185)", async () => {
    expect.hasAssertions();
    const { synthetic, press, close } = await openAddMailboxSheet();
    try {
      await press('Other IMAP Account');
      await press('Cancel');
      expect(
        screen.queryByRole('header', { name: addMailboxTitle }),
      ).toBeNull();
      await press('Add Account…');
      expect(screen.getByRole('button', { name: 'Gmail' })).toBeSelected();
      synthetic.choose('other@example.invalid');
      await press('Continue');
      await expect(
        screen.findByText(
          'alex@example.invalid, other@example.invalid are connected on this device.',
        ),
      ).resolves.toBeVisible();
    } finally {
      await close();
    }
  });

  it("fills in a catalogued or discovered provider's servers from the address until the person changes one (#2189, #2200)", async () => {
    expect.hasAssertions();
    const { synthetic } = await connectedAccount();
    const vault = synthetic.relaunch();
    const setups: unknown[] = [];
    const lookups: string[] = [];
    const store = createRegistration({
      ...vault,
      connectImap: (imap) => {
        setups.push(imap);
        return vault.connectImap(imap);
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
      <RegistrationGate
        store={started(store)}
        preview={false}>
        <ConnectedInbox />
      </RegistrationGate>,
    );
    const press = async (name: string) => {
      await act(async () => {
        await fireEvent.press(await screen.findByRole('button', { name }));
      });
    };
    const type = async (label: string, value: string) => {
      await fireEvent.changeText(screen.getByLabelText(label), value);
    };
    // SMTP security's pop-up, and choosing one of its items as the system menu does.
    const securityMenu = () => screen.getByLabelText(/^SMTP security: /u);
    const chooseSecurity = async (title: string) => {
      const menu = securityMenu();
      const sections: ReadonlyArray<{
        items: ReadonlyArray<{ id: string; title: string; checked?: boolean }>;
      }> = menu.props.sections;
      const items = sections.flatMap((section) => section.items);
      const item = items.find((each) => each.title === title);
      assert.ok(item !== undefined);
      await act(async () => {
        await fireEvent(menu, 'select', { nativeEvent: { id: item.id } });
      });
      return items.map((each) => [each.title, each.checked]);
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
      security: securityMenu().props.accessibilityLabel,
      found: screen
        .queryAllByText(/^Found server settings for/u)
        .map(({ props }) => props.children),
    });
    await openAccount();
    await openSettings('Email Accounts');
    await press('Add Account…');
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
    // The pop-up's menu checks the chosen security, and choosing another changes it.
    const securityItems = await chooseSecurity('STARTTLS');
    const chosen = [
      form().security,
      securityMenu().props.sections[0].items.map(
        ({ checked }: { checked?: boolean }) => checked,
      ),
    ];
    await type('Password', 'synthetic-app-password');
    await press('Connect');
    expect({
      seznam,
      manual,
      discovered,
      icloud,
      edited,
      securityItems,
      chosen,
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
        security: 'SMTP security: SSL/TLS',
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
        security: 'SMTP security: SSL/TLS',
        found: [],
      },
      discovered: {
        'User name': 'mara@posteo.de',
        'IMAP server': 'posteo.de',
        Port: '993',
        'SMTP server': 'posteo.de',
        'SMTP port': '465',
        'SMTP user name, same as incoming if blank': '',
        security: 'SMTP security: SSL/TLS',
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
        security: 'SMTP security: STARTTLS',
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
        security: 'SMTP security: SSL/TLS',
        found: [],
      },
      securityItems: [
        ['SSL/TLS', true],
        ['STARTTLS', false],
      ],
      chosen: ['SMTP security: STARTTLS', [false, true]],
      // Only an uncatalogued address the person stopped at is looked up, and not once a server
      // setting changed.
      lookups: ['example.org', 'posteo.de'],
      setups: [
        {
          address: 'mara@posteo.de',
          host: 'imap.mail.me.com',
          port: 993,
          username: 'mara',
          password: 'synthetic-app-password',
          smtp: {
            host: 'smtp.mail.me.com',
            port: 465,
            security: 'starttls',
            username: 'mara@icloud.com',
          },
        },
      ],
    });
  });

  it.each([
    {
      host: 'imap.example.invalid',
      before: [receiveOnly, confirmSetup],
      smtpPassword: '',
      sendingPassword: {},
      canConnect: false,
      inboxActions: [],
    },
    {
      host: 'imap.fastmail.com',
      // An unconfirmed Recovery Key is setup that waits beside the Inbox.
      before: [],
      smtpPassword: 'separate-smtp-password',
      sendingPassword: { password: 'separate-smtp-password' },
      canConnect: true,
      inboxActions: ['Open Inbox'],
    },
  ])(
    'repairs $host from its Inbox refusal, retaining separate SMTP setup',
    async ({
      host,
      before,
      smtpPassword,
      sendingPassword,
      canConnect: expectedConnect,
      inboxActions,
    }) => {
      expect.hasAssertions();
      const imap = createSyntheticImap();
      imap.deliver('INBOX', { subject: 'Saved IMAP message' });
      imap.addFolder('Archive');
      imap.deliver('Archive', { subject: 'Private archived message' });
      const account = await signedIn();
      const { synthetic, setup } = account;
      const connection = await connectImap(setup, { host });
      for (const step of before) {
        await step(account);
      }
      const setups: unknown[] = [];
      const vault = synthetic.relaunch();
      const store = createRegistration({
        ...vault,
        connectImap: (imapSetup) => {
          setups.push(imapSetup);
          imap.server.failure = undefined;
          return vault.connectImap(imapSetup);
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
      // The server now refuses the saved password; only the replacement signs in.
      imap.server.failure = 'gmail-unavailable';
      synthetic.imap.password = 'replacement-password';
      synthetic.imap.smtp.password = sendingPassword.password;
      await act(async () => {
        await mailboxes.load();
      });
      const repair = 'Enter the Password for alex@example.invalid Again';
      await act(async () => {
        await fireEvent.press(screen.getByRole('button', { name: repair }));
      });
      // The Inbox's repair opens Settings on Email Accounts, where its form is.
      await pushedSettings();
      await act(async () => {
        await fireEvent.press(screen.getByRole('button', { name: repair }));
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
      const credentialGuidance = screen.getAllByText(
        'Same as incoming if blank.',
      ).length;
      await act(async () => {
        await fireEvent.press(screen.getByRole('button', { name: 'Connect' }));
      });
      expect({
        canConnect,
        credentialGuidance,
        setups,
        failure: store.getSnapshot().imapFailure,
        password: screen.queryByLabelText('Password'),
        state: mailboxesOf(store.getSnapshot().snapshot)[0]?.state,
      }).toStrictEqual({
        canConnect: expectedConnect,
        credentialGuidance: 2,
        setups: [
          expect.objectContaining({
            password: 'replacement-password',
            smtp: {
              host: 'smtp.example.invalid',
              port: 465,
              security: 'tls',
              username: 'alex',
              ...sendingPassword,
            },
          }),
        ],
        failure: undefined,
        password: null,
        state: 'connected',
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
    const { synthetic, setup } = await signedIn();
    const connection = await connectImap(setup, {
      address: 'alex@icloud.example.invalid',
      host: 'imap.mail.me.com',
      username: 'alex@icloud.example.invalid',
    });
    await confirmRecoveryKey(setup);
    const store = createRegistration(synthetic.relaunch());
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
    await openSettings('Email Accounts');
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
    const { synthetic, setup } = await signedIn();
    const connection = await connectImap(setup, {
      address: 'alex@icloud.example.invalid',
      host: 'imap.mail.me.com',
      username: 'alex@icloud.example.invalid',
    });
    await confirmRecoveryKey(setup);
    const store = createRegistration(synthetic.relaunch());
    const connections = createMailboxes(
      syntheticConnections({}, { [connection]: imap.native }),
      store,
    );
    // What the invitation card's Mailbox Settings… asks for.
    const opener: { open?: () => void } = {};
    function MailboxSettings() {
      const account = useContext(AccountContext);
      useEffect(() => {
        opener.open = () => {
          account?.openAccount('mailboxes', undefined, { mailbox: connection });
        };
      });
      return null;
    }
    await render(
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
          <MailboxSettings />
        </InboxProvider>
      </RegistrationGate>,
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
    jest
      .spyOn(ScrollView.prototype as never, 'getInnerViewRef')
      .mockReturnValue({} as never);
    const request = async () => {
      await act(async () => {
        opener.open?.();
      });
    };
    await screen.findByRole('button', {
      name: 'Inbox. In alex@icloud.example.invalid',
    });
    // Email Accounts opens with that mailbox's entry, scrolled to it.
    await request();
    expect(scrolled).toHaveBeenCalledWith({ y: 640 });
    expect(screen.getByRole('header', { name: 'iCloud Mail' })).toBeVisible();
    expect(screen.queryByRole('button', repair)).toBeNull();
    // Once closed, another request opens it again in the open Email Accounts.
    await act(async () => {
      await fireEvent.press(screen.getByRole('button', { name: 'Cancel' }));
    });
    expect(screen.getByRole('button', repair)).toBeVisible();
    // Moving to another page and back leaves it closed.
    await backToSettings();
    await openSettings('Email Accounts');
    expect(screen.getByRole('button', repair)).toBeVisible();
    await request();
    expect(screen.getByRole('header', { name: 'iCloud Mail' })).toBeVisible();
  });

  it('keeps a failed folder warning on its exact sidebar row through navigation and recovery, and retires removed folders', async () => {
    /* oxlint-disable vitest/max-expects -- One journey proves the warning, the fallback and a recreated folder. */
    expect.hasAssertions();
    const imap = createSyntheticImap();
    imap.deliver('INBOX', { subject: 'Saved IMAP message' });
    imap.addFolder('Archive');
    imap.addFolder('2026');
    imap.addFolder('Archive\n2026');
    imap.deliver('Archive\n2026', { subject: 'Private archived message' });
    const { synthetic, setup } = await signedIn();
    const connection = await connectImap(setup);
    await confirmRecoveryKey(setup);
    const store = createRegistration(synthetic.relaunch());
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
    // With the sidebar hidden on iPhone, the list heading names the chosen folder.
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
    imap.addFolder('Clients', [], false);
    imap.addFolder('Clients/Acme');
    imap.deliver('Projects', { subject: 'Filed invoice' });
    const { synthetic, setup } = await signedIn();
    const connection = await connectImap(setup);
    await confirmRecoveryKey(setup);
    const store = createRegistration(synthetic.relaunch());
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
        <CommandPaletteProvider>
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
    // More's system menu: its item titles, and choosing one as the system menu does.
    const moreItems = () => {
      const sections: ReadonlyArray<{
        items: ReadonlyArray<{ id: string; title: string }>;
      }> = screen.getByLabelText('More').props.sections;
      return sections.flatMap(({ items }) => items);
    };
    const chooseMore = async (title: string) => {
      const item = moreItems().find((each) => each.title === title);
      assert.ok(item !== undefined, `Expected ${title} in More`);
      await act(async () => {
        await fireEvent(screen.getByLabelText('More'), 'select', {
          nativeEvent: { id: item.id },
        });
      });
    };
    const moreTitles = () => moreItems().map(({ title }) => title);

    // Opening a message marks it read, at the server.
    await press(/Quarterly invoice/u);
    await expect(
      screen.findByRole('header', { name: 'Quarterly invoice' }),
    ).resolves.toBeVisible();
    await waitFor(() => {
      expect(imap.server.changes).toStrictEqual([`read INBOX ${invoice}`]);
    });
    // The star is offered only by the Command Palette (#2084): Star sets the server's \Flagged
    // flag and keeps the reader open, and More lists no star either way.
    const fromPalette = async (name: string) => {
      await fireEvent(
        screen.getByRole('header', { name: 'Quarterly invoice' }),
        'accessibilityAction',
        { nativeEvent: { actionName: 'openCommandPalette' } },
      );
      await act(async () => {
        await fireEvent.press(
          within(screen.getByTestId('command-palette')).getByRole('button', {
            name,
          }),
        );
      });
    };
    expect(moreTitles()).toStrictEqual([
      'Pin',
      'Mark as Unread',
      'Move to…',
      'Delete',
      'Message Zoom…',
    ]);
    await fromPalette('Star');
    await waitFor(() => {
      expect(imap.server.changes.at(-1)).toBe(`flag INBOX ${invoice}`);
    });
    expect(
      screen.getByRole('header', { name: 'Quarterly invoice' }),
    ).toBeVisible();
    await fromPalette('Remove Star');
    await waitFor(() => {
      expect(imap.server.changes.at(-1)).toBe(`unflag INBOX ${invoice}`);
    });
    expect(moreTitles()).toStrictEqual([
      'Pin',
      'Mark as Unread',
      'Move to…',
      'Delete',
      'Message Zoom…',
    ]);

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
    expect(screen.queryByRole('button', { name: 'Archive' })).toBeNull();
    const recovered = moreTitles();
    for (const name of ['Delete', 'Move to Spam']) {
      expect(recovered).not.toContain(name);
    }
    await chooseMore('Move to Inbox');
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

    // Move to lists the mailbox's other folders. On iPhone it is a picker naming the message: the
    // current folder cannot be chosen again, and a search narrows the rest.
    await press(/Team lunch/u);
    await press('Folders');
    const sheet = within(screen.getByTestId('move-sheet'));
    expect(
      sheet.getByText('Move this message to another folder.'),
    ).toBeVisible();
    expect(sheet.getByText('Team lunch')).toBeVisible();
    expect(
      sheet.getByRole('button', { name: 'Inbox', selected: true }),
    ).toBeDisabled();
    // A folder that holds only folders cannot be chosen; the one inside it is nested beneath it.
    expect(sheet.getByRole('button', { name: 'Clients' })).toBeDisabled();
    expect(
      within(
        sheet.getByRole('button', { name: 'Move to Clients / Acme' }),
      ).getByText('Acme', { includeHiddenElements: true }),
    ).toBeOnTheScreen();
    await act(async () => {
      await fireEvent.changeText(sheet.getByLabelText('Search'), 'acme');
    });
    // A search lists the folders that hold mail by their full path.
    expect(sheet.queryByRole('button', { name: 'Clients' })).toBeNull();
    expect(
      within(
        sheet.getByRole('button', { name: 'Move to Clients / Acme' }),
      ).getByText('Clients / Acme', { includeHiddenElements: true }),
    ).toBeOnTheScreen();
    await act(async () => {
      await fireEvent.changeText(sheet.getByLabelText('Search'), 'proj');
    });
    expect(sheet.queryByRole('button', { name: 'Inbox' })).toBeNull();
    imap.server.loseReply = true;
    // The message moves once the picker has dismissed; a second choice meanwhile is ignored.
    const projects = sheet.getByRole('button', { name: 'Move to Projects' });
    await fireEvent.press(projects);
    await fireEvent.press(projects);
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

    // The server searches the Inbox and the other folders when asked.
    await act(async () => {
      await fireEvent.changeText(
        await screen.findByLabelText('Search senders and subjects'),
        'invoice',
      );
    });
    await press('Search Mail Servers for “invoice”');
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
      'search Clients/Acme',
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
    await confirmRecoveryKey(setup);
    const connected = setup.getSnapshot().snapshot;
    // Gmail cannot be reached, so launch verifies neither grant and opens saved mail.
    synthetic.google.refreshFailure = 'offline';
    let openMailbox: () => Promise<unknown> = async () => ({
      ...(await gmail.native.openMailbox()),
      availability: 'retry',
    });
    const store = createRegistration(synthetic.relaunch());
    const mailboxes = gmailMailboxes(store, {
      [alex]: { native: { ...gmail.native, openMailbox: () => openMailbox() } },
      [syntheticMailboxes['other@example.invalid']]: other,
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
      screen.findByText('Synthetic message 1'),
    ).resolves.toBeVisible();
    const unreachable =
      'Gmail could not be reached. Showing mail saved on this device.';
    await act(async () => {
      await fireEvent.press(
        screen.getByRole('button', { name: 'Inbox. In other@example.invalid' }),
      );
    });
    // The unselected mailbox still explains its problem beside its header.
    expect([
      screen.getByRole('button', { name: 'Inbox. In alex@example.invalid' })
        .props.accessibilityState?.selected === true,
      screen.queryAllByRole('header', {
        name: `Gmail · alex@example.invalid, ${unreachable}`,
      }).length,
      screen.queryByText(/Gmail could not be reached/u),
    ]).toStrictEqual([false, 1, null]);
    await act(async () => {
      await fireEvent.press(
        screen.getByRole('button', { name: 'Inbox. In alex@example.invalid' }),
      );
    });
    await openAccount();
    await openSettings('Account & Devices');
    expect(
      screen.getByText(
        /could not be verified\. Mail saved on this device is available/u,
      ),
    ).toBeVisible();
    await act(async () => {
      await fireEvent.press(screen.getByRole('button', { name: 'Open Inbox' }));
    });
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

  it('waits for registration verification before loading Gmail on activation', async () => {
    expect.hasAssertions();
    const listenersBeforeRender = jest.mocked(AppState.addEventListener).mock
      .calls.length;
    const { synthetic } = await connectedAccount();
    let finish: () => void = () => undefined;
    // oxlint-disable-next-line promise/avoid-new -- Hold the native registration read to prove foreground ordering.
    const resumed = new Promise<void>((resolve) => {
      finish = resolve;
    });
    // Runs once before the next verification reads this device's registration.
    let beforeRead: (() => Promise<void>) | undefined = undefined;
    let prematureReads = 0;
    const gmail = createSyntheticGmail({ messages: 1 });
    let openMailbox = () => gmail.native.openMailbox();
    const vault = synthetic.relaunch();
    const store = createRegistration({
      ...vault,
      registration: async () => {
        const hook = beforeRead;
        beforeRead = undefined;
        await hook?.();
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
    beforeRead = () => resumed;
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
      screen.queryByRole('header', { name: 'Gmail connected' }),
    ).toBeNull();
    // A build that cannot authorize Microsoft mail never offers it.
    expect(
      screen.queryByRole('button', { name: 'Microsoft 365 and Outlook' }),
    ).toBeNull();
    await first.unmount();
    await render(
      <RegistrationGate
        store={started(createRegistration(synthetic.relaunch()))}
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
    // Pending setup opens Settings on Account & Devices.
    await expect(pushedSettings()).resolves.toBe('Account & Devices');
    expect(
      screen.getByText('other@example.invalid is connected on this device.'),
    ).toBeVisible();
  });

  it('offers interactive sign-in to recover a retained account after interruption', async () => {
    expect.hasAssertions();
    const { synthetic } = await signedIn('registration-interrupted');
    // The relaunched host's first mailbox sign-in is interrupted.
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
    await expect(pushedSettings()).resolves.toBe('Account & Devices');
    expect(
      screen.getByText('alex@example.invalid is connected on this device.'),
    ).toBeVisible();
  });

  it('continues Apple sign-in into separate Gmail authorization and keeps the relay address as contact information', async () => {
    /* oxlint-disable vitest/max-expects -- One journey proves Welcome, the provider choice and the Gmail grant. */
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
    // Sign In returns to Welcome, which leads back to it.
    await act(async () => {
      await fireEvent.press(screen.getByRole('button', { name: 'Back' }));
    });
    await expect(
      screen.findByRole('header', { name: 'Your mail,\non your devices.' }),
    ).resolves.toBeVisible();
    await continueToSignIn();
    await act(async () => {
      await fireEvent.press(
        await screen.findByRole('button', { name: 'Sign in with Apple' }),
      );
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
    await backToSettings();
    await openSettings('Email Accounts');
    await act(async () => {
      await fireEvent.press(
        screen.getByRole('button', { name: 'Add Account…' }),
      );
    });
    expect(screen.getByRole('button', { name: 'Gmail' })).toBeVisible();
    expect(
      screen.queryByRole('button', { name: 'Microsoft 365 and Outlook' }),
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
    await press('Sign in with Apple');
    // Sign-in alone asks no provider for mail; the person chooses one.
    await expect(
      screen.findByRole('header', { name: 'Connect your mail' }),
    ).resolves.toBeVisible();
    expect(screen.getByRole('button', { name: 'Gmail' })).toBeVisible();
    await press('Microsoft 365 and Outlook');
    await expect(pushedSettings()).resolves.toBe('Account & Devices');
    expect(
      screen.getByText('casey@example.invalid is connected on this device.'),
    ).toBeVisible();
    await backToSettings();
    await openSettings('Email Accounts');
    await press('Add Account…');
    expect(
      screen.getByRole('button', { name: 'Microsoft 365 and Outlook' }),
    ).toBeVisible();
    await backToSettings();
    await openSettings('Account & Devices');
    await act(async () => {
      await fireEvent.changeText(
        await screen.findByLabelText('Last four characters'),
        lastFour(shown(store, 'recoveryKey')),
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
    await press('Sign in with Apple');
    await press('Choose Another Google Mailbox');
    await backToSettings();
    await openSettings('Privacy & Data');
    // iPhone's policy rows name their chosen policy and choose from a native pop-up menu.
    const shown = (name: string) => screen.getByLabelText(name);
    const choose = async (name: string) => {
      const split = name.lastIndexOf(': ');
      const menu = screen.getByLabelText(
        new RegExp(`^${name.slice(0, split)}: `, 'u'),
      );
      const sections: ReadonlyArray<{
        items: ReadonlyArray<{ id: string; title: string }>;
      }> = menu.props.sections;
      const item = sections
        .flatMap((section) => section.items)
        .find(({ title }) => title === name.slice(split + 2));
      assert.ok(item !== undefined);
      await act(async () => {
        await fireEvent(menu, 'select', { nativeEvent: { id: item.id } });
      });
    };
    expect(shown('On this device: Ask')).toBeOnTheScreen();
    expect(
      shown('Remote images for other@example.invalid: Use Device Setting'),
    ).toBeOnTheScreen();
    await choose('On this device: Always Load');
    // Storage refuses the next choice: the saved one stays selected and the row says so.
    setRemoteContentSettings.mockRejectedValueOnce(
      Object.assign(new Error('Synthetic failure'), { code: 'locked' }),
    );
    await choose('Remote images for other@example.invalid: Never');
    const refusal =
      'Couldn’t save this change. Remote images for other@example.invalid is still set to Use Device Setting. Try again.';
    expect(
      shown('Remote images for other@example.invalid: Use Device Setting'),
    ).toBeOnTheScreen();
    expect(screen.getByText(refusal)).toBeVisible();
    expect(announce).toHaveBeenCalledWith(refusal);
    // The next choice clears the warning.
    await choose('Remote images for other@example.invalid: Never');
    expect(
      shown('Remote images for other@example.invalid: Never'),
    ).toBeOnTheScreen();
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
    await press('Sign in with Apple');
    await press('Choose Another Google Mailbox');
    await backToSettings();
    await openSettings('Email Accounts');
    const remove = 'Remove other@example.invalid';
    await press(remove);
    // Removal stays pending until the native removal answers, here that the iPhone is offline.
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
      'Couldn’t remove other@example.invalid because this iPhone is offline. It is still connected here and on your other devices. Try again when you’re online.';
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
    await press('Sign in with Apple');
    await press('Choose Another Google Mailbox');
    await backToSettings();
    await openSettings('Email Accounts');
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
        lastFour(shown(store, 'recoveryKey')),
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
    await openSettings('Email Accounts');
    await press('Add Account…');
    await press('Gmail');
    await backToSettings();
    await openSettings('Account & Devices');
    expect(
      screen.getByText(
        'alex@example.invalid, other@example.invalid are connected on this device.',
      ),
    ).toBeVisible();
    await backToSettings();
    await openSettings('Email Accounts');
    // Adding a mailbox that is already connected authorizes it again; nothing is duplicated.
    synthetic.choose('alex@example.invalid');
    await press('Add Account…');
    await press('Gmail');
    expect(screen.getAllByText('alex@example.invalid')).toHaveLength(1);
    await press('Open Inbox');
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
    // The sidebar keeps the connection listed with its problem beside it, and offers the grant.
    expect(
      screen.getByRole('button', {
        name: 'Allow Gmail Access for alex@example.invalid',
      }),
    ).toBeVisible();
    const alexRow = () =>
      screen.getByRole('button', { name: 'Inbox. In alex@example.invalid' });
    expect(
      screen.getByRole('header', {
        name: 'Gmail · alex@example.invalid, Gmail needs your permission again',
      }),
    ).toBeVisible();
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
        .accessibilityState?.selected === true,
      screen.queryByText('Only for Other'),
    ]).toStrictEqual([true, false, null]);
    await press('Allow Gmail Access for alex@example.invalid');
    await expect(screen.findByText('Only for Alex')).resolves.toBeVisible();
    expect(alexRow().props.accessibilityState?.selected).toBe(true);
    await press('All Inboxes');

    // Removal asks first, then removes only that mailbox's mail from this device.
    await openAccount();
    await openSettings('Email Accounts');
    await press('Remove other@example.invalid');
    expect(
      screen.getByText(
        /Removing other@example\.invalid deletes its Gmail access/u,
      ),
    ).toBeVisible();
    await press('Remove other@example.invalid');
    expect(screen.queryByText('other@example.invalid')).toBeNull();
    await press('Open Inbox');
    await expect(
      screen.findByRole('button', {
        name: 'Unread. Maya Chen. Only for Alex. Attachment',
      }),
    ).resolves.toBeVisible();
    expect(screen.queryByText('Only for Other')).toBeNull();
    expect(gmail.other.modifies).toStrictEqual([]);
  });
  /* oxlint-enable vitest/max-expects */

  /* oxlint-disable vitest/max-expects -- One journey proves saved search, its scope, mailbox filters and stale answers. */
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
      <RegistrationGate
        store={started(store)}
        preview={false}>
        <Searching list={mailboxes} />
      </RegistrationGate>,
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
        lastFour(shown(store, 'recoveryKey')),
      );
    });
    await press('Confirm Recovery Key');
    await openAccount();
    await openSettings('Email Accounts');
    await press('Add Account…');
    await press('Gmail');
    await press('Open Inbox');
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
    const requests = gmail.alex.requests.length + gmail.other.requests.length;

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
    await expect(
      screen.findByText(
        'No mail saved on this device matches “nothing like this”.',
      ),
    ).resolves.toBeVisible();
    // Searching asks Gmail nothing.
    expect(gmail.alex.requests.length + gmail.other.requests.length).toBe(
      requests,
    );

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

    // One mailbox's view searches only its own mail, unless search is widened to every Inbox.
    await search('maya');
    await press('Inbox. In alex@example.invalid');
    await waitFor(() => {
      expect(rows()).toStrictEqual([
        'Unread. Maya Chen. Studio review. In alex@example.invalid. Saved on this device',
      ]);
    });
    expect(
      screen.getByRole('radio', { name: 'Current Mailbox' }),
    ).toBeChecked();
    await act(async () => {
      await fireEvent.press(
        screen.getByRole('radio', { name: 'All Mailboxes' }),
      );
    });
    await waitFor(() => {
      expect(rows()).toStrictEqual([
        'Unread. Maya Chen. Invoice. In other@example.invalid. Saved on this device',
        'Unread. Maya Chen. Studio review. In alex@example.invalid. Saved on this device',
      ]);
    });
    await act(async () => {
      await fireEvent.press(
        screen.getByRole('radio', { name: 'Current Mailbox' }),
      );
    });
    await press('All Inboxes');
    // All Inboxes already searches every Inbox, so it offers no choice.
    expect(screen.queryByRole('radio', { name: 'All Mailboxes' })).toBeNull();

    // The unified Inbox's filter can leave a mailbox out; filtering off lists it again.
    const toggleFilter = async () => {
      await act(async () => {
        await fireEvent.press(
          screen.getByRole('togglebutton', { name: 'Filter' }),
        );
      });
    };
    await press('Close Search');
    await toggleFilter();
    await press('Filtered by Unread');
    const filters = within(screen.getByTestId('bottom-sheet'));
    expect(filters.getByText('Include Mail From')).toBeVisible();
    await act(async () => {
      await fireEvent.press(
        filters.getByRole('button', { name: 'other@example.invalid' }),
      );
      await fireEvent.press(filters.getByRole('button', { name: 'Unread' }));
    });
    await press('Apply Filters');
    await expect(
      screen.findByRole('button', { name: 'Filtered by alex@example.invalid' }),
    ).resolves.toBeVisible();
    expect(rows()).toStrictEqual([
      'Unread. Maya Chen. Studio review. In alex@example.invalid',
      'Unread. Oliver Park. Café on Saturday. Attachment. In alex@example.invalid',
    ]);
    // A mailbox's own view has no mailbox to leave out, so the filter reads as off there.
    await press('Inbox. In alex@example.invalid');
    expect(screen.queryByRole('button', { name: /^Filtered by/u })).toBeNull();
    await press('All Inboxes');
    await expect(
      screen.findByRole('button', { name: 'Filtered by alex@example.invalid' }),
    ).resolves.toBeVisible();
    await toggleFilter();
    expect(rows()).toHaveLength(3);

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
    await openSettings('Email Accounts');
    await press('Remove other@example.invalid');
    await press('Remove other@example.invalid');
    await press('Open Inbox');
    await search('maya');
    await waitFor(() => {
      expect(rows()).toStrictEqual([
        'Unread. Maya Chen. Studio review. Saved on this device',
      ]);
    });
  });

  /* oxlint-enable vitest/max-expects */

  /* oxlint-disable vitest/max-expects -- One journey proves asking, reading, failures and stale answers. */
  it('searches Gmail online when asked, opens a result, keeps saved results through an outage, and drops a stale answer', async () => {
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
      <RegistrationGate
        store={started(store)}
        preview={false}>
        <Searching />
      </RegistrationGate>,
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
        lastFour(shown(store, 'recoveryKey')),
      );
    });
    await press('Confirm Recovery Key');
    await openAccount();
    await openSettings('Email Accounts');
    await press('Add Account…');
    await press('Gmail');
    await press('Open Inbox');

    // Provider-only matches still get Top Results and its spoken result count.
    await search('Studio archive');
    await waitFor(() => {
      expect(rows()).toHaveLength(0);
    });
    await press('Search Mail Servers for “Studio archive”');
    await expect(
      screen.findByRole('header', {
        name: 'Top Results. 1 result in All Inboxes',
      }),
    ).resolves.toBeVisible();
    expect(rows()).toStrictEqual([
      'Unread. Maya Chen. Studio archive. Attachment. In alex@example.invalid',
    ]);
    await press('Close Search');
    expect(
      screen.queryByRole('header', { name: 'From mail servers' }),
    ).not.toBeOnTheScreen();

    // Saved results come first; Gmail is searched only when asked, across both mailboxes.
    await search('studio');
    await waitFor(() => {
      expect(rows()).toHaveLength(1);
    });
    expect(
      gmail.alex.requests.filter(({ query }) => query.has('q')),
    ).toHaveLength(1);
    await press('Search Mail Servers for “studio”');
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

    // Changing to one mailbox and back discards the online answer even with the same query.
    await press('Inbox. In alex@example.invalid');
    await press('Search Mail Servers for “studio”');
    await waitFor(() => {
      expect(rows()).toHaveLength(3);
    });
    expect(
      rows().filter((row) => row.includes('other@example.invalid')),
    ).toHaveLength(0);
    await press('All Inboxes');
    await expect(
      screen.findByRole('button', { name: 'Search Mail Servers for “studio”' }),
    ).resolves.toBeVisible();
    expect(
      screen.queryByRole('header', { name: 'From mail servers' }),
    ).toBeNull();
    await press('Search Mail Servers for “studio”');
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

    // A new query drops the earlier answer until Gmail is asked again. One mailbox's outage
    // leaves the other's results and every saved result.
    await search('maya');
    await expect(
      screen.findByRole('button', { name: 'Search Mail Servers for “maya”' }),
    ).resolves.toBeVisible();
    expect(
      screen.queryByRole('header', { name: 'From mail servers' }),
    ).toBeNull();
    gmail.other.fail({ code: 'unavailable' });
    await press('Search Mail Servers for “maya”');
    await expect(
      screen.findByText(
        'other@example.invalid: The mail server could not be reached. Mail saved on this device is still shown.',
      ),
    ).resolves.toBeVisible();
    await waitFor(() => {
      expect(rows()).toHaveLength(3);
    });
    // Asking again searches every mailbox afresh.
    await press('Try Again');
    await waitFor(() => {
      expect(rows()).toHaveLength(4);
    });
    expect(screen.queryByText(/Gmail could not be reached/u)).toBeNull();

    // A reply for a query that changed meanwhile is never shown.
    let release: () => void = () => undefined;
    // oxlint-disable-next-line promise/avoid-new -- Hold one search, released by the journey.
    holding = new Promise((resolve) => {
      release = resolve;
    });
    const stale = holding;
    await search('archive');
    await press('Search Mail Servers for “archive”');
    await expect(
      screen.findByText('Searching All Inboxes…'),
    ).resolves.toBeVisible();
    await search('plans');
    await act(async () => {
      release();
      await stale;
    });
    await expect(
      screen.findByRole('button', { name: 'Search Mail Servers for “plans”' }),
    ).resolves.toBeVisible();
    expect(
      screen.queryByRole('header', { name: 'From mail servers' }),
    ).toBeNull();
    // Returning to the old query must not revive its completed, stale request.
    await search('archive');
    await expect(
      screen.findByRole('button', {
        name: 'Search Mail Servers for “archive”',
      }),
    ).resolves.toBeVisible();
    expect(
      screen.queryByRole('header', { name: 'From mail servers' }),
    ).toBeNull();
    await search('plans');
    // Only the saved result remains.
    expect(rows()).toStrictEqual([
      'Unread. Oliver Park. Plans. In other@example.invalid. Downloads from the mail server when opened',
    ]);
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
        await screen.findByRole('button', { name: 'Sign in with Apple' }),
      );
    });
    await act(async () => {
      await fireEvent.press(
        await screen.findByRole('button', { name: 'Gmail' }),
      );
    });
    await expect(pushedSettings()).resolves.toBe('Account & Devices');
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
        store={started(createRegistration(synthetic.relaunch()))}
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
    const setup = createRegistration(synthetic.vault);
    await setup.register('apple');
    synthetic.choose('alex@example.invalid');
    await setup.addMailbox();
    await confirmRecoveryKey(setup);
    // Linked meanwhile; this device's saved receipt predates the link.
    await setup.link('google');
    const receipt = synthetic.device.record?.product;
    assert.ok(receipt);
    receipt.signInProviders = ['apple'];
    // Apple cannot confirm the saved sign-in, so this launch cannot verify the account.
    synthetic.apple.state = 'unavailable';
    const vault = synthetic.relaunch();
    const store = createRegistration({
      ...vault,
      signInMailbox: () =>
        Promise.reject(new Error('Gmail consent must not restart')),
    });
    await render(
      <RegistrationGate
        store={started(store)}
        preview={false}>
        <ConnectedInbox />
      </RegistrationGate>,
    );
    await act(async () => {
      await fireEvent.press(
        await screen.findByRole('button', {
          name: 'Sign In with Google Instead',
        }),
      );
    });
    await openAccount();
    await openSettings('Account & Devices');
    await expect(
      screen.findByText('alex@example.invalid is connected on this device.'),
    ).resolves.toBeVisible();
    expect(screen.queryByRole('alert')).toBeNull();
    expect(store.getSnapshot().snapshot).toMatchObject({
      productAccountId: 'account-synthetic-apple-subject',
      signInProvider: 'google',
    });
  });

  /* oxlint-disable vitest/max-expects -- One journey proves setup confirmation and the Inbox it opens. */
  it('presents the Recovery Key until its final group is confirmed, then shows the encrypted mailbox list', async () => {
    expect.hasAssertions();
    const synthetic = await createRegistrationScenario('registration-success');
    const store = createRegistration(synthetic.vault);
    await render(
      <RegistrationGate
        store={started(store)}
        preview={false}>
        <ConnectedInbox />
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
        await screen.findByRole('button', { name: 'Gmail' }),
      );
    });
    await expect(
      screen.findByText('Encrypted mailbox list: alex@example.invalid.'),
    ).resolves.toBeVisible();
    const recoveryKey = shown(store, 'recoveryKey');
    const entry = screen.getByLabelText('Last four characters');
    // Confirm stays disabled until a character is entered, as the frames draw it.
    expect(
      screen.getByRole('button', { name: 'Confirm Recovery Key' }),
    ).toBeDisabled();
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
    expect(screen.getByText(recoveryKey)).toBeVisible();
    await act(async () => {
      await fireEvent.changeText(
        entry,
        // Separators and case are ignored, as in native confirmation.
        [...lastFour(recoveryKey).toLowerCase()].join(' '),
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
    expect(screen.getByText(recoveryKey)).toBeVisible();
    await act(async () => {
      await fireEvent.press(
        screen.getByRole('button', { name: 'Confirm Recovery Key' }),
      );
    });
    // Confirmed setup opens the synchronized Gmail Inbox; the account page stays reachable.
    await expect(
      screen.findByRole('button', {
        name: 'Unread. Maya Chen. Synthetic message 0. Attachment',
      }),
    ).resolves.toBeVisible();
    // iPhone's one-line subtitle names the connected mailbox beside its unread count, without
    // the last update iPad and Mac add.
    expect(
      screen.getByText(/^alex@example\.invalid · \d+ unread$/u),
    ).toBeVisible();
    await openAccount();
    await openSettings('Account & Devices');
    await expect(
      screen.findByRole('header', { name: 'Sync is on' }),
    ).resolves.toBeVisible();
    expect(screen.queryByText(recoveryKey)).toBeNull();
    await act(async () => {
      await fireEvent.press(screen.getByRole('button', { name: 'Open Inbox' }));
    });
    await expect(
      screen.findByRole('button', { name: 'Account' }),
    ).resolves.toBeVisible();
  });

  /* oxlint-enable vitest/max-expects */
  /* oxlint-disable vitest/max-expects -- One step proves each action's outcomes. */
  it('copies the Recovery Key and saves it to Files without confirming it', async () => {
    expect.hasAssertions();
    const synthetic = await createRegistrationScenario('registration-success');
    const store = createRegistration(synthetic.vault);
    const copyRecoveryKey = jest.fn().mockResolvedValue(null);
    const saveRecoveryKey = jest.fn();
    const getEnforcing =
      TurboModuleRegistry.getEnforcing.bind(TurboModuleRegistry);
    const module = jest
      .spyOn(TurboModuleRegistry, 'getEnforcing')
      .mockImplementation((name) => ({
        ...getEnforcing(name),
        copyRecoveryKey,
        saveRecoveryKey,
      }));
    try {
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
      await act(async () => {
        await fireEvent.press(
          await screen.findByRole('button', { name: 'Gmail' }),
        );
      });
      await expect(
        screen.findByRole('button', { name: 'Copy' }),
      ).resolves.toBeVisible();
      const recoveryKey = shown(store, 'recoveryKey');
      const announce = jest.mocked(AccessibilityInfo.announceForAccessibility);
      announce.mockClear();
      const press = async (name: string) => {
        await act(async () => {
          await fireEvent.press(screen.getByRole('button', { name }));
        });
      };
      await press('Copy');
      expect(copyRecoveryKey).toHaveBeenCalledWith(recoveryKey);
      const copied =
        'Recovery Key copied. It stays on this device and leaves the clipboard in 2 minutes.';
      expect(screen.getByRole('alert')).toHaveTextContent(copied);
      expect(announce).toHaveBeenCalledWith(copied);
      // A cancelled save says nothing; a saved one and a failure say so.
      saveRecoveryKey.mockResolvedValueOnce('cancelled');
      await press('Save to Files');
      expect(saveRecoveryKey).toHaveBeenCalledWith(
        'Unwired Mail Recovery Key.txt',
        `Unwired Mail Recovery Key\n\n${recoveryKey}\n`,
      );
      expect(screen.queryByRole('alert')).toBeNull();
      // A second press while the picker opens starts no second save.
      let pick: (outcome: string) => void = () => undefined;
      saveRecoveryKey.mockReturnValueOnce(
        // oxlint-disable-next-line promise/avoid-new -- Hold the picker open across a second press.
        new Promise((resolve) => {
          pick = resolve;
        }),
      );
      saveRecoveryKey.mockClear();
      await press('Save to Files');
      await press('Save to Files');
      // oxlint-disable-next-line vitest/prefer-called-once -- Jest has no toHaveBeenCalledOnce matcher.
      expect(saveRecoveryKey).toHaveBeenCalledTimes(1);
      await act(async () => {
        pick('saved');
      });
      expect(screen.getByRole('alert')).toHaveTextContent(
        'Recovery Key saved to Files.',
      );
      saveRecoveryKey.mockRejectedValueOnce(
        Object.assign(new Error('Synthetic'), { code: 'unavailable' }),
      );
      await press('Save to Files');
      expect(screen.getByRole('alert')).toHaveTextContent(
        'Saving your Recovery Key didn’t finish. Choose Save to Files to try again.',
      );
      // Neither action confirms the key: it stays shown and Confirm still needs its last four.
      expect(screen.getByText(recoveryKey)).toBeVisible();
      expect(
        screen.getByRole('button', { name: 'Confirm Recovery Key' }),
      ).toBeDisabled();
      expect(shown(store, 'recoveryKey')).toBe(recoveryKey);
    } finally {
      module.mockRestore();
    }
  });

  /* oxlint-enable vitest/max-expects */
  /* oxlint-disable vitest/max-expects -- One journey proves both devices' sides of an approval. */
  it('unlocks a new device only after a trusted device approves the code it shows', async () => {
    expect.hasAssertions();
    const synthetic = await createRegistrationScenario('registration-success');
    const trusted = createRegistration(synthetic.vault);
    // Another installation of the same Product Account.
    const other = synthetic.otherDevice();
    const added = createRegistration(other.vault);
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
    const code = shown(added, 'enrollmentCode');
    expect(screen.getByTestId('enrollment-code')).toHaveTextContent(
      code.replaceAll('-', ' '),
    );
    expect(screen.getByTestId('enrollment-code')).toHaveProp(
      'accessibilityLabel',
      code,
    );
    // On iPhone the step waits for approval by itself and keeps the Recovery Key a step away.
    expect(screen.getByText('Waiting for approval…')).toBeVisible();
    for (const name of [
      'Use Recovery Key Instead',
      english('accountRemoval.signOut'),
      english('accountRemoval.delete'),
    ]) {
      expect(screen.getByRole('button', { name })).toBeVisible();
    }
    for (const name of ['Check for Approval', 'Unlock with Recovery Key']) {
      expect(screen.queryByRole('button', { name })).toBeNull();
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
      await fireEvent.changeText(entry, `${code.slice(0, -1)}X`);
    });
    await press('Approve Device');
    expect(screen.getByRole('alert')).toHaveTextContent(/code is not valid/u);
    await act(async () => {
      await fireEvent.changeText(
        entry,
        code.toLowerCase().replaceAll('-', ' '),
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

    // The waiting device collects the approval at its next check and reads the synchronized
    // mailbox list; Gmail still needs its own grant.
    jest.useFakeTimers();
    try {
      await show(added);
      expect(screen.getByText('Waiting for approval…')).toBeVisible();
      await act(async () => {
        await jest.advanceTimersByTimeAsync(10_000);
      });
    } finally {
      jest.useRealTimers();
    }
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
    // Another installation of the same Product Account.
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

    // A new device offers the Recovery Key as its own step instead of approval, and explains that
    // losing both leaves the encrypted data locked; nothing offers to reset it.
    view = await show(added);
    await press('Continue');
    await press('Sign in with Google');
    await press('Use Recovery Key Instead');
    await expect(
      screen.findByRole('header', { name: 'Use your Recovery Key' }),
    ).resolves.toBeVisible();
    expect(screen.queryByTestId('enrollment-code')).toBeNull();
    // The way back returns to the approval step and its code.
    await press('Wait for Approval Instead');
    expect(screen.getByTestId('enrollment-code')).toBeVisible();
    expect(
      screen.queryByRole('header', { name: 'Use your Recovery Key' }),
    ).toBeNull();
    await press('Use Recovery Key Instead');
    expect(
      screen.getByText(/encrypted product data cannot be recovered/u),
    ).toBeVisible();
    expect(screen.queryByRole('button', { name: /reset/iu })).toBeNull();
    const entry = screen.getByLabelText('Recovery Key');
    await act(async () => {
      // The code this device shows for approval is no Recovery Key.
      await fireEvent.changeText(entry, shown(added, 'enrollmentCode'));
    });
    await press('Unlock with Recovery Key');
    expect(screen.getByRole('alert')).toHaveTextContent(
      /does not unlock this Unwired account/u,
    );
    expect(
      screen.getByRole('header', { name: 'Add this device' }),
    ).toBeVisible();
    await act(async () => {
      await fireEvent.changeText(
        entry,
        shown(lost, 'recoveryKey').toLowerCase().replaceAll('-', ' '),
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
    const { synthetic } = await connectedAccount();
    // Another installation of the account signs in and asks for approval with the code it shows.
    const askForApproval = async () => {
      const other = synthetic.otherDevice();
      const pending = createRegistration(other.vault);
      await pending.register('google');
      return shown(pending, 'enrollmentCode');
    };
    const store = createRegistration(synthetic.relaunch());
    await store.restoreOnce();
    await render(
      <RegistrationGate
        store={started(store)}
        preview={false}>
        <ConnectedInbox />
      </RegistrationGate>,
    );
    await openAccount();
    await openSettings('Account & Devices');
    const press = async (name: string) => {
      await act(async () => {
        await fireEvent.press(await screen.findByRole('button', { name }));
      });
    };
    const code = await askForApproval();
    await press('Check for a New Device');
    await act(async () => {
      await fireEvent.changeText(
        screen.getByLabelText('Code from the new device'),
        code,
      );
    });
    // Meanwhile another window of this Trusted Device approves that request, and a further
    // device asks.
    const elsewhere = createRegistration(synthetic.relaunch());
    await elsewhere.restore();
    await elsewhere.approveEnrollment(
      shown(elsewhere, 'enrollmentRequest'),
      code,
    );
    synthetic.sync.clock += 1;
    await askForApproval();
    await press('Approve Device');
    expect(screen.getByRole('alert')).toHaveTextContent(/no longer available/u);
    await press('Check for a New Device');
    expect(screen.getByLabelText('Code from the new device')).toHaveProp(
      'value',
      '',
    );
  });

  it("closes open Settings for the replacement Product Account's pending setup", async () => {
    expect.hasAssertions();
    const { synthetic } = await connectedAccount();
    const store = createRegistration(synthetic.relaunch());
    await render(
      <RegistrationGate
        store={started(store)}
        preview={false}>
        <ConnectedInbox />
      </RegistrationGate>,
    );
    await openAccount();
    await openSettings('Email Accounts');
    await expect(pushedSettings()).resolves.toBe('Email Accounts');
    // Foreground verification discovers another Product Account with an unconfirmed key.
    // Another window of this device signed out and signed in to another Product Account.
    const replacement = createRegistration(synthetic.relaunch());
    await replacement.restore();
    await replacement.signOut();
    await replacement.register('apple');
    await replacement.addMailbox();
    await act(async () => {
      await store.resume();
    });
    await expect(pushedSettings()).resolves.toBe('Account & Devices');
    expect(screen.getByTestId('recovery-key')).toHaveTextContent(
      shown(replacement, 'recoveryKey'),
    );
  });

  it('chooses Spam and Trash folders for an IMAP server that marks none from the All Mail notice, keeping the sheet open when saving fails and asking again for a removed folder', async () => {
    /* oxlint-disable vitest/max-expects -- One journey proves the empty choice, the menus, a failed save, inclusion and a removed folder. */
    expect.hasAssertions();
    const imap = createSyntheticImap();
    imap.deliver('INBOX', { subject: 'Kept IMAP message' });
    imap.addFolder('Sent Messages', ['sent']);
    imap.addFolder('Starred', ['flagged']);
    imap.addFolder('Other Inbox', ['inbox']);
    imap.addFolder('Bulk Mail');
    imap.addFolder('Deleted Messages');
    imap.deliver('Bulk Mail', { subject: 'Unwanted offer' });
    const { synthetic, setup } = await signedIn();
    const connection = await connectImap(setup);
    await confirmRecoveryKey(setup);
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
    const connections = createMailboxes(
      syntheticConnections({}, { [connection]: imap.native }),
      store,
    );
    await render(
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
      </RegistrationGate>,
    );
    await expect(
      screen.findByRole('button', { name: /Kept IMAP message/u }),
    ).resolves.toBeVisible();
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
    const save = () => screen.getByRole('button', { name: 'Save' });
    const choose = async (role: string, folder: string) => {
      const menu = screen.getByLabelText(role);
      const sections: ReadonlyArray<{
        items: ReadonlyArray<{
          id: string;
          title: string;
          subtitle?: string;
          disabled?: boolean;
        }>;
      }> = menu.props.sections;
      const item = sections
        .flatMap(({ items }) => items)
        .find(({ title }) => title === folder);
      await act(async () => {
        await fireEvent(menu, 'select', { nativeEvent: { id: item?.id } });
      });
      return sections.map(({ items }) =>
        // An unavailable folder is dimmed, naming any role it already holds.
        items.map(({ title, subtitle, disabled }) => [
          title,
          subtitle,
          disabled,
        ]),
      );
    };
    // Nothing is chosen for the person, and Save waits for both.
    expect(screen.getAllByText('Choose a Folder')).toHaveLength(2);
    expect(save()).toBeDisabled();
    const spamMenu = await choose('Spam', 'Bulk Mail');
    expect(save()).toBeDisabled();
    await act(async () => {
      await fireEvent.press(screen.getByRole('button', { name: 'Close' }));
    });
    // Keep the content through native dismissal, then discard unsaved picks on reopen.
    expect(
      within(
        screen.getByTestId('bottom-sheet', { includeHiddenElements: true }),
      ).getByText('Bulk Mail', { includeHiddenElements: true }),
    ).toBeDefined();
    await act(async () => {
      await fireEvent.press(
        screen.getByRole('button', { name: 'Choose Folders…' }),
      );
    });
    expect(screen.getAllByText('Choose a Folder')).toHaveLength(2);
    await choose('Spam', 'Bulk Mail');
    // A folder chosen for Spam, or holding another role, is not offered for Trash.
    const trashMenu = await choose('Trash', 'Deleted Messages');
    // Foreground verification can decline a save without publishing a failure.
    const entered = Promise.withResolvers<undefined>();
    const held = Promise.withResolvers<undefined>();
    beforeRead = () => {
      entered.resolve(undefined);
      return held.promise;
    };
    let resuming = Promise.resolve();
    await act(async () => {
      resuming = store.resume();
      await entered.promise;
    });
    try {
      await act(async () => {
        await fireEvent.press(save());
      });
    } finally {
      await act(async () => {
        held.resolve(undefined);
        await resuming;
      });
    }
    expect(screen.getByRole('button', { name: 'Save' })).toBeVisible();
    expect(
      mailboxesOf(store.getSnapshot().snapshot)[0]?.folders,
    ).toBeUndefined();
    synthetic.backend.offline = true;
    await act(async () => {
      await fireEvent.press(save());
    });
    await expect(
      screen.findByText(
        'Couldn’t save your folder choices. Check your connection and try again. Your previous folders are still in use.',
      ),
    ).resolves.toBeVisible();
    expect(
      screen.getByText('alex@example.invalid isn’t included'),
    ).toBeVisible();
    synthetic.backend.offline = false;
    await act(async () => {
      await fireEvent.press(save());
    });
    // Saved, the connection joins All Mail without its Spam.
    await waitFor(() => {
      expect(
        screen.queryByText('alex@example.invalid isn’t included'),
      ).toBeNull();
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
          ['Starred', 'Starred', true],
          ['Other Inbox', 'Inbox', true],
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
          ['Starred', 'Starred', true],
          ['Other Inbox', 'Inbox', true],
          ['Bulk Mail', 'Spam', true],
        ],
        [['Deleted Messages', undefined, false]],
      ],
      chosen: { junk: 'Bulk Mail', trash: 'Deleted Messages' },
      spam: null,
    });
    // Chosen folders removed at the server leave the connection out again, and each choice
    // waits for another folder.
    imap.removeFolder('Bulk Mail');
    imap.removeFolder('Deleted Messages');
    await act(connections.load);
    await act(async () => {
      await fireEvent.press(
        await screen.findByRole('button', { name: 'Choose Folders…' }),
      );
    });
    expect(
      screen.getByText(
        'Bulk Mail is no longer on the server. Choose another folder for Spam. This account is not included in All Mail.',
      ),
    ).toBeVisible();
    expect(screen.getAllByText('Folder unavailable')).toHaveLength(2);
    expect(save()).toBeDisabled();
    imap.addFolder('Deleted Messages');
    imap.addFolder('Replacement Spam');
    await act(connections.load);
    await choose('Spam', 'Replacement Spam');
    expect(save()).toBeEnabled();
    // A server role claimed while choosing makes that folder unavailable to Save too.
    for (const role of ['sent', 'flagged', 'inbox']) {
      imap.addFolder('Replacement Spam', [role]);
      await act(connections.load);
      expect(save()).toBeDisabled();
    }
    // A server that later marks the saved Spam folder itself shows it as its own, not a choice.
    imap.addFolder('Replacement Spam');
    imap.removeFolder('Deleted Messages');
    imap.addFolder('Bulk Mail', ['junk']);
    await act(connections.load);
    expect(screen.getByText('Marked by its server')).toBeVisible();
    expect(screen.queryByLabelText('Spam')).toBeNull();
    // The server's role replaces the unsaved pick, freeing that folder for Trash.
    const refreshedMenu = await choose('Trash', 'Replacement Spam');
    expect(refreshedMenu.flat()).toContainEqual([
      'Replacement Spam',
      undefined,
      false,
    ]);
    expect(save()).toBeEnabled();
    // A server marking several Trash folders offers no choice: picking one would expose the others.
    await act(async () => {
      await fireEvent.press(screen.getByRole('button', { name: 'Close' }));
    });
    imap.addFolder('Trash', ['trash']);
    imap.addFolder('Old Trash', ['trash']);
    await act(connections.load);
    expect(
      screen.getByText('alex@example.invalid isn’t included'),
    ).toBeVisible();
    expect(
      screen.queryByRole('button', { name: 'Choose Folders…' }),
    ).toBeNull();
  });
  /* oxlint-enable vitest/max-expects */

  it('chooses and changes Spam and Trash folders for an IMAP connection from Settings › Email Accounts, asking again for a removed folder and leaving once its server marks both', async () => {
    /* oxlint-disable vitest/max-expects -- One journey proves the needed row, saved values, removed folders and server-role eligibility. */
    expect.hasAssertions();
    const imap = createSyntheticImap();
    imap.deliver('INBOX', { subject: 'Kept IMAP message' });
    imap.addFolder('Bulk Mail');
    imap.addFolder('Deleted Messages');
    const { synthetic, setup } = await signedIn();
    const connection = await connectImap(setup);
    await confirmRecoveryKey(setup);
    const store = createRegistration(synthetic.relaunch());
    const connections = createMailboxes(
      syntheticConnections({}, { [connection]: imap.native }),
      store,
    );
    const list = { ...connections, getSnapshot: connections.getConnections };
    // Settings and the Inbox read one list, as both read the default list in the app.
    await render(
      <MailboxesContext value={list}>
        <RegistrationGate
          store={started(store)}
          preview={false}>
          <InboxProvider mailboxes={list}>
            <Shell
              onSelect={() => undefined}
              selected={undefined}
            />
          </InboxProvider>
        </RegistrationGate>
      </MailboxesContext>,
    );
    await expect(
      screen.findByRole('button', { name: /Kept IMAP message/u }),
    ).resolves.toBeVisible();
    await openAccount();
    await openSettings('Email Accounts');
    await expect(
      screen.findByRole('header', { name: 'Spam and Trash Folders' }),
    ).resolves.toBeVisible();
    const row = () => screen.getByHintText(/^(?:Choose Folders…|Change…)$/u);
    expect(row()).toHaveAccessibleName('alex@example.invalid');
    expect(row()).toHaveAccessibilityValue({
      text: 'Spam and Trash not chosen · not in All Mail',
    });
    expect(
      screen.getByText(
        'Its server doesn’t mark which folders hold Spam and Trash. Until you choose both, this account isn’t included in All Mail.',
      ),
    ).toBeVisible();
    const choose = async (role: string, folder: string) => {
      const menu = screen.getByLabelText(role);
      const sections: ReadonlyArray<{
        items: ReadonlyArray<{ id: string; title: string }>;
      }> = menu.props.sections;
      const item = sections
        .flatMap(({ items }) => items)
        .find(({ title }) => title === folder);
      await act(async () => {
        await fireEvent(menu, 'select', { nativeEvent: { id: item?.id } });
      });
    };
    await act(async () => {
      await fireEvent.press(row());
    });
    await choose('Spam', 'Bulk Mail');
    await choose('Trash', 'Deleted Messages');
    await act(async () => {
      await fireEvent.press(screen.getByRole('button', { name: 'Save' }));
    });
    // Saved, the row names the chosen folders and offers to change them.
    await waitFor(() => {
      expect(screen.getByHintText('Change…')).toBe(row());
    });
    expect(row()).toHaveAccessibilityValue({
      text: 'Spam: Bulk Mail · Trash: Deleted Messages · chosen by you',
    });
    expect(mailboxesOf(store.getSnapshot().snapshot)[0]?.folders).toStrictEqual(
      { junk: 'Bulk Mail', trash: 'Deleted Messages' },
    );
    expect(
      screen.getByText(
        'Its server doesn’t mark these folders, so you chose them. All Mail leaves out messages in Spam and Trash.',
      ),
    ).toBeVisible();
    // Change… reopens the sheet with the saved folders, ready to save again.
    await act(async () => {
      await fireEvent.press(row());
    });
    expect(screen.getByRole('button', { name: 'Save' })).toBeEnabled();
    expect(screen.getByLabelText('Spam')).toHaveAccessibilityValue({
      text: 'Bulk Mail',
    });
    expect(screen.getByLabelText('Trash')).toHaveAccessibilityValue({
      text: 'Deleted Messages',
    });
    await act(async () => {
      await fireEvent.press(screen.getByRole('button', { name: 'Close' }));
    });
    // A chosen folder removed at the server leaves the connection out of All Mail again.
    imap.removeFolder('Bulk Mail');
    await act(connections.load);
    expect(row()).toHaveAccessibilityValue({
      text: 'Spam not chosen · not in All Mail',
    });
    expect(screen.getByHintText('Choose Folders…')).toBe(row());
    // A readable All folder prevents a choice; an unselectable one does not.
    imap.addFolder('Everything', ['all']);
    await act(connections.load);
    expect(
      screen.queryByRole('header', { name: 'Spam and Trash Folders' }),
    ).toBeNull();
    imap.addFolder('Everything', ['all'], false);
    await act(connections.load);
    expect(row()).toHaveAccessibilityValue({
      text: 'Spam not chosen · not in All Mail',
    });
    // Several server-marked folders cannot be repaired by choosing just one of them.
    imap.addFolder('Junk', ['junk']);
    imap.addFolder('Old Junk', ['junk']);
    await act(connections.load);
    expect(
      screen.queryByRole('header', { name: 'Spam and Trash Folders' }),
    ).toBeNull();
    imap.removeFolder('Old Junk');
    await act(connections.load);
    expect(row()).toHaveAccessibilityValue({
      text: 'Spam: Junk · Trash: Deleted Messages · chosen by you',
    });
    // iPad's separate button retains its visible action and identifies the connection.
    const columns = jest.replaceProperty(
      jest.requireActual<{ settingsColumns: boolean }>('../src/settings.tsx'),
      'settingsColumns',
      true,
    );
    try {
      await act(connections.load);
      const change = screen.getByRole('button', {
        name: 'Change… alex@example.invalid',
      });
      await act(async () => {
        await fireEvent.press(change);
      });
      expect(screen.getByLabelText('Trash')).toHaveAccessibilityValue({
        text: 'Deleted Messages',
      });
      await act(async () => {
        await fireEvent.press(screen.getByRole('button', { name: 'Close' }));
      });
      imap.removeFolder('Junk');
      await act(connections.load);
      expect(
        screen.getByRole('button', {
          name: 'Choose Folders… alex@example.invalid',
        }),
      ).toBeVisible();
    } finally {
      columns.restore();
    }
    imap.addFolder('Junk', ['junk']);
    // Once its server marks both, the connection needs no choice and the group leaves.
    imap.addFolder('Deleted Messages', ['trash']);
    await act(connections.load);
    expect(
      screen.queryByRole('header', { name: 'Spam and Trash Folders' }),
    ).toBeNull();
  });
  /* oxlint-enable vitest/max-expects */

  /* oxlint-disable vitest/max-expects -- One journey blocks a sender, lists it and unblocks it. */
  it('blocks a sender from the reader’s sender menu after the system alert, and unblocks it in Settings › Blocked Senders', async () => {
    expect.hasAssertions();
    const { synthetic } = await connectedAccount();
    const store = createRegistration(synthetic.relaunch());
    await store.restoreOnce();
    // Blocked Sender storage on this device, which refuses the first block and the first unblock.
    const saved = { revision: 0, document: null as string | null };
    const locked = Object.assign(new Error('locked'), { code: 'locked' });
    const commit = (owner: string, revision: number, document: string) => {
      Object.assign(saved, { revision: revision + 1, document });
      return Promise.resolve({ owner, revision: saved.revision });
    };
    const blocked = createBlockedSenders(
      {
        openBlockedSenders: () =>
          Promise.resolve({
            owner: ownerOf(store.getSnapshot().snapshot),
            ...saved,
          }),
        commitBlockedSenders: jest
          .fn(commit)
          .mockRejectedValueOnce(locked)
          .mockImplementationOnce(commit)
          .mockRejectedValueOnce(locked),
      },
      store,
    );
    const gmail = createSyntheticGmail({ address: 'alex@example.invalid' });
    gmail.deliver({
      from: 'Oliver Park <Oliver@Example.invalid>',
      subject: 'Saturday, by the river?',
    });
    const mailboxes = gmailMailboxes(store, {
      [alex]: { native: gmail.native },
    });
    function Reading() {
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
      <BlockedSendersContext value={blocked}>
        <RegistrationGate
          store={started(store)}
          preview={false}>
          <Reading />
        </RegistrationGate>
      </BlockedSendersContext>,
    );
    const press = async (name: string) => {
      await act(async () => {
        await fireEvent.press(await screen.findByRole('button', { name }));
      });
    };
    await act(async () => {
      await fireEvent.press(
        await screen.findByRole('button', { name: /Oliver Park\. Saturday/u }),
      );
    });
    const sender = await screen.findByText('Oliver@Example.invalid');
    const block = async () => {
      await chooseFromMenu(sender, 'Block Sender…');
      return screen.findByRole('header', {
        name: 'Block oliver@example.invalid?',
      });
    };
    await block();
    expect({
      message: screen.getByText(
        'New mail from this address goes to Trash in your Primary Profile. The 1 message you have now stays where it is, and the sender isn’t told.',
      ),
      // The system alert places Cancel and the destructive Block Sender.
      buttons: screen
        .getAllByRole('button', { name: /^(?:Cancel|Block Sender)$/u })
        .map((button) => within(button).getByText(/./u).props.children),
    }).toStrictEqual({
      message: expect.anything(),
      buttons: ['Cancel', 'Block Sender'],
    });
    await press('Cancel');
    expect(
      screen.queryByRole('header', { name: 'Block oliver@example.invalid?' }),
    ).toBeNull();
    // The system closing the alert without a choice dismisses it, so it opens again.
    const dismissed = await block();
    const escape = dismissed.parent?.props.onAccessibilityEscape as () => void;
    await act(() => {
      escape();
    });
    expect(
      screen.queryByRole('header', { name: 'Block oliver@example.invalid?' }),
    ).toBeNull();
    // The native alert reports a button's dismissal after the button, so the confirmation's report
    // can arrive once the failure notice has replaced it; that report leaves the notice open.
    const asked = await block();
    const report = asked.parent?.props.onAccessibilityEscape as () => void;
    await press('Block Sender');
    await expect(
      screen.findByRole('header', {
        name: 'oliver@example.invalid couldn’t be blocked',
      }),
    ).resolves.toBeVisible();
    await act(() => {
      report();
    });
    expect(
      screen.getByRole('header', {
        name: 'oliver@example.invalid couldn’t be blocked',
      }),
    ).toBeVisible();
    await press('OK');
    await block();
    await press('Block Sender');
    await waitFor(async () => {
      await expect(
        blocked.blockedSenders(defaultProfile),
      ).resolves.toMatchObject([{ address: 'oliver@example.invalid' }]);
    });
    // Blocking leaves the open message in place.
    expect(screen.getByText('Oliver@Example.invalid')).toBeVisible();

    await openAccount();
    await openSettings('Blocked Senders');
    const row = await screen.findByText('oliver@example.invalid');
    expect({
      group: screen.getByText('Primary Profile').props.children,
      detail: screen.getByText(/^Blocked .+ · 0 since$/u).props.children,
      footer: screen.getByText(
        'Blocked mail goes to Trash on every device that can change these mailboxes. Unblock to get new mail in the Inbox again; mail already in Trash stays there.',
      ),
    }).toStrictEqual({
      group: 'Primary Profile',
      detail: expect.any(String),
      footer: expect.anything(),
    });
    // Edit switches the list's edit mode, and Done ends it.
    await press('Edit');
    await press('Done');
    await expect(
      screen.findByRole('button', { name: 'Edit' }),
    ).resolves.toBeVisible();
    // The row's Delete, from its swipe or edit mode, unblocks it.
    const unblock = async () => {
      await act(async () => {
        await fireEvent(row, 'accessibilityAction', {
          nativeEvent: { actionName: 'delete' },
        });
      });
    };
    await unblock();
    await expect(
      screen.findByText(
        'Still blocked. The change wasn’t saved on this device. Try again.',
      ),
    ).resolves.toBeVisible();
    await unblock();
    await expect(
      screen.findByText(
        'No Blocked Senders. Block one from the sender’s name in a message.',
      ),
    ).resolves.toBeVisible();
  });
  /* oxlint-enable vitest/max-expects */

  /* oxlint-disable vitest/max-expects -- One journey blocks a domain, lists it and unblocks it. */
  it('blocks the sender’s exact domain from the sender menu’s sheet, exempting contacts there, and unblocks it in Settings', async () => {
    expect.hasAssertions();
    const { synthetic } = await connectedAccount();
    const store = createRegistration(synthetic.relaunch());
    await store.restoreOnce();
    // Blocked Sender storage on this device, which refuses the first block.
    const saved = { revision: 0, document: null as string | null };
    const locked = Object.assign(new Error('locked'), { code: 'locked' });
    const commit = (owner: string, revision: number, document: string) => {
      Object.assign(saved, { revision: revision + 1, document });
      return Promise.resolve({ owner, revision: saved.revision });
    };
    const blocked = createBlockedSenders(
      {
        openBlockedSenders: () =>
          Promise.resolve({
            owner: ownerOf(store.getSnapshot().snapshot),
            ...saved,
          }),
        commitBlockedSenders: jest.fn(commit).mockRejectedValueOnce(locked),
      },
      store,
    );
    // Contacts already readable: one at a subdomain of the sender's domain, one at its parent.
    Object.assign(appleContacts, {
      granted: true,
      contacts: [
        {
          id: 'eva',
          fullName: 'Eva',
          emails: [
            { id: 'work', address: 'Eva@eu.mail.example.invalid' },
            { id: 'home', address: 'eva@example.invalid' },
          ],
        },
      ],
    });
    const notSaved = jest.spyOn(Alert, 'alert').mockReturnValue(undefined);
    const { requests } = appleContacts;
    const gmail = createSyntheticGmail({ address: 'alex@example.invalid' });
    gmail.deliver({
      from: 'Oliver Park <oliver@mail.example.invalid>',
      subject: 'Saturday, by the river?',
    });
    gmail.deliver({
      from: 'Weekly Picks <news@newsletters.eu.example.com>',
      subject: 'This week’s picks',
    });
    const mailboxes = gmailMailboxes(store, {
      [alex]: { native: gmail.native },
    });
    function Reading() {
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
    try {
      await render(
        <BlockedSendersContext value={blocked}>
          <RegistrationGate
            store={started(store)}
            preview={false}>
            <Reading />
          </RegistrationGate>
        </BlockedSendersContext>,
      );
      const press = async (name: string) => {
        await act(async () => {
          await fireEvent.press(await screen.findByRole('button', { name }));
        });
      };
      await act(async () => {
        await fireEvent.press(
          await screen.findByRole('button', {
            name: /Oliver Park\. Saturday/u,
          }),
        );
      });
      const sender = await screen.findByText('oliver@mail.example.invalid');
      const title = 'Block mail.example.invalid';
      const sheet = async () => {
        await chooseFromMenu(sender, 'Block Domain…');
        return screen.findByRole('header', { name: title });
      };
      await sheet();
      const choice = (name: string) =>
        screen.getByRole('button', { name }).props.accessibilityState
          ?.selected === true;
      expect({
        from: screen.getByText(
          'From “Oliver Park” <oliver@mail.example.invalid>',
        ),
        subdomains: choice('mail.example.invalid and its subdomains'),
        only: choice('mail.example.invalid only'),
        rule: screen.getByText(
          'Blocks @mail.example.invalid and every subdomain',
        ),
        keeps: screen.getByText(
          'Doesn’t block example.invalid, other domains or names that look alike',
        ),
        // Only the contact address a block of the domain would take is offered.
        exempt: screen.getByText('eva@eu.mail.example.invalid'),
        exempting: screen.getByLabelText('Contacts at This Domain').props.value,
      }).toStrictEqual({
        from: expect.anything(),
        subdomains: true,
        only: false,
        rule: expect.anything(),
        keeps: expect.anything(),
        exempt: expect.anything(),
        exempting: true,
      });
      // The domain alone leaves out the contact at its subdomain.
      await press('mail.example.invalid only');
      expect({
        rule: screen.getByText('Blocks @mail.example.invalid only'),
        keeps: screen.getByText(
          'Doesn’t block its subdomains, other domains or names that look alike',
        ),
        exemptions: screen.queryByText('Contacts at This Domain'),
      }).toStrictEqual({
        rule: expect.anything(),
        keeps: expect.anything(),
        exemptions: null,
      });
      await press('Cancel');
      expect(screen.queryByTestId('block-domain')).toBeNull();
      await expect(
        blocked.blockedDomains(defaultProfile),
      ).resolves.toStrictEqual([]);
      // Each opening starts from the frames' choices and reads Contacts again; Block waits for that
      // read, so the exemption is not lost. A refused write says so and keeps the sheet.
      const read = Promise.withResolvers<typeof appleContacts.contacts>();
      const slow = jest
        .spyOn(Contact, 'getAllDetails')
        .mockReturnValueOnce(read.promise);
      await sheet();
      expect(screen.getByRole('button', { name: title })).toBeDisabled();
      await act(async () => {
        read.resolve(appleContacts.contacts);
      });
      expect(screen.getByRole('button', { name: title })).toBeEnabled();
      slow.mockRestore();
      // A read that fails after Cancel, or in the same update, says nothing over the reader.
      await press('Cancel');
      const announce = jest.spyOn(
        AccessibilityInfo,
        'announceForAccessibility',
      );
      const late = Promise.withResolvers<typeof appleContacts.contacts>();
      const closed = jest
        .spyOn(Contact, 'getAllDetails')
        .mockReturnValueOnce(late.promise);
      await sheet();
      await act(async () => {
        const cancelling = fireEvent.press(
          screen.getByRole('button', { name: 'Cancel' }),
        );
        late.reject(new Error('unreadable'));
        await cancelling;
      });
      expect(announce).not.toHaveBeenCalled();
      closed.mockRestore();
      // Unreadable Contacts can exempt no one: the sheet says so for the chosen scope, and Block asks
      // before blocking without them. Blocking anyway exempts no one; a refused write says so and
      // keeps the sheet.
      const unreadable = () =>
        jest
          .spyOn(Contact, 'getAllDetails')
          .mockRejectedValueOnce(new Error('unreadable'));
      const warning =
        'Contacts couldn’t be read, so new mail from your contacts at mail.example.invalid and its subdomains would go to Trash too. To read them again, choose Block, then Try Again.';
      const confirm = async (button: number) => {
        await press(title);
        await act(async () => {
          notSaved.mock.lastCall?.[2]?.[button]?.onPress?.();
        });
      };
      let failing = unreadable();
      await sheet();
      await expect(screen.findByText(warning)).resolves.toBeVisible();
      expect(announce).toHaveBeenLastCalledWith(warning);
      failing.mockRestore();
      // Cancel is the confirmation's second button.
      await confirm(1);
      expect(notSaved).toHaveBeenLastCalledWith(
        'Block mail.example.invalid without exempting contacts?',
        'Contacts couldn’t be read, so new mail from your contacts at mail.example.invalid and its subdomains will go to Trash too.',
        expect.anything(),
      );
      await press('mail.example.invalid only');
      expect(
        screen.getByText(
          'Contacts couldn’t be read, so new mail from your contacts at mail.example.invalid would go to Trash too. To read them again, choose Block, then Try Again.',
        ),
      ).toBeVisible();
      await confirm(2);
      expect(notSaved).toHaveBeenCalledWith(
        'Block mail.example.invalid without exempting contacts?',
        'Contacts couldn’t be read, so new mail from your contacts at mail.example.invalid will go to Trash too.',
        [
          expect.objectContaining({ text: 'Try Again' }),
          expect.objectContaining({ text: 'Cancel', style: 'cancel' }),
          expect.objectContaining({ text: title, style: 'destructive' }),
        ],
      );
      await waitFor(() => {
        expect(notSaved).toHaveBeenLastCalledWith(
          'mail.example.invalid couldn’t be blocked',
          'The change wasn’t saved on this device. Try again.',
        );
      });
      expect(screen.getByTestId('block-domain')).toBeVisible();
      await confirm(2);
      await waitFor(() => {
        expect(screen.queryByTestId('block-domain')).toBeNull();
      });
      await expect(
        blocked.blockedDomains(defaultProfile),
      ).resolves.toMatchObject([
        { domain: 'mail.example.invalid', subdomains: false, exempt: [] },
      ]);
      // Try Again reads Contacts again and keeps the chosen scope.
      failing = unreadable();
      await sheet();
      await expect(screen.findByText(warning)).resolves.toBeVisible();
      failing.mockRestore();
      await press('mail.example.invalid only');
      await confirm(0);
      await waitFor(() => {
        expect(screen.getByRole('button', { name: title })).toBeEnabled();
      });
      expect({
        only: choice('mail.example.invalid only'),
        warning: screen.queryByText(/Contacts couldn’t be read/u),
      }).toStrictEqual({ only: true, warning: null });
      await press('mail.example.invalid and its subdomains');
      expect(screen.getByLabelText('Contacts at This Domain')).toBeVisible();
      await press(title);
      await waitFor(() => {
        expect(screen.queryByTestId('block-domain')).toBeNull();
      });
      await expect(
        blocked.blockedDomains(defaultProfile),
      ).resolves.toMatchObject([
        {
          domain: 'mail.example.invalid',
          subdomains: true,
          exempt: ['eva@eu.mail.example.invalid'],
        },
      ]);
      // Blocking never asks for Contacts access, and leaves the open message in place.
      expect(appleContacts.requests).toBe(requests);
      expect(sender).toBeVisible();
      // A domain longer than 24 characters is named by the title alone at an accessibility text
      // size, where Jest's window reports 2, and on Block too at the default size.
      await act(async () => {
        await fireEvent.press(
          await screen.findByRole('button', { name: /Weekly Picks\. This/u }),
        );
      });
      const long = 'newsletters.eu.example.com';
      const blockLabels = async () => {
        await chooseFromMenu(
          await screen.findByText(`news@${long}`),
          'Block Domain…',
        );
        await screen.findByRole('header', { name: `Block ${long}` });
        const labels = ['Block', `Block ${long}`].filter(
          (name) => screen.queryByRole('button', { name }) !== null,
        );
        await press('Cancel');
        return labels;
      };
      const window = Dimensions.get('window');
      const accessible = await blockLabels();
      await act(async () => {
        Dimensions.set({ window: { ...window, fontScale: 1 } });
      });
      try {
        expect({ accessible, default: await blockLabels() }).toStrictEqual({
          accessible: ['Block'],
          default: [`Block ${long}`],
        });
      } finally {
        await act(async () => {
          Dimensions.set({ window });
        });
      }

      await openAccount();
      await openSettings('Blocked Senders');
      const row = await screen.findByText('mail.example.invalid');
      expect({
        group: screen.getByText('Primary Profile').props.children,
        domains: screen.getByText('Domains').props.children,
        detail: screen.getByText('With subdomains · 1 exemption').props
          .children,
      }).toStrictEqual({
        group: 'Primary Profile',
        domains: 'Domains',
        detail: 'With subdomains · 1 exemption',
      });
      // Unblocking moves nothing back.
      await act(async () => {
        await fireEvent(row, 'accessibilityAction', {
          nativeEvent: { actionName: 'delete' },
        });
      });
      await expect(
        screen.findByText(
          'No Blocked Senders. Block one from the sender’s name in a message.',
        ),
      ).resolves.toBeVisible();
    } finally {
      notSaved.mockRestore();
      Object.assign(appleContacts, { granted: false, contacts: [] });
    }
  });
  /* oxlint-enable vitest/max-expects */

  it('says Blocked Senders couldn’t load when storage refuses, and reads them again on Try Again', async () => {
    expect.hasAssertions();
    const { synthetic } = await connectedAccount();
    const store = createRegistration(synthetic.relaunch());
    await store.restoreOnce();
    const locked = Object.assign(new Error('locked'), { code: 'locked' });
    const blocked = createBlockedSenders(
      {
        openBlockedSenders: jest
          .fn(() =>
            Promise.resolve({
              owner: ownerOf(store.getSnapshot().snapshot),
              revision: 0,
              document: null,
            }),
          )
          .mockRejectedValueOnce(locked),
        commitBlockedSenders: () => Promise.reject(locked),
      },
      store,
    );
    await render(
      <BlockedSendersContext value={blocked}>
        <RegistrationGate
          store={started(store)}
          preview={false}>
          <ConnectedInbox />
        </RegistrationGate>
      </BlockedSendersContext>,
    );
    await openAccount();
    await openSettings('Blocked Senders');
    await expect(
      screen.findByRole('header', { name: 'Couldn’t Load Blocked Senders' }),
    ).resolves.toBeVisible();
    expect(
      screen.getByText('Nothing was changed. Try again in a moment.'),
    ).toBeVisible();
    await act(async () => {
      await fireEvent.press(screen.getByRole('button', { name: 'Try Again' }));
    });
    await expect(
      screen.findByText(
        'No Blocked Senders. Block one from the sender’s name in a message.',
      ),
    ).resolves.toBeVisible();
  });

  it('keeps a mailbox’s New Mail Notifications off when Product Sync cannot save them, and links denied permission to the system', async () => {
    expect.hasAssertions();
    const { synthetic } = await connectedAccount();
    const store = createRegistration(synthetic.relaunch());
    await connectImap(store, { address: 'alex@icloud.example.invalid' });
    const device = {
      authorization: 'denied',
      previews: false,
      badge: 'off',
      sound: 'default',
    };
    const native: string[] = [];
    const notifications = createNotifications(
      {
        notificationSettings: () => Promise.resolve({ ...device }),
        requestNotifications: () => Promise.resolve({ ...device }),
        setNotificationPreviews: (previews) => {
          device.previews = previews;
          return Promise.resolve({ ...device });
        },
        setNotificationBadge: (badge) => {
          device.badge = badge;
          return Promise.resolve({ ...device });
        },
        setNotificationSound: (sound) => {
          device.sound = sound;
          return Promise.resolve({ ...device });
        },
        setNotificationProfile: () => Promise.resolve({ ...device }),
        setBadgeCount: () => Promise.resolve(null),
        openNotificationSettings: () => {
          native.push('system settings');
          return Promise.resolve(null);
        },
        postNotifications: () => Promise.resolve(null),
      },
      () => english,
    );
    await render(
      <NotificationsContext value={notifications}>
        <RegistrationGate
          store={started(store)}
          preview={false}>
          <ConnectedInbox />
        </RegistrationGate>
      </NotificationsContext>,
    );
    await openAccount();
    await openSettings('Notifications');
    await expect(screen.findByText('Open Settings…')).resolves.toBeVisible();
    await openSettings('Open Settings…');
    const previews = screen.getByRole('switch', {
      name: 'Show Sender and Subject',
    });
    await act(async () => {
      await fireEvent(previews, 'valueChange', true);
    });
    synthetic.backend.offline = true;
    await act(async () => {
      await fireEvent(
        screen.getByRole('switch', { name: 'Gmail · alex@example.invalid' }),
        'valueChange',
        true,
      );
    });
    await expect(
      screen.findByText(
        'Notifications for this account weren’t changed. Check your connection and try again.',
      ),
    ).resolves.toBeVisible();
    expect({
      native,
      previews: screen.getByRole('switch', { name: 'Show Sender and Subject' })
        .props.value,
      mailbox: screen.getByRole('switch', {
        name: 'Gmail · alex@example.invalid',
      }).props.value,
      // Every provider has its own switch.
      imap: screen.getByRole('switch', {
        name: 'IMAP · alex@icloud.example.invalid',
      }).props.value,
    }).toStrictEqual({
      native: ['system settings'],
      previews: true,
      mailbox: false,
      imap: false,
    });
  });

  it('keeps the saved App Icon Badge and New Mail Sound choices, dimmed, while notifications are denied and saves new ones once they are allowed', async () => {
    expect.hasAssertions();
    const { synthetic } = await connectedAccount();
    const store = createRegistration(synthetic.relaunch());
    // Unread in Inbox was chosen on this device before notifications were turned off.
    const device = {
      authorization: 'denied',
      previews: false,
      badge: 'inbox',
      sound: 'default',
    };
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
        setNotificationProfile: () => Promise.resolve({ ...device }),
        setBadgeCount: () => Promise.resolve(null),
        openNotificationSettings: () => Promise.resolve(null),
        postNotifications: () => Promise.resolve(null),
      },
      () => english,
    );
    await render(
      <NotificationsContext value={notifications}>
        <RegistrationGate
          store={started(store)}
          preview={false}>
          <ConnectedInbox />
        </RegistrationGate>
      </NotificationsContext>,
    );
    await openAccount();
    await openSettings('Notifications');
    const badge = () => screen.getByLabelText(/^App Icon Badge: /u);
    const sound = () => screen.getByLabelText(/^New Mail Sound: /u);
    const choose = async (
      popUp: () => ReturnType<typeof screen.getByLabelText>,
      choice: string,
    ) => {
      const item = popUp()
        .props.sections.flatMap(
          ({
            items,
          }: {
            items: ReadonlyArray<{ id: string; title: string }>;
          }) => items,
        )
        .find(({ title }: { title: string }) => title === choice);
      await act(() => {
        fireEvent(popUp(), 'select', { nativeEvent: { id: item.id } });
      });
    };
    await screen.findByText(
      'Your choices are kept and apply as soon as notifications are allowed.',
    );
    const denied = [badge(), sound()].map(({ props }) => ({
      disabled: props.accessibilityState?.disabled,
      label: props.accessibilityLabel,
    }));
    // The person allows notifications in the system's settings and comes back.
    device.authorization = 'authorized';
    await act(() => notifications.load());
    await choose(badge, 'Off');
    await choose(sound, 'None');
    expect({
      denied,
      allowed: [badge(), sound()].map(({ props }) => ({
        disabled: props.accessibilityState?.disabled,
        label: props.accessibilityLabel,
      })),
      saved: { badge: device.badge, sound: device.sound },
      footer:
        screen.queryByText(
          'Counts unread mail in Inbox. Sounds play only for notifications that are shown.',
        ) !== null,
    }).toStrictEqual({
      denied: [
        { disabled: true, label: 'App Icon Badge: Unread in Inbox' },
        { disabled: true, label: 'New Mail Sound: Default' },
      ],
      allowed: [
        { disabled: false, label: 'App Icon Badge: Off' },
        { disabled: false, label: 'New Mail Sound: None' },
      ],
      saved: { badge: 'off', sound: 'none' },
      footer: true,
    });
  });

  it('switches a Profile’s Badge and sound on this device, and hides the switches until notifications are allowed', async () => {
    expect.hasAssertions();
    const { synthetic } = await connectedAccount();
    const store = createRegistration(synthetic.relaunch());
    const device = {
      authorization: 'undetermined',
      previews: false,
      badge: 'inbox',
      sound: 'default',
      badgeSoundOff: [] as readonly string[],
    };
    const owners: string[] = [];
    const notifications = createNotifications(
      {
        notificationSettings: () => Promise.resolve({ ...device }),
        requestNotifications: () => Promise.resolve({ ...device }),
        setNotificationPreviews: () => Promise.resolve({ ...device }),
        setNotificationBadge: () => Promise.resolve({ ...device }),
        setNotificationSound: () => Promise.resolve({ ...device }),
        // Only turning a switch off is exercised here.
        setNotificationProfile: (owner, profile) => {
          owners.push(owner);
          device.badgeSoundOff = [...device.badgeSoundOff, profile];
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
        <RegistrationGate
          store={started(store)}
          preview={false}>
          <ConnectedInbox />
        </RegistrationGate>
      </NotificationsContext>,
    );
    await openAccount();
    await openSettings('Notifications');
    const primary = () =>
      screen.getByRole('switch', {
        name: 'Badge and sound for Primary Profile',
      });
    // Not yet asked for permission, the group is hidden.
    await expect(screen.findByText('Allow…')).resolves.toBeVisible();
    const undetermined = screen.queryByText('Profiles');
    device.authorization = 'authorized';
    await act(() => notifications.load());
    await expect(screen.findByText('Profiles')).resolves.toBeVisible();
    const shown = {
      on: primary().props.value,
      detail: screen.getByText('Badge and sound') !== null,
    };
    await act(async () => {
      await fireEvent(primary(), 'valueChange', false);
    });
    const off = {
      value: primary().props.value,
      saved: device.badgeSoundOff,
      owners,
    };
    // Denied in the system's settings, the group is hidden and the choice is kept.
    device.authorization = 'denied';
    await act(() => notifications.load());
    const denied = screen.queryByText('Profiles');
    device.authorization = 'authorized';
    await act(() => notifications.load());
    expect({
      undetermined,
      shown,
      off,
      denied,
      allowedAgain: primary().props.value,
    }).toStrictEqual({
      undetermined: null,
      shown: { on: true, detail: true },
      off: {
        value: false,
        saved: ['default'],
        owners: ['account-synthetic-product-subject'],
      },
      denied: null,
      allowedAgain: false,
    });
  });

  /* oxlint-disable vitest/max-expects -- One journey edits, refuses, relaunches and clears a signature. */
  it('edits each Sending Identity’s signature in Settings through Product Sync', async () => {
    expect.hasAssertions();
    const { synthetic } = await connectedAccount();
    const setup = createRegistration(synthetic.relaunch());
    await connectImap(setup, { address: 'other@example.invalid' });
    await connectImap(setup, {
      address: 'receiving@example.invalid',
      username: 'receiving',
    });
    // A manual server connected before SMTP existed receives only.
    delete synthetic.device.record?.connections.find(
      ({ address }) => address === 'receiving@example.invalid',
    )?.smtp;
    const store = createRegistration(synthetic.relaunch());
    const signatures = (snapshot = store.getSnapshot().snapshot) =>
      mailboxesOf(snapshot).map(({ address, signature }) => [
        address,
        signature,
      ]);
    await render(
      <RegistrationGate
        store={started(store)}
        preview={false}>
        <ConnectedInbox />
      </RegistrationGate>,
    );
    await openAccount();
    await openSettings('Signatures');
    await expect(pushedSettings()).resolves.toBe('Signatures');
    const row = (address: string) =>
      screen.getByRole('button', { name: address });
    expect(row('alex@example.invalid')).toHaveAccessibilityValue({
      text: 'None',
    });
    expect(row('other@example.invalid')).toHaveAccessibilityValue({
      text: 'None',
    });
    // A receive-only connection has no Sending Identity to sign.
    expect(
      screen.queryByRole('button', { name: 'receiving@example.invalid' }),
    ).toBeNull();
    expect(row('alex@example.invalid')).toBeSelected();
    const editor = () =>
      screen.getByLabelText('Signature for alex@example.invalid');
    const type = async (text: string) => {
      await fireEvent(editor(), 'focus');
      await fireEvent.changeText(editor(), text);
    };
    const leave = async () => {
      await act(async () => {
        await fireEvent(editor(), 'blur');
      });
    };

    // Bold stores the signature at once, though the editor keeps focus; the other identities
    // keep none.
    await type('Alex Example');
    await fireEvent(editor(), 'selectionChange', {
      nativeEvent: { selection: { start: 0, end: 4 } },
    });
    await fireEvent.press(screen.getByRole('button', { name: 'Bold' }));
    const signed = [
      {
        kind: 'paragraph',
        spans: [{ text: 'Alex', marks: ['bold'] }, { text: ' Example' }],
      },
    ];
    await waitFor(() => {
      expect(signatures()[0]).toStrictEqual(['alex@example.invalid', signed]);
    });
    await leave();
    await waitFor(() => {
      expect(signatures()).toStrictEqual([
        ['alex@example.invalid', signed],
        ['other@example.invalid', undefined],
        ['receiving@example.invalid', undefined],
      ]);
    });
    expect(row('alex@example.invalid')).toHaveAccessibilityValue({
      text: 'Alex Example',
    });
    const relaunched = createRegistration(synthetic.relaunch());
    await relaunched.restore();
    expect(signatures(relaunched.getSnapshot().snapshot)).toStrictEqual(
      signatures(),
    );

    // A signature another device stores closes a Link Editor opened on the replaced text.
    await fireEvent(editor(), 'selectionChange', {
      nativeEvent: { selection: { start: 0, end: 4 } },
    });
    await fireEvent.press(screen.getByRole('button', { name: 'Add Link' }));
    expect(screen.getByLabelText('Link')).toBeVisible();
    await act(async () => {
      await store.chooseSignature(
        mailboxesOf(store.getSnapshot().snapshot)[0]!.id,
        [{ kind: 'paragraph', spans: [{ text: 'Dr. Alex Example' }] }],
      );
    });
    expect(screen.queryByLabelText('Link')).toBeNull();
    // So does one stored while the editor has focus, once opening the Link Editor leaves it.
    await fireEvent(editor(), 'focus');
    await fireEvent(editor(), 'selectionChange', {
      nativeEvent: { selection: { start: 0, end: 4 } },
    });
    await act(async () => {
      await store.chooseSignature(
        mailboxesOf(store.getSnapshot().snapshot)[0]!.id,
        [{ kind: 'paragraph', spans: [{ text: 'Prof. Alex Example' }] }],
      );
    });
    await fireEvent.press(screen.getByRole('button', { name: 'Add Link' }));
    expect(screen.getByLabelText('Link')).toBeVisible();
    await leave();
    expect(within(editor()).getByText('Prof. Alex Example')).toBeVisible();
    expect(screen.queryByLabelText('Link')).toBeNull();

    // Leaving without an edit keeps a signature stored meanwhile, as by another device.
    const elsewhere = [
      { kind: 'paragraph', spans: [{ text: 'Elsewhere' }] },
    ] as const;
    await fireEvent(editor(), 'focus');
    await act(async () => {
      await store.chooseSignature(
        mailboxesOf(store.getSnapshot().snapshot)[0]!.id,
        elsewhere,
      );
    });
    await leave();
    expect(signatures()[0]).toStrictEqual(['alex@example.invalid', elsewhere]);
    expect(within(editor()).getByText('Elsewhere')).toBeVisible();
    await type('Alex Example');
    await fireEvent(editor(), 'selectionChange', {
      nativeEvent: { selection: { start: 0, end: 4 } },
    });
    await fireEvent.press(screen.getByRole('button', { name: 'Bold' }));
    await leave();
    await waitFor(() => {
      expect(signatures()[0]).toStrictEqual(['alex@example.invalid', signed]);
    });

    // A save that stores nothing, as when authentication is cancelled, shows the stored one.
    jest.spyOn(store, 'chooseSignature').mockResolvedValueOnce(undefined);
    await type('Cancelled');
    await leave();
    expect(within(editor()).getByText('Alex')).toBeVisible();
    expect(within(editor()).queryByText('Cancelled')).toBeNull();

    // A refused edit keeps the stored signature, shows it again and says so in the row; VoiceOver
    // reads it as the row's hint.
    synthetic.backend.offline = true;
    await type('Offline');
    await leave();
    await waitFor(() => {
      expect(
        screen.getByRole('button', { name: 'alex@example.invalid' }),
      ).toHaveProp(
        'accessibilityHint',
        'Your signature change wasn’t saved. Check your connection and try again.',
      );
    });
    expect(within(editor()).getByText('Alex')).toBeVisible();
    expect(signatures()[0]).toStrictEqual(['alex@example.invalid', signed]);
    // A refused Delete shows the stored signature again, though the editor keeps focus.
    await fireEvent(editor(), 'focus');
    await act(async () => {
      await fireEvent.press(screen.getByRole('button', { name: 'Delete' }));
    });
    expect(within(editor()).getByText('Alex')).toBeVisible();
    // After a refused format change, leaving without an edit keeps a signature stored meanwhile.
    await fireEvent(editor(), 'selectionChange', {
      nativeEvent: { selection: { start: 0, end: 4 } },
    });
    await act(async () => {
      await fireEvent.press(screen.getByRole('button', { name: 'Italic' }));
    });
    synthetic.backend.offline = false;
    const meanwhile = [
      { kind: 'paragraph', spans: [{ text: 'Alex Meanwhile' }] },
    ] as const;
    await act(async () => {
      await store.chooseSignature(
        mailboxesOf(store.getSnapshot().snapshot)[0]!.id,
        meanwhile,
      );
    });
    await leave();
    expect(signatures()[0]).toStrictEqual(['alex@example.invalid', meanwhile]);
    expect(within(editor()).getByText('Alex Meanwhile')).toBeVisible();

    // Emptying the editor clears the signature, and so does Delete.
    await type('');
    await leave();
    await waitFor(() => {
      expect(signatures()[0]).toStrictEqual([
        'alex@example.invalid',
        undefined,
      ]);
    });
    await type('Alex');
    await leave();
    await waitFor(() => {
      expect(row('alex@example.invalid')).toHaveAccessibilityValue({
        text: 'Alex',
      });
    });
    await act(async () => {
      await fireEvent.press(screen.getByRole('button', { name: 'Delete' }));
    });
    await waitFor(() => {
      expect(row('alex@example.invalid')).toHaveAccessibilityValue({
        text: 'None',
      });
    });
    expect(signatures()[0]).toStrictEqual(['alex@example.invalid', undefined]);

    // Closing Settings after another Product Account replaced this one stores nothing, though
    // it can hold the same mailbox under the same connection.
    await type('Replaced');
    const choose = jest.spyOn(store, 'chooseSignature');
    choose.mockClear();
    const current = store.getSnapshot();
    const replacement = {
      ...current.snapshot,
      productAccountId: 'replacement',
    };
    jest
      .spyOn(store, 'getSnapshot')
      .mockReturnValue({ ...current, snapshot: replacement });
    await screen.unmount();
    expect(choose).not.toHaveBeenCalled();
  }); /* oxlint-enable vitest/max-expects */

  // #2934: verification that starts while a signature is typed, as on activation, keeps the
  // editor's focus and keys.
  it('keeps typing a signature while the account is verified', async () => {
    expect.hasAssertions();
    const { synthetic } = await connectedAccount();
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
    await render(
      <RegistrationGate
        store={started(store)}
        preview={false}>
        <ConnectedInbox />
      </RegistrationGate>,
    );
    await openAccount();
    await openSettings('Signatures');
    const editor = () =>
      screen.getByLabelText('Signature for alex@example.invalid');
    await fireEvent(editor(), 'focus');
    await fireEvent.changeText(editor(), 'Alex');
    const entered = Promise.withResolvers<undefined>();
    const held = Promise.withResolvers<undefined>();
    beforeRead = () => {
      entered.resolve(undefined);
      return held.promise;
    };
    let resuming = Promise.resolve();
    await act(async () => {
      resuming = store.resume();
      await entered.promise;
    });
    try {
      expect(store.getSnapshot().busy).toBe(true);
      await fireEvent.changeText(editor(), 'Alex Example');
      expect(within(editor()).getByText('Alex Example')).toBeVisible();
    } finally {
      await act(async () => {
        held.resolve(undefined);
        await resuming;
      });
    }
    await act(async () => {
      await fireEvent(editor(), 'blur');
    });
    await waitFor(() => {
      expect(
        screen.getByRole('button', { name: 'alex@example.invalid' }),
      ).toHaveAccessibilityValue({ text: 'Alex Example' });
    });
  });

  // Typing goes on while a signature save is pending: a refused save keeps the newer text, and a
  // later clear, even from an editor opened again, waits for the earlier save.
  it('keeps signature edits made while an earlier save is pending', async () => {
    expect.hasAssertions();
    const { synthetic } = await connectedAccount();
    await connectImap(createRegistration(synthetic.relaunch()), {
      address: 'other@example.invalid',
    });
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
    await render(
      <RegistrationGate
        store={started(store)}
        preview={false}>
        <ConnectedInbox />
      </RegistrationGate>,
    );
    await openAccount();
    await openSettings('Signatures');
    const editor = () =>
      screen.getByLabelText('Signature for alex@example.invalid');
    const row = (address = 'alex@example.invalid') =>
      screen.getByRole('button', { name: address });
    // Holds the next save inside the store until resolved.
    const hold = () => {
      const held = Promise.withResolvers<undefined>();
      beforeRead = async () => {
        await held.promise;
      };
      return held;
    };

    // A refused Bold keeps the text typed after it.
    await fireEvent(editor(), 'focus');
    await fireEvent.changeText(editor(), 'Alex');
    await fireEvent(editor(), 'selectionChange', {
      nativeEvent: { selection: { start: 0, end: 4 } },
    });
    synthetic.backend.offline = true;
    const bold = hold();
    await fireEvent.press(screen.getByRole('button', { name: 'Bold' }));
    await fireEvent.changeText(editor(), 'Alex Example');
    await act(async () => {
      bold.resolve(undefined);
    });
    await waitFor(() => {
      expect(store.getSnapshot().signatureFailure).toBeDefined();
    });
    expect(within(editor()).getByText('Alex Example')).toBeVisible();
    synthetic.backend.offline = false;
    const typed = hold();
    await act(async () => {
      await fireEvent(editor(), 'blur');
    });

    // A clear made before that save finishes still clears the signature.
    await fireEvent(editor(), 'focus');
    await fireEvent.changeText(editor(), '');
    await act(async () => {
      await fireEvent(editor(), 'blur');
    });
    await act(async () => {
      typed.resolve(undefined);
    });
    await waitFor(() => {
      expect(row()).toHaveAccessibilityValue({ text: 'None' });
    });

    // Saves keep their order when the editor is opened again for another identity and back.
    const first = hold();
    const enter = async (text: string) => {
      await fireEvent(editor(), 'focus');
      await fireEvent.changeText(editor(), text);
      await act(async () => {
        await fireEvent(editor(), 'blur');
      });
    };
    await enter('Alex');
    await enter('Alex Example');
    await fireEvent.press(row('other@example.invalid'));
    await fireEvent.press(row());
    await enter('Pat');
    await act(async () => {
      first.resolve(undefined);
    });
    await waitFor(() => {
      expect(row()).toHaveAccessibilityValue({ text: 'Pat' });
    });

    // An earlier save finishing leaves the text a later save still holds in the editor.
    const earlier = hold();
    await enter('Pat Example');
    const later = Promise.withResolvers<undefined>();
    const choose = store.chooseSignature.bind(store);
    // Later saves reach the store in order once released.
    jest.spyOn(store, 'chooseSignature').mockImplementation(async (...save) => {
      await later.promise;
      return choose(...save);
    });
    await enter('Pat Example Ltd');
    await act(async () => {
      earlier.resolve(undefined);
    });
    await waitFor(() => {
      expect(row()).toHaveAccessibilityValue({ text: 'Pat Example' });
    });
    expect(within(editor()).getByText('Pat Example Ltd')).toBeVisible();
    // Leaving without an edit, or opening the editor again, keeps showing that text.
    await fireEvent(editor(), 'focus');
    await act(async () => {
      await fireEvent(editor(), 'blur');
    });
    expect(within(editor()).getByText('Pat Example Ltd')).toBeVisible();
    await fireEvent.press(row('other@example.invalid'));
    await fireEvent.press(row());
    expect(within(editor()).getByText('Pat Example Ltd')).toBeVisible();
    await enter('Pat Example Ltd USA');
    await act(async () => {
      later.resolve(undefined);
    });
    await waitFor(() => {
      expect(row()).toHaveAccessibilityValue({ text: 'Pat Example Ltd USA' });
    });
  });

  it('opens Settings over the Inbox, which keeps its state for the way back, and closes it on sign-out', async () => {
    expect.hasAssertions();
    const { synthetic } = await connectedAccount();
    const store = createRegistration(synthetic.relaunch());
    // Stands in for the Inbox's own state, such as an unfinished Draft.
    function Draft() {
      const [text, setText] = useState('');
      return (
        <TextInput
          accessibilityLabel="Draft"
          value={text}
          onChangeText={setText}
        />
      );
    }
    await render(
      <RegistrationGate
        store={started(store)}
        preview={false}>
        <ConnectedInbox />
        <Draft />
      </RegistrationGate>,
    );
    await fireEvent.changeText(
      await screen.findByLabelText('Draft'),
      'Unfinished',
    );
    await openAccount();
    await openSettings('Email Accounts');
    // The covered Inbox stays mounted but leaves the accessibility tree to Settings.
    expect({
      settings: await pushedSettings(),
      covered: screen.queryByLabelText('Draft'),
      kept: screen.getByLabelText('Draft', { includeHiddenElements: true })
        .props.value,
    }).toStrictEqual({
      settings: 'Email Accounts',
      covered: null,
      kept: 'Unfinished',
    });
    // UIKit's completed edge-back removes the same presentation and restores its kept Inbox.
    await fireEvent(screen.getByTestId('settings-screen'), 'dismissed', {
      nativeEvent: { dismissCount: 1 },
    });
    const afterNativeBack = screen.getByLabelText('Draft').props.value;
    await openAccount();
    await openSettings('Email Accounts');
    await backToSettings();
    await act(async () => {
      await fireEvent.press(screen.getByRole('button', { name: 'Open Inbox' }));
    });
    expect({
      afterNativeBack,
      afterReturn: screen.getByLabelText('Draft').props.value,
    }).toStrictEqual({
      afterNativeBack: 'Unfinished',
      afterReturn: 'Unfinished',
    });
    expect(screen.queryByRole('header', { name: 'Settings' })).toBeNull();
    // Signing out closes Settings, and signing in again opens the Inbox without it.
    const recoveryKey = String(synthetic.device.productSync.vault?.recoveryKey);
    await openAccount();
    await act(async () => {
      await store.signOut();
    });
    await act(async () => {
      await store.register('google');
      await store.recoverWithRecoveryKey(recoveryKey);
      await store.addMailbox();
    });
    await expect(
      screen.findByRole('button', { name: 'Account' }),
    ).resolves.toBeVisible();
    expect(screen.queryByRole('button', { name: 'Open Inbox' })).toBeNull();
  });

  it.each([
    [
      'configured',
      async () => {
        const { synthetic } = await connectedAccount();
        return synthetic;
      },
      { role: 'button', name: 'Account' },
    ],
    [
      'new',
      () => createRegistrationScenario('registration-success'),
      { role: 'header', name: 'Your mail,\non your devices.' },
    ],
  ] as const)(
    'shows only launch progress until it reads a %s installation, then its destination (#1070)',
    async (_installation, installation, destination) => {
      expect.hasAssertions();
      const synthetic = await installation();
      const vault = synthetic.relaunch();
      const read = Promise.withResolvers<undefined>();
      await render(
        <RegistrationGate
          store={started(
            createRegistration({
              ...vault,
              registration: async () => {
                await read.promise;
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
      // Hidden Welcome controls retain their layout without admitting keyboard actions.
      for (const name of ['Continue', 'Privacy & Data']) {
        expect(
          screen.getByRole('button', { name, includeHiddenElements: true }),
        ).toBeDisabled();
      }
      await act(async () => {
        read.resolve(undefined);
        await read.promise;
      });
      await expect(
        screen.findByRole(destination.role, { name: destination.name }),
      ).resolves.toBeVisible();
    },
  );

  it('shows a locked state instead of onboarding after a locked launch and restores the account once active', async () => {
    expect.hasAssertions();
    const listenersBeforeRender = jest.mocked(AppState.addEventListener).mock
      .calls.length;
    const { synthetic, setup } = await signedIn();
    await setup.addMailbox();
    const vault = synthetic.relaunch();
    let read: () => Promise<unknown> = () =>
      Promise.reject(Object.assign(new Error('locked'), { code: 'locked' }));
    await render(
      <RegistrationGate
        store={started(
          createRegistration({ ...vault, registration: () => read() }),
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
    read = vault.registration;
    // The React Native Jest preset records AppState listeners on its mock.
    await act(async () => {
      for (const [, activate] of jest
        .mocked(AppState.addEventListener)
        .mock.calls.slice(listenersBeforeRender)) {
        activate('active');
      }
      await Promise.resolve();
    });
    await expect(pushedSettings()).resolves.toBe('Account & Devices');
    // Google refuses the saved sign-in, so the account cannot be verified.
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
    expect(screen.queryByTestId('settings-destination')).toBeNull();
  });

  // Mocked journey: the deterministic Mock Mail Session stands in for native preparation and
  // activation; native and Convex evidence of the protocol is separate.
  /* oxlint-disable vitest/max-expects -- One journey proves the explanation, cancellation, renewal and removal. */
  it('discards a device-removal confirmation when its registration snapshot changes', async () => {
    expect.hasAssertions();
    const { synthetic, setup } = await signedIn('registration-revocation');
    await confirmRecoveryKey(setup);
    const store = createRegistration(synthetic.relaunch());
    const view = await render(
      <RegistrationGate
        store={started(store)}
        preview={false}>
        {null}
      </RegistrationGate>,
    );
    const { name } = syntheticTrustedDevice;
    const remove = english('revocation.remove', { name });
    await openDevice(name);
    await act(async () => {
      await fireEvent.press(screen.getByRole('button', { name: remove }));
    });
    expect(screen.getByTestId('device-removal-confirmation')).toBeVisible();
    const before = store.getSnapshot();
    await act(async () => {
      await store.restore();
    });
    expect(store.getSnapshot()).not.toBe(before);
    expect(screen.queryByTestId('device-removal-confirmation')).toBeNull();
    expect(screen.queryByTestId('revocation-recovery-key')).toBeNull();
    expect(screen.getByRole('button', { name: remove })).toBeVisible();
    await view.unmount();
  });

  it('opens a Trusted Device from Account & Devices and returns to its selected row', async () => {
    expect.hasAssertions();
    const { synthetic, setup } = await signedIn('registration-revocation');
    await setup.addMailbox('gmail');
    await confirmRecoveryKey(setup);
    const view = await render(
      <RegistrationGate
        store={started(createRegistration(synthetic.relaunch()))}
        preview={false}>
        <ConnectedInbox />
      </RegistrationGate>,
    );
    await openAccount();
    await openSettings('Account & Devices');
    const { name } = syntheticTrustedDevice;
    const row = { name: new RegExp(`^${name}, `, 'u') };
    const dismiss = (dismissCount: number) =>
      act(async () => {
        await fireEvent(
          screen.getByTestId('trusted-device-detail'),
          'dismissed',
          { nativeEvent: { dismissCount } },
        );
      });
    await openDevice(name);
    expect(
      screen.getByRole('button', {
        name: english('revocation.remove', { name }),
      }),
    ).toBeVisible();
    await dismiss(1);
    expect(screen.queryByTestId('trusted-device-detail')).toBeNull();
    expect(screen.getByRole('button', row)).toBeSelected();
    // Back past Account & Devices leaves the list of destinations, which forgets the row.
    await openDevice(name);
    await dismiss(2);
    expect(screen.queryByTestId('settings-destination')).toBeNull();
    await openSettings('Account & Devices');
    expect(screen.getByRole('button', row)).not.toBeSelected();
    await view.unmount();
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
    const recoveryKey = shown(store, 'recoveryKey');
    await act(async () => {
      await fireEvent.changeText(
        screen.getByLabelText('Last four characters'),
        lastFour(recoveryKey),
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
    const { name } = syntheticTrustedDevice;
    const row = { name: `${name}, ${added}` };
    expect(screen.getByRole('button', row)).toBeVisible();
    const remove = english('revocation.remove', { name });
    const entry = english('revocation.label');
    const proposal = english('revocation.proposal', { name });
    await openDevice(name);
    const addedFact = `${english('revocation.addedLabel')}, ${new Intl.DateTimeFormat(
      'en',
      { dateStyle: 'medium' },
    ).format(syntheticTrustedDevice.registeredAt)}`;
    const prepare = async () => {
      // The first press only explains what removal does and cannot do.
      await act(async () => {
        await fireEvent.press(screen.getByRole('button', { name: remove }));
      });
      const dialog = within(screen.getByTestId('device-removal-confirmation'));
      expect(
        dialog.getByRole('header', {
          name: english('revocation.confirmTitle', { name }),
        }),
      ).toBeVisible();
      expect(
        dialog.getByText(english('revocation.confirmPhone', { name })),
      ).toBeVisible();
      expect(
        dialog.getByRole('button', { name: english('revocation.cancel') }),
      ).toBeVisible();
      await act(async () => {
        await fireEvent.press(dialog.getByRole('button', { name: remove }));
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
    // Each failed step names itself and the button to choose again, and keeps the detail or proposal.
    const failed = (text: string) => {
      expect(screen.getByRole('alert')).toHaveTextContent(text);
      expect(announce).toHaveBeenLastCalledWith(text);
    };
    // Closing the detail moves an outcome without announcing it again.
    const moved = async (text: string) => {
      announce.mockClear();
      await act(async () => {
        await fireEvent(
          screen.getByTestId('trusted-device-detail'),
          'dismissed',
          { nativeEvent: { dismissCount: 1 } },
        );
      });
      expect(screen.getByRole('alert')).toHaveTextContent(text);
      expect(announce).not.toHaveBeenCalled();
    };
    synthetic.sync.offline = true;
    await prepare();
    failed(english('revocation.prepare-failed'));
    expect(screen.getByLabelText(addedFact)).toBeVisible();
    await moved(english('revocation.prepare-failed'));
    // The detail still answers the removal tried there.
    await openDevice(name);
    expect(screen.getByRole('alert')).toHaveTextContent(
      english('revocation.prepare-failed'),
    );
    expect(announce).not.toHaveBeenCalled();
    synthetic.sync.offline = false;
    await prepare();
    // Prepared, not removed: the replacement key waits for confirmation instead of the facts.
    expect(screen.getByRole('header', { name: proposal })).toBeVisible();
    expect(screen.getByTestId('revocation-recovery-key')).toHaveTextContent(
      shown(store, 'revocationRecoveryKey'),
    );
    expect(screen.queryByLabelText(addedFact)).toBeNull();
    // Four characters are needed before the device can be removed.
    expect(screen.getByRole('button', { name: remove })).toBeDisabled();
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
    // Cancellation changes nothing: the detail returns unchanged and no key is offered.
    expect(screen.queryByTestId('revocation-recovery-key')).toBeNull();
    expect(screen.getByLabelText(addedFact)).toBeVisible();
    expect(screen.queryByTestId('device-removal-confirmation')).toBeNull();
    // A refused entry moves to Account & Devices with its proposal, which Cancel still ends.
    await prepare();
    await confirm(lastFour(recoveryKey));
    failed(english('revocation.mismatch'));
    await moved(english('revocation.mismatch'));
    await cancel();
    await openDevice(name);
    await prepare();
    const replacement = shown(store, 'revocationRecoveryKey');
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
    // The account's current Recovery Key is not the replacement.
    await confirm(lastFour(recoveryKey));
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
    const renewed = shown(store, 'revocationRecoveryKey');
    expect(renewed).not.toBe(replacement);
    expect(screen.getByTestId('revocation-recovery-key')).toHaveTextContent(
      renewed,
    );
    expect(screen.getByLabelText(entry)).toHaveProp('value', '');
    await confirm(lastFour(renewed));
    await expect(
      screen.findByText(english('revocation.removed')),
    ).resolves.toBeVisible();
    expect(screen.queryByTestId('trusted-device-detail')).toBeNull();
    expect(screen.queryByRole('button', row)).toBeNull();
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
    const { synthetic, setup } = await signedIn('registration-revocation');
    // The Recovery Key this device created, which each removal replaces.
    const recoveryKey = shown(setup, 'recoveryKey');
    await confirmRecoveryKey(setup);
    synthetic.addSecondTrustedDevice();
    const store = createRegistration(synthetic.relaunch());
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
    // A preparation that fails behind another device's detail returns to Account & Devices with it,
    // and stays in the tried device's detail after another device's confirmation is cancelled.
    const { revokeTrustedDevice } = store;
    const entered = Promise.withResolvers<undefined>();
    const held = jest
      .spyOn(store, 'revokeTrustedDevice')
      .mockImplementationOnce(async (id) => {
        await entered.promise;
        await revokeTrustedDevice(id);
      });
    const back = () =>
      act(async () => {
        await fireEvent(
          screen.getByTestId('trusted-device-detail'),
          'dismissed',
          { nativeEvent: { dismissCount: 1 } },
        );
      });
    const confirmation = async (name: string, choice: string) => {
      await act(async () => {
        await fireEvent.press(
          screen.getByRole('button', {
            name: english('revocation.remove', { name }),
          }),
        );
      });
      await act(async () => {
        await fireEvent.press(
          within(screen.getByTestId('device-removal-confirmation')).getByRole(
            'button',
            { name: choice },
          ),
        );
      });
    };
    const tried = syntheticTrustedDevice.name;
    const other = syntheticSecondTrustedDevice.name;
    await openDevice(tried);
    await confirmation(tried, english('revocation.remove', { name: tried }));
    await back();
    await openDevice(other);
    synthetic.sync.offline = true;
    await act(async () => {
      entered.resolve(undefined);
      await held.mock.results[0]?.value;
    });
    synthetic.sync.offline = false;
    const failure = english('revocation.prepare-failed');
    expect(screen.queryByTestId('trusted-device-detail')).toBeNull();
    expect(screen.getByRole('alert')).toHaveTextContent(failure);
    await openDevice(other);
    await confirmation(other, english('revocation.cancel'));
    expect(screen.queryByRole('alert')).toBeNull();
    await back();
    await openDevice(tried);
    expect(screen.getByRole('alert')).toHaveTextContent(failure);
    await back();
    let latest = recoveryKey;
    for (const { name } of [
      syntheticTrustedDevice,
      syntheticSecondTrustedDevice,
    ]) {
      const remove = english('revocation.remove', { name });
      await openDevice(name);
      await act(async () => {
        await fireEvent.press(screen.getByRole('button', { name: remove }));
      });
      await act(async () => {
        await fireEvent.press(
          within(screen.getByTestId('device-removal-confirmation')).getByRole(
            'button',
            { name: remove },
          ),
        );
      });
      const replacement = shown(store, 'revocationRecoveryKey');
      latest = replacement;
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
    ).resolves.toHaveTextContent(
      shown(store, 'enrollmentCode').replaceAll('-', ' '),
    );
    expect(
      screen.getByRole('header', { name: 'Approve this device' }),
    ).toBeVisible();
    expect(screen.queryByRole('header', { name: 'Sync is on' })).toBeNull();
    await act(async () => {
      await fireEvent.press(
        screen.getByRole('button', { name: 'Use Recovery Key Instead' }),
      );
    });
    await act(async () => {
      await fireEvent.changeText(
        screen.getByLabelText('Recovery Key'),
        // The removals replaced the key this device created.
        recoveryKey,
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
      await fireEvent.changeText(screen.getByLabelText('Recovery Key'), latest);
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
    { kind: 'mailbox-needed', mailboxes: [], gmail: undefined },
    { kind: 'connected', mailboxes: ['gmail'], gmail: undefined },
    // Gmail cannot be reached, so the saved Inbox opens from its cache.
    { kind: 'cached', mailboxes: ['gmail'], gmail: 'offline' },
  ] as const)(
    'keeps a retained removal proposal confirmable after this device loses its key ($kind)',
    async ({ kind, mailboxes, gmail }) => {
      expect.hasAssertions();
      const { synthetic, setup } = await signedIn('registration-revocation');
      for (const provider of mailboxes) {
        await setup.addMailbox(provider);
      }
      await confirmRecoveryKey(setup);
      await setup.restore();
      // A removal was confirmed and sent, but the request failed before Convex committed it.
      await setup.revokeTrustedDevice(syntheticTrustedDevice.id);
      const replacement = shown(setup, 'revocationRecoveryKey');
      synthetic.sync.failActivationBeforeCommit = true;
      await setup.confirmRevocation(lastFour(replacement));
      // This installation then loses its encryption key, keeping the unanswered removal.
      synthetic.device.productSync.deviceKey = false;
      synthetic.device.productSync.deviceKeyName = undefined;
      synthetic.google.refreshFailure = gmail;
      const store = createRegistration(synthetic.relaunch());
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
        shown(store, 'enrollmentCode').replaceAll('-', ' '),
      );
      expect(screen.queryByTestId('revocation-recovery-key')).toBeNull();
    },
  );
  /* oxlint-enable vitest/max-expects */

  // Mocked journey: native outcomes after a lost reply and after another device's removal.
  it('keeps an unconfirmed removal proposal, then explains a superseded one without its key', async () => {
    expect.hasAssertions();
    const { synthetic, setup } = await signedIn('registration-revocation');
    await confirmRecoveryKey(setup);
    await setup.restore();
    await setup.revokeTrustedDevice(syntheticTrustedDevice.id);
    const replacement = shown(setup, 'revocationRecoveryKey');
    await render(
      <RegistrationGate
        store={started(createRegistration(synthetic.relaunch()))}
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
    // The removal's reply is lost.
    synthetic.sync.loseActivationReply = true;
    await confirm();
    expect(screen.getByRole('alert')).toHaveTextContent(
      english('revocation.unconfirmed'),
    );
    expect(screen.getByTestId('revocation-recovery-key')).toHaveTextContent(
      replacement,
    );
    // Another device removed a device of the account meanwhile.
    synthetic.changeAccount();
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
    const code = shown(store, 'enrollmentCode');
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
      <RegistrationGate
        store={started(store)}
        preview={false}>
        <ConnectedInbox />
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
        await screen.findByRole('button', { name: 'Gmail' }),
      );
    });
    await expect(
      screen.findByRole('header', { name: english('accountRemoval.title') }),
    ).resolves.toBeVisible();
    const recoveryKey = shown(store, 'recoveryKey');
    await act(async () => {
      await fireEvent.changeText(
        screen.getByLabelText('Last four characters'),
        lastFour(recoveryKey),
      );
    });
    await act(async () => {
      await fireEvent.press(
        screen.getByRole('button', { name: 'Confirm Recovery Key' }),
      );
    });
    await openAccount();
    await openSettings('Account & Devices');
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
    await expect(
      screen.findByRole('header', { name: 'Your mail,\non your devices.' }),
    ).resolves.toBeVisible();
    expect(screen.queryByText('Signed in with Google.')).toBeNull();
    expect(screen.queryByText(recoveryKey)).toBeNull();
  });

  it.each([
    {
      removalPending: 'sign-out' as const,
      remove: 'signOut' as const,
      // Convex cannot unregister this device.
      unreachable: { unregisterFailure: 'offline' },
      title: 'Finish signing out',
      action: english('accountRemoval.signOut'),
      result: 'Your mail,\non your devices.',
    },
    {
      removalPending: 'deletion' as const,
      remove: 'deleteProductAccount' as const,
      unreachable: { offline: true },
      title: 'Confirm account deletion',
      action: english('accountRemoval.deletePermanently'),
      result: 'Unwired account deleted',
    },
  ])(
    'resumes a pending $removalPending after relaunch without offering mailbox or sign-in work',
    async ({ removalPending, remove, unreachable, title, action, result }) => {
      expect.hasAssertions();
      const { synthetic, setup } = await signedIn();
      // The removal is recorded on this device but does not finish at Convex.
      Object.assign(synthetic.backend, unreachable);
      await setup[remove]();
      // Relaunched while Convex is still unreachable, the account cannot be verified.
      synthetic.backend.unregisterFailure = undefined;
      synthetic.backend.offline = true;
      const store = createRegistration(synthetic.relaunch());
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
      expect(screen.queryByRole('button', { name: 'Gmail' })).toBeNull();
      expect(
        screen.queryByRole('button', { name: 'Sign In Again with Google' }),
      ).toBeNull();
      expect(
        screen.queryByRole('button', {
          name: english('accountRemoval.cancel'),
        }),
      ).toBeNull();
      expect(store.getSnapshot().snapshot).toMatchObject({
        kind: 'mailbox-needed',
        privateSync: 'unavailable',
        reason: 'unavailable',
        removalPending,
      });
      synthetic.backend.offline = false;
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
    // Convex deletes the account, but its reply is lost.
    synthetic.backend.loseReply = true;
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
    await act(async () => {
      await fireEvent.press(screen.getByRole('button', permanently));
    });
    await expect(
      screen.findByRole('alert', { name: english('accountRemoval.deletion') }),
    ).resolves.toBeVisible();
    expect(screen.getByText('Signed in with Google.')).toBeVisible();
    synthetic.backend.loseReply = false;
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

  // #1173: an Apple deletion whose reply was lost must not strand the person on its confirmation.
  it.each([
    {
      outcome: 'deleted',
      // Convex deleted the account, but its reply was lost; the retry learns it is complete.
      lost: { loseReply: true },
      retry: {},
      shown: ['header', 'Unwired account deleted'] as const,
      // Welcome offers sign-in again.
      onward: 'Sign in with Apple',
    },
    {
      outcome: 'kept',
      // The deletion never reached Convex; Apple then refuses the retry, so Convex keeps the account.
      lost: { offline: true },
      retry: {
        deletionStatus: 403,
        deletionCode: 'PRODUCT_ACCOUNT_DELETION_ABORTED',
      },
      shown: ['alert', english('accountRemoval.deletion-refused')] as const,
      // The account is usable again, including signing out.
      onward: english('accountRemoval.signOut'),
    },
  ])(
    'leaves Confirm account deletion once an Apple retry learns the account was $outcome',
    async ({ lost, retry, shown: [role, name], onward }) => {
      expect.hasAssertions();
      const synthetic = await createRegistrationScenario(
        'registration-success',
      );
      const setup = createRegistration(synthetic.vault);
      await setup.register('apple');
      Object.assign(synthetic.backend, lost);
      await setup.deleteProductAccount();
      Object.assign(synthetic.backend, { loseReply: false, offline: false });
      await render(
        <RegistrationGate
          store={started(createRegistration(synthetic.relaunch()))}
          preview={false}>
          {null}
        </RegistrationGate>,
      );
      const pending = { name: 'Confirm account deletion' };
      await expect(screen.findByRole('header', pending)).resolves.toBeVisible();
      expect(screen.getByText('Signed in with Apple.')).toBeVisible();
      Object.assign(synthetic.backend, retry);
      await act(async () => {
        await fireEvent.press(
          screen.getByRole('button', {
            name: english('accountRemoval.deletePermanently'),
          }),
        );
      });
      await expect(screen.findByRole(role, { name })).resolves.toBeVisible();
      expect(screen.getByRole('button', { name: onward })).toBeVisible();
      expect(screen.queryByRole('header', pending)).toBeNull();
    },
  );

  /* oxlint-enable vitest/max-expects */
});
