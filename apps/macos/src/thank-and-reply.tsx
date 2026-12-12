import type { Draft, Recipient } from '@private-email/mail-core/drafts';
import type {
  Introduced,
  Introduction,
} from '@private-email/mail-core/introductions';
import type { ReactNode } from 'react';

import {
  calledBy,
  thankAndReply,
} from '@private-email/mail-core/introductions';
import { radius, spacing, typography } from '@private-email/mail-core/theme';
import {
  createContext,
  use,
  useEffect,
  useEffectEvent,
  useLayoutEffect,
  useMemo,
  useRef,
  useState,
} from 'react';
import { StyleSheet, Text, View } from 'react-native';

import type { PopUpItem } from './composer-controls.tsx';

import {
  Button,
  Glass,
  Toast,
  askInSheet,
  useOutcomeAnnouncement,
} from './design.tsx';
import { Label } from './label.tsx';
import { useLocalization } from './localization.ts';
import { textStyles, usePalette } from './theme.ts';

// The M3 card: 380pt wide, centred, with 16pt padding and 10pt between its lines. A narrower
// composer narrows it and stacks its buttons once they no longer fit side by side.
const styles = StyleSheet.create({
  anchor: { position: 'absolute', width: 0, height: 0 },
  // M3's card floats 12pt below the body's top, over the body, so the address fields stay in view.
  reviewAnchor: { height: 0, zIndex: 1 },
  review: {
    position: 'absolute',
    top: spacing.m,
    left: 0,
    right: 0,
    alignItems: 'center',
  },
  card: {
    width: 380,
    maxWidth: '100%',
    padding: spacing.l,
    gap: 10,
    borderRadius: radius.alertMac,
    borderCurve: 'continuous',
  },
  // The frames set the 17pt title and 15pt lines on 20pt and 18pt.
  title: { ...typography.ios.headline, lineHeight: 20 },
  text: { ...textStyles.title3, lineHeight: 18 },
  move: { flexDirection: 'row', justifyContent: 'space-between' },
  name: { flexShrink: 1 },
  buttons: {
    flexDirection: 'row',
    flexWrap: 'wrap',
    gap: 10,
    paddingTop: spacing.xs,
  },
  button: { flexGrow: 1, flexBasis: 130 },
  // M4's toast floats 12pt above the address fields, over the body.
  toastAnchor: { height: 0, zIndex: 1 },
  toast: {
    position: 'absolute',
    bottom: spacing.m,
    left: 0,
    right: 0,
    alignItems: 'center',
  },
});

// The question's button for each possible introducer: their name, and their address too when
// another of them has the same name.
const buttonFor = (
  { name, address }: Recipient,
  index: number,
  introducers: readonly Recipient[],
) => {
  if (name === undefined) {
    return address;
  }
  const shared = introducers.some(
    (other, at) => at !== index && other.name === name,
  );
  return shared ? `${name} (${address})` : name;
};

// M1's question, naming the possible introducers, with a button for each and Not Now last.
const whoIntroduced = (
  t: ReturnType<typeof useLocalization>['t'],
  introducers: readonly Recipient[],
) => {
  const names = introducers.map(calledBy);
  return {
    title: t('message.whoIntroduced'),
    detail: t(
      introducers.length === 2
        ? 'message.whoIntroducedBoth'
        : 'message.whoIntroducedAll',
      { names: names.slice(0, -1).join(', '), last: names.at(-1) },
    ),
    buttons: [...introducers.map(buttonFor), t('message.notNow')],
  };
};

// The person the question's button `choice` names, or none for Not Now.
const thankedBy = (
  { introducers, introduced }: Introduction,
  choice: number,
): Introduced | undefined => {
  const introducer = introducers[choice];
  return introducer === undefined ? undefined : { introducer, introduced };
};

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
      item: PopUpItem | undefined;
      offer: (item: PopUpItem | undefined) => void;
    }>
  | undefined
>(undefined);

export function ThankAndReplyScope({
  children,
}: {
  readonly children: ReactNode;
}) {
  const [item, setItem] = useState<PopUpItem>();
  const value = useMemo(() => ({ item, offer: setItem }), [item]);
  return <ThankMenu value={value}>{children}</ThankMenu>;
}

// More's first section, as M2 of #1676 draws it, while the open message is an introduction.
export const useThankMenu = (): readonly PopUpItem[] => {
  const item = use(ThankMenu)?.item;
  return item === undefined ? [] : [item];
};

