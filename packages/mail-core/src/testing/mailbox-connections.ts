import type { NativeImapMailbox } from '../imap-inbox.ts';
import type { NativeGmailMailbox } from '../inbox-store.ts';
import type { NativeGmailMailboxes } from '../mailboxes.ts';

import { rejectionCode } from '../diagnostics.ts';

const missing = () =>
  Promise.reject(
    Object.assign(new Error('Synthetic gmail-unavailable'), {
      code: 'gmail-unavailable',
    }),
  );

// Several controlled Gmail or Microsoft mailboxes behind one native module. Each call reaches only the mailbox
// of the connection it names, as native code routes it; another connection's ID reaches nothing.
export function syntheticConnections(
  mailboxes: Readonly<Record<string, Readonly<{ native: NativeGmailMailbox }>>>,
  // Controlled IMAP servers by connection; their cache calls reach only them.
  imap: Readonly<Record<string, NativeImapMailbox>> = {},
): NativeGmailMailboxes {
  const of = (connection: string) =>
    Object.hasOwn(mailboxes, connection)
      ? mailboxes[connection]?.native
      : undefined;
  const server = (connection: string) =>
    Object.hasOwn(imap, connection) ? imap[connection] : undefined;
  return {
    imapOpen: (mailbox) =>
      server(mailbox.connection)?.imapOpen(mailbox) ?? missing(),
    imapCapabilities: (mailbox, session) =>
      server(mailbox.connection)?.imapCapabilities(mailbox, session) ??
      missing(),
    imapListFolders: (mailbox, session) =>
      server(mailbox.connection)?.imapListFolders(mailbox, session) ??
      missing(),
    imapClose: (mailbox, session) =>
      server(mailbox.connection)?.imapClose(mailbox, session) ?? missing(),
    imapExamine: (mailbox, request) =>
      server(mailbox.connection)?.imapExamine(mailbox, request) ?? missing(),
    imapEnvelopes: (mailbox, request) =>
      server(mailbox.connection)?.imapEnvelopes(mailbox, request) ?? missing(),
    imapFlags: (mailbox, request) =>
      server(mailbox.connection)?.imapFlags(mailbox, request) ?? missing(),
    imapHistory: (mailbox, request) =>
      server(mailbox.connection)?.imapHistory(mailbox, request) ?? missing(),
    imapMessage: (mailbox, message) =>
      server(mailbox.connection)?.imapMessage(mailbox, message) ?? missing(),
    imapHeaders: (mailbox, request) =>
      server(mailbox.connection)?.imapHeaders(mailbox, request) ?? missing(),
    imapSelect: (mailbox, request) =>
      server(mailbox.connection)?.imapSelect(mailbox, request) ?? missing(),
    imapStore: (mailbox, request) =>
      server(mailbox.connection)?.imapStore(mailbox, request) ?? missing(),
    imapMove: (mailbox, request) =>
      server(mailbox.connection)?.imapMove(mailbox, request) ?? missing(),
    imapCopy: (mailbox, request) =>
      server(mailbox.connection)?.imapCopy(mailbox, request) ?? missing(),
    imapExpunge: (mailbox, request) =>
      server(mailbox.connection)?.imapExpunge(mailbox, request) ?? missing(),
    imapSearch: (mailbox, request) =>
      server(mailbox.connection)?.imapSearch(mailbox, request) ?? missing(),
    imapIdle: (mailbox, request) =>
      server(mailbox.connection)?.imapIdle(mailbox, request) ?? missing(),
    imapSend: (message, mailbox) =>
      server(mailbox.connection)?.imapSend(message, mailbox) ?? missing(),
    imapAppend: (mailbox, request) =>
      server(mailbox.connection)?.imapAppend(mailbox, request) ?? missing(),
    gmailRequest: (path, query, mailbox) =>
      of(mailbox.connection)?.gmailRequest(path, query, mailbox) ?? missing(),
    graphRequest: (url, mailbox) =>
      of(mailbox.connection)?.graphRequest(url, mailbox) ?? missing(),
    gmailModify: (change, mailbox) =>
      of(mailbox.connection)?.gmailModify(change, mailbox) ?? missing(),
    graphModify: (change, mailbox) =>
      of(mailbox.connection)?.graphModify(change, mailbox) ?? missing(),
    gmailCreateLabel: (name, mailbox) =>
      of(mailbox.connection)?.gmailCreateLabel(name, mailbox) ?? missing(),
    gmailSaveVacation: (vacation, mailbox) =>
      of(mailbox.connection)?.gmailSaveVacation(vacation, mailbox) ?? missing(),
    graphSaveAutomaticReplies: (automaticReplies, mailbox) =>
      of(mailbox.connection)?.graphSaveAutomaticReplies(
        automaticReplies,
        mailbox,
      ) ?? missing(),
    graphChangeCategory: (change, mailbox) =>
      of(mailbox.connection)?.graphChangeCategory(change, mailbox) ?? missing(),
    gmailSend: (message, mailbox) =>
      of(mailbox.connection)?.gmailSend(message, mailbox) ?? missing(),
    graphSend: (message, mailbox) =>
      of(mailbox.connection)?.graphSend(message, mailbox) ?? missing(),
    graphPrepare: (draft, mailbox) =>
      of(mailbox.connection)?.graphPrepare(draft, mailbox) ?? missing(),
    graphDiscard: (messageId, mailbox) =>
      of(mailbox.connection)?.graphDiscard(messageId, mailbox) ?? missing(),
    openMailbox: (connection) =>
      (server(connection) ?? of(connection))?.openMailbox() ?? missing(),
    openCachedMailbox: (connection) =>
      (server(connection) ?? of(connection))?.openCachedMailbox() ?? missing(),
    // Opens each one as `openMailbox` does.
    openSavedMailboxes: async (connections) =>
      Object.fromEntries<Readonly<{ cache: unknown } | { code: string }>>(
        await Promise.all(
          connections.map(async (connection) => {
            const mailbox = server(connection) ?? of(connection);
            try {
              return [
                connection,
                { cache: await (mailbox?.openMailbox() ?? missing()) },
              ] as const;
            } catch (error) {
              return [
                connection,
                { code: rejectionCode(error) ?? 'unavailable' },
              ] as const;
            }
          }),
        ),
      ),
    // oxlint-disable-next-line eslint/max-params -- The history write rides on the native commit.
    commitMailbox: (mailbox, revision, document, history) =>
      (server(mailbox.connection) ?? of(mailbox.connection))?.commitMailbox(
        mailbox,
        revision,
        document,
        history ?? undefined,
      ) ?? missing(),
    openMailboxSegment: (mailbox, name) =>
      (
        server(mailbox.connection) ?? of(mailbox.connection)
      )?.openMailboxSegment(mailbox, name) ?? missing(),
    openMessageBody: (mailbox, id) =>
      (server(mailbox.connection) ?? of(mailbox.connection))?.openMessageBody(
        mailbox,
        id,
      ) ?? missing(),
    commitMessageBody: (mailbox, id, admission) =>
      (server(mailbox.connection) ?? of(mailbox.connection))?.commitMessageBody(
        mailbox,
        id,
        admission,
      ) ?? missing(),
    listMessageBodies: (mailbox, ids) =>
      (server(mailbox.connection) ?? of(mailbox.connection))?.listMessageBodies(
        mailbox,
        ids,
      ) ?? missing(),
    readMessageBodies: (mailbox, ids) =>
      (server(mailbox.connection) ?? of(mailbox.connection))?.readMessageBodies(
        mailbox,
        ids,
      ) ?? missing(),
    retainMessageBodies: (mailbox, ids, protectedIds) =>
      (
        server(mailbox.connection) ?? of(mailbox.connection)
      )?.retainMessageBodies(mailbox, ids, protectedIds) ?? missing(),
    saveAttachment: (mailbox, attachment) =>
      (server(mailbox.connection) ?? of(mailbox.connection))?.saveAttachment(
        mailbox,
        attachment,
      ) ?? missing(),
    discardAttachment: (mailbox, file) =>
      (server(mailbox.connection) ?? of(mailbox.connection))?.discardAttachment(
        mailbox,
        file,
      ) ?? missing(),
    // oxlint-disable-next-line eslint/max-params -- A repeated presentation's name rides on the native call.
    presentAttachment: (mailbox, file, action, request) =>
      (server(mailbox.connection) ?? of(mailbox.connection))?.presentAttachment(
        mailbox,
        file,
        action,
        request,
      ) ?? missing(),
    openRemoteContent: (mailbox, resource) =>
      (server(mailbox.connection) ?? of(mailbox.connection))?.openRemoteContent(
        mailbox,
        resource,
      ) ?? missing(),
    touchRemoteContent: (mailbox, resource) =>
      (
        server(mailbox.connection) ?? of(mailbox.connection)
      )?.touchRemoteContent(mailbox, resource) ?? missing(),
    fetchRemoteContent: (mailbox, url, request) =>
      (
        server(mailbox.connection) ?? of(mailbox.connection)
      )?.fetchRemoteContent(mailbox, url, request) ?? missing(),
    cancelRemoteContent: (mailbox, session, finished) =>
      (
        server(mailbox.connection) ?? of(mailbox.connection)
      )?.cancelRemoteContent(mailbox, session, finished) ?? missing(),
    commitRemoteContent: (mailbox, resource, admission) =>
      (
        server(mailbox.connection) ?? of(mailbox.connection)
      )?.commitRemoteContent(mailbox, resource, admission) ?? missing(),
  };
}
