import type { ReactNode } from 'react';
import type { StyleProp, ViewStyle } from 'react-native';

import {
  BottomSheet,
  Group,
  Host,
  RNHostView,
  Button as SwiftUIButton,
} from '@expo/ui/swift-ui';
import {
  buttonStyle,
  presentationBackground,
  presentationDetents,
  accessibilityLabel as spokenLabel,
} from '@expo/ui/swift-ui/modifiers';
import {
  ipadListScale,
  radius,
  spacing,
  typography,
} from '@private-email/mail-core/theme';
import { useLayoutEffect, useRef, useState } from 'react';
import {
  FlatList,
  ScrollView,
  StyleSheet,
  Text,
  TextInput,
  useWindowDimensions,
  View,
} from 'react-native';
import { useSafeAreaInsets } from 'react-native-safe-area-context';

import { Monogram, SFSymbol } from './design.tsx';
import { useLocalization } from './localization.ts';
import { useMailbox, useProviderName } from './mailbox.tsx';
import { textStyles, usePalette } from './theme.ts';

// The iPad popover's width in the Move to Folder frame.
const movePanelWidth = 322;

// The popover's rows: 32.2pt, their contents 9.2pt apart, with the label 24.7pt after the icon.
const panelRowGap = 8 * ipadListScale;
// Every row keeps the frame's unseen checkmark column before the icon.
const panelCheckWidth = 9.625 * ipadListScale;
// The frame's symbols have the stroke weight of the small symbol scale; these sizes come closest to
// its 10×10pt magnifier and 13×9pt tray, with other destinations at its 13×11pt folder.
const panelSearchSymbolSize = 13.5;
const panelSymbolSizes: Readonly<Partial<Record<string, number>>> = {
  tray: 14.25,
};
const panelSymbolSize = 15;
// The sheet's tray and paperplane draw smaller than its other 18pt symbols, as the frame's do.
const sheetSymbolSizes: Readonly<Partial<Record<string, number>>> = {
  tray: 16,
  paperplane: 16,
};
const sheetSymbolSize = 18;

const styles = StyleSheet.create({
  sheet: { flex: 1, paddingHorizontal: spacing.l },
  caption: { ...textStyles.footnote, textAlign: 'center' },
  titleRow: { flexDirection: 'row', alignItems: 'center', gap: spacing.s },
  title: { ...textStyles.headline, flex: 1, textAlign: 'center' },
  circle: {
    width: 44,
    height: 44,
    borderRadius: 22,
    alignItems: 'center',
    justifyContent: 'center',
  },
  cancel: {
    minWidth: 44,
    height: 44,
    paddingHorizontal: spacing.l,
    borderRadius: 22,
    justifyContent: 'center',
  },
  cancelLabel: { ...textStyles.body },
  hidden: { opacity: 0 },
  message: {
    flexDirection: 'row',
    alignItems: 'center',
    gap: spacing.m,
    paddingBottom: spacing.m,
    marginBottom: spacing.m,
    borderBottomWidth: 1,
  },
  messageText: { flex: 1 },
  sender: { ...textStyles.headline },
  subject: { ...textStyles.footnote },
  search: {
    flexDirection: 'row',
    alignItems: 'center',
    gap: spacing.s,
    height: 44,
    paddingHorizontal: spacing.m,
    borderRadius: radius.searchField,
    borderCurve: 'continuous',
  },
  searchIcon: { width: spacing.xl, alignItems: 'center' },
  searchInput: { ...textStyles.body, flex: 1, minHeight: 44, padding: 0 },
  sheetList: { flex: 1 },
  note: { ...textStyles.footnote, paddingVertical: spacing.s },
  row: {
    flexDirection: 'row',
    alignItems: 'center',
    gap: spacing.m,
    minHeight: 44,
    paddingHorizontal: spacing.m,
    paddingVertical: 11,
    borderRadius: radius.card,
  },
  rowIcon: { width: 22, alignItems: 'center' },
  rowName: { ...textStyles.body, flex: 1 },
  count: { ...textStyles.body },
  separator: { height: 1, marginLeft: 46 },
  // The iPad Move to Folder frame's popover: search, the account, then its folders, at the
  // Mac menu recipe scaled 1.15.
  panel: { width: movePanelWidth, padding: 6 * ipadListScale },
  panelSearch: {
    flexDirection: 'row',
    alignItems: 'center',
    gap: 6 * ipadListScale,
    height: 28 * ipadListScale,
    paddingHorizontal: 8 * ipadListScale,
    borderRadius: 7 * ipadListScale,
    borderCurve: 'continuous',
  },
  // The frame's 12.0175pt magnifier slot; the symbol's own frame may overhang it.
  panelSearchIcon: { width: 10.45 * ipadListScale, alignItems: 'center' },
  panelSearchInput: { ...typography.ipadList.body, flex: 1, padding: 0 },
  panelCaption: {
    ...typography.ipadList.subheadline,
    fontWeight: '600',
    paddingLeft: 10 * ipadListScale,
    paddingTop: 6 * ipadListScale,
    paddingBottom: 2 * ipadListScale,
  },
  panelList: { maxHeight: 360, flexGrow: 0 },
  panelRow: {
    gap: panelRowGap,
    minHeight: 28 * ipadListScale,
    paddingVertical: 6 * ipadListScale,
    paddingHorizontal: 10 * ipadListScale,
    borderRadius: radius.row,
  },
  panelCheck: { width: panelCheckWidth },
  panelIcon: {
    width: 21.485 * ipadListScale - panelRowGap,
    alignItems: 'center',
  },
  panelName: { ...typography.ipadList.body, flex: 1 },
  panelCount: { ...typography.ipadList.body },
});

