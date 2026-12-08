import type { Translate } from '@private-email/localization';

import { radius, spacing } from '@private-email/mail-core/theme';
import { useState } from 'react';
import { Pressable, StyleSheet, View } from 'react-native';

import { useMenuCommand } from './command-palette.tsx';
import { Button, Glass } from './design.tsx';
import { Label } from './label.tsx';
import { useLocalization } from './localization.ts';
import { textStyles, usePalette } from './theme.ts';

// A key cap's symbol and the name VoiceOver reads for it; a letter key reads as itself.
const modifiers = {
  '⌘': 'command',
  '⇧': 'shift',
  '⌫': 'delete',
  '↩': 'return',
  '↓': 'down',
  esc: 'escape',
} as const;

// The approved Keyboard Shortcuts sheet's groups, in its order. Only shortcuts that work are
// listed: its Open Thread (Return) and Snooze (S) rows wait for their behavior.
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
  layer: {
    ...StyleSheet.absoluteFillObject,
    zIndex: 20,
    alignItems: 'center',
    justifyContent: 'center',
  },
  sheet: { width: 760, padding: 28, gap: spacing.l },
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
});

function Row({
  label,
  keys,
  t,
}: {
  readonly label: string;
  readonly keys: readonly (keyof typeof modifiers | string)[];
  readonly t: Translate;
}) {
  const colors = usePalette();
  const spoken = keys.map((key) =>
    key in modifiers
      ? t(`shortcuts.key.${modifiers[key as keyof typeof modifiers]}`)
      : key,
  );
  return (
    <View
      accessible
      accessibilityLabel={`${label}, ${spoken.join(' ')}`}
      style={styles.row}>
      <Label style={[styles.label, { color: colors.textPrimary }]}>
        {label}
      </Label>
      <View style={styles.keys}>
        {keys.map((key) => (
          <View
            key={key}
            style={[styles.key, { backgroundColor: colors.fillQuiet }]}>
            <Label style={[styles.keyText, { color: colors.textPrimary }]}>
              {key}
            </Label>
          </View>
        ))}
      </View>
    </View>
  );
}

// Help › Keyboard Shortcuts, the window's sheet listing the keys that work in the Inbox. A click
// outside the sheet, Done or Escape closes it.
export function KeyboardShortcuts() {
  const [open, setOpen] = useState(false);
  const colors = usePalette();
  const { t } = useLocalization();
  useMenuCommand('shortcuts', () => {
    setOpen(true);
  });
  if (!open) {
    return null;
  }
  const close = () => {
    setOpen(false);
  };
  return (
    <View style={styles.layer}>
      <Pressable
        accessibilityLabel={t('shortcuts.close')}
        accessibilityRole="button"
        onPress={close}
        style={[StyleSheet.absoluteFill, { backgroundColor: colors.scrimMac }]}
      />
      <View style={styles.sheet}>
        <Glass
          cornerRadius={radius.alertMac}
          panel
        />
        <View style={styles.header}>
          <Label
            accessibilityRole="header"
            style={[styles.title, { color: colors.textPrimary }]}>
            {t('shortcuts.title')}
          </Label>
          <Button
            isCancel
            label={t('shortcuts.done')}
            onPress={close}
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
    </View>
  );
}
