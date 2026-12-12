import type { Message } from '@private-email/mail-core';
import type { Command } from '@private-email/mail-core/commands';
import type { Draft } from '@private-email/mail-core/drafts';
import type { ImapMessage } from '@private-email/mail-core/imap-inbox';
import type { GmailMessage } from '@private-email/mail-core/inbox-store';
import type { ReactNode } from 'react';

import { commandTarget } from '@private-email/mail-core/commands';
import {
  messageCommands,
  readerRowMenu,
  rowContextMenu,
} from '@private-email/mail-core/context-menu';
import { draftRowLabel, draftSummary } from '@private-email/mail-core/drafts';
import {
  messageRowLabel,
  messageRowPreview,
} from '@private-email/mail-core/mailboxes';
import { previewOf, textOf } from '@private-email/mail-core/semantic-document';
import {
  memo,
  useLayoutEffect,
  useMemo,
  useRef,
  useState,
  useSyncExternalStore,
} from 'react';
import {
  ActivityIndicator,
  Pressable,
  Settings,
  Text,
  View,
} from 'react-native';

import { useCommandRegistry } from './command-palette.tsx';
import { ContextMenu, SFSymbol } from './design.tsx';
import { styles } from './inbox-styles.ts';
import { Label } from './label.tsx';
import { useLocalization, useMessageDateFormats } from './localization.ts';
import { useProfile } from './mailbox.tsx';
import { usePreviewLines } from './preview-lines.tsx';
import { usePalette } from './theme.ts';

// A row's organizing action at its provider.
export type RowAction = Readonly<{
  name: string;
  label: string;
  run: () => void;
}>;
const noActions: readonly RowAction[] = [];
const noCommands: readonly Command[] = [];
const noSubscription = () => () => undefined;

// Whether Shift was held for a click, which React Native macOS reports on the press's touch.
const shifted = (touch: object) =>
  'shiftKey' in touch && touch.shiftKey === true;

// Rows grow with macOS's sidebar icon size, as AppKit's sidebar rows do: 2pt less above and below at
// Small, 2pt more at Large. Medium, the default, is the design's row.
const sidebarInsets: Readonly<Record<string, number>> = { 1: -2, 3: 2 };
const sidebarInset = () =>
  sidebarInsets[String(Settings.get('NSTableViewDefaultSizeMode'))] ?? 0;

// The accent a row's focus ring and labels take, on its fill while selected.
const accentOf = (colors: ReturnType<typeof usePalette>, selected: boolean) =>
  selected ? colors.accentOnFill : colors.accentInk;

// A row's padding, fill and focus ring, which message and Draft rows share.
const rowStyle = (
  colors: ReturnType<typeof usePalette>,
  {
    pressed,
    focused,
    selected,
  }: Readonly<{ pressed: boolean; focused: boolean; selected: boolean }>,
) => [
  styles.row,
  {
    paddingTop: styles.row.paddingTop + sidebarInset(),
    paddingBottom: styles.row.paddingBottom + sidebarInset(),
    backgroundColor: pressed ? colors.accentSelectionSubtle : 'transparent',
    borderColor: focused ? accentOf(colors, selected) : 'transparent',
  },
  selected && { backgroundColor: colors.accentFill },
];

// fallow-ignore-start code-duplication -- iPhone and iPad draw the same paperclip: the apps share no UI package.
// A row's paperclip beside its time while it has files.
function Paperclip({
  shown,
  color,
}: {
  readonly shown: boolean;
  readonly color: string;
}) {
  return shown ? (
    <SFSymbol
      name="paperclip"
      // Two points under the time, as the frames draw it.
      size={styles.date.fontSize - 2}
      color={color}
    />
  ) : null;
}
// fallow-ignore-end code-duplication

interface MessageRowProps {
  readonly message: Message | GmailMessage | ImapMessage;
  // Shown when the Inbox holds more than one mailbox.
  readonly mailbox: string | undefined;
  // Its connection's display Color for the unread dot; without one, the accent.
  readonly unreadColor?: string | undefined;
  // Whether a search result's body is saved on this device, once known.
  readonly status: string | undefined;
  readonly selected: boolean;
  // While the list is selecting, whether the row is selected: it shows its selection circle.
  readonly checked?: boolean | undefined;
  // Whether its Thread is pinned.
  readonly pinned?: boolean | undefined;
  // A click, and whether Shift extends a selection to it.
  readonly onSelect: (extend: boolean) => void;
  // The organizing actions its provider offers, as accessibility actions.
  readonly actions?: readonly RowAction[] | undefined;
  // When the list was last read, which names the day the message arrived.
  readonly now: number;
  // The last row above the next day's divider, which draws no separator.
  readonly beforeDivider?: boolean | undefined;
  // The message's mailbox. While the row is selected, its message is open in the reader, and the
  // row's menu leads with the reader's Reply, Reply All and Forward and adds its Move to…, as on
  // iPhone and iPad.
  readonly connection: string;
}