// Each level of nesting indents a folder by one icon column.
const indent = 28;

// A picker mounts the folder rows near its visible part only, as an account can have hundreds of
// folders and each row hosts a system button: the first 20 fill an iPhone sheet of 44pt rows or
// the iPad popover's 360pt, and scrolling mounts those within two screens of the visible ones.
const listWindow = { initialNumToRender: 20, windowSize: 5 } as const;
const rowKey = ({ id }: Row) => id;

// A folder Move to… lists: tray for the Inbox, archivebox for the archive, folder otherwise.
export type Destination = Readonly<{
  id: string;
  // The folder's names from its top-level ancestor down, as the provider nests them.
  path: readonly string[];
  // Keeps the system Inbox and its descendants apart from equally named user folders.
  inboxPath: boolean;
  icon: string;
  // The message's own folder, which it cannot move to again.
  current: boolean;
  // False for a folder the message cannot move to, such as a container holding only folders.
  selectable: boolean;
  // Unread mail this device already knows the folder holds.
  count?: number | undefined;
}>;
type Row = Destination & Readonly<{ name: string; depth: number }>;

const pathKey = (path: readonly string[], inboxPath: boolean) =>
  path.length === 0 ? '' : `${inboxPath}\u0000${path.join('\u0000')}`;
const pathName = (path: readonly string[]) => path.join(' / ');

// Destinations in tree order: each folder follows its nearest listed ancestor, one level deeper,
// and names the path below it; ancestors that are not listed stay part of its name.
const nest = (destinations: readonly Destination[]) => {
  const listed = new Set(
    destinations.map(({ path, inboxPath }) => pathKey(path, inboxPath)),
  );
  const parentOf = ({ path, inboxPath }: Destination) => {
    for (let length = path.length - 1; length > 0; length -= 1) {
      if (listed.has(pathKey(path.slice(0, length), inboxPath))) {
        return length;
      }
    }
    return 0;
  };
  const children = new Map<string, Destination[]>();
  for (const destination of destinations) {
    const ancestors = destination.path.slice(0, parentOf(destination));
    const parent = pathKey(ancestors, destination.inboxPath);
    const siblings = children.get(parent);
    if (siblings === undefined) {
      children.set(parent, [destination]);
    } else {
      siblings.push(destination);
    }
  }
  const rows: Row[] = [];
  const visit = (parent: string, depth: number) => {
    const level = children.get(parent) ?? [];
    // A path listed twice is shown once.
    children.delete(parent);
    for (const destination of level) {
      const below = destination.path.slice(parentOf(destination));
      rows.push({ ...destination, name: pathName(below), depth });
      visit(pathKey(destination.path, destination.inboxPath), depth + 1);
    }
  };
  visit('', 0);
  return rows;
};

