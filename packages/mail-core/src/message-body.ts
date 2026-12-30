import {
  normalizeEncoding,
  TextDecoder as LegacyTextDecoder,
} from '@exodus/bytes/encoding-lite.js';
import * as Arr from 'effect/Array';
import * as DateTime from 'effect/DateTime';
import * as Effect from 'effect/Effect';
import * as Base64Url from 'effect/encoding/Base64Url';
import * as Option from 'effect/Option';
import * as Order from 'effect/Order';
import * as Predicate from 'effect/Predicate';
import * as Result from 'effect/Result';
import * as Schema from 'effect/Schema';

import type { BodyDocument } from './body-document.ts';
import type { InlineImage } from './html-sanitizer.ts';

import { inlineImageLimits, inspectImage } from './inline-images.ts';

export type { BodyDocument } from './body-document.ts';
export {
  decodeBodyDocument,
  encodeBodyDocument,
  sameBody,
} from './body-document.ts';
export type { BodyLink, InlineImage } from './html-sanitizer.ts';
export { labelImagePlaceholders } from './html-sanitizer.ts';
export type { BodySpan, ReadableBody } from './readable-text.ts';
export { unescapeHtml } from './readable-text.ts';
export type {
  MessagePresentation,
  PrintedMessage,
} from './message-presentation.ts';
export {
  contentIdsOf,
  decodeMessageContentSize,
  decodeMessageFitShift,
  decodeRemoteImagePositions,
  presentation,
  printedMessageDocument,
} from './message-presentation.ts';

// Safari's page zoom levels, in percent, which Message Zoom offers.
export const messageZooms = [
  50, 75, 85, 100, 115, 125, 150, 175, 200, 250, 300,
] as const;

// One part of a Gmail `format=full` or `format=metadata` message.
export interface GmailPart {
  readonly mimeType?: string;
  readonly filename?: string;
  readonly headers?: ReadonlyArray<Readonly<{ name: string; value: string }>>;
  readonly body?: Readonly<{
    data?: string;
    attachmentId?: string;
    size: number;
  }>;
  readonly parts?: readonly GmailPart[];
}
const GmailPartSchema = Schema.Struct({
  mimeType: Schema.optionalKey(Schema.String),
  filename: Schema.optionalKey(Schema.String),
  headers: Schema.optionalKey(
    Schema.Array(Schema.Struct({ name: Schema.String, value: Schema.String })),
  ),
  body: Schema.optionalKey(
    Schema.Struct({
      size: Schema.Int.check(Schema.isGreaterThanOrEqualTo(0)),
      data: Schema.optionalKey(Schema.String),
      attachmentId: Schema.optionalKey(
        Schema.String.check(Schema.isPattern(/^[\w-]+$/u)),
      ),
    }),
  ),
  parts: Schema.optionalKey(
    Schema.Array(
      Schema.suspend((): Schema.Codec<GmailPart> => GmailPartSchema),
    ),
  ),
});

// Real messages nest a few multipart levels. A larger tree is refused before the recursive part
// decoder and the body traversals run, so a crafted message fails as malformed instead of
// exhausting the stack. Every part counts, including discarded attachment subtrees.
const mimeTreeLimits = { depth: 32, parts: 10_000 };

const childParts = (part: unknown): readonly unknown[] =>
  Predicate.hasProperty(part, 'parts') && Array.isArray(part.parts)
    ? part.parts
    : [];

const withinMimeLimits = (payload: unknown) => {
  let level = [payload];
  let parts = 0;
  for (let depth = 0; level.length > 0; depth += 1) {
    parts += level.length;
    if (depth > mimeTreeLimits.depth || parts > mimeTreeLimits.parts) {
      return false;
    }
    level = level.flatMap(childParts);
  }
  return true;
};

export const decodeFullMessage = Schema.decodeUnknownEffect(
  Schema.fromJsonString(
    Schema.Struct({
      id: Schema.String,
      payload: Schema.Unknown.check(
        Schema.makeFilter(withinMimeLimits, {
          message: `more than ${mimeTreeLimits.depth} nested or ${mimeTreeLimits.parts} MIME parts`,
        }),
      ).pipe(Schema.decodeTo(GmailPartSchema)),
    }),
  ),
);

