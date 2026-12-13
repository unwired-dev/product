import type { Draft, Recipient } from './draft-model.ts';
import type { Asset, Block, Mark, Table } from './semantic-document.ts';

import { assetsOf } from './draft-model.ts';
import {
  emptyDocument,
  imagesOf,
  isListKind,
  listNumbersOf,
  textOf,
} from './semantic-document.ts';

// An outgoing RFC 5322 message as native code sends it: literal ASCII text, and Draft Assets whose
// verified bytes native code inserts as base64 lines, so an asset's bytes never cross the bridge.
export type MessageSegment =
  | Readonly<{ text: string }>
  | Readonly<{ asset: Readonly<{ id: string; digest: string }> }>;

// A message handed to its provider to send.
export type OutgoingSend = Readonly<{
  segments: readonly MessageSegment[];
  threadId?: string;
  // The Outlook draft a Microsoft message too large for one Graph request was kept as.
  draft?: string;
}>;

export type OutgoingMessage = Readonly<{
  segments: readonly MessageSegment[];
  // The exact size of the assembled message in bytes, assets included.
  size: number;
}>;

// The largest message Gmail accepts through its messages.send upload.
export const gmailMessageLimit = 35 * 1024 * 1024;
// The largest message Microsoft Graph's sendMail accepts in one request: Graph limits a request to
// 4 MB, and the message travels base64 encoded. A larger one is kept as an Outlook draft without
// its files, which are attached to it one by one, and that draft is sent.
export const graphMessageLimit = 3_000_000;
// The largest message an Exchange Online mailbox can be set to send; a mailbox's own lower limit
// is Microsoft's to refuse.
export const graphDraftLimit = 150 * 1024 * 1024;

const crlf = '\r\n';
const lineLength = 76;

// Base64 in lines of 76 characters, as native code also writes an asset's bytes.
export const base64Lines = (bytes: Readonly<Uint8Array>) => {
  let binary = '';
  for (const byte of bytes) {
    binary += String.fromCodePoint(byte);
  }
  const encoded = btoa(binary);
  const lines: string[] = [];
  for (let at = 0; at < encoded.length; at += lineLength) {
    lines.push(encoded.slice(at, at + lineLength));
  }
  return lines.join(crlf);
};
const base64Size = (bytes: number) => {
  const encoded = 4 * Math.ceil(bytes / 3);
  return encoded + 2 * Math.max(0, Math.ceil(encoded / lineLength) - 1);
};
const utf8 = (text: string) => new TextEncoder().encode(text);

// Header text never carries a line break or other control character.
const headerText = (text: string) =>
  text.replaceAll(/[\p{Cc}\u2028\u2029]+/gu, ' ').trim();
const printable = /^[\u0020-\u007E]*$/u;

// RFC 2047 encoded words of at most 45 UTF-8 bytes each, never splitting a character.
const encodedWords = (text: string) => {
  const words: string[] = [];
  let word = '';
  for (const character of text) {
    if (utf8(word + character).length > 45) {
      words.push(word);
      word = '';
    }
    word += character;
  }
  words.push(word);
  return words.map(
    (each) => `=?UTF-8?B?${base64Lines(utf8(each)).replaceAll(crlf, '')}?=`,
  );
};

// Header items, folded onto continuation lines so no line exceeds 78 characters where items allow.
const header = (name: string, items: readonly string[], separator = ' ') => {
  const lines = [`${name}:`];
  for (const [index, item] of items.entries()) {
    const line = lines.at(-1) ?? '';
    const joiner = index === 0 ? ' ' : separator;
    if (index > 0 && line.length + joiner.length + item.length > 78) {
      lines[lines.length - 1] = line + separator.trimEnd();
      lines.push(` ${item}`);
    } else {
      lines[lines.length - 1] = line + joiner + item;
    }
  }
  return lines.join(crlf) + crlf;
};
// A run of spaces, which folding by words would collapse, keeps its spaces in encoded words.
const unstructured = (name: string, text: string) => {
  const value = headerText(text);
  return printable.test(value) &&
    !value.includes('  ') &&
    value.split(' ').every((word) => word.length <= 60)
    ? header(
        name,
        value.split(' ').filter((word) => word !== ''),
      )
    : header(name, encodedWords(value));
};