// The picker's rows: every destination nested, or for a search, those that can hold mail by
// their full path.
const rowsFor = (
  destinations: readonly Destination[],
  needle: string,
): readonly Row[] =>
  needle === ''
    ? nest(destinations)
    : destinations
        .filter(
          ({ path, selectable }) =>
            selectable && pathName(path).toLocaleLowerCase().includes(needle),
        )
        .map((destination) => ({
          ...destination,
          name: pathName(destination.path),
          depth: 0,
        }));

// A round or pill control in the picker's header: the system button, with the control as its label.
function SheetButton({
  label,
  style,
  onPress,
  children,
}: {
  readonly label: string;
  readonly style: StyleProp<ViewStyle>;
  readonly onPress: () => void;
  readonly children: ReactNode;
}) {
  const colors = usePalette();
  return (
    <Host matchContents>
      <SwiftUIButton
        onPress={onPress}
        modifiers={[buttonStyle('plain'), spokenLabel(label)]}>
        <RNHostView matchContents>
          <View
            accessibilityElementsHidden
            style={[style, { backgroundColor: colors.fillQuiet }]}>
            {children}
          </View>
        </RNHostView>
      </SwiftUIButton>
    </Host>
  );
}

// A row of the picker, indented by its depth: the system button, with the row as its label. A
// folder that cannot be chosen is the row alone.
function SheetRow({
  label,
  depth = 0,
  current = false,
  disabled = false,
  dense = false,
  onPress,
  children,
}: {
  readonly label: string;
  readonly depth?: number;
  readonly current?: boolean;
  readonly disabled?: boolean;
  // The iPad popover's 32pt rows.
  readonly dense?: boolean;
  readonly onPress: () => void;
  readonly children: ReactNode;
}) {
  const inset = dense
    ? styles.panelRow.paddingHorizontal
    : styles.row.paddingHorizontal;
  const row = [
    styles.row,
    dense && styles.panelRow,
    { paddingLeft: inset + indent * depth },
  ];
  // A text size changed while the picker is open keeps the hosted row's old height; a fresh
  // host measures the row again.
  const { fontScale } = useWindowDimensions();
  if (disabled) {
    return (
      <View
        accessible
        accessibilityLabel={label}
        accessibilityRole="button"
        accessibilityState={{ disabled, selected: current }}
        style={row}>
        {children}
      </View>
    );
  }
  return (
    <Host
      key={fontScale}
      matchContents={{ vertical: true }}>
      <SwiftUIButton
        onPress={onPress}
        modifiers={[buttonStyle('plain'), spokenLabel(label)]}>
        <RNHostView
          boundedByHost
          matchContents={{ vertical: true }}>
          <View
            accessibilityElementsHidden
            style={row}>
            {children}
          </View>
        </RNHostView>
      </SwiftUIButton>
    </Host>
  );
}

// The picker's Back page: the account whose folders it lists, as mail moves only within it.
function AccountPage({
  account,
  onFolders,
  onCancel,
}: {
  readonly account: string;
  readonly onFolders: () => void;
  readonly onCancel: () => void;
}) {
  const colors = usePalette();
  const { t } = useLocalization();
  return (
    <>
      <View style={styles.titleRow}>
        {/* An unseen copy of Cancel keeps the title centred. */}
        <View
          accessibilityElementsHidden
          importantForAccessibility="no-hide-descendants"
          style={[styles.cancel, styles.hidden]}>
          <Text style={styles.cancelLabel}>{t('common.cancel')}</Text>
        </View>
        <Text
          accessibilityRole="header"
          numberOfLines={1}
          style={[styles.title, { color: colors.textPrimary }]}>
          {t('settings.sections.accounts')}
        </Text>
        <SheetButton
          label={t('common.cancel')}
          style={styles.cancel}
          onPress={onCancel}>
          <Text style={[styles.cancelLabel, { color: colors.textPrimary }]}>
            {t('common.cancel')}
          </Text>
        </SheetButton>
      </View>
      <ScrollView style={styles.sheetList}>
        <SheetRow
          label={account}
          onPress={onFolders}>
          <Text
            numberOfLines={1}
            style={[styles.rowName, { color: colors.textPrimary }]}>
            {account}
          </Text>
          <SFSymbol
            name="chevron.right"
            size={14}
            color={colors.textSecondary}
          />
        </SheetRow>
      </ScrollView>
    </>
  );
}

