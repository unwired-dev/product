import * as Option from 'effect/Option';
import * as Schema from 'effect/Schema';

import type { BodyDocument } from './body-document.ts';
import type { BodyLink, InlineImage, RemoteImage } from './html-sanitizer.ts';
import type { ReadableBody } from './readable-text.ts';

import { labelImagePlaceholders, sanitizeHtml } from './html-sanitizer.ts';
import { readableText, withoutQuotedText } from './readable-text.ts';
import { palette } from './theme.ts';

// What the reader shows: an isolated rich document when the HTML is renderable, with readable
// text as the plain-text presentation and the fallback for every rich failure.
export interface MessagePresentation {
  readonly rich?: Readonly<{
    document: string;
    // Remote images change only their marked nodes, never this navigation's source document.
    initialDocument: string;
    links: readonly BodyLink[];
    // Remote Message Content: every visible HTTPS image occurrence, indexed as the placeholders'
    // `data-remote` markers, and the distinct sources still shown as placeholders.
    remote: Readonly<{
      images: readonly string[];
      pending: readonly string[];
      updates: string;
    }>;
  }>;
  readonly readable: ReadableBody;
  // The same body without trailing quoted history; absent for inline replies and quote-only mail.
  readonly withoutQuotedHistory?: MessagePresentation;
}

// A presentation's plain-text fallback after its rich view failed, still collapsible.
export const readableOnly = ({
  readable,
  withoutQuotedHistory,
}: MessagePresentation): MessagePresentation => ({
  readable,
  ...(withoutQuotedHistory === undefined
    ? {}
    : { withoutQuotedHistory: { readable: withoutQuotedHistory.readable } }),
});

// Decode the patched WebKit view's native measurement at the shared boundary.
const decodeContentSize = Schema.decodeUnknownOption(
  Schema.Struct({
    contentSize: Schema.Struct({
      width: Schema.Finite.check(Schema.isGreaterThan(0)),
      height: Schema.Finite.check(Schema.isGreaterThan(0)),
    }),
  }),
);

export const decodeMessageContentSize = (
  nativeEvent: unknown,
): Readonly<{ width: number; height: number }> | undefined =>
  decodeContentSize(nativeEvent).pipe(
    Option.map(({ contentSize }) => ({
      width: contentSize.width,
      height: Math.ceil(contentSize.height),
    })),
    Option.getOrUndefined,
  );

const decodeRemotePositions = Schema.decodeUnknownOption(
  Schema.Struct({
    remoteImages: Schema.Array(
      Schema.Struct({
        index: Schema.Int.check(Schema.isGreaterThanOrEqualTo(0)),
        top: Schema.Finite,
        bottom: Schema.Finite,
      }),
    ),
  }),
);

// The measured document offsets of blocked remote image placeholders, by `data-remote` index;
// none when the measurement carries no readable positions.
export const decodeRemoteImagePositions = (
  nativeEvent: unknown,
): ReadonlyArray<Readonly<{ index: number; top: number; bottom: number }>> =>
  decodeRemotePositions(nativeEvent).pipe(
    Option.map(({ remoteImages }) => remoteImages),
    Option.getOrElse(() => []),
  );

const decodeFitShift = Schema.decodeUnknownOption(
  Schema.Struct({ fitShift: Schema.Finite }),
);

// How far a refit to a new scale moved the text at the reader's top within the view; 0 when the
// measurement carries none.
export const decodeMessageFitShift = (nativeEvent: unknown): number =>
  decodeFitShift(nativeEvent).pipe(
    Option.map(({ fitShift }) => fitShift),
    Option.getOrElse(() => 0),
  );

// App-owned sanitized nodes cross the native prop as data, never as executable script.
// oxlint-disable-next-line node/no-sync -- Pure serialization of prepared reader markup.
const encodeRemoteNodes = Schema.encodeSync(
  Schema.fromJsonString(Schema.Array(Schema.String)),
);

// Keep only the latest inline admission per body; remote updates reuse it without retaining
// every document variant produced by changing reader budgets. The body with and without its
// quoted history keep one each.
type InitialDocuments = WeakMap<
  BodyDocument,
  Readonly<{ images: readonly InlineImage[]; document: string }>
>;
const initialDocuments: Readonly<
  Record<'full' | 'collapsed', InitialDocuments>
> = { full: new WeakMap(), collapsed: new WeakMap() };
const initialDocument = (
  document: BodyDocument,
  images: readonly InlineImage[],
  omitQuoted: boolean,
) => {
  const prepared = initialDocuments[omitQuoted ? 'collapsed' : 'full'];
  const cached = prepared.get(document);
  if (
    cached !== undefined &&
    cached.images.length === images.length &&
    images.every((image, index) => image === cached.images[index])
  ) {
    return cached.document;
  }
  const sanitized = sanitizeHtml(
    document.html ?? '',
    new Map(images.map((image) => [image.contentId, image])),
    { omitQuoted },
  ).document;
  prepared.set(document, { images: [...images], document: sanitized });
  return sanitized;
};

interface PresentationOptions {
  readonly remote: ReadonlyMap<string, RemoteImage>;
  readonly omitQuoted: boolean;
}

