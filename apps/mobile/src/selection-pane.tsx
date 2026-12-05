import {
  ipadListScale,
  spacing,
  typography,
} from '@private-email/mail-core/theme';
import { use, useLayoutEffect, useRef, useSyncExternalStore } from 'react';
import { Pressable, StyleSheet, Text, View } from 'react-native';
import { SafeAreaView } from 'react-native-screens/experimental';

import type { createWindowBar } from './inbox-bar.tsx';

import { GlassGroup, SFSymbol, ToolbarButton } from './design.tsx';
import { WindowBarContext } from './inbox-bar.tsx';
import { useLocalization } from './localization.ts';
import { readerToolbarInset } from './organize.tsx';
import { usePalette } from './theme.ts';

type Item = Readonly<{
  id: string;
  symbol: string;
  label: string;
  enabled: boolean;
}>;

export type SelectionPane = Readonly<{
  count: number;
  senders: readonly string[];
  // Mark as Read or Unread, then Archive and Delete.
  items: readonly Item[];
  onItem: (id: string) => void;
}>;

const s = ipadListScale;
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
  // At least the frames' 130 × 32pt, growing with a longer label or a larger text size.
  action: {
    marginTop: spacing.m * s,
    minWidth: 130 * s,
    minHeight: 32 * s,
    flexDirection: 'row',
    alignItems: 'center',
    gap: 8 * s,
    paddingHorizontal: 14 * s,
    borderRadius: spacing.s * s,
    borderCurve: 'continuous',
  },
  label: { ...typography.ipadList.body },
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
// and the hint, with Archive and Delete in the reader's toolbar.
function SelectionPaneView({ count, senders, items, onItem }: SelectionPane) {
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
          {mark === undefined ? null : (
            <Pressable
              accessibilityRole="button"
              accessibilityState={{ disabled: !mark.enabled }}
              disabled={!mark.enabled}
              hitSlop={(44 - styles.action.minHeight) / 2}
              onPress={() => {
                onItem(mark.id);
              }}
              testID={`selection-${mark.id}`}
              style={({ pressed }) => [
                styles.action,
                {
                  backgroundColor: pressed
                    ? colors.accentSelectionSubtle
                    : colors.fillQuiet,
                  opacity: mark.enabled ? 1 : 0.4,
                },
              ]}>
              <SFSymbol
                // The frames' Mark as Read shows an open envelope.
                name={mark.id === 'read' ? 'envelope.open' : mark.symbol}
                size={10}
                color={colors.textPrimary}
              />
              <Text style={[styles.label, { color: colors.textPrimary }]}>
                {mark.label}
              </Text>
            </Pressable>
          )}
          <Text style={[styles.hint, { color: colors.textSecondary }]}>
            {t('selection.tapHint')}
          </Text>
        </View>
        <View
          pointerEvents="box-none"
          style={styles.toolbar}>
          <GlassGroup
            scaled
            pointerEvents="box-none">
            {organize.map((item) => (
              <ToolbarButton
                key={item.id}
                icon={item.symbol}
                label={item.label}
                disabled={!item.enabled}
                onPress={() => {
                  onItem(item.id);
                }}
              />
            ))}
          </GlassGroup>
        </View>
      </View>
    </SafeAreaView>
  );
}
