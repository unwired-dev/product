import { isomorphicDecode } from '@exodus/bytes/encoding-lite.js';
import * as Base64 from 'effect/encoding/Base64';
import * as Base64Url from 'effect/encoding/Base64Url';
import * as Result from 'effect/Result';

import type { GmailPart } from './message-body.ts';

import { decodeCharset } from './message-body.ts';

// A raw RFC 5322 message as the MIME tree the reader already presents for Gmail: each part with
// its own headers, and each leaf with its transfer-decoded bytes as base64url. Charsets are decoded
// later, per part, by the reader. Bounds match the reader's: a tree deeper or wider than these is
// refused rather than walked.
const limits = { depth: 32, parts: 10_000, headerBytes: 256 * 1024 };
// The longest file name whose encoded words are decoded; a longer one is shown shortened anyway.
const encodedNameLength = 8 * 1024;

const bytesOf = (text: string) =>
  Uint8Array.from(text, (character) => character.codePointAt(0) ?? 0);

// Header text is UTF-8 where it is not ASCII (RFC 6532); anything else keeps its bytes as Latin-1.
const headerText = (text: string) => {
  try {
    return new TextDecoder('utf-8', { fatal: true }).decode(bytesOf(text));
  } catch {
    return text;
  }
};

const split = (entity: string) => {
  // A blank first line ends an empty header block, as in a body part without headers (RFC 2046).
  const end = /^\r?\n|\r?\n\r?\n/u.exec(entity);
  const head = end === null ? entity : entity.slice(0, end.index);
  const body = end === null ? '' : entity.slice(end.index + end[0].length);
  const headers =
    head.length > limits.headerBytes
      ? []
      : head
          .split(/\r?\n(?![ \t])/u)
          .filter((line) => line.includes(':'))
          .map((line) => {
            const colon = line.indexOf(':');
            return {
              name: line.slice(0, colon).trim(),
              value: headerText(
                line
                  .slice(colon + 1)
                  .replaceAll(/\r?\n/gu, '')
                  .trim(),
              ),
            };
          });
  return { headers, body, size: head.length };
};

const valueOf = (
  headers: ReadonlyArray<Readonly<{ name: string; value: string }>>,
  name: string,
) => headers.find((header) => header.name.toLowerCase() === name)?.value;

// A parameter of a structured header, quoted or not; the reader re-reads headers strictly.
const parameter = (value: string | undefined, name: string) => {
  const match = new RegExp(
    `;\\s*${name}\\s*=\\s*(?:"((?:[^"\\\\]|\\\\.)*)"|([^;\\s]+))`,
    'iu',
  ).exec(value ?? '');
  return match === null
    ? undefined
    : // Positional, since packaged hosts can drop named capture groups.
      (match[1]?.replaceAll(/\\(?<escaped>.)/gu, '$1') ?? match[2]);
};

const mediaType = (value: string | undefined) =>
  /^\s*(?<type>[^;\s]+)/u.exec(value ?? '')?.[1]?.toLowerCase() ?? 'text/plain';

const quotedPrintable = (text: string) =>
  text
    .replaceAll(/[ \t]+(?=\r?\n)/gu, '')
    .replaceAll(/[=]\r?\n/gu, '')
    .replaceAll(/[=](?<hex>[\dA-Fa-f]{2})/gu, (_, hex: string) =>
      String.fromCodePoint(Number.parseInt(hex, 16)),
    );

// Line breaks and other characters outside the alphabet are skipped; data that still cannot be
// decoded reads as empty, which the reader reports as an unreadable part.
const base64 = (text: string) => {
  const clean = text.replaceAll(/[^\d+/A-Za-z]/gu, '');
  const bytes = Base64.decode(
    clean.padEnd(Math.ceil(clean.length / 4) * 4, '='),
  );
  return Result.isSuccess(bytes) ? isomorphicDecode(bytes.success) : '';
};

const decoded = (body: string, encoding = '') => {
  switch (encoding.trim().toLowerCase()) {
    case 'base64': {
      return base64(body);
    }
    case 'quoted-printable': {
      return quotedPrintable(body);
    }
    default: {
      return body;
    }
  }
};

// Text's UTF-8 bytes, one character each, so escapes in it decode beside text that is not ASCII.
const utf8 = (text: string) => isomorphicDecode(new TextEncoder().encode(text));

const percentDecoded = (text: string) =>
  utf8(text).replaceAll(/%(?<hex>[\dA-Fa-f]{2})/gu, (_, hex: string) =>
    String.fromCodePoint(Number.parseInt(hex, 16)),
  );

const encodedWord =
  /[=]\?(?<charset>[^?\s]+)\?(?<encoding>[bq])\?(?<text>[^?]*)\?=/giu;
const encodedWordRun =
  /[=]\?[^?\s]+\?[bq]\?[^?]*\?=(?:\s*[=]\?[^?\s]+\?[bq]\?[^?]*\?=)*/giu;

// Text with its RFC 2047 encoded words decoded. The space between two words is not text, and a
// character's bytes may continue in the next word of the same charset.
const withoutEncodedWords = (text: string) => {
  if (text.length > encodedNameLength) {
    return text;
  }
  return text.replaceAll(encodedWordRun, (run) => {
    const words: Array<{ charset: string; bytes: string }> = [];
    for (const [, label = '', encoding, content = ''] of run.matchAll(
      encodedWord,
    )) {
      // RFC 2231 lets a language follow the charset.
      const charset = label.replace(/\*.*$/u, '').toLowerCase();
      const bytes =
        encoding?.toLowerCase() === 'b'
          ? base64(content)
          : quotedPrintable(utf8(content.replaceAll('_', ' ')));
      const last = words.at(-1);
      if (last?.charset === charset) {
        last.bytes += bytes;
      } else {
        words.push({ charset, bytes });
      }
    }
    return words
      .map(({ charset, bytes }) => decodeCharset(bytesOf(bytes), charset))
      .join('');
  });
};

