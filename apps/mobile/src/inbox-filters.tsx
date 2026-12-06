import type { Translate } from '@private-email/localization';
import type { InboxFilter } from '@private-email/mail-core/mailboxes';
import type { Dispatch, ReactElement, ReactNode, SetStateAction } from 'react';

import {
  BottomSheet,
  Host,
  Popover,
  RNHostView,
  Button as SwiftUIButton,
} from '@expo/ui/swift-ui';
import {
  accessibilityAddTraits,
  buttonStyle,
  accessibilityLabel as spokenLabel,
} from '@expo/ui/swift-ui/modifiers';
import { filterMessages } from '@private-email/mail-core/mailboxes';
import { radius, spacing, typography } from '@private-email/mail-core/theme';
import { Fragment, use, useMemo, useState } from 'react';
import {
  ScrollView,
  StyleSheet,
  Switch,
  Text,
  useWindowDimensions,
  View,
} from 'react-native';

import { SFSymbol } from './design.tsx';
import {
  FilterControl,
  LeadingRoomContext,
  WindowBarContext,
} from './inbox-bar.tsx';
import { ipad } from './inbox-styles.ts';
import { useLocalization } from './localization.ts';
import { textStyles, usePalette } from './theme.ts';

const defaultFilter: InboxFilter = {
  excluded: new Set(),
  unread: true,
  today: false,
};

type Filtered = Parameters<typeof filterMessages>[0][number];
type Shown = Readonly<{ id: string; address?: string | undefined }>;

type Connections = ReadonlyArray<Readonly<{ id: string; address: string }>>;

const criteria = (
  t: Translate,
  { excluded, unread, today }: InboxFilter,
  connections: Connections,
) => {
  const included = connections.filter(({ id }) => !excluded.has(id));
  const [only] = included;
  return [
    ...(unread ? [t('filters.unread')] : []),
    ...(today ? [t('filters.today')] : []),
    ...(included.length === connections.length
      ? []
      : [
          included.length === 1 && only !== undefined
            ? only.address
            : t('filters.mailboxes', { count: included.length }),
        ]),
  ];
};

// Whether a filter leaves anything out.
const narrows = (filter: InboxFilter, connections: Connections) =>
  filter.unread ||
  filter.today ||
  connections.some(({ id }) => filter.excluded.has(id));

// The bar's summary of an applied filter: its one criterion, or how many apply.
const filterLabel = (
  t: Translate,
  filter: InboxFilter,
  connections: Connections,
) => {
  const applied = criteria(t, filter, connections);
  const [only] = applied;
  if (applied.length === 0 || only === undefined) {
    return t('filters.none');
  }
  return applied.length === 1
    ? only
    : t('filters.several', { count: applied.length });
};

const styles = StyleSheet.create({
  // shortcut: a fixed home-indicator inset, as Move to… uses; read the safe area if a sheet ever opens without one.
  sheet: {
    flex: 1,
    gap: ipad ? spacing.l : 10,
    paddingTop: ipad ? spacing.m : 14,
    paddingHorizontal: ipad ? spacing.m * 2 : spacing.l,
    paddingBottom: 34,
  },
  popover: {
    width: 420,
    gap: spacing.s,
    paddingTop: spacing.m,
    paddingHorizontal: spacing.l,
    paddingBottom: spacing.l,
  },
  header: {
    minHeight: 44,
    flexDirection: 'row',
    alignItems: 'center',
    justifyContent: 'center',
  },
  title: {
    ...(ipad ? typography.ipadList.title3Emphasized : textStyles.headline),
  },
  confirmButton: { position: 'absolute', right: 0, width: 44, height: 44 },
  confirm: {
    width: 44,
    height: 44,
    borderRadius: 22,
    alignItems: 'center',
    justifyContent: 'center',
  },
  list: { flexGrow: 0 },
  sections: { gap: ipad ? spacing.s : 10 },
  section: { gap: ipad ? spacing.s : 10 },
  sectionHeader: {
    ...(ipad ? typography.ipadList.body : textStyles.footnote),
    fontWeight: '600',
    paddingTop: ipad ? spacing.s : 14,
    paddingHorizontal: ipad ? 14 : spacing.l,
  },
  group: {
    overflow: 'hidden',
    borderRadius: ipad ? radius.card : radius.mailboxGroup,
    borderCurve: 'continuous',
  },
  row: {
    flexDirection: 'row',
    alignItems: 'center',
    gap: spacing.m,
    minHeight: 48,
    paddingHorizontal: ipad ? 14 : spacing.l,
    paddingVertical: ipad ? spacing.m : 13,
  },
  rowIcon: { width: 22, alignItems: 'center' },
  unchecked: { opacity: 0 },
  rowName: {
    ...(ipad
      ? { ...typography.ipadList.title3Emphasized, fontWeight: '400' }
      : textStyles.body),
    flex: 1,
  },
  separator: { height: StyleSheet.hairlineWidth },
});

