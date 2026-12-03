import type { ComponentValue } from '@csstools/css-parser-algorithms';
/* oxlint-disable typescript/prefer-readonly-parameter-types -- parse5 tree nodes are mutable library types; the sanitizer only reads them. */
import type { DefaultTreeAdapterTypes } from 'parse5';

import {
  isSimpleBlockNode,
  isTokenNode,
  isWhiteSpaceOrCommentNode,
  parseListOfComponentValues,
} from '@csstools/css-parser-algorithms';
import {
  isTokenAtKeyword,
  isTokenBadString,
  isTokenCDC,
  isTokenCDO,
  isTokenBadURL,
  isTokenColon,
  isTokenComment,
  isTokenDelim,
  isTokenIdent,
  isTokenOpenCurly,
  isTokenSemicolon,
  isTokenString,
  ParseErrorMessage,
  tokenize,
  TokenType,
} from '@csstools/css-tokenizer';
import * as Arr from 'effect/Array';
import * as Order from 'effect/Order';
import { defaultTreeAdapter, html as htmlSpec, parse } from 'parse5';

import type { ImageFacts } from './inline-images.ts';
import type { ReadableBody } from './readable-text.ts';

import { opacityNumber } from './css-opacity.ts';
import { inlineImageLimits } from './inline-images.ts';
import { messageLinkHref, vettedHref } from './link-inspection.ts';
import {
  hasReadableText,
  hasVisibleText,
  messageLinkLimit,
  paragraphBuilder,
} from './readable-text.ts';
import { channelsOf, luminanceOf, palette } from './theme.ts';

type Node = DefaultTreeAdapterTypes.ChildNode;
type Element = DefaultTreeAdapterTypes.Element;

// An admitted MIME Inline Image, as standard base64 for an app-generated `data:` source.
export interface InlineImage extends ImageFacts {
  readonly contentId: string;
  readonly data: string;
}

// Admitted Remote Message Content: validated bytes the app fetched or restored for an authorized
// presentation, keyed by its exact HTTPS source.
export type RemoteImage = ImageFacts & Readonly<{ data: string }>;

export interface BodyLink {
  readonly href: string;
  // The link's visible text, for inspection and keyboard access.
  readonly text: string;
}

export interface SanitizedHtml {
  // A complete app-owned document for the isolated WebKit view.
  readonly document: string;
  // The same content as readable text: the fallback when rich presentation is unavailable.
  readonly readable: ReadableBody;
  // Readable text, a referenced Content-ID image, or a blocked-image placeholder.
  readonly renderable: boolean;
  // Visible `cid:` references, in document order, for MIME resolution.
  readonly contentIds: readonly string[];
  // Every visible occurrence, including duplicates, for the presentation image budget.
  readonly contentIdOccurrences: readonly string[];
  // Every visible, non-tracking HTTPS image occurrence in document order, admitted or not; a
  // placeholder's `data-remote` attribute is its index here.
  readonly remoteImages: readonly string[];
  // App-generated image or placeholder markup at the matching remote occurrence index.
  readonly remoteNodes: readonly string[];
  readonly links: readonly BodyLink[];
  // Whether the body has trailing quoted history rather than interleaved replies.
  readonly quoted: boolean;
}

// Scripts, metadata, embedded content, form controls and foreign markup never reach the output.
const removed = new Set([
  'applet',
  'area',
  'audio',
  'base',
  'button',
  'canvas',
  'datalist',
  'dialog',
  'embed',
  'fieldset',
  'frame',
  'frameset',
  'head',
  'iframe',
  'input',
  'link',
  'map',
  'math',
  'meta',
  'meter',
  'noscript',
  'object',
  'optgroup',
  'option',
  'output',
  'picture',
  'portal',
  'progress',
  'script',
  'select',
  'slot',
  'source',
  'style',
  'svg',
  'template',
  'textarea',
  'title',
  'track',
  'video',
]);

// The passive elements the reader admits.
const admitted = new Set([
  'a',
  'b',
  'blockquote',
  'br',
  'caption',
  'center',
  'cite',
  'code',
  'col',
  'colgroup',
  'dd',
  'div',
  'dl',
  'dt',
  'em',
  'h1',
  'h2',
  'h3',
  'h4',
  'h5',
  'h6',
  'hr',
  'i',
  'img',
  'li',
  'ol',
  'p',
  'pre',
  'q',
  's',
  'small',
  'span',
  'strike',
  'strong',
  'sub',
  'sup',
  'table',
  'tbody',
  'td',
  'tfoot',
  'th',
  'thead',
  'tr',
  'u',
  'ul',
]);

// Structural elements outside the admitted set keep their content as a block or inline span.
const asBlock = new Set([
  'address',
  'article',
  'aside',
  'details',
  'figcaption',
  'figure',
  'footer',
  'form',
  'header',
  'hgroup',
  'main',
  'nav',
  'section',
  'summary',
]);

// Elements that end a paragraph of the readable fallback.
const paragraphs = new Set([
  ...asBlock,
  'blockquote',
  'caption',
  'center',
  'dd',
  'div',
  'dl',
  'dt',
  'h1',
  'h2',
  'h3',
  'h4',
  'h5',
  'h6',
  'hr',
  'li',
  'ol',
  'p',
  'pre',
  'table',
  'tr',
  'ul',
]);

const number = /^\d{1,4}$/u;
const length = /^\d{1,5}(?:%|px)?$/iu;
const text = /^[^<>]{0,1000}$/u;

const attributeRules: Readonly<Record<string, RegExp>> = {
  abbr: text,
  align: /^(?:left|right|center|justify|middle|top|bottom)$/iu,
  alt: text,
  border: number,
  cellpadding: number,
  cellspacing: number,
  colspan: number,
  dir: /^(?:ltr|rtl)$/iu,
  headers: text,
  height: length,
  lang: /^[a-z]{1,8}(?:-[\da-z]{1,8})*$/iu,
  role: /^(?:presentation|none|table|grid)$/iu,
  rowspan: number,
  scope: /^(?:row|col|rowgroup|colgroup)$/iu,
  span: number,
  start: number,
  summary: text,
  title: text,
  valign: /^(?:top|middle|bottom|baseline)$/iu,
  value: number,
  width: length,
};

const elementAttributes: Readonly<Record<string, readonly string[]>> = {
  col: ['align', 'span', 'valign', 'width'],
  colgroup: ['align', 'span', 'valign', 'width'],
  img: ['alt', 'height', 'width'],
  li: ['value'],
  ol: ['start', 'type'],
  table: [
    'align',
    'border',
    'cellpadding',
    'cellspacing',
    'role',
    'summary',
    'width',
  ],
  td: [
    'abbr',
    'align',
    'colspan',
    'headers',
    'height',
    'rowspan',
    'valign',
    'width',
  ],
  th: [
    'abbr',
    'align',
    'colspan',
    'headers',
    'height',
    'rowspan',
    'scope',
    'valign',
    'width',
  ],
  ul: ['type'],
};

const listTypes: Readonly<Record<string, RegExp>> = {
  ol: /^[1aAiI]$/u,
  ul: /^(?:disc|circle|square)$/iu,
};

// CSS properties kept from a sender's inline style; text colors and backgrounds are the app's.
const properties = new Set([
  'border',
  'border-bottom',
  'border-bottom-style',
  'border-bottom-width',
  'border-collapse',
  'border-left',
  'border-left-style',
  'border-left-width',
  'border-right',
  'border-right-style',
  'border-right-width',
  'border-spacing',
  'border-style',
  'border-top',
  'border-top-style',
  'border-top-width',
  'border-width',
  'display',
  'font-family',
  'font-size',
  'font-style',
  'font-weight',
  'height',
  'letter-spacing',
  'line-height',
  'margin',
  'margin-bottom',
  'margin-left',
  'margin-right',
  'margin-top',
  'max-height',
  'max-width',
  'min-height',
  'min-width',
  'overflow-wrap',
  'padding',
  'padding-bottom',
  'padding-left',
  'padding-right',
  'padding-top',
  'text-align',
  'text-decoration',
  'text-indent',
  'text-transform',
  'vertical-align',
  'visibility',
  'white-space',
  'width',
  'word-break',
  'word-wrap',
]);

