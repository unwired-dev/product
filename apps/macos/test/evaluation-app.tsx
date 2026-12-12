import type { createDrafts } from '@private-email/mail-core/drafts';
import type { createMailTemplates } from '@private-email/mail-core/mail-templates';
import type { createOutbox } from '@private-email/mail-core/outbox';
import type { RegistrationSnapshot } from '@private-email/mail-core/registration';
import type { createSendReminders } from '@private-email/mail-core/send-reminders';

import { createMailboxes } from '@private-email/mail-core/mailboxes';
import { mailboxesOf } from '@private-email/mail-core/registration';
import {
  createSyntheticGmail,
  syntheticConnections,
} from '@private-email/mail-core/testing/gmail-mailbox';
import { syntheticMailboxes } from '@private-email/mail-core/testing/registration-vault';
import { useMemo, useState } from 'react';

import type { OpenDraft, Recovered, ReturnTo } from '../src/composer.tsx';

import { DraftComposer } from '../src/evaluation-composer.tsx';
import { Inbox } from '../src/inbox.tsx';
import { InboxProvider, useComposerNavigation } from '../src/mailbox.tsx';
import { AccountContext } from '../src/registration-gate.tsx';

export const alex = syntheticMailboxes['alex@example.invalid'];
export const registration = {
  getSnapshot: () => ({
    snapshot: {
      kind: 'connected',
      productAccountId: 'synthetic-product-account',
      signInProvider: 'google',
      mailboxes: JSON.stringify([
        { id: alex, address: 'alex@example.invalid', state: 'connected' },
      ]),
    } satisfies RegistrationSnapshot,
    busy: false,
    failed: false,
  }),
  subscribe: () => () => undefined,
};

function NavigationProbe({
  onNavigation,
}: {
  readonly onNavigation:
    | ((navigation: ReturnType<typeof useComposerNavigation>) => void)
    | undefined;
}) {
  const navigation = useComposerNavigation();
  onNavigation?.(navigation);
  return null;
}

export function App({
  drafts,
  onNavigation,
  onExpand,
  restore,
  outbox,
  mailTemplates,
  gmail,
  sendReminders,
  account = registration,
  returnTo,
  onOpenDraft,
}: {
  readonly drafts: ReturnType<typeof createDrafts>;
  readonly onNavigation?: (
    navigation: ReturnType<typeof useComposerNavigation>,
  ) => void;
  // Offers Expand, which hands the Draft to its own window and closes the composer here.
  readonly onExpand?: (id: string) => void;
  // A composer recovery record the window's offer restored, open from the start.
  readonly restore?: Recovered;
  // Where Send queues messages, in place of one that refuses every Send.
  readonly outbox?: ReturnType<typeof createOutbox>;
  // Mail Template storage, in place of the app's own.
  readonly mailTemplates?: ReturnType<typeof createMailTemplates>;
  // Alex's Gmail mail, in place of one synthetic message.
  readonly gmail?: ReturnType<typeof createSyntheticGmail>;
  // Send Reminder storage, in place of the app's own.
  readonly sendReminders?: ReturnType<typeof createSendReminders>;
  // The signed-in account's registration, in place of Alex's mailbox alone.
  readonly account?: typeof registration;
  // A New Message window's way back to an Inbox window, and an Inbox window's open Draft.
  readonly returnTo?: ReturnTo;
  readonly onOpenDraft?: (draft: OpenDraft | undefined) => void;
}) {
  const mailboxes = useMemo(
    () =>
      createMailboxes(
        syntheticConnections({
          [alex]: gmail ?? createSyntheticGmail({ messages: 1 }),
        }),
        account,
      ),
    [gmail, account],
  );
  const [composing, setComposing] = useState(restore?.version.id);
  return (
    <AccountContext
      value={{
        mailboxes: mailboxesOf(account.getSnapshot().snapshot),
        openAccount: () => undefined,
        authorizeMailbox: () => Promise.resolve(),
        refreshInbox: (load) => load(),
        account: 'synthetic-product-account',
        profiles: [],
        createProfile: () => Promise.resolve(undefined),
        chooseFolders: () => Promise.resolve(true),
      }}>
      <InboxProvider
        drafts={drafts}
        mailboxes={mailboxes}
        mailTemplates={mailTemplates}
        sendReminders={sendReminders}
        {...(outbox === undefined ? {} : { outbox })}>
        <NavigationProbe onNavigation={onNavigation} />
        <Inbox
          composing={composing}
          onCompose={setComposing}
          onSelect={() => undefined}
          selected={undefined}
          // The list shows the Drafts screen, where the tests open their Draft.
          view={{ drafts: true }}
        />
        {composing === undefined ? null : (
          <DraftComposer
            id={composing}
            recovered={restore}
            onClose={() => {
              setComposing(undefined);
            }}
            onRebind={setComposing}
            returnTo={returnTo}
            onOpenDraft={onOpenDraft}
            {...(onExpand === undefined
              ? {}
              : {
                  onExpand: (id: string) => {
                    onExpand(id);
                    setComposing(undefined);
                  },
                })}
          />
        )}
      </InboxProvider>
    </AccountContext>
  );
}
