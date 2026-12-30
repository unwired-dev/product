import * as Arr from 'effect/Array';
import * as DateTime from 'effect/DateTime';
import * as Effect from 'effect/Effect';
import * as Base64Url from 'effect/encoding/Base64Url';
import * as Option from 'effect/Option';
import * as Order from 'effect/Order';
import * as Schema from 'effect/Schema';
import * as Struct from 'effect/Struct';

import type { GmailAction, GmailLabel } from './gmail-actions.ts';
import type {
  GmailMessage,
  GraphFolderHistory,
  GraphHistory,
  GraphInventory,
  MailboxDocument,
  MailboxScope,
  PendingAction,
} from './mailbox-document.ts';
import type { NativeGraphMailbox, ReadProgress } from './mailbox-read.ts';
import type { GmailPart } from './message-body.ts';
import type {
  CategoryChange,
  FolderRoles,
  GraphAttachmentInfo,
  GraphAutomaticRepliesChange,
  GraphCategoryChange,
  GraphCategoryChanged,
} from './microsoft-graph.ts';
import type { OutgoingSend } from './outgoing-message.ts';
import type {
  ProviderPayload,
  ProviderReader,
  ReaderViews,
  ThreadRead,
  ViewEntry,
} from './provider-reader.ts';

import { recipientAddresses } from './drafts.ts';
import { foldDue, foldStep, recorded } from './gmail-history.ts';
import {
  graphSegmentNames,
  historyFolders,
  historyPage as historyPageSize,
  keptFolders,
  listedFolder,
  newFolder,
  reconciledFolder,
  restartedFolder,
  walkDue,
  withFolders,
  withLeftRows,
} from './graph-history.ts';
import {
  cacheLimit,
  merge,
  newestFirst,
  sameGraphHistory,
  sameGraphViews,
  sameMailbox,
} from './mailbox-document.ts';
import { GraphId } from './mailbox-message.ts';
import {
  decodedProgress,
  GmailInvalidPage,
  GmailNotFound,
  providerRead,
  providerWrite,
  rejectedGrant,
  SyncFailure,
  threadMismatch,
} from './mailbox-read.ts';
import { calendarPart, calendarType, partText } from './message-body.ts';
import {
  decodeGraphAttachments,
  decodeGraphAutomaticReplies,
  decodeGraphCategories,
  decodeGraphCategory,
  decodeGraphCopies,
  decodeGraphDelta,
  decodeGraphFile,
  decodeGraphFolder,
  decodeGraphFolders,
  decodeGraphFull,
  decodeGraphInbox,
  decodeGraphListed,
  decodeGraphPlacement,
  decodeGraphListedMessage,
  decodeGraphSearch,
  decodeGraphTotal,
  decodeSavedAutomaticReplies,
  deltaIds,
  fileAttachments,
  fileData,
  graphAttachment,
  graphAttachments,
  categoryChange,
  categoryLabels,
  changedCategories,
  graphChange,
  graphChildFolders,
  graphFolders,
  graphDelta,
  graphFolderMessage,
  graphHistoryMessages,
  graphFolderTotal,
  graphMessages,
  graphLabels,
  graphCalendar,
  graphMessage,
  graphMime,
  graphPayload,
  graphPlacement,
  graphSearch,
  graphSentCopies,
  graphListedMessage,
  graphThread,
  graphUnavailableActions,
  graphAutomaticReplies,
  graphMasterCategories,
  graphWellKnownFolder,
  GraphFoldersLink,
  GraphInboxLink,
  isGraphSearchLink,
  listedMessage,
  wellKnownFolders,
} from './microsoft-graph.ts';
import { parseMime } from './mime.ts';

const decodeMime = Schema.decodeUnknownEffect(Schema.String);

type Listed = Parameters<typeof listedMessage>[0];

// A listed message with whom Sent mail was addressed to, which for a draft kept there is nobody, and
// when it was sent. A page of a listing begun before Graph was asked for either names none, so they
// stay unknown.
const addressedMessage = (message: Listed, labels: readonly string[]) => {
  const { toRecipients, ccRecipients, bccRecipients, isDraft } = message;
  const row = listedMessage(message, labels);
  const sentAt = DateTime.make(message.sentDateTime ?? '');
  const known =
    labels.includes('SENT') &&
    toRecipients !== undefined &&
    ccRecipients !== undefined &&
    bccRecipients !== undefined;
  return {
    ...row,
    ...(known
      ? {
          recipients: recipientAddresses(
            isDraft === true
              ? []
              : [...toRecipients, ...ccRecipients, ...bccRecipients].map(
                  ({ emailAddress }) => emailAddress.address ?? '',
                ),
          ),
          // Kept for every row asked whether it is a draft, so that no older row of it is preferred.
          ...(isDraft === undefined
            ? {}
            : {
                sentAt: Option.match(sentAt, {
                  onNone: () => row.receivedAt,
                  onSome: DateTime.formatIso,
                }),
              }),
        }
      : {}),
  };
};

// A search result or Thread message, labeled with where it is now.
const placedMessage = (
  message: Listed & Readonly<{ parentFolderId?: string }>,
  roles: Parameters<typeof graphLabels>[2],
) =>
  addressedMessage(message, [
    ...graphLabels(message.parentFolderId, message.isRead, roles),
    ...categoryLabels(message.categories),
  ]);

// The most messages of one Thread read at once.
const threadLimit = 100;
const isGraphId = Schema.is(GraphId);

const folderMessage = (message: Listed, view: string) =>
  addressedMessage(message, [
    view,
    ...(message.isRead === false ? ['UNREAD'] : []),
    ...categoryLabels(message.categories),
  ]);

// Every delta page links to the next page or, at the round's end, to the changes after it.
const pageLink = ({
  '@odata.nextLink': next,
  '@odata.deltaLink': end,
}: Readonly<{ '@odata.nextLink'?: string; '@odata.deltaLink'?: string }>) => {
  const link = next ?? end;
  return link === undefined
    ? Effect.fail(
        new SyncFailure({
          kind: 'retry',
          cause: 'delta',
          diagnostic: 'delta page without link',
        }),
      )
    : Effect.succeed(link);
};

type DeltaItems = Parameters<typeof deltaIds>[0];
type PendingChange = Pick<PendingAction, 'action' | 'message'>;

// The most folders Move to lists for one mailbox.
const folderLimit = 250;
// The most folders a mailbox's folder inventory walk finds, and the most folder list pages it reads.
const inventoryLimit = 10_000;
const inventoryPages = 20_000;

// The inventory after a walk's page: the walk goes on while it has lists to read, or ends with what
// it found. It is `partial` when cut short by a folder or a page listed again, a folder past
// `inventoryLimit` or lists left after `inventoryPages` pages.
const walkedPage = (
  walk: GraphInventory['walk'],
  {
    pending,
    fresh,
    links,
    roles,
    repeated,
  }: Readonly<{
    pending: readonly string[];
    fresh: readonly string[];
    links: readonly string[];
    roles: FolderRoles;
    repeated: boolean;
  }>,
): GraphInventory => {
  const seen = [
    ...new Set([
      ...(walk?.seen ?? []),
      ...fresh.filter((id) => !roles.has(id)),
    ]),
  ];
  const pages = (walk?.pages ?? 0) + 1;
  if (
    repeated ||
    seen.length > inventoryLimit ||
    (pending.length > 0 && pages >= inventoryPages)
  ) {
    return { found: seen.slice(0, inventoryLimit), partial: true };
  }
  return pending.length === 0
    ? { found: seen }
    : {
        walk: {
          pending,
          seen,
          wellKnown: [
            ...(walk?.wellKnown ?? []),
            ...fresh.filter((id) => roles.has(id)),
          ],
          links,
          pages,
        },
      };
};

