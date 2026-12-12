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

// The words of `text` without case or accents, so "Ondrej" matches "Ondřej"; a hyphen or apostrophe
// inside a word keeps it whole, so "Lena" does not match "Lena-Marie".
const wordsOf = (text: string) =>
  text
    .normalize('NFD')
    .replaceAll(/\p{M}/gu, '')
    .toLowerCase()
    .replaceAll(/[\u2010\u2011]/gu, '-')
    .split(/[^\p{L}\p{N}'’-]+/u)
    .map((word) => word.replaceAll(/^['’-]+|['’-]+$/gu, ''))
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
// once any leading Re: is gone; with only "meet", `addressee` is the word before it, which must name
// a recipient, so "Tomorrow, meet Lena" is none. A forward is not one: its participants are not the
// introduction's.
const introductionWords = (subject: string) => {
  const unprefixed = subject.replace(/^(?:\s*re\s*:)+/iu, '');
  // The word before ", meet", found without backtracking so a long subject stays linear.
  const meet = unprefixed.search(/,\s*meet\b/iu);
  const addressee =
    meet < 0
      ? undefined
      : unprefixed.slice(0, meet).trimEnd().split(/\s/u).pop();
  if (
    /^\s*fwd?\s*:/iu.test(unprefixed) ||
    (addressee === undefined &&
      !/\b(?:intro|introductions?|introducing)\b/iu.test(unprefixed))
  ) {
    return undefined;
  }
  return {
    words: new Set(wordsOf(unprefixed)),
    addressee: /\b(?:intro|introductions?|introducing)\b/iu.test(unprefixed)
      ? undefined
      : (wordsOf(addressee ?? '')[0] ?? ''),
  };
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
  const addressed = (recipient: Recipient) =>
    subject.addressee === undefined || nameOf(recipient) === subject.addressee;
  if (
    !recipients.some(isOwn) ||
    !recipients.some(addressed) ||
    !Arr.isReadonlyArrayNonEmpty(others)
  ) {
    return undefined;
  }
  const named = (recipient: Recipient) => {
    const name = nameOf(recipient);
    return name !== undefined && subject.words.has(name);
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

// Who made an introduction and the person it introduced, as Thank and Reply answers them.
export type Introduced = Readonly<{
  introducer: Recipient;
  introduced: Recipient;
}>;

// The introducer a received message from `self`'s point of view lets Thank and Reply thank, and the
// person they introduced. Several possible introducers need the question of who it was first, which
// only the Mac asks yet (through introductionOf).
export const thankedIn = (
  message: Parameters<typeof introductionOf>[0],
  self: string,
  identities: readonly string[],
): Introduced | undefined => {
  const introduction = introductionOf(message, { self, identities });
  if (introduction === undefined) {
    return undefined;
  }
  const [introducer, ...others] = introduction.introducers;
  return others.length > 0
    ? undefined
    : { introducer, introduced: introduction.introduced };
};

// How the reader names a person in Thank and Reply: their first name, or their address without a
// display name.
export const calledBy = ({ name, address }: Recipient) =>
  (name === undefined ? undefined : firstNameOf(name)) ?? address;

type RecipientField = 'to' | 'cc' | 'bcc';

// One recipient Thank and Reply moves, from the field it was in.
export type RecipientMove = Readonly<{
  recipient: Recipient;
  from: RecipientField;
  to: 'to' | 'bcc';
}>;

const fields = ['to', 'cc', 'bcc'] as const;

const plan = (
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
    (thanked.recipient.name ?? introducer.name)?.replaceAll(
      imageCharacter,
      ' ',
    ) ?? '',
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

const sameMoves = (
  one: readonly RecipientMove[],
  other: readonly RecipientMove[],
) =>
  one.length === other.length &&
  one.every(
    (move, index) =>
      other[index] !== undefined &&
      same(move.recipient, other[index].recipient) &&
      move.from === other[index].from &&
      move.to === other[index].to,
  );

// Thank and Reply on a reply `draft`, thanking `introducer`: the moves to review, the thank-you line
// it adds, and `apply`, the edit that makes them on the Draft as it is by then. The introducer moves
// to Bcc and the introduced person to To, each once, and every other recipient keeps its field and
// place; the line becomes the body's first paragraph. None when the Draft no longer holds both
// people, as after the person removed one; `apply` gives none when the moves or line reviewed are no
// longer the ones it would make, so they are reviewed again.
export const thankAndReply = (
  t: Translate,
  draft: Draft,
  people: Readonly<{ introducer: Recipient; introduced: Recipient }>,
) => {
  const planned = plan(t, draft, people);
  return planned === undefined
    ? undefined
    : {
        moves: planned.moves,
        line: planned.line,
        apply: (current: Draft): Draft | undefined => {
          const again = plan(t, current, people);
          return again !== undefined &&
            again.line === planned.line &&
            sameMoves(again.moves, planned.moves)
            ? again.draft
            : undefined;
        },
      };
};
