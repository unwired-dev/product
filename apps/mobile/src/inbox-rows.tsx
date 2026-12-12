import type { Message } from '@private-email/mail-core';
import type { Command, CommandTarget } from '@private-email/mail-core/commands';
import type { MenuSection } from '@private-email/mail-core/context-menu';
import type { Draft } from '@private-email/mail-core/drafts';
import type { ImapMessage } from '@private-email/mail-core/imap-inbox';
import type { GmailMessage } from '@private-email/mail-core/inbox-store';
import type { ReactNode } from 'react';
import type { ViewStyle } from 'react-native';

import {
  messageCommands,
  readerRowMenu,
  rowContextMenu,
} from '@private-email/mail-core/context-menu';
import { draftRowLabel, draftSummary } from '@private-email/mail-core/drafts';
import {
  matchedRanges,
  messageRowLabel,
  messageRowPreview,
} from '@private-email/mail-core/mailboxes';
import { previewOf, textOf } from '@private-email/mail-core/semantic-document';
import { radius } from '@private-email/mail-core/theme';
import { useState, useSyncExternalStore } from 'react';
import { ActivityIndicator, Pressable, Text, View } from 'react-native';

import { useCommandRegistry } from './command-palette.tsx';
import { ContextMenu, SFSymbol } from './design.tsx';
import { ipad, selectionGutter, styles } from './inbox-styles.ts';
import { useListDensity } from './list-density.tsx';
import { useLocalization, useMessageDateFormats } from './localization.ts';
import { useProfile } from './mailbox.tsx';
import { useLargeText, usePalette } from './theme.ts';

// A row's organizing action at its provider.
export type RowAction = Readonly<{
  name: string;
  label: string;
  run: () => void;
}>;
const noActions: readonly RowAction[] = [];
const noCommands: readonly Command[] = [];
const noSections: readonly MenuSection[] = [];
const noSubscription = () => () => undefined;

// A field with the search's matched words in bold.
function Marked({
  text,
  query,
}: {
  readonly text: string;
  readonly query: string | undefined;
}) {
  if (query === undefined) {
    return text;
  }
  const parts: ReactNode[] = [];
  let at = 0;
  for (const [start, end] of matchedRanges(text, query)) {
    parts.push(
      text.slice(at, start),
      <Text
        key={start}
        style={styles.match}>
        {text.slice(start, end)}
      </Text>,
    );
    at = end;
  }
  parts.push(text.slice(at));
  return parts;
}

