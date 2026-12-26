import type { SettingsDestination } from '@private-email/mail-core/settings-destinations';
import type { ReactElement, ReactNode, Ref, RefObject } from 'react';
import type { PressableProps, ScrollViewProps, ViewProps } from 'react-native';

import { settingsSections } from '@private-email/mail-core/settings-destinations';
import { radius, spacing } from '@private-email/mail-core/theme';
import {
  createContext,
  Fragment,
  use,
  useCallback,
  useLayoutEffect,
  useRef,
  useState,
} from 'react';
import {
  FlatList,
  Pressable,
  ScrollView,
  StyleSheet,
  Text,
  View,
} from 'react-native';

import {
  BackButton,
  Button,
  Glass,
  SFSymbol,
  useOutcomeAnnouncement,
} from './design.tsx';
import { Label } from './label.tsx';
import { useLocalization } from './localization.ts';
import { textStyles, usePalette } from './theme.ts';

export type { SettingsDestination } from '@private-email/mail-core/settings-destinations';

// The Settings destinations this client supports; the others follow their owning issues.

// A push button in a Settings row; `title` is its visible text when the label names its target.
export type SettingsButton = (
  label: string,
  action: () => Promise<void>,
  options?: Readonly<{
    title?: string;
    tone?: 'destructive' | undefined;
    disabled?: boolean;
  }>,
) => ReactNode;

// A page in place of the shown destination's, which stays beneath it.
export type SettingsDetail = Readonly<{
  title: string;
  content: ReactNode;
  onBack: () => void;
}>;

const styles = StyleSheet.create({
  window: { flex: 1, flexDirection: 'row' },
  sidebar: {
    width: 216,
    margin: spacing.s,
    marginRight: 0,
    borderRadius: 18,
    borderCurve: 'continuous',
    // Its shadow falls over the detail pane beside it.
    zIndex: 1,
  },
  sidebarBacking: {
    ...StyleSheet.absoluteFill,
    borderRadius: 18,
    borderCurve: 'continuous',
  },
  // Below the window controls, which AppKit draws on the glass.
  sidebarList: { padding: spacing.s, paddingTop: spacing.xxxl },
  account: {
    flexDirection: 'row',
    alignItems: 'center',
    gap: 10,
    minHeight: 44,
    paddingHorizontal: spacing.s,
    paddingVertical: 6,
    borderWidth: 1,
    borderRadius: 8,
    borderCurve: 'continuous',
  },
  sectionHeader: {
    ...textStyles.subheadline,
    fontWeight: '600',
    paddingHorizontal: spacing.s,
    paddingTop: 10,
    paddingBottom: spacing.xs,
  },
  item: {
    flexDirection: 'row',
    alignItems: 'center',
    gap: spacing.s,
    minHeight: 28,
    paddingHorizontal: spacing.s,
    borderWidth: 1,
    borderRadius: radius.control,
    borderCurve: 'continuous',
  },
  itemText: { flex: 1 },
  detail: { flex: 1 },
  // A page's toast, 16pt above the bottom of the window, centred on the page's column: the
  // column's insets less 20pt on each side, so a long message has room beside the sidebar.
  toast: {
    position: 'absolute',
    left: 216 + spacing.s,
    right: spacing.xs,
    bottom: spacing.l,
    alignItems: 'center',
  },
  // No wider than the slot: a longer message shortens instead of running past the window.
  toastFit: { maxWidth: '100%' },
  covered: { display: 'none' },
  // The 28pt Back keeps the title row's height and sits 12pt before the title.
  back: { marginVertical: -spacing.xs, marginRight: spacing.xs },
  // The frames' 20pt title at 22pt, and the page's content 22pt below it.
  titleRow: {
    flexDirection: 'row',
    alignItems: 'center',
    gap: spacing.s,
    paddingTop: 22,
    paddingHorizontal: spacing.xl,
    paddingBottom: 22,
  },
  content: {
    gap: spacing.s,
    paddingLeft: spacing.xl,
    paddingRight: spacing.xxl,
    paddingBottom: spacing.xl,
    maxWidth: 680,
  },
  groupHeader: {
    flexDirection: 'row',
    alignItems: 'center',
    gap: spacing.s,
    paddingTop: 10,
    paddingHorizontal: spacing.m,
  },
  cells: { marginTop: -StyleSheet.hairlineWidth },
  group: {
    overflow: 'hidden',
    borderRadius: radius.card,
    borderCurve: 'continuous',
  },
  // A destination's own list draws `content`'s column one item at a time.
  listHeader: {
    gap: spacing.s,
    paddingLeft: spacing.xl,
    paddingRight: spacing.xxl,
    maxWidth: 680,
  },
  listItem: {
    paddingLeft: spacing.xl,
    paddingRight: spacing.xxl,
    maxWidth: 680,
  },
  listGap: { paddingTop: spacing.s },
  listContent: { paddingBottom: spacing.xl },
  // An end of a card is a whole card, uniformly rounded so AppKit keeps its continuous corners,
  // that runs past the edge joining the next part, where its cell clips it.
  cell: { overflow: 'hidden' },
  // A continuous corner curves for about 1.5 radii, so each end runs two past its join.
  cellTop: { marginBottom: -2 * radius.card, paddingBottom: 2 * radius.card },
  cellBottom: { marginTop: -2 * radius.card, paddingTop: 2 * radius.card },
  row: {
    flexDirection: 'row',
    alignItems: 'center',
    gap: 10,
    minHeight: 40,
    paddingHorizontal: spacing.m,
    paddingVertical: 10,
  },
  rowText: { flex: 1, gap: 2 },
  trailing: {
    flexDirection: 'row',
    flexWrap: 'wrap',
    justifyContent: 'flex-end',
    alignItems: 'center',
    gap: spacing.s,
    flexShrink: 1,
  },
  block: {
    gap: spacing.s,
    paddingHorizontal: spacing.m,
    paddingVertical: 10,
  },
  separator: {
    position: 'absolute',
    top: 0,
    left: spacing.m,
    right: spacing.m,
    height: StyleSheet.hairlineWidth,
  },
  footer: { paddingHorizontal: spacing.m },
  rowFocus: {
    borderWidth: 2,
    borderRadius: radius.card,
    borderCurve: 'continuous',
  },
  // Inside the row, as the frames draw the focused row of a list.
  insetFocus: {
    position: 'absolute',
    top: 3,
    left: 3,
    right: 3,
    bottom: 3,
    borderWidth: 3,
    borderRadius: 7,
    borderCurve: 'continuous',
  },
  monogram: {
    alignItems: 'center',
    justifyContent: 'center',
  },
  card: {
    flexDirection: 'row',
    alignItems: 'center',
    gap: 14,
    paddingHorizontal: spacing.l,
    paddingVertical: 14,
    borderRadius: radius.card,
    borderCurve: 'continuous',
  },
  button: { alignSelf: 'flex-start' },
});

