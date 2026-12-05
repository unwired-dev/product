import type { MessagePresentation } from '@private-email/mail-core/message-body';
import type { ReactNode, RefObject } from 'react';

import { labelImagePlaceholders } from '@private-email/mail-core/message-body';
import { palette } from '@private-email/mail-core/theme';
import {
  createContext,
  use,
  useCallback,
  useEffect,
  useMemo,
  useRef,
  useState,
} from 'react';
import { StyleSheet, View } from 'react-native';

import type { PopUpItem } from './composer-controls.tsx';

import { useMenuCommand, useWindowIdentifier } from './command-palette.tsx';
import { askInSheet } from './design.tsx';
import { useLocalization, useMessageDateFormats } from './localization.ts';
import { windowHost } from './settings-window-client.ts';

// The open message as its printed page carries it: the reader's header, then its body.
type PrintedMessage = Readonly<{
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
function printDocument(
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

// The open message the reader can print, the view a failure is explained on, and whether the
// reader still shows that message.
type Printable = Readonly<{
  message: PrintedMessage;
  anchor: RefObject<View | null>;
  current: () => boolean;
}>;

// Print… opens the print panel; Export as PDF… saves the same page where the save panel chose.
type Output = 'print' | 'pdf';

const OneMessagePrint = createContext<
  | Readonly<{
      printable: boolean;
      print: (output: Output) => void;
      setPrintable: (printable: Printable | undefined) => void;
    }>
  | undefined
>(undefined);

const styles = StyleSheet.create({ reader: { flex: 1 } });

// Prints the reader's open message: More's Print… and File › Print… (Command-P), which the window
// offers while the message's body has loaded, and More's Export as PDF…. The system print or save
// panel opens as a sheet on the window; a second Print… or Export as PDF… while it is open starts
// nothing.
export function MessagePrintScope({
  children,
}: {
  readonly children: ReactNode;
}) {
  const { t } = useLocalization();
  const window = useWindowIdentifier();
  const [printable, setPrintable] = useState<Printable>();
  const printing = useRef(false);
  // Anchors a failure that ends after the reader moved on, when the message's own anchor is gone.
  const reader = useRef<View>(null);
  const print = useCallback(
    (output: Output) => {
      const host = windowHost();
      if (
        printable === undefined ||
        !printable.current() ||
        host === null ||
        printing.current
      ) {
        return;
      }
      printing.current = true;
      const { message, anchor } = printable;
      const page = printDocument(message, t('messageBody.imageNotLoaded'));
      void (async () => {
        const done = await (
          output === 'print'
            ? host.printMessage(window, page, message.subject)
            : host.exportMessagePDF(window, page, message.subject)
        )
          .then(() => true)
          .catch(() => false);
        if (!done) {
          await askInSheet(anchor.current ?? reader.current, {
            title: t(
              output === 'print'
                ? 'reading.printFailed'
                : 'reading.exportPDFFailed',
            ),
            detail: t(
              output === 'print'
                ? 'reading.printFailedDetail'
                : 'reading.exportPDFFailedDetail',
            ),
            buttons: [t('common.ok')],
          }).answer;
        }
        printing.current = false;
      })();
    },
    [printable, t, window],
  );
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
  useMenuCommand(
    'print',
    useCallback(() => {
      print('print');
    }, [print]),
  );
  const value = useMemo(
    () => ({ printable: offered, print, setPrintable }),
    [offered, print],
  );
  return (
    <OneMessagePrint value={value}>
      <View
        ref={reader}
        collapsable={false}
        style={styles.reader}>
        {children}
      </View>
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

// Offers the reader's open message for printing once its body has loaded and its sender is known.
// `showing` holds what the reader shows, so a Print… queued before another message opened prints
// nothing.
export function useOffersPrint({
  body,
  subject,
  message,
  anchor,
  showing,
  inbox,
  id,
}: Readonly<{
  body:
    | (Readonly<{ kind: string }> &
        Partial<Readonly<{ presentation: MessagePresentation }>>)
    | undefined;
  subject: string | undefined;
  message:
    | (Partial<Readonly<{ name: string; address: string }>> &
        Readonly<{ receivedAt: number }>)
    | undefined;
  anchor: RefObject<View | null>;
  showing: RefObject<Readonly<{ inbox: unknown; id: string }> | undefined>;
  inbox: unknown;
  id: string;
}>) {
  const setPrintable = use(OneMessagePrint)?.setPrintable;
  const dates = useMessageDateFormats();
  const presentation = body?.kind === 'ready' ? body.presentation : undefined;
  // Keyed by value: the reader passes a new `message` object on every render.
  const { name, address, receivedAt } = message ?? {};
  useEffect(() => {
    if (
      setPrintable === undefined ||
      presentation === undefined ||
      name === undefined ||
      address === undefined ||
      receivedAt === undefined
    ) {
      return undefined;
    }
    setPrintable({
      message: {
        subject: subject ?? '',
        sender: name,
        address,
        date: dates.full.format(new Date(receivedAt)),
        presentation,
      },
      anchor,
      current: () =>
        showing.current?.inbox === inbox && showing.current?.id === id,
    });
    return () => {
      setPrintable(undefined);
    };
  }, [
    setPrintable,
    presentation,
    subject,
    name,
    address,
    receivedAt,
    dates,
    anchor,
    showing,
    inbox,
    id,
  ]);
}

// More's Print… and Export as PDF…, dimmed until the open message's body has loaded.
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
          run: () => {
            scope.print('print');
          },
        },
        {
          key: 'pdf',
          title: t('reading.exportPDF'),
          symbol: 'doc.richtext',
          disabled: !scope.printable,
          run: () => {
            scope.print('pdf');
          },
        },
      ];
}
