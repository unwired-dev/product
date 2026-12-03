import type { Draft } from '@private-email/mail-core/drafts';
import type { MailboxConnection } from '@private-email/mail-core/registration';
import type { Selection } from '@private-email/mail-core/semantic-document';
import type { RefObject } from 'react';

import {
  keepSignature,
  signatureChoice,
  withEditedSignature,
  withIdentitySignature,
} from '@private-email/mail-core/drafts';
import {
  applyText,
  displayOf,
  emptyDocument,
} from '@private-email/mail-core/semantic-document';
import { radius, spacing } from '@private-email/mail-core/theme';
import { use, useEffect, useLayoutEffect, useRef, useState } from 'react';
import { StyleSheet, Text, TextInput, View } from 'react-native';

import { DisplayLines, keptByTextView } from './composer-controls.tsx';
import { Button, SFSymbol, useOutcomeAnnouncement } from './design.tsx';
import { useLocalization } from './localization.ts';
import { AccountContext } from './registration-gate.tsx';
import { textStyles, usePalette } from './theme.ts';

const styles = StyleSheet.create({
  // At the body's 32pt inset, 14pt below it, as the S1 to S5 frames place it.
  // The banners draw above the signature but follow it in the Tab order, as the #850 Notes ask.
  area: {
    flexGrow: 1,
    flexDirection: 'column-reverse',
    justifyContent: 'flex-end',
    gap: 14,
    paddingHorizontal: 32,
    paddingBottom: 16,
  },
  // The frames' 4pt from caption to signature text, less the 3pt the text view sets above its
  // first line.
  signature: { gap: 1 },
  // The symbol's 15pt slot and the caption after it, placed so their ink lands where the frames draw
  // it: the symbol's at the signature text's, the caption's 20pt further.
  caption: {
    flexDirection: 'row',
    alignItems: 'center',
    gap: 4,
    paddingLeft: 2,
  },
  symbol: { width: 15, alignItems: 'center' },
  text: textStyles.reading.body,
  banner: {
    gap: spacing.xs,
    padding: spacing.m,
    borderRadius: radius.card,
    borderCurve: 'continuous',
    overflow: 'hidden',
  },
  // The warning banner's tint, the status colour at 12%, as the S5 frames draw it.
  tint: { ...StyleSheet.absoluteFill, opacity: 0.12 },
  summary: { flexDirection: 'row', alignItems: 'center', gap: spacing.xs },
  actions: { flexDirection: 'row', gap: spacing.s },
});

// Command-Z and Shift-Command-Z, which go to the Draft's history rather than the text view's, and
// Shift-Tab, which returns to the body.
const signatureKeys = [
  { key: 'Tab', shiftKey: true, altKey: false, ctrlKey: false, metaKey: false },
  ...['z', 'Z'].flatMap((key) =>
    [false, true].map((shiftKey) => ({
      key,
      shiftKey,
      altKey: false,
      ctrlKey: false,
      metaKey: true,
    })),
  ),
];

// Whether `draft` would hold its identity's signature had it read: it has none, and the person
// neither deleted one nor kept one here. A Draft saved before the record counts too.
const awaitsSignature = (draft: Draft) =>
  draft.signature === undefined &&
  (draft.signatureEdit === undefined || draft.signatureEdit === 'unedited');

// Whether Try Again would add `draft`'s identity signature: it awaits one, or From just changed to
// `offered` and the Draft has none, even after its own was deleted, unless the person kept it so.
const wantsSignature = (draft: Draft, offered: string | undefined) =>
  awaitsSignature(draft) ||
  (offered === draft.connection &&
    draft.signature === undefined &&
    draft.signatureEdit !== 'kept');

// What the signature area shows for `draft` from `identity`: the banner choice after a From change
// to `offered`, whether the signature could not be read, and whether anything shows at all.
const signatureArea = (
  draft: Draft,
  identity: MailboxConnection | undefined,
  offered: string | undefined,
) => {
  const choice =
    offered === draft.connection && identity !== undefined
      ? signatureChoice(draft, identity)
      : undefined;
  const unread =
    identity?.signatureUnreadable === true && wantsSignature(draft, offered);
  return {
    choice,
    unread,
    shown: draft.signature !== undefined || choice !== undefined || unread,
  };
};

