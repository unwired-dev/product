import type {
  PrivateSync as PrivateSyncState,
  Registration,
  RegistrationScreen,
  RevocationFailure,
  TrustedDevice,
} from '@private-email/mail-core/registration';

import {
  recoveryKeyEntry,
  revocationNotice,
  revocationProposal,
  trustedDevicesOf,
} from '@private-email/mail-core/registration';
import { radius, spacing } from '@private-email/mail-core/theme';
import {
  use,
  useCallback,
  useEffect,
  useMemo,
  useRef,
  useState,
  useSyncExternalStore,
} from 'react';
import {
  AccessibilityInfo,
  ActivityIndicator,
  StyleSheet,
  Text,
  TextInput,
  View,
} from 'react-native';

import type { SettingsButton, SettingsDetail } from './settings.tsx';

import {
  AnnouncedAlert,
  SFSymbol,
  useConfirmation,
  useNow,
  useOutcomeAnnouncement,
} from './design.tsx';
import { Label } from './label.tsx';
import { useLocalization, useMessageDateFormats } from './localization.ts';
import {
  RevealRow,
  SettingsCard,
  SettingsGroup,
  SettingsRow,
  SettingsRowButton,
  settingsButton,
} from './settings.tsx';
import { textStyles, usePalette } from './theme.ts';

const styles = StyleSheet.create({
  // The frames draw each kind's symbol 11pt and monochrome, in an 18 by 13 slot.
  kind: { width: 18, height: 13 },
  // The chevron's own width, so it ends at the row's padding.
  chevron: { width: 8, height: 13 },
  symbol: {
    width: 48,
    height: 48,
    borderRadius: 12,
    borderCurve: 'continuous',
  },
  // The symbol is centred in its tile, like the kind in its slot.
  glyph: { width: 48, height: 48 },
  // The frames draw the neutral symbol low in its tile.
  neutral: { top: 2 },
  // The frames' space before the Remove group, beyond the page's own gap.
  gap: { height: spacing.xs },
  notice: {
    flexDirection: 'row',
    gap: spacing.s,
    paddingHorizontal: spacing.m,
    paddingVertical: 10,
  },
  noticeSymbol: { width: 16, height: 16 },
  noticeText: { flex: 1 },
  proposal: { gap: 6 },
  inset: { paddingHorizontal: spacing.m },
  group: {
    borderRadius: radius.card,
    borderCurve: 'continuous',
    overflow: 'hidden',
  },
  key: { paddingVertical: spacing.s },
  recoveryKey: {
    ...textStyles.title3Emphasized,
    fontWeight: '500',
    textAlign: 'center',
  },
  entry: {
    ...textStyles.body,
    minHeight: 31,
    marginTop: 6,
    paddingHorizontal: spacing.m,
    paddingVertical: 6,
    borderWidth: 1.5,
    borderColor: 'transparent',
  },
  // The frames set the form's captions on 13pt lines.
  caption: { ...textStyles.subheadline, lineHeight: 13 },
  actions: {
    flexDirection: 'row',
    alignSelf: 'flex-end',
    gap: spacing.s,
    marginTop: 2,
  },
});

type Account = Readonly<{
  privateSync?: PrivateSyncState;
  trustedDevices?: string;
  revocationDevice?: string;
  revocationRecoveryKey?: string;
  revocationNotice?: 'removed' | 'renewed' | 'unconfirmed' | 'superseded';
}>;

// A removal's outcome beside its symbol, in a group of its own.
function RevocationNotice({
  message,
  removed = false,
}: {
  readonly message: string;
  readonly removed?: boolean;
}) {
  const colors = usePalette();
  return (
    <SettingsGroup>
      <View style={styles.notice}>
        <SFSymbol
          name={
            removed ? 'checkmark.circle.fill' : 'exclamationmark.triangle.fill'
          }
          size={14}
          color={removed ? colors.accentInk : colors.statusWarning}
          style={styles.noticeSymbol}
        />
        <View style={styles.noticeText}>
          {/* TrustedDeviceNotice announces it, wherever it shows. */}
          <Label
            accessibilityRole="alert"
            style={[textStyles.body, { color: colors.textPrimary }]}>
            {message}
          </Label>
        </View>
      </View>
    </SettingsGroup>
  );
}

