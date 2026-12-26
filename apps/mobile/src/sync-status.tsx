import type { Translate } from '@private-email/localization';
import type { ReactElement, ReactNode } from 'react';

import {
  BottomSheet,
  Button as SwiftUIButton,
  Group,
  Host,
  Popover,
  ProgressView,
  RNHostView,
} from '@expo/ui/swift-ui';
import {
  buttonStyle,
  disabled as inactive,
  presentationDetents,
  presentationDragIndicator,
  accessibilityHint as spokenHint,
  accessibilityLabel as spokenLabel,
  accessibilityValue as spokenValue,
  tint,
} from '@expo/ui/swift-ui/modifiers';
import { spacing, typography } from '@private-email/mail-core/theme';
import { Fragment, use, useEffect, useState } from 'react';
import {
  ActivityIndicator,
  Animated,
  Platform,
  ScrollView,
  StyleSheet,
  Text,
  useWindowDimensions,
  View,
} from 'react-native';

import type { InboxMailbox } from './private-storage.ts';

import {
  Glass,
  SFSymbol,
  useMenuMotion,
  useOutcomeAnnouncement,
} from './design.tsx';
import { WindowBarContext } from './inbox-bar.tsx';
import { useLocalization, useMessageDateFormats } from './localization.ts';
import { updatedOf } from './mailbox-state.ts';
import { usePalette } from './theme.ts';

// The Sync Status Capsule floating above the Inbox bar, from the "Sync Status Capsule" Figma
// component (Progress and Attention), and the details it opens from the "Sheet · Sync Status"
// and "Popover · Sync Status" frames.
const styles = StyleSheet.create({
  capsule: {
    maxWidth: '100%',
    paddingHorizontal: spacing.l,
    paddingTop: 10,
    paddingBottom: 12,
  },
  // Without a progress bar the capsule is one line high.
  line: {
    paddingBottom: 10,
  },
  // Progress owns the capsule's padding so the whole height opens the details.
  progress: {
    paddingTop: 0,
    paddingBottom: 0,
  },
  progressLabel: {
    paddingVertical: 10,
  },
  progressMeasured: {
    paddingBottom: 12,
  },
  // Without a bar, a 44pt target around the one line, without growing the 40pt capsule.
  progressLine: {
    marginVertical: -2,
  },
  // A capsule button's 44pt target.
  label: {
    minHeight: 44,
    justifyContent: 'center',
  },
  status: {
    flexDirection: 'row',
    alignItems: 'center',
    gap: spacing.s,
  },
  message: {
    ...typography.ios.footnote,
    lineHeight: 17,
    flex: 1,
  },
  // A 44pt target around a 17pt label, without growing the capsule.
  action: {
    marginVertical: -14,
  },
  actionLabel: {
    ...typography.ios.footnote,
    lineHeight: 17,
    fontWeight: '600',
  },
  track: {
    marginTop: 7,
  },
  // The paused capsule hugs its clock and two lines, from the "Capsule · Gmail paused" frame.
  paused: {
    width: 'auto',
    minHeight: 48,
    paddingTop: 0,
    paddingBottom: 0,
    paddingLeft: 6,
    paddingRight: spacing.l,
    flexDirection: 'row',
    alignItems: 'center',
    gap: spacing.s,
  },
  pausedIcon: {
    width: 36,
    height: 36,
    alignItems: 'center',
    justifyContent: 'center',
  },
  // Wraps rather than overflowing a narrow list.
  pausedText: {
    flexShrink: 1,
  },
  // Wraps within the capsule.
  pausedStatus: {
    flexShrink: 1,
  },
  // Leaves the message room at the largest text sizes, wrapping instead.
  tryAgain: {
    maxWidth: '50%',
  },
  pausedLabel: {
    ...typography.ios.caption1,
    fontWeight: '600',
  },
  pausedDetail: {
    ...typography.ios.caption1,
  },
  limitActions: {
    flexDirection: 'row',
    alignItems: 'center',
    gap: 10,
    marginTop: spacing.xs,
  },
  // A 44pt target around the 29pt button, without growing the row.
  limitAction: {
    marginVertical: -7.5,
  },
  limitButton: {
    paddingHorizontal: 14,
    paddingVertical: 6,
    borderRadius: 14,
  },
  limitButtonLabel: {
    ...typography.ios.subheadline,
    fontSize: 14,
    lineHeight: 17,
    fontWeight: '600',
  },
  // The width the list leaves the capsule.
  room: {
    alignSelf: 'stretch',
    alignItems: 'center',
  },
  // The header starts below the system grabber.
  sheet: {
    paddingTop: 28,
    paddingHorizontal: spacing.xl,
    paddingBottom: spacing.xxxl,
    gap: 14,
  },
  popover: {
    width: 360,
    paddingHorizontal: spacing.l,
    paddingVertical: 14,
    gap: spacing.m,
  },
  header: {
    flexDirection: 'row',
    alignItems: 'center',
  },
  sheetTitle: {
    ...typography.ios.headline,
  },
  popoverTitle: {
    ...typography.ios.subheadline,
    fontWeight: '600',
  },
  // A 44pt target around Done, without growing the header.
  done: {
    marginVertical: -11,
  },
  // A details button's 44pt target, its label at the trailing edge.
  target: {
    minHeight: 44,
    minWidth: 44,
    alignItems: 'flex-end',
    justifyContent: 'center',
  },
  connection: {
    gap: spacing.xs,
  },
  // A connection's warning sits closer to its title than the capsule's.
  connectionTitle: {
    flexDirection: 'row',
    alignItems: 'center',
    gap: 6,
  },
  title: {
    ...typography.ios.subheadline,
    flex: 1,
  },
  // A 44pt target around the 20pt label, without growing the row.
  rowAction: {
    marginVertical: -12,
  },
  rowActionLabel: {
    ...typography.ios.subheadline,
    fontWeight: '600',
  },
  detail: {
    ...typography.ios.footnote,
    lineHeight: 17,
  },
  separator: {
    height: 1,
  },
});

