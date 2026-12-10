import { ok } from 'node:assert/strict';

import type { Draft } from '@private-email/mail-core/drafts';

import { createDrafts, draftsOf } from '@private-email/mail-core/drafts';
import { createMailboxes } from '@private-email/mail-core/mailboxes';
import { createOutbox } from '@private-email/mail-core/outbox';
import { defaultProfile } from '@private-email/mail-core/registration';
import { createSendReminders } from '@private-email/mail-core/send-reminders';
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
} from '@testing-library/react-native';

import { App, alex, registration } from './evaluation-app.tsx';
import {
  chooseClose,
  commandReturn,
  lastCommand,
  press,
  simulatedPage,
} from './evaluation-page.ts';
import { remindFromSendMenu, sendMenuItem } from './send-menu.tsx';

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

const account = 'synthetic-product-account';
const paragraph = (text: string) => ({
  kind: 'paragraph' as const,
  spans: [{ text }],
});

// A stored Draft to Sam, this device's Outbox and its Send Reminder storage, which accepts every
// write.
const device = async ({
  to = ['sam@example.invalid'],
  attachments = [],
  beforeWrite = () => Promise.resolve(),
}: Readonly<{
  to?: readonly string[];
  attachments?: Draft['attachments'];
  // Runs before each reminder write is stored.
  beforeWrite?: () => Promise<void>;
}> = {}) => {
  const storage = createSyntheticDrafts(() => account);
  const drafts = createDrafts(storage.native, registration);
  await drafts.load();
  await drafts.create({ id: alex, address: 'alex@example.invalid' });
  const [created] = draftsOf(drafts.getSnapshot());
  ok(created, 'Expected the created Draft');
  await drafts.update(
    { ...created, to: to.map((address) => ({ address })), attachments },
    created,
  );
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
  const saved = { revision: 0, document: null as string | null };
  const reminders = createSendReminders(
    {
      openSendReminders: () => Promise.resolve({ owner: account, ...saved }),
      commitSendReminders: async (owner, revision, document) => {
        await beforeWrite();
        Object.assign(saved, { revision: revision + 1, document });
        return { owner, revision: saved.revision };
      },
    },
    registration,
  );
  return { drafts, outbox, reminders, id: created.id };
};

// Opens the stored Draft in the page composer and waits until its page is ready.
const open = async (sender: Awaited<ReturnType<typeof device>>) => {
  await render(
    <App
      drafts={sender.drafts}
      outbox={sender.outbox}
      sendReminders={sender.reminders}
    />,
  );
  await press(/^Draft\./u);
  await simulatedPage().report({});
};

// The page acknowledges the freeze a Save Draft, Send or reminder starts with.
const acknowledge = async () => {
  await simulatedPage().report({ frozen: true });
};

// Chooses Remind Me to Send… › Tomorrow Morning.
const chooseTomorrow = async () => {
  await remindFromSendMenu();
  await act(async () => {
    await fireEvent.press(
      screen.getByRole('button', { name: /^Tomorrow Morning, /u }),
    );
  });
  await acknowledge();
};

const remindTomorrow = async () => {
  await chooseTomorrow();
  await screen.findByText(/^Reminder for tomorrow/u);
};