// A prepared removal happens only after its replacement Recovery Key is confirmed as saved.
function RevocationProposal({
  button,
  failure,
  name,
  recoveryKey,
  store,
}: {
  readonly button: SettingsButton;
  readonly failure: RevocationFailure | undefined;
  readonly name: string;
  readonly recoveryKey: string;
  readonly store: Registration;
}) {
  const colors = usePalette();
  const { t } = useLocalization();
  const [entry, setEntry] = useState('');
  const mismatch = failure === 'mismatch';
  return (
    <View style={styles.proposal}>
      <View style={styles.inset}>
        <Label
          accessibilityRole="header"
          style={[
            textStyles.subheadline,
            { fontWeight: '600', color: colors.textSecondary },
          ]}>
          {t('revocation.proposal', { name })}
        </Label>
      </View>
      {/* A selectable text draws at its own top, so the group pads it. */}
      <View
        style={[
          styles.group,
          styles.inset,
          styles.key,
          { backgroundColor: colors.fillQuiet },
        ]}>
        <Text
          selectable
          testID="revocation-recovery-key"
          style={[styles.recoveryKey, { color: colors.textPrimary }]}>
          {recoveryKey}
        </Text>
      </View>
      <View style={styles.inset}>
        <Label style={[styles.caption, { color: colors.textSecondary }]}>
          {t('revocation.prompt', { name })}
        </Label>
      </View>
      <TextInput
        accessibilityLabel={t('revocation.label')}
        autoCapitalize="characters"
        autoComplete="off"
        autoCorrect={false}
        onChangeText={(text) => {
          setEntry(recoveryKeyEntry(text));
        }}
        placeholder={t('revocation.label')}
        placeholderTextColor={colors.textSecondary}
        style={[
          styles.group,
          styles.entry,
          { backgroundColor: colors.fillQuiet, color: colors.textPrimary },
          mismatch && { borderColor: colors.statusDestructive },
        ]}
        value={entry}
      />
      {mismatch ? (
        <View style={styles.inset}>
          <AnnouncedAlert
            style={[styles.caption, { color: colors.statusDestructive }]}>
            {t('revocation.mismatch')}
          </AnnouncedAlert>
        </View>
      ) : null}
      <View style={styles.actions}>
        {button(t('revocation.cancel'), store.cancelRevocation)}
        {button(
          t('revocation.remove', { name }),
          () => store.confirmRevocation(entry),
          {
            tone: 'destructive',
            disabled: entry.replaceAll('-', '').length < 4,
          },
        )}
      </View>
    </View>
  );
}

// Each kind's symbol; a device that has not reported its kind shows a neutral one.
const symbols = {
  iphone: 'iphone',
  ipad: 'ipad',
  mac: 'laptopcomputer',
} as const;
const symbolOf = ({ kind }: TrustedDevice) =>
  kind === undefined ? 'laptopcomputer.and.iphone' : symbols[kind];

type RemovalPhase = 'preparing' | 'tried';

function useAddedDate() {
  const { settings } = useLocalization();
  return useMemo(
    () => new Intl.DateTimeFormat(settings.locale, { dateStyle: 'medium' }),
    [settings.locale],
  );
}

// A label with its value, which VoiceOver reads as one element.
function Fact({
  title,
  value,
}: {
  readonly title: string;
  readonly value: string;
}) {
  const colors = usePalette();
  return (
    <SettingsRow
      title={title}
      accessibilityLabel={`${title}, ${value}`}>
      <Text
        accessibilityElementsHidden
        style={[textStyles.body, { color: colors.textSecondary }]}>
        {value}
      </Text>
    </SettingsRow>
  );
}

// What the device's sealed record says: its kind, when it was added and when it was last active.
function DeviceFacts({ device }: { readonly device: TrustedDevice }) {
  const colors = usePalette();
  const { t } = useLocalization();
  const added = useAddedDate();
  const dates = useMessageDateFormats();
  const now = useNow();
  const current = device.current === true;
  const kind =
    device.kind === undefined
      ? undefined
      : t('revocation.kind', { context: device.kind });
  const unreported =
    device.activeAt === undefined ? t('revocation.notReported') : undefined;
  return (
    <>
      <SettingsCard
        icon={
          <View
            style={[styles.symbol, { backgroundColor: colors.surfaceContent }]}>
            <SFSymbol
              name={symbolOf(device)}
              // The frames' neutral symbol is drawn larger than a kind's.
              size={device.kind === undefined ? 26 : 22}
              monochrome
              color={colors.accentInk}
              style={[
                styles.glyph,
                device.kind === undefined && styles.neutral,
              ]}
            />
          </View>
        }
        name={device.name}
        detail={current ? t('revocation.thisMac') : kind}>
        {current ? (
          <Label
            style={[
              textStyles.body,
              { alignSelf: 'center', color: colors.textSecondary },
            ]}>
            {t('revocation.currentDevice')}
          </Label>
        ) : null}
      </SettingsCard>
      <SettingsGroup footer={current ? t('revocation.signOutMac') : unreported}>
        <Fact
          title={t('revocation.addedLabel')}
          value={added.format(device.registeredAt)}
        />
        {current || device.activeAt === undefined ? null : (
          <Fact
            title={t('revocation.lastActiveLabel')}
            value={dates.header(t, new Date(device.activeAt), now)}
          />
        )}
      </SettingsGroup>
    </>
  );
}

