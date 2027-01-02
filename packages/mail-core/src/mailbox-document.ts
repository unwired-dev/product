import * as Arr from 'effect/Array';
import * as Effect from 'effect/Effect';
import * as Order from 'effect/Order';
import * as Schema from 'effect/Schema';
import * as Struct from 'effect/Struct';

import type { GmailMessage } from './mailbox-message.ts';

import { GmailActionSchema, GmailLabelSchema } from './gmail-actions.ts';
import { InvitationResponseSchema } from './invitation-record.ts';
import {
  GmailMessageSchema,
  GraphId,
  MailboxOwnerSchema,
  RuleRunSchema,
  SynchronizationTime,
  unknownFields,
  withoutRuleChanges,
} from './mailbox-message.ts';
import {
  GraphDeltaLink,
  GraphFoldersLink,
  GraphInboxLink,
} from './microsoft-graph.ts';

export type { GmailMessage } from './mailbox-message.ts';
export type { InvitationResponse } from './invitation-record.ts';

// The newest messages each view keeps in this document; Gmail's older mail is kept in history
// segments, which commits only write when they change.
export const cacheLimit = 200;
export const pageSize = 50;

// The document with `change` applied to the Inbox's messages and to every other view's.
export const everyView = (
  document: MailboxDocument,
  change: (
    view: string,
    messages: readonly GmailMessage[],
  ) => readonly GmailMessage[],
): MailboxDocument => ({
  ...document,
  messages: change('INBOX', document.messages),
  ...(document.views === undefined
    ? {}
    : {
        views: document.views.map((entry) => ({
          ...entry,
          messages: change(entry.label, entry.messages),
        })),
      }),
});

// The later of two Gmail history IDs already considered for notifications, as a document field:
// a view listing can rewind the checkpoint, never this boundary.
export const latestNotificationHistory = (
  ...ids: ReadonlyArray<string | undefined>
): Pick<MailboxDocument, 'notificationHistoryId'> => {
  const known = ids.filter((id) => id !== undefined);
  return known.length === 0
    ? {}
    : {
        notificationHistoryId: known.reduce((later, id) =>
          BigInt(id) > BigInt(later) ? id : later,
        ),
      };
};
// The ordinary Gmail view budget; active windows protect their views, growing it when needed.
export const cachedViews = 8;
export const GmailId = Schema.String.check(Schema.isPattern(/^[0-9A-Za-z]+$/u));
export const HistoryId = Schema.String.check(Schema.isPattern(/^\d+$/u));

// A requested change Gmail has not confirmed, with the message as it was shown, so restoring a
// message that already left the cache can show it again.
const PendingActionSchema = Schema.Struct({
  owner: Schema.optionalKey(MailboxOwnerSchema),
  id: Schema.optionalKey(Schema.NonEmptyString),
  attempts: Schema.optionalKey(
    Schema.Array(
      Schema.Struct({ id: Schema.NonEmptyString, at: Schema.Finite }),
    ),
  ),
  retryFrom: Schema.optionalKey(
    Schema.Int.check(Schema.isGreaterThanOrEqualTo(0)),
  ),
  // Gmail refused this change for good; only its current labels remain to be read.
  refused: Schema.optionalKey(Schema.Literal(true)),
  // Opening the message asked for it, so neither its outcome nor a refusal is announced.
  quiet: Schema.optionalKey(Schema.Literal(true)),
  // A Mail Rule of the Swift apps made this change. See `withoutRuleChanges`.
  rule: Schema.optionalKey(Schema.Unknown),
  action: GmailActionSchema,
  message: GmailMessageSchema,
});
export type PendingAction = typeof PendingActionSchema.Type;

// One Historical Metadata Backfill pass over All Mail: each listed page is its own encrypted
// segment file, named here, newest page first.
const HistoryPassSchema = Schema.Struct({
  segments: Schema.Array(
    Schema.Struct({
      name: Schema.String.check(Schema.isPattern(/^[0-9a-z]{1,32}$/u)),
      count: Schema.Int.check(Schema.isGreaterThanOrEqualTo(0)),
    }),
  ),
  pageToken: Schema.optionalKey(Schema.String),
  complete: Schema.optionalKey(Schema.Literal(true)),
});
export type HistoryPass = typeof HistoryPassSchema.Type;

