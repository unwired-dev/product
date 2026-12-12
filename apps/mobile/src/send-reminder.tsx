import type { SendReminder } from '@private-email/mail-core/send-reminders';
import type { ReactElement, ReactNode } from 'react';

import {
  BottomSheet,
  DatePicker,
  Group,
  Host,
  Popover,
  RNHostView,
  Button as SwiftUIButton,
  Text as SwiftUIText,
} from '@expo/ui/swift-ui';
import {
  accessibilityAddTraits,
  background,
  buttonBorderShape,
  buttonStyle,
  contentShape,
  controlSize,
  datePickerStyle,
  font,
  foregroundStyle,
  frame,
  disabled as inactive,
  labelStyle,
  labelsHidden,
  padding,
  presentationDetents,
  presentationDragIndicator,
  shapes,
  accessibilityLabel as spokenLabel,
  tint,
} from '@expo/ui/swift-ui/modifiers';
import {
  reminderCity,
  reminderDay,
  reminderTimes,
} from '@private-email/mail-core/send-reminders';
import { radius, spacing } from '@private-email/mail-core/theme';
import { Fragment, useEffect, useState } from 'react';
import {
  AccessibilityInfo,
  Keyboard,
  ScrollView,
  StyleSheet,
  Text,
  useWindowDimensions,
  View,
} from 'react-native';

import {
  ArrowKeys,
  Button,
  ContextMenu,
  InlineButtons,
  SFSymbol,
} from './design.tsx';
import { useLocalization } from './localization.ts';
import { useNow } from './mailbox-state.ts';
import { textStyles, usePalette } from './theme.ts';

const styles = StyleSheet.create({
  banner: {
    gap: spacing.s,
    padding: spacing.m,
    borderRadius: radius.card,
    borderCurve: 'continuous',
  },
  actions: { flexDirection: 'row', flexWrap: 'wrap', gap: spacing.s },
  choices: { gap: spacing.m, padding: spacing.l },
  // The sheet's empty host stays out of the trigger's row, whose gap would move the trigger.
  sheetHost: { position: 'absolute' },
  // The frame's width, which keeps the time zone line on one line (#2147).
  popover: { width: 359 },
  header: { flexDirection: 'row', alignItems: 'center', gap: spacing.s },
  title: { ...textStyles.subheadlineEmphasized },
  sheetTitle: { ...textStyles.headline, textAlign: 'center' },
  group: { borderRadius: radius.card, borderCurve: 'continuous' },
  row: {
    minHeight: 44,
    flexDirection: 'row',
    alignItems: 'center',
    gap: spacing.m,
    paddingHorizontal: spacing.m,
    paddingVertical: spacing.s,
    borderRadius: radius.control,
    borderCurve: 'continuous',
  },
  rowText: { flex: 1 },
  // The frames' footer lines: a small 14pt symbol 6pt before the text, inset 4pt in the iPhone sheet.
  line: { flexDirection: 'row', alignItems: 'center', gap: 6 },
  sheetLine: { paddingLeft: spacing.xs },
  divider: { height: 1 },
  buttons: { flexDirection: 'row', justifyContent: 'flex-end', gap: spacing.s },
  pickerHeader: { flexDirection: 'row', alignItems: 'center', gap: spacing.m },
  // The iPhone frame's title bar sits 29pt below the sheet's top, its rows 14pt apart.
  sheetPicker: { paddingTop: 29, gap: 14 },
  popoverPicker: { gap: spacing.s },
});

// `at` as `options`, with their time zone, name it in the person's language.
const formatAt = (
  locale: string,
  at: number | undefined,
  options: Intl.DateTimeFormatOptions,
) => new Intl.DateTimeFormat(locale, options).format(at);

