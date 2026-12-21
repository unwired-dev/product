import type { Translate } from '@private-email/localization';

import * as Arr from 'effect/Array';
import * as Clock from 'effect/Clock';
import * as Effect from 'effect/Effect';
import * as Option from 'effect/Option';
import * as Order from 'effect/Order';
import * as Random from 'effect/Random';
import * as Result from 'effect/Result';
import * as Schema from 'effect/Schema';
import * as Semaphore from 'effect/Semaphore';

import type { SlashTool } from './assistance.ts';
import type { DownloadProgress } from './attachment-downloads.ts';
import type {
  Draft,
  OutboxEntry,
  Recipient,
  Sent,
  Synced,
  SyncedAsset,
} from './draft-model.ts';
import type { DraftStorageFailure } from './draft-native.ts';
import type {
  DraftSyncOptions,
  NativeDraftSync,
  Pulled,
} from './draft-sync.ts';
import type { History } from './editor-history.ts';
import type {
  MailboxConnection,
  RegistrationSnapshot,
} from './registration-snapshot.ts';
import type { Registration } from './registration.ts';
import type {
  Asset,
  Block,
  BlockKind,
  Edit,
  Selection,
  SemanticDocument,
  TableDocument,
} from './semantic-document.ts';

import {
  rejectionCode,
  rejectionDiagnostic,
  runLogged,
} from './diagnostics.ts';
import {
  assetsOf,
  DraftSchema,
  ImportedSchema,
  OutboxEntrySchema,
  SentSchema,
  SignatureSchema,
  SyncedSchema,
  sameContent,
  sameDrafts,
  syncedAssets,
} from './draft-model.ts';
import {
  failureOf,
  malformed,
  native,
  ownerMismatch,
  report,
} from './draft-native.ts';
import {
  canRecord,
  createDraftSynchronizer,
  equivalentSynced,
  matchesPending,
  notifyRemoval,
  syncedDrafts,
  readRecords,
} from './draft-sync.ts';
import { withoutComments } from './message-body.ts';
import { defaultProfile, mailboxesOf } from './registration-snapshot.ts';
import { canOpenInbox } from './registration.ts';
import {
  blockKindAt,
  emptyDocument,
  clip,
  displayOf,
  imageCharacter,
  insertImage,
  marksAt,
  canonicalDocument,
  plainText,
  replaceSelection,
  SemanticDocumentSchema,
  setBlockKind,
  textOf,
  withImage,
  withText,
} from './semantic-document.ts';

export type {
  DeliveryProblem,
  Draft,
  OutboxEntry,
  Recipient,
  Response,
  SyncedAsset,
} from './draft-model.ts';
export type { NativeDraftSync } from './draft-sync.ts';
export { assetsOf, sameContent } from './draft-model.ts';
export type RecipientField = 'to' | 'cc' | 'bcc';

const DeliveryCleanupSchema = Schema.Struct({
  id: Schema.NonEmptyString,
  connection: Schema.NonEmptyString,
  address: Schema.NonEmptyString,
  messageId: Schema.NonEmptyString,
});
type DeliveryCleanup = typeof DeliveryCleanupSchema.Type;

const DraftDocumentSchema = Schema.Struct({
  version: Schema.Literal(1),
  drafts: Schema.Array(DraftSchema).check(
    Schema.makeFilter(
      (drafts) => new Set(drafts.map(({ id }) => id)).size === drafts.length,
    ),
  ),
  synced: Schema.optionalKey(Schema.Array(SyncedSchema)),
  // Messages sent on this device and not yet confirmed, and the latest confirmed ones.
  outbox: Schema.optionalKey(Schema.Array(OutboxEntrySchema)),
  sent: Schema.optionalKey(Schema.Array(SentSchema)),
  deliveryCleanup: Schema.optionalKey(Schema.Array(DeliveryCleanupSchema)),
});
const OpenedSchema = Schema.Struct({
  owner: Schema.NonEmptyString,
  revision: Schema.Int.check(Schema.isGreaterThanOrEqualTo(0)),
  document: Schema.NullOr(Schema.fromJsonString(DraftDocumentSchema)),
});
const CommittedSchema = Schema.Struct({
  owner: Schema.NonEmptyString,
  revision: Schema.Int.check(Schema.isGreaterThanOrEqualTo(1)),
});
const RecoveryOpenedSchema = Schema.Struct({
  owner: Schema.NonEmptyString,
  records: Schema.Array(
    Schema.Struct({ id: Schema.String, document: Schema.String }),
  ),
});
const RecordedSchema = Schema.Struct({ owner: Schema.NonEmptyString });
// A composer recovery record: the unsaved `version` and the stored version its edits started
// from, which a composer whose save is pending or failed leaves out.
const RecoverySchema = Schema.Struct({
  version: DraftSchema,
  base: Schema.optionalKey(DraftSchema),
});
export type Recovery = typeof RecoverySchema.Type;
const RecoveryRecordSchema = Schema.fromJsonString(RecoverySchema);
// A record written before #2332 holds only the unsaved version.
const recoveredRecord = Schema.decodeUnknownOption(
  Schema.fromJsonString(Schema.Union([RecoverySchema, DraftSchema])),
);

// Recipients ------------------------------------------------------------------------------------

// A pragmatic addr-spec: one @, a dotted domain, and no spaces, quotes, brackets or separators.
const addressPattern =
  /^[^\s@<>()[\]\\,;:"]+@(?:[A-Za-z0-9-]+\.)+[A-Za-z0-9-]{2,}$/u;
// A quoted or plain display name, then the address in angle brackets. Each part has one way to
// match, so an entry without angle brackets fails in linear time; a plain name keeps the space
// before the address, which is trimmed before unescaping (#3329).
const named =
  /^\s*(?!\s)(?:"(?<quoted>(?:\\.|[^"\\])*)"\s*|(?<plain>[^"<]*))<(?<address>[^<>]*)>\s*$/u;

// One entry as a recipient, or undefined when it is not a valid address.
const recipientOf = (entry: string): Recipient | undefined => {
  // Positional captures: Hermes leaves `groups` unset on some named-group results.
  const [, quoted, plain, bracketed] = named.exec(entry) ?? [];
  const address = (bracketed ?? entry).trim();
  if (!addressPattern.test(address)) {
    return undefined;
  }
  const name = (quoted ?? plain?.trimEnd() ?? '')
    .replaceAll(/\\(?<char>.)/gu, '$1')
    .trim();
  return name === '' ? { address } : { name, address };
};

// Entries end at a comma, semicolon or line break outside a quoted name or angle brackets.
const separators = new Set([',', ';', '\n']);
// fallow-ignore-next-line complexity -- One scan keeps separators inside quoted names and addresses.
const entriesOf = (text: string) => {
  const entries: string[] = [];
  let current = '';
  // Inside a quoted name or angle-bracketed address, which a separator never ends.
  let quote: '"' | '<' | undefined = undefined;
  let escaped = false;
  for (const ch of text) {
    if (quote === '"' && (escaped || ch === '\\')) {
      escaped = !escaped;
    } else if (quote === undefined && (ch === '"' || ch === '<')) {
      quote = ch;
    } else if ((quote === '"' && ch === '"') || (quote === '<' && ch === '>')) {
      quote = undefined;
    }
    if (quote === undefined && separators.has(ch)) {
      entries.push(current);
      current = '';
    } else {
      current += ch;
    }
  }
  return { entries, rest: current };
};

// A group's `Display Name:` before its first member, outside any quoted name or address.
const groupLabel = /^(?:"(?:\\.|[^"\\])*"\s*|[^"<>@:]*):/u;

// The valid addresses of a received address-list header, such as To or Reply-To. A group keeps its
// members without its display name; entries that are not an address are left out.
export const recipientsOf = (header: string): readonly Recipient[] => {
  const { entries, rest } = entriesOf(
    withoutComments(header.replaceAll(/\r\n(?=[ \t])/gu, ' '), ' '),
  );
  return [...entries, rest].flatMap((entry) => {
    const recipient = recipientOf(entry.trim().replace(groupLabel, ''));
    return recipient === undefined ? [] : [recipient];
  });
};

// The addresses received address-list headers name, each once without regard to case.
export const recipientAddresses = (headers: readonly string[]) =>
  Arr.dedupeWith(
    headers.flatMap(recipientsOf).map(({ address }) => address),
    (one, other) => one.toLowerCase() === other.toLowerCase(),
  );

// The first word of a display name: "Family, Given" gives the first word after the comma.
export const firstNameOf = (name: string) =>
  name
    .slice(name.indexOf(',') + 1)
    .split(/\s+/u)
    .find((word) => word !== '');

export const recipientLabel = ({ name, address }: Recipient) =>
  name === undefined ? address : `${name} <${address}>`;

// How a row names one role's recipients. With `bareTo`, a Draft addressed To alone shows its names
// without the role, as iPhone's Drafts screen does (#3957).
const groupOf = (t: Translate, draft: Draft, bareTo: boolean) =>
  bareTo && draft.cc.length === 0 && draft.bcc.length === 0
    ? (_field: 'to' | 'cc' | 'bcc', names: string) => names
    : (field: 'to' | 'cc' | 'bcc', names: string) =>
        t(`drafts.recipientGroups.${field}`, { recipients: names });

// The recipients of a Draft by role, as its list row shows and announces them: a Bcc-only Draft
// never reads as addressed To someone.
export const recipientSummary = (
  t: Translate,
  draft: Draft,
  {
    limit = 300,
    bareTo = false,
  }: Readonly<{ limit?: number; bareTo?: boolean }> = {},
) => {
  const groupNamed = groupOf(t, draft, bareTo);
  let summary = '';
  for (const field of ['to', 'cc', 'bcc'] as const) {
    const recipients = draft[field];
    let names = '';
    let combined = summary;
    for (const [index, { name, address }] of recipients.entries()) {
      names += `${index === 0 ? '' : ', '}${(name ?? address).slice(0, limit + 1)}`;
      const group = groupNamed(field, names);
      combined = summary === '' ? group : `${summary} · ${group}`;
      // A row shows one line: stop reading recipients once it is full.
      if (combined.length > limit) {
        return clip(combined, limit);
      }
    }
    summary = combined;
  }
  return summary === '' ? t('drafts.noRecipients') : summary;
};

// Two extra code units distinguish a full prefix even when its end splits an emoji.
export const draftSummary = (t: Translate, draft: Draft, bareTo = false) => {
  const subject = clip(draft.subject);
  const summary = recipientSummary(t, draft, { limit: 302, bareTo });
  const recipients = clip(summary);
  const from = clip(draft.from);
  return {
    subject: subject || t('drafts.noSubject'),
    recipients,
    from,
    shortened:
      subject.length < draft.subject.length ||
      recipients.length < summary.length ||
      from.length < draft.from.length,
  };
};

const rowLabel = (conflict: boolean, shortened: boolean) => {
  if (conflict) {
    return shortened
      ? 'drafts.conflictRowLabelShortened'
      : 'drafts.conflictRowLabel';
  }
  return shortened ? 'drafts.rowLabelShortened' : 'drafts.rowLabel';
};

// What VoiceOver hears for a Draft's row, wherever it is listed.
export const draftRowLabel = (t: Translate, draft: Draft) => {
  const { subject, recipients, from, shortened } = draftSummary(t, draft);
  return t(rowLabel(draft.conflict === true, shortened), {
    subject,
    recipients,
    from,
  });
};

export type RecipientNotice = 'invalid' | 'duplicate';

// The text still being typed in a recipient field.
export const entryOf = (draft: Draft, field: RecipientField) =>
  draft.entries?.[field] ?? '';

// The Draft keeping `text` as the field's unfinished entry; the same Draft when nothing changes.
const withEntry = (
  draft: Draft,
  field: RecipientField,
  text: string,
): Draft => {
  if (entryOf(draft, field) === text) {
    return draft;
  }
  const { entries: previous, ...rest } = draft;
  const { [field]: _replaced, ...others } = previous ?? {};
  const entries = text === '' ? others : { ...others, [field]: text };
  return Object.keys(entries).length === 0 ? rest : { ...rest, entries };
};

// Turns finished entries of a recipient field's text into recipients. With `all`, as when the
// field is left or Return is pressed, the unfinished entry is finished too. Invalid text stays in
// the field; an address already in To, Cc or Bcc is not added again.
export function addRecipients(
  draft: Draft,
  {
    field,
    text,
    all = false,
  }: Readonly<{ field: RecipientField; text: string; all?: boolean }>,
): Readonly<{ draft: Draft; text: string; notice?: RecipientNotice }> {
  const { entries, rest: unfinished } = entriesOf(text);
  // The entry still being typed, without the space that followed the last separator.
  const rest = entries.length === 0 ? unfinished : unfinished.trimStart();
  const pending = (all ? [...entries, rest] : entries).filter(
    (entry) => entry.trim() !== '',
  );
  const present = new Set(
    [...draft.to, ...draft.cc, ...draft.bcc].map(({ address }) =>
      address.toLowerCase(),
    ),
  );
  const added: Recipient[] = [];
  const invalid: string[] = [];
  let duplicate = false;
  for (const entry of pending) {
    const recipient = recipientOf(entry);
    if (recipient === undefined) {
      invalid.push(entry.trim());
    } else if (present.has(recipient.address.toLowerCase())) {
      duplicate = true;
    } else {
      present.add(recipient.address.toLowerCase());
      added.push(recipient);
    }
  }
  const unfinishedText = all ? '' : rest;
  // Invalid entries stay for correction, ahead of the entry still being typed.
  const kept =
    invalid.length === 0
      ? unfinishedText
      : [...invalid, unfinishedText].filter((entry) => entry !== '').join(', ');
  const notice = invalid.length > 0 ? 'invalid' : undefined;
  const reported = duplicate ? 'duplicate' : undefined;
  const shown = notice ?? reported;
  const withAdded =
    added.length === 0
      ? draft
      : { ...draft, [field]: [...draft[field], ...added] };
  return {
    draft: withEntry(withAdded, field, kept),
    text: kept,
    ...(shown === undefined ? {} : { notice: shown }),
  };
}

// The lowercase domain of an address.
export const recipientDomain = (address: string) =>
  address.slice(address.lastIndexOf('@') + 1).toLowerCase();

// The Draft's recipients at `domain`, compared without case, each with its field, in To, Cc and
// Bcc order.
export const domainRecipients = (draft: Draft, domain: string) => {
  const lowercase = domain.toLowerCase();
  return (['to', 'cc', 'bcc'] as const).flatMap((field) =>
    draft[field]
      .filter(({ address }) => recipientDomain(address) === lowercase)
      .map((recipient) => ({ field, recipient })),
  );
};

// The Draft without `removed` recipients, compared without case, in any field.
export const withoutRecipients = (
  draft: Draft,
  removed: readonly Recipient[],
): Draft => {
  const addresses = new Set(
    removed.map(({ address }) => address.toLowerCase()),
  );
  const kept = (recipients: readonly Recipient[]) =>
    recipients.filter(({ address }) => !addresses.has(address.toLowerCase()));
  return {
    ...draft,
    to: kept(draft.to),
    cc: kept(draft.cc),
    bcc: kept(draft.bcc),
  };
};

const percentDecoded = (value: string) => {
  try {
    return decodeURIComponent(value);
  } catch {
    return undefined;
  }
};

const lineParagraph = (line: string): Block => ({
  kind: 'paragraph',
  spans: line === '' ? [] : [{ text: line }],
});