// The Mail Profile and account monogram: the first letter on brand graphite.
function AccountMonogram({
  name,
  size,
}: {
  readonly name: string;
  readonly size: number;
}) {
  const colors = usePalette();
  return (
    <View
      accessibilityElementsHidden
      importantForAccessibility="no-hide-descendants"
      style={[
        styles.monogram,
        {
          width: size,
          height: size,
          borderRadius: size / 2,
          backgroundColor: colors.brandMonogram,
        },
      ]}>
      <Text
        style={[
          size > 40 ? textStyles.title3Emphasized : textStyles.bodyEmphasized,
          { color: colors.brandOnDeep },
        ]}>
        {[...name][0]?.toLocaleUpperCase() ?? ''}
      </Text>
    </View>
  );
}

function SidebarItem({
  icon,
  label,
  selected,
  onPress,
}: {
  readonly icon: string;
  readonly label: string;
  readonly selected: boolean;
  readonly onPress: () => void;
}) {
  const colors = usePalette();
  const [focused, setFocused] = useState(false);
  return (
    <Pressable
      accessibilityLabel={label}
      accessibilityRole="button"
      accessibilityState={{ selected }}
      focusable
      onBlur={() => {
        setFocused(false);
      }}
      onFocus={() => {
        setFocused(true);
      }}
      onPress={onPress}
      style={({ pressed }) => [
        styles.item,
        (selected || pressed) && {
          backgroundColor: colors.accentSelectionSubtle,
        },
        { borderColor: focused ? colors.accentInk : 'transparent' },
      ]}>
      <SFSymbol
        name={icon}
        color={colors.accentInk}
        size={14}
      />
      <Text
        numberOfLines={1}
        style={[
          selected ? textStyles.bodyEmphasized : textStyles.body,
          styles.itemText,
          { color: colors.textPrimary },
        ]}>
        {label}
      </Text>
    </Pressable>
  );
}

