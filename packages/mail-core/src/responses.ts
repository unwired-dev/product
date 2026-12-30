import type { Translate } from '@private-email/localization';

import * as Struct from 'effect/Struct';

import type { DownloadProgress } from './attachment-downloads.ts';
import type { ComposerNavigation } from './composer-navigation.ts';
import type {
  AssetSource,
  Draft,
  Drafts,
  PickedFile,
  Recipient,
} from './drafts.ts';
import type { ImapInbox } from './imap-inbox.ts';
import type { GmailInbox, GmailMessage } from './inbox-store.ts';
import type { BodyDocument, BodySpan } from './message-body.ts';
import type { MailboxConnection } from './registration-snapshot.ts';
import type { Asset, Block, SemanticDocument } from './semantic-document.ts';

import {
  draftOf,
  isEmptyDraft,
  recipientLabel,
  recipientsOf,
} from './drafts.ts';
import { sanitizeHtml } from './html-sanitizer.ts';
import { isMessageId } from './mailbox-message.ts';
import { presentation, withoutComments } from './message-body.ts';
import { imageCharacter } from './semantic-document.ts';

// Reply, Reply All and Forward from the reader: a Draft addressed from the received message, in
// the Mailbox Connection that received it. Its quoted correspondence stays apart from the body.

export type ResponseKind = 'reply' | 'replyAll' | 'forward';

// The maximum number of message identifiers in a reply's References.
const referenceLimit = 20;

const messageIds = (header: string | undefined) =>
  withoutComments(header ?? '', ' ')
    .match(/<[^<>\s]+>/gu)
    ?.filter(isMessageId) ?? [];

// Recipients in order, each address once, without `excluded` addresses.
const distinct = (
  recipients: readonly Recipient[],
  excluded: ReadonlySet<string> = new Set(),
) => {
  const seen = new Set(excluded);
  return recipients.filter(({ address }) => {
    const key = address.toLowerCase();
    if (seen.has(key)) {
      return false;
    }
    seen.add(key);
    return true;
  });
};

// One block per line of text; a span never holds a line break or an image's character.
const blocksOf = (kind: Block['kind'], text: string): Block[] =>
  text
    .replaceAll(imageCharacter, '')
    .split(/\r\n?|\n/u)
    .map((line) => ({ kind, spans: line === '' ? [] : [{ text: line }] }));

const documentOf = ([
  first = { kind: 'paragraph', spans: [] },
  ...rest
]: readonly Block[]): SemanticDocument => [first, ...rest];

// The message's readable text, from its plain alternative or its sanitized HTML.
const correspondence = (document: BodyDocument, kind: Block['kind']) =>
  presentation(document).readable.paragraphs.flatMap((spans, index) => [
    ...(index === 0 ? [] : [{ kind, spans: [] }]),
    ...blocksOf(kind, spans.map(({ text }) => text).join('')),
  ]);

const forwardedParagraph = (
  paragraph: readonly BodySpan[],
  images: ReadonlyMap<string, Asset>,
): readonly Block[] => {
  const blocks: Block[] = [];
  let spans: Array<Block['spans'][number]> = [];
  for (const span of paragraph) {
    const asset =
      span.contentId === undefined ? undefined : images.get(span.contentId);
    const [first, ...rest] = documentOf(
      asset === undefined
        ? blocksOf('paragraph', span.text)
        : [
            {
              kind: 'paragraph',
              spans: [{ text: imageCharacter, image: asset }],
            },
          ],
    );
    spans.push(...first.spans);
    for (const block of rest) {
      blocks.push({ kind: 'paragraph', spans });
      spans = [...block.spans];
    }
  }
  return [...blocks, { kind: 'paragraph', spans }];
};

const forwardedBody = (
  document: BodyDocument,
  images: ReadonlyMap<string, Asset>,
): readonly Block[] => {
  if (document.html !== undefined) {
    try {
      const sanitized = sanitizeHtml(
        document.html,
        new Map(
          (document.images?.admitted ?? []).map((image) => [
            image.contentId,
            image,
          ]),
        ),
        { preserveImages: true },
      );
      if (sanitized.renderable) {
        return sanitized.readable.paragraphs.flatMap((spans) =>
          forwardedParagraph(spans, images),
        );
      }
    } catch {
      // A failed sanitizer keeps the same readable fallback as the reader.
    }
  }
  return correspondence(document, 'paragraph');
};