// The popover's Cancel: primary text on the quiet fill, which the system's bordered style draws too
// strong.
function CancelButton({ onPress }: { readonly onPress: () => void }) {
  const { t } = useLocalization();
  const colors = usePalette();
  const shape = shapes.roundedRectangle({ cornerRadius: radius.control });
  return (
    <Host matchContents>
      <SwiftUIButton
        onPress={onPress}
        modifiers={[buttonStyle('plain'), background(colors.fillQuiet, shape)]}>
        <SwiftUIText
          modifiers={[
            font({ textStyle: 'subheadline' }),
            foregroundStyle(colors.textPrimary),
            padding({ horizontal: 12, vertical: 7 }),
            contentShape(shape),
          ]}>
          {t('common.cancel')}
        </SwiftUIText>
      </SwiftUIButton>
    </Host>
  );
}

// A row of the choices as the system button's label, so the system draws its press (#3135). The
// iPad popover's chosen row is filled and carries the selected trait (#3157). A text size changed
// while the choices are open keeps the hosted row's old height; a fresh host measures it again.
function RowButton({
  label,
  selected = false,
  onPress,
  children,
}: {
  readonly label: string;
  readonly selected?: boolean;
  readonly onPress: () => void;
  readonly children: ReactNode;
}) {
  const { fontScale } = useWindowDimensions();
  const colors = usePalette();
  return (
    <Host
      key={fontScale}
      matchContents={{ vertical: true }}>
      <SwiftUIButton
        onPress={onPress}
        modifiers={[
          buttonStyle('plain'),
          spokenLabel(label),
          ...(selected ? [accessibilityAddTraits(['isSelected'])] : []),
        ]}>
        <RNHostView
          boundedByHost
          matchContents={{ vertical: true }}>
          <View
            accessibilityElementsHidden
            style={[
              styles.row,
              selected && { backgroundColor: colors.accentSelectionSubtle },
            ]}>
            {children}
          </View>
        </RNHostView>
      </SwiftUIButton>
    </Host>
  );
}

// Choose Date and Time…: the system's calendar and time from `start`, in the device's time zone,
// then the zone line and Set Reminder. Days before today can't be chosen, and Set Reminder waits
// for a time that has not passed, checking again when pressed. Back returns to the times.
function ReminderDateTime({
  popover,
  start,
  zone,
  onBack,
  onSet,
  onClose,
}: {
  readonly popover: boolean;
  readonly start: number;
  readonly zone: (at: number) => ReactElement;
  readonly onBack: () => void;
  readonly onSet: (dueAt: number) => void;
  readonly onClose: () => void;
}) {
  const { t } = useLocalization();
  const colors = usePalette();
  const [at, setAt] = useState(start);
  // The latest instant Set Reminder found passed, so a time that passed while open shows it.
  const [checked, setChecked] = useState(0);
  const current = useNow();
  const passed = at <= Math.max(current, checked);
  useEffect(() => {
    if (passed) {
      AccessibilityInfo.announceForAccessibility(
        t('drafts.reminder.timePassed'),
      );
    }
  }, [passed, t]);
  const set = () => {
    const now = Date.now();
    if (at <= now) {
      setChecked(now);
    } else {
      onSet(at);
    }
  };
  const setLabel = (
    <SwiftUIText
      modifiers={[
        popover
          ? font({ textStyle: 'subheadline', weight: 'semibold' })
          : font({ textStyle: 'headline' }),
        ...(popover ? [] : [frame({ maxWidth: Infinity })]),
      ]}>
      {t('drafts.reminder.set')}
    </SwiftUIText>
  );
  return (
    <ArrowKeys
      onReturn={set}
      contentStyle={[
        styles.choices,
        popover ? [styles.popover, styles.popoverPicker] : styles.sheetPicker,
      ]}>
      <View style={styles.pickerHeader}>
        <Host matchContents>
          <SwiftUIButton
            label={t('message.back')}
            systemImage="chevron.left"
            onPress={onBack}
            modifiers={[
              labelStyle('iconOnly'),
              buttonStyle(popover ? 'bordered' : 'glass'),
              buttonBorderShape('circle'),
              ...(popover ? [] : [controlSize('large')]),
              tint(colors.textPrimary),
            ]}
          />
        </Host>
        <Text
          accessibilityRole="header"
          style={[
            popover ? styles.title : styles.sheetTitle,
            styles.rowText,
            { color: colors.textPrimary },
          ]}>
          {t('drafts.reminder.title')}
        </Text>
        {/* Balances Back, so the iPhone title stays centred. */}
        {popover ? null : <View style={{ width: 44 }} />}
      </View>
      <Host matchContents={{ vertical: true }}>
        <DatePicker
          title={t('drafts.reminder.title')}
          selection={new Date(at)}
          range={{ start: new Date(new Date(current).setHours(0, 0, 0, 0)) }}
          displayedComponents={['date', 'hourAndMinute']}
          onDateChange={(date) => {
            setAt(date.getTime());
          }}
          modifiers={[
            datePickerStyle('graphical'),
            labelsHidden(),
            tint(colors.accentFill),
          ]}
        />
      </Host>
      {passed ? (
        <View style={[styles.line, !popover && styles.sheetLine]}>
          <SFSymbol
            name="exclamationmark.triangle.fill"
            size={14}
            scale="small"
            color={colors.statusDestructive}
          />
          <Text
            style={[textStyles.footnote, { color: colors.statusDestructive }]}>
            {t('drafts.reminder.timePassed')}
          </Text>
        </View>
      ) : null}
      {zone(at)}
      {popover ? (
        <View style={styles.buttons}>
          <CancelButton onPress={onClose} />
          <Host matchContents>
            <SwiftUIButton
              onPress={set}
              modifiers={[
                buttonStyle('borderedProminent'),
                buttonBorderShape('roundedRectangle'),
                tint(colors.accentFill),
                inactive(passed),
              ]}>
              {setLabel}
            </SwiftUIButton>
          </Host>
        </View>
      ) : (
        <Host matchContents={{ vertical: true }}>
          <SwiftUIButton
            onPress={set}
            modifiers={[
              buttonStyle('borderedProminent'),
              buttonBorderShape('capsule'),
              controlSize('large'),
              tint(colors.accentFill),
              inactive(passed),
            ]}>
            {setLabel}
          </SwiftUIButton>
        </Host>
      )}
    </ArrowKeys>
  );
}