// `draft` holding a `mailto:` link's (RFC 6068) recipients, subject and body, or undefined when
// `link` is no mailto link. Only to, cc, bcc, subject and body are read: other fields, such as
// from or in-reply-to, would choose the sender or the answered message. A value that does not
// decode is left out, and recipients are added as typed ones are: invalid text stays in its field.
export function withMailLink(draft: Draft, link: string): Draft | undefined {
  // Positional captures: Hermes leaves `groups` unset on some named-group results.
  const [, path, query = ''] =
    /^mailto:(?<path>[^?#]*)(?:\?(?<query>[^#]*))?/iu.exec(link) ?? [];
  if (path === undefined) {
    return undefined;
  }
  // Each path address decodes on its own, so one that does not decode leaves out only itself.
  const addresses = path.split(',').map((address) => `to=${address}`);
  const fields = [...addresses, ...query.split('&')].flatMap((field) => {
    const [name = '', ...value] = field.split('=');
    const key = percentDecoded(name)?.toLowerCase();
    const text = percentDecoded(value.join('='));
    return key === undefined || text === undefined ? [] : [{ key, text }];
  });
  const valuesOf = (key: string) =>
    fields.filter((field) => field.key === key).map(({ text }) => text);
  let filled = draft;
  for (const field of ['to', 'cc', 'bcc'] as const) {
    const text = valuesOf(field).join(', ');
    filled = addRecipients(filled, { field, text, all: true }).draft;
  }
  const [subject = draft.subject] = valuesOf('subject');
  filled = {
    ...filled,
    subject: subject.replaceAll(/[\r\n\u2028\u2029]+/gu, ' '),
  };
  const [body] = valuesOf('body');
  if (body === undefined) {
    return filled;
  }
  const [first = '', ...rest] = body
    .replaceAll(imageCharacter, '')
    .split(/\r\n|[\r\n]/u);
  return {
    ...filled,
    body: [lineParagraph(first), ...rest.map(lineParagraph)],
  };
}

// A correspondent as a recipient, named unless the name only repeats the address.
const correspondentOf = ({
  sender,
  address,
}: Readonly<{ sender: string; address: string }>): Recipient => {
  const name = sender.trim();
  return name === '' || name.toLowerCase() === address.toLowerCase()
    ? { address }
    : { name, address };
};

const startsWith =
  (query: string) =>
  ({ name = '', address }: Recipient) =>
    [address, name, ...name.split(/\s+/u)].some((word) =>
      word.toLowerCase().startsWith(query),
    );

const addressesOf = (draft: Draft) =>
  [...draft.to, ...draft.cc, ...draft.bcc].map(({ address }) => address);

// The options with the Draft's own recipients left out.
const withoutDraft = (
  draft: Draft,
  { excluded = [], ...options }: SuggestionOptions,
): SuggestionOptions => ({
  ...options,
  excluded: [...addressesOf(draft), ...excluded],
});

// Up to `limit` Recipient Suggestions for the field's unfinished entry, none while it is empty.
export function recipientSuggestions(
  draft: Draft,
  field: RecipientField,
  options: SuggestionOptions,
): readonly Recipient[] {
  const query = entriesOf(entryOf(draft, field)).rest.trim().toLowerCase();
  return query === ''
    ? []
    : suggestionsFor(query, withoutDraft(draft, options));
}

type SuggestionOptions = Readonly<{
  correspondents: Iterable<Readonly<{ sender: string; address: string }>>;
  excluded?: Iterable<string>;
  limit?: number;
}>;

// Up to `limit` correspondents, given newest first, whose address, name or a word of it starts
// with the lowercase `query`: each address once, under its newest name, leaving out `excluded`
// addresses. An empty query matches every one.
function suggestionsFor(
  query: string,
  { correspondents, excluded = [], limit = 3 }: SuggestionOptions,
): readonly Recipient[] {
  const matches = startsWith(query);
  const seen = new Set([...excluded].map((address) => address.toLowerCase()));
  const found: Recipient[] = [];
  for (const correspondent of correspondents) {
    if (found.length === limit) {
      break;
    }
    const key = correspondent.address.toLowerCase();
    if (!seen.has(key) && addressPattern.test(correspondent.address)) {
      seen.add(key);
      const recipient = correspondentOf(correspondent);
      if (matches(recipient)) {
        found.push(recipient);
      }
    }
  }
  return found;
}

// The Draft with an accepted suggestion in place of the field's unfinished entry, unless the
// Draft already has its address; invalid entries typed before it stay for correction.
export function acceptRecipient(
  draft: Draft,
  field: RecipientField,
  recipient: Recipient,
): Draft {
  const { entries } = entriesOf(entryOf(draft, field));
  const kept = entries
    .map((entry) => entry.trim())
    .filter((entry) => entry !== '')
    .join(', ');
  const address = recipient.address.toLowerCase();
  const present = [...draft.to, ...draft.cc, ...draft.bcc].some(
    (each) => each.address.toLowerCase() === address,
  );
  return withEntry(
    present ? draft : { ...draft, [field]: [...draft[field], recipient] },
    field,
    kept,
  );
}

// Body Recipient Shortcut ----------------------------------------------------------------------

// An @ typed in the authored body and the text after it up to the caret.
export type BodyRecipientQuery = Readonly<{
  // Display offsets of the @ and of the caret.
  start: number;
  end: number;
  // The text after the @.
  text: string;
}>;

// The query at a caret: an @ at a paragraph start or after whitespace, then text without
// whitespace, such as an address, outside code. An @ inside an email address or a word starts none.
export function bodyRecipientQuery(
  body: SemanticDocument,
  selection: Selection,
): BodyRecipientQuery | undefined {
  if (selection.start !== selection.end) {
    return undefined;
  }
  const { lines, text } = displayOf(body);
  const typed = /(?:^|\s)@(?<typed>\S*)$/u.exec(text.slice(0, selection.end))
    ?.groups?.typed;
  if (typed === undefined) {
    return undefined;
  }
  const start = selection.end - typed.length - 1;
  const line = lines[text.slice(0, start).split('\n').length - 1];
  const at = { start: start + 1, end: start + 1 };
  return line?.kind === 'code' || marksAt(body, at).includes('code')
    ? undefined
    : { start, end: selection.end, text: typed };
}

// Whether the authored body holds only the query and whitespace. The signature and quoted
// history are kept apart from it; text, inline images and tables are content.
export const onlyQueryIn = (body: TableDocument, query: BodyRecipientQuery) =>
  body.every((part) => part.kind !== 'table') &&
  textOf(body)
    .flatMap(({ spans }) => spans.map(({ text }) => text))
    .join('')
    .trim() === `@${query.text}`;

// Up to four people for the query, as the To field matches them: recent `correspondents`, newest
// first, then people already on the Draft, and for typed text the `contacts` left over, one row
// kept for them. People already on the Draft stay listed, also when only their Contacts name
// matches, so the menu can show their role.
export function bodySuggestionSections(
  draft: Draft,
  query: BodyRecipientQuery,
  {
    correspondents,
    contacts,
    excluded = [],
  }: Readonly<{
    correspondents: Iterable<Readonly<{ sender: string; address: string }>>;
    contacts: Iterable<Readonly<{ sender: string; address: string }>>;
    excluded?: Iterable<string>;
  }>,
) {
  const typed = query.text.toLowerCase();
  const sent = [...correspondents];
  // A Mail Profile address someone put on the Draft, such as a self-Bcc, is listed too.
  const onDraft = new Set(addressesOf(draft).map((each) => each.toLowerCase()));
  const kept = [...excluded].filter(
    (address) => !onDraft.has(address.toLowerCase()),
  );
  const others = suggestionsFor(typed, {
    correspondents: sent,
    excluded: [...kept, ...onDraft],
    limit: 4,
  });
  // Then people already on the Draft, once each, under their newest recent name, else the name
  // the Draft gives them, matched by either.
  const people = [...draft.to, ...draft.cc, ...draft.bcc];
  const present = people.flatMap((person, index) => {
    const address = person.address.toLowerCase();
    const sameAs = (each: Recipient) => each.address.toLowerCase() === address;
    if (people.findIndex(sameAs) !== index) {
      return [];
    }
    const same = people.filter(sameAs);
    const sentAs = sent
      .filter((each) => each.address.toLowerCase() === address)
      .map(({ sender }) =>
        correspondentOf({ sender, address: person.address }),
      );
    const shown = sentAs.find(({ name }) => name !== undefined) ?? person;
    return [...same, ...sentAs].some(startsWith(typed)) ? [shown] : [];
  });
  const recent = [...others, ...present].slice(0, 4);
  const matched =
    typed === ''
      ? []
      : suggestionsFor(typed, {
          correspondents: contacts,
          excluded: [...kept, ...recent.map(({ address }) => address)],
          limit: 4,
        });
  const shown = recent.slice(0, matched.length === 0 ? 4 : 3);
  return {
    query,
    recent: shown,
    contacts: matched.slice(0, 4 - shown.length),
  };
}

// The field that already holds the address, if any.
export const recipientRole = (
  draft: Draft,
  address: string,
): RecipientField | undefined =>
  (['to', 'cc', 'bcc'] as const).find((field) =>
    draft[field].some(
      (each) => each.address.toLowerCase() === address.toLowerCase(),
    ),
  );

// Slash Command Menu ----------------------------------------------------------------------------

// A / typed as the first non-whitespace character of a body block outside code, and the text after
// it up to the caret, in display offsets as a Body Recipient query has them.
export function slashQuery(
  body: SemanticDocument,
  selection: Selection,
): BodyRecipientQuery | undefined {
  if (selection.start !== selection.end) {
    return undefined;
  }
  const { lines, text } = displayOf(body);
  const before = text.slice(0, selection.end);
  const lineStart = before.lastIndexOf('\n') + 1;
  const line = lines[before.slice(0, lineStart).split('\n').length - 1];
  if (line === undefined || line.kind === 'code') {
    return undefined;
  }
  const typed = /^\s*\/(?<typed>.*)$/u.exec(
    before.slice(lineStart + line.marker.length),
  )?.groups?.typed;
  if (typed === undefined) {
    return undefined;
  }
  const start = selection.end - typed.length - 1;
  return marksAt(body, { start: start + 1, end: start + 1 }).includes('code')
    ? undefined
    : { start, end: selection.end, text: typed };
}

// The Basic Blocks the menu offers, in its order.
const slashBlockKinds: readonly BlockKind[] = [
  'paragraph',
  'heading1',
  'heading2',
  'heading3',
  'bulleted',
  'numbered',
  'quote',
  'code',
];

// The Insert commands the menu offers after the Basic Blocks, in its order.
export const slashInserts = ['attachFile', 'insertImage'] as const;
export type SlashInsert = (typeof slashInserts)[number];
// A row of the menu: a Basic Block, an Insert command or a writing tool.
export type SlashCommand = BlockKind | SlashInsert | SlashTool;

// The commands, Basic Blocks, Insert, then the writing `tools` that apply, whose title, or a word of
// it, starts with the typed text, ignoring case.
export function slashCommands(
  typed: string,
  titleOf: (command: SlashCommand) => string,
  tools: readonly SlashTool[] = [],
): readonly SlashCommand[] {
  const wanted = typed.trimStart().toLocaleLowerCase();
  return [...slashBlockKinds, ...slashInserts, ...tools].filter((command) => {
    const title = titleOf(command).toLocaleLowerCase();
    return title
      .split(' ')
      .some((_, index, words) =>
        words.slice(index).join(' ').startsWith(wanted),
      );
  });
}

// The slash query removed and the caret's block set to `kind`, as one edit; a block that is
// already `kind` keeps it.
export function applySlashBlock(
  body: SemanticDocument,
  query: BodyRecipientQuery,
  kind: BlockKind,
): Edit {
  const removed = replaceSelection(body, query, '');
  const at = removed.selection ?? { start: query.start, end: query.start };
  return blockKindAt(removed.document, at.start) === kind
    ? removed
    : setBlockKind(removed.document, at, kind);
}

// The name a greeting uses: the given name Apple Contacts records for the address, otherwise the
// display name; none for an unnamed person. Never derived from the address.
export function greetingName(
  { name, address }: Recipient,
  contacts: Iterable<Readonly<{ address: string; given?: string }>>,
): string | undefined {
  const key = address.toLowerCase();
  for (const contact of contacts) {
    const given = contact.given?.trim() ?? '';
    if (given !== '' && contact.address.toLowerCase() === key) {
      return given;
    }
  }
  return name;
}

// The query replaced, with the person added to To unless the Draft already has the address, as
// one edit: in an otherwise empty body by the greeting, an empty paragraph and the caret, and in
// written text by the `name` alone (the greetingName, else the address).
export function addBodyRecipient(
  draft: Draft,
  {
    query,
    recipient,
    greeting,
    name,
  }: Readonly<{
    query: BodyRecipientQuery;
    recipient: Recipient;
    greeting: string;
    name: string;
  }>,
): Readonly<{ draft: Draft; selection: Selection }> {
  const body = textOf(draft.body);
  const edit = replaceSelection(
    body,
    query,
    onlyQueryIn(draft.body, query) ? `${greeting}\n\n` : name,
  );
  const present = recipientRole(draft, recipient.address) !== undefined;
  return {
    draft: {
      ...draft,
      body: withText(draft.body, edit.document),
      to: present ? draft.to : [...draft.to, recipient],
    },
    selection: edit.selection ?? { start: query.start, end: query.start },
  };
}

// Sending identity ------------------------------------------------------------------------------

// The Draft's sending connection on this device: usable, waiting for Gmail or Microsoft
// authorization, an IMAP connection waiting for its password or for sending to be set up, or
// removed or renamed. Only a usable connection can be chosen as the sender.
export type SendingState =
  | 'available'
  | 'authorization'
  | 'password'
  | 'removed'
  | 'renamed';

export const sendingStateOf = (
  draft: Pick<Draft, 'connection' | 'from'>,
  mailboxes: readonly MailboxConnection[],
): SendingState => {
  const connection = mailboxes.find(({ id }) => id === draft.connection);
  if (connection === undefined) {
    return 'removed';
  }
  if (
    connection.provider === 'imap' &&
    (connection.state === 'authorization' || connection.smtp === undefined)
  ) {
    return 'password';
  }
  if (connection.state === 'authorization') {
    return 'authorization';
  }
  return connection.address.toLowerCase() === draft.from.toLowerCase()
    ? 'available'
    : 'renamed';
};

// The Draft sending from `mailbox` instead, as the person chose.
export const withSender = (
  draft: Draft,
  mailbox: Pick<MailboxConnection, 'id' | 'address'>,
): Draft => ({ ...draft, connection: mailbox.id, from: mailbox.address });

const identitySignature = (
  identity: Pick<MailboxConnection, 'signature' | 'signatureUnreadable'>,
): Pick<Draft, 'signature' | 'signaturePending' | 'signatureEdit'> => ({
  ...(identity.signature === undefined
    ? {}
    : { signature: identity.signature }),
  ...(identity.signatureUnreadable && !identity.signature
    ? { signaturePending: true }
    : {}),
  signatureEdit: 'unedited',
});

// The Draft with `identity`'s signature, or without one when it has none, counted as unedited: a
// new Draft's, or the one Replace Signature, Remove Signature or Try Again puts in.
export const withIdentitySignature = (
  draft: Draft,
  identity: Pick<MailboxConnection, 'signature' | 'signatureUnreadable'>,
): Draft => {
  const { signature: _, signaturePending: _pending, ...unsigned } = draft;
  return { ...unsigned, ...identitySignature(identity) };
};

// The Draft sending from `mailbox` instead, with its signature following From: an unedited one
// becomes the new identity's, or goes when it has none; one the person edited, or one not known to
// be unedited, stays. Choosing the current sender again changes nothing.
export const withSignedSender = (
  draft: Draft,
  mailbox: Pick<
    MailboxConnection,
    'id' | 'address' | 'signature' | 'signatureUnreadable'
  >,
): Draft => {
  if (draft.connection === mailbox.id && draft.from === mailbox.address) {
    return draft;
  }
  const sending = withSender(draft, mailbox);
  return draft.signatureEdit === 'unedited'
    ? withIdentitySignature(sending, mailbox)
    : sending;
};

const equivalentDocument = Schema.toEquivalence(SemanticDocumentSchema);
const sameSignature = (
  left: SemanticDocument | undefined,
  right: SemanticDocument | undefined,
) =>
  left === undefined || right === undefined
    ? left === right
    : equivalentDocument(canonicalDocument(left), canonicalDocument(right));

// What changing From to `identity` offers for a signature the person edited in `draft`, or one not
// known to be unedited: putting in the identity's signature, or removing the Draft's when the
// identity has none. Nothing once
// they kept it, for an unedited signature, which the change swaps, when the identity's signature
// cannot be read, or when nothing would change.
export const signatureChoice = (
  draft: Draft,
  identity: Pick<MailboxConnection, 'signature' | 'signatureUnreadable'>,
): 'replace' | 'remove' | undefined => {
  if (
    draft.signatureEdit === 'unedited' ||
    draft.signatureEdit === 'kept' ||
    identity.signatureUnreadable === true ||
    sameSignature(draft.signature, identity.signature)
  ) {
    return undefined;
  }
  return identity.signature === undefined ? 'remove' : 'replace';
};

const isSignature = Schema.is(SignatureSchema);

// The Draft with its signature as the person edited it; deleting all its text removes it. Undefined
// for an edit a signature cannot hold, such as an Inline Image.
export const withEditedSignature = (
  draft: Draft,
  signature: SemanticDocument,
): Draft | undefined => {
  if (!isSignature(signature)) {
    return undefined;
  }
  const kept = /\S/u.test(plainText(signature));
  const { signature: _, signaturePending: _pending, ...unsigned } = draft;
  return {
    ...unsigned,
    ...(kept ? { signature } : {}),
    signatureEdit: draft.signatureEdit === 'kept' ? 'kept' : 'edited',
  };
};

// Keep Edited Signature: later From changes keep the edited signature without asking.
export const keepSignature = (draft: Draft): Draft =>
  draft.signatureEdit === 'unedited'
    ? draft
    : { ...draft, signatureEdit: 'kept' };

// Whether `draft` would hold its identity's signature had it read: it has none, and the person
// neither deleted one nor kept one here. A Draft saved before the record counts too.
const awaitsSignature = (draft: Draft) =>
  draft.signature === undefined &&
  (draft.signatureEdit === undefined || draft.signatureEdit === 'unedited');

// Whether Try Again would add `draft`'s identity signature: it awaits one, or From just changed to
// `offered` and the Draft has none, even after its own was deleted, unless the person kept it so.
export const wantsSignature = (draft: Draft, offered: string | undefined) =>
  awaitsSignature(draft) ||
  (offered === draft.connection &&
    draft.signature === undefined &&
    draft.signatureEdit !== 'kept');

// What a composer's signature area shows for `draft` from `identity`: the banner choice after a
// From change to `offered`, whether the signature could not be read, and whether anything shows.
export const signatureArea = (
  draft: Draft,
  identity: MailboxConnection | undefined,
  offered: string | undefined,
) => {
  const choice =
    offered === draft.connection && identity !== undefined
      ? signatureChoice(draft, identity)
      : undefined;
  const unread =
    identity?.signatureUnreadable === true && wantsSignature(draft, offered);
  return {
    choice,
    unread,
    shown: draft.signature !== undefined || choice !== undefined || unread,
  };
};

// The connection whose banner the From change to `mailbox` that made `draft` raises: its signature
// choice, or the warning when that signature cannot be read and the Draft has none.
export const signatureOffer = (
  draft: Draft,
  mailbox: Pick<MailboxConnection, 'id' | 'signature' | 'signatureUnreadable'>,
) =>
  signatureChoice(draft, mailbox) !== undefined ||
  (mailbox.signatureUnreadable === true && draft.signature === undefined)
    ? mailbox.id
    : undefined;

// The signature banner each Draft in an editor's history shows: the connection a From change offered
// its signature for, from `opening` on.
export const signatureOffers = (opening: Draft) => {
  const offers = new WeakMap<Draft, string | undefined>([[opening, undefined]]);
  // `to`, remade from `from`, shows the same banner.
  const carry = (from: Draft | undefined, to: Draft) => {
    if (from !== undefined && !offers.has(to) && offers.has(from)) {
      offers.set(to, offers.get(from));
    }
    return to;
  };
  return {
    has: (draft: Draft) => offers.has(draft),
    get: (draft: Draft) => offers.get(draft),
    set: (draft: Draft, offer: string | undefined) => {
      offers.set(draft, offer);
    },
    // A confirmed absence settles a lookup, not a user edit. Undo and Redo must
    // retain their steps without reviving that lookup for the same sender.
    confirmAbsent: (history: History<Draft>): History<Draft> => {
      const { connection, from } = history.present;
      const settle = (draft: Draft) => {
        if (
          !draft.signaturePending ||
          draft.connection !== connection ||
          draft.from !== from
        ) {
          return draft;
        }
        const { signaturePending: _, ...settled } = draft;
        offers.set(settled, undefined);
        return settled;
      };
      return {
        ...history,
        past: history.past.map(settle),
        present: settle(history.present),
        future: history.future.map(settle),
      };
    },
    carry,
    // Carries the banners from `previous` into `next`. A history remade in place, by a rebind or an
    // import, has only new Drafts, each where the one it remade stood, and keeps their banners. A
    // full history that records a step keeps its length but holds Drafts it already had. An edit's
    // Draft keeps the banner of the one it followed.
    follow: (previous: History<Draft>, next: History<Draft>) => {
      const { past, present, future } = next;
      if (
        past.length === previous.past.length &&
        future.length === previous.future.length &&
        ![...past, ...future].some((each) => offers.has(each))
      ) {
        for (const [index, each] of past.entries()) {
          carry(previous.past[index], each);
        }
        for (const [index, each] of future.entries()) {
          carry(previous.future[index], each);
        }
      }
      carry(previous.present, present);
    },
  };
};

// The provider thread a reply joins: only while it sends from the mailbox that received the
// message, as a thread belongs to that mailbox. From any other sender, or for IMAP, which has no
// thread, it keeps only its threading headers.
export const threadOf = ({ connection, response }: Draft) => {
  const thread =
    response !== undefined && 'thread' in response
      ? response.thread
      : undefined;
  return thread?.connection === connection ? thread.id : undefined;
};

// The Mail Profile owning `connection`, and so every Draft and Outbox entry sending from it.
// shortcut: Draft records and the unified Inbox carry no Profile, so no connection, or one no
// longer listed on this device, falls back to the Default Profile, the only one that exists;
// #647 synchronizes Profile assignment and Mail Profile Windows.
export const profileOf = (
  connection: string | undefined,
  mailboxes: ReadonlyArray<Pick<MailboxConnection, 'id' | 'profile'>>,
) => mailboxes.find(({ id }) => id === connection)?.profile ?? defaultProfile;

// A window presents only its Profile's Drafts and Outbox; previews have no account mailboxes.
export function profileDrafts<O extends Readonly<{ draft: Draft }>>({
  drafts,
  outbox,
  account,
  profile,
}: Readonly<{
  drafts: readonly Draft[];
  outbox: readonly O[];
  account:
    | Readonly<{
        mailboxes: ReadonlyArray<Pick<MailboxConnection, 'id' | 'profile'>>;
      }>
    | undefined;
  profile: string;
}>) {
  const owned = ({ connection }: Draft) =>
    account === undefined ||
    profileOf(connection, account.mailboxes) === profile;
  return {
    drafts: drafts.filter(owned),
    outbox: outbox.filter(({ draft }) => owned(draft)),
  };
}

// The connections a Draft in `profile` may send from: that Mail Profile's connections whose access
// is usable on this device. A Draft never sends from another Profile's connection; Gmail and
// Microsoft connections send, and IMAP connections with verified SMTP.
export const sendingMailboxes = (
  mailboxes: readonly MailboxConnection[],
  profile: string,
) =>
  mailboxes.filter(
    (mailbox) =>
      mailbox.profile === profile &&
      mailbox.state !== 'authorization' &&
      (mailbox.provider !== 'imap' || mailbox.smtp !== undefined),
  );

// The connection a new message in `profile` starts from: `preferred` when it can send, otherwise
// the Profile's Default Sending Identity, even one that cannot send on this device, since no other
// identity silently stands in for it; without a default, the first connection that can send.
export const newMessageSender = (
  mailboxes: readonly MailboxConnection[],
  profile: string,
  preferred?: string,
) => {
  const senders = sendingMailboxes(mailboxes, profile);
  return (
    senders.find(({ id }) => id === preferred) ??
    mailboxes.find(
      (mailbox) => mailbox.profile === profile && mailbox.sendingDefault,
    ) ??
    senders[0]
  );
};

// Files and images ------------------------------------------------------------------------------

// The largest file a Draft accepts, as for received attachments.
export { assetLimit } from './draft-model.ts';
// The most files one pick, paste or drop adds, so a huge selection never floods the composer.
export const pickLimit = 20;

// Assets that must not be sent: imports still running, interrupted, cancelled or failed.
export const unsendableAssets = (draft: Draft) =>
  assetsOf(draft).filter(({ state }) => state !== 'complete');

// A file still being added, of the imports `running` now; while one is, Send waits.
export const addingAsset = (draft: Draft, running: ReadonlySet<string>) =>
  unsendableAssets(draft).find(
    ({ state, id }) => state === 'importing' && running.has(id),
  );

// Each file once, though an Inline Image can appear more than once.
const distinctAssets = (assets: readonly Asset[]) => [
  ...new Map(assets.map((asset) => [asset.id, asset])).values(),
];

// Each file and its state, to tell whether the Draft's files changed.
export const assetStates = (draft: Draft) =>
  distinctAssets(assetsOf(draft))
    .map(({ id, state }) => `${id}:${state}`)
    .join(',');

// Why a file was not added, as Send's question names it.
const leftOutReason = (asset: Asset) => {
  if (asset.state === 'importing') {
    return 'interrupted';
  }
  if (asset.state === 'cancelled') {
    return 'cancelled';
  }
  if (asset.state === 'failed' && asset.reason === 'too-large') {
    return 'tooLarge';
  }
  return asset.state === 'failed' && asset.notDownloaded === true
    ? 'notDownloaded'
    : 'notAdded';
};

// What Send asks before leaving out the files that were not added, though not one still being
// added (`running`), naming each and why and how many other files will be sent; undefined when no
// file would be left out. `ids` are the files Send Without Them removes.
export const leftOutQuestion = (
  t: Translate,
  draft: Draft,
  running: ReadonlySet<string>,
) => {
  const leftOut = distinctAssets(
    unsendableAssets(draft).filter(
      ({ state, id }) => state !== 'importing' || !running.has(id),
    ),
  );
  if (leftOut.length === 0) {
    return undefined;
  }
  const others = distinctAssets(assetsOf(draft)).length - leftOut.length;
  const reasons = leftOut.map((asset) =>
    t(`drafts.leftOut.${leftOutReason(asset)}`, { name: asset.name }),
  );
  const last = reasons.pop() ?? '';
  const files =
    reasons.length === 0
      ? last
      : t('drafts.leftOut.list', { items: reasons.join(', '), last });
  return {
    ids: leftOut.map(({ id }) => id),
    title: t('drafts.leftOut.title', { count: leftOut.length }),
    detail: `${files}. ${
      others === 0
        ? t('drafts.leftOut.none')
        : t('drafts.leftOut.others', { count: others })
    }`,
    send: t('drafts.leftOut.send', { count: leftOut.length }),
    keepEditing: t('drafts.leftOut.keepEditing'),
  };
};

// The Draft with asset `id` replaced, wherever it is; the same Draft when it has none.
export const withAsset = (
  draft: Draft,
  id: string,
  next: (asset: Asset) => Asset,
): Draft => {
  const { attachments, quoted } = draft;
  const attached = attachments?.some((asset) => asset.id === id) === true;
  const body = withText(draft.body, withImage(textOf(draft.body), id, next));
  const quotedNext =
    quoted === undefined ? undefined : withImage(quoted, id, next);
  if (!attached && body === draft.body && quotedNext === quoted) {
    return draft;
  }
  return {
    ...draft,
    body,
    ...(quotedNext === undefined ? {} : { quoted: quotedNext }),
    ...(attachments === undefined || !attached
      ? {}
      : {
          attachments: attachments.map((asset) =>
            asset.id === id ? next(asset) : asset,
          ),
        }),
  };
};

// Where an asset's bytes come from: a picked or dropped file, pasted data as a `data:` URL, or a
// Downloaded Attachment, read through its own mailbox generation. A Draft keeps only the bytes.
export type AssetSource =
  | Readonly<{ kind: 'file' | 'data'; uri: string }>
  // A picked file over the per-file limit, which native code did not copy.
  | Readonly<{ kind: 'oversized' }>
  // A forwarded attachment that could not be downloaded.
  | Readonly<{ kind: 'unavailable' }>
  | Readonly<{
      kind: 'received';
      mailbox: Readonly<{
        connection: string;
        address: string;
        generation: string;
      }>;
      file: string;
    }>;
// Downloads a received attachment again for Try Again, never rejecting: an attachment it cannot
// download is `unavailable`. Its file stays on the device until `release`. `progress` hears the
// bytes received so far of the file's listed size.
export type Download = (
  progress?: DownloadProgress,
) => Promise<Readonly<{ source: AssetSource; release: () => void }>>;
export type PickedFile = Readonly<{
  name: string;
  type: string;
  source: AssetSource;
  // Given for a forwarded attachment, which Try Again downloads again.
  download?: Download | undefined;
  // Releases the caller's hold on a received file once it is added, or can no longer be.
  release?: (() => void) | undefined;
  // Given by a client that offers Try Again, which keeps a failed file's copy for it.
  keep?: boolean | undefined;
}>;
// Photos and files from the system pickers, images on the pasteboard, or, on Mac, files just
// dropped on the Draft editor page.
export type PickSource = 'photos' | 'files' | 'paste' | 'drop';

// What a complete asset's bytes are on this device when read back: an image to show, bytes that
// verified without being shown, or why they are unavailable.
export type AssetPreview =
  // `dimensions`: the full image's pixel size after its orientation, when it states one.
  | Readonly<{
      kind: 'ready';
      uri: string;
      dimensions?: Readonly<{ width: number; height: number }>;
    }>
  | Readonly<{
      // 'incomplete': another device synchronized the Draft, and this one cannot download its
      // bytes yet.
      kind: 'verified' | 'missing' | 'incomplete' | 'damaged' | 'locked';
    }>;

const PickedSchema = Schema.Array(
  Schema.Union([
    Schema.Struct({
      uri: Schema.NonEmptyString,
      name: Schema.String,
      type: Schema.String,
    }),
    // Over the per-file limit: listed so it shows as too large, with no app-owned staging copy.
    Schema.Struct({
      name: Schema.String,
      type: Schema.String,
      oversized: Schema.Literal('true'),
    }),
  ]),
);
const PixelsSchema = Schema.Int.check(Schema.isGreaterThan(0));
const PreviewSchema = Schema.Struct({
  uri: Schema.NullOr(Schema.NonEmptyString),
  width: Schema.optionalKey(PixelsSchema),
  height: Schema.optionalKey(PixelsSchema),
});
const VerificationSchema = Schema.Struct({
  uri: Schema.optionalKey(Schema.NonEmptyString),
});

// A signature alone is not content.
export const isEmptyDraft = (draft: Draft) =>
  (draft.attachments?.length ?? 0) === 0 &&
  draft.quoted === undefined &&
  draft.to.length + draft.cc.length + draft.bcc.length === 0 &&
  draft.entries === undefined &&
  !/\S/u.test(draft.subject) &&
  // Stops at the first non-whitespace character rather than joining the whole body.
  draft.body.every(
    (part) =>
      part.kind !== 'table' &&
      part.spans.every(({ text }) => !/\S/u.test(text)),
  );

// How an asset fails without native code reading anything, for a source it could not copy.
const unreadable = (source: AssetSource) => {
  if (source.kind === 'oversized') {
    return { reason: 'too-large' } as const;
  }
  return source.kind === 'unavailable'
    ? ({ notDownloaded: true } as const)
    : undefined;
};

// Why an import failed, when it is known.
const failedFields = (source: AssetSource, code: string | undefined) => {
  if (code === 'too-large') {
    return { reason: 'too-large' } as const;
  }
  return source.kind === 'received' && code === 'attachment-missing'
    ? ({ notDownloaded: true } as const)
    : {};
};

// Sources a failed import can read again, for a client that offers Try Again (`keep`): a
// Downloaded Attachment still on this device, a picked or dropped file, which native code keeps
// while the import can be retried, or pasted bytes.
const retryable = (
  source: AssetSource,
  code: string | undefined,
  keep: boolean,
) =>
  keep &&
  (source.kind === 'received'
    ? code !== 'attachment-missing'
    : source.kind === 'file' || source.kind === 'data');

// An asset that went back from failed to importing, as Try Again turns it.
const reimporting = (asset: Asset): Asset =>
  asset.state === 'failed'
    ? { id: asset.id, name: asset.name, type: asset.type, state: 'importing' }
    : asset;

// An asset still importing becomes `next`; one cancelled or removed meanwhile is left alone.
const finished =
  (next: (asset: Asset) => Asset) =>
  (asset: Asset): Asset =>
    asset.state === 'importing' ? next(asset) : asset;

// A new asset for a file, importing until its bytes are stored. Its identifier is random
// lowercase letters and digits, as native Draft storage names asset files.
const prepare = ({ name, type }: Pick<PickedFile, 'name' | 'type'>): Asset => {
  let id = '';
  while (id.length < 24) {
    id += Math.random().toString(36).slice(2);
  }
  return {
    id: id.slice(0, 24),
    name: name.trim() === '' ? 'attachment' : name.trim(),
    type,
    state: 'importing',
  };
};

// Host editors record this prepared edit in their own history, then start its imports.
export const prepareFiles = (
  draft: Draft,
  {
    selection,
    files,
    inline,
  }: Readonly<{
    selection: Selection;
    files: readonly PickedFile[];
    inline: boolean;
  }>,
) => {
  const imports = files.map((file) => ({ file, asset: prepare(file) }));
  const inlined = imports.filter(
    ({ file }) => inline && file.type.startsWith('image/'),
  );
  const attached = imports.filter((each) => !inlined.includes(each));
  let body = textOf(draft.body);
  let at = selection;
  for (const { asset } of inlined) {
    const result = insertImage(body, at, asset);
    body = result.document;
    at = result.selection ?? at;
  }
  return {
    draft: {
      ...draft,
      body: withText(draft.body, body),
      ...(attached.length === 0
        ? {}
        : {
            attachments: [
              ...(draft.attachments ?? []),
              ...attached.map(({ asset }) => asset),
            ],
          }),
    },
    selection: inlined.length > 0 ? at : undefined,
    imports,
  };
};

// The newest edits first; equal times keep the identifier order, so the list is stable.
const draftOrder: Order.Order<Draft> = Order.combine(
  Order.flip(Order.mapInput(Order.Number, ({ updatedAt }: Draft) => updatedAt)),
  Order.mapInput(Order.String, ({ id }: Draft) => id),
);

// A copy names the version it copies, so its editors can follow it. A copy of a long chain of copies
// restarts from the original Draft, keeping identifiers within the native bridge's 200 characters.
const copyBase = (id: string) =>
  id.length > 100 ? (id.split('-conflict-')[0] ?? id) : id;

// A conflicting version of a Draft, kept beside the stored one under a new identifier.
const conflictCopy = Effect.fnUntraced(function* (
  draft: Draft,
): Effect.fn.Return<Draft> {
  const suffix = Math.abs(yield* Random.nextInt).toString(36);
  return {
    ...draft,
    id: `${copyBase(draft.id)}-conflict-${suffix}`,
    conflict: true,
  };
});

// The same content saved by both writers keeps the later edit time, so the list order holds.
const withLaterTime = (ours: Draft, theirs: Draft | undefined): Draft => ({
  ...ours,
  updatedAt: Math.max(ours.updatedAt, theirs?.updatedAt ?? 0),
});

const indexed = (drafts: readonly Draft[]) =>
  new Map(drafts.map((draft) => [draft.id, draft]));

const rebaseDrafts = Effect.fnUntraced(function* (
  base: readonly Draft[],
  local: readonly Draft[],
  latest: readonly Draft[],
) {
  const merged: Draft[] = [];
  const moved: Array<Readonly<{ from: string; to: string }>> = [];
  // Indexed once, so a rebase stays linear in the number of Drafts.
  const [baseById, localById, latestById] = [base, local, latest].map(indexed);
  const ids = new Set([...base, ...local, ...latest].map(({ id }) => id));
  for (const id of ids) {
    const before = baseById?.get(id);
    const ours = localById?.get(id);
    const theirs = latestById?.get(id);
    // Only one side changed it: that side wins. Otherwise an edit racing another edit or a
    // deletion retains every authored version.
    const oursOnly = sameContent(before, theirs) || sameContent(ours, theirs);
    if (sameContent(before, ours) || !oursOnly) {
      merged.push(...(theirs === undefined ? [] : [theirs]));
    }
    if (!sameContent(before, ours) && ours !== undefined) {
      if (oursOnly) {
        merged.push(withLaterTime(ours, theirs));
      } else {
        const copy = yield* conflictCopy(ours);
        merged.push(copy);
        moved.push({ from: ours.id, to: copy.id });
      }
    }
  }
  return { drafts: merged, moved };
});

// Indexes possible source versions by the same bounded base used when making their copies.
const indexedCopySources = (local: readonly Draft[]) => {
  const before = new Map<string, Draft[]>();
  for (const draft of local) {
    const base = copyBase(draft.id);
    const drafts = before.get(base) ?? [];
    drafts.push(draft);
    before.set(base, drafts);
  }
  return before;
};

// Finds an editor's published version copied by another device, excluding already-rebound edits.
const movesToSyncedCopies = (
  local: readonly Draft[],
  latest: readonly Draft[],
  merged: Readonly<{
    drafts: readonly Draft[];
    moved: ReadonlyArray<Readonly<{ from: string; to: string }>>;
  }>,
) => {
  const before = indexedCopySources(local);
  const surviving = indexed(merged.drafts);
  const moved = new Map(merged.moved.map(({ from, to }) => [from, to]));
  for (const copy of latest) {
    const from = copy.id.slice(
      0,
      Math.max(0, copy.id.lastIndexOf('-conflict-')),
    );
    const target = surviving.get(copy.id);
    if (copy.conflict === true && sameContent(copy, target)) {
      const sources = (before.get(from) ?? []).filter(
        (ours) =>
          !surviving.has(ours.id) &&
          sameContent({ ...ours, id: copy.id, conflict: true }, target),
      );
      const [ours] = sources;
      // shortcut: identical removed versions sharing a shortened base cannot be distinguished;
      // explicit synchronized provenance is needed before those editors can be safely rebound.
      if (sources.length === 1 && ours !== undefined && !moved.has(ours.id)) {
        moved.set(ours.id, copy.id);
      }
    }
  }
  return [...moved].map(([from, to]) => ({ from, to }));
};

// An exact pending publication is this device's own merge base, without raising its replay floor.
const publicationBase = (
  synced: readonly Synced[],
  latest: readonly Synced[],
) => {
  const publishedById = new Map(latest.map((entry) => [entry.id, entry]));
  return synced.flatMap((prior) => {
    const published = publishedById.get(prior.id);
    const draft =
      published !== undefined && matchesPending(prior, published)
        ? published.draft
        : prior.draft;
    return draft === null ? [] : [draft];
  });
};

// A Draft this device discarded keeps its discard when another device's edit was published first:
// that edit becomes a conflicting copy, and its record becomes the base the discard replaces.
const mergeSyncedDrafts = Effect.fnUntraced(function* (
  synced: readonly Synced[],
  local: readonly Draft[],
  latest: readonly Synced[],
) {
  const kept = new Set(local.map(({ id }) => id));
  const base = indexed(publicationBase(synced, latest));
  const unconfirmed = new Set(
    synced
      .filter(({ updatedAt }) => updatedAt === undefined)
      .map(({ id }) => id),
  );
  const copies: Draft[] = [];
  for (const theirs of syncedDrafts(latest)) {
    const prior = base.get(theirs.id);
    // A competing first publication has no shared base: the normal merge preserves both authors.
    // Tombstones retain the intended base, deleting unchanged content and copying divergent edits.
    if (
      kept.has(theirs.id) &&
      unconfirmed.has(theirs.id) &&
      !sameContent(prior, theirs)
    ) {
      base.delete(theirs.id);
    }
    if (
      !kept.has(theirs.id) &&
      prior !== undefined &&
      !sameContent(prior, theirs)
    ) {
      copies.push(yield* conflictCopy(theirs));
      base.set(theirs.id, theirs);
    }
  }
  const merged = yield* rebaseDrafts(
    [...base.values()],
    [...local, ...copies],
    syncedDrafts(latest),
  );
  return {
    ...merged,
    moved: movesToSyncedCopies(local, syncedDrafts(latest), merged),
  };
});

// The first conflicting-copy identifier for `id` that no Draft uses.
const copyId = (id: string, drafts: readonly Draft[]) => {
  const used = new Set(drafts.map((draft) => draft.id));
  let index = 1;
  const base = copyBase(id);
  while (used.has(`${base}-conflict-${index}`)) {
    index += 1;
  }
  return `${base}-conflict-${index}`;
};

// The saved version is gone or both the saved version and this editor changed since its baseline.
const conflictsWith = (
  current: Draft | undefined,
  draft: Draft,
  previous?: Draft,
) =>
  current === undefined ||
  (previous !== undefined &&
    !sameContent(current, previous) &&
    !sameContent(current, draft));

// Whether a deletion stops and keeps its target. Closing an untouched window cannot delete
// content completed in another window. A same-ID version differing from the editor's expected
// content belongs to another writer, including before any rebase; a rebound copy is still owned.
const keepsTarget = (
  deleting: Draft | undefined,
  {
    onlyIfEmpty,
    intended,
  }: Readonly<{
    onlyIfEmpty: boolean;
    intended: Draft | undefined;
  }>,
) =>
  (onlyIfEmpty && deleting !== undefined && !isEmptyDraft(deleting)) ||
  (deleting !== undefined &&
    deleting.id === intended?.id &&
    !sameContent(deleting, intended));

// Store -----------------------------------------------------------------------------------------

// The native module's Draft storage for the Product Account signed in on this device. Native code
// keeps the document encrypted for that account and replaces it only from the revision read.
export interface NativeDrafts {
  // Resolves `{ owner, revision, document }`; the document is null before the account's first save.
  readonly openDrafts: () => Promise<unknown>;
  // Resolves `{ owner, revision }`; rejects with 'conflict' when the revision moved on and with
  // 'mailbox-invalidated' when `owner` is no longer the signed-in Product Account.
  // `keep` names the assets the document's Drafts still use; native code removes the others'
  // bytes only after the document is stored, and never one whose import has not been committed.
  readonly commitDrafts: (
    owner: string,
    expectedRevision: number,
    commit: Readonly<{ document: string; keep: readonly string[] }>,
  ) => Promise<unknown>;
  // Copies and encrypts an asset's bytes for `owner` under `id`, before any Draft names it as
  // complete. Resolves `{ owner, size, digest }`; rejects with 'too-large' over the per-file limit
  // or the Outgoing Content Store's remaining space.
  readonly importDraftAsset: (
    owner: string,
    id: string,
    source: AssetSource,
  ) => Promise<unknown>;
  // Verifies the asset's bytes against `digest`. With `preview`, resolves `{ uri, width, height }`,
  // a bounded PNG thumbnail as a `data:` URL with the full image's pixel size after its
  // orientation when it states one, or `{ uri: null }` when no thumbnail can be decoded; otherwise `{}`, so an
  // asset's full bytes never cross the bridge. Rejects with
  // 'attachment-missing' when the device has no bytes for it.
  readonly readDraftAsset: (
    owner: string,
    asset: Readonly<{
      id: string;
      digest: string;
      type: string;
      preview: boolean;
    }>,
  ) => Promise<unknown>;
  // Deletes bytes that no committed Draft names, such as a cancelled import's.
  readonly discardDraftAsset: (owner: string, id: string) => Promise<unknown>;
  // Composer recovery records: an open composer's Draft as it last showed it, kept on this device
  // only, apart from the Drafts document and Product Sync. Resolves `{ owner, records: [{ id,
  // document }] }`; native code removes another account's records.
  readonly openComposerRecovery: () => Promise<unknown>;
  // Replaces Draft `id`'s record and resolves `{ owner }`. Commits keep the bytes of the `assets`
  // a record names while it exists.
  readonly writeComposerRecovery: (
    owner: string,
    id: string,
    record: Readonly<{ document: string; assets: readonly string[] }>,
  ) => Promise<unknown>;
  // Removes Draft `id`'s record; needs no key, so it also runs while the device is locked.
  readonly removeComposerRecovery: (
    owner: string,
    id: string,
  ) => Promise<unknown>;
  // Resolves `[{ uri, name, type }]`, or `{ name, type, oversized: 'true' }` without a uri
  // for a representation over the per-file limit; empty when the person chose none.
  readonly pickDraftFiles: (source: PickSource) => Promise<unknown>;
  readonly discardPickedDraftFiles: (
    uris: readonly string[],
  ) => Promise<unknown>;
}

// 'saving' while an edit waits for storage; 'failed' and 'locked' keep unsaved edits in memory
// until a later save succeeds.
export type DraftSave = 'saved' | 'saving' | 'failed' | 'locked';

export type DraftsState =
  // No Product Account with an open Inbox on this device.
  | { readonly kind: 'closed' }
  | { readonly kind: 'loading' | 'locked' | 'failed' }
  | {
      readonly kind: 'ready';
      readonly drafts: readonly Draft[];
      readonly save: DraftSave;
    };

type Delivery = Readonly<{
  outbox: readonly OutboxEntry[];
  sent: readonly Sent[];
  cleanup?: readonly DeliveryCleanup[];
}>;
const encodeDocument = (
  drafts: readonly Draft[],
  synced: readonly Synced[],
  { outbox, sent, cleanup = [] }: Delivery,
) =>
  Schema.encodeEffect(Schema.fromJsonString(DraftDocumentSchema))({
    version: 1,
    drafts,
    ...(synced.length === 0 ? {} : { synced }),
    ...(outbox.length === 0 ? {} : { outbox }),
    ...(sent.length === 0 ? {} : { sent }),
    ...(cleanup.length === 0 ? {} : { deliveryCleanup: cleanup }),
  }).pipe(Effect.mapError(malformed));

// A message handed to its provider returns to the Drafts only once its outcome is unknown, as the
// person chooses after a warning; one SMTP accepted never returns.
const restorable = (
  entry: OutboxEntry | undefined,
): entry is OutboxEntry & {
  state: 'waiting' | 'queued' | 'failed' | 'unknown';
} =>
  entry !== undefined && entry.state !== 'sending' && entry.state !== 'filing';

// An Invitation Response or an unsubscribe request, admitted without ever being a Draft.
const neverDrafted = (entry: OutboxEntry) =>
  entry.invitation !== undefined || entry.unsubscribe !== undefined;

// The confirmed sends kept to tell a repeated outcome from a new one.
const sentLimit = 20;
const equivalentEntry = Schema.toEquivalence(OutboxEntrySchema);
const changedEntry = (
  previous: OutboxEntry | undefined,
  current: OutboxEntry | undefined,
) =>
  previous === undefined || current === undefined
    ? previous !== current
    : !equivalentEntry(previous, current);

// Keep another writer's progress when both sides changed an entry; recovery cannot undo delivery.
const rebaseOutbox = (
  base: readonly OutboxEntry[],
  ours: readonly OutboxEntry[],
  theirs: readonly OutboxEntry[],
) => {
  const before = new Map(base.map((entry) => [entry.id, entry]));
  const mine = new Map(ours.map((entry) => [entry.id, entry]));
  const latest = new Map(theirs.map((entry) => [entry.id, entry]));
  const touched = (id: string) =>
    changedEntry(before.get(id), mine.get(id)) &&
    !changedEntry(before.get(id), latest.get(id));
  return [
    ...theirs.filter(({ id }) => !touched(id)),
    ...ours.filter(({ id }) => touched(id)),
  ];
};
const latestSent = (left: readonly Sent[], right: readonly Sent[]) =>
  Arr.sort(
    new Map([...left, ...right].map((each) => [each.id, each])).values(),
    Order.mapInput(Order.Number, ({ sentAt }: Sent) => sentAt),
  ).slice(-sentLimit);
const unavailable = (
  error: Readonly<Pick<DraftStorageFailure, 'kind' | 'diagnostic'>>,
) =>
  report(error).pipe(
    Effect.as<AssetPreview>({
      kind: error.kind === 'locked' ? 'locked' : 'damaged',
    }),
  );

// The Product Account whose Drafts and Mail Templates this device may open, if any.
export const ownerOf = (snapshot: RegistrationSnapshot) =>
  canOpenInbox(snapshot) && snapshot.kind !== 'signed-out'
    ? snapshot.productAccountId
    : undefined;

const logCreationCleanupFailure = (cleanupError: unknown) =>
  runLogged(
    Effect.logError(
      'Draft creation cleanup failed:',
      rejectionDiagnostic(cleanupError),
    ),
  );

// The signed-in Product Account's Drafts. Every edit is in memory at once and saved in order;
// a failed save keeps it in memory, and the next edit or `save` retries. Another Product Account
// never sees these Drafts: a change of account forgets them and opens that account's own.
// With `sync`, the Drafts also synchronize through Product Sync: on opening, `delay` milliseconds
// after edits, and on `sync`.
// oxlint-disable-next-line eslint/max-params -- Whether Drafts start signed is the host's, beside optional sync.
export function createDrafts(
  storage: NativeDrafts,
  registration: Pick<Registration, 'subscribe' | 'getSnapshot'>,
  sync?: DraftSyncOptions,
  // Whether a new Draft starts with its From identity's signature, for a host whose composer shows
  // it.
  { signed = false }: Readonly<{ signed?: boolean }> = {},
) {
  const semaphore = Semaphore.makeUnsafe(1);
  // Advances with each Product Account opened; work for an earlier one never publishes.
  let generation = 0;
  let owner: string | undefined = undefined;
  let revision = 0;
  let base: readonly Draft[] = [];
  // Each Draft's Product Sync record as this device last read or wrote it.
  let synced: readonly Synced[] = [];
  // The Outbox as in memory and as storage last held it, and the latest confirmed sends.
  let outbox: readonly OutboxEntry[] = [];
  let outboxBase: readonly OutboxEntry[] = [];
  let sent: readonly Sent[] = [];
  let cleanup: readonly DeliveryCleanup[] = [];
  // Edits in memory that storage does not hold yet.
  let dirty = false;
  // Composer recovery records storage refused, as while locked, which the next record write retries.
  const unrecorded = new Map<string, Recovery>();
  // The latest journal or forget call per Draft id; storage's semaphore does not keep call order.
  const recordCalls = new Map<string, number>();
  let recordCall = 0;
  // Every Draft id this run journaled or forgot, across account changes, which `recovered` leaves out.
  const recordedThisRun = new Set<string>();
  // The account's records as read once its storage opened, as the Drafts are first listed; none
  // while storage refuses that read, as while locked, until `recovered` reads again.
  let previousRun: readonly Recovery[] | undefined = undefined;
  // The read the account's storage opening started, which `recovered` waits for before reading again.
  let reading: Promise<unknown> | undefined = undefined;
  // The previous run's records whose offer the person answered, which `forget` then removes.
  const taken = new Set<string>();
  const callRecord = (id: string) => {
    recordedThisRun.add(id);
    recordCall += 1;
    recordCalls.set(id, recordCall);
    return recordCall;
  };
  // Conflicting copies by the Draft their editors moved from, whose record may hold their edits.
  const copied = new Map<string, string>();
  // Records a forget kept for such a copy, by the forget call that removes them once it is safe.
  const withheld = new Map<string, number>();
  let state: DraftsState = { kind: 'closed' };
  let started = false;
  // Every open editor by the version it edits, saved or not, so a version that synchronization
  // moves to a conflicting copy takes its editor along.
  const editors = new Map<string, Set<(id: string) => void>>();
  // The editors that journaled each Draft's record and have not forgotten it since, which may
  // have moved to a copy; the record may hold any one's edits.
  const writers = new Map<string, Set<(id: string) => void>>();
  // Whether an editor other than `editor` still open needs Draft `id`'s record: one open on that
  // Draft, or one that journaled the record.
  const neededBesides = (id: string, editor: (id: string) => void) =>
    [...editors].some(([bound, bindings]) =>
      [...bindings].some(
        (each) =>
          each !== editor &&
          (bound === id || (writers.get(id)?.has(each) ?? false)),
      ),
    );
  const bindEditor = (id: string, moved: (id: string) => void) => {
    for (const bindings of editors.values()) {
      bindings.delete(moved);
    }
    editors.set(id, new Set([...(editors.get(id) ?? []), moved]));
  };
  // Missing identities can keep late edits only within the account that opened them.
  const known = new Set<string>();
  // Failed imports Try Again can read again, by asset; `retries` names them and is replaced on
  // change, so hosts can subscribe. Native code keeps a picked file's copy until it is released.
  const retained = new Map<
    string,
    Readonly<{
      asset: Asset;
      source: AssetSource;
      download?: Download | undefined;
      // Whether Try Again downloads a forwarded attachment again, as when its file went missing
      // or its mailbox changed.
      again: boolean;
    }>
  >();
  let retries: ReadonlySet<string> = new Set<string>();
  // The complete assets each Draft has used in this account's session, kept in storage while that
  // Draft exists so Undo can restore a removed image or file. A relaunch forgets them. Failed
  // imports Try Again can read again are noted the same way, so an open editor keeps them.
  const held = new Map<string, Set<string>>();
  const remember = (draft: Draft) => {
    const assets = held.get(draft.id) ?? new Set<string>();
    for (const asset of assetsOf(draft)) {
      if (asset.state === 'complete' || retained.has(asset.id)) {
        assets.add(asset.id);
      }
    }
    held.set(draft.id, assets);
  };
  const keepOf = (drafts: readonly Draft[], messages = outbox) => {
    const keep = new Set<string>();
    // A queued message keeps its files until its outcome is final.
    // An open editor keeps its Draft's assets too, so a Save after removal elsewhere has them.
    const holders = [
      ...drafts.map((draft) => draft.id),
      ...messages.map((entry) => entry.draft.id),
      ...editors.keys(),
    ];
    for (const holder of holders) {
      for (const id of held.get(holder) ?? []) {
        keep.add(id);
      }
    }
    for (const draft of [...drafts, ...messages.map((entry) => entry.draft)]) {
      for (const asset of assetsOf(draft)) {
        if (asset.state === 'complete') {
          keep.add(asset.id);
        }
      }
    }
    return [...keep];
  };
  // Imports running in this account's session, which the composer offers to cancel; an
  // 'importing' asset outside it was interrupted. Replaced on change, so hosts can subscribe.
  let importing: ReadonlySet<string> = new Set<string>();
  // The bytes received so far of each running import's download, by asset, once its provider
  // reports them. Replaced on change, so hosts can subscribe.
  let downloading: ReadonlyMap<
    string,
    Readonly<{ received: number; size: number }>
  > = new Map();
  // The download progress handler of each running import's current run, by asset; reports from a
  // stopped run are dropped.
  const reporting = new Map<string, DownloadProgress>();
  // Imports cancelled while native code was still copying them; their bytes are discarded.
  const cancelled = new Set<string>();
  // Open editors replace an asset in their own history before the store changes it, so their
  // next edit is not mistaken for a conflicting one.
  const settling = new Set<
    (id: string, next: (asset: Asset) => Asset) => readonly Draft[]
  >();
  const listeners = new Set<() => void>();
  // Deletes the copy native code keeps of a picked file after its import failed.
  const discardCopy = (source: AssetSource) =>
    source.kind === 'file'
      ? Effect.tryPromise({
          try: () => storage.discardPickedDraftFiles([source.uri]),
          catch: failureOf,
        }).pipe(Effect.asVoid, Effect.catchTag('DraftStorageFailure', report))
      : Effect.void;

  // Holds on received files, such as a forward's, each released once its asset's imports settled
  // and it can't be tried again. `reads` counts imports until they settle, after Cancel too.
  const holders = new Set<Readonly<{ id: string; release: () => void }>>();
  const reads = new Map<string, number>();
  const releaseHolders = () => {
    for (const holder of holders) {
      if (!retained.has(holder.id) && !reads.has(holder.id)) {
        holders.delete(holder);
        holder.release();
      }
    }
  };
  const setRetries = () => {
    retries = new Set(retained.keys());
    for (const listener of listeners) {
      listener();
    }
  };

  // Failed imports a Draft or queued message has listed, and those an editor removed; once no
  // Draft lists them, they are released.
  const listedRetries = new Set<string>();
  const removedRetries = new Set<string>();
  // Forgets the failed imports in `ids`, deleting their copies.
  const release = (ids: readonly string[]) => {
    const sources = ids.flatMap((id) => {
      const entry = retained.get(id);
      retained.delete(id);
      listedRetries.delete(id);
      removedRetries.delete(id);
      return entry === undefined ? [] : [entry.source];
    });
    if (sources.length > 0) {
      setRetries();
      releaseHolders();
      void runLogged(Effect.forEach(sources, discardCopy, { discard: true }));
    }
  };

  // A failed import stays retryable while a Draft or queued message lists its file, so removing
  // it, or discarding or sending its Draft, deletes its copy. One only an open editor has shown,
  // before it saved, stays until that editor closes.
  const releaseRemoved = (drafts: readonly Draft[]) => {
    if (retained.size === 0) {
      return;
    }
    const listed = new Set(
      [...drafts, ...outbox.map((entry) => entry.draft)].flatMap((draft) =>
        assetsOf(draft).map(({ id }) => id),
      ),
    );
    const editing = new Set(
      [...editors.keys()].flatMap((draft) => [...(held.get(draft) ?? [])]),
    );
    for (const id of listed) {
      if (retained.has(id)) {
        listedRetries.add(id);
      }
    }
    release(
      [...retained.keys()].filter(
        (id) =>
          !listed.has(id) &&
          (listedRetries.has(id) || removedRetries.has(id) || !editing.has(id)),
      ),
    );
  };

  const publish = (next: DraftsState, notify?: () => void) => {
    state = next;
    if (next.kind === 'ready') {
      for (const draft of next.drafts) {
        known.add(draft.id);
        remember(draft);
      }
      releaseRemoved(next.drafts);
    }
    // A synchronous rebind may render immediately; the copy must already be available.
    notify?.();
    for (const listener of listeners) {
      listener();
    }
  };
  const rebindEditors = (from: string, to: string) => {
    held.set(to, new Set([...(held.get(to) ?? []), ...(held.get(from) ?? [])]));
    const bindings = editors.get(from);
    if (bindings === undefined) {
      return;
    }
    editors.delete(from);
    editors.set(to, new Set([...(editors.get(to) ?? []), ...bindings]));
    copied.set(to, from);
    for (const moved of bindings) {
      // An earlier notification may move another editor or invalidate the account.
      if (editors.get(to)?.has(moved)) {
        moved(to);
      }
    }
  };
  const live = (current: number) => current === generation;
  // Bytes stored late, after an import or download, stay only while a Draft of this account keeps them.
  const keeps = (current: number, id: string) =>
    live(current) &&
    state.kind === 'ready' &&
    keepOf(state.drafts).includes(id);
  const failed = (
    current: number,
    error: Readonly<Pick<DraftStorageFailure, 'kind'>>,
  ) =>
    Effect.sync(() => {
      if (!live(current)) {
        return;
      }
      if (state.kind === 'ready') {
        dirty = true;
        publish({
          ...state,
          save: error.kind === 'locked' ? 'locked' : 'failed',
        });
      } else {
        publish({ kind: error.kind === 'locked' ? 'locked' : 'failed' });
      }
    });

  // The account's records as read once this run; a read storage refuses is tried again next call.
  const capturing = Effect.fnUntraced(function* (
    current: number,
    account: string,
  ) {
    if (previousRun !== undefined) {
      return previousRun;
    }
    const opened = yield* native(
      storage.openComposerRecovery,
      RecoveryOpenedSchema,
    );
    if (opened.owner !== account) {
      return yield* ownerMismatch();
    }
    const records = opened.records.flatMap(({ id, document }) => {
      const decoded = Option.getOrUndefined(recoveredRecord(document));
      const record =
        decoded === undefined || 'version' in decoded
          ? decoded
          : { version: decoded };
      return record?.version.id === id ? [record] : [];
    });
    if (live(current)) {
      previousRun = records;
    }
    return records;
  });

  const opening = (current: number, account: string) =>
    Effect.gen(function* () {
      // An open account keeps its in-memory Drafts; a reload only follows a failure.
      if (!live(current) || state.kind === 'ready') {
        return;
      }
      publish({ kind: 'loading' });
      const opened = yield* native(storage.openDrafts, OpenedSchema);
      if (!live(current)) {
        return;
      }
      if (opened.owner !== account) {
        return yield* ownerMismatch();
      }
      ({ revision } = opened);
      const {
        drafts = [],
        synced: latest = [],
        outbox: stored = [],
        sent: confirmed = [],
      } = opened.document ?? {};
      base = drafts;
      synced = latest;
      outboxBase = stored;
      // A message handed to Gmail before the app stopped has no known outcome, unless it is an
      // unsubscribe request kept with the time it was confirmed, which the Outbox records.
      outbox = stored.map((entry) =>
        entry.state === 'sending' && entry.unsubscribe?.sentAt === undefined
          ? { ...entry, state: 'unknown' }
          : entry,
      );
      sent = confirmed;
      cleanup = opened.document?.deliveryCleanup ?? [];
      dirty = outbox.some((entry, index) => entry !== stored[index]);
      // Reads the records as the Drafts are listed, without delaying them; a record this run
      // journals meanwhile is left out by `recordedThisRun`.
      reading ??= runLogged(
        capturing(current, account).pipe(
          Effect.catchTag('DraftStorageFailure', report),
        ),
      );
      publish({ kind: 'ready', drafts, save: 'saved' });
    }).pipe(
      // oxlint-disable-next-line promise/prefer-await-to-callbacks -- Effect's typed error channel.
      Effect.catchTag('DraftStorageFailure', (error) =>
        report(error).pipe(Effect.andThen(failed(current, error))),
      ),
      semaphore.withPermit,
    );

  // Rebases the Drafts in memory onto the revision another writer stored.
  // fallow-ignore-next-line complexity -- One read rebases Drafts, Outbox, sends and sync records together.
  const rebase = Effect.fnUntraced(function* (
    current: number,
    account: string,
  ) {
    const opened = yield* native(storage.openDrafts, OpenedSchema);
    if (opened.owner !== account) {
      return yield* ownerMismatch();
    }
    if (live(current) && state.kind === 'ready') {
      ({ revision } = opened);
      const latest = opened.document?.drafts ?? [];
      const merged = yield* rebaseDrafts(base, state.drafts, latest);
      base = latest;
      const latestOutbox = opened.document?.outbox ?? [];
      outbox = rebaseOutbox(outboxBase, outbox, latestOutbox);
      outboxBase = latestOutbox;
      sent = latestSent(opened.document?.sent ?? [], sent);
      cleanup = opened.document?.deliveryCleanup ?? [];
      // The other writer read or wrote Product Sync no earlier than this store's base.
      synced = opened.document?.synced ?? synced;
      publish({ ...state, drafts: merged.drafts, save: 'saving' }, () => {
        for (const { from, to } of merged.moved) {
          rebindEditors(from, to);
        }
      });
    }
  });

  // Runs one storage operation alone; a failure keeps edits in memory and resolves false.
  const guarded = <A>(
    current: number,
    operation: Effect.Effect<A, DraftStorageFailure>,
  ) =>
    operation.pipe(
      // oxlint-disable-next-line promise/prefer-await-to-callbacks -- Effect's typed error channel.
      Effect.catchTag('DraftStorageFailure', (error) =>
        report(error).pipe(
          Effect.andThen(failed(current, error)),
          Effect.as(false as const),
        ),
      ),
      semaphore.withPermit,
    );

  // Every write retains assets from the document being stored, not the previous Outbox.
  const writeDocument = Effect.fnUntraced(function* (
    account: string,
    {
      drafts,
      delivery,
      retaining = drafts,
    }: Readonly<{
      drafts: readonly Draft[];
      delivery: Delivery;
      retaining?: readonly Draft[];
    }>,
  ) {
    const document = yield* encodeDocument(drafts, synced, {
      ...delivery,
      cleanup: delivery.cleanup ?? cleanup,
    });
    const expected = revision;
    const committed = yield* native(
      () =>
        storage.commitDrafts(account, expected, {
          document,
          keep: keepOf(retaining, delivery.outbox),
        }),
      CommittedSchema,
    );
    if (committed.owner !== account) {
      return yield* ownerMismatch();
    }
    return committed;
  });

  // One bounded rebase preserves independent edits, additions and conflicting versions.
  const commit = Effect.fnUntraced(function* (
    current: number,
    account: string,
  ) {
    for (
      let attempt = 0;
      live(current) && state.kind === 'ready';
      attempt += 1
    ) {
      dirty = false;
      const captured = state.drafts;
      const delivery = { outbox, sent };
      const outcome = yield* Effect.result(
        writeDocument(account, { drafts: captured, delivery }),
      );
      if (Result.isSuccess(outcome)) {
        if (live(current)) {
          ({ revision } = outcome.success);
          base = captured;
          outboxBase = delivery.outbox;
        }
        return;
      }
      dirty = true;
      if (outcome.failure.kind !== 'conflict' || attempt > 0) {
        return yield* outcome.failure;
      }
      yield* rebase(current, account);
    }
  });

  // Commits until storage holds every edit made so far.
  const flush = Effect.fnUntraced(function* (current: number, account: string) {
    const pending = () => live(current) && dirty;
    while (pending()) {
      yield* commit(current, account);
    }
  });

  // Saves every edit made so far; succeeds with true once storage holds them all.
  const saving = (current: number) =>
    guarded(
      current,
      Effect.gen(function* () {
        const account = owner;
        if (account === undefined) {
          return false;
        }
        yield* flush(current, account);
        if (live(current) && state.kind === 'ready' && !dirty) {
          publish({ ...state, save: 'saved' });
        }
        return live(current) && !dirty;
      }),
    );

  // Product Sync ---------------------------------------------------------------------------------

  // Merges the records Product Sync holds into this device's Drafts. A Draft changed on one side
  // only takes that side. An edit racing another device's edit or deletion keeps every version:
  // the record's under the Draft's identifier and this device's as a conflicting copy, which its
  // editors follow.
  const adopt = (current: number, account: string, pulled: Pulled) =>
    Effect.gen(function* (): Effect.fn.Return<
      ReadonlySet<string> | undefined,
      DraftStorageFailure
    > {
      yield* flush(current, account);
      if (!live(current) || state.kind !== 'ready') {
        return undefined;
      }
      const { latest: pulledLatest, skipped } = readRecords(synced, pulled);
      // The record after one this device removed but had not published is its removal, as when the
      // push's reply was lost: it keeps the evidence `removed` reads.
      const listed = new Set(state.drafts.map(({ id }) => id));
      const priors = new Map(synced.map((entry) => [entry.id, entry]));
      const latest = pulledLatest.map((entry) => {
        const prior = priors.get(entry.id);
        return entry.draft === null &&
          prior !== undefined &&
          prior.draft !== null &&
          entry.version === prior.version + 1 &&
          !listed.has(entry.id)
          ? { ...entry, removedHere: true as const }
          : entry;
      });
      const merged = yield* mergeSyncedDrafts(synced, state.drafts, latest);
      const moved = !sameDrafts(merged.drafts, state.drafts);
      if (!moved && equivalentSynced(latest, synced)) {
        return skipped;
      }
      synced = latest;
      dirty = true;
      if (moved) {
        publish({ ...state, drafts: merged.drafts, save: 'saving' }, () => {
          for (const { from, to } of merged.moved) {
            rebindEditors(from, to);
          }
        });
      }
      yield* flush(current, account);
      if (!live(current) || dirty || state.kind !== 'ready') {
        return undefined;
      }
      publish({ ...state, save: 'saved' });
      return skipped;
    }).pipe(
      // oxlint-disable-next-line promise/prefer-await-to-callbacks -- Effect's typed error channel.
      Effect.catchTag('DraftStorageFailure', (error) =>
        report(error).pipe(
          Effect.andThen(failed(current, error)),
          Effect.as(undefined),
        ),
      ),
      semaphore.withPermit,
    );

  // Stores the records this device wrote as its new base.
  const recording = (current: number, account: string, written: Synced) =>
    guarded(
      current,
      Effect.gen(function* () {
        if (!live(current) || state.kind !== 'ready') {
          return false;
        }
        if (
          !canRecord(
            synced.find(({ id }) => id === written.id),
            written,
          )
        ) {
          return false;
        }
        synced = [...synced.filter(({ id }) => id !== written.id), written];
        dirty = true;
        yield* flush(current, account);
        // A storage CAS rebase can replace this entry with another writer's base.
        return (
          live(current) &&
          !dirty &&
          equivalentSynced(
            synced.filter(({ id }) => id === written.id),
            [written],
          )
        );
      }),
    );

  const { synchronize, background, schedule } = createDraftSynchronizer(sync, {
    context: () =>
      owner === undefined || state.kind !== 'ready'
        ? undefined
        : {
            current: generation,
            account: owner,
            drafts: state.drafts,
            synced,
          },
    live,
    adopt,
    record: recording,
  });

  // Applies an edit in memory at once, then saves it. An edit started for an earlier Product
  // Account changes nothing.
  const changing = (
    edit: (
      drafts: readonly Draft[],
      fresh: Readonly<{ now: number; id: string }>,
    ) => readonly Draft[],
    current = generation,
    notify?: () => void,
  ) =>
    Effect.gen(function* () {
      if (!live(current) || state.kind !== 'ready') {
        return false;
      }
      const now = yield* Clock.currentTimeMillis;
      const id = `${Math.abs(yield* Random.nextInt).toString(36)}${Math.abs(yield* Random.nextInt).toString(36)}`;
      const drafts = edit(state.drafts, { now, id });
      // An edit that changes nothing leaves storage alone.
      if (drafts === state.drafts) {
        return yield* saving(current);
      }
      dirty = true;
      publish({ kind: 'ready', drafts, save: 'saving' }, notify);
      return yield* saving(current);
    });
  const change = async (...args: Readonly<Parameters<typeof changing>>) => {
    const changed = await runLogged(changing(...args));
    schedule();
    return changed;
  };

  // Stores the Drafts without `id`, with `admit` in the same write admitting it to the Outbox.
  // An edit made to it while that was stored survives as a conflicting copy. True once stored.
  // fallow-ignore-next-line complexity -- Deletion and Outbox admission must stay one storage write.
  const deleted = Effect.fnUntraced(function* (
    current: number,
    account: string,
    {
      id,
      draft: deleting,
      admit,
    }: Readonly<{
      id: string;
      draft: Draft | undefined;
      admit: ((draft: Draft) => OutboxEntry) | undefined;
    }>,
  ) {
    if (
      state.kind !== 'ready' ||
      (admit !== undefined && deleting === undefined)
    ) {
      return false;
    }
    publish({ ...state, save: 'saving' });
    const kept = state.drafts.filter((draft) => draft.id !== id);
    const delivery = {
      outbox:
        admit === undefined || deleting === undefined
          ? outbox
          : [...outbox, admit(deleting)],
      sent,
    };
    // A late edit may still need this target's assets in its conflict copy.
    const committed = yield* writeDocument(account, {
      drafts: kept,
      delivery,
      retaining: state.drafts,
    });
    // Drafts closed meanwhile reopen from storage, which holds this write.
    if (!live(current) || state.kind !== 'ready') {
      return true;
    }
    ({ revision } = committed);
    base = kept;
    ({ outbox } = delivery);
    outboxBase = outbox;
    const edited = state.drafts.find((draft) => draft.id === id);
    const changed = edited !== undefined && !sameContent(edited, deleting);
    // Reconcile the final asset keep-list after late edits have their own identities.
    dirty = true;
    const copy = changed ? yield* conflictCopy(edited) : undefined;
    publish(
      {
        ...state,
        drafts: [
          ...state.drafts.filter((draft) => draft.id !== id),
          ...(copy === undefined ? [] : [copy]),
        ],
      },
      () => {
        if (copy !== undefined) {
          rebindEditors(id, copy.id);
        }
      },
    );
    return true;
  });

  // Deletes the target's Draft from the current revision, keeping completed content for an
  // empty-only removal. When another store wrote first, it rebases
  // onto that revision once and resolves the target again before retrying.
  const deleteTarget = Effect.fnUntraced(function* (
    current: number,
    account: string,
    {
      target,
      onlyIfEmpty,
      expected,
      admit,
    }: Readonly<{
      target: () => string;
      onlyIfEmpty: boolean;
      expected: (() => Draft) | undefined;
      admit?: (draft: Draft) => OutboxEntry;
    }>,
  ) {
    // The version this editor asked to discard: the one it shows, or what storage held first.
    let intended: Draft | undefined = undefined;
    for (
      let attempt = 0;
      live(current) && state.kind === 'ready';
      attempt += 1
    ) {
      const id = target();
      const deleting = state.drafts.find((draft) => draft.id === id);
      const wanted = expected?.() ?? intended;
      if (keepsTarget(deleting, { onlyIfEmpty, intended: wanted })) {
        return false;
      }
      intended = deleting;
      const outcome = yield* Effect.result(
        deleted(current, account, { id, draft: deleting, admit }),
      );
      if (Result.isSuccess(outcome)) {
        return outcome.success;
      }
      if (outcome.failure.kind !== 'conflict' || attempt > 0) {
        return yield* outcome.failure;
      }
      yield* rebase(current, account);
      yield* flush(current, account);
    }
    return false;
  });

  // The open account once storage holds every earlier edit; undefined when it closed meanwhile.
  const flushedAccount = Effect.fnUntraced(function* (current: number) {
    const account = owner;
    if (account === undefined) {
      return undefined;
    }
    yield* flush(current, account);
    return live(current) && state.kind === 'ready' ? account : undefined;
  });

  // Keep a Draft visible until its deletion is durable, so a refused discard can be retried.
  // `target` names the Draft when deletion runs, after earlier saves that may move its editor.
  const removing = (
    target: () => string,
    current: number,
    {
      onlyIfEmpty,
      expected,
    }: Readonly<{ onlyIfEmpty: boolean; expected: (() => Draft) | undefined }>,
  ) =>
    guarded(
      current,
      Effect.gen(function* () {
        const account = yield* flushedAccount(current);
        if (account === undefined) {
          return false;
        }
        yield* deleteTarget(current, account, {
          target,
          onlyIfEmpty,
          expected,
        });
        yield* flush(current, account);
        if (live(current) && state.kind === 'ready') {
          publish({ ...state, save: 'saved' });
        }
        return live(current);
      }),
    );

  // Saves what earlier steps left unsaved. A failure is shown as unsaved Drafts without undoing a
  // step that already holds in memory or storage.
  const settleSaving = Effect.fnUntraced(function* (
    current: number,
    account: string,
  ) {
    const saved = yield* Effect.result(flush(current, account));
    if (Result.isFailure(saved)) {
      yield* report(saved.failure);
      yield* failed(current, saved.failure);
    } else if (live(current) && state.kind === 'ready' && !dirty) {
      publish({ ...state, save: 'saved' });
    }
  });

  // Moves the target's Draft into the Outbox in one write, as `expected` shows it. False, leaving
  // the Draft in place, when another editor changed it meanwhile or storage refused the write;
  // true once stored, even when the Drafts closed meanwhile.
  const admitting = (
    target: () => string,
    current: number,
    {
      expected,
      admit,
    }: Readonly<{
      expected: () => Draft;
      admit: (draft: Draft) => OutboxEntry;
    }>,
  ) =>
    guarded(
      current,
      Effect.gen(function* () {
        const account = yield* flushedAccount(current);
        if (account === undefined) {
          return false;
        }
        const admitted = yield* deleteTarget(current, account, {
          target,
          onlyIfEmpty: false,
          expected,
          admit,
        });
        yield* settleSaving(current, account);
        return admitted;
      }),
    );

  // Writes the Drafts and Outbox that `make` builds from the latest state, rebasing once onto
  // another writer's revision and building again. Resolves what it stored, or undefined when
  // `make` refused or the account closed.
  const writeOutbox = Effect.fnUntraced(function* <
    T extends Readonly<{
      drafts: readonly Draft[];
      delivery: Delivery;
    }>,
  >(current: number, account: string, make: Effect.Effect<T | undefined>) {
    for (let attempt = 0; attempt < 2; attempt += 1) {
      const prepared = live(current) ? yield* make : undefined;
      if (prepared === undefined) {
        return undefined;
      }
      const outcome = yield* Effect.result(writeDocument(account, prepared));
      if (Result.isSuccess(outcome)) {
        if (!live(current)) {
          return undefined;
        }
        ({ revision } = outcome.success);
        base = prepared.drafts;
        ({ outbox, sent } = prepared.delivery);
        cleanup = prepared.delivery.cleanup ?? cleanup;
        outboxBase = outbox;
        return prepared;
      }
      if (outcome.failure.kind !== 'conflict' || attempt > 0) {
        return yield* outcome.failure;
      }
      yield* rebase(current, account);
      yield* flush(current, account);
    }
    return undefined;
  });

  // Publishes a step only after its CAS succeeds; a competing writer's progress is rechecked.
  const delivering = (
    current: number,
    id: string,
    step: (entry: OutboxEntry) => OutboxEntry | Sent | undefined,
  ) =>
    guarded(
      current,
      Effect.gen(function* () {
        const account = yield* flushedAccount(current);
        if (account === undefined) {
          return false;
        }
        const written = yield* writeOutbox(
          current,
          account,
          Effect.sync(() => {
            const entry = outbox.find((each) => each.id === id);
            const next = entry === undefined ? undefined : step(entry);
            if (next === undefined || state.kind !== 'ready') {
              return undefined;
            }
            return {
              drafts: state.drafts,
              delivery:
                'draft' in next
                  ? {
                      outbox: outbox.map((each) =>
                        each.id === id ? next : each,
                      ),
                      sent,
                    }
                  : {
                      outbox: outbox.filter((each) => each.id !== id),
                      sent: latestSent(sent, [next]),
                      cleanup: cleanup.filter((each) => each.id !== id),
                    },
            };
          }),
        );
        if (written === undefined) {
          return false;
        }
        publish(state);
        yield* settleSaving(current, account);
        return live(current);
      }),
    );

  // Adds a message that was never a Draft, such as an Invitation Response, to the Outbox.
  const enqueueing = (current: number, entry: OutboxEntry) =>
    guarded(
      current,
      Effect.gen(function* () {
        const account = yield* flushedAccount(current);
        if (account === undefined) {
          return false;
        }
        const written = yield* writeOutbox(
          current,
          account,
          Effect.sync(() =>
            state.kind !== 'ready' ||
            outbox.some((each) => each.id === entry.id)
              ? undefined
              : {
                  drafts: state.drafts,
                  delivery: { outbox: [...outbox, entry], sent },
                },
          ),
        );
        if (written === undefined) {
          return false;
        }
        publish(state);
        yield* settleSaving(current, account);
        return live(current);
      }),
    );

  // Returns an Outbox message not awaiting Gmail's answer to the Drafts, only while it is `only`
  // when given. One whose claim was requested keeps its claim's identifier retired and returns
  // under a new one. An Invitation Response or an unsubscribe request, which was never a Draft,
  // only leaves the Outbox.
  const restoring = (
    current: number,
    id: string,
    only: OutboxEntry['state'] | undefined,
  ) =>
    guarded(
      current,
      Effect.gen(function* () {
        const account = yield* flushedAccount(current);
        if (account === undefined) {
          return false;
        }
        const written = yield* writeOutbox(
          current,
          account,
          Effect.gen(function* () {
            const entry = outbox.find((each) => each.id === id);
            if (
              !restorable(entry) ||
              (only !== undefined && entry.state !== only) ||
              state.kind !== 'ready'
            ) {
              return undefined;
            }
            if (neverDrafted(entry)) {
              return {
                drafts: state.drafts,
                delivery: {
                  outbox: outbox.filter((each) => each.id !== id),
                  sent,
                },
                draft: undefined,
              };
            }
            const now = yield* Clock.currentTimeMillis;
            const fresh = `${Math.abs(yield* Random.nextInt).toString(36)}${Math.abs(yield* Random.nextInt).toString(36)}`;
            const reused =
              entry.claim === undefined &&
              !state.drafts.some((draft) => draft.id === id);
            const draft = {
              ...entry.draft,
              id: reused ? id : fresh,
              updatedAt: now,
            };
            return {
              drafts: [...state.drafts, draft],
              delivery: {
                outbox: outbox.filter((each) => each.id !== id),
                sent,
                // An uncertain send may still be using its draft. Editing it never deletes that
                // draft; a known non-delivery instead retains its cleanup after offline Edit.
                cleanup:
                  entry.state === 'unknown'
                    ? cleanup.filter((each) => each.id !== id)
                    : cleanup,
              },
              draft,
            };
          }),
        );
        if (written === undefined || state.kind !== 'ready') {
          return false;
        }
        const { draft } = written;
        publish(
          draft === undefined
            ? state
            : { ...state, drafts: [...state.drafts, draft] },
        );
        yield* settleSaving(current, account);
        return draft?.id ?? id;
      }),
    );

  // Record before preparing, or acknowledge completed cleanup. Both use the Outbox CAS so an
  // abandoned preparation survives Edit, a lost reply and relaunch without retaining its content.
  const deliveryCleanup = (current: number, id: string, messageId?: string) =>
    guarded(
      current,
      Effect.gen(function* () {
        const account = yield* flushedAccount(current);
        if (account === undefined) {
          return false;
        }
        const written = yield* writeOutbox(
          current,
          account,
          Effect.sync(() => {
            if (state.kind !== 'ready') {
              return undefined;
            }
            const kept = cleanup.filter((each) => each.id !== id);
            const entry = outbox.find((each) => each.id === id);
            if (
              messageId !== undefined &&
              (entry?.state !== 'queued' || entry.claim !== 'held')
            ) {
              return undefined;
            }
            return {
              drafts: state.drafts,
              delivery: {
                outbox,
                sent,
                cleanup:
                  messageId === undefined || entry === undefined
                    ? kept
                    : [
                        ...kept,
                        {
                          id,
                          connection: entry.draft.connection,
                          address: entry.draft.from,
                          messageId,
                        },
                      ],
              },
            };
          }),
        );
        if (written === undefined) {
          return false;
        }
        publish(state);
        yield* settleSaving(current, account);
        return live(current);
      }),
    );

  // Records an import's download progress, or forgets it without `progress`.
  const setDownloading = (
    id: string,
    progress?: Readonly<{ received: number; size: number }>,
  ) => {
    if (progress === undefined && !downloading.has(id)) {
      return;
    }
    const next = new Map(downloading);
    if (progress === undefined) {
      next.delete(id);
    } else {
      next.set(id, progress);
    }
    downloading = next;
    for (const listener of listeners) {
      listener();
    }
  };

  const setImporting = (id: string, running: boolean) => {
    const next = new Set(importing);
    if (running) {
      next.add(id);
    } else {
      next.delete(id);
      // A stopped import's download progress goes with it.
      reporting.delete(id);
      if (downloading.has(id)) {
        const shown = new Map(downloading);
        shown.delete(id);
        downloading = shown;
      }
    }
    importing = next;
    for (const listener of listeners) {
      listener();
    }
  };

  // Replaces asset `id` in every Draft that has it: open editors first, then the store.
  const settle = (
    current: number,
    id: string,
    next: (asset: Asset) => Asset,
  ) => {
    if (live(current)) {
      for (const editor of settling) {
        const history = editor(id, next);
        if (!live(current)) {
          break;
        }
        for (const draft of history ?? []) {
          remember(draft);
        }
      }
    }
    return changing((drafts) => {
      const settled = drafts.map((draft) => withAsset(draft, id, next));
      return settled.some((draft, index) => draft !== drafts[index])
        ? settled
        : drafts;
    }, current);
  };

  const discardBytes = (account: string, id: string) =>
    Effect.tryPromise({
      try: () => storage.discardDraftAsset(account, id),
      catch: failureOf,
    }).pipe(Effect.asVoid, Effect.catchTag('DraftStorageFailure', report));

  // Fails an asset wherever it is still importing. Given `retry`, Try Again can read it again while
  // a Draft or open editor holds it; retained before the asset fails there, so they keep it.
  const failAsset = Effect.fnUntraced(function* (
    current: number,
    asset: Asset,
    {
      retry,
      ...fields
    }: Readonly<{
      reason?: 'too-large';
      notDownloaded?: true;
      retry?:
        | Readonly<{
            source: AssetSource;
            download?: Download | undefined;
            again: boolean;
          }>
        | undefined;
    }>,
  ) {
    // Whether Try Again took the source, which is then its to release.
    const kept = retry !== undefined && live(current);
    if (kept) {
      retained.set(asset.id, { asset, ...retry });
    }
    yield* settle(
      current,
      asset.id,
      finished(({ id, name, type }) => ({
        id,
        name,
        type,
        state: 'failed',
        ...fields,
      })),
    );
    if (retry !== undefined && live(current) && state.kind === 'ready') {
      setRetries();
      releaseRemoved(state.drafts);
    }
    return kept;
  });

  // A failed import fails its asset, unless it was cancelled or its account left meanwhile, and
  // stays retryable when reading its source again could succeed.
  const importFailed = Effect.fnUntraced(function* (
    current: number,
    {
      asset,
      source,
      download,
      keep,
      failure,
      wanted,
    }: Readonly<{
      asset: Asset;
      source: AssetSource;
      download: Download | undefined;
      keep: boolean;
      failure: Readonly<
        Pick<DraftStorageFailure, 'kind' | 'cause' | 'diagnostic'>
      >;
      wanted: boolean;
    }>,
  ) {
    const code = rejectionCode(failure.cause);
    if (code !== 'too-large') {
      yield* report(failure);
    }
    const retry =
      code !== 'too-large' &&
      (download !== undefined || retryable(source, code, keep));
    // A file gone from the device, or saved for a mailbox generation that ended, is downloaded.
    const again =
      code === 'attachment-missing' || code === 'mailbox-invalidated';
    const kept =
      wanted &&
      (yield* failAsset(current, asset, {
        ...failedFields(source, code),
        retry: retry ? { source, download, again } : undefined,
      }));
    // A copy Try Again doesn't own, as when the account left while the asset failed, goes.
    if (!kept) {
      yield* discardCopy(source);
    }
  });

  // Completes the asset wherever it is still importing. Bytes no Draft then keeps complete, such
  // as those of an asset cancelled or removed meanwhile, are deleted again.
  const imported = Effect.fnUntraced(function* (
    current: number,
    account: string,
    {
      asset,
      size,
      digest,
    }: Readonly<{ asset: Asset; size: number; digest: string }>,
  ) {
    yield* settle(
      current,
      asset.id,
      finished(({ id, name, type }) => ({
        id,
        name,
        type,
        state: 'complete',
        size,
        digest,
      })),
    );
    if (!keeps(current, asset.id)) {
      yield* discardBytes(account, asset.id);
    }
  });

  // Ends an import in this account's session; false when it was cancelled or its account left.
  const stopImporting = (current: number, id: string) => {
    const wanted = live(current) && !cancelled.delete(id);
    if (live(current)) {
      setImporting(id, false);
    }
    return wanted;
  };

  // Whether every Draft naming asset `id` sends from the Mail Profile of `source`'s mailbox, as a
  // received file enters a Draft only from its own Profile; Try Again checks it again.
  const staysInProfile = (id: string, source: AssetSource) => {
    if (source.kind !== 'received' || state.kind !== 'ready') {
      return true;
    }
    const listed = mailboxesOf(registration.getSnapshot().snapshot);
    const profile = profileOf(source.mailbox.connection, listed);
    return state.drafts.every(
      (draft) =>
        !assetsOf(draft).some((each) => each.id === id) ||
        profileOf(draft.connection, listed) === profile,
    );
  };
  // With `again`, downloads a forwarded attachment again; its file stays while Try Again can read
  // it.
  const downloadAgain = Effect.fnUntraced(function* (
    id: string,
    {
      source,
      download,
      again,
    }: Readonly<{
      source: AssetSource;
      download: Download | undefined;
      again: boolean;
    }>,
  ) {
    if (!again || download === undefined) {
      return source;
    }
    // A download that rejects, as when the message can no longer be read, finds no file.
    const heard: DownloadProgress = (received, size) => {
      if (reporting.get(id) === heard) {
        setDownloading(id, { received, size });
      }
    };
    // An import cancelled before its download starts reports nothing.
    if (importing.has(id)) {
      reporting.set(id, heard);
    }
    const fetched = yield* Effect.promise(async () => {
      try {
        return await download(heard);
      } catch {
        return {
          source: { kind: 'unavailable' } satisfies AssetSource,
          release: () => undefined,
        };
      } finally {
        if (reporting.get(id) === heard) {
          reporting.delete(id);
          setDownloading(id);
        }
      }
    });
    if (fetched.source.kind === 'received') {
      holders.add({ id, release: fetched.release });
    }
    return fetched.source;
  });
  // The source an import reads, or undefined once its asset failed because none can be read.
  const importSource = Effect.fnUntraced(function* (
    current: number,
    asset: Asset,
    options: Readonly<{
      source: AssetSource;
      download: Download | undefined;
      again: boolean;
    }>,
  ) {
    const { download } = options;
    const read = yield* downloadAgain(asset.id, options);
    // Cancel Import, or the account leaving, while it downloaded copies nothing.
    if (!live(current) || cancelled.has(asset.id)) {
      stopImporting(current, asset.id);
      return undefined;
    }
    const failure = unreadable(read);
    if (failure === undefined && staysInProfile(asset.id, read)) {
      return read;
    }
    stopImporting(current, asset.id);
    yield* failAsset(current, asset, {
      ...failure,
      retry:
        failure?.notDownloaded === true && download !== undefined
          ? { source: read, download, again: true }
          : undefined,
    });
    return undefined;
  });

  // Copies an asset's bytes into Draft storage and completes it in every Draft that has it.
  // `retrying`, for Try Again, turns a failed asset back to importing; with `again`, it downloads
  // a forwarded attachment again first. `keep` keeps a failed file's copy for Try Again.
  const importAsset = (
    asset: Asset,
    source: AssetSource,
    {
      download,
      retrying = false,
      again = false,
      keep = false,
    }: Readonly<{
      download?: Download | undefined;
      retrying?: boolean;
      again?: boolean;
      keep?: boolean;
    }> = {},
  ) =>
    Effect.gen(function* () {
      const current = generation;
      const account = owner;
      if (account === undefined || importing.has(asset.id)) {
        return;
      }
      setImporting(asset.id, true);
      if (retrying) {
        yield* settle(current, asset.id, reimporting);
      }
      const read = yield* importSource(current, asset, {
        source,
        download,
        again,
      });
      if (read === undefined) {
        return;
      }
      const outcome = yield* Effect.result(
        native(
          () => storage.importDraftAsset(account, asset.id, read),
          ImportedSchema,
        ),
      );
      if (Result.isFailure(outcome)) {
        // Native code may have written the bytes before rejecting, as when the device locked; they
        // go before Try Again can import under the same asset. Importing until then, so no editor
        // sees the asset neither importing nor failed meanwhile.
        yield* discardBytes(account, asset.id);
        return yield* importFailed(current, {
          asset,
          source: read,
          download,
          keep,
          failure: outcome.failure,
          wanted: stopImporting(current, asset.id),
        });
      }
      const wanted = stopImporting(current, asset.id);
      if (!wanted || outcome.success.owner !== account) {
        return yield* discardBytes(account, asset.id);
      }
      // Its mailbox may have moved into another Mail Profile while native code read it.
      if (!staysInProfile(asset.id, read)) {
        yield* discardBytes(account, asset.id);
        return yield* failAsset(current, asset, { retry: undefined });
      }
      yield* imported(current, account, { asset, ...outcome.success });
    });

  const importThenPublish = async (
    ...args: Readonly<Parameters<typeof importAsset>>
  ) => {
    const [{ id }] = args;
    reads.set(id, (reads.get(id) ?? 0) + 1);
    await runLogged(importAsset(...args));
    const left = (reads.get(id) ?? 1) - 1;
    if (left === 0) {
      reads.delete(id);
    } else {
      reads.set(id, left);
    }
    releaseHolders();
    schedule();
  };

  // Whether `next` sends from another Mail Profile than `stored`, its version before this edit.
  const leavesProfile = (stored: Draft | undefined, next: Draft) => {
    if (stored === undefined || stored.connection === next.connection) {
      return false;
    }
    const listed = mailboxesOf(registration.getSnapshot().snapshot);
    return (
      profileOf(stored.connection, listed) !==
      profileOf(next.connection, listed)
    );
  };

  // Whether `edited` stays in the Mail Profile of `stored`, and received attachments enter it only
  // from that Profile.
  const keepsProfile = (
    stored: Draft,
    edited: Draft,
    imports: ReadonlyArray<Readonly<{ source: AssetSource }>>,
  ) => {
    const listed = mailboxesOf(registration.getSnapshot().snapshot);
    const profile = profileOf(edited.connection, listed);
    return (
      !leavesProfile(stored, edited) &&
      imports.every(
        ({ source }) =>
          source.kind !== 'received' ||
          profileOf(source.mailbox.connection, listed) === profile,
      )
    );
  };

  // When it resolves true, the Draft store owns each import's `release`, run once that file is
  // added or can no longer be; otherwise the caller still does.
  const fill = async (
    draft: string,
    edit: (draft: Draft) => Draft,
    imports: ReadonlyArray<
      Readonly<{
        asset: Asset;
        source: AssetSource;
        download?: Download | undefined;
        release?: (() => void) | undefined;
        keep?: boolean | undefined;
      }>
    >,
  ) => {
    const current = generation;
    if (
      state.kind !== 'ready' ||
      !state.drafts.some(({ id }) => id === draft)
    ) {
      return false;
    }
    // Decided against the Draft version this edit changes.
    let kept = true;
    // A refused save keeps the content in memory, as for any edit; the caller opens the Draft,
    // whose composer reports the failed save, rather than leaving a hidden one behind.
    await change((drafts) =>
      drafts.map((each) => {
        if (each.id !== draft) {
          return each;
        }
        const edited = edit(each);
        kept = keepsProfile(each, edited, imports);
        return kept ? edited : each;
      }),
    );
    if (!kept || !live(current)) {
      return false;
    }
    for (const { asset, source, download, release: unhold, keep } of imports) {
      if (unhold !== undefined) {
        holders.add({ id: asset.id, release: unhold });
      }
      // Only a client offering Try Again downloads a forwarded file, first when it isn't on the
      // device yet.
      void importThenPublish(asset, source, {
        download: keep === true ? download : undefined,
        again: source.kind === 'unavailable',
        keep: keep === true,
      });
    }
    return true;
  };

  // A journal called after this forget owns the record once storage holds it, even when its pass
  // ran first; while it is pending, removing the older record leaves it for that journal to write.
  const superseded = (id: string, call: number) =>
    recordCalls.get(id) !== call && !unrecorded.has(id);
  const unrecording = Effect.fnUntraced(function* (
    account: string,
    id: string,
    call: number,
  ) {
    if (superseded(id, call)) {
      return;
    }
    yield* Effect.tryPromise({
      try: () => storage.removeComposerRecovery(account, id),
      catch: failureOf,
    });
    if (recordCalls.get(id) === call) {
      recordCalls.delete(id);
    }
  });

  // Whether a conflicting copy made from Draft `id` is in memory only, so `id`'s record may hold
  // its edits alone until storage holds the copy or the copy's own record.
  const holds = (id: string) =>
    state.kind === 'ready' &&
    state.drafts.some(
      (draft) =>
        copied.get(draft.id) === id &&
        !base.some((each) => each.id === draft.id),
    );

  // Removes the records forgets kept whose copies storage now holds; a refused one stays kept.
  const releasing = Effect.fnUntraced(function* (account: string) {
    for (const [id, call] of withheld) {
      if (!holds(id)) {
        yield* unrecording(account, id, call).pipe(
          Effect.andThen(Effect.sync(() => withheld.delete(id))),
          Effect.catchTag('DraftStorageFailure', report),
        );
      }
    }
  });

  const writeRecord = Effect.fnUntraced(function* (
    account: string,
    record: Recovery,
  ) {
    const draft = record.version;
    const document = yield* Schema.encodeEffect(RecoveryRecordSchema)(
      record,
    ).pipe(Effect.mapError(malformed));
    const assets = assetsOf(draft).flatMap((asset) =>
      asset.state === 'complete' ? [asset.id] : [],
    );
    const recorded = yield* native(
      () =>
        storage.writeComposerRecovery(account, draft.id, { document, assets }),
      RecordedSchema,
    );
    if (recorded.owner !== account) {
      return yield* ownerMismatch();
    }
    copied.delete(draft.id);
    // This record replaces any a forget kept for Draft `draft.id`.
    withheld.delete(draft.id);
    if (unrecorded.get(draft.id) === record) {
      unrecorded.delete(draft.id);
    }
  });

  // Writes every record storage has not taken yet, oldest first; one refused stays for the next.
  // `pending` is the call's snapshot: an entry replaced or forgotten meanwhile belongs to a later call.
  const journaling = (current: number, pending: readonly Recovery[]) =>
    Effect.gen(function* () {
      const account = owner;
      let stored = true;
      for (const record of pending) {
        if (!live(current) || account === undefined) {
          return false;
        }
        if (unrecorded.get(record.version.id) === record) {
          const written = yield* writeRecord(account, record).pipe(
            Effect.as(true),
            Effect.catchTag('DraftStorageFailure', (error) =>
              report(error).pipe(Effect.as(false)),
            ),
          );
          stored &&= written;
        }
      }
      if (account !== undefined) {
        yield* releasing(account);
      }
      return stored;
    }).pipe(semaphore.withPermit);

  // The account's previous-run records not yet answered; undefined while storage refuses the read.
  const recovering = (current: number) =>
    Effect.gen(function* () {
      const account = owner;
      if (account === undefined) {
        return [];
      }
      const pending = reading;
      if (pending !== undefined) {
        yield* Effect.tryPromise(() => pending).pipe(Effect.ignore);
      }
      const records = yield* capturing(current, account);
      return live(current)
        ? records.filter(
            ({ version: { id } }) => !recordedThisRun.has(id) && !taken.has(id),
          )
        : [];
    }).pipe(
      // oxlint-disable-next-line promise/prefer-await-to-callbacks -- Effect's typed error channel.
      Effect.catchTag('DraftStorageFailure', (error) =>
        report(error).pipe(Effect.as(undefined)),
      ),
    );

  const forgetting = (current: number, id: string, call: number) =>
    Effect.gen(function* () {
      const account = owner;
      if (!live(current) || account === undefined) {
        return false;
      }
      if (holds(id) && !superseded(id, call)) {
        withheld.set(id, call);
      } else {
        yield* unrecording(account, id, call);
      }
      yield* releasing(account);
      return true;
    }).pipe(
      // oxlint-disable-next-line promise/prefer-await-to-callbacks -- Effect's typed error channel.
      Effect.catchTag('DraftStorageFailure', (error) =>
        report(error).pipe(Effect.as(false)),
      ),
      semaphore.withPermit,
    );

  const follow = () => {
    const next = ownerOf(registration.getSnapshot().snapshot);
    if (next === owner) {
      return;
    }
    generation += 1;
    owner = next;
    revision = 0;
    base = [];
    synced = [];
    outbox = [];
    outboxBase = [];
    sent = [];
    cleanup = [];
    dirty = false;
    previousRun = undefined;
    reading = undefined;
    unrecorded.clear();
    recordCalls.clear();
    copied.clear();
    withheld.clear();
    editors.clear();
    writers.clear();
    known.clear();
    held.clear();
    cancelled.clear();
    release([...retained.keys()]);
    if (importing.size > 0) {
      importing = new Set();
    }
    downloading = new Map();
    reporting.clear();
    releaseHolders();
    publish(next === undefined ? { kind: 'closed' } : { kind: 'loading' });
    if (started && next !== undefined) {
      const opened = runLogged(opening(generation, next));
      void (async () => {
        await opened;
        await background();
      })();
    }
  };
  registration.subscribe(follow);
  follow();

  const readStored = Effect.fnUntraced(function* (
    account: string,
    asset: Readonly<{ id: string; digest: string; type: string }>,
    preview: boolean,
  ): Effect.fn.Return<AssetPreview, DraftStorageFailure> {
    const read: Readonly<{
      uri?: string | null;
      width?: number;
      height?: number;
    }> = yield* native(
      () =>
        storage.readDraftAsset(account, {
          id: asset.id,
          digest: asset.digest,
          type: asset.type,
          preview,
        }),
      preview ? PreviewSchema : VerificationSchema,
    );
    const { uri, width, height } = read;
    if (uri === undefined || uri === null) {
      return { kind: 'verified' };
    }
    return width === undefined || height === undefined
      ? { kind: 'ready', uri }
      : { kind: 'ready', uri, dimensions: { width, height } };
  });

  // Bytes a synchronized Draft names but this device lacks are downloaded first; until that
  // succeeds, the asset is incomplete.
  // Whether a synchronized asset's bytes arrived on this device, verified for this account.
  const fetching = Effect.fnUntraced(function* (
    { current, account }: Readonly<{ current: number; account: string }>,
    remote: NativeDraftSync,
    listed: SyncedAsset,
  ) {
    const fetched = yield* Effect.result(
      native(() => remote.downloadDraftAsset(account, listed), ImportedSchema),
    );
    if (Result.isFailure(fetched)) {
      if (live(current)) {
        notifyRemoval(fetched.failure, sync?.removed);
      }
      return false;
    }
    return (
      fetched.success.owner === account &&
      fetched.success.digest === listed.digest
    );
  });

  const download = Effect.fnUntraced(function* (
    context: Readonly<{ current: number; account: string }>,
    asset: Readonly<{ id: string; digest: string; type: string }>,
    preview: boolean,
  ): Effect.fn.Return<AssetPreview> {
    const { current, account } = context;
    const remote = sync?.native;
    const listed = syncedAssets(syncedDrafts(synced)).get(
      `${asset.id}:${asset.digest}`,
    );
    if (remote === undefined || listed === undefined) {
      return { kind: 'missing' };
    }
    if (!(yield* fetching(context, remote, listed))) {
      return { kind: 'incomplete' };
    }
    // A Draft discarded or edited while the bytes arrived may have been stored without them.
    if (!keeps(current, asset.id)) {
      // Re-entry can retain these bytes even though this read belongs to the earlier session.
      if (owner !== account || !keeps(generation, asset.id)) {
        yield* discardBytes(account, asset.id);
      }
      return { kind: 'missing' };
    }
    return yield* readStored(account, asset, preview).pipe(
      Effect.catchTag('DraftStorageFailure', unavailable),
    );
  });

  const readAsset = Effect.fnUntraced(function* (
    asset: Readonly<{ id: string; digest: string; type: string }>,
    preview: boolean,
  ): Effect.fn.Return<AssetPreview> {
    const current = generation;
    const account = owner;
    if (account === undefined) {
      return { kind: 'missing' };
    }
    return yield* readStored(account, asset, preview).pipe(
      Effect.catchTag('DraftStorageFailure', (error) =>
        rejectionCode(error.cause) === 'attachment-missing'
          ? download({ current, account }, asset, preview)
          : unavailable(error),
      ),
    );
  });

  return {
    getSnapshot: () => state,
    // Whether this device removed Draft `id`, as Send or Discard does, and the open Drafts no longer
    // list it: Product Sync's record still holds it, or is the removal this device published. A
    // removal adopted from another device is no evidence, as Undo Send can return the same Draft
    // there. Undefined when Product Sync never knew the Draft.
    removed: (id: string) => {
      if (
        state.kind !== 'ready' ||
        state.drafts.some((draft) => draft.id === id)
      ) {
        return false;
      }
      const entry = synced.find((each) => each.id === id);
      return entry === undefined
        ? undefined
        : entry.draft !== null || entry.removedHere === true;
    },
    // The Outbox of the open Product Account, oldest Send first.
    getOutbox: () => outbox,
    // The latest sends confirmed for the open Product Account.
    getSent: () => sent,
    getDeliveryCleanup: () =>
      cleanup.filter(({ id }) => {
        const entry = outbox.find((each) => each.id === id);
        return entry === undefined || entry.state === 'failed';
      }),
    prepareDelivery: (id: string, messageId: string) =>
      runLogged(deliveryCleanup(generation, id, messageId)),
    completeDeliveryCleanup: (id: string) =>
      runLogged(deliveryCleanup(generation, id)),
    // Imports running now, by asset; an 'importing' asset outside it was interrupted.
    getImports: () => importing,
    // The bytes received so far of each running import's download, by asset.
    getDownloads: () => downloading,
    // Failed imports Try Again can read again, by asset.
    getRetries: () => retries,
    // A new asset for a file, importing until its bytes are stored.
    prepare,
    // Copies a prepared asset's bytes into Draft storage; every Draft naming it then completes,
    // or fails when the bytes cannot be read or stored. A client offering Try Again passes `keep`,
    // so a failed file's copy stays for it.
    importAsset: (
      asset: Asset,
      source: AssetSource,
      { keep = false }: Readonly<{ keep?: boolean }> = {},
    ) => importThenPublish(asset, source, { keep }),
    // Try Again: reads a failed import's source again, without a picker, turning its asset back to
    // importing wherever it is. Resolves false when the import cannot be retried.
    retryImport: async (id: string) => {
      const entry = retained.get(id);
      if (entry === undefined || importing.has(id)) {
        return false;
      }
      retained.delete(id);
      // Counted as reading before Try Again is no longer retained, so its file stays held.
      const retrying = importThenPublish(entry.asset, entry.source, {
        download: entry.download,
        retrying: true,
        again: entry.again,
        keep: true,
      });
      setRetries();
      await retrying;
      return true;
    },
    // Stops an import; its asset stays in the Draft as cancelled, and is never sent. Removing a
    // file calls it with `removed`, so a failed file's copy goes once no Draft lists it, even
    // before a save.
    cancelImport: async (
      id: string,
      { removed = false }: Readonly<{ removed?: boolean }> = {},
    ) => {
      if (!importing.has(id)) {
        if (removed && retained.has(id) && state.kind === 'ready') {
          removedRetries.add(id);
          releaseRemoved(state.drafts);
        }
        return false;
      }
      cancelled.add(id);
      setImporting(id, false);
      const settled = await runLogged(
        settle(
          generation,
          id,
          finished(({ id: each, name, type }) => ({
            id: each,
            name,
            type,
            state: 'cancelled',
          })),
        ),
      );
      schedule();
      return settled;
    },
    // Attaches files to a Draft that no editor shows yet, such as a received attachment. Resolves
    // true once the Draft holds them, false when the Draft or its account is gone; each file's
    // `release` then runs as for `fill`.
    attach: (draft: string, files: readonly PickedFile[]) => {
      const added = files.map((file) => ({
        asset: prepare(file),
        source: file.source,
        download: file.download,
        release: file.release,
        keep: file.keep,
      }));
      return fill(
        draft,
        (each) => ({
          ...each,
          attachments: [
            ...(each.attachments ?? []),
            ...added.map(({ asset }) => asset),
          ],
        }),
        added,
      );
    },
    // Fills a Draft that no editor shows yet, such as a reply, then imports the prepared assets it
    // now names. Resolves as `attach` does.
    fill,
    // Editors patch their history and return its Drafts so Undo retains newly completed bytes.
    onSettle: (
      editor: (id: string, next: (asset: Asset) => Asset) => readonly Draft[],
    ) => {
      settling.add(editor);
      return () => {
        settling.delete(editor);
      };
    },
    // Checks a complete asset's bytes against its digest; with `preview`, also returns a thumbnail.
    readAsset: (
      asset: Readonly<{ id: string; digest: string; type: string }>,
      { preview = true }: Readonly<{ preview?: boolean }> = {},
    ) => runLogged(readAsset(asset, preview)),
    // Files the person chooses in the system picker, or images on the pasteboard.
    pick: (source: PickSource, current: () => boolean = () => true) =>
      runLogged(
        Effect.gen(function* () {
          const pickedGeneration = generation;
          const files = yield* native(
            () => storage.pickDraftFiles(source),
            PickedSchema,
          );
          const kept =
            live(pickedGeneration) && current()
              ? files.slice(0, pickLimit)
              : [];
          if (kept.length < files.length) {
            yield* Effect.tryPromise({
              try: () =>
                storage.discardPickedDraftFiles(
                  files
                    .slice(kept.length)
                    .flatMap((file) => ('uri' in file ? [file.uri] : [])),
                ),
              catch: failureOf,
            });
          }
          return kept;
        }).pipe(
          Effect.map((files) =>
            files.map((file): PickedFile => ({
              name: file.name,
              type: file.type,
              source:
                'uri' in file
                  ? { kind: 'file', uri: file.uri }
                  : { kind: 'oversized' },
            })),
          ),
          // oxlint-disable-next-line promise/prefer-await-to-callbacks -- Effect's typed error channel.
          Effect.catchTag('DraftStorageFailure', (error) =>
            report(error).pipe(Effect.as<readonly PickedFile[]>([])),
          ),
        ),
      ),
    subscribe: (listener: () => void) => {
      listeners.add(listener);
      return () => {
        listeners.delete(listener);
      };
    },
    load: async () => {
      started = true;
      if (owner !== undefined) {
        await runLogged(opening(generation, owner));
        void background();
      }
    },
    // The composer recovery records an earlier run of this account left on this device, each the
    // unsaved version and any base it was journaled with, as read when its storage opened; a Draft
    // this store journaled, forgot or took meanwhile is left out, whenever storage takes those
    // calls. Resolves undefined while storage refuses that read.
    recovered: () => runLogged(recovering(generation)),
    // Marks the offer of Draft `id`'s previous-run record as answered, so `forget` removes it.
    take: (id: string) => {
      taken.add(id);
    },
    // Keeps `draft` as its composer shows it in a recovery record on this device, with `origin`, the
    // stored version its edits started from, without changing the Drafts; a record refused earlier
    // is written first. Resolves whether every record is stored, leaving one replaced meanwhile to
    // the call that replaced it. A Draft this account's session never listed, as one an editor
    // opened before the Product Account changed, writes nothing.
    journal: (draft: Draft, origin?: Draft, editor?: (id: string) => void) => {
      if (!known.has(draft.id)) {
        return Promise.resolve(false);
      }
      if (editor !== undefined) {
        writers.set(
          draft.id,
          new Set([...(writers.get(draft.id) ?? []), editor]),
        );
      }
      callRecord(draft.id);
      unrecorded.delete(draft.id);
      unrecorded.set(
        draft.id,
        origin === undefined
          ? { version: draft }
          : { version: draft, base: origin },
      );
      return runLogged(journaling(generation, [...unrecorded.values()]));
    },
    // Removes Draft `id`'s recovery record, also while the device is locked; resolves whether it did
    // or a later `journal` took the record over. A closing `editor` leaves the record to another
    // editor still open on that Draft or still open after journaling it, as one a conflict moved to
    // a copy along with `editor`, and a record the previous run left stays until `take` while its
    // Draft is listed.
    forget: (id: string, editor?: (id: string) => void) => {
      if (editor !== undefined) {
        writers.get(id)?.delete(editor);
      }
      if (
        (editor !== undefined && neededBesides(id, editor)) ||
        (!recordedThisRun.has(id) &&
          !taken.has(id) &&
          state.kind === 'ready' &&
          state.drafts.some((draft) => draft.id === id))
      ) {
        return Promise.resolve(true);
      }
      unrecorded.delete(id);
      writers.delete(id);
      return runLogged(forgetting(generation, id, callRecord(id)));
    },
    // Merges Product Sync into this device's Drafts and publishes this device's changes;
    // resolves once no pass is running, rejecting unexpected defects to the caller.
    sync: synchronize,
    // Automatic foreground/background requests consume and log unexpected defects.
    syncInBackground: background,
    // A retry that stores edits whose synchronization failed meanwhile synchronizes them too.
    save: async () => {
      const saved = await runLogged(saving(generation));
      if (saved) {
        schedule();
      }
      return saved;
    },
    // Starts a Draft sending from `mailbox`, with its signature when the store is signed; resolves
    // its identifier, or undefined when Draft storage is not open, the mailbox cannot send for the
    // current Product Account and is not its Profile's Default Sending Identity, or that account
    // changes before creation finishes.
    // `finish`, when supplied, completes an open editor within the request's account fence.
    create: async (
      mailbox: Pick<MailboxConnection, 'id' | 'address'>,
      finish?: () => Promise<boolean>,
    ) => {
      const creating = generation;
      // Bind the request before finishing an open editor; another account can expose the same
      // Gmail connection and address, and sign-out/re-entry also invalidates this request.
      if (finish !== undefined && !(await finish())) {
        return undefined;
      }
      if (!live(creating)) {
        return undefined;
      }
      // The sender may have been chosen before an earlier composer finished saving; it must still
      // be one this Product Account can send from now, or its Profile's Default Sending Identity.
      const listed = mailboxesOf(registration.getSnapshot().snapshot);
      const usable = [
        ...sendingMailboxes(listed, profileOf(mailbox.id, listed)),
        ...listed.filter(({ sendingDefault }) => sendingDefault),
      ].some(
        ({ id, address }) => id === mailbox.id && address === mailbox.address,
      );
      if (!usable) {
        return undefined;
      }
      const identity = signed
        ? listed.find(({ id }) => id === mailbox.id)
        : undefined;
      const created: { id?: string } = {};
      try {
        await change((drafts, { now, id }) => {
          created.id = id;
          return [
            ...drafts,
            {
              id,
              connection: mailbox.id,
              from: mailbox.address,
              to: [],
              cc: [],
              bcc: [],
              subject: '',
              body: emptyDocument,
              ...identitySignature(identity ?? {}),
              updatedAt: now,
            },
          ];
        }, creating);
      } catch (error) {
        // A subscriber can reject after the first save, while the published Draft gains content.
        // Remove only an empty Draft, before subscribers can reject its removal too. A rejected
        // removal notification skips its save, so save again: storage commits before notifying.
        await change(
          (drafts) =>
            drafts.filter(
              (draft) => draft.id !== created.id || !isEmptyDraft(draft),
            ),
          creating,
        )
          .catch(async (cleanupError: unknown) => {
            await logCreationCleanupFailure(cleanupError);
            return runLogged(saving(creating));
          })
          .catch(logCreationCleanupFailure);
        throw error;
      }
      // A Draft started before the Product Account changed belongs to no open store now.
      return live(creating) ? created.id : undefined;
    },
    // Removes an empty Draft nobody opened, at once in memory, so the next successful save drops it
    // even when storage refuses this one. A Draft that gained content is kept.
    abandon: (id: string) =>
      change((drafts) => {
        const abandoned = drafts.find((draft) => draft.id === id);
        return abandoned === undefined || !isEmptyDraft(abandoned)
          ? drafts
          : drafts.filter((draft) => draft !== abandoned);
      }),
    // Whether `update` would decline `draft`, an edit of `previous` that moves the Draft into
    // another Mail Profile, so an editor never counts that version as stored.
    declines: (draft: Draft, previous?: Draft) =>
      state.kind === 'ready' &&
      (previous === undefined || !sameContent(draft, previous)) &&
      leavesProfile(
        state.drafts.find((each) => each.id === draft.id) ?? previous,
        draft,
      ),
    // Replaces a Draft's content; resolves true once it is saved. When another editor changed the
    // Draft since `previous`, its newer version keeps the identifier and this edit becomes a
    // conflicting copy: `moved` learns the copy's identifier at once and again if storage
    // recovery moves it before saving, so the caller keeps editing its own version.
    update: (draft: Draft, previous?: Draft, moved?: (id: string) => void) => {
      let copy: string | undefined = undefined;
      return change(
        // fallow-ignore-next-line complexity -- Each refusal decides against the same stored snapshot.
        (drafts, { now }) => {
          // An editor that changed nothing writes nothing, even where the stored Draft moved on.
          if (previous !== undefined && sameContent(draft, previous)) {
            return drafts;
          }
          // Decide against the same snapshot this edit changes, before notifying any editor.
          const current = drafts.find((each) => each.id === draft.id);
          // A sender change stays within the Draft's Mail Profile, so its recipients and assets
          // never move into another Profile, including as a copy of a deleted Draft.
          if (leavesProfile(current ?? previous, draft)) {
            return drafts;
          }
          // An edit arriving after its Draft was deleted keeps any authored content as a copy.
          if (
            current === undefined &&
            (!known.has(draft.id) || isEmptyDraft(draft))
          ) {
            return drafts;
          }
          const conflict = conflictsWith(current, draft, previous);
          const id = conflict ? copyId(draft.id, drafts) : draft.id;
          if (moved !== undefined) {
            bindEditor(id, moved);
          }
          if (conflict) {
            copy = id;
            if (moved !== undefined) {
              copied.set(id, draft.id);
            }
            return [
              ...drafts,
              { ...draft, id, updatedAt: now, conflict: true as const },
            ];
          }
          return drafts.map((each) =>
            each.id === id ? { ...draft, updatedAt: now } : each,
          );
        },
        generation,
        () => {
          if (copy !== undefined) {
            moved?.(copy);
          }
        },
      );
    },
    // Binds an editor to the Draft it opened before it stores anything, so the editor moves with
    // that Draft and keeps its assets while open.
    hold: (id: string, moved: (id: string) => void) => {
      bindEditor(id, moved);
    },
    // Stops moving an editor that unmounted; its unsaved edits stay in memory for the next save.
    // Failed imports only it held are released.
    release: (moved: (id: string) => void) => {
      for (const [id, bindings] of editors) {
        bindings.delete(moved);
        if (bindings.size === 0) {
          editors.delete(id);
        }
      }
      if (state.kind === 'ready') {
        releaseRemoved(state.drafts);
      }
    },
    // Deletes the Draft named by `target`, which a function resolves once earlier saves land.
    // `expected` is the version the discarding editor shows; another editor's newer content under
    // the same identifier is kept rather than deleted.
    discard: async (
      target: string | (() => string),
      {
        onlyIfEmpty = false,
        expected,
      }: Readonly<{ onlyIfEmpty?: boolean; expected?: () => Draft }> = {},
    ) => {
      const removed = await runLogged(
        removing(
          typeof target === 'string' ? () => target : target,
          generation,
          {
            onlyIfEmpty,
            expected,
          },
        ),
      );
      schedule();
      return removed;
    },
    // Admits the Draft named by `target` to the Outbox exactly as `expected` shows it, the entry
    // made by `admit`, and removes it from the Drafts in the same write. Resolves whether it did.
    admit: async (
      target: string | (() => string),
      expected: () => Draft,
      admit: (draft: Draft) => OutboxEntry,
    ) => {
      const admitted = await runLogged(
        admitting(
          typeof target === 'string' ? () => target : target,
          generation,
          { expected, admit },
        ),
      );
      schedule();
      return admitted;
    },
    // Applies an Outbox step: a changed entry, a confirmed send that removes it, or undefined to
    // refuse. Resolves whether the step holds in storage.
    deliver: (
      id: string,
      step: (entry: OutboxEntry) => OutboxEntry | Sent | undefined,
    ) => runLogged(delivering(generation, id, step)),
    // Returns an Outbox message not awaiting Gmail's answer to the Drafts, only while it is `only`
    // when given. Resolves the Draft's identifier, or false when the message can no longer return.
    // Adds a message that was never a Draft to the Outbox. Resolves whether storage holds it.
    enqueue: async (entry: OutboxEntry) => {
      const enqueued = await runLogged(enqueueing(generation, entry));
      schedule();
      return enqueued;
    },
    restore: async (id: string, only?: OutboxEntry['state']) => {
      const restored = await runLogged(restoring(generation, id, only));
      schedule();
      return restored;
    },
  };
}

export type Drafts = ReturnType<typeof createDrafts>;

// Only an unsaved edit is shown; routine saving stays quiet while typing.
export function draftSaveProblem(state: DraftsState) {
  if (state.kind !== 'ready') {
    return 'failed';
  }
  return state.save === 'failed' || state.save === 'locked'
    ? state.save
    : undefined;
}

export const draftsOf = (state: DraftsState) =>
  state.kind === 'ready' ? Arr.sort(state.drafts, draftOrder) : [];

const draftId = Schema.decodeUnknownOption(Schema.NonEmptyString);
export const draftOf = (state: DraftsState, id: unknown) => {
  const decoded = Option.getOrUndefined(draftId(id));
  return state.kind === 'ready' && decoded !== undefined
    ? state.drafts.find((draft) => draft.id === decoded)
    : undefined;
};