export function MessageRow({
  message,
  mailbox,
  unreadColor,
  status,
  selected,
  pinned = false,
  onSelect,
  actions = noActions,
  now,
  beforeDivider = false,
  query,
  reader,
  checked,
  joined,
}: {
  readonly message: Message | GmailMessage | ImapMessage;
  // Shown when the Inbox holds more than one mailbox.
  readonly mailbox: string | undefined;
  // The unread dot's fill: its connection's display Color, or the accent without one.
  readonly unreadColor: string;
  // Whether a search result's body is saved on this device, once known.
  readonly status: string | undefined;
  readonly selected: boolean;
  // Whether its Thread is pinned.
  readonly pinned?: boolean | undefined;
  readonly onSelect: () => void;
  // The organizing actions its provider offers, as accessibility actions.
  readonly actions?: readonly RowAction[] | undefined;
  // When the list was last read, which names the day the message arrived.
  readonly now: number;
  // The last row above the next day's divider, which draws no separator.
  readonly beforeDivider?: boolean | undefined;
  // The search that listed it, whose matched words the sender and subject mark.
  readonly query?: string | undefined;
  // The reader's command target while this message is open in it; only then does the row follow
  // the commands the reader offers.
  readonly reader?: CommandTarget | undefined;
  // While messages are selected, whether this one is: the row shows its selection circle, a tap
  // selects or deselects it, and a selected row takes the quiet fill on iPhone and the pressed fill
  // on iPad (#3528, #3547).
  readonly checked?: boolean | undefined;
  // Whether the row below, under the same date, is selected too: iPad draws the seam between
  // selected rows.
  readonly joined?: boolean | undefined;
}) {
  const selecting = checked !== undefined;
  const unread = [styles.unread, selecting && styles.unreadSelecting];
  const colors = usePalette();
  const primaryColor = selected ? colors.accentOnFill : colors.textPrimary;
  const secondaryColor = selected ? colors.accentOnFill : colors.textSecondary;
  const { t } = useLocalization();
  const time = useMessageTime(message.receivedAt, now);
  const edge = edgeStyle(selected || checked === true || beforeDivider, joined);
  const [previewing, setPreviewing] = useState(false);
  // At accessibility text sizes the row wraps rather than cutting each line short.
  const large = useLargeText();
  // Compact wraps the subject and keeps one preview line at every text size.
  const compact = useListDensity(useProfile()) === 'compact';
  const subjectLines = large || compact ? 0 : 1;
  const previewLines = large && !compact ? 2 : 1;
  const registry = useCommandRegistry();
  const offered = useSyncExternalStore(
    reader === undefined ? noSubscription : registry.subscribe,
    () => (reader === undefined ? noCommands : registry.getSnapshot()),
  );
  const attachment = 'attachment' in message && message.attachment;
  const label = messageRowLabel(t, message, { pinned, mailbox, status });
  const menu = rowContextMenu(t, message.id, actions);
  const sections =
    reader === undefined
      ? menu
      : readerRowMenu(t, menu, {
          target: reader,
          commands: messageCommands(offered, reader),
        });
  // While selecting, a row offers neither its menu nor its actions.
  const organizing = selecting
    ? { sections: noSections, actions: noActions }
    : { sections, actions };
  // iPhone draws the separator over the row's last point beside the menu's view, so the lifted
  // preview leaves it out. iPad draws it in the row, which its selection gutter insets.
  return (
    <View style={styles.rowSpacing}>
      <ContextMenu
        // iPhone lifts the row as its 22pt contextual preview, which holds the text 16pt in on both
        // sides rather than the list's 18pt leading and 2pt trailing.
        previewRadius={ipad ? radius.card : radius.mailboxGroup}
        onPreview={ipad ? undefined : setPreviewing}
        sections={organizing.sections}>
        <Pressable
          accessibilityActions={organizing.actions.map(
            ({ name, label: actionLabel }) => ({
              name,
              label: actionLabel,
            }),
          )}
          accessibilityLabel={label}
          accessibilityRole="button"
          accessibilityState={{ selected: selected || checked === true }}
          focusable
          onAccessibilityAction={({ nativeEvent }) => {
            actions.find(({ name }) => name === nativeEvent.actionName)?.run();
          }}
          hitSlop={selectingSlop(selecting)}
          onPress={onSelect}
          style={({ pressed }) => [
            styles.row,
            {
              backgroundColor: pressed
                ? colors.accentSelectionSubtle
                : 'transparent',
            },
            selected && { backgroundColor: colors.accentFill },
            selectingStyle(checked, colors),
            previewing && styles.rowPreview,
          ]}>
          {({ pressed }) => (
            <>
              <SelectionCircle checked={checked} />
              {/* A text size change keeps the sender's full-width basis on the mounted views, which
                hid the date (#3263); each layout mounts its own. */}
              <View
                key={large ? 'wrap' : 'row'}
                style={[styles.rowHeading, large && styles.rowHeadingWrap]}>
                <Text
                  style={[
                    styles.sender,
                    large && styles.senderWrap,
                    {
                      color: primaryColor,
                      fontWeight: senderWeight(message.unread, query),
                    },
                  ]}
                  numberOfLines={large ? 0 : 1}>
                  <Marked
                    text={message.sender}
                    query={query}
                  />
                </Text>
                {pinned ? (
                  <SFSymbol
                    name="pin.fill"
                    size={11}
                    color={
                      selected ? colors.accentOnFill : colors.statusWarning
                    }
                  />
                ) : null}
                {attachment ? (
                  <SFSymbol
                    name="paperclip"
                    // Two points under the time, as the frames draw it.
                    size={styles.date.fontSize - 2}
                    color={secondaryColor}
                  />
                ) : null}
                <Text
                  numberOfLines={1}
                  style={[styles.date, { color: secondaryColor }]}>
                  {time}
                </Text>
              </View>
              {/* The frames set an unread subject in the regular weight, under the emphasised sender. */}
              <Text
                style={[styles.subject, { color: primaryColor }]}
                numberOfLines={subjectLines}>
                <Marked
                  text={message.subject}
                  query={query}
                />
              </Text>
              <Text
                style={[styles.preview, { color: secondaryColor }]}
                numberOfLines={previewLines}>
                {messageRowPreview(t, message)}
              </Text>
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
                    unread,
                    {
                      // A selected iPad row has the pressed fill, so its dot takes the pressed ink.
                      backgroundColor:
                        pressed || (ipad && checked === true)
                          ? colors.accentInk
                          : unreadColor,
                    },
                    selected && { backgroundColor: colors.accentOnFill },
                  ]}
                />
              ) : null}
              <RowEdge
                style={edge}
                shown={ipad}
              />
            </>
          )}
        </Pressable>
      </ContextMenu>
      <RowEdge
        style={edge}
        shown={!ipad}
      />
    </View>
  );
}

// A Draft on iPhone's Drafts screen, drawn as a message row: its recipients and time, subject,
// preview and sending address.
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
  // Its VoiceOver label keeps the recipients' roles.
  const { subject, recipients, from } = draftSummary(t, draft, true);
  const time = useMessageTime(new Date(draft.updatedAt).toISOString(), now);
  // An empty body has no excerpt line, as in the Inbox's Draft rows.
  const preview = previewOf(textOf(draft.body));
  return (
    <Pressable
      accessibilityLabel={draftRowLabel(t, draft)}
      accessibilityRole="button"
      accessibilityState={{ selected }}
      onPress={() => {
        void onOpen(draft.id);
      }}
      style={({ pressed }) => [
        styles.row,
        styles.rowSpacing,
        {
          backgroundColor: pressed
            ? colors.accentSelectionSubtle
            : 'transparent',
        },
        selected && { backgroundColor: colors.accentFill },
      ]}>
      <View style={styles.rowHeading}>
        <Text
          numberOfLines={1}
          style={[styles.sender, { color: primaryColor }]}>
          {recipients}
        </Text>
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
      <ConflictLine
        draft={draft}
        selected={selected}
      />
      {selected || beforeDivider ? null : (
        <View
          testID="row-separator"
          style={[styles.separator, { backgroundColor: colors.separator }]}
        />
      )}
    </Pressable>
  );
}