// The reminder choices from now in the device's time zone, under the note that a reminder never
// sends. In the iPad popover a choice is selected and Set Reminder sets it; on iPhone a row sets it.
// Choose Date and Time… shows the picker in their place, starting at the `stored` reminder or
// Tomorrow Morning.
function ReminderChoices({
  popover,
  stored,
  picking,
  onPicking,
  onRemind,
  onClose,
}: {
  readonly popover: boolean;
  readonly stored: number | undefined;
  readonly picking: boolean;
  readonly onPicking: (picking: boolean) => void;
  readonly onRemind: (dueAt: number, timeZone: string) => void;
  readonly onClose: () => void;
}) {
  const { t, settings } = useLocalization();
  const colors = usePalette();
  // oxlint-disable-next-line react/hook-use-state -- One presentation keeps the times it opened with.
  const [{ opened, timeZone, times }] = useState(() => {
    const zone = Intl.DateTimeFormat().resolvedOptions().timeZone;
    const at = Date.now();
    return {
      opened: at,
      timeZone: zone,
      times: reminderTimes(at, zone),
    };
  });
  const tomorrow = times.find(({ time }) => time === 'tomorrowMorning')?.dueAt;
  const [selected, setSelected] = useState(tomorrow);
  const time = (at: number) =>
    formatAt(settings.locale, at, {
      timeZone,
      hour: 'numeric',
      minute: '2-digit',
    });
  // The zone's long name is what naming it adds to the date: Hermes on Apple splits formatToParts at
  // every space, so its timeZoneName part is only the name's first word (#2147).
  const zoneName = (at: number | undefined) =>
    formatAt(settings.locale, at, { timeZone, timeZoneName: 'long' })
      .replace(formatAt(settings.locale, at, { timeZone }), '')
      .replaceAll(/^[\s,،]+|[\s,،]+$/gu, '') || timeZone;
  // The popover sets the zone line off with a divider.
  const zone = (at: number | undefined) => (
    <>
      {popover ? (
        <View style={[styles.divider, { backgroundColor: colors.separator }]} />
      ) : null}
      <View style={[styles.line, !popover && styles.sheetLine]}>
        <SFSymbol
          name="clock"
          size={14}
          scale="small"
          color={colors.textSecondary}
        />
        <Text style={[textStyles.footnote, { color: colors.textSecondary }]}>
          {t('drafts.reminder.zone', {
            zone: zoneName(at),
            city: reminderCity(timeZone),
          })}
        </Text>
      </View>
    </>
  );
  const choose = (dueAt: number) => {
    onClose();
    onRemind(dueAt, timeZone);
  };
  if (picking) {
    return (
      <ReminderDateTime
        popover={popover}
        start={stored ?? tomorrow ?? opened}
        zone={zone}
        onBack={() => {
          onPicking(false);
        }}
        onSet={choose}
        onClose={onClose}
      />
    );
  }
  // The iPhone sheet sets its rows apart with full-width separators, as its frames draw.
  const separator = (index: number) =>
    popover || index === 0 ? null : (
      <View style={[styles.divider, { backgroundColor: colors.separator }]} />
    );
  const rows = times.map(({ time: choice, dueAt }, index) => {
    const title = t(`drafts.reminder.${choice}`);
    const today = choice === 'thisEvening';
    const date = formatAt(settings.locale, dueAt, {
      timeZone,
      weekday: 'short',
      day: 'numeric',
      month: 'short',
    });
    // iPad names the day and date beneath the choice; iPhone shows the time beside it, and Next
    // Week's date.
    let when = time(dueAt);
    if (popover && today) {
      when = t('drafts.reminder.todayAt', { time: when });
    } else if (popover) {
      when = t('drafts.reminder.dateAt', { date, time: when });
    } else if (choice === 'nextWeek') {
      when = date;
    } else if (!today) {
      when = t('drafts.reminder.dayAt', {
        day: formatAt(settings.locale, dueAt, { timeZone, weekday: 'short' }),
        time: when,
      });
    }
    const checked = selected === dueAt;
    let symbol = 'clock';
    if (choice === 'thisWeekend' || choice === 'nextWeek') {
      symbol = 'calendar';
    }
    if (popover) {
      symbol = checked ? 'largecircle.fill.circle' : 'circle';
    }
    const content = (
      <>
        <SFSymbol
          name={symbol}
          color={colors.textPrimary}
        />
        <View style={styles.rowText}>
          <Text style={[textStyles.body, { color: colors.textPrimary }]}>
            {title}
          </Text>
          {popover ? (
            <Text
              style={[textStyles.footnote, { color: colors.textSecondary }]}>
              {when}
            </Text>
          ) : null}
        </View>
        {popover ? null : (
          <Text style={[textStyles.body, { color: colors.textSecondary }]}>
            {when}
          </Text>
        )}
      </>
    );
    return (
      <Fragment key={choice}>
        {separator(index)}
        <RowButton
          label={`${title}, ${when}`}
          selected={popover && checked}
          onPress={() => {
            if (popover) {
              setSelected(dueAt);
            } else {
              choose(dueAt);
            }
          }}>
          {content}
        </RowButton>
      </Fragment>
    );
  });
  return (
    <View style={[styles.choices, popover && styles.popover]}>
      <View style={styles.header}>
        {popover ? (
          <SFSymbol
            name="bell"
            color={colors.textPrimary}
          />
        ) : null}
        <Text
          accessibilityRole="header"
          style={[
            popover ? styles.title : styles.sheetTitle,
            styles.rowText,
            { color: colors.textPrimary },
          ]}>
          {t('drafts.reminder.title')}
        </Text>
      </View>
      <Text style={[textStyles.footnote, { color: colors.textSecondary }]}>
        {t('drafts.reminder.explanation')}
      </Text>
      <View
        style={[
          styles.group,
          popover ? null : { backgroundColor: colors.surfaceContent },
        ]}>
        {rows}
        {separator(times.length)}
        <RowButton
          label={t('drafts.reminder.chooseDateAndTime')}
          onPress={() => {
            // Let the picker handle Return instead of the focused composer field.
            Keyboard.dismiss();
            onPicking(true);
          }}>
          <SFSymbol
            name={popover ? 'calendar' : 'calendar.badge.clock'}
            scale={popover ? 'small' : undefined}
            color={colors.textPrimary}
          />
          <Text
            style={[
              textStyles.body,
              styles.rowText,
              { color: colors.textPrimary },
            ]}>
            {t('drafts.reminder.chooseDateAndTime')}
          </Text>
        </RowButton>
      </View>
      {zone(selected)}
      {popover ? (
        <View style={styles.buttons}>
          <CancelButton onPress={onClose} />
          <Host matchContents>
            <SwiftUIButton
              label={t('drafts.reminder.set')}
              onPress={() => {
                if (selected !== undefined) {
                  choose(selected);
                }
              }}
              modifiers={[
                buttonStyle('borderedProminent'),
                buttonBorderShape('roundedRectangle'),
                font({ textStyle: 'subheadline', weight: 'semibold' }),
                tint(colors.accentFill),
              ]}
            />
          </Host>
        </View>
      ) : null}
    </View>
  );
}

