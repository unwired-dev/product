import type {
  PrivateSync as PrivateSyncState,
  Registration,
  RegistrationSnapshot,
  RevocationFailure,
  TrustedDevice,
} from '@private-email/mail-core/registration';

import {
  Alert,
  Button,
  Host,
  Spacer,
  Text as SwiftUIText,
} from '@expo/ui/swift-ui';
import {
  background,
  buttonStyle,
  contentShape,
  disabled as inactive,
  font,
  foregroundStyle,
  frame,
  shapes,
} from '@expo/ui/swift-ui/modifiers';
import {
  recoveryKeyEntry,
  revocationNotice,
  revocationProposal,
  trustedDevicesOf,
} from '@private-email/mail-core/registration';
import {
  ipadListScale,
  radius,
  spacing,
  typography,
} from '@private-email/mail-core/theme';
import { useCallback, useLayoutEffect, useMemo, useRef, useState } from 'react';
import {
  ActivityIndicator,
  StyleSheet,
  Text,
  TextInput,
  View,
} from 'react-native';

import type { SettingsButton, SettingsDetail } from './settings.tsx';

import { SFSymbol, useOutcomeAnnouncement } from './design.tsx';
import { useLocalization, useMessageDateFormats } from './localization.ts';
import { useNow } from './mailbox-state.ts';
import {
  PushButtonRow,
  SettingsActionRow,
  SettingsCard,
  SettingsGroup,
  SettingsRow,
  settingsColumns,
} from './settings.tsx';
import { textStyles, usePalette } from './theme.ts';

// The system alert owns presentation, focus and Escape; Cancel's role makes it the dismissal choice.
function DeviceConfirmation({
  name,
  onCancel,
  onConfirm,
}: {
  readonly name: string;
  readonly onCancel: () => void;
  readonly onConfirm: () => void;
}) {
  const { t } = useLocalization();
  return (
    <Host matchContents>
      <Alert
        testID="device-removal-confirmation"
        title={t('revocation.confirmTitle', { name })}
        isPresented
        // The system can close the alert without a choice; that cancels the removal as Cancel does.
        onIsPresentedChange={(presented) => {
          if (!presented) {
            onCancel();
          }
        }}>
        {/* SwiftUI drops an alert attached to an empty view, so it anchors on a zero-size spacer. */}
        <Alert.Trigger>
          <Spacer modifiers={[frame({ width: 0, height: 0 })]} />
        </Alert.Trigger>
        <Alert.Actions>
          <Button
            // oxlint-disable-next-line jsx-a11y/aria-role -- SwiftUI button role, not ARIA.
            role="destructive"
            label={t('revocation.remove', { name })}
            onPress={onConfirm}
          />
          <Button
            // oxlint-disable-next-line jsx-a11y/aria-role -- SwiftUI button role, not ARIA.
            role="cancel"
            label={t('revocation.cancel')}
            onPress={onCancel}
          />
        </Alert.Actions>
        <Alert.Message>
          <SwiftUIText>{t('revocation.confirmPhone', { name })}</SwiftUIText>
        </Alert.Message>
      </Alert>
    </Host>
  );
}

// A native confirmation callback may arrive after its account view closes.
function useConfirmationLifetime() {
  const mounted = useRef(false);
  useLayoutEffect(() => {
    mounted.current = true;
    return () => {
      mounted.current = false;
    };
  }, []);
  return useCallback(() => mounted.current, []);
}

// iPad draws the Mac recipe at 1.15×, iPhone the iOS text styles.
const scale = settingsColumns ? ipadListScale : 1;
const body = settingsColumns ? typography.ipadList.body : textStyles.body;
const note = settingsColumns
  ? { fontSize: 11 * scale, lineHeight: 15 }
  : { ...textStyles.subheadline, lineHeight: 18 };