// A conflicting copy keeps its visible label, as the Inbox's Draft row shows it.
function ConflictLine({
  draft,
  selected,
}: {
  readonly draft: Draft;
  readonly selected: boolean;
}) {
  const colors = usePalette();
  const { t } = useLocalization();
  if (draft.conflict !== true) {
    return null;
  }
  return (
    <Text
      numberOfLines={1}
      style={[
        styles.mailbox,
        { color: selected ? colors.accentOnFill : colors.accentInk },
      ]}>
      {t('drafts.conflictBadge')}
    </Text>
  );
}

// A row's separator or iPad's seam, when the row draws one. It never takes the row's touches.
function RowEdge({
  style,
  shown,
}: {
  readonly style: ViewStyle | undefined;
  readonly shown: boolean;
}) {
  const colors = usePalette();
  return style === undefined || !shown ? null : (
    <View
      pointerEvents="none"
      testID="row-separator"
      style={[style, { backgroundColor: colors.separator }]}
    />
  );
}

// Search keeps the sender regular around its matches. Otherwise iPhone's frames set every sender
// semibold, and iPad's only an unread one.
function senderWeight(unread: boolean, query: string | undefined) {
  return query === undefined && (unread || !ipad) ? '600' : '400';
}

// iPad's selection circle stands in the gutter before the row, and a tap there selects it.
function selectingSlop(selecting: boolean) {
  return ipad && selecting ? { left: selectionGutter } : undefined;
}

// The inset separator beneath a row, unless hidden. On iPad, a selected row joined to the selected
// row below draws the seam instead, as one strip over its fill, even where the separator is hidden.
function edgeStyle(hideInsetSeparator: boolean, joined: boolean | undefined) {
  if (ipad && joined === true) {
    return styles.seam;
  }
  return hideInsetSeparator ? undefined : styles.separator;
}

// While selecting, the row leaves room for its circle, and a selected row takes its fill, with
// iPhone's edge in place of the separator beneath.
function selectingStyle(
  checked: boolean | undefined,
  colors: ReturnType<typeof usePalette>,
) {
  if (checked === undefined) {
    return undefined;
  }
  return [
    styles.rowSelecting,
    checked && [
      styles.rowChecked,
      {
        // iPad's Bulk Selection frames fill a selected row as a pressed one.
        backgroundColor: ipad ? colors.accentSelectionSubtle : colors.fillQuiet,
        borderBottomColor: colors.separator,
      },
    ],
  ];
}

// A row's selection circle while selecting, filled once the row is selected.
function SelectionCircle({
  checked,
}: {
  readonly checked: boolean | undefined;
}) {
  const colors = usePalette();
  if (checked === undefined) {
    return null;
  }
  return (
    <View style={styles.selectionCircle}>
      <SFSymbol
        name={checked ? 'checkmark.circle.fill' : 'circle'}
        size={18}
        color={checked ? colors.accentFill : colors.textSecondary}
      />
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
  selecting,
}: {
  readonly receivedAt: string;
  readonly now: number;
  // While selecting, iPad's rule stands clear of the circles' gutter, as the rows do.
  readonly selecting?: boolean | undefined;
}) {
  const { t } = useLocalization();
  const formats = useMessageDateFormats();
  const day = formats.day(receivedAt, now);
  const label =
    day === 'earlier' ? formats.month(receivedAt, now) : t(`inbox.${day}`);
  const colors = usePalette();
  return (
    <View
      accessible
      accessibilityRole="header"
      accessibilityLabel={label}
      style={[styles.divider, selecting === true && styles.dividerSelecting]}>
      <View
        style={[styles.dividerLine, { backgroundColor: colors.separator }]}
      />
      <Text style={[styles.dividerLabel, { color: colors.textSecondary }]}>
        {label}
      </Text>
      <View
        style={[styles.dividerLine, { backgroundColor: colors.separator }]}
      />
    </View>
  );
}

// Rows still arriving from the mail server.
export function SkeletonRows() {
  const colors = usePalette();
  const { t } = useLocalization();
  return (
    <View
      accessible
      accessibilityLabel={t('inbox.loading')}
      accessibilityRole="progressbar">
      {[0, 1, 2].map((row) => (
        <View
          key={row}
          style={[styles.skeleton, { borderBottomColor: colors.separator }]}>
          {(['38%', '64%', '84%'] as const).map((width) => (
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
