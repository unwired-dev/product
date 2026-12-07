import { createSinglebyteEncoder } from '@exodus/bytes/single-byte.js';
import * as Arr from 'effect/Array';
import * as Base64Url from 'effect/encoding/Base64Url';
import * as Order from 'effect/Order';

import type {
  HistoryWrite,
  NativeGmailMailbox,
  OutgoingSend,
} from '../inbox-store.ts';

import { base64Lines } from '../outgoing-message.ts';
import { createSyntheticRemoteContent } from './remote-content.ts';
import { createSyntheticAttachments } from './saved-attachments.ts';

export { syntheticConnections } from './mailbox-connections.ts';

// A controlled Gmail API and native mailbox cache for tests. It answers the Gmail reads the
// Inbox makes with Gmail's response shapes and keeps the cache's revision and address rules.
interface SyntheticMessage {
  readonly id: string;
  readonly threadId: string;
  readonly from: string;
  readonly subject: string;
  readonly snippet: string;
  readonly internalDate: number;
  readonly labels: Set<string>;
  readonly content: SyntheticContent;
  // Further top-level headers, such as To, Cc, Reply-To, Message-ID and References.
  readonly headers: ReadonlyArray<Readonly<{ name: string; value: string }>>;
}

// A message's readable content: HTML and/or plain text, encoded in `charset`. A `separate` part
// is served through Gmail's attachments resource, as Gmail does for large parts. A `single`
// message is one readable part; otherwise the alternatives sit in a related scope with any
// inline `images`, beside an attached file.
export interface SyntheticContent {
  readonly html?: string;
  readonly text?: string;
  readonly charset?: 'utf8' | 'latin1' | 'windows-1250' | 'iso-8859-2';
  readonly separate?: boolean;
  readonly single?: boolean;
  // Content-Disposition headers on the readable parts, as some senders send; a list repeats
  // the header.
  readonly disposition?: string | readonly string[];
  readonly images?: ReadonlyArray<{
    readonly contentId: string;
    readonly mimeType: string;
    readonly bytes: readonly number[];
    // Declared size when it differs from the bytes, as a truncated download would.
    readonly size?: number;
  }>;
  // Attached files after the default `notes.txt`, served through the attachments resource.
  readonly attachments?: ReadonlyArray<{
    readonly filename: string;
    readonly mimeType: string;
    readonly bytes: readonly number[];
    readonly disposition?: string;
    // Declared size when it differs from the bytes, as a truncated download would.
    readonly size?: number;
    // Served data replacing the bytes' encoding, as a damaged response would.
    readonly data?: string;
  }>;
}

// The default attached file every multipart message carries.
export const notesText = 'Notes here.\n';

const encoded = (text: string, charset: SyntheticContent['charset']) =>
  charset === undefined || charset === 'utf8'
    ? new TextEncoder().encode(text)
    : createSinglebyteEncoder(charset === 'latin1' ? 'iso-8859-1' : charset)(
        text,
      );

const base64Url = (text: string, charset: SyntheticContent['charset']) =>
  Base64Url.encode(encoded(text, charset));

const byteSize = (text: string, charset: SyntheticContent['charset']) =>
  encoded(text, charset).length;

type HistoryKind =
  | 'messagesAdded'
  | 'messagesDeleted'
  | 'labelsAdded'
  | 'labelsRemoved';

type Failure =
  | { readonly status: number; readonly body?: string }
  | { readonly code: string };

// A modify Gmail applies before the connection drops, so its response is lost.
type ModifyFailure = Failure | { readonly lost: true };
// A send Gmail accepts before the connection drops, so native code cannot tell the outcome.
type SendFailure = Failure | { readonly lost: true };

const systemLabels = [
  'INBOX',
  'SPAM',
  'TRASH',
  'UNREAD',
  'STARRED',
  'IMPORTANT',
  'CATEGORY_UPDATES',
];

const bodyKey = (owner: string, id: string) => `${owner}\n${id}`;

const respond = (body: unknown) =>
  Promise.resolve({ status: 200, body: JSON.stringify(body) });

const notFound = () => Promise.resolve({ status: 404, body: '{}' });

const rejection = (code: string) =>
  Promise.reject(Object.assign(new Error('Synthetic failure'), { code }));