// A Gmail or IMAP Inbox still checking its server.
export const checking = (state: InboxMailbox['state']) =>
  state.kind === 'loading' ||
  (state.kind === 'ready' &&
    (('sync' in state && state.sync === 'syncing') ||
      ('status' in state && state.status === 'syncing')));

// Gmail's usage limit paused this mailbox's synchronization.
const limitOf = (state: InboxMailbox['state']) =>
  state.kind === 'ready' && 'limit' in state ? state.limit : undefined;

export const limited = (state: InboxMailbox['state']) =>
  limitOf(state) !== undefined;

// Gmail named a time that has not come yet.
const waitsForGmail = (state: InboxMailbox['state'], now: number) => {
  const until = limitOf(state)?.until;
  return until !== undefined && now < Date.parse(until);
};

// A mailbox whose server could not be reached shows the mail saved on this device. One waiting
// out Gmail's usage limit is paused, not offline.
export const offline = (state: InboxMailbox['state']) =>
  state.kind === 'ready' &&
  limitOf(state) === undefined &&
  (('sync' in state && state.sync === 'retry') ||
    ('status' in state && state.status === 'retry'));

// Authorization was refused, so the provider shows no new mail until it is given again.
export const refused = (state: InboxMailbox['state']) =>
  state.kind === 'ready' &&
  (('sync' in state && state.sync === 'authentication') ||
    ('status' in state && state.status === 'authentication'));

// All Mail's Historical Metadata Backfill, while it still has older mail to download.
const backfill = (state: InboxMailbox['state']) =>
  state.kind === 'ready' && 'history' in state && !state.history?.complete
    ? state.history
    : undefined;

// Each capsule's shape over the shared one.
const shapes = {
  attention: styles.line,
  paused: styles.paused,
  progress: styles.progress,
} as const;

// The device the paused footer names.
const device = Platform.OS === 'ios' && Platform.isPad ? 'ipad' : 'iphone';

// A mailbox that needs attention: authorization was refused, its server could not be reached,
// or a failed read paused its backfill until the next synchronization.
const failed = (state: InboxMailbox['state']) =>
  offline(state) ||
  limitOf(state) !== undefined ||
  backfill(state)?.paused === true ||
  refused(state);

type SyncStatus =
  | Readonly<{ kind: 'attention'; count: number }>
  // Every mailbox that needs attention waits out Gmail's usage limit; one names Gmail's time.
  | Readonly<{ kind: 'paused'; count: number; until?: string }>
  | Readonly<{ kind: 'progress'; count: number; percent?: number }>;

// How far some backfills have come together, undefined until one knows its total.
const percentOf = (states: ReadonlyArray<InboxMailbox['state']>) => {
  let downloaded = 0;
  let total = 0;
  for (const state of states) {
    const history = backfill(state);
    if (history?.total !== undefined && history.total > 0) {
      downloaded += Math.min(history.downloaded, history.total);
      total += history.total;
    }
  }
  return total === 0 ? undefined : Math.floor((downloaded / total) * 100);
};

