import type { MenuItem } from '@private-email/mail-core/context-menu';
import type { Draft } from '@private-email/mail-core/drafts';
import type { Introduced } from '@private-email/mail-core/introductions';
import type { ReactNode } from 'react';

import {
  calledBy,
  thankAndReply,
} from '@private-email/mail-core/introductions';
import { radius, spacing } from '@private-email/mail-core/theme';
import {
  createContext,
  use,
  useEffect,
  useEffectEvent,
  useMemo,
  useState,
} from 'react';
import { StyleSheet, Text, View } from 'react-native';

import { Button, Glass, Toast, useOutcomeAnnouncement } from './design.tsx';
import { useLocalization } from './localization.ts';
import { textStyles, usePalette } from './theme.ts';

// The P2 card: 400pt wide, centred, with 16pt padding and 10pt between its lines. A narrower
// composer narrows it and stacks its buttons once they no longer fit side by side.
const styles = StyleSheet.create({
  // P2's card and P3's toast float over the body, above the address fields. The anchor takes no
  // room, but keeps a 1pt frame: UIKit leaves a zero-size view's subviews out of accessibility.
  anchor: { height: 1, marginTop: -1, zIndex: 1 },
  review: {
    position: 'absolute',
    bottom: spacing.l,
    left: 0,
    right: 0,
    alignItems: 'center',
  },
  card: {
    width: 400,
    maxWidth: '100%',
    padding: spacing.l,
    gap: 10,
  },
  // The frames set the 17pt title and 15pt lines on 20pt and 18pt.
  title: { ...textStyles.headline, lineHeight: 20 },
  text: { ...textStyles.subheadline, lineHeight: 18 },
  move: { flexDirection: 'row', justifyContent: 'space-between', gap: 10 },
  name: { flexShrink: 1 },
  // The buttons' 28pt fills sit 4pt below the line above; their 44pt targets reach 8pt past each.
  buttons: {
    flexDirection: 'row',
    flexWrap: 'wrap',
    gap: 10,
    paddingTop: spacing.xs,
    marginVertical: -spacing.s,
  },
  button: { flexGrow: 1, flexBasis: 150 },
  toast: {
    position: 'absolute',
    bottom: spacing.m,
    left: 0,
    right: 0,
    alignItems: 'center',
  },
});

// fallow-ignore-start code-duplication -- The Mac offers, reviews and undoes Thank and Reply the same way: the apps share no UI package.
// The reply Drafts Thank and Reply opened, whose composer reviews the change before anything moves.
const reviews = new Map<string, Introduced>();

export const offerReview = (draft: string, people: Introduced) => {
  reviews.set(draft, people);
};

// The review the Draft opened with, shown until Apply or Keep. Only the composer that first opens
// the Draft reviews it.
export const useThankReview = (draft: string) => {
  const [review, setReview] = useState(() => reviews.get(draft));
  useEffect(() => {
    reviews.delete(draft);
  }, [draft]);
  return [review, setReview] as const;
};

// More's Thank and Reply, which the reader's response controls offer to its toolbar.
const ThankMenu = createContext<
  | Readonly<{
      item: MenuItem | undefined;
      offer: (item: MenuItem | undefined) => void;
    }>
  | undefined
>(undefined);

export function ThankAndReplyScope({
  children,
}: {
  readonly children: ReactNode;
}) {
  const [item, setItem] = useState<MenuItem>();
  const value = useMemo(() => ({ item, offer: setItem }), [item]);
  return <ThankMenu value={value}>{children}</ThankMenu>;
}

// More's first section, as P1 of #1676 draws it, while the open message is an introduction.
export const useThankMenu = (): readonly MenuItem[] => {
  const item = use(ThankMenu)?.item;
  return item === undefined ? [] : [item];
};

