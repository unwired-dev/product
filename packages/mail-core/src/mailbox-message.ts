import * as DateTime from 'effect/DateTime';
import * as Option from 'effect/Option';
import * as Schema from 'effect/Schema';
import * as Struct from 'effect/Struct';

// Keep the Swift queue's connection and Profile binding across a maintained-client save.
export const MailboxOwnerSchema = Schema.Struct({
  account: Schema.String,
  connection: Schema.String,
  profile: Schema.String,
  epoch: Schema.optionalKey(Schema.String),
});

// The Swift apps save the same documents and know more fields, such as the moves between accounts
// that still wait. A saved document and its queued changes keep the fields unknown here, so that
// going back to a Swift app loses none of them (#4962).
export const unknownFields = [
  Schema.Record(Schema.String, Schema.Unknown),
] as const;

// Persisted synchronization times must be parseable before newMailSince uses them.
export const SynchronizationTime = Schema.String.check(
  Schema.makeFilter((value) => Option.isSome(DateTime.make(value))),
);

// An RFC 5322 msg-id (§3.6.4): `<`, a dot-atom, `@`, a dot-atom or a domain literal, `>`, within a
// header line's 998 characters.
const atom = "[\\w!#$%&'*+/=?^`{|}~-]+";
const dotAtom = `${atom}(?:\\.${atom})*`;
const MessageIdSchema = Schema.String.check(
  Schema.isMaxLength(998),
  Schema.isPattern(
    new RegExp(`^<${dotAtom}@(?:${dotAtom}|\\[[!-Z^-~]*\\])>$`, 'u'),
  ),
);
export const isMessageId = Schema.is(MessageIdSchema);

// Graph's message, attachment and folder IDs also admit Gmail's alphanumeric IDs.
export const GraphId = Schema.String.check(
  Schema.isPattern(/^[\w=-]{1,512}$/u),
);

export const GmailMessageSchema = Schema.Struct({
  // A Gmail or Microsoft Graph message ID, unique within its mailbox.
  id: GraphId,
  threadId: Schema.String,
  sender: Schema.String,
  address: Schema.String,
  subject: Schema.String,
  preview: Schema.String,
  receivedAt: Schema.String,
  unread: Schema.Boolean,
  // Provider placement and read-state labels; absent in older caches, which are listed again.
  labels: Schema.optionalKey(Schema.Array(Schema.String)),
  // The To, Cc and Bcc addresses of Gmail and Microsoft Sent mail, each once; empty when it names
  // none. Absent for other mail and for Sent mail stored before they were kept, whose recipients
  // are unknown.
  recipients: Schema.optionalKey(Schema.Array(Schema.String)),
  // When Microsoft Sent mail was sent, or its receipt where Graph names no such time; beside
  // `recipients`, and absent where they were kept before it. Gmail dates Sent mail by when it was sent.
  sentAt: Schema.optionalKey(Schema.String),
  // A message with an attachment that isn't inline: Graph's `hasAttachments`, or a Gmail message
  // whose top-level Content-Type is `multipart/mixed`. Absent otherwise and in rows saved before it
  // was kept.
  attachment: Schema.optionalKey(Schema.Literal(true)),
  // A message Graph reports as a draft, in any folder. Absent otherwise, for Gmail, which labels its
  // drafts, and in rows saved before it was kept.
  draft: Schema.optionalKey(Schema.Literal(true)),
  // A cached Microsoft row its folder's history recorded leaving that folder. The folder shows it
  // until its own next read replaces or drops it; Pins skip it.
  left: Schema.optionalKey(Schema.Literal(true)),
  // The Mailing List Identity of a Gmail message's List-Id header, '' when it conveys none. Absent
  // for Microsoft mail and in rows saved before it was kept, whose list is unknown.
  list: Schema.optionalKey(Schema.String),
});
export type GmailMessage = typeof GmailMessageSchema.Type;

// The earliest receipt that can still be new mail after the synchronization that began at
// `synchronizedAt`, an ISO instant on this device's clock; provider clocks may run up to five
// minutes behind it.
export const newMailSince = (synchronizedAt: string) =>
  DateTime.formatIso(
    DateTime.subtract(DateTime.makeUnsafe(synchronizedAt), { minutes: 5 }),
  );

// What the Mail Rules of the Swift apps have handled. See `withoutRuleChanges`.
export const RuleRunSchema = Schema.Record(Schema.String, Schema.Unknown);

// Only the Swift apps can tell whether the person changed a message after a Mail Rule took it. This
// client never sends a rule's waiting changes, so the message stays where the person last saw it.
// For the same reason no message waits for the rules any longer. Without `began`, the Swift apps
// take the mail saved here for mail from before Mail Rules, which is never new. A new listing that
// was under way ends too, since it would take that mail for new.
export const withoutRuleChanges = <
  Document extends {
    readonly pending?: ReadonlyArray<{ readonly rule?: unknown }>;
    readonly rules?: typeof RuleRunSchema.Type;
  },
>(
  document: Document,
): Document => ({
  ...document,
  ...(document.pending === undefined
    ? {}
    : { pending: document.pending.filter(({ rule }) => rule === undefined) }),
  ...(document.rules === undefined
    ? {}
    : {
        rules: {
          ...Struct.omit(document.rules, ['began', 'relisting', 'listed']),
          waiting: [],
        },
      }),
});
