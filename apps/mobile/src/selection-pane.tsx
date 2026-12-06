import type { ImageProps } from '@expo/ui/swift-ui';

import {
  HStack,
  Host,
  Image,
  Button as SwiftUIButton,
  Text as SwiftUIText,
} from '@expo/ui/swift-ui';
import {
  accessibilityIdentifier,
  accessibilityLabel,
  background,
  buttonStyle,
  contentShape,
  disabled,
  font,
  foregroundStyle,
  frame,
  glassEffect,
  padding,
  shapes,
} from '@expo/ui/swift-ui/modifiers';
import {
  ipadListScale,
  spacing,
  typography,
} from '@private-email/mail-core/theme';
import { use, useLayoutEffect, useRef, useSyncExternalStore } from 'react';
import { StyleSheet, Text, View } from 'react-native';
import { SafeAreaView } from 'react-native-screens/experimental';

import type { createWindowBar } from './inbox-bar.tsx';

import { SFSymbol, scaledToolbar } from './design.tsx';
import { WindowBarContext } from './inbox-bar.tsx';
import { useLocalization } from './localization.ts';
import { readerToolbarInset } from './organize.tsx';
import { usePalette } from './theme.ts';

type Item = Readonly<{
  id: string;
  symbol: NonNullable<ImageProps['systemName']>;
  label: string;
  enabled: boolean;
}>;

export type SelectionPane = Readonly<{
  count: number;
  senders: readonly string[];
  // Mark as Read or Unread, then Archive and Delete.
  items: readonly Item[];
  // Pin, or Unpin when every selected message's Thread is pinned.
  pin: Item;
  onItem: (id: string) => void;
  onPin: () => void;
}>;

const s = ipadListScale;
const markShape = shapes.roundedRectangle({ cornerRadius: spacing.s * s });
const markHeight = 32 * s;
const markOverhang = (44 - markHeight) / 2;
const markDrop = 8.5;
const styles = StyleSheet.create({
  fill: { flex: 1 },
  // The frames centre the pane's content above a 46pt bottom inset.
  content: {
    flex: 1,
    alignItems: 'center',
    justifyContent: 'center',
    gap: 10 * s,
    paddingHorizontal: 40 * s,
    paddingBottom: 40 * s,
  },
  stack: {
    width: 72 * s,
    height: 72 * s,
    borderRadius: spacing.l * s,
    borderCurve: 'continuous',
    alignItems: 'center',
    justifyContent: 'center',
  },
  title: { ...typography.ipadList.title2, textAlign: 'center' },
  senders: { ...typography.ipadList.body, textAlign: 'center' },
  // The pane's width, so a long label or a large text size wraps inside it. The 44pt touch target
  // overhangs the frames' 32pt fill, so the margins take the overhang back to keep the frames' layout,
  // where the fill sits 27pt below the senders and 15pt above the hint.
  action: {
    alignSelf: 'stretch',
    marginTop: spacing.m * s - markOverhang + markDrop,
    marginBottom: -markOverhang - markDrop,
  },
  hint: { ...typography.ipadList.subheadline, textAlign: 'center' },
  // Where the reader's toolbar stands, at the pane's trailing edge.
  toolbar: {
    position: 'absolute',
    top: 0,
    right: 0,
    paddingTop: readerToolbarInset,
    paddingHorizontal: spacing.l,
  },
});

// Shows iPad's selection in the reader's place while the list beside it selects (#3547).
export function useSelectionPane(pane: SelectionPane | undefined) {
  const windowBar = use(WindowBarContext);
  const shown = useRef(false);
  useLayoutEffect(() => {
    if (pane !== undefined || shown.current) {
      windowBar?.showSelection(
        pane === undefined ? null : <SelectionPaneView {...pane} />,
      );
      shown.current = pane !== undefined;
    }
  });
  useLayoutEffect(
    () => () => {
      windowBar?.showSelection(null);
    },
    [windowBar],
  );
}

// The list's selection, standing over the reader beside it.
export function SelectionPaneHost({
  windowBar,
}: {
  readonly windowBar: ReturnType<typeof createWindowBar>;
}) {
  const pane = useSyncExternalStore(windowBar.subscribe, windowBar.selection);
  // VoiceOver reads the pane alone, not the reader it covers.
  return pane === null ? null : (
    <View
      accessibilityViewIsModal
      style={StyleSheet.absoluteFill}>
      {pane}
    </View>
  );
}