// A query part decoded, or as sent when it does not decode.
const queryPart = (part: string) => {
  try {
    return decodeURIComponent(part);
  } catch {
    return part;
  }
};

// A folder list page whichever form its URL takes: the folder whose folders it lists, none for the
// top level, and the page as that folder and its query, each parameter split at its first `=`,
// decoded and sorted. The bundled URL parsers cut values at a second `=`, so they are not used.
const listPage = (link: string) => {
  const at = link.indexOf('?');
  const path = at === -1 ? link : link.slice(0, at);
  const { plain, quoted } =
    /mail[Ff]olders(?:\/(?<plain>[\w=-]+)|\('(?<quoted>[\w=-]+)'\))?/u.exec(
      path,
    )?.groups ?? {};
  const list = plain ?? quoted ?? '';
  const query = (at === -1 ? '' : link.slice(at + 1))
    .split('&')
    .filter((part) => part !== '')
    .map((part) => {
      const equals = part.indexOf('=');
      return JSON.stringify(
        equals === -1
          ? [queryPart(part)]
          : [
              queryPart(part.slice(0, equals)),
              queryPart(part.slice(equals + 1)),
            ],
      );
    });
  return { list, page: `${list}?${Arr.sort(query, Order.String).join('&')}` };
};

// Whether a continuation leaves its folder list or names a page of it the walk read or will read:
// its own page, the list's first page, or a continuation the walk followed.
const revisits = (walk: GraphInventory['walk'], url: string, next: string) => {
  const at = listPage(url);
  const to = listPage(next);
  const first = listPage(
    at.list === '' ? graphFolders : graphChildFolders(at.list),
  );
  return (
    to.list !== at.list ||
    [at.page, first.page].includes(to.page) ||
    (walk?.links ?? []).some((link) => listPage(link).page === to.page)
  );
};

// The folders not yet in `found`, each once; they join `found`.
const newFolders = <Folder extends Readonly<{ id: string }>>(
  folders: readonly Folder[],
  found: Set<string>,
) =>
  folders.filter(({ id }) => {
    const isNew = !found.has(id);
    found.add(id);
    return isNew;
  });

// The new Inbox mail one delta page brought: unread and not already cached, so an update to a
// listed message is not. A full cache has dropped its oldest messages, so an uncached one no newer
// than the oldest kept may have been listed or reported before, as when Graph changes a dropped
// message or names an arrival again after newer mail.
const deltaArrivals = (
  document: MailboxDocument,
  changed: ReadonlyArray<readonly [string, GmailMessage | undefined]>,
) => {
  const known = new Set(document.messages.map(({ id }) => id));
  const evictedUntil = cacheEdge(document) ?? '';
  return changed.flatMap(([id, message]) =>
    message?.unread === true &&
    !known.has(id) &&
    message.receivedAt > evictedUntil
      ? [message]
      : [],
  );
};

// Keep the previous eviction edge until refill, advancing it if settlements fill the cache and
// evict newer mail. No edge is needed while the cache holds the whole Inbox.
function cacheEdge({ checkpoint, messages }: MailboxDocument) {
  const refillUntil =
    checkpoint.kind === 'graph-current' ? checkpoint.refillUntil : undefined;
  return messages.length === cacheLimit
    ? Order.max(Order.String)(
        refillUntil ?? '',
        messages.at(-1)?.receivedAt ?? '',
      )
    : refillUntil;
}

type GraphCheckpoint = Extract<
  MailboxDocument['checkpoint'],
  { kind: 'graph-listing' | 'graph-current' }
>;
// `document` with the messages a round read of `view` recorded in that folder's history, as Graph
// says they are now, drafts included, so search shows the folder as it is before the history's own
// round reads the change.
const withRead = <D extends MailboxDocument>(
  document: D,
  view: string,
  read: ReadonlyArray<readonly [string, GmailMessage | undefined]>,
): D => {
  const history = document.graphHistory;
  return history === undefined || read.length === 0
    ? document
    : {
        ...document,
        graphHistory: {
          ...history,
          folders: history.folders.map((entry) =>
            entry.folder === view
              ? { ...entry, history: recorded(entry.history, read) }
              : entry,
          ),
        },
      };
};

type GraphDocument = MailboxDocument &
  Readonly<{ checkpoint: GraphCheckpoint }>;
const isGraphCheckpoint = (
  checkpoint: MailboxDocument['checkpoint'],
): checkpoint is GraphCheckpoint =>
  checkpoint.kind === 'graph-listing' || checkpoint.kind === 'graph-current';

// A continuation of a history listing, as Graph returns it.
const listingLink = (link: string) =>
  Schema.is(GraphInboxLink)(link)
    ? Effect.succeed(link)
    : Effect.fail(
        new SyncFailure({
          kind: 'retry',
          cause: 'listing',
          diagnostic: 'listing page without link',
        }),
      );