// One status for the shown mailboxes, undefined when idle. A failure replaces progress, and
// progress is measurable while some backfill knows its total.
const syncStatusOf = (
  shown: readonly InboxMailbox[],
): SyncStatus | undefined => {
  const attention = shown.filter(({ state }) => failed(state));
  if (attention.length > 0) {
    const limits = attention.map(({ state }) => limitOf(state));
    const [only] = limits;
    // Locked or failed storage needs attention that Gmail's pause would not say.
    const storage = shown.some(
      ({ state }) => state.kind === 'locked' || state.kind === 'failed',
    );
    if (storage || !limits.every((limit) => limit !== undefined)) {
      return { kind: 'attention', count: attention.length };
    }
    return limits.length === 1 && only?.until !== undefined
      ? { kind: 'paused', count: 1, until: only.until }
      : { kind: 'paused', count: limits.length };
  }
  const updating = shown.filter(
    ({ state }) => checking(state) || backfill(state) !== undefined,
  ).length;
  if (updating === 0) {
    return undefined;
  }
  const percent = percentOf(shown.map(({ state }) => state));
  return percent === undefined
    ? { kind: 'progress', count: updating }
    : { kind: 'progress', count: updating, percent };
};

// The list column of a regular-width window gives the capsule more room.
const useCapsuleWidth = () => (use(WindowBarContext) === undefined ? 300 : 320);

// A regular-width window shows the details in a popover rather than a sheet.
const usePopover = () => use(WindowBarContext) !== undefined;

// Automatic work shows only after a second; work the person started shows at once.
const automaticDelay = 1000;

type Shown = Readonly<{
  kind: SyncStatus['kind'];
  label: string;
  // The paused capsule's second line: Gmail's time.
  detail?: string;
  // What VoiceOver hears when a problem appears.
  spoken?: string;
  percent: number | undefined;
}>;

// What the capsule says about a status, with the combined percentage while progress is measurable.
const describe = (
  t: Translate,
  status: SyncStatus,
  time: (iso: string) => string,
): Shown => {
  if (status.kind === 'paused') {
    const label =
      status.count === 1
        ? t('syncStatus.paused')
        : t('syncStatus.pausedAccounts', { count: status.count });
    if (status.until === undefined) {
      return { kind: 'paused', label, spoken: label, percent: undefined };
    }
    const detail = t('syncStatus.pausedUntil', { time: time(status.until) });
    return {
      kind: 'paused',
      label,
      detail,
      spoken: `${label}, ${detail}`,
      percent: undefined,
    };
  }
  if (status.kind === 'attention') {
    const label = t('syncStatus.attention', { count: status.count });
    return { kind: 'attention', label, spoken: label, percent: undefined };
  }
  const message = t('syncStatus.updating', { count: status.count });
  return {
    kind: 'progress',
    label:
      status.percent === undefined
        ? message
        : t('syncStatus.progress', {
            status: message,
            percent: status.percent,
          }),
    percent: status.percent,
  };
};

// Whether progress has lasted long enough to show automatic work.
const useWaited = (progressing: boolean) => {
  const [waited, setWaited] = useState(false);
  if (!progressing && waited) {
    setWaited(false);
  }
  useEffect(() => {
    if (!progressing) {
      return;
    }
    const timer = setTimeout(() => {
      setWaited(true);
    }, automaticDelay);
    return () => {
      clearTimeout(timer);
    };
  }, [progressing]);
  return waited;
};

// The system toolbar shows the paused capsule, also while it fades out.
const inToolbar = (toolbar: Details | undefined, said: Shown) =>
  toolbar !== undefined && said.kind === 'paused';

// Gmail's time as the list writes times of day.
const useClockTime = () => {
  const { time } = useMessageDateFormats();
  return (iso: string) => time.format(Date.parse(iso));
};

type Details = readonly [shown: boolean, show: (shown: boolean) => void];

// Whether the capsule's details show: the toolbar's with the system toolbar, so they stay open
// as a pause turns into a failure.
const useDetails = (toolbar: Details | undefined) => {
  const [shown, setShown] = useState(false);
  return toolbar ?? ([shown, setShown] as const);
};

// iPhone's system toolbar shows the paused capsule's two lines in Filter's place and opens the
// capsule's details, whose state `details` hands to the capsule.
export const useToolbarPause = (
  shown: readonly InboxMailbox[],
  toolbar: boolean,
) => {
  const { t } = useLocalization();
  const clock = useClockTime();
  const [open, setOpen] = useState(false);
  const status = syncStatusOf(shown);
  if (!toolbar) {
    return { details: undefined, paused: undefined };
  }
  const details = [open, setOpen] as const;
  if (status?.kind !== 'paused') {
    return { details, paused: undefined };
  }
  return {
    details,
    paused: {
      ...describe(t, status, clock),
      onOpen: () => {
        setOpen(true);
      },
    },
  };
};

