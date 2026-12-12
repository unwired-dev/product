import type {
  Command,
  PageMessage,
} from '@private-email/draft-editor/messages';
import type {
  CapturedDraftText,
  TextTool,
} from '@private-email/mail-core/assistance';
import type {
  Draft,
  PickedFile,
  PickSource,
  Recipient,
  SlashCommand,
} from '@private-email/mail-core/drafts';
import type { Introduced } from '@private-email/mail-core/introductions';
import type { MailTemplate } from '@private-email/mail-core/mail-templates';
import type { SendRefusal } from '@private-email/mail-core/outbox';
import type {
  Link,
  Selection,
  SemanticDocument,
} from '@private-email/mail-core/semantic-document';
import type { TranslationLanguage } from '@private-email/mail-core/translation';
import type { ComponentProps } from 'react';

import {
  commandScript,
  decodeMessage,
  frozenPage,
  knownAssets,
  linkAt,
} from '@private-email/draft-editor/messages';
import { editorPage } from '@private-email/draft-editor/page';
import {
  canRewrite,
  captureDraftText,
  capturePrompt,
  draftReplacement,
  isTextTool,
  sameDraftAssistanceSource,
  wholeBody,
} from '@private-email/mail-core/assistance';
import { draftCommands } from '@private-email/mail-core/commands';
import {
  addBodyRecipient,
  addingAsset,
  addRecipients,
  assetsOf,
  draftOf,
  entryOf,
  isEmptyDraft,
  onlyQueryIn,
  profileOf,
  recipientRole,
  sameContent,
  signatureOffer,
  withAsset,
  withSignedSender,
} from '@private-email/mail-core/drafts';
import { applyTemplate } from '@private-email/mail-core/mail-templates';
import {
  clip,
  displayOf,
  imagesOf,
  plainText,
  replaceSelection,
  setLink,
  textOf,
  withoutImage,
  withText,
} from '@private-email/mail-core/semantic-document';
import { palette } from '@private-email/mail-core/theme';
import {
  use,
  useCallback,
  useEffect,
  useId,
  useLayoutEffect,
  useRef,
  useState,
  useSyncExternalStore,
} from 'react';
import {
  AccessibilityInfo,
  ScrollView,
  StyleSheet,
  Text,
  View,
} from 'react-native';
import { WebView } from 'react-native-webview';

import type {
  Closing,
  OpenDraft,
  ReturnTo,
  Toolbar,
  WritingToolsHandle,
} from './composer.tsx';
import type {
  CaptureRequest,
  PageState,
} from './evaluation-composer-controls.tsx';

import { RegisterCommands } from './command-palette.tsx';
import { ComposerActions } from './composer-controls.tsx';
import {
  BodyRecipientMenu,
  BodySlashMenu,
  CapturedAssistance,
  Composer,
  ComposerNotices,
  composerStyles,
  reviewStyle,
  DraftAssets,
  DraftReminder,
  noIndents,
  Notice,
  QuotedText,
  retires,
  runSlash,
  SendingMailbox,
  slashEdit,
  transferred,
  useBodyRecipients,
  useCloseQuestion,
  useIndentMenu,
  useDraftReminder,
  useLeftOutFiles,
  useRecoveryJournal,
  useSendBlocked,
  useSendCheck,
  useSlashMenu,
} from './composer.tsx';
import { MenuPresence, ToolbarButton } from './design.tsx';
import { DroppedAssistance } from './draft-assistance.tsx';
import { DraftSignature } from './draft-signature.tsx';
import {
  copiesShown,
  PageFormatBar,
  DraftFields,
} from './evaluation-composer-controls.tsx';
import { useLocalization } from './localization.ts';
import {
  DraftSenderContext,
  MailAssistanceProfileContext,
  useMailAssistanceLifetime,
  useReportDraftSender,
} from './mail-assistance-lifetime.ts';
import { ProfileMailAssistanceGate } from './mail-assistance.tsx';
import {
  useComposerNavigation,
  useDraftStore,
  useDrafts,
  useLeaveGuard,
  useOutbox,
} from './mailbox.tsx';
import { AssistanceContext } from './message-summary.tsx';
import { pageTypingProbe, recordPageProbe } from './page-typing-probe.ts';
import { AccountContext } from './registration-gate.tsx';
import { SendMenu } from './send-reminder.tsx';
import {
  ThankedToast,
  ThankReview,
  useThankReview,
} from './thank-and-reply.tsx';
import { usePalette } from './theme.ts';
import { TranslationContext } from './translation.tsx';

const s = composerStyles;
// The regular composer's minimum body height.
const bodyHeight = 160;
const signedInset = 14;
const styles = StyleSheet.create({
  controls: { zIndex: 1 },
  scroll: { flexGrow: 1 },
  body: { flex: 1, minHeight: bodyHeight },
  page: { flex: 1 },
  signedPage: { flexGrow: 0, flexShrink: 1 },
});

// The body as the current composer draws it: Reading Body's 22pt lines at 15pt, 32pt in, in the
// primary text colour, with no space between paragraphs beyond their lines. A signed Draft's page
// ends 14pt below its last line's box, where the approved S1 frames put the signature's caption
// (#3916).
const pageStyle = (signed: boolean) =>
  `document.documentElement.style.cssText = '--draft-inset-top: ${s.body.paddingTop}px; ${signed ? `--draft-inset-bottom: ${signedInset}px; ` : ''}--draft-inset-x: ${s.body.paddingHorizontal}px; --draft-font-size: ${s.body.fontSize}px; --draft-line-height: calc(${s.body.lineHeight} / ${s.body.fontSize}); --draft-paragraph-gap: 0; --draft-text: light-dark(${palette.light.textPrimary}, ${palette.dark.textPrimary})'; document.documentElement.toggleAttribute('data-draft-flush-end', ${signed});`;

// The signature's caret moves, which the current composer follows for its Undo history; the page
// keeps its own.
const ignore = () => undefined;
// As in the current composer, a signed Draft's page ends after the last line it reports, down to the
// room its signature leaves, and the space after the signature grows instead; an unsigned page
// fills the body.
const pageLayout = (
  draft: Draft,
  reported: number | undefined,
  signature: number,
) => {
  if (draft.signature === undefined || reported === undefined) {
    return { area: { minHeight: bodyHeight + signature }, page: styles.page };
  }
  const minHeight = Math.min(reported, bodyHeight);
  return {
    area: { minHeight: minHeight + signature },
    page: [styles.signedPage, { flexBasis: reported, minHeight }],
  };
};

// Command-Return goes to File's hidden Send, as from the current composer's fields: ProseMirror
// cancels every Return, so WebKit would never pass the unhandled key equivalent on to the menu.
const sendKey = `addEventListener('keydown', (event) => { if (event.key === 'Enter' && event.metaKey && !event.shiftKey && !event.altKey && !event.ctrlKey && !event.isComposing) event.stopPropagation(); }, true);`;

// The Slash Command Menu and the Body Recipient Shortcut's Recipient Suggestions, as in the current
// composer: their rows follow the body and selection the page reports, they hang from the line the
// page reports, and the page hands them their keys while they show. While a Writing tools request
// runs (`assisting`) and neither shows, the page hands Escape alone, which stops it.
function usePageMenus(
  draft: Draft,
  page: PageState | undefined,
  {
    paused,
    busy,
    assisting,
    run,
  }: Readonly<{
    paused: boolean;
    busy: Readonly<{ current: boolean }>;
    assisting: boolean;
    run: (command: Command) => void;
  }>,
) {
  const selection = page?.selection ?? { start: 0, end: 0 };
  const options = { paused, pausedNow: busy, line: page?.caret };
  const slash = useSlashMenu(draft, selection, options);
  const recipients = useBodyRecipients(draft, selection, options);
  const ready = page !== undefined;
  // No Matches, or a running request, takes Escape alone, so Return and Tab still edit.
  let handed: boolean | 'escape' =
    recipients.shown === undefined && !assisting ? false : 'escape';
  if (slash.shown !== undefined || recipients.choosing) {
    handed = true;
  }
  useEffect(() => {
    if (ready) {
      run({ type: 'menu', open: handed });
    }
  }, [ready, run, handed]);
  const close = () => {
    slash.close();
    recipients.close();
  };
  return {
    slash,
    recipients,
    shown: slash.shown !== undefined || recipients.shown !== undefined,
    close,
    // Moving the caret without an edit, or into a table, closes them; a scroll reports the same
    // selection.
    moved: (
      before: Selection | undefined,
      after: PageState,
      edited: boolean,
    ) => {
      if (
        after.table === true ||
        (!edited &&
          (before?.start !== after.selection.start ||
            before.end !== after.selection.end))
      ) {
        close();
      }
    },
    // After the page reports `next` in place of the `previous` body, edited at its selection: a
    // typed / or @ opens its menu, and typing filters or closes it. What was typed includes what
    // it replaced; an Undo or Redo closes them, as in the current composer.
    reported: (
      previous: Readonly<{
        body: SemanticDocument;
        selection: Selection | undefined;
      }>,
      next: Readonly<{
        body: SemanticDocument;
        selection: Selection;
        restored?: true;
      }>,
    ) => {
      if (next.restored) {
        close();
        return;
      }
      const before = displayOf(previous.body).text;
      const after = displayOf(next.body).text;
      const at = previous.selection ?? next.selection;
      const inserted = after.slice(
        at.start,
        at.end + after.length - before.length,
      );
      slash.typed(next.body, next.selection, inserted);
      recipients.typed(next.body, next.selection, inserted);
    },
  };
}

