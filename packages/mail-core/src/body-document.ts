import * as Schema from 'effect/Schema';

const InlineImageSchema = Schema.Struct({
  contentId: Schema.String,
  mimeType: Schema.Literals([
    'image/png',
    'image/jpeg',
    'image/gif',
    'image/webp',
  ]),
  data: Schema.String.check(Schema.isPattern(/^[\d+/A-Za-z]*={0,2}$/u)),
  width: Schema.Int,
  height: Schema.Int,
});

const AttachmentsSchema = Schema.Array(
  Schema.Struct({
    locator: Schema.String.check(Schema.isPattern(/^\d+(?:\.\d+)*$/u)),
    name: Schema.String,
    mimeType: Schema.String,
    size: Schema.Int.check(Schema.isGreaterThanOrEqualTo(0)),
  }),
);

// The decoded body kept in the Bounded Encrypted Body Cache. It names its message, so a cached
// entry is never shown for another one. `html` is the original decoded alternative; sanitizing
// changes only its presentation. `images` records MIME Inline Image resolution for an explicit
// open; without it, an online open resolves the HTML's references first. An `excluded` entry
// records that prefetch found no single readable part, and holds no body.
const BodyDocumentSchema = Schema.Struct({
  version: Schema.Literal(2),
  id: Schema.String,
  text: Schema.optionalKey(Schema.String),
  html: Schema.optionalKey(Schema.String),
  images: Schema.optionalKey(
    Schema.Struct({
      admitted: Schema.Array(InlineImageSchema),
      refused: Schema.Array(Schema.String),
    }),
  ),
  excluded: Schema.optionalKey(Schema.Literal(true)),
  // A Microsoft message that was not a draft when these apps read it, so its ID never names another
  // one. The Swift apps ignore this and keep their own `draft`, which also says that they need not
  // look for an invitation again; a copy of these apps can lack one.
  settled: Schema.optionalKey(Schema.Literal(true)),
  // Received attachment metadata, without bytes; absent in bodies cached before it was kept.
  attachments: Schema.optionalKey(AttachmentsSchema),
  // The files found while the invitation did not load, by these apps or the Swift apps. They join
  // `attachments` once it does: these apps can miss a file that Swift recognizes.
  listed: Schema.optionalKey(AttachmentsSchema),
  // The files of an earlier copy, kept while the message has files that cannot be listed. They join
  // `attachments` in the same way.
  unconfirmed: Schema.optionalKey(AttachmentsSchema),
  // The decoded iCalendar text of a meeting invitation, for showing and responding to it.
  calendar: Schema.optionalKey(Schema.String),
  // The message's own addressing and threading headers, for Reply, Reply All and Forward, and its
  // list headers, for Unsubscribe; absent in bodies cached before they were kept.
  headers: Schema.optionalKey(
    Schema.Struct({
      from: Schema.optionalKey(Schema.String),
      replyTo: Schema.optionalKey(Schema.String),
      to: Schema.optionalKey(Schema.String),
      cc: Schema.optionalKey(Schema.String),
      date: Schema.optionalKey(Schema.String),
      messageId: Schema.optionalKey(Schema.String),
      inReplyTo: Schema.optionalKey(Schema.String),
      references: Schema.optionalKey(Schema.String),
      listId: Schema.optionalKey(Schema.String),
      listUnsubscribe: Schema.optionalKey(Schema.String),
      listUnsubscribePost: Schema.optionalKey(Schema.String),
    }),
  ),
});
export type BodyDocument = typeof BodyDocumentSchema.Type;
export const decodeBodyDocument = Schema.decodeUnknownOption(
  Schema.fromJsonString(BodyDocumentSchema),
);
export const sameBody = Schema.toEquivalence(BodyDocumentSchema);
export const encodeBodyDocument = Schema.encodeEffect(
  Schema.fromJsonString(BodyDocumentSchema),
);