type DrawnRowProps = Omit<MessageRowProps, 'actions'> & {
  // The actions' names and labels: a row runs one through `onRun`.
  readonly actions: readonly RowAction[];
  readonly onRun: (name: string) => void;
};

// Rows whose props are the same but for new actions with the same names and labels.
const sameRow = (
  { actions: before, ...earlier }: DrawnRowProps,
  { actions: after, ...later }: DrawnRowProps,
) => {
  const shown = new Map(Object.entries(earlier));
  const entries = Object.entries(later);
  return (
    entries.length === shown.size &&
    entries.every(
      ([key, value]) => shown.has(key) && Object.is(shown.get(key), value),
    ) &&
    before.length === after.length &&
    before.every(
      ({ name, label }, index) =>
        name === after[index]?.name && label === after[index].label,
    )
  );
};

// fallow-ignore-next-line complexity -- The row draws its own checked state while the list selects; the Mac window suite selects, checks and unchecks rows.
function DrawnRowView({
  message,
  mailbox,
  unreadColor,
  status,
  selected,
  checked,
  pinned = false,
  onSelect,
  actions,
  onRun,
  now,
  beforeDivider = false,
  connection,
}: DrawnRowProps) {
  const colors = usePalette();
  const primaryColor = selected ? colors.accentOnFill : colors.textPrimary;
  const secondaryColor = selected ? colors.accentOnFill : colors.textSecondary;
  const unread = unreadColor ?? colors.accentUnread;
  const { t } = useLocalization();
  const time = useMessageTime(message.receivedAt, now);
  const [focused, setFocused] = useState(false);
  const previewLines = usePreviewLines(useProfile());
  const attachment = 'attachment' in message && message.attachment;
  const label = messageRowLabel(t, message, { pinned, mailbox, status });
  // Only the open message's row follows the commands the reader offers.
  const registry = useCommandRegistry();
  const offered = useSyncExternalStore(
    selected ? registry.subscribe : noSubscription,
    () => (selected ? registry.getSnapshot() : noCommands),
  );
  const menu = rowContextMenu(
    t,
    message.id,
    actions.map(({ name }) => ({
      name,
      run: () => {
        onRun(name);
      },
    })),
  );
  const target = commandTarget(connection, message);
  const row = (
    <ContextMenu
      sections={
        selected
          ? readerRowMenu(t, menu, {
              target,
              commands: messageCommands(offered, target),
            })
          : menu
      }>
      <Pressable
        accessibilityActions={actions.map(({ name, label: actionLabel }) => ({
          name,
          label: actionLabel,
        }))}
        accessibilityLabel={label}
        accessibilityRole="button"
        accessibilityState={checked === undefined ? { selected } : { checked }}
        focusable
        onAccessibilityAction={({ nativeEvent }) => {
          onRun(nativeEvent.actionName);
        }}
        onBlur={() => {
          setFocused(false);
        }}
        onFocus={() => {
          setFocused(true);
        }}
        onPress={({ nativeEvent }) => {
          onSelect(shifted(nativeEvent));
        }}
        style={({ pressed }) => [
          ...rowStyle(colors, { pressed, focused, selected }),
          checked === true && {
            backgroundColor: colors.accentSelectionSubtle,
          },
        ]}>
        {({ pressed }) => (
          <>
            <View style={styles.rowHeading}>
              <Text
                style={[
                  styles.sender,
                  {
                    color: primaryColor,
                    fontWeight: message.unread ? '600' : '400',
                  },
                ]}
                numberOfLines={1}>
                {message.sender}
              </Text>
              {pinned ? (
                <SFSymbol
                  name="pin.fill"
                  size={11}
                  color={selected ? colors.accentOnFill : colors.statusWarning}
                />
              ) : null}
              <Paperclip
                shown={attachment}
                color={secondaryColor}
              />
              <Text
                numberOfLines={1}
                style={[styles.date, { color: secondaryColor }]}>
                {time}
              </Text>
            </View>
            <Text
              style={[
                styles.subject,
                {
                  color: primaryColor,
                  fontWeight: message.unread ? '600' : '400',
                },
              ]}
              numberOfLines={1}>
              {message.subject}
            </Text>
            {
              // fallow-ignore-start code-duplication -- iPhone and iPad keep their own row: the apps share no UI package.
            }
            {previewLines === 0 ? null : (
              <Text
                style={[styles.preview, { color: secondaryColor }]}
                numberOfLines={previewLines}>
                {messageRowPreview(t, message)}
              </Text>
            )}
            {mailbox === undefined ? null : (
              <Text
                numberOfLines={1}
                style={[styles.mailbox, { color: secondaryColor }]}>
                {t('inbox.inMailbox', { mailbox })}
              </Text>
            )}
            {status === undefined ? null : (
              <Text
                numberOfLines={1}
                style={[styles.mailbox, { color: secondaryColor }]}>
                {status}
              </Text>
            )}
            {message.unread ? (
              <View
                testID="unread-dot"
                style={[
                  styles.unread,
                  {
                    backgroundColor: pressed ? colors.accentInk : unread,
                  },
                  selected && { backgroundColor: colors.accentOnFill },
                ]}
              />
            ) : null}
            {selected || beforeDivider ? null : (
              <View
                testID="row-separator"
                style={[
                  styles.separator,
                  { backgroundColor: colors.separator },
                ]}
              />
            )}
            {
              // fallow-ignore-end code-duplication
            }
          </>
        )}
      </Pressable>
    </ContextMenu>
  );
  return checked === undefined ? (
    row
  ) : (
    <SelectingRow
      checked={checked}
      onSelect={onSelect}>
      {row}
    </SelectingRow>
  );
}

