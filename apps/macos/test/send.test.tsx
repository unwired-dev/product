import { ok } from 'node:assert/strict';

import type { NativeAssistance } from '@private-email/mail-core/assistance';
import type { RegistrationSnapshot } from '@private-email/mail-core/registration';
import type { TurboModule } from 'react-native';

import { createDrafts, draftsOf } from '@private-email/mail-core/drafts';
import { createMailboxes } from '@private-email/mail-core/mailboxes';
import { createOutbox } from '@private-email/mail-core/outbox';
import {
  defaultProfile,
  mailboxesOf,
} from '@private-email/mail-core/registration';
import { createSendReminders } from '@private-email/mail-core/send-reminders';
import {
  createSyntheticDrafts,
  createSyntheticProductSync as createServer,
} from '@private-email/mail-core/testing/drafts';
import {
  createSyntheticGmail,
  syntheticConnections,
} from '@private-email/mail-core/testing/gmail-mailbox';
import { syntheticMailboxes } from '@private-email/mail-core/testing/registration-vault';
import {
  act,
  fireEvent,
  render,
  screen,
  waitFor,
} from '@testing-library/react-native';
import { Profiler, useState } from 'react';
import {
  AccessibilityInfo,
  AppState,
  DeviceEventEmitter,
  TurboModuleRegistry,
} from 'react-native';

import type { MailboxView } from '../src/sidebar.tsx';

import { CommandBar, CommandPaletteProvider } from '../src/command-palette.tsx';
import { Composer } from '../src/composer.tsx';
import { Inbox } from '../src/inbox.tsx';
import { InboxProvider, ProfileScope } from '../src/mailbox.tsx';
import { AssistanceContext } from '../src/message-summary.tsx';
import { AccountContext } from '../src/registration-gate.tsx';
import { Mailboxes } from '../src/sidebar.tsx';
import { chooseSheetButton, sheetShown, sheetsShown } from './native-alert.ts';
import { chooseMenuItem } from './native-menu.ts';
import { remindFromSendMenu, sendMenuItem } from './send-menu.tsx';

const alex = syntheticMailboxes['alex@example.invalid'];
const account = 'synthetic-product-account';
const snapshot: RegistrationSnapshot = {
  kind: 'connected',
  productAccountId: account,
  signInProvider: 'google',
  mailboxes: JSON.stringify([
    { id: alex, address: 'alex@example.invalid', state: 'connected' },
  ]),
};
const registration = {
  getSnapshot: () => ({ snapshot, busy: false, failed: false }),
  resume: () => Promise.resolve(),
  subscribe: () => () => undefined,
};

// This device's Draft storage, its Gmail mailbox and the Convex claims shared with other devices.
function device() {
  const server = createServer();
  const storage = createSyntheticDrafts(() => account, { server });
  const gmail = createSyntheticGmail({
    assets: (id, digest) => storage.bytesOf(account, id, digest),
  });
  const drafts = createDrafts(storage.native, registration);
  const mailboxes = createMailboxes(
    syntheticConnections({ [alex]: gmail }),
    registration,
  );
  const outbox = createOutbox({
    drafts,
    mailboxes,
    registration,
    claims: storage.delivery,
  });
  // Send Reminder storage on this device, which always accepts a write.
  const saved = { revision: 0, document: null as string | null };
  const reminders = createSendReminders(
    {
      openSendReminders: () => Promise.resolve({ owner: account, ...saved }),
      commitSendReminders: (owner, revision, document) => {
        Object.assign(saved, { revision: revision + 1, document });
        return Promise.resolve({ owner, revision: saved.revision });
      },
    },
    registration,
  );
  return { gmail, drafts, mailboxes, outbox, storage, reminders };
}

// `listed` is the account's Mailbox Connections, as after one is removed.
// `profile` is the window's Mail Profile, when it is not the default one.
// The view a window starts in when nothing restores another.
const allInboxes: MailboxView = {};

function App({
  sender,
  listed = mailboxesOf(snapshot),
  profile,
  initialView = allInboxes,
}: {
  readonly sender: ReturnType<typeof device>;
  readonly listed?: ReturnType<typeof mailboxesOf>;
  readonly profile?: string;
  // The view a restored window starts in.
  readonly initialView?: MailboxView;
}) {
  const [composing, setComposing] = useState<string>();
  const [view, setView] = useState<MailboxView>(initialView);
  return (
    <CommandPaletteProvider windowId="composer">
      <CommandBar />
      <AccountContext
        value={{
          mailboxes: listed,
          openAccount: () => undefined,
          authorizeMailbox: () => Promise.resolve(),
          refreshInbox: (load) => load(),
          account: 'synthetic-product-account',
          profiles: [],
          createProfile: () => Promise.resolve(undefined),
          chooseFolders: () => Promise.resolve(true),
        }}>
        <InboxProvider
          drafts={sender.drafts}
          mailboxes={sender.mailboxes}
          sendReminders={sender.reminders}
          outbox={sender.outbox}>
          <ProfileScope profile={profile}>
            <Mailboxes
              view={view}
              onView={setView}
              onProfile={() => undefined}
            />
            <Inbox
              composing={composing}
              onCompose={setComposing}
              onSelect={() => undefined}
              selected={undefined}
              view={view}
              onView={setView}
            />
            {composing === undefined ? null : (
              <Composer
                id={composing}
                onClose={() => {
                  setComposing(undefined);
                }}
                onRebind={setComposing}
              />
            )}
          </ProfileScope>
        </InboxProvider>
      </AccountContext>
    </CommandPaletteProvider>
  );
}

// The native window host, which guards closing, as `host`.
const windowHostWith = (host: TurboModule) => {
  const get = TurboModuleRegistry.get.bind(TurboModuleRegistry);
  return jest
    .spyOn(TurboModuleRegistry, 'get')
    .mockImplementation((name) =>
      name === 'UnwiredCommands' ? host : get(name),
    );
};

// Only the native menu boundary is substituted, so a menu item's event reaches the window.
const menuHost = () => {
  const ignore = () => undefined;
  const menu: TurboModule & Readonly<Record<string, typeof ignore>> = {
    addListener: ignore,
    removeListeners: ignore,
    guardClose: ignore,
    setComposerIndents: ignore,
  };
  return windowHostWith(menu);
};

const press = async (name: string) => {
  if (
    name === 'New Message' &&
    screen.queryByRole('button', { name }) === null
  ) {
    await fireEvent.press(
      screen.getByRole('button', { name: 'Open Command Palette' }),
    );
  }
  const button = await screen.findByRole('button', { name });
  await act(async () => {
    await fireEvent.press(button);
  });
};

// Attaches a file whose check during Send finds private storage locked, so Send refuses it.
const attachUncheckedFile = async (sender: ReturnType<typeof device>) => {
  sender.storage.addFile('file:///plan.pdf', 'plan');
  sender.storage.pickNext('files', [
    { uri: 'file:///plan.pdf', name: 'plan.pdf', type: 'application/pdf' },
  ]);
  await press('Attach Files…');
  await screen.findByLabelText('plan.pdf, 4 bytes');
  jest
    .spyOn(sender.storage.native, 'readDraftAsset')
    .mockRejectedValueOnce(
      Object.assign(new Error('Storage locked'), { code: 'locked' }),
    );
};

// The same composite-fiber boundary used by fireEvent, retained before disabled props commit.
const queuedPress = (label: string, event = 'onPress') => {
  let fiber = screen.getByLabelText(label).unstable_fiber;
  while (fiber !== null) {
    const handler = fiber.memoizedProps?.[event];
    if (typeof handler === 'function') {
      return (input?: unknown) => {
        handler(input);
      };
    }
    fiber = fiber.return;
  }
  throw new Error('Expected a rendered input handler');
};

// A new message to Sam, with the recipient still being typed when Send is pressed.
const compose = async (subject: string) => {
  await press('New Message');
  await fireEvent.changeText(
    screen.getByLabelText('To'),
    'sam@example.invalid',
  );
  await fireEvent.changeText(screen.getByLabelText('Subject'), subject);
  await fireEvent.changeText(screen.getByLabelText('Message body'), 'See you');
};

// The controlled clock every journey runs on.
const clock = { now: 0 };
const later = async (
  sender: ReturnType<typeof device>,
  milliseconds: number,
) => {
  clock.now += milliseconds;
  jest.setSystemTime(clock.now);
  await act(async () => {
    await sender.outbox.process();
  });
};