// Offers More's Thank and Reply, with the move it makes beneath, while the reader's open message
// `target` shows and is an introduction Thank and Reply answers.
export function OfferThankAndReply({
  target,
  people,
  disabled,
  onThank,
}: {
  readonly target: string;
  readonly people: Introduced | undefined;
  readonly disabled: boolean;
  readonly onThank: (people: Introduced) => void;
}) {
  const { t } = useLocalization();
  const setItem = use(ThankMenu)?.offer;
  const thank = useEffectEvent(() => {
    if (people !== undefined) {
      onThank(people);
    }
  });
  const introducer =
    people === undefined ? undefined : calledBy(people.introducer);
  const introduced =
    people === undefined ? undefined : calledBy(people.introduced);
  useEffect(() => {
    if (
      setItem === undefined ||
      introducer === undefined ||
      introduced === undefined
    ) {
      return undefined;
    }
    setItem({
      key: `${target}\nthank`,
      title: t('message.thankAndReply', { introducer, introduced }),
      subtitle: t('message.thankAndReplyMove', { introducer }),
      // P1 draws the item without a symbol.
      symbol: '',
      disabled,
      run: () => {
        thank();
      },
    });
    return () => {
      setItem(undefined);
    };
  }, [setItem, t, target, introducer, introduced, disabled]);
  return null;
}

// P2's Review these changes: each recipient Thank and Reply moves and the line it adds, floating
// over the body above the address fields. Nothing changes until Apply Changes.
export function ThankReview({
  draft,
  people,
  disabled,
  onApply,
  onKeep,
}: {
  readonly draft: Draft;
  // The people under review, until Apply Changes or Keep Recipients.
  readonly people: Introduced | undefined;
  readonly disabled: boolean;
  readonly onApply: (apply: (current: Draft) => Draft | undefined) => void;
  readonly onKeep: () => void;
}) {
  const colors = usePalette();
  const { t } = useLocalization();
  const plan =
    people === undefined ? undefined : thankAndReply(t, draft, people);
  if (plan === undefined) {
    return null;
  }
  const field = (name: 'to' | 'cc' | 'bcc') => t(`drafts.fields.${name}`);
  return (
    <View style={styles.anchor}>
      <View
        pointerEvents="box-none"
        style={styles.review}>
        <View style={styles.card}>
          <Glass cornerRadius={radius.alertMac} />
          <Text
            accessibilityRole="header"
            style={[styles.title, { color: colors.textOnGlass }]}>
            {t('drafts.introduction.review')}
          </Text>
          {plan.moves.map(({ recipient, from, to }) => (
            <View
              key={recipient.address}
              accessible
              accessibilityLabel={t('drafts.introduction.moveLabel', {
                name: recipient.name ?? recipient.address,
                from: field(from),
                to: field(to),
              })}
              style={styles.move}>
              <Text
                numberOfLines={1}
                style={[
                  styles.text,
                  styles.name,
                  { color: colors.textOnGlass },
                ]}>
                {recipient.name ?? recipient.address}
              </Text>
              <Text style={[styles.text, { color: colors.textDetail }]}>
                {t('drafts.introduction.move', {
                  from: field(from),
                  to: field(to),
                })}
              </Text>
            </View>
          ))}
          <Text style={[styles.text, { color: colors.textDetail }]}>
            {t('drafts.introduction.adds', { line: plan.line })}
          </Text>
          <View style={styles.buttons}>
            <View style={styles.button}>
              <Button
                size="small"
                label={t('drafts.introduction.keep')}
                disabled={disabled}
                onPress={onKeep}
              />
            </View>
            <View style={styles.button}>
              <Button
                size="small"
                fill="accent"
                label={t('drafts.introduction.apply')}
                disabled={disabled}
                onPress={() => {
                  onApply(plan.apply);
                }}
              />
            </View>
          </View>
        </View>
      </View>
    </View>
  );
}

// P3's Recipients changed toast, which offers Undo while the Draft is still the one Apply Changes
// made.
export function ThankedToast({
  draft,
  applied,
  onUndo,
}: {
  readonly draft: Draft;
  readonly applied: Draft | undefined;
  readonly onUndo: () => void;
}) {
  const { t } = useLocalization();
  const open = applied !== undefined && draft === applied;
  useOutcomeAnnouncement(
    open ? t('drafts.introduction.changed') : undefined,
    false,
    applied,
  );
  return applied === undefined ? null : (
    <View style={styles.anchor}>
      <View
        pointerEvents="box-none"
        style={styles.toast}>
        <Toast
          open={open}
          message={t('drafts.introduction.changed')}
          action={t('drafts.undo')}
          onAction={onUndo}
        />
      </View>
    </View>
  );
}
// fallow-ignore-end code-duplication
