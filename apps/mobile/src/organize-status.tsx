import type {
  SelectionChange,
  SelectionMade,
} from '@private-email/mail-core/bulk-selection';
import type { ImapInbox } from '@private-email/mail-core/imap-inbox';

import { selectionOutcome } from '@private-email/mail-core/bulk-selection';
import {
  gmailActionCopy,
  restoreAfter,
} from '@private-email/mail-core/gmail-actions';
import { imapActionCopy } from '@private-email/mail-core/imap-actions';
import { spacing } from '@private-email/mail-core/theme';
import { createContext, use, useEffect, useState } from 'react';
import { AccessibilityInfo, StyleSheet, Text, View } from 'react-native';

import { Toast } from './design.tsx';
import { useLocalization } from './localization.ts';
import {
  useInbox,
  useInboxActions,
  useMailbox,
  useProviderName,
} from './mailbox.tsx';
import { ActionButton } from './organize-action-button.tsx';
import { textStyles, usePalette } from './theme.ts';

const styles = StyleSheet.create({
  bar: {
    flexDirection: 'row',
    flexWrap: 'wrap',
    gap: spacing.s,
    marginBottom: spacing.xl,
  },
  secondary: { ...textStyles.subheadline },
  status: { paddingHorizontal: spacing.xl, paddingBottom: spacing.s },
});

// Each notice object is announced once, whichever provider's store made it.
const announced = new WeakSet();
// Outcomes whose Undo was pressed before it could run; they outlast a toast that remounts, as it
// does when iPad moves its bar between the list and the window.
const pressed = new WeakSet<object>();

// The Undos the open toasts offer, by outcome, and the order each outcome first appeared in: a
// hardware keyboard's Command-Z runs the newest (#3852). An outcome keeps its order when its toast
// remounts, or shows once a selection's toast no longer reports it, so neither makes it the newest.
const offeredUndos = new Map<object, () => void>();
const offerOrder = new WeakMap<object, number>();
let offers = 0;

function noticed(outcome: object) {
  if (!offerOrder.has(outcome)) {
    offerOrder.set(outcome, (offers += 1));
  }
}

function useOfferedUndo(
  outcome: object | undefined,
  undo: () => void,
  offered = true,
) {
  useEffect(() => {
    if (outcome === undefined || !offered) {
      return undefined;
    }
    noticed(outcome);
    offeredUndos.set(outcome, undo);
    return () => {
      offeredUndos.delete(outcome);
    };
  }, [outcome, undo, offered]);
}

const offeredAt = (outcome: object) => offerOrder.get(outcome) ?? 0;

// Presses the Undo of the newest toast that offers one; without one, does nothing.
export function undoNewest() {
  const newest = [...offeredUndos.keys()].reduce<object | undefined>(
    (found, outcome) =>
      found === undefined || offeredAt(outcome) > offeredAt(found)
        ? outcome
        : found,
    undefined,
  );
  if (newest !== undefined) {
    offeredUndos.get(newest)?.();
  }
}

// The symbols the organizing actions show; any other move shows a folder.
const symbols: Readonly<Record<string, string>> = {
  archive: 'archivebox',
  trash: 'trash',
  spam: 'xmark.bin',
};

// The connections whose latest outcome is their part of a change to a selection (#3528): its one
// toast reports them, not each connection's own toast and status. `announced` once that toast has
// its one outcome, which it speaks for them.
export const SelectionReportsContext = createContext<
  Readonly<{ connections: ReadonlySet<string>; announced: boolean }>
>({ connections: new Set(), announced: false });

function useReportedBySelection() {
  const id = useMailbox()?.id;
  return id !== undefined && use(SelectionReportsContext).connections.has(id);
}

// VoiceOver announces the outcome once, however many windows show it; the action that caused it
// may have closed the reader. A selection's toast speaks for its parts; while it settles, a part's
// outcome waits, and is spoken if the connections report their own after all.
function useAnnounced(notice: object | undefined, words: string | undefined) {
  const reported = useReportedBySelection();
  const covered = use(SelectionReportsContext).announced;
  useEffect(() => {
    if (
      notice === undefined ||
      announced.has(notice) ||
      (reported && !covered)
    ) {
      return;
    }
    announced.add(notice);
    if (!reported && words !== undefined) {
      AccessibilityInfo.announceForAccessibility(words);
    }
  }, [notice, words, reported, covered]);
  return reported;
}