// Offers More's Thank and Reply for the reader's open message `target` while it shows and is an
// introduction. With several possible introducers it first asks who made it, M1 of #1676, in a sheet
// on the reader's window: `onThank` gets the person chosen, or none for Not Now, which replies to all
// without the review. Unmounting withdraws the question.
export function OfferThankAndReply({
  target,
  introduction,
  disabled,
  onThank,
}: {
  readonly target: string;
  readonly introduction: Introduction | undefined;
  readonly disabled: boolean;
  readonly onThank: (people: Introduced | undefined) => void;
}) {
  const colors = usePalette();
  const { t } = useLocalization();
  const setItem = use(ThankMenu)?.offer;
  const asked = useRef<ReturnType<typeof askInSheet>>(undefined);
  // Where the question's sheet finds the reader's window.
  const anchor = useRef<View>(null);
  useLayoutEffect(
    () => () => {
      asked.current?.retire();
    },
    [],
  );
  const thank = useEffectEvent(async () => {
    if (introduction === undefined) {
      return;
    }
    if (introduction.introducers.length === 1) {
      onThank(thankedBy(introduction, 0));
      return;
    }
    asked.current?.retire();
    const asking = askInSheet(anchor.current, {
      ...whoIntroduced(t, introduction.introducers),
      symbol: {
        name: 'square.and.pencil',
        color: colors.accentInk,
        tile: colors.fillQuiet,
      },
    });
    asked.current = asking;
    const choice = await asking.answer;
    if (asked.current !== asking || choice === null) {
      return;
    }
    asked.current = undefined;
    onThank(thankedBy(introduction, choice));
  });
  const title = (() => {
    if (introduction === undefined) {
      return undefined;
    }
    const introduced = calledBy(introduction.introduced);
    const [introducer, ...others] = introduction.introducers;
    return others.length === 0
      ? t('message.thankAndReply', {
          introducer: calledBy(introducer),
          introduced,
        })
      : t('message.thankAndReplyTo', { introduced });
  })();
  useEffect(() => {
    if (setItem === undefined || title === undefined) {
      return undefined;
    }
    setItem({
      key: `${target}\nthank`,
      title,
      symbol: 'arrowshape.turn.up.left',
      disabled,
      run: () => {
        void thank();
      },
    });
    return () => {
      setItem(undefined);
    };
  }, [setItem, target, title, disabled]);
  // A native view the sheet can find its window by, outside the toolbar's layout.
  return (
    <View
      ref={anchor}
      collapsable={false}
      pointerEvents="none"
      style={styles.anchor}
    />
  );
}

// M3's Review these changes: each recipient Thank and Reply moves and the line it adds, floating
// over the top of the body. Nothing changes until Apply Changes.
export function ThankReview({
  draft,
  people,
  disabled,
  applicable = true,
  onApply,
  onKeep,
}: {
  readonly draft: Draft;
  // The people under review, until Apply Changes or Keep Recipients.
  readonly people: Introduced | undefined;
  readonly disabled: boolean;
  // Whether Apply Changes can make its edit now; Keep Recipients does not wait for it.
  readonly applicable?: boolean;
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
    <View style={styles.reviewAnchor}>
      <View style={styles.review}>
        <View style={[styles.card, { boxShadow: colors.macCardGlassShadow }]}>
          <View
            collapsable={false}
            style={StyleSheet.absoluteFill}>
            <Glass cornerRadius={radius.alertMac} />
          </View>
          <Label
            accessibilityRole="header"
            style={[styles.title, { color: colors.textOnGlass }]}>
            {t('drafts.introduction.review')}
          </Label>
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
          <Label style={[styles.text, { color: colors.textDetail }]}>
            {t('drafts.introduction.adds', { line: plan.line })}
          </Label>
          <View style={styles.buttons}>
            <View style={styles.button}>
              <Button
                label={t('drafts.introduction.keep')}
                disabled={disabled}
                onPress={onKeep}
              />
            </View>
            <View style={styles.button}>
              <Button
                fill="accent"
                label={t('drafts.introduction.apply')}
                disabled={disabled || !applicable}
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

// M4's Recipients changed toast, which offers Undo while the Draft is still the one Apply Changes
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
  // Apply Changes returns focus to the body, so VoiceOver hears the change and its Undo here.
  useOutcomeAnnouncement(
    open ? t('drafts.introduction.changed') : undefined,
    false,
    applied,
  );
  return applied === undefined ? null : (
    <View style={styles.toastAnchor}>
      <View style={styles.toast}>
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
