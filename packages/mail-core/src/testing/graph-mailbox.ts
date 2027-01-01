/* oxlint-disable typescript/prefer-readonly-parameter-types -- Tests change the synthetic mailbox's messages between steps. */
import * as Arr from 'effect/Array';
import * as Base64 from 'effect/encoding/Base64';
import * as Order from 'effect/Order';

import type { NativeGmailMailbox } from '../inbox-store.ts';
import type { GraphChange } from '../microsoft-graph.ts';
import type { DraftFile } from '../outgoing-message.ts';

import { assembled, createSyntheticGmail } from './gmail-mailbox.ts';

// A controlled Microsoft Graph mailbox for tests. It answers the Graph requests a Microsoft Inbox
// makes with Graph's response shapes: each folder's list, delta rounds with page and delta links,
// messages and their attachments, folders, search, and read-state and move changes. The native
// mailbox cache, bodies and files are the synthetic Gmail mailbox's, which follow the same native
// rules for every provider.
interface SyntheticGraphAttachment {
  readonly name: string;
  readonly contentType: string;
  readonly bytes: Uint8Array | readonly number[];
  readonly isInline?: boolean;
  readonly contentId?: string;
}

// The people a message names by role, by address.
type SyntheticRecipients = Readonly<
  Partial<Record<'to' | 'cc' | 'bcc', readonly string[]>>
>;

interface SyntheticGraphMessage {
  readonly id: string;
  readonly conversationId: string;
  readonly receivedDateTime: string;
  readonly receivedAt: number;
  readonly subject: string;
  readonly bodyPreview: string;
  readonly from: Readonly<{ name: string; address: string }>;
  readonly recipients: SyntheticRecipients;
  // When it was sent, if not when it was received.
  readonly sentAt?: number;
  readonly isDraft?: boolean;
  isRead: boolean;
  // A well-known folder's name, or a folder's ID.
  folder: string;
  // Its Outlook categories, by name.
  categories: readonly string[];
  readonly body: Readonly<{ contentType: 'html' | 'text'; content: string }>;
  readonly attachments: readonly SyntheticGraphAttachment[];
  readonly headers: ReadonlyArray<Readonly<{ name: string; value: string }>>;
  // A sent message's own Message-ID, which Sent Items are searched by.
  readonly internetMessageId?: string;
  // A meeting request's iCalendar text, which only its MIME carries.
  readonly calendar?: string;
}

type Failure =
  | { readonly status: number; readonly body?: string }
  | { readonly code: string };
// A change Graph applies but whose reply never arrives.
type ModifyFailure = Failure | { readonly lost: true };
// A send Graph accepts but whose reply never arrives.
type SendFailure = Failure | { readonly lost: true };
// Keeping a draft fails once `after` of its files are attached: Graph refuses the next request,
// or the attempt stops there, as when the app quits, leaving the draft behind.
type PrepareFailure = (Failure | { readonly interrupted: true }) &
  Readonly<{ after: number }>;
// An Outlook draft graphPrepare kept: its MIME without files, its Message-ID and attached files.
interface OutlookDraft {
  readonly raw: string;
  readonly messageId: string;
  readonly attachments: SyntheticGraphAttachment[];
}

const wellKnown: Readonly<Record<string, string>> = {
  inbox: 'Inbox',
  archive: 'Archive',
  deleteditems: 'Deleted Items',
  junkemail: 'Junk Email',
  drafts: 'Drafts',
  sentitems: 'Sent Items',
  outbox: 'Outbox',
};
// Graph names a well-known folder by its own ID in parentFolderId.
const folderId = (folder: string) =>
  folder in wellKnown ? `AQMkFolder-${folder}=` : folder;

const graph = 'https://graph.microsoft.com/v1.0';

const respond = (body: unknown) =>
  Promise.resolve({ status: 200, body: JSON.stringify(body) });
const notFound = () =>
  Promise.resolve({
    status: 404,
    body: JSON.stringify({ error: { code: 'ErrorItemNotFound' } }),
  });
const rejection = (code: string) =>
  Promise.reject(Object.assign(new Error('Synthetic failure'), { code }));

const deltaLink = (folder: string, query: string) =>
  `${graph}/me/mailfolders('${folder}')/messages/delta?${query}`;

