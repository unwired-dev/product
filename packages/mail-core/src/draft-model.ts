import * as Schema from 'effect/Schema';
import * as SchemaTransformation from 'effect/SchemaTransformation';

import type { Asset } from './semantic-document.ts';

import { InvitationAnswerSchema } from './invitation-record.ts';
import {
  AssetSchema,
  imagesOf,
  SemanticDocumentSchema,
  TableDocumentSchema,
  textOf,
} from './semantic-document.ts';

const RecipientSchema = Schema.Struct({
  name: Schema.optionalKey(Schema.NonEmptyString),
  address: Schema.NonEmptyString,
});
export type Recipient = typeof RecipientSchema.Type;

// A sender's signature: a document with no inline image.
export const SignatureSchema = SemanticDocumentSchema.check(
  Schema.makeFilter((document) => imagesOf(document).length === 0),
);

// What a reply or forward answers: the received message and, for a reply, the RFC 5322 threading
// headers the sent reply carries and the provider thread of the mailbox that received it; IMAP has
// no thread to join. A forward starts a conversation of its own.
const ResponseSchema = Schema.Union([
  Schema.Struct({
    kind: Schema.Literals(['reply', 'replyAll']),
    message: Schema.NonEmptyString,
    thread: Schema.optionalKey(
      Schema.Struct({
        connection: Schema.NonEmptyString,
        id: Schema.NonEmptyString,
      }),
    ),
    inReplyTo: Schema.optionalKey(Schema.NonEmptyString),
    references: Schema.Array(Schema.NonEmptyString),
  }),
  Schema.Struct({
    kind: Schema.Literal('forward'),
    message: Schema.NonEmptyString,
  }),
]);
export type Response = typeof ResponseSchema.Type;

const DraftFields = {
  id: Schema.NonEmptyString,
  connection: Schema.NonEmptyString,
  from: Schema.NonEmptyString,
  to: Schema.Array(RecipientSchema),
  cc: Schema.Array(RecipientSchema),
  bcc: Schema.Array(RecipientSchema),
  // Cc and Bcc stay shown once revealed or holding a recipient.
  copies: Schema.optionalKey(Schema.Literal(true)),
  // Text still being typed in To, Cc or Bcc, kept so an interruption never loses it.
  entries: Schema.optionalKey(
    Schema.Struct({
      to: Schema.optionalKey(Schema.NonEmptyString),
      cc: Schema.optionalKey(Schema.NonEmptyString),
      bcc: Schema.optionalKey(Schema.NonEmptyString),
    }),
  ),
  conflict: Schema.optionalKey(Schema.Literal(true)),
  subject: Schema.String,
  body: TableDocumentSchema,
  // Files attached apart from the body's inline images, in the order added.
  attachments: Schema.optionalKey(Schema.Array(AssetSchema)),
  // The received message a reply or forward answers, in the Draft's own Mailbox Connection.
  response: Schema.optionalKey(ResponseSchema),
  // The answered correspondence, kept apart from the authored body and never edited with it.
  quoted: Schema.optionalKey(SemanticDocumentSchema),
  // Milliseconds since 1970 of the last edit.
  updatedAt: Schema.Finite,
};
const SignatureEditSchema = Schema.Literals(['edited', 'kept']);
// A signature the person edited or kept is stored with that choice, a shape a client predating it
// cannot decode, so such a client leaves the Draft read-only instead of dropping the choice.
const EditedSignatureSchema = Schema.Struct({
  document: Schema.optionalKey(SignatureSchema),
  edit: SignatureEditSchema,
});
const StoredDraftSchema = Schema.Struct({
  ...DraftFields,
  signature: Schema.optionalKey(
    Schema.Union([SignatureSchema, EditedSignatureSchema]),
  ),
});
const DraftValueSchema = Schema.Struct({
  ...DraftFields,
  // The sender's signature, kept apart from the authored body and sent between it and the quoted
  // correspondence. It holds no inline image.
  signature: Schema.optionalKey(SignatureSchema),
  // 'edited' once the person changed or deleted the signature in this Draft, so a From change asks
  // before replacing it; 'kept' once they chose to keep it, so later From changes keep it.
  signatureEdit: Schema.optionalKey(SignatureEditSchema),
});

