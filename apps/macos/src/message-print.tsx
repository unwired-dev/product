import type {
  MessagePresentation,
  PrintedMessage,
} from '@private-email/mail-core/message-body';
import type { ReactNode, RefObject } from 'react';
import type { View } from 'react-native';

import { printedMessageDocument } from '@private-email/mail-core/message-body';
import {
  createContext,
  use,
  useCallback,
  useEffect,
  useMemo,
  useRef,
  useState,
} from 'react';

import type { PopUpItem } from './composer-controls.tsx';

import { useMenuCommand, useWindowIdentifier } from './command-palette.tsx';
import { askInSheet } from './design.tsx';
import { useLocalization, useMessageDateFormats } from './localization.ts';
import { windowHost } from './settings-window-client.ts';

// The open message the reader can print, the view a failure is explained on, and whether the
// reader still shows that message.
type Printable = Readonly<{
  message: PrintedMessage;
  anchor: RefObject<View | null>;
  current: () => boolean;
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
  const print = useCallback(() => {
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
    void (async () => {
      const printed = await host
        .printMessage(
          window,
          printedMessageDocument(message, t('messageBody.imageNotLoaded')),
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
  }, [printable, t, window]);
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
  const value = useMemo(
    () => ({ printable: offered, print, setPrintable }),
    [offered, print],
  );
  return <OneMessagePrint value={value}>{children}</OneMessagePrint>;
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