describe('sending a Draft', () => {
  // oxlint-disable-next-line vitest/no-hooks -- Every journey runs on the same controlled clock.
  beforeEach(() => {
    // Only the clock is controlled; storage and Gmail answer as promises do.
    jest.useFakeTimers({
      doNotFake: [
        'setTimeout',
        'clearTimeout',
        'setInterval',
        'clearInterval',
        'setImmediate',
        'clearImmediate',
        'queueMicrotask',
        'nextTick',
      ],
    });
    clock.now = Date.UTC(2026, 9, 9, 12);
    jest.setSystemTime(clock.now);
  });
  // oxlint-disable-next-line vitest/no-hooks -- Every journey runs on the same controlled clock.
  afterEach(() => {
    jest.useRealTimers();
  });

  /* oxlint-disable vitest/max-expects -- Each journey proves one delivery path end to end. */
  it('sends from the composer after the Undo Send Window, and Undo returns the Draft to edit', async () => {
    expect.hasAssertions();
    const sender = device();
    try {
      await act(async () => {
        await sender.mailboxes.load();
      });
      const listeners = jest.mocked(AppState.addEventListener).mock.calls
        .length;
      await render(<App sender={sender} />);
      await compose('Lunch');
      // Returning to the foreground journals the unsent edits at once.
      await act(async () => {
        for (const [, listener] of jest
          .mocked(AppState.addEventListener)
          .mock.calls.slice(listeners)) {
          listener('active');
        }
        await Promise.resolve();
      });
      await waitFor(() => {
        expect(sender.storage.recoveryRecords().size).toBe(1);
      });

      await press('Send');

      // The composer closes once its recovery record is gone; the message waits in the Outbox, and
      // no Draft row remains.
      await waitFor(() => {
        expect(screen.queryByLabelText('Subject')).toBeNull();
      });
      expect(sender.storage.recoveryRecords().size).toBe(0);
      // The message waits in the Outbox, which the sidebar offers after Sent, not in the Inbox.
      expect(
        screen.queryByLabelText('Lunch. To sam@example.invalid. Sending soon'),
      ).toBeNull();
      await press('Outbox');
      expect(screen.getByRole('header', { name: 'Outbox' })).toBeOnTheScreen();
      expect(screen.getByText('1 waiting')).toBeOnTheScreen();
      expect(
        screen.getByLabelText('Lunch. To sam@example.invalid. Sending soon'),
      ).toBeOnTheScreen();
      expect(screen.queryByRole('header', { name: 'Drafts' })).toBeNull();
      sender.storage.hold();
      const undo = screen.getByRole('button', { name: 'Undo' });
      await act(async () => {
        await fireEvent.press(undo);
        await fireEvent.press(undo);
      });
      await act(async () => {
        sender.storage.release();
      });
      await expect(screen.findByLabelText('Subject')).resolves.toHaveProp(
        'value',
        'Lunch',
      );
      expect(sender.drafts.getSnapshot()).toMatchObject({
        kind: 'ready',
        drafts: [{ subject: 'Lunch' }],
      });
      // The emptied Outbox leaves the sidebar, and the list returns to All Inboxes.
      expect(screen.queryByRole('header', { name: 'Outbox' })).toBeNull();
      expect(screen.queryByRole('button', { name: 'Outbox' })).toBeNull();
      expect(
        screen.getByRole('button', { name: 'All Inboxes', selected: true }),
      ).toBeOnTheScreen();
      await later(sender, 10_000);
      expect(sender.gmail.sends).toStrictEqual([]);

      await press('Send');
      await later(sender, 9999);
      expect(sender.gmail.sends).toStrictEqual([]);
      await later(sender, 1);

      expect(sender.gmail.sends).toHaveLength(1);
      expect(sender.gmail.sends[0]?.raw).toContain('Subject: Lunch');
      expect(sender.gmail.sends[0]?.raw).toContain('To: sam@example.invalid');
      expect(screen.queryByRole('header', { name: 'Outbox' })).toBeNull();
    } finally {
      sender.outbox.dispose();
    }
  });

  it('sends with Command-Return only from its own window, and only while Send can', async () => {
    expect.hasAssertions();
    const sender = device();
    const host = menuHost();
    const commandReturn = async (window: string) => {
      await act(async () => {
        DeviceEventEmitter.emit('sendDraft', { window });
        await Promise.resolve();
      });
    };
    try {
      await act(async () => {
        await sender.mailboxes.load();
      });
      await render(<App sender={sender} />);
      // With no Draft open there is nothing to send.
      await commandReturn('inbox-window-composer');
      await compose('Lunch');
      // Another window's Command-Return leaves this Draft open.
      await commandReturn('inbox-window-other');
      // While Send is unavailable, Command-Return does nothing either.
      await fireEvent.changeText(
        screen.getByLabelText('To'),
        'jürgen@example.invalid',
      );
      expect(screen.getByRole('button', { name: 'Send' })).toBeDisabled();
      await commandReturn('inbox-window-composer');
      expect(screen.getByLabelText('Subject')).toBeOnTheScreen();
      await fireEvent.changeText(
        screen.getByLabelText('To'),
        'sam@example.invalid',
      );

      await commandReturn('inbox-window-composer');

      // As Send does, the composer closes and the message waits out its Undo Send Window.
      await waitFor(() => {
        expect(screen.queryByLabelText('Subject')).toBeNull();
      });
      await press('Outbox');
      expect(
        screen.getByLabelText('Lunch. To sam@example.invalid. Sending soon'),
      ).toBeOnTheScreen();
      await later(sender, 10_000);
      expect(sender.gmail.sends).toHaveLength(1);
      expect(sender.gmail.sends[0]?.raw).toContain('Subject: Lunch');
    } finally {
      host.mockRestore();
      sender.outbox.dispose();
    }
  });

  it('removes the reminder of a Draft it sends', async () => {
    expect.hasAssertions();
    const sender = device();
    try {
      await act(async () => {
        await sender.mailboxes.load();
      });
      await render(<App sender={sender} />);
      await compose('Keys');
      await remindFromSendMenu();
      await chooseMenuItem('Tomorrow Morning');
      await screen.findByText(/^Reminder for tomorrow/u);
      await expect(
        sender.reminders.reminders(defaultProfile),
      ).resolves.toHaveLength(1);

      await press('Send');
      await waitFor(async () => {
        await expect(
          sender.reminders.reminders(defaultProfile),
        ).resolves.toStrictEqual([]);
      });
    } finally {
      sender.outbox.dispose();
    }
  });

  it('keeps the reminder of a Draft another window saved when it sends its own conflicting copy', async () => {
    expect.hasAssertions();
    const sender = device();
    try {
      await act(async () => {
        await sender.mailboxes.load();
      });
      await render(<App sender={sender} />);
      await compose('Keys');
      await remindFromSendMenu();
      await chooseMenuItem('Tomorrow Morning');
      await screen.findByText(/^Reminder for tomorrow/u);
      const reminded = await sender.reminders.reminders(defaultProfile);
      expect(reminded).toHaveLength(1);
      const [original] = draftsOf(sender.drafts.getSnapshot());
      ok(original);

      // Another window saves the Draft, then this stale composer edits and sends its copy.
      await act(async () => {
        await sender.drafts.update(
          { ...original, subject: 'Keys from the other window' },
          original,
        );
      });
      await fireEvent.changeText(
        screen.getByLabelText('Subject'),
        'Keys, sent',
      );
      await press('Send');
      await waitFor(() => {
        expect(screen.queryByLabelText('Message body')).toBeNull();
      });
      expect(draftsOf(sender.drafts.getSnapshot())).toMatchObject([
        { id: original.id, subject: 'Keys from the other window' },
      ]);
      await expect(
        sender.reminders.reminders(defaultProfile),
      ).resolves.toStrictEqual(reminded);
    } finally {
      sender.outbox.dispose();
    }
  });

  it('removes the sent Draft’s reminder when an edit made meanwhile moves the editor to a conflicting copy', async () => {
    expect.hasAssertions();
    const sender = device();
    try {
      await act(async () => {
        await sender.mailboxes.load();
      });
      await render(<App sender={sender} />);
      await compose('Keys');
      await remindFromSendMenu();
      await chooseMenuItem('Tomorrow Morning');
      await screen.findByText(/^Reminder for tomorrow/u);
      await act(async () => {
        await sender.drafts.save();
      });
      const [original] = draftsOf(sender.drafts.getSnapshot());
      ok(original);
      // Storage holds the admission while another window edits the Draft, which keeps the edit as
      // a conflicting copy.
      sender.storage.hold();
      await act(async () => {
        void fireEvent.press(screen.getByRole('button', { name: 'Send' }));
      });
      await act(async () => {
        void sender.drafts.update(
          { ...original, subject: 'Keys from the other window' },
          original,
        );
        sender.storage.release();
      });
      await waitFor(() => {
        expect(screen.queryByLabelText('Message body')).toBeNull();
      });
      expect(draftsOf(sender.drafts.getSnapshot())).toMatchObject([
        { subject: 'Keys from the other window', conflict: true },
      ]);
      await expect(
        sender.reminders.reminders(defaultProfile),
      ).resolves.toStrictEqual([]);
    } finally {
      sender.outbox.dispose();
    }
  });

  it('accepts no edits while Send is pending, then closes once the message is admitted', async () => {
    expect.hasAssertions();
    const sender = device();
    try {
      await act(async () => {
        await sender.mailboxes.load();
      });
      await render(<App sender={sender} />);
      await compose('Lunch');
      await act(async () => {
        await sender.drafts.save();
      });
      // These callbacks were dispatched, and this menu opened, before native received the
      // read-only props.
      await press('Text style');
      const changeSubject = screen.getByLabelText('Subject').props.onChangeText;
      const changeBody =
        screen.getByLabelText('Message body').props.onChangeText;
      const changeTo = screen.getByLabelText('To').props.onChangeText;
      // Storage holds the admission, as a slow write would.
      sender.storage.hold();

      await act(async () => {
        const pressed = fireEvent.press(
          screen.getByRole('button', { name: 'Send' }),
        );
        changeSubject('Lost subject');
        changeBody('Lost body');
        changeTo('maya@example.invalid');
        await pressed;
      });
      await chooseMenuItem('Heading 1');

      expect(screen.getByLabelText('Subject')).toHaveProp('value', 'Lunch');
      expect(
        screen.getByRole('button', { name: 'Text style' }),
      ).toHaveAccessibilityValue({ text: 'Body' });
      expect(screen.getByLabelText('Message body')).toHaveTextContent(
        'See you',
      );
      expect(
        screen.queryByRole('button', { name: 'To: maya@example.invalid' }),
      ).toBeNull();
      for (const field of ['To', 'Subject', 'Message body']) {
        expect(screen.getByLabelText(field)).toHaveProp('editable', false);
        expect(screen.getByLabelText(field)).toBeDisabled();
      }
      for (const name of [
        'Close',
        'Undo',
        'Redo',
        'Compose actions',
        'Send',
        'Bold',
        'Show Cc and Bcc',
        'Text style',
      ]) {
        expect(screen.getByRole('button', { name })).toBeDisabled();
      }
      for (const choice of screen.getAllByRole('button', {
        name: 'Send from alex@example.invalid',
      })) {
        expect(choice).toBeDisabled();
      }
      await act(async () => {
        sender.storage.release();
      });
      await waitFor(() => {
        expect(screen.queryByLabelText('Subject')).toBeNull();
      });
      await press('Outbox');
      expect(
        screen.getByLabelText('Lunch. To sam@example.invalid. Sending soon'),
      ).toBeOnTheScreen();
    } finally {
      sender.storage.release();
      sender.outbox.dispose();
    }
  });

  it('shows Checking… on each file Send checks, keeps a damaged one to remove and sends only when asked again', async () => {
    expect.hasAssertions();
    const sender = device();
    const announce = jest.mocked(AccessibilityInfo.announceForAccessibility);
    announce.mockClear();
    try {
      await act(async () => {
        await sender.mailboxes.load();
      });
      await render(<App sender={sender} />);
      await compose('Contracts');
      sender.storage.addFile('file:///plan.pdf', 'plan');
      sender.storage.addFile('file:///scan.pdf', 'scan');
      sender.storage.pickNext('files', [
        { uri: 'file:///plan.pdf', name: 'plan.pdf', type: 'application/pdf' },
        { uri: 'file:///scan.pdf', name: 'scan.pdf', type: 'application/pdf' },
      ]);
      const originalRead = sender.storage.native.readDraftAsset;
      // An older verified preview must not replace a newer Send refusal.
      let finishPreview: (() => void) | undefined = undefined;
      // oxlint-disable-next-line promise/avoid-new -- Deliver an older read after the Send result.
      const preview = new Promise<undefined>((resolve) => {
        finishPreview = () => resolve(undefined);
      });
      jest
        .spyOn(sender.storage.native, 'readDraftAsset')
        .mockImplementationOnce(async (...args) => {
          const result = await originalRead(...args);
          await preview;
          return result;
        });
      await press('Attach Files…');
      await screen.findByLabelText('plan.pdf, 4 bytes');
      await screen.findByLabelText('scan.pdf, 4 bytes');
      // A refused check can succeed on the next Send without a separate preview retry.
      const locked = jest
        .spyOn(sender.storage.native, 'readDraftAsset')
        .mockRejectedValueOnce(
          Object.assign(new Error('Storage locked'), { code: 'locked' }),
        );
      await press('Send');
      await screen.findByLabelText(
        'plan.pdf, 4 bytes · Not checked while private storage is locked',
      );
      await act(async () => {
        ok(finishPreview, 'Expected the earlier file preview');
        finishPreview();
        await preview;
      });
      expect(
        screen.getByLabelText(
          'plan.pdf, 4 bytes · Not checked while private storage is locked',
        ),
      ).toBeOnTheScreen();
      locked.mockRestore();
      announce.mockClear();
      // Each file's check finishes only when the test lets it.
      const read = sender.storage.native.readDraftAsset;
      const reads: Array<Readonly<{ id: string; finish: () => void }>> = [];
      const held = jest
        .spyOn(sender.storage.native, 'readDraftAsset')
        .mockImplementation(async (...args) => {
          // oxlint-disable-next-line promise/avoid-new -- Hold each check until the test finishes it.
          await new Promise((resolve) => {
            reads.push({ id: args[1].id, finish: () => resolve(undefined) });
          });
          return read(...args);
        });
      const finishRead = async () => {
        const next = reads.shift();
        ok(next, 'Expected a file being checked');
        await act(async () => {
          next.finish();
          await Promise.resolve();
        });
      };

      await press('Send');

      await expect(
        screen.findByLabelText('plan.pdf, Checking…'),
      ).resolves.toBeOnTheScreen();
      expect(screen.getByLabelText('scan.pdf, Checking…')).toBeOnTheScreen();
      for (const name of ['Send', 'Remove plan.pdf', 'Remove scan.pdf']) {
        expect(screen.getByRole('button', { name })).toBeDisabled();
      }
      expect(screen.getByLabelText('Subject')).toBeDisabled();
      expect(announce).toHaveBeenCalledWith('Checking attachments');

      await finishRead();
      await expect(
        screen.findByLabelText('plan.pdf, 4 bytes'),
      ).resolves.toBeOnTheScreen();
      expect(screen.getByLabelText('scan.pdf, Checking…')).toBeOnTheScreen();
      expect(
        screen.getByRole('button', { name: 'Remove scan.pdf' }),
      ).toBeDisabled();

      const [scan] = reads;
      ok(scan, 'Expected scan.pdf being checked');
      sender.storage.damage(scan.id);
      await finishRead();
      await expect(
        screen.findByLabelText('scan.pdf, 4 bytes · Damaged on this device'),
      ).resolves.toBeOnTheScreen();
      expect(screen.getByLabelText('plan.pdf, 4 bytes')).toBeOnTheScreen();
      for (const name of ['Send', 'Remove plan.pdf', 'Remove scan.pdf']) {
        expect(screen.getByRole('button', { name })).toBeEnabled();
      }
      expect(
        announce.mock.calls.filter(
          ([words]) => words === 'Checking attachments',
        ),
      ).toHaveLength(1);
      await later(sender, 10_000);
      expect(sender.gmail.sends).toStrictEqual([]);
      expect(screen.queryByRole('header', { name: 'Outbox' })).toBeNull();

      held.mockRestore();
      await press('Remove scan.pdf');
      expect(screen.queryByLabelText(/^scan\.pdf/u)).toBeNull();
      await press('Send');
      await waitFor(() => {
        expect(screen.queryByLabelText('Subject')).toBeNull();
      });
      await later(sender, 10_000);
      expect(sender.gmail.sends).toHaveLength(1);
      expect(sender.gmail.sends[0]?.raw).toContain('plan.pdf');
      expect(sender.gmail.sends[0]?.raw).not.toContain('scan.pdf');
    } finally {
      sender.outbox.dispose();
    }
  });

  it('keeps Send unavailable while a file is added, saying why without announcing it', async () => {
    expect.hasAssertions();
    const sender = device();
    const announce = jest.mocked(AccessibilityInfo.announceForAccessibility);
    announce.mockClear();
    try {
      await act(async () => {
        await sender.mailboxes.load();
      });
      await render(<App sender={sender} />);
      await compose('Contracts');
      sender.storage.holdImports();
      sender.storage.addFile('file:///plan.pdf', 'plan');
      sender.storage.pickNext('files', [
        { uri: 'file:///plan.pdf', name: 'plan.pdf', type: 'application/pdf' },
      ]);
      await press('Attach Files…');
      await screen.findByLabelText('plan.pdf, Importing…');
      // The reason above the body names the file, and VoiceOver reads it as Send's help.
      const waiting =
        '“plan.pdf” is still importing. Wait for it, or remove it, to send.';
      expect(screen.getByLabelText(waiting)).toBeOnTheScreen();
      expect(screen.getByRole('button', { name: 'Send' })).toBeDisabled();
      expect(screen.getByRole('button', { name: 'Send' })).toHaveProp(
        'help',
        waiting,
      );
      // It stays beside another reason Send is unavailable.
      await fireEvent.changeText(
        screen.getByLabelText('To'),
        'jürgen@example.invalid',
      );
      expect(
        screen.getByText(
          'An address in this message uses characters this app cannot send yet. Use a plain email address.',
        ),
      ).toBeOnTheScreen();
      expect(screen.getByLabelText(waiting)).toBeOnTheScreen();
      await fireEvent.changeText(
        screen.getByLabelText('To'),
        'sam@example.invalid',
      );
      await act(async () => {
        sender.storage.releaseImports();
      });
      await screen.findByLabelText('plan.pdf, 4 bytes');
      expect(screen.queryByLabelText(waiting)).toBeNull();
      expect(screen.getByRole('button', { name: 'Send' })).not.toBeDisabled();
      expect(screen.getByRole('button', { name: 'Send' })).toHaveProp(
        'help',
        undefined,
      );
      expect(announce).not.toHaveBeenCalledWith(waiting);
    } finally {
      sender.storage.release();
      sender.outbox.dispose();
    }
  });

  it('sends at once with Send Now, which waits for a file still being added', async () => {
    expect.hasAssertions();
    const sender = device();
    try {
      await act(async () => {
        await sender.mailboxes.load();
      });
      await render(<App sender={sender} />);
      await compose('Lunch');

      // While a file is still being added, Send Now names it and can't be chosen.
      sender.storage.holdImports();
      sender.storage.addFile('file:///terms.pdf', 'terms');
      sender.storage.pickNext('files', [
        {
          uri: 'file:///terms.pdf',
          name: 'terms.pdf',
          type: 'application/pdf',
        },
      ]);
      await press('Attach Files…');
      await screen.findByLabelText('terms.pdf, Importing…');
      expect(sendMenuItem('sendNow')).toMatchObject({
        title: 'Send Now — waiting for terms.pdf',
        subtitle: undefined,
        disabled: true,
      });
      await act(async () => {
        sender.storage.releaseImports();
      });
      await screen.findByLabelText('terms.pdf, 5 bytes');

      // Once it is added, Send Now hands the message over without the Undo Send Window.
      const sendNow = sendMenuItem('sendNow');
      expect(sendNow).toMatchObject({
        title: 'Send Now',
        subtitle: 'No Undo',
        disabled: false,
      });
      await sendNow.choose();
      await waitFor(() => {
        expect(screen.queryByLabelText('Subject')).toBeNull();
      });
      await later(sender, 0);
      expect(sender.gmail.sends).toHaveLength(1);
      expect(sender.gmail.sends[0]?.raw).toContain('Subject: Lunch');
      expect(screen.queryByRole('button', { name: 'Undo' })).toBeNull();
    } finally {
      sender.storage.release();
      sender.outbox.dispose();
    }
  });

  it('asks in a sheet to send without files that were not added, then sends the rest', async () => {
    expect.hasAssertions();
    const sender = device();
    try {
      await act(async () => {
        await sender.mailboxes.load();
      });
      await render(<App sender={sender} />);
      await compose('Lease');
      const attach = async (
        file:
          | Readonly<{ uri: string; name: string; type: string }>
          | Readonly<{ name: string; type: string; oversized: 'true' }>,
      ) => {
        sender.storage.pickNext('files', [file]);
        await press('Attach Files…');
      };
      sender.storage.addFile('file:///lease.pdf', 'lease');
      await attach({
        uri: 'file:///lease.pdf',
        name: 'lease.pdf',
        type: 'application/pdf',
      });
      await screen.findByLabelText('lease.pdf, 5 bytes');
      await attach({
        name: 'tour.mov',
        type: 'video/quicktime',
        oversized: 'true',
      });
      await screen.findByLabelText(
        'tour.mov, Not added: too large for Drafts on this device',
      );

      // A file still being added keeps Send unavailable.
      sender.storage.holdImports();
      sender.storage.addFile('file:///keys.pkpass', 'keys');
      await attach({
        uri: 'file:///keys.pkpass',
        name: 'keys.pkpass',
        type: 'application/vnd.apple.pkpass',
      });
      await screen.findByLabelText('keys.pkpass, Importing…');
      expect(screen.getByRole('button', { name: 'Send' })).toBeDisabled();
      await press('Cancel adding keys.pkpass');
      await act(async () => {
        sender.storage.releaseImports();
        await sender.drafts.save();
      });
      await screen.findByLabelText('keys.pkpass, Not added: cancelled');

      // Once only files that were not added are left, Send and Send Now ask first, once however
      // often they are chosen; Keep Editing changes nothing.
      expect(screen.getByRole('button', { name: 'Send' })).toBeEnabled();
      await sendMenuItem('sendNow').choose();
      expect(sheetShown()?.title).toBe('Send without 2 attachments?');
      await press('Send');
      expect(sheetsShown()).toStrictEqual([
        {
          title: 'Send without 2 attachments?',
          detail:
            'tour.mov is too large and keys.pkpass was cancelled. The other file will be sent.',
          buttons: ['Send Without Them', 'Keep Editing'],
          cancel: 1,
        },
      ]);
      await act(async () => {
        chooseSheetButton('Keep Editing');
      });
      expect(
        screen.getByLabelText(
          'tour.mov, Not added: too large for Drafts on this device',
        ),
      ).toBeOnTheScreen();
      expect(
        screen.getByLabelText('keys.pkpass, Not added: cancelled'),
      ).toBeOnTheScreen();
      await later(sender, 10_000);
      expect(sender.gmail.sends).toStrictEqual([]);

      // A file added while the question is open leaves the Draft open to ask again.
      await press('Send');
      sender.storage.addFile('file:///map.pdf', 'map');
      await attach({
        uri: 'file:///map.pdf',
        name: 'map.pdf',
        type: 'application/pdf',
      });
      await screen.findByLabelText('map.pdf, 3 bytes');
      await act(async () => {
        chooseSheetButton('Send Without Them');
      });
      expect(screen.getByLabelText('Subject')).toBeOnTheScreen();
      expect(
        screen.getByLabelText('keys.pkpass, Not added: cancelled'),
      ).toBeOnTheScreen();

      // Send asks again; Send Without Them removes both and sends the rest after the Undo Send
      // Window.
      await press('Send');
      expect(sheetShown()?.detail).toBe(
        'tour.mov is too large and keys.pkpass was cancelled. The other 2 files will be sent.',
      );
      await act(async () => {
        chooseSheetButton('Send Without Them');
      });
      await waitFor(() => {
        expect(screen.queryByLabelText('Subject')).toBeNull();
      });
      await later(sender, 9999);
      expect(sender.gmail.sends).toStrictEqual([]);
      await later(sender, 1);
      expect(sender.gmail.sends).toHaveLength(1);
      const raw = sender.gmail.sends[0]?.raw;
      expect(raw).toContain('Subject: Lease');
      expect(raw).toContain('lease.pdf');
      expect(raw).toContain('map.pdf');
      expect(raw).not.toContain('tour.mov');
      expect(raw).not.toContain('keys.pkpass');
    } finally {
      sender.storage.release();
      sender.outbox.dispose();
    }
  });

  it('lets Quit go on when a Send made during its question sends the Draft (#3452)', async () => {
    expect.hasAssertions();
    const sender = device();
    const host: TurboModule &
      Readonly<{
        addListener: () => void;
        removeListeners: () => void;
        guardClose: () => void;
        setComposerIndents: () => void;
        finishClose: ReturnType<typeof jest.fn>;
      }> = {
      addListener: () => undefined,
      removeListeners: () => undefined,
      guardClose: () => undefined,
      setComposerIndents: () => undefined,
      finishClose: jest.fn(),
    };
    const modules = windowHostWith(host);
    try {
      await act(async () => {
        await sender.mailboxes.load();
      });
      await render(<App sender={sender} />);
      await compose('Lease');
      sender.storage.pickNext('files', [
        { name: 'tour.mov', type: 'video/quicktime', oversized: 'true' },
      ]);
      await press('Attach Files…');
      await screen.findByLabelText(
        'tour.mov, Not added: too large for Drafts on this device',
      );
      // Send asks about the file that was not added; Quit then asks to save the Draft.
      await press('Send');
      await act(async () => {
        DeviceEventEmitter.emit('windowShouldClose', {
          window: 'inbox-window-composer',
          quitting: true,
        });
      });
      expect(sheetsShown().map(({ title }) => title)).toStrictEqual([
        'Send without 1 attachment?',
        'Do you want to save this message as a draft?',
      ]);
      await act(async () => {
        chooseSheetButton('Send Without It');
      });
      await waitFor(() => {
        expect(host.finishClose).toHaveBeenCalledWith(
          'inbox-window-composer',
          true,
        );
      });
      expect(screen.queryByLabelText('Subject')).toBeNull();
      expect(sheetsShown()).toStrictEqual([]);
      await later(sender, 10_000);
      expect(sender.gmail.sends).toHaveLength(1);
    } finally {
      modules.mockRestore();
      sender.storage.release();
      sender.outbox.dispose();
    }
  });

  it('shows an inline image again once Send verifies it after a locked check', async () => {
    expect.hasAssertions();
    const sender = device();
    let finishThumbnail: () => void = () => undefined;
    // oxlint-disable-next-line promise/avoid-new -- Verify status before the thumbnail read finishes.
    const thumbnail = new Promise<undefined>((resolve) => {
      finishThumbnail = () => resolve(undefined);
    });
    try {
      await act(async () => {
        await sender.mailboxes.load();
      });
      await render(<App sender={sender} />);
      await compose('Charts');
      sender.storage.addFile('file:///chart.png', 'chart');
      sender.storage.addFile('file:///photo.png', 'photo');
      const locked = jest
        .spyOn(sender.storage.native, 'readDraftAsset')
        .mockRejectedValueOnce(
          Object.assign(new Error('Storage locked'), { code: 'locked' }),
        );
      sender.storage.pickNext('photos', [
        { uri: 'file:///chart.png', name: 'chart.png', type: 'image/png' },
      ]);
      await press('Insert Image…');
      await screen.findByLabelText(
        'chart.png, 5 bytes · Not checked while private storage is locked',
      );
      locked.mockRestore();
      sender.storage.pickNext('photos', [
        { uri: 'file:///photo.png', name: 'photo.png', type: 'image/png' },
      ]);
      await press('Insert Image…');
      await screen.findByLabelText('Inline image photo.png');
      // Send verifies chart.png, then refuses the damaged photo.png that follows it.
      const read = sender.storage.native.readDraftAsset;
      jest
        .spyOn(sender.storage.native, 'readDraftAsset')
        .mockImplementation(async (...args) => {
          await thumbnail;
          return read(...args);
        })
        .mockImplementationOnce(read)
        .mockImplementationOnce(async (...args) => {
          sender.storage.damage(args[1].id);
          return read(...args);
        });

      await press('Send');

      await expect(
        screen.findByLabelText('photo.png, 5 bytes · Damaged on this device'),
      ).resolves.toBeOnTheScreen();
      expect(screen.getByLabelText('chart.png, 5 bytes')).toBeOnTheScreen();
      await act(async () => {
        finishThumbnail();
        await thumbnail;
      });
      await expect(
        screen.findByLabelText('Inline image chart.png'),
      ).resolves.toBeOnTheScreen();
      expect(screen.getByLabelText('chart.png, 5 bytes')).toBeOnTheScreen();
    } finally {
      finishThumbnail();
      sender.outbox.dispose();
    }
  });

  it.each([
    {
      purpose: 'rewrite',
      capture: 'Rewrite',
      applyLabel: 'Replace your text with this rewrite',
      region: 'Rewrite of your text',
      context: {},
    },
    {
      purpose: 'reply',
      capture: 'Suggest Reply',
      applyLabel: 'Replace your reply with this suggestion',
      region: 'Suggested reply',
      context: {
        response: {
          kind: 'reply',
          message: 'source',
          thread: { connection: alex, id: 'thread' },
          references: [],
        },
        quoted: [{ kind: 'paragraph', spans: [{ text: 'Lunch tomorrow?' }] }],
      },
    },
  ] as const)(
    'retires $purpose assistance during Send, including queued actions, and restores it after refusal',
    async ({ purpose, capture, applyLabel, region, context }) => {
      expect.hasAssertions();
      const sender = device();
      const native: NativeAssistance = {
        availability: () => Promise.resolve('available'),
        summarize: () => Promise.reject(new Error('unused')),
        rewrite: () => Promise.resolve('Reviewed text'),
        suggestReply: () => Promise.resolve('Reviewed text'),
        cancel: () => Promise.resolve(null),
      };
      try {
        await sender.drafts.load();
        await sender.mailboxes.load();
        const id = await sender.drafts.create({
          id: alex,
          address: 'alex@example.invalid',
        });
        ok(id);
        await sender.drafts.fill(
          id,
          (draft) => ({
            ...draft,
            subject: 'Lunch',
            to: [{ address: 'sam@example.invalid' }],
            body: [{ kind: 'paragraph', spans: [{ text: 'See you' }] }],
            ...context,
          }),
          [],
        );
        await render(
          <AssistanceContext value={native}>
            <App sender={sender} />
          </AssistanceContext>,
        );
        await press(
          'Draft. Lunch. To sam@example.invalid. From alex@example.invalid',
        );
        await press('Writing tools');
        await chooseMenuItem(capture);
        await screen.findByText('Reviewed text');
        const writingTools = queuedPress('Writing tools', 'onSelect');
        const apply = queuedPress(applyLabel);
        const close = queuedPress('Keep your text and close this suggestion');
        sender.storage.hold();
        sender.storage.failNextCommit('locked');
        await act(async () => {
          const pressed = fireEvent.press(
            screen.getByRole('button', { name: 'Send' }),
          );
          apply();
          close();
          writingTools({ nativeEvent: { id: purpose } });
          await pressed;
        });
        expect(screen.queryByLabelText(region)).toBeNull();
        expect(
          screen.getByRole('button', { name: 'Writing tools' }),
        ).toBeDisabled();
        expect(screen.getByLabelText('Message body')).toHaveTextContent(
          'See you',
          { exact: true },
        );
        await act(async () => {
          sender.storage.release();
        });
        await screen.findByRole('alert', {
          name: 'This message wasn’t sent. It stays open. Choose Send to try again.',
        });
        expect(
          screen.getByRole('button', { name: 'Writing tools' }),
        ).not.toBeDisabled();
        await press('Writing tools');
        await chooseMenuItem(capture);
        await screen.findByText('Reviewed text');
        await press(applyLabel);
        expect(screen.getByLabelText('Message body')).toHaveTextContent(
          'Reviewed text',
          { exact: true },
        );
        await press('Send');
        await waitFor(() => {
          expect(screen.queryByLabelText('Subject')).toBeNull();
        });
        expect(draftsOf(sender.drafts.getSnapshot())).toStrictEqual([]);
        await later(sender, 10_000);
        expect(sender.gmail.sends).toHaveLength(1);
        expect(sender.gmail.sends[0]?.raw).toContain('Subject: Lunch');
      } finally {
        sender.storage.release();
        sender.outbox.dispose();
      }
    },
  );

  it('never shows a Draft as unavailable while Send, Discard or Close closes its composer', async () => {
    expect.hasAssertions();
    const sender = device();
    // Whether each commit after the first render shows the fallback for an unavailable Draft.
    const unavailable: boolean[] = [];
    let record = () => 0;
    try {
      await act(async () => {
        await sender.mailboxes.load();
      });
      await render(
        <Profiler
          id="composer"
          onRender={() => record()}>
          <App sender={sender} />
        </Profiler>,
      );
      // The screen can be queried once render returns.
      record = () =>
        unavailable.push(
          screen.queryByText('This Draft is not available.') !== null,
        );
      await compose('Lunch');
      await press('Send');
      expect(screen.queryByLabelText('Subject')).toBeNull();
      await compose('Dinner');
      await act(async () => {
        await sender.drafts.save();
      });
      await press('Compose actions');
      await chooseMenuItem('Discard');
      await press('Discard Draft');
      expect(screen.queryByLabelText('Subject')).toBeNull();
      await press('New Message');
      await press('Close');

      expect(screen.queryByLabelText('Subject')).toBeNull();
      expect(unavailable).toContain(false);
      expect(unavailable).not.toContain(true);
    } finally {
      sender.outbox.dispose();
    }
  });

  it('closes a Draft its refused Send stored without asking to save it', async () => {
    expect.hasAssertions();
    const sender = device();
    try {
      await act(async () => {
        await sender.mailboxes.load();
      });
      const listeners = jest.mocked(AppState.addEventListener).mock.calls
        .length;
      await render(<App sender={sender} />);
      await compose('Lunch');
      await fireEvent(screen.getByLabelText('To'), 'submitEditing');
      await act(async () => {
        for (const [, listener] of jest
          .mocked(AppState.addEventListener)
          .mock.calls.slice(listeners)) {
          listener('active');
        }
        await Promise.resolve();
      });
      await waitFor(() => {
        expect(sender.storage.recoveryRecords().size).toBe(1);
      });
      await attachUncheckedFile(sender);
      await press('Send');
      await screen.findByRole('alert', {
        name: 'Some files are not ready to send. Remove them, or wait until they are added.',
      });
      // The refused Send saved the Draft, so its recovery record goes while the composer stays.
      await waitFor(() => {
        expect(sender.storage.recoveryRecords().size).toBe(0);
      });
      await press('Close');
      expect(sheetShown()).toBeUndefined();
      expect(screen.queryByLabelText('Subject')).toBeNull();
      expect(sender.storage.stored()?.document).toContain('Lunch');
    } finally {
      sender.storage.release();
      sender.outbox.dispose();
    }
  });

  it('restores editing after refused admission and saves the next edits', async () => {
    expect.hasAssertions();
    const sender = device();
    try {
      await act(async () => {
        await sender.mailboxes.load();
      });
      await render(<App sender={sender} />);
      await compose('Lunch');
      await act(async () => {
        await sender.drafts.save();
      });
      await fireEvent(screen.getByLabelText('To'), 'submitEditing');
      await attachUncheckedFile(sender);
      await press('Send');
      await screen.findByRole('alert', {
        name: 'Some files are not ready to send. Remove them, or wait until they are added.',
      });
      expect(screen.getByLabelText('Subject')).toHaveProp('editable', true);
      for (const field of ['To', 'Subject', 'Message body']) {
        expect(screen.getByLabelText(field)).not.toBeDisabled();
      }
      expect(screen.queryByRole('header', { name: 'Outbox' })).toBeNull();
      await fireEvent.changeText(
        screen.getByLabelText('Subject'),
        'After refusal',
      );
      await fireEvent.changeText(
        screen.getByLabelText('Message body'),
        'Kept edits',
      );
      await press('Close');
      await act(async () => {
        chooseSheetButton('Save');
      });
      await press(
        'Draft. After refusal. To sam@example.invalid. From alex@example.invalid',
      );
      expect(screen.getByLabelText('Subject')).toHaveProp(
        'value',
        'After refusal',
      );
      expect(screen.getByLabelText('Message body')).toHaveTextContent(
        'Kept edits',
      );
      expect(sender.storage.stored()?.document).toContain('After refusal');
    } finally {
      sender.storage.release();
      sender.outbox.dispose();
    }
  });

  it('keeps a long Outbox virtualized and hides it during received-mail search', async () => {
    expect.hasAssertions();
    const sender = device();
    try {
      const entries = Array.from({ length: 100 }, (_, index) => ({
        id: `queued${index}`,
        state: 'unknown',
        message: { segments: [{ text: 'Synthetic message' }], size: 17 },
        sendAt: clock.now,
        draft: {
          id: `queued${index}`,
          connection: alex,
          from: 'alex@example.invalid',
          to: [{ address: 'sam@example.invalid' }],
          cc: [],
          bcc: [],
          subject: `Queued ${index}`,
          body: [{ kind: 'paragraph', spans: [] }],
          updatedAt: clock.now,
        },
      }));
      await sender.storage.native.commitDrafts(account, 0, {
        document: JSON.stringify({ version: 1, drafts: [], outbox: entries }),
        keep: [],
      });
      await act(async () => {
        await sender.mailboxes.load();
      });
      await render(<App sender={sender} />);
      expect(sender.drafts.getOutbox()).toHaveLength(100);
      await press('Outbox');
      expect(screen.getByRole('header', { name: 'Outbox' })).toBeOnTheScreen();
      const mounted = screen.getAllByLabelText(/^Queued \d+\. To/u);
      expect(mounted.length).toBeLessThan(100);
      expect(screen.queryByLabelText(/^Queued 99\. To/u)).toBeNull();
      await fireEvent.changeText(
        screen.getByLabelText('Search senders and subjects'),
        'Queued',
      );
      expect(screen.queryByRole('header', { name: 'Outbox' })).toBeNull();
      expect(screen.queryAllByLabelText(/^Queued \d+\. To/u)).toStrictEqual([]);
      await fireEvent.changeText(
        screen.getByLabelText('Search senders and subjects'),
        '',
      );
      expect(screen.getByRole('header', { name: 'Outbox' })).toBeOnTheScreen();
    } finally {
      sender.outbox.dispose();
      await screen.unmount();
    }
  });

  it('keeps a restored Outbox chosen until its Drafts load (#3369)', async () => {
    expect.hasAssertions();
    const sender = device();
    try {
      await sender.storage.native.commitDrafts(account, 0, {
        document: JSON.stringify({
          version: 1,
          drafts: [],
          outbox: [
            {
              id: 'queued',
              state: 'unknown',
              message: { segments: [{ text: 'Synthetic message' }], size: 17 },
              sendAt: clock.now,
              draft: {
                id: 'queued',
                connection: alex,
                from: 'alex@example.invalid',
                to: [{ address: 'sam@example.invalid' }],
                cc: [],
                bcc: [],
                subject: 'Queued',
                body: [{ kind: 'paragraph', spans: [] }],
                updatedAt: clock.now,
              },
            },
          ],
        }),
        keep: [],
      });
      await act(async () => {
        await sender.mailboxes.load();
      });
      await render(
        <App
          sender={sender}
          initialView={{ outbox: true }}
        />,
      );
      await expect(
        screen.findByRole('header', { name: 'Outbox' }),
      ).resolves.toBeOnTheScreen();
    } finally {
      sender.outbox.dispose();
      await screen.unmount();
    }
  });

  it('explains a refused Send, a refusal by Gmail and an unknown outcome, and recovers each', async () => {
    expect.hasAssertions();
    const sender = device();
    const announce = jest.mocked(AccessibilityInfo.announceForAccessibility);
    const queued = jest.mocked(
      AccessibilityInfo.announceForAccessibilityWithOptions,
    );
    announce.mockClear();
    queued.mockClear();
    try {
      await act(async () => {
        await sender.mailboxes.load();
      });
      await render(<App sender={sender} />);
      await press('New Message');

      // Send waits for a recipient, and the To field says so before anything is pressed.
      const required = 'Add a recipient to send.';
      expect(screen.getByRole('button', { name: 'Send' })).toBeDisabled();
      expect(screen.getByLabelText(required)).toBeOnTheScreen();
      await fireEvent.changeText(screen.getByLabelText('To'), 'sam@example');
      await fireEvent(screen.getByLabelText('To'), 'blur');
      const incomplete =
        '“sam@example” is not a complete address. Correct it to send.';
      expect(screen.getByLabelText(incomplete)).toBeOnTheScreen();
      // Leaving the field says why once, and the field keeps the reason as its hint.
      expect(announce.mock.calls).toStrictEqual([[incomplete]]);
      expect(screen.getByLabelText('To')).toHaveProp(
        'accessibilityHint',
        incomplete,
      );
      announce.mockClear();
      expect(screen.queryByLabelText(required)).toBeNull();
      expect(screen.getByRole('button', { name: 'Send' })).toBeDisabled();
      await fireEvent.changeText(
        screen.getByLabelText('To'),
        'sam@example.invalid',
      );
      await fireEvent(screen.getByLabelText('To'), 'submitEditing');
      expect(screen.queryByLabelText(/is not a complete address/u)).toBeNull();
      expect(screen.getByRole('button', { name: 'Send' })).not.toBeDisabled();
      // Undo returns the address to the field as text, which Send would still accept.
      await press('Undo');
      expect(screen.getByLabelText('To')).toHaveDisplayValue(
        'sam@example.invalid',
      );
      expect(screen.queryByLabelText(/is not a complete address/u)).toBeNull();
      expect(screen.getByRole('button', { name: 'Send' })).not.toBeDisabled();
      await fireEvent(screen.getByLabelText('To'), 'submitEditing');
      await press('To: sam@example.invalid');
      expect(screen.getByLabelText(required)).toBeOnTheScreen();
      expect(screen.getByRole('button', { name: 'Send' })).toBeDisabled();
      await press('Undo');
      expect(
        screen.getByRole('button', { name: 'To: sam@example.invalid' }),
      ).toBeOnTheScreen();
      expect(screen.queryByLabelText(required)).toBeNull();
      await press('Compose actions');
      await chooseMenuItem('Discard');
      await press('Discard Draft');
      // Gmail refuses the first, keeps the second without answering, and answers the third with
      // a server error without keeping it.
      sender.gmail.failSend(
        { status: 400, body: '{}' },
        { lost: true },
        { status: 503, body: '{}' },
      );
      await compose('Refused');
      await press('Send');
      await later(sender, 10_000);
      await press('Outbox');
      expect(
        screen.getByLabelText(
          'Refused. To sam@example.invalid. Not sent. Gmail refused this message.',
        ),
      ).toBeOnTheScreen();
      await press('Edit');
      expect(screen.getByLabelText('Subject')).toHaveProp('value', 'Refused');
      await press('Compose actions');
      await chooseMenuItem('Discard');
      await press('Discard Draft');
      await compose('Lost');
      await press('Send');
      await compose('Unknown');
      await press('Send');
      await later(sender, 10_000);
      await press('Outbox');

      // Gmail's Sent mailbox confirms the lost answer, which leaves the Outbox.
      expect(screen.queryByLabelText(/^Lost\./u)).toBeNull();
      expect(
        screen.getByLabelText(
          'Unknown. To sam@example.invalid. Delivery unknown. Check Sent in Gmail before sending it again.',
        ),
      ).toBeOnTheScreen();
      await press('Check Again');
      await expect(
        screen.findByText(
          'Gmail did not confirm this message. Check Sent in Gmail.',
        ),
      ).resolves.toBeOnTheScreen();
      // A slow check must not dismiss the warning opened while it was pending.
      let release: () => void = () => undefined;
      // oxlint-disable-next-line promise/avoid-new -- Holds the external Gmail read while the person opens Edit.
      const pending = new Promise<boolean>((resolve) => {
        release = () => {
          resolve(true);
        };
      });
      const request = sender.gmail.native.gmailRequest;
      sender.gmail.native.gmailRequest = async (...args) => {
        sender.gmail.native.gmailRequest = request;
        await pending;
        return request(...args);
      };
      await press('Check Again');
      // Editing the unknown message asks first, because Gmail may already have it.
      await press('Edit');
      const warning =
        'Gmail may already have sent this message. Edit it only if it is not in Sent in Gmail.';
      expect(screen.getByText(warning)).toBeOnTheScreen();
      expect(screen.getByLabelText(warning)).toBeOnTheScreen();
      await act(async () => {
        release();
      });
      expect(screen.getByText(warning)).toBeOnTheScreen();
      await press('Cancel');
      expect(screen.queryByText(warning)).toBeNull();
      // A successful Send closes its composer, without leaving an unavailable Draft behind.
      expect(screen.queryByText('This Draft is not available.')).toBeNull();
      await press('Edit');
      const refused =
        '“Unknown” wasn’t returned to Drafts. It’s still in the Outbox. Choose Try Again to return it.';
      const shown = 'Couldn’t return “Unknown” to Drafts.';
      const undo = jest.spyOn(sender.outbox, 'undo');
      sender.storage.hold();
      sender.storage.failNextCommit('locked');
      await press('Edit Anyway');
      // Cancel supersedes the pending Edit, even when storage refuses it afterward.
      await press('Cancel');
      await act(async () => {
        sender.storage.release();
        await Promise.all(undo.mock.results.map(({ value }) => value));
      });
      undo.mockRestore();
      expect(screen.queryByText('Try Again')).toBeNull();
      expect(announce.mock.calls.map(([words]) => words)).not.toContain(
        refused,
      );
      await press('Edit');
      sender.storage.failNextCommit('locked');
      await press('Edit Anyway');
      expect(screen.getByText(shown)).toBeOnTheScreen();
      // Cancelling the warning is the next Outbox action, so the older refusal leaves.
      await press('Cancel');
      await waitFor(() => {
        expect(screen.queryByText(shown)).toBeNull();
      });
      await press('Edit');
      await press('Edit Anyway');
      expect(screen.getByLabelText('Subject')).toHaveProp('value', 'Unknown');
      await later(sender, 60_000);
      expect(sender.gmail.sends).toHaveLength(1);
      // VoiceOver hears each refusal, each change of where a message stands and each answer to
      // Check Again once, in order; a message confirmed in Sent leaves the Outbox silently.
      const row = (subject: string, status: string) =>
        `${subject}. To sam@example.invalid. ${status}`;
      const unknown =
        'Delivery unknown. Check Sent in Gmail before sending it again.';
      const unconfirmed =
        'Gmail did not confirm this message. Check Sent in Gmail.';
      expect(queued.mock.calls).toStrictEqual([
        [row('Refused', 'Sending soon'), { queue: true }],
        [row('Refused', 'Sending…'), { queue: true }],
        [
          row('Refused', 'Not sent. Gmail refused this message.'),
          { queue: true },
        ],
        [row('Lost', 'Sending soon'), { queue: true }],
        [row('Unknown', 'Sending soon'), { queue: true }],
        [row('Lost', 'Sending…'), { queue: true }],
        [row('Lost', unknown), { queue: true }],
        [row('Unknown', 'Sending…'), { queue: true }],
        [row('Unknown', unknown), { queue: true }],
        [unconfirmed, { queue: true }],
        [unconfirmed, { queue: true }],
      ]);
      expect(announce.mock.calls.map(([words]) => words)).toStrictEqual([
        'Discard this Draft? It is deleted from this device.',
        'Discard this Draft? It is deleted from this device.',
        warning,
        warning,
        warning,
        refused,
        warning,
      ]);
    } finally {
      sender.storage.release();
      sender.outbox.dispose();
    }
  });

  it('keeps a message storage refused to return, and Try Again returns it', async () => {
    expect.hasAssertions();
    const sender = device();
    const announce = jest.mocked(AccessibilityInfo.announceForAccessibility);
    announce.mockClear();
    try {
      await act(async () => {
        await sender.mailboxes.load();
      });
      await render(<App sender={sender} />);
      await compose('Lisbon');
      await press('Send');
      // The admitted Draft leaves the store before Send settles, and the composer still closes.
      expect(screen.queryByText('This Draft is not available.')).toBeNull();
      await press('Outbox');
      sender.storage.failNextCommit('locked');
      await press('Undo');
      // The row stays as it was, and the refusal is heard at once. The toast shows the frames'
      // shorter line; VoiceOver hears the whole sentence.
      const refused =
        '“Lisbon” wasn’t returned to Drafts. It’s still in the Outbox. Choose Try Again to return it.';
      expect(
        screen.getByText('Couldn’t return “Lisbon” to Drafts.'),
      ).toBeOnTheScreen();
      expect(screen.getByLabelText(refused)).toBeOnTheScreen();
      expect(
        screen.getByLabelText('Lisbon. To sam@example.invalid. Sending soon'),
      ).toBeOnTheScreen();
      expect(screen.queryByLabelText('Subject')).toBeNull();
      expect(announce.mock.calls).toStrictEqual([[refused]]);
      await press('Try Again');
      await expect(screen.findByLabelText('Subject')).resolves.toHaveProp(
        'value',
        'Lisbon',
      );
      expect(screen.queryByLabelText(refused)).toBeNull();
      expect(screen.queryByRole('header', { name: 'Outbox' })).toBeNull();
      expect(announce.mock.calls).toStrictEqual([[refused]]);
      await later(sender, 10_000);
      expect(sender.gmail.sends).toStrictEqual([]);
    } finally {
      sender.outbox.dispose();
    }
  });

  it('retires a refusal once the message starts sending', async () => {
    expect.hasAssertions();
    const sender = device();
    try {
      await act(async () => {
        await sender.mailboxes.load();
      });
      await render(<App sender={sender} />);
      // Gmail keeps the message without answering, and Sent cannot be read.
      sender.gmail.failSend({ lost: true });
      sender.gmail.native.gmailRequest = () =>
        Promise.reject(
          Object.assign(new Error('Synthetic failure'), {
            code: 'unavailable',
          }),
        );
      await compose('Lisbon');
      await press('Send');
      // The admitted Draft leaves the store before Send settles, and the composer still closes.
      expect(screen.queryByText('This Draft is not available.')).toBeNull();
      await press('Outbox');
      sender.storage.failNextCommit('locked');
      await press('Undo');
      expect(
        screen.getByText('Couldn’t return “Lisbon” to Drafts.'),
      ).toBeOnTheScreen();
      await later(sender, 10_000);
      // Returning it now needs the Edit Anyway warning, so the old Try Again does not come back.
      expect(
        screen.getByLabelText(
          'Lisbon. To sam@example.invalid. Delivery unknown. Check Sent in Gmail before sending it again.',
        ),
      ).toBeOnTheScreen();
      expect(
        screen.queryByText('Couldn’t return “Lisbon” to Drafts.'),
      ).toBeNull();
    } finally {
      sender.outbox.dispose();
    }
  });

  it('says a message is in Sent only when Check Again finds it there', async () => {
    expect.hasAssertions();
    const sender = device();
    const queued = jest.mocked(
      AccessibilityInfo.announceForAccessibilityWithOptions,
    );
    try {
      await act(async () => {
        await sender.mailboxes.load();
      });
      await render(<App sender={sender} />);
      // Gmail keeps the message without answering, and Sent cannot be read until Check Again.
      sender.gmail.failSend({ lost: true });
      const request = sender.gmail.native.gmailRequest;
      sender.gmail.native.gmailRequest = () =>
        Promise.reject(
          Object.assign(new Error('Synthetic failure'), {
            code: 'unavailable',
          }),
        );
      await compose('Lisbon');
      await press('Send');
      await later(sender, 10_000);
      await press('Outbox');
      expect(
        screen.getByLabelText(
          'Lisbon. To sam@example.invalid. Delivery unknown. Check Sent in Gmail before sending it again.',
        ),
      ).toBeOnTheScreen();
      queued.mockClear();
      sender.gmail.native.gmailRequest = request;
      await press('Check Again');
      await waitFor(() => {
        expect(screen.queryByLabelText(/^Lisbon\./u)).toBeNull();
      });
      expect(queued.mock.calls).toStrictEqual([
        ['Lisbon is in Sent.', { queue: true }],
      ]);
    } finally {
      sender.outbox.dispose();
    }
  });

  it('announces each change of an Outbox message once, however many windows list mail', async () => {
    expect.hasAssertions();
    const sender = device();
    const announce = jest.mocked(AccessibilityInfo.announceForAccessibility);
    const queued = jest.mocked(
      AccessibilityInfo.announceForAccessibilityWithOptions,
    );
    announce.mockClear();
    queued.mockClear();
    try {
      await act(async () => {
        await sender.mailboxes.load();
      });
      const { rerender } = await render(<App sender={sender} />);
      sender.gmail.failSend({ status: 400, body: '{}' });
      await compose('Twice');
      await press('Send');
      // A second window opening on the same Outbox repeats nothing it already said. Neither shows
      // the Outbox, and VoiceOver still hears where the message stands.
      await rerender(
        <>
          <App sender={sender} />
          <App sender={sender} />
        </>,
      );
      await later(sender, 10_000);
      const refused =
        'Twice. To sam@example.invalid. Not sent. Gmail refused this message.';
      expect(screen.queryByLabelText(refused)).toBeNull();
      expect(queued.mock.calls.map(([words]) => words)).toStrictEqual([
        'Twice. To sam@example.invalid. Sending soon',
        'Twice. To sam@example.invalid. Sending…',
        refused,
      ]);
    } finally {
      sender.outbox.dispose();
    }
  });

  it('says in a toast when a send is refused or its outcome becomes unknown, and View in Outbox shows it', async () => {
    expect.hasAssertions();
    const sender = device();
    try {
      await act(async () => {
        await sender.mailboxes.load();
      });
      const { rerender } = await render(<App sender={sender} />);
      sender.gmail.failSend(
        { status: 400, body: '{}' },
        { status: 503, body: '{}' },
      );
      await compose('Refused');
      await press('Send');
      // The toast shows while another message is being written.
      await compose('Unknown');
      await later(sender, 10_000);
      expect(screen.getByText('Message wasn’t sent')).toBeOnTheScreen();
      expect(
        screen.getByRole('button', { name: 'View in Outbox' }),
      ).toBeOnTheScreen();

      // A newer change shows its own toast, and a window of another Mail Profile shows nothing.
      await press('Send');
      await rerender(
        <>
          <App sender={sender} />
          <App
            sender={sender}
            profile="work"
          />
        </>,
      );
      await later(sender, 10_000);
      expect(screen.getAllByText('Sending status unknown')).toHaveLength(1);
      expect(screen.getAllByText('Message wasn’t sent')).toHaveLength(1);

      // A window opened since shows nothing for sends that already needed attention.
      await rerender(
        <>
          <App sender={sender} />
          <App sender={sender} />
        </>,
      );
      expect(screen.getAllByText('Sending status unknown')).toHaveLength(1);

      // View in Outbox ends a search, which would list mail instead, and the toasts leave.
      const field = screen.getAllByLabelText('Search senders and subjects')[0]!;
      await fireEvent.changeText(field, 'Refused');
      await act(async () => {
        await fireEvent.press(
          screen.getAllByRole('button', { name: 'View in Outbox' })[0]!,
        );
      });
      expect(screen.getByRole('header', { name: 'Outbox' })).toBeOnTheScreen();
      expect(
        screen.getByLabelText(
          'Unknown. To sam@example.invalid. Delivery unknown. Check Sent in Gmail before sending it again.',
        ),
      ).toBeOnTheScreen();
      await waitFor(() => {
        expect(screen.queryByText('Sending status unknown')).toBeNull();
      });
      expect(screen.queryByText('Message wasn’t sent')).toBeNull();
      expect(sender.gmail.sends).toHaveLength(0);
    } finally {
      sender.outbox.dispose();
    }
  });

  it('shows one toast for each outcome reached at once, until its sends move on', async () => {
    expect.hasAssertions();
    const sender = device();
    try {
      await act(async () => {
        await sender.mailboxes.load();
      });
      await render(<App sender={sender} />);
      sender.gmail.failSend(
        { status: 400, body: '{}' },
        { status: 400, body: '{}' },
        { status: 503, body: '{}' },
        { status: 400, body: '{}' },
      );
      for (const subject of ['One', 'Two', 'Three']) {
        await compose(subject);
        await press('Send');
      }
      await later(sender, 10_000);
      expect(screen.getAllByText('Message wasn’t sent')).toHaveLength(1);
      expect(screen.getAllByText('Sending status unknown')).toHaveLength(1);

      // A send that moves on, as when another window edits it, takes only its own outcome's toast.
      const unknown = sender.outbox
        .getSnapshot()
        .find(({ state }) => state === 'unknown');
      await act(async () => {
        await sender.outbox.undo(unknown!.id);
      });
      await waitFor(() => {
        expect(screen.queryByText('Sending status unknown')).toBeNull();
      });
      expect(screen.getByText('Message wasn’t sent')).toBeOnTheScreen();

      // A further refusal leaves the open toast in place, so focus on View in Outbox stays.
      const view = screen.getByRole('button', { name: 'View in Outbox' });
      await compose('Four');
      await press('Send');
      await later(sender, 10_000);
      expect(view).toBeOnTheScreen();
      expect(screen.getAllByText('Message wasn’t sent')).toHaveLength(1);
    } finally {
      sender.outbox.dispose();
    }
  });

  it('names no provider for an unknown message whose mailbox is no longer listed', async () => {
    expect.hasAssertions();
    const sender = device();
    try {
      await act(async () => {
        await sender.mailboxes.load();
      });
      const { rerender } = await render(<App sender={sender} />);
      sender.gmail.failSend({ status: 503, body: '{}' });
      await compose('Unknown');
      await press('Send');
      await later(sender, 10_000);
      await press('Outbox');
      // The mailbox is removed: nothing tells the person to look in Gmail.
      await rerender(
        <App
          listed={[]}
          sender={sender}
        />,
      );
      expect(
        screen.getByLabelText(
          'Unknown. To sam@example.invalid. Delivery unknown. Check the Sent folder of the mailbox it was sent from before sending it again.',
        ),
      ).toBeOnTheScreen();
    } finally {
      sender.outbox.dispose();
    }
  });
});