const quotedName = (name: string) =>
  printable.test(name) && name.length <= 60
    ? `"${name.replaceAll(/["\\]/gu, String.raw`\$&`)}"`
    : encodedWords(name).join(`${crlf} `);
// An address or message identifier in a header is printable ASCII without spaces; native code
// sends ASCII text only.
const visible = /^[\u0021-\u007E]+$/u;
// An address is an RFC 5322 addr-spec of dot-atoms on both sides of its one `@`: no whitespace,
// controls, quoting or characters that delimit addresses. Native SMTP checks its envelope the same.
export const sendableAddress = (address: string) =>
  address.length <= 320 &&
  /^[\w!#$%&'*+/=?^`{|}~-]+(?:\.[\w!#$%&'*+/=?^`{|}~-]+)*@[\w!#$%&'*+/=?^`{|}~-]+(?:\.[\w!#$%&'*+/=?^`{|}~-]+)*$/u.test(
    address,
  );
// Received identifiers that are not printable ASCII are left out of the reply's headers.
const messageIds = (ids: readonly string[]) =>
  ids.map(headerText).filter((id) => visible.test(id));

const mailbox = ({ name, address }: Recipient) => {
  const shown = name === undefined ? '' : headerText(name);
  return shown === '' ? address : `${quotedName(shown)} <${address}>`;
};
const addressList = (name: string, recipients: readonly Recipient[]) =>
  recipients.length === 0 ? '' : header(name, recipients.map(mailbox), ', ');

const weekdays = ['Sun', 'Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat'];
const months = [
  'Jan',
  'Feb',
  'Mar',
  'Apr',
  'May',
  'Jun',
  'Jul',
  'Aug',
  'Sep',
  'Oct',
  'Nov',
  'Dec',
];
const two = (value: number) => value.toString().padStart(2, '0');
const dateOf = (at: number) => {
  const date = new Date(at);
  return `${weekdays[date.getUTCDay()]}, ${two(date.getUTCDate())} ${months[date.getUTCMonth()]} ${date.getUTCFullYear()} ${two(date.getUTCHours())}:${two(date.getUTCMinutes())}:${two(date.getUTCSeconds())} +0000`;
};

// Parameter values: quoted when printable, otherwise RFC 2231 percent-encoded UTF-8.
const parameter = (name: string, value: string) => {
  const text = headerText(value);
  if (printable.test(text) && text.length <= 60) {
    return `${name}="${text.replaceAll(/["\\]/gu, String.raw`\$&`)}"`;
  }
  const parts = [''];
  for (const byte of utf8(text)) {
    const token = /[\w.~-]/u.test(String.fromCodePoint(byte))
      ? String.fromCodePoint(byte)
      : `%${byte.toString(16).toUpperCase().padStart(2, '0')}`;
    if ((parts.at(-1)?.length ?? 0) + token.length > 60) {
      parts.push('');
    }
    parts[parts.length - 1] += token;
  }
  return parts.length === 1
    ? `${name}*=UTF-8''${parts[0]}`
    : parts
        .map(
          (part, index) =>
            `${name}*${index}*=${index === 0 ? "UTF-8''" : ''}${part}`,
        )
        .join(`;${crlf} `);
};
// A picker-reported type is used only when it is a plain MIME type.
const contentType = (asset: Asset) =>
  /^[\w.+-]+\/[\w.+-]+$/u.test(asset.type)
    ? asset.type.toLowerCase()
    : 'application/octet-stream';
export const contentIdOf = (asset: Pick<Asset, 'id'>) =>
  `${asset.id}@unwired.invalid`;

