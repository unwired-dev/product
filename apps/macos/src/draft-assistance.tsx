import type {
  CapturedDraftText,
  DetailChange,
  DetailCheck,
  DraftAssistance as DraftAssistanceStore,
  DraftAssistanceInput,
  DraftAssistanceState,
  NativeAssistance,
  TextTool,
} from '@private-email/mail-core/assistance';

import {
  canRetryAssistance,
  checkDetails,
  createDraftAssistance,
  isTextTool,
} from '@private-email/mail-core/assistance';
import { radius, spacing } from '@private-email/mail-core/theme';
import { useLayoutEffect, useRef, useState, useSyncExternalStore } from 'react';
import { ActivityIndicator, StyleSheet, Text, View } from 'react-native';

import { Action } from './action.tsx';
import {
  Button,
  OnDeviceMarker,
  SFSymbol,
  useOutcomeAnnouncement,
} from './design.tsx';
import { useLocalization } from './localization.ts';
import { useMailAssistanceLifetime } from './mail-assistance-lifetime.ts';
import { textStyles, usePalette } from './theme.ts';

const styles = StyleSheet.create({
  // The Rewrite Review card of the #806 frames: a fill without a rim.
  panel: {
    gap: 10,
    paddingHorizontal: 14,
    paddingVertical: spacing.m,
    borderRadius: radius.cardMac,
    borderCurve: 'continuous',
  },
  // A refusal or a failure keeps its quiet fill's rim.
  quietPanel: { borderWidth: StyleSheet.hairlineWidth },
  checks: { gap: spacing.s },
  progress: { flexDirection: 'row', alignItems: 'center', gap: spacing.s },
  row: {
    flexDirection: 'row',
    flexWrap: 'wrap',
    alignItems: 'center',
    gap: spacing.xl,
  },
  // A checked result's push buttons sit 8pt apart, as in its frames.
  buttons: { flexDirection: 'row', flexWrap: 'wrap', gap: spacing.s },
  text: { ...textStyles.reading.body },
  secondary: { ...textStyles.body },
  note: { flexDirection: 'row', alignItems: 'center', gap: spacing.xs },
  count: { ...textStyles.bodyEmphasized, flex: 1 },
  noteText: { ...textStyles.subheadline, flex: 1 },
  table: {
    paddingHorizontal: spacing.m,
    paddingVertical: spacing.xs,
    borderRadius: radius.row,
  },
  tableRow: {
    flexDirection: 'row',
    alignItems: 'flex-start',
    gap: spacing.s,
    paddingVertical: spacing.s,
  },
  heading: { ...textStyles.subheadline, fontWeight: '600' },
  name: { ...textStyles.subheadline, fontWeight: '600', flex: 2 },
  value: { ...textStyles.body, flex: 3 },
  status: { ...textStyles.subheadline, fontWeight: '600', flex: 2 },
});

type Purpose = DraftAssistanceInput['purpose'];

const idle: DraftAssistanceState = { kind: 'idle' };

// The tools whose marker reads Rewrite, and whose progress says Rewriting.
const rewrites = new Set<Purpose>([
  'rewrite',
  'expand',
  'shorten',
  'friendly',
  'neutral',
]);

const finished = (state: DraftAssistanceState) =>
  state.kind !== 'idle' && state.kind !== 'generating';

// A captured request whose result has not arrived; without input the panel shows a refusal.
const runs = (
  input: DraftAssistanceInput | undefined,
  state: DraftAssistanceState,
) => input !== undefined && !finished(state);

// The close button's title for each verb; Cancel is the app's own.
const closeTitles = {
  cancel: 'common.cancel',
  discard: 'assistance.discard',
  close: 'assistance.close',
  keepOriginal: 'assistance.keepOriginal',
} as const;

const pushedVerbs = new Set<string>(['close', 'cancel']);