// A sent message as native code assembles it: its text, with each Draft Asset's verified bytes as
// base64 lines; undefined when an asset's bytes no longer verify.
export const assembled = (
  segments: OutgoingSend['segments'],
  assets: ((id: string, digest: string) => Uint8Array | undefined) | undefined,
) => {
  let raw = '';
  for (const segment of segments) {
    if ('text' in segment) {
      raw += segment.text;
    } else {
      const bytes = assets?.(segment.asset.id, segment.asset.digest);
      if (bytes === undefined) {
        return undefined;
      }
      raw += base64Lines(bytes);
    }
  }
  return raw;
};

// An inline image part, or a readable part Gmail served separately.
const imageAttachment = (content: SyntheticContent, attachmentId: string) => {
  const image = content.images?.[Number(attachmentId.slice('image-'.length))];
  return image === undefined
    ? notFound()
    : respond({
        size: image.size ?? image.bytes.length,
        data: Base64Url.encode(Uint8Array.from(image.bytes)),
      });
};
const fileAttachment = (content: SyntheticContent, attachmentId: string) => {
  if (attachmentId === 'attached-file') {
    return respond({
      size: notesText.length,
      data: Base64Url.encode(notesText),
    });
  }
  const file =
    content.attachments?.[Number(attachmentId.slice('file-'.length))];
  return file === undefined
    ? notFound()
    : respond({
        size: file.size ?? file.bytes.length,
        data: file.data ?? Base64Url.encode(Uint8Array.from(file.bytes)),
      });
};
const partAttachment = (content: SyntheticContent, attachmentId: string) => {
  const text = attachmentId === 'part-0-0' ? content.text : content.html;
  return text === undefined
    ? notFound()
    : respond({
        size: byteSize(text, content.charset),
        data: base64Url(text, content.charset),
      });
};
export function createSyntheticGmail({
  address: initialAddress = 'alex@example.invalid',
  messages: count = 0,
  assets,
}: {
  readonly address?: string;
  readonly messages?: number;
  // Verified Draft Asset bytes, as native code reads them from Draft storage to send.
  readonly assets?: (id: string, digest: string) => Uint8Array | undefined;
} = {}) {
  let address = initialAddress;
  let historyId = 1000;
  let nextId = 0x1_00;
  let expiredBefore = 0;
  const messages = new Map<string, SyntheticMessage>();
  // Cached newest-first message order; cleared whenever messages are added, removed or cleared.
  let sortedMessages: readonly SyntheticMessage[] | undefined = undefined;
  const invalidateOrder = () => {
    sortedMessages = undefined;
  };
  const orderedMessages = () => {
    sortedMessages ??= Arr.sort(
      [...messages.values()],
      Order.flip(
        Order.mapInput(
          Order.Number,
          (message: SyntheticMessage) => message.internalDate,
        ),
      ),
    );
    return sortedMessages;
  };
  const history: Array<{ id: number; kind: HistoryKind; message: string }> = [];
  const failures: Failure[] = [];
  // One-shot failures for a matching list page, after the pages before it succeeded.
  const pageFailures = new Map<string, Failure>();
  const openFailures: string[] = [];
  const commitFailures: string[] = [];
  const requests: Array<{ path: string; query: URLSearchParams }> = [];
  const modifies: Array<{
    id: string;
    add: readonly string[];
    remove: readonly string[];
  }> = [];
  const modifyFailures: ModifyFailure[] = [];
  // Messages Gmail accepted from messages.send, as assembled, with the thread each joined.
  const sends: Array<{ raw: string; threadId?: string; id: string }> = [];
  const sendFailures: SendFailure[] = [];
  const userLabels = new Map<string, string>();
  let nextLabel = 0;
  const labelFailures: Failure[] = [];
  const commits: string[] = [];
  let cache: { revision: number; address: string; document: string } | null =
    null;
  // History segments by name, written and pruned with the mailbox document they belong to.
  const historySegments = new Map<string, string>();
  // The Bounded Encrypted Body Cache, keyed by address and message ID.
  const bodies = new Map<string, string>();
  // The bodies stored as prefetch exclusion markers, in native's own tier.
  const excludedBodies = new Set<string>();
  const bodyFailures: string[] = [];
  const retainFailures: string[] = [];
  // Each body commit's tier and protected working set, as native admission receives them.
  const bodyCommits: Array<{
    id: string;
    tier: string;
    protectedIds: readonly string[];
  }> = [];
  // Each prune's protected working set, as native retention receives it.
  const bodyRetains: Array<readonly string[]> = [];
  // Messages whose bodies native admission refuses, as a full cache would.
  const refusedBodies = new Set<string>();

  const record = (kind: HistoryKind, message: string) => {
    historyId += 1;
    history.push({ id: historyId, kind, message });
  };
  const deliver = ({
    from = 'Maya Chen <maya@example.invalid>',
    subject = 'A note',
    snippet = 'Synthetic snippet',
    unread = true,
    at = Date.UTC(2026, 8, 1) + nextId * 60_000,
    content = { text: `${snippet}\n\nSynthetic body.` },
    headers = {},
    thread,
  }: {
    readonly from?: string;
    readonly subject?: string;
    readonly snippet?: string;
    readonly unread?: boolean;
    readonly at?: number;
    readonly content?: SyntheticContent;
    readonly headers?: Readonly<Record<string, string>>;
    // The Gmail thread the message joins; by default it starts its own.
    readonly thread?: string;
  } = {}) => {
    nextId += 1;
    const id = nextId.toString(16);
    messages.set(id, {
      id,
      threadId: thread ?? id,
      from,
      subject,
      snippet,
      internalDate: at,
      labels: new Set(unread ? ['INBOX', 'UNREAD'] : ['INBOX']),
      content,
      headers: Object.entries(headers).map(([name, value]) => ({
        name,
        value,
      })),
    });
    invalidateOrder();
    record('messagesAdded', id);
    return id;
  };
  for (let index = 0; index < count; index += 1) {
    deliver({ subject: `Synthetic message ${index}`, unread: index % 2 === 0 });
  }
  const relabel = (id: string, label: string, add: boolean) => {
    const labels = messages.get(id)?.labels;
    if (labels !== undefined) {
      if (add) {
        labels.add(label);
      } else {
        labels.delete(label);
      }
      record(add ? 'labelsAdded' : 'labelsRemoved', id);
    }
  };

  // Gmail lists Spam and Trash only when asked for them, and every other message without a label.
  const newestWith = (label: string | null, spamTrash: boolean) =>
    orderedMessages().filter(({ labels }) =>
      label === 'SPAM' || label === 'TRASH'
        ? spamTrash && labels.has(label)
        : !labels.has('SPAM') &&
          !labels.has('TRASH') &&
          (label === null || labels.has(label)),
    );
  // Gmail's own search covers all mail outside spam and trash, sender, subject and content alike.
  // Every word must appear, ignoring case; of Gmail's operators only `-in:` is modelled, leaving
  // out a system label such as `-in:inbox`.
  const searched = (query: string) => {
    const terms = query.toLowerCase().split(/\s+/u).filter(Boolean);
    const excluded = terms
      .filter((term) => term.startsWith('-in:'))
      .map((term) => term.slice('-in:'.length).toUpperCase());
    const words = terms.filter((term) => !term.startsWith('-in:'));
    return Arr.sort(
      [...messages.values()].filter(
        ({ labels, from, subject, snippet, content }) =>
          !labels.has('SPAM') &&
          !labels.has('TRASH') &&
          excluded.every(
            (label) => !labels.has(label === 'DRAFTS' ? 'DRAFT' : label),
          ) &&
          words.every((word) =>
            [from, subject, snippet, content.text ?? '', content.html ?? '']
              .join('\n')
              .toLowerCase()
              .includes(word),
          ),
      ),
      Order.flip(
        Order.mapInput(
          Order.Number,
          (message: SyntheticMessage) => message.internalDate,
        ),
      ),
    );
  };
  const listPage = (params: URLSearchParams) => {
    const query = params.get('q');
    const inbox =
      query === null
        ? newestWith(
            params.get('labelIds'),
            params.get('includeSpamTrash') === 'true',
          )
        : searched(query);
    const start = Number(params.get('pageToken') ?? 0);
    const end = start + Number(params.get('maxResults') ?? 100);
    return respond({
      messages: inbox
        .slice(start, end)
        .map(({ id, threadId }) => ({ id, threadId })),
      ...(end < inbox.length ? { nextPageToken: String(end) } : {}),
    });
  };
  // Gmail's `format=full` shape: one readable part, or an alternative of the text and HTML parts
  // and the inline images in a related scope, beside an attachment.
  const fullPayload = (message: SyntheticMessage) => {
    const { content } = message;
    // The message's own headers lead its top-level part, as in Gmail's response.
    const top = [
      { name: 'From', value: message.from },
      { name: 'Subject', value: message.subject },
      ...message.headers,
    ];
    const part = (mimeType: string, text: string, partId: string) => ({
      partId,
      mimeType,
      filename: '',
      headers: [
        {
          name: 'Content-Type',
          value: `${mimeType}; charset="${content.charset ?? 'utf8'}"`,
        },
        ...[content.disposition ?? []].flat().map((value) => ({
          name: 'Content-Disposition',
          value,
        })),
      ],
      body: content.separate
        ? {
            size: byteSize(text, content.charset),
            attachmentId: `part-${partId}`,
          }
        : {
            size: byteSize(text, content.charset),
            data: base64Url(text, content.charset),
          },
    });
    if (content.single === true) {
      const single =
        content.html === undefined
          ? part('text/plain', content.text ?? '', '0-0')
          : part('text/html', content.html, '0-1');
      return { ...single, headers: [...top, ...single.headers] };
    }
    const images = (content.images ?? []).map((image, index) => ({
      partId: `1-${index}`,
      mimeType: image.mimeType,
      filename: `image-${index}`,
      headers: [
        { name: 'Content-Type', value: image.mimeType },
        { name: 'Content-ID', value: `<${image.contentId}>` },
        { name: 'Content-Disposition', value: 'inline' },
      ],
      body: {
        size: image.size ?? image.bytes.length,
        attachmentId: `image-${index}`,
      },
    }));
    return {
      mimeType: 'multipart/mixed',
      filename: '',
      // A sent message keeps its own top-level Content-Type.
      headers: top.some(({ name }) => name === 'Content-Type')
        ? top
        : [
            ...top,
            {
              name: 'Content-Type',
              value: 'multipart/mixed; boundary="synthetic-mixed"',
            },
          ],
      parts: [
        {
          mimeType: 'multipart/related',
          filename: '',
          parts: [
            {
              mimeType: 'multipart/alternative',
              filename: '',
              parts: [
                ...(content.text === undefined
                  ? []
                  : [part('text/plain', content.text, '0-0')]),
                ...(content.html === undefined
                  ? []
                  : [part('text/html', content.html, '0-1')]),
              ],
            },
            ...images,
          ],
        },
        {
          mimeType: 'text/plain',
          filename: 'notes.txt',
          body: { size: notesText.length, attachmentId: 'attached-file' },
        },
        ...(content.attachments ?? []).map((file, index) => ({
          mimeType: file.mimeType,
          filename: file.filename,
          headers: [
            { name: 'Content-Type', value: file.mimeType },
            {
              name: 'Content-Disposition',
              value: file.disposition ?? 'attachment',
            },
          ],
          body: {
            size: file.size ?? file.bytes.length,
            attachmentId: `file-${index}`,
          },
        })),
      ],
    };
  };
  const attachment = (id: string, attachmentId: string) => {
    const content = messages.get(id)?.content;
    if (content === undefined) {
      return notFound();
    }
    if (attachmentId.startsWith('image-')) {
      return imageAttachment(content, attachmentId);
    }
    return attachmentId.startsWith('part-')
      ? partAttachment(content, attachmentId)
      : fileAttachment(content, attachmentId);
  };
  // Gmail's metadata format: the top-level type and the asked-for top-level headers, without parts.
  const listedMetadata = (
    message: SyntheticMessage,
    params: URLSearchParams,
  ) => {
    const { content } = message;
    const top = [
      { name: 'From', value: message.from },
      { name: 'Subject', value: message.subject },
      ...message.headers,
    ];
    const singleMime = content.html === undefined ? 'text/plain' : 'text/html';
    const mimeType = content.single === true ? singleMime : 'multipart/mixed';
    const mixedHeaders = top.some(({ name }) => name === 'Content-Type')
      ? top
      : [
          ...top,
          {
            name: 'Content-Type',
            value: 'multipart/mixed; boundary="synthetic-mixed"',
          },
        ];
    const headers: ReadonlyArray<Readonly<{ name: string; value: string }>> =
      content.single === true
        ? [
            ...top,
            {
              name: 'Content-Type',
              value: `${mimeType}; charset="${content.charset ?? 'utf8'}"`,
            },
            ...[content.disposition ?? []].flat().map((value) => ({
              name: 'Content-Disposition',
              value,
            })),
          ]
        : mixedHeaders;
    const asked = new Set([
      'From',
      'Subject',
      ...params.getAll('metadataHeaders'),
    ]);
    return {
      id: message.id,
      threadId: message.threadId,
      labelIds: [...message.labels],
      snippet: message.snippet,
      historyId: String(historyId),
      internalDate: String(message.internalDate),
      payload: {
        mimeType,
        headers: headers.filter(({ name }) => asked.has(name)),
      },
    };
  };
  const metadata = (id: string, params: URLSearchParams) => {
    const message = messages.get(id);
    if (message === undefined) {
      return notFound();
    }
    if (params.get('format') === 'full') {
      return respond({
        id: message.id,
        threadId: message.threadId,
        labelIds: [...message.labels],
        snippet: message.snippet,
        payload: fullPayload(message),
      });
    }
    return respond(listedMetadata(message, params));
  };

  // A Thread's messages, oldest first as Gmail answers, wherever each is; not found when it has none.
  const thread = (id: string, params: URLSearchParams) => {
    const held = Arr.sort(
      [...messages.values()].filter(({ threadId }) => threadId === id),
      Order.mapInput(
        Order.Number,
        (message: SyntheticMessage) => message.internalDate,
      ),
    );
    return held.length === 0
      ? notFound()
      : respond({
          id,
          historyId: String(historyId),
          messages: held.map((message) => listedMetadata(message, params)),
        });
  };
  // Three records per page, so long histories are paginated.
  const historyPage = (params: URLSearchParams) => {
    const start = Number(params.get('startHistoryId'));
    if (start < expiredBefore) {
      return notFound();
    }
    // `history` is strictly increasing by `id`; binary search for the first entry > `start`.
    let low = 0;
    let high = history.length;
    while (low < high) {
      const mid = Math.floor((low + high) / 2);
      if ((history[mid]?.id ?? 0) <= start) {
        low = mid + 1;
      } else {
        high = mid;
      }
    }
    const page = history.slice(low, low + 3);
    return respond({
      ...(page.length === 0
        ? {}
        : {
            history: page.map((entry) => ({
              id: String(entry.id),
              [entry.kind]: [{ message: { id: entry.message } }],
            })),
          }),
      ...(history.length - low > 3 ? { nextPageToken: 'more' } : {}),
      historyId: String(historyId),
    });
  };
  // A queued failure, or one registered for the requested list page.
  const nextFailure = (path: string, params: URLSearchParams) => {
    const listed = path === 'messages' ? (params.get('pageToken') ?? '') : null;
    const pageFailure = listed === null ? undefined : pageFailures.get(listed);
    if (listed !== null) {
      pageFailures.delete(listed);
    }
    return pageFailure ?? failures.shift();
  };
  const respondTo = (path: string, params: URLSearchParams) => {
    if (path === 'profile') {
      return respond({
        emailAddress: address,
        historyId: String(historyId),
        messagesTotal: messages.size,
      });
    }
    if (path === 'messages') {
      return listPage(params);
    }
    const threadId = /^threads\/(?<id>\w+)$/u.exec(path)?.groups?.id;
    if (threadId !== undefined) {
      return thread(threadId, params);
    }
    const [, id = '', attachmentId] =
      /^messages\/(?<id>\w+)(?:\/attachments\/(?<part>[\w-]+))?$/u.exec(path) ??
      [];
    if (attachmentId !== undefined) {
      return attachment(id, attachmentId);
    }
    if (id !== '') {
      return metadata(id, params);
    }
    if (path === 'labels') {
      return respond({
        labels: [
          ...systemLabels.map((label) => ({
            id: label,
            name: label,
            type: 'system',
          })),
          ...[...userLabels].map(([label, name]) => ({
            id: label,
            name,
            type: 'user',
          })),
        ],
      });
    }
    return path === 'history' ? historyPage(params) : notFound();
  };
  // Gmail's modify: unknown labels are a bad request and a missing message is not found.
  const modifyMessage = (
    id: string,
    add: readonly string[],
    remove: readonly string[],
  ) => {
    const message = messages.get(id);
    if (message === undefined) {
      return notFound();
    }
    if (
      [...add, ...remove].some(
        (label) => !systemLabels.includes(label) && !userLabels.has(label),
      )
    ) {
      return Promise.resolve({ status: 400, body: '{}' });
    }
    for (const label of remove) {
      relabel(id, label, false);
    }
    for (const label of add) {
      relabel(id, label, true);
    }
    return respond({
      id,
      threadId: message.threadId,
      labelIds: [...message.labels],
    });
  };
  const readGmail = (
    path: string,
    query: ReadonlyArray<readonly [string, string]>,
  ) => {
    const params = new URLSearchParams(
      query.map(([name, value]) => [name, value]),
    );
    requests.push({ path, query: params });
    const failure = nextFailure(path, params);
    if (failure === undefined) {
      return respondTo(path, params);
    }
    return 'code' in failure
      ? rejection(failure.code)
      : Promise.resolve({ status: failure.status, body: failure.body ?? '{}' });
  };
  // Gmail keeps an accepted message in Sent and in history.
  const accept = (raw: string, threadId: string | undefined) => {
    nextId += 1;
    const id = nextId.toString(16);
    const subject =
      /^Subject: (?<subject>.*)$/mu.exec(raw)?.groups?.subject ?? '';
    messages.set(id, {
      id,
      threadId: threadId ?? id,
      from: address,
      subject,
      snippet: subject,
      internalDate: Date.UTC(2026, 8, 1) + nextId * 60_000,
      labels: new Set(['SENT']),
      content: { text: '' },
      // Gmail keeps the message's own top-level MIME structure.
      headers: [...raw.matchAll(/^Content-Type: (?<value>multipart\/.*)\r$/gmu)]
        .slice(0, 1)
        .map((match) => ({
          name: 'Content-Type',
          value: match[1] ?? '',
        })),
    });
    invalidateOrder();
    record('messagesAdded', id);
    sends.push({ raw, id, ...(threadId === undefined ? {} : { threadId }) });
    return id;
  };
  let generation = 0;
  const current = (owner: Readonly<{ address: string; generation: string }>) =>
    owner.address === address && owner.generation === String(generation);
  const openedCache = () =>
    Promise.resolve({
      revision: cache?.revision ?? 0,
      address,
      generation: String(generation),
      owner: `synthetic-owner-${generation}`,
      document: cache?.address === address ? cache.document : null,
    });
  const remote = createSyntheticRemoteContent(current, () => address);
  const createLabel = (name: string) => {
    nextLabel += 1;
    const id = `Label_${nextLabel}`;
    userLabels.set(id, name);
    return id;
  };
  const attachments = createSyntheticAttachments(current);
  const native = {
    gmailRequest: (path, query, owner) => {
      if (owner.signal?.aborted === true) {
        throw new Error('The Gmail request was cancelled.');
      }
      return owner.address === address &&
        owner.generation === String(generation)
        ? readGmail(path, query)
        : rejection('mailbox-invalidated');
    },
    // Tests that save the vacation responder answer for Gmail themselves.
    gmailSaveVacation: () => rejection('unavailable'),
    // A Gmail connection reaches no Microsoft mail.
    graphRequest: () => rejection('unavailable'),
    graphModify: () => rejection('unavailable'),
    graphSaveAutomaticReplies: () => rejection('unavailable'),
    graphChangeCategory: () => rejection('unavailable'),
    graphSend: () => rejection('unavailable'),
    graphPrepare: () => rejection('unavailable'),
    graphDiscard: () => rejection('unavailable'),
    gmailModify: async ({ message: id, add, remove }, owner) => {
      if (
        owner.address !== address ||
        owner.generation !== String(generation)
      ) {
        return rejection('mailbox-invalidated');
      }
      modifies.push({ id, add, remove });
      const failure = modifyFailures.shift();
      if (failure === undefined) {
        return modifyMessage(id, add, remove);
      }
      if ('lost' in failure) {
        await modifyMessage(id, add, remove);
        return rejection('unavailable');
      }
      return 'code' in failure
        ? rejection(failure.code)
        : { status: failure.status, body: failure.body ?? '{}' };
    },
    // Gmail's labels.create: a blank name is a bad request, and one that another label has,
    // ignoring case, conflicts.
    gmailCreateLabel: async (name, owner) => {
      if (!current(owner)) {
        return rejection('mailbox-invalidated');
      }
      const failure = labelFailures.shift();
      if (failure !== undefined) {
        return 'code' in failure
          ? rejection(failure.code)
          : { status: failure.status, body: failure.body ?? '{}' };
      }
      if (name.trim() === '') {
        return { status: 400, body: '{}' };
      }
      if (
        [...systemLabels, ...userLabels.values()].some(
          (taken) => taken.toLowerCase() === name.toLowerCase(),
        )
      ) {
        return { status: 409, body: '{}' };
      }
      return respond({ id: createLabel(name), name, type: 'user' });
    },
    gmailSend: async ({ segments, threadId }, owner) => {
      if (!current(owner)) {
        return rejection('mailbox-invalidated');
      }
      const raw = assembled(segments, assets);
      if (raw === undefined) {
        return rejection('attachment-missing');
      }
      const failure = sendFailures.shift();
      if (failure !== undefined && !('lost' in failure)) {
        return 'code' in failure
          ? rejection(failure.code)
          : { status: failure.status, body: failure.body ?? '{}' };
      }
      const id = accept(raw, threadId);
      await Promise.resolve();
      return failure === undefined
        ? {
            status: 200,
            body: JSON.stringify({
              id,
              threadId: threadId ?? id,
              labelIds: ['SENT'],
            }),
          }
        : rejection('delivery-unknown');
    },
    openMailboxSegment: (owner, name) =>
      current(owner)
        ? Promise.resolve({ document: historySegments.get(name) ?? null })
        : rejection('mailbox-invalidated'),
    openMailbox: () => {
      const code = openFailures.shift();
      return code === undefined ? openedCache() : rejection(code);
    },
    openCachedMailbox: () => openedCache(),
    /* oxlint-disable eslint/max-params -- The history write rides on the native commit. */
    // fallow-ignore-next-line complexity -- Mirrors the native store's owner, revision and history-write refusals.
    commitMailbox: (
      owner: Readonly<{ address: string; generation: string }>,
      expectedRevision: number,
      document: string,
      written?: HistoryWrite,
    ) => {
      const code = commitFailures.shift();
      if (code !== undefined) {
        return rejection(code);
      }
      if (
        owner.address !== address ||
        owner.generation !== String(generation)
      ) {
        return rejection('mailbox-invalidated');
      }
      if ((cache?.revision ?? 0) !== expectedRevision) {
        return rejection('conflict');
      }
      cache = {
        revision: expectedRevision + 1,
        address: owner.address,
        document,
      };
      if (written !== undefined) {
        for (const [name, segment] of Object.entries(written.segments)) {
          historySegments.set(name, segment);
        }
        const kept = new Set(written.keep);
        for (const name of historySegments.keys()) {
          if (!kept.has(name)) {
            historySegments.delete(name);
          }
        }
      }
      commits.push(document);
      return Promise.resolve({
        ...cache,
        generation: String(generation),
        owner: `synthetic-owner-${generation}`,
      });
    },
    /* oxlint-enable eslint/max-params */
    openMessageBody: (owner, id) => {
      const code = bodyFailures.shift();
      if (code !== undefined) {
        return rejection(code);
      }
      return current(owner)
        ? Promise.resolve({
            document: bodies.get(bodyKey(owner.address, id)) ?? null,
          })
        : rejection('mailbox-invalidated');
    },
    commitMessageBody: (
      owner,
      id,
      { document, tier, protectedIds, expectedRevision },
    ) => {
      if (!current(owner)) {
        return rejection('mailbox-invalidated');
      }
      if (
        expectedRevision !== undefined &&
        expectedRevision !== (cache?.revision ?? 0)
      ) {
        return rejection('conflict');
      }
      bodyCommits.push({ id, tier, protectedIds });
      if (refusedBodies.has(id)) {
        return Promise.resolve({ admitted: false });
      }
      const key = bodyKey(owner.address, id);
      bodies.set(key, document);
      if (tier === 'excluded') {
        excludedBodies.add(key);
      } else {
        excludedBodies.delete(key);
      }
      return Promise.resolve({ admitted: true });
    },
    readMessageBodies: (owner, ids) =>
      current(owner)
        ? Promise.resolve({
            documents: ids.map(
              (id) => bodies.get(bodyKey(owner.address, id)) ?? null,
            ),
          })
        : rejection('mailbox-invalidated'),
    listMessageBodies: (owner, ids) => {
      if (!current(owner)) {
        return rejection('mailbox-invalidated');
      }
      const stored = ids.filter((id) => bodies.has(bodyKey(owner.address, id)));
      return Promise.resolve({
        stored,
        excluded: stored.filter((id) =>
          excludedBodies.has(bodyKey(owner.address, id)),
        ),
      });
    },
    retainMessageBodies: (owner, ids, protectedIds) => {
      bodyRetains.push(protectedIds);
      const code = retainFailures.shift();
      if (code !== undefined) {
        return rejection(code);
      }
      if (!current(owner)) {
        return rejection('mailbox-invalidated');
      }
      if (owner.revision !== (cache?.revision ?? 0)) {
        return rejection('conflict');
      }
      const kept = new Set(ids.map((id) => bodyKey(owner.address, id)));
      for (const key of bodies.keys()) {
        if (!kept.has(key)) {
          bodies.delete(key);
          excludedBodies.delete(key);
        }
      }
      return Promise.resolve(null);
    },
    ...attachments.native,
    ...remote.native,
  } satisfies NativeGmailMailbox;

  return {
    native,
    requests,
    commits,
    // Modify requests that reached Gmail, in order.
    modifies,
    // Messages Gmail accepted, in order.
    sends,
    failSend: (...next: readonly SendFailure[]) => {
      sendFailures.push(...next);
    },
    deliver,
    labelsOf: (id: string) => [...(messages.get(id)?.labels ?? [])],
    // A label created in Gmail; its ID never matches its name.
    createLabel,
    deleteLabel: (id: string) => {
      userLabels.delete(id);
      for (const message of messages.values()) {
        if (message.labels.delete(id)) {
          record('labelsRemoved', message.id);
        }
      }
    },
    // A label change made in Gmail itself, outside this device.
    setLabel: (id: string, label: string, applied: boolean) => {
      relabel(id, label, applied);
    },
    archive: (id: string) => {
      relabel(id, 'INBOX', false);
    },
    markRead: (id: string) => {
      relabel(id, 'UNREAD', false);
    },
    label: (id: string, label: string) => {
      relabel(id, label, true);
    },
    bodyCommits,
    bodyRetains,
    ...remote.controls,
    savedFiles: attachments.savedFiles,
    presentations: attachments.presentations,
    failSave: attachments.failSave,
    failPresent: attachments.failPresent,
    cancelSave: attachments.cancelSave,
    // Native admission refuses this message's body, as when it cannot fit.
    refuseBody: (id: string) => {
      refusedBodies.add(id);
    },
    remove: (id: string) => {
      messages.delete(id);
      invalidateOrder();
      record('messagesDeleted', id);
    },
    // Gmail no longer has history up to now.
    expireHistory: () => {
      expiredBefore = historyId + 1;
    },
    // A foreground restore verifies the same mailbox again: its generation changes, its files stay.
    restore: () => {
      generation += 1;
    },
    // Another Gmail mailbox is connected on the device.
    reselect: (next: string) => {
      address = next;
      generation += 1;
      cache = null;
      historySegments.clear();
      bodies.clear();
      // Native code removes the previous connection's files with its cache.
      attachments.savedFiles.clear();
      excludedBodies.clear();
      messages.clear();
      invalidateOrder();
      userLabels.clear();
    },
    fail: (...next: readonly Failure[]) => {
      failures.push(...next);
    },
    failPage: (pageToken: string, failure: Failure) => {
      pageFailures.set(pageToken, failure);
    },
    failOpen: (code: string) => {
      openFailures.push(code);
    },
    failCommit: (code: string) => {
      commitFailures.push(code);
    },
    failModify: (...next: readonly ModifyFailure[]) => {
      modifyFailures.push(...next);
    },
    failCreateLabel: (...next: readonly Failure[]) => {
      labelFailures.push(...next);
    },
    failBodyOpen: (code: string) => {
      bodyFailures.push(code);
    },
    failRetain: (code: string) => {
      retainFailures.push(code);
    },
    // The decoded body documents this device holds, by message ID.
    cachedBodies: () =>
      new Map(
        [...bodies]
          .filter(([key]) => key.startsWith(`${address}\n`))
          .map(([key, document]) => [key.slice(address.length + 1), document]),
      ),
  };
}

// A connection native code does not know reaches no Gmail mailbox.