const escapeHtml = (text: string) =>
  text
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replaceAll('"', '&quot;');
const tags: Readonly<Record<Mark, string>> = {
  code: 'code',
  bold: 'strong',
  italic: 'em',
  underline: 'u',
  strikethrough: 's',
};
type Span = Block['spans'][number];
// Consecutive spans with the same link destination, which renders once around them.
const linkRuns = (spans: Block['spans']) => {
  const runs: Array<{ link: string | undefined; spans: Span[] }> = [];
  for (const span of spans) {
    const link = 'link' in span ? span.link : undefined;
    const last = runs.at(-1);
    if (last !== undefined && last.link === link) {
      last.spans.push(span);
    } else {
      runs.push({ link, spans: [span] });
    }
  }
  return runs;
};
const htmlSpan = (span: Span) => {
  const inner =
    'image' in span
      ? `<img src="cid:${contentIdOf(span.image)}" alt="${escapeHtml(span.image.name)}"${span.width === undefined ? '' : ` width="${span.width}"`}>`
      : escapeHtml(span.text);
  const marked = (span.marks ?? []).reduceRight((html, mark) => {
    const style =
      mark === 'code' && 'font' in span ? ' style="font-family:inherit"' : '';
    return `<${tags[mark]}${style}>${html}</${tags[mark]}>`;
  }, inner);
  // Inside a link, so linked text shows its own colors and font.
  const style = [
    'color' in span ? `color:${span.color}` : '',
    'background' in span ? `background-color:${span.background}` : '',
    'font' in span ? `font-family:${span.font}` : '',
    'size' in span ? `font-size:${span.size}px` : '',
  ]
    .filter((each) => each !== '')
    .join(';');
  return style === ''
    ? marked
    : `<span style="${escapeHtml(style)}">${marked}</span>`;
};
const htmlSpans = (spans: Block['spans']) =>
  linkRuns(spans)
    .map(({ link, spans: run }) => {
      const inner = run.map(htmlSpan).join('');
      return link === undefined
        ? inner
        : `<a href="${escapeHtml(link)}">${inner}</a>`;
    })
    .join('');
const containers: Partial<Record<Block['kind'], string>> = {
  bulleted: 'ul',
  numbered: 'ol',
  quote: 'blockquote',
  code: 'pre',
};
const headings: Partial<Record<Block['kind'], string>> = {
  heading1: 'h1',
  heading2: 'h2',
  heading3: 'h3',
};
// Code lines share one <pre>, so they render without their alignment.
const htmlBlock = ({ kind, spans, align }: Block) => {
  const inner = htmlSpans(spans);
  const style = align === undefined ? '' : ` style="text-align:${align}"`;
  const heading = headings[kind];
  if (heading !== undefined) {
    return `<${heading}${style}>${inner}</${heading}>`;
  }
  if (isListKind(kind)) {
    return `<li${style}>${inner}`;
  }
  return kind === 'code'
    ? inner
    : `<p${style}>${inner === '' ? '<br>' : inner}</p>`;
};
const spanAttribute = (name: string, span: number | undefined) =>
  span === undefined ? '' : ` ${name}="${span}"`;
