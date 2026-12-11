import type {
  Command,
  PageMessage,
} from '@private-email/draft-editor/messages';
import type {
  CapturedDraftText,
  DraftTextPurpose,
  TextTool,
} from '@private-email/mail-core/assistance';
import type {
  Draft,
  PickSource,
  Recipient,
  SlashCommand,
} from '@private-email/mail-core/drafts';
import type { SendRefusal } from '@private-email/mail-core/outbox';
import type {
  Link,
  Selection,
  SemanticDocument,
} from '@private-email/mail-core/semantic-document';
import type { SendReminder } from '@private-email/mail-core/send-reminders';
import type { ComponentProps, ReactNode } from 'react';
import type { ViewInstance } from 'react-native';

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
  canSuggestReply,
  captureDraftText,
  capturePrompt,
  draftReplacement,
  isTextTool,
  sameDraftAssistanceSource,
  slashTools,
  wholeBody,
} from '@private-email/mail-core/assistance';
import {
  addBodyRecipient,
  addingAsset,
  addRecipients,
  applySlashBlock,
  assetsOf,
  assetStates,
  draftOf,
  entryOf,
  isEmptyDraft,
  leftOutQuestion,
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
  displayOf,
  imagesOf,
  replaceSelection,
  setLink,
  textOf,
  withoutImage,
  withText,
} from '@private-email/mail-core/semantic-document';
import { palette, spacing } from '@private-email/mail-core/theme';
import {
  use,
  useCallback,
  useEffect,
  useLayoutEffect,
  useRef,
  useState,
  useSyncExternalStore,
} from 'react';
import {
  AccessibilityInfo,
  Alert as SystemAlert,
  Platform,
  ScrollView,
  StyleSheet,
  Text,
  View,
} from 'react-native';
import { SafeAreaView } from 'react-native-screens/experimental';
import { WebView } from 'react-native-webview';

import type { Closing, Recovered } from './composer.tsx';
import type { Open, PageState } from './evaluation-composer-controls.tsx';

import {
  FormatPanel,
  useGeneratePrompt,
  useLinkEditor,
} from './composer-controls.tsx';
import {
  askLeftOut,
  BodyRecipientPanel,
  CapturedAssistance,
  Composer,
  ComposerLayoutContext,
  ComposerNotices,
  composerStyles,
  DraftAssets,
  DraftReminder,
  finishedEntries,
  isSlashInsert,
  isSlashTool,
  layoutStyles,
  padFieldInset,
  padInset,
  presentationOf,
  QuotedText,
  retires,
  savedOf,
  SendButton,
  SendingMailbox,
  SendKeys,
  sendNowOf,
  slashPickers,
  SlashMenuPanel,
  useBlockedSend,
  useBodyRecipients,
  useFieldsBelowBody,
  useDraftReminder,
  useNoticeCount,
  useNoticesInView,
  useRecoveryJournal,
  useSlashMenu,
  useTemplateItems,
} from './composer.tsx';
import { DroppedAssistance } from './draft-assistance.tsx';
import { DraftSignature } from './draft-signature.tsx';
import {
  PhoneControls,
  phoneControlsInset,
  useRetainedControls,
  PadFormatBar,
  DraftFields,
  EditorHeader,
  PageSignIn,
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
  useDraftStore,
  useDrafts,
  useLeaveGuard,
  useOutbox,
} from './mailbox.tsx';
import { AssistanceContext } from './message-summary.tsx';
import { AccountContext } from './registration-gate.tsx';
import { SendMenu } from './send-reminder.tsx';
import { textStyles, useLargeText, usePalette } from './theme.ts';
import { TranslationContext } from './translation.tsx';

const s = composerStyles;
// A Writing tools card at the page text's inset, as the frames place it.
const reviewInset = StyleSheet.create({
  compact: { paddingHorizontal: 20 },
  regular: { paddingHorizontal: padInset },
});
// The regular composer's minimum body height.
const bodyHeight = 160;
// Where a signed Draft's short page ends on iPhone: its last line at 122pt, then 13pt.
const compactSignedEnd = 135;
// The signature's caret moves, which the current composer follows for its Undo history; the page
// keeps its own.
const ignore = () => undefined;
const styles = StyleSheet.create({
  scroll: { flexGrow: 1 },
  // The body and its signature; over the fields below, for the Slash Command Menu.
  body: { flex: 1, zIndex: 1 },
  signedPage: { flexGrow: 0, flexShrink: 1 },
  page: { flex: 1, backgroundColor: 'transparent' },
  review: { paddingTop: spacing.m },
  // The Slash Command Menu floats over the body, from the caret's line.
  slashLine: {
    position: 'absolute',
    zIndex: 1,
    left: 0,
    right: 0,
    pointerEvents: 'box-none',
  },
  slashMenuBelow: { position: 'absolute', top: '100%', left: 0, right: 0 },
  slashMenuAbove: {
    position: 'absolute',
    left: 0,
    right: 0,
    paddingBottom: spacing.xs,
  },
  notice: { ...textStyles.subheadline, paddingHorizontal: spacing.l },
  // Menus float over the content below or above their control.
  // Over the body, and under the Close question, whose outside tap must reach it first.
  controls: { zIndex: 3 },
  padControls: { zIndex: 1 },
});

// The body as the sheet's frames draw it. In the compact layout the text starts 20pt in, in body's
// 22pt lines at 17pt, and a short body of paragraphs ends its last line 122pt below the page's top,
// so its first line moves up as lines are added until it reaches the top; in the regular layout
// 36.8pt in and 24pt below the format bar, in 25pt lines, as the current composer's body. Both
// draw in the primary text colour, with no space between paragraphs beyond their lines, and the
// caret in the accent fill. Below a signed Draft's last line, the space leaves its signature's
// caption 12pt below it on iPhone and 16pt on iPad, as the S1 frames draw it (#3902).
const pageStyle = (size: 'compact' | 'regular', signed: boolean) =>
  Platform.OS === 'ios'
    ? `document.documentElement.style.cssText = '${size === 'regular' ? `--draft-inset-top: 24px; ${signed ? '--draft-inset-bottom: 10.5px; ' : ''}--draft-inset-x: ${padInset}px; --draft-line-height: calc(25 / 17)` : `--draft-inset-top: 4px; ${signed ? '--draft-inset-bottom: 13px; ' : ''}--draft-inset-x: 20px; --draft-line-height: calc(22 / 17); --draft-display: flex; --draft-end-space: max(0px, calc(100vh - ${signed ? compactSignedEnd : 126}px))`}; --draft-paragraph-gap: 0; --draft-text: light-dark(${palette.light.textPrimary}, ${palette.dark.textPrimary}); --draft-caret: light-dark(${palette.light.accentFill}, ${palette.dark.accentFill})'; document.documentElement.toggleAttribute('data-draft-flush-end', ${signed});`
    : '';