// Format › Increase Indent and Decrease Indent act on this editor's page.
function usePageIndentMenu(
  body: string,
  page: PageState | undefined,
  run: (command: Command) => void,
) {
  useIndentMenu(body, page?.indents ?? noIndents, (direction) => {
    run({ type: 'indent', direction });
  });
}

// A Draft's recipients, which Thank and Reply moves and its Undo puts back.
type Recipients = Pick<Draft, 'to' | 'cc' | 'bcc'>;
const addressed = ({ to, cc, bcc }: Draft): Recipients => ({ to, cc, bcc });
const sameEntry = (one: Recipient, other: Recipient) =>
  one.address.toLowerCase() === other.address.toLowerCase() &&
  one.name === other.name;
// The Draft with each of `people` whose field or place differs between `from` and `to` moved to its
// place in `to`, while the Draft still has that entry, name and all, in its `from` field; every other
// recipient stays as it is. All of them leave before any arrives, and each arrives after the
// nearest recipient before it in `to` that the Draft still has, so each keeps its place.
const moved = (
  draft: Draft,
  {
    from,
    to,
    people,
  }: Readonly<{ from: Recipients; to: Recipients; people: Introduced }>,
): Draft => {
  const before = { ...draft, ...from };
  const fields = ['to', 'cc', 'bcc'] as const;
  const moves = fields.flatMap((field) =>
    to[field].flatMap((recipient, index) => {
      const was = recipientRole(before, recipient.address);
      const address = recipient.address.toLowerCase();
      const reviewed = [people.introducer, people.introduced].some(
        (person) => person.address.toLowerCase() === address,
      );
      const stays =
        was === field && from[field][index]?.address.toLowerCase() === address;
      return was === undefined ||
        !reviewed ||
        stays ||
        recipientRole(draft, recipient.address) !== was ||
        !draft[was].some((each) => sameEntry(each, recipient))
        ? []
        : [{ recipient, index, field, was }];
    }),
  );
  if (moves.length === 0) {
    return draft;
  }
  const next = {
    ...draft,
    to: [...draft.to],
    cc: [...draft.cc],
    bcc: [...draft.bcc],
  };
  for (const { recipient, was } of moves) {
    next[was] = next[was].filter((each) => !sameEntry(each, recipient));
  }
  for (const { recipient, index, field } of moves) {
    let at = 0;
    for (const neighbour of to[field].slice(0, index)) {
      const found = next[field].findIndex((each) => sameEntry(each, neighbour));
      if (found !== -1) {
        at = found + 1;
      }
    }
    next[field].splice(at, 0, recipient);
  }
  return next;
};
// The recipients without anyone `touched`, whom Thank and Reply's Undo and Redo then leave alone.
const without = (
  recipients: Recipients,
  touched: (address: string) => boolean,
): Recipients => ({
  to: recipients.to.filter(({ address }) => !touched(address)),
  cc: recipients.cc.filter(({ address }) => !touched(address)),
  bcc: recipients.bcc.filter(({ address }) => !touched(address)),
});

// A Command Palette handler while its control is available.
const offered = (available: boolean, run: () => void) =>
  available ? run : undefined;

// fallow-ignore-start code-duplication -- Each host keeps its own page composer; iPhone and iPad repeat this card.
// Whether a text tool has text in the body at the selection the page reports, outside a table.
const rewritableIn = (body: Draft['body'], page: PageState | undefined) =>
  page !== undefined && page.table !== true && canRewrite(body, page.selection);

// The current composer's stale-result card, while an edit in the page has dropped a text tool's
// result; Rewrite Again runs the tool on the selection the page reports, outside a table.
function PageDroppedAssistance({
  dropped,
  body,
  page,
  onRewrite,
  onClose,
}: {
  readonly dropped: TextTool | undefined;
  readonly body: Draft['body'];
  readonly page: PageState | undefined;
  readonly onRewrite: (tool: TextTool) => void;
  readonly onClose: () => void;
}) {
  if (dropped === undefined) {
    return null;
  }
  return (
    <View style={reviewStyle(dropped)}>
      <DroppedAssistance
        purpose={dropped}
        rewritable={rewritableIn(body, page)}
        onRewrite={() => {
          onRewrite(dropped);
        }}
        onClose={onClose}
      />
    </View>
  );
}
// fallow-ignore-end code-duplication