// Graph's synchronization and body reads share the store's cache and presentation boundaries.
export function createGraphReader(
  native: NativeGraphMailbox,
  views: ReaderViews,
) {
  // Checkpoints that saved the link of an empty delta round; their folder is current. Documents and
  // views derived from one keep it.
  const quiet = new WeakSet<GraphCheckpoint>();
  // The new Inbox mail each document's delta page brought, which its commit reports.
  const arrivals = new WeakMap<MailboxDocument, readonly GmailMessage[]>();
  // One Graph read; a delta link Graph no longer accepts is GmailInvalidPage. `progress` hears
  // how many bytes of Graph's answer arrived.
  const graphRead =
    (scope: MailboxScope, progress?: ReadProgress) =>
    <A>(
      url: string,
      decode: (body: unknown) => Effect.Effect<A, Schema.SchemaError>,
    ) =>
      providerRead(
        (signal) =>
          native.graphRequest(url, {
            ...scope,
            signal,
            ...(progress === undefined ? {} : { progress }),
          }),
        (status) =>
          status === 410 || (status === 400 && url.includes('/delta?')),
        decode,
      );

  // A Graph read of a resource that is not a delta round. Its 410 is no expired link: it fails like
  // Graph's other refusals, for a later synchronization to try again.
  const graphGet =
    (scope: MailboxScope, progress?: ReadProgress) =>
    <A>(
      url: string,
      decode: (body: unknown) => Effect.Effect<A, Schema.SchemaError>,
    ) =>
      graphRead(scope, progress)(url, decode).pipe(
        Effect.catchTag('GmailInvalidPage', () =>
          Effect.fail(
            new SyncFailure({
              kind: 'retry',
              cause: 410,
              diagnostic: 'status 410',
            }),
          ),
        ),
      );

  // A folder's newest messages replace the cached ones; the delta round keeps them current.
  // Pending changes and labels carry over from the document it replaces.
  const listGraph = Effect.fnUntraced(function* (
    scope: MailboxScope,
    previous: MailboxDocument | undefined,
    {
      checkpoint,
      until,
      view,
      top = cacheLimit,
    }: Readonly<{
      checkpoint: GraphCheckpoint;
      until?: string;
      view: string;
      top?: number;
    }>,
  ) {
    let url = graphMessages(view, top, until);
    const messages = new Map<string, GmailMessage>();
    // A page may be shorter than $top. Bound even empty or repeated continuation pages.
    for (let pages = 0; pages < cacheLimit; pages += 1) {
      const page = yield* graphGet(scope)(url, decodeGraphInbox);
      for (const message of page.value) {
        messages.set(message.id, folderMessage(message, view));
      }
      const next = page['@odata.nextLink'];
      if (next === undefined || messages.size >= top) {
        const all = Arr.sort([...messages.values()], newestFirst);
        const listed = all.slice(0, cacheLimit);
        // Graph listed these: one the folder's history last saw leave has returned, and one below the
        // newest the cache keeps is recorded too, since only the history can show it.
        const removed = new Map(
          previous?.graphHistory?.folders
            .find(({ folder }) => folder === view)
            ?.history.changes.map(({ id, message }) => [
              id,
              message === undefined,
            ]),
        );
        return withRead(
          { ...previous, version: 1, messages: listed, checkpoint },
          view,
          all.flatMap((message, index) =>
            index >= cacheLimit || removed.get(message.id) === true
              ? [[message.id, message] as const]
              : [],
          ),
        );
      }
      url = next;
    }
    return yield* new SyncFailure({
      kind: 'retry',
      cause: 'listing',
      diagnostic: 'listing page limit',
    });
  });

  // The mailbox's well-known folders by ID, read once per open mailbox; a mailbox without one, such
  // as Archive, simply lacks it.
  let known: Readonly<{ scope: MailboxScope; roles: FolderRoles }> | undefined =
    undefined;
  const folderRoles = Effect.fnUntraced(function* (scope: MailboxScope) {
    if (known !== undefined && sameMailbox(known.scope, scope)) {
      return known.roles;
    }
    const found = yield* Effect.forEach(
      wellKnownFolders,
      (name) =>
        graphGet(scope)(graphWellKnownFolder(name), decodeGraphFolder).pipe(
          Effect.map(({ id }) => [[id, name] as const]),
          Effect.catchTag('GmailNotFound', () => Effect.succeed([])),
        ),
      { concurrency: 4 },
    );
    const roles: FolderRoles = new Map(found.flat());
    known = { scope, roles };
    return roles;
  });

  // Each message a delta page names as it now is in `view`, or undefined once it left the folder.
  const readChanged = Effect.fnUntraced(function* (
    scope: MailboxScope,
    view: string,
    items: DeltaItems,
  ) {
    const roles = yield* folderRoles(scope);
    return yield* Effect.forEach(
      deltaIds(items),
      (id) =>
        graphGet(scope)(graphFolderMessage(view, id), decodeGraphListed).pipe(
          Effect.map(
            (message) =>
              [
                id,
                graphLabels(message.parentFolderId, undefined, roles)[0] ===
                view
                  ? folderMessage(message, view)
                  : undefined,
              ] as const,
          ),
          Effect.catchTag('GmailNotFound', () =>
            Effect.succeed([id, undefined] as const),
          ),
        ),
      { concurrency: 4 },
    );
  });

  // Applies one page of later changes. Graph cannot name the unchanged older message that now
  // fits after a full cache loses one, so the Inbox is listed again then for messages no newer than
  // the oldest previously kept; newer listed mail is left to the delta page that classifies it.
  const applyDelta = Effect.fnUntraced(function* (
    scope: MailboxScope,
    document: MailboxDocument,
    {
      items,
      link,
      view,
    }: Readonly<{ items: DeltaItems; link: string; view: string }>,
  ) {
    const changed = yield* readChanged(scope, view, items);
    const merged = merge(document.messages, changed);
    // Only a full listing proves the cache kept every message's list.
    const lists =
      document.checkpoint.kind === 'graph-current' &&
      document.checkpoint.lists === true;
    const current: GraphCheckpoint = {
      kind: 'graph-current',
      link,
      ...(lists ? { lists } : {}),
    };
    let messages = merged.slice(0, cacheLimit);
    const edge = cacheEdge(document);
    // The refill reads Graph after the round's changes, so what it finds is recorded after them.
    const read = withRead(document, view, changed);
    let { graphHistory } = read;
    // Mail moved in from before the edge can fill the cache past rows Graph never named.
    if (
      edge !== undefined &&
      merged.filter(({ receivedAt }) => receivedAt >= edge).length < cacheLimit
    ) {
      const kept = new Set(merged.map(({ id }) => id));
      // Filter at the provider so pending newer arrivals cannot crowd older refill rows out, and
      // list only the free rows past the kept ones it returns again.
      const listed = yield* listGraph(scope, read, {
        checkpoint: current,
        until: edge,
        view,
        top:
          cacheLimit -
          merged.filter(({ receivedAt }) => receivedAt > edge).length,
      });
      const refilled = Arr.sort(
        [
          ...merged,
          ...listed.messages.filter(
            ({ id, receivedAt }) => !kept.has(id) && receivedAt <= edge,
          ),
        ],
        newestFirst,
      );
      messages = refilled.slice(0, cacheLimit);
      // What the refill listed that the cache has no room for, only the history can show.
      ({ graphHistory } = withRead(
        listed,
        view,
        refilled
          .slice(cacheLimit)
          .filter(({ id }) => !kept.has(id))
          .map((message) => [message.id, message] as const),
      ));
    }
    const next = {
      ...read,
      ...(graphHistory === undefined ? {} : { graphHistory }),
      messages,
      checkpoint: current,
    } satisfies MailboxDocument;
    if (view === 'INBOX') {
      arrivals.set(next, deltaArrivals(document, changed));
    }
    return next;
  });

  // An unchanged Inbox still saves the round's link, as Graph asks, so a quiet mailbox never waits
  // on an expiring one; saving it ends this synchronization.
  const quietRound = (document: MailboxDocument, link: string) => {
    if ('link' in document.checkpoint && document.checkpoint.link === link) {
      quiet.add(document.checkpoint);
      return Option.none();
    }
    const checkpoint: GraphCheckpoint =
      document.checkpoint.kind === 'graph-current'
        ? { ...document.checkpoint, link }
        : { kind: 'graph-current', link };
    quiet.add(checkpoint);
    return Option.some({ ...document, checkpoint });
  };

  // A Microsoft Inbox lists its newest messages, runs one delta round to the link for later
  // changes and lists again, so nothing changed during the round is missed. Each later round
  // applies its pages; an expired link starts over with the cached messages still shown.
  const advanceRound = Effect.fnUntraced(function* (
    scope: MailboxScope,
    document: MailboxDocument | undefined,
    {
      view,
      graphHistory,
    }: Readonly<{
      view: string;
      // The folder histories a view's first listing records what it finds in.
      graphHistory?: GraphHistory;
    }>,
  ): Effect.fn.Return<
    Option.Option<GraphDocument>,
    SyncFailure | GmailNotFound | GmailInvalidPage
  > {
    const listing = { kind: 'graph-listing' } as const;
    if (document === undefined || !isGraphCheckpoint(document.checkpoint)) {
      return Option.some(
        yield* listGraph(
          scope,
          document ??
            (graphHistory === undefined
              ? undefined
              : {
                  version: 1,
                  messages: [],
                  checkpoint: listing,
                  graphHistory,
                }),
          { checkpoint: listing, view },
        ),
      );
    }
    const { checkpoint } = document;
    const page = yield* graphRead(scope)(
      checkpoint.link ?? graphDelta(view),
      decodeGraphDelta,
    ).pipe(
      Effect.asSome,
      Effect.catchTag('GmailInvalidPage', () => Effect.succeedNone),
    );
    if (Option.isNone(page)) {
      return Option.some(
        yield* listGraph(scope, document, { checkpoint: listing, view }),
      );
    }
    const next = page.value['@odata.nextLink'];
    const link = yield* pageLink(page.value);
    if (checkpoint.kind === 'graph-listing') {
      return Option.some(
        next === undefined
          ? yield* listGraph(scope, document, {
              checkpoint: {
                kind: 'graph-current',
                link,
                // Only the Inbox listing keeps each message's list.
                ...(view === 'INBOX' ? { lists: true } : {}),
              },
              view,
            })
          : { ...document, checkpoint: { kind: 'graph-listing', link } },
      );
    }
    return page.value.value.length > 0 || next !== undefined
      ? Option.some(
          yield* applyDelta(scope, document, {
            items: page.value.value,
            link,
            view,
          }),
        )
      : quietRound(document, link);
  });

  // A Graph attachment's bytes. Graph declares approximate attachment sizes, so the decoded bytes
  // report their own.
  // oxlint-disable-next-line eslint/max-params -- The progress handler rides on the provider read.
  const partData = Effect.fnUntraced(function* (
    scope: MailboxScope,
    id: string,
    attachmentId: string,
    progress: ReadProgress | undefined,
  ) {
    const file = yield* graphGet(scope, decodedProgress(progress))(
      graphAttachment(id, attachmentId),
      decodeGraphFile,
    );
    const bytes = fileData(file.contentBytes);
    if (bytes === undefined) {
      return yield* new SyncFailure({
        kind: 'retry',
        cause: 'body size',
        diagnostic: 'invalid attachment encoding',
      });
    }
    return bytes;
  });

  // A meeting message's calendar, read from its MIME as UTF-8 text. A MIME with no calendar that
  // fits or decodes is not found, which leaves the message readable without one.
  const calendarData = Effect.fnUntraced(function* (
    scope: MailboxScope,
    id: string,
  ) {
    const mime = yield* graphGet(scope)(graphMime(id), decodeMime);
    // Only calendar parts are decoded, not the attachments beside them.
    const tree = parseMime(new TextEncoder().encode(mime), calendarType);
    const part = tree === undefined ? undefined : calendarPart(tree);
    const text =
      part === undefined
        ? undefined
        : yield* partText(part, part.body?.data ?? '').pipe(
            Effect.orElseSucceed(() => undefined),
          );
    // An undecodable transfer encoding reads as empty.
    if (text === undefined || text === '') {
      return yield* new GmailNotFound();
    }
    const bytes = new TextEncoder().encode(text);
    return { data: Base64Url.encode(bytes), size: bytes.length };
  });

  const graphAttachmentMetadata = Effect.fnUntraced(function* (
    scope: MailboxScope,
    id: string,
  ) {
    const attachments: GraphAttachmentInfo[] = [];
    let url: string | undefined = graphAttachments(id);
    // Bound even empty pages, and keep the tree within the existing MIME-part budget.
    for (let pages = 0; url !== undefined; pages += 1) {
      if (pages >= 200) {
        return {
          attachments: [],
          attachmentsPending: true,
          authentication: false,
        };
      }
      const reply: Readonly<{
        page:
          | Effect.Success<ReturnType<typeof decodeGraphAttachments>>
          | undefined;
        authentication: boolean;
      }> = yield* graphGet(scope)(url, decodeGraphAttachments).pipe(
        Effect.map((page) => ({ page, authentication: false })),
        Effect.catchIf(
          (failure) =>
            failure instanceof GmailNotFound ||
            failure.kind === 'retry' ||
            failure.kind === 'authentication',
          (failure) =>
            Effect.succeed({
              page: undefined,
              authentication: rejectedGrant(failure),
            }),
        ),
      );
      const { page, authentication } = reply;
      if (page === undefined || attachments.length + page.value.length > 500) {
        return { attachments: [], attachmentsPending: true, authentication };
      }
      attachments.push(...fileAttachments(page.value));
      url = page['@odata.nextLink'];
    }
    return { attachments, attachmentsPending: false, authentication: false };
  });

  // Attachment metadata supplies Content-IDs; only the shared visible-image admission reads bytes.
  const fullMessage = Effect.fnUntraced(function* (
    scope: MailboxScope,
    id: string,
  ) {
    const message = yield* graphGet(scope)(graphMessage(id), decodeGraphFull);
    if (message.id !== id) {
      return yield* new SyncFailure({
        kind: 'retry',
        cause: 'message',
        diagnostic: 'another message',
      });
    }
    // Graph reports no attachments for a message whose only ones are inline.
    const { attachments, attachmentsPending, authentication } =
      message.hasAttachments === true ||
      (message.body.contentType === 'html' &&
        /cid:/iu.test(message.body.content))
        ? yield* graphAttachmentMetadata(scope, id)
        : { attachments: [], attachmentsPending: false, authentication: false };
    return {
      ...graphPayload(message, attachmentsPending ? undefined : attachments),
      attachmentsPending,
      withoutFiles: message.hasAttachments === false,
      ...(message.isDraft === undefined ? {} : { draft: message.isDraft }),
      authentication,
    };
  });

  // A document that saved a quiet round's link is current until the next synchronization.
  const advanceInbox = (
    scope: MailboxScope,
    document: MailboxDocument | undefined,
    step: number,
  ) => {
    if (
      document !== undefined &&
      isGraphCheckpoint(document.checkpoint) &&
      quiet.has(document.checkpoint)
    ) {
      return Effect.succeedNone;
    }
    // Caches saved before organizing keep no labels; listing again adds them, and the round
    // continues from its saved link.
    if (
      document !== undefined &&
      isGraphCheckpoint(document.checkpoint) &&
      document.messages.some(({ labels }) => labels === undefined)
    ) {
      return listGraph(scope, document, {
        checkpoint: document.checkpoint,
        view: 'INBOX',
      }).pipe(Effect.asSome);
    }
    if (step >= 200) {
      return Effect.fail(
        new SyncFailure({
          kind: 'retry',
          cause: 'delta',
          diagnostic: 'delta page limit',
        }),
      );
    }
    return advanceRound(scope, document, { view: 'INBOX' });
  };

  // The next step of a folder view's own round, as for the Inbox, with the folder histories it
  // recorded removals in, or none once a quiet round saved its link. A folder never listed is
  // listed first.
  const advanceView = Effect.fnUntraced(function* (
    scope: MailboxScope,
    entry: Readonly<{
      label: string;
      messages: readonly GmailMessage[];
      checkpoint?: GraphCheckpoint;
    }>,
    graphHistory: GraphHistory | undefined,
  ) {
    if (entry.checkpoint !== undefined && quiet.has(entry.checkpoint)) {
      return Option.none();
    }
    const next = yield* advanceRound(
      scope,
      entry.checkpoint === undefined
        ? undefined
        : {
            version: 1,
            messages: entry.messages,
            checkpoint: entry.checkpoint,
            ...(graphHistory === undefined ? {} : { graphHistory }),
          },
      {
        view: entry.label,
        ...(graphHistory === undefined ? {} : { graphHistory }),
      },
    );
    return next.pipe(
      Option.map(({ messages, checkpoint, graphHistory: history }) => ({
        view: { label: entry.label, messages, checkpoint },
        graphHistory: history,
      })),
    );
  });

  type Placement = Effect.Success<ReturnType<typeof decodeGraphPlacement>>;
  // Graph's reply about the message asked for; one about another message is retried.
  const sameMessage = (id: string, message: Placement) =>
    message.id === id
      ? Effect.succeed(message)
      : Effect.fail(
          new SyncFailure({
            kind: 'retry',
            cause: 'message mismatch',
            diagnostic: 'another message',
          }),
        );
  const placed = Effect.fnUntraced(function* (
    scope: MailboxScope,
    id: string,
    reply: Placement,
  ) {
    const message = yield* sameMessage(id, reply);
    const roles = yield* folderRoles(scope);
    return [
      ...graphLabels(message.parentFolderId, message.isRead, roles),
      ...categoryLabels(message.categories),
    ];
  });

  // Move to's folders: every folder apart from the well-known ones, nested ones included, each
  // named by its path so equal names stay apart. Listing stops at `folderLimit` folders or a
  // folder's first page; `limited` says whether any were left out.
  const labels = Effect.fnUntraced(function* (scope: MailboxScope) {
    const roles = yield* folderRoles(scope);
    const listed: GmailLabel[] = [];
    let limited = false;
    // Breadth first, so a limit leaves out the deepest folders. Keep the provider's names
    // and identify Inbox ancestry by role, so hosts can localize only that parent.
    const queue: Array<{
      url: string;
      path: readonly string[];
      inbox: boolean;
    }> = [{ url: graphFolders, path: [], inbox: false }];
    // A folder listed again, such as one Graph lists as its own folder, adds nothing and leaves
    // the list limited, so the list names no folder for removal from the history.
    const found = new Set<string>();
    for (let next = queue.shift(); next !== undefined; next = queue.shift()) {
      if (listed.length >= folderLimit) {
        limited = true;
        break;
      }
      const page = yield* graphGet(scope)(next.url, decodeGraphFolders);
      const fresh = newFolders(page.value, found);
      limited ||=
        page['@odata.nextLink'] !== undefined ||
        fresh.length < page.value.length;
      for (const { id, displayName, childFolderCount = 0 } of fresh) {
        const path = [...next.path, displayName];
        if (!roles.has(id)) {
          listed.push({
            id,
            name: path.join(' / '),
            path,
            inboxPath: next.inbox,
          });
        }
        if (childFolderCount > 0) {
          queue.push({
            url: graphChildFolders(id),
            path,
            inbox: next.inbox || roles.get(id) === 'inbox',
          });
        }
      }
    }
    return {
      labels: Arr.sort(
        listed.slice(0, folderLimit),
        Order.mapInput(Order.String, (label: GmailLabel) => label.name),
      ),
      limited: limited || listed.length > folderLimit,
    };
  });

  // A message's labels as Graph has it now, or none once Graph no longer has it.
  const readLabels = Effect.fnUntraced(function* (
    scope: MailboxScope,
    message: Readonly<{ id: string }>,
  ) {
    const found = yield* graphGet(scope)(
      graphPlacement(message.id),
      decodeGraphPlacement,
    ).pipe(Effect.catchTag('GmailNotFound', () => Effect.void));
    return found === undefined
      ? Option.none<readonly string[]>()
      : Option.some(yield* placed(scope, message.id, found));
  });

  // The change a category action writes: the message's categories as Graph has them now with only
  // the requested ones assigned or removed, so a category changed elsewhere stays as it was left.
  // None, a refusal, once Graph no longer has the message or the list cannot be written back.
  const categoryWrite = Effect.fnUntraced(function* (
    scope: MailboxScope,
    id: string,
    requested: CategoryChange,
  ) {
    const found = yield* graphGet(scope)(
      graphPlacement(id),
      decodeGraphPlacement,
    ).pipe(Effect.catchTag('GmailNotFound', () => Effect.void));
    if (found === undefined) {
      return undefined;
    }
    const categories = changedCategories(
      (yield* sameMessage(id, found)).categories,
      requested,
    );
    return categories === undefined ? undefined : { categories };
  });

  // Graph's labels after one change, or none when Graph refuses it for good: the message or folder
  // no longer exists, or the action has no Graph change. A change sets a state rather than
  // toggling one, so a request whose reply was lost is safely sent again.
  const modify = Effect.fnUntraced(function* (
    scope: MailboxScope,
    { action, message }: PendingChange,
  ) {
    const categories = categoryChange(action);
    const change =
      categories === undefined
        ? graphChange(action)
        : yield* categoryWrite(scope, message.id, categories);
    const changed =
      change === undefined
        ? Option.none()
        : yield* providerWrite(
            () => native.graphModify({ message: message.id, ...change }, scope),
            (status) => status === 200 || status === 201,
            decodeGraphPlacement,
          );
    return Option.isNone(changed)
      ? Option.none<readonly string[]>()
      : Option.some(yield* placed(scope, message.id, changed.value));
  });

  // One page of Graph's search of every folder. Each result is labeled with where it is now.
  const search = Effect.fnUntraced(function* (
    scope: MailboxScope,
    { query, pageToken }: Readonly<{ query: string; pageToken?: string }>,
    limit: number,
  ) {
    // A page token this Inbox never issued is refused before it reaches native code.
    if (pageToken !== undefined && !isGraphSearchLink(pageToken)) {
      return yield* new GmailNotFound();
    }
    const page = yield* graphGet(scope)(
      pageToken ?? graphSearch(query, limit),
      decodeGraphSearch,
    );
    const roles = yield* folderRoles(scope);
    return {
      messages: page.value.map((message) => placedMessage(message, roles)),
      next: page['@odata.nextLink'],
    };
  });

  // A Thread named by the ID of its one message, which Graph named no conversation for: that
  // message; none when Graph has no such message, refuses the ID, or names a conversation for it.
  const loneMessage = Effect.fnUntraced(function* (
    scope: MailboxScope,
    id: string,
  ) {
    const listed = yield* graphGet(scope)(
      graphListedMessage(id),
      decodeGraphListedMessage,
    ).pipe(
      Effect.asSome,
      Effect.catchTag('SyncFailure', (failure) =>
        failure.cause === 400 ? Effect.succeedNone : Effect.fail(failure),
      ),
    );
    if (Option.isNone(listed)) {
      return Option.none<ThreadRead>();
    }
    const message = placedMessage(listed.value, yield* folderRoles(scope));
    return message.id === id && message.threadId === id
      ? Option.some<ThreadRead>({ messages: [message], complete: true })
      : Option.none<ThreadRead>();
  });

  // A Thread's messages in every folder, labeled as search results are; none when Graph names no
  // conversation for the message or finds none. Graph can return fewer than $top messages per
  // page. Bound the walk even when it returns empty pages or repeats a continuation.
  const thread = Effect.fnUntraced(function* (
    scope: MailboxScope,
    { id, threadId }: Readonly<{ id?: string; threadId: string }>,
  ) {
    // A message Graph named no conversation for is its own Thread.
    if (threadId === id || !isGraphId(threadId)) {
      return Option.none<ThreadRead>();
    }
    let url = graphThread(threadId, threadLimit);
    const seen = new Set<string>();
    const rows = new Map<string, Parameters<typeof placedMessage>[0]>();
    let complete = false;
    while (seen.size < threadLimit && !seen.has(url)) {
      seen.add(url);
      const page = yield* graphRead(scope)(url, decodeGraphSearch).pipe(
        // A missing continuation cannot confirm that the pinned Thread is gone.
        Effect.catchTag('GmailNotFound', (error) =>
          Effect.fail(seen.size > 1 ? new GmailInvalidPage() : error),
        ),
        Effect.filterOrFail(
          ({ value }) => value.every((row) => row.conversationId === threadId),
          threadMismatch,
        ),
      );
      // Overlapping pages can repeat a message. Count its ID once and keep its last placement.
      for (const row of page.value) {
        rows.set(row.id, row);
      }
      const next = page['@odata.nextLink'];
      if (next === undefined || rows.size >= threadLimit) {
        complete = next === undefined && rows.size <= threadLimit;
        break;
      }
      url = next;
    }
    if (rows.size === 0 && complete) {
      return id === undefined
        ? yield* loneMessage(scope, threadId)
        : Option.none<ThreadRead>();
    }
    const roles = yield* folderRoles(scope);
    return Option.some<ThreadRead>({
      messages: [...rows.values()]
        .slice(0, threadLimit)
        .map((message) => placedMessage(message, roles)),
      complete,
    });
  });

  // The next step of a Microsoft folder's own round. A folder Graph cannot read now, such as a
  // removed one, keeps its saved messages until the next synchronization.
  const readFolder = (
    scope: MailboxScope,
    entry: ViewEntry,
    graphHistory: GraphHistory | undefined,
  ) => {
    const failed = Effect.sync(() => {
      views.failed.add(entry.label);
    }).pipe(Effect.as(Option.none()));
    return advanceView(scope, entry, graphHistory).pipe(
      Effect.catchTags({
        GmailNotFound: () => failed,
        SyncFailure: (failure) =>
          failure.kind === 'retry' ? failed : Effect.fail(failure),
      }),
    );
  };

  // After a current Microsoft Inbox, a requested folder becomes the most recently opened and each
  // folder takes the next step of its own round.
  const advanceFolders = Effect.fnUntraced(function* (
    scope: MailboxScope,
    document: MailboxDocument | undefined,
    step: number,
  ) {
    if (document === undefined) {
      return Option.none<MailboxDocument>();
    }
    const opened = views.opened(document);
    if (opened !== undefined) {
      return Option.some(opened);
    }
    const readable = (document.views ?? []).filter(
      ({ label }) => !views.failed.has(label),
    );
    for (const entry of readable) {
      const next = yield* readFolder(scope, entry, document.graphHistory);
      // Folder work left after the round's page budget waits for the next synchronization, as the
      // Inbox's does; the progress already committed stays.
      if (Option.isSome(next) && step >= 200) {
        return yield* new SyncFailure({
          kind: 'retry',
          cause: 'delta',
          diagnostic: 'delta page limit',
        });
      }
      if (Option.isSome(next)) {
        const { view: read, graphHistory } = next.value;
        return Option.some<MailboxDocument>({
          ...document,
          ...(graphHistory === undefined ? {} : { graphHistory }),
          views: (document.views ?? []).map((view) =>
            view === entry ? { ...view, ...read } : view,
          ),
        });
      }
    }
    return Option.none<MailboxDocument>();
  });

  // The Inbox's round first, then each folder's.
  const advance = (
    scope: MailboxScope,
    document: MailboxDocument | undefined,
    step: number,
  ) =>
    advanceInbox(scope, document, step).pipe(
      Effect.filterOrElse(Option.isSome, () =>
        advanceFolders(scope, document, step),
      ),
    );

  // Sent Items' evidence for a message whose handoff had no answer: sent only when exactly one copy
  // carries its Message-ID. Microsoft files the copy after accepting the message, so a copy that
  // is not there yet leaves the outcome unknown.
  const sentCopy = Effect.fnUntraced(function* (
    scope: MailboxScope,
    messageId: string,
  ) {
    const copies = yield* graphGet(scope)(
      graphSentCopies(messageId),
      decodeGraphCopies,
    );
    const [copy, ...others] = copies.value;
    return copy !== undefined &&
      others.length === 0 &&
      copies['@odata.nextLink'] === undefined
      ? { kind: 'sent' as const, message: copy.id }
      : { kind: 'unknown' as const };
  });

  // How many messages a folder holds, or none once it is gone, as a mailbox without Archive lacks it.
  const folderTotal = (scope: MailboxScope, folder: string) =>
    graphGet(scope)(graphFolderTotal(folder), decodeGraphTotal).pipe(
      Effect.map(({ totalItemCount }) => Option.some(totalItemCount)),
      Effect.catchTag('GmailNotFound', () => Effect.succeedNone),
    );

  // One delta page of a folder's history: the round before its pass, whose changes the pass
  // lists, or a later round, whose changed messages are recorded. An expired link lists the
  // folder again; a folder that is gone leaves the history. `done` names the folders whose round
  // ended in this run.
  const historyRound = Effect.fnUntraced(function* (
    scope: MailboxScope,
    entry: GraphFolderHistory,
    done: Set<string>,
  ) {
    const before = entry.link === undefined;
    const page = yield* graphRead(scope)(
      (before ? entry.round : entry.link) ?? graphDelta(entry.folder),
      decodeGraphDelta,
    ).pipe(
      Effect.asSome,
      Effect.catchTags({
        GmailInvalidPage: () => Effect.succeedNone,
        GmailNotFound: () => Effect.succeedSome(undefined),
      }),
    );
    if (Option.isNone(page)) {
      return restartedFolder(entry);
    }
    if (page.value === undefined) {
      return undefined;
    }
    const next = page.value['@odata.nextLink'];
    const link = yield* pageLink(page.value);
    if (next === undefined) {
      done.add(entry.folder);
    }
    if (before) {
      return next === undefined
        ? { ...Struct.omit(entry, ['round']), link }
        : { ...entry, round: link };
    }
    const changed = yield* readChanged(scope, entry.folder, page.value.value);
    return reconciledFolder(
      { ...entry, link, history: recorded(entry.history, changed) },
      changed.map(([id]) => id),
      next === undefined,
    );
  });

  // The pass's next page from its oldest listed receipt, or its continuation, without the messages
  // already listed at that receipt. A page of only those follows its continuation, and a step that
  // found nothing else saves where it stopped for the next.
  const historyPage = Effect.fnUntraced(function* (
    scope: MailboxScope,
    entry: GraphFolderHistory,
    name: string,
  ) {
    const edge = new Set(entry.edge);
    let url =
      entry.scan ??
      graphHistoryMessages(
        entry.folder,
        historyPageSize,
        entry.history.current.pageToken,
      );
    for (let pages = 0; pages < historyPageSize; pages += 1) {
      const page = yield* graphGet(scope)(url, decodeGraphInbox);
      const messages = page.value
        .filter(({ id }) => !edge.has(id))
        .map((message) => folderMessage(message, entry.folder));
      const next = page['@odata.nextLink'];
      if (messages.length > 0 || next === undefined) {
        return {
          entry: listedFolder(entry, messages, {
            name,
            next: next === undefined ? undefined : yield* listingLink(next),
            continued: entry.scan !== undefined || pages > 0,
          }),
          messages,
        };
      }
      url = next;
    }
    return {
      entry: { ...entry, scan: yield* listingLink(url) },
      messages: [],
    };
  });

  // Names the backfill run whose folder walk completed, beside the folder IDs in `done`; no folder
  // ID holds `#`.
  const walked = '#folders';
  // One folder list page of the inventory's walk, which begins anew once per backfill run. Its new
  // folders' lists and its continuation join the walk; a folder gone since its parent was listed
  // has none. A folder listed again, such as one listed as its own descendant, a continuation
  // leaving its list or naming a page the walk read, a folder past `inventoryLimit`, or
  // lists left after `inventoryPages` pages end the walk cut short: it is saved `partial`, so no
  // folder leaves the history. The well-known folders stay out of the found ones.
  const inventoryStep = Effect.fnUntraced(function* (
    scope: MailboxScope,
    inventory: GraphInventory | undefined,
    done: Set<string>,
  ) {
    // A walk saved without its continuations, by an earlier release, begins anew.
    const walk =
      inventory?.walk?.links === undefined ? undefined : inventory.walk;
    const [url = graphFolders, ...pending] = walk?.pending ?? [];
    const roles = yield* folderRoles(scope);
    const page = yield* graphGet(scope)(url, decodeGraphFolders).pipe(
      Effect.catchTag('GmailNotFound', () =>
        Effect.succeed<Effect.Success<ReturnType<typeof decodeGraphFolders>>>({
          value: [],
        }),
      ),
    );
    const fresh = newFolders(
      page.value,
      new Set([...(walk?.seen ?? []), ...(walk?.wellKnown ?? [])]),
    );
    const next = page['@odata.nextLink'];
    // The continuations the walk followed, so one naming a page already read ends it.
    const links = [
      ...(walk?.links ?? []),
      ...(next === undefined ? [] : [next]),
    ];
    const lists = [
      ...pending,
      ...(next === undefined ? [] : [next]),
      ...fresh.flatMap(({ id, childFolderCount = 0 }) =>
        childFolderCount > 0 ? [graphChildFolders(id)] : [],
      ),
    ];
    if (!lists.every(Schema.is(GraphFoldersLink))) {
      return yield* new SyncFailure({
        kind: 'retry',
        cause: 'listing',
        diagnostic: 'folder page without link',
      });
    }
    const after = walkedPage(walk, {
      pending: lists,
      fresh: fresh.map(({ id }) => id),
      links,
      roles,
      repeated:
        fresh.length < page.value.length ||
        (next !== undefined && revisits(walk, url, next)),
    });
    if (after.walk === undefined) {
      done.add(walked);
      return after;
    }
    return { ...inventory, ...after };
  });

  // A new folder's total, then its round while it has no link or the round has not ended in this
  // run, else its pass's next page as one new segment.
  const folderStep = Effect.fnUntraced(function* (
    scope: MailboxScope,
    entry: GraphFolderHistory,
    {
      done,
      newName,
    }: Readonly<{ done: Set<string>; newName: Effect.Effect<string> }>,
  ) {
    if (entry.history.total === undefined) {
      const total = yield* folderTotal(scope, entry.folder);
      if (Option.isNone(total)) {
        done.add(entry.folder);
      }
      return {
        next: Option.isSome(total)
          ? newFolder(entry.folder, total.value)
          : undefined,
        written: [],
      };
    }
    if (entry.link === undefined || !done.has(entry.folder)) {
      return { next: yield* historyRound(scope, entry, done), written: [] };
    }
    const name = yield* newName;
    const page = yield* historyPage(scope, entry, name);
    // The folder's round checks a page read through a continuation before the pass lists further.
    if (page.entry.check !== undefined) {
      done.delete(entry.folder);
    }
    return {
      next: page.entry,
      written:
        page.messages.length === 0 ? [] : [[name, page.messages] as const],
    };
  });

  // The next fold, round or page among the saved folders, or none once each pass is complete and
  // each folder's round in this run ended. A folder with enough recorded changes folds them into its
  // segments; each folder's round then records its changes; and the first incomplete pass lists
  // its next page, one segment each.
  const folderWork = Effect.fnUntraced(function* <E>(
    scope: MailboxScope,
    folders: readonly GraphFolderHistory[],
    {
      done,
      read,
      newName,
    }: Readonly<{
      done: Set<string>;
      read: (name: string) => Effect.Effect<readonly GmailMessage[], E>;
      newName: Effect.Effect<string>;
    }>,
  ) {
    // A folder Graph removed leaves the history.
    const replaced = (
      entry: GraphFolderHistory,
      next: GraphFolderHistory | undefined,
    ) =>
      next === undefined
        ? folders.filter((other) => other !== entry)
        : folders.map((other) => (other === entry ? next : other));
    const folding = folders.find((entry) => foldDue(entry.history));
    if (folding !== undefined) {
      const step = yield* foldStep(folding.history, read, newName);
      // A fold can add mail the unfinished pass or its pending check would otherwise list again.
      const stored = step.written.flatMap(([, messages]) => messages);
      const skipped = (until: string, edge: readonly string[] = []) => [
        ...new Set([
          ...edge,
          ...stored.flatMap(({ id, receivedAt }) =>
            receivedAt <= until ? [id] : [],
          ),
        ]),
      ];
      const until = folding.history.current.pageToken;
      const { check } = folding;
      return Option.some({
        folders: replaced(folding, {
          ...folding,
          ...(until === undefined
            ? {}
            : { edge: skipped(until, folding.edge) }),
          ...(check === undefined
            ? {}
            : { check: { ...check, edge: skipped(check.until, check.edge) } }),
          history: step.history,
        }),
        written: step.written,
      });
    }
    const target =
      folders.find(({ history }) => history.total === undefined) ??
      folders.find(
        ({ folder, link }) => link !== undefined && !done.has(folder),
      ) ??
      folders.find((entry) => entry.history.current.complete !== true);
    if (target === undefined) {
      return Option.none();
    }
    const { next, written } = yield* folderStep(scope, target, {
      done,
      newName,
    });
    return Option.some({ folders: replaced(target, next), written });
  });

  // The next step of a Microsoft mailbox's Historical Metadata Backfill, or none once it has
  // nothing left to do in this run. When Move to lists only part of the folders, the walk of every
  // folder comes first; new folders are saved as pending before reading their totals.
  const history = Effect.fnUntraced(function* <E>(
    scope: MailboxScope,
    document: MailboxDocument,
    options: Readonly<{
      done: Set<string>;
      read: (name: string) => Effect.Effect<readonly GmailMessage[], E>;
      newName: Effect.Effect<string>;
    }>,
  ): Effect.fn.Return<
    Option.Option<
      Readonly<{
        history: GraphHistory;
        written: ReadonlyArray<readonly [string, readonly GmailMessage[]]>;
      }>
    >,
    E | SyncFailure | GmailNotFound
  > {
    const { done } = options;
    const saved = document.graphHistory;
    const inventory = saved?.inventory;
    const folders = keptFolders(document, done.has(walked));
    const updated = (next: readonly GraphFolderHistory[]) =>
      withFolders(saved, next);
    const listed = new Set(folders.map(({ folder }) => folder));
    const missing = (next: MailboxDocument) =>
      historyFolders(next)
        .wanted.filter((folder) => !listed.has(folder) && !done.has(folder))
        .map((folder) => newFolder(folder));
    // A walk step also saves the folders it found as pending, so the step that finishes the walk
    // never shows the history complete before those folders are in it.
    if (walkDue(document, done.has(walked))) {
      const walking = {
        folders,
        inventory: yield* inventoryStep(scope, inventory, done),
      };
      return Option.some({
        history: {
          ...walking,
          folders: [
            ...folders,
            ...missing({ ...document, graphHistory: walking }),
          ],
        },
        written: [],
      });
    }
    const added = missing(document);
    if (added.length > 0) {
      return Option.some({
        history: updated([...folders, ...added]),
        written: [],
      });
    }
    const work = yield* folderWork(scope, folders, options);
    if (Option.isSome(work)) {
      return Option.some({
        history: updated(work.value.folders),
        written: work.value.written,
      });
    }
    // A folder that left the history is saved without it.
    return folders.length === (saved?.folders.length ?? 0)
      ? Option.none()
      : Option.some({ history: updated(folders), written: [] });
  });

  const unavailableActions = () => graphUnavailableActions(known?.roles);

  return {
    advance,
    // A Microsoft folder is unfinished until its own delta round is current.
    unfinished: (entry: ViewEntry) =>
      entry.checkpoint?.kind !== 'graph-current',
    // The new Inbox mail the delta page that produced `document` brought; listings bring none.
    arrivals: (document: MailboxDocument) => arrivals.get(document) ?? [],
    history: <E>(
      scope: MailboxScope,
      document: MailboxDocument,
      options: Parameters<typeof history<E>>[2],
    ) =>
      document.checkpoint.kind === 'graph-current'
        ? history(scope, document, options).pipe(
            Effect.map(
              Option.map(({ history: graphHistory, written }) => ({
                document: withLeftRows(document, graphHistory),
                written,
                keep: graphSegmentNames(graphHistory),
              })),
            ),
          )
        : Effect.succeedNone,
    sameProgress: (base: MailboxDocument, saved: MailboxDocument) =>
      sameGraphViews(base.views ?? [], saved.views ?? []) &&
      sameGraphHistory(base.graphHistory, saved.graphHistory),
    // Graph serves only attachments separately; its body parts are inline, as Gmail's small ones.
    // oxlint-disable-next-line eslint/max-params -- The progress handler rides on the provider read.
    partData: (
      scope: MailboxScope,
      id: string,
      part: GmailPart,
      progress?: ReadProgress,
    ) => {
      const attachmentId = part.body?.attachmentId;
      if (attachmentId === graphCalendar) {
        return calendarData(scope, id);
      }
      return attachmentId === undefined
        ? Effect.succeed({ data: part.body?.data ?? '', size: part.body?.size })
        : partData(scope, id, attachmentId, progress);
    },
    // Graph reads inline images only for a full read, as Gmail returns part data only then.
    fullMessage: (scope: MailboxScope, id: string) => fullMessage(scope, id),
    // The preflight already read the whole Graph message.
    prefetched: (
      _scope: MailboxScope,
      _id: string,
      preflight: ProviderPayload,
    ) => Effect.succeed(preflight),
    invitations: true,
    automaticReplies: (scope: MailboxScope) =>
      graphRead(scope)(graphAutomaticReplies, decodeGraphAutomaticReplies),
    // Graph merges the fields it is sent into the stored automatic replies, so only the named ones
    // are sent. Nothing is sent once `current` says the save is no longer wanted.
    saveAutomaticReplies: (
      scope: MailboxScope,
      change: GraphAutomaticRepliesChange,
      current: () => boolean,
    ) =>
      Effect.suspend(() =>
        current()
          ? providerWrite(
              () => native.graphSaveAutomaticReplies(change, scope),
              (status) => status === 200,
              decodeSavedAutomaticReplies,
            ).pipe(
              Effect.map(
                Option.map(
                  ({ automaticRepliesSetting }) => automaticRepliesSetting,
                ),
              ),
            )
          : Effect.succeedNone,
      ),
    outlookCategories: (scope: MailboxScope) =>
      graphRead(scope)(graphMasterCategories, decodeGraphCategories).pipe(
        Effect.map(({ value }) => value),
      ),
    // Graph answers a new category with 201, a recoloured one with 200, both as stored now, and a
    // deletion with 204 and no body. Nothing is sent once `current` says the change is no longer
    // wanted.
    changeOutlookCategory: (
      scope: MailboxScope,
      change: GraphCategoryChange,
      current: () => boolean,
    ) =>
      Effect.suspend(() => {
        if (!current()) {
          return Effect.succeedNone;
        }
        if (!('color' in change)) {
          return providerWrite(
            () => native.graphChangeCategory(change, scope),
            (status) => status === 204,
            () => Effect.succeed<GraphCategoryChanged>({ kind: 'deleted' }),
          );
        }
        return providerWrite(
          () => native.graphChangeCategory(change, scope),
          (status) => status === ('category' in change ? 200 : 201),
          decodeGraphCategory,
        ).pipe(
          Effect.map(
            Option.map((category): GraphCategoryChanged => ({
              kind: 'saved',
              category,
            })),
          ),
        );
      }),
    labels,
    readLabels,
    modify,
    // Microsoft mail offers only the actions Graph can make.
    offers: (action: GmailAction) =>
      (graphChange(action) !== undefined ||
        categoryChange(action) !== undefined) &&
      !unavailableActions().includes(action.kind),
    // Archive moves a message to Archive, which its labels then show.
    applied: (read: readonly string[], action: GmailAction) =>
      action.kind !== 'archive' || read.includes('ARCHIVE'),
    unavailableActions,
    search,
    thread: (
      scope: MailboxScope,
      message: Readonly<{ id?: string; threadId: string }>,
    ) =>
      thread(scope, message).pipe(
        Effect.catchTag('GmailNotFound', () => Effect.succeedNone),
      ),
    sentCopy: (
      scope: MailboxScope,
      { messageId }: Readonly<{ messageId: string | undefined }>,
    ) =>
      messageId === undefined
        ? Effect.succeed({ kind: 'unknown' } as const)
        : sentCopy(scope, messageId),
    // Microsoft threads a reply by its headers; Graph has no thread to join.
    send: (message: OutgoingSend, scope: MailboxScope) =>
      native.graphSend(
        message.draft === undefined
          ? { segments: message.segments }
          : { draft: message.draft },
        scope,
      ),
    sendRefusalRejectsGrant: true,
    prepare: (
      draft: Parameters<NativeGraphMailbox['graphPrepare']>[0],
      scope: MailboxScope,
    ) => native.graphPrepare(draft, scope),
    discard: (messageId: string, scope: MailboxScope) =>
      native.graphDiscard(messageId, scope),
  } satisfies ProviderReader;
}
