import * as Arr from 'effect/Array';
import * as Function from 'effect/Function';
import * as Schema from 'effect/Schema';

import type { Recipient } from './draft-model.ts';
import type { Registration } from './registration.ts';
import type { SemanticDocument, Selection } from './semantic-document.ts';

import { firstNameOf } from './drafts.ts';
import { sendableAddress } from './outgoing-message.ts';
import {
  imageCharacter,
  imagesOf,
  insertDocument,
  SemanticDocumentSchema,
} from './semantic-document.ts';
import { createSyncedItems } from './synced-items.ts';

export { randomId } from './synced-items.ts';

const recipientFields = ['to', 'cc', 'bcc'] as const;
type RecipientField = (typeof recipientFields)[number];
const TemplateRecipientsSchema = Schema.Array(
  Schema.Struct({
    name: Schema.optionalKey(Schema.NonEmptyString),
    address: Schema.String.check(Schema.makeFilter(sendableAddress)),
  }),
);

// A Mail Template: a reusable name, subject and body, whose variables are text such as {First Name},
// and the To, Cc and Bcc recipients it proposes. It never carries attachments, Inline Images or
// signatures, and never sends anything.
export const MailTemplateSchema = Schema.Struct({
  name: Schema.String.check(Schema.makeFilter((name) => name.trim() !== '')),
  subject: Schema.String,
  body: SemanticDocumentSchema.check(
    Schema.makeFilter((body) => imagesOf(body).length === 0),
  ),
  to: Schema.optionalKey(TemplateRecipientsSchema),
  cc: Schema.optionalKey(TemplateRecipientsSchema),
  bcc: Schema.optionalKey(TemplateRecipientsSchema),
});
export type MailTemplate = typeof MailTemplateSchema.Type;
type DraftRecipients = Readonly<Record<RecipientField, readonly Recipient[]>>;

// Each recipient `template` proposes, once per address in To, Cc and Bcc order, with the field it
// adds to, or with `held`, the Draft field already holding its address, which skips it.
const proposedRecipients = (draft: DraftRecipients, template: MailTemplate) => {
  const fields = new Map<string, RecipientField>();
  const proposed: Array<{
    recipient: Recipient;
    field: RecipientField;
    held?: RecipientField;
  }> = [];
  for (const field of recipientFields) {
    for (const { address } of draft[field]) {
      const key = address.toLowerCase();
      fields.set(key, fields.get(key) ?? field);
    }
  }
  for (const field of recipientFields) {
    for (const recipient of template[field] ?? []) {
      const key = recipient.address.toLowerCase();
      const held = fields.get(key);
      if (
        !proposed.some((each) => each.recipient.address.toLowerCase() === key)
      ) {
        proposed.push(
          held === undefined
            ? { recipient, field }
            : { recipient, field, held },
        );
      }
    }
  }
  return proposed;
};