// An unsent outgoing message kept on this device until it is discarded. It names the Mailbox
// Connection it sends from and that connection's address when chosen, so a later removal never
// silently substitutes another sender.
export const DraftSchema = StoredDraftSchema.pipe(
  Schema.decodeTo(
    DraftValueSchema,
    SchemaTransformation.transform({
      decode: ({
        signature,
        ...draft
      }: typeof StoredDraftSchema.Type): typeof DraftValueSchema.Encoded => {
        if (signature === undefined || !('edit' in signature)) {
          return signature === undefined ? draft : { ...draft, signature };
        }
        const { document, edit } = signature;
        return {
          ...draft,
          ...(document === undefined ? {} : { signature: document }),
          signatureEdit: edit,
        };
      },
      encode: ({
        signature,
        signatureEdit,
        ...draft
      }: typeof DraftValueSchema.Encoded): typeof StoredDraftSchema.Type => {
        if (signatureEdit === undefined) {
          return signature === undefined ? draft : { ...draft, signature };
        }
        return {
          ...draft,
          signature: {
            ...(signature === undefined ? {} : { document: signature }),
            edit: signatureEdit,
          },
        };
      },
    }),
  ),
);
export type Draft = typeof DraftSchema.Type;
const equivalentDraft = Schema.toEquivalence(DraftSchema);
export const sameContent = (
  left: Draft | undefined,
  right: Draft | undefined,
) =>
  left === undefined || right === undefined
    ? left === right
    : equivalentDraft({ ...left, updatedAt: 0 }, { ...right, updatedAt: 0 });
// A Draft as its Product Sync record last held it on this device: the base that tells which side
// changed since. `version` identifies a sealed record revision; an older confirmed record served
// again is refused. `updatedAt` is Convex's compare-and-set revision. A first publication is stored
// without one; later writes retain their exact pending payload beside the confirmed version floor.
export const SyncedSchema = Schema.Struct({
  id: Schema.NonEmptyString,
  draft: Schema.NullOr(DraftSchema),
  version: Schema.Int.check(Schema.isGreaterThanOrEqualTo(1)),
  updatedAt: Schema.optionalKey(Schema.Finite),
  pending: Schema.optionalKey(
    Schema.Struct({
      draft: DraftSchema,
      version: Schema.Int.check(Schema.isGreaterThanOrEqualTo(1)),
    }),
  ),
});
export type Synced = typeof SyncedSchema.Type;

// Why an Outbox message waits or stopped. A queued message reached no provider and is retried:
// Product Sync or the provider was unreachable ('offline'), storage was locked or Gmail limited the
// rate. A failed one was refused for good: another device holds its claim ('claimed'), the mailbox
// needs authorization or its password again, its mailbox is gone, its files are no longer on this
// device, it is too large, the provider refused it, or its mail server has no Sent folder to keep
// its copy ('sent-folder'). A message being filed keeps why its Sent copy waits.
const DeliveryProblemSchema = Schema.Literals([
  'offline',
  'locked',
  'rate-limited',
  'claimed',
  'authorization',
  'mailbox',
  'assets',
  'too-large',
  'refused',
  'sent-folder',
]);
export type DeliveryProblem = typeof DeliveryProblemSchema.Type;

