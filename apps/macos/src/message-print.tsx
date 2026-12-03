import type { MessagePresentation } from '@private-email/mail-core/message-body';
import type { ReactNode, RefObject } from 'react';
import type { View } from 'react-native';

import { labelImagePlaceholders } from '@private-email/mail-core/message-body';
import { palette } from '@private-email/mail-core/theme';
import { createContext, use, useEffect, useRef, useState } from 'react';

import type { PopUpItem } from './composer-controls.tsx';

import { useMenuCommand, useWindowIdentifier } from './command-palette.tsx';
import { askInSheet } from './design.tsx';
import { useLocalization } from './localization.ts';
import { windowHost } from './settings-window-client.ts';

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
// images the reader already shows, held as data, appear; plain text loads nothing at all.
export function printDocument(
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

// The open message the reader can print, and the view a failure is explained on.
type Printable = Readonly<{
  message: PrintedMessage;
  anchor: RefObject<View | null>;
}>;

const OneMessagePrint = createContext<
  | Readonly<{
      printable: boolean;
      print: () => void;
      setPrintable: (printable: Printable | undefined) => void;
    }>
  | undefined
>(undefined);

// Prints the reader's open message: More's Print… and File › Print… (Command-P), which the window
// offers while the message's body has loaded. The system print panel opens as a sheet on the
// window; a second Print… while it is open starts nothing.
export function MessagePrintScope({
  children,
}: {
  readonly children: ReactNode;
}) {
  const { t } = useLocalization();
  const window = useWindowIdentifier();
  const [printable, setPrintable] = useState<Printable>();
  const printing = useRef(false);
  const print = () => {
    const host = windowHost();
    if (printable === undefined || host === null || printing.current) {
      return;
    }
    printing.current = true;
    const { message, anchor } = printable;
    void (async () => {
      const printed = await host
        .printMessage(
          window,
          printDocument(message, t('messageBody.imageNotLoaded')),
          message.subject,
        )
        .then(() => true)
        .catch(() => false);
      if (!printed) {
        await askInSheet(anchor.current, {
          title: t('reading.printFailed'),
          detail: t('reading.printFailedDetail'),
          buttons: [t('common.ok')],
        }).answer;
      }
      printing.current = false;
    })();
  };
  const offered = printable !== undefined;
  useEffect(() => {
    if (!offered) {
      return undefined;
    }
    windowHost()?.setMessagePrintable(window, true);
    return () => {
      windowHost()?.setMessagePrintable(window, false);
    };
  }, [window, offered]);
  useMenuCommand('print', print);
  return (
    <OneMessagePrint value={{ printable: offered, print, setPrintable }}>
      {children}
    </OneMessagePrint>
  );
}

// A Thread's other messages, which the reader does not print.
export function OutsideMessagePrint({
  children,
}: {
  readonly children: ReactNode;
}) {
  return <OneMessagePrint value={undefined}>{children}</OneMessagePrint>;
}

// Offers the open message for printing while `message` is given; `anchor` is in its window.
export function useOffersPrint(
  message: PrintedMessage | undefined,
  anchor: RefObject<View | null>,
) {
  const setPrintable = use(OneMessagePrint)?.setPrintable;
  useEffect(() => {
    if (message === undefined || setPrintable === undefined) {
      return undefined;
    }
    setPrintable({ message, anchor });
    return () => {
      setPrintable(undefined);
    };
  }, [message, anchor, setPrintable]);
}

// More's Print…, dimmed until the open message's body has loaded.
export function usePrintMenu(): readonly PopUpItem[] {
  const { t } = useLocalization();
  const scope = use(OneMessagePrint);
  return scope === undefined
    ? []
    : [
        {
          key: 'print',
          title: t('reading.print'),
          symbol: 'printer',
          disabled: !scope.printable,
          run: scope.print,
        },
      ];
}