// Values that could load, execute, reference or escape the declaration.
const unsafeValue =
  /url\s*\(|image-set|expression\s*\(|var\s*\(|attr\s*\(|env\s*\(|javascript:|@|\\|[<>{}]|\/\*/iu;

const displays =
  /^(?:block|inline|inline-block|list-item|table|table-row|table-cell|table-row-group|table-header-group|table-footer-group|table-column|table-column-group|table-caption)$/iu;

// Keep sizing to literal lengths and keywords; unvalidated CSS functions cannot mask pixels.
const dimensionValue =
  /^(?:\+?(?<amount>(?:\d+(?:\.\d+)?|\.\d+)(?:e[+-]?\d+)?)(?<unit>%|px|em|rem|ex|ch|vw|vh|vmin|vmax|cm|mm|in|pt|pc)?|auto|min-content|max-content|fit-content|stretch|inherit|initial|unset|revert(?:-layer)?)$/iu;

const cssDimension = (value: string) => {
  const match = dimensionValue.exec(value);
  return (
    match !== null &&
    (match[1] === undefined || match[2] !== undefined || Number(match[1]) === 0)
  );
};

const pixels = (value: string | undefined) => {
  const match = dimensionValue.exec(value?.trim() ?? '');
  if (match?.[1] === undefined) {
    return undefined;
  }
  const amount = Number(match[1]);
  return amount === 0 || match[2] === undefined || /^px$/iu.test(match[2])
    ? amount
    : undefined;
};

interface FilteredStyle {
  readonly css: string;
  // Content no one sees: hidden preheaders, zero-sized or off-canvas text.
  readonly hidden: boolean;
  readonly declared: ReadonlyMap<string, string>;
  // The declarations WebKit receives; dimensions and readable text use these values.
  readonly retained: ReadonlyMap<string, string>;
}

// Content no one sees: hidden preheaders, zero-sized or off-canvas text.
const hiddenBy: ReadonlyArray<
  (declared: ReadonlyMap<string, string>) => boolean
> = [
  (declared) => /^none$/iu.test(declared.get('display') ?? ''),
  (declared) => {
    const opacity = opacityNumber(declared.get('opacity') ?? '');
    return opacity !== undefined && (Number.isNaN(opacity) || opacity <= 0);
  },
];

// Model only retained literal font sizes and keywords. Unsupported expressions are discarded
// before rendering, so invisible expression text cannot mask a link's visible address.
const sizeValue =
  /^(?<amount>[+-]?(?:\d+(?:\.\d+)?|\.\d+)(?:e[+-]?\d+)?)(?<unit>%|px|em|rem|ex|ch|vw|vh|vmin|vmax|cm|mm|q|in|pt|pc)?$/u;
const fontKeyword =
  /^(?:xx-small|x-small|small|medium|large|x-large|xx-large|xxx-large|larger|smaller|inherit|initial|unset|revert(?:-layer)?)$/u;
const cssFontSize = (raw: string) => {
  const value = raw.toLowerCase();
  const size = sizeValue.exec(value);
  return size === null
    ? fontKeyword.test(value)
    : Number.isFinite(Number(size[1])) &&
        Number(size[1]) >= 0 &&
        /^(?:px|em|rem|%|cm|mm|q|in|pt|pc)?$/u.test(size[2] ?? '') &&
        (size[2] !== undefined || Number(size[1]) === 0);
};

// Line-height budgeting must use the same values WebKit receives. Font-metric and
// viewport lengths, and expressions, have no reliable pixel basis in this traversal.
const cssLineHeight = (raw: string) => {
  const value = raw.toLowerCase();
  if (/^(?:normal|inherit|initial|unset|revert(?:-layer)?)$/u.test(value)) {
    return true;
  }
  const size = sizeValue.exec(value);
  return (
    size !== null &&
    Number.isFinite(Number(size[1])) &&
    Number(size[1]) >= 0 &&
    /^(?:px|em|rem|%|cm|mm|q|in|pt|pc)?$/u.test(size[2] ?? '')
  );
};

// Reader geometry in CSS pixels. The Mac default body is 13px; Dynamic Type remains enabled.
// Emitted font normalization keeps the readability cutoff independent of the actual body size.
const rootFontPixels = 16;
const bodyFontPixels = 13;
const narrowestReaderPixels = 320;
// A conservative legibility cutoff, not a claim that smaller text paints no pixels.
const minimumTextPixels = 4;

const absoluteUnits = new Map([
  ['px', 1],
  ['pt', 96 / 72],
  ['pc', 16],
  ['in', 96],
  ['cm', 96 / 2.54],
  ['mm', 96 / 25.4],
  ['q', 96 / 101.6],
  ['rem', rootFontPixels],
  ['vw', narrowestReaderPixels / 100],
  ['vh', narrowestReaderPixels / 100],
  ['vmin', narrowestReaderPixels / 100],
  ['vmax', narrowestReaderPixels / 100],
]);

// A signed CSS length in pixels, given the font size em units use and the basis of percentages.
const lengthPixels = (
  value: string | undefined,
  { font, percent }: Readonly<{ font: number; percent: number }>,
) => {
  const parsed =
    /^(?<amount>[+-]?(?:\d+(?:\.\d+)?|\.\d+)(?:e[+-]?\d+)?)(?<unit>[a-z%]*)$/u.exec(
      value?.trim().toLowerCase() ?? '',
    );
  if (parsed === null) {
    return undefined;
  }
  const amount = Number(parsed[1]);
  const unit = parsed[2] ?? '';
  const scale =
    new Map([
      ['em', font],
      ['ex', font / 2],
      ['ch', font / 2],
      ['%', percent / 100],
    ]).get(unit) ?? absoluteUnits.get(unit);
  if (amount === 0) {
    return 0;
  }
  return scale === undefined ? undefined : amount * scale;
};

// Font sizes browsers give these elements when the sender sets none.
const defaultFontSizes = new Map([
  ['h1', '2em'],
  ['h2', '1.5em'],
  ['h3', '1.17em'],
  ['h5', '0.83em'],
  ['h6', '0.67em'],
  ['small', 'smaller'],
  ['sub', 'smaller'],
  ['sup', 'smaller'],
]);

export const fontKeywordPixels = new Map([
  ['xx-small', 9],
  ['x-small', 10],
  ['small', 13],
  ['medium', 16],
  ['initial', 16],
  ['large', 18],
  ['x-large', 24],
  ['xx-large', 32],
  ['xxx-large', 48],
]);

const fontValueIn = (value: string | undefined, tag: string) =>
  value === undefined || /^(?:revert(?:-layer)?)$/iu.test(value)
    ? defaultFontSizes.get(tag)
    : value;

// The sender cannot choose viewport/font-metric units whose rendered size is unknown here.
// Pin tiny sizes to the model and give retained relative sizes a 4px rendering floor. Ordinary
// body text still uses Dynamic Type, and relative sizes above the cutoff continue to scale.
const normalizeFont = (style: FilteredStyle, tag: string, font: number) => {
  const value = fontValueIn(style.retained.get('font-size'), tag)
    ?.trim()
    .toLowerCase();
  if (value === undefined) {
    return style;
  }
  let relative = value;
  if (value === 'larger') {
    relative = '120%';
  } else if (value === 'smaller') {
    relative = `${100 / 1.2}%`;
  }
  let size = relative;
  if (font < minimumTextPixels) {
    size = `${font}px`;
  } else if (/(?:em|%)$/u.test(relative)) {
    size = `max(4px, ${relative})`;
  }
  return {
    ...style,
    retained: new Map([...style.retained, ['font-size', size]]),
  };
};

// The computed font size an element's text uses: relative sizes scale the parent's, so a chain
// of small factors under a large parent can still paint legible text.
const fontSizeIn = (value: string | undefined, parent: number, tag: string) => {
  const declared = fontValueIn(value, tag)?.trim().toLowerCase();
  if (declared === undefined) {
    return parent;
  }
  const keyword = fontKeywordPixels.get(declared);
  if (keyword !== undefined) {
    return keyword;
  }
  if (declared === 'larger' || declared === 'smaller') {
    return declared === 'larger' ? parent * 1.2 : parent / 1.2;
  }
  const resolved = lengthPixels(declared, { font: parent, percent: parent });
  return resolved === undefined || resolved < 0 ? parent : resolved;
};

// An element's font, resolved against its parent's as fitted to a sender box and as the sender
// set it. Text that was readable before an ancestor's font was fitted stays readable (#2213).
const fontIn = (
  value: string | undefined,
  tag: string,
  {
    parent,
    natural,
    image,
  }: Readonly<{ parent: number; natural: number; image: boolean }>,
) => {
  const size = (from: number) =>
    image ? from * 0.85 : fontSizeIn(value, from, tag);
  const unfitted = size(natural);
  return {
    font:
      unfitted >= minimumTextPixels
        ? Math.max(size(parent), minimumTextPixels)
        : size(parent),
    natural: unfitted,
  };
};

// Signed lengths for offsets; a nonzero number needs a unit, as WebKit requires.
const offsetValue =
  /^(?<sign>[+-])?(?<amount>(?:\d+(?:\.\d+)?|\.\d+)(?:e[+-]?\d+)?)(?<unit>%|px|em|rem|ex|ch|vw|vh|vmin|vmax|cm|mm|in|pt|pc)?$/iu;

const cssWideKeyword = /^(?:inherit|initial|unset|revert(?:-layer)?)$/iu;

// Resolve physical margins in emitted declaration order, including shorthand resets.
const marginEdges = (
  declared: ReadonlyMap<string, string>,
  inherited: ReadonlyMap<string, string>,
) => {
  const edges = new Map<string, string>();
  const assign = (edge: string, value: string) => {
    let resolved = value;
    if (/^inherit$/iu.test(value)) {
      resolved = inherited.get(edge) ?? '0';
    } else if (cssWideKeyword.test(value)) {
      resolved = '0';
    }
    edges.set(edge, resolved);
  };
  for (const [name, value] of declared) {
    if (name === 'margin') {
      const [top = '0', right = top, bottom = top, left = right] =
        value.split(/\s+/u);
      assign('top', top);
      assign('right', right);
      assign('bottom', bottom);
      assign('left', left);
    } else if (name.startsWith('margin-')) {
      assign(name.slice(7), value);
    }
  }
  return edges;
};

// Large positive spacing pushes content past the reader's right edge, or a whole label below
// the viewport; whether glyphs stay visible depends on wrapping, so it is normalized. Even a
// large offset can leave wrapped text visible, so it cannot by itself justify omitting a label.
const farRight = (value: string | undefined, font: number) =>
  (lengthPixels(value, { font, percent: narrowestReaderPixels }) ?? 0) >=
  narrowestReaderPixels;

// Padding and border widths take no negative values; any large token drops the declaration.
const spacingProperties = new Set([
  'padding',
  'padding-top',
  'padding-bottom',
  'padding-left',
  'padding-right',
  'border',
  'border-top',
  'border-bottom',
  'border-left',
  'border-right',
  'border-width',
  'border-top-width',
  'border-bottom-width',
  'border-left-width',
  'border-right-width',
  'border-spacing',
]);

const colorFunctions = /\b(?:rgba?|hsla?)\([^()]*\)/giu;

const normalizeTextSpacing = (retained: Map<string, string>, font: number) => {
  if (farRight(retained.get('text-indent'), font)) {
    retained.set('text-indent', '0');
  }
  for (const name of ['vertical-align', 'letter-spacing']) {
    if (
      Math.abs(
        lengthPixels(retained.get(name), { font, percent: font }) ?? 0,
      ) >= narrowestReaderPixels
    ) {
      retained.set(name, '0');
    }
  }
  const lineHeight = retained.get('line-height');
  if (
    (lengthPixels(lineHeight, { font, percent: font }) ??
      Number(lineHeight) * font) >= narrowestReaderPixels
  ) {
    retained.set('line-height', 'normal');
  }
};

const normalizeSpacing = (
  declarations: ReadonlyMap<string, string>,
  font: number,
) => {
  const retained = new Map(declarations);
  normalizeTextSpacing(retained, font);
  // Keep desktop email widths while preventing aligned text in oversized boxes from
  // escaping their containing block. Unlike spacing, a 600px layout is ordinary mail.
  for (const name of ['width', 'min-width']) {
    const value = retained.get(name);
    if (farRight(value, font)) {
      retained.set(name, `min(100%, ${value})`);
    }
  }
  // A tall box pushes the text after it below the viewport, away from the label it extends;
  // without the height, images keep the reader's automatic height and their aspect ratio.
  for (const name of ['height', 'min-height']) {
    if (farRight(retained.get(name), font)) {
      retained.delete(name);
    }
  }
  for (const [name, value] of retained) {
    if (
      spacingProperties.has(name) &&
      // A closing color parenthesis separates CSS tokens even without whitespace.
      value
        .replaceAll(colorFunctions, ' ')
        .split(/\s+/u)
        .some((token) => farRight(token, font))
    ) {
      retained.delete(name);
    }
  }
  return retained;
};

const normalizeMargins = (
  style: FilteredStyle,
  margins: Map<string, string>,
  {
    display,
    directional,
    font,
  }: Readonly<{ display: string; directional: boolean; font: number }>,
) => {
  const retained = normalizeSpacing(style.retained, font);
  for (const edge of ['left', 'right', 'top', 'bottom']) {
    if (
      farRight(margins.get(edge), font) &&
      (edge === 'right' ? directional : !/^table-(?!caption$)/u.test(display))
    ) {
      margins.set(edge, '0');
      const name = `margin-${edge}`;
      retained.delete(name);
      retained.set(name, '0');
    }
  }
  return {
    ...style,
    retained,
    css: [...retained].map(([name, value]) => `${name}: ${value}`).join('; '),
  };
};

// Table boxes already grow to their content, and spacer cells keep heights that ignore
// `min-height`.
const tableBox = /^table(?!-caption$)/u;

// A length or percentage, as opposed to a keyword or an emitted expression.
const definite = (value: string | undefined) =>
  lengthPixels(value, { font: 1, percent: 1 }) !== undefined;

// Whether a box has a sender width its descendants must stay inside.
const senderSized = ({ retained }: FilteredStyle) =>
  ['width', 'max-width'].some((name) => {
    const value = retained.get(name);
    return definite(value) || value?.startsWith('min(') === true;
  });

// A percentage of an auto-height container resolves to zero, even inside max(), so a mixed
// pair keeps its absolute length.
const minimumHeight = (height: string, minimum: string | undefined) => {
  if (minimum === undefined || !definite(minimum)) {
    return height;
  }
  if (height.endsWith('%') === minimum.endsWith('%')) {
    return `max(${height}, ${minimum})`;
  }
  return height.endsWith('%') ? minimum : height;
};

// Outside tables, a fixed height becomes a minimum and a maximum height is dropped.
const grownHeight = (
  name: string,
  value: string,
  retained: ReadonlyMap<string, string>,
): ReadonlyArray<readonly [string, string]> | undefined => {
  if (name === 'max-height') {
    return [];
  }
  if (name === 'min-height') {
    return definite(retained.get('height')) ? [] : [[name, value]];
  }
  if (name !== 'height') {
    return undefined;
  }
  return definite(value)
    ? [['min-height', minimumHeight(value, retained.get('min-height'))]]
    : [];
};

// Browser default horizontal offsets of admitted elements.
const defaultOffsets = new Map<
  string,
  ReadonlyArray<readonly [string, string]>
>([
  [
    'blockquote',
    [
      ['margin-left', '40px'],
      ['margin-right', '40px'],
    ],
  ],
  ['dd', [['margin-left', '40px']]],
  ['ol', [['padding-left', '40px']]],
  ['ul', [['padding-left', '40px']]],
]);

const borderKeywords = new Map([
  ['thin', '1px'],
  ['medium', '3px'],
  ['thick', '5px'],
]);
const borderStyles =
  /^(?:none|hidden|dotted|dashed|solid|double|groove|ridge|inset|outset)$/iu;
const horizontalEdge =
  /^(?<box>margin|padding|border)(?:-(?<side>left|right))?(?:-(?<part>width|style))?$/u;

// One side of a top, right, bottom, left shorthand.
const sideOf = (value: string, side: string) => {
  const [top = '0', right = top, , left = right] = value.split(/\s+/u);
  return side === 'left' ? left : right;
};

// The style and width a border shorthand sets; omitted, they are none and medium.
const borderSide = (
  value: string,
  side: string,
): ReadonlyArray<readonly [string, string]> => {
  const tokens = value.replaceAll(colorFunctions, ' ').split(/\s+/u);
  const style = tokens.find((token) => borderStyles.test(token));
  const width = tokens.find(
    (token) => borderKeywords.has(token.toLowerCase()) || definite(token),
  );
  return [
    [`border-${side}-style`, style ?? 'none'],
    [`border-${side}-width`, width ?? 'medium'],
  ];
};

// The left and right edges one declaration sets, such as `padding-left` from `padding`.
const horizontalEdges = (
  name: string,
  value: string,
): ReadonlyArray<readonly [string, string]> => {
  // Hermes omits named groups from results, so captures are read by position.
  const [, box, side, part] = horizontalEdge.exec(name) ?? [];
  if (box === undefined) {
    return [];
  }
  return (side === undefined ? ['left', 'right'] : [side]).flatMap((edge) => {
    const own =
      side === undefined && name !== 'border' ? sideOf(value, edge) : value;
    if (box === 'border' && part === undefined) {
      return borderSide(own, edge);
    }
    return [[`${box}-${edge}${part === undefined ? '' : `-${part}`}`, own]];
  });
};

// A box's horizontal margins, borders and paddings over the browser's defaults, as nonzero
// lengths. A later longhand overrides a shorthand, a negative padding or border is invalid and
// ignored, and a border without a style has no width.
const horizontalOffsets = (
  retained: ReadonlyMap<string, string>,
  defaults: ReadonlyArray<readonly [string, string]>,
) => {
  const edges = new Map([
    ...defaults,
    ...[...retained]
      .filter(
        ([name, value]) =>
          name.startsWith('margin') ||
          !/(?:^|\s)-/u.test(value.replaceAll(colorFunctions, ' ')),
      )
      .flatMap(([name, value]) => horizontalEdges(name, value)),
  ]);
  return ['left', 'right']
    .flatMap((side) => [
      edges.get(`margin-${side}`),
      edges.get(`padding-${side}`),
      /^(?:none|hidden)?$/iu.test(edges.get(`border-${side}-style`) ?? '')
        ? undefined
        : (edges.get(`border-${side}-width`) ?? 'medium'),
    ])
    .map((value) => borderKeywords.get(value?.toLowerCase() ?? '') ?? value)
    .filter(
      (value): value is string =>
        value !== undefined &&
        !/^(?:auto|-.*)$/iu.test(value) &&
        lengthPixels(value, { font: 1, percent: 1 }) !== 0,
    );
};

// Viewport lengths grow past the reader's narrowest width, so they have no pixel bound here.
const offsetPixels = (value: string, font: number, percent: number) =>
  /v(?:w|h|min|max)$/iu.test(value)
    ? Infinity
    : (lengthPixels(value, { font, percent }) ?? Infinity);

// A width as the sender set it, before a wide one was bounded by the reader.
const senderWidth = (value: string) =>
  value.replace(/^min\(100%,\s*(?<width>.+)\)$/u, '$1');

// What a box's offsets leave of its containing block.
const widthLeft = (offsets: readonly string[]) =>
  offsets.length === 0 ? '100%' : `calc(100% - ${offsets.join(' - ')})`;

// Inside a box of sender width, a width cannot exceed what its offsets leave of it, and
// content-sized widths are removed. An inherited width can copy the box's declared width past
// its maximum, so it fills the box instead; an inline block without one would shrink to its
// longest word.
const boundedWidth =
  (offsets: readonly string[]) =>
  ([name, declared]: readonly [string, string]) => {
    if (!['width', 'min-width', 'max-width'].includes(name)) {
      return [[name, declared] as const];
    }
    const value = senderWidth(declared);
    if (definite(value)) {
      return [[name, `min(${widthLeft(offsets)}, ${value})`] as const];
    }
    if (name === 'width' && /^inherit$/iu.test(value)) {
      return [[name, widthLeft(offsets)] as const];
    }
    return /content|stretch|inherit/iu.test(value)
      ? []
      : [[name, value] as const];
  };

// Sender boxes keep their text inside them, where a later image or button fill could cover it
// (#2204). Images keep their sizes.
const containedBox = (
  style: FilteredStyle,
  {
    tag,
    display,
    offsets,
  }: Readonly<{
    tag: string;
    display: string;
    offsets: readonly string[] | undefined;
  }>,
): FilteredStyle => {
  if (tag === 'img' || tableBox.test(display)) {
    return style;
  }
  const declarations = [...style.retained].flatMap(
    ([name, value]) =>
      grownHeight(name, value, style.retained) ?? [[name, value] as const],
  );
  const retained = new Map(
    offsets === undefined
      ? declarations
      : declarations.flatMap(boundedWidth(offsets)),
  );
  if (
    offsets !== undefined &&
    display === 'inline-block' &&
    !senderSized({ ...style, retained })
  ) {
    retained.set('max-width', widthLeft(offsets));
  }
  return {
    ...style,
    retained,
    css: [...retained].map(([name, value]) => `${name}: ${value}`).join('; '),
  };
};

// The width a box leaves its text, at the reader's narrowest: a sender width, and inside a box
// of one, what offsets leave of it. A table grows to its content, so inside a box its cells
// share what the box leaves instead of their widths (#2213).
const roomIn = (
  display: string,
  style: FilteredStyle,
  {
    parent,
    used,
    font,
  }: Readonly<{ parent: number | undefined; used: number; font: number }>,
) => {
  if (tableBox.test(display)) {
    return parent === undefined ? undefined : parent - used;
  }
  const percent = (parent ?? narrowestReaderPixels) - used;
  const widths = ['width', 'max-width'].map((name) => {
    const value = senderWidth(style.retained.get(name) ?? '');
    return /^inherit$/iu.test(value)
      ? percent
      : (lengthPixels(value, { font, percent }) ?? Infinity);
  });
  const own = display === 'inline' ? Infinity : Math.min(...widths);
  return own === Infinity && parent === undefined
    ? undefined
    : Math.min(own, percent);
};

const offsetTokens = new Map([
  ['margin', 4],
  ['margin-top', 1],
  ['margin-right', 1],
  ['margin-bottom', 1],
  ['margin-left', 1],
  ['text-indent', 1],
]);

// CSS-wide keywords stand alone; auto belongs only to margins. Keep text-indent to a single
// length: hanging/each-line require line-sensitive readability that this reader does not model.
const cssOffset = (name: string, value: string) => {
  if (cssWideKeyword.test(value)) {
    return true;
  }
  const tokens = value.trim().split(/\s+/u);
  return (
    tokens.length <= (offsetTokens.get(name) ?? 0) &&
    tokens.every((token) => {
      if (name !== 'text-indent' && /^auto$/iu.test(token)) {
        return true;
      }
      // Positional captures: Hermes leaves `groups` unset on some named-group results.
      const match = offsetValue.exec(token);
      return (
        match !== null && (match[3] !== undefined || Number(match[2]) === 0)
      );
    })
  );
};

// Sizes WebKit applies only when they follow the validated dimension grammar.
const dimensionProperties = new Set([
  'width',
  'height',
  'max-width',
  'max-height',
  'min-width',
  'min-height',
]);

const validSize = (name: string, value: string) => {
  if (name === 'font-size') {
    return cssFontSize(value);
  }
  if (name === 'line-height') {
    return cssLineHeight(value);
  }
  return !dimensionProperties.has(name) || cssDimension(value);
};

// Properties WebKit accepts only as one of these keywords.
const keywordValues = new Map([
  ['display', displays],
  [
    'visibility',
    /^(?:visible|hidden|collapse|inherit|initial|unset|revert(?:-layer)?)$/iu,
  ],
]);

// A CSS function outside quoted strings, such as calc(), whose geometry the sanitizer cannot
// bound, so such a value is never emitted. Plain color functions carry no geometry, so ordinary
// borders such as `1px solid rgb(…)` stay; a function nested inside one still counts.
const cssFunction = (value: string) =>
  value
    .replaceAll(/"[^"]*"|'[^']*'/gu, '')
    .replaceAll(colorFunctions, ' ')
    .includes('(');

const keptDeclaration = ([name, value]: readonly [string, string]) =>
  properties.has(name) &&
  value !== '' &&
  !unsafeValue.test(value) &&
  !cssFunction(value) &&
  validSize(name, value) &&
  (!offsetTokens.has(name) || cssOffset(name, value)) &&
  (keywordValues.get(name)?.test(value) ?? true);

// Retain native table roles: anonymous boxes from sender display overrides would otherwise
// disagree with the span grid used to exclude collapsed cells before CID discovery.
const tableDisplays = new Map([
  ['table', 'table'],
  ['col', 'table-column'],
  ['colgroup', 'table-column-group'],
  ['thead', 'table-header-group'],
  ['tbody', 'table-row-group'],
  ['tfoot', 'table-footer-group'],
  ['tr', 'table-row'],
  ['td', 'table-cell'],
  ['th', 'table-cell'],
]);

// Source validity is separate from retention: flex can override none even though it is omitted
// from the output. These display forms are accepted by the supported WebKit host; run-in, ruby
// and multi-keyword list-item forms are not. Outside/inside keywords occur at most once each.
const displayOutside = '(?:block|inline)';
const displayInside = '(?:flow|flow-root|table|flex|grid)';
const hidingGrammar = new Map([
  [
    'display',
    new RegExp(
      `^(?:none|contents|list-item|inline-(?:block|table|flex|grid)|-webkit-(?:inline-)?(?:box|flex)|table-(?:row-group|header-group|footer-group|row|cell|column-group|column|caption)|${displayOutside}(?:[\\t\\n\\f\\r ]+${displayInside})?|${displayInside}(?:[\\t\\n\\f\\r ]+${displayOutside})?)$`,
      'iu',
    ),
  ],
  ['visibility', /^(?:visible|hidden|collapse)$/iu],
]);

// Validate literal sizes before importance selection, including units the reader does not
// retain. Otherwise an invalid important value blocks a valid normal one, or an unretained
// viewport/font-metric size incorrectly leaves a preceding zero in place.
const sourceLength =
  /^(?<amount>[+-]?(?:\d+(?:\.\d+)?|\.\d+)(?:e[+-]?\d+)?)(?<unit>%|px|cm|mm|q|in|pt|pc|r?(?:em|ex|cap|ch|ic|lh)|[sld]?v(?:w|h|i|b|min|max)|cq(?:w|h|i|b|min|max))?$/iu;
const sourceSizing = new Set([
  ...dimensionProperties,
  'font-size',
  'line-height',
]);
const validSourceLength = (size: readonly string[], unitless: boolean) =>
  Number.isFinite(Number(size[1])) &&
  Number(size[1]) >= 0 &&
  (unitless || size[2] !== undefined || Number(size[1]) === 0);
const sourceSize = (name: string, raw: string) => {
  if (!sourceSizing.has(name)) {
    return true;
  }
  const value = raw.toLowerCase();
  const size = sourceLength.exec(value);
  if (size !== null) {
    return validSourceLength(size, name === 'line-height');
  }
  if (name === 'font-size') {
    return fontKeyword.test(value);
  }
  if (name === 'line-height') {
    return value === 'normal';
  }
  return (
    /^(?:min-content|max-content|fit-content|stretch)$/u.test(value) ||
    value === (name.startsWith('max-') ? 'none' : 'auto')
  );
};

// CSS keywords are ASCII-insensitive; Unicode regex folding must not turn LONG S or Kelvin
// signs into accepted hiding/size/offset keywords. These supported grammars contain no strings.
const sourceGrammarProperties = new Set([
  ...sourceSizing,
  ...offsetTokens.keys(),
  ...hidingGrammar.keys(),
  'opacity',
]);
const acceptedOffset = (name: string, value: string) =>
  !offsetTokens.has(name) ||
  (!/[^\S\t\n\f\r ]/u.test(value) && cssOffset(name, value));
const acceptedDeclaration = (name: string, value: string) =>
  value !== '' &&
  (!sourceGrammarProperties.has(name) || !/[^\p{ASCII}]/u.test(value)) &&
  (cssWideKeyword.test(value) ||
    (name === 'opacity'
      ? opacityNumber(value) !== undefined
      : sourceSize(name, value) &&
        acceptedOffset(name, value) &&
        (hidingGrammar.get(name)?.test(value) ?? true)));

// CSS escapes as WebKit decodes them: up to six hex digits and one optional whitespace, or any
// other character taken literally. Invalid code points become U+FFFD.
const cssEscape =
  /\\(?:(?<hex>[\da-f]{1,6})(?:\r\n|[\t\n\f\r ])?|(?<literal>[^\n\f\r\da-f]))/giu;
const unescapeCSS = (source: string) =>
  source.replaceAll(
    cssEscape,
    (_escape: string, hex: string | undefined, literal: string | undefined) => {
      if (hex === undefined) {
        return literal ?? '';
      }
      const code = Number.parseInt(hex, 16);
      // Zero, surrogates and values past U+10FFFF are not characters.
      return code === 0 ||
        code > 1_114_111 ||
        (code >= 55_296 && code <= 57_343)
        ? '\uFFFD'
        : String.fromCodePoint(code);
    },
  );

// The source token may contain escapes; its decoded spelling must also be an identifier
// that can be emitted without escapes. Escaped digits remain identifiers, never numbers.
const plainCSSIdentifier =
  /^(?:--|-?[a-z_\u0080-\u{10FFFF}])[\w\u0080-\u{10FFFF}-]*$/iu;
// A hex escape takes every hex digit it can, as CSS tokenizes it. Letting it stop short would let
// the identifier's other characters take the rest, and backtracking grows exponentially (#3329).
const identEscape = cssEscape.source
  .replaceAll(/\(\?<[^>]+>/gu, '(?:')
  .replace(
    String.raw`[\da-f]{1,6}`,
    String.raw`(?:[\da-f]{6}|[\da-f]{1,5}(?![\da-f]))`,
  );
const identStart = String.raw`(?:[a-z_\u0080-\u{10FFFF}]|${identEscape})`;
const identRest = String.raw`(?:[\w\u0080-\u{10FFFF}-]|${identEscape})`;
const identSource = `(?:--|-?${identStart})${identRest}*`;
const sourceCSSIdentifier = new RegExp(`^${identSource}$`, 'iu');
// A declaration that used escapes is emitted only when its decoded value cannot change how the
// emitted style splits or quotes.
const plainEscapedValue = /^[^;:"'\\\n\r\f]*$/u;

// Declaration source with comments replaced by trivia and newlines preprocessed as WebKit does.
// Source math validation keeps comments as empty ones; values replace them with spaces.
const sourceOf = (nodes: readonly ComponentValue[], comment: string) =>
  nodes
    // An unclosed block or function has no end token.
    .flatMap((node) => node.tokens().filter((token) => token !== undefined))
    .map((token) => (isTokenComment(token) ? comment : token[1]))
    .join('')
    .replaceAll(/\r\n?|\f/gu, '\n')
    .replaceAll('\0', '\uFFFD');

const trimNodes = (nodes: readonly ComponentValue[]) => {
  let start = 0;
  let end = nodes.length;
  while (start < end && isWhiteSpaceOrCommentNode(nodes[start])) {
    start += 1;
  }
  while (end > start && isWhiteSpaceOrCommentNode(nodes[end - 1])) {
    end -= 1;
  }
  return nodes.slice(start, end);
};

const tokenAt = (nodes: readonly ComponentValue[], at: number) => {
  const node = nodes[at];
  return node !== undefined && isTokenNode(node) ? node.value : undefined;
};

// A string a line break interrupts is a bad string, and so is one the end of the attribute
// interrupts: reserialized, it would swallow the declarations after it.
const broken = (
  nodes: readonly ComponentValue[],
  unterminated: ReadonlySet<number>,
) =>
  nodes.some((node) =>
    node
      .tokens()
      .some(
        (token) =>
          token !== undefined &&
          (isTokenBadString(token) ||
            isTokenBadURL(token) ||
            (isTokenString(token) && unterminated.has(token[2]))),
      ),
  );

// A value without its trailing `!important`, which comments and whitespace may interrupt.
const withoutImportance = (value: readonly ComponentValue[]) => {
  const last = tokenAt(value, value.length - 1);
  const bang = trimNodes(value.slice(0, -1)).length - 1;
  const marker = tokenAt(value, bang);
  const important =
    last !== undefined &&
    isTokenIdent(last) &&
    last[4].value.toLowerCase() === 'important' &&
    marker !== undefined &&
    isTokenDelim(marker) &&
    marker[4].value === '!';
  return {
    value: important ? trimNodes(value.slice(0, bang)) : value,
    important,
  };
};

// A declaration's lowercased name and the value after its colon, or nothing without both.
const nameAndValue = (declaration: readonly ComponentValue[]) => {
  const name = tokenAt(declaration, 0);
  const [colon] = trimNodes(declaration.slice(1));
  return name !== undefined &&
    isTokenIdent(name) &&
    colon !== undefined &&
    isTokenNode(colon) &&
    isTokenColon(colon.value)
    ? {
        name: name[4].value.toLowerCase(),
        value: trimNodes(declaration.slice(declaration.indexOf(colon) + 1)),
      }
    : undefined;
};

// A `!` left after the trailing `!important` invalidates the declaration. Kept, a doubled
// `!important` would be emitted as an inline `!important` that outranks the reader's own rules.
const strayBang = (value: readonly ComponentValue[]) =>
  value.some((node) =>
    node
      .tokens()
      .some(
        (token) =>
          token !== undefined && isTokenDelim(token) && token[4].value === '!',
      ),
  );

// The decoded value, or nothing when WebKit would reject it. Escapes are admitted only where the
// decoded value is a plain identifier.
const decodedValue = (name: string, value: readonly ComponentValue[]) => {
  if (strayBang(value)) {
    return undefined;
  }
  const raw = sourceOf(value, '  ');
  const decoded = unescapeCSS(raw);
  const valid =
    !raw.includes('\\') ||
    (sourceCSSIdentifier.test(raw) && plainCSSIdentifier.test(decoded));
  const validMath =
    name !== 'opacity' ||
    !/^(?:calc|min|max|clamp)\(/iu.test(decoded) ||
    opacityNumber(sourceOf(value, '/**/')) !== undefined;
  return valid && validMath && acceptedDeclaration(name, decoded)
    ? decoded
    : undefined;
};

// One declaration's decoded name and value, or nothing when WebKit would reject it.
const readDeclaration = (
  nodes: readonly ComponentValue[],
  unterminated: ReadonlySet<number>,
) => {
  const declaration = trimNodes(nodes);
  const parts = nameAndValue(declaration);
  if (parts === undefined) {
    return undefined;
  }
  if (broken(declaration, unterminated)) {
    return { rejected: parts.name };
  }
  const { value, important } = withoutImportance(parts.value);
  const decoded = decodedValue(parts.name, value);
  return decoded === undefined
    ? { rejected: parts.name }
    : {
        name: parts.name,
        value: decoded,
        important,
        unsafe:
          sourceOf(declaration, '  ').includes('\\') &&
          !plainEscapedValue.test(decoded),
      };
};

// The component value parser throws past this nesting depth of blocks and functions.
const nestingLimit = 512;
const closers = new Map([
  [TokenType.Function, TokenType.CloseParen],
  [TokenType.OpenParen, TokenType.CloseParen],
  [TokenType.OpenSquare, TokenType.CloseSquare],
  [TokenType.OpenCurly, TokenType.CloseCurly],
]);
// Declarations end at semicolons outside blocks, functions, strings and URLs, as CSS Syntax and
// WebKit read them. Skip declarations nested past the parser's limit before recursive parsing.
const readDeclarations = (style: string) => {
  // Where strings the end of the attribute interrupts start.
  const unterminated = new Set<number>();
  const tokens = tokenize(
    { css: style },
    {
      onParseError: (error) => {
        if (error.message === ParseErrorMessage.UnexpectedEOFInString) {
          unterminated.add(error.sourceStart);
        }
      },
    },
  );
  const declarations = [];
  const open: TokenType[] = [];
  let from = 0;
  let tooDeep = false;
  for (const [index, token] of tokens.entries()) {
    const [type] = token;
    if (
      (isTokenSemicolon(token) && open.length === 0) ||
      type === TokenType.EOF
    ) {
      if (tooDeep) {
        declarations.push(null);
      } else {
        declarations.push(
          readDeclaration(
            parseListOfComponentValues(tokens.slice(from, index)),
            unterminated,
          ),
        );
      }
      from = index + 1;
      tooDeep = false;
    } else if (type === open.at(-1)) {
      open.pop();
    } else {
      const closer = closers.get(type);
      if (closer !== undefined) {
        open.push(closer);
        tooDeep ||= open.length > nestingLimit;
      }
    }
  }
  return declarations;
};

// Names and values are decoded before classification, so an escaped name hides what it names.
// Duplicates resolve as the cascade does: an important declaration wins over later normal ones,
// and a rejected one changes nothing beyond naming it in rejected.
export const parseDeclarations = (style: string) => {
  const declared = new Map<string, string>();
  const important = new Set<string>();
  const unsafe = new Set<string>();
  const rejected = new Set<string>();
  let limited = false;
  for (const declaration of readDeclarations(style)) {
    limited ||= declaration === null;
    if (declaration?.rejected !== undefined) {
      rejected.add(declaration.rejected);
    } else if (
      declaration !== undefined &&
      declaration !== null &&
      (declaration.important || !important.has(declaration.name))
    ) {
      const { name, value } = declaration;
      if (declaration.important) {
        important.add(name);
      }
      if (declaration.unsafe) {
        unsafe.add(name);
      } else {
        unsafe.delete(name);
      }
      // Keep the last declaration's position as well as its value for shorthand precedence.
      declared.delete(name);
      declared.set(name, value);
    }
  }
  return { declared, unsafe, limited, important, rejected };
};

// Values that keep text wrapping inside its box; `nowrap` and `pre` become their wrapping forms.
const unwrapped = new Map([
  ['nowrap', 'normal'],
  ['pre', 'pre-wrap'],
]);
const wrapping = new Map([
  [
    'white-space',
    /^(?:normal|pre-wrap|pre-line|break-spaces|inherit|initial|unset)$/u,
  ],
  ['overflow-wrap', /^(?:break-word|anywhere|inherit|unset)$/u],
  ['word-wrap', /^(?:break-word|anywhere|inherit|unset)$/u],
]);

// Sender CSS cannot pull content over other content, where opaque sender pixels or a button's
// fill could hide the reader's ink (#2029): negative margins and indents become zero, and text
// wraps inside its box rather than overflowing onto a neighbour.
const withoutOverlap = ([name, value]: readonly [string, string]) => {
  if (offsetTokens.has(name)) {
    const offsets = value
      .trim()
      .split(/\s+/u)
      .map((token) => (token.startsWith('-') ? '0' : token));
    return [[name, offsets.join(' ')] as const];
  }
  const allowed = wrapping.get(name);
  if (allowed === undefined) {
    return [[name, value] as const];
  }
  const keyword = value.toLowerCase();
  const wraps = unwrapped.get(keyword) ?? keyword;
  return allowed.test(wraps) ? [[name, wraps] as const] : [];
};

function filterDeclarations(
  {
    declared,
    unsafe,
  }: Readonly<{
    declared: ReadonlyMap<string, string>;
    unsafe: ReadonlySet<string>;
  }>,
  tag = '',
): FilteredStyle {
  const retained = new Map(
    [...declared]
      .filter(
        (declaration) =>
          !unsafe.has(declaration[0]) && keptDeclaration(declaration),
      )
      .flatMap(withoutOverlap),
  );
  const tableDisplay = tableDisplays.get(tag);
  if (
    tableDisplay !== undefined &&
    retained.get('display')?.toLowerCase() !== tableDisplay
  ) {
    retained.delete('display');
  }
  return {
    css: [...retained].map(([name, value]) => `${name}: ${value}`).join('; '),
    hidden: hiddenBy.some((check) => check(declared)),
    declared,
    retained,
  };
}

const filterStyle = (style: string, tag = '') =>
  filterDeclarations(parseDeclarations(style), tag);

const escapeText = (value: string) =>
  value
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;');
// URL-like runs of printable ASCII may break after each punctuation character and at least every
// 24 characters. Under `overflow-wrap: break-word` a table cell otherwise widens to hold the
// whole run; words, other scripts and emoji never split.
const breakableUrls = (value: string) =>
  (value.match(/[!-~]{25,}|[^!-~]+|[!-~]+/gu) ?? [])
    .map((part) =>
      part.length > 24 && /^[!-~]+$/u.test(part) && /[/?&=]/u.test(part)
        ? (part.match(/[^/?&=.,_-]{1,24}[/?&=.,_-]?|[/?&=.,_-]/gu) ?? [])
            .map(escapeText)
            .join('<wbr>')
        : escapeText(part),
    )
    .join('');

// A glyph: a character with the marks, emoji modifiers and joined characters drawn with it.
const glyph =
  /[\u{1F1E6}-\u{1F1FF}]{2}|[\s\S](?:[\p{M}\u{1F3FB}-\u{1F3FF}\u{E0020}-\u{E007F}]|\u200D[\s\S])*/gu;

// Inside a sender box a word longer than `glyphs` glyphs, a line of the box, may break anywhere,
// so its minimum width, even in a table, stays inside the box. It breaks only where it would
// overflow its line (#2213).
// `levels` is how many element levels fit below the text: a URL's break hints take the first,
// so a long URL's span is kept only when two fit.
const breakableText = (value: string, glyphs: number, levels: number) =>
  value
    .match(/[\t\n\f\r ]+|[^\t\n\f\r ]+/gu)
    ?.map((word) => {
      const hinted = levels > 0 ? breakableUrls(word) : escapeText(word);
      return levels > (hinted.includes('<wbr>') ? 1 : 0) &&
        word.length > glyphs &&
        (word.match(glyph) ?? []).length > glyphs
        ? `<span style="overflow-wrap: anywhere">${hinted}</span>`
        : hinted;
    })
    .join('') ?? '';

// How many glyphs fit on a line of a sender box: one font size each, after the indent and letter
// spacing it leaves room for.
const lineGlyphs = ({
  room,
  indent,
  spacing,
  font,
}: Readonly<{
  room: number | undefined;
  indent: number;
  spacing: number;
  font: number;
}>) =>
  room === undefined
    ? Infinity
    : Math.max(
        1,
        Math.floor(
          (room - Math.max(0, indent)) / (font + Math.max(0, spacing)),
        ),
      );
const escapeAttribute = (value: string) =>
  escapeText(value).replaceAll('"', '&quot;');

const attributeOf = (element: Element, name: string) =>
  element.attrs.find((attribute) => attribute.name.toLowerCase() === name)
    ?.value;

// A `cid:` reference as MIME resolution compares it: URI-decoded, without angle brackets.
const contentIdReference = (source: string) => {
  const reference = source.trim();
  if (!/^cid:/iu.test(reference)) {
    return undefined;
  }
  try {
    return decodeURIComponent(reference.slice(4)).replaceAll(/^<|>$/gu, '');
  } catch {
    return undefined;
  }
};

// An HTTPS image source that may become Remote Message Content: printable ASCII without
// credentials, whose authority no backslash ends early, as WebKit would. Native code validates
// the destination again before any request.
const remoteReference = (source: string) => {
  const reference = source.trim();
  if (
    !/^https:\/\/[^/\\?#@]+(?:[/?#][\u0021-\u007E]*)?$/iu.test(reference) ||
    !/^[\u0021-\u007E]+$/u.test(reference)
  ) {
    return undefined;
  }
  const matched = /^https:\/\/(?<authority>[^/\\?#@]+)(?<path>[^#]*)/iu.exec(
    reference,
  );
  if (matched === null) {
    return undefined;
  }
  // Positional captures survive the host's named-group transform on Hermes.
  const authority = (matched[1] ?? '')
    .toLowerCase()
    .replace(/^(?<host>[^:[\]]+|\[[0-9a-f:.]+\]):443$/u, '$1');
  // A bracket opens an IPv6 host that must close before an optional port.
  if (
    /[[\]]/u.test(authority) &&
    !/^\[[0-9a-f:.]+\](?::\d*)?$/u.test(authority)
  ) {
    return undefined;
  }
  const path = matched[2] ?? '';
  return `https://${authority}${path.startsWith('/') ? path : `/${path}`}`;
};

const isElement = (node: Node): node is Element => 'tagName' in node;

const visibilityIn = (style: FilteredStyle, parent: string) => {
  const value = style.retained.get('visibility')?.toLowerCase();
  if (
    value === undefined ||
    /^(?:inherit|unset|revert(?:-layer)?)$/u.test(value)
  ) {
    return parent;
  }
  return value === 'initial' ? 'visible' : value;
};

const directionIn = (element: Element, parent: string) => {
  const value = attributeOf(element, 'dir')?.trim().toLowerCase();
  return value !== undefined && /^(?:ltr|rtl)$/u.test(value) ? value : parent;
};

// Omit collapsed tracks and their contents, even if WebKit paints descendant overflow.
const tableTracks = new Set([
  'tr',
  'thead',
  'tbody',
  'tfoot',
  'col',
  'colgroup',
]);

// Elements that never reach the output: removed, foreign, or hidden from readers. Other
// hidden visibility is inherited state, which a descendant can make visible again.
// A reply's quoted history as common mail clients mark it: Gmail's quote container and Apple
// Mail's and Thunderbird's cited blockquote.
// shortcut: Outlook marks no quote container, so its quoted history stays shown; upgrade when a
// reader needs it collapsed.
const isQuotedHistory = (element: Element) =>
  (element.tagName === 'blockquote' &&
    attributeOf(element, 'type')?.trim().toLowerCase() === 'cite') ||
  (attributeOf(element, 'class') ?? '')
    .split(/\s+/u)
    .some((name) => name === 'gmail_quote' || name === 'gmail_quote_container');

const isDropped = (
  node: Element,
  style: FilteredStyle,
  visibility = 'visible',
) =>
  removed.has(node.tagName) ||
  node.namespaceURI !== htmlSpec.NS.HTML ||
  attributeOf(node, 'hidden') !== undefined ||
  style.hidden ||
  (tableTracks.has(node.tagName) &&
    visibilityIn(style, visibility) === 'collapse');

// Declared 1×1 or zero-sized images are tracking pixels, removed rather than shown as blocked.
const isTrackingPixel = (element: Element, style: FilteredStyle) => {
  const size = (name: 'width' | 'height') => {
    // A retained CSS dimension overrides the HTML attribute, even when it is not in pixels.
    const dimension = pixels(
      style.retained.get(name) ?? attributeOf(element, name),
    );
    const maximum = pixels(style.retained.get(`max-${name}`));
    const minimumValue = style.retained.get(`min-${name}`);
    const minimum = pixels(minimumValue);
    const bounded =
      maximum === undefined
        ? dimension
        : Math.min(dimension ?? maximum, maximum);
    // A minimum cannot establish an unknown size, and a relative minimum may beat any maximum.
    if (
      bounded === undefined ||
      (minimumValue !== undefined && minimum === undefined)
    ) {
      return undefined;
    }
    // CSS lets a retained pixel minimum win over both the size and the maximum.
    return minimum === undefined ? bounded : Math.max(bounded, minimum);
  };
  const width = size('width');
  const height = size('height');
  return (
    width === 0 ||
    height === 0 ||
    (width !== undefined && width <= 1 && height !== undefined && height <= 1)
  );
};

// Leading-digit integer attributes as HTML table layout reads them, within its limits.
const tableSpans = new Set(['span', 'colspan', 'rowspan']);
const span = (raw: string | undefined, name: string) => {
  const value = /^\s*\+?(?<digits>\d+)/u.exec(raw ?? '')?.[1];
  const parsed = value === undefined ? Number.NaN : Number(value);
  return Number.isNaN(parsed) || parsed < (name === 'rowspan' ? 0 : 1)
    ? 1
    : Math.min(parsed, name === 'rowspan' ? 65_534 : 1000);
};

// One admitted attribute with a valid value, or nothing.
const keptAttribute =
  (tag: string, allowed: ReadonlySet<string>) =>
  ({ name: raw, value }: Readonly<{ name: string; value: string }>) => {
    const attribute = raw.toLowerCase();
    const rule =
      attribute === 'type' ? listTypes[tag] : attributeRules[attribute];
    if (allowed.has(attribute) && tableSpans.has(attribute)) {
      return ` ${attribute}="${span(value, attribute)}"`;
    }
    // Removing a CSS height must not reactivate an oversized table-cell height hint.
    if (
      attribute === 'height' &&
      ['td', 'th'].includes(tag) &&
      farRight(value.trim().replace(/^\d+$/u, '$&px'), bodyFontPixels)
    ) {
      return '';
    }
    return allowed.has(attribute) && rule?.test(value.trim()) === true
      ? ` ${attribute}="${escapeAttribute(value.trim())}"`
      : '';
  };

// A quotation's source, kept only as an inert web address.
const citeAttribute = (element: Element) => {
  const cite = attributeOf(element, 'cite')?.trim() ?? '';
  return (element.tagName === 'blockquote' || element.tagName === 'q') &&
    /^https?:\/\/\S+$/iu.test(cite)
    ? ` cite="${escapeAttribute(cite)}"`
    : '';
};

const withProperties = (
  style: FilteredStyle,
  entries: ReadonlyArray<readonly [string, string]>,
): FilteredStyle => {
  const retained = new Map(style.retained);
  for (const [name, value] of entries) {
    // Overrides must follow shorthands even when the sender already supplied a longhand.
    retained.delete(name);
    retained.set(name, value);
  }
  return {
    ...style,
    retained,
    css: [...retained].map(([key, value]) => `${key}: ${value}`).join('; '),
  };
};

// The element's own lines become an underline; decorations its ancestors draw still reach an
// inline element.
const underlined = (style: FilteredStyle) =>
  withProperties(style, [['text-decoration-line', 'underline']]);

const zeroOffsets = ['margin', 'padding', 'border'].flatMap((box) =>
  ['left', 'right'].map(
    (side) =>
      [
        box === 'border' ? `border-${side}-width` : `${box}-${side}`,
        '0',
      ] as const,
  ),
);

// Inside a box of sender width, offsets that would leave less than one glyph of it are removed
// (#2209), and a table cell's against its column's share (#2213). Percentages resolve against the
// containing block. Images keep theirs.
const fittedOffsets = (
  style: FilteredStyle,
  {
    tag,
    display,
    room,
    block,
    font,
    defaults,
  }: Readonly<{
    tag: string;
    display: string;
    room: number | undefined;
    block: number | undefined;
    font: number;
    defaults: ReadonlyArray<readonly [string, string]>;
  }>,
) => {
  if (
    room === undefined ||
    tag === 'img' ||
    (display.startsWith('table-') && display !== 'table-cell')
  ) {
    return { style, offsets: undefined, used: 0 };
  }
  const offsets = horizontalOffsets(style.retained, defaults);
  const used = offsets.reduce(
    (total, value) => total + offsetPixels(value, font, block ?? room),
    0,
  );
  return used + font <= room
    ? { style, offsets, used }
    : { style: withProperties(style, zeroOffsets), offsets: [], used: 0 };
};

// A table attribute's length in pixels, such as cellpadding="8".
const attributePixels = (element: Element, name: string) => {
  const value = attributeOf(element, name)?.trim() ?? '';
  return /^\d+$/u.test(value) ? `${value}px` : undefined;
};

// The side borders a table's border attribute draws.
const attributeBorders = (width: string | undefined) =>
  width === undefined || width === '0px'
    ? []
    : ['left', 'right'].flatMap((side) => [
        [`border-${side}-style`, 'solid'] as const,
        [`border-${side}-width`, width] as const,
      ]);

// What a table inside a sender box gives each column: an equal share of its room after the
// spacing around the columns, without the spacing where it would leave less than one glyph.
interface Columns {
  readonly share: number;
  readonly spacing: number;
  // The padding and borders the table's attributes give its cells.
  readonly cells: ReadonlyArray<readonly [string, string]>;
}

const tableColumns = (
  table: Element,
  style: FilteredStyle,
  {
    room,
    font,
    count,
  }: Readonly<{ room: number; font: number; count: number }>,
) => {
  const declared = /^collapse$/iu.test(
    style.retained.get('border-collapse') ?? '',
  )
    ? '0'
    : (style.retained.get('border-spacing')?.trim().split(/\s+/u)[0] ??
      attributePixels(table, 'cellspacing') ??
      '2px');
  const padding = attributePixels(table, 'cellpadding') ?? '1px';
  const cells = [
    ['padding-left', padding] as const,
    ['padding-right', padding] as const,
    ...attributeBorders(
      attributeBorders(attributePixels(table, 'border')).length === 0
        ? undefined
        : '1px',
    ),
  ];
  const spacing = offsetPixels(declared, font, font);
  const spaced = (room - spacing * (count + 1)) / count;
  return spaced >= font || spacing === 0
    ? { style, columns: { share: spaced, spacing, cells } }
    : {
        style: withProperties(style, [['border-spacing', '0']]),
        columns: { share: room / count, spacing: 0, cells },
      };
};

const cellTags = /^(?:td|th)$/u;

// The room a table cell gets: its share of the table's columns.
const shareOf = (
  element: Element,
  {
    room,
    columns,
  }: Readonly<{ room: number | undefined; columns: Columns | undefined }>,
) => {
  if (columns === undefined || !cellTags.test(element.tagName)) {
    return room;
  }
  const count = span(attributeOf(element, 'colspan'), 'colspan');
  return columns.share * count + columns.spacing * (count - 1);
};

// The offsets an element has before its own style: the browser's, a table's border attribute,
// or the padding and borders a table gives its cells.
const offsetDefaults = (element: Element, columns: Columns | undefined) => {
  if (element.tagName === 'table') {
    return attributeBorders(attributePixels(element, 'border'));
  }
  return cellTags.test(element.tagName)
    ? (columns?.cells ?? [])
    : (defaultOffsets.get(element.tagName) ?? []);
};

// A table is at least as wide as its width, so inside a sender box that width is bounded by
// what the table's margins leave of the box; its borders and padding lie within it (#2213).
const boxedTableWidth = (style: FilteredStyle, table: Element) => {
  const width = senderWidth(
    style.retained.get('width') ??
      attributeOf(table, 'width')?.trim().replace(/^\d+$/u, '$&px') ??
      '',
  );
  if (!definite(width)) {
    return style;
  }
  const margins = horizontalOffsets(
    new Map([...style.retained].filter(([name]) => name.startsWith('margin'))),
    [],
  );
  return withProperties(style, [
    ['width', `min(${widthLeft(margins)}, ${width})`],
  ]);
};

// Inside a sender box only a native table keeps table layout, so its cells' shares are known.
const boxedDisplay = (
  tag: string,
  style: FilteredStyle,
  {
    display,
    room,
    columns,
  }: Readonly<{
    display: string;
    room: number | undefined;
    columns: Columns | undefined;
  }>,
) =>
  room === undefined ||
  !tableBox.test(display) ||
  (tableDisplays.get(tag) === display &&
    (tag === 'table' || columns !== undefined))
    ? { display, style }
    : {
        display: 'block',
        style: withProperties(style, [['display', 'block']]),
      };

// The room a box leaves its text, after a table inside a sender box is bounded by it.
const boxedRoom = (
  element: Element,
  style: FilteredStyle,
  {
    display,
    outer,
    used,
    font,
  }: Readonly<{
    display: string;
    outer: number | undefined;
    used: number;
    font: number;
  }>,
) => {
  const bounded =
    element.tagName === 'table' && outer !== undefined
      ? boxedTableWidth(style, element)
      : style;
  return {
    style: bounded,
    room: roomIn(display, bounded, { parent: outer, used, font }),
  };
};

// A text indent or letter spacing in pixels: its own, resolved where it is declared, or the
// inherited one.
const textOffset = (
  value: string | undefined,
  parent: number,
  { font, percent }: Readonly<{ font: number; percent: number }>,
) => {
  if (value === undefined || /^inherit$/iu.test(value)) {
    return parent;
  }
  return /^normal$/iu.test(value) ? 0 : offsetPixels(value, font, percent);
};

// A text indent or letter spacing, own or inherited, that would leave less than one glyph of
// a sender box is removed (#2209).
const fittedText = (
  style: FilteredStyle,
  {
    room,
    font,
    indent,
    spacing,
  }: Readonly<{
    room: number | undefined;
    font: number;
    indent: number;
    spacing: number;
  }>,
) => {
  const own = {
    indent: textOffset(style.retained.get('text-indent'), indent, {
      font,
      percent: room ?? narrowestReaderPixels,
    }),
    spacing: textOffset(style.retained.get('letter-spacing'), spacing, {
      font,
      percent: font,
    }),
  };
  const fits = (offset: number) =>
    room === undefined || offset <= 0 || offset + font <= room;
  const zeroed = [
    ...(fits(own.indent) ? [] : [['text-indent', '0'] as const]),
    ...(fits(own.spacing) ? [] : [['letter-spacing', '0'] as const]),
  ];
  return {
    style: zeroed.length === 0 ? style : withProperties(style, zeroed),
    indent: fits(own.indent) ? own.indent : 0,
    spacing: fits(own.spacing) ? own.spacing : 0,
  };
};

// The element's filtered style as emitted. WebKit ignores max-width on tables, so a desktop
// width attribute narrows like a CSS width.
const emittedStyle = (element: Element, filtered: FilteredStyle) => {
  const width = attributeOf(element, 'width')?.trim().replace(/^\d+$/u, '$&px');
  return element.tagName === 'table' &&
    !filtered.retained.has('width') &&
    /^\d{1,5}px$/iu.test(width ?? '') &&
    farRight(width, bodyFontPixels)
    ? withProperties(filtered, [['width', `min(100%, ${width})`]])
    : filtered;
};

// The element's admitted attributes, each value validated, app classes and its emitted style.
const attributes = (
  element: Element,
  style: FilteredStyle,
  classes: string,
) => {
  const allowed = new Set([
    'dir',
    'lang',
    'title',
    ...(elementAttributes[element.tagName] ?? []),
  ]);
  return (
    element.attrs.map(keptAttribute(element.tagName, allowed)).join('') +
    citeAttribute(element) +
    (classes === '' ? '' : ` class="${classes}"`) +
    (style.css === '' ? '' : ` style="${escapeAttribute(style.css)}"`)
  );
};

const hexColor = /^#(?:[\da-f]{3}){1,2}$/iu;

const imageHolders = new WeakMap<Element, boolean>();
const containsImage = (node: Element): boolean => {
  let holds = imageHolders.get(node);
  if (holds === undefined) {
    holds = node.childNodes.some(
      (child) =>
        isElement(child) && (child.tagName === 'img' || containsImage(child)),
    );
    imageHolders.set(node, holds);
  }
  return holds;
};

// A table cell whose only content is one link without images: a button.
const linkOnly = (cell: Element) => {
  const content = cell.childNodes.filter(
    (node) =>
      node.nodeName !== '#comment' &&
      !('value' in node && /^[\t\n\f\r ]*$/u.test(node.value)),
  );
  const [link] = content;
  return (
    ['td', 'th'].includes(cell.tagName) &&
    content.length === 1 &&
    link !== undefined &&
    isElement(link) &&
    link.tagName === 'a' &&
    !containsImage(link)
  );
};

// The cell's last background declaration, else its `bgcolor`, as `#rrggbb` when it is opaque hex.
const fillOf = (cell: Element, style: FilteredStyle) => {
  const fill = Arr.reverse(style.declared).find(
    ([name]) => name === 'background' || name === 'background-color',
  )?.[1];
  const color = [fill, attributeOf(cell, 'bgcolor')]
    .map((value) => value?.trim() ?? '')
    .find((value) => hexColor.test(value));
  return color?.length === 4
    ? `#${color.slice(1).replaceAll(/[\da-f]/giu, '$&$&')}`
    : color;
};

// Black or white, whichever contrasts more with the fill: at least 4.5:1 on any opaque color.
const inkOn = (fill: string) => {
  const luminance = luminanceOf(channelsOf(fill));
  return 1.05 / (luminance + 0.05) >= (luminance + 0.05) / 0.05
    ? '#FFFFFF'
    : '#000000';
};

// A visible link-only table cell keeps the sender's opaque background color (ADR 0077 decision 11)
// and the app paints its label in contrasting ink, which a hidden cell's unpainted fill could not
// back; `buttonStyle` keeps the label inside the cell. Gradients, images and every other sender
// background stay removed.
const buttonCell = (cell: Element, style: FilteredStyle, visible: boolean) => {
  const fill = visible && linkOnly(cell) ? fillOf(cell, style) : undefined;
  return fill === undefined
    ? style
    : withProperties(style, [
        ['background-color', fill],
        ['color', inkOn(fill)],
      ]);
};

// Follows the restated media rules so no sender style, inherited or narrow, moves a button's label
// out of its cell, where its ink might not contrast. A table cell grows to hold what remains.
const buttonStyle =
  '.link-cell{text-indent:0!important;letter-spacing:normal!important;line-height:normal!important;' +
  'max-width:none!important;max-height:none!important}' +
  '.link-cell *{margin:0!important;text-indent:0!important;vertical-align:baseline!important;' +
  'letter-spacing:normal!important;line-height:normal!important;width:auto!important;' +
  'height:auto!important;max-width:none!important;max-height:none!important}' +
  '.link-cell a{color:inherit}';

// ADR 0077 decision 11 admits the sender's responsive layout: `max-width` media rules with
// element or class selectors that change only geometry and type, with the values inline styles
// may keep. Never display, visibility, opacity, colors, backgrounds or position, nor decoration,
// whose colors and thickness the reader's stylesheet overrides.
const restated = (name: string) =>
  !['display', 'visibility', 'text-decoration'].includes(name);
const mediaQuery =
  /^(?:(?:only\s+)?(?:screen|all)\s+and\s+)?\(\s*max-width\s*:\s*(?<breakpoint>\d{1,4}(?:\.\d+)?)px\s*\)$/u;
// An element name, classes, or both: no combinators, IDs, attributes or pseudo-classes.
// Positional captures: Hermes leaves `groups` unset on some named-group results.
const compoundSelector =
  /^(?<tag>[a-z][\da-z]*)?(?<classes>(?:\.-?[_a-z][\w-]*)*)$/iu;
// Bounds the matching work and the extra sanitizer passes one message can cause.
const responsiveRuleLimit = 256;
const selectorLimit = 512;
const breakpointLimit = 3;

interface ResponsiveRule {
  // The widest reader, in CSS pixels, the rule applies to.
  readonly breakpoint: number;
  readonly selectors: ReadonlyArray<
    Readonly<{ tag: string | undefined; classes: readonly string[] }>
  >;
  readonly normal: ReadonlyMap<string, string>;
  readonly important: ReadonlyMap<string, string>;
}

// Each `{}` block with the component values before it; a `;` ends a statement without a block.
const blocksOf = (nodes: readonly ComponentValue[]) => {
  const blocks: Array<{ prelude: ComponentValue[]; block: ComponentValue[] }> =
    [];
  let prelude: ComponentValue[] = [];
  for (const node of nodes) {
    if (isSimpleBlockNode(node) && isTokenOpenCurly(node.startToken)) {
      blocks.push({ prelude: trimNodes(prelude), block: node.value });
      prelude = [];
    } else if (isTokenNode(node) && isTokenSemicolon(node.value)) {
      prelude = [];
    } else if (
      !isTokenNode(node) ||
      !(isTokenCDO(node.value) || isTokenCDC(node.value))
    ) {
      prelude.push(node);
    }
  }
  return blocks;
};

// The widest reader any supported query in the list admits, or 0.
const breakpointOf = (query: readonly ComponentValue[]) =>
  Math.max(
    0,
    ...sourceOf(query, ' ')
      .toLowerCase()
      .split(',')
      .map((part) => Number(mediaQuery.exec(part.trim())?.[1] ?? 0)),
  );

// A selector list's compound selectors, or none when any is unsupported.
const selectorsOf = (prelude: readonly ComponentValue[]) => {
  const parts = sourceOf(prelude, ' ')
    .split(',')
    .map((part) => compoundSelector.exec(part.trim()));
  return parts.every((part) => part !== null && part[0] !== '')
    ? parts.flatMap((part) =>
        part === null
          ? []
          : [
              {
                tag: part[1]?.toLowerCase(),
                classes: (part[2] ?? '').split('.').slice(1),
              },
            ],
      )
    : [];
};

const declarationsOf = (block: readonly ComponentValue[]) => {
  const { declared, unsafe, important } = parseDeclarations(
    sourceOf(block, ' '),
  );
  const kept = [...declared].filter(
    (declaration) =>
      properties.has(declaration[0]) &&
      restated(declaration[0]) &&
      !unsafe.has(declaration[0]) &&
      keptDeclaration(declaration),
  );
  return {
    normal: new Map(kept.filter(([name]) => !important.has(name))),
    important: new Map(kept.filter(([name]) => important.has(name))),
  };
};

// The text of the document's author style blocks that apply on screen, in source order.
const styleSheets = (parent: DefaultTreeAdapterTypes.ParentNode): string[] =>
  parent.childNodes.flatMap((node) => {
    if (!isElement(node)) {
      return [];
    }
    if (node.tagName !== 'style' || node.namespaceURI !== htmlSpec.NS.HTML) {
      return styleSheets(node);
    }
    return /^(?:|all|screen)$/iu.test(
      attributeOf(node, 'media')?.trim() ?? '',
    ) && /^(?:|text\/css)$/iu.test(attributeOf(node, 'type')?.trim() ?? '')
      ? [
          node.childNodes
            .map((child) => ('value' in child ? child.value : ''))
            .join(''),
        ]
      : [];
  });

// The admitted rules in a style sheet's `max-width` media blocks.
const sheetRules = (sheet: string) =>
  blocksOf(parseListOfComponentValues(tokenize({ css: sheet }))).flatMap(
    ({ prelude, block }) => {
      const [keyword, ...query] = prelude;
      const breakpoint =
        keyword !== undefined &&
        isTokenNode(keyword) &&
        isTokenAtKeyword(keyword.value) &&
        keyword.value[4].value.toLowerCase() === 'media'
          ? breakpointOf(query)
          : 0;
      return (breakpoint === 0 ? [] : blocksOf(block)).flatMap((rule) => {
        const selectors = selectorsOf(rule.prelude);
        return selectors.length === 0
          ? []
          : [{ breakpoint, selectors, ...declarationsOf(rule.block) }];
      });
    },
  );

// The admitted media rules of the document's author style blocks, in source order.
const responsiveRules = (
  document: DefaultTreeAdapterTypes.Document,
): readonly ResponsiveRule[] => {
  try {
    let selectors = 0;
    return styleSheets(document)
      .flatMap(sheetRules)
      .slice(0, responsiveRuleLimit)
      .filter((rule) => (selectors += rule.selectors.length) <= selectorLimit);
  } catch {
    // The component value parser throws past its nesting limit; the base layout remains.
    return [];
  }
};

// The rule's specificity for an element with these classes, or -1 when no selector matches it.
const specificity = (
  { selectors }: ResponsiveRule,
  element: Element,
  classes: ReadonlySet<string>,
) =>
  Math.max(
    -1,
    ...selectors
      .filter(
        ({ tag, classes: required }) =>
          (tag === undefined || tag === element.tagName) &&
          required.every((name) => classes.has(name)),
      )
      .map(
        ({ tag, classes: required }) =>
          required.length * 2 + (tag === undefined ? 0 : 1),
      ),
  );

const byRank = Order.combine(
  Order.mapInput(
    Order.Number,
    ({ rank }: { rank: number; order: number }) => rank,
  ),
  Order.mapInput(
    Order.Number,
    ({ order }: { rank: number; order: number }) => order,
  ),
);

// An element's style in readers at most `breakpoint` wide, as the cascade orders it: matching
// rules by specificity and source order, the inline style over their normal declarations, their
// important ones over both, and important inline declarations over everything.
const responsiveStyle =
  (rules: readonly ResponsiveRule[], breakpoint: number) =>
  (element: Element, tag: string) => {
    const inline = parseDeclarations(attributeOf(element, 'style') ?? '');
    const classes = new Set(
      (attributeOf(element, 'class') ?? '').split(/[\t\n\f\r ]+/u),
    );
    const matched = Arr.sort(
      rules.flatMap((rule, order) => {
        const rank =
          rule.breakpoint < breakpoint
            ? -1
            : specificity(rule, element, classes);
        return rank < 0 ? [] : [{ rule, rank, order }];
      }),
      byRank,
    );
    const important = matched.flatMap(({ rule }) => [...rule.important]);
    const inlineOf = (priority: boolean) =>
      [...inline.declared].filter(
        ([name]) => inline.important.has(name) === priority,
      );
    const declared = new Map<string, string>();
    for (const [name, value] of [
      ...matched.flatMap(({ rule }) => [...rule.normal]),
      ...inlineOf(false),
      ...important,
      ...inlineOf(true),
    ]) {
      // The last declaration's position decides shorthand precedence.
      declared.delete(name);
      declared.set(name, value);
    }
    return filterDeclarations(
      {
        declared,
        unsafe: new Set(
          [...inline.unsafe].filter(
            (name) =>
              inline.important.has(name) ||
              !important.some(([other]) => other === name),
          ),
        ),
      },
      tag,
    );
  };

// Admitted elements keep their name; other structural content becomes a block or inline span.
// Elements WebKit lays out inline, whose vertical margins move nothing.
const inlineTags = new Set([
  'a',
  'b',
  'cite',
  'code',
  'em',
  'i',
  'q',
  's',
  'small',
  'span',
  'strike',
  'strong',
  'sub',
  'sup',
  'u',
]);

const outputTag = (name: string) => {
  if (admitted.has(name)) {
    return name;
  }
  return asBlock.has(name) ? 'div' : 'span';
};

const displayOf = (name: string, style: FilteredStyle) =>
  style.retained.get('display')?.toLowerCase() ??
  tableDisplays.get(name) ??
  (inlineTags.has(outputTag(name)) || name === 'br' || name === 'img'
    ? 'inline'
    : 'block');

const childElements = (parent: Element, names: readonly string[]) =>
  parent.childNodes.filter(
    (node): node is Element => isElement(node) && names.includes(node.tagName),
  );

const visibilityOf = (element: Element, parent: string) =>
  visibilityIn(
    filterStyle(attributeOf(element, 'style') ?? '', element.tagName),
    parent,
  );

// Elements the walker removes cannot contribute slots to the emitted table's layout. Collapse
// columns still contribute slots until their hidden cells have been identified.
const tableElements = (
  parent: Element,
  names: readonly string[],
  visibility = 'visible',
) =>
  childElements(parent, names).filter((node) => {
    const style = filterStyle(attributeOf(node, 'style') ?? '', node.tagName);
    return /^(?:col|colgroup)$/u.test(node.tagName)
      ? attributeOf(node, 'hidden') === undefined &&
          !/^none$/iu.test(style.declared.get('display') ?? '')
      : !isDropped(node, style, visibility);
  });

const emptyColumnGroup = (node: Element) =>
  node.tagName === 'colgroup' &&
  childElements(node, ['col']).length > 0 &&
  tableElements(node, ['col']).length === 0;

const droppedColumnGroup = (node: Element) =>
  node.tagName === 'colgroup' &&
  childElements(node, ['col']).length > 0 &&
  childElements(node, ['col']).every((col) =>
    isDropped(col, filterStyle(attributeOf(col, 'style') ?? '', 'col')),
  );

// The columns a table's colgroup and col elements lay out, and the indices they collapse. A col
// inherits its group's visibility; hidden columns do not hide their cells.
const columnTracks = (
  table: Element,
  spend: (slots: number) => void,
  tableVisibility: string,
) => {
  const collapsed = new Set<number>();
  let column = 0;
  for (const group of tableElements(table, ['colgroup']).filter(
    (candidate) => !emptyColumnGroup(candidate),
  )) {
    const groupVisibility = visibilityOf(group, tableVisibility);
    const cols = tableElements(group, ['col']);
    const tracks =
      cols.length === 0
        ? [
            {
              count: span(attributeOf(group, 'span'), 'span'),
              visibility: groupVisibility,
            },
          ]
        : cols.map((col) => ({
            count: span(attributeOf(col, 'span'), 'span'),
            visibility: visibilityOf(col, groupVisibility),
          }));
    for (const { count, visibility } of tracks) {
      spend(count);
      for (let index = 0; index < count; index += 1) {
        if (visibility === 'collapse') {
          collapsed.add(column);
        }
        column += 1;
      }
    }
  }
  return { collapsed, count: column };
};

const firstFree = (occupied: readonly number[], from: number) => {
  let column = from;
  while ((occupied[column] ?? 0) > 0) {
    column += 1;
  }
  return column;
};

// Places one row's cells after the slots earlier rows still span, recording collapsed ones.
const placeRow = (
  row: Element,
  {
    occupied,
    collapsed,
    cells,
    spend,
  }: Readonly<{
    occupied: number[];
    collapsed: ReadonlySet<number>;
    cells: Set<Element>;
    spend: (slots: number) => void;
  }>,
) => {
  let column = 0;
  for (const cell of tableElements(row, ['td', 'th'])) {
    const width = span(attributeOf(cell, 'colspan'), 'colspan');
    // Account for both free-slot search and the final occupancy sweep before doing either.
    spend((occupied.length + width) * 2);
    const start = firstFree(occupied, column);
    const rows = span(attributeOf(cell, 'rowspan'), 'rowspan');
    const columns = Array.from({ length: width }, (_, index) => start + index);
    if (columns.every((index) => collapsed.has(index))) {
      cells.add(cell);
    }
    for (const index of columns) {
      occupied[index] = Math.max(
        occupied[index] ?? 0,
        rows === 0 ? Number.POSITIVE_INFINITY : rows,
      );
    }
    column = start + width;
  }
  occupied.forEach((rows, index) => {
    occupied[index] = Math.max(0, rows - 1);
  });
};

// Places a table's rows as table layout places them: each row group separately, skipping slots
// that cells from earlier rows still span. Returns the most slots a row group fills.
const placeRows = (
  table: Element,
  visibility: string,
  place: Readonly<{
    collapsed: ReadonlySet<number>;
    cells: Set<Element>;
    spend: (slots: number) => void;
  }>,
) => {
  let slots = 0;
  for (const group of tableElements(
    table,
    ['thead', 'tbody', 'tfoot'],
    visibility,
  )) {
    const occupied: number[] = [];
    for (const row of tableElements(
      group,
      ['tr'],
      visibilityOf(group, visibility),
    )) {
      place.spend(occupied.length);
      placeRow(row, { ...place, occupied });
    }
    slots = Math.max(slots, occupied.length);
  }
  return slots;
};

// Cells lying entirely in collapsed columns.
const collapsedCells = (
  table: Element,
  spend: (slots: number) => void,
  visibility: string,
) => {
  const { collapsed } = columnTracks(table, spend, visibility);
  const cells = new Set<Element>();
  if (collapsed.size > 0) {
    placeRows(table, visibility, { collapsed, cells, spend });
  }
  return cells;
};

// How many columns a table lays out.
const columnCount = (
  table: Element,
  spend: (slots: number) => void,
  visibility: string,
) =>
  Math.max(
    1,
    columnTracks(table, spend, visibility).count,
    placeRows(table, visibility, {
      collapsed: new Set(),
      cells: new Set(),
      spend,
    }),
  );

// The most consecutive line breaks kept between visible content, and the most height they may
// add: half the narrowest reader, so tall lines cannot move the text after them out of view.
const maximumBreaks = 4;
const maximumBreakPixels = narrowestReaderPixels / 2;

// An inherited line height: a factor, a computed length, or font-dependent normal metrics.
type LineHeight = Readonly<
  { factor: number } | { pixels: number } | { normal: true }
>;
const normalLineHeight: LineHeight = { normal: true };

const systemFontIn = (value: string | undefined, parent: boolean) => {
  const family = value?.trim().toLowerCase();
  return family === undefined || /^(?:inherit|unset)$/u.test(family)
    ? parent
    : /^(?:-apple-system|system-ui)$/u.test(family);
};

const lineHeightIn = (
  value: string | undefined,
  parent: LineHeight,
  font: number,
): LineHeight => {
  const declared = value?.trim().toLowerCase();
  if (declared === undefined || /^(?:inherit|unset)$/u.test(declared)) {
    return parent;
  }
  if (/^(?:normal|initial|revert(?:-layer)?)$/u.test(declared)) {
    return normalLineHeight;
  }
  const factor = Number(declared);
  if (declared !== '' && Number.isFinite(factor) && factor >= 0) {
    return { factor };
  }
  const resolved = lengthPixels(declared, { font, percent: font });
  return resolved === undefined || resolved < 0 ? parent : { pixels: resolved };
};

// A line height in pixels; normal is never shorter than its font.
const lineHeightPixels = (height: LineHeight, font: number) => {
  if ('pixels' in height) {
    return height.pixels;
  }
  return 'factor' in height ? height.factor * font : Infinity;
};

// Whether the element itself holds visible text, rather than only descendants.
const ownText = (element: Element) =>
  element.childNodes.some(
    (node) =>
      node.nodeName === '#text' &&
      'value' in node &&
      hasVisibleText(node.value),
  );

// Whether the element or a descendant holds visible text. Remembered, so nested narrow boxes do
// not each walk their whole subtree again (#3329).
const textHolders = new WeakMap<Element, boolean>();
const heldText = (element: Element): boolean => {
  let holds = textHolders.get(element);
  if (holds === undefined) {
    holds =
      ownText(element) ||
      element.childNodes.some((node) => isElement(node) && heldText(node));
    textHolders.set(element, holds);
  }
  return holds;
};

// A box too narrow for readable text widens to hold it (#2213).
const widenedBox = (
  element: Element,
  style: FilteredStyle,
  { display, room }: Readonly<{ display: string; room: number | undefined }>,
) =>
  room !== undefined &&
  room < minimumTextPixels &&
  display !== 'inline' &&
  !tableBox.test(display) &&
  heldText(element)
    ? {
        style: withProperties(style, [
          ['box-sizing', 'content-box'],
          ['min-width', `${minimumTextPixels}px`],
        ]),
        room: minimumTextPixels,
      }
    : { style, room };

// Text with glyphs wider than its box shrinks to the box, but stays readable (#2213).
const fittedFont = (
  element: Element,
  style: FilteredStyle,
  { room, font }: Readonly<{ room: number | undefined; font: number }>,
) => {
  const fitted = Math.max(room ?? Infinity, minimumTextPixels);
  return font > fitted && ownText(element)
    ? {
        style: withProperties(style, [['font-size', `${fitted}px`]]),
        font: fitted,
      }
    : { style, font };
};

// Glyphs overflow a line shorter than their font onto the next box; image-only cells keep
// their zero line height (#2204). The system font's normal spacing keeps the break allowance
// finite for sender fonts, whose normal metrics are unknown.
const fittedLines = (
  style: FilteredStyle,
  element: Element,
  { parent, font }: Readonly<{ parent: LineHeight; font: number }>,
) =>
  font >= minimumTextPixels &&
  ownText(element) &&
  lineHeightPixels(
    lineHeightIn(style.retained.get('line-height'), parent, font),
    font,
  ) < font
    ? withProperties(style, [['line-height', '1.2']])
    : style;

const contentSecurityPolicy =
  "default-src 'none'; img-src data:; media-src 'none'; style-src 'unsafe-inline'; font-src 'none'; connect-src 'none'; frame-src 'none'; object-src 'none'; base-uri 'none'; form-action 'none'";

// Sender colors are removed, so the app sets text, background and link colors together.
const readerColors = (colors: (typeof palette)['light']) =>
  `html,body{background:${colors.surfaceContent};color:${colors.textPrimary}}` +
  `a{color:${colors.accentInk}}.blocked-image{color:${colors.textSecondary}}`;

// The app's content canvas, following the system appearance like the app around it.
const readerStyle =
  `:root{color-scheme:light dark;font-size:16px}html,body{margin:0;padding:0}${readerColors(palette.light)}` +
  `@media (prefers-color-scheme:dark){${readerColors(palette.dark)}}` +
  'body{font:-apple-system-body;font-family:-apple-system,system-ui,sans-serif;line-height:1.5;' +
  'overflow-wrap:break-word;-webkit-text-size-adjust:100%}' +
  // Sender decoration takes the app's text color at a bounded thickness, so it cannot mask text.
  '*{text-decoration-color:currentColor!important;text-decoration-thickness:auto!important}' +
  // Link colors sit close to the text's, so an underline marks links even where senders remove it.
  'a{text-decoration-line:underline}' +
  '.link-underline{text-decoration:underline}' +
  'a .blocked-image{text-decoration:underline}' +
  'img{max-width:100%;height:auto}table{max-width:100%}pre{white-space:pre-wrap}' +
  '.blocked-image{display:inline-block;box-sizing:border-box;border:1px dashed;border-radius:4px;' +
  'padding:2px 6px;font-size:max(4px,.85em)}' +
  // The app's label stays on one line inside a sender-sized placeholder, such as a social icon.
  '.blocked-image:empty::before{display:inline-block;max-width:100%;max-height:100%;overflow:hidden;' +
  'text-overflow:ellipsis;white-space:nowrap;vertical-align:top;text-decoration:inherit}';

// Fills empty blocked-image placeholders with the app's localized text, so what VoiceOver reads
// matches what is shown. Remote updates reuse empty placeholders, so this one rule covers them.
export const labelImagePlaceholders = (document: string, label: string) =>
  document.replace(
    '</head>',
    () =>
      `<style>.blocked-image:empty::before{content:"${label.replaceAll(
        /[^\p{L}\p{N} ]/gu,
        (character) => `\\${character.codePointAt(0)?.toString(16)} `,
      )}"}</style></head>`,
  );

// An image description as readable text, spaced from its neighbours.
const altText = (alt: string) => (alt === '' ? '' : ` ${alt} `);

const whiteSpaceIn = (
  value: string | undefined,
  tag: string,
  parent: string,
) => {
  const declared = value?.toLowerCase() ?? '';
  if (
    /^(?:normal|nowrap|pre|pre-wrap|pre-line|break-spaces)$/u.test(declared)
  ) {
    return declared;
  }
  if (declared === 'initial') {
    return 'normal';
  }
  if (/^(?:inherit|unset)$/u.test(declared)) {
    return parent;
  }
  return tag === 'pre' ? 'pre-wrap' : parent;
};

interface SanitizeOptions {
  readonly images: ReadonlyMap<string, InlineImage>;
  readonly preserveImages: boolean;
  // Admitted Remote Message Content by exact source; other HTTPS images stay placeholders.
  readonly remote: ReadonlyMap<string, RemoteImage>;
  // Leaves quoted history out of the document and its readable text.
  readonly omitQuoted: boolean;
}

// How one sanitizer pass reads styles, and the app classes it emits.
interface Pass {
  readonly styleOf: (element: Element, tag: string) => FilteredStyle;
  readonly classes: ReadonlyMap<Element, string>;
  // The fewest glyphs per line any pass gave each text node, so the emitted document breaks
  // words for every responsive width.
  readonly glyphs: Map<DefaultTreeAdapterTypes.TextNode, number>;
}

const workLimit = () => {
  let work = 1_000_000;
  return (slots: number) => {
    work -= slots;
    if (work < 0) {
      throw new RangeError('Message table layout exceeds its work limit');
    }
  };
};

interface Walked extends Omit<SanitizedHtml, 'document'> {
  readonly output: string;
  // Each element's emitted style declarations.
  readonly emitted: ReadonlyMap<Element, ReadonlyMap<string, string>>;
}

// WebKit's HTML parser nests at most this many elements (its `maximumHTMLParserDOMTreeDepth`) and
// attaches deeper ones elsewhere, which could move kept text out of a hidden or quoted box (#3329).
const webKitDepth = 512;
// An element nested past WebKit's parser depth, with html at 1, becomes a space before the
// recursive passes below, so they stay within the call stack and the words around it stay apart;
// every kept node keeps its ancestors and order.
const pruneDepth = (root: Element) => {
  const pending: Array<readonly [Element, number]> = [[root, 1]];
  for (let next = pending.pop(); next !== undefined; next = pending.pop()) {
    const [element, depth] = next;
    if (depth === webKitDepth) {
      element.childNodes = element.childNodes.map((node) =>
        isElement(node)
          ? { ...defaultTreeAdapter.createTextNode(' '), parentNode: element }
          : node,
      );
    } else {
      for (const child of element.childNodes) {
        if (isElement(child)) {
          pending.push([child, depth + 1]);
        }
      }
    }
  }
};

// The levels of elements below `element`, so an optional wrapper takes a level only when its
// content still fits below WebKit's parser depth.
const heights = new WeakMap<Element, number>();
const heightOf = (element: Element): number => {
  let height = heights.get(element);
  if (height === undefined) {
    height = element.childNodes.reduce(
      (most, node) =>
        isElement(node) ? Math.max(most, heightOf(node) + 1) : most,
      0,
    );
    heights.set(element, height);
  }
  return height;
};

function walk(
  body: Element | undefined,
  { images, preserveImages, remote, omitQuoted }: SanitizeOptions,
  pass: Pass,
): Walked {
  const builder = paragraphBuilder();
  let quoted = false;
  let quoteDepth = 0;
  let inlineReply = false;
  const contentIds: string[] = [];
  const remoteImages: string[] = [];
  const remoteNodes: string[] = [];
  const discovered = new Set<string>();
  const contentIdOccurrences: string[] = [];
  const links: BodyLink[] = [];
  let hidesImages = false;
  let output = '';
  // Elements open in the output, with html and body. WebKit attaches one past `webKitDepth`
  // elsewhere, out of its hidden or quoted ancestors (#3329).
  let depth = 2;
  const fits = (levels: number) => depth + levels <= webKitDepth;
  const nestedChildren = (levels: number, parent: Element) => {
    depth += levels;
    children(parent);
    depth -= levels;
  };
  const emitted = new Map<Element, ReadonlyMap<string, string>>();
  const attributesOf = (node: Element, style: FilteredStyle) => {
    const shown = emittedStyle(node, style);
    emitted.set(node, shown.retained);
    const classes = [
      // Sender backgrounds are never retained, so this is a button cell's.
      shown.retained.has('background-color') ? 'link-cell' : '',
      pass.classes.get(node) ?? '',
    ];
    return attributes(
      node,
      shown,
      classes.filter((name) => name !== '').join(' '),
    );
  };
  // The link currently open in the readable fallback, and its collected visible text.
  let link:
    | { href: string; text: string; description: string; visible: boolean }
    | undefined = undefined;
  let whiteSpace = 'normal';
  let visibleContent = 0;
  // Off-canvas text boxes, and inherited font size and indent states.
  let direction = 'ltr';
  let margins: ReadonlyMap<string, string> = new Map();
  // The width a sender box leaves its text, outside any table, and the inherited text indent
  // and letter spacing that use it up. Inline boxes keep their containing block's width.
  let room: number | undefined = undefined;
  let containingBlock: number | undefined = undefined;
  let indent = 0;
  let spacing = 0;
  // The column shares of a table inside a sender box, for its rows and cells.
  let columns: Columns | undefined = undefined;
  let fontPixels = bodyFontPixels;
  // The font size without the fitting of sender boxes.
  let naturalFont = bodyFontPixels;
  let visibility = 'visible';
  const visibleNow = () => visibility === 'visible';
  // Consecutive line breaks since the last visible text or image, and the height they add.
  let breakRun = 0;
  let breakPixels = 0;
  // The reader's body text uses a line height of 1.5.
  let lineHeight: LineHeight = { factor: 1.5 };
  let systemFont = true;
  // A smaller inline child cannot shrink its ancestor's line-box strut. Conservatively
  // keep the largest active ancestor line until traversal leaves that ancestor.
  let ancestorLinePixels = bodyFontPixels * 1.5;
  const linePixels = () => {
    // Normal depends on the chosen font's metrics. The system-font estimate must not
    // grant cheap breaks to arbitrary taller sender fonts; keep their text and font.
    if ('normal' in lineHeight && !systemFont) {
      return Infinity;
    }
    const height =
      'pixels' in lineHeight
        ? lineHeight.pixels
        : ('factor' in lineHeight ? lineHeight.factor : 1.2) * fontPixels;
    return Math.max(ancestorLinePixels, height);
  };
  // Whether one more break fits the run, counting it if so.
  const takeBreak = (height = linePixels()) => {
    if (
      breakRun >= maximumBreaks ||
      breakPixels + height > maximumBreakPixels
    ) {
      return false;
    }
    breakRun += 1;
    breakPixels += height;
    return true;
  };
  const resetBreaks = () => {
    breakRun = 0;
    breakPixels = 0;
  };
  const readableNow = () => fontPixels >= minimumTextPixels && visibleNow();
  // Cells of collapsed table columns, which WebKit would not show.
  const collapsed = new Set<Element>();
  // One bound across every table, including nested ones, before span expansion or slot scans.
  const spendTableWork = workLimit();
  // Counting columns for sender boxes has its own bound, so it leaves table layout's intact.
  const spendColumnWork = workLimit();

  // Text newlines and elements share the run across text nodes and containers.
  const textWithBreakLimit = (value: string) =>
    value.replaceAll(/\n|[^\n]+/gu, (part) => {
      if (part === '\n') {
        if (!takeBreak()) {
          return '';
        }
      } else if (readableNow() && hasVisibleText(part)) {
        resetBreaks();
      }
      return part;
    });

  const noteVisibleContent = () => {
    if (quoted && quoteDepth === 0) {
      inlineReply = true;
    }
    visibleContent += 1;
  };

  const addReadableText = (readable: string, preservesLines: boolean) => {
    if (!readableNow()) {
      return;
    }
    builder.add(readable, link?.href);
    if (hasVisibleText(readable)) {
      noteVisibleContent();
      if (!preservesLines) {
        resetBreaks();
      }
    }
    if (link !== undefined) {
      link.text += readable;
    }
  };

  // The fewest glyphs per line any pass gives a text node.
  const fewestGlyphs = (node: DefaultTreeAdapterTypes.TextNode) => {
    const glyphs = Math.min(
      lineGlyphs({ room, indent, spacing, font: fontPixels }),
      pass.glyphs.get(node) ?? Infinity,
    );
    pass.glyphs.set(node, glyphs);
    return glyphs;
  };

  const addText = (node: DefaultTreeAdapterTypes.TextNode) => {
    const { value } = node;
    // Hidden text has layout width even though it supplies no inspected label. Within a
    // link, omit it without dropping descendants that restore visibility.
    if (link !== undefined && !readableNow()) {
      return;
    }
    const preservesLines = /^(?:pre|pre-wrap|pre-line|break-spaces)$/u.test(
      whiteSpace,
    );
    const normalized = preservesLines ? textWithBreakLimit(value) : value;
    let readable = normalized;
    if (!preservesLines) {
      readable = normalized.replaceAll(/[\t\n\f\r ]+/gu, ' ');
    } else if (whiteSpace === 'pre-line') {
      readable = normalized.replaceAll(/[\t\f\r ]+/gu, ' ');
    }
    addReadableText(readable, preservesLines);
    if (link !== undefined && visibleNow() && hasVisibleText(normalized)) {
      link.visible = true;
    }
    // A long word's wrapping span and the break hints inside it each take a level; at the limit
    // the text stays without them.
    output += breakableText(
      normalized,
      fewestGlyphs(node),
      [1, 2].filter((levels) => fits(levels)).length,
    );
  };

  // Descriptions stay in the readable fallback. Only placeholder descriptions are painted;
  // admitted image alt text supplies a rich link label when there is no painted text.
  const describeImage = (alt: string, painted = true, contentId?: string) => {
    if (readableNow() || (preserveImages && contentId !== undefined)) {
      builder.add(
        altText(alt),
        link?.href,
        preserveImages ? contentId : undefined,
      );
      if (link !== undefined) {
        if (painted) {
          link.text += altText(alt);
        } else {
          link.description += altText(alt);
        }
      }
    }
  };

  const placeholderGeometry = (element: Element, style: FilteredStyle) =>
    ['width', 'height'].flatMap((name) => {
      const retained = style.retained.get(name);
      const declared = attributeOf(element, name) ?? '';
      let value = retained;
      if (value === undefined && length.test(declared)) {
        value = /^\d+$/u.test(declared) ? `${declared}px` : declared;
      }
      if (value === undefined) {
        return [];
      }
      // Unlike max-width, a bounded width lets a table cell's placeholder narrow with its column.
      if (name === 'width') {
        return [`width: min(100%, ${value})`];
      }
      return farRight(value, fontPixels) ? [] : [`height: ${value}`];
    });

  const placeholder = (
    element: Element,
    style: FilteredStyle,
    // The remote occurrence it stands for, which the reader may load.
    remoteIndex: number | undefined,
  ) => {
    const alt = (attributeOf(element, 'alt') ?? '').trim();
    hidesImages = true;
    describeImage(alt);
    const geometry =
      remoteIndex === undefined ? [] : placeholderGeometry(element, style);
    const values = [
      ...(geometry.length === 0 ? [] : ['display: inline-block', ...geometry]),
      ...(fontPixels < minimumTextPixels ? [`font-size: ${fontPixels}px`] : []),
      ...(style.retained.has('visibility') ? ['visibility: visible'] : []),
    ];
    const override =
      values.length === 0
        ? ''
        : ` style="${escapeAttribute(values.join('; '))}"`;
    const marker =
      remoteIndex === undefined ? '' : ` data-remote="${remoteIndex}"`;
    // Without a description it stays empty for the app's localized text (labelImagePlaceholders),
    // which names it on screen and to VoiceOver alike.
    const role =
      alt === '' ? '' : ` role="img" aria-label="${escapeAttribute(alt)}"`;
    output += `<span class="blocked-image"${marker}${override}${role}>${escapeText(alt)}</span>`;
  };

  // Records a visible Content-ID reference for MIME resolution. Resolution attempts only the
  // first unique references, so later ones are never collected and render as placeholders.
  const reference = (element: Element) => {
    const contentId = contentIdReference(attributeOf(element, 'src') ?? '');
    if (contentId !== undefined) {
      contentIdOccurrences.push(contentId);
    }
    if (contentId !== undefined && !discovered.has(contentId)) {
      discovered.add(contentId);
      if (contentIds.length < inlineImageLimits.attempts) {
        contentIds.push(contentId);
      }
    }
    return contentId === undefined ? undefined : images.get(contentId);
  };

  // A visible HTTPS image occurrence, recorded in document order with its admitted bytes, if any.
  const remoteOccurrence = (element: Element) => {
    const url = remoteReference(attributeOf(element, 'src') ?? '');
    return url === undefined
      ? undefined
      : { index: remoteImages.push(url) - 1, admitted: remote.get(url) };
  };

  // A visible image from admitted bytes, inline or remote, or a blocked-image placeholder.
  const shownImage = (element: Element, style: FilteredStyle) => {
    const alt = (attributeOf(element, 'alt') ?? '').trim();
    const inline = reference(element);
    const occurrence = remoteOccurrence(element);
    const admittedImage = inline ?? occurrence?.admitted;
    const start = output.length;
    if (admittedImage === undefined) {
      placeholder(element, style, occurrence?.index);
    } else {
      const marker =
        occurrence === undefined ? '' : ` data-remote="${occurrence.index}"`;
      output += `<img${marker}${attributesOf(element, style)} src="data:${admittedImage.mimeType};base64,${admittedImage.data}">`;
      describeImage(alt, false, inline?.contentId);
    }
    if (occurrence !== undefined) {
      remoteNodes.push(output.slice(start));
    }
  };

  const image = (element: Element, style: FilteredStyle) => {
    if (
      isTrackingPixel(element, style) ||
      // Dropped from the output too, so WebKit never draws what is not requested.
      /^contents$/iu.test(style.declared.get('display') ?? '')
    ) {
      return;
    }
    if (!visibleNow()) {
      // Hidden boxes can still displace a link's inspected suffix. Other hidden images
      // retain declared geometry, without a source, bytes or a readable placeholder.
      const hiddenStyle =
        link === undefined
          ? style
          : withProperties(style, [['display', 'none']]);
      output += `<img${attributesOf(element, hiddenStyle)}>`;
      return;
    }
    if (link !== undefined) {
      link.visible = true;
    }
    resetBreaks();
    noteVisibleContent();
    shownImage(element, style);
  };

  const anchor = (element: Element, style: FilteredStyle) => {
    const href = vettedHref(attributeOf(element, 'href') ?? '');
    if (
      href === undefined ||
      link !== undefined ||
      links.length >= messageLinkLimit
    ) {
      output += `<span${attributesOf(element, style)}>`;
      nestedChildren(1, element);
      output += '</span>';
      return;
    }
    const before = output;
    output = '';
    // A link is offered only when something visible is rendered inside it.
    link = { href, text: '', description: '', visible: false };
    const opened = link;
    // A separate underline preserves the anchor's sender decoration, including `inherit`; where
    // it does not fit, the anchor itself is underlined.
    const decorated = style.retained.has('text-decoration');
    const underline = decorated && fits(2 + heightOf(element));
    const linkStyle = decorated && !underline ? underlined(style) : style;
    nestedChildren(underline ? 2 : 1, element);
    link = undefined;
    if (!opened.visible) {
      output = `${before}<span${attributesOf(element, style)}>${output}</span>`;
      return;
    }
    const content = underline
      ? `<span class="link-underline">${output}</span>`
      : output;
    output = `${before}<a${attributesOf(element, linkStyle)} href="${messageLinkHref(links.length)}" rel="noreferrer noopener">${content}</a>`;
    const label = hasVisibleText(opened.text)
      ? opened.text
      : opened.description;
    links.push({ href, text: label.replaceAll(/\s+/gu, ' ').trim() });
  };

  // Readable markers a container adds before its content.
  const marker = (name: string) => {
    if (!readableNow()) {
      return;
    }
    if (name === 'li') {
      builder.add('• ', undefined);
    } else if (name === 'td' || name === 'th') {
      builder.add(' ', link?.href);
    }
  };

  const container = (node: Element, sender: FilteredStyle) => {
    const name = node.tagName;
    const tag = outputTag(name);
    const before = output.length;
    const content = visibleContent;
    // A link's underline does not reach into inline blocks, such as newsletter buttons; where a
    // separate underline does not fit, the inline block itself is underlined.
    const inlineBlock =
      link !== undefined &&
      sender.retained.get('display')?.toLowerCase() === 'inline-block';
    const underline = inlineBlock && fits(2 + heightOf(node));
    const style = inlineBlock && !underline ? underlined(sender) : sender;
    output += `<${tag}${attributesOf(node, style)}>`;
    const start = output.length;
    output += underline ? '<span class="link-underline">' : '';
    marker(name);
    nestedChildren(underline ? 2 : 1, node);
    output += underline ? '</span>' : '';
    if (link !== undefined && visibleContent === content) {
      // Empty boxes can accumulate thousands of pixels with individually ordinary sizes.
      // Keep descendants and inherited text styles, but give the empty wrapper no box.
      const normalized = withProperties(style, [['display', 'contents']]);
      output = `${output.slice(0, before)}<${tag}${attributesOf(node, normalized)}>${output.slice(start)}`;
    }
    output += `</${tag}>`;
  };

  // Elements with their own output; every other kept element is a container.
  const special = new Map<
    string,
    (node: Element, style: FilteredStyle) => void
  >([
    ['img', image],
    ['a', anchor],
    [
      'br',
      (node, style) => {
        // A long run of breaks would push the text after it out of view, away from the
        // label it extends, so only a few consecutive breaks are kept.
        if (!takeBreak()) {
          return;
        }
        if (readableNow()) {
          builder.add('\n', link?.href);
        }
        output += `<br${attributesOf(node, style)}>`;
      },
    ],
    [
      'hr',
      (node, style) => {
        // A rule ends the preceding line and adds its own box, including margins and
        // borders. Pin its vertical geometry to the ordinary rule rather than infer
        // sender-controlled sizing, padding, border shorthands or inherited margins.
        if (!takeBreak(linePixels() + fontPixels + 2)) {
          return;
        }
        if (link !== undefined && visibleNow()) {
          link.visible = true;
        }
        const normalized = withProperties(style, [
          ['display', 'block'],
          ['height', '0'],
          ['min-height', '0'],
          ['max-height', '0'],
          ['padding-top', '0'],
          ['padding-bottom', '0'],
          ['margin-top', '.5em'],
          ['margin-bottom', '.5em'],
          ['border-top-width', '1px'],
          ['border-bottom-width', '1px'],
        ]);
        output += `<hr${attributesOf(node, normalized)}>`;
      },
    ],
  ]);

  // An image shown from admitted bytes rather than a blocked-image placeholder.
  const shownFromBytes = (node: Element) =>
    images.has(contentIdReference(attributeOf(node, 'src') ?? '') ?? '') ||
    remote.has(remoteReference(attributeOf(node, 'src') ?? '') ?? '');

  // A blocked-image span drops the source image's margins along with its geometry.
  const textMargins = (node: Element, style: FilteredStyle) =>
    node.tagName === 'img' && !shownFromBytes(node)
      ? new Map<string, string>()
      : marginEdges(style.retained, margins);

  // Font size and visibility inherit, and a descendant can reset each one.
  // The column shares a table inside a sender box gives its rows and cells.
  const columnsIn = (node: Element, style: FilteredStyle, display: string) => {
    if (node.tagName === 'table' && room !== undefined) {
      return tableColumns(node, style, {
        room,
        font: fontPixels,
        count: columnCount(
          node,
          spendColumnWork,
          visibilityIn(style, visibility),
        ),
      });
    }
    return {
      style,
      columns:
        !tableBox.test(display) || cellTags.test(node.tagName)
          ? undefined
          : columns,
    };
  };

  const withTextState = (
    style: FilteredStyle,
    node: Element,
    run: (style: FilteredStyle) => void,
  ) => {
    const parentDirection = direction;
    const parentMargins = margins;
    const parentFont = fontPixels;
    const parentNaturalFont = naturalFont;
    const parentWhiteSpace = whiteSpace;
    const parentSystemFont = systemFont;
    systemFont = systemFontIn(
      style.retained.get('font-family'),
      parentSystemFont,
    );
    const replacedImage = node.tagName === 'img' && !shownFromBytes(node);
    ({ font: fontPixels, natural: naturalFont } = fontIn(
      style.retained.get('font-size'),
      node.tagName,
      { parent: parentFont, natural: parentNaturalFont, image: replacedImage },
    ));
    const sizedStyle = replacedImage
      ? style
      : normalizeFont(style, node.tagName, fontPixels);
    direction = directionIn(node, direction);
    const { display, style: blocked } = boxedDisplay(node.tagName, sizedStyle, {
      display: displayOf(node.tagName, sizedStyle),
      room,
      columns,
    });
    const ownMargins = textMargins(node, blocked);
    const spaced = normalizeMargins(blocked, ownMargins, {
      display:
        node.tagName === 'img' && display === 'inline'
          ? 'inline-block'
          : display,
      directional: direction === 'rtl' || parentDirection === 'rtl',
      font: fontPixels,
    });
    const outer = shareOf(node, { room, columns });
    const placed = fittedOffsets(spaced, {
      tag: node.tagName,
      display,
      room: outer,
      block: containingBlock,
      font: fontPixels,
      defaults: offsetDefaults(node, columns),
    });
    const parentRoom = room;
    const parentBlock = containingBlock;
    const parentIndent = indent;
    const parentSpacing = spacing;
    const parentColumns = columns;
    const bounded = boxedRoom(node, placed.style, {
      display,
      outer,
      used: placed.used,
      font: fontPixels,
    });
    ({ room } = bounded);
    const columned = columnsIn(node, bounded.style, display);
    ({ columns } = columned);
    const widened = widenedBox(node, columned.style, { display, room });
    ({ room } = widened);
    containingBlock = display === 'inline' ? parentBlock : room;
    const sized = fittedFont(node, widened.style, { room, font: fontPixels });
    ({ font: fontPixels } = sized);
    const fittedState = fittedText(
      fittedLines(
        containedBox(sized.style, {
          tag: node.tagName,
          display,
          offsets: placed.offsets,
        }),
        node,
        { parent: lineHeight, font: fontPixels },
      ),
      { room, font: fontPixels, indent, spacing },
    );
    const normalized = fittedState.style;
    ({ indent, spacing } = fittedState);
    margins = ownMargins;
    const inheritedVisibility = visibility;
    visibility = visibilityIn(style, visibility);
    whiteSpace = whiteSpaceIn(
      style.retained.get('white-space'),
      node.tagName,
      parentWhiteSpace,
    );
    const parentLineHeight = lineHeight;
    const parentAncestorLinePixels = ancestorLinePixels;
    lineHeight = lineHeightIn(
      normalized.retained.get('line-height'),
      parentLineHeight,
      fontPixels,
    );
    ancestorLinePixels = linePixels();
    run(normalized);
    room = parentRoom;
    containingBlock = parentBlock;
    columns = parentColumns;
    indent = parentIndent;
    spacing = parentSpacing;
    ancestorLinePixels = parentAncestorLinePixels;
    lineHeight = parentLineHeight;
    direction = parentDirection;
    margins = parentMargins;
    fontPixels = parentFont;
    naturalFont = parentNaturalFont;
    visibility = inheritedVisibility;
    whiteSpace = parentWhiteSpace;
    systemFont = parentSystemFont;
  };

  // A table's collapsed cells, skipped when the walk reaches them.
  const collapseCells = (table: Element, style: FilteredStyle) => {
    for (const cell of collapsedCells(
      table,
      spendTableWork,
      visibilityIn(style, visibility),
    )) {
      collapsed.add(cell);
    }
  };

  // Notes quoted history, and whether to leave it out.
  const omittedQuote = (node: Element) => {
    if (!isQuotedHistory(node)) {
      return false;
    }
    quoted = true;
    return omitQuoted;
  };

  const element = (node: Element) => {
    const name = node.tagName.toLowerCase();
    const sent = pass.styleOf(node, name);
    const style = buttonCell(
      node,
      sent,
      visibilityIn(sent, visibility) === 'visible',
    );
    if (isDropped(node, style, visibility) || collapsed.has(node)) {
      return;
    }
    if (omittedQuote(node)) {
      return;
    }
    if (droppedColumnGroup(node)) {
      return;
    }
    if (!fits(1)) {
      // Past WebKit's parser depth an element is a space, which keeps the words around it apart.
      output += ' ';
      addReadableText(' ', false);
      return;
    }
    if (name === 'table') {
      collapseCells(node, style);
    }
    const block = paragraphs.has(name);
    if (block) {
      builder.end();
    }
    withTextState(style, node, (normalized) => {
      (special.get(name) ?? container)(node, normalized);
    });
    if (block) {
      builder.end();
    }
  };

  function children(parent: DefaultTreeAdapterTypes.ParentNode) {
    const inQuote = 'tagName' in parent && isQuotedHistory(parent);
    if (inQuote) {
      quoteDepth += 1;
    }
    for (const node of parent.childNodes) {
      if (node.nodeName === '#text' && 'value' in node) {
        addText(node);
      } else if (isElement(node)) {
        element(node);
      }
    }
    if (inQuote) {
      quoteDepth -= 1;
    }
  }

  if (body !== undefined) {
    children(body);
  }
  builder.end();
  const readable = { paragraphs: builder.paragraphs, hidesImages };
  return {
    output,
    emitted,
    readable,
    // A blocked-image placeholder is visible content too, so an image-only message renders.
    renderable:
      hasReadableText(readable) ||
      contentIds.length > 0 ||
      remoteImages.length > 0 ||
      hidesImages,
    contentIds,
    contentIdOccurrences,
    remoteImages,
    remoteNodes,
    links,
    quoted: quoted && !inlineReply,
  };
}

const inlineStyle = (element: Element, tag: string) =>
  filterStyle(attributeOf(element, 'style') ?? '', tag);

// Styles a pass emits, including the spans that let long words break.
const styling =
  /<span style="overflow-wrap: anywhere">|<\/span>| style="[^"]*"/gu;

// What a pass shows and inspects, apart from the styles it emits.
const sameContent = (pass: Walked, base: Walked) =>
  pass.output.replaceAll(styling, '') === base.output.replaceAll(styling, '') &&
  JSON.stringify([pass.readable, pass.links]) ===
    JSON.stringify([base.readable, base.links]);

const listed = (declarations: ReadonlyMap<string, string>) =>
  JSON.stringify([...declarations]);

// Each element's place in the parsed document, so its responsive class has one name in every
// sanitization of the HTML, whichever remote images a pass shows: the reader swaps loaded images
// into a document styled by the pass without them.
const positionsOf = (root: Element | undefined) => {
  const positions = new Map<Element, number>();
  const pending = root === undefined ? [] : [root];
  for (let node = pending.pop(); node !== undefined; node = pending.pop()) {
    positions.set(node, positions.size);
    for (const child of Arr.reverse(node.childNodes)) {
      if (isElement(child)) {
        pending.push(child);
      }
    }
  }
  return positions;
};

// App classes and media rules restating each element's sanitized style for readers at most each
// admitted breakpoint wide, from passes that read the sender's media rules. When a pass shows or
// inspects different content than the base pass, every width keeps the base layout.
const responsiveLayout = (
  base: Walked,
  {
    rules,
    positions,
  }: {
    readonly rules: readonly ResponsiveRule[];
    readonly positions: ReadonlyMap<Element, number>;
  },
  run: (styleOf: Pass['styleOf']) => Walked,
) => {
  const breakpoints = Arr.sort(
    new Set(rules.map(({ breakpoint }) => breakpoint)),
    Order.flip(Order.Number),
  ).slice(0, breakpointLimit);
  const narrow = breakpoints.map((breakpoint) =>
    run(responsiveStyle(rules, breakpoint)),
  );
  const classes = new Map<Element, string>();
  const blocks = breakpoints.map(() => [] as string[]);
  if (narrow.some((pass) => !sameContent(pass, base))) {
    return { classes, media: '' };
  }
  for (const [element, declarations] of base.emitted) {
    const regimes = narrow.map(
      (pass) => pass.emitted.get(element) ?? declarations,
    );
    if (regimes.some((regime) => listed(regime) !== listed(declarations))) {
      const name = `responsive-${positions.get(element) ?? 0}`;
      classes.set(element, name);
      const names = new Set(
        [declarations, ...regimes].flatMap((regime) => [...regime.keys()]),
      );
      for (const [index, regime] of regimes.entries()) {
        // Spacing and heights the narrower style's bounds removed return to the browser's.
        const reset = [...names]
          .filter((property) => !regime.has(property))
          .map((property) => [property, 'revert'] as const);
        blocks[index]?.push(
          `.${name}{${[...reset, ...regime]
            .filter(([property]) => restated(property))
            .map(([property, value]) => `${property}:${value}!important`)
            .join(';')}}`,
        );
      }
    }
  }
  return {
    classes,
    media:
      classes.size === 0
        ? ''
        : breakpoints
            .map(
              (breakpoint, index) =>
                `@media (max-width:${breakpoint}px){${blocks[index]?.join('') ?? ''}}`,
            )
            .join(''),
  };
};

// Turns untrusted HTML into a passive document: allowlisted elements, attributes, CSS and URLs,
// sender colors removed, remote images replaced by non-loading placeholders, and only admitted
// inline images shown, as `data:` sources the app generated from validated bytes.
export function sanitizeHtml(
  html: string,
  images: ReadonlyMap<string, InlineImage> = new Map(),
  {
    preserveImages = false,
    remote = new Map(),
    omitQuoted = false,
  }: Partial<Omit<SanitizeOptions, 'images'>> = {},
): SanitizedHtml {
  const document = parse(html);
  const root = document.childNodes.find(isElement);
  if (root !== undefined) {
    pruneDepth(root);
  }
  const body = root?.childNodes.find(
    (node): node is Element => isElement(node) && node.tagName === 'body',
  );
  const options = { images, preserveImages, remote, omitQuoted };
  const glyphs = new Map<DefaultTreeAdapterTypes.TextNode, number>();
  const run = (
    styleOf: Pass['styleOf'],
    classes: ReadonlyMap<Element, string> = new Map(),
  ) => walk(body, options, { styleOf, classes, glyphs });
  const base = run(inlineStyle);
  const { classes, media } = responsiveLayout(
    base,
    { rules: responsiveRules(document), positions: positionsOf(body) },
    run,
  );
  const {
    output,
    emitted: _emitted,
    ...walked
  } = classes.size === 0 ? base : run(inlineStyle, classes);
  return {
    document:
      `<!doctype html><html><head><meta charset="utf-8">` +
      `<meta http-equiv="Content-Security-Policy" content="${contentSecurityPolicy}">` +
      `<meta name="referrer" content="no-referrer">` +
      `<meta name="viewport" content="width=device-width, initial-scale=1">` +
      `<style>${readerStyle}${media}${buttonStyle}</style></head><body>${output}</body></html>`,
    ...walked,
  };
}