// Consecutive quotes and code lines share one container, and consecutive list items one list,
// each nested item inside the item before it.
// fallow-ignore-next-line complexity -- One pass opens and closes each run of blocks in reading order.
const htmlOf = (document: ReadonlyArray<Block | Table>): string => {
  let html = '';
  // The open lists, outermost first, and whether each holds an item still open: a list nested
  // deeper than the item before it opens directly inside its parent list.
  const lists: Array<{ tag: string; item: boolean }> = [];
  const closeLists = (level: number) => {
    html += lists
      .splice(level)
      .reduceRight(
        (closing, { tag, item }) => `${closing}${item ? '</li>' : ''}</${tag}>`,
        '',
      );
  };
  for (const [index, block] of document.entries()) {
    if (block.kind === 'table') {
      closeLists(0);
      html += `<table><tbody>${block.rows
        .map(
          (cells) =>
            `<tr>${cells
              .map(({ blocks, header: heads, columns, rows }) => {
                const tag = heads === true ? 'th' : 'td';
                // A header cell's blocks carry the formatting it shows, not the bold centered
                // text mail clients give it.
                const style =
                  heads === true
                    ? ' style="font-weight:normal;text-align:left"'
                    : '';
                return `<${tag}${style}${spanAttribute('colspan', columns)}${spanAttribute('rowspan', rows)}>${htmlOf(blocks)}</${tag}>`;
              })
              .join('')}</tr>`,
        )
        .join('')}</tbody></table>`;
    } else if (isListKind(block.kind)) {
      const level = block.indent ?? 0;
      const tag = containers[block.kind] ?? 'ul';
      closeLists(lists[level]?.tag === tag ? level + 1 : level);
      if (lists[level]?.item === true) {
        html += '</li>';
      }
      while (lists.length <= level) {
        html += `<${tag}>`;
        lists.push({ tag, item: false });
      }
      lists[level] = { tag, item: true };
      html += htmlBlock(block);
    } else {
      closeLists(0);
      const container = containers[block.kind];
      const previous = document[index - 1]?.kind;
      const opens = container !== undefined && previous !== block.kind;
      if (opens) {
        html += block.kind === 'code' ? '<pre><code>' : `<${container}>`;
      } else if (block.kind === 'code') {
        html += '\n';
      }
      html += htmlBlock(block);
      if (container !== undefined && document[index + 1]?.kind !== block.kind) {
        html += block.kind === 'code' ? '</code></pre>' : `</${container}>`;
      }
    }
  }
  closeLists(0);
  return html;
};

export const plainOf = (document: ReadonlyArray<Block | Table>): string => {
  const numbers = listNumbersOf(
    document.map((block) =>
      block.kind === 'table' ? emptyDocument[0] : block,
    ),
  );
  return document
    .map((block, index) => {
      // A table writes each row on its own line with a tab between cells, as a browser copies its text.
      if (block.kind === 'table') {
        return block.rows
          .map((cells) => cells.map(({ blocks }) => plainOf(blocks)).join('\t'))
          .join(crlf);
      }
      const { kind, spans, indent = 0 } = block;
      // Linked text is followed by its destination, unless it already reads as it.
      const text = linkRuns(spans)
        .map(({ link, spans: run }) => {
          const shown = run
            .map((span) =>
              'image' in span ? `[${span.image.name}]` : span.text,
            )
            .join('');
          return link === undefined || link === shown
            ? shown
            : `${shown} <${link}>`;
        })
        .join('');
      // Two spaces before an item for each level it nests.
      if (kind === 'bulleted') {
        return `${'  '.repeat(indent)}- ${text}`;
      }
      if (kind === 'numbered') {
        return `${'  '.repeat(indent)}${numbers[index] ?? 1}. ${text}`;
      }
      return kind === 'quote' ? `> ${text}` : text;
    })
    .join(crlf);
};

type Part = Readonly<{ head: string; body: readonly MessageSegment[] }>;
const textPart = (type: string, text: string): Part => ({
  head: `Content-Type: ${type}; charset=UTF-8${crlf}Content-Transfer-Encoding: base64${crlf}`,
  body: [{ text: base64Lines(utf8(text)) }],
});
const assetPart = (asset: Asset, inline: boolean): Part => {
  if (asset.state !== 'complete') {
    throw new Error('Only complete assets are sent');
  }
  const disposition = inline
    ? `inline; ${parameter('filename', asset.name)}${crlf}Content-ID: <${contentIdOf(asset)}>`
    : `attachment; ${parameter('filename', asset.name)}`;
  return {
    head: `Content-Type: ${contentType(asset)}; ${parameter('name', asset.name)}${crlf}Content-Disposition: ${disposition}${crlf}Content-Transfer-Encoding: base64${crlf}`,
    body: [{ asset: { id: asset.id, digest: asset.digest } }],
  };
};
const multipart = (
  subtype: string,
  boundary: string,
  parts: readonly Part[],
): Part => ({
  head: `Content-Type: multipart/${subtype}; boundary="${boundary}"${crlf}`,
  body: [
    ...parts.flatMap(({ head, body }) => [
      { text: `--${boundary}${crlf}${head}${crlf}` },
      ...body,
      { text: crlf },
    ]),
    { text: `--${boundary}--` },
  ],
});
// One part alone stays as it is; several are wrapped in a multipart.
const nested = (subtype: string, boundary: string, parts: readonly Part[]) =>
  parts.length === 1 && parts[0] !== undefined
    ? parts[0]
    : multipart(subtype, boundary, parts);