// The Tiptap evaluation editor for one Draft, in the current composer's layout: the packaged page
// edits the body, and native controls format it, add files and offer writing tools. Nothing is
// saved until the person chooses Save on Close, as in Mail; Don't Save removes the Draft. Unsaved
// edits are journaled to a composer recovery record, as in the current composer (ADR 0077).
function EvaluationEditor({
  page,
  initial,
  opening,
  onClose,
  onRebind,
  onExpand,
  renderToolbar,
  returnTo,
  onOpenDraft,
}: {
  readonly page: string;
  readonly initial: Draft;
  // The version the editor opens on: `initial`, or the unsaved version a composer recovery record
  // kept.
  readonly opening: Draft;
  readonly onClose: () => void;
  readonly onRebind: (id: string) => void;
  readonly onExpand?: ((id: string) => void) | undefined;
  readonly renderToolbar?: Toolbar | undefined;
  // In a New Message window, Close asks whether to save the Draft back to its Inbox window.
  readonly returnTo?: ReturnTo | undefined;
  // Follows this editor's Draft while it is open, for a returning Draft to save first.
  readonly onOpenDraft?: ((draft: OpenDraft | undefined) => void) | undefined;
}) {
  const store = useDraftStore();
  const outbox = useOutbox();
  const colors = usePalette();
  const { t, settings } = useLocalization();
  // Page messages and field edits can arrive before React commits an earlier edit or a rebind.
  const authored = useRef(opening);
  const getDraft = useCallback(() => authored.current, []);
  // The version the store holds: the Draft as opened, or the version a restored record's edits
  // started from, until Save or Send stores this one.
  const stored = useRef(initial);
  // Whether storage may not hold the stored version yet, because its Save is pending or failed.
  const unsaved = useRef(false);
  // The window Close asks in, and whether its question offers a return to the Inbox window, which
  // asks even for an unchanged Draft.
  const root = useRef<View>(null);
  const offersReturnRef = useRef(false);
  const [draft, setDraft] = useState(opening);
  useReportDraftSender(draft.connection);
  const draftReminder = useDraftReminder(draft.id, draft.connection);
  // Follows the Draft a Send or Don't Save removes, to remove its reminder too.
  const reminderCleanup = () =>
    draftReminder.cleanup(() => authored.current.id);
  // Removes the stored Draft, only an empty one when `onlyIfEmpty`, and then its reminder.
  const removeDraft = async (onlyIfEmpty: boolean) => {
    const cleanup = reminderCleanup();
    const removed = await store.discard(cleanup.target, {
      onlyIfEmpty,
      expected: () => stored.current,
    });
    cleanup.forget();
    return removed;
  };
  // Undefined until the page reports that it is ready for commands.
  const [pageState, setPageState] = useState<PageState>();
  // Where the page's last line ends, and the signature's height, so a signed Draft's page ends
  // there and its signature follows that line.
  const [pageHeight, setPageHeight] = useState<number>();
  const [signatureHeight, setSignatureHeight] = useState(0);
  // The connection a From change kept an edited signature for, whose banner offers its own.
  const [signatureOffered, setSignatureOffered] = useState<string>();
  const pageNow = useRef<PageState>(undefined);
  // Selection reports may arrive before the body at their revision.
  const bodyRevision = useRef(0);
  // react-native-webview 14 defaults the class's extra props to `undefined`, which makes every
  // prop `never` (react-native-webview#3970); `object` adds none.
  const view = useRef<WebView<object>>(null);
  const pageStopped = useRef(false);
  const [open, setOpen] = useState<'save'>();
  const [closing, setClosing] = useState<Closing>();
  // The Format menu's key window identifies this editor's focused page by it.
  const bodyID = `composer-body${useId()}`;
  // Why the last Send left this Draft here.
  const [refused, setRefused] = useState<SendRefusal>();
  const [sending, setSending] = useState(false);
  // The files Send is checking, as the current composer shows them.
  const [check, setCheck] = useSendCheck();
  // Save, Don't Save and Send each finish before another starts.
  const busy = useRef(false);
  // fallow-ignore-start code-duplication -- Each host keeps its own page composer; iPhone and iPad repeat this freeze.
  // Answers the running freeze with the request a frozen report names, or false.
  const paused = useRef<((reply: number | false) => void) | undefined>(
    undefined,
  );
  // fallow-ignore-end code-duplication
  const leaving = useRef<((allowed: boolean) => void) | undefined>(undefined);
  // Whether the current finishing operation opened its question rather than failing.
  const asked = useRef(false);
  const answerLeave = useCallback((allowed: boolean) => {
    const answer = leaving.current;
    leaving.current = undefined;
    answer?.(allowed);
  }, []);
  const [stopped, setStopped] = useState(false);
  const mounted = useRef(true);
  const onRebindNow = useRef(onRebind);
  useLayoutEffect(() => {
    onRebindNow.current = onRebind;
  }, [onRebind]);
  const rebind = useCallback((id: string) => {
    const previous = authored.current;
    authored.current = { ...previous, id, conflict: true };
    stored.current =
      stored.current === previous
        ? authored.current
        : { ...stored.current, id, conflict: true };
    if (mounted.current) {
      setDraft(authored.current);
      onRebindNow.current(id);
    }
  }, []);
  const [closeRecord, journalNow] = useRecoveryJournal(
    draft,
    useCallback(() => {
      // Undo in the page can return the stored content as a new version.
      if (!unsaved.current && sameContent(authored.current, stored.current)) {
        return undefined;
      }
      // No base while a save is pending or failed: storage may still hold the version before it.
      return unsaved.current
        ? { version: authored.current }
        : { version: authored.current, base: stored.current };
    }, []),
    { editor: rebind, pendingRef: unsaved },
  );
  useLayoutEffect(() => {
    mounted.current = true;
    store.hold(authored.current.id, rebind);
    return () => {
      mounted.current = false;
      paused.current?.(false);
      leaving.current?.(false);
      if (!busy.current) {
        store.release(rebind);
      }
    };
  }, [rebind, store]);
  // Body text captured for an explicitly requested translation, rewrite or reply suggestion, until
  // its result is applied or the original kept.
  const profile = use(MailAssistanceProfileContext);
  const [captured, setCaptured] = useState<
    CapturedDraftText & {
      readonly id: number;
      readonly profile: string;
      // The language a translation was requested into.
      readonly target?: TranslationLanguage | undefined;
    }
  >();
  const captureNow = useRef<typeof captured>(undefined);
  const captureGeneration = useRef(0);
  // Whether the captured Writing tools request is running, so Escape in the body stops it; the ref
  // is current before React commits, so an Escape right after the result never dismisses it.
  const [assisting, setAssisting] = useState(false);
  const assistingNow = useRef(false);
  // The capture whose request is running or whose result waits to be used.
  const pendingNow = useRef<number>(undefined);
  // The text tool whose result an edit in the page dropped, until Rewrite Again or Close.
  const [dropped, setDropped] = useState<TextTool>();
  // fallow-ignore-start code-duplication -- Each host keeps its own page composer; iPhone and iPad repeat this retire.
  const forget = useCallback(() => {
    captureNow.current = undefined;
    setCaptured(undefined);
    setDropped(undefined);
  }, []);
  const assistanceEnabled = useMailAssistanceLifetime(forget);
  // A page edit retires captured text, as in the current composer, and says so when a body edit
  // drops a text tool's result.
  const retire = (edited: boolean) => {
    const dropping = captureNow.current;
    if (dropping === undefined) {
      return;
    }
    forget();
    if (
      edited &&
      isTextTool(dropping.purpose) &&
      pendingNow.current === dropping.id
    ) {
      setDropped(dropping.purpose);
    }
  };
  // fallow-ignore-end code-duplication
  const assistance = use(AssistanceContext);
  const translation = use(TranslationContext);
  if (
    captured !== undefined &&
    retires(captured, draft, { assistance, translation, profile })
  ) {
    setCaptured(undefined);
  }
  // The Draft Apply Changes made, whose toast offers Undo while it is the one shown.
  const [thanked, setThanked] = useState<Draft>();
  const stop = () => {
    pageStopped.current = true;
    paused.current?.(false);
    pageNow.current = undefined;
    forget();
    // The page can no longer undo Thank and Reply's line, so its toast goes.
    setThanked(undefined);
    setStopped(true);
  };
  // Whether a replacement waits for the page's next body report, which names only its base
  // revision.
  const replacing = useRef(false);
  const run = useCallback((command: Command) => {
    if (mounted.current && !pageStopped.current) {
      replacing.current ||= command.type === 'replace';
      view.current?.injectJavaScript(commandScript(command));
    }
  }, []);
  // fallow-ignore-start code-duplication -- Each host keeps its own page composer; iPhone and iPad repeat this edit.
  // An edit in this editor only; the store learns of it on Save or Send. The body a frozen report
  // carries, even one that arrives late, leaves a failed finish's notice in place.
  const refuses = () => busy.current && paused.current === undefined;
  // fallow-ignore-next-line complexity -- The lifecycle and composer suites cover each branch.
  const change = (next: Draft, frozen = false) => {
    if (refuses()) {
      return;
    }
    authored.current = next;
    setDraft(next);
    if (!busy.current && !frozen) {
      setClosing(undefined);
      setRefused(undefined);
    }
  };
  // fallow-ignore-end code-duplication
  // Every asset this editor gave its page, as native code last settled it. The page reports only
  // these, and Undo in the page can restore any of them.
  const initialImages = imagesOf(textOf(opening.body));
  const known = useRef(
    new Map(
      [...initialImages, ...(opening.attachments ?? [])].map((asset) => [
        asset.id,
        asset,
      ]),
    ),
  );
  // An import settles in this editor, and the store keeps every asset the page can restore while
  // the Draft exists.
  useLayoutEffect(
    () =>
      store.onSettle((id, next) => {
        const asset = known.current.get(id);
        if (asset !== undefined) {
          known.current.set(id, next(asset));
        }
        const previous = authored.current;
        authored.current = withAsset(previous, id, next);
        stored.current =
          stored.current === previous
            ? authored.current
            : withAsset(stored.current, id, next);
        if (mounted.current) {
          setDraft(authored.current);
        }
        return [
          authored.current,
          { ...authored.current, attachments: [...known.current.values()] },
        ];
      }),
    [store],
  );
  // Whether files can be added now: the page runs, and the Draft is neither saving nor sending.
  const adding = () => mounted.current && !pageStopped.current && !busy.current;
  // Files become Attachments, and images placed inline go at the page's selection, or at `at`, as
  // one edit in the page; native code then imports their bytes.
  const addFiles = (
    files: readonly PickedFile[],
    inline: boolean,
    at?: Readonly<{ revision: number; offset: number }>,
  ) => {
    // A pasted image has no name of its own, as in the current composer.
    const imports = files.map((picked) => {
      const file =
        picked.name === ''
          ? { ...picked, name: t('drafts.assets.pastedImage') }
          : picked;
      return { file, asset: store.prepare(file) };
    });
    for (const { asset } of imports) {
      known.current.set(asset.id, asset);
    }
    const inlined = imports.filter(
      ({ file }) => inline && file.type.startsWith('image/'),
    );
    if (imports.length > 0) {
      run({
        type: 'add',
        images: inlined.map(({ asset }) => asset),
        attachments: imports
          .filter((each) => !inlined.includes(each))
          .map(({ asset }) => asset),
        ...(at === undefined ? {} : { at }),
      });
    }
    for (const { asset, file } of imports) {
      void store.importAsset(asset, file.source, { keep: true });
    }
  };
  // Files the person chose, placed inline at `at` while the body is the one they were chosen in.
  const add = async (
    from: PickSource,
    inline: boolean,
    at?: Readonly<{ revision: number; offset: number }>,
  ) => {
    addFiles(
      await store.pick(
        from,
        () =>
          adding() &&
          (at === undefined || at.revision === bodyRevision.current),
      ),
      inline,
      at,
    );
  };
  // Remove and Cancel already queued when Save Draft or Send starts leave the frozen version alone.
  const removeAsset = (id: string) => {
    if (busy.current) {
      return;
    }
    void store.cancelImport(id, { removed: true });
    run({ type: 'remove', id });
  };
  // Verified thumbnails of the body's images, which the image rows read and read again on
  // Try again or when storage becomes available. A page that loads later receives all of them.
  const previews = useRef(new Map<string, string>());
  const showPreview = useCallback(
    (id: string, uri: string | null) => {
      if (uri === null) {
        previews.current.delete(id);
      } else {
        previews.current.set(id, uri);
      }
      if (pageNow.current !== undefined) {
        run({ type: 'previews', previews: { [id]: uri } });
      }
    },
    [run],
  );
  const ready = pageState !== undefined;
  // Saving or sending, which pauses the editor's own controls.
  const locked = closing === 'saving' || sending;
  const menus = usePageMenus(draft, pageState, {
    paused: locked,
    busy,
    assisting,
    run,
  });
  const { slash: slashMenu, recipients: recipientMenu } = menus;
  const writingTools = useRef<WritingToolsHandle>(null);
  // An Insert command or writing tool chosen in the menu, which runs once the page reports the edit
  // the choice's replacement made; a page that refused it as stale runs none.
  const slashNext =
    useRef<Readonly<{ revision: number; kind: SlashCommand; start: number }>>(
      undefined,
    );
  // Choosing a block removes the query and sets the caret's block as one edit in the page, so one
  // Undo restores the text as typed. An Insert command or writing tool removes the query and then
  // runs as from the format bar.
  const chooseSlash = (kind?: SlashCommand) => {
    const reported = pageNow.current;
    const body = textOf(authored.current.body);
    const choice = reported && slashMenu.choice(body, reported.selection, kind);
    if (
      !mounted.current ||
      busy.current ||
      reported === undefined ||
      reported.revision !== bodyRevision.current ||
      // The page's report could not tell this replacement from another.
      replacing.current ||
      choice === undefined
    ) {
      return;
    }
    slashMenu.close();
    const result = slashEdit(body, choice);
    run({
      type: 'replace',
      revision: reported.revision,
      document: withText(authored.current.body, result.document),
      selection: result.selection ?? {
        start: choice.query.start,
        end: choice.query.start,
      },
    });
    slashNext.current = {
      revision: reported.revision,
      kind: choice.kind,
      start: choice.query.start,
    };
  };
  // The field that takes keyboard focus when the Draft opens: To until it has a recipient, then
  // the page body, so a reply is typed at once, as in the current composer (#3734, #3878).
  const addressing =
    opening.to.length + opening.cc.length + opening.bcc.length === 0;
  useEffect(() => {
    if (!ready) {
      return;
    }
    if (previews.current.size > 0) {
      run({
        type: 'previews',
        previews: Object.fromEntries(previews.current),
      });
    }
    if (!addressing) {
      // AppKit sends typed keys to the window's first responder, so the web view takes it before
      // the page focuses its body.
      view.current?.requestFocus();
      run({ type: 'focus' });
    }
  }, [addressing, ready, run]);
  const capture = (
    request: CaptureRequest,
    target?: TranslationLanguage,
    whole = false,
  ) => {
    setOpen(undefined);
    const reported = pageNow.current;
    if (
      !mounted.current ||
      busy.current ||
      !assistanceEnabled() ||
      reported === undefined ||
      reported.table === true ||
      // The selection must describe the body this editor holds.
      reported.revision !== bodyRevision.current
    ) {
      return;
    }
    captureGeneration.current += 1;
    const next = {
      ...(request.purpose === 'generate'
        ? capturePrompt(authored.current, reported.selection, request.prompt)
        : captureDraftText(
            request.purpose,
            authored.current,
            whole ? wholeBody(authored.current.body) : reported.selection,
          )),
      whole,
      id: captureGeneration.current,
      profile,
      target,
    };
    captureNow.current = next;
    setCaptured(next);
    setDropped(undefined);
  };
  const afterSlash = (replaced: number | undefined) => {
    const pending = slashNext.current;
    slashNext.current = undefined;
    if (
      pending !== undefined &&
      pending.revision === replaced &&
      !busy.current
    ) {
      runSlash(pending.kind, {
        add: (source, inline) =>
          void add(
            source,
            inline,
            inline
              ? { revision: bodyRevision.current, offset: pending.start }
              : undefined,
          ),
        generate: () => writingTools.current?.openPrompt(),
        translate: () => writingTools.current?.openLanguages(),
        capture: (purpose) => {
          capture({ purpose });
        },
      });
    }
  };
  // Replaces exactly the captured text with its reviewed result, in the body revision it was
  // captured from, as one undoable edit in the page.
  const applyCaptured = (replacement: string) => {
    const latest = authored.current;
    const reported = pageNow.current;
    if (
      !mounted.current ||
      busy.current ||
      reported === undefined ||
      reported.revision !== bodyRevision.current ||
      captured === undefined ||
      captureNow.current !== captured ||
      !sameDraftAssistanceSource(captured.draft, latest, captured.purpose)
    ) {
      return;
    }
    forget();
    const result = replaceSelection(
      textOf(latest.body),
      captured.selection,
      draftReplacement(captured.text, replacement),
    );
    run({
      type: 'replace',
      revision: reported.revision,
      document: withText(
        authored.current.body,
        result.document,
        captured.selection,
      ),
      selection: result.selection ?? captured.selection,
    });
  };
  // Applies a Link Editor change to the body revision the page reported, as one undoable edit in
  // the page. A link or selection the page has moved or changed since the editor opened stays as
  // it is.
  const editLink = (link: Link, text: string, href?: string) => {
    const reported = pageNow.current;
    const body = textOf(authored.current.body);
    const current = reported && linkAt(authored.current.body, reported);
    if (
      !mounted.current ||
      busy.current ||
      reported === undefined ||
      reported.revision !== bodyRevision.current ||
      current?.start !== link.start ||
      current.end !== link.end ||
      current.text !== link.text ||
      current.href !== link.href
    ) {
      return;
    }
    const result = setLink(body, link, { text, href });
    run({
      type: 'replace',
      revision: reported.revision,
      document: withText(authored.current.body, result.document),
      selection: result.selection ?? reported.selection,
    });
  };
  // The subject of the template whose insertion waits for the page's report, and the revision it
  // was made from; empty when the Draft already had a Subject.
  const templateSubject =
    useRef<Readonly<{ revision: number; subject: string }>>(undefined);
  // Inserts a template after the selection the page reported, in that body revision, as one
  // undoable edit in the page. Its subject fills only an empty Subject, once the page reports that
  // the insertion made the edit, so a page that refused it as stale changes neither.
  const insertTemplate = (template: MailTemplate) => {
    const reported = pageNow.current;
    if (
      !mounted.current ||
      busy.current ||
      reported === undefined ||
      reported.table === true ||
      reported.revision !== bodyRevision.current ||
      // The page's report could not tell this insertion from another replacement.
      replacing.current
    ) {
      return;
    }
    const latest = authored.current;
    const applied = applyTemplate(
      { ...latest, body: textOf(latest.body), locale: settings.locale },
      reported.selection,
      template,
    );
    const at = reported.selection.end;
    templateSubject.current = {
      revision: reported.revision,
      subject: latest.subject.trim() === '' ? applied.subject : '',
    };
    run({
      type: 'replace',
      revision: reported.revision,
      // Tables after the insertion point stay after the inserted text.
      document: withText(latest.body, applied.edit.document, {
        start: at,
        end: at,
      }),
      selection: applied.edit.selection ?? reported.selection,
    });
  };
  // A choice of Recipient Suggestions whose replacement waits for the page's report, and the
  // revision it was made from.
  const recipientNext = useRef<
    Readonly<{
      revision: number;
      recipient: Recipient;
      inserted: string;
    }>
  >(undefined);
  // Each choice that added its person to To, by the revision its replacement was computed from, so
  // that the page's Undo of that replacement removes the To entry it added and its Redo adds the
  // person again. `applied` while the page shows the choice; `inserted` while its To entry stands.
  const recipientEdits = useRef<
    Array<{
      readonly revision: number;
      readonly recipient: Recipient;
      applied: boolean;
      inserted: boolean;
    }>
  >([]);
  // Choosing a person for the @ replaces it with the greeting, or in written text the name, in the
  // body revision the page reported, as one edit in the page. A person not yet on the Draft joins
  // To once the page reports that edit, so a page that refused it as stale changes neither.
  const chooseRecipient = (recipient: Recipient) => {
    const reported = pageNow.current;
    const latest = authored.current;
    const query =
      reported &&
      recipientMenu.choosable(textOf(latest.body), reported.selection);
    if (
      !mounted.current ||
      busy.current ||
      reported === undefined ||
      reported.revision !== bodyRevision.current ||
      // The page's report could not tell this replacement from another.
      replacing.current ||
      query === undefined
    ) {
      return;
    }
    recipientMenu.close();
    const greeting = recipientMenu.greeting(recipient);
    const name = recipientMenu.name(recipient);
    const result = addBodyRecipient(latest, {
      query,
      recipient,
      greeting,
      name,
    });
    recipientNext.current = {
      revision: reported.revision,
      recipient,
      inserted: onlyQueryIn(latest.body, query) ? greeting : name,
    };
    run({
      type: 'replace',
      revision: reported.revision,
      document: result.draft.body,
      selection: result.selection,
    });
  };
  // Once the page reports a choice's edit, its person joins To unless already on the Draft. The
  // page's Undo of that edit removes the To entry it added, and its Redo adds the person again
  // unless already on the Draft.
  const afterRecipient = (
    next: Readonly<{ replaced?: number; replacements?: readonly number[] }>,
  ) => {
    const pending = recipientNext.current;
    recipientNext.current = undefined;
    if (pending !== undefined && pending.revision === next.replaced) {
      const latest = authored.current;
      const present =
        recipientRole(latest, pending.recipient.address) !== undefined;
      if (!present) {
        change({ ...latest, to: [...latest.to, pending.recipient] });
        recipientEdits.current.push({
          revision: pending.revision,
          recipient: pending.recipient,
          applied: true,
          inserted: true,
        });
      }
      AccessibilityInfo.announceForAccessibility(
        recipientMenu.added(pending.recipient, present, pending.inserted),
      );
      return;
    }
    const { replacements } = next;
    if (replacements === undefined) {
      return;
    }
    // Only the choices this Undo or Redo reverted or restored.
    const changed = recipientEdits.current.filter(
      (edit) => replacements.includes(edit.revision) !== edit.applied,
    );
    for (const edit of changed) {
      const latest = authored.current;
      const { recipient } = edit;
      edit.applied = !edit.applied;
      if (!edit.applied && edit.inserted) {
        edit.inserted = false;
        // Only the entry the choice added, not the same person added again by hand.
        change({
          ...latest,
          to: latest.to.filter((each) => each !== recipient),
        });
      } else if (edit.applied) {
        edit.inserted = recipientRole(latest, recipient.address) === undefined;
        if (edit.inserted) {
          change({ ...latest, to: [...latest.to, recipient] });
        }
      }
    }
  };
  // Thank and Reply's review, which the Reply All it opened shows until Apply or Keep (#3948).
  const [thanking, setThanking] = useThankReview(opening.id);
  // Apply Changes' recipients, by the revision its line's replacement was computed from: the
  // recipients it moves once the page reports that edit, and back with its Undo. `applied` while
  // the page shows the line.
  type ThankEdit = Readonly<{
    revision: number;
    before: Recipients;
    after: Recipients;
    people: Introduced;
  }>;
  const thankNext = useRef<ThankEdit>(undefined);
  const thankEdits = useRef<Array<ThankEdit & { applied: boolean }>>([]);
  // Apply Changes makes the thank-you line the body's first paragraph in the revision the page
  // reported, as one edit in the page; the recipients move once the page reports it, and a page
  // that refused it as stale shows the review again. The review stays while the page is not ready
  // for it, and a change that no longer holds only closes it.
  // fallow-ignore-next-line complexity -- The Thank and Reply suite covers each branch.
  const applyThanks = (apply: (current: Draft) => Draft | undefined) => {
    const reported = pageNow.current;
    const people = thanking;
    if (
      !mounted.current ||
      pageStopped.current ||
      busy.current ||
      reported?.revision !== bodyRevision.current ||
      replacing.current ||
      people === undefined
    ) {
      return;
    }
    setThanking(undefined);
    const latest = authored.current;
    const next = apply(latest);
    if (next === undefined) {
      return;
    }
    // The line and its paragraph break come before the reported selection.
    const added =
      plainText(textOf(next.body)).length -
      plainText(textOf(latest.body)).length;
    thankNext.current = {
      revision: reported.revision,
      before: addressed(latest),
      after: addressed(next),
      people,
    };
    // A selection in a table, whose offsets leave its cells out, becomes a caret at the end of the
    // line, before its paragraph break.
    const { start, end } =
      reported.table === true ? { start: -1, end: -1 } : reported.selection;
    run({
      type: 'replace',
      revision: reported.revision,
      document: next.body,
      selection: { start: start + added, end: end + added },
    });
    // Command-Z reaches the page's history from its body.
    view.current?.requestFocus();
    run({ type: 'focus' });
  };
  // Moves the recipients Apply Changes moved `from` one place `to` the other, each while it is still
  // where Apply Changes or its Undo left it.
  const moveRecipients = (
    from: Recipients,
    to: Recipients,
    people: Introduced,
  ) => {
    const latest = authored.current;
    const next = moved(latest, { from, to, people });
    if (next !== latest) {
      change(next);
    }
  };
  // fallow-ignore-next-line complexity -- The Thank and Reply suite covers each branch.
  const afterThanks = (
    next: Readonly<{ replaced?: number; replacements?: readonly number[] }>,
  ) => {
    const pending = thankNext.current;
    thankNext.current = undefined;
    if (pending !== undefined && pending.revision === next.replaced) {
      moveRecipients(pending.before, pending.after, pending.people);
      thankEdits.current.push({ ...pending, applied: true });
      setThanked(authored.current);
      return;
    }
    if (pending !== undefined) {
      setThanking(pending.people);
    }
    const { replacements } = next;
    // Only the changes this Undo or Redo reverted or restored.
    for (const edit of thankEdits.current.filter(
      (each) =>
        replacements !== undefined &&
        replacements.includes(each.revision) !== each.applied,
    )) {
      edit.applied = !edit.applied;
      if (edit.applied) {
        moveRecipients(edit.before, edit.after, edit.people);
      } else {
        moveRecipients(edit.after, edit.before, edit.people);
      }
    }
  };
  // The menus read the page's edit report as typing; an edit this editor's replacement made, such
  // as a template, a link or a recipient choice, is not, even when it inserts a / or @.
  const reportedEdit = (
    replaced: number | undefined,
    ...[previous, next]: Parameters<typeof menus.reported>
  ) => {
    if (replaced === undefined) {
      menus.reported(previous, next);
    } else {
      menus.close();
    }
  };
  // fallow-ignore-start code-duplication -- Each host keeps its own page composer; iPhone and iPad repeat this Undo and Redo of a template’s Subject.
  // Each template that filled an empty Subject, by the revision its insertion was computed from, so
  // that the page's Undo of that insertion clears the Subject it gave and its Redo gives it again;
  // a Subject edited by hand since stays as it is. `applied` while the page shows the insertion.
  const templateEdits = useRef<
    Array<{
      readonly revision: number;
      readonly subject: string;
      applied: boolean;
    }>
  >([]);
  const afterTemplate = (
    next: Readonly<{ replaced?: number; replacements?: readonly number[] }>,
  ) => {
    const filled = templateSubject.current;
    templateSubject.current = undefined;
    // A Subject typed or cleared meanwhile stays as it is.
    if (filled !== undefined && filled.revision === next.replaced) {
      if (filled.subject !== '' && authored.current.subject.trim() === '') {
        change({ ...authored.current, subject: filled.subject });
        templateEdits.current.push({ ...filled, applied: true });
      }
      return;
    }
    const { replacements } = next;
    // Only the insertions this Undo or Redo reverted or restored.
    for (const edit of templateEdits.current.filter(
      (each) =>
        replacements !== undefined &&
        replacements.includes(each.revision) !== each.applied,
    )) {
      const latest = authored.current;
      edit.applied = !edit.applied;
      if (!edit.applied && latest.subject === edit.subject) {
        change({ ...latest, subject: '' });
      } else if (edit.applied && latest.subject.trim() === '') {
        change({ ...latest, subject: edit.subject });
      }
    }
  };
  // A Subject edited by hand is the person's: no later Undo or Redo of a template changes it.
  const changeFields = (next: Draft) => {
    const previous = authored.current;
    if (next.subject !== previous.subject) {
      templateEdits.current = [];
    }
    // A person removed or moved by hand stays where the person put them.
    const touched = (address: string) =>
      recipientRole(previous, address) !== recipientRole(next, address);
    thankEdits.current = thankEdits.current.map((edit) => ({
      ...edit,
      before: without(edit.before, touched),
      after: without(edit.after, touched),
    }));
    change(next);
  };
  // fallow-ignore-end code-duplication
  // The page's requests other than edit reports.
  const request = (message: Exclude<PageMessage, { type: 'update' }>) => {
    if (message.type === 'paste') {
      // A paste carrying files, which native code reads from the pasteboard.
      void add('paste', true);
    } else if (message.type === 'drop') {
      // Files dropped on the page, which native code reads from the drag pasteboard, are attached,
      // as files dropped on the current composer are.
      void add('drop', false);
    } else if (message.type === 'height') {
      setPageHeight(message.height);
    } else if (message.key === 'Escape') {
      // With no menu open, Escape in the body stops a running Writing tools request as its Cancel
      // does; the body losing focus does not.
      if (assistingNow.current && !menus.shown && message.left !== true) {
        forget();
      }
      menus.close();
    } else if (recipientMenu.shown === undefined) {
      // The keys the page hands over while the Slash Command Menu or Recipient Suggestions show.
      slashMenu.press(
        message.key,
        {
          document: textOf(authored.current.body),
          at: pageNow.current?.selection ?? { start: 0, end: 0 },
        },
        () => {
          chooseSlash();
        },
      );
    } else {
      recipientMenu.press(message.key, chooseRecipient);
    }
  };
  // The page loads once with the opened body; later edits never reload it.
  // oxlint-disable-next-line react/hook-use-state -- The mounted page keeps its original source.
  const [source] = useState(() => ({ html: page }));
  // oxlint-disable-next-line react/hook-use-state -- Injected once, before the page's script.
  const [injected] = useState(
    () =>
      `${pageTypingProbe()}window.draftEditor = ${JSON.stringify({ document: opening.body, attachments: opening.attachments ?? [], label: t('drafts.body') })}; ${pageStyle(opening.signature !== undefined)} ${sendKey} true;`,
  );
  // A signature added or removed restyles the page's body once it is ready.
  const signedPage = draft.signature !== undefined;
  const styled = useRef(opening.signature !== undefined);
  useEffect(() => {
    if (ready && styled.current !== signedPage) {
      styled.current = signedPage;
      view.current?.injectJavaScript(`${pageStyle(signedPage)} true;`);
    }
  }, [ready, signedPage]);
  // Entries still being typed become recipients; an invalid one keeps the Draft here.
  const finishEntries = () => {
    let finished = authored.current;
    for (const field of ['to', 'cc', 'bcc'] as const) {
      finished = addRecipients(finished, {
        field,
        text: entryOf(finished, field),
        all: true,
      }).draft;
    }
    authored.current = finished;
    setDraft(finished);
    return finished.entries === undefined;
  };
  // Runs one Save, Don't Save, Send or Expand; `finish` resolves whether the editor may close,
  // which `done` then does. One that fails without explaining why offers to try saving again.
  const finishing = async (finish: () => Promise<boolean>, done = onClose) => {
    if (busy.current) {
      return false;
    }
    busy.current = true;
    asked.current = false;
    // fallow-ignore-start code-duplication -- Each host keeps its own page composer; iPhone and iPad repeat this freeze.
    setOpen(undefined);
    setClosing('saving');
    let closed = false;
    try {
      // A WebKit edit may still be queued when a native control is pressed. Freeze the page and
      // receive its final document before storing or admitting exactly that version. Without a
      // view, or without its answer in time, the finish fails and editing resumes.
      const pageReady =
        pageStopped.current ||
        pageNow.current === undefined ||
        (view.current !== null &&
          (await frozenPage((answer) => {
            paused.current = answer;
          }, run)));
      paused.current = undefined;
      closed = pageReady && (await finish());
      // fallow-ignore-end code-duplication
    } catch {
      // An unexpected storage rejection keeps the composer open and retryable too.
    }
    if (closed) {
      await closeRecord(authored.current.id);
    }
    paused.current = undefined;
    busy.current = false;
    if (!mounted.current) {
      store.release(rebind);
    }
    setSending(false);
    setCheck(undefined);
    answerLeave(closed);
    if (!closed) {
      run({ type: 'editable', editable: true });
      // A question keeps focus until answered; a refused finish returns it to the blurred body.
      if (!asked.current) {
        run({ type: 'focus' });
      }
    }
    if (closed && mounted.current) {
      mounted.current = false;
      done();
    } else if (!closed) {
      setClosing((current) => (current === 'saving' ? 'blocked' : current));
    }
    return closed;
  };
  // False when the store declines this version, as one moving into another Mail Profile: it stays
  // unstored, so the editor and its recovery record stay open.
  const storeAndSave = async () => {
    if (authored.current !== stored.current) {
      if (store.declines(authored.current, stored.current)) {
        return false;
      }
      void store.update(authored.current, stored.current, rebind);
      stored.current = authored.current;
      unsaved.current = true;
    }
    const saved = await store.save();
    if (saved) {
      unsaved.current = false;
    }
    return saved;
  };
  // Stores this editor's version, then saves it and closes, or runs `done` in place of closing; a
  // Draft that changed elsewhere since it was opened becomes a conflicting copy.
  const saveDraft = (done?: () => void) =>
    finishing(async () => {
      if (!finishEntries()) {
        setClosing('recipients');
        return false;
      }
      return storeAndSave();
    }, done);
  // Leaving for another destination asks the same question first.
  const navigation = useComposerNavigation();
  // AppKit hands keyboard focus back to the page, which blurred its body while paused; an
  // unfocused page passes typing on to the WebView's host instead of the body (#1217).
  const keepEditing = () => {
    run({ type: 'editable', editable: true });
    run({ type: 'focus' });
    setOpen(undefined);
  };
  // Expand saves this editor's version as Save does, then moves the Draft into its own window.
  const expand = () =>
    finishing(storeAndSave, () => {
      onExpand?.(authored.current.id);
    });
  // Saves the Draft as Save does, keeping the editor open, then stores its reminder at `dueAt`.
  const remind = (dueAt: number, timeZone: string) => {
    if (draftReminder.removing.current) {
      return;
    }
    void finishing(async () => {
      if (!finishEntries()) {
        setClosing('recipients');
        return false;
      }
      await draftReminder.remind(dueAt, timeZone, async () =>
        (await storeAndSave()) ? authored.current.id : undefined,
      );
      setClosing(undefined);
      return false;
    });
  };
  // Waits for no pending Save, Send or reminder change, so the reminder stored is the one shown.
  const removeReminder = () => {
    if (!busy.current) {
      void draftReminder.remove();
    }
  };
  // fallow-ignore-start code-duplication -- Each host keeps its own page composer; iPhone and iPad repeat this Discard.
  // Any failure, including a stopped page or a storage rejection, offers to try discarding again.
  const deleteDraft = async () => {
    const deleted = await finishing(() => removeDraft(false));
    if (!deleted) {
      setClosing((current) =>
        current === 'blocked' ? 'discard-blocked' : current,
      );
    }
    return deleted;
  };
  // fallow-ignore-end code-duplication
  // Stores and admits the Draft as this editor shows it to the Outbox, then closes; a refusal
  // keeps it open. Send Now gives a `delay` of 0, with no Undo Send Window. A frozen version whose
  // files are not exactly `expected`, the ones a question said would be sent, stays open to ask
  // again.
  const send = (delay?: number, expected?: ReadonlySet<string>) =>
    finishing(async () => {
      if (!finishEntries()) {
        setClosing(undefined);
        setRefused('entries');
        return false;
      }
      const files = new Set(assetsOf(authored.current).map(({ id }) => id));
      if (
        expected !== undefined &&
        (files.size !== expected.size ||
          [...files].some((id) => !expected.has(id)))
      ) {
        setClosing(undefined);
        return false;
      }
      forget();
      setSending(true);
      const shown = authored.current;
      const kept = !store.declines(shown, stored.current);
      if (shown !== stored.current && kept) {
        void store.update(shown, stored.current, rebind);
        stored.current = authored.current;
        unsaved.current = true;
      }
      const cleanup = reminderCleanup();
      const refusal = await outbox.send(
        () => ({
          ...shown,
          id: cleanup.target(),
          ...(authored.current.conflict ? { conflict: true as const } : {}),
        }),
        setCheck,
        delay,
      );
      cleanup.forget();
      if (refusal === undefined) {
        return true;
      }
      // A refused Send still stored the version shown, unless the store declined it; Close asks
      // only if saving it failed.
      if ((await store.save()) && kept) {
        unsaved.current = false;
        journalNow();
      }
      setClosing(undefined);
      setRefused(refusal);
      return false;
    });
  // Close asks to save changes, including ones a failed Save left unsaved; an empty Draft is
  // removed and an unchanged one closes.
  const close = async () => {
    if (busy.current) {
      return false;
    }
    return finishing(async () => {
      if (isEmptyDraft(authored.current) && isEmptyDraft(stored.current)) {
        return removeDraft(true);
      }
      // Another window's failed save leaves this editor's untouched Draft alone. A New Message
      // window asks even then, as its Save Draft returns the Draft to its Inbox window.
      if (
        authored.current === stored.current &&
        !unsaved.current &&
        !offersReturnRef.current
      ) {
        return true;
      }
      setClosing(undefined);
      setOpen('save');
      asked.current = true;
      return false;
    });
  };
  useLeaveGuard(async () => {
    if (await close()) {
      return true;
    }
    // Only an open question can still answer; a refused Close leaves at once.
    if (!asked.current || busy.current || !mounted.current) {
      return false;
    }
    // oxlint-disable-next-line promise/avoid-new -- Navigation waits for Save, Delete or dismissal.
    return new Promise<boolean>((resolve) => {
      leaving.current = resolve;
    });
  });
  useEffect(() => {
    if (open !== 'save' && !busy.current) {
      answerLeave(false);
    }
  }, [answerLeave, open]);
  // Close asks in a sheet on this editor's window; Command-W, the window's close button and Quit
  // ask the same question before closing.
  const tryAgain = useCloseQuestion({
    root,
    offersReturnRef,
    asking: open === 'save',
    alive: () => mounted.current,
    returnTo,
    onOpenDraft,
    authored,
    save: saveDraft,
    discard: () => {
      void deleteDraft();
    },
    leave: () => navigation.leave(),
    cancel: keepEditing,
    onClose,
  });
  useEffect(() => {
    if (open === 'save') {
      run({ type: 'editable', editable: false });
    } else if (!busy.current) {
      run({ type: 'editable', editable: true });
    }
  }, [open, run]);
  const title = clip(draft.subject) || t('drafts.newMessage');
  const titleLabel =
    title.length < draft.subject.length
      ? t('drafts.titleShortened', { title })
      : title;
  // Quoted correspondence and its images stay as the Draft has them, shown only as text.
  const { quoted: _quoted, ...owned } = draft;
  // Controls appear once the page reports that it is ready for commands.
  const shown = stopped || closing === 'saving' ? undefined : pageState;
  usePageIndentMenu(bodyID, shown, run);
  const editable = closing !== 'saving' && !sending;
  const sized = pageLayout(draft, pageHeight, signatureHeight);
  const sender = (
    <SendingMailbox
      draft={draft}
      editable={editable}
      onChange={(mailbox) => {
        // fallow-ignore-start code-duplication -- Each host keeps its own page composer; iPhone and iPad repeat this From change.
        // One edit changes From and the signature that follows it.
        const before = authored.current;
        const next = withSignedSender(before, mailbox);
        if (next === before) {
          return;
        }
        change(next);
        // The banner's choice, or the warning when the signature cannot be read and the Draft has
        // none.
        setSignatureOffered(signatureOffer(next, mailbox));
        if (
          next.signature !== undefined &&
          next.signature !== before.signature
        ) {
          AccessibilityInfo.announceForAccessibilityWithOptions(
            t('drafts.signature.changed', { address: mailbox.address }),
            { queue: true },
          );
        }
        // fallow-ignore-end code-duplication
      }}
    />
  );
  // Discard asks first, from the actions menu and the Command Palette alike.
  const askDiscard = () => {
    if (!busy.current) {
      setClosing('discard');
    }
  };
  const actions = (
    <ComposerActions
      disabled={closing === 'saving'}
      onDiscard={askDiscard}
    />
  );
  // Send and Send Now first ask to leave out the files that were not added, as the current
  // composer does. The page removes their uses in the body and Attachments, each as an edit, before
  // Send's freeze; quoted images, which the page does not hold, are removed here. Their retry
  // copies go once no Draft lists them, so a removal the page never applies keeps its copy.
  const leftOut = useLeftOutFiles(root, getDraft);
  const sendAsking = (delay?: number) =>
    leftOut(async (ids) => {
      if (!mounted.current || busy.current) {
        return;
      }
      if (ids.length === 0) {
        await send(delay);
        return;
      }
      // A page that stopped meanwhile can't freeze or remove anything; its notice says to reopen.
      if (pageStopped.current) {
        return;
      }
      const expected = new Set(
        assetsOf(authored.current)
          .map(({ id }) => id)
          .filter((id) => !ids.includes(id)),
      );
      for (const id of ids) {
        run({ type: 'remove', id });
      }
      const { quoted } = authored.current;
      if (quoted !== undefined) {
        change({
          ...authored.current,
          quoted: ids.reduce(withoutImage, quoted),
        });
      }
      await send(delay, expected);
    });
  // Imports running now; while one is, Send waits and names its file.
  const imports = useSyncExternalStore(store.subscribe, store.getImports);
  const waiting = addingAsset(draft, imports)?.name;
  // Why Send is unavailable, as in the current composer.
  const blocked = useSendBlocked(draft, imports);
  const sendButton = (
    <SendMenu
      below={renderToolbar !== undefined}
      disabled={closing === 'saving'}
      sendable={blocked === undefined}
      waiting={waiting}
      reminder={draftReminder.reminder}
      onSend={() => {
        void sendAsking();
      }}
      onSendNow={() => {
        void sendAsking(0);
      }}
      onRemind={remind}
    />
  );
  return (
    <View
      ref={root}
      collapsable={false}
      // Files dropped anywhere on the composer are attached, as in the current composer; the page
      // takes the drops on it itself.
      draggedTypes={['fileUrl']}
      onDrop={({ nativeEvent }) => {
        if (adding() && pageNow.current !== undefined) {
          addFiles(
            transferred(
              t('drafts.assets.pastedImage'),
              nativeEvent.dataTransfer,
            ),
            false,
          );
        }
      }}
      style={[s.fill, { backgroundColor: colors.surfaceContent }]}>
      {/* The palette offers each Draft control while it is available, with the same handler. */}
      <RegisterCommands
        offer={() =>
          draftCommands(
            t,
            { id: draft.id, subject: draft.subject },
            {
              send: offered(
                closing !== 'saving' && blocked === undefined,
                () => {
                  void sendAsking();
                },
              ),
              attach: offered(shown !== undefined, () => {
                void add('files', false);
              }),
              copies: offered(!(locked || copiesShown(draft)), () => {
                change({ ...authored.current, copies: true });
              }),
              discard: offered(closing !== 'saving', askDiscard),
            },
          )
        }
      />
      {renderToolbar === undefined ? (
        <View style={s.header}>
          <ToolbarButton
            disabled={closing === 'saving'}
            icon="xmark"
            label={t('drafts.close')}
            onPress={() => {
              void close();
            }}
          />
          <View
            accessible
            accessibilityLabel={titleLabel}
            accessibilityRole="header"
            style={s.grow}>
            <Text
              numberOfLines={1}
              style={[s.title, { color: colors.textPrimary }]}>
              {title}
            </Text>
          </View>
          {onExpand === undefined ? null : (
            <ToolbarButton
              disabled={closing === 'saving'}
              icon="arrow.up.left.and.arrow.down.right"
              label={t('drafts.expand')}
              onPress={() => {
                void expand();
              }}
            />
          )}
          {actions}
        </View>
      ) : (
        renderToolbar(
          sender,
          <>
            {actions}
            {sendButton}
          </>,
        )
      )}
      <MenuPresence
        open={shown !== undefined}
        origin="top"
        style={styles.controls}>
        {pageState === undefined ? null : (
          <PageFormatBar
            key={profile}
            draft={draft}
            page={pageState}
            run={run}
            getDraft={getDraft}
            onTemplate={insertTemplate}
            onAdd={(from, inline) => {
              void add(from, inline);
            }}
            onCapture={capture}
            onLink={editLink}
            writingTools={writingTools}
          />
        )}
      </MenuPresence>
      {/* The body, files and fields scroll together in a short window. */}
      <ScrollView
        contentContainerStyle={styles.scroll}
        {...slashMenu.viewport}>
        <ComposerNotices
          closing={closing}
          draft={draft}
          refused={refused}
          blocked={blocked}
          waiting={waiting}
          onClose={() => {
            tryAgain();
          }}
          onDiscard={() => {
            void deleteDraft();
          }}
          onKeepEditing={() => {
            setClosing(undefined);
          }}
        />
        <DraftReminder
          reminder={draftReminder.reminder}
          failed={draftReminder.failed}
          disabled={closing === 'saving'}
          onRemind={remind}
          onRemove={removeReminder}
        />
        {stopped ? (
          <Notice
            alert
            style={[s.notice, { color: colors.textPrimary }]}>
            {t('drafts.evaluation.stopped')}
          </Notice>
        ) : null}
        {captured === undefined ? null : (
          <View style={reviewStyle(captured.purpose)}>
            <CapturedAssistance
              key={captured.id}
              captured={captured}
              assistance={assistance}
              translation={translation}
              onApply={applyCaptured}
              onClose={forget}
              onState={(state) => {
                assistingNow.current = state === 'generating';
                setAssisting(assistingNow.current);
                pendingNow.current =
                  state === 'generating' || state === 'ready'
                    ? captured.id
                    : undefined;
              }}
            />
          </View>
        )}
        <PageDroppedAssistance
          dropped={dropped}
          body={draft.body}
          page={pageState}
          onRewrite={(tool) => {
            // The page may have reported a body without text before the button disabled.
            if (rewritableIn(authored.current.body, pageNow.current)) {
              capture({ purpose: tool });
            }
          }}
          onClose={() => {
            setDropped(undefined);
          }}
        />
        <ThankReview
          draft={draft}
          people={thanking}
          disabled={locked}
          applicable={shown !== undefined}
          onApply={applyThanks}
          onKeep={() => {
            setThanking(undefined);
          }}
        />
        {/* The web view reports its frame inside its own wrapper, so the body measures its place in
        the scrolling area here, for the Slash Command Menu. */}
        <View
          style={[styles.body, sized.area]}
          onLayout={({ nativeEvent }) => {
            slashMenu.placeBody(nativeEvent.layout);
            recipientMenu.placeBody(nativeEvent.layout);
          }}>
          {stopped ? (
            <View style={s.fill} />
          ) : (
            <View
              style={sized.page}
              testID={bodyID}>
              <WebView
                ref={view}
                allowsInlineMediaPlayback={false}
                allowsLinkPreview={false}
                cacheEnabled={false}
                // An array, as in the message body: a string crashes React Native macOS 0.83.
                dataDetectorTypes={['none']}
                incognito
                injectedJavaScriptBeforeContentLoaded={injected}
                javaScriptCanOpenWindowsAutomatically={false}
                mediaPlaybackRequiresUserAction
                onContentProcessDidTerminate={stop}
                onError={stop}
                onMessage={({ nativeEvent }) => {
                  if (!mounted.current || pageStopped.current) {
                    return;
                  }
                  // fallow-ignore-start code-duplication -- Each host keeps its own page composer; iPhone and iPad repeat this report handling.
                  const message = decodeMessage(nativeEvent.data);
                  // In `Testing` builds, the typing probe's notes are the page's only other messages.
                  if (message === undefined) {
                    recordPageProbe(nativeEvent.data);
                    return;
                  }
                  if (message.type !== 'update') {
                    request(message);
                    return;
                  }
                  // A delayed report of an earlier body revision never replaces a newer one.
                  if (message.revision < (pageNow.current?.revision ?? 0)) {
                    return;
                  }
                  const {
                    document: reported,
                    attachments: attached = [],
                    type: _,
                    frozen,
                    request: freeze,
                    ...next
                  } = message;
                  const flushed =
                    frozen && next.revision === bodyRevision.current;
                  const was = pageNow.current?.selection;
                  menus.moved(was, next, reported !== undefined);
                  pageNow.current = next;
                  setPageState(next);
                  if (reported === undefined || flushed) {
                    if (freeze !== undefined) {
                      paused.current?.(freeze);
                    }
                    return;
                  }
                  bodyRevision.current = next.revision;
                  replacing.current = false;
                  const previous = authored.current;
                  const { body, attachments } = knownAssets(known.current, {
                    document: reported,
                    attachments: attached,
                  });
                  // Adding an attachment reports the body unchanged.
                  retire(!sameContent({ ...previous, body }, previous));
                  change(
                    {
                      ...previous,
                      body,
                      ...(attachments.length === 0 &&
                      previous.attachments === undefined
                        ? {}
                        : { attachments }),
                    },
                    frozen,
                  );
                  reportedEdit(
                    next.replaced,
                    { body: textOf(previous.body), selection: was },
                    { ...next, body: textOf(body) },
                  );
                  afterSlash(next.replaced);
                  afterTemplate(next);
                  afterRecipient(next);
                  afterThanks(next);
                  if (freeze !== undefined) {
                    paused.current?.(freeze);
                  }
                }}
                // Only the page itself loads; every navigation it could start is cancelled.
                onShouldStartLoadWithRequest={({ url, navigationType }) =>
                  url === 'about:blank' && navigationType === 'other'
                }
                pointerEvents={closing === 'saving' ? 'none' : 'auto'}
                originWhitelist={['*']}
                setSupportMultipleWindows={false}
                source={source}
                style={[
                  styles.page,
                  { backgroundColor: colors.surfaceContent },
                ]}
                // fallow-ignore-end code-duplication
              />
            </View>
          )}
          <View
            onLayout={({ nativeEvent }) => {
              setSignatureHeight(nativeEvent.layout.height);
            }}>
            <DraftSignature
              draft={draft}
              getDraft={getDraft}
              offered={signatureOffered}
              editable={editable}
              onChange={(next) => {
                change(next);
              }}
              onMove={ignore}
              onSettle={() => {
                // A banner choice queued behind Save or Send changed nothing.
                if (!refuses()) {
                  setSignatureOffered(undefined);
                }
              }}
              onBack={() => {
                // The signature's text view keeps the window's first responder until the web view
                // takes it.
                view.current?.requestFocus();
                run({ type: 'focus' });
              }}
              testID={bodyID.replace('composer-body', 'page-signature')}
              arrows
            />
          </View>
        </View>
        <BodySlashMenu
          shown={slashMenu.shown}
          titleOf={slashMenu.titleOf}
          labelOf={slashMenu.labelOf}
          onChoose={chooseSlash}
        />
        <BodyRecipientMenu
          shown={recipientMenu.shown}
          onAccept={chooseRecipient}
        />
        <QuotedText quoted={draft.quoted} />
        <DraftAssets
          check={check}
          draft={owned}
          editable={shown !== undefined}
          onCancel={(id) => {
            if (!busy.current) {
              void store.cancelImport(id);
            }
          }}
          onConvert={(id) => {
            run({ type: 'convert', id });
          }}
          onPreview={showPreview}
          onRemove={removeAsset}
          onResize={(id, width) => {
            run({ type: 'resize', id, width: width ?? null });
          }}
        />
        <ThankedToast
          draft={draft}
          applied={thanked}
          onUndo={() => {
            // Only while the Draft is still the one Apply Changes made, so a later edit stays.
            if (authored.current === thanked) {
              run({ type: 'undo', revision: bodyRevision.current });
            }
          }}
        />
        <DraftFields
          draft={draft}
          getDraft={getDraft}
          focusTo={addressing}
          required={blocked === 'recipients'}
          editable={editable}
          onChange={changeFields}
          onCaretMove={() => {
            setOpen(undefined);
          }}
        />
      </ScrollView>
      {renderToolbar === undefined ? (
        <View style={[s.actions, { borderTopColor: colors.separator }]}>
          {sender}
          <View style={s.grow} />
          {sendButton}
        </View>
      ) : null}
    </View>
  );
}