// A destination: its symbol in the accent, or secondary with its name when it cannot be chosen. The
// popover draws every symbol secondary, and the message's own folder in primary ink like the rest.
function DestinationRow({
  row,
  dense = false,
  onChoose,
}: {
  readonly row: Row;
  readonly dense?: boolean;
  readonly onChoose: (id: string) => void;
}) {
  const colors = usePalette();
  const { t } = useLocalization();
  const unavailable = row.current || !row.selectable;
  const path = pathName(row.path);
  const secondary = dense ? !row.selectable && !row.current : unavailable;
  return (
    <SheetRow
      label={unavailable ? path : t('gmailActions.moveTo', { label: path })}
      depth={row.depth}
      current={row.current}
      disabled={unavailable}
      dense={dense}
      onPress={() => {
        onChoose(row.id);
      }}>
      {dense ? <View style={styles.panelCheck} /> : null}
      <View style={dense ? styles.panelIcon : styles.rowIcon}>
        <SFSymbol
          name={row.icon}
          size={
            dense
              ? (panelSymbolSizes[row.icon] ?? panelSymbolSize)
              : (sheetSymbolSizes[row.icon] ?? sheetSymbolSize)
          }
          scale={dense ? 'small' : undefined}
          color={unavailable || dense ? colors.textSecondary : colors.accentInk}
        />
      </View>
      <Text
        numberOfLines={1}
        style={[
          dense ? styles.panelName : styles.rowName,
          { color: secondary ? colors.textSecondary : colors.textPrimary },
        ]}>
        {row.name}
      </Text>
      {row.count === undefined ? null : (
        <Text
          style={[
            dense ? styles.panelCount : styles.count,
            { color: colors.textSecondary },
          ]}>
          {row.count}
        </Text>
      )}
    </SheetRow>
  );
}