// The Settings layout: the glass sidebar of destinations beside the selected destination's form.
// The Settings detail's scroll view, which a request scrolls to what it reveals.
export const SettingsScroll = createContext<
  | Readonly<{
      scroll: RefObject<ScrollView | null>;
      content: RefObject<View | null>;
    }>
  | undefined
>(undefined);

// The page's title and content, which a destination's own list scrolls above its items.
const SettingsListHeader = createContext<ReactElement | null>(null);

// Scrolls a row the keyboard moves to into its page's view.
export const RevealRow = createContext<((row: View) => void) | undefined>(
  undefined,
);

// Asks about a page's unsaved changes and resolves whether to leave the page.
export type Leave = () => Promise<boolean>;
// The shown page's Leave, which the sidebar awaits before moving to another destination.
export const SettingsLeave = createContext<RefObject<Leave | undefined>>({
  current: undefined,
});
// Whether the shown page lets the window leave it, once it asked about its unsaved changes.
export const mayLeave = async (leave: RefObject<Leave | undefined>) =>
  (await leave.current?.()) ?? true;

// A page's scroll view, which keeps its place and its content's state while a detail covers it.
// Hidden, it lays out empty, so it returns to the offset it had.
export function CoveredScrollView({
  ref,
  covered,
  style,
  ...props
}: ScrollViewProps & {
  readonly ref?: RefObject<ScrollView | null>;
  readonly covered: boolean;
}) {
  const own = useRef<ScrollView>(null);
  const scroll = ref ?? own;
  const offset = useRef(0);
  useLayoutEffect(() => {
    if (!covered && offset.current > 0) {
      scroll.current?.scrollTo({ y: offset.current, animated: false });
    }
  }, [covered, scroll]);
  const reveal = useCallback(
    (row: View) => {
      row.measureInWindow((...[, top, , height]) => {
        const list = scroll.current?.getNativeScrollRef();
        list?.measureInWindow((...[, start, , visible]) => {
          // The Command Input floats over the page's top.
          const above = top - start - 56;
          const below = top - start + height - visible;
          const shift = above < 0 ? above : Math.max(below, 0);
          if (shift !== 0) {
            scroll.current?.scrollTo({
              y: Math.max(0, offset.current + shift),
              animated: false,
            });
          }
        });
      });
    },
    [scroll],
  );
  return (
    <RevealRow value={reveal}>
      <ScrollView
        {...props}
        ref={scroll}
        onScroll={({ nativeEvent }) => {
          if (!covered) {
            offset.current = nativeEvent.contentOffset.y;
          }
        }}
        scrollEventThrottle={16}
        style={[style, covered && styles.covered]}
      />
    </RevealRow>
  );
}

// A detail's Back, which Command-[ also presses, before its title.
export function DetailTitle({
  detail: { title, onBack },
}: {
  readonly detail: SettingsDetail;
}) {
  const colors = usePalette();
  const { t } = useLocalization();
  return (
    <>
      <View style={styles.back}>
        <BackButton
          label={t('settings.back')}
          onPress={onBack}
        />
      </View>
      <Label
        accessibilityRole="header"
        style={[
          textStyles.title3Emphasized,
          { alignSelf: 'center', color: colors.textPrimary },
        ]}>
        {title}
      </Label>
    </>
  );
}