function RowLabel({
  icon,
  label,
}: {
  readonly icon: string;
  readonly label: string;
}) {
  const colors = usePalette();
  return (
    <>
      <View style={styles.rowIcon}>
        <SFSymbol
          name={icon}
          size={18}
          color={colors.accentInk}
        />
      </View>
      <Text style={[styles.rowName, { color: colors.textPrimary }]}>
        {label}
      </Text>
    </>
  );
}

// A criterion chosen among others: a system button, checked by a trailing checkmark and the
// selected trait.
function CheckRow({
  icon,
  label,
  checked,
  onChange,
}: {
  readonly icon: string;
  readonly label: string;
  readonly checked: boolean;
  readonly onChange: (checked: boolean) => void;
}) {
  const colors = usePalette();
  // A text size changed while Filters is open keeps a hosted row's old height; a fresh host
  // measures the row again.
  const { fontScale } = useWindowDimensions();
  return (
    <Host
      key={fontScale}
      matchContents={{ vertical: true }}>
      <SwiftUIButton
        onPress={() => {
          onChange(!checked);
        }}
        modifiers={[
          buttonStyle('plain'),
          spokenLabel(label),
          ...(checked ? [accessibilityAddTraits(['isSelected'])] : []),
        ]}>
        <RNHostView
          boundedByHost
          matchContents={{ vertical: true }}>
          <View
            accessibilityElementsHidden
            style={styles.row}>
            <RowLabel
              icon={icon}
              label={label}
            />
            {/* Every row keeps the mark's space, so checking one never rewraps its title inside
                the host's measured height. */}
            <View style={!checked && styles.unchecked}>
              <SFSymbol
                name="checkmark"
                color={colors.accentInk}
              />
            </View>
          </View>
        </RNHostView>
      </SwiftUIButton>
    </Host>
  );
}

// An "Only …" restriction, switched on or off.
function SwitchRow({
  icon,
  label,
  value,
  onChange,
}: {
  readonly icon: string;
  readonly label: string;
  readonly value: boolean;
  readonly onChange: (value: boolean) => void;
}) {
  const colors = usePalette();
  return (
    <View style={styles.row}>
      <RowLabel
        icon={icon}
        label={label}
      />
      <Switch
        accessibilityLabel={label}
        onValueChange={onChange}
        thumbColor={colors.accentOnFill}
        trackColor={{ false: colors.fillTrack, true: colors.accentFill }}
        value={value}
      />
    </View>
  );
}

// The hairline between two rows of a group.
function Separator() {
  const colors = usePalette();
  return (
    <View style={[styles.separator, { backgroundColor: colors.separator }]} />
  );
}

// An inset group of rows under an optional header.
function Section({
  title,
  children,
}: {
  readonly title?: string;
  readonly children: ReactNode;
}) {
  const colors = usePalette();
  return (
    <View style={styles.section}>
      {title === undefined ? null : (
        <Text
          accessibilityRole="header"
          style={[styles.sectionHeader, { color: colors.textSecondary }]}>
          {title}
        </Text>
      )}
      <View style={[styles.group, { backgroundColor: colors.fillQuiet }]}>
        {children}
      </View>
    </View>
  );
}

// Filters edits a copy of the filter, which the checkmark applies.
function Filters({
  filter,
  connections,
  popover,
  onChange,
  onConfirm,
}: {
  readonly filter: InboxFilter;
  // The unified Inbox's connections, which it offers to leave out; none in any other view.
  readonly connections: Connections;
  readonly popover: boolean;
  readonly onChange: Dispatch<SetStateAction<InboxFilter>>;
  readonly onConfirm: () => void;
}) {
  const colors = usePalette();
  const { t } = useLocalization();
  const include = (id: string, included: boolean) => {
    onChange((current) => {
      const excluded = new Set(current.excluded);
      if (included) {
        excluded.delete(id);
      } else {
        excluded.add(id);
      }
      return { ...current, excluded };
    });
  };
  return (
    <View
      testID="filters"
      style={popover ? styles.popover : styles.sheet}>
      <View style={styles.header}>
        <Text
          accessibilityRole="header"
          style={[styles.title, { color: colors.textPrimary }]}>
          {t('filters.title')}
        </Text>
        <Host style={styles.confirmButton}>
          <SwiftUIButton
            onPress={onConfirm}
            modifiers={[buttonStyle('plain'), spokenLabel(t('filters.apply'))]}>
            {/* Sized by its view: opened beside the iPad's sidebar, the popover laid a filling
                label out 0pt tall, and nothing could tap it (#3132). */}
            <RNHostView matchContents>
              <View
                accessibilityElementsHidden
                style={[
                  styles.confirm,
                  { backgroundColor: colors.accentFill },
                ]}>
                <SFSymbol
                  name="checkmark"
                  size={18}
                  color={colors.accentOnFill}
                />
              </View>
            </RNHostView>
          </SwiftUIButton>
        </Host>
      </View>
      <ScrollView style={styles.list}>
        <View style={styles.sections}>
          {connections.length > 1 ? (
            <Section title={t('filters.includeFrom')}>
              {connections.map(({ id, address }, index) => (
                <Fragment key={id}>
                  {index === 0 ? null : <Separator />}
                  <CheckRow
                    icon="tray"
                    label={address}
                    checked={!filter.excluded.has(id)}
                    onChange={(included) => {
                      include(id, included);
                    }}
                  />
                </Fragment>
              ))}
            </Section>
          ) : null}
          <Section title={t('filters.include')}>
            <CheckRow
              icon="envelope.badge"
              label={t('filters.unread')}
              checked={filter.unread}
              onChange={(unread) => {
                onChange((current) => ({ ...current, unread }));
              }}
            />
          </Section>
          <Section>
            <SwitchRow
              icon="calendar"
              label={t('filters.onlyToday')}
              value={filter.today}
              onChange={(today) => {
                onChange((current) => ({ ...current, today }));
              }}
            />
          </Section>
        </View>
      </ScrollView>
    </View>
  );
}

