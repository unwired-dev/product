import type {
  MailboxConnection,
  ProfileColor,
  Registration,
} from '@private-email/mail-core/registration';

import {
  Button,
  HStack,
  Host,
  Image,
  List,
  Section,
  Spacer,
  Text,
  VStack,
} from '@expo/ui/swift-ui';
import {
  accessibilityAddTraits,
  accessibilityElement,
  accessibilityHidden,
  accessibilityLabel,
  alignmentGuide,
  buttonStyle,
  contentShape,
  disabled,
  environment,
  font,
  foregroundStyle,
  imageScale,
  listRowBackground,
  listRowInsets,
  listSectionMargins,
  listSectionSpacing,
  listStyle,
  padding,
  scrollContentBackground,
  shapes,
} from '@expo/ui/swift-ui/modifiers';
import { profileMailboxes } from '@private-email/mail-core/mailboxes';
import { profileName } from '@private-email/mail-core/profile-windows';
import {
  connectionColorFailure,
  connectionColorName,
  orderedProfiles,
  profilesOf,
  refusedOrders,
} from '@private-email/mail-core/registration';
import { spacing } from '@private-email/mail-core/theme';
import { useState, useSyncExternalStore } from 'react';
import { Platform, StyleSheet, View } from 'react-native';

import type { SettingsDetail } from './settings.tsx';

import { Toast } from './design.tsx';
import { useLocalization } from './localization.ts';
import { useAppearance, useConnectionPalette, usePalette } from './theme.ts';

const device = Platform.OS === 'ios' && Platform.isPad ? 'ipad' : 'iphone';
// The frames' list metrics: iPad's section edges and row insets, and the footer's gap to Use
// Standard Order. The system list keeps its other metrics.
const sides =
  device === 'ipad'
    ? [
        listSectionMargins({ edges: 'leading', length: 27 }),
        listSectionMargins({ edges: 'trailing', length: 32 }),
      ]
    : [];
const insets = (vertical: number, bottom = vertical) =>
  device === 'ipad'
    ? [listRowInsets({ top: vertical, bottom, leading: 14, trailing: 13 })]
    : [];
// iPad's wider section margins would move the header and footer off the rows' text.
const aligned = device === 'ipad' ? [padding({ leading: -6 })] : [];

// Where the I2 and P2 frames place the toast: 74pt from the bottom on iPhone, clear of the home
// indicator, and 12pt above the window's edge on iPad.
const toastBottom = device === 'ipad' ? spacing.m : 74;
// P2's capsule width on iPad; iPhone's toast fills the screen's width less its margins.
const toastWidth = device === 'ipad' ? 502 : undefined;

const styles = StyleSheet.create({
  page: { flex: 1 },
  toast: {
    position: 'absolute',
    left: spacing.l,
    // P2 centres its capsule 2pt before the detail column's centre.
    right: device === 'ipad' ? spacing.l + 4 : spacing.l,
    bottom: toastBottom,
    alignItems: 'center',
  },
});

// The Colors a connection can take, as the frames list them, after No color.
const offered = [
  undefined,
  'blue',
  'indigo',
  'purple',
  'teal',
  'green',
] as const;

// A connection's Color as a dot before its name: filled in its Color, or a gray ring without one.
// A symbol rather than a text glyph, which the contrast audit would measure as text, sized by the
// name beside it as the frames draw it. It only decorates the name, so accessibility skips it.
function Dot({ color }: { readonly color: ProfileColor | undefined }) {
  const fills = useConnectionPalette();
  return (
    <Image
      systemName={color === undefined ? 'circle' : 'circle.fill'}
      color={fills[color ?? 'none']}
      modifiers={[
        font({ textStyle: device === 'ipad' ? 'subheadline' : 'body' }),
        imageScale('small'),
        accessibilityHidden(),
      ]}
    />
  );
}

// A group's header and the page's footer, in the frames' secondary text.
function Caption({
  first = false,
  emphasized = false,
  children,
}: {
  // The first group's header sits lower under the title, as the frames place it.
  readonly first?: boolean;
  readonly emphasized?: boolean;
  readonly children: string;
}) {
  const colors = usePalette();
  return (
    <Text
      modifiers={[
        font({
          textStyle: device === 'ipad' ? 'footnote' : 'subheadline',
          ...(emphasized && { weight: 'semibold' as const }),
        }),
        foregroundStyle(colors.textSecondary),
        ...aligned,
        ...(first ? [padding({ top: device === 'ipad' ? 9 : 13 })] : []),
      ]}>
      {children}
    </Text>
  );
}