// Presents the reminder choices while `open`: a popover from `trigger` on iPad, a sheet on iPhone.
// Choose Date and Time… shows the picker in the same presentation; the iPhone sheet grows to fit it.
// The iPhone sheet scrolls at larger text sizes.
function ReminderPicker({
  open,
  popover,
  stored,
  trigger,
  onRemind,
  onClose,
}: {
  readonly open: boolean;
  readonly popover: boolean;
  readonly stored: number | undefined;
  readonly trigger: ReactElement;
  readonly onRemind: (dueAt: number, timeZone: string) => void;
  readonly onClose: () => void;
}) {
  const [picking, setPicking] = useState(false);
  // The picker's height, which the iPhone sheet grows to.
  const [height, setHeight] = useState<{ height: number }>();
  const close = () => {
    setPicking(false);
    onClose();
  };
  const dismiss = (presented: boolean) => {
    if (!presented) {
      close();
    }
  };
  // The sheet's one detent, also selected: SwiftUI keeps the selection a removed detent left.
  const detent = picking ? (height ?? 'large') : 'medium';
  // Each presentation offers the times from when it opened.
  let choices = open ? (
    <ReminderChoices
      popover={popover}
      stored={stored}
      picking={picking}
      onPicking={setPicking}
      onRemind={onRemind}
      onClose={close}
    />
  ) : null;
  if (!popover) {
    choices = (
      <ScrollView
        onContentSizeChange={(_, contentHeight) => {
          if (picking) {
            setHeight({ height: contentHeight });
          }
        }}>
        {choices}
      </ScrollView>
    );
  }
  return popover ? (
    <Host matchContents>
      <Popover
        arrowEdge="top"
        isPresented={open}
        onIsPresentedChange={dismiss}>
        <Popover.Trigger>
          <RNHostView matchContents>{trigger}</RNHostView>
        </Popover.Trigger>
        <Popover.Content>
          <RNHostView matchContents>{choices ?? <View />}</RNHostView>
        </Popover.Content>
      </Popover>
    </Host>
  ) : (
    <>
      {trigger}
      <Host
        matchContents
        style={styles.sheetHost}>
        <BottomSheet
          isPresented={open}
          onIsPresentedChange={dismiss}>
          <Group
            modifiers={[
              presentationDetents([detent], { selection: detent }),
              presentationDragIndicator('visible'),
            ]}>
            <RNHostView>{choices ?? <View />}</RNHostView>
          </Group>
        </BottomSheet>
      </Host>
    </>
  );
}