// A folder's messages, its delta or one of its messages, by a well-known folder's name or a folder's
// ID, as `mailFolders/{folder}` or `mailFolders('{folder}')`.
const folderMessagesPath =
  /^\/v1\.0\/me\/mail[Ff]olders(?:\/(?<plain>[^/(]+)|\('(?<quoted>[^']+)'\))\/messages(?:\/(?<rest>[^/]+))?$/u;

// Graph's attachment size counts more than the file's bytes.
const graphSize = (attachment: SyntheticGraphAttachment) =>
  attachment.bytes.length + 120;

const skipped = (url: URL) => Number(url.searchParams.get('$skip') ?? 0);

export function createSyntheticGraph({
  address = 'casey@example.invalid',
  messages: count = 0,
  pageSize = 2,
  folderPageSize = Number.POSITIVE_INFINITY,
  inboxName = 'Inbox',
  assets,
}: {
  readonly address?: string;
  readonly messages?: number;
  // Items per list and delta page, as Graph's odata.maxpagesize preference allows.
  readonly pageSize?: number;
  // Folders per folder list page, every folder in one unless given.
  readonly folderPageSize?: number;
  // The provider's localized display name, independent of the app's language.
  readonly inboxName?: string;
  // A Draft Asset's verified bytes as native code reads them; undefined when they no longer verify.
  readonly assets?: (id: string, digest: string) => Uint8Array | undefined;
} = {}) {
  const storage = createSyntheticGmail({ address });
  const messages = new Map<string, SyntheticGraphMessage>();
  // Cached newest-first listings per folder; cleared on any message addition, move or purge.
  const folderListings = new Map<string, readonly SyntheticGraphMessage[]>();
  const invalidateListings = () => {
    folderListings.clear();
  };
  // Every change in order; a delta link names the change it was issued after.
  const changes: string[] = [];
  let expiredBefore = 0;
  // Each later round, even an empty one, returns a link Graph has not issued before.
  let rotating = false;
  let rounds = 0;
  let nextId = 0;
  const failures: Failure[] = [];
  const modifyFailures: ModifyFailure[] = [];
  const requests: URL[] = [];
  // Changes Graph received, in order, and the search texts it was asked for.
  const modifies: Array<Readonly<{ message: string } & GraphChange>> = [];
  const searches: string[] = [];
  // The mailbox's own folders by ID, and well-known folders this mailbox lacks.
  const folders = new Map<
    string,
    Readonly<{ name: string; parent?: string }>
  >();
  const missingFolders = new Set<string>();
  let nextFolder = 0;
  // Messages Graph accepted, as assembled, the IDs of their Sent Items copies, and the files an
  // Outlook draft carried.
  const sends: Array<{
    raw: string;
    id: string;
    attachments: readonly SyntheticGraphAttachment[];
  }> = [];
  // Messages moved in from another connection, as imported, by the folder and ID they took.
  const imports: Array<{ folder: string; raw: string; id: string }> = [];
  const drafts = new Map<string, OutlookDraft>();
  const prepareFailures: PrepareFailure[] = [];
  const discardFailures: Failure[] = [];
  const sendFailures: SendFailure[] = [];
  // Accepted messages whose Sent Items copy Microsoft has not filed yet.
  let filing: SyntheticGraphMessage[] | undefined = undefined;

  const deliver = ({
    from = { name: 'Rowan Hale', address: 'rowan@example.invalid' },
    recipients = {},
    sentAt,
    isDraft,
    subject = 'A note',
    preview = 'Synthetic preview',
    isRead = false,
    at = Date.UTC(2026, 8, 1) + (nextId + 1) * 60_000,
    body = { contentType: 'text', content: `${preview}\n\nSynthetic body.` },
    attachments = [],
    headers = [],
    folder = 'inbox',
    categories = [],
    calendar,
    conversation,
  }: {
    readonly from?: SyntheticGraphMessage['from'];
    readonly recipients?: SyntheticRecipients;
    readonly sentAt?: number;
    readonly isDraft?: boolean;
    readonly subject?: string;
    readonly preview?: string;
    readonly isRead?: boolean;
    readonly at?: number;
    readonly body?: SyntheticGraphMessage['body'];
    readonly attachments?: readonly SyntheticGraphAttachment[];
    readonly headers?: SyntheticGraphMessage['headers'];
    // A well-known folder's name or a folder's ID.
    readonly folder?: string;
    readonly categories?: readonly string[];
    readonly calendar?: string;
    // The conversation the message joins; by default it starts its own.
    readonly conversation?: string;
  } = {}) => {
    nextId += 1;
    const received = new Date(at);
    // Graph IDs are long URL-safe base64 text.
    const id = `AAMkAGI2-${String(nextId).padStart(4, '0')}_x=`;
    messages.set(id, {
      id,
      conversationId: conversation ?? `conversation-${nextId}`,
      receivedDateTime: received.toISOString().replace('.000Z', 'Z'),
      receivedAt: received.getTime(),
      subject,
      bodyPreview: preview,
      from,
      recipients,
      ...(sentAt === undefined ? {} : { sentAt }),
      ...(isDraft === undefined ? {} : { isDraft }),
      isRead,
      folder,
      categories,
      body,
      attachments,
      headers,
      ...(calendar === undefined ? {} : { calendar }),
    });
    invalidateListings();
    changes.push(id);
    return id;
  };
  for (let index = 0; index < count; index += 1) {
    deliver({ subject: `Synthetic message ${index}`, isRead: index % 2 === 1 });
  }
  const change = (
    id: string,
    update: (message: SyntheticGraphMessage) => void,
  ) => {
    const message = messages.get(id);
    if (message !== undefined) {
      const previousFolder = message.folder;
      update(message);
      if (message.folder !== previousFolder) {
        invalidateListings();
      }
      changes.push(id);
    }
  };

  const listed = ({
    id,
    conversationId,
    receivedDateTime,
    subject,
    bodyPreview,
    from,
    isRead,
    categories,
  }: SyntheticGraphMessage) => ({
    '@odata.etag': 'W/"synthetic"',
    id,
    conversationId,
    receivedDateTime,
    subject,
    bodyPreview,
    isRead,
    from: { emailAddress: from },
    categories,
  });
  // Graph does not count inline attachments.
  const hasAttachments = ({ attachments }: SyntheticGraphMessage) =>
    attachments.some(({ isInline }) => isInline !== true);
  const draftStatus = (url: URL, message: SyntheticGraphMessage) =>
    url.searchParams.get('$select')?.split(',').includes('isDraft') === true
      ? { isDraft: message.isDraft ?? false }
      : {};
  // A listed message with what else `url` selects; Graph names each only when asked.
  const selected = (url: URL, message: SyntheticGraphMessage) => {
    const fields = url.searchParams.get('$select')?.split(',') ?? [];
    return {
      ...listed(message),
      ...Object.fromEntries(
        (['to', 'cc', 'bcc'] as const)
          .filter((role) => fields.includes(`${role}Recipients`))
          .map((role) => [
            `${role}Recipients`,
            (message.recipients[role] ?? []).map((each) => ({
              emailAddress: { name: `Person ${each}`, address: each },
            })),
          ]),
      ),
      ...(fields.includes('sentDateTime')
        ? {
            sentDateTime:
              message.sentAt === undefined
                ? listed(message).receivedDateTime
                : new Date(message.sentAt).toISOString(),
          }
        : {}),
      ...draftStatus(url, message),
      ...(fields.includes('hasAttachments')
        ? { hasAttachments: hasAttachments(message) }
        : {}),
      ...(fields.includes('internetMessageHeaders')
        ? { internetMessageHeaders: message.headers }
        : {}),
    };
  };
  const inFolder =
    (folder: string) =>
    (
      message: SyntheticGraphMessage | undefined,
    ): message is SyntheticGraphMessage =>
      message?.folder === folder;
  const newest = (folder: string) => {
    let cached = folderListings.get(folder);
    if (cached === undefined) {
      cached = Arr.sort(
        [...messages.values()].filter(inFolder(folder)),
        Order.flip(
          Order.mapInput(
            Order.String,
            (message: SyntheticGraphMessage) => message.receivedDateTime,
          ),
        ),
      );
      folderListings.set(folder, cached);
    }
    return cached;
  };

  // The first round lists every message in the folder over several pages; a later round names each
  // message changed since its link, or `@removed` when it left the folder.
  const delta = (url: URL, folder: string) => {
    const token = url.searchParams.get('$deltatoken');
    if (token !== null) {
      const after = Number(token.split('r')[0]);
      if (after < expiredBefore) {
        return Promise.resolve({
          status: 410,
          body: JSON.stringify({ error: { code: 'SyncStateNotFound' } }),
        });
      }
      const changed = [...new Set(changes.slice(after))];
      return respond({
        value: changed.flatMap((id): unknown[] => {
          const message = messages.get(id);
          return inFolder(folder)(message)
            ? [listed(message)]
            : [{ id, '@removed': { reason: 'changed' } }];
        }),
        '@odata.deltaLink': deltaLink(
          folder,
          rotating
            ? `$deltatoken=${changes.length}r${(rounds += 1)}`
            : `$deltatoken=${changes.length}`,
        ),
      });
    }
    const [offset = 0, issued = changes.length] = (
      url.searchParams.get('$skiptoken') ?? ''
    )
      .split('.')
      .filter(Boolean)
      .map(Number);
    const listing = newest(folder);
    const end = offset + pageSize;
    return respond({
      value: listing.slice(offset, end).map(listed),
      ...(end < listing.length
        ? {
            '@odata.nextLink': deltaLink(folder, `$skiptoken=${end}.${issued}`),
          }
        : { '@odata.deltaLink': deltaLink(folder, `$deltatoken=${issued}`) }),
    });
  };

  const placement = ({
    id,
    folder,
    isRead,
    categories,
  }: SyntheticGraphMessage) => ({
    id,
    parentFolderId: folderId(folder),
    isRead,
    categories,
  });
  const message = (url: URL, id: string, path: readonly string[]) => {
    const offset = skipped(url);
    const found = messages.get(id);
    if (found === undefined) {
      return notFound();
    }
    const attachments = found.attachments.map((attachment, index) => ({
      attachment,
      id: `${found.id}-attachment-${index}`,
    }));
    if (path[0] === '$value') {
      // Outlook's MIME of a meeting request: its body, then its calendar.
      return found.calendar === undefined
        ? notFound()
        : Promise.resolve({
            status: 200,
            body: [
              `Subject: ${found.subject}`,
              'Content-Type: multipart/alternative; boundary="meeting"',
              '',
              '--meeting',
              'Content-Type: text/plain; charset="utf-8"',
              '',
              found.body.content,
              '--meeting',
              'Content-Type: text/calendar; charset="utf-8"; method=REQUEST',
              'Content-Transfer-Encoding: base64',
              '',
              Base64.encode(new TextEncoder().encode(found.calendar)),
              '--meeting--',
              '',
            ].join('\r\n'),
          });
    }
    if (path.length === 0) {
      return respond({
        ...(found.calendar === undefined
          ? {}
          : { '@odata.type': '#microsoft.graph.eventMessageRequest' }),
        id,
        body: found.body,
        from: { emailAddress: found.from },
        toRecipients: [{ emailAddress: { name: 'Casey', address } }],
        ccRecipients: [],
        replyTo: [],
        internetMessageId: found.internetMessageId ?? `<${id}@example.invalid>`,
        internetMessageHeaders: found.headers,
        hasAttachments: hasAttachments(found),
        ...draftStatus(url, found),
      });
    }
    if (path.length === 1) {
      return respond({
        value: attachments
          .slice(offset, offset + pageSize)
          .map(({ attachment, id: attachmentId }) => ({
            '@odata.type': '#microsoft.graph.fileAttachment',
            id: attachmentId,
            name: attachment.name,
            contentType: attachment.contentType,
            size: graphSize(attachment),
            isInline: attachment.isInline === true,
            contentId: attachment.contentId ?? null,
          })),
        ...(offset + pageSize < attachments.length
          ? {
              '@odata.nextLink': `${graph}/me/messages/${id}/attachments?$skip=${offset + pageSize}`,
            }
          : {}),
      });
    }
    const file = attachments.find(
      ({ id: attachmentId }) => attachmentId === path[1],
    );
    return file === undefined
      ? notFound()
      : respond({
          '@odata.type': '#microsoft.graph.fileAttachment',
          id: file.id,
          contentId: file.attachment.contentId ?? null,
          contentBytes: Base64.encode(
            file.attachment.bytes instanceof Uint8Array
              ? file.attachment.bytes
              : Uint8Array.from(file.attachment.bytes),
          ),
        });
  };

  const fail = (failure: Failure) =>
    'code' in failure
      ? rejection(failure.code)
      : Promise.resolve({ status: failure.status, body: failure.body ?? '{}' });

  const folderPage = (url: URL, folder: string) => {
    const offset = Number(url.searchParams.get('$skip') ?? 0);
    // Graph returns at most $top messages a page.
    const size = Math.min(
      pageSize,
      Number(url.searchParams.get('$top') ?? pageSize),
    );
    const until = url.searchParams
      .get('$filter')
      ?.replace('receivedDateTime le ', '');
    const untilMs = until === undefined ? undefined : Date.parse(until);
    const all = newest(folder);
    const listing =
      untilMs === undefined
        ? all
        : all.filter((each) => each.receivedAt <= untilMs);
    const next = new URL(url);
    next.searchParams.set('$skip', String(offset + size));
    return respond({
      value: listing
        .slice(offset, offset + size)
        .map((each) => selected(url, each)),
      ...(offset + size < listing.length
        ? {
            '@odata.nextLink': next.toString(),
          }
        : {}),
    });
  };

  // A well-known folder's ID, or every top-level folder; a removed folder is gone from both.
  // The folders inside `parent`, a folder's ID, or the top-level ones, each with its count of
  // folders of its own.
  const children = (parent: string | undefined) => {
    const childCounts = new Map<string, number>();
    for (const folder of folders.values()) {
      if (folder.parent !== undefined) {
        const key = folderId(folder.parent);
        childCounts.set(key, (childCounts.get(key) ?? 0) + 1);
      }
    }
    return [
      ...(parent === undefined
        ? Object.entries(wellKnown)
            .filter(([known]) => !missingFolders.has(known))
            .map(([known, displayName]) => ({
              id: folderId(known),
              displayName: known === 'inbox' ? inboxName : displayName,
            }))
        : []),
      ...[...folders]
        .filter(
          ([, folder]) =>
            (folder.parent === undefined
              ? undefined
              : folderId(folder.parent)) === parent,
        )
        .map(([id, folder]) => ({ id, displayName: folder.name })),
    ].map((folder) => ({
      ...folder,
      childFolderCount: childCounts.get(folder.id) ?? 0,
    }));
  };
  // A well-known folder's name or a folder's ID as a path names it, or undefined when it is gone.
  const pathFolder = (segment: string) => {
    const name = decodeURIComponent(segment);
    const known = name.toLowerCase();
    if (known in wellKnown) {
      return missingFolders.has(known) ? undefined : known;
    }
    return folders.has(name) ? name : undefined;
  };
  // A folder's ID and message count, a folder's own folders, or every top-level folder; a removed
  // folder is gone from each.
  const folderRead = (url: URL) => {
    const path =
      /^\/v1\.0\/me\/mail[Ff]olders(?:\/(?<name>[^/]+)(?<nested>\/childFolders)?)?$/u.exec(
        url.pathname,
      );
    if (path === null) {
      return undefined;
    }
    const { name, nested } = path.groups ?? {};
    if (name === undefined || nested !== undefined) {
      const listing = children(name);
      const offset = Number(url.searchParams.get('$skip') ?? 0);
      const next = new URL(url);
      next.searchParams.set('$skip', String(offset + folderPageSize));
      return respond({
        value: listing.slice(offset, offset + folderPageSize),
        ...(offset + folderPageSize < listing.length
          ? { '@odata.nextLink': next.toString() }
          : {}),
      });
    }
    const folder = pathFolder(name);
    return folder === undefined
      ? notFound()
      : respond({
          id: folderId(folder),
          totalItemCount: newest(folder).length,
        });
  };
  // A folder's newest messages, its delta, or one of its messages, as a delta change is read. Like
  // Graph, a message is read by its ID wherever it is now; a folder that is gone is not found.
  const folderMessages = (url: URL) => {
    const groups = folderMessagesPath.exec(url.pathname)?.groups;
    if (groups === undefined) {
      return undefined;
    }
    const folder = pathFolder(groups.plain ?? groups.quoted ?? '');
    if (folder === undefined) {
      return notFound();
    }
    if (groups.rest === undefined) {
      return folderPage(url, folder);
    }
    if (groups.rest === 'delta') {
      return delta(url, folder);
    }
    const found = messages.get(decodeURIComponent(groups.rest));
    return found === undefined
      ? notFound()
      : respond({
          ...selected(url, found),
          parentFolderId: folderId(found.folder),
        });
  };
  // Where a message is, as organizing reads it back, with the other fields asked for.
  const placementRead = (url: URL) => {
    if (url.searchParams.get('$select')?.includes('parentFolderId') !== true) {
      return undefined;
    }
    const found = messages.get(
      decodeURIComponent(url.pathname.split('/').at(-1) ?? ''),
    );
    return found === undefined
      ? notFound()
      : respond({ ...selected(url, found), ...placement(found) });
  };
  // Graph's search of every folder: each quoted word must appear in the sender, subject or preview,
  // and each KQL property restriction the Inbox writes must hold.
  const searchTerm = (each: SyntheticGraphMessage, word: string) => {
    const day = each.receivedDateTime.slice(0, 10);
    const { property, value = '' } =
      /^(?<property>from:|hasattachments:|received>=|received<)(?<value>.+)$/u.exec(
        word,
      )?.groups ?? {};
    if (property === 'from:') {
      return `${each.from.name} ${each.from.address}`
        .toLowerCase()
        .includes(value);
    }
    if (property === 'hasattachments:') {
      return hasAttachments(each) === (value === 'true');
    }
    if (property !== undefined) {
      return property === 'received>=' ? day >= value : day < value;
    }
    return [each.from.name, each.from.address, each.subject, each.bodyPreview]
      .join(' ')
      .toLowerCase()
      .includes(word);
  };
  const searchPage = (url: URL) => {
    const search = url.searchParams.get('$search');
    if (url.pathname !== '/v1.0/me/messages' || search === null) {
      return undefined;
    }
    searches.push(search);
    // The received days' group of restrictions reads as its restrictions.
    const words = search
      .replaceAll(/^"|"$|[()]/gu, '')
      .split(/\s+/u)
      .filter((word) => word !== 'AND')
      .map((word) => word.toLowerCase());
    const matching = Arr.sort(
      [...messages.values()].filter((each) =>
        words.every((word) => searchTerm(each, word)),
      ),
      Order.flip(
        Order.mapInput(
          Order.String,
          (each: SyntheticGraphMessage) => each.receivedDateTime,
        ),
      ),
    );
    const offset = Number(url.searchParams.get('$skiptoken') ?? 0);
    const end = offset + pageSize;
    return respond({
      value: matching.slice(offset, end).map((each) => ({
        ...selected(url, each),
        parentFolderId: folderId(each.folder),
      })),
      ...(end < matching.length
        ? {
            '@odata.nextLink': `${graph}/me/messages?$search=${encodeURIComponent(search)}&$select=${url.searchParams.get('$select') ?? ''}&$skiptoken=${end}`,
          }
        : {}),
    });
  };

  // A conversation's messages in every folder, in no particular order, a page at a time.
  const conversationPage = (url: URL) => {
    const id = /^conversationId eq '(?<id>.+)'$/u.exec(
      url.searchParams.get('$filter') ?? '',
    )?.groups?.id;
    if (url.pathname !== '/v1.0/me/messages' || id === undefined) {
      return undefined;
    }
    const matching = [...messages.values()].filter(
      (each) => each.conversationId === id.replaceAll("''", "'"),
    );
    const offset = Number(url.searchParams.get('$skip') ?? 0);
    const end =
      offset + Math.min(pageSize, Number(url.searchParams.get('$top')));
    const next = new URL(url);
    next.searchParams.set('$skip', String(end));
    return respond({
      value: matching.slice(offset, end).map((each) => ({
        ...selected(url, each),
        parentFolderId: folderId(each.folder),
      })),
      ...(matching.length > end ? { '@odata.nextLink': next.toString() } : {}),
    });
  };

  // A folder's messages with one Message-ID, as the Outbox looks for a message it sent in Sent
  // Items, or a move for the copy it imported.
  const copies = (url: URL, folder?: string) => {
    const id = /^internetMessageId eq '(?<id>.+)'$/u.exec(
      url.searchParams.get('$filter') ?? '',
    )?.groups?.id;
    return respond({
      value: [...messages.values()]
        .filter(
          (each) =>
            (folder === undefined || each.folder === folder) &&
            each.internetMessageId !== undefined &&
            each.internetMessageId === id?.replaceAll("''", "'"),
        )
        .map(({ id: copy }) => ({ id: copy })),
    });
  };
  // Graph keeps an accepted message in Sent Items, under the Message-ID the message names.
  const accept = (
    raw: string,
    attachments: readonly SyntheticGraphAttachment[] = [],
  ) => {
    nextId += 1;
    const id = `AAMkAGI2-${String(nextId).padStart(4, '0')}_s=`;
    const header = (name: string) =>
      new RegExp(`^${name}: (?<value>.*)\\r$`, 'mu').exec(raw)?.groups?.value;
    const messageId = header('Message-ID');
    const receivedAt = Date.UTC(2026, 8, 1) + nextId * 60_000;
    const copy: SyntheticGraphMessage = {
      id,
      conversationId: `conversation-${nextId}`,
      receivedDateTime: new Date(receivedAt)
        .toISOString()
        .replace('.000Z', 'Z'),
      receivedAt,
      subject: header('Subject') ?? '',
      bodyPreview: '',
      from: { name: '', address },
      recipients: {},
      isRead: true,
      folder: 'sentitems',
      categories: [],
      body: { contentType: 'text', content: '' },
      attachments,
      headers: [],
      ...(messageId === undefined ? {} : { internetMessageId: messageId }),
    };
    sends.push({ raw, id, attachments });
    if (filing === undefined) {
      messages.set(id, copy);
      invalidateListings();
    } else {
      filing.push(copy);
    }
  };

  const messageAt = (url: URL) => {
    const groups =
      /^\/v1\.0\/me\/messages\/(?<id>[^/]+)(?:\/(?<list>attachments|\$value)(?:\/(?<attachment>[^/]+))?)?$/u.exec(
        url.pathname,
      )?.groups;
    // As Graph, $select names a file attachment's own property only through its type.
    if (url.searchParams.get('$select')?.split(',').includes('contentId')) {
      return Promise.resolve({
        status: 400,
        body: JSON.stringify({ error: { code: 'RequestBroker--ParseUri' } }),
      });
    }
    return groups?.id === undefined
      ? notFound()
      : message(
          url,
          decodeURIComponent(groups.id),
          [groups.list, groups.attachment].filter((part) => part !== undefined),
        );
  };

  const read = (url: URL) => {
    const failure = failures.shift();
    if (failure !== undefined) {
      return fail(failure);
    }
    const folder =
      /^\/v1\.0\/me\/mailFolders\/(?<folder>[^/]+)\/messages$/u.exec(
        url.pathname,
      )?.groups?.folder;
    if (
      (folder !== undefined || url.pathname === '/v1.0/me/messages') &&
      url.searchParams.get('$filter')?.startsWith('internetMessageId') === true
    ) {
      return copies(url, folder && decodeURIComponent(folder));
    }
    return (
      folderMessages(url) ??
      folderRead(url) ??
      searchPage(url) ??
      conversationPage(url) ??
      placementRead(url) ??
      messageAt(url)
    );
  };

  // Applies one change as Graph does, answering with the message afterwards. A move to a folder
  // that does not exist is refused; a missing message is not found.
  const apply = (request: Readonly<{ message: string } & GraphChange>) => {
    const found = messages.get(request.message);
    if (found === undefined) {
      return notFound();
    }
    if ('read' in request || 'categories' in request) {
      if ('read' in request) {
        found.isRead = request.read;
      } else {
        found.categories = request.categories;
      }
      changes.push(found.id);
      return respond(placement(found));
    }
    const destination =
      request.folder in wellKnown && !missingFolders.has(request.folder)
        ? request.folder
        : [...folders.keys()].find((id) => id === request.folder);
    if (destination === undefined) {
      return Promise.resolve({
        status: 400,
        body: JSON.stringify({ error: { code: 'ErrorInvalidIdMalformed' } }),
      });
    }
    found.folder = destination;
    invalidateListings();
    changes.push(found.id);
    return Promise.resolve({
      status: 201,
      body: JSON.stringify(placement(found)),
    });
  };

  // Graph's sendMail, and its send of a draft, answer 202 Accepted with no body; a lost answer
  // follows acceptance.
  const send = async (
    raw: string,
    attachments?: readonly SyntheticGraphAttachment[],
    sent?: () => void,
  ) => {
    const failure = sendFailures.shift();
    if (failure !== undefined && !('lost' in failure)) {
      return fail(failure);
    }
    sent?.();
    accept(raw, attachments);
    await Promise.resolve();
    return failure === undefined
      ? { status: 202, body: '' }
      : rejection('delivery-unknown');
  };
  // A file as Graph attaches it, or undefined when its bytes no longer verify.
  const attachment = (
    file: DraftFile,
  ): SyntheticGraphAttachment | undefined => {
    const bytes = assets?.(file.asset.id, file.asset.digest);
    return bytes === undefined
      ? undefined
      : {
          name: file.name,
          contentType: file.type,
          bytes,
          ...(file.contentId === undefined
            ? {}
            : { isInline: true, contentId: file.contentId }),
        };
  };

  const native = {
    ...storage.native,
    gmailRequest: () => rejection('unavailable'),
    gmailModify: () => rejection('unavailable'),
    gmailCreateLabel: () => rejection('unavailable'),
    gmailSaveVacation: () => rejection('unavailable'),
    // Tests that save the automatic replies answer for Graph themselves.
    graphSaveAutomaticReplies: () => rejection('unavailable'),
    // Tests that change the category list answer for Graph themselves.
    graphChangeCategory: () => rejection('unavailable'),
    gmailSend: () => rejection('unavailable'),
    graphSend: (outgoing) => {
      if (!('draft' in outgoing)) {
        const raw = assembled(outgoing.segments, assets);
        return raw === undefined ? rejection('attachment-missing') : send(raw);
      }
      const kept = drafts.get(outgoing.draft);
      // A sent draft leaves Drafts for Sent Items.
      return kept === undefined
        ? notFound()
        : send(kept.raw, kept.attachments, () => {
            drafts.delete(outgoing.draft);
          });
    },
    // Deletes the drafts an earlier attempt left under this Message-ID, keeps the MIME as a draft
    // and attaches each file's verified bytes. A refusal deletes the new draft, as native code does.
    graphDiscard: async (messageId) => {
      const failure = discardFailures.shift();
      if (failure !== undefined) {
        return fail(failure);
      }
      for (const [id, each] of drafts) {
        if (each.messageId === messageId) {
          drafts.delete(id);
        }
      }
      return { status: 204, body: '' };
    },
    graphPrepare: async ({ segments, messageId, files }) => {
      const raw = assembled(segments, assets);
      if (raw === undefined) {
        return rejection('attachment-missing');
      }
      for (const [id, each] of drafts) {
        if (each.messageId === messageId) {
          drafts.delete(id);
        }
      }
      nextId += 1;
      const id = `AAMkAGI2-${String(nextId).padStart(4, '0')}_d=`;
      const kept: OutlookDraft = { raw, messageId, attachments: [] };
      drafts.set(id, kept);
      const failure = prepareFailures.shift();
      for (const file of files.slice(0, failure?.after)) {
        const attached = attachment(file);
        if (attached === undefined) {
          drafts.delete(id);
          return rejection('attachment-missing');
        }
        kept.attachments.push(attached);
      }
      await Promise.resolve();
      if (failure === undefined) {
        return { status: 201, body: JSON.stringify({ id }) };
      }
      if ('interrupted' in failure) {
        return rejection('unavailable');
      }
      drafts.delete(id);
      return fail(failure);
    },
    graphModify: async (request) => {
      modifies.push(request);
      const failure = modifyFailures.shift();
      if (failure === undefined) {
        return apply(request);
      }
      if ('lost' in failure) {
        await apply(request);
        return rejection('unavailable');
      }
      return fail(failure);
    },
    graphRequest: (url, owner) => {
      if (owner.signal?.aborted === true) {
        throw new Error('The Graph request was cancelled.');
      }
      const parsed = new URL(url);
      requests.push(parsed);
      return read(parsed);
    },
  } satisfies NativeGmailMailbox;

  return {
    native,
    requests,
    commits: storage.commits,
    savedFiles: storage.savedFiles,
    cachedBodies: storage.cachedBodies,
    deliver,
    modifies,
    searches,
    // Messages Graph accepted, in order.
    sends,
    // Graph's beta importMime: an unread, delivered message in `folder`, a well-known folder's
    // name or a folder's ID, made from its MIME, as a move from another connection imports it.
    importMime: (folder: string, raw: string) => {
      nextId += 1;
      const id = `AAMkAGI2-${String(nextId).padStart(4, '0')}_i=`;
      const messageId = /^Message-ID: (?<value>.*)\r$/mu.exec(raw)?.groups
        ?.value;
      const receivedAt = Date.UTC(2026, 8, 1) + nextId * 60_000;
      messages.set(id, {
        id,
        conversationId: `conversation-${nextId}`,
        receivedDateTime: new Date(receivedAt)
          .toISOString()
          .replace('.000Z', 'Z'),
        receivedAt,
        subject: /^Subject: (?<value>.*)\r$/mu.exec(raw)?.groups?.value ?? '',
        bodyPreview: '',
        from: { name: '', address },
        recipients: {},
        isRead: false,
        folder,
        categories: [],
        body: { contentType: 'text', content: '' },
        attachments: [],
        headers: [],
        ...(messageId === undefined ? {} : { internetMessageId: messageId }),
      });
      invalidateListings();
      imports.push({ folder, raw, id });
      return { status: 201, body: JSON.stringify({ id, isDraft: false }) };
    },
    imports,
    failSend: (...next: readonly SendFailure[]) => {
      sendFailures.push(...next);
    },
    // The Outlook drafts Graph keeps, by ID.
    drafts,
    failPrepare: (...next: readonly PrepareFailure[]) => {
      prepareFailures.push(...next);
    },
    failDiscard: (...next: readonly Failure[]) => {
      discardFailures.push(...next);
    },
    // Microsoft files Sent Items copies only once `fileSentCopies` is called, as when it is slow.
    holdSentCopies: () => {
      filing ??= [];
    },
    fileSentCopies: () => {
      for (const copy of filing ?? []) {
        messages.set(copy.id, copy);
      }
      if ((filing?.length ?? 0) > 0) {
        invalidateListings();
      }
      filing = undefined;
    },
    markRead: (id: string) => {
      change(id, (found) => {
        found.isRead = true;
      });
    },
    // The message leaves the Inbox, as when moved or deleted in Outlook.
    remove: (id: string) => {
      change(id, (found) => {
        found.folder = 'deleteditems';
      });
    },
    // The message returns to the Inbox, as when moved back in Outlook.
    restore: (id: string) => {
      change(id, (found) => {
        found.folder = 'inbox';
      });
    },
    // The message moves to a well-known folder's name or a folder's ID, as in Outlook.
    move: (id: string, folder: string) => {
      change(id, (found) => {
        found.folder = folder;
      });
    },
    // A draft is edited and sent in Outlook, and keeps its ID.
    sendDraft: (
      id: string,
      edited: Partial<
        Pick<SyntheticGraphMessage, 'bodyPreview' | 'body' | 'attachments'>
      >,
    ) => {
      change(id, (found) => {
        Object.assign(found, edited, { isDraft: false, folder: 'sentitems' });
      });
    },
    // The message's categories become `categories`, as when changed in Outlook.
    categorize: (id: string, categories: readonly string[]) => {
      change(id, (found) => {
        found.categories = categories;
      });
    },
    // A message's categories now.
    categoriesOf: (id: string) => messages.get(id)?.categories,
    // The message is deleted for good, as when emptied from Deleted Items in Outlook.
    purge: (id: string) => {
      if (messages.delete(id)) {
        invalidateListings();
        changes.push(id);
      }
    },
    // Where a message is now: a well-known folder's name or a folder's ID.
    folderOf: (id: string) => messages.get(id)?.folder,
    // A folder of the mailbox's own, inside `parent` when given: a well-known folder's name or a
    // folder's ID. Resolves its ID.
    createFolder: (name: string, parent?: string) => {
      nextFolder += 1;
      const id = `AQMkUserFolder-${nextFolder}_${name.length}=`;
      folders.set(id, parent === undefined ? { name } : { name, parent });
      return id;
    },
    deleteFolder: (id: string) => {
      folders.delete(id);
    },
    // A mailbox without this well-known folder, as one without Archive.
    withoutFolder: (name: string) => {
      missingFolders.add(name);
    },
    failModify: (...next: readonly ModifyFailure[]) => {
      modifyFailures.push(...next);
    },
    // Later delta rounds return a fresh link, even when nothing changed.
    rotateDelta: () => {
      rotating = true;
    },
    // Graph no longer accepts delta links issued so far.
    expireDelta: () => {
      expiredBefore = changes.length + 1;
    },
    fail: (...next: readonly Failure[]) => {
      failures.push(...next);
    },
  };
}