// A running request is cancelled; a clarification shows no result to keep; a prompted draft has no
// original text to keep.
const closeVerb = (
  purpose: Purpose,
  state: DraftAssistanceState,
  running: boolean,
) => {
  if (running) {
    return 'cancel';
  }
  if (purpose === 'generate') {
    return 'discard';
  }
  return state.kind === 'clarification' ? 'close' : 'keepOriginal';
};

// The panel's own request for its captured input. It starts once committed; unmounting, or a
// replaced store, cancels the request and forgets its preview before passive effects. `act` runs
// only for the state it was rendered with, so queued input cannot affect a replaced request.
function useDraftAssistance(
  native: NativeAssistance,
  input: DraftAssistanceInput | undefined,
) {
  const [owner, setOwner] = useState(() => ({
    native,
    store: createDraftAssistance(native),
  }));
  let { store } = owner;
  if (owner.native !== native) {
    store = createDraftAssistance(native);
    setOwner({ native, store });
  }
  const enabled = useMailAssistanceLifetime(() => {
    store.discard();
  });
  const committed = useRef<DraftAssistanceStore>(undefined);
  useLayoutEffect(() => {
    committed.current = store;
    if (input !== undefined && enabled()) {
      void store.start(input);
    }
    return () => {
      committed.current = undefined;
      store.discard();
    };
  }, [store, input, enabled]);
  const state = useSyncExternalStore(store.subscribe, () =>
    input === undefined ? idle : store.getSnapshot(input),
  );
  const act = (
    action: (store: DraftAssistanceStore, input: DraftAssistanceInput) => void,
  ) => {
    if (
      committed.current === store &&
      enabled() &&
      input !== undefined &&
      store.getSnapshot(input) === state
    ) {
      action(store, input);
    }
  };
  return { store, state, act };
}

// Why captured text cannot be sent to the model.
function Refusal({
  purpose,
  issue,
}: {
  readonly purpose: Purpose;
  readonly issue: CapturedDraftText['issue'];
}) {
  const colors = usePalette();
  const { t } = useLocalization();
  // Suggest Reply is refused without an issue when none of the quoted message fits beside the
  // reply; a refusal offers no Try Again.
  let refusal = t(
    purpose === 'reply' ? 'assistance.replyNoContext' : 'assistance.failed',
  );
  if (purpose === 'generate') {
    // A prompt has no images, so it is refused only for its length.
    if (issue !== undefined) {
      refusal = t('assistance.generateTooLong');
    }
  } else if (issue !== undefined) {
    refusal = t(
      `assistance.${purpose}${issue === 'inline-image' ? 'HasImage' : 'TooLong'}`,
    );
  }
  useOutcomeAnnouncement(refusal, false);
  return (
    <Text
      selectable
      accessibilityRole="alert"
      style={[styles.secondary, { color: colors.textSecondary }]}>
      {refusal}
    </Text>
  );
}

// An icon and a line of small secondary text below a Writing tools result.
function Note({
  icon,
  children,
}: {
  readonly icon: string;
  readonly children: string;
}) {
  const colors = usePalette();
  return (
    <View style={styles.note}>
      <SFSymbol
        name={icon}
        size={12}
        color={colors.textSecondary}
      />
      <Text
        selectable
        style={[styles.noteText, { color: colors.textSecondary }]}>
        {children}
      </Text>
    </View>
  );
}

const statusOf = ({ kind, status }: DetailChange) => {
  if (status === 'changed' && kind === 'link') {
    return 'linkChanged';
  }
  return status === 'uncertain' ? (`uncertain.${kind}` as const) : status;
};