// The sanitized rich view of a body's HTML; undefined when it has none or nothing renderable.
function richOf(
  document: BodyDocument,
  images: readonly InlineImage[],
  { remote, omitQuoted }: PresentationOptions,
) {
  if (document.html === undefined) {
    return undefined;
  }
  try {
    const sanitized = sanitizeHtml(
      document.html,
      new Map(images.map((image) => [image.contentId, image])),
      { remote, omitQuoted },
    );
    return sanitized.renderable
      ? {
          view: {
            document: sanitized.document,
            initialDocument:
              remote.size === 0
                ? sanitized.document
                : initialDocument(document, images, omitQuoted),
            links: sanitized.links,
            remote: {
              images: sanitized.remoteImages,
              updates: encodeRemoteNodes(sanitized.remoteNodes),
              pending: [...new Set(sanitized.remoteImages)].filter(
                (url) => !remote.has(url),
              ),
            },
          },
          readable: sanitized.readable,
          quoted: sanitized.quoted,
        }
      : undefined;
  } catch {
    // Preparation failure is terminal plain text; untrusted HTML never reaches WebKit.
    return undefined;
  }
}

export function presentation(
  document: BodyDocument,
  images: readonly InlineImage[] = document.images?.admitted ?? [],
  remote: ReadonlyMap<string, RemoteImage> = new Map(),
): MessagePresentation {
  const text =
    document.text === undefined ? undefined : readableText(document.text);
  const rich = richOf(document, images, {
    remote,
    omitQuoted: false,
  });
  const shown: MessagePresentation =
    rich === undefined
      ? { readable: text ?? { paragraphs: [], hidesImages: false } }
      : {
          rich: rich.view,
          // Keep the blocked-image notice even when the sender supplied a plain alternative.
          readable: {
            ...(text ?? rich.readable),
            hidesImages: rich.readable.hidesImages,
          },
        };
  const shortened =
    rich === undefined && document.text !== undefined
      ? withoutQuotedText(document.text)
      : undefined;
  if (rich === undefined ? shortened === undefined : !rich.quoted) {
    return shown;
  }
  const collapsed = richOf(document, images, {
    remote,
    omitQuoted: true,
  });
  // A quote-only HTML body must remain readable, just like a quote-only plain body.
  if (rich !== undefined && collapsed === undefined) {
    return shown;
  }
  return {
    ...shown,
    withoutQuotedHistory:
      collapsed === undefined
        ? { readable: readableText(shortened ?? document.text ?? '') }
        : { rich: collapsed.view, readable: collapsed.readable },
  };
}

// The visible Content-ID references of a body's HTML, for MIME resolution on an explicit open.
export const contentIdsOf = (document: BodyDocument): readonly string[] => {
  try {
    return document.html === undefined
      ? []
      : sanitizeHtml(document.html).contentIds;
  } catch {
    // Failed preparation cannot authorize image requests.
    return [];
  }
};

// The open message as its printed page carries it: the reader's header, then its body.
export type PrintedMessage = Readonly<{
  subject: string;
  sender: string;
  address: string;
  // The full date, as the reader's date reads to VoiceOver.
  date: string;
  presentation: MessagePresentation;
}>;

const escape = (text: string) =>
  text
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replaceAll('"', '&quot;');

// Paper is light, so the page takes the light palette whatever the app's appearance.
const { textPrimary, textSecondary, separator } = palette.light;
const font = 'font-family:-apple-system,system-ui,sans-serif';

// The printed page: the subject, the sender's name and address, the date, then the body as the
// reader shows it. Formatted mail keeps its sanitized document and policy, so only the remote
// images the reader has already loaded, held as data, appear; plain text loads nothing at all.
export function printedMessageDocument(
  message: PrintedMessage,
  imageNotLoaded: string,
): string {
  const header =
    `<header style="${font};color:${textPrimary};margin:0 0 16px;padding:0 0 12px;border-bottom:1px solid ${separator}">` +
    `<h1 style="font-size:20px;line-height:1.25;margin:0 0 8px">${escape(message.subject)}</h1>` +
    `<div><strong>${escape(message.sender)}</strong>` +
    `<span style="color:${textSecondary}">&nbsp; ${escape(message.address)}</span></div>` +
    `<div style="color:${textSecondary}">${escape(message.date)}</div></header>`;
  const { rich, readable } = message.presentation;
  if (rich !== undefined) {
    const document = labelImagePlaceholders(rich.document, imageNotLoaded);
    const body = document.indexOf('<body>') + '<body>'.length;
    return document.slice(0, body) + header + document.slice(body);
  }
  const paragraphs = readable.paragraphs
    .map((spans) => `<p>${spans.map(({ text }) => escape(text)).join('')}</p>`)
    .join('');
  return (
    `<!doctype html><html><head><meta charset="utf-8">` +
    `<meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'">` +
    `<style>body{margin:0;${font};font-size:13px;line-height:1.5;color:${textPrimary};` +
    `white-space:pre-wrap;overflow-wrap:break-word}p{margin:0 0 12px}</style></head>` +
    `<body>${header}${paragraphs}</body></html>`
  );
}
