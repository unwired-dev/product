import type { MenuItem } from '@private-email/mail-core/context-menu';
import type { MessagePresentation } from '@private-email/mail-core/message-body';
import type { ReactNode } from 'react';

import { printedMessageDocument } from '@private-email/mail-core/message-body';
import { printAsync, printToFileAsync } from 'expo-print';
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

import { native } from './host.ts';
import { useLocalization, useMessageDateFormats } from './localization.ts';

// The open message's loaded body, and whether the reader still shows it.
type Shown = Readonly<{
  presentation: MessagePresentation;
  current: () => boolean;
}>;

// Print… opens the print panel; Export as PDF… saves the same page where Save to Files chose.
type Output = 'print' | 'pdf';

const OneMessagePrint = createContext<
  | Readonly<{
      printable: boolean;
      print: (output: Output) => void;
      setShown: (shown: Shown | undefined) => void;
    }>
  | undefined
>(undefined);

// Prints `html` in the system print panel: the failure to explain, if any; closing the panel
// without printing rejects too but explains nothing.
const printPage = async (html: string) => {
  try {
    await printAsync({ html });
    return undefined;
  } catch (error) {
    return error instanceof Error &&
      'code' in error &&
      error.code === 'ERR_PRINT_INCOMPLETE'
      ? undefined
      : 'printFailed';
  }
};

// Saves `html` as a PDF named `name` where Save to Files chose, unless the reader moved on while it
// rendered: the failure to explain, if any; cancelling explains nothing.
const savePage = async (html: string, name: string, current: () => boolean) => {
  try {
    const { uri } = await printToFileAsync({ html });
    if (!current()) {
      await native().discardMessagePDF(uri);
      return undefined;
    }
    await native().saveMessagePDF(uri, name);
    return undefined;
  } catch {
    return 'exportPDFFailed';
  }
};

// Whether Print… or Export as PDF… is under way; outside the reader, which another message remounts.
let printing = false;

// Prints the reader's open message from More's Print…, offered once its body has loaded: the page
// the Mac prints, in the system print panel; Export as PDF… saves that page with Save to Files. A
// second Print… or Export as PDF… while either is open starts nothing, cancelling says nothing,
// and a failure is explained.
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
  const print = useCallback(
    (output: Output) => {
      if (shown === undefined || !shown.current() || printing) {
        return;
      }
      printing = true;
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
        const failed = await (output === 'print'
          ? printPage(html)
          : savePage(
              html,
              subject.trim() || t('drafts.noSubject'),
              shown.current,
            ));
        printing = false;
        if (failed !== undefined) {
          Alert.alert(t(`reading.${failed}`), t(`reading.${failed}Detail`));
        }
      })();
    },
    [shown, subject, sender, address, receivedAt, dates, t],
  );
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

const outputs = [
  ['print', 'reading.print', 'printer'],
  ['pdf', 'reading.exportPDF', 'doc.richtext'],
] as const;

// iPad More's Print… and Export as PDF…, dimmed until the open message's body has loaded; iPhone's
// frames have neither.
export function usePrintMenu(): readonly MenuItem[] {
  const { t } = useLocalization();
  const scope = use(OneMessagePrint);
  return scope === undefined || !ipad
    ? []
    : outputs.map(([key, title, symbol]) => ({
        key,
        title: t(title),
        symbol,
        disabled: !scope.printable,
        run: () => {
          scope.print(key);
        },
      }));
}
