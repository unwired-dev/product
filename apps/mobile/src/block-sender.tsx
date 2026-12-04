import type { ReactNode } from 'react';

import { Alert, Button, Host, Spacer, Text } from '@expo/ui/swift-ui';
import { frame } from '@expo/ui/swift-ui/modifiers';
import {
  blockedAddress,
  offeredDomain,
} from '@private-email/mail-core/blocked-senders';
import { profileName } from '@private-email/mail-core/profile-windows';
import { use, useState } from 'react';
import { StyleSheet, View } from 'react-native';

import type { DomainSender } from './block-domain.tsx';

import { BlockDomainSheet } from './block-domain.tsx';
import { BlockedSendersContext } from './blocked-senders.tsx';
import { useLocalization } from './localization.ts';
import { useMailboxes, useProfile } from './mailbox.tsx';
import { AccountContext } from './registration-gate.tsx';

const styles = StyleSheet.create({
  // The alert's anchor takes no room beside the sender.
  anchor: { position: 'absolute' },
});

type Asking = Readonly<
  | { kind: 'confirm'; address: string; profile: string; count: number }
  | { kind: 'failed'; address: string }
>;

// The system alert, anchored on a zero-size spacer as SwiftUI drops one attached to an empty view.
// It owns presentation, focus and Escape; Cancel's role makes it the dismissal choice.
function SenderAlert({
  title,
  message,
  onDismiss,
  children,
}: {
  readonly title: string;
  readonly message: string;
  readonly onDismiss: () => void;
  readonly children: ReactNode;
}) {
  return (
    <View style={styles.anchor}>
      <Host matchContents>
        <Alert
          title={title}
          isPresented
          // The system can close the alert without a choice; that dismisses it as Cancel does.
          onIsPresentedChange={(presented) => {
            if (!presented) {
              onDismiss();
            }
          }}>
          <Alert.Trigger>
            <Spacer modifiers={[frame({ width: 0, height: 0 })]} />
          </Alert.Trigger>
          <Alert.Actions>{children}</Alert.Actions>
          <Alert.Message>
            <Text>{message}</Text>
          </Alert.Message>
        </Alert>
      </Host>
    </View>
  );
}

// Block Sender… and Block Domain… for a sender's menu. Block Sender… blocks the sender's exact
// address for the reader's Mail Profile after the person confirms in the system alert; Block
// Domain… opens the sheet that blocks the address's exact domain. `alert` shows the confirmation,
// failure or sheet.
export function useBlockSender() {
  const store = use(BlockedSendersContext);
  const account = use(AccountContext);
  const profile = useProfile();
  const mailboxes = useMailboxes();
  const { t } = useLocalization();
  const [asking, setAsking] = useState<Asking>();
  // The sender whose domain the sheet offers, kept while it closes.
  const [domain, setDomain] = useState<DomainSender>();
  const [blockingDomain, setBlockingDomain] = useState(false);
  const done = () => {
    setAsking(undefined);
  };
  // A late dismissal from an alert another has replaced leaves the newer one open.
  const dismiss = (shown: Asking) => {
    setAsking((current) => (current === shown ? undefined : current));
  };
  const block = async (owner: string, address: string) => {
    done();
    if (!(await store.block(owner, address))) {
      setAsking({ kind: 'failed', address });
    }
  };
  let alert: ReactNode = null;
  // Each kind is its own alert view, as the native alert presents only when it mounts or its
  // `isPresented` changes.
  if (asking?.kind === 'confirm') {
    alert = (
      <SenderAlert
        key="confirm"
        title={t('blockedSenders.confirmTitle', { address: asking.address })}
        message={t('blockedSenders.confirm', {
          profile: profileName(t, asking.profile, account?.profiles ?? []),
          count: asking.count,
        })}
        onDismiss={() => {
          dismiss(asking);
        }}>
        <Button
          // oxlint-disable-next-line jsx-a11y/aria-role -- SwiftUI button role, not ARIA.
          role="cancel"
          label={t('common.cancel')}
          onPress={done}
        />
        <Button
          // oxlint-disable-next-line jsx-a11y/aria-role -- SwiftUI button role, not ARIA.
          role="destructive"
          label={t('blockedSenders.action')}
          onPress={() => {
            void block(asking.profile, asking.address);
          }}
        />
      </SenderAlert>
    );
  } else if (asking?.kind === 'failed') {
    alert = (
      <SenderAlert
        key="failed"
        title={t('blockedSenders.blockFailed', { address: asking.address })}
        message={t('blockedSenders.tryAgain')}
        onDismiss={() => {
          dismiss(asking);
        }}>
        <Button
          // oxlint-disable-next-line jsx-a11y/aria-role -- SwiftUI button role, not ARIA.
          role="cancel"
          label={t('common.ok')}
          onPress={done}
        />
      </SenderAlert>
    );
  }
  alert = (
    <>
      {alert}
      <View style={styles.anchor}>
        <BlockDomainSheet
          sender={domain}
          open={blockingDomain}
          onClose={() => {
            setBlockingDomain(false);
          }}
        />
      </View>
    </>
  );
  // The menu items for `sender` of the open message `message` of `connection`: none unless its
  // address is one plain address, and Block Domain… only when its domain is one a Blocked Domain
  // matches.
  const items = (
    {
      sender: name,
      address: from,
    }: Readonly<{ sender: string; address: string }>,
    connection: string,
    message: string,
  ) => {
    const address = blockedAddress(from);
    const offered = offeredDomain(from);
    return address === undefined
      ? []
      : [
          {
            key: `block\n${address}`,
            title: t('blockedSenders.block'),
            symbol: 'hand.raised.slash',
            destructive: true,
            run: () => {
              // The Profile's loaded Inbox mail from the address and the open message, which
              // blocking leaves in place.
              const count = new Set([
                `${connection}\n${message}`,
                ...mailboxes.flatMap(({ id, state }) =>
                  state.kind === 'ready'
                    ? state.messages
                        .filter(
                          (each) => blockedAddress(each.address) === address,
                        )
                        .map((each) => `${id}\n${each.id}`)
                    : [],
                ),
              ]).size;
              setAsking({ kind: 'confirm', address, profile, count });
            },
          },
          ...(offered === undefined
            ? []
            : [
                {
                  key: `block-domain\n${offered}`,
                  title: t('blockedSenders.blockDomain'),
                  symbol: 'hand.raised.slash',
                  destructive: true,
                  run: () => {
                    setDomain({
                      sender: name,
                      address,
                      domain: offered,
                      profile,
                    });
                    setBlockingDomain(true);
                  },
                },
              ]),
        ];
  };
  return { alert, items };
}