// Tapping the capsule opens each connection's state, where each connection that needs attention
// is tried again or authorized on its own: a popover on the capsule when the bar spans a
// regular-width window, otherwise a medium-detent sheet.
export function SyncStatusCapsule({
  shown,
  refreshing,
  now,
  onTryAgain,
  onAuthorize,
  toolbar,
}: {
  readonly shown: readonly InboxMailbox[];
  // While a refresh the person started runs.
  readonly refreshing: boolean;
  readonly now: number;
  // Synchronizes these mailboxes again.
  readonly onTryAgain: (loaded: readonly InboxMailbox[]) => Promise<void>;
  // Asks again for the access a mailbox's provider refused, when the Inbox can.
  readonly onAuthorize: ((mailbox: InboxMailbox) => void) | undefined;
  // The toolbar's details, while it shows the paused capsule.
  readonly toolbar?: Details | undefined;
}) {
  const { t } = useLocalization();
  const colors = usePalette();
  const clock = useClockTime();
  const capsuleWidth = useCapsuleWidth();
  // A narrower list, as beside a portrait iPad's sidebar, narrows the capsule: the popover's host
  // takes the capsule's width, so it would otherwise overflow and be clipped by the list (#2484).
  const [room, setRoom] = useState(capsuleWidth);
  const width = Math.min(capsuleWidth, room);
  const { fontScale } = useWindowDimensions();
  const status = syncStatusOf(shown);
  const waited = useWaited(status?.kind === 'progress');
  const [retrying, setRetrying] = useState(false);
  const [details, setDetails] = useDetails(toolbar);
  const tryAgain = async (loaded: readonly InboxMailbox[]) => {
    setRetrying(true);
    await onTryAgain(loaded);
    setRetrying(false);
  };
  const current = status === undefined ? undefined : describe(t, status, clock);
  // Try Again has nothing to do for a mailbox still waiting for Gmail's time.
  const retryable = shown.filter(
    ({ state }) => failed(state) && !waitsForGmail(state, now),
  );
  const open =
    current !== undefined &&
    (current.kind !== 'progress' || refreshing || retrying || waited);
  // The closing capsule keeps what it last said while it fades.
  const [last, setLast] = useState(current);
  if (
    open &&
    (last?.label !== current.label ||
      last.detail !== current.detail ||
      last.percent !== current.percent)
  ) {
    setLast(current);
  }
  // The details close with the capsule, at once, then forget they were open once it has rendered:
  // the toolbar's state belongs to the Inbox.
  useEffect(() => {
    if (!open && details) {
      setDetails(false);
    }
  }, [open, details, setDetails]);
  const [height, setHeight] = useState(0);
  const motion = useMenuMotion(open, 'menu');
  useOutcomeAnnouncement(current?.spoken, true);
  const said = open ? current : last;
  if (!motion.shown || said === undefined) {
    return null;
  }
  const capsule = (
    <Animated.View
      accessibilityElementsHidden={!open}
      pointerEvents={open ? 'auto' : 'none'}
      onLayout={({ nativeEvent }) => {
        setHeight(nativeEvent.layout.height);
      }}
      style={[
        styles.capsule,
        {
          width,
          // The paused capsule hugs its content, still within the list.
          maxWidth: width,
          borderRadius: height / 2,
          boxShadow: colors.smallGlassShadow,
        },
        shapes[said.kind],
        motion.style,
      ]}>
      <Glass cornerRadius={height / 2} />
      {/* A hosted label keeps its old size in another state or at another text size or width, and
          the paused one, which hugs its text, in other text: fresh hosts measure it again. A
          percentage that ticks keeps its button. */}
      <CapsuleStatus
        key={`${fontScale} ${width} ${said.kind === 'paused' ? said.spoken : said.kind} ${said.percent === undefined} ${retryable.length === 0}`}
        said={said}
        onShowDetails={() => {
          setDetails(true);
        }}
        onTryAgain={
          retryable.length === 0
            ? undefined
            : () => {
                void tryAgain(retryable);
              }
        }
      />
    </Animated.View>
  );
  const content = (
    <SyncStatusDetails
      shown={shown}
      now={now}
      onDone={() => {
        setDetails(false);
      }}
      onTryAgain={(mailbox) => {
        void tryAgain([mailbox]);
      }}
      onAuthorize={onAuthorize}
    />
  );
  return (
    <View
      pointerEvents="box-none"
      onLayout={({ nativeEvent }) => {
        setRoom(nativeEvent.layout.width);
      }}
      style={styles.room}>
      <Presenter
        isPresented={open && details}
        onIsPresentedChange={setDetails}
        // The system toolbar shows the paused capsule.
        trigger={inToolbar(toolbar, said) ? <View /> : capsule}>
        {content}
      </Presenter>
    </View>
  );
}