const DrawnRow = memo(DrawnRowView, sameRow);

// The Mac app has no React Compiler, and the Inbox hands each row new handlers on every render. The
// row keeps one handler of each kind that calls the latest, so it draws again only when what it
// shows changes.
export function MessageRow({
  onSelect,
  actions = noActions,
  ...shown
}: MessageRowProps) {
  const latest = useRef({ onSelect, actions });
  useLayoutEffect(() => {
    latest.current = { onSelect, actions };
  });
  const handlers = useMemo(
    () => ({
      handleSelect: (extend: boolean) => {
        latest.current.onSelect(extend);
      },
      handleRun: (name: string) => {
        latest.current.actions.find((action) => action.name === name)?.run();
      },
    }),
    [],
  );
  return (
    <DrawnRow
      {...shown}
      actions={actions}
      onSelect={handlers.handleSelect}
      onRun={handlers.handleRun}
    />
  );
}

// fallow-ignore-start code-duplication -- iPhone's Drafts screen draws the same row: the apps share no UI package.
// A Draft on the Drafts screen, drawn as a message row: its recipients and time, subject, excerpt
// and sending address, and a conflicting copy's label.
export function DraftListRow({
  draft,
  now,
  selected,
  beforeDivider,
  onOpen,
}: {
  readonly draft: Draft;
  readonly now: number;
  readonly selected: boolean;
  // The last row above the next day's divider, which draws no separator.
  readonly beforeDivider: boolean;
  readonly onOpen: (id: string) => Promise<void>;
}) {
  const colors = usePalette();
  const { t } = useLocalization();
  const primaryColor = selected ? colors.accentOnFill : colors.textPrimary;
  const secondaryColor = selected ? colors.accentOnFill : colors.textSecondary;
  const [focused, setFocused] = useState(false);
  // Its VoiceOver label keeps the recipients' roles.
  const { subject, recipients, from } = draftSummary(t, draft, true);
  const time = useMessageTime(new Date(draft.updatedAt).toISOString(), now);
  // An empty body has no excerpt line.
  const preview = previewOf(textOf(draft.body));
  return (
    <Pressable
      accessibilityLabel={draftRowLabel(t, draft)}
      accessibilityRole="button"
      accessibilityState={{ selected }}
      focusable
      onBlur={() => {
        setFocused(false);
      }}
      onFocus={() => {
        setFocused(true);
      }}
      onPress={() => {
        void onOpen(draft.id);
      }}
      style={({ pressed }) => [
        ...rowStyle(colors, { pressed, focused, selected }),
        // The frames' Draft rows end 2pt lower than message rows.
        { paddingBottom: styles.row.paddingBottom + 2 + sidebarInset() },
      ]}>
      <View style={styles.rowHeading}>
        <Text
          numberOfLines={1}
          style={[styles.sender, { color: primaryColor }]}>
          {recipients}
        </Text>
        <Paperclip
          shown={
            draft.attachments !== undefined && draft.attachments.length > 0
          }
          color={secondaryColor}
        />
        <Text
          numberOfLines={1}
          style={[styles.date, { color: secondaryColor }]}>
          {time}
        </Text>
      </View>
      <Text
        numberOfLines={1}
        style={[styles.subject, { color: primaryColor }]}>
        {subject}
      </Text>
      {preview === '' ? null : (
        <Text
          numberOfLines={1}
          style={[styles.preview, { color: secondaryColor }]}>
          {preview}
        </Text>
      )}
      <Text
        numberOfLines={1}
        style={[styles.mailbox, { color: secondaryColor }]}>
        {t('drafts.from', { from })}
      </Text>
      {draft.conflict === true ? (
        <Text
          numberOfLines={1}
          style={[styles.mailbox, { color: accentOf(colors, selected) }]}>
          {t('drafts.conflictBadge')}
        </Text>
      ) : null}
      {selected || beforeDivider ? null : (
        <View
          testID="row-separator"
          style={[
            styles.separator,
            styles.draftSeparator,
            { backgroundColor: colors.separator },
          ]}
        />
      )}
    </Pressable>
  );
}