// The built-in variables a Draft fills, each written in a template as its name in braces, such as
// {First Name}. My Name has no source yet and stays as written, as does a name in doubled braces.
const variable =
  /\{(?<name>First Name|Full Name|Profile Email|Today[’']s Date)\}/gu;
type TemplateValues = ReadonlyMap<string, string | undefined>;

// The built-in variables in the order a template editor offers them.
export const templateVariables = [
  'First Name',
  'Full Name',
  'My Name',
  'Profile Email',
  'Today’s Date',
] as const;

// The values a Draft gives the built-in variables: its first To recipient's name, whose first word
// is First Name ("Family, Given" gives the first word after the comma), its From address, and
// today written in full in `locale`.
const templateValues = (
  draft: Readonly<{ from: string; to: readonly Recipient[] }>,
  locale: string,
): TemplateValues => {
  const name = draft.to[0]?.name;
  return new Map([
    ['First Name', name === undefined ? undefined : firstNameOf(name)],
    ['Full Name', name],
    ['Profile Email', draft.from],
    [
      'Today’s Date',
      new Intl.DateTimeFormat(locale, { dateStyle: 'long' }).format(Date.now()),
    ],
  ]);
};

// The value of the variable `name`, kept within one line; none for a variable without a value.
const valueOf = (name: string, values: TemplateValues) => {
  const value = values
    .get(name.replace("'", '’'))
    ?.replaceAll(/\r\n?|[\n\u2028\u2029]/gu, ' ')
    .replaceAll(imageCharacter, ' ');
  return value?.trim() === '' ? undefined : value;
};

// `spans` with each built-in variable that has a value replaced by it, as literal text: a value is
// never read as another variable. A variable split between spans takes the formatting of its
// first character.
const fill = <S extends Readonly<{ text: string }>>(
  spans: readonly S[],
  values: TemplateValues,
): S[] => {
  const text = spans.map((span) => span.text).join('');
  const filled = [...text.matchAll(variable)].flatMap((match) => {
    const start = match.index;
    const end = start + match[0].length;
    // A name in doubled braces is not a variable.
    const value =
      text[start - 1] === '{' || text[end] === '}'
        ? undefined
        : valueOf(match[1] ?? '', values);
    return value === undefined ? [] : [{ start, end, value }];
  });
  // The spans and the variables in them, each walked once in order.
  let from = 0;
  let next = 0;
  return spans.flatMap((span) => {
    const start = from;
    const end = start + span.text.length;
    from = end;
    let result = '';
    let at = start;
    for (
      let each = filled[next];
      each !== undefined && each.start < end;
      each = filled[next]
    ) {
      result += text.slice(at, Math.max(at, each.start));
      result += each.start >= start ? each.value : '';
      at = Math.min(each.end, end);
      // A variable that runs on into the next span is finished there.
      if (each.end > end) {
        break;
      }
      next += 1;
    }
    result += text.slice(at, end);
    return result === '' ? [] : [{ ...span, text: result }];
  });
};

// Applies a template to a Draft as one edit, its built-in variables filled from the Draft, with
// today's date written in `locale`: its body goes after the selection without replacing authored
// text, and its subject fills only a Draft without one. Applied to an empty Draft, it gives the
// template's subject and body. `recipients` reports each recipient the template proposes, and the
// new ones follow the Draft's own in their fields.
export const applyTemplate = (
  draft: DraftRecipients &
    Readonly<{
      subject: string;
      body: SemanticDocument;
      from: string;
      locale: string;
    }>,
  selection: Selection,
  template: MailTemplate,
) => {
  const values = templateValues(draft, draft.locale);
  const recipients = proposedRecipients(draft, template);
  const added = (field: RecipientField) => [
    ...draft[field],
    ...recipients.flatMap((each) =>
      each.field === field && each.held === undefined ? [each.recipient] : [],
    ),
  ];
  return {
    recipients,
    to: added('to'),
    cc: added('cc'),
    bcc: added('bcc'),
    subject:
      draft.subject.trim() === ''
        ? (fill([{ text: template.subject }], values)[0]?.text ?? '')
        : draft.subject,
    edit: insertDocument(
      draft.body,
      selection,
      Function.pipe(
        template.body,
        Arr.map((block) => ({ ...block, spans: fill(block.spans, values) })),
      ),
    ),
  };
};

// A stored Mail Template: its identifier and the Mail Profile that owns it. A conflict copy keeps
// this device's edit of a template another device changed first.
export const StoredMailTemplateSchema = Schema.Struct({
  id: Schema.NonEmptyString,
  profile: Schema.NonEmptyString,
  ...MailTemplateSchema.fields,
  conflict: Schema.optionalKey(Schema.Literal(true)),
});
export type StoredMailTemplate = typeof StoredMailTemplateSchema.Type;

const isStored = Schema.is(StoredMailTemplateSchema);
const sameBody = Schema.toEquivalence(SemanticDocumentSchema);
const sameRecipients = Schema.toEquivalence(TemplateRecipientsSchema);
// Whether two templates have the same name, subject, body and recipients.
export const sameContent = (a: MailTemplate, b: MailTemplate) =>
  a.name === b.name &&
  a.subject === b.subject &&
  sameBody(a.body, b.body) &&
  recipientFields.every((field) =>
    sameRecipients(a[field] ?? [], b[field] ?? []),
  );

// The signed-in Product Account's Mail Templates on this device: one document native code keeps
// encrypted for the account that wrote it, like its Drafts. Every call rejects with 'locked' while
// the device is locked.
export interface NativeMailTemplates {
  // Resolves `{ owner, revision, document }`; `document` is null when the account has none.
  readonly openMailTemplates: () => Promise<unknown>;
  // Replaces the document only from `expectedRevision` and resolves `{ owner, revision }`.
  readonly commitMailTemplates: (
    owner: string,
    expectedRevision: number,
    document: string,
  ) => Promise<unknown>;
}

// The account's Mail Templates in Private Sync, one record per template.
// Native code seals each record to the account and an opaque identifier derived from the
// template's, so Convex holds only ciphertext. Every call rejects with 'unavailable' while this
// device holds no keys or Product Sign-In session.
export interface NativeMailTemplateSync {
  // Resolves `{ owner, records: [{ id, version, updatedAt, template }], unreadable }`, `template`
  // being the JSON the record seals. `unreadable` names the templates of `known` whose record
  // exists but does not open here.
  readonly pullMailTemplates: (
    owner: string,
    known: readonly string[],
  ) => Promise<unknown>;
  // Writes template `id`'s record, sealing `template` (the template or its removal, as JSON), only
  // while it is still at `expectedUpdatedAt` (absent: while there is none). Resolves
  // `{ owner, committed, updatedAt? }`.
  readonly pushMailTemplate: (
    owner: string,
    record: Readonly<{
      id: string;
      version: number;
      template: string | null;
      expectedUpdatedAt?: number;
    }>,
  ) => Promise<unknown>;
}

// Each Mail Profile's Mail Templates, stored on this device without network access. With `sync`,
// they also synchronize through Private Sync: after each change and on `synchronize`.
export function createMailTemplates(
  storage: NativeMailTemplates,
  registration: Pick<Registration, 'getSnapshot'>,
  sync?: Readonly<{
    native: NativeMailTemplateSync;
    // Called when native code purged the account because this device was removed.
    removed?: () => void;
    // Adopts a key epoch another device's removal moved the account to.
    adoptKeyRotation?: () => Promise<unknown>;
  }>,
) {
  const items = createSyncedItems(
    {
      what: 'Mail Template',
      item: StoredMailTemplateSchema,
      keys: { items: 'templates', item: 'template' },
      storage: {
        open: () => storage.openMailTemplates(),
        commit: (owner, expectedRevision, document) =>
          storage.commitMailTemplates(owner, expectedRevision, document),
      },
    },
    registration,
    sync === undefined
      ? undefined
      : {
          ...sync,
          native: {
            pull: (owner, known) => sync.native.pullMailTemplates(owner, known),
            push: (owner, { content, ...record }) =>
              sync.native.pushMailTemplate(owner, {
                ...record,
                template: content,
              }),
          },
        },
  );
  return {
    // `profile`'s templates, each saying whether it has a change Private Sync does not hold yet, or
    // undefined while storage cannot read them.
    templates: items.items,
    // Adds a template to `profile`, or replaces its template with the same id. Resolves whether
    // storage holds it; a template the model refuses, or whose id native code could not publish,
    // is never stored. With `expected`, it replaces only a stored template still holding that
    // name, subject, body and recipients, so an edit never overwrites, or brings back, a newer
    // version; with `null`, it stores the template only while none has its id.
    save: (
      profile: string,
      template: MailTemplate & Readonly<{ id: string }>,
      expected?: MailTemplate | null,
    ) => {
      const stored = { ...template, profile };
      return isStored(stored)
        ? items.save(stored, (current) => {
            if (expected === undefined) {
              return true;
            }
            return expected === null
              ? current === undefined
              : current !== undefined && sameContent(current, expected);
          })
        : Promise.resolve(false);
    },
    // Removes `profile`'s template `id`. Resolves whether storage no longer holds it.
    remove: (profile: string, id: string) => items.remove(profile, id),
    // Merges Private Sync into this device's templates and publishes this device's changes;
    // resolves once no pass is running.
    synchronize: items.synchronize,
  };
}