const sizeOf = (
  segments: readonly MessageSegment[],
  assets: readonly Asset[],
) => {
  const sizes = new Map(
    assets.flatMap((asset) =>
      asset.state === 'complete' ? [[asset.id, asset.size] as const] : [],
    ),
  );
  return segments.reduce(
    (total, segment) =>
      total +
      ('text' in segment
        ? segment.text.length
        : base64Size(sizes.get(segment.asset.id) ?? 0)),
    0,
  );
};

// The images a Draft shows inline; a repeated image is one, however often the body shows it.
const inlineImages = (draft: Draft) => [
  ...new Map(
    [
      ...imagesOf(textOf(draft.body)),
      ...(draft.quoted === undefined ? [] : imagesOf(draft.quoted)),
    ].map((image) => [image.id, image]),
  ).values(),
];

// A file native code attaches to a Microsoft draft with its verified bytes: an inline image by its
// Content-ID, or an attachment.
export type DraftFile = Readonly<{
  asset: Readonly<{ id: string; digest: string }>;
  name: string;
  type: string;
  contentId?: string;
}>;
// The files `outgoingMessage` leaves out with `withoutFiles`. Every asset must be complete.
export const draftFiles = (draft: Draft): readonly DraftFile[] =>
  [
    ...inlineImages(draft).map((asset) => [asset, true] as const),
    ...(draft.attachments ?? []).map((asset) => [asset, false] as const),
  ].map(([asset, inline]) => {
    if (asset.state !== 'complete') {
      throw new Error('Only complete assets are sent');
    }
    return {
      asset: { id: asset.id, digest: asset.digest },
      name: headerText(asset.name),
      type: contentType(asset),
      ...(inline ? { contentId: contentIdOf(asset) } : {}),
    };
  });

// The documents a Draft's text is written from, in order. A signature is written apart, so a list
// or quote ending the body never continues into it.
const partsOf = ({ body, signature, quoted }: Draft) => {
  const after = quoted ?? [];
  return signature === undefined
    ? [[...body, ...after]]
    : [body, [...signature, ...after]];
};