// The latest change that took a message out of the Inbox while Undo can reverse it, which the
// toast shows instead of the notice (#3141). An IMAP move is still shown while it is being sent,
// when its Undo waits (`ready`) for the server to say where the message went.
function useUndoable() {
  const state = useInbox();
  const store = useInboxActions();
  const { t } = useLocalization();
  const provider = useProviderName();
  // A selection's toast reports its part instead.
  const reported = useReportedBySelection();
  if (state.kind !== 'ready' || reported) {
    return undefined;
  }
  const shown = (notice: Parameters<typeof gmailActionCopy>[1]) => ({
    notice,
    message: gmailActionCopy(t, notice, provider),
    symbol: symbols[notice.action.kind] ?? 'folder',
  });
  if ('imap' in state && 'openFolder' in store) {
    const { notice } = state;
    return notice?.kind === 'done' &&
      notice.action.kind !== 'restore' &&
      'destination' in notice.action &&
      (state.undo || state.organizing?.includes(notice.message.id) === true)
      ? {
          ...shown(notice),
          ready: state.undo,
          undo: () => {
            void store.undo();
          },
        }
      : undefined;
  }
  if (!('sync' in state) || !('resolvePending' in store)) {
    return undefined;
  }
  const { notice } = state;
  const undo =
    notice?.kind === 'done'
      ? restoreAfter(notice.action, notice.message.labels)
      : undefined;
  return notice === undefined || undo === undefined
    ? undefined
    : {
        ...shown(notice),
        ready: true,
        // Several messages changed at once come back together, while theirs is still the latest
        // change.
        undo: () => {
          if (notice.batch === undefined) {
            void store.organize(notice.message, undo);
            return;
          }
          const latest = store.getSnapshot();
          if (
            latest.kind === 'ready' &&
            'sync' in latest &&
            latest.notice === notice
          ) {
            void store.undo();
          }
        },
      };
}

// The mailbox's latest change that left the Inbox, with Undo, as the glass toast above the search
// bar. It stays until the next outcome replaces it, as the notice did; a press while an IMAP move
// is still being sent waits for its Undo.
export function OrganizeToast() {
  const { t } = useLocalization();
  const undoable = useUndoable();
  const state = useInbox();
  const notice =
    state.kind === 'ready' && 'notice' in state ? state.notice : undefined;
  useEffect(() => {
    if (notice !== undefined) {
      noticed(notice);
    }
  }, [notice]);
  // The words outlast the toast so it can fade out.
  const [said, setSaid] = useState(undoable);
  if (
    undoable !== undefined &&
    (undoable.notice !== said?.notice || undoable.message !== said.message)
  ) {
    setSaid(undoable);
  }
  useEffect(() => {
    if (undoable?.ready === true && pressed.delete(undoable.notice)) {
      undoable.undo();
    }
  }, [undoable]);
  const press = () => {
    if (undoable?.ready === true) {
      undoable.undo();
    } else if (undoable !== undefined) {
      pressed.add(undoable.notice);
    }
  };
  useOfferedUndo(undoable?.notice, press);
  const shown = undoable ?? said;
  if (shown === undefined) {
    return null;
  }
  return (
    <Toast
      open={undoable !== undefined}
      symbol={shown.symbol}
      message={shown.message}
      action={t('gmailActions.undo')}
      onAction={press}
    />
  );
}

const changeSymbols: Readonly<Record<SelectionChange, string>> = {
  read: 'envelope.open',
  unread: 'envelope.badge',
  archive: 'archivebox',
  trash: 'trash',
};

// A change to a selection's one outcome while every part of it stands, as the Bulk Undo frames
// draw it: how many messages it changed, with one Undo when every connection offers one. A press
// while an IMAP move is still being sent waits for its Undo.
export function SelectionToast({
  made,
}: {
  readonly made: SelectionMade | undefined;
}) {
  const { t } = useLocalization();
  const outcome = made === undefined ? undefined : selectionOutcome(made);
  const shown =
    made === undefined || outcome === undefined
      ? undefined
      : {
          made,
          message: t('selection.changed', {
            context: outcome.change,
            count: outcome.count,
          }),
          symbol: changeSymbols[outcome.change],
          undo: outcome.undo !== undefined,
        };
  // The words outlast the toast so it can fade out.
  const [said, setSaid] = useState(shown);
  if (
    shown !== undefined &&
    (shown.made !== said?.made ||
      shown.message !== said.message ||
      shown.undo !== said.undo)
  ) {
    setSaid(shown);
  }
  const ready = outcome?.undo?.ready === true;
  const run = outcome?.undo?.run;
  useEffect(() => {
    if (
      made !== undefined &&
      ready &&
      run !== undefined &&
      pressed.delete(made)
    ) {
      void run();
    }
  }, [made, ready, run]);
  const message = shown?.message;
  useEffect(() => {
    if (made !== undefined && message !== undefined && !announced.has(made)) {
      announced.add(made);
      AccessibilityInfo.announceForAccessibility(message);
    }
  }, [made, message]);
  const press = () => {
    if (ready) {
      void run?.();
    } else if (made !== undefined && run !== undefined) {
      pressed.add(made);
    }
  };
  useOfferedUndo(made, press, run !== undefined);
  const last = shown ?? said;
  return last === undefined ? null : (
    <Toast
      open={shown !== undefined}
      symbol={last.symbol}
      message={last.message}
      action={last.undo ? t('gmailActions.undo') : undefined}
      onAction={press}
    />
  );
}