export function SettingsWindow({
  account,
  destination,
  onDestination,
  accessory,
  detail,
  onWelcome,
  list,
  leave,
  toast,
  children,
}: {
  // The Product Account the account item names.
  readonly account: string;
  readonly destination: SettingsDestination;
  readonly onDestination: (destination: SettingsDestination) => void;
  // Shown beside the destination's title, such as an activity indicator.
  readonly accessory?: ReactNode;
  // Shown in the destination's place.
  readonly detail?: SettingsDetail | undefined;
  readonly onWelcome?: () => void;
  // A destination's SettingsList, which scrolls the page with the title and children above its
  // items, so a long list mounts only the items near its visible part.
  readonly list?: ReactNode;
  // Asks the shown page about its unsaved changes, for the sidebar and for the owner.
  readonly leave: RefObject<Leave | undefined>;
  // The page's outcome toast, above its content.
  readonly toast?: ReactNode;
  readonly children: ReactNode;
}) {
  const colors = usePalette();
  const { t } = useLocalization();
  const [accountFocused, setAccountFocused] = useState(false);
  const selected = destination === 'account';
  const scroll = useRef<ScrollView>(null);
  const content = useRef<View>(null);
  const go = async (next: SettingsDestination) => {
    // The shown destination's own item leaves nothing.
    if (next === destination || (await mayLeave(leave))) {
      onDestination(next);
    }
  };
  const page = <SettingsLeave value={leave}>{children}</SettingsLeave>;
  const title = (
    <View style={styles.titleRow}>
      <Label
        accessibilityRole="header"
        style={[
          textStyles.title3Emphasized,
          { alignSelf: 'center', color: colors.textPrimary },
        ]}>
        {t(
          `settings.destinations.${onWelcome === undefined ? destination : 'privacy'}`,
        )}
      </Label>
      {accessory}
    </View>
  );
  return (
    <View style={[styles.window, { backgroundColor: colors.surfaceContent }]}>
      {/* The surface beneath the glass gives AppKit a layer to cast the sidebar's shadow from, as
          the Inbox window's glass sidebar does. */}
      <View
        style={[
          styles.sidebar,
          {
            backgroundColor: colors.surfaceContent,
            boxShadow: colors.largeGlassShadow,
          },
        ]}>
        <Glass cornerRadius={18} />
        <View
          style={[
            styles.sidebarBacking,
            { backgroundColor: colors.materialSidebarBacking },
          ]}
        />
        <ScrollView contentContainerStyle={styles.sidebarList}>
          {onWelcome === undefined ? (
            <>
              <Pressable
                accessibilityLabel={t('settings.destinations.account')}
                accessibilityRole="button"
                accessibilityState={{ selected }}
                focusable
                onBlur={() => {
                  setAccountFocused(false);
                }}
                onFocus={() => {
                  setAccountFocused(true);
                }}
                onPress={() => {
                  void go('account');
                }}
                style={({ pressed }) => [
                  styles.account,
                  (selected || pressed) && {
                    backgroundColor: colors.accentSelectionSubtle,
                  },
                  {
                    borderColor: accountFocused
                      ? colors.accentInk
                      : 'transparent',
                  },
                ]}>
                <AccountMonogram
                  name={account}
                  size={32}
                />
                <View style={styles.itemText}>
                  <Text
                    numberOfLines={1}
                    style={[
                      textStyles.bodyEmphasized,
                      { color: colors.textPrimary },
                    ]}>
                    {account}
                  </Text>
                  <Text
                    numberOfLines={1}
                    style={[
                      textStyles.subheadline,
                      { color: colors.textSecondary },
                    ]}>
                    {t('settings.destinations.account')}
                  </Text>
                </View>
              </Pressable>
              {settingsSections.map((section) => (
                <Fragment key={section.title}>
                  <Label
                    accessibilityRole="header"
                    style={[
                      styles.sectionHeader,
                      { color: colors.textSecondary },
                    ]}>
                    {t(`settings.sections.${section.title}`)}
                  </Label>
                  {section.items.map((item) => (
                    <SidebarItem
                      key={item.id}
                      icon={item.icon}
                      label={t(`settings.destinations.${item.id}`)}
                      selected={
                        destination === item.id ||
                        (destination === 'errorReporting' &&
                          item.id === 'privacy')
                      }
                      onPress={() => {
                        void go(item.id);
                      }}
                    />
                  ))}
                </Fragment>
              ))}
            </>
          ) : (
            <>
              <SidebarItem
                icon="chevron.left"
                label={t('errorReporting.backToWelcome')}
                selected={false}
                onPress={onWelcome}
              />
              <SidebarItem
                icon="hand.raised"
                label={t('settings.destinations.privacy')}
                selected
                onPress={() => undefined}
              />
            </>
          )}
        </ScrollView>
      </View>
      {list === undefined ? (
        <SettingsScroll value={{ scroll, content }}>
          <CoveredScrollView
            ref={scroll}
            covered={detail !== undefined}
            style={[styles.detail, { backgroundColor: colors.surfaceContent }]}>
            {title}
            <View
              ref={content}
              style={styles.content}>
              {page}
            </View>
          </CoveredScrollView>
        </SettingsScroll>
      ) : (
        <SettingsListHeader
          value={
            <>
              {title}
              {/* The empty view ends the column, so content above the list keeps the gap before
                  it and no content leaves none. */}
              <View style={styles.listHeader}>
                {page}
                <View />
              </View>
            </>
          }>
          {list}
        </SettingsListHeader>
      )}
      {detail === undefined ? null : (
        <ScrollView
          style={[styles.detail, { backgroundColor: colors.surfaceContent }]}>
          <View style={styles.titleRow}>
            <DetailTitle detail={detail} />
            {accessory}
          </View>
          <View style={styles.content}>{detail.content}</View>
        </ScrollView>
      )}
      <View
        pointerEvents="box-none"
        style={styles.toast}>
        <View
          pointerEvents="box-none"
          style={styles.toastFit}>
          {toast}
        </View>
      </View>
    </View>
  );
}