const styles = StyleSheet.create({
  // The frames' space before the Remove group, beyond the page's own gap.
  gap: { height: settingsColumns ? 7 : 6.2 },
  // iPhone's device card, as its frames draw it.
  card: {
    gap: spacing.l,
    paddingHorizontal: 18,
    paddingVertical: spacing.l,
    borderRadius: radius.settingsDetail,
  },
  symbol: {
    width: settingsColumns ? 48 * scale : 60,
    height: settingsColumns ? 48 * scale : 60,
    alignItems: 'center',
    justifyContent: 'center',
    borderRadius: settingsColumns ? 12 * scale : 15,
    borderCurve: 'continuous',
  },
  notice: {
    flexDirection: 'row',
    gap: settingsColumns ? spacing.s * scale : 10,
    paddingHorizontal: settingsColumns ? spacing.m * scale : spacing.l,
    paddingVertical: settingsColumns ? 12.3 : 13,
  },
  // The symbol's slot, as wide as the frames', so the copy starts where theirs does.
  noticeSymbol: {
    width: settingsColumns ? 18.3 : 22,
    height: settingsColumns ? 18 : 22,
    alignItems: 'center',
    justifyContent: 'center',
  },
  // The neutral symbol's ink sits above its box's centre.
  neutralSymbol: { paddingTop: settingsColumns ? 4 : 7 },
  rowSymbol: {
    width: settingsColumns ? 20 : 24,
    alignItems: 'center',
  },
  // UIKit draws the chevron wider than the frames' glyph box; this slot keeps its centre and the
  // frames' 9pt gap from Current Device.
  chevron: {
    width: settingsColumns ? 10 : 13,
    marginLeft: -3,
    alignItems: 'center',
  },
  noticeText: { ...body, flex: 1 },
  // iPad's starts 2pt below the facts' gap, as its frame draws it.
  proposal: {
    gap: settingsColumns ? 6 * scale : 7,
    marginTop: settingsColumns ? 2 : 0,
  },
  inset: { paddingHorizontal: settingsColumns ? spacing.m * scale : spacing.l },
  title: { ...note, fontWeight: '600' },
  note,
  group: {
    borderRadius: settingsColumns ? radius.card : radius.settingsDetail,
    borderCurve: 'continuous',
  },
  recoveryKey: {
    fontSize: settingsColumns ? 15 * scale : 17,
    lineHeight: settingsColumns ? 23 : 24,
    fontWeight: '500',
    textAlign: 'center',
    paddingHorizontal: settingsColumns ? spacing.m * scale : spacing.l,
    paddingVertical: settingsColumns ? 8 * scale : spacing.m,
  },
  entry: {
    // Without the body's line height, which lowers a field's text.
    fontSize: body.fontSize,
    // The frames' 50pt and 36pt fields; the iPad's keeps the 44pt target with a clear slop.
    minHeight: settingsColumns ? 31 * scale : 50,
    marginTop: settingsColumns ? spacing.m * scale - 6 * scale : 13,
    paddingHorizontal: settingsColumns ? spacing.m * scale : spacing.l,
    borderWidth: settingsColumns ? 1.5 * scale : 1.5,
    borderColor: 'transparent',
  },
  // iPhone's stacked choices, 31pt after the field's note, and iPad's trailing ones.
  actions: { gap: 10, marginTop: 24 },
  inlineActions: {
    flexDirection: 'row',
    alignSelf: 'flex-end',
    gap: spacing.s * scale,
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
        <View style={styles.noticeSymbol}>
          <SFSymbol
            name={
              removed
                ? 'checkmark.circle.fill'
                : 'exclamationmark.triangle.fill'
            }
            size={settingsColumns ? 14 * scale : 18}
            color={removed ? colors.accentInk : colors.statusWarning}
          />
        </View>
        {/* TrustedDeviceNotice announces it, wherever it shows. */}
        <Text
          accessibilityRole="alert"
          style={[styles.noticeText, { color: colors.textPrimary }]}>
          {message}
        </Text>
      </View>
    </SettingsGroup>
  );
}

// iPhone's full-width capsule, as its frame draws a proposal's choices.
function ProposalButton({
  disabled,
  destructive = false,
  label,
  onPress,
}: {
  readonly disabled: boolean;
  readonly destructive?: boolean;
  readonly label: string;
  readonly onPress: () => void;
}) {
  const colors = usePalette();
  return (
    <Host matchContents={{ vertical: true }}>
      <Button
        role={destructive ? 'destructive' : 'default'}
        onPress={onPress}
        modifiers={[buttonStyle('plain'), inactive(disabled)]}>
        <SwiftUIText
          modifiers={[
            font({ textStyle: 'footnote' }),
            foregroundStyle(
              destructive ? colors.statusDestructive : colors.textPrimary,
            ),
            frame({ maxWidth: Infinity, minHeight: 50 }),
            background(colors.fillQuiet, shapes.capsule()),
            contentShape(shapes.capsule()),
          ]}>
          {label}
        </SwiftUIText>
      </Button>
    </Host>
  );
}

// A prepared removal happens only after its replacement Recovery Key is confirmed as saved.
function RevocationProposal({
  busy,
  button,
  failure,
  name,
  recoveryKey,
  store,
}: {
  readonly busy: boolean;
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
  const incomplete = entry.replaceAll('-', '').length < 4;
  const remove = t('revocation.remove', { name });
  const cancel = t('revocation.cancel');
  return (
    <View style={styles.proposal}>
      <Text
        accessibilityRole="header"
        style={[styles.title, styles.inset, { color: colors.textSecondary }]}>
        {t('revocation.proposal', { name })}
      </Text>
      <View style={[styles.group, { backgroundColor: colors.fillQuiet }]}>
        <Text
          selectable
          testID="revocation-recovery-key"
          // VoiceOver reads the key group by group.
          accessibilityLabel={recoveryKey.replaceAll('-', ', ')}
          style={[styles.recoveryKey, { color: colors.textPrimary }]}>
          {recoveryKey}
        </Text>
      </View>
      <Text
        style={[styles.note, styles.inset, { color: colors.textSecondary }]}>
        {t('revocation.prompt', { name })}
      </Text>
      <TextInput
        accessibilityLabel={t('revocation.label')}
        autoCapitalize="characters"
        autoComplete="off"
        autoCorrect={false}
        hitSlop={settingsColumns ? { top: 5, bottom: 5 } : undefined}
        onChangeText={(text) => {
          setEntry(recoveryKeyEntry(text));
        }}
        style={[
          styles.group,
          styles.entry,
          { backgroundColor: colors.fillQuiet, color: colors.textPrimary },
          mismatch && { borderColor: colors.statusDestructive },
        ]}
        value={entry}
      />
      {mismatch ? (
        // TrustedDeviceNotice announces it, wherever it shows.
        <Text
          accessibilityRole="alert"
          style={[
            styles.note,
            styles.inset,
            { color: colors.statusDestructive },
          ]}>
          {t('revocation.mismatch')}
        </Text>
      ) : (
        <Text
          // The field already speaks it.
          accessibilityElementsHidden
          style={[styles.note, styles.inset, { color: colors.textSecondary }]}>
          {t('revocation.label')}
        </Text>
      )}
      {settingsColumns ? (
        <PushButtonRow
          style={styles.inlineActions}
          buttons={cancel + remove}>
          {button(cancel, store.cancelRevocation)}
          {button(remove, () => store.confirmRevocation(entry), {
            tone: 'destructive',
            filled: true,
            disabled: incomplete,
          })}
        </PushButtonRow>
      ) : (
        <View style={styles.actions}>
          <ProposalButton
            destructive
            disabled={busy || incomplete}
            label={remove}
            onPress={() => {
              void store.confirmRevocation(entry);
            }}
          />
          <ProposalButton
            disabled={busy}
            label={cancel}
            onPress={() => {
              void store.cancelRevocation();
            }}
          />
        </View>
      )}
    </View>
  );
}

// Each kind's symbol; a device that has not reported its kind shows a neutral one.
const symbols = {
  iphone: 'iphone',
  ipad: 'ipad',
  mac: 'laptopcomputer',
} as const;
// The card's symbol, at the size that comes closest to its frame's ink; the neutral one is wider.
const cardSymbolSize = ({ kind }: TrustedDevice) =>
  (settingsColumns ? 22 * scale : 27) * (kind === undefined ? 31 / 27 : 1);
const symbolOf = ({ kind }: TrustedDevice) =>
  kind === undefined ? 'laptopcomputer.and.iphone' : symbols[kind];

// The device in hand by its own name for itself.
const thisDevice = ({ kind }: TrustedDevice) =>
  kind === 'ipad' ? 'revocation.thisIpad' : 'revocation.thisIphone';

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
  return (
    <SettingsRow
      title={title}
      value={value}
      accessibilityLabel={`${title}, ${value}`}
    />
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
  const name = current ? t(thisDevice(device)) : kind;
  const unreported =
    device.activeAt === undefined ? t('revocation.notReported') : undefined;
  const signOut =
    device.kind === 'ipad'
      ? t('revocation.signOutIpad')
      : t('revocation.signOutIphone');
  return (
    <>
      <View
        accessible
        accessibilityLabel={
          name === undefined ? device.name : `${device.name}, ${name}`
        }>
        <SettingsCard
          name={device.name}
          detail={name}
          detailStyle={settingsColumns && typography.ipadList.body}
          style={!settingsColumns && styles.card}>
          <View
            style={[
              styles.symbol,
              { backgroundColor: colors.surfaceContent },
              device.kind === undefined && styles.neutralSymbol,
            ]}>
            <SFSymbol
              name={symbolOf(device)}
              size={cardSymbolSize(device)}
              monochrome
              color={colors.accentInk}
            />
          </View>
        </SettingsCard>
      </View>
      <SettingsGroup footer={current ? signOut : unreported}>
        {current ? (
          <Fact
            title={t('revocation.status')}
            value={t('revocation.currentDevice')}
          />
        ) : null}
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

// The removal last tried, which a preparation's failure answers. Account & Devices keeps it, so its
// detail can close and open while it is prepared.
type Removal = Readonly<{ id: string; preparing: boolean }>;

// Removal is confirmed here; the native side then asks for a new sign-in and prepares it.
function RemoveDevice({
  busy,
  device,
  failure,
  onRemoval,
  removal,
  store,
}: {
  readonly busy: boolean;
  readonly device: TrustedDevice;
  readonly failure: RevocationFailure | undefined;
  readonly onRemoval: (removal: Removal) => void;
  readonly removal: Removal | undefined;
  readonly store: Registration;
}) {
  const colors = usePalette();
  const { t } = useLocalization();
  const [confirming, setConfirming] = useState<RegistrationSnapshot>();
  const tried = removal?.id === device.id ? removal : undefined;
  const isCurrent = useConfirmationLifetime();
  // A changed snapshot retires an open confirmation, so an identical later one cannot reopen it.
  if (confirming !== undefined && confirming !== store.getSnapshot().snapshot) {
    setConfirming(undefined);
  }
  const prepare = async () => {
    setConfirming(undefined);
    onRemoval({ id: device.id, preparing: true });
    await store.revokeTrustedDevice(device.id);
    onRemoval({ id: device.id, preparing: false });
  };
  return (
    <>
      <View style={styles.gap} />
      <SettingsGroup>
        <SettingsActionRow
          label={t('revocation.remove', { name: device.name })}
          disabled={busy}
          onPress={() => {
            const state = store.getSnapshot();
            if (!state.busy) {
              setConfirming(state.snapshot);
            }
          }}>
          <SettingsRow
            title={t('settings.remove')}
            titleTone="destructive">
            {tried?.preparing === true ? (
              <ActivityIndicator color={colors.textSecondary} />
            ) : undefined}
          </SettingsRow>
        </SettingsActionRow>
      </SettingsGroup>
      {tried?.preparing === false && failure === 'prepare-failed' ? (
        <RevocationNotice message={t('revocation.prepare-failed')} />
      ) : null}
      {confirming === undefined ||
      store.getSnapshot().snapshot !== confirming ? null : (
        <DeviceConfirmation
          name={device.name}
          onCancel={() => {
            setConfirming(undefined);
          }}
          onConfirm={() => {
            if (isCurrent() && store.getSnapshot().snapshot === confirming) {
              void prepare();
            }
          }}
        />
      )}
    </>
  );
}

// A prepared removal with what last happened to it.
function PreparedRemoval({
  account,
  busy,
  button,
  failure,
  store,
}: {
  readonly account: Account;
  readonly busy: boolean;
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
        busy={busy}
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
  device,
  onRemoval,
  removal,
  ...preparation
}: Parameters<typeof PreparedRemoval>[0] &
  Pick<
    Parameters<typeof RemoveDevice>[0],
    'device' | 'onRemoval' | 'removal'
  >) {
  const { t } = useLocalization();
  const { account, busy, failure, store } = preparation;
  // While a removal waits for confirmation, no other one starts.
  const prepared = revocationProposal(t, account) !== undefined;
  const shown = prepared && account.revocationDevice === device.id;
  return (
    <>
      {/* iPhone gives the prepared removal the whole page, as its frame does. */}
      {shown && !settingsColumns ? null : <DeviceFacts device={device} />}
      {shown ? <PreparedRemoval {...preparation} /> : null}
      {prepared || device.current === true ? null : (
        <RemoveDevice
          busy={busy}
          device={device}
          failure={failure}
          onRemoval={onRemoval}
          removal={removal}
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
  approves,
  button,
  store,
}: {
  // Only a device holding the account keys approves or removes devices.
  readonly approves: boolean;
  readonly button: SettingsButton;
  readonly store: Registration;
}): DeviceDetailState {
  const [opened, setOpened] =
    useState<Readonly<{ id: string; open: boolean }>>();
  const [removal, setRemoval] = useState<Removal>();
  const { snapshot, busy, revocationFailure } = store.getSnapshot();
  const account = snapshot.kind === 'signed-out' ? undefined : snapshot;
  const device =
    opened?.open === true && approves && account?.privateSync === 'ready'
      ? trustedDevicesOf(account).find(({ id }) => id === opened.id)
      : undefined;
  // A device that left the list closes its detail, which does not reopen if it is listed again.
  if (opened?.open === true && device === undefined) {
    setOpened({ ...opened, open: false });
  }
  // A preparation that ends behind another device's detail closes it, since Account & Devices says
  // the outcome.
  const onRemoval = (next: Removal) => {
    setRemoval(next);
    if (!next.preparing) {
      setOpened(
        (last) => last && { ...last, open: last.open && last.id === next.id },
      );
    }
  };
  const close = () => {
    setOpened((last) => last && { ...last, open: false });
  };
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
            id: 'trusted-device',
            title: device.name,
            onBack: close,
            backOnly: true,
            content: (
              <DeviceDetail
                key={device.id}
                account={account}
                busy={busy}
                button={button}
                device={device}
                failure={revocationFailure}
                onRemoval={onRemoval}
                removal={removal}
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
  // Account & Devices stays mounted under a detail, so moving an outcome never announces it again.
  useOutcomeAnnouncement(approves || prepared ? notice : undefined, false);
  useOutcomeAnnouncement(
    failure === 'mismatch' ? t('revocation.mismatch') : undefined,
    false,
  );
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

// The account's Trusted Devices, each opening its detail. A prepared removal the open detail does
// not show, such as one kept over a relaunch, takes the list's place.
export function TrustedDevices({
  account,
  approves,
  busy,
  button,
  detail,
  failure,
  store,
}: {
  readonly account: Account;
  readonly approves: boolean;
  readonly busy: boolean;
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
  // The device in hand says so; another shows when it was last active, with its exact time, or when
  // it was added until it reports.
  const secondLine = (device: TrustedDevice) => {
    if (device.current === true) {
      return t(thisDevice(device));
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
  // A retained proposal stays confirmable after this device loses its encryption key, when it
  // can no longer approve devices but may still need to repeat the exact removal it sent.
  if (
    detail.shown === undefined &&
    revocationProposal(t, account) !== undefined
  ) {
    return (
      <PreparedRemoval
        account={account}
        busy={busy}
        button={button}
        failure={failure}
        store={store}
      />
    );
  }
  const devices =
    approves && account.privateSync === 'ready'
      ? trustedDevicesOf(account)
      : [];
  if (devices.length === 0) {
    return null;
  }
  return (
    <SettingsGroup
      title={t('revocation.title')}
      footer={t('revocation.footer')}>
      {devices.map((device) => {
        const subtitle = secondLine(device);
        const selected = detail.row === device.id;
        const current =
          device.current === true ? t('revocation.currentDevice') : undefined;
        return (
          <SettingsActionRow
            key={device.id}
            // VoiceOver reads the kind, name, Current Device and second line as one element.
            label={[
              device.kind === undefined
                ? undefined
                : t('revocation.kind', { context: device.kind }),
              device.name,
              current,
              subtitle,
            ]
              .filter((part) => part !== undefined)
              .join(', ')}
            hint={t('revocation.showsDetails')}
            selected={selected}
            disabled={false}
            onPress={() => {
              detail.open(device.id);
            }}>
            <View
              style={
                selected && { backgroundColor: colors.accentSelectionSubtle }
              }>
              <SettingsRow
                icon={
                  <View style={styles.rowSymbol}>
                    <SFSymbol
                      name={symbolOf(device)}
                      size={settingsColumns ? 12.5 : 14}
                      monochrome
                      color={colors.accentInk}
                    />
                  </View>
                }
                title={device.name}
                subtitle={subtitle}
                value={current}>
                <View style={styles.chevron}>
                  <SFSymbol
                    name="chevron.right"
                    semibold
                    size={settingsColumns ? 11 * scale : 17}
                    color={
                      settingsColumns
                        ? colors.textSecondary
                        : colors.labelTertiary
                    }
                  />
                </View>
              </SettingsRow>
            </View>
          </SettingsActionRow>
        );
      })}
    </SettingsGroup>
  );
}