// Who a reply goes to: Reply-To when given, else the sender. A message this mailbox sent is
// answered to its original recipients instead.
const repliedTo = (
  headers: NonNullable<BodyDocument['headers']>,
  self: string,
) => {
  const target = recipientsOf(headers.replyTo ?? '');
  const sender = target.length > 0 ? target : recipientsOf(headers.from ?? '');
  const original = recipientsOf(headers.to ?? '');
  return sender.length > 0 &&
    original.length > 0 &&
    sender.every(({ address }) => address.toLowerCase() === self)
    ? original
    : sender;
};

// The opened message a response answers; an IMAP message has no thread.
type AnsweredMessage = Pick<GmailMessage, 'id' | 'subject' | 'sender'> &
  Readonly<{ threadId?: string }>;

// What a response is made from: the opened message, sent from `from`. `received` is the shown
// received date; a forward also attaches `attachments`.
type ResponseSource = Readonly<{
  message: AnsweredMessage;
  document: BodyDocument;
  connection: string;
  from: string;
  identities?: readonly string[];
  received: string;
  attachments?: readonly PickedFile[];
  // A new importing asset for a file, as the Draft store prepares one.
  prepare: (file: Pick<PickedFile, 'name' | 'type'>) => Asset;
}>;

const senderOf = ({ document, message }: ResponseSource) =>
  recipientsOf(document.headers?.from ?? '')
    .map(recipientLabel)
    .join(', ') || message.sender;

// A forward: no recipients, the forwarded header and text, its inline images and attachments.
function forwarded(t: Translate, source: ResponseSource) {
  const { message, document, received, attachments = [], prepare } = source;
  const headers = document.headers ?? {};
  const images = (document.images?.admitted ?? []).map((image) => ({
    contentId: image.contentId,
    asset: prepare({
      name: `image.${image.mimeType.slice('image/'.length)}`,
      type: image.mimeType,
    }),
    source: {
      kind: 'data',
      uri: `data:${image.mimeType};base64,${image.data}`,
    } satisfies AssetSource,
  }));
  const files = attachments.map((file) => ({
    asset: prepare(file),
    source: file.source,
    download: file.download,
    release: file.release,
    keep: file.keep,
  }));
  const fields = [
    t('drafts.response.forwardedFrom', { value: senderOf(source) }),
    t('drafts.response.forwardedDate', { value: headers.date ?? received }),
    t('drafts.response.forwardedSubject', { value: message.subject }),
    ...(headers.to === undefined
      ? []
      : [t('drafts.response.forwardedTo', { value: headers.to })]),
    ...(headers.cc === undefined
      ? []
      : [t('drafts.response.forwardedCc', { value: headers.cc })]),
  ];
  const quoted = documentOf([
    ...blocksOf('paragraph', t('drafts.response.forwarded')),
    ...fields.flatMap((field) => blocksOf('paragraph', field)),
    { kind: 'paragraph', spans: [] },
    ...forwardedBody(
      document,
      new Map(images.map(({ contentId, asset }) => [contentId, asset])),
    ),
  ]);
  return {
    edit: (draft: Draft): Draft => ({
      ...draft,
      subject: /^\s*fwd?:/iu.test(message.subject)
        ? message.subject
        : `Fwd: ${message.subject}`,
      quoted,
      response: { kind: 'forward', message: message.id },
      ...(files.length === 0
        ? {}
        : { attachments: files.map(({ asset }) => asset) }),
    }),
    imports: [...files, ...images],
  };
}

// Reply's or Reply All's recipients, each once and, but for a message to oneself alone, without
// the sending address.
const replyOnlyRecipients = (target: readonly Recipient[], self: string) =>
  distinct(
    target,
    target.every(({ address }) => address.toLowerCase() === self)
      ? new Set()
      : new Set([self]),
  );

