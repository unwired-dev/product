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

import { App, alex, registration } from './evaluation-app.tsx';
import { answer, lastAdded, press, simulatedPage } from './evaluation-page.ts';
import { sheetsShown } from './native-alert.ts';
import { chooseMenuItem } from './native-menu.ts';
import { remindFromSendMenu, sendMenuItem } from './send-menu.tsx';
import { injectedScripts } from './webview.tsx';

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
}: Readonly<{ to?: readonly string[]; quoted?: Draft['quoted'] }> = {}) => {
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
      commitSendReminders: (owner, revision, document) => {
        Object.assign(saved, { revision: revision + 1, document });
        return Promise.resolve({ owner, revision: saved.revision });
      },
    },
    registration,
  );
  return { storage, drafts, outbox, reminders, id: created.id };
};

// Quoted correspondence holding an image that was not added.
const cancelledQuote: Draft['quoted'] = [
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
];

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

// The page acknowledges the freeze a Save, Send or reminder starts with.
const acknowledge = async () => {
  await simulatedPage().report({ frozen: true, undo: false });
};

// Chooses Remind Me to Send… › Tomorrow Morning and waits for its banner.
const remindTomorrow = async () => {
  await remindFromSendMenu();
  await chooseMenuItem('Tomorrow Morning');
  await acknowledge();
  await screen.findByText(/^Reminder for tomorrow/u);
};

