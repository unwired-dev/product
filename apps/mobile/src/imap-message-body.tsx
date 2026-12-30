import type { ImapInbox } from '@private-email/mail-core/imap-inbox';

import { setStringAsync } from 'expo-clipboard';
import {
  use,
  useEffect,
  useLayoutEffect,
  useRef,
  useState,
  useSyncExternalStore,
} from 'react';
import { View } from 'react-native';

import { InvitationCard } from './invitation.tsx';
import { styles } from './message-body-styles.ts';
import {
  AssistanceRow,
  BodyLoading,
  BodyUnavailable,
  LinkConfirmationContext,
  Presentation,
  ReceivedAttachments,
  withoutLinkFrom,
} from './message-body.tsx';
import { useOffersPrint } from './message-print.tsx';
import { MessageSummary } from './message-summary.tsx';
import { useRemoteImages } from './remote-content.tsx';
import { MessageTranslation } from './translation.tsx';

// An IMAP message's body, downloaded once and then read from this device. Remote Message Content
// follows the connection's policy and attachments download on request, as for Gmail mail; links
// open only after the person confirms the destination shown here.
export function ImapMessageBody({
  inbox,
  id,
  subject,
  connection,
  reader: held,
}: {
  readonly inbox: ImapInbox;
  readonly id: string;
  readonly subject?: string | undefined;
  // The Mailbox Connection whose remote content policy applies.
  readonly connection?: string | undefined;
  // The reader a Thread already holds this body with, so both share one presentation.
  readonly reader?: symbol | undefined;
}) {
  const confirm = use(LinkConfirmationContext);
  // oxlint-disable-next-line react/hook-use-state -- This immutable reader identity has no setter.
  const [own] = useState(() => Symbol('IMAP reader'));
  const reader = held ?? own;
  const body = useSyncExternalStore(inbox.subscribe, () =>
    inbox.messageBody(id, reader),
  );
  const remoteImages = useRemoteImages({
    inbox,
    id,
    reader,
    connection,
    ready: body?.kind === 'ready',
    current,
  });
  const showing = useRef<{
    readonly inbox: ImapInbox;
    readonly id: string;
  }>(undefined);
  useOffersPrint(body, current);
  useLayoutEffect(() => {
    showing.current = { inbox, id };
    return () => {
      showing.current = undefined;
    };
  }, [inbox, id]);
  useEffect(() => {
    const release = inbox.retainMessage(id, reader);
    void inbox.readMessage(id);
    return release;
  }, [inbox, id, reader]);
  // A replaced or closed body discards a confirmation chosen in it.
  useEffect(() => {
    if (body?.kind !== 'ready') {
      return undefined;
    }
    return () => {
      confirm?.(withoutLinkFrom(inbox, id));
    };
  }, [body, confirm, inbox, id]);
  if (body === undefined || body.kind === 'loading') {
    return <BodyLoading provider={undefined} />;
  }
  if (body.kind === 'unavailable') {
    return (
      <BodyUnavailable
        id={id}
        reason={body.reason}
        provider={undefined}
        onTryAgain={() => {
          void inbox.readMessage(id);
        }}
      />
    );
  }
  function current() {
    return (
      showing.current?.inbox === inbox &&
      showing.current.id === id &&
      inbox.messageBody(id, reader) === body
    );
  }
  return (
    <View style={styles.body}>
      <AssistanceRow>
        <MessageSummary
          source={inbox}
          id={id}
          subject={subject}
          body={body.presentation.readable}
        />
        <MessageTranslation
          source={inbox}
          id={id}
          body={body.presentation.readable}
        />
      </AssistanceRow>
      <InvitationCard
        inbox={inbox}
        id={id}
        connection={connection}
        current={current}
      />
      <Presentation
        id={id}
        onCopy={(link) => {
          if (current()) {
            void setStringAsync(link.href);
          }
        }}
        presentation={body.presentation}
        onNear={remoteImages.handleNear}
        onLoadImages={remoteImages.handleLoadImages}
        onFailure={() => {
          if (current()) {
            inbox.discardRichMessage(id, body.presentation, reader);
          }
        }}
        onChoose={(link) => {
          if (current()) {
            confirm?.({ inbox, id, link, current, subscribe: inbox.subscribe });
          }
        }}
      />
      <ReceivedAttachments
        inbox={inbox}
        id={id}
        current={current}
        provider={undefined}
      />
    </View>
  );
}
