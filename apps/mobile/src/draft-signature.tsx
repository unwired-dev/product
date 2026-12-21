import type { Draft } from '@private-email/mail-core/drafts';
import type { MailboxConnection } from '@private-email/mail-core/registration';
import type { Selection } from '@private-email/mail-core/semantic-document';
import type { RefObject } from 'react';
import type { StyleProp, TextInputInstance, ViewStyle } from 'react-native';

import {
  keepSignature,
  signatureArea,
  wantsSignature,
  withEditedSignature,
  withIdentitySignature,
} from '@private-email/mail-core/drafts';
import {
  applyText,
  displayOf,
  emptyDocument,
} from '@private-email/mail-core/semantic-document';
import { ipadListScale, radius, spacing } from '@private-email/mail-core/theme';
import { use, useEffect, useRef, useState } from 'react';
import { StyleSheet, Text, TextInput, View } from 'react-native';

import { DisplayLines } from './composer-controls.tsx';
import { ArrowKeys, SFSymbol, useOutcomeAnnouncement } from './design.tsx';
import { ipad } from './inbox-styles.ts';
import { useLocalization } from './localization.ts';
import { BannerButton } from './message-body.tsx';
import { AccountContext } from './registration-gate.tsx';
import { usePalette } from './theme.ts';

// The iPhone frames' signature, banners and caption, which the iPad frames draw at 1.15×: 12pt
// between banner and signature (14pt on iPad, as from the body), the caption 4pt above the text,
// and the Schedule Banner recipe (12pt padding, 4pt gaps, 13/16 text) for the banners.
const sized = (scale: number) =>
  StyleSheet.create({
    area: {
      flexDirection: 'column-reverse',
      justifyContent: 'flex-end',
      gap: (scale === 1 ? 12 : 14) * scale,
      paddingBottom: 8 * scale,
    },
    // The frames' 4pt gap to the text's line box (5pt on iPad, where 4.6pt below the 16.5pt
    // caption row lands the same), less the half of its extra leading that the frames draw above
    // the first line: UIKit draws all of it there, 17pt text being 20.3pt tall.
    signature: { gap: 4 * scale - ((scale === 1 ? 22 : 25) - 20.3) / 2 },
    caption: { flexDirection: 'row', alignItems: 'center', gap: 6 },
    // The frames' symbol box, 16.5 × 12pt on iPhone and 17.875 × 13pt on iPad, at the body text's
    // leading edge; the symbol, wider than its point size, is centred in it.
    symbol: {
      width: scale === 1 ? 16.5 : 17.875,
      height: scale === 1 ? 12 : 13,
      alignItems: 'center',
      justifyContent: 'center',
    },
    // Caption 1 on iPhone; the iPad frames set 13/16 rather than scaling it.
    captionText: { fontSize: scale === 1 ? 12 : 13, lineHeight: 16 },
    // The body's Body text: 17/22 on iPhone, 17/25 on iPad. Without a top padding of its own, a
    // multiline field starts its first line 5pt down.
    text: {
      fontSize: 17,
      lineHeight: scale === 1 ? 22 : 25,
      fontWeight: '400',
      paddingTop: 0,
    },
    banner: {
      alignItems: 'flex-start',
      gap: spacing.xs * scale,
      padding: spacing.m * scale,
      borderRadius: radius.card * scale,
      borderCurve: 'continuous',
      overflow: 'hidden',
    },
    bannerText: { fontSize: 13 * scale, lineHeight: 16 * scale },
    // The buttons' 44pt targets reach into the banner's padding, so the capsules keep its rhythm.
    actions: {
      flexDirection: 'row',
      flexWrap: 'wrap',
      gap: spacing.s * scale,
      marginVertical: -(44 - 28 * scale) / 2,
    },
  });
const layoutStyles = { compact: sized(1), regular: sized(ipadListScale) };

const styles = StyleSheet.create({
  // The warning banner's tint, the status colour at 12%, as the S5 frames draw it.
  tint: { ...StyleSheet.absoluteFill, opacity: 0.12 },
  summary: {
    flexDirection: 'row',
    alignItems: 'flex-start',
    gap: spacing.xs,
  },
});

