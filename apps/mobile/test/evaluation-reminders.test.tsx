import { ok } from 'node:assert/strict';

import type { Draft } from '@private-email/mail-core/drafts';

import { commandScript } from '@private-email/draft-editor/messages';
import { createDrafts, draftsOf } from '@private-email/mail-core/drafts';
import { createMailboxes } from '@private-email/mail-core/mailboxes';
import { createOutbox } from '@private-email/mail-core/outbox';
import { defaultProfile } from '@private-email/mail-core/registration';
import { imageCharacter } from '@private-email/mail-core/semantic-document';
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
import { Alert, ScrollView } from 'react-native';

import { App, alex, registration } from './evaluation-app.tsx';
import {
  chooseClose,
  commandReturn,
  lastAdded,
  lastCommand,
  press,
  simulatedPage,
} from './evaluation-page.ts';
import { remindFromSendMenu, sendMenuItem } from './send-menu.tsx';
import { choose as chooseFrom } from './system-menu.tsx';
import { injectedScripts } from './webview.tsx';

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
  quoted,
  beforeWrite = () => Promise.resolve(),
}: Readonly<{
  to?: readonly string[];
  quoted?: Draft['quoted'];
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
    {
      ...created,
      to: to.map((address) => ({ address })),
      ...(quoted === undefined ? {} : { quoted }),
    },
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
  return { storage, drafts, outbox, reminders, id: created.id };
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

  it('waits for a file being added, then asks to send without files that were not added', async () => {
    expect.hasAssertions();
    const sender = await device({ to: [] });
    const alert = jest.spyOn(Alert, 'alert').mockReturnValue(undefined);
    try {
      await open(sender);
      const attach = async (
        file:
          | Readonly<{ uri: string; name: string; type: string }>
          | Readonly<{ name: string; type: string; oversized: 'true' }>,
      ) => {
        sender.storage.pickNext('files', [file]);
        await chooseFrom('Add files', 'Attach File');
        const [added] = lastAdded().attachments;
        ok(added, `Expected ${file.name}`);
        return added;
      };
      sender.storage.addFile('file:///lease.pdf', 'lease');
      const lease = await attach({
        uri: 'file:///lease.pdf',
        name: 'lease.pdf',
        type: 'application/pdf',
      });
      const tour = await attach({
        name: 'tour.mov',
        type: 'video/quicktime',
        oversized: 'true',
      });
      // A file still being added keeps Send Now unavailable, and both name it. Send, which also
      // waits for a recipient, takes the person to To on iPhone.
      sender.storage.holdImports();
      sender.storage.addFile('file:///keys.pkpass', 'keys');
      const keys = await attach({
        uri: 'file:///keys.pkpass',
        name: 'keys.pkpass',
        type: 'application/vnd.apple.pkpass',
      });
      const page = simulatedPage();
      await page.report({
        document: [paragraph('Keys')],
        attachments: [lease, tour, keys],
      });
      await screen.findByLabelText('keys.pkpass, Importing…');
      expect({
        send: screen.getByRole('button', { name: 'Send' }).props
          .accessibilityHint,
        sendNow: sendMenuItem('Send Now'),
      }).toMatchObject({
        send: expect.stringContaining('keys.pkpass'),
        sendNow: {
          disabled: true,
          subtitle: expect.stringContaining('keys.pkpass'),
        },
      });
      await press('Cancel adding keys.pkpass', false);
      await act(async () => {
        sender.storage.releaseImports();
      });
      await screen.findByLabelText('keys.pkpass, Not added: cancelled');
      await screen.findByLabelText(
        'tour.mov, Not added: too large for Drafts on this device',
      );

      // Without a recipient Send waits for one, with no question and no removal.
      await commandReturn();
      await screen.findByText('Add a recipient to send.');
      await act(async () => {
        await fireEvent.changeText(
          screen.getByLabelText('To'),
          'sam@example.invalid',
        );
        await fireEvent(screen.getByLabelText('To'), 'submitEditing');
      });

      // Once only files that were not added are left, Send, Send Now and Command-Return ask
      // first, once however often they are chosen; Keep Editing changes nothing.
      expect({
        asked: alert.mock.calls.length,
        sendNow: sendMenuItem('Send Now'),
      }).toMatchObject({ asked: 0, sendNow: { disabled: false } });
      await press('Send', false);
      await sendMenuItem('Send Now').choose();
      await commandReturn(false);
      expect(alert.mock.calls).toStrictEqual([
        [
          'Send without 2 attachments?',
          'tour.mov is too large and keys.pkpass was cancelled. The other file will be sent.',
          [
            expect.objectContaining({ text: 'Send Without Them' }),
            expect.objectContaining({ text: 'Keep Editing', style: 'cancel' }),
          ],
          expect.anything(),
        ],
      ]);
      const answer = (choice: number) =>
        act(async () => {
          alert.mock.lastCall?.[2]?.[choice]?.onPress?.();
        });
      await answer(1);
      expect({
        queued: sender.drafts.getOutbox(),
        open: screen.queryByTestId('message-webview') !== null,
      }).toStrictEqual({ queued: [], open: true });

      // Send Without Them removes both in the page. A file the page first reports in that
      // version, after the answer, leaves the Draft open.
      sender.storage.addFile('file:///plan.pdf', 'plan');
      const plan = await attach({
        uri: 'file:///plan.pdf',
        name: 'plan.pdf',
        type: 'application/pdf',
      });
      await press('Send', false);
      await answer(0);
      await page.report({
        document: [paragraph('Keys')],
        attachments: [lease, plan],
      });
      await acknowledge();
      const stayed = {
        queued: sender.drafts.getOutbox(),
        open: screen.queryByTestId('message-webview') !== null,
      };

      // Send Now's Send Without It sends the files the question named at once, without the Undo
      // Send Window.
      const map = await attach({
        name: 'map.mov',
        type: 'video/quicktime',
        oversized: 'true',
      });
      await page.report({
        document: [paragraph('Keys')],
        attachments: [lease, plan, map],
      });
      await screen.findByLabelText(
        'map.mov, Not added: too large for Drafts on this device',
      );
      await sendMenuItem('Send Now').choose();
      await answer(0);
      await page.report({
        document: [paragraph('Keys')],
        attachments: [lease, plan],
      });
      await acknowledge();
      await waitFor(() => {
        expect(screen.queryByTestId('message-webview')).toBeNull();
      });
      const [queued] = sender.drafts.getOutbox();
      expect({
        stayed,
        removals: injectedScripts.filter((script) =>
          script.includes('"type":"remove"'),
        ),
        asked: alert.mock.calls.map(([title]) => title),
        id: queued?.id,
        state: queued?.state,
        attachments: queued?.draft.attachments?.map(({ id }) => id),
      }).toStrictEqual({
        stayed: { queued: [], open: true },
        removals: [
          commandScript({ type: 'remove', id: tour.id }),
          commandScript({ type: 'remove', id: keys.id }),
          commandScript({ type: 'remove', id: map.id }),
        ],
        asked: [
          'Send without 2 attachments?',
          'Send without 2 attachments?',
          'Send without 1 attachment?',
        ],
        id: sender.id,
        state: 'queued',
        attachments: [lease.id, plan.id],
      });
    } finally {
      alert.mockRestore();
      sender.outbox.dispose();
    }
  });

  it('sends nothing when the page stops while asking to send without a quoted image', async () => {
    expect.hasAssertions();
    const sender = await device({
      quoted: [
        {
          kind: 'paragraph',
          spans: [
            {
              text: imageCharacter,
              image: {
                id: 'quoted0001',
                name: 'quoted.png',
                type: 'image/png',
                state: 'cancelled',
              },
            },
          ],
        },
      ],
    });
    const alert = jest.spyOn(Alert, 'alert').mockReturnValue(undefined);
    try {
      await open(sender);
      await press('Send', false);
      await act(async () => {
        screen.getByTestId('message-webview').props.onError();
      });
      await act(async () => {
        alert.mock.lastCall?.[2]?.[0]?.onPress?.();
      });
      await screen.findByText(/^The evaluation editor stopped/u);
      expect({
        asked: alert.mock.calls.map(([title]) => title),
        queued: sender.drafts.getOutbox(),
      }).toStrictEqual({ asked: ['Send without 1 attachment?'], queued: [] });
    } finally {
      alert.mockRestore();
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
    try {
      await open(sender);
      await simulatedPage().typed('Seats');
      // Without a recipient Send is unavailable, so Command-Return does nothing and To asks for one.
      await commandReturn();
      expect({
        asked: screen.queryByText('Add a recipient to send.') !== null,
        refused: screen.queryByText('Add a recipient before sending.'),
        outbox: sender.drafts.getOutbox(),
      }).toStrictEqual({ asked: true, refused: null, outbox: [] });
      await act(async () => {
        await fireEvent.changeText(
          screen.getByLabelText('To'),
          'sam@example.invalid',
        );
        await fireEvent(screen.getByLabelText('To'), 'submitEditing');
      });
      await commandReturn();
      await waitFor(() => {
        expect(screen.queryByTestId('message-webview')).toBeNull();
      });
      // As Send with its Undo Send Window, rather than Send Now.
      expect(sender.drafts.getOutbox()).toStrictEqual([
        expect.objectContaining({ id: sender.id, state: 'waiting' }),
      ]);
    } finally {
      sender.outbox.dispose();
    }
  });

  it('says why Send waits for an address among the notices before Send is pressed', async () => {
    expect.hasAssertions();
    const sender = await device({ to: ['žofie@example.invalid'] });
    try {
      await open(sender);
      const reason =
        'An address in this message uses characters this app cannot send yet. Use a plain email address.';
      const send = screen.getByRole('button', { name: 'Send' });
      expect(screen.getByText(reason)).toBeOnTheScreen();
      expect(send).toBeDisabled();
      expect(send).toHaveProp('accessibilityHint', reason);
      expect(sendMenuItem('Send Now')).toMatchObject({ disabled: true });
    } finally {
      sender.outbox.dispose();
    }
  });

  it('keeps a Send the Outbox refuses open with its reason, storing the version shown', async () => {
    expect.hasAssertions();
    const sender = await device();
    jest.spyOn(sender.outbox, 'send').mockResolvedValue('storage');
    try {
      await open(sender);
      await simulatedPage().typed('Seats');
      // The reason heads the content, which scrolls back to it on each refusal, even when the same
      // reason already shows (#3421).
      const scrollTo = jest.mocked(ScrollView.prototype.scrollTo);
      scrollTo.mockClear();
      await press('Send');
      expect(
        screen.getByText(
          'This message wasn’t sent. It stays open. Choose Send to try again.',
        ),
      ).toBeOnTheScreen();
      expect(scrollTo).toHaveBeenCalledWith({ y: 0 });
      scrollTo.mockClear();
      await press('Send');
      expect(scrollTo).toHaveBeenCalledWith({ y: 0 });
      expect(draftsOf(sender.drafts.getSnapshot())[0]?.body).toStrictEqual([
        paragraph('Seats'),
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