const MailboxHistorySchema = Schema.Struct({
  // The provider's message count when the pass began, for progress.
  total: Schema.optionalKey(Schema.Int.check(Schema.isGreaterThanOrEqualTo(0))),
  current: HistoryPassSchema,
  // The last pass, still shown while a pass after an expired history ID lists everything again.
  previous: Schema.optionalKey(HistoryPassSchema),
  // Changes before a reconciling pass began stay visible with the old pass, then retire together.
  reconcilingThrough: Schema.optionalKey(
    Schema.Int.check(Schema.isGreaterThanOrEqualTo(0)),
  ),
  // Messages the provider changed since their segment was written, newest last; an absent message
  // left All Mail, or a Microsoft folder. Reads apply them over the segments until a fold writes them in.
  changes: Schema.Array(
    Schema.Struct({
      id: GraphId,
      message: Schema.optionalKey(GmailMessageSchema),
    }),
  ),
  // How many of the first changes a fold kept because its incomplete pass could not place them yet;
  // they alone never start another fold.
  held: Schema.optionalKey(Schema.Int.check(Schema.isGreaterThanOrEqualTo(1))),
  // A fold in progress: changes before `through` are written into segments before `segment`;
  // `found` names those already written, and `newest` is the pass's newest receipt.
  folding: Schema.optionalKey(
    Schema.Struct({
      segment: Schema.Int.check(Schema.isGreaterThanOrEqualTo(0)),
      through: Schema.Int.check(Schema.isGreaterThanOrEqualTo(0)),
      found: Schema.Array(GraphId),
      newest: Schema.optionalKey(Schema.String),
    }),
  ),
  // Messages outside every cached view whose bodies this device keeps until they leave All Mail.
  bodies: Schema.optionalKey(Schema.Array(GraphId)),
  // Kept bodies a pass after an expired history ID has not listed yet; it drops those it never lists.
  reconciling: Schema.optionalKey(Schema.Array(GraphId)),
});
export type MailboxHistory = typeof MailboxHistorySchema.Type;

// One Microsoft folder's Historical Metadata Backfill. A delta round from the folder's first page
// runs before its pass, so the link that round ends with names every change the pass may miss. The
// pass lists the folder newest first, each page below `pageToken`, the oldest receipt listed so
// far, skipping the `edge` messages already listed at that receipt. While more messages share
// that receipt than one step lists, `scan` continues the listing where the last step stopped.
const GraphFolderHistorySchema = Schema.Struct({
  // A well-known folder's role label, such as INBOX, or a folder ID.
  folder: GraphId,
  // The delta round's next page while it runs.
  round: Schema.optionalKey(GraphDeltaLink),
  // Graph's link for the folder's later changes, once the round ended.
  link: Schema.optionalKey(GraphDeltaLink),
  edge: Schema.optionalKey(Schema.Array(GraphId)),
  scan: Schema.optionalKey(GraphInboxLink),
  // After a page read through a continuation, which a change to a message listed before it may have
  // shifted: the receipt the pass listed from, and the messages it had listed there since. The
  // folder's next round checks them before the pass lists further.
  check: Schema.optionalKey(
    Schema.Struct({ until: Schema.String, edge: Schema.Array(GraphId) }),
  ),
  history: MailboxHistorySchema,
});
export type GraphFolderHistory = typeof GraphFolderHistorySchema.Type;
// The folders of a mailbox with more than Move to lists, walked once per backfill run a folder
// list page at a time: `found` names those the last walk found, `partial` that it was cut short,
// and `walk` the lists the current walk has still to read, the folders it found so far, the
// well-known ones it listed, the continuations it followed and the pages it read.
const GraphInventorySchema = Schema.Struct({
  found: Schema.optionalKey(Schema.Array(GraphId)),
  partial: Schema.optionalKey(Schema.Literal(true)),
  walk: Schema.optionalKey(
    Schema.Struct({
      pending: Schema.Array(GraphFoldersLink),
      seen: Schema.Array(GraphId),
      wellKnown: Schema.optionalKey(Schema.Array(GraphId)),
      links: Schema.optionalKey(Schema.Array(GraphFoldersLink)),
      pages: Schema.optionalKey(Schema.Int.check(Schema.isGreaterThan(0))),
    }),
  ),
});
export type GraphInventory = typeof GraphInventorySchema.Type;
const GraphHistorySchema = Schema.Struct({
  folders: Schema.Array(GraphFolderHistorySchema),
  inventory: Schema.optionalKey(GraphInventorySchema),
});
export type GraphHistory = typeof GraphHistorySchema.Type;