// Removal is confirmed here; the native side then asks for a new sign-in and prepares it.
function RemoveDevice({
  busy,
  device,
  failure,
  removal,
  onRemoval,
  store,
}: {
  readonly busy: boolean;
  readonly device: TrustedDevice;
  readonly failure: RevocationFailure | undefined;
  // Whether this removal is being prepared or has been tried, which its failure answers.
  readonly removal: RemovalPhase | undefined;
  readonly onRemoval: (phase: RemovalPhase) => void;
  readonly store: Registration;
}) {
  const colors = usePalette();
  const { t } = useLocalization();
  const { anchor, confirm } = useConfirmation();
  const { name } = device;
  const remove = async () => {
    const owner = store.getSnapshot().snapshot;
    if (
      (await confirm({
        title: t('revocation.confirmTitle', { name }),
        detail: t('revocation.confirm', { name }),
        cancel: t('revocation.cancel'),
        action: t('revocation.remove', { name }),
        symbol: {
          name: symbolOf(device),
          color: colors.accentInk,
          tile: colors.fillQuiet,
          outline: true,
        },
      })) &&
      store.getSnapshot().snapshot === owner
    ) {
      onRemoval('preparing');
      await store.revokeTrustedDevice(device.id);
      onRemoval('tried');
    }
  };
  return (
    <>
      <View style={styles.gap} />
      <SettingsGroup ref={anchor}>
        <SettingsRowButton
          accessibilityRole="button"
          accessibilityLabel={t('revocation.remove', { name })}
          accessibilityState={{ disabled: busy }}
          disabled={busy}
          onPress={() => {
            void remove();
          }}>
          <SettingsRow
            title={t('settings.remove')}
            titleTone="destructive"
            disabled={busy}
            plain>
            {removal === 'preparing' ? (
              <ActivityIndicator
                size="small"
                color={colors.textSecondary}
              />
            ) : null}
          </SettingsRow>
        </SettingsRowButton>
      </SettingsGroup>
      {removal === 'tried' && failure === 'prepare-failed' ? (
        <RevocationNotice message={t('revocation.prepare-failed')} />
      ) : null}
    </>
  );
}

// A prepared removal with what last happened to it.
function PreparedRemoval({
  account,
  button,
  failure,
  store,
}: {
  readonly account: Account;
  readonly button: SettingsButton;
  readonly failure: RevocationFailure | undefined;
  readonly store: Registration;
}) {
  const { t } = useLocalization();
  const proposal = revocationProposal(t, account);
  if (proposal === undefined) {
    return null;
  }
  const notice = revocationNotice(t, account, failure);
  return (
    <>
      {notice === undefined ? null : <RevocationNotice message={notice} />}
      <RevocationProposal
        // An entry typed for one proposed key never carries over to a renewed one.
        key={proposal.recoveryKey}
        button={button}
        failure={failure}
        name={proposal.name}
        recoveryKey={proposal.recoveryKey}
        store={store}
      />
    </>
  );
}

// One device's facts and, for another device, its removal, which waits here for its replacement
// Recovery Key.
function DeviceDetail({
  busy,
  device,
  removal,
  onRemoval,
  ...proposal
}: Parameters<typeof PreparedRemoval>[0] & {
  readonly busy: boolean;
  readonly device: TrustedDevice;
  readonly removal: RemovalPhase | undefined;
  readonly onRemoval: (phase: RemovalPhase) => void;
}) {
  const { t } = useLocalization();
  const { account, failure, store } = proposal;
  // While a removal waits for confirmation, no other one starts.
  const prepared = revocationProposal(t, account) !== undefined;
  return (
    <>
      <DeviceFacts device={device} />
      {prepared && account.revocationDevice === device.id ? (
        <PreparedRemoval {...proposal} />
      ) : null}
      {prepared || device.current === true ? null : (
        <RemoveDevice
          busy={busy}
          device={device}
          failure={failure}
          removal={removal}
          onRemoval={onRemoval}
          store={store}
        />
      )}
    </>
  );
}