// Sender-controlled MIME metadata a message may carry before any of it is parsed. A type and
// subtype are at most 127 characters each (RFC 6838); a header name and a Content-ID fit one
// 998-character line (RFC 5322). Values are bounded well above real mail; header count and
// total header text leave room for several headers on each of the 10,000 parts admitted above.
// Metadata is never truncated: hiding a declaration could change the body.
const metadataLimits = {
  mimeType: 255,
  name: 998,
  contentId: 998,
  value: 256 * 1024,
  headers: 100_000,
  text: 4 * 1024 * 1024,
};

export const withinMetadataBudgets = (payload: GmailPart) => {
  let headers = 0;
  let text = 0;
  const parts = [payload];
  for (const part of parts) {
    parts.push(...(part.parts ?? []));
    if ((part.mimeType?.length ?? 0) > metadataLimits.mimeType) {
      return false;
    }
    for (const { name, value } of part.headers ?? []) {
      headers += 1;
      text += name.length + value.length;
      if (
        headers > metadataLimits.headers ||
        text > metadataLimits.text ||
        name.length > metadataLimits.name ||
        value.length > metadataLimits.value ||
        (value.length > metadataLimits.contentId &&
          name.toLowerCase() === 'content-id')
      ) {
        return false;
      }
    }
  }
  return true;
};

export const decodeAttachment = Schema.decodeUnknownEffect(
  Schema.fromJsonString(
    Schema.Struct({
      data: Schema.String,
      size: Schema.Int.check(Schema.isGreaterThanOrEqualTo(0)),
    }),
  ),
);

// The native cache's reply; an unreadable document reads as none and is fetched again.
export const decodeCachedBody = Schema.decodeUnknownEffect(
  Schema.Struct({ document: Schema.NullOr(Schema.String) }),
);

export const header = (part: GmailPart, name: string) =>
  part.headers?.find((candidate) => candidate.name.toLowerCase() === name)
    ?.value ?? '';

// Sender-controlled header text kept for a response; recipient parsing is linear in it.
const responseHeaderLimit = 64 * 1024;

// A message's top-level headers that Reply, Reply All, Forward and Unsubscribe read; each present
// one is kept.
export const responseHeadersOf = (
  payload: GmailPart,
): NonNullable<BodyDocument['headers']> => {
  const names = {
    from: 'from',
    replyTo: 'reply-to',
    to: 'to',
    cc: 'cc',
    date: 'date',
    messageId: 'message-id',
    inReplyTo: 'in-reply-to',
    references: 'references',
    listId: 'list-id',
    listUnsubscribe: 'list-unsubscribe',
    listUnsubscribePost: 'list-unsubscribe-post',
  } as const;
  const headers: Record<string, string> = {};
  for (const [key, name] of Object.entries(names)) {
    const value = payload.headers?.find(
      (candidate) => candidate.name.toLowerCase() === name,
    )?.value;
    if (value !== undefined && value.length <= responseHeaderLimit) {
      headers[key] = value;
    }
  }
  return headers;
};

const headerValues = (part: GmailPart, name: string) =>
  (part.headers ?? [])
    .filter((candidate) => candidate.name.toLowerCase() === name)
    .map(({ value }) => value);

const commentNesting = new Map([
  ['(', 1],
  [')', -1],
]);

// The offset after a nested comment; an unterminated comment has no valid end.
const commentEnd = (value: string, from: number) => {
  let depth = 1;
  let at = from;
  while (at < value.length && depth > 0) {
    const character = value[at] ?? '';
    depth += commentNesting.get(character) ?? 0;
    at += character === '\\' ? 2 : 1;
  }
  return depth === 0 ? at : undefined;
};

// The comments, stray parentheses and semicolons outside quoted strings, found in one pass, each with
// the offset after it; a stray parenthesis and a comment that never closes have none. A quoted
// string that never closes is ordinary text, and so is every later quote its scan consumed as an
// escape: rescanning from those would be quadratic in sender-controlled text.
function* headerDelimiters(value: string) {
  const quoted = /"(?:\\.|[^"\\])*/uy;
  let unterminated = -1;
  let unclosed = false;
  for (let at = 0; at < value.length; at += 1) {
    const character = value[at];
    if (character === ';') {
      yield { at, end: at + 1 };
    } else if (character === ')') {
      yield { at, end: undefined };
    } else if (character === '(') {
      const end: number | undefined = unclosed
        ? undefined
        : commentEnd(value, at + 1);
      unclosed = end === undefined;
      yield { at, end };
      at = (end ?? at + 1) - 1;
    } else if (character === '"' && at > unterminated) {
      quoted.lastIndex = at;
      quoted.exec(value);
      if (value[quoted.lastIndex] === '"') {
        at = quoted.lastIndex;
      } else {
        unterminated = quoted.lastIndex;
      }
    }
  }
}