// fallow-ignore-end code-duplication

// A row while the list is selecting, after its selection circle.
function SelectingRow({
  checked,
  onSelect,
  children,
}: {
  readonly checked: boolean;
  readonly onSelect: (extend: boolean) => void;
  readonly children: ReactNode;
}) {
  const colors = usePalette();
  return (
    <View style={styles.selecting}>
      {/* The circle belongs to the row, which VoiceOver reads as checked. */}
      <Pressable
        accessible={false}
        focusable={false}
        onPress={({ nativeEvent }) => {
          onSelect(shifted(nativeEvent));
        }}>
        <SFSymbol
          name={checked ? 'checkmark.circle.fill' : 'circle'}
          size={15}
          style={styles.selectCircle}
          color={checked ? colors.accentFill : colors.textSecondary}
        />
      </Pressable>
      <View style={styles.selectingRow}>{children}</View>
    </View>
  );
}

// A row's time: the clock today, the day's name within the last week, the date before that.
function useMessageTime(receivedAt: string, now: number) {
  const { t } = useLocalization();
  return useMessageDateFormats().row(t, receivedAt, now);
}

// Rows are grouped under the day they arrived.
export function DateDivider({
  receivedAt,
  now,
}: {
  readonly receivedAt: string;
  readonly now: number;
}) {
  const { t } = useLocalization();
  const formats = useMessageDateFormats();
  const day = formats.day(receivedAt, now);
  // fallow-ignore-next-line code-duplication -- iPhone, iPad and Mac each render this list in their own React Native client, which no shared package may hold, so both name dates the same way.
  const label =
    day === 'earlier' ? formats.month(receivedAt, now) : t(`inbox.${day}`);
  const colors = usePalette();
  return (
    <View style={styles.divider}>
      <View
        style={[styles.dividerLine, { backgroundColor: colors.separator }]}
      />
      <Label
        accessibilityRole="header"
        style={[styles.dividerLabel, { color: colors.textSecondary }]}>
        {label}
      </Label>
      <View
        style={[styles.dividerLine, { backgroundColor: colors.separator }]}
      />
    </View>
  );
}

// Rows still arriving from the mail server.
export function SkeletonRows({
  label,
  count = 3,
}: {
  readonly label?: string;
  readonly count?: number;
}) {
  const colors = usePalette();
  const { t } = useLocalization();
  return (
    <View
      accessible
      accessibilityLabel={label ?? t('inbox.loading')}
      accessibilityRole="progressbar">
      {Array.from({ length: count }, (_, row) => (
        <View
          key={row}
          style={[styles.skeleton, { borderBottomColor: colors.separator }]}>
          {(['46%', '77%', '97%'] as const).map((width) => (
            <View
              key={width}
              style={[
                styles.skeletonBar,
                { width, backgroundColor: colors.fillQuiet },
              ]}
            />
          ))}
        </View>
      ))}
    </View>
  );
}

// The end of All Mail while its older mail downloads, naming the month the list has reached.
export function DownloadingOlder({
  oldest,
  now,
}: {
  // The oldest listed message, if any is listed.
  readonly oldest:
    | Readonly<{ message: Readonly<{ receivedAt: string }> }>
    | undefined;
  readonly now: number;
}) {
  const { t } = useLocalization();
  const formats = useMessageDateFormats();
  const colors = usePalette();
  const title = t('inbox.downloadingOlder');
  // A malformed arrival names no month, so the detail is left out.
  // fallow-ignore-next-line code-duplication -- iPhone, iPad and Mac each render this list in their own React Native client, which no shared package may hold, so both name dates the same way.
  const month =
    oldest === undefined ? '' : formats.month(oldest.message.receivedAt, now);
  const detail =
    month === '' ? undefined : t('inbox.downloadingOlderDetail', { month });
  return (
    <View
      accessible
      accessibilityLabel={detail === undefined ? title : `${title} ${detail}`}
      accessibilityRole="progressbar"
      style={styles.downloading}>
      <ActivityIndicator
        size="small"
        color={colors.textSecondary}
      />
      <View style={styles.downloadingText}>
        <Text
          style={[styles.downloadingTitle, { color: colors.textSecondary }]}>
          {title}
        </Text>
        {detail === undefined ? null : (
          <Text
            style={[styles.downloadingDetail, { color: colors.textSecondary }]}>
            {detail}
          </Text>
        )}
      </View>
    </View>
  );
}