// The Bulk Selection frames' reading pane: the stack, how many messages and from whom, Mark as Read
// and Pin, and the hint, with Archive and Delete in the reader's toolbar.
function SelectionPaneView({
  count,
  senders,
  items,
  pin,
  onItem,
  onPin,
}: SelectionPane) {
  const colors = usePalette();
  const { t } = useLocalization();
  const [mark, ...organize] = items;
  return (
    <SafeAreaView
      edges={{ top: true }}
      testID="selection-pane"
      style={[styles.fill, { backgroundColor: colors.surfaceContent }]}>
      <View style={styles.fill}>
        <View style={styles.content}>
          <View style={[styles.stack, { backgroundColor: colors.fillQuiet }]}>
            <SFSymbol
              name="tray.2"
              size={29}
              color={colors.textSecondary}
            />
          </View>
          <Text
            accessibilityRole="header"
            style={[styles.title, { color: colors.textPrimary }]}>
            {t('selection.selected', { count })}
          </Text>
          {senders.length === 0 ? null : (
            <Text
              numberOfLines={2}
              style={[styles.senders, { color: colors.textSecondary }]}>
              {senders.join(', ')}
            </Text>
          )}
          <Host
            matchContents={{ vertical: true }}
            alignment="center"
            style={styles.action}>
            <HStack spacing={8 * s}>
              {mark === undefined ? null : (
                <PaneButton
                  item={{
                    ...mark,
                    // The frames' Mark as Read shows an open envelope.
                    symbol:
                      mark.id === 'read' ? 'envelope.open' : 'envelope.badge',
                  }}
                  symbolSize={10}
                  onItem={onItem}
                />
              )}
              <PaneButton
                item={pin}
                symbolSize={11}
                onItem={onPin}
              />
            </HStack>
          </Host>
          {/* The buttons' touch targets reach under the hint, which takes no touches. */}
          <Text
            pointerEvents="none"
            style={[styles.hint, { color: colors.textSecondary }]}>
            {t('selection.tapHint')}
          </Text>
        </View>
        <View
          pointerEvents="box-none"
          style={styles.toolbar}>
          <Host matchContents>
            <HStack
              spacing={0}
              modifiers={[
                glassEffect({
                  glass: { variant: 'regular', interactive: true },
                  shape: 'capsule',
                }),
              ]}>
              {organize.map((item) => (
                <SwiftUIButton
                  key={item.id}
                  onPress={() => {
                    onItem(item.id);
                  }}
                  modifiers={[
                    accessibilityLabel(item.label),
                    accessibilityIdentifier(`selection-${item.id}`),
                    buttonStyle('plain'),
                    disabled(!item.enabled),
                  ]}>
                  <Image
                    systemName={item.symbol}
                    size={scaledToolbar.symbol}
                    color={
                      item.enabled ? colors.textPrimary : colors.textDisabled
                    }
                    modifiers={[
                      // 44pt square, the touch target, around the frame's 32 × 28pt button.
                      frame({ width: 44, height: 44 }),
                      contentShape(shapes.rectangle()),
                    ]}
                  />
                </SwiftUIButton>
              ))}
            </HStack>
          </Host>
        </View>
      </View>
    </SafeAreaView>
  );
}

// One of the pane's buttons: at least the frames' 130 × 32pt fill, growing with a longer label or a
// larger text size, inside a 44pt touch target.
function PaneButton({
  item,
  symbolSize,
  onItem,
}: {
  readonly item: Item;
  readonly symbolSize: number;
  readonly onItem: (id: string) => void;
}) {
  const colors = usePalette();
  const ink = item.enabled ? colors.textPrimary : colors.textDisabled;
  return (
    <SwiftUIButton
      modifiers={[
        accessibilityLabel(item.label),
        accessibilityIdentifier(`selection-${item.id}`),
        buttonStyle('plain'),
        disabled(!item.enabled),
      ]}
      onPress={() => {
        onItem(item.id);
      }}>
      <HStack
        // With the symbols' side bearings, the frames' 9–11pt gap between symbol and label.
        spacing={6 * s}
        modifiers={[
          padding({ horizontal: 14 * s }),
          // The frames start each button's symbol and label at its leading edge.
          frame({
            minWidth: 130 * s,
            minHeight: markHeight,
            alignment: 'leading',
          }),
          background(
            item.enabled ? colors.fillQuiet : colors.fillDisabled,
            markShape,
          ),
          frame({ minHeight: 44 }),
          contentShape(shapes.rectangle()),
        ]}>
        <Image
          systemName={item.symbol}
          size={symbolSize}
          color={ink}
        />
        <SwiftUIText
          modifiers={[
            font({ textStyle: 'subheadline' }),
            foregroundStyle(ink),
          ]}>
          {item.label}
        </SwiftUIText>
      </HStack>
    </SwiftUIButton>
  );
}