// A history segment's messages, in listing order.
const SegmentSchema = Schema.fromJsonString(Schema.Array(GmailMessageSchema));
export const decodeSegment = Schema.decodeUnknownEffect(SegmentSchema);
export const encodeSegment = Schema.encodeEffect(SegmentSchema);

const GraphCheckpointSchema = Schema.Union([
  // A Microsoft folder, listed before its delta round: the round runs from the first page, or
  // resumes at `link`, and the folder is listed again when it ends.
  Schema.Struct({
    kind: Schema.Literal('graph-listing'),
    link: Schema.optionalKey(GraphDeltaLink),
    // The Inbox was listed before this round. Without it, opening another folder came first.
    lists: Schema.optionalKey(Schema.Literal(true)),
  }),
  // Graph's link to the changes after the last applied delta page.
  Schema.Struct({
    kind: Schema.Literal('graph-current'),
    link: GraphDeltaLink,
    // An action shortened the full cache, whose oldest receipt this was; the next delta page
    // refills it while the cache still counts as full.
    refillUntil: Schema.optionalKey(Schema.String),
    // A full listing since listings keep each Inbox message's list; without it, nothing is counted.
    lists: Schema.optionalKey(Schema.Literal(true)),
  }),
]);

// The checkpoint is committed with the messages it produced, so a restart repeats no step twice.
const MailboxDocumentSchema = Schema.Struct({
  version: Schema.Literal(1),
  messages: Schema.Array(GmailMessageSchema),
  // The latest Gmail history already considered for notifications, independent of view replay.
  notificationHistoryId: Schema.optionalKey(HistoryId),
  // Provider-confirmed messages stay in `messages`; requested changes wait here, in order.
  pending: Schema.optionalKey(Schema.Array(PendingActionSchema)),
  // The mailbox's own labels, for labeling and moving, or its folders for moving.
  labels: Schema.optionalKey(Schema.Array(GmailLabelSchema)),
  // More folders exist than were listed.
  labelsLimited: Schema.optionalKey(Schema.Literal(true)),
  // Views other than the Inbox that a reader opened, most recently opened first. Each keeps its
  // newest messages; a Gmail mailbox's history keeps them current from the same checkpoint, and
  // each Microsoft folder from its own.
  views: Schema.optionalKey(
    Schema.Array(
      Schema.Struct({
        // A label or folder ID, or a system view such as All Mail or Trash.
        label: Schema.String,
        messages: Schema.Array(GmailMessageSchema),
        // Present while the view is listed from its first page, as for the Inbox's backfill.
        listing: Schema.optionalKey(
          Schema.Struct({
            historyId: HistoryId,
            pageToken: Schema.optionalKey(Schema.String),
            seen: Schema.Array(GmailId),
          }),
        ),
        // A Microsoft folder's own delta checkpoint, absent until its first listing.
        checkpoint: Schema.optionalKey(GraphCheckpointSchema),
      }),
    ),
  ),
  // Gmail's Historical Metadata Backfill, absent until the Inbox is current.
  history: Schema.optionalKey(MailboxHistorySchema),
  rules: Schema.optionalKey(RuleRunSchema),
  // A Microsoft mailbox's, one entry per folder, absent until the Inbox is current. Each folder's
  // view reveals its own segments.
  graphHistory: Schema.optionalKey(GraphHistorySchema),
  // When this device began the last synchronization that completed, as an ISO instant; absent
  // until one completes.
  synchronizedAt: Schema.optionalKey(SynchronizationTime),
  // Invitation Responses, most recent first.
  responses: Schema.optionalKey(Schema.Array(InvitationResponseSchema)),
  checkpoint: Schema.Union([
    // Listing the Inbox from the history ID read before the first page; `seen` survives an
    // interruption so a replacement listing can drop messages that left the Inbox.
    Schema.Struct({
      kind: Schema.Literal('backfill'),
      historyId: HistoryId,
      pageToken: Schema.optionalKey(Schema.String),
      seen: Schema.Array(GmailId),
    }),
    Schema.Struct({ kind: Schema.Literal('current'), historyId: HistoryId }),
    ...GraphCheckpointSchema.members,
  ]),
});
export type MailboxDocument = typeof MailboxDocumentSchema.Type;
export const sameCheckpoint = Schema.toEquivalence(
  MailboxDocumentSchema.fields.checkpoint,
);
const historyEquivalence = Schema.toEquivalence(
  Schema.UndefinedOr(MailboxHistorySchema),
);
// Keeping a body is not provider progress, so it never makes a concurrent commit restart.
const withoutBodies = (history: MailboxHistory | undefined) =>
  history === undefined
    ? undefined
    : Struct.omit(history, ['bodies', 'reconciling']);