// The details on the capsule: a popover above it, or a medium-detent sheet. Left to choose, the
// system opens the Attention capsule's popover beside it, over the search bar.
function Presenter({
  isPresented,
  onIsPresentedChange,
  trigger,
  children,
}: {
  readonly isPresented: boolean;
  readonly onIsPresentedChange: (presented: boolean) => void;
  readonly trigger: ReactElement;
  readonly children: ReactElement;
}) {
  return usePopover() ? (
    <Host matchContents>
      <Popover
        arrowEdge="bottom"
        isPresented={isPresented}
        onIsPresentedChange={onIsPresentedChange}>
        <Popover.Trigger>
          <RNHostView matchContents>{trigger}</RNHostView>
        </Popover.Trigger>
        <Popover.Content>
          <RNHostView matchContents>{children}</RNHostView>
        </Popover.Content>
      </Popover>
    </Host>
  ) : (
    <>
      {trigger}
      <Host matchContents>
        <BottomSheet
          isPresented={isPresented}
          onIsPresentedChange={onIsPresentedChange}>
          <Group
            modifiers={[
              presentationDetents(['medium']),
              presentationDragIndicator('visible'),
            ]}>
            <RNHostView>{children}</RNHostView>
          </Group>
        </BottomSheet>
      </Host>
    </>
  );
}

// One of the capsule's buttons: the system button, with its content as its label (#3262).
function CapsuleButton({
  modifiers,
  hugs = false,
  onPress,
  style,
  children,
}: {
  readonly modifiers: NonNullable<
    Parameters<typeof SwiftUIButton>[0]['modifiers']
  >;
  // Takes its content's width, within its frame, instead of filling it.
  readonly hugs?: boolean;
  readonly onPress: () => void;
  readonly style: Parameters<typeof Host>[0]['style'];
  readonly children: ReactNode;
}) {
  const matched = hugs ? true : { vertical: true };
  // A label that fills its frame is measured at the frame's width, once known: Try Again takes its
  // share of the row after the message's first measure, and a host never narrows its label.
  const [filled, setFilled] = useState(0);
  return (
    <View
      style={style}
      onLayout={
        hugs
          ? undefined
          : ({ nativeEvent }) => {
              setFilled(Math.round(nativeEvent.layout.width));
            }
      }>
      {/* The capsule already clears the safe area; a second inset would move the label. */}
      <Host
        key={hugs ? undefined : filled}
        ignoreSafeArea="all"
        matchContents={matched}>
        <SwiftUIButton
          onPress={onPress}
          modifiers={[buttonStyle('plain'), ...modifiers]}>
          <RNHostView
            boundedByHost={hugs}
            matchContents={matched}>
            <View
              accessibilityElementsHidden
              style={[
                styles.label,
                !hugs && filled > 0 && { minWidth: filled, maxWidth: filled },
              ]}>
              {children}
            </View>
          </RNHostView>
        </SwiftUIButton>
      </Host>
    </View>
  );
}