// The Trusted Device whose detail Settings shows. `row` stays after it closes, which keeps the row
// that opened it selected.
export type DeviceDetailState = Readonly<{
  row: string | undefined;
  open: (id: string) => void;
  forget: () => void;
  shown: SettingsDetail | undefined;
}>;

export function useTrustedDeviceDetail({
  screen,
  store,
}: {
  readonly screen: RegistrationScreen;
  readonly store: Registration;
}): DeviceDetailState {
  const { snapshot, busy, revocationFailure } = useSyncExternalStore(
    store.subscribe,
    store.getSnapshot,
  );
  const account = snapshot.kind === 'signed-out' ? undefined : snapshot;
  // Only a device holding the account keys approves or removes devices.
  const listed =
    screen.actions.settings &&
    screen.privateSync.approvesDevices &&
    account?.privateSync === 'ready';
  const [opened, setOpened] =
    useState<Readonly<{ id: string; open: boolean }>>();
  // The device last asked to be removed, which outlives its detail: a failure answers it there.
  const [attempt, setAttempt] =
    useState<Readonly<{ id: string; phase: RemovalPhase }>>();
  const device =
    opened?.open === true && listed
      ? trustedDevicesOf(account).find(({ id }) => id === opened.id)
      : undefined;
  // A device that left the list closes its detail, which does not reopen if it is listed again.
  if (opened?.open === true && device === undefined) {
    setOpened({ ...opened, open: false });
  }
  return {
    row: opened?.id,
    open: (id) => {
      setOpened({ id, open: true });
    },
    forget: () => {
      setOpened(undefined);
    },
    shown:
      device === undefined || account === undefined
        ? undefined
        : {
            title: device.name,
            onBack: () => {
              setOpened({ id: device.id, open: false });
            },
            content: (
              <DeviceDetail
                key={device.id}
                account={account}
                busy={busy}
                button={settingsButton(busy)}
                device={device}
                failure={revocationFailure}
                removal={attempt?.id === device.id ? attempt.phase : undefined}
                onRemoval={(phase) => {
                  setAttempt({ id: device.id, phase });
                }}
                store={store}
              />
            ),
          },
  };
}

// A removal's outcome at the top of Account & Devices, unless the proposal or an open detail says it.
export function TrustedDeviceNotice({
  account,
  approves,
  detail,
  failure,
}: {
  readonly account: Account;
  readonly approves: boolean;
  readonly detail: DeviceDetailState;
  readonly failure: RevocationFailure | undefined;
}) {
  const { t } = useLocalization();
  const notice = revocationNotice(t, account, failure);
  const prepared = revocationProposal(t, account) !== undefined;
  // Account & Devices stays mounted under a detail, so moving the notice never announces it again.
  useOutcomeAnnouncement(approves || prepared ? notice : undefined, false);
  return !approves ||
    notice === undefined ||
    detail.shown !== undefined ||
    prepared ? null : (
    <RevocationNotice
      message={notice}
      removed={failure === undefined && account.revocationNotice === 'removed'}
    />
  );
}

// Up and Down Arrow move between rows, beside the keys that press one.
const rowKeys = [
  { key: ' ' },
  { key: 'Enter' },
  { key: 'ArrowUp' },
  { key: 'ArrowDown' },
];

