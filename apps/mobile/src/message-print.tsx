import type { MenuItem } from '@private-email/mail-core/context-menu';
import type { MessagePresentation } from '@private-email/mail-core/message-body';
import type { ReactNode } from 'react';

import { printedMessageDocument } from '@private-email/mail-core/message-body';
import { printAsync } from 'expo-print';
import {
  createContext,
  use,
  useCallback,
  useEffect,
  useLayoutEffect,
  useMemo,
  useRef,
  useState,
} from 'react';
import { Alert, Platform } from 'react-native';

import { useLocalization, useMessageDateFormats } from './localization.ts';

// The open message's loaded body, and whether the reader still shows it.
type Shown = Readonly<{
  presentation: MessagePresentation;
  current: () => boolean;
}>;

const OneMessagePrint = createContext<
  | Readonly<{
      printable: boolean;
      print: () => void;
      setShown: (shown: Shown | undefined) => void;
    }>
  | undefined
>(undefined);

// Prints `html` in the system print panel: false when it failed, not when the person closed the
// panel without printing, which rejects too.
const printPage = async (html: string) => {
  try {
    await printAsync({ html });
    return true;
  } catch (error) {
    return (
      error instanceof Error &&
      'code' in error &&
      error.code === 'ERR_PRINT_INCOMPLETE'
    );
  }
};

// Prints the reader's open message from More's Print…, offered once its body has loaded: the page
// the Mac prints, in the system print panel. A second Print… while the panel is open starts
// nothing, closing the panel without printing says nothing, and a failure is explained.
export function MessagePrintScope({
  message: { subject, sender, address, receivedAt },
  children,
}: {
  readonly message: Readonly<{
    subject: string;
    sender: string;
    address: string;
    receivedAt: string;
  }>;
  readonly children: ReactNode;
}) {
  const { t } = useLocalization();
  const dates = useMessageDateFormats();
  const [shown, setShown] = useState<Shown>();
  const printing = useRef(false);
  const print = useCallback(() => {
    if (shown === undefined || !shown.current() || printing.current) {
      return;
    }
    printing.current = true;
    const html = printedMessageDocument(
      {
        subject,
        sender,
        address,
        date: dates.full.format(new Date(receivedAt)),
        presentation: shown.presentation,
      },
      t('messageBody.imageNotLoaded'),
    );
    void (async () => {
      const printed = await printPage(html);
      printing.current = false;
      if (!printed) {
        Alert.alert(t('reading.printFailed'), t('reading.printFailedDetail'));
      }
    })();
  }, [shown, subject, sender, address, receivedAt, dates, t]);
  const value = useMemo(
    () => ({ printable: shown !== undefined, print, setShown }),
    [shown, print],
  );
  return <OneMessagePrint value={value}>{children}</OneMessagePrint>;
}

// Offers the reader's open message for printing once its body has loaded; `current` says whether
// the reader still shows that body, so a Print… queued before it changed, or before the reader
// fell back to another presentation, prints nothing.
export function useOffersPrint(
  body:
    | (Readonly<{ kind: string }> &
        Partial<Readonly<{ presentation: MessagePresentation }>>)
    | undefined,
  current: () => boolean,
) {
  const setShown = use(OneMessagePrint)?.setShown;
  const presentation = body?.kind === 'ready' ? body.presentation : undefined;
  const latest = useRef({ presentation, current });
  useLayoutEffect(() => {
    latest.current = { presentation, current };
  });
  useEffect(() => {
    if (setShown === undefined || presentation === undefined) {
      return undefined;
    }
    setShown({
      presentation,
      current: () =>
        latest.current.presentation === presentation &&
        latest.current.current(),
    });
    return () => {
      setShown(undefined);
    };
  }, [setShown, presentation]);
}

const ipad = Platform.OS === 'ios' && Platform.isPad;

// iPad More's Print…, dimmed until the open message's body has loaded; iPhone's frames have none.
export function usePrintMenu(): readonly MenuItem[] {
  const { t } = useLocalization();
  const scope = use(OneMessagePrint);
  return scope === undefined || !ipad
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
