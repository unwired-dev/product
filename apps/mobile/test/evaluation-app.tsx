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

import type { Recovered } from '../src/composer.tsx';

import { DraftComposer } from '../src/evaluation-composer.tsx';
import { Inbox } from '../src/inbox.tsx';
import { InboxProvider, useComposerNavigation } from '../src/mailbox.tsx';
import { AccountContext } from '../src/registration-gate.tsx';

// fallow-ignore-start code-duplication -- Each host's tests keep their own harness: the apps share no UI package.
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

const draftsView = { drafts: true };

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

const authorizeNothing = () => Promise.resolve();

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
  authorizeMailbox = authorizeNothing,
}: {
  readonly drafts: ReturnType<typeof createDrafts>;
  readonly onNavigation?: (
    navigation: ReturnType<typeof useComposerNavigation>,
  ) => void;
  // The window-level Expand, as a regular-width iPad window offers it.
  readonly onExpand?: () => void;
  // A composer recovery record the launch's offer restored, open from the start.
  readonly restore?: Recovered;
  // Where Send queues messages, in place of one that refuses every Send.
  readonly outbox?: ReturnType<typeof createOutbox>;
  // The account's Mail Templates, in place of none.
  readonly mailTemplates?: ReturnType<typeof createMailTemplates>;
  // Alex's Gmail mail, in place of one synthetic message.
  readonly gmail?: ReturnType<typeof createSyntheticGmail>;
  // Send Reminder storage, in place of the app's own.
  readonly sendReminders?: ReturnType<typeof createSendReminders>;
  // The signed-in account's registration, in place of Alex's mailbox alone.
  readonly account?: typeof registration;
  // Starts a mailbox's authorization again, in place of doing nothing.
  readonly authorizeMailbox?: (connection: string) => Promise<unknown>;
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
        authorizeMailbox,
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
        {/* iPhone lists Drafts on the Drafts screen. */}
        <Inbox
          composing={composing}
          onCompose={setComposing}
          onSelect={() => undefined}
          selected={undefined}
          view={draftsView}
        />
        {composing === undefined ? null : (
          <DraftComposer
            id={composing}
            recovered={restore}
            onExpand={onExpand}
            onClose={() => {
              setComposing(undefined);
            }}
            onRebind={setComposing}
          />
        )}
      </InboxProvider>
    </AccountContext>
  );
}
// fallow-ignore-end code-duplication
