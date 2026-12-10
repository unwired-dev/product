import type { Translate } from '@private-email/localization';

import * as Arr from 'effect/Array';

import type { Draft, Recipient } from './draft-model.ts';
import type { BodyDocument } from './message-body.ts';

import { firstNameOf, recipientsOf } from './drafts.ts';
import { imageCharacter } from './semantic-document.ts';

// Who made an introduction and the person it introduced, whom the reply goes to. Several possible
// introducers leave the choice to the person.
export type Introduction = Readonly<{
  introducers: Arr.NonEmptyReadonlyArray<Recipient>;
  introduced: Recipient;
}>;

// The words of `text` without case or accents, so "Ondrej" matches "Ondřej".
const wordsOf = (text: string) =>
  text
    .normalize('NFD')
    .replaceAll(/\p{M}/gu, '')
    .toLowerCase()
    .split(/[^\p{L}\p{N}]+/u)
    .filter((word) => word !== '');

// The word a subject names a person by: the first name of their display name, or the first word of
// their address's local part when they have none.
const nameOf = ({ name, address }: Recipient) =>
  wordsOf(
    name === undefined
      ? address.slice(0, address.lastIndexOf('@'))
      : (firstNameOf(name) ?? ''),
  )[0];

// A subject marks an introduction with Intro, Introduction or Introducing, or as "Mara, meet Lena",
// once any leading Re: is gone. A forward is not one: its participants are not the introduction's.
const introductionWords = (subject: string) => {
  const unprefixed = subject.replace(/^(?:\s*re\s*:)+/iu, '');
  return /^\s*fwd?\s*:/iu.test(unprefixed) ||
    !/\b(?:intro|introductions?|introducing)\b|,\s*meet\b/iu.test(unprefixed)
    ? undefined
    : new Set(wordsOf(unprefixed));
};

const same = (one: Recipient, other: Recipient) =>
  one.address.toLowerCase() === other.address.toLowerCase();

// The introduction a received message makes to this person, whose own addresses are `self` and
// `identities`: none unless its subject says it is one and names who it introduces. When the
// subject names one other recipient and not the sender, the sender introduced them; when it names
// the sender alone, the sender was introduced, by the other recipients. A message from a mailing
// list, one whose Reply-To sends the reply elsewhere, or one this person sent makes none.
export const introductionOf = (
  message: Readonly<{ subject: string; headers?: BodyDocument['headers'] }>,
  {
    self,
    identities,
  }: Readonly<{ self: string; identities: readonly string[] }>,
): Introduction | undefined => {
  const headers = message.headers ?? {};
  const subject = introductionWords(message.subject);
  const senders = recipientsOf(headers.from ?? '');
  const [sender] = senders;
  const own = new Set(
    [self, ...identities].map((address) => address.toLowerCase()),
  );
  const isOwn = ({ address }: Recipient) => own.has(address.toLowerCase());
  if (
    subject === undefined ||
    sender === undefined ||
    senders.length > 1 ||
    isOwn(sender) ||
    headers.listId !== undefined ||
    recipientsOf(headers.replyTo ?? '').some((to) => !same(to, sender))
  ) {
    return undefined;
  }
  const recipients = Arr.dedupeWith(
    [...recipientsOf(headers.to ?? ''), ...recipientsOf(headers.cc ?? '')],
    same,
  );
  const others = recipients.filter(
    (recipient) => !isOwn(recipient) && !same(recipient, sender),
  );
  if (!recipients.some(isOwn) || !Arr.isReadonlyArrayNonEmpty(others)) {
    return undefined;
  }
  const named = (recipient: Recipient) => {
    const name = nameOf(recipient);
    return name !== undefined && subject.has(name);
  };
  const introduced = others.filter(named);
  if (named(sender)) {
    return introduced.length === 0
      ? { introducers: others, introduced: sender }
      : undefined;
  }
  const [only] = introduced;
  return only === undefined || introduced.length > 1
    ? undefined
    : { introducers: [sender], introduced: only };
};

type RecipientField = 'to' | 'cc' | 'bcc';

// One recipient Thank and Reply moves, from the field it was in.
export type RecipientMove = Readonly<{
  recipient: Recipient;
  from: RecipientField;
  to: 'to' | 'bcc';
}>;

const fields = ['to', 'cc', 'bcc'] as const;

// Thank and Reply on a reply `draft`, thanking `introducer`: the moves to review, the thank-you line
// it adds, and the Draft once applied. The introducer moves to Bcc and the introduced person to To,
// each once, and every other recipient keeps its field and place; the line becomes the body's first
// paragraph. None when the Draft no longer holds both people, as after the person removed one.
export const thankAndReply = (
  t: Translate,
  draft: Draft,
  {
    introducer,
    introduced,
  }: Readonly<{ introducer: Recipient; introduced: Recipient }>,
) => {
  const placed = (person: Recipient) =>
    fields.flatMap((field) =>
      draft[field]
        .filter((recipient) => same(recipient, person))
        .map((recipient) => ({ field, recipient })),
    )[0];
  const thanked = placed(introducer);
  const replied = placed(introduced);
  if (
    thanked === undefined ||
    replied === undefined ||
    same(introducer, introduced)
  ) {
    return undefined;
  }
  const name = firstNameOf(
    thanked.recipient.name?.replaceAll(imageCharacter, ' ') ?? '',
  );
  const line =
    name === undefined
      ? t('drafts.introduction.thanksUnnamed')
      : t('drafts.introduction.thanks', { name });
  const others = (field: RecipientField) =>
    draft[field].filter(
      (recipient) =>
        !same(recipient, introducer) && !same(recipient, introduced),
    );
  const moves: RecipientMove[] = [
    ...(thanked.field === 'bcc'
      ? []
      : [
          {
            recipient: thanked.recipient,
            from: thanked.field,
            to: 'bcc' as const,
          },
        ]),
    ...(replied.field === 'to'
      ? []
      : [
          {
            recipient: replied.recipient,
            from: replied.field,
            to: 'to' as const,
          },
        ]),
  ];
  return {
    moves,
    line,
    draft: {
      ...draft,
      to: [replied.recipient, ...others('to')],
      cc: others('cc'),
      bcc: [...others('bcc'), thanked.recipient],
      body: [{ kind: 'paragraph', spans: [{ text: line }] }, ...draft.body],
    } satisfies Draft,
  };
};