// The capsule's one line: a failure with its Try Again, or progress with a bar while measurable.
function CapsuleStatus({
  said,
  onShowDetails,
  onTryAgain,
}: {
  readonly said: Shown;
  readonly onShowDetails: () => void;
  // Undefined while no mailbox needing attention can be tried again yet.
  readonly onTryAgain: (() => void) | undefined;
}) {
  const { t, settings } = useLocalization();
  const colors = usePalette();
  const spoken = [
    spokenLabel(said.spoken ?? said.label),
    spokenHint(t('syncStatus.showDetails')),
  ];
  if (said.kind === 'paused') {
    return (
      <CapsuleButton
        hugs
        modifiers={spoken}
        onPress={onShowDetails}
        style={styles.pausedStatus}>
        <View style={styles.status}>
          <View style={styles.pausedIcon}>
            <SFSymbol
              name="clock"
              color={colors.statusWarning}
              size={20}
            />
          </View>
          <View style={styles.pausedText}>
            <Text style={[styles.pausedLabel, { color: colors.textPrimary }]}>
              {said.label}
            </Text>
            {said.detail === undefined ? null : (
              <Text style={[styles.pausedDetail, { color: colors.accentInk }]}>
                {said.detail}
              </Text>
            )}
          </View>
        </View>
      </CapsuleButton>
    );
  }
  return said.kind === 'attention' ? (
    <View style={styles.status}>
      <CapsuleButton
        modifiers={spoken}
        onPress={onShowDetails}
        style={[styles.action, { flex: 1 }]}>
        <View style={styles.status}>
          <SFSymbol
            name="exclamationmark.triangle.fill"
            color={colors.statusWarning}
          />
          <Text style={[styles.message, { color: colors.textPrimary }]}>
            {said.label}
          </Text>
        </View>
      </CapsuleButton>
      {onTryAgain === undefined ? null : (
        <CapsuleButton
          hugs
          modifiers={[spokenLabel(t('syncStatus.tryAgain'))]}
          onPress={onTryAgain}
          style={[styles.action, styles.tryAgain]}>
          <Text style={[styles.actionLabel, { color: colors.accentInk }]}>
            {t('syncStatus.tryAgain')}
          </Text>
        </CapsuleButton>
      )}
    </View>
  ) : (
    <CapsuleButton
      modifiers={[
        ...spoken,
        ...(said.percent === undefined
          ? []
          : [
              spokenValue(
                new Intl.NumberFormat(settings.locale, {
                  style: 'percent',
                }).format(said.percent / 100),
              ),
            ]),
      ]}
      onPress={onShowDetails}
      style={said.percent === undefined ? styles.progressLine : undefined}>
      <View
        style={[
          styles.progressLabel,
          said.percent !== undefined && styles.progressMeasured,
        ]}>
        <View style={styles.status}>
          <ActivityIndicator
            size="small"
            color={colors.textSecondary}
          />
          <Text style={[styles.message, { color: colors.textPrimary }]}>
            {said.label}
          </Text>
        </View>
        {said.percent === undefined ? null : (
          <ProgressBar
            percent={said.percent}
            style={styles.track}
          />
        )}
      </View>
    </CapsuleButton>
  );
}

export function ProgressBar({
  percent,
  style,
}: {
  readonly percent: number;
  readonly style?: Parameters<typeof Host>[0]['style'];
}) {
  const colors = usePalette();
  return (
    <Host
      matchContents={{ vertical: true }}
      style={style}>
      <ProgressView
        value={percent / 100}
        modifiers={[tint(colors.accentFill)]}
      />
    </Host>
  );
}

// Each shown connection's state, its backfill's progress and, when it needs attention, its own
// Try Again or authorization; below them, when the shown mailboxes were last brought up to date.
function SyncStatusDetails({
  shown,
  now,
  onDone,
  onTryAgain,
  onAuthorize,
}: {
  readonly shown: readonly InboxMailbox[];
  readonly now: number;
  readonly onDone: () => void;
  readonly onTryAgain: (mailbox: InboxMailbox) => void;
  readonly onAuthorize: ((mailbox: InboxMailbox) => void) | undefined;
}) {
  const { t } = useLocalization();
  const colors = usePalette();
  const { time } = useMessageDateFormats();
  const popover = usePopover();
  const synchronizedAt = shown.flatMap(({ state }) =>
    state.kind === 'ready' &&
    'synchronizedAt' in state &&
    state.synchronizedAt !== undefined
      ? [state.synchronizedAt]
      : [],
  );
  const oldest =
    synchronizedAt.length === 0
      ? undefined
      : Math.min(...synchronizedAt.map((at) => Date.parse(at)));
  const pull =
    oldest === undefined
      ? t('syncStatus.pullToRefresh')
      : t('syncStatus.updatedAtPull', { time: time.format(oldest) });
  const rows = (
    <>
      <View style={styles.header}>
        <Text
          accessibilityRole="header"
          style={[
            popover ? styles.popoverTitle : styles.sheetTitle,
            { flex: 1, color: colors.textPrimary },
          ]}>
          {t('syncStatus.title')}
        </Text>
        {popover ? null : (
          <DetailsButton
            label={t('common.done')}
            onPress={onDone}
            style={styles.done}>
            <Text style={[styles.sheetTitle, { color: colors.accentInk }]}>
              {t('common.done')}
            </Text>
          </DetailsButton>
        )}
      </View>
      {shown.map((mailbox, index) => (
        <Fragment key={mailbox.id}>
          {index === 0 ? null : (
            <View
              style={[styles.separator, { backgroundColor: colors.separator }]}
            />
          )}
          <Connection
            mailbox={mailbox}
            now={now}
            popover={popover}
            onTryAgain={() => {
              onTryAgain(mailbox);
            }}
            onAuthorize={
              onAuthorize === undefined
                ? undefined
                : () => {
                    // Authorizing presents its own screen.
                    onDone();
                    onAuthorize(mailbox);
                  }
            }
          />
        </Fragment>
      ))}
      {/* While Gmail limits a mailbox, pulling cannot refresh it; saved mail and sending go on. */}
      <Text style={[styles.detail, { color: colors.textSecondary }]}>
        {shown.some(({ state }) => limitOf(state) !== undefined)
          ? t('syncStatus.pausedFooter', { context: device })
          : pull}
      </Text>
    </>
  );
  // A medium-detent sheet scrolls connections that do not fit.
  return popover ? (
    <View
      testID="sync-status-details"
      style={styles.popover}>
      {rows}
    </View>
  ) : (
    <ScrollView
      testID="sync-status-details"
      contentContainerStyle={styles.sheet}>
      {rows}
    </ScrollView>
  );
}