// The Inbox's filter: whether it applies, what it keeps, and the listed rows it leaves.
export function useInboxFilter<M extends Filtered>({
  scope,
  mailboxes,
  listed,
  now,
}: Readonly<{
  scope: string | undefined;
  mailboxes: readonly Shown[];
  listed: readonly M[];
  now: number;
}>) {
  const [filter, setFilter] = useState(defaultFilter);
  const [on, setOn] = useState(false);
  // The unified Inbox offers to leave connections out; the filter keeps them in any other view.
  const connections = useMemo(
    () =>
      scope === undefined && mailboxes.length > 1
        ? mailboxes.map(({ id, address }) => ({ id, address: address ?? id }))
        : [],
    [scope, mailboxes],
  );
  // A filter is off once it leaves nothing out here, as when a view drops the connections it excluded.
  const active = on && narrows(filter, connections);
  const { timeZone } = useLocalization().settings;
  const rows = useMemo(
    () =>
      active
        ? filterMessages(listed, { filter, connections, now, timeZone })
        : listed,
    [active, filter, connections, listed, now, timeZone],
  );
  return {
    filter,
    setFilter,
    on: active,
    setOn,
    connections,
    rows,
    // The filter, not an empty mailbox, leaves the list empty.
    hidesAll: active && listed.length > 0 && rows.length === 0,
  };
}

// The bar's filter switch and summary, and the Filters the summary opens: a popover on the
// control when the bar spans a regular-width window, otherwise a sheet. Dismissing either
// discards the edits.
export function InboxFilterButton({
  state: { filter, setFilter, on, setOn, connections },
  renderControl,
}: {
  readonly state: Pick<
    ReturnType<typeof useInboxFilter>,
    'filter' | 'setFilter' | 'on' | 'setOn' | 'connections'
  >;
  // Draws the switch and summary, as the iPhone's native toolbar does with its own items.
  readonly renderControl?: (
    props: Parameters<typeof FilterControl>[0],
  ) => ReactElement;
}) {
  const { t } = useLocalization();
  const popover = use(WindowBarContext) !== undefined;
  const grouped = use(LeadingRoomContext) !== undefined;
  const [open, setOpen] = useState(false);
  const [edited, setEdited] = useState(filter);
  const controlProps = {
    label: on ? filterLabel(t, filter, connections) : undefined,
    onOpen: () => {
      setEdited(filter);
      setOpen(true);
    },
    onToggle: () => {
      // A filter left with nothing to narrow starts again from Unread.
      if (!on && !narrows(filter, connections)) {
        setFilter(defaultFilter);
      }
      setOn(!on);
    },
  };
  const control =
    renderControl === undefined ? (
      <FilterControl {...controlProps} />
    ) : (
      renderControl(controlProps)
    );
  const filters = (
    <Filters
      connections={connections}
      filter={edited}
      popover={popover}
      onChange={setEdited}
      onConfirm={() => {
        setFilter(edited);
        setOpen(false);
        // Applying nothing to narrow by turns the filter off.
        setOn(narrows(edited, connections));
      }}
    />
  );
  return popover ? (
    <Host matchContents>
      <Popover
        // Beside a shown sidebar its leading edge lines up with the control's.
        {...(grouped && { attachmentAnchor: 'leading' })}
        isPresented={open}
        onIsPresentedChange={setOpen}>
        <Popover.Trigger>
          <RNHostView matchContents>{control}</RNHostView>
        </Popover.Trigger>
        <Popover.Content>
          <RNHostView matchContents>{filters}</RNHostView>
        </Popover.Content>
      </Popover>
    </Host>
  ) : (
    <>
      {control}
      <Host matchContents>
        <BottomSheet
          isPresented={open}
          onIsPresentedChange={setOpen}>
          <RNHostView>{filters}</RNHostView>
        </BottomSheet>
      </Host>
    </>
  );
}