export const sameHistory = (
  a: MailboxHistory | undefined,
  b: MailboxHistory | undefined,
) => historyEquivalence(withoutBodies(a), withoutBodies(b));
const graphHistoryEquivalence = Schema.toEquivalence(
  Schema.UndefinedOr(GraphHistorySchema),
);
const withoutFolderBodies = (history: GraphHistory | undefined) =>
  history === undefined
    ? undefined
    : {
        ...history,
        folders: history.folders.map((entry) => ({
          ...entry,
          history: Struct.omit(entry.history, ['bodies', 'reconciling']),
        })),
      };
export const sameGraphHistory = (
  a: GraphHistory | undefined,
  b: GraphHistory | undefined,
) => graphHistoryEquivalence(withoutFolderBodies(a), withoutFolderBodies(b));
// Graph folders advance independently of the Inbox, including opening or retiring a saved view.
export const sameGraphViews = Schema.toEquivalence(
  Schema.Array(
    Schema.Struct({
      label: Schema.String,
      checkpoint: Schema.optionalKey(GraphCheckpointSchema),
    }),
  ),
);
const SavedSchema = Schema.fromJsonString(
  Schema.StructWithRest(
    Schema.Struct({
      ...MailboxDocumentSchema.fields,
      pending: Schema.optionalKey(
        Schema.Array(Schema.StructWithRest(PendingActionSchema, unknownFields)),
      ),
    }),
    unknownFields,
  ),
);
const decodeSaved = Schema.decodeUnknownEffect(SavedSchema);
export const decodeDocument = (
  document: unknown,
): Effect.Effect<MailboxDocument, Schema.SchemaError> =>
  decodeSaved(document).pipe(Effect.map(withoutRuleChanges));
export const encodeDocument = Schema.encodeEffect(SavedSchema);

const CacheSchema = Schema.Struct({
  revision: Schema.Int.check(Schema.isGreaterThanOrEqualTo(0)),
  address: Schema.NonEmptyString,
  generation: Schema.NonEmptyString,
  owner: Schema.optionalKey(Schema.NonEmptyString),
  document: Schema.NullOr(Schema.String),
  availability: Schema.optionalKey(Schema.Literal('retry')),
});
export type Cache = typeof CacheSchema.Type;
export type MailboxScope = Pick<Cache, 'address' | 'generation' | 'owner'>;
export const decodeCache = Schema.decodeUnknownEffect(CacheSchema);
export const sameMailbox = (left: MailboxScope, right: MailboxScope) =>
  left.address === right.address &&
  (left.owner !== undefined && right.owner !== undefined
    ? left.owner === right.owner
    : left.generation === right.generation);

export const newestFirst = Order.flip(
  Order.combine(
    Order.mapInput(Order.String, (message: GmailMessage) => message.receivedAt),
    Order.mapInput(Order.String, (message: GmailMessage) => message.id),
  ),
);

// Applies changes by message ID, so repeating a step never duplicates a message.
export const merge = (
  messages: readonly GmailMessage[],
  // Messages no longer in the Inbox are undefined.
  found: ReadonlyArray<readonly [string, GmailMessage | undefined]>,
  deleted: ReadonlySet<string> = new Set(),
) => {
  const byId = new Map(messages.map((message) => [message.id, message]));
  for (const id of deleted) {
    byId.delete(id);
  }
  for (const [id, message] of found) {
    if (message === undefined) {
      byId.delete(id);
    } else {
      byId.set(id, message);
    }
  }
  return Arr.sort(byId.values(), newestFirst);
};