// iPhone's Move picker, a system sheet: the mailbox, the message, its folders nested as the
// provider lists them, with the current one and containers unavailable, and a search below them.
// Back lists the account, as mail moves only within it. Moving closes the picker, then moves once
// it has finished dismissing.
export function MoveSheet({
  open,
  message,
  destinations,
  empty,
  limited,
  onMove,
  onClose,
}: {
  readonly open: boolean;
  readonly message: Readonly<{ id: string; sender: string; subject: string }>;
  readonly destinations: readonly Destination[];
  // Shown when no destination can be chosen.
  readonly empty?: string | undefined;
  // Microsoft lists only its first folders; IMAP lists all of them.
  readonly limited: number | undefined;
  readonly onMove: (id: string) => void;
  readonly onClose: () => void;
}) {
  const colors = usePalette();
  const { t } = useLocalization();
  const mailbox = useMailbox();
  const provider = useProviderName();
  const { width, height } = useWindowDimensions();
  const { bottom } = useSafeAreaInsets();
  // A choice belongs to the message's id: marking it read or a sync while the sheet dismisses makes
  // another object for the same message.
  const { id: messageId } = message;
  const pending = useRef<
    Readonly<{ messageId: string; id: string }> | undefined
  >(undefined);
  const owner = useRef<string | undefined>(undefined);
  useLayoutEffect(() => {
    owner.current = messageId;
    return () => {
      owner.current = undefined;
      pending.current = undefined;
    };
  }, [messageId]);
  // The sheet keeps itself above the keyboard; searching in landscape leaves it little height.
  const [searching, setSearching] = useState(false);
  const landscapeKeyboard = searching && width > height;
  const [query, setQuery] = useState('');
  const [accounts, setAccounts] = useState(false);
  const [wasOpen, setWasOpen] = useState(open);
  if (open !== wasOpen) {
    setWasOpen(open);
    if (open) {
      setQuery('');
      setAccounts(false);
    }
  }
  const needle = query.trim().toLocaleLowerCase();
  const shown = rowsFor(destinations, needle);
  const choose = (id: string) => {
    if (!open || owner.current !== messageId || pending.current !== undefined) {
      return;
    }
    pending.current = { messageId, id };
    onClose();
  };
  const account = mailbox?.address ?? provider;
  const note = (text: string) => (
    <Text style={[styles.note, { color: colors.textSecondary }]}>{text}</Text>
  );
  const nothingToChoose = destinations.every(
    ({ current, selectable }) => current || !selectable,
  );
  return (
    <Host matchContents>
      <BottomSheet
        isPresented={open}
        onIsPresentedChange={(presented) => {
          if (!presented) {
            onClose();
          }
        }}
        // Moving closes the reader, which would cut the sheet's dismissal short.
        onDismiss={() => {
          const selected = pending.current;
          pending.current = undefined;
          if (
            !open &&
            owner.current === messageId &&
            selected?.messageId === messageId
          ) {
            onMove(selected.id);
          }
        }}>
        <Group
          modifiers={[
            // In portrait the frames leave 70pt above the sheet, a little more than large does. A
            // custom detent's height leaves out the bottom safe area, which the sheet adds.
            presentationDetents(
              height > width ? [{ height: height - 70 - bottom }] : ['large'],
            ),
            // The frames draw the sheet as the glass panel surface.
            presentationBackground(colors.surfacePanel),
          ]}>
          <RNHostView>
            <View
              testID="move-sheet"
              style={[
                styles.sheet,
                {
                  // Leave a full folder row visible in the short space above a landscape keyboard.
                  gap: landscapeKeyboard ? 0 : spacing.m,
                  paddingTop: landscapeKeyboard ? spacing.s : spacing.m,
                  // The sheet already insets the home indicator; keep a gap only above the keyboard.
                  paddingBottom: searching ? spacing.s : 0,
                },
              ]}>
              {accounts ? (
                <AccountPage
                  account={account}
                  onFolders={() => {
                    setAccounts(false);
                  }}
                  onCancel={onClose}
                />
              ) : (
                <>
                  <Text
                    style={[styles.caption, { color: colors.textSecondary }]}>
                    {t('gmailActions.moveCaption')}
                  </Text>
                  <View style={styles.titleRow}>
                    <SheetButton
                      label={t('message.back')}
                      style={styles.circle}
                      onPress={() => {
                        setAccounts(true);
                      }}>
                      <SFSymbol
                        name="chevron.left"
                        color={colors.textPrimary}
                      />
                    </SheetButton>
                    <Text
                      accessibilityRole="header"
                      numberOfLines={1}
                      style={[styles.title, { color: colors.textPrimary }]}>
                      {account}
                    </Text>
                    <SheetButton
                      label={t('message.closeResponses')}
                      style={styles.circle}
                      onPress={onClose}>
                      <SFSymbol
                        name="xmark"
                        color={colors.textPrimary}
                      />
                    </SheetButton>
                  </View>
                  <FlatList
                    {...listWindow}
                    data={shown}
                    keyExtractor={rowKey}
                    keyboardShouldPersistTaps={
                      landscapeKeyboard ? 'always' : 'handled'
                    }
                    style={styles.sheetList}
                    ListHeaderComponent={
                      <View
                        style={[
                          styles.message,
                          { borderColor: colors.separator },
                        ]}>
                        <Monogram name={message.sender} />
                        <View style={styles.messageText}>
                          <Text
                            numberOfLines={1}
                            style={[
                              styles.sender,
                              { color: colors.textPrimary },
                            ]}>
                            {message.sender}
                          </Text>
                          <Text
                            numberOfLines={1}
                            style={[
                              styles.subject,
                              { color: colors.textSecondary },
                            ]}>
                            {message.subject}
                          </Text>
                        </View>
                      </View>
                    }
                    ListEmptyComponent={note(
                      needle === '' && empty !== undefined
                        ? empty
                        : t('gmailActions.noMatchingFolders'),
                    )}
                    renderItem={({ item: row, index }) => (
                      <View>
                        {index === 0 ? null : (
                          <View
                            style={[
                              styles.separator,
                              {
                                marginLeft:
                                  styles.separator.marginLeft +
                                  indent * row.depth,
                                backgroundColor: colors.separator,
                              },
                            ]}
                          />
                        )}
                        <DestinationRow
                          row={row}
                          onChoose={choose}
                        />
                      </View>
                    )}
                    ListFooterComponent={
                      <>
                        {empty !== undefined &&
                        shown.length > 0 &&
                        nothingToChoose
                          ? note(empty)
                          : null}
                        {limited === undefined
                          ? null
                          : note(
                              t('gmailActions.foldersLimited', {
                                count: limited,
                              }),
                            )}
                      </>
                    }
                  />
                  <View
                    style={[
                      styles.search,
                      { backgroundColor: colors.fillQuiet },
                    ]}>
                    <View style={styles.searchIcon}>
                      <SFSymbol
                        name="magnifyingglass"
                        color={colors.textSecondary}
                      />
                    </View>
                    <TextInput
                      accessibilityLabel={t('search.title')}
                      autoCapitalize="none"
                      autoCorrect={false}
                      clearButtonMode="while-editing"
                      onChangeText={setQuery}
                      placeholder={t('search.title')}
                      placeholderTextColor={colors.textSecondary}
                      onFocus={() => {
                        setSearching(true);
                      }}
                      onBlur={() => {
                        setSearching(false);
                      }}
                      returnKeyType="search"
                      style={[
                        styles.searchInput,
                        { color: colors.textPrimary },
                      ]}
                      value={query}
                    />
                  </View>
                </>
              )}
            </View>
          </RNHostView>
        </Group>
      </BottomSheet>
    </Host>
  );
}