// As in the current composer, a signed Draft's page ends after the last line it reports, down to the
// room its signature leaves, and the space after the signature grows instead; an unsigned page
// fills the body.
const pageLayout = (
  draft: Draft,
  size: 'compact' | 'regular',
  {
    reported,
    signature,
  }: Readonly<{ reported: number | undefined; signature: number }>,
) => {
  if (draft.signature === undefined || reported === undefined) {
    return { area: { minHeight: bodyHeight + signature }, page: s.fill };
  }
  // On iPhone a short body still ends its last line 122pt below the page's top.
  const height =
    size === 'compact' ? Math.max(reported, compactSignedEnd) : reported;
  const minHeight = Math.min(height, bodyHeight);
  return {
    area: { minHeight: minHeight + signature },
    page: [styles.signedPage, { flexBasis: height, minHeight }],
  };
};

type PageKey = Extract<PageMessage, { type: 'key' }>['key'];

// Generate a Draft's prompt, kept above the layouts so an open one outlives a resize between them,
// as in the current composer. On iPhone its sheet opens from the pill the Format panel replaces.
function usePagePrompt({
  assisted,
  profile,
  size,
  open,
  linking,
  hide,
}: Readonly<{
  assisted: boolean;
  profile: string;
  size: 'compact' | 'regular';
  open: Open | undefined;
  linking: boolean;
  hide: () => void;
}>) {
  const prompt = useGeneratePrompt(assisted ? profile : undefined);
  if (prompt.shown && size === 'compact' && open === 'format' && !linking) {
    hide();
  }
  return prompt;
}

// The Slash Command Menu and the Body Recipient Shortcut's Recipient Suggestions, as in the current
// composer: their rows follow the body and selection the page reports, the Slash Command Menu's with
// the Writing tools the page runs, and the page hands them their keys while they show.
function usePageMenus(
  draft: Draft,
  page: PageState | undefined,
  {
    closing,
    sending,
    busy,
    run,
  }: Readonly<{
    closing: Closing | undefined;
    sending: boolean;
    busy: Readonly<{ current: boolean }>;
    run: (command: Command) => void;
  }>,
) {
  const assistance = use(AssistanceContext);
  const translation = use(TranslationContext);
  const selection = page?.selection ?? { start: 0, end: 0 };
  const paused = closing === 'saving' || sending;
  const slash = useSlashMenu(draft, selection, {
    paused,
    pausedNow: busy,
    tools: (body, query) =>
      slashTools(body, query, {
        assistance: assistance !== undefined,
        translation: translation !== undefined,
        reply: canSuggestReply(draft),
      }),
  });
  const recipients = useBodyRecipients(draft, selection, {
    paused,
    pausedNow: busy,
  });
  // fallow-ignore-start code-duplication -- Each host keeps its own page composer; the Mac repeats these menus.
  const ready = page !== undefined;
  // No Matches takes Escape alone, so Return and Tab still edit.
  let handed: boolean | 'escape' =
    recipients.shown === undefined ? false : 'escape';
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
    close,
    // Moving the caret without an edit, or into a table, closes them, as in the current composer; a
    // scroll reports the same selection.
    moved: (
      before: PageState | undefined,
      after: PageState,
      edited: boolean,
    ) => {
      const was = before?.selection;
      if (
        after.table === true ||
        (!edited &&
          (was?.start !== after.selection.start ||
            was.end !== after.selection.end))
      ) {
        close();
      }
    },
    // After the page reports `next` in place of the `previous` body, edited at its selection: a typed
    // / or @ opens its menu, and typing filters or closes it. What was typed includes what it
    // replaced, as in the current composer; an Undo or Redo types nothing.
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
      const before = displayOf(previous.body).text;
      const after = displayOf(next.body).text;
      const at = previous.selection ?? next.selection;
      const inserted = next.restored
        ? ''
        : after.slice(at.start, at.end + after.length - before.length);
      slash.typed(next.body, next.selection, inserted);
      recipients.typed(next.body, next.selection, inserted);
    },
  };
  // fallow-ignore-end code-duplication
}

// A menu under the line the page reports for its query, or over it when only there is room for it,
// staying inside the editor's `viewport` less `reserve` at its bottom, as the current composer
// places it. The editor calls `placeRef` as it scrolls or resizes. `children` draws the menu from
// where it grows, the height it may take, a report of its rows' height and the line's width; `left`
// moves it from the line's leading edge.
function PageMenuAnchor({
  page,
  viewport,
  placeRef,
  reserve,
  left = 0,
  children,
}: {
  readonly page: PageState | undefined;
  readonly viewport: Readonly<{ current: ViewInstance | null }>;
  readonly placeRef: { current: (() => void) | undefined };
  readonly reserve: number;
  readonly left?: number;
  readonly children: (
    place: Readonly<{
      origin: string;
      maxHeight: number | undefined;
      onContentHeight: (height: number) => void;
      width: number | undefined;
    }>,
  ) => ReactNode;
}) {
  const line = useRef<ViewInstance>(null);
  const [rows, setRows] = useState(0);
  const [room, setRoom] =
    useState<
      Readonly<{ below: number; above: number; lift: number; width: number }>
    >();
  const measure = () => {
    const view = viewport.current?.getBoundingClientRect();
    const at = line.current?.getBoundingClientRect();
    if (view !== undefined && at !== undefined) {
      // The lowest the menu may end, and how far over the line's bottom it ends when it opens over
      // the line, staying clear of the reserve. Room is less the menu's padding and margin.
      const floor = view.bottom - reserve;
      const lift = Math.max(at.height, at.bottom - floor);
      setRoom({
        below: floor - at.bottom - 24,
        above: at.bottom - lift - view.top - spacing.s - 24,
        lift,
        width: at.width,
      });
    }
  };
  useEffect(() => {
    placeRef.current = measure;
    return () => {
      placeRef.current = undefined;
    };
  });
  const caret = page?.caret;
  if (caret === undefined) {
    return null;
  }
  const flipped =
    room !== undefined && rows > room.below && room.above > room.below;
  return (
    <View
      ref={line}
      onLayout={measure}
      style={[
        styles.slashLine,
        { top: caret.top, height: caret.bottom - caret.top },
      ]}>
      <View
        style={[
          flipped
            ? [styles.slashMenuAbove, { bottom: room.lift }]
            : styles.slashMenuBelow,
          left !== 0 && { left },
        ]}>
        {children({
          origin: flipped ? 'bottom left' : 'top left',
          maxHeight:
            room === undefined
              ? undefined
              : Math.max(flipped ? room.above : room.below, 0),
          onContentHeight: setRows,
          width: room?.width,
        })}
      </View>
    </View>
  );
}

type MenuPlace = Omit<ComponentProps<typeof PageMenuAnchor>, 'children'>;