// The account's monogram, name and sign-in, above the Account & Devices groups.
export function AccountCard({
  name,
  detail,
}: {
  readonly name: string;
  readonly detail: string;
}) {
  return (
    <SettingsCard
      icon={
        <AccountMonogram
          name={name}
          size={48}
        />
      }
      name={name}
      detail={detail}
    />
  );
}

// What a page is about: its 48pt icon, name and detail, then an optional note at the trailing edge.
export function SettingsCard({
  icon,
  name,
  detail,
  children,
}: {
  readonly icon: ReactElement;
  readonly name: string;
  readonly detail: string | undefined;
  readonly children?: ReactNode;
}) {
  const colors = usePalette();
  return (
    <View style={[styles.card, { backgroundColor: colors.fillQuiet }]}>
      {icon}
      <View style={styles.rowText}>
        <Label
          style={[textStyles.title3Emphasized, { color: colors.textPrimary }]}>
          {name}
        </Label>
        {detail === undefined ? null : (
          <Label style={[textStyles.body, { color: colors.textSecondary }]}>
            {detail}
          </Label>
        )}
      </View>
      {children}
    </View>
  );
}

// A titled group of rows with hairlines between them and an optional explanation below.
export function SettingsGroup({
  ref,
  title,
  accessory,
  footer,
  firstSeparator = false,
  children,
}: {
  // The group's view, such as the anchor of a question asked from its rows.
  readonly ref?: Ref<View>;
  readonly title?: string | undefined;
  // Beside the title, such as the On device marker.
  readonly accessory?: ReactNode;
  readonly footer?: string | undefined;
  // Keeps the first cell's hairline along the card's top, as the Accounts frames draw it.
  readonly firstSeparator?: boolean;
  readonly children?: ReactNode;
}) {
  const colors = usePalette();
  return (
    <>
      {title === undefined ? null : (
        <View style={styles.groupHeader}>
          <Label
            accessibilityRole="header"
            style={[
              textStyles.subheadline,
              {
                alignSelf: 'center',
                fontWeight: '600',
                color: colors.textSecondary,
              },
            ]}>
            {title}
          </Label>
          {accessory}
        </View>
      )}
      {children === undefined || children === null ? null : (
        <View
          ref={ref}
          collapsable={false}
          style={[styles.group, { backgroundColor: colors.fillQuiet }]}>
          {/* Each cell draws a hairline above itself; this hides the first one. */}
          <View style={!firstSeparator && styles.cells}>{children}</View>
        </View>
      )}
      {footer === undefined ? null : (
        <View style={styles.footer}>
          <Label
            style={[textStyles.subheadline, { color: colors.textSecondary }]}>
            {footer}
          </Label>
        </View>
      )}
    </>
  );
}

