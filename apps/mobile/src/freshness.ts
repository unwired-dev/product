import { previewInbox } from '@private-email/mail-core/registration-mode';
import {
  BackgroundTaskResult,
  BackgroundTaskStatus,
  getStatusAsync,
  registerTaskAsync,
} from 'expo-background-task';
import { defineTask } from 'expo-task-manager';
import { AppState, NativeEventEmitter } from 'react-native';

import { deliverAdmitted, holdWhilePosting } from './delivery.ts';
import { openTappedOutbox } from './outbox-taps.ts';
import {
  followBadge,
  followReminderNotifications,
  followNotificationActions,
  followOutboxNotifications,
  followWakes,
  freshness,
  gmailMailboxes,
  native,
  notifications,
  readProgress,
} from './registration.ts';

const task = 'dev.unwired.mail.gmail-freshness';

// iOS grants background time when it chooses, never on a schedule or while the app is
// force-quit. Each opportunity verifies registration, then resumes every mailbox from its
// committed checkpoint; activation catches up on whatever none of them reached.
defineTask(task, async () => {
  try {
    await freshness.refresh();
    return BackgroundTaskResult.Success;
  } catch {
    // TaskManager would log the raw rejection, which can contain account data.
    console.error('Gmail background refresh failed');
    return BackgroundTaskResult.Failed;
  }
});

// Open Draft on a typed reply's notification waits until the mail shell can open it; `profile`
// names the Draft's Profile when asked, undefined once it no longer belongs to its connection.
type OpenDraft = (draft: string, profile: () => string | undefined) => void;
let openDraft: OpenDraft | undefined = undefined;
let waitingDraft: Parameters<OpenDraft> | undefined = undefined;
export const followOpenedDrafts = (open: OpenDraft) => {
  openDraft = open;
  if (waitingDraft !== undefined) {
    open(...waitingDraft);
    waitingDraft = undefined;
  }
  return () => {
    if (openDraft === open) {
      openDraft = undefined;
    }
  };
};

// A content-free push wake, including one that launches the app in the background, synchronizes
// only its routed mailbox once registration verifies.
if (!previewInbox) {
  followWakes();
  // A forwarded file's download reports its progress to the Draft.
  new NativeEventEmitter(native()).addListener(
    'mailboxReadProgress',
    readProgress,
  );
  // The App Icon Badge follows the Inbox wherever synchronization runs, foreground or background,
  // and permission changed in the system's settings while the app was away.
  followBadge();
  followReminderNotifications();
  AppState.addEventListener('change', (state) => {
    if (state === 'active') {
      void notifications.load();
    }
  });
  // Likewise Archive, Mark as Read and a typed reply chosen on a notification, without opening the
  // app.
  followNotificationActions(
    (draft, _, profile) => {
      if (openDraft === undefined) {
        waitingDraft = [draft, profile];
      } else {
        openDraft(draft, profile);
      }
    },
    deliverAdmitted,
    openTappedOutbox,
  );
  // A send refused or left uncertain while the app is not active, where no toast can tell of it.
  followOutboxNotifications(
    () => AppState.currentState === 'active',
    holdWhilePosting,
  );
}

export const scheduleGmailFreshness = async () => {
  // Restricted where the person turned Background App Refresh off, and on simulators.
  try {
    if (
      !previewInbox &&
      (await getStatusAsync()) === BackgroundTaskStatus.Available
    ) {
      await registerTaskAsync(task, { minimumInterval: 15 });
    }
  } catch {
    // Native registration failures can contain account data. Foreground catch-up remains usable.
    console.error('Gmail background task registration failed');
  }
};

// While the app stays active, a five-minute fallback poll keeps an open Inbox fresh between
// activations, and IMAP servers that advertise IDLE report new mail as it arrives. Both stop when
// the app leaves the foreground, where background tasks take over.
export const pollGmailWhileActive = () => {
  if (previewInbox) {
    return () => undefined;
  }
  let stop: (() => void) | undefined = undefined;
  const follow = (state: typeof AppState.currentState) => {
    if (state === 'active') {
      if (stop === undefined) {
        const poll = freshness.keepAlive(5);
        const idle = gmailMailboxes.watch();
        stop = () => {
          poll();
          idle();
        };
      }
    } else {
      stop?.();
      stop = undefined;
    }
  };
  follow(AppState.currentState);
  const subscription = AppState.addEventListener('change', follow);
  return () => {
    subscription.remove();
    stop?.();
  };
};