// Whether the signature area shows anything for `draft`, after a From change to `offered`.
export const useSignatureShown = (draft: Draft, offered: string | undefined) =>
  signatureArea(
    draft,
    use(AccountContext)?.mailboxes.find(({ id }) => id === draft.connection),
    offered,
  ).shown;

// The Draft's signature after its body, apart from it, as the #850 frames draw it: under a caption
// naming whose signature it is, or that it was edited here. After a From change that kept an edited
// signature (`offered`, the connection From changed to), a banner offers the identity's signature
// instead; when the identity's signature cannot be read, a warning banner offers Try Again.
// fallow-ignore-next-line complexity -- The signature, its From-change banner and its warning each show from one Draft.
export function DraftSignature({
  draft,
  getDraft,
  offered,
  editable,
  onChange,
  onMove,
  onSettle,
  onUndo,
  onBack,
  input,
  testID,
  arrows,
}: {
  readonly draft: Draft;
  // The latest Draft, ahead of rendering.
  readonly getDraft: () => Draft;
  readonly offered: string | undefined;
  readonly editable: boolean;
  // One edit of the Draft; `word` continues a typing step.
  readonly onChange: (next: Draft, word?: boolean) => void;
  // A caret move other than past typed text, which ends the typing step.
  readonly onMove: () => void;
  // Replace, Remove or Keep answered the banner a From change raised.
  readonly onSettle: () => void;
  // Command-Z, or with Shift Redo, through the Draft's history.
  readonly onUndo: (redo: boolean) => void;
  // Shift-Tab in the signature, which returns to the body.
  readonly onBack: () => void;
  readonly input: RefObject<TextInput | null>;
  // Names the signature for Down Arrow from the body's last line, while `arrows` are the body's
  // own and no menu takes them (ComposerFormatting.m).
  readonly testID: string;
  readonly arrows: boolean;
}) {
  const colors = usePalette();
  const { t } = useLocalization();
  const account = use(AccountContext);
  const identity = account?.mailboxes.find(({ id }) => id === draft.connection);
  const [placed, setPlaced] = useState<Selection>();
  const selectionNow = useRef<Selection>({ start: 0, end: 0 });
  // Where the caret lands after a typed change, ahead of its selection event.
  const caret = useRef<number>(undefined);
  // The text the view shows; Undo, Redo or a From change replace it without a selection event.
  const display = displayOf(draft.signature ?? emptyDocument);
  const signatureText = display.text;
  const shownText = useRef(signatureText);
  useLayoutEffect(() => {
    if (shownText.current !== signatureText) {
      selectionNow.current = keptByTextView(
        selectionNow.current,
        shownText.current.length,
        signatureText.length,
      );
      caret.current = undefined;
      shownText.current = signatureText;
    }
  }, [signatureText]);
  // The Try Again whose read adds the connection's signature, if the Draft still awaits one, and
  // once read while the Draft was paused, the signature it read.
  const wanted = useRef<{
    readonly connection: string;
    readonly signature?: MailboxConnection['signature'];
  }>(undefined);
  const { choice, unread, shown } = signatureArea(draft, identity, offered);
  useEffect(() => {
    const latest = getDraft();
    // What a read kept while the Draft was paused stays its result, whatever Settings did since.
    const signature = wanted.current?.signature ?? identity?.signature;
    if (
      wanted.current?.connection !== latest.connection ||
      signature === undefined ||
      latest.connection !== identity?.id ||
      !wantsSignature(latest, offered)
    ) {
      return;
    }
    if (editable) {
      wanted.current = undefined;
      onChange(withIdentitySignature(latest, { signature }));
      // The added signature answers the From change, so later edits raise no banner.
      onSettle();
    } else {
      // Read while the Draft is paused: kept, past the attempt, until the Draft can change again.
      wanted.current = { connection: latest.connection, signature };
    }
  }, [identity, editable, getDraft, onChange, onSettle, offered]);
  // Reads the signatures again. Only this read adds one: the registration it publishes renders
  // before the next task, so a signature changed later in Settings never reaches this Draft.
  const retry = async () => {
    const attempt = { connection: draft.connection };
    wanted.current = attempt;
    try {
      await account?.refreshInbox(async () => undefined);
    } catch {
      // A failed read adds nothing; the warning stays for another Try Again.
    }
    setTimeout(() => {
      if (wanted.current === attempt) {
        wanted.current = undefined;
      }
    }, 0);
  };
  const kept = t('drafts.signature.kept');
  useOutcomeAnnouncement(choice === undefined ? undefined : kept, true);
  if (!shown) {
    return null;
  }
  const label =
    draft.signatureEdit === 'unedited'
      ? t('signatures.signature', { address: draft.from })
      : t('drafts.signature.edited');
  return (
    <View style={styles.area}>
      {draft.signature === undefined ? null : (
        <View style={styles.signature}>
          <View style={styles.caption}>
            <View style={styles.symbol}>
              <SFSymbol
                name="signature"
                color={colors.textSecondary}
                size={9}
              />
            </View>
            <Text
              style={[textStyles.subheadline, { color: colors.textSecondary }]}>
              {label}
            </Text>
          </View>
          <TextInput
            ref={input}
            testID={arrows ? testID : undefined}
            accessibilityLabel={label}
            editable={editable}
            accessibilityState={{ disabled: !editable }}
            enableFocusRing={false}
            keyDownEvents={signatureKeys}
            multiline
            onKeyDown={({ nativeEvent }) => {
              const { key, shiftKey, altKey, ctrlKey, metaKey } = nativeEvent;
              if (
                !signatureKeys.some(
                  (handled) =>
                    handled.key === key &&
                    handled.shiftKey === shiftKey &&
                    handled.altKey === altKey &&
                    handled.ctrlKey === ctrlKey &&
                    handled.metaKey === metaKey,
                )
              ) {
                return;
              }
              if (key === 'Tab') {
                onBack();
              } else {
                onUndo(shiftKey);
              }
            }}
            onChangeText={(text) => {
              const latest = getDraft();
              const previous = latest.signature ?? emptyDocument;
              const at = selectionNow.current;
              const result = applyText(previous, text, { selection: at });
              const next = withEditedSignature(latest, result.document);
              if (next === undefined) {
                return;
              }
              shownText.current = displayOf(result.document).text;
              caret.current =
                at.end + text.length - displayOf(previous).text.length;
              if (result.selection !== undefined) {
                selectionNow.current = result.selection;
                caret.current = result.selection.start;
                setPlaced(result.selection);
              }
              // One character added at a caret continues a typing step until a word ends.
              const added =
                at.start === at.end &&
                text.length === displayOf(previous).text.length + 1;
              onChange(next, added && !/\s/u.test(text[at.start] ?? ' '));
            }}
            onSelectionChange={({ nativeEvent }) => {
              const next = nativeEvent.selection;
              if (next.start !== next.end || next.start !== caret.current) {
                onMove();
              }
              caret.current = undefined;
              selectionNow.current = next;
              setPlaced(undefined);
            }}
            scrollEnabled={false}
            selection={placed}
            style={[styles.text, { color: colors.textPrimary }]}>
            <DisplayLines lines={display.lines} />
          </TextInput>
        </View>
      )}
      {choice === undefined || identity === undefined ? null : (
        <View style={[styles.banner, { backgroundColor: colors.fillQuiet }]}>
          <Text style={[textStyles.body, { color: colors.textSecondary }]}>
            {kept}
          </Text>
          <View style={styles.actions}>
            <Button
              disabled={!editable}
              label={t(
                choice === 'replace'
                  ? 'drafts.signature.replace'
                  : 'drafts.signature.remove',
              )}
              onPress={() => {
                onChange(withIdentitySignature(getDraft(), identity));
                onSettle();
              }}
            />
            <Button
              disabled={!editable}
              label={t('drafts.signature.keep')}
              onPress={() => {
                onChange(keepSignature(getDraft()));
                onSettle();
              }}
            />
          </View>
        </View>
      )}
      {unread ? (
        <View style={styles.banner}>
          <View
            style={[styles.tint, { backgroundColor: colors.statusWarning }]}
          />
          <View style={styles.summary}>
            <SFSymbol
              name="exclamationmark.triangle.fill"
              color={colors.statusWarning}
              size={13}
            />
            <Text
              accessibilityRole="alert"
              style={[textStyles.body, { color: colors.textSecondary }]}>
              {t('drafts.signature.unreadable')}
            </Text>
          </View>
          <View style={styles.actions}>
            <Button
              disabled={!editable}
              label={t('common.retry')}
              accessibilityLabel={t('drafts.signature.retryLabel')}
              onPress={() => {
                void retry();
              }}
            />
          </View>
        </View>
      ) : null}
    </View>
  );
}