// The message sent for a Draft: its recipients, subject and reply headers, the formatted body with a
// plain-text alternative, inline images by Content-ID and attachments, and a Message-ID when the
// sender names one. `withoutFiles` leaves out every image and attachment, which `draftFiles` lists.
// Boundaries start with `=_`, which base64 and the encoded headers never produce at the start of a
// line. Every asset must be complete.
export function outgoingMessage(
  draft: Draft,
  {
    date,
    boundary,
    messageId,
    withoutFiles = false,
    calendar,
  }: Readonly<{
    date: number;
    boundary: string;
    messageId?: string;
    withoutFiles?: boolean;
    // An iTIP reply's iCalendar text, sent as the message's calendar alternative.
    calendar?: string;
  }>,
): OutgoingMessage {
  const { response, quoted } = draft;
  const reply = response?.kind === 'forward' ? undefined : response;
  const parts = partsOf(draft);
  // Mark the whole reply history, including its attribution, apart from authored blockquotes.
  const html =
    reply !== undefined && quoted !== undefined
      ? `${htmlOf(draft.body)}${htmlOf(draft.signature ?? [])}<div class="gmail_quote">${htmlOf(quoted)}</div>`
      : parts.map(htmlOf).join('');
  const images = withoutFiles ? [] : inlineImages(draft);
  const alternative = multipart('alternative', `=_${boundary}_a`, [
    textPart('text/plain', parts.map(plainOf).join(crlf)),
    textPart('text/html', `<!DOCTYPE html><html><body>${html}</body></html>`),
    ...(calendar === undefined
      ? []
      : [textPart('text/calendar; method=REPLY', calendar)]),
  ]);
  const related = nested('related', `=_${boundary}_r`, [
    alternative,
    ...images.map((image) => assetPart(image, true)),
  ]);
  const content = nested('mixed', `=_${boundary}_m`, [
    related,
    ...(withoutFiles ? [] : (draft.attachments ?? [])).map((asset) =>
      assetPart(asset, false),
    ),
  ]);
  const inReplyTo = messageIds(
    reply?.inReplyTo === undefined ? [] : [reply.inReplyTo],
  );
  const references = messageIds(reply?.references ?? []);
  const threading =
    (inReplyTo.length === 0 ? '' : header('In-Reply-To', inReplyTo)) +
    (references.length === 0 ? '' : header('References', references));
  const identity =
    messageId === undefined ? '' : `Message-ID: <${messageId}>${crlf}`;
  // Gmail and Microsoft deliver to Bcc recipients and remove the header from what others receive,
  // and SMTP submits `withoutBcc`; only the sender's Sent copy keeps it.
  const head = `From: ${draft.from}${crlf}${addressList('To', draft.to)}${addressList('Cc', draft.cc)}${addressList('Bcc', draft.bcc)}${unstructured('Subject', draft.subject)}Date: ${dateOf(date)}${crlf}${identity}${threading}MIME-Version: 1.0${crlf}`;
  const segments = [
    { text: head + content.head + crlf },
    ...content.body,
  ].reduce<MessageSegment[]>((joined, segment) => {
    const last = joined.at(-1);
    if ('text' in segment && last !== undefined && 'text' in last) {
      joined[joined.length - 1] = { text: last.text + segment.text };
    } else {
      joined.push(segment);
    }
    return joined;
  }, []);
  return { segments, size: sizeOf(segments, assetsOf(draft)) };
}

// The header lines `outgoingMessage` wrote, each ending in CRLF.
const headOf = (segments: readonly MessageSegment[]) => {
  const [first] = segments;
  const head = first !== undefined && 'text' in first ? first.text : '';
  return head.slice(0, head.indexOf(`${crlf}${crlf}`) + crlf.length);
};

// The copy SMTP submits leaves out the Bcc field and its folded lines, so recipients see no Bcc
// recipient; only the Sent copy keeps it. Only the header block is read, never the body.
export const withoutBcc = (
  segments: readonly MessageSegment[],
): readonly MessageSegment[] => {
  const [first, ...rest] = segments;
  if (first === undefined || !('text' in first)) {
    return segments;
  }
  const head = headOf(segments);
  return [
    {
      text:
        head.replaceAll(/^Bcc:.*\r\n(?:[ \t].*\r\n)*/gmu, '') +
        first.text.slice(head.length),
    },
    ...rest,
  ];
};

// A random MIME boundary of 12 base-36 characters, never shorter.
export const randomBoundary = () =>
  Array.from({ length: 12 }, () =>
    Math.floor(Math.random() * 36).toString(36),
  ).join('');

// The Message-ID `outgoingMessage` wrote, without angle brackets, which identifies the message's
// copy in Microsoft's Sent Items.
export const messageIdOf = (segments: readonly MessageSegment[]) =>
  /^Message-ID: <(?<id>[^>\r]+)>\r$/mu.exec(headOf(segments))?.[1];

// The top-level MIME boundary `outgoingMessage` chose, which identifies the message's copy in
// Gmail's Sent mailbox. Every message built here is multipart.
export const boundaryOf = (segments: readonly MessageSegment[]) =>
  /^Content-Type: multipart\/[a-z]+; boundary="(?<boundary>[^"]+)"\r$/mu.exec(
    headOf(segments),
  )?.[1];