// A destination's own list in SettingsWindow's place: the page's title and content, then its
// items in the page's column with the page's gap above each one not `joined` to the one before.
export function SettingsList<Item extends Readonly<{ key: string }>>({
  data,
  joined,
  renderItem,
}: {
  readonly data: readonly Item[];
  readonly joined: (item: Item) => boolean;
  readonly renderItem: (item: Item) => ReactElement;
}) {
  const colors = usePalette();
  return (
    <FlatList
      data={data}
      ListHeaderComponent={use(SettingsListHeader)}
      renderItem={({ item, index }) => (
        <View
          style={[
            styles.listItem,
            index > 0 && !joined(item) && styles.listGap,
          ]}>
          {renderItem(item)}
        </View>
      )}
      // Two screens on each side of the visible one; the default 21 mounts most long lists.
      windowSize={5}
      contentContainerStyle={styles.listContent}
      style={[styles.detail, { backgroundColor: colors.surfaceContent }]}
    />
  );
}

// One part of a group's card as its own SettingsList item. The top part hides its cell's
// hairline, as SettingsGroup does for the first cell; the bottom part closes the card.
export function SettingsGroupCell({
  edge,
  children,
}: {
  readonly edge?: 'top' | 'bottom' | undefined;
  readonly children: ReactNode;
}) {
  const colors = usePalette();
  return (
    <View style={styles.cell}>
      <View
        style={[
          edge !== undefined && styles.group,
          edge === 'top' && styles.cellTop,
          edge === 'bottom' && styles.cellBottom,
          { backgroundColor: colors.fillQuiet },
        ]}>
        {/* One tree for every edge, so a row that stops being first keeps its state. */}
        <View style={edge === 'top' && styles.cells}>{children}</View>
      </View>
    </View>
  );
}

// The hairline above a group cell; the group hides the first one.
function Hairline() {
  const colors = usePalette();
  return (
    <View style={[styles.separator, { backgroundColor: colors.separator }]} />
  );
}

// A row: an optional icon, an SF Symbol or a monogram, the title and its subtitle, then its
// trailing controls.
export function SettingsRow({
  icon,
  title,
  mark,
  titleTone,
  disabled = false,
  subtitle,
  subtitleTone,
  subtitleLines,
  separated = true,
  accessibilityLabel,
  plain = false,
  textProps,
  children,
}: {
  readonly icon?: string | ReactElement;
  readonly title: string;
  // A Text before the title on its line, such as a connection's color dot; give the row an
  // `accessibilityLabel` to name what it shows.
  readonly mark?: ReactElement;
  readonly titleTone?: 'accent' | 'destructive';
  readonly disabled?: boolean;
  readonly subtitle?: string | undefined;
  // A subtitle reporting a problem takes the warning color; a detail, such as an address, the
  // grouped row's detail ink.
  readonly subtitleTone?: 'warning' | 'detail' | undefined;
  // At most this many subtitle lines, such as a long list in a sheet sized to its content.
  readonly subtitleLines?: number;
  // Without a hairline above, such as between the choices of one question.
  readonly separated?: boolean;
  // Read as one element in place of the title and subtitle; trailing controls stay apart.
  readonly accessibilityLabel?: string | undefined;
  // Read by the button around the row, so its parts are not elements of their own.
  readonly plain?: boolean;
  // Given to the title and subtitle's view, such as the handlers that drag the row and the
  // accessibility actions of a row read as one.
  readonly textProps?: ViewProps;
  readonly children?: ReactNode;
}) {
  const colors = usePalette();
  // Each Label is its own accessibility element; a row read as one draws plain text under it.
  const Line = accessibilityLabel === undefined && !plain ? Label : Text;
  const titleStyle = [
    textStyles.body,
    {
      color:
        titleTone === undefined
          ? colors.textPrimary
          : {
              accent: colors.accentInk,
              destructive: colors.statusDestructive,
            }[titleTone],
    },
  ];
  return (
    <View style={styles.row}>
      {separated ? <Hairline /> : null}
      {typeof icon === 'string' ? (
        <SFSymbol
          name={icon}
          color={colors.accentInk}
        />
      ) : (
        icon
      )}
      <View
        {...textProps}
        accessible={accessibilityLabel !== undefined}
        accessibilityLabel={accessibilityLabel}
        accessibilityRole={
          accessibilityLabel === undefined ? undefined : 'text'
        }
        style={[styles.rowText, disabled && { opacity: 0.4 }]}>
        {mark === undefined ? (
          <Line style={titleStyle}>{title}</Line>
        ) : (
          <Text style={titleStyle}>
            {mark} {title}
          </Text>
        )}
        {subtitle === undefined ? null : (
          <Line
            style={[
              textStyles.subheadline,
              {
                color: {
                  warning: colors.statusWarning,
                  detail: colors.textDetail,
                  default: colors.textSecondary,
                }[subtitleTone ?? 'default'],
              },
            ]}
            numberOfLines={subtitleLines}>
            {subtitle}
          </Line>
        )}
      </View>
      {children === undefined ? null : (
        <View style={styles.trailing}>{children}</View>
      )}
    </View>
  );
}