describe('the Tiptap evaluation composer’s Send menu', () => {
  it('sends at once with Send Now, without the Undo Send Window', async () => {
    expect.hasAssertions();
    const sender = await device();
    try {
      await open(sender);
      await sendMenuItem('sendNow').choose();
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

  it('waits for a file being added, then asks in a sheet to send without files that were not added', async () => {
    expect.hasAssertions();
    const sender = await device();
    try {
      await open(sender);
      const attach = async (
        file:
          | Readonly<{ uri: string; name: string; type: string }>
          | Readonly<{ name: string; type: string; oversized: 'true' }>,
      ) => {
        sender.storage.pickNext('files', [file]);
        await press('Attach Files…');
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
      // A file still being added keeps Send unavailable, in the Send menu and the palette too.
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
      expect(screen.getByRole('button', { name: 'Send' })).toBeDisabled();
      expect(sendMenuItem('sendNow')).toMatchObject({
        title: 'Send Now — waiting for keys.pkpass',
        disabled: true,
      });
      await press('Cancel adding keys.pkpass');
      await act(async () => {
        sender.storage.releaseImports();
      });
      await screen.findByLabelText('keys.pkpass, Not added: cancelled');
      await screen.findByLabelText(
        'tour.mov, Not added: too large for Drafts on this device',
      );

      // Once only files that were not added are left, Send and Send Now ask first, once however
      // often they are chosen; Keep Editing changes nothing.
      await press('Send', false);
      await sendMenuItem('sendNow').choose();
      expect(sheetsShown()).toStrictEqual([
        {
          title: 'Send without 2 attachments?',
          detail:
            'tour.mov is too large and keys.pkpass was cancelled. The other file will be sent.',
          buttons: ['Send Without Them', 'Keep Editing'],
          cancel: 1,
        },
      ]);
      await answer('Keep Editing', false);
      expect({
        queued: sender.drafts.getOutbox(),
        open: screen.queryByTestId('message-webview') !== null,
      }).toStrictEqual({ queued: [], open: true });

      // Send Without Them removes both in the page. A file the page first reports in that
      // version, after the answer, leaves the Draft open; the next Send sends what it reports.
      sender.storage.addFile('file:///plan.pdf', 'plan');
      const plan = await attach({
        uri: 'file:///plan.pdf',
        name: 'plan.pdf',
        type: 'application/pdf',
      });
      await sendMenuItem('sendNow').choose();
      await answer('Send Without Them', false);
      const removals = injectedScripts.filter((script) =>
        script.includes('"type":"remove"'),
      );
      await page.report({
        document: [paragraph('Keys')],
        attachments: [lease, plan],
      });
      await acknowledge();
      const stayed = {
        queued: sender.drafts.getOutbox(),
        open: screen.queryByTestId('message-webview') !== null,
      };
      await sendMenuItem('sendNow').choose();
      await acknowledge();
      await waitFor(() => {
        expect(screen.queryByTestId('message-webview')).toBeNull();
      });
      const [queued] = sender.drafts.getOutbox();
      expect({
        stayed,
        removals,
        id: queued?.id,
        state: queued?.state,
        attachments: queued?.draft.attachments?.map(({ id }) => id),
      }).toStrictEqual({
        stayed: { queued: [], open: true },
        removals: [
          commandScript({ type: 'remove', id: tour.id }),
          commandScript({ type: 'remove', id: keys.id }),
        ],
        id: sender.id,
        state: 'queued',
        attachments: [lease.id, plan.id],
      });
    } finally {
      sender.outbox.dispose();
    }
  });

  it('keeps Send unavailable without a recipient, and stores the shown version when the Outbox refuses a Send (#3909)', async () => {
    expect.hasAssertions();
    const sender = await device({ to: [] });
    try {
      await open(sender);
      // Send waits for a recipient, and To says so before anything is pressed.
      const blocked = () => ({
        send: screen.getByRole('button', { name: 'Send' }).props
          .accessibilityState?.disabled,
        reason: screen.queryByLabelText('Add a recipient to send.') !== null,
      });
      expect(blocked()).toStrictEqual({ send: true, reason: true });
      await simulatedPage().typed('Hello');
      await act(async () => {
        fireEvent.changeText(
          screen.getByLabelText('To'),
          'sam@example.invalid',
        );
        fireEvent(screen.getByLabelText('To'), 'submitEditing');
      });
      expect(blocked()).toStrictEqual({ send: false, reason: false });
      // A Send the Outbox refuses stays open with its reason, and the shown version is stored.
      jest.spyOn(sender.drafts, 'admit').mockResolvedValueOnce(false);
      await press('Send', false);
      await acknowledge();
      await expect(
        screen.findByText(
          'This Draft changed in another window. Review it, then send it again.',
        ),
      ).resolves.toBeOnTheScreen();
      expect(draftsOf(sender.drafts.getSnapshot())[0]).toMatchObject({
        to: [{ address: 'sam@example.invalid' }],
        body: [{ kind: 'paragraph', spans: [{ text: 'Hello' }] }],
      });
    } finally {
      sender.outbox.dispose();
    }
  });

  it('sends nothing when the page stops while asking to send without a quoted image', async () => {
    expect.hasAssertions();
    const sender = await device({ quoted: cancelledQuote });
    try {
      await open(sender);
      await press('Send', false);
      const asked = sheetsShown().map(({ title }) => title);
      await act(async () => {
        screen.getByTestId('message-webview').props.onError();
      });
      await answer('Send Without It', false);
      await screen.findByText(/^The evaluation editor stopped/u);
      expect({ asked, queued: sender.drafts.getOutbox() }).toStrictEqual({
        asked: ['Send without 1 attachment?'],
        queued: [],
      });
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

  it('sets no reminder for an unchanged Draft another window removed', async () => {
    expect.hasAssertions();
    const sender = await device();
    try {
      await open(sender);
      await act(async () => {
        await sender.drafts.discard(sender.id);
      });
      await remindFromSendMenu();
      await chooseMenuItem('Tomorrow Morning');
      await acknowledge();
      await screen.findByText(/^The new reminder wasn’t saved/u);
      expect(screen.queryByText(/^Reminder for/u)).toBeNull();
      await expect(
        sender.reminders.reminders(defaultProfile),
      ).resolves.toStrictEqual([]);
    } finally {
      sender.outbox.dispose();
    }
  });

  it.each([
    {
      how: 'Send',
      leave: async () => {
        await press('Send');
      },
    },
    {
      how: 'Don’t Save',
      leave: async () => {
        await simulatedPage().typed('Never mind');
        await press('Close');
        await answer('Don’t Save');
      },
    },
  ])(
    'removes the reminder of a Draft it removes with $how',
    async ({ leave }) => {
      expect.hasAssertions();
      const sender = await device();
      try {
        await open(sender);
        await remindTomorrow();
        await leave();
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
    },
  );
});