// The latest organizing outcome for the mailbox's provider, and changes that still wait for it.
// An outcome with Undo is left to the toast unless the bar that holds it is hidden.
export function OrganizeStatus({ toast }: { readonly toast: boolean }) {
  const store = useInboxActions();
  return 'openFolder' in store ? (
    <ImapOrganizeStatus
      inbox={store}
      toast={toast}
    />
  ) : (
    <GmailOrganizeStatus toast={toast} />
  );
}

// An IMAP change's outcome, Undo while a move can still be reversed, and changes saved on this
// device while the server cannot be reached.
function ImapOrganizeStatus({
  inbox,
  toast,
}: {
  readonly inbox: ImapInbox;
  readonly toast: boolean;
}) {
  const state = useInbox();
  const colors = usePalette();
  const { t } = useLocalization();
  const provider = useProviderName();
  const imap = state.kind === 'ready' && 'imap' in state ? state : undefined;
  const notice = imap?.notice;
  const reported = useAnnounced(
    notice,
    notice === undefined ? undefined : imapActionCopy(t, notice, provider),
  );
  const toasted = (useUndoable() !== undefined && toast) || reported;
  if (imap === undefined) {
    return null;
  }
  const waiting =
    imap.pending > 0 &&
    (imap.status === 'retry' || imap.status === 'authentication');
  return (
    <View style={styles.status}>
      {notice === undefined || toasted ? null : (
        <Text
          accessibilityRole={notice.kind === 'done' ? 'text' : 'alert'}
          style={[styles.secondary, { color: colors.textPrimary }]}>
          {imapActionCopy(t, notice, provider)}
        </Text>
      )}
      {imap.blocked === undefined ? null : (
        <ActionButton
          wide
          label={t('gmailActions.discardChange')}
          onPress={() => {
            if (imap.blocked !== undefined) {
              void inbox.discardPending(imap.blocked);
            }
          }}
        />
      )}
      {waiting ? (
        <Text style={[styles.secondary, { color: colors.textSecondary }]}>
          {t('gmailActions.pending', { count: imap.pending, provider })}
        </Text>
      ) : null}
    </View>
  );
}

// A Gmail or Microsoft change's outcome, and changes that still wait for the provider.
function GmailOrganizeStatus({ toast }: { readonly toast: boolean }) {
  const state = useInbox();
  const store = useInboxActions();
  const colors = usePalette();
  const { t } = useLocalization();
  const provider = useProviderName();
  const notice =
    state.kind === 'ready' && 'sync' in state ? state.notice : undefined;
  const reported = useAnnounced(
    notice,
    notice === undefined ? undefined : gmailActionCopy(t, notice, provider),
  );
  const toasted = (useUndoable() !== undefined && toast) || reported;
  if (
    state.kind !== 'ready' ||
    !('sync' in state) ||
    !('resolvePending' in store)
  ) {
    return null;
  }
  const waiting =
    state.pending > 0 &&
    (state.sync === 'retry' || state.sync === 'authentication');
  return (
    <View style={styles.status}>
      {notice === undefined || toasted ? null : (
        // Keep refusal semantics; the effect above owns the explicit announcement.
        <Text
          accessibilityRole={notice.kind === 'done' ? 'text' : 'alert'}
          style={[styles.secondary, { color: colors.textPrimary }]}>
          {gmailActionCopy(t, notice, provider)}
        </Text>
      )}
      {state.saving > 0 ? (
        <Text
          accessibilityRole="alert"
          style={[styles.secondary, { color: colors.textSecondary }]}>
          {t('gmailActions.saving')}
        </Text>
      ) : null}
      {state.blockedAction === undefined ? null : (
        <>
          <Text
            accessibilityRole="alert"
            style={[styles.secondary, { color: colors.textSecondary }]}>
            {gmailActionCopy(
              t,
              { ...state.blockedAction, kind: 'blocked' },
              provider,
            )}
          </Text>
          <View style={styles.bar}>
            <ActionButton
              label={t('gmailActions.retryChange')}
              onPress={() => {
                void store.resolvePending('retry', state.blockedAction?.id);
              }}
            />
            <ActionButton
              label={t('gmailActions.discardChange')}
              onPress={() => {
                void store.resolvePending('discard', state.blockedAction?.id);
              }}
            />
          </View>
        </>
      )}
      {waiting ? (
        <Text style={[styles.secondary, { color: colors.textSecondary }]}>
          {t('gmailActions.pending', { count: state.pending, provider })}
        </Text>
      ) : null}
    </View>
  );
}