// The page's Slash Command Menu under the caret's line.
function PageSlashMenu({
  shown,
  titleOf,
  onChoose,
  ...anchor
}: Pick<ComponentProps<typeof SlashMenuPanel>, 'titleOf' | 'onChoose'> &
  MenuPlace & {
    readonly shown: ComponentProps<typeof SlashMenuPanel>['shown'] | undefined;
  }) {
  const { size } = use(ComposerLayoutContext);
  if (shown === undefined) {
    return null;
  }
  return (
    <PageMenuAnchor
      {...anchor}
      // On iPad the panel keeps the native fields' inset; the page's text starts 16pt in, and the
      // menu 8pt left of it.
      left={size === 'compact' ? 0 : padInset - spacing.s - padFieldInset}>
      {({ origin, maxHeight, onContentHeight }) => (
        <SlashMenuPanel
          shown={shown}
          titleOf={titleOf}
          onChoose={onChoose}
          origin={origin}
          maxHeight={maxHeight}
          onContentHeight={onContentHeight}
        />
      )}
    </PageMenuAnchor>
  );
}

// The page's Recipient Suggestions under the line of their @, whose left edge the page reports.
function PageRecipientMenu({
  shown,
  onAccept,
  ...anchor
}: Pick<ComponentProps<typeof BodyRecipientPanel>, 'onAccept'> &
  MenuPlace & {
    readonly shown:
      | ComponentProps<typeof BodyRecipientPanel>['shown']
      | undefined;
  }) {
  const left = anchor.page?.caret?.left;
  if (shown === undefined || left === undefined) {
    return null;
  }
  return (
    <PageMenuAnchor {...anchor}>
      {(place) => (
        <BodyRecipientPanel
          shown={shown}
          onAccept={onAccept}
          textInset={padInset}
          indent={left - padInset}
          {...place}
        />
      )}
    </PageMenuAnchor>
  );
}

// Whether Close has changes to save or delete, including ones whose save is still pending or failed.
const changed = (shown: Draft, kept: Draft, unsaved: boolean) =>
  !(isEmptyDraft(shown) && isEmptyDraft(kept)) &&
  (unsaved || !sameContent(shown, kept));

// Whether this editor's save is still pending or failed, as last rendered; storage reporting every
// Draft `saved` clears it, as it clears `unsaved`.
function useKeeping(saved: boolean) {
  const [keeping, setKeeping] = useState(false);
  if (saved && keeping) {
    setKeeping(false);
  }
  return [keeping, setKeeping] as const;
}

