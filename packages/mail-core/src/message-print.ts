import type { MessagePresentation } from './message-presentation.ts';

import { labelImagePlaceholders } from './html-sanitizer.ts';
import { palette } from './theme.ts';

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