const replyRecipients = (
  kind: 'reply' | 'replyAll',
  headers: NonNullable<BodyDocument['headers']>,
  {
    self,
    identities,
  }: Readonly<{ self: string; identities: readonly string[] }>,
) => {
  const target = repliedTo(headers, self);
  if (kind === 'reply') {
    return {
      to: replyOnlyRecipients(target, self),
      cc: [],
    };
  }
  const original = [
    ...recipientsOf(headers.to ?? ''),
    ...recipientsOf(headers.cc ?? ''),
  ];
  const toSelf =
    target.length > 0 &&
    target.every(({ address }) => address.toLowerCase() === self) &&
    original.every(({ address }) => address.toLowerCase() === self);
  const excluded = new Set([
    self,
    ...identities.map((address) => address.toLowerCase()),
  ]);
  const to = distinct(
    [...target, ...recipientsOf(headers.to ?? '')],
    toSelf
      ? new Set([...excluded].filter((address) => address !== self))
      : excluded,
  );
  const cc = distinct(
    recipientsOf(headers.cc ?? ''),
    new Set([...excluded, ...to.map(({ address }) => address.toLowerCase())]),
  );
  return { to, cc };
};

// A reply: its recipients, threading headers and the quoted text after an attribution line.
function replied(
  t: Translate,
  kind: 'reply' | 'replyAll',
  source: ResponseSource,
) {
  const { message, document, from, received } = source;
  const headers = document.headers ?? {};
  const { to, cc } = replyRecipients(kind, headers, {
    self: from.toLowerCase(),
    identities: source.identities ?? [],
  });
  const [inReplyTo] = messageIds(headers.messageId);
  const parent = messageIds(headers.inReplyTo);
  const previous = messageIds(headers.references);
  const ancestry =
    previous.length === 0 && parent.length === 1 ? parent : previous;
  const references = [
    ...new Set([
      ...ancestry.filter((id) => id !== inReplyTo),
      ...(inReplyTo === undefined ? [] : [inReplyTo]),
    ]),
  ];
  // IMAP groups the Thread by the first ID. Trim the oldest replies after it.
  if (references.length > referenceLimit) {
    references.splice(1, references.length - referenceLimit);
  }
  const quoted = documentOf([
    ...blocksOf(
      'paragraph',
      t('drafts.response.wrote', {
        date: headers.date ?? received,
        sender: senderOf(source),
      }),
    ),
    ...correspondence(document, 'quote'),
  ]);
  return {
    edit: (draft: Draft): Draft => ({
      ...draft,
      to,
      cc,
      subject: /^\s*re:/iu.test(message.subject)
        ? message.subject
        : `Re: ${message.subject}`,
      quoted,
      response: {
        kind,
        message: message.id,
        ...(message.threadId === undefined
          ? {}
          : {
              thread: { connection: source.connection, id: message.threadId },
            }),
        ...(inReplyTo === undefined ? {} : { inReplyTo }),
        references,
      },
    }),
    imports: [],
  };
}

// The Draft fields of a response, with the assets it holds and where their bytes come from.
export const respond = (
  t: Translate,
  kind: ResponseKind,
  source: ResponseSource,
) => (kind === 'forward' ? forwarded(t, source) : replied(t, kind, source));

// A Draft body of plain `text`, one paragraph per line.
export const typedBody = (text: string) =>
  documentOf(blocksOf('paragraph', text));

// A reply holding only `text`, as typed into a notification: no quote, and no signature.
export const typedReply = (
  t: Translate,
  source: ResponseSource,
  text: string,
) => {
  const { edit } = replied(t, 'reply', source);
  return (draft: Draft): Draft => ({
    ...Struct.omit(edit(draft), ['quoted', 'signature']),
    body: typedBody(text),
  });
};

// The files a forward attaches: each listed attachment of an opened message in `mailbox`. One too
// large to download, or that cannot be downloaded, is attached as a failed asset. For a client
// offering Try Again (`keep`), a file not downloaded yet is `unavailable` with its `download`,
// which the Draft store runs before importing it, so the Draft opens at once: no download starts
// before then, since native mailbox requests and Draft saves wait in one queue. Without `keep`,
// every download finishes first. The saved files stay on the device until `release`, or each
// file's own `release` once a Draft took it. `inboxOf` names the mailbox's Inbox now, which
// authorizing it again replaces; without one, Try Again uses `inbox`.
type ForwardingInbox = Pick<
  GmailInbox | ImapInbox,
  | 'messageAttachments'
  | 'downloadAttachment'
  | 'holdAttachmentFile'
  | 'retainMessage'
  | 'readMessage'
> &
  Partial<Pick<GmailInbox, 'replacements'>>;