// A Draft that is not available yet, or never was, stays with the current composer's own views.
// Once open, the editor keeps its unsaved version even if the Draft is removed elsewhere, so
// Save can still keep it as a copy.
function EvaluationComposer({
  page,
  id,
  recovered,
  onRebind,
  ...props
}: ComposerProps & Readonly<{ page: string }>) {
  const state = useDrafts();
  const draft = draftOf(state, id);
  // The editor stays mounted when it moves to its own copy, and remounts for another Draft. A
  // change of Product Account leaves the Drafts no longer ready and retires it for good.
  const [editor, setEditor] = useState({
    key: id,
    followed: id,
    opened: draft,
  });
  if (editor.followed !== id) {
    setEditor({ key: id, followed: id, opened: draft });
  } else if (state.kind !== 'ready' && editor.opened !== undefined) {
    setEditor({ ...editor, opened: undefined });
  } else if (editor.opened === undefined && draft !== undefined) {
    setEditor({ ...editor, opened: draft });
  }
  const rebind = useCallback(
    (copy: string) => {
      setEditor((current) => ({ ...current, followed: copy }));
      onRebind(copy);
    },
    [onRebind],
  );
  const opened = editor.followed === id ? editor.opened : draft;
  const restoring =
    recovered?.version.id === editor.key ? recovered : undefined;
  if (opened === undefined) {
    return (
      <Composer
        id={id}
        onRebind={onRebind}
        {...props}
      />
    );
  }
  return (
    <EvaluationEditor
      key={editor.key}
      page={page}
      initial={restoring?.base ?? opened}
      opening={restoring?.version ?? opened}
      onRebind={rebind}
      {...props}
    />
  );
}

type ComposerProps = ComponentProps<typeof Composer>;

// `registration-draft-editor` builds open Drafts in the Tiptap evaluation editor; every other
// build keeps the current composer.
export function DraftComposer(props: ComposerProps) {
  const draft = draftOf(useDrafts(), props.id);
  const mailboxes = use(AccountContext)?.mailboxes ?? [];
  // The sender the open editor shows, which outlives the Draft's removal elsewhere.
  const [shown, setShown] = useState<string>();
  const sender = mailboxes.find(
    ({ id }) => id === (shown ?? draft?.connection),
  );
  // Assistance for a Draft follows the consent of the Mail Profile that owns its sender.
  return (
    <ProfileMailAssistanceGate
      profile={sender && profileOf(sender.id, mailboxes)}>
      <DraftSenderContext value={setShown}>
        {editorPage === undefined ? (
          <Composer {...props} />
        ) : (
          <EvaluationComposer
            page={editorPage}
            {...props}
          />
        )}
      </DraftSenderContext>
    </ProfileMailAssistanceGate>
  );
}
