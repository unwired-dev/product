import type { Translate } from '@private-email/localization';

import { StyleSheet, Text, View } from 'react-native';

import { Button, SFSymbol } from './design.tsx';
import { Label } from './label.tsx';
import { useLocalization } from './localization.ts';
import { windowHost } from './settings-window-client.ts';
import { textStyles, usePalette } from './theme.ts';

// A key cap's symbol and the name VoiceOver reads for it; a letter key reads as itself.
const modifiers = new Map<
  string,
  'command' | 'shift' | 'delete' | 'return' | 'down' | 'escape' | 'slash'
>([
  ['⌘', 'command'],
  ['⇧', 'shift'],
  ['⌫', 'delete'],
  ['↩', 'return'],
  ['↓', 'down'],
  ['esc', 'escape'],
  ['/', 'slash'],
]);

// The keys as VoiceOver reads them, such as "Shift R".
export const spokenKeys = (keys: readonly string[], t: Translate) =>
  keys
    .map((key) => {
      const name = modifiers.get(key);
      return name === undefined ? key : t(`shortcuts.key.${name}`);
    })
    .join(' ');

// The approved Keyboard Shortcuts sheet's groups, in its order. Only shortcuts that work are
// listed: its Open Thread (Return) and Snooze (S) rows wait for their behavior. Writing Tools (/)
// is the composer's Slash Command Menu, which lists them while Mail Assistance is on.
const groups = [
  {
    column: 0,
    group: 'navigate',
    rows: [
      ['nextMessage', ['J']],
      ['previousMessage', ['K']],
      ['allInboxes', ['⌘', '1']],
      ['search', ['⌘', 'F']],
      ['commandPalette', ['⌘', 'K']],
    ],
  },
  {
    column: 0,
    group: 'select',
    rows: [
      ['extendSelection', ['⇧', '↓']],
      ['selectAll', ['⌘', 'A']],
      ['clearSelection', ['esc']],
    ],
  },
  {
    column: 1,
    group: 'act',
    rows: [
      ['archive', ['E']],
      ['delete', ['⌫']],
      ['reply', ['R']],
      ['replyAll', ['⇧', 'R']],
      ['forward', ['F']],
      ['pin', ['⇧', 'L']],
      ['moveTo', ['V']],
      ['undo', ['⌘', 'Z']],
    ],
  },
  {
    column: 1,
    group: 'compose',
    rows: [
      ['newMessage', ['⌘', 'N']],
      ['send', ['⌘', '↩']],
      ['writingTools', ['/']],
    ],
  },
] as const;

const styles = StyleSheet.create({
  sheet: { padding: 28, gap: 14 },
  header: {
    flexDirection: 'row',
    alignItems: 'center',
    justifyContent: 'space-between',
  },
  title: textStyles.title2,
  columns: { flexDirection: 'row', gap: 32 },
  column: { flex: 1, gap: 14 },
  group: { gap: 4 },
  groupTitle: textStyles.subheadlineEmphasized,
  row: {
    flexDirection: 'row',
    alignItems: 'center',
    justifyContent: 'space-between',
    height: 26,
  },
  label: textStyles.body,
  keys: { flexDirection: 'row', gap: 4 },
  key: {
    minWidth: 22,
    height: 22,
    borderRadius: 5,
    alignItems: 'center',
    justifyContent: 'center',
    paddingHorizontal: 6,
  },
  keyText: textStyles.subheadlineEmphasized,
  // The frames' Return key cap draws the SF Symbol in a 15pt slot.
  returnSymbol: { width: 15, height: 14 },
});

function Row({
  label,
  keys,
  t,
}: {
  readonly label: string;
  readonly keys: readonly string[];
  readonly t: Translate;
}) {
  const colors = usePalette();
  return (
    // One text element VoiceOver reads as the label and its keys.
    <View
      accessible
      accessibilityRole="text"
      accessibilityLabel={`${label}, ${spokenKeys(keys, t)}`}
      style={styles.row}>
      <Text style={[styles.label, { color: colors.textPrimary }]}>{label}</Text>
      <View style={styles.keys}>
        {keys.map((key) => (
          <View
            key={key}
            style={[styles.key, { backgroundColor: colors.fillQuiet }]}>
            {key === '↩' ? (
              <SFSymbol
                name="return"
                color={colors.textPrimary}
                size={11}
                semibold
                style={styles.returnSymbol}
              />
            ) : (
              <Text style={[styles.keyText, { color: colors.textPrimary }]}>
                {key}
              </Text>
            )}
          </View>
        ))}
      </View>
    </View>
  );
}

// Help › Keyboard Shortcuts' sheet on an Inbox window, in its own React root: the keys that work in
// the Inbox. Done or Escape ends it; AppKit sizes the sheet to it.
export function KeyboardShortcutsSheet({
  window,
}: {
  readonly window: string;
}) {
  const colors = usePalette();
  const { t } = useLocalization();
  return (
    <View
      // Without a surface of its own, the sheet stays white in Dark (#1923).
      style={[styles.sheet, { backgroundColor: colors.surfaceContent }]}
      onLayout={({ nativeEvent }) => {
        windowHost()?.fitSheet(window, nativeEvent.layout.height);
      }}>
      <View style={styles.header}>
        <Label
          accessibilityRole="header"
          style={[styles.title, { color: colors.textPrimary }]}>
          {t('shortcuts.title')}
        </Label>
        <Button
          isCancel
          label={t('common.done')}
          onPress={() => {
            windowHost()?.closeSheet(window);
          }}
        />
      </View>
      <View style={styles.columns}>
        {[0, 1].map((column) => (
          <View
            key={column}
            style={styles.column}>
            {groups
              .filter((group) => group.column === column)
              .map(({ group, rows }) => (
                <View
                  key={group}
                  style={styles.group}>
                  <Label
                    accessibilityRole="header"
                    style={[
                      styles.groupTitle,
                      { color: colors.textSecondary },
                    ]}>
                    {t(`shortcuts.group.${group}`)}
                  </Label>
                  {rows.map(([name, keys]) => (
                    <Row
                      key={name}
                      keys={keys}
                      label={t(`shortcuts.row.${name}`)}
                      t={t}
                    />
                  ))}
                </View>
              ))}
          </View>
        ))}
      </View>
    </View>
  );
}