// The account's Trusted Devices, each opening its detail. A prepared removal the open detail does
// not show, such as one kept over a relaunch, takes the list's place.
export function TrustedDevices({
  account,
  approves,
  button,
  detail,
  failure,
  store,
}: {
  readonly account: Account;
  readonly approves: boolean;
  readonly button: SettingsButton;
  readonly detail: DeviceDetailState;
  readonly failure: RevocationFailure | undefined;
  readonly store: Registration;
}) {
  const colors = usePalette();
  const { t } = useLocalization();
  const added = useAddedDate();
  const dates = useMessageDateFormats();
  const now = useNow();
  const rows = useRef(new Map<string, View>());
  // Closing the detail gives the keyboard and VoiceOver back the row that opened it.
  const { row } = detail;
  const open = detail.shown !== undefined;
  const reveal = use(RevealRow);
  // Gives a row the keyboard and VoiceOver focus and scrolls it into view. React Native's own
  // `focus` acts on no View here.
  const focusRow = useCallback(
    (view: View | undefined) => {
      if (view !== undefined) {
        AccessibilityInfo.sendAccessibilityEvent(view, 'focus');
        reveal?.(view);
      }
    },
    [reveal],
  );
  const opened = useRef(open);
  useEffect(() => {
    const closed = opened.current && !open && row !== undefined;
    opened.current = open;
    if (!closed) {
      return undefined;
    }
    // The list is shown again only with the next frame, and a hidden row takes no focus.
    const frame = requestAnimationFrame(() => {
      focusRow(rows.current.get(row));
    });
    return () => {
      cancelAnimationFrame(frame);
    };
  }, [focusRow, open, row]);
  // The Mac in hand says so; another device shows when it was last active, with its exact time, or
  // when it was added until it reports.
  const secondLine = (device: TrustedDevice) => {
    if (device.current === true) {
      return t('revocation.thisMac');
    }
    if (device.activeAt === undefined) {
      return t('revocation.added', {
        date: added.format(device.registeredAt),
      });
    }
    const at = new Date(device.activeAt);
    const day = dates.day(at.toISOString(), now);
    if (day === 'today' || day === 'yesterday') {
      return t(
        day === 'today'
          ? 'revocation.lastActiveToday'
          : 'revocation.lastActiveYesterday',
        { time: dates.time.format(at) },
      );
    }
    return t('revocation.lastActive', { date: dates.header(t, at, now) });
  };
  const devices =
    approves && account.privateSync === 'ready'
      ? trustedDevicesOf(account)
      : [];
  // A retained proposal stays confirmable after this device loses its encryption key, when it
  // can no longer approve devices but may still need to repeat the exact removal it sent. Once
  // its detail was opened, its row reopens the proposal.
  if (
    !open &&
    revocationProposal(t, account) !== undefined &&
    (row === undefined ||
      !devices.some(({ id }) => id === account.revocationDevice))
  ) {
    return (
      <PreparedRemoval
        account={account}
        button={button}
        failure={failure}
        store={store}
      />
    );
  }
  if (devices.length === 0) {
    return null;
  }
  return (
    <SettingsGroup
      title={t('revocation.title')}
      footer={t('revocation.footer')}>
      {devices.map((device, index) => {
        const subtitle = secondLine(device);
        const current =
          device.current === true ? t('revocation.currentDevice') : undefined;
        return (
          <SettingsRowButton
            key={device.id}
            ref={(view) => {
              if (view !== null) {
                rows.current.set(device.id, view);
              }
              return () => {
                rows.current.delete(device.id);
              };
            }}
            focus="inset"
            accessibilityRole="button"
            // VoiceOver reads the kind, name, Current Device and second line as one element.
            accessibilityLabel={[
              device.kind === undefined
                ? undefined
                : t('revocation.kind', { context: device.kind }),
              device.name,
              current,
              subtitle,
            ]
              .filter((part) => part !== undefined)
              .join(', ')}
            accessibilityHint={t('revocation.showsDetails')}
            accessibilityState={{ selected: row === device.id }}
            keyDownEvents={rowKeys}
            onKeyDown={({ nativeEvent: { key } }) => {
              const step = { ArrowUp: -1, ArrowDown: 1 }[key];
              const next =
                step === undefined ? undefined : devices[index + step];
              focusRow(rows.current.get(next?.id ?? ''));
            }}
            onPress={() => {
              detail.open(device.id);
            }}>
            <SettingsRow
              icon={
                <SFSymbol
                  name={symbolOf(device)}
                  color={colors.accentInk}
                  monochrome
                  size={11}
                  style={styles.kind}
                />
              }
              title={device.name}
              subtitle={subtitle}
              plain>
              {current === undefined ? null : (
                <Text
                  style={[
                    textStyles.body,
                    { color: colors.labelSecondary, fontWeight: '500' },
                  ]}>
                  {current}
                </Text>
              )}
              <SFSymbol
                name="chevron.right"
                semibold
                size={10}
                color={colors.labelTertiary}
                style={styles.chevron}
              />
            </SettingsRow>
          </SettingsRowButton>
        );
      })}
    </SettingsGroup>
  );
}