// The Tiptap evaluation editor for one Draft, in the current composer's layout: the packaged page
// edits the body, and native controls format it, add files and offer writing tools. Nothing is
// saved until the person chooses Save Draft on Close, as in Mail; Delete Draft removes the Draft.
// Unsaved edits are journaled to a composer recovery record, as in the current composer (ADR 0077).
// Send: a tap sends, and a long press opens its menu of Send Now and Remind Me to Send…. Send and
// Send Now, with a `delay` of 0, are unavailable while the Outbox would refuse the Draft, as in the
// current composer, and VoiceOver reads why with Send.
function PageSend({
  draft,
  blocked,
  saving,
  reminder,
  onSend,
  onBlockedPress,
  onRemind,
}: {
  readonly draft: Draft;
  readonly blocked: ReturnType<typeof useBlockedSend>;
  readonly saving: boolean;
  readonly reminder: SendReminder | undefined;
  readonly onSend: (delay?: number) => void;
  readonly onBlockedPress: (() => void) | undefined;
  readonly onRemind: (dueAt: number, timeZone: string) => void;
}) {
  const store = useDraftStore();
  const running = useSyncExternalStore(store.subscribe, store.getImports);
  return (
    <SendMenu
      popover={use(ComposerLayoutContext).size === 'regular'}
      stored={reminder?.dueAt}
      disabled={saving}
      sendNow={sendNowOf(blocked.blocked, saving, addingAsset(draft, running))}
      onSendNow={() => {
        onSend(0);
      }}
      onRemind={onRemind}>
      <SendButton
        disabled={saving || blocked.blocked !== undefined}
        hint={blocked.reason}
        onPress={() => {
          onSend();
        }}
        onBlockedPress={onBlockedPress}
      />
    </SendMenu>
  );
}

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
  const { size } = use(ComposerLayoutContext);
  if (dropped === undefined) {
    return null;
  }
  return (
    <View style={[styles.review, reviewInset[size]]}>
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

function EvaluationEditor({
  page,
  initial,
  opening,
  onClose,
  onRebind,
  expanded = false,
  onExpand,
}: {
  readonly page: string;
  readonly initial: Draft;
  // The version the editor opens on: `initial`, or the unsaved version a composer recovery record
  // kept.
  readonly opening: Draft;
  readonly onClose: () => void;
  readonly onRebind: (id: string) => void;
  readonly expanded?: boolean | undefined;
  readonly onExpand?: (() => void) | undefined;
}) {
  const store = useDraftStore();
  const state = useDrafts();
  const outbox = useOutbox();
  const colors = usePalette();
  const { t, settings } = useLocalization();
  const layout = use(ComposerLayoutContext);
  // At the accessibility text sizes the Authorization Needed banner scrolls among the notices.
  const large = useLargeText();
  // Page messages and field edits can arrive before React commits an earlier edit or a rebind.
  const authored = useRef(opening);
  const getDraft = useCallback(() => authored.current, []);
  // The version the store holds: the Draft as opened, or the version a restored record's edits
  // started from, until Save Draft or Send stores this one.
  const stored = useRef(initial);
  // The stored version as last rendered, which decides whether Close shows its menu.
  const [shownStored, setShownStored] = useState(initial);
  // Whether storage may not hold the stored version yet, because its save is pending or failed.
  // Another Draft's failed save does not make this editor's version unsaved.
  const unsaved = useRef(false);
  const saved = savedOf(state);
  // `unsaved` as last rendered.
  const [keeping, setKeeping] = useKeeping(saved);
  useLayoutEffect(() => {
    if (saved) {
      unsaved.current = false;
    }
  }, [saved]);
  // fallow-ignore-start code-duplication -- Each host keeps its own page composer; the Mac repeats this.
  const [draft, setDraft] = useState(opening);
  useReportDraftSender(draft.connection);
  const draftReminder = useDraftReminder(draft.id, draft.connection);
  // Follows the Draft a Send, Delete Draft or an empty Close removes, to remove its reminder too.
  const reminderCleanup = () =>
    draftReminder.cleanup(() => authored.current.id);
  // Removes the stored Draft, only an empty one when `onlyIfEmpty`, and then its reminder.
  const removeDraft = async (onlyIfEmpty: boolean) => {
    const cleanup = reminderCleanup();
    const removed = await store
      .discard(cleanup.target, { onlyIfEmpty, expected: () => stored.current })
      .finally(cleanup.forget);
    return removed;
  };
  // Undefined until the page reports that it is ready for commands.
  const [pageState, setPageState] = useState<PageState>();
  // Where the page's last line ends, and the signature's height, so a signed Draft's page ends
  // there and its signature follows that line.
  const [pageHeight, setPageHeight] = useState<number>();
  const [signatureHeight, setSignatureHeight] = useState(0);
  const pageNow = useRef<PageState>(undefined);
  // Selection reports may arrive before the body at their revision.
  const bodyRevision = useRef(0);
  // react-native-webview 14 defaults the class's extra props to `undefined`, which makes every
  // prop `never` (react-native-webview#3970); `object` adds none.
  const view = useRef<WebView<object>>(null);
  const pageStopped = useRef(false);
  // fallow-ignore-end code-duplication
  const [open, setOpen] = useState<Open>();
  const hide = useCallback(() => {
    setOpen(undefined);
  }, []);
  // An open Link Editor outlives a resize between the iPad and iPhone layouts. On iPhone its sheet
  // opens from the Format panel.
  const linkEditor = useLinkEditor();
  if (layout.size === 'compact' && linkEditor.shown && open !== 'format') {
    setOpen('format');
  }
  const [closing, setClosing] = useState<Closing>();
  // The connection a From change kept an edited signature for, whose banner offers its own.
  const [offered, setOffered] = useState<string>();
  const [inSignature, setInSignature] = useState(false);
  // Why the last Send left this Draft here.
  const [refused, setRefused] = useState<SendRefusal>();
  // Why Send is unavailable now. The page keeps Send in its header, with no docked reply footer,
  // so To asks for a recipient in every presentation.
  const blocked = useBlockedSend({ shown: draft, draft, docked: false });
  const [noticed, notice] = useNoticeCount();
  const [sending, setSending] = useState(false);
  // Save Draft, Delete Draft and Send each finish before another starts.
  const busy = useRef(false);
  // Answers the running freeze with the request a frozen report names, or false.
  const paused = useRef<((reply: number | false) => void) | undefined>(
    undefined,
  );
  // Answers the open Save question; one question at a time, and none once the editor is gone.
  const asking = useRef<((answer: undefined) => void) | undefined>(undefined);
  const [stopped, setStopped] = useState(false);
  // The editor's visible area, which the Slash Command Menu stays inside.
  // The body's visible area, which bounds the Slash Command Menu, and its placement.
  const viewport = useRef<ViewInstance>(null);
  const placeSlash = useRef<() => void>(undefined);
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
      setShownStored(stored.current);
      onRebindNow.current(id);
    }
  }, []);
  const [closeRecord, journalNow, settleJournal] = useRecoveryJournal(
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
    rebind,
  );
  // Save Drafts in the Inbox can store this editor's version while it stays open.
  useEffect(() => {
    if (saved) {
      settleJournal();
    }
  }, [saved, settleJournal]);
  useLayoutEffect(() => {
    mounted.current = true;
    store.hold(authored.current.id, rebind);
    return () => {
      mounted.current = false;
      paused.current?.(false);
      asking.current?.(undefined);
      if (!busy.current) {
        store.release(rebind);
      }
    };
  }, [rebind, store]);
  // The text tool whose result an edit in the page dropped, until Rewrite Again or Close, and the
  // capture whose request is running or whose result waits to be used.
  const [dropped, setDropped] = useState<TextTool>();
  const pendingNow = useRef<number>(undefined);
  // Body text captured for an explicitly requested translation, rewrite or reply suggestion, until
  // its result is applied or the original kept.
  const profile = use(MailAssistanceProfileContext);
  const [captured, setCaptured] = useState<
    CapturedDraftText & { readonly id: number; readonly profile: string }
  >();
  const captureNow = useRef<typeof captured>(undefined);
  const captureGeneration = useRef(0);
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
  const assistance = use(AssistanceContext);
  const translation = use(TranslationContext);
  const generatePrompt = usePagePrompt({
    assisted: assistance !== undefined,
    profile,
    size: layout.size,
    open,
    linking: linkEditor.shown,
    hide,
  });
  if (
    captured !== undefined &&
    retires(captured, draft, { assistance, translation, profile })
  ) {
    setCaptured(undefined);
  }
  const stop = () => {
    pageStopped.current = true;
    paused.current?.(false);
    pageNow.current = undefined;
    forget();
    setStopped(true);
  };
  // fallow-ignore-start code-duplication -- Each host keeps its own page composer; the Mac repeats this replacement guard.
  // Whether a replacement waits for the page's next body report, which names only its base
  // revision.
  const replacing = useRef(false);
  const run = useCallback((command: Command) => {
    if (mounted.current && !pageStopped.current) {
      replacing.current ||= command.type === 'replace';
      view.current?.injectJavaScript(commandScript(command));
    }
  }, []);
  // fallow-ignore-end code-duplication
  // An edit in this editor only; the store learns of it on Save Draft or Send. The body a frozen
  // report carries, even one that arrives late, leaves a failed finish's notice in place.
  // fallow-ignore-next-line complexity -- The lifecycle and composer suites cover each branch.
  const refuses = () => busy.current && paused.current === undefined;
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
          setShownStored(stored.current);
        }
        return [
          authored.current,
          { ...authored.current, attachments: [...known.current.values()] },
        ];
      }),
    [store],
  );
  // Files the person chose become Attachments, and images placed inline go at the page's
  // selection, as one edit in the page; native code then imports their bytes.
  const add = async (from: PickSource, inline: boolean) => {
    setOpen(undefined);
    const files = await store.pick(
      from,
      () => mounted.current && !pageStopped.current && !busy.current,
    );
    const imports = files.map((file) => ({ file, asset: store.prepare(file) }));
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
      });
    }
    for (const { asset, file } of imports) {
      void store.importAsset(asset, file.source, { keep: true });
    }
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
    // The opened Draft is typed at once, as in the current composer (#3748, #3871).
    run({ type: 'focus' });
  }, [ready, run]);
  // Captures the text a Writing tool acts on, or Generate a Draft's prompt for the caret.
  const capture = (
    request: DraftTextPurpose | Readonly<{ prompt: string }>,
    at?: Selection,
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
      ...(typeof request === 'string'
        ? captureDraftText(request, authored.current, at ?? reported.selection)
        : capturePrompt(authored.current, reported.selection, request.prompt)),
      whole: at !== undefined,
      id: captureGeneration.current,
      profile,
    };
    captureNow.current = next;
    setCaptured(next);
    setDropped(undefined);
    // On iPad a text tool's review takes the whole window, as Expand does.
    if (isTextTool(next.purpose) && !expanded) {
      onExpand?.();
    }
    // The software keyboard would cover the review panel; the page keeps its selection.
    run({ type: 'blur' });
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
  // Inserts a template after the selection the page reported, in that body revision, as one
  // undoable edit in the page. Its subject fills only an empty one, once the page reports that the
  // insertion made the edit, so a page that refused it as stale changes neither.
  const templateSubject =
    useRef<Readonly<{ revision: number; subject: string }>>(undefined);
  const templates = useTemplateItems({
    connection: draft.connection,
    getDraft,
    onInsert: (template) => {
      // fallow-ignore-start code-duplication -- Each host keeps its own page composer; the Mac repeats this insertion.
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
      // Waits for the page's report; a Draft with a Subject keeps it, even one cleared meanwhile.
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
      // fallow-ignore-end code-duplication
    },
  });
  // fallow-ignore-start code-duplication -- Each host keeps its own page composer; the Mac repeats this Undo and Redo of a template’s Subject.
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
    if (next.subject !== authored.current.subject) {
      templateEdits.current = [];
    }
    change(next);
  };
  // fallow-ignore-end code-duplication
  const menus = usePageMenus(draft, pageState, {
    closing,
    sending,
    busy,
    run,
  });
  const { slash: slashMenu, recipients: recipientMenu } = menus;
  // An Insert command's picker or a Writing tool chosen in the menu, which runs once the page
  // reports the edit the choice's replacement made; a page that refused it as stale runs neither.
  const slashNext =
    useRef<Readonly<{ revision: number; run: () => void }>>(undefined);
  const slashNextOf = (kind: SlashCommand) => {
    if (isSlashInsert(kind)) {
      return () => {
        void add(...slashPickers[kind]);
      };
    }
    if (kind === 'generate') {
      return generatePrompt.open;
    }
    if (isSlashTool(kind)) {
      return () => {
        capture(
          kind,
          kind === 'translate' ? wholeBody(authored.current.body) : undefined,
        );
      };
    }
    return undefined;
  };
  // Choosing a block removes the query and sets the caret's block as one edit in the page, so one
  // Undo restores the text as typed. An Insert command removes the query and opens its picker, and
  // a Writing tool removes it and runs as from the format bar.
  const chooseSlash = (kind?: SlashCommand) => {
    const reported = pageNow.current;
    const body = textOf(authored.current.body);
    const choice = reported && slashMenu.choice(body, reported.selection, kind);
    if (
      !mounted.current ||
      busy.current ||
      reported === undefined ||
      reported.revision !== bodyRevision.current ||
      choice === undefined
    ) {
      return;
    }
    slashMenu.close();
    const blockKind =
      isSlashInsert(choice.kind) || isSlashTool(choice.kind)
        ? undefined
        : choice.kind;
    const result =
      blockKind === undefined
        ? replaceSelection(body, choice.query, '')
        : applySlashBlock(body, choice.query, blockKind);
    run({
      type: 'replace',
      revision: reported.revision,
      document: withText(authored.current.body, result.document),
      selection: result.selection ?? {
        start: choice.query.start,
        end: choice.query.start,
      },
    });
    const next = slashNextOf(choice.kind);
    slashNext.current = next && { revision: reported.revision, run: next };
  };
  const afterSlash = (replaced: number | undefined) => {
    const pending = slashNext.current;
    slashNext.current = undefined;
    if (pending !== undefined && pending.revision === replaced) {
      pending.run();
    }
  };
  // The keys the page hands over while the Slash Command Menu shows, but Escape.
  const slashKey = (key: PageKey) => {
    const reported = pageNow.current;
    if (key === 'Enter' || key === 'Tab') {
      chooseSlash();
    } else if (reported !== undefined && slashMenu.moving) {
      slashMenu.move(key, textOf(authored.current.body), reported.selection);
    }
  };
  // fallow-ignore-start code-duplication -- Each host keeps its own page composer; the Mac repeats these recipient choices.
  // A choice of Recipient Suggestions whose replacement waits for the page's report, and the
  // revision it was made from.
  const recipientNext =
    useRef<
      Readonly<{ revision: number; recipient: Recipient; inserted: string }>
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
  // body revision the page reported, as one edit in the page. A person not yet on the Draft joins To
  // once the page reports that edit, so a page that refused it as stale changes neither.
  const chooseRecipient = (recipient: Recipient) => {
    const reported = pageNow.current;
    const latest = authored.current;
    const query =
      reported &&
      recipientMenu.choosable(latest, reported.selection, recipient.address);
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
    const toggled = recipientEdits.current.filter(
      (edit) => replacements.includes(edit.revision) !== edit.applied,
    );
    for (const edit of toggled) {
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
  // fallow-ignore-end code-duplication
  // A hardware keyboard's Up and Down move the highlight; Return and Tab choose it.
  const recipientKey = (key: PageKey) => {
    const reported = pageNow.current;
    if (reported === undefined) {
      return;
    }
    if (key === 'Enter' || key === 'Tab') {
      const highlighted = recipientMenu.highlighted(
        authored.current,
        reported.selection,
      );
      if (highlighted !== undefined) {
        chooseRecipient(highlighted);
      }
    } else if (recipientMenu.moving) {
      recipientMenu.move(key, authored.current, reported.selection);
    }
  };
  // The keys the page hands over while a menu shows; Escape closes it.
  const menuKey = (key: PageKey) => {
    if (key === 'Escape') {
      menus.close();
    } else if (recipientMenu.shown === undefined) {
      slashKey(key);
    } else {
      recipientKey(key);
    }
  };
  // The page's requests other than edit reports: a paste carrying images, which native code reads
  // from the pasteboard, and the menus' keys. iPhone and iPad give native code no access to files
  // dropped on the page.
  const request = (
    message: Exclude<PageMessage, { type: 'update' | 'height' }>,
  ) => {
    if (message.type === 'paste') {
      void add('paste', true);
    } else if (message.type === 'key') {
      menuKey(message.key);
    }
  };
  // The page loads once with the opened body; later edits never reload it.
  // oxlint-disable-next-line react/hook-use-state -- The mounted page keeps its original source.
  const [source] = useState(() => ({ html: page }));
  // oxlint-disable-next-line react/hook-use-state -- Injected once, before the page's script.
  const [injected] = useState(
    () =>
      `window.draftEditor = ${JSON.stringify({ document: opening.body, attachments: opening.attachments ?? [], label: t('drafts.body') })}; ${pageStyle(layout.size, opening.signature !== undefined)} true;`,
  );
  // A resize between the iPad and iPhone layouts, or a signature added or removed, restyles the
  // page's body once it is ready, and has an open menu follow its rewrapped line.
  const signedPage = draft.signature !== undefined;
  const styled = useRef(`${layout.size} ${opening.signature !== undefined}`);
  useEffect(() => {
    const style = `${layout.size} ${signedPage}`;
    if (ready && styled.current !== style) {
      styled.current = style;
      view.current?.injectJavaScript(
        `${pageStyle(layout.size, signedPage)} window.dispatchEvent(new Event('resize')); true;`,
      );
    }
  }, [ready, layout.size, signedPage]);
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
  // Runs one Save Draft, Delete Draft or Send; `finish` resolves whether the editor may close.
  // One that fails without explaining why offers to try saving again.
  const finishing = async (finish: () => Promise<boolean>) => {
    if (busy.current) {
      return false;
    }
    busy.current = true;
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
    } catch {
      // An unexpected storage rejection keeps the composer open and retryable too.
    }
    if (closed) {
      void closeRecord(authored.current.id);
    }
    paused.current = undefined;
    busy.current = false;
    if (!mounted.current) {
      store.release(rebind);
    }
    setSending(false);
    if (!closed) {
      run({ type: 'editable', editable: true });
    }
    if (closed && mounted.current) {
      mounted.current = false;
      onClose();
    } else if (!closed) {
      setClosing((current) => (current === 'saving' ? 'blocked' : current));
    }
    return closed;
  };
  // Stores this editor's version, then saves it; a Draft that changed elsewhere since it was
  // opened becomes a conflicting copy. One the store declines, as one moving into another Mail
  // Profile, stays unstored, so the editor and its recovery record stay open.
  // fallow-ignore-start code-duplication -- Each host keeps its own page composer; the Mac repeats this save.
  const storeAndSave = async () => {
    if (!finishEntries()) {
      setClosing('recipients');
      notice();
      return false;
    }
    if (authored.current !== stored.current) {
      if (store.declines(authored.current, stored.current)) {
        return false;
      }
      void store.update(authored.current, stored.current, rebind);
      stored.current = authored.current;
      setShownStored(stored.current);
      unsaved.current = true;
      setKeeping(true);
    }
    if (!(await store.save())) {
      return false;
    }
    unsaved.current = false;
    return true;
  };
  // fallow-ignore-end code-duplication
  const saveDraft = () => finishing(storeAndSave);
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
  // Saves the Draft as Save Draft does, keeping the editor open, then stores its reminder at
  // `dueAt`.
  const remind = (dueAt: number, timeZone: string) => {
    if (busy.current) {
      return;
    }
    void draftReminder.remind(dueAt, timeZone, async () => {
      let id: string | undefined = undefined;
      await finishing(async () => {
        if (await storeAndSave()) {
          journalNow();
          ({ id } = authored.current);
        }
        setClosing((current) => (current === 'saving' ? undefined : current));
        return false;
      });
      // A page that stopped before acknowledging the freeze reports the reminder as not set, to
      // choose again, rather than offering Save Draft's Try Again.
      setClosing((current) => (current === 'blocked' ? undefined : current));
      return id;
    });
  };
  // Waits for no pending Save Draft, Send or reminder change, so the reminder stored is the one
  // shown.
  // fallow-ignore-start code-duplication -- Each host keeps its own page composer; the Mac repeats this.
  const removeReminder = () => {
    if (!busy.current) {
      void draftReminder.remove();
    }
  };
  // Stores and admits the Draft as this editor shows it to the Outbox, then closes; a refusal
  // keeps it open. Send Now gives a `delay` of 0, with no Undo Send Window. A frozen version whose
  // files are not exactly `expected`, the ones a question said would be sent, stays open to ask
  // again.
  const send = (delay?: number, expected?: ReadonlySet<string>) =>
    finishing(async () => {
      if (!finishEntries()) {
        setClosing(undefined);
        setRefused('entries');
        notice();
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
        setShownStored(stored.current);
        unsaved.current = true;
        setKeeping(true);
      }
      const cleanup = reminderCleanup();
      const refusal = await outbox
        .send(
          () => ({
            ...shown,
            id: cleanup.target(),
            ...(authored.current.conflict ? { conflict: true as const } : {}),
          }),
          undefined,
          delay,
        )
        .finally(cleanup.forget);
      if (refusal === undefined) {
        return true;
      }
      // A refused Send still stored the version shown, unless the store declined it, so its record
      // goes once that is saved.
      if ((await store.save()) && kept) {
        unsaved.current = false;
        setKeeping(false);
        journalNow();
      }
      setClosing(undefined);
      setRefused(refusal);
      notice();
      return false;
    });
  // fallow-ignore-end code-duplication
  // Send, Send Now and Command-Return first ask, once at a time, to leave out the files that were
  // not added, as the current composer does. The page removes their uses in the body and
  // Attachments, each as an edit, before Send's freeze; quoted images, which the page does not
  // hold, are removed here. Files that changed while the question was open leave the Draft open to
  // ask again. Only when nothing else keeps the Draft from sending, so another refusal is told
  // first; a press that arrives before a newly added file disables Send waits.
  const askingLeftOut = useRef(false);
  // fallow-ignore-next-line complexity -- The Send menu suite covers each branch.
  const sendAsking = async (delay?: number) => {
    if (askingLeftOut.current || busy.current) {
      return;
    }
    const latest = authored.current;
    // fallow-ignore-start code-duplication -- Each host keeps its own page composer; the Mac's useLeftOutFiles repeats this.
    const running = store.getImports();
    if (addingAsset(latest, running) !== undefined) {
      return;
    }
    const question =
      outbox.refusal(finishedEntries(latest)) === 'assets'
        ? leftOutQuestion(t, latest, running)
        : undefined;
    // fallow-ignore-end code-duplication
    if (question === undefined) {
      await send(delay);
      return;
    }
    const files = assetStates(latest);
    askingLeftOut.current = true;
    const agreed = await askLeftOut(question);
    askingLeftOut.current = false;
    // A page that stopped meanwhile can't freeze or remove anything; its notice says to reopen.
    if (
      !agreed ||
      !mounted.current ||
      busy.current ||
      pageStopped.current ||
      assetStates(authored.current) !== files
    ) {
      return;
    }
    const expected = new Set(
      assetsOf(authored.current)
        .map(({ id }) => id)
        .filter((id) => !question.ids.includes(id)),
    );
    for (const id of question.ids) {
      run({ type: 'remove', id });
    }
    const { quoted } = authored.current;
    if (quoted !== undefined) {
      change({
        ...authored.current,
        quoted: question.ids.reduce(withoutImage, quoted),
      });
    }
    await send(delay, expected);
  };
  // An empty Draft is removed and an unchanged one closes. Changes, including WebKit edits that
  // arrive while the page freezes, are asked about in a system alert: after Close showed no menu,
  // or before leaving for another destination.
  const close = async () => {
    if (busy.current || asking.current !== undefined) {
      return false;
    }
    let changes = false;
    const closed = await finishing(async () => {
      if (changed(authored.current, stored.current, unsaved.current)) {
        changes = true;
        setClosing(undefined);
        return false;
      }
      return isEmptyDraft(authored.current) && isEmptyDraft(stored.current)
        ? removeDraft(true)
        : true;
    });
    if (!changes) {
      return closed;
    }
    // An editor that went away while the page froze asks nothing.
    if (!mounted.current) {
      return false;
    }
    // oxlint-disable-next-line promise/avoid-new -- Navigation waits for Save, Delete or dismissal.
    const answer = await new Promise<'save' | 'delete' | undefined>(
      (resolve) => {
        asking.current = resolve;
        SystemAlert.alert(
          t('drafts.saveQuestion'),
          t('drafts.saveQuestionDetail'),
          [
            {
              text: t('drafts.deleteDraft'),
              style: 'destructive',
              onPress: () => {
                resolve('delete');
              },
            },
            {
              text: t('drafts.saveDraft'),
              isPreferred: true,
              onPress: () => {
                resolve('save');
              },
            },
            {
              text: t('common.cancel'),
              style: 'cancel',
              onPress: () => {
                resolve(undefined);
              },
            },
          ],
          {
            onDismiss: () => {
              resolve(undefined);
            },
          },
        );
      },
    );
    asking.current = undefined;
    if (answer === undefined || !mounted.current) {
      return false;
    }
    return answer === 'save' ? saveDraft() : deleteDraft();
  };
  // Leaving for another destination asks the same question first.
  useLeaveGuard(close);
  // Quoted correspondence and its images stay as the Draft has them, shown only as text.
  const { quoted: _quoted, ...owned } = draft;
  const controls = {
    draft,
    open,
    run,
    onOpen: setOpen,
    onAdd: (from: PickSource, inline: boolean) => {
      void add(from, inline);
    },
    prompt: generatePrompt,
    templates,
    onCapture: capture,
    onGenerate: (prompt: string) => {
      capture({ prompt });
    },
    onLink: editLink,
    inSignature,
  };
  // Controls appear once the page reports that it is ready for commands.
  const shown = stopped || closing === 'saving' ? undefined : pageState;
  const editable = closing !== 'saving' && !sending;
  const sized = pageLayout(draft, layout.size, {
    reported: pageHeight,
    signature: signatureHeight,
  });
  const phone = layout.size === 'compact' ? shown : undefined;
  // On iPhone the fields follow the body below the fold, and a Send that waits for a recipient
  // scrolls to and focuses the field it waits for, as in the current composer.
  const below = useFieldsBelowBody({
    regular: layout.size === 'regular',
    pillShown: phoneControlsInset(phone, open) > 0,
    // Only the sheet's body sizing reads it, which the page does itself.
    signed: false,
    shown: draft,
    blocked: blocked.blocked,
    saving: closing === 'saving',
  });
  const { onBlockedPress } = below;
  useNoticesInView({
    scrollRef: below.scrollRef,
    closing,
    noticed,
    stopRevealing: below.stopRevealing,
  });
  const retained = useRetainedControls(
    pageState,
    shown !== undefined,
    layout.size,
  );
  return (
    <SafeAreaView
      edges={{ top: true, bottom: true, left: true, right: true }}
      style={[s.fill, { backgroundColor: colors.surfaceContent }]}>
      <SendKeys
        behavior="padding"
        enabled={layout.avoidKeyboard}
        keyboardVerticalOffset={layout.top}
        style={s.fill}
        paused={closing === 'saving'}
        onSend={() => {
          // As a tap on Send: it sends, or while Send is unavailable shows what it waits for, and
          // waits for Close's question.
          if (asking.current !== undefined) {
            return;
          }
          if (blocked.blocked === undefined) {
            void sendAsking();
          } else {
            onBlockedPress?.();
          }
        }}>
        <View style={s.fill}>
          <EditorHeader
            subject={draft.subject}
            presentation={presentationOf(layout.size === 'regular', draft)}
            busy={closing === 'saving'}
            asks={changed(draft, shownStored, keeping)}
            closeItems={[
              {
                key: 'delete',
                title: t('drafts.deleteDraft'),
                symbol: 'trash',
                destructive: true,
                run: () => {
                  void deleteDraft();
                },
              },
              {
                key: 'save',
                title: t('drafts.saveDraft'),
                symbol: 'square.and.arrow.down',
                run: () => {
                  void saveDraft();
                },
              },
            ]}
            sender={
              <SendingMailbox
                draft={draft}
                editable={editable}
                // fallow-ignore-next-line code-duplication -- The current composer changes From the same way.
                onChange={(mailbox) => {
                  // One edit changes From and the signature that follows it.
                  const before = authored.current;
                  const next = withSignedSender(before, mailbox);
                  if (next === before) {
                    return;
                  }
                  change(next);
                  // The banner's choice, or the warning when the signature cannot be read and the
                  // Draft has none.
                  setOffered(signatureOffer(next, mailbox));
                  if (
                    next.signature !== undefined &&
                    next.signature !== before.signature
                  ) {
                    AccessibilityInfo.announceForAccessibilityWithOptions(
                      t('drafts.signature.changed', {
                        address: mailbox.address,
                      }),
                      { queue: true },
                    );
                  }
                }}
              />
            }
            expanded={expanded}
            onExpand={onExpand}
            onClose={() => {
              void close();
            }}
            send={
              <PageSend
                draft={draft}
                blocked={blocked}
                saving={closing === 'saving'}
                reminder={draftReminder.reminder}
                onSend={(delay) => {
                  void sendAsking(delay);
                }}
                onBlockedPress={onBlockedPress}
                onRemind={remind}
              />
            }
          />
          <PageSignIn draft={draft} />
          {retained.pad === undefined ? null : (
            <View
              style={styles.padControls}
              {...retained.input}>
              <PadFormatBar
                page={retained.pad}
                linkEditor={linkEditor}
                {...controls}
              />
            </View>
          )}
          {/* The body, files and fields scroll together when the keyboard leaves them too little
            room, as in landscape; the iPhone controls float over them above the keyboard. */}
          <View
            ref={viewport}
            onLayout={({ nativeEvent }) => {
              below.measureVisible(nativeEvent.layout.height);
              placeSlash.current?.();
            }}
            style={s.fill}>
            <ScrollView
              // fallow-ignore-next-line code-duplication -- The current composer measures its scroll for the same reveal of the fields.
              ref={below.scrollRef}
              onContentSizeChange={(_width, height) => {
                below.measureContent(height);
              }}
              onScrollBeginDrag={() => {
                below.stopRevealing();
              }}
              onScroll={({ nativeEvent }) => {
                below.measureScroll(nativeEvent.contentOffset.y);
                placeSlash.current?.();
              }}
              scrollEventThrottle={16}
              contentContainerStyle={[
                styles.scroll,
                { paddingBottom: phoneControlsInset(phone, open) },
              ]}
              keyboardShouldPersistTaps="handled">
              <ComposerNotices
                closing={closing}
                draft={draft}
                signIn={large}
                blocked={blocked.notice}
                refused={refused}
                onClose={() => {
                  void saveDraft();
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
                popover={layout.size === 'regular'}
                disabled={closing === 'saving'}
                onRemind={remind}
                onRemove={removeReminder}
              />
              {stopped ? (
                <Text
                  accessibilityRole="alert"
                  style={[styles.notice, { color: colors.textPrimary }]}>
                  {t('drafts.evaluation.stopped')}
                </Text>
              ) : null}
              {captured === undefined ? null : (
                <View style={[styles.review, reviewInset[layout.size]]}>
                  <CapturedAssistance
                    key={captured.id}
                    captured={captured}
                    assistance={assistance}
                    translation={translation}
                    onApply={applyCaptured}
                    onClose={forget}
                    onPending={(pending) => {
                      pendingNow.current = pending ? captured.id : undefined;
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
                    capture(tool);
                  }
                }}
                onClose={() => {
                  setDropped(undefined);
                }}
              />
              <View style={[styles.body, sized.area]}>
                {stopped ? (
                  <View style={s.fill} />
                ) : (
                  <View style={sized.page}>
                    <WebView
                      ref={view}
                      allowsInlineMediaPlayback={false}
                      allowsLinkPreview={false}
                      automaticallyAdjustContentInsets={false}
                      cacheEnabled={false}
                      dataDetectorTypes="none"
                      hideKeyboardAccessoryView
                      incognito
                      injectedJavaScriptBeforeContentLoaded={injected}
                      javaScriptCanOpenWindowsAutomatically={false}
                      // Closing the Format panel returns to typing where the person left off.
                      keyboardDisplayRequiresUserAction={false}
                      mediaPlaybackRequiresUserAction
                      onContentProcessDidTerminate={stop}
                      onError={stop}
                      onMessage={({ nativeEvent }) => {
                        if (!mounted.current || pageStopped.current) {
                          return;
                        }
                        const message = decodeMessage(nativeEvent.data);
                        if (message === undefined) {
                          return;
                        }
                        if (message.type === 'height') {
                          setPageHeight(message.height);
                          return;
                        }
                        if (message.type !== 'update') {
                          request(message);
                          return;
                        }
                        // A delayed report of an earlier body revision never replaces a newer one.
                        if (
                          message.revision < (pageNow.current?.revision ?? 0)
                        ) {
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
                        menus.moved(
                          pageNow.current,
                          next,
                          reported !== undefined,
                        );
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
                        const { body, attachments } = knownAssets(
                          known.current,
                          {
                            document: reported,
                            attachments: attached,
                          },
                        );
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
                    />
                    <PageSlashMenu
                      page={pageState}
                      viewport={viewport}
                      placeRef={placeSlash}
                      // On iPhone the menu ends 8pt above the floating controls.
                      reserve={Math.max(
                        phoneControlsInset(phone, open),
                        spacing.s,
                      )}
                      shown={slashMenu.shown}
                      titleOf={slashMenu.titleOf}
                      onChoose={chooseSlash}
                    />
                    <PageRecipientMenu
                      page={pageState}
                      viewport={viewport}
                      placeRef={placeSlash}
                      reserve={Math.max(
                        phoneControlsInset(phone, open),
                        spacing.s,
                      )}
                      shown={recipientMenu.shown}
                      onAccept={chooseRecipient}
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
                    offered={offered}
                    editable={editable}
                    size={layout.size}
                    style={layoutStyles[layout.size].signature}
                    onFocusChange={setInSignature}
                    onTab={() => {
                      run({ type: 'focus' });
                    }}
                    onChange={(next) => {
                      change(next);
                    }}
                    onMove={ignore}
                    onSettle={() => {
                      // A banner choice queued behind Save Draft or Send changed nothing.
                      if (!refuses()) {
                        setOffered(undefined);
                      }
                    }}
                  />
                </View>
              </View>
              <QuotedText quoted={draft.quoted} />
              <DraftAssets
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
              <DraftFields
                draft={draft}
                getDraft={getDraft}
                required={blocked.blocked === 'recipients'}
                editable={editable}
                below={below}
                onChange={changeFields}
                onCaretMove={() => {
                  setOpen(undefined);
                }}
              />
            </ScrollView>
          </View>
          {retained.phone === undefined ? null : (
            <View
              style={[StyleSheet.absoluteFill, styles.controls]}
              {...retained.input}>
              <PhoneControls
                page={retained.phone}
                {...controls}
              />
            </View>
          )}
        </View>
        {retained.phone === undefined ? null : (
          <FormatPanel
            open={open === 'format'}
            active={retained.phone.marks}
            kind={retained.phone.kind}
            link={linkAt(draft.body, retained.phone)}
            linkEditor={linkEditor}
            undo={retained.phone.undo}
            redo={retained.phone.redo}
            indents={retained.phone.indents}
            disabled={false}
            onUndo={() => {
              run({ type: 'undo' });
            }}
            onRedo={() => {
              run({ type: 'redo' });
            }}
            onBlock={(kind) => {
              run({ type: 'block', kind });
            }}
            onIndent={(direction) => {
              run({ type: 'indent', direction });
            }}
            onMark={(mark) => {
              run({ type: 'mark', mark });
            }}
            onLink={editLink}
            onClose={() => {
              setOpen(undefined);
              run({ type: 'focus' });
            }}
            onHide={hide}
          />
        )}
      </SendKeys>
    </SafeAreaView>
  );
}

// A Draft that is not available yet, or never was, stays with the current composer's own views.
// Once open, the editor keeps its unsaved version even if the Draft is removed elsewhere, so
// Save Draft can still keep it as a copy.
function EvaluationComposer({
  page,
  id,
  recovered,
  onClose,
  onRebind,
  expanded,
  onExpand,
}: {
  readonly page: string;
  readonly id: string;
  // The composer recovery record of Draft `id` to open on instead.
  readonly recovered?: Recovered | undefined;
  readonly onClose: () => void;
  readonly onRebind: (id: string) => void;
  readonly expanded?: boolean | undefined;
  readonly onExpand?: (() => void) | undefined;
}) {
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
        expanded={expanded}
        onClose={onClose}
        onExpand={onExpand}
        onRebind={onRebind}
      />
    );
  }
  return (
    <EvaluationEditor
      key={editor.key}
      page={page}
      initial={restoring?.base ?? opened}
      opening={restoring?.version ?? opened}
      expanded={expanded}
      onClose={onClose}
      onExpand={onExpand}
      onRebind={rebind}
    />
  );
}

type ComposerProps = Readonly<{
  id: string;
  // The composer recovery record restored, which the editor opens on.
  recovered?: Recovered | undefined;
  onClose: () => void;
  // Follows the editor to its conflicting copy without reopening it.
  onRebind: (id: string) => void;
  // The window-level expand control.
  expanded?: boolean | undefined;
  onExpand?: (() => void) | undefined;
}>;

// fallow-ignore-start code-duplication -- Each host keeps its own page composer; the Mac repeats this gate.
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
// fallow-ignore-end code-duplication