// fallow-ignore-start code-duplication -- The Mac's DraftSignature is this view for AppKit: the apps share no UI package.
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
  size,
  style,
  input,
  onChange,
  onConfirmAbsent = onChange,
  onMove,
  onSettle,
  onFocusChange,
  onTab,
  onUndo,
}: {
  readonly draft: Draft;
  // The latest Draft, ahead of rendering.
  readonly getDraft: () => Draft;
  readonly offered: string | undefined;
  readonly editable: boolean;
  // The composer's layout: the iPad frames draw the signature and its banners at 1.15×.
  readonly size: keyof typeof layoutStyles;
  // Places the area at the body's inset.
  readonly style: StyleProp<ViewStyle>;
  // One edit of the Draft; `word` continues a typing step.
  readonly onChange: (next: Draft, word?: boolean) => void;
  // A caret move other than past typed text, which ends the typing step.
  readonly onMove: () => void;
  // Editors with Draft history settle this lookup without recording an edit.
  readonly onConfirmAbsent?: (next: Draft) => void;
  // Replace, Remove or Keep answered the banner a From change raised.
  readonly onSettle: () => void;
  readonly input?: RefObject<TextInputInstance | null>;
  // Whether the caret is in the signature.
  readonly onFocusChange: (focused: boolean) => void;
  // A hardware keyboard's Shift-Tab in the signature, on iPad.
  readonly onTab: () => void;
  // Command-Z, or Shift-Command-Z as `redo`, in the signature; without it the field keeps them.
  readonly onUndo?: (redo: boolean) => void;
}) {
  const colors = usePalette();
  const { t } = useLocalization();
  const sizedStyles = layoutStyles[size];
  const account = use(AccountContext);
  const identity = account?.mailboxes.find(({ id }) => id === draft.connection);
  const [placed, setPlaced] = useState<Selection>();
  const selectionNow = useRef<Selection>({ start: 0, end: 0 });
  // Where the caret lands after a typed change, ahead of its selection event.
  const caret = useRef<number>(undefined);
  // Keep the result of Try Again while editing is paused, including a confirmed absence.
  const wanted = useRef<{
    readonly connection: string;
    readonly result?: MailboxConnection;
  }>(undefined);
  const { choice, unread, shown } = signatureArea(draft, identity, offered);
  useEffect(() => {
    const latest = getDraft();
    // What a read kept while the Draft was paused stays its result, whatever Settings did since.
    const result = wanted.current?.result ?? identity;
    if (
      wanted.current?.connection !== latest.connection ||
      latest.connection !== identity?.id ||
      result === undefined ||
      result.signatureUnreadable ||
      (result.signature === undefined && !latest.signaturePending) ||
      !wantsSignature(latest, offered)
    ) {
      return;
    }
    if (editable) {
      wanted.current = undefined;
      const commit =
        result.signature === undefined ? onConfirmAbsent : onChange;
      commit(withIdentitySignature(latest, result));
      // The read answers the From change, so later edits raise no banner.
      onSettle();
    } else {
      // Read while the Draft is paused: kept, past the attempt, until the Draft can change again.
      wanted.current = { connection: latest.connection, result };
    }
  }, [
    identity,
    editable,
    getDraft,
    onChange,
    onConfirmAbsent,
    onSettle,
    offered,
  ]);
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
  // Each From change that raises the banner is heard, even when the last one raised it too.
  useOutcomeAnnouncement(
    choice === undefined ? undefined : kept,
    true,
    offered,
  );
  // fallow-ignore-end code-duplication
  // Deleting the signature's last character removes its focused field, which may never blur.
  const signed = draft.signature !== undefined;
  useEffect(() => {
    if (!signed) {
      return undefined;
    }
    return () => {
      onFocusChange(false);
    };
  }, [signed, onFocusChange]);
  if (!shown) {
    return null;
  }
  const label =
    draft.signatureEdit === 'unedited'
      ? t('signatures.signature', { address: draft.from })
      : t('drafts.signature.edited');
  const display = displayOf(draft.signature ?? emptyDocument);
  const bannerText = [sizedStyles.bannerText, { color: colors.textSecondary }];
  return (
    <View style={[sizedStyles.area, style]}>
      {draft.signature === undefined ? null : (
        <View style={sizedStyles.signature}>
          <View style={sizedStyles.caption}>
            {/* The point size whose symbol fills the frames' box. */}
            <View style={sizedStyles.symbol}>
              <SFSymbol
                name="signature"
                color={colors.textSecondary}
                size={size === 'regular' ? 10.4 : 9.6}
              />
            </View>
            <Text
              style={[
                sizedStyles.captionText,
                { color: colors.textSecondary },
              ]}>
              {label}
            </Text>
          </View>
          <ArrowKeys
            tabs={ipad && 'back'}
            onTab={onTab}
            onUndo={onUndo}>
            <TextInput
              ref={input}
              accessibilityLabel={label}
              editable={editable}
              accessibilityState={{ disabled: !editable }}
              multiline
              onFocus={() => {
                onFocusChange(true);
              }}
              onBlur={() => {
                onFocusChange(false);
              }}
              // fallow-ignore-start code-duplication -- The Mac's DraftSignature edits the signature the same way.
              onChangeText={(text) => {
                const latest = getDraft();
                const previous = latest.signature ?? emptyDocument;
                const before = displayOf(previous).text;
                const at = selectionNow.current;
                const result = applyText(previous, text, { selection: at });
                const next = withEditedSignature(latest, result.document);
                if (next === undefined) {
                  return;
                }
                caret.current = at.end + text.length - before.length;
                if (result.selection !== undefined) {
                  selectionNow.current = result.selection;
                  caret.current = result.selection.start;
                  setPlaced(result.selection);
                }
                // One character added at a caret continues a typing step until a word ends.
                const added =
                  at.start === at.end && text.length === before.length + 1;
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
              // fallow-ignore-end code-duplication
              scrollEnabled={false}
              selection={placed}
              style={[sizedStyles.text, { color: colors.textPrimary }]}>
              <DisplayLines
                lines={display.lines}
                linkColor={colors.accentInk}
              />
            </TextInput>
          </ArrowKeys>
        </View>
      )}
      {choice === undefined || identity === undefined ? null : (
        <View
          style={[sizedStyles.banner, { backgroundColor: colors.fillQuiet }]}>
          <Text style={bannerText}>{kept}</Text>
          <View style={sizedStyles.actions}>
            <BannerButton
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
            <BannerButton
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
        <View style={sizedStyles.banner}>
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
              style={bannerText}>
              {t('drafts.signature.unreadable')}
            </Text>
          </View>
          <View style={sizedStyles.actions}>
            <BannerButton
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