type Section = Readonly<{ text: string; extended: boolean }>;

// A parameter's sections in the first form its header has: RFC 2231's charset and percent-encoding
// (`name*`), its continuations (`name*0`, `name*1*`), or the plain parameter.
const sectionsOf = (value: string | undefined, name: string) => {
  const forms = new Map<string, Section>();
  // One pass over the header, however many continuations it names.
  for (const [, section = '', star, quoted, token = ''] of (
    value ?? ''
  ).matchAll(
    new RegExp(
      `;\\s*${name}(?:\\*(\\d+))?(\\*)?\\s*=\\s*(?:"((?:[^"\\\\]|\\\\.)*)"|([^;\\s]+))`,
      'giu',
    ),
  )) {
    const extended = star !== undefined;
    const form = section === '' && extended ? '*' : section;
    if (!forms.has(form)) {
      const text = quoted?.replaceAll(/\\(?<escaped>.)/gu, '$1') ?? token;
      forms.set(form, { text, extended });
    }
  }
  const continued: Section[] = [];
  for (
    let section = forms.get('0');
    section !== undefined;
    section = forms.get(String(continued.length))
  ) {
    continued.push(section);
  }
  const single =
    forms.get('*') ?? (continued.length > 0 ? undefined : forms.get(''));
  return single === undefined ? continued : [single];
};

const fileName = (value: string | undefined, name: string) => {
  const sections = sectionsOf(value, name);
  const [first] = sections;
  if (first === undefined) {
    return undefined;
  }
  if (!sections.some(({ extended }) => extended)) {
    return withoutEncodedWords(sections.map(({ text }) => text).join(''));
  }
  // The first section names the charset, then a language: `UTF-8'en'a%20b.pdf`.
  const [prefix = '', charset = ''] = first.extended
    ? (/^(?<charset>[^']*)'[^']*'/u.exec(first.text) ?? [])
    : [];
  const bytes = sections
    .map(({ text, extended }) => (extended ? percentDecoded(text) : utf8(text)))
    .join('')
    .slice(prefix.length);
  return decodeCharset(bytesOf(bytes), charset);
};

// The body parts between a multipart entity's delimiter lines; the preamble and epilogue are not
// content, and a missing close delimiter ends the last part at the end of the entity.
function* multipartBodies(body: string, boundary: string) {
  const delimiter = `--${boundary}`;
  let start: number | undefined = undefined;
  for (const match of body.matchAll(/[^\n]*(?:\n|$)/gu)) {
    const [line] = match;
    const trimmed = line.replace(/[ \t]*\r?\n$/u, '');
    if (trimmed === delimiter || trimmed === `${delimiter}--`) {
      if (start !== undefined) {
        // The line break before a delimiter belongs to the delimiter.
        yield body.slice(start, match.index).replace(/\r?\n$/u, '');
      }
      if (trimmed !== delimiter) {
        return;
      }
      start = match.index + line.length;
    }
  }
  if (start !== undefined) {
    yield body.slice(start);
  }
}

// A leaf part: its transfer-decoded bytes as base64url.
const leaf = (
  headers: ReadonlyArray<Readonly<{ name: string; value: string }>>,
  body: string,
) => {
  const content = decoded(body, valueOf(headers, 'content-transfer-encoding'));
  return { size: content.length, data: Base64Url.encode(bytesOf(content)) };
};

const describe = (
  headers: ReadonlyArray<Readonly<{ name: string; value: string }>>,
) => {
  const contentType = valueOf(headers, 'content-type');
  const mimeType = mediaType(contentType);
  const filename =
    fileName(valueOf(headers, 'content-disposition'), 'filename') ??
    fileName(contentType, 'name') ??
    '';
  return {
    mimeType,
    filename,
    boundary: mimeType.startsWith('multipart/')
      ? parameter(contentType, 'boundary')
      : undefined,
  };
};

// `wanted` chooses the leaves whose content is decoded, every leaf by default. Any other leaf keeps
// its headers and no body, so a caller after one part never copies the others.
export function parseMime(
  raw: Readonly<Uint8Array>,
  wanted: (part: GmailPart) => boolean = () => true,
): GmailPart | undefined {
  let parts = 0;
  let exceeded = false;
  const parse = (entity: string, depth: number): GmailPart => {
    parts += 1;
    exceeded ||= depth > limits.depth || parts > limits.parts;
    if (exceeded) {
      return {};
    }
    const { headers, body, size } = split(entity);
    exceeded ||= size > limits.headerBytes;
    if (exceeded) {
      return {};
    }
    const { mimeType, filename, boundary } = describe(headers);
    if (boundary !== undefined) {
      const children: GmailPart[] = [];
      for (const part of multipartBodies(body, boundary)) {
        children.push(parse(part, depth + 1));
        if (exceeded) {
          break;
        }
      }
      return {
        mimeType,
        filename,
        headers,
        body: { size: 0 },
        parts: children,
      };
    }
    const part = { mimeType, filename, headers };
    return wanted(part) ? { ...part, body: leaf(headers, body) } : part;
  };
  // One byte per character, so structure is found without decoding any charset.
  const tree = parse(isomorphicDecode(raw), 0);
  return exceeded ? undefined : tree;
}