export async function forwardedAttachments(
  inbox: ForwardingInbox,
  {
    mailbox,
    id,
    inboxOf,
    keep,
  }: Readonly<{
    mailbox: string;
    id: string;
    inboxOf?: (() => ForwardingInbox | undefined) | undefined;
    keep?: boolean | undefined;
  }>,
) {
  const listed = inbox.messageAttachments(id) ?? [];
  const downloadable = listed.filter(({ state }) => state.kind !== 'oversized');
  // The message stays read until each file's first download is held, or no Draft took the file,
  // also once its reader closed.
  const reading = inbox.retainMessage(id, 'hold');
  let left = downloadable.length;
  const settle = () => {
    left -= 1;
    if (left === 0) {
      reading();
    }
  };
  if (left === 0) {
    reading();
  }
  // A Microsoft draft that was sent meanwhile can have another file in the same place, also with the
  // same name and size. An Inbox that replaces this one after authorizing again counts from zero.
  const counts = new Map([[inbox, inbox.replacements?.(id) ?? 0]]);
  const replaced = () =>
    [...counts].some(([each, count]) => (each.replacements?.(id) ?? 0) > count);
  const fetch = async (
    file: (typeof listed)[number],
    progress?: DownloadProgress,
  ) => {
    const { locator } = file;
    if (replaced()) {
      return undefined;
    }
    try {
      await inbox.downloadAttachment(id, locator, { progress });
    } catch {
      return undefined;
    }
    return replaced() ? undefined : inbox.holdAttachmentFile(id, locator);
  };
  // Each file's first download, run once; `start` false gives the file up without downloading it.
  const firsts = new Map(
    downloadable.map((file) => {
      // A file already downloaded is the one to add, whatever the message lists later. Without a
      // usable copy, as after the mailbox was renewed, the download waits for the Draft.
      const own = inbox.holdAttachmentFile(id, file.locator);
      let pending = true;
      const first = (start: boolean, progress?: DownloadProgress) => {
        if (!pending) {
          return undefined;
        }
        pending = false;
        if (!start) {
          own?.release();
          settle();
          return undefined;
        }
        return (
          own === undefined ? fetch(file, progress) : Promise.resolve(own)
        ).finally(settle);
      };
      return [file.locator, first] as const;
    }),
  );
  // Without Try Again the Draft store cannot download, so every download finishes first.
  const saved =
    keep === true
      ? undefined
      : new Map(
          await Promise.all(
            downloadable.map(
              async ({ locator }) =>
                [locator, await firsts.get(locator)?.(true)] as const,
            ),
          ),
        );
  const held: Array<() => void> = [];
  const sourceOf = (
    file: Readonly<ReturnType<typeof inbox.holdAttachmentFile>>,
  ): AssetSource =>
    file === undefined
      ? { kind: 'unavailable' }
      : {
          kind: 'received',
          mailbox: {
            connection: mailbox,
            address: file.address,
            generation: file.generation,
          },
          file: file.file,
        };
  const downloaded = (
    file: Readonly<ReturnType<typeof inbox.holdAttachmentFile>>,
  ) => ({
    source: sourceOf(file),
    release: file?.release ?? (() => undefined),
  });
  const files = listed.map((attachment): PickedFile => {
    const { locator, name, mimeType, state } = attachment;
    if (state.kind === 'oversized') {
      return { name, type: mimeType, source: { kind: 'oversized' } };
    }
    // Try Again downloads it again from this mailbox, which the Draft's Mail Profile keeps,
    // reading the message meanwhile in case its reader closed. Unless the message lists it alone
    // in its place, with no other file of the same name, type and size, it is not downloaded.
    const again = async (progress?: DownloadProgress) => {
      const current = inboxOf?.() ?? inbox;
      counts.set(current, counts.get(current) ?? 0);
      const retained = current.retainMessage(id, 'hold');
      try {
        await current.readMessage(id);
        if (replaced()) {
          return downloaded(undefined);
        }
        const alike = (current.messageAttachments(id) ?? []).filter(
          (each) =>
            each.name === name &&
            each.mimeType === mimeType &&
            each.size === attachment.size,
        );
        if (alike.length !== 1 || alike[0]?.locator !== locator) {
          return downloaded(undefined);
        }
        await current
          .downloadAttachment(id, locator, { again: true, progress })
          .catch(() => undefined);
        return downloaded(
          replaced() ? undefined : current.holdAttachmentFile(id, locator),
        );
      } finally {
        retained();
      }
    };
    // With Try Again, the Draft store's first `download` is the file's first; a file no Draft took
    // is never downloaded.
    const first = firsts.get(locator);
    const file = saved?.get(locator);
    const release =
      saved === undefined
        ? () => {
            void first?.(false);
          }
        : file?.release;
    if (release !== undefined) {
      held.push(release);
    }
    return {
      name,
      type: mimeType,
      source: sourceOf(file),
      release,
      keep,
      download: async (progress) => {
        const pending = first?.(true, progress);
        return pending === undefined
          ? again(progress)
          : downloaded(await pending);
      },
    };
  });
  return {
    files,
    release: () => {
      for (const release of held) {
        release();
      }
    },
  };
}