// A connection paused by Gmail's usage limit, as its row says it. A popover words Gmail's time
// more briefly than the sheet.
const limitStatus = (
  t: Translate,
  { times, until }: NonNullable<ReturnType<typeof limitOf>>,
  {
    time,
    popover,
  }: Readonly<{ time: (iso: string) => string; popover: boolean }>,
) =>
  until === undefined
    ? t('gmailSync.limited', { count: times, ordinal: true })
    : t('gmailSync.limitedUntil', {
        time: time(until),
        ...(popover ? { context: 'popover' } : {}),
      });

// What one connection is doing, as its row in the details says it.
const connectionStatus = (
  t: Translate,
  { provider, state }: InboxMailbox,
  now: number,
) => {
  const name = t(`mailProviders.${provider ?? 'gmail'}`);
  const imap = provider === 'imap';
  if (state.kind === 'locked' || state.kind === 'failed') {
    return t(
      state.kind === 'locked' ? 'storage.locked' : 'storage.failedStatus',
    );
  }
  if (refused(state)) {
    return imap
      ? t('imapSync.authentication')
      : t('gmailSync.authentication', { provider: name });
  }
  if (failed(state)) {
    return imap
      ? t('imapSync.retry')
      : t('gmailSync.retry', { provider: name });
  }
  const history = backfill(state);
  if (history !== undefined) {
    return history.total === undefined
      ? t('syncStatus.historyDownloaded', { downloaded: history.downloaded })
      : t('syncStatus.history', {
          downloaded: history.downloaded,
          total: history.total,
        });
  }
  if (checking(state)) {
    return imap
      ? t('imapSync.syncing')
      : t('gmailSync.syncing', { provider: name });
  }
  const updated = updatedOf(t, state, now);
  return updated === undefined
    ? t('syncStatus.upToDate')
    : t('syncStatus.upToDateUpdated', { updated });
};

const titleOf = (t: Translate, { provider, address, id }: InboxMailbox) =>
  `${t(`mailProviders.${provider ?? 'gmail'}`)} · ${address ?? id}`;

// The label and accessible name of what a connection that needs attention offers, when the Inbox
// can do it.
const actionOf = (
  t: Translate,
  mailbox: InboxMailbox,
  canAuthorize: boolean,
): Readonly<{ label: string; name: string }> | undefined => {
  if (!refused(mailbox.state)) {
    // A paused connection offers Try Again below its status instead.
    return failed(mailbox.state) && limitOf(mailbox.state) === undefined
      ? {
          label: t('syncStatus.tryAgain'),
          name: t('syncStatus.tryAgainFor', { account: titleOf(t, mailbox) }),
        }
      : undefined;
  }
  if (!canAuthorize) {
    return undefined;
  }
  const address = mailbox.address ?? mailbox.id;
  const provider = t(`mailProviders.${mailbox.provider ?? 'gmail'}`);
  return mailbox.provider === 'imap'
    ? {
        label: t('settings.enterPassword'),
        name: t('mailboxes.enterPassword', { address }),
      }
    : {
        label: t('common.allowAccess', { provider }),
        name: t('mailboxes.allow', { address, provider }),
      };
};