// The details a Writing tools result changed, removed or added, side by side with the original,
// and those it kept. The check compares details only, which the closing note says every time.
function Checks({ check }: { readonly check: DetailCheck }) {
  const colors = usePalette();
  const { t } = useLocalization();
  const none = t('assistance.noDetail');
  const name = ({ kind, label }: DetailChange) =>
    label === undefined
      ? t(`assistance.detail.${kind}`)
      : t('assistance.detailNamed', {
          detail: t(`assistance.detail.${kind}`),
          text: label,
        });
  return (
    <View style={styles.checks}>
      {check.changes.length > 0 ? (
        <>
          <View style={styles.note}>
            <SFSymbol
              name="exclamationmark.triangle.fill"
              size={12}
              color={colors.statusWarning}
            />
            <Text
              selectable
              style={[styles.count, { color: colors.textPrimary }]}>
              {t('assistance.detailsDiffer', { count: check.changes.length })}
            </Text>
          </View>
          <View
            style={[styles.table, { backgroundColor: colors.surfaceContent }]}>
            <View
              accessibilityElementsHidden
              importantForAccessibility="no-hide-descendants"
              style={styles.tableRow}>
              <Text style={[styles.name, { color: colors.textSecondary }]}>
                {t('assistance.detailColumn')}
              </Text>
              <Text
                style={[
                  styles.value,
                  styles.heading,
                  { color: colors.textSecondary },
                ]}>
                {t('assistance.originalColumn')}
              </Text>
              <Text
                style={[
                  styles.value,
                  styles.heading,
                  { color: colors.textSecondary },
                ]}>
                {t('assistance.resultColumn')}
              </Text>
              <View style={styles.status} />
            </View>
            {check.changes.map((change, index) => (
              <View
                // Changes have no identity of their own; the list is rebuilt with each result.
                // eslint-disable-next-line react/no-array-index-key
                key={index}
                accessible
                accessibilityRole="text"
                accessibilityLabel={t('assistance.detailRow', {
                  detail: name(change),
                  original: change.original ?? none,
                  result: change.result ?? none,
                  status: t(`assistance.detailStatus.${statusOf(change)}`),
                })}
                style={[
                  styles.tableRow,
                  {
                    borderTopWidth: StyleSheet.hairlineWidth,
                    borderTopColor: colors.separator,
                  },
                ]}>
                <Text style={[styles.name, { color: colors.textSecondary }]}>
                  {name(change)}
                </Text>
                <Text style={[styles.value, { color: colors.textPrimary }]}>
                  {change.original ?? none}
                </Text>
                <Text style={[styles.value, { color: colors.textPrimary }]}>
                  {change.result ?? none}
                </Text>
                <Text style={[styles.status, { color: colors.statusWarning }]}>
                  {t(`assistance.detailStatus.${statusOf(change)}`)}
                </Text>
              </View>
            ))}
          </View>
        </>
      ) : null}
      {check.kept.length > 0 || check.changes.length === 0 ? (
        <Note icon="text.badge.checkmark">
          {check.kept.length > 0
            ? t('assistance.detailsKept', { details: check.kept.join(' · ') })
            : t('assistance.noDetails')}
        </Note>
      ) : null}
      <Note icon="info.circle">{t('assistance.detailsOnly')}</Note>
    </View>
  );
}

// The running card's progress row in the W4a frames: a 16pt indicator and what the tool is doing.
function Progress({ purpose }: { readonly purpose: Purpose }) {
  const colors = usePalette();
  const { t } = useLocalization();
  return (
    <View style={styles.progress}>
      <ActivityIndicator
        size={16}
        accessibilityLabel={t('assistance.progress')}
      />
      <Text
        selectable
        style={[styles.secondary, { color: colors.textSecondary }]}>
        {rewrites.has(purpose)
          ? t('assistance.rewriting', { context: 'mac' })
          : t('assistance.generating')}
      </Text>
    </View>
  );
}