// Starts a reply or forward to an opened message from the reader's own Mailbox Connection, never
// another one, and resolves the new Draft once it holds the response; undefined when the message
// is not ready to answer, the mailbox cannot send, or a later destination was chosen meanwhile.
export async function startResponse(
  {
    navigation,
    drafts,
    inbox,
    inboxOf,
    keep = false,
  }: Readonly<{
    navigation: Pick<ComposerNavigation, 'create'>;
    drafts: Pick<
      Drafts,
      'create' | 'abandon' | 'fill' | 'prepare' | 'getSnapshot'
    >;
    inbox: Pick<
      GmailInbox | ImapInbox,
      | 'responseSource'
      | 'getSnapshot'
      | 'messageAttachments'
      | 'downloadAttachment'
      | 'holdAttachmentFile'
      | 'retainMessage'
      | 'readMessage'
    >;
    // The sending mailbox's Inbox now, for Try Again after it was authorized again; `keep`, from
    // a client offering Try Again, keeps a forwarded file that wasn't added for it.
    inboxOf?: () => ForwardingInbox | undefined;
    keep?: boolean;
  }>,
  t: Translate,
  {
    kind,
    mailbox,
    message,
    received,
    mailboxes = [mailbox],
    current = () => true,
  }: Readonly<{
    kind: ResponseKind;
    mailbox: Pick<MailboxConnection, 'id' | 'address' | 'profile'>;
    message: AnsweredMessage;
    received: string;
    mailboxes?: ReadonlyArray<Pick<MailboxConnection, 'address' | 'profile'>>;
    current?: () => boolean;
  }>,
) {
  const document = inbox.responseSource(message.id);
  const state = inbox.getSnapshot();
  if (
    !current() ||
    document === undefined ||
    state.kind !== 'ready' ||
    state.address !== mailbox.address
  ) {
    return undefined;
  }
  // The files are unknown, for example after an invitation did not load: a forward would leave them
  // out without saying so.
  if (kind === 'forward' && document.attachments === undefined) {
    throw new Error('The attachments of the message are not known.');
  }
  let response: ReturnType<typeof respond> | undefined = undefined;
  // Forwarded files stay on the device until the Draft took them, even if the reader closes.
  const held: { release?: () => void } = {};
  let filled = false;
  try {
    return await navigation.create(drafts, mailbox, {
      prepare: async (id) => {
        const draft = draftOf(drafts.getSnapshot(), id);
        if (
          !current() ||
          inbox.responseSource(message.id) !== document ||
          response === undefined ||
          draft === undefined ||
          !isEmptyDraft(draft)
        ) {
          return false;
        }
        const prepared = response;
        // Another editor may complete the visible row during creation's first save. Preparation
        // must not replace that editor's recipients or subject, including an edit queued meanwhile.
        filled = await drafts.fill(
          id,
          (each) => (isEmptyDraft(each) ? prepared.edit(each) : each),
          prepared.imports,
        );
        return filled;
      },
      before: async () => {
        let attachments: readonly PickedFile[] = [];
        if (kind === 'forward') {
          const forwarding = await forwardedAttachments(inbox, {
            mailbox: mailbox.id,
            id: message.id,
            inboxOf,
            keep,
          });
          attachments = forwarding.files;
          held.release = forwarding.release;
        }
        if (!current() || inbox.responseSource(message.id) !== document) {
          return false;
        }
        response = respond(t, kind, {
          message,
          document,
          connection: mailbox.id,
          from: mailbox.address,
          // Only the sending Mail Profile's own addresses leave the recipients.
          identities: mailboxes
            .filter(({ profile }) => profile === mailbox.profile)
            .map(({ address }) => address),
          received,
          attachments,
          prepare: drafts.prepare,
        });
        return true;
      },
    });
  } finally {
    if (!filled) {
      held.release?.();
    }
  }
}