// Send's menu, which a long press opens: Send Now sends without the Undo Send Window, and Remind Me
// to Send… opens the reminder choices from Send. A tap still sends.
export function SendMenu({
  popover,
  stored,
  disabled,
  sendNow,
  onSendNow,
  onRemind,
  children,
}: {
  readonly popover: boolean;
  // When the Draft's reminder is due, where Choose Date and Time… starts.
  readonly stored: number | undefined;
  readonly disabled: boolean;
  // Whether Send Now is unavailable, and the file it waits for while one is still being added.
  readonly sendNow: Readonly<{
    disabled: boolean;
    waiting: string | undefined;
  }>;
  readonly onSendNow: () => void;
  readonly onRemind: (dueAt: number, timeZone: string) => void;
  // The Send button.
  readonly children: ReactElement;
}) {
  const { t } = useLocalization();
  const [open, setOpen] = useState(false);
  return (
    <ReminderPicker
      open={open}
      popover={popover}
      stored={stored}
      onRemind={onRemind}
      onClose={() => {
        setOpen(false);
      }}
      trigger={
        <ContextMenu
          previewRadius={popover ? radius.control : 22}
          sections={[
            {
              items: [
                {
                  key: 'sendNow',
                  title: t('drafts.sendNow.title'),
                  subtitle:
                    sendNow.waiting === undefined
                      ? t('drafts.sendNow.detail')
                      : t('drafts.sendNow.waiting', { name: sendNow.waiting }),
                  symbol: '',
                  disabled: sendNow.disabled,
                  run: onSendNow,
                },
              ],
            },
            {
              items: [
                {
                  key: 'remind',
                  title: t('drafts.reminder.remindMeToSend'),
                  subtitle: t('drafts.reminder.detail'),
                  symbol: 'bell',
                  disabled,
                  run: () => {
                    setOpen(true);
                  },
                },
              ],
            },
          ]}>
          {children}
        </ContextMenu>
      }
    />
  );
}