// `items` with those at `sources` moved before the item at `destination`, as a system list's
// move counts it: places before the moved items are taken out.
const moved = <T,>(
  items: readonly T[],
  sources: readonly number[],
  destination: number,
) => [
  ...items.filter(
    (_, index) => index < destination && !sources.includes(index),
  ),
  ...sources.flatMap((index) => items[index] ?? []),
  ...items.filter(
    (_, index) => index >= destination && !sources.includes(index),
  ),
];

// Settings › Accounts: each Mail Profile's Mailbox Connections in their order under the Profile's
// name, each with its Color. Edit lets the system list drag one within its Profile, and Use Standard
// Order returns every Profile to the order its connections were added. A change that cannot save
// keeps the last order, and the toast's Try Again saves it again. Outside Edit, a row opens its
// Color page.
export function ConnectionOrderSettings({
  mailboxes,
  store,
  editing,
  onColor,
}: {
  readonly mailboxes: readonly MailboxConnection[];
  readonly store: Registration;
  readonly editing: boolean;
  // Opens a connection's Color page.
  readonly onColor: (connection: string) => void;
}) {
  const colors = usePalette();
  const appearance = useAppearance();
  const { t } = useLocalization();
  const { snapshot } = useSyncExternalStore(store.subscribe, store.getSnapshot);
  // A dropped order, shown until its save settles, so the row stays where it was dropped.
  const [dropped, setDropped] =
    useState<Readonly<{ profile: string; order: readonly string[] }>>();
  // The change whose save failed, which Try Again makes again.
  const [failed, setFailed] = useState<() => Promise<void>>();
  // A change still saving, which holds further changes so each starts from a stored order.
  const [saving, setSaving] = useState(false);
  // Makes `change` for each of `profiles`; a refusal keeps the order and offers the change again.
  const save = async (
    profiles: readonly string[],
    change: (profile: string) => Promise<void>,
  ) => {
    setFailed(undefined);
    setSaving(true);
    const refused = await refusedOrders(store, profiles, change);
    setDropped(undefined);
    setSaving(false);
    if (refused.length > 0) {
      setFailed(() => () => save(refused, change));
    }
  };
  const profiles = profilesOf(snapshot);
  const owners = orderedProfiles(profiles, mailboxes);
  return (
    <View style={styles.page}>
      <Host style={styles.page}>
        <List
          modifiers={[
            listStyle('insetGrouped'),
            scrollContentBackground('hidden'),
            environment('editMode', editing ? 'active' : 'inactive'),
          ]}>
          {owners.map((profile, index) => {
            const stored = profileMailboxes(mailboxes, profile);
            const order: readonly MailboxConnection[] =
              dropped?.profile === profile
                ? dropped.order.flatMap(
                    (id) => stored.find((mailbox) => mailbox.id === id) ?? [],
                  )
                : stored;
            return (
              <Section
                key={profile}
                modifiers={[
                  ...sides,
                  ...(index === owners.length - 1
                    ? [listSectionSpacing(4)]
                    : []),
                ]}
                header={
                  <Caption
                    first={index === 0}
                    emphasized>
                    {profileName(t, profile, profiles)}
                  </Caption>
                }
                footer={
                  index === owners.length - 1 ? (
                    <Caption>{t('mailboxes.orderFooter')}</Caption>
                  ) : undefined
                }>
                <List.ForEach
                  data={order}
                  keyExtractor={({ id }) => id}
                  // Rows move only in edit mode, as the footer says, and not while a change saves.
                  {...(editing &&
                    !saving && {
                      onMove: (sources: number[], destination: number) => {
                        const from = order.map(({ id }) => id);
                        const next = moved(from, sources, destination);
                        setDropped({ profile, order: next });
                        void save([profile], (owner) =>
                          store.arrangeMailboxes(owner, next, from),
                        );
                      },
                    })}>
                  {({ item: { id, provider, address, color } }) => {
                    const name = t(`mailProviders.${provider}`);
                    const label = accessibilityLabel(
                      t('connectionColors.row', {
                        provider: name,
                        address,
                        color: connectionColorName(t, color),
                      }),
                    );
                    const text = (
                      <VStack
                        alignment="leading"
                        spacing={device === 'ipad' ? 2 : 4}>
                        <HStack spacing={4}>
                          <Dot color={color} />
                          <Text
                            modifiers={[
                              font({
                                textStyle:
                                  device === 'ipad' ? 'subheadline' : 'body',
                              }),
                              foregroundStyle(colors.textPrimary),
                            ]}>
                            {name}
                          </Text>
                        </HStack>
                        <Text
                          modifiers={[
                            font({ textStyle: 'footnote' }),
                            foregroundStyle(colors.textDetail),
                          ]}>
                          {address}
                        </Text>
                      </VStack>
                    );
                    const row = [
                      listRowBackground(colors.fillQuiet),
                      ...insets(13, 12.5),
                    ];
                    // While editing, the row only moves; otherwise it opens its Color page.
                    return editing ? (
                      <HStack
                        modifiers={[
                          ...row,
                          accessibilityElement('ignore'),
                          label,
                        ]}>
                        {text}
                        <Spacer />
                      </HStack>
                    ) : (
                      <Button
                        modifiers={[...row, buttonStyle('plain'), label]}
                        onPress={() => {
                          onColor(id);
                        }}>
                        {/* A plain button takes taps only where its label draws; the row takes them all. */}
                        <HStack
                          spacing={8}
                          modifiers={[contentShape(shapes.rectangle())]}>
                          {text}
                          <Spacer />
                          <Text
                            modifiers={[
                              font(
                                device === 'ipad'
                                  ? {
                                      textStyle: 'subheadline',
                                      weight: 'medium',
                                    }
                                  : { textStyle: 'body' },
                              ),
                              // The I1 Dark frame takes the system's secondary label there.
                              foregroundStyle(
                                device !== 'ipad' && appearance === 'dark'
                                  ? colors.labelSecondary
                                  : colors.textSecondary,
                              ),
                            ]}>
                            {connectionColorName(t, color)}
                          </Text>
                          <Image
                            systemName="chevron.right"
                            color={
                              device === 'ipad'
                                ? colors.textSecondary
                                : colors.labelTertiary
                            }
                            modifiers={[
                              font({
                                // P1's chevron ink measures 6×11pt.
                                size: device === 'ipad' ? 12 : 17,
                                weight: 'semibold',
                              }),
                            ]}
                          />
                        </HStack>
                      </Button>
                    );
                  }}
                </List.ForEach>
              </Section>
            );
          })}
          {owners.length === 0 ? null : (
            <Section modifiers={sides}>
              <Button
                label={t('mailboxes.standardOrder')}
                modifiers={[
                  buttonStyle('plain'),
                  disabled(saving),
                  font({
                    textStyle: device === 'ipad' ? 'subheadline' : 'body',
                  }),
                  foregroundStyle(colors.accentInk),
                  listRowBackground(colors.fillQuiet),
                  ...insets(13),
                ]}
                onPress={() => {
                  void save(owners, store.resetMailboxOrder);
                }}
              />
            </Section>
          )}
        </List>
      </Host>
      <View
        pointerEvents="box-none"
        style={styles.toast}>
        <Toast
          open={failed !== undefined}
          symbol="exclamationmark.triangle.fill"
          width={toastWidth}
          message={t('mailboxes.orderFailed')}
          action={t('common.retry')}
          onAction={() => {
            void failed?.();
          }}
        />
      </View>
    </View>
  );
}