// A message admitted to the Outbox by Send on this device, its Delivery Owner. It keeps the exact
// Draft that was sent, which never changes, until its outcome is final.
// 'waiting': within the Undo Send Window. 'queued': not handed to the provider yet. 'sending':
// handed to the provider, which may have accepted it. 'filing': SMTP accepted it and its copy is not
// in the Sent folder yet; only the copy is ever tried again. 'failed': refused before any delivery.
// 'unknown': handed to the provider without a confirmed outcome; it is never sent again
// automatically.
export const OutboxEntrySchema = Schema.Struct({
  // The Draft's identifier, which its Convex claim names.
  id: Schema.NonEmptyString,
  draft: DraftSchema,
  // The rendered message admitted at Send; native code inserts only the verified asset bytes.
  message: Schema.Struct({
    segments: Schema.Array(
      Schema.Union([
        Schema.Struct({ text: Schema.String }),
        Schema.Struct({
          asset: Schema.Struct({
            id: Schema.NonEmptyString,
            digest: Schema.String,
          }),
        }),
      ]),
    ),
    size: Schema.Int.check(Schema.isGreaterThanOrEqualTo(0)),
    threadId: Schema.optionalKey(Schema.NonEmptyString),
  }),
  // Milliseconds since 1970 when the Undo Send Window ends.
  sendAt: Schema.Finite,
  state: Schema.Literals([
    'waiting',
    'queued',
    'sending',
    'filing',
    'failed',
    'unknown',
  ]),
  // Whether this device asked Convex for the Draft's claim, and whether it holds it.
  claim: Schema.optionalKey(Schema.Literals(['requested', 'held'])),
  // The sending connection's incarnation at Send; a message admitted before it was kept has none.
  epoch: Schema.optionalKey(Schema.NonEmptyString),
  problem: Schema.optionalKey(DeliveryProblemSchema),
  // The Invitation Response the message carries. Its Draft never existed in the Drafts, so it never
  // returns to them, and the response is recorded in its mailbox once the server accepts it.
  invitation: Schema.optionalKey(InvitationAnswerSchema),
  // A confirmed `mailto:` unsubscribe request: the Product Account and Mail Profile it is recorded
  // for once it is sent, the list it leaves, the message that offered it and the unknown requests
  // it tries again, which it is never sent after; whether a later retry of it was confirmed, so it
  // no longer stands for its list; and when the provider confirmed it while its record waits for
  // storage. Its Draft never existed in the Drafts either, so it never returns to them.
  unsubscribe: Schema.optionalKey(
    Schema.Struct({
      account: Schema.NonEmptyString,
      profile: Schema.NonEmptyString,
      list: Schema.String,
      identity: Schema.optionalKey(Schema.NonEmptyString),
      message: Schema.String,
      retries: Schema.optionalKey(Schema.Array(Schema.NonEmptyString)),
      answered: Schema.optionalKey(Schema.Literal(true)),
      sentAt: Schema.optionalKey(Schema.Finite),
    }),
  ),
});
export type OutboxEntry = typeof OutboxEntrySchema.Type;

// A message Gmail confirmed as sent: its Draft's identifier and Gmail's message identifier.
export const SentSchema = Schema.Struct({
  id: Schema.NonEmptyString,
  message: Schema.optionalKey(Schema.NonEmptyString),
  sentAt: Schema.Finite,
});
export type Sent = typeof SentSchema.Type;

export type SyncedAsset = Readonly<{
  id: string;
  digest: string;
  size: number;
}>;

// Every asset of a Draft: its attachments, then its inline images in reading order, the quoted
// correspondence's last.
export const assetsOf = (draft: Draft): readonly Asset[] => [
  ...(draft.attachments ?? []),
  ...imagesOf(textOf(draft.body)),
  ...(draft.quoted === undefined ? [] : imagesOf(draft.quoted)),
];

// The complete assets a Draft names, as Product Sync stores them.
export const syncedAssets = (drafts: readonly Draft[]) => {
  const assets = new Map<string, SyncedAsset>();
  for (const draft of drafts) {
    for (const asset of assetsOf(draft)) {
      if (asset.state === 'complete') {
        assets.set(`${asset.id}:${asset.digest}`, {
          id: asset.id,
          digest: asset.digest,
          size: asset.size,
        });
      }
    }
  }
  return assets;
};

export const sameDrafts = (left: readonly Draft[], right: readonly Draft[]) => {
  const byId = new Map(right.map((draft) => [draft.id, draft]));
  return (
    left.length === right.length &&
    left.every((draft) => {
      const other = byId.get(draft.id);
      return (
        other !== undefined &&
        other.updatedAt === draft.updatedAt &&
        sameContent(draft, other)
      );
    })
  );
};

// The largest file a Draft accepts, as for received attachments.
export const assetLimit = 25 * 1024 * 1024;

export const ImportedSchema = Schema.Struct({
  owner: Schema.NonEmptyString,
  size: Schema.Int.check(
    Schema.isGreaterThanOrEqualTo(0),
    Schema.isLessThanOrEqualTo(assetLimit),
  ),
  digest: Schema.String.check(Schema.isPattern(/^[\da-f]{64}$/u)),
});