// Progress, the finished result, or why there is none.
function Status({
  purpose,
  state,
  check,
}: {
  readonly purpose: Purpose;
  readonly state: DraftAssistanceState;
  readonly check: DetailCheck | undefined;
}) {
  const colors = usePalette();
  const { t } = useLocalization();
  const failure =
    !finished(state) || state.kind === 'ready'
      ? undefined
      : t(
          `assistance.${state.kind === 'unavailable' ? state.reason : state.kind}`,
        );
  const differ =
    check === undefined || check.changes.length === 0
      ? ''
      : `\n${t('assistance.detailsDiffer', { count: check.changes.length })}`;
  useOutcomeAnnouncement(
    state.kind === 'ready'
      ? `${t(`assistance.${purpose}Title`)}\n${state.text}${differ}`
      : failure,
    state.kind === 'ready',
  );
  const marker = (
    <OnDeviceMarker
      compact
      header
      caption
      label={t('common.onDeviceMarker', {
        kind: t(`assistance.${purpose}Marker`),
      })}
    />
  );
  if (!finished(state)) {
    return (
      <>
        {marker}
        <Progress purpose={purpose} />
      </>
    );
  }
  // The model asked for clarification: the card says so on the result's surface, without text.
  if (state.kind === 'clarification') {
    return (
      <>
        {marker}
        <Text
          selectable
          accessibilityRole="alert"
          style={[styles.text, { color: colors.textPrimary }]}>
          {failure}
        </Text>
      </>
    );
  }
  if (state.kind !== 'ready') {
    return (
      <Text
        selectable
        accessibilityRole="alert"
        style={[styles.secondary, { color: colors.textSecondary }]}>
        {failure}
      </Text>
    );
  }
  return (
    <>
      {marker}
      <Text
        selectable
        style={[styles.text, { color: colors.textPrimary }]}>
        {state.text}
      </Text>
      {state.omitted ? (
        <Text
          selectable
          style={[styles.secondary, { color: colors.textSecondary }]}>
          {t('assistance.omitted')}
        </Text>
      ) : null}
      {check === undefined ? null : <Checks check={check} />}
      <Text
        selectable
        style={[styles.secondary, { color: colors.textSecondary }]}>
        {t('assistance.disclaimer')}
      </Text>
    </>
  );
}

// Review of an explicitly requested rewrite, reply suggestion or prompted draft for captured Draft
// text. Opening it is the request. The Draft changes only when the person applies the result; the
// owner then replaces exactly the captured text, or inserts a prompted draft at the caret, as one
// undoable edit. A Writing tools result shows which details of the original it changed. Nothing is
// saved or sent.
export function DraftAssistance({
  native,
  original,
  purpose,
  issue,
  input,
  onApply,
  onClose,
  onState,
}: {
  readonly native: NativeAssistance;
  readonly original: CapturedDraftText;
  readonly purpose: Purpose;
  // Why the captured text was refused, when the person can act on it.
  readonly issue: CapturedDraftText['issue'];
  readonly input: DraftAssistanceInput | undefined;
  readonly onApply: (replacement: string) => void;
  readonly onClose: () => void;
  // Its request's state: running, a result waiting to be used, or why there is none.
  readonly onState?: ((kind: DraftAssistanceState['kind']) => void) | undefined;
}) {
  const colors = usePalette();
  const { t } = useLocalization();
  const { store, state, act } = useDraftAssistance(native, input);
  useLayoutEffect(() => {
    // Native Cancel, Retry and body edits can arrive before React commits another state.
    const report = () => {
      // Discarding publishes idle.
      onState?.(input === undefined ? 'idle' : store.getSnapshot(input).kind);
    };
    const unsubscribe = store.subscribe(report);
    report();
    return () => {
      unsubscribe();
      onState?.('idle');
    };
  }, [input, onState, store]);
  const check =
    state.kind === 'ready' && isTextTool(purpose)
      ? checkDetails(original, state.text)
      : undefined;
  const apply = { reply: 'useReply', generate: 'insert' } as const;
  let action: 'useReply' | 'insert' | 'replace' | 'replaceWithChanges' =
    'replace';
  if (purpose === 'reply' || purpose === 'generate') {
    action = apply[purpose];
  } else if (check !== undefined && check.changes.length > 0) {
    action = 'replaceWithChanges';
  }
  const running = runs(input, state);
  const close = closeVerb(purpose, state, running);
  // A checked result, a clarification's Close and a running request's Cancel are push buttons, as
  // their frames draw them: the accent tint marks Keep Original when details differ and the rewrite
  // when none do. Neither answers Return or Escape, which stay with the Draft body (#1900): its
  // Escape closes an open menu first, then cancels the request.
  const push = check !== undefined || pushedVerbs.has(close);
  const control = ({
    main = false,
    ...props
  }: Readonly<{
    label: string;
    accessibilityLabel: string;
    onPress: () => void;
    main?: boolean;
  }>) =>
    push ? (
      <Button
        fill={main ? 'accent' : 'quiet'}
        {...props}
      />
    ) : (
      <Action {...props} />
    );
  const differs = check !== undefined && check.changes.length > 0;
  const applyAction =
    state.kind === 'ready'
      ? control({
          label: t(`assistance.${action}`),
          accessibilityLabel: t(`assistance.${action}Label`),
          onPress: () => {
            act(() => {
              onApply(state.text);
            });
          },
          main: !differs,
        })
      : null;
  const retryAction =
    finished(state) && canRetryAssistance(state)
      ? control({
          label: t('common.retry'),
          accessibilityLabel: t('assistance.retryLabel'),
          onPress: () => {
            act((request, captured) => {
              void request.start(captured);
            });
          },
        })
      : null;
  const closeAction = control({
    label: t(closeTitles[close]),
    accessibilityLabel: t(`assistance.${close}Label`),
    onPress: () => {
      store.discard();
      onClose();
    },
    main: differs,
  });
  return (
    <View
      accessibilityLabel={t(`assistance.${purpose}Region`)}
      style={[
        styles.panel,
        state.kind === 'ready' || push
          ? { backgroundColor: colors.onDeviceSurface }
          : [
              styles.quietPanel,
              {
                borderColor: colors.separator,
                backgroundColor: colors.fillQuiet,
              },
            ],
      ]}>
      {input === undefined ? (
        <Refusal
          purpose={purpose}
          issue={issue}
        />
      ) : (
        <Status
          purpose={purpose}
          state={state}
          check={check}
        />
      )}
      <View style={push ? styles.buttons : styles.row}>
        {check === undefined ? (
          <>
            {applyAction}
            {retryAction}
            {closeAction}
          </>
        ) : (
          <>
            {applyAction}
            {closeAction}
            {retryAction}
          </>
        )}
      </View>
    </View>
  );
}