type Choice = Readonly<{ connection: string; color: ProfileColor | undefined }>;

// A connection's Color page: No color and each Color, with a check on the stored one. A save that
// fails keeps the last Color and says so, and Try Again saves the choice again.
function ConnectionColorPage({
  mailbox,
  store,
  chosen,
  choose,
}: {
  readonly mailbox: MailboxConnection;
  readonly store: Registration;
  readonly chosen: Choice | undefined;
  readonly choose: (color: ProfileColor | undefined) => void;
}) {
  const colors = usePalette();
  const { t } = useLocalization();
  // The toast's height while it shows; the list ends above it so it covers no row or footer.
  const [toast, setToast] = useState(0);
  const { busy, colorFailure } = useSyncExternalStore(
    store.subscribe,
    store.getSnapshot,
  );
  const name = t(`mailProviders.${mailbox.provider}`);
  const failed = (connection: string) =>
    chosen === undefined
      ? ''
      : connectionColorFailure(
          t,
          { chosen: chosen.color, current: mailbox.color },
          connection,
        );
  return (
    <View style={styles.page}>
      {/* The page takes no text, and a keyboard closed before it opened must not shorten its list. */}
      <Host
        style={styles.page}
        ignoreSafeArea="keyboard">
        <List
          modifiers={[
            listStyle('insetGrouped'),
            scrollContentBackground('hidden'),
            ...(toast > 0 ? [padding({ bottom: toast + toastBottom })] : []),
          ]}>
          <Section
            modifiers={sides}
            header={
              <Caption
                first
                emphasized>
                {t('connectionColors.heading', {
                  provider: name,
                  address: mailbox.address,
                })}
              </Caption>
            }
            footer={<Caption>{t('connectionColors.pageFooter')}</Caption>}>
            {offered.map((color) => (
              <Button
                key={color ?? 'none'}
                modifiers={[
                  buttonStyle('plain'),
                  disabled(busy),
                  listRowBackground(colors.fillQuiet),
                  ...insets(13),
                  accessibilityLabel(connectionColorName(t, color)),
                  ...(color === mailbox.color
                    ? [accessibilityAddTraits(['isSelected'])]
                    : []),
                ]}
                onPress={() => {
                  if (color !== mailbox.color) {
                    choose(color);
                  }
                }}>
                <HStack
                  spacing={4}
                  modifiers={[
                    contentShape(shapes.rectangle()),
                    // The frames start each separator under the dot, not the name.
                    alignmentGuide('listRowSeparatorLeading', 0),
                  ]}>
                  <Dot color={color} />
                  <Text
                    modifiers={[
                      font({
                        textStyle: device === 'ipad' ? 'subheadline' : 'body',
                      }),
                      foregroundStyle(colors.textPrimary),
                    ]}>
                    {connectionColorName(t, color)}
                  </Text>
                  <Spacer />
                  {color === mailbox.color ? (
                    <Image
                      systemName="checkmark"
                      size={device === 'ipad' ? 12 : 14}
                      color={colors.textSecondary}
                    />
                  ) : null}
                </HStack>
              </Button>
            ))}
          </Section>
        </List>
      </Host>
      <View
        pointerEvents="box-none"
        style={styles.toast}
        onLayout={({ nativeEvent }) => {
          setToast(nativeEvent.layout.height);
        }}>
        <Toast
          open={
            chosen?.connection === mailbox.id && colorFailure === mailbox.id
          }
          symbol="exclamationmark.triangle.fill"
          width={toastWidth}
          message={failed(name)}
          messageLabel={failed(mailbox.address)}
          action={t('common.retry')}
          onAction={() => {
            if (chosen !== undefined) {
              choose(chosen.color);
            }
          }}
        />
      </View>
    </View>
  );
}

// The Color page of the connection a row of Settings › Accounts opened, until it is closed or the
// connection leaves.
export function useConnectionColorDetail({
  mailboxes,
  store,
}: {
  readonly mailboxes: readonly MailboxConnection[];
  readonly store: Registration;
}) {
  const { t } = useLocalization();
  const [opened, setOpened] = useState<string>();
  // The last Color chosen on the page, which a failed save names and Try Again saves again.
  const [chosen, setChosen] = useState<Choice>();
  const mailbox = mailboxes.find(({ id }) => id === opened);
  const close = () => {
    setOpened(undefined);
  };
  const shown: SettingsDetail | undefined =
    mailbox === undefined
      ? undefined
      : {
          id: 'connection-color',
          title: t('connectionColors.title'),
          backOnly: true,
          list: true,
          onBack: close,
          content: (
            <ConnectionColorPage
              mailbox={mailbox}
              store={store}
              chosen={chosen}
              choose={(color) => {
                setChosen({ connection: mailbox.id, color });
                void store.colorMailbox(mailbox.id, color);
              }}
            />
          ),
        };
  return {
    open: (connection: string) => {
      setChosen(undefined);
      setOpened(connection);
    },
    close,
    shown,
  };
}