// A row that acts when clicked: the subtle selection fill while pressed, stacked on the same fill
// a selected row keeps, and, on keyboard focus, the 2pt accent/ink ring in place of the system
// focus ring, drawn over the row so layout holds; `focus="inset"` draws the frames' ring of a list.
export function SettingsRowButton({
  focus = 'row',
  children,
  ...props
}: Omit<PressableProps, 'style' | 'children'> & {
  readonly ref?: Ref<View>;
  readonly focus?: 'row' | 'inset';
  readonly children: ReactNode;
}) {
  const colors = usePalette();
  const [focused, setFocused] = useState(false);
  const fill = { backgroundColor: colors.accentSelectionSubtle };
  return (
    <Pressable
      {...props}
      // A focused row's Space and Return press it even when it is disabled.
      onPress={props.disabled === true ? undefined : props.onPress}
      enableFocusRing={false}
      focusable
      onBlur={() => {
        setFocused(false);
      }}
      onFocus={() => {
        setFocused(true);
      }}
      // The selected state VoiceOver reads is the one drawn.
      style={props.accessibilityState?.selected === true && fill}>
      {({ pressed }) => (
        <>
          {pressed ? (
            <View
              pointerEvents="none"
              style={[StyleSheet.absoluteFill, fill]}
            />
          ) : null}
          {children}
          {focused ? (
            <View
              pointerEvents="none"
              style={
                focus === 'inset'
                  ? [styles.insetFocus, { borderColor: colors.focusRing }]
                  : [
                      StyleSheet.absoluteFill,
                      styles.rowFocus,
                      { borderColor: colors.accentInk },
                    ]
              }
            />
          ) : null}
        </>
      )}
    </Pressable>
  );
}

// A group cell whose content stacks: explanations, fields and their buttons.
export function SettingsBlock({ children }: { readonly children: ReactNode }) {
  return (
    <View style={styles.block}>
      <Hairline />
      {children}
    </View>
  );
}

// Makes a choice through `save`, which resolves whether this device stored it. Each refusal shows
// `unsaved` and announces it; its Try Again makes the same choice again.
export function useSavedChoice() {
  const { t } = useLocalization();
  const colors = usePalette();
  // The newest choice, with whether storage refused it: an older one refused later says nothing.
  const [choice, setChoice] = useState<
    | Readonly<{ write: () => Promise<boolean>; stored: boolean | undefined }>
    | undefined
  >(undefined);
  const save = async (write: () => Promise<boolean>) => {
    setChoice({ write, stored: undefined });
    const stored = await write();
    setChoice((newest) =>
      newest?.write === write ? { write, stored } : newest,
    );
  };
  const refused = choice?.stored === false ? choice : undefined;
  // Each refusal is a new `refused`, so VoiceOver hears it again.
  useOutcomeAnnouncement(
    refused === undefined ? undefined : t('markRead.saveFailed'),
    false,
    refused,
  );
  const unsaved =
    refused === undefined ? null : (
      <SettingsBlock>
        <Label
          accessibilityRole="alert"
          style={[textStyles.body, { color: colors.textPrimary }]}>
          {t('markRead.saveFailed')}
        </Label>
        {settingsButton(false)(t('common.retry'), () => save(refused.write))}
      </SettingsBlock>
    );
  return { save, unsaved };
}

// Settings push buttons; while registration is busy they are disabled.
export function settingsButton(busy: boolean): SettingsButton {
  return function SettingsPushButton(label, action, options) {
    return (
      <View
        key={label}
        style={styles.button}>
        <Button
          accessibilityLabel={label}
          destructive={options?.tone === 'destructive'}
          disabled={busy || options?.disabled === true}
          label={options?.title ?? label}
          onPress={() => {
            void action();
          }}
        />
      </View>
    );
  };
}