// Says that a Writing tools result was dropped because the Draft changed while it was made or
// shown. Rewrite Again starts the tool over from the current text.
export function DroppedAssistance({
  purpose,
  rewritable,
  onRewrite,
  onClose,
}: {
  readonly purpose: TextTool;
  readonly rewritable: boolean;
  readonly onRewrite: () => void;
  readonly onClose: () => void;
}) {
  const colors = usePalette();
  const { t } = useLocalization();
  const active = useRef(true);
  useLayoutEffect(() => {
    active.current = true;
    return () => {
      active.current = false;
    };
  }, []);
  const message = t('assistance.dropped');
  useOutcomeAnnouncement(message, false);
  return (
    <View
      accessibilityLabel={t(`assistance.${purpose}Title`)}
      style={[styles.panel, { backgroundColor: colors.onDeviceSurface }]}>
      <OnDeviceMarker
        compact
        caption
        label={t('common.onDeviceMarker', {
          kind: t(`assistance.${purpose}Marker`),
        })}
      />
      <Text
        selectable
        accessibilityRole="alert"
        style={[styles.text, { color: colors.textPrimary }]}>
        {message}
      </Text>
      <View style={styles.buttons}>
        <Button
          label={t('assistance.rewriteAgain')}
          accessibilityLabel={t('assistance.rewriteAgainLabel')}
          disabled={!rewritable}
          onPress={() => {
            if (active.current) {
              onRewrite();
            }
          }}
        />
        <Button
          label={t('assistance.close')}
          accessibilityLabel={t('assistance.closeLabel')}
          onPress={() => {
            if (active.current) {
              active.current = false;
              onClose();
            }
          }}
        />
      </View>
    </View>
  );
}