// A connection whose provider refused access offers the Inbox's authorization in place of Try
// Again: Gmail asks for access again, and IMAP enters the password in Settings.
function Connection({
  mailbox,
  now,
  popover,
  onTryAgain,
  onAuthorize,
}: {
  readonly mailbox: InboxMailbox;
  readonly now: number;
  readonly popover: boolean;
  readonly onTryAgain: () => void;
  readonly onAuthorize: (() => void) | undefined;
}) {
  const { t } = useLocalization();
  const colors = usePalette();
  const format = useClockTime();
  const attention = failed(mailbox.state);
  const limit = limitOf(mailbox.state);
  const percent = percentOf([mailbox.state]);
  const title = titleOf(t, mailbox);
  const authorize = refused(mailbox.state);
  const action = actionOf(t, mailbox, onAuthorize !== undefined);
  const status =
    limit === undefined
      ? connectionStatus(t, mailbox, now)
      : limitStatus(t, limit, { time: format, popover });
  // The row action wraps within half the row, so the title stays beside it at large text sizes.
  const [row, setRow] = useState<number>();
  // Try Again stays unavailable until the time Gmail named.
  const waiting =
    limit?.until !== undefined && now < Date.parse(limit.until)
      ? limit.until
      : undefined;
  return (
    <View style={styles.connection}>
      <View
        onLayout={({ nativeEvent }) => {
          setRow(nativeEvent.layout.width);
        }}
        style={styles.connectionTitle}>
        {attention ? (
          <SFSymbol
            name={
              limit === undefined ? 'exclamationmark.triangle.fill' : 'clock'
            }
            color={colors.statusWarning}
          />
        ) : null}
        {/* The sheet's titles keep one line; the popover's wrap. */}
        <Text
          numberOfLines={popover ? undefined : 1}
          style={[styles.title, { color: colors.textPrimary }]}>
          {title}
        </Text>
        {action === undefined ? null : (
          <DetailsButton
            label={action.name}
            maxWidth={row === undefined ? undefined : row / 2}
            onPress={() => {
              (authorize ? onAuthorize : onTryAgain)?.();
            }}
            style={styles.rowAction}>
            <Text style={[styles.rowActionLabel, { color: colors.accentInk }]}>
              {action.label}
            </Text>
          </DetailsButton>
        )}
      </View>
      {/* One element: the status says the counts, and a 3pt bar alone is too small a target. */}
      <View
        accessible
        accessibilityLabel={status}>
        <Text style={[styles.detail, { color: colors.textSecondary }]}>
          {status}
        </Text>
        {percent === undefined ? null : <ProgressBar percent={percent} />}
      </View>
      {limit === undefined ? null : (
        <View style={styles.limitActions}>
          <DetailsButton
            label={t('syncStatus.tryAgainFor', { account: title })}
            disabled={waiting !== undefined}
            onPress={onTryAgain}
            style={styles.limitAction}>
            <View
              style={[
                styles.limitButton,
                {
                  backgroundColor:
                    waiting === undefined
                      ? colors.accentFill
                      : colors.fillQuiet,
                },
              ]}>
              {/* The system dims the label while disabled; a second layer keeps the fill's strength. */}
              {waiting === undefined ? null : (
                <View
                  style={[
                    StyleSheet.absoluteFill,
                    styles.limitButton,
                    { backgroundColor: colors.fillQuiet },
                  ]}
                />
              )}
              <Text
                style={[
                  styles.limitButtonLabel,
                  {
                    color:
                      waiting === undefined
                        ? colors.accentOnFill
                        : colors.textSecondary,
                  },
                ]}>
                {t('syncStatus.tryAgain')}
              </Text>
            </View>
          </DetailsButton>
          {waiting === undefined ? null : (
            <Text style={[styles.detail, { color: colors.textSecondary }]}>
              {t('syncStatus.availableAt', { time: format(waiting) })}
            </Text>
          )}
        </View>
      )}
    </View>
  );
}

// A button in the details: the system button, with its text or fill as its label. While disabled,
// the system dims the whole label to half strength.
function DetailsButton({
  label,
  disabled = false,
  onPress,
  maxWidth,
  style,
  children,
}: {
  readonly label: string;
  readonly disabled?: boolean;
  readonly onPress: () => void;
  // The label's widest, when the row bounds it.
  readonly maxWidth?: number | undefined;
  readonly style: Parameters<typeof Host>[0]['style'];
  readonly children: ReactNode;
}) {
  const { fontScale } = useWindowDimensions();
  // A text size changed while the details show keeps the hosted label's old size; a fresh host
  // measures it again.
  return (
    <Host
      key={fontScale}
      matchContents
      style={style}>
      <SwiftUIButton
        onPress={onPress}
        modifiers={[
          buttonStyle('plain'),
          inactive(disabled),
          spokenLabel(label),
        ]}>
        <RNHostView matchContents>
          <View
            accessibilityElementsHidden
            style={[styles.target, { maxWidth }]}>
            {children}
          </View>
        </RNHostView>
      </SwiftUIButton>
    </Host>
  );
}
