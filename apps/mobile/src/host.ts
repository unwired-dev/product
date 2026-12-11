import type { NativeMailAssistance } from '@private-email/mail-core/assistance-enablement';
import type { NativePreferences } from '@private-email/mail-core/commands';
import type { NativeErrorReporting } from '@private-email/mail-core/error-reporting';
import type { NativeHostModule } from '@private-email/mail-core/host';
import type { NativeWindowPlaces } from '@private-email/mail-core/profile-windows';
import type { TurboModule } from 'react-native';

import { editorPage } from '@private-email/draft-editor/page';
import { createHost } from '@private-email/mail-core/host';
import { TurboModuleRegistry } from 'react-native';

import { localization } from './localization.ts';

interface RegistrationModule
  extends
    TurboModule,
    NativeHostModule,
    NativeMailAssistance,
    NativePreferences,
    NativeWindowPlaces {
  // Events: `draftImportProgress`, `{ id, fraction }`, while a Draft asset's file is read, and
  // `mailboxReadProgress`, `{ request, received }`, while a provider read's answer arrives.
  readonly addListener: (eventName: string) => void;
  readonly removeListeners: (count: number) => void;
  // Background time for admitted Sends; resolves true after a release, false when denied or expired.
  readonly holdDelivery: () => Promise<unknown>;
  readonly releaseDelivery: () => void;
  // The Recovery Key step's Copy, and its Save to Files, which resolves 'saved' or 'cancelled'.
  readonly copyRecoveryKey: (key: string) => Promise<unknown>;
  readonly saveRecoveryKey: (
    name: string,
    contents: string,
  ) => Promise<unknown>;
  // The iPad reader's Export as PDF…: Save to Files for the PDF at the file URL `pdf`, named
  // `name`; resolves 'saved' or 'cancelled'.
  readonly saveMessagePDF: (pdf: string, name: string) => Promise<unknown>;
  // Deletes that PDF when the reader moved on before Save to Files opened.
  readonly discardMessagePDF: (pdf: string) => Promise<unknown>;
}

interface ReportingModule extends TurboModule, NativeErrorReporting {
  readonly getConstants: () => Readonly<{ initialState?: unknown }>;
}

// The host's only lookup of its native module, on first use.
export const native = () =>
  TurboModuleRegistry.getEnforcing<RegistrationModule>('UnwiredRegistration');

const reportingNative = () =>
  TurboModuleRegistry.getEnforcing<ReportingModule>('UnwiredErrorReporting');
let initialReportingState: unknown = undefined;
try {
  initialReportingState = reportingNative().getConstants().initialState;
} catch {
  // Missing reporting bindings leave consent unknown until the ordinary read.
}

export const {
  registration,
  gmailMailboxes,
  drafts,
  mailTemplates,
  sendReminders,
  blockedSenders,
  pins,
  savedSearches,
  unsubscribe,
  inboxPreferences,
  readingPreferences,
  composePreferences,
  outbox,
  freshness,
  remoteContent,
  errorReporting,
  start,
  followWakes,
  readProgress,
  followNotificationActions,
  followBadge,
  followReminderNotifications,
  followOutboxNotifications,
  notifications,
} = createHost(native, {
  reportingNative,
  initialReportingState,
  translate: () => localization.i18n.t,
  // The evaluation editor shows no signature, so its Drafts start without one.
  signed: editorPage === undefined,
});