// The Draft's own banner: when its reminder is due, with Change and Remove Reminder.
export function ReminderBanner({
  reminder,
  popover,
  disabled,
  onRemind,
  onRemove,
}: {
  readonly reminder: SendReminder;
  readonly popover: boolean;
  readonly disabled: boolean;
  readonly onRemind: (dueAt: number, timeZone: string) => void;
  readonly onRemove: () => void;
}) {
  const { t, settings } = useLocalization();
  const colors = usePalette();
  const [open, setOpen] = useState(false);
  const { dueAt, timeZone } = reminder;
  const when = {
    time: formatAt(settings.locale, dueAt, {
      timeZone,
      hour: '2-digit',
      minute: '2-digit',
    }),
    city: reminderCity(timeZone),
  };
  const now = useNow();
  const day = reminderDay(reminder, now);
  let message = t('drafts.reminder.on', {
    ...when,
    date: formatAt(settings.locale, dueAt, {
      timeZone,
      weekday: 'short',
      day: 'numeric',
      month: 'short',
    }),
  });
  if (day === 0) {
    message = t('drafts.reminder.today', when);
  } else if (day === 1) {
    message = t('drafts.reminder.tomorrow', when);
  }
  return (
    <View style={[styles.banner, { backgroundColor: colors.fillQuiet }]}>
      <View accessible>
        <Text style={[textStyles.subheadline, { color: colors.textPrimary }]}>
          {message}
        </Text>
        <Text style={[textStyles.footnote, { color: colors.textSecondary }]}>
          {t(now < dueAt ? 'drafts.reminder.note' : 'drafts.reminder.due')}
        </Text>
      </View>
      <View style={styles.actions}>
        <InlineButtons value>
          <ReminderPicker
            open={open}
            popover={popover}
            stored={dueAt}
            onRemind={onRemind}
            onClose={() => {
              setOpen(false);
            }}
            trigger={
              <Button
                size="compact"
                disabled={disabled}
                label={t('drafts.reminder.change')}
                onPress={() => {
                  setOpen(true);
                }}
              />
            }
          />
          <Button
            size="compact"
            disabled={disabled}
            label={t('drafts.reminder.remove')}
            onPress={onRemove}
          />
        </InlineButtons>
      </View>
    </View>
  );
}