describe('the Tiptap evaluation composer’s Send menu', () => {
  // oxlint-disable-next-line vitest/no-hooks -- Each reminder is chosen at the same noon, so Tomorrow Morning reads as tomorrow.
  beforeEach(() => {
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
    jest.setSystemTime(Date.UTC(2026, 9, 9, 12));
  });
  // oxlint-disable-next-line vitest/no-hooks -- Every test runs on the same controlled clock.
  afterEach(() => {
    jest.useRealTimers();
  });

  it('dims Send Now while Send can’t send, for a file that was not added', async () => {
    expect.hasAssertions();
    const sender = await device({
      attachments: [
        {
          id: 'failed',
          name: 'chart.png',
          type: 'image/png',
          state: 'failed',
        },
      ],
    });
    try {
      await open(sender);
      expect(sendMenuItem('Send Now').disabled).toBe(true);
    } finally {
      sender.outbox.dispose();
    }
  });

  it('ignores another reminder until the pending one is stored', async () => {
    expect.hasAssertions();
    const held = Promise.withResolvers<undefined>();
    const writing = Promise.withResolvers<undefined>();
    let writes = 0;
    const sender = await device({
      beforeWrite: async () => {
        writes += 1;
        writing.resolve(undefined);
        await held.promise;
      },
    });
    try {
      await open(sender);
      await chooseTomorrow();
      await writing.promise;
      await remindFromSendMenu();
      const before = lastCommand();
      await act(async () => {
        await fireEvent.press(
          screen.getByRole('button', { name: /^Tomorrow Morning, /u }),
        );
      });
      expect(lastCommand()).toBe(before);
      await act(async () => {
        held.resolve(undefined);
      });
      await screen.findByText(/^Reminder for tomorrow/u);
      expect(writes).toBe(1);
    } finally {
      sender.outbox.dispose();
    }
  });

  it('reports a reminder whose page stopped before saving as not set', async () => {
    expect.hasAssertions();
    const sender = await device();
    try {
      await open(sender);
      await remindFromSendMenu();
      await act(async () => {
        await fireEvent.press(
          screen.getByRole('button', { name: /^Tomorrow Morning, /u }),
        );
      });
      await act(async () => {
        screen.getByTestId('message-webview').props.onError();
      });
      await screen.findByText(/^The new reminder wasn’t saved/u);
      expect(screen.queryByRole('button', { name: 'Try Again' })).toBeNull();
      await expect(
        sender.reminders.reminders(defaultProfile),
      ).resolves.toStrictEqual([]);
    } finally {
      sender.outbox.dispose();
    }
  });

  it('sends at once with Send Now, without the Undo Send Window', async () => {
    expect.hasAssertions();
    const sender = await device();
    try {
      await open(sender);
      await sendMenuItem('Send Now').choose();
      await acknowledge();
      await waitFor(() => {
        expect(screen.queryByTestId('message-webview')).toBeNull();
      });
      expect(sender.drafts.getOutbox()).toStrictEqual([
        expect.objectContaining({ id: sender.id, state: 'queued' }),
      ]);
    } finally {
      sender.outbox.dispose();
    }
  });

  it('presses Send for a hardware keyboard’s Command-Return in the page', async () => {
    expect.hasAssertions();
    const sender = await device({ to: [] });
    const send = jest.spyOn(sender.outbox, 'send');
    try {
      await open(sender);
      await simulatedPage().typed('Seats');
      // Without a recipient the Outbox refuses, as for a tap, and the Draft stays open.
      await commandReturn();
      await screen.findByText('Add a recipient before sending.');
      expect(sender.drafts.getOutbox()).toStrictEqual([]);
      await act(async () => {
        await fireEvent.changeText(
          screen.getByLabelText('To'),
          'sam@example.invalid',
        );
        await fireEvent(screen.getByLabelText('To'), 'submitEditing');
      });
      send.mockClear();
      await commandReturn();
      await waitFor(() => {
        expect(screen.queryByTestId('message-webview')).toBeNull();
      });
      // As Send with its Undo Send Window, rather than Send Now.
      expect(send.mock.calls).toStrictEqual([
        [expect.any(Function), undefined, undefined],
      ]);
      expect(sender.drafts.getOutbox()).toStrictEqual([
        expect.objectContaining({ id: sender.id, state: 'waiting' }),
      ]);
    } finally {
      sender.outbox.dispose();
    }
  });

  it('saves the page’s edits with a reminder, shows it and removes it', async () => {
    expect.hasAssertions();
    const sender = await device();
    try {
      await open(sender);
      await simulatedPage().typed('Keys');
      await remindTomorrow();
      // The reminder saved the page's edits and keeps the editor open.
      expect(draftsOf(sender.drafts.getSnapshot())[0]?.body).toStrictEqual([
        paragraph('Keys'),
      ]);
      expect(screen.getByTestId('message-webview')).toBeOnTheScreen();
      await expect(
        sender.reminders.reminders(defaultProfile),
      ).resolves.toStrictEqual([
        expect.objectContaining({ draft: sender.id, profile: defaultProfile }),
      ]);

      await press('Remove Reminder', false);
      await waitFor(() => {
        expect(screen.queryByText(/^Reminder for/u)).toBeNull();
      });
      await expect(
        sender.reminders.reminders(defaultProfile),
      ).resolves.toStrictEqual([]);
    } finally {
      sender.outbox.dispose();
    }
  });

  it('sets no reminder for an unchanged Draft another editor removed', async () => {
    expect.hasAssertions();
    const sender = await device();
    try {
      await open(sender);
      await act(async () => {
        await sender.drafts.discard(sender.id);
      });
      await chooseTomorrow();
      await screen.findByText(/^The new reminder wasn’t saved/u);
      expect(screen.queryByText(/^Reminder for/u)).toBeNull();
      await expect(
        sender.reminders.reminders(defaultProfile),
      ).resolves.toStrictEqual([]);
    } finally {
      sender.outbox.dispose();
    }
  });

  it('removes the reminder of a Draft it removes with Delete Draft', async () => {
    expect.hasAssertions();
    const sender = await device();
    try {
      await open(sender);
      await remindTomorrow();
      await simulatedPage().typed('Never mind');
      await chooseClose('Delete Draft');
      await waitFor(() => {
        expect(screen.queryByTestId('message-webview')).toBeNull();
      });
      await act(async () => {
        await expect(
          sender.reminders.reminders(defaultProfile),
        ).resolves.toStrictEqual([]);
      });
    } finally {
      sender.outbox.dispose();
    }
  });
});
