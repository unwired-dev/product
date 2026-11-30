import type { ReactElement, ReactNode, Ref, RefObject } from 'react';
import type { PressableProps, ScrollViewProps } from 'react-native';

import { radius, spacing } from '@private-email/mail-core/theme';
import {
  createContext,
  Fragment,
  useCallback,
  useLayoutEffect,
  useRef,
  useState,
} from 'react';
import { Pressable, ScrollView, StyleSheet, Text, View } from 'react-native';

import { BackButton, Button, Glass, SFSymbol } from './design.tsx';
import { Label } from './label.tsx';
import { useLocalization } from './localization.ts';
import { textStyles, usePalette } from './theme.ts';

// The Settings destinations this client supports; the others follow their owning issues.
export type SettingsDestination =
  | 'account'
  | 'mailboxes'
  | 'profiles'
  | 'reading'
  | 'signatures'
  | 'notifications'
  | 'blockedSenders'
  | 'appearance'
  | 'language'
  | 'privacy'
  | 'errorReporting';

// The sidebar's groups below the account item, in the design's order.
const sections = [
  {
    title: 'accounts',
    items: [
      { id: 'mailboxes', icon: 'at' },
      { id: 'profiles', icon: 'person.crop.rectangle.stack' },
    ],
  },
  { title: 'mail', items: [{ id: 'reading', icon: 'text.book.closed' }] },
  { title: 'composing', items: [{ id: 'signatures', icon: 'signature' }] },
  {
    title: 'automation',
    items: [
      { id: 'notifications', icon: 'bell' },
      { id: 'blockedSenders', icon: 'hand.raised.slash' },
    ],
  },
  {
    title: 'application',
    items: [
      { id: 'appearance', icon: 'paintbrush' },
      { id: 'language', icon: 'translate' },
      { id: 'privacy', icon: 'hand.raised' },
    ],
  },
] as const;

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

// Scrolls a row the keyboard moves to into its page's view.
export const RevealRow = createContext<((row: View) => void) | undefined>(
  undefined,
);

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
  readonly children: ReactNode;
}) {
  const colors = usePalette();
  const { t } = useLocalization();
  const [accountFocused, setAccountFocused] = useState(false);
  const selected = destination === 'account';
  const scroll = useRef<ScrollView>(null);
  const content = useRef<View>(null);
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
                  onDestination('account');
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
              {sections.map((section) => (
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
                        onDestination(item.id);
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
      <SettingsScroll value={{ scroll, content }}>
        <CoveredScrollView
          ref={scroll}
          covered={detail !== undefined}
          style={[styles.detail, { backgroundColor: colors.surfaceContent }]}>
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
          <View
            ref={content}
            style={styles.content}>
            {children}
          </View>
        </CoveredScrollView>
      </SettingsScroll>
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
  children,
}: {
  // The group's view, such as the anchor of a question asked from its rows.
  readonly ref?: Ref<View>;
  readonly title?: string | undefined;
  // Beside the title, such as the On device marker.
  readonly accessory?: ReactNode;
  readonly footer?: string | undefined;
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
          <View style={styles.cells}>{children}</View>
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
  titleTone,
  disabled = false,
  subtitle,
  subtitleTone,
  subtitleLines,
  separated = true,
  accessibilityLabel,
  plain = false,
  children,
}: {
  readonly icon?: string | ReactElement;
  readonly title: string;
  readonly titleTone?: 'accent' | 'destructive';
  readonly disabled?: boolean;
  readonly subtitle?: string | undefined;
  // A subtitle reporting a problem takes the warning color.
  readonly subtitleTone?: 'warning' | undefined;
  // At most this many subtitle lines, such as a long list in a sheet sized to its content.
  readonly subtitleLines?: number;
  // Without a hairline above, such as between the choices of one question.
  readonly separated?: boolean;
  // Read as one element in place of the title and subtitle; trailing controls stay apart.
  readonly accessibilityLabel?: string | undefined;
  // Read by the button around the row, so its parts are not elements of their own.
  readonly plain?: boolean;
  readonly children?: ReactNode;
}) {
  const colors = usePalette();
  // Each Label is its own accessibility element; a row read as one draws plain text under it.
  const Line = accessibilityLabel === undefined && !plain ? Label : Text;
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
        accessible={accessibilityLabel !== undefined}
        accessibilityLabel={accessibilityLabel}
        accessibilityRole={
          accessibilityLabel === undefined ? undefined : 'text'
        }
        style={[styles.rowText, disabled && { opacity: 0.4 }]}>
        <Line
          style={[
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
          ]}>
          {title}
        </Line>
        {subtitle === undefined ? null : (
          <Line
            style={[
              textStyles.subheadline,
              {
                color:
                  subtitleTone === 'warning'
                    ? colors.statusWarning
                    : colors.textSecondary,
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