// RFC comments may be nested and may escape parentheses; they are not header tokens.
// Comments become the separator, empty by default; a Content-ID passes a space so a comment
// inside the ID leaves whitespace there instead of joining its halves.
export const withoutComments = (value: string, separator = '') => {
  let from = 0;
  let output = '';
  for (const { at, end } of headerDelimiters(value)) {
    if (value[at] !== ';') {
      if (end === undefined) {
        return '';
      }
      output += value.slice(from, at) + separator;
      from = end;
    }
  }
  return output + value.slice(from);
};

// A header's last bracketed part, or the whole header without brackets.
export const bracketedOf = (value: string) =>
  value
    .slice(value.lastIndexOf('<') + 1)
    .replace(/>.*$/su, '')
    .trim();

// An RFC 2919 list identifier: dot-atom text with a label and a namespace, which no URI with a
// scheme matches.
const listIdentifier =
  /^[\w!#$%&'*+/=?^`{|}~-]+(?:\.[\w!#$%&'*+/=?^`{|}~-]+)+$/u;

// The Mailing List Identity a List-Id header conveys: its bracketed identifier without case, or
// undefined. RFC 2919 lets whitespace sit around the identifier's dots; it is no part of the
// identifier. Elsewhere, as where a comment was, it leaves the identifier invalid.
export const mailingListOf = (listId: string) => {
  const uncommented = withoutComments(listId, ' ');
  const identifier = uncommented.includes('<')
    ? bracketedOf(uncommented)
        .split('.')
        .map((atom) => atom.trim())
        .join('.')
    : '';
  return listIdentifier.test(identifier) ? identifier.toLowerCase() : undefined;
};

const headerToken = (value: string) =>
  /^\s*(?<token>[\w/-]+)(?=\s|;|$)/u
    .exec(withoutComments(value))?.[1]
    ?.toLowerCase() ?? '';

const mimeType = (part: GmailPart) => {
  const types = headerValues(part, 'content-type').map(headerToken);
  if (types.length === 0) {
    return part.mimeType?.toLowerCase() ?? '';
  }
  return types.every((type) => type === types[0]) ? (types[0] ?? '') : '';
};

// Whether a message's top-level Content-Type is `multipart/mixed`: the Inbox's sign, from a
// metadata read that names no parts, that the message has an attachment. Inline images sent as
// `multipart/mixed` and list footers read as one; an attachment in another container does not.
export const mixedContent = (part: GmailPart) =>
  mimeType(part) === 'multipart/mixed';

// Any present disposition other than a recognized inline one, including a malformed or
// extension value, keeps a part out of the body and out of prefetch.
// Every Content-Disposition token a part carries. Untrusted parts can repeat the header, so
// each occurrence counts, never only the first.
const dispositions = (part: GmailPart) =>
  headerValues(part, 'content-disposition').map(headerToken);

// Inline only when it declares a disposition and every occurrence is a recognized inline one.
const declaredInline = (part: GmailPart) => {
  const tokens = dispositions(part);
  return tokens.length > 0 && tokens.every((token) => token === 'inline');
};

const isAttachment = (part: GmailPart) =>
  dispositions(part).some((token) => token !== 'inline');

// Attached messages and attachment subtrees never supply the body or its inline images.
const isContainerOutsideBody = (part: GmailPart) =>
  isAttachment(part) ||
  mimeType(part) === 'message/rfc822' ||
  ((part.parts ?? []).length > 0 && (part.filename ?? '') !== '');

// Parts never searched for the body: attachments, attached messages and named files.
const outsideBody = (part: GmailPart) =>
  isContainerOutsideBody(part) || (part.filename ?? '') !== '';

// Multipart containers searched for the body and its inline images. Signed and report
// containers carry an ordinary readable first part; an unrecognized or extension container,
// such as multipart/x-*, contributes nothing without an explicit attachment download.
const recognizedContainers = new Set([
  'multipart/mixed',
  'multipart/related',
  'multipart/alternative',
  'multipart/signed',
  'multipart/report',
]);

// Children that can carry the body or its inline images. Only the first part of a signed or
// report container is message content; later parts are its signature or report data.
const firstPartOnly = new Set(['multipart/signed', 'multipart/report']);

const contentChildren = (part: GmailPart) => {
  const type = mimeType(part);
  if (!recognizedContainers.has(type)) {
    return [];
  }
  const children = part.parts ?? [];
  return firstPartOnly.has(type) ? children.slice(0, 1) : children;
};

// Readable leaves in document order, each with the multipart scopes enclosing it.
const readableLeaves = (
  part: GmailPart,
  ancestors: readonly GmailPart[] = [],
): ReadonlyArray<
  Readonly<{ part: GmailPart; ancestors: readonly GmailPart[] }>
> => {
  if (outsideBody(part)) {
    return [];
  }
  if (!mimeType(part).startsWith('multipart/')) {
    return [{ part, ancestors }];
  }
  return contentChildren(part).flatMap((child) =>
    readableLeaves(child, [...ancestors, part]),
  );
};

// The message's readable alternatives: HTML and plain text outside attachments and attached
// messages, with the scopes around the HTML part for inline image resolution.
export function bodyParts(payload: GmailPart): Readonly<{
  html?: GmailPart;
  text?: GmailPart;
  path: readonly GmailPart[];
}> {
  const leaves = readableLeaves(payload);
  const html = leaves.find(({ part }) => mimeType(part) === 'text/html');
  const text = leaves.find(({ part }) => mimeType(part) === 'text/plain');
  return {
    ...(html === undefined ? {} : { html: html.part }),
    ...(text === undefined ? {} : { text: text.part }),
    path: html?.ancestors ?? [],
  };
}

// A Content-ID without its surrounding comments, folding whitespace and angle brackets. Whitespace
// inside the ID is malformed, so it never matches a reference.
const contentIdOf = (part: GmailPart) => {
  const ids = headerValues(part, 'content-id').map((value) => {
    const id = withoutComments(value, ' ').trim().replaceAll(/^<|>$/gu, '');
    return /\s/u.test(id) ? '' : id;
  });
  return ids.every((id) => id === ids[0]) ? (ids[0] ?? '') : '';
};

// Image parts eligible under one MIME scope, skipping attachments and attached messages. An
// inline image leaf may carry a filename.
// Content the reader discarded: every child of an alternative container off the selected path,
// whatever its type, and any other related or alternative subtree.
const isOtherAlternative = (
  part: GmailPart,
  enclosingType: string,
  path: readonly GmailPart[],
) =>
  !path.includes(part) &&
  (enclosingType === 'multipart/alternative' ||
    ['multipart/related', 'multipart/alternative'].includes(mimeType(part)));

const isNamedImageAttachment = (part: GmailPart, enclosingType: string) =>
  (part.filename ?? '') !== '' &&
  enclosingType !== 'multipart/related' &&
  !declaredInline(part);

const collectImage = (part: GmailPart, found: Map<string, GmailPart>) => {
  const contentId = contentIdOf(part);
  if (contentId !== '' && !found.has(contentId)) {
    found.set(contentId, part);
  }
};

const imagesUnder = (
  scope: GmailPart,
  path: readonly GmailPart[],
  found: Map<string, GmailPart>,
) => {
  const visit = (part: GmailPart, enclosingType: string) => {
    if (
      isContainerOutsideBody(part) ||
      isOtherAlternative(part, enclosingType, path)
    ) {
      return;
    }
    const type = mimeType(part);
    const children = part.parts ?? [];
    if (type.startsWith('image/') && children.length === 0) {
      if (isNamedImageAttachment(part, enclosingType)) {
        return;
      }
      collectImage(part, found);
    }
    for (const child of contentChildren(part)) {
      visit(child, type);
    }
  };
  visit(scope, '');
};

// Inline image parts by Content-ID: the HTML part's nearest enclosing scope first, then each
// outer scope, so the closest related part wins.
export function inlineImageParts(
  path: readonly GmailPart[],
): ReadonlyMap<string, GmailPart> {
  const found = new Map<string, GmailPart>();
  for (const scope of Arr.reverse(path)) {
    imagesUnder(scope, path, found);
  }
  return found;
}

// ponytail: Gmail's own per-message limit; larger attachments are not offered on this device.
export const attachmentLimit = 25 * 1024 * 1024;

// Count a Unicode code point without depending on a host TextEncoder polyfill.
const filenameBytes = (character: string) => {
  const point = character.codePointAt(0) ?? 0;
  if (point <= 127) {
    return 1;
  }
  if (point <= 2047) {
    return 2;
  }
  if (point <= 65_535) {
    return 3;
  }
  return 4;
};

// A name that is safe to show and to use as a file name: no path separators, control or
// direction-overriding characters, no leading dot, and a bounded length that cannot expose
// an earlier extension when the real one cannot be kept.
// Bound sender-supplied names before normalization, cleanup and code-point expansion.
const filenameInput = { head: 960, tail: 64 };

export const safeFilename = (name: string) => {
  // The discarded middle may contain the real suffix. Only the tail may supply a dot,
  // even if cleaning its padding leaves the head below the output bounds.
  const bounded =
    name.length > filenameInput.head + filenameInput.tail
      ? name.slice(0, filenameInput.head).replaceAll('.', '_') +
        name.slice(-filenameInput.tail)
      : name;
  // Bounding can split a surrogate pair; lone surrogates are dropped with other format characters.
  const cleaned = bounded
    .normalize('NFC')
    .replaceAll(/[\p{Cc}\p{Cf}\p{Cs}\u2028\u2029]/gu, '')
    .replaceAll(/[/\\:]/gu, '_')
    .replaceAll(/\s+/gu, ' ')
    .replace(/^[\s.]+/u, '')
    .replace(/[\s.]+$/u, '');
  const characters = [...cleaned];
  if (
    characters.length <= 120 &&
    characters.reduce(
      (bytes, character) => bytes + filenameBytes(character),
      0,
    ) <= 255
  ) {
    return cleaned === '' ? 'attachment' : cleaned;
  }
  const extension = /\.[^.\s]{1,16}$/u.exec(cleaned)?.[0] ?? '';
  const ending = [...extension];
  let bytes = ending.reduce(
    (size, character) => size + filenameBytes(character),
    0,
  );
  const prefix: string[] = [];
  for (const character of characters.slice(
    0,
    characters.length - ending.length,
  )) {
    if (
      prefix.length + ending.length === 120 ||
      bytes + filenameBytes(character) > 255
    ) {
      break;
    }
    prefix.push(character);
    bytes += filenameBytes(character);
  }
  // Without its real extension, a shortened name must not end in an earlier one.
  return (
    (extension === ''
      ? prefix.join('').replaceAll('.', '_')
      : prefix.join('')) + extension
  );
};

// Gmail's type and every Content-Type header name the same media type.
const consistentType = (part: GmailPart) => {
  const types = [
    ...(part.mimeType === undefined ? [] : [part.mimeType.toLowerCase()]),
    ...headerValues(part, 'content-type').map(headerToken),
  ];
  return (
    types.length > 0 && types.every((type) => type !== '' && type === types[0])
  );
};

const attachedMessage = (part: GmailPart) =>
  part.mimeType?.toLowerCase() === 'message/rfc822' ||
  headerValues(part, 'content-type')
    .map(headerToken)
    .includes('message/rfc822');

// Leaf parts with their child-index locators, never descending into attached messages.
const attachmentLeaves = (
  part: GmailPart,
  locator: readonly number[],
): ReadonlyArray<Readonly<{ part: GmailPart; locator: readonly number[] }>> => {
  const children = part.parts ?? [];
  // Attached messages, however any of their type declarations names them, and containers whose
  // declarations contradict each other are never searched for attachments.
  if (attachedMessage(part) || (children.length > 0 && !consistentType(part))) {
    return [];
  }
  return children.length === 0
    ? [{ part, locator }]
    : children.flatMap((child, index) =>
        attachmentLeaves(child, [...locator, index]),
      );
};

// The largest iCalendar part read for a meeting invitation.
const calendarLimit = 256 * 1024;

// The part locator a provider gives a meeting message's calendar that only the message's own MIME
// carries, as Graph does.
export const messageCalendar = '$value';

// Whether a leaf's type can make it a meeting invitation's calendar.
export const calendarType = (part: GmailPart) =>
  ['text/calendar', 'application/ics'].includes(mimeType(part));

const invitationPart = (payload: GmailPart) => {
  const leaves = attachmentLeaves(payload, [0]).map(({ part }) => part);
  return (
    leaves.find((part) => part.body?.attachmentId === messageCalendar) ??
    leaves.find((part) => mimeType(part) === 'text/calendar') ??
    leaves.find((part) => mimeType(part) === 'application/ics')
  );
};

// Whether the provider listed the invitation without its body, so that it is not loaded, rather
// than absent.
export const missesInvitation = (payload: GmailPart) => {
  const part = invitationPart(payload);
  return part !== undefined && part.body === undefined;
};

// The message's meeting invitation part outside attached messages: a provider's message calendar,
// else its first `text/calendar` leaf, or else an `application/ics` attachment, when it fits the
// limit.
export function calendarPart(payload: GmailPart) {
  const found = invitationPart(payload);
  const size = found?.body?.size;
  return size === undefined || size > calendarLimit ? undefined : found;
}

const namedOrAttached = (part: GmailPart) =>
  (part.filename ?? '') !== '' || isAttachment(part);

// Received attachments in MIME order, located by child indexes from the payload: named or
// attachment-disposition leaves outside attached messages, except the readable body and the
// inline images its HTML can resolve.
export function receivedAttachments(payload: GmailPart) {
  const { html, text, path } = bodyParts(payload);
  const body = new Set<GmailPart>([
    ...(html === undefined ? [] : [html]),
    ...(text === undefined ? [] : [text]),
    ...inlineImageParts(path).values(),
  ]);
  return attachmentLeaves(payload, [0]).flatMap(({ part, locator }) =>
    body.has(part) || part.body === undefined || !namedOrAttached(part)
      ? []
      : [
          {
            locator: locator.join('.'),
            name: safeFilename(part.filename ?? ''),
            mimeType: mimeType(part) || 'application/octet-stream',
            size: part.body.size,
            part,
          },
        ],
  );
}

const mimeToken = "[!#$%&'*+.^_`|~0-9A-Za-z-]+";

// A header split at each `;` outside its quoted strings and comments.
const headerSegments = (value: string) => {
  const segments: string[] = [];
  let start = 0;
  for (const { at, end } of headerDelimiters(value)) {
    if (value[at] === ';' && end !== undefined) {
      segments.push(value.slice(start, at));
      start = end;
    }
  }
  return [...segments, value.slice(start)];
};

const looseParameter =
  /^\s*(?<name>[^\s=("]+)\s*=\s*(?:"(?<quoted>(?:[^"\\]|\\.)*)"|(?<token>[^;\s]+))/u;

// A header's parameters by lower-cased name as `headerParameters` separates them, but read as far
// as they go where senders break the grammar, such as an unquoted name that is not ASCII.
export const looseParameters = (value: string) => {
  const parameters = new Map<string, string>();
  for (const segment of headerSegments(value).slice(1)) {
    // Positional, since packaged hosts can drop named capture groups.
    const [, name = '', quoted, token = ''] =
      looseParameter.exec(segment) ??
      looseParameter.exec(withoutComments(segment)) ??
      [];
    const key = name.toLowerCase();
    if (key !== '' && !parameters.has(key)) {
      parameters.set(
        key,
        quoted?.replaceAll(/\\(?<escaped>.)/gu, '$1') ?? token,
      );
    }
  }
  return parameters;
};

// A header's parameters by lower-cased name, read structurally after its leading token: comments
// are removed and quoted values are consumed whole, so a name inside another parameter's value or
// a longer name that ends in it never matches. The first occurrence of a name wins.
const headerParameters = (value: string) => {
  const bare = withoutComments(value.replaceAll(/\r\n(?=[ \t])/gu, ''));
  const parameters = new Map<string, string>();
  const leading = new RegExp(
    `^[ \\t]*${mimeToken}(?:/${mimeToken})?(?=[ \\t]*(?:;|$))`,
    'u',
  ).exec(bare);
  const next = new RegExp(
    `[ \\t]*;[ \\t]*(${mimeToken})[ \\t]*=[ \\t]*(${mimeToken}|"(?:[^"\\\\\\r\\n]|\\\\[^\\r\\n])*")[ \\t]*(?=;|$)`,
    'uy',
  );
  let consumed = leading?.[0].length ?? bare.length;
  next.lastIndex = consumed;
  for (let match = next.exec(bare); match !== null; match = next.exec(bare)) {
    consumed = next.lastIndex;
    const name = (match[1] ?? '').toLowerCase();
    const raw = match[2] ?? '';
    if (!parameters.has(name)) {
      parameters.set(
        name,
        raw.startsWith('"')
          ? raw.slice(1, -1).replaceAll(/\\(?<escaped>.)/gu, '$<escaped>')
          : raw,
      );
    }
  }
  return {
    parameters,
    wellFormed: leading !== null && /^[ \t]*$/u.test(bare.slice(consumed)),
  };
};

// Whether a MIME header names a part, also with an encoded or continued name such as `name*0`. As
// in Swift, a name that belongs on the other header counts only when this one is malformed.
const namedByHeader = (part: GmailPart) =>
  [
    { field: 'content-type', own: 'name' },
    { field: 'content-disposition', own: 'filename' },
  ].some(({ field, own }) =>
    headerValues(part, field).some((value) => {
      const { wellFormed } = headerParameters(value);
      return [...looseParameters(value).keys()].some((key) => {
        const [name = ''] = key.split('*');
        return name === own || (!wellFormed && /^(?:file)?name$/u.test(name));
      });
    }),
  );

// Whether the provider listed a file without its body, so that the received
// attachments are not all known. A named inline image counts too: a forward could not copy it.
export const missesAttachments = (payload: GmailPart) =>
  attachmentLeaves(payload, [0]).some(
    ({ part }) =>
      part.body === undefined && (namedOrAttached(part) || namedByHeader(part)),
  );

const wellFormedHeaders = (part: GmailPart) =>
  ['content-type', 'content-disposition'].every((name) =>
    headerValues(part, name).every(
      (value) => headerParameters(value).wellFormed,
    ),
  );

// Prefetch reads only messages Gmail reports as one plain-text or HTML part with wholly well-
// formed MIME headers within their budgets; any other header keeps the body on demand.
export const singleReadablePart = (payload: GmailPart) =>
  withinMetadataBudgets(payload) &&
  (mimeType(payload) === 'text/plain' || mimeType(payload) === 'text/html') &&
  (payload.parts ?? []).length === 0 &&
  wellFormedHeaders(payload) &&
  !outsideBody(payload);

// Base64url data whose decoded length matches Gmail's declared size.
export const partBytes = (data: string, size: number | undefined) => {
  const bytes = Base64Url.decode(data);
  return Result.isFailure(bytes) ||
    size === undefined ||
    bytes.success.length !== size
    ? undefined
    : bytes.success;
};

// Legacy charsets decode through the bundled WHATWG decoder, never a host decoder that may only know
// UTF-8. UTF-8 and a label the bundled decoder cannot decode, such as a multi-byte CJK charset,
// decode as UTF-8, with replacement characters for invalid sequences.
// oxlint-disable-next-line typescript/prefer-readonly-parameter-types -- Decoded bytes are only read.
export const decodeCharset = (bytes: Uint8Array, charset: string) => {
  const encoding = normalizeEncoding(charset);
  // oxlint-disable-next-line unicorn/text-encoding-identifier-case -- WHATWG names UTF-8 `utf-8`.
  if (encoding !== null && encoding !== 'utf-8') {
    try {
      return new LegacyTextDecoder(encoding).decode(bytes);
    } catch {
      // shortcut: the lite decoder omits multi-byte CJK charsets; adopt `encoding.js` when CJK mail matters.
    }
  }
  return new TextDecoder().decode(bytes);
};

// Gmail returns part bytes in the part's own charset.
const decodeText = (
  data: string,
  charset: string,
  size: number | undefined,
) => {
  const bytes = partBytes(data, size);
  return bytes === undefined ? undefined : decodeCharset(bytes, charset);
};

class InvalidBodyEncoding extends Schema.TaggedError<
  InvalidBodyEncoding,
  { readonly brand: unique symbol }
>()('InvalidBodyEncoding', {}) {}

export const partText = Effect.fnUntraced(function* (
  part: GmailPart,
  data: string,
  size: number | undefined = part.body?.size,
) {
  const charset =
    headerParameters(header(part, 'content-type'))
      .parameters.get('charset')
      ?.toLowerCase() ?? 'utf8';
  const text = decodeText(data, charset, size);
  if (text === undefined) {
    return yield* new InvalidBodyEncoding();
  }
  return text;
});

// Standard base64 for an app-generated `data:` source.
// oxlint-disable-next-line typescript/prefer-readonly-parameter-types -- Decoded bytes are only read.
const standardBase64 = (bytes: Uint8Array) =>
  Base64Url.encode(bytes).replaceAll('-', '+').replaceAll('_', '/') +
  '='.repeat((3 - (bytes.length % 3)) % 3);

// A part's provider-declared size; an undeclared size never fits the bounds.
const declared = (part: GmailPart) =>
  part.body?.size ?? Number.POSITIVE_INFINITY;

// Admission of one explicit open's inline images within the per-message bounds. A transient
// download failure leaves the resolution incomplete, so it is not recorded and a later open retries.
export function imageTally() {
  const admitted: InlineImage[] = [];
  const refused: string[] = [];
  let bytes = 0;
  let pixels = 0;
  let complete = true;
  return {
    // Reserves the part's declared bytes when it may be requested: every download counts
    // toward the aggregate bound, whether or not its image is admitted.
    request: (part: GmailPart, attempt: number) => {
      const allowed =
        attempt < inlineImageLimits.attempts &&
        admitted.length < inlineImageLimits.admitted &&
        declared(part) <= inlineImageLimits.bytesPerImage &&
        bytes + declared(part) <= inlineImageLimits.aggregateBytes;
      if (allowed) {
        bytes += declared(part);
      }
      return allowed;
    },
    refuse: (contentId: string) => {
      refused.push(contentId);
    },
    receive: (contentId: string, part: GmailPart, data: string | undefined) => {
      if (data === undefined) {
        complete = false;
        return;
      }
      const raw = partBytes(data, declared(part));
      const facts = raw === undefined ? undefined : inspectImage(raw);
      if (
        raw === undefined ||
        facts === undefined ||
        pixels + facts.width * facts.height > inlineImageLimits.aggregatePixels
      ) {
        refused.push(contentId);
        return;
      }
      pixels += facts.width * facts.height;
      admitted.push({ contentId, ...facts, data: standardBase64(raw) });
    },
    result: () => ({ images: { admitted, refused }, complete }),
  };
}

// Newest received first, then ascending Stable Provider Message Identity.
interface Candidate {
  readonly id: string;
  readonly received: number;
}
const newestThenId = Order.combine(
  Order.flip(
    Order.mapInput(Order.Number, (candidate: Candidate) => candidate.received),
  ),
  Order.mapInput(Order.String, (candidate: Candidate) => candidate.id),
);

const recentDays = 30;
const recentLimit = 500;

// The recent working set at one reference instant: messages received from 30 days before it
// through it, newest first, then by ascending message ID, at most 500.
export function recentWorkingSet(
  messages: ReadonlyArray<Readonly<{ id: string; receivedAt: string }>>,
  // oxlint-disable-next-line typescript/prefer-readonly-parameter-types -- Effect's immutable DateTime.
  now: DateTime.Utc,
): readonly string[] {
  const from = DateTime.subtract(now, { days: recentDays });
  const recent = messages.flatMap((message) =>
    DateTime.make(message.receivedAt).pipe(
      Option.filter(
        (received) =>
          !DateTime.isLessThan(received, from) &&
          !DateTime.isGreaterThan(received, now),
      ),
      Option.match({
        onNone: () => [],
        onSome: (received) => [
          { id: message.id, received: DateTime.toEpochMillis(received) },
        ],
      }),
    ),
  );
  return Arr.sort(recent, newestThenId)
    .slice(0, recentLimit)
    .map(({ id }) => id);
}