// iPad's Move picker, the content of the system popover on the reader toolbar's Move: a search
// over the folders, the account they belong to, and its folders nested as the provider lists them,
// with the current one and containers unavailable. Choosing closes the popover, then moves.
export function MovePanel({
  open,
  destinations,
  empty,
  limited,
  onMove,
  onClose,
}: {
  readonly open: boolean;
  readonly message: Readonly<{ sender: string; subject: string }>;
  readonly destinations: readonly Destination[];
  readonly empty?: string | undefined;
  readonly limited: number | undefined;
  readonly onMove: (id: string) => void;
  readonly onClose: () => void;
}) {
  const colors = usePalette();
  const { t } = useLocalization();
  const mailbox = useMailbox();
  const provider = useProviderName();
  const [query, setQuery] = useState('');
  const [wasOpen, setWasOpen] = useState(open);
  if (open !== wasOpen) {
    setWasOpen(open);
    if (open) {
      setQuery('');
    }
  }
  const needle = query.trim().toLocaleLowerCase();
  const shown = rowsFor(destinations, needle);
  const note = (text: string) => (
    <Text style={[styles.note, { color: colors.textSecondary }]}>{text}</Text>
  );
  const nothingToChoose = destinations.every(
    ({ current, selectable }) => current || !selectable,
  );
  return (
    <View
      testID="move-panel"
      style={styles.panel}>
      <View style={[styles.panelSearch, { backgroundColor: colors.fillQuiet }]}>
        <View style={styles.panelSearchIcon}>
          <SFSymbol
            name="magnifyingglass"
            size={panelSearchSymbolSize}
            scale="small"
            color={colors.textSecondary}
          />
        </View>
        <TextInput
          accessibilityLabel={t('contextMenu.moveTo')}
          autoCapitalize="none"
          autoCorrect={false}
          clearButtonMode="while-editing"
          onChangeText={setQuery}
          placeholder={t('contextMenu.moveTo')}
          placeholderTextColor={colors.textSecondary}
          returnKeyType="search"
          style={[styles.panelSearchInput, { color: colors.textPrimary }]}
          value={query}
        />
      </View>
      <Text
        accessibilityRole="header"
        numberOfLines={1}
        style={[styles.panelCaption, { color: colors.textSecondary }]}>
        {mailbox === undefined ? provider : `${provider} · ${mailbox.address}`}
      </Text>
      <FlatList
        {...listWindow}
        data={shown}
        keyExtractor={rowKey}
        keyboardShouldPersistTaps="handled"
        style={styles.panelList}
        ListEmptyComponent={note(
          needle === '' && empty !== undefined
            ? empty
            : t('gmailActions.noMatchingFolders'),
        )}
        renderItem={({ item: row }) => (
          <DestinationRow
            row={row}
            dense
            onChoose={(id) => {
              if (open) {
                onClose();
                onMove(id);
              }
            }}
          />
        )}
        ListFooterComponent={
          <>
            {empty !== undefined && shown.length > 0 && nothingToChoose
              ? note(empty)
              : null}
            {limited === undefined
              ? null
              : note(t('gmailActions.foldersLimited', { count: limited }))}
          </>
        }
      />
    </View>
  );
}
