import type {
  ReportingBreadcrumb,
  ReportingCode,
} from '@private-email/contracts/errorReporting';
import type { Translate } from '@private-email/localization';

import { english } from '@private-email/localization';
import * as Option from 'effect/Option';
import * as Schema from 'effect/Schema';

import type {
  NativeBlockedSenderSync,
  NativeBlockedSenders,
} from './blocked-senders.ts';
import type { NativeDrafts, NativeDraftSync } from './drafts.ts';
import type { NativeErrorReporting } from './error-reporting.ts';
import type { NativeWakes } from './freshness.ts';
import type {
  NativeComposePreferenceSync,
  NativeComposePreferences,
  NativeInboxPreferenceSync,
  NativeInboxPreferences,
  NativeReadingPreferenceSync,
  NativeReadingPreferences,
} from './inbox-preferences.ts';
import type {
  NativeMailTemplateSync,
  NativeMailTemplates,
} from './mail-templates.ts';
import type { ReadProgress } from './mailbox-read.ts';
import type { Mailboxes, NativeGmailMailboxes } from './mailboxes.ts';
import type { NativeNotifications } from './notifications.ts';
import type { NativeDeliveryClaim } from './outbox.ts';
import type { NativePins, NativePinSync } from './pins.ts';
import type { NativeRegistrationVault } from './registration-vault.ts';
import type { NativeRemoteContent } from './remote-content.ts';
import type {
  NativeSavedSearches,
  NativeSavedSearchSync,
} from './saved-searches.ts';
import type {
  NativeReminderNotifications,
  NativeSendReminderSync,
  NativeSendReminders,
} from './send-reminders.ts';
import type {
  NativeUnsubscribe,
  NativeUnsubscribeRequests,
} from './unsubscribe.ts';

import { createBlockedSenders } from './blocked-senders.ts';
import { rejectionCode } from './diagnostics.ts';
import { createDrafts, profileOf } from './drafts.ts';
import { createErrorReporting } from './error-reporting.ts';
import { createFreshness, followWakes } from './freshness.ts';
import { createInboxPreferences } from './inbox-preferences.ts';
import { createMailTemplates } from './mail-templates.ts';
import { sectionShown } from './mailbox-views.ts';
import { createMailboxes } from './mailboxes.ts';
import {
  createNotifications,
  followNotificationActions,
  followOutboxNotifications,
} from './notifications.ts';
import { createOutbox } from './outbox.ts';
import { createPins } from './pins.ts';
import { mailboxesOf } from './registration-snapshot.ts';
import { createRegistration } from './registration.ts';
import { createRemoteContentSettings } from './remote-content.ts';
import { createSavedSearches } from './saved-searches.ts';
import {
  createSendReminders,
  followReminderNotifications,
} from './send-reminders.ts';
import { createUnsubscribe } from './unsubscribe.ts';

const decodeReportingResponse = Schema.decodeUnknownOption(
  Schema.Struct({
    status: Schema.Int.check(Schema.isBetween({ minimum: 100, maximum: 599 })),
    body: Schema.optionalKey(Schema.String),
  }),
);
// A read's progress as native code reports it: the bytes of its answer received so far.
const decodeReadProgress = Schema.decodeUnknownOption(
  Schema.Struct({
    request: Schema.String,
    received: Schema.Int.check(Schema.isGreaterThanOrEqualTo(0)),
  }),
);
// The fields of a named read's scope: asking native code to report progress when it has a handler.
const named = (
  mailbox: Readonly<{
    connection: string;
    address: string;
    generation: string;
  }>,
  request: string,
  progress: ReadProgress | undefined,
) => ({
  ...mailbox,
  request,
  ...(progress === undefined ? {} : { reportProgress: true }),
});
const failedEnvelope = Schema.decodeUnknownOption(
  Schema.fromJsonString(Schema.Struct({ status: Schema.Literal('error') })),
);

function reportingResponse(result: unknown, code: ReportingCode) {
  const reply = decodeReportingResponse(result);
  if (Option.isNone(reply)) {
    return { failed: false };
  }
  const { status, body } = reply.value;
  const failed =
    status >= 400 ||
    (code === 'backend-failed' &&
      body !== undefined &&
      Option.isSome(failedEnvelope(body)));
  return { status, failed };
}

// The native module both Apple hosts register as `UnwiredRegistration`.
export interface NativeHostModule
  extends
    NativeRegistrationVault,
    NativeGmailMailboxes,
    NativeDrafts,
    NativeDraftSync,
    NativeMailTemplates,
    NativeMailTemplateSync,
    NativeSendReminders,
    NativeSendReminderSync,
    NativeReminderNotifications,
    NativeBlockedSenders,
    NativeBlockedSenderSync,
    NativeInboxPreferences,
    NativeInboxPreferenceSync,
    NativeReadingPreferences,
    NativeReadingPreferenceSync,
    NativeComposePreferences,
    NativeComposePreferenceSync,
    NativePins,
    NativePinSync,
    NativeDeliveryClaim,
    NativeWakes,
    NativeRemoteContent,
    NativeUnsubscribe,
    NativeUnsubscribeRequests,
    NativeSavedSearches,
    NativeSavedSearchSync,
    NativeNotifications {
  // Cancels a Gmail, Microsoft Graph or IMAP message read by its request name.
  readonly cancelGmailRequest: (request: string) => void;
}

// The host's mail-core stores over its native module, which each call looks up when it runs, so
// constructing the host requires nothing native. `translate` gives notification text the
// application's current language.
export function createHost(
  native: () => NativeHostModule,
  {
    reportingNative,
    initialReportingState,
    translate = () => english,
    signed = false,
  }: Readonly<{
    reportingNative?: (() => NativeErrorReporting) | undefined;
    initialReportingState?: unknown;
    translate?: () => Translate;
    // Whether new Drafts start with their From identity's signature, which the composer shows.
    signed?: boolean;
  }> = {},
) {
  const reportingBridge = () => {
    if (reportingNative === undefined) {
      throw new Error('Reporting unavailable');
    }
    return reportingNative();
  };
  const errorReporting = createErrorReporting(
    {
      errorReportingRead: () => reportingBridge().errorReportingRead(),
      errorReportingConsent: (enabled, renew, generation) =>
        reportingBridge().errorReportingConsent(enabled, renew, generation),
      errorReportingSave: (generation, document) =>
        reportingBridge().errorReportingSave(generation, document),
      errorReportingRequest: (operation, body, generation) =>
        reportingBridge().errorReportingRequest(operation, body, generation),
      errorReportingTakeNative: () =>
        reportingBridge().errorReportingTakeNative(),
    },
    initialReportingState,
  );
  const observe = async <A>(
    operation: ReportingBreadcrumb['operation'],
    code: ReportingCode,
    request: () => Promise<A>,
  ): Promise<A> => {
    const started = Date.now();
    const elapsedMs = () =>
      Math.min(86_400_000, Math.max(0, Date.now() - started));
    errorReporting.breadcrumb({ operation, stage: 'start' });
    // A resolved failure or a native rejection carries no JavaScript frames of this request.
    const callSite = errorReporting.callSite();
    try {
      const result = await request();
      const { status, failed } = reportingResponse(result, code);
      errorReporting.breadcrumb({
        operation,
        stage: failed ? 'failed' : 'complete',
        elapsedMs: elapsedMs(),
        ...(status === undefined ? {} : { status }),
      });
      if (failed) {
        errorReporting.capture({ name: 'OperationError' }, code, callSite);
      }
      return result;
    } catch (error) {
      errorReporting.breadcrumb({
        operation,
        stage: 'failed',
        elapsedMs: elapsedMs(),
      });
      // Legacy transports also use unavailable for proven-unsent offline requests.
      if (rejectionCode(error) !== 'unavailable') {
        errorReporting.capture(error, code, callSite);
      }
      throw error;
    }
  };
  const withdrawReporting = async <A>(request: () => Promise<A>) => {
    // The store closes its local gate synchronously; native removal also purges
    // before account cleanup. An unavailable reporting server cannot delay sign-out.
    void errorReporting.setEnabled(false);
    return request();
  };
  const registrationVault: NativeRegistrationVault = {
    registration: () => native().registration(),
    signInIdentity: (provider, hint) =>
      observe('sign-in', 'sign-in-failed', () =>
        native().signInIdentity(provider, hint),
      ),
    renewIdentity: () => native().renewIdentity(),
    appleCredentialState: () => native().appleCredentialState(),
    reuseSession: () => native().reuseSession(),
    saveIdentity: (replacing) => native().saveIdentity(replacing),
    connect: (mode) =>
      observe('sign-in', 'sign-in-failed', () => native().connect(mode)),
    createKeyRing: () => native().createKeyRing(),
    recordInitialization: (initialized) =>
      native().recordInitialization(initialized),
    reenroll: () => native().reenroll(),
    beginEnrollment: (notice) => native().beginEnrollment(notice),
    openEnrollment: (approval) => native().openEnrollment(approval),
    confirmAdmission: () => native().confirmAdmission(),
    recoverPendingDevice: (entry) => native().recoverPendingDevice(entry),
    recoverTrustedDevice: (entry, envelope) =>
      native().recoverTrustedDevice(entry, envelope),
    readsAsEnrollmentCode: (entry) => native().readsAsEnrollmentCode(entry),
    sealEnrollment: (code, request) => native().sealEnrollment(code, request),
    adoptRotation: (envelope) => native().adoptRotation(envelope),
    settleRevocation: (keyEpoch) => native().settleRevocation(keyEpoch),
    adoptIdentity: () => native().adoptIdentity(),
    prepareRevocation: (proposal) => native().prepareRevocation(proposal),
    submitRevocation: (entry) => native().submitRevocation(entry),
    withdrawRevocation: () => native().withdrawRevocation(),
    discardRevocation: () => native().discardRevocation(),
    finishSynchronization: () => native().finishSynchronization(),
    sealMailboxDescriptor: (record, descriptor) =>
      native().sealMailboxDescriptor(record, descriptor),
    openMailboxDescriptors: (records) =>
      native().openMailboxDescriptors(records),
    recordMailboxChanges: (connections, settledRemovals) =>
      native().recordMailboxChanges(connections, settledRemovals),
    purgeMailbox: (connection) => native().purgeMailbox(connection),
    removeQueuedPushRoutes: () => native().removeQueuedPushRoutes(),
    recordMailboxReadback: (addresses, confirmed, epochs) =>
      native().recordMailboxReadback(addresses, confirmed, epochs),
    sealProfileRecord: (record) => native().sealProfileRecord(record),
    signatureIdentifiers: (records) => native().signatureIdentifiers(records),
    openProfileRecords: (records) => native().openProfileRecords(records),
    recordProfiles: (state) => native().recordProfiles(state),
    forgetMailboxAccess: (keeping = []) =>
      native().forgetMailboxAccess(keeping),
    retryMailboxCleanup: () => native().retryMailboxCleanup(),
    refreshMailbox: (connection) => native().refreshMailbox(connection),
    signInMailbox: (connection, suggest, provider) =>
      native().signInMailbox(connection, suggest, provider),
    authorizeMailboxSettings: (connection, access) =>
      native().authorizeMailboxSettings(connection, access),
    verifyMailbox: () => native().verifyMailbox(),
    connectImap: (setup) => native().connectImap(setup),
    discoverImap: (domain) => native().discoverImap(domain),
    verifyImap: (connection) => native().verifyImap(connection),
    confirmMailbox: (connection) => native().confirmMailbox(connection),
    storeMailbox: () => native().storeMailbox(),
    markMailbox: (connection, access) =>
      native().markMailbox(connection, access),
    recordMailboxSetup: (reason) => native().recordMailboxSetup(reason),
    saveSignInProviders: (providers) => native().saveSignInProviders(providers),
    recordRemoval: (operation) =>
      withdrawReporting(() => native().recordRemoval(operation)),
    prepareSignOut: () => native().prepareSignOut(),
    endSession: () => withdrawReporting(() => native().endSession()),
    purge: (notice) => withdrawReporting(() => native().purge(notice)),
    call: (request) =>
      observe('account', 'backend-failed', () => native().call(request)),
    removeMailbox: (connection) => native().removeMailbox(connection),
    routeMailboxes: () => native().routeMailboxes(),
    stopMailboxWatches: () => native().stopMailboxWatches(),
    confirmRecoveryKey: (entry) => native().confirmRecoveryKey(entry),
    readsAsRecoveryKey: (entry) => native().readsAsRecoveryKey(entry),
  };
  // The Inboxes opened below; verification asks Gmail nothing before a time Gmail named one.
  let inboxes: Mailboxes | undefined = undefined;
  const registration = createRegistration(
    registrationVault,
    () => inboxes?.paused() ?? [],
  );

  // Mailbox or Draft work found this device removed and native code purged it.
  const removed = () => {
    void errorReporting.setEnabled(false);
    void registration.deviceRemoved();
  };

  // APNs wake hints waiting for JavaScript, and the routes they may name.
  const wakes: NativeWakes = {
    nextWake: () => native().nextWake(),
    mailboxRoutes: () => native().mailboxRoutes(),
    completeWake: (id, result) => {
      native().completeWake(id, result);
    },
  };

  // This device's notification settings and the New Mail Notifications it posts.
  const notifications = createNotifications(
    {
      notificationSettings: () => native().notificationSettings(),
      requestNotifications: () => native().requestNotifications(),
      setNotificationPreviews: (previews) =>
        native().setNotificationPreviews(previews),
      setNotificationBadge: (badge) => native().setNotificationBadge(badge),
      setNotificationSound: (sound) => native().setNotificationSound(sound),
      setNotificationProfile: (owner, profile, on) =>
        native().setNotificationProfile(owner, profile, on),
      setBadgeCount: (count) => native().setBadgeCount(count),
      openNotificationSettings: () => native().openNotificationSettings(),
      postNotifications: (posted, actions) =>
        native().postNotifications(posted, actions),
    },
    translate,
  );

  let nextRead = 0;
  // Names this host's reads apart from a reloaded host's still running in the same process.
  const reads = Math.random().toString(36).slice(2);
  // Each running read's progress handler, by request name.
  const progressing = new Map<string, ReadProgress>();

  // One provider read native code can cancel by its request name when `signal` aborts, and that
  // reports its progress to `progress` under that name. The name is opaque: it carries no mailbox.
  const cancellable = async (
    {
      signal,
      progress,
    }: Readonly<{
      signal?: Readonly<AbortSignal> | undefined;
      progress?: ReadProgress | undefined;
    }>,
    read: (request: string) => Promise<unknown>,
  ) => {
    nextRead += 1;
    const request = `read-${reads}-${nextRead}`;
    const cancel = () => {
      native().cancelGmailRequest(request);
    };
    if (signal?.aborted === true) {
      throw new Error('The mailbox request was cancelled.');
    }
    if (progress !== undefined) {
      progressing.set(request, progress);
    }
    const pending = read(request);
    signal?.addEventListener('abort', cancel, { once: true });
    try {
      return await pending;
    } finally {
      signal?.removeEventListener('abort', cancel);
      progressing.delete(request);
    }
  };

  // Each Mail Profile's Blocked Senders, stored encrypted on this device and synchronized through
  // Product Sync with its other Trusted Devices.
  const blockedSenders = createBlockedSenders(
    {
      openBlockedSenders: () => native().openBlockedSenders(),
      commitBlockedSenders: (owner, expectedRevision, document) =>
        native().commitBlockedSenders(owner, expectedRevision, document),
    },
    registration,
    {
      removed,
      adoptKeyRotation: () => registration.adoptKeyRotation(),
      native: {
        pullBlockedSenders: (owner, known) =>
          native().pullBlockedSenders(owner, known),
        pushBlockedSenders: (owner, record) =>
          native().pushBlockedSenders(owner, record),
      },
    },
  );

  // Each pinned Thread, stored encrypted on this device and synchronized through Product Sync with
  // its other Trusted Devices.
  const pins = createPins(
    {
      openPins: () => native().openPins(),
      commitPins: (owner, expectedRevision, document) =>
        native().commitPins(owner, expectedRevision, document),
    },
    registration,
    {
      removed,
      adoptKeyRotation: () => registration.adoptKeyRotation(),
      native: {
        pullPins: (owner, known) => native().pullPins(owner, known),
        pushPins: (owner, record) => native().pushPins(owner, record),
      },
    },
  );

  // Each Mail Profile's Inbox preferences, such as its Thread-list density, stored encrypted on this
  // device and synchronized through Product Sync with its other Trusted Devices.
  const inboxPreferences = createInboxPreferences(
    {
      openInboxPreferences: () => native().openInboxPreferences(),
      commitInboxPreferences: (owner, expectedRevision, document) =>
        native().commitInboxPreferences(owner, expectedRevision, document),
    },
    registration,
    {
      removed,
      adoptKeyRotation: () => registration.adoptKeyRotation(),
      native: {
        pullInboxPreferences: (owner, known) =>
          native().pullInboxPreferences(owner, known),
        pushInboxPreferences: (owner, record) =>
          native().pushInboxPreferences(owner, record),
      },
    },
  );

  // Each Mail Profile's reading preferences, such as when opening a message marks it read, kept and
  // synchronized as its Inbox preferences are, in their own file and record.
  const readingPreferences = createInboxPreferences(
    {
      openInboxPreferences: () => native().openReadingPreferences(),
      commitInboxPreferences: (owner, expectedRevision, document) =>
        native().commitReadingPreferences(owner, expectedRevision, document),
    },
    registration,
    {
      removed,
      adoptKeyRotation: () => registration.adoptKeyRotation(),
      native: {
        pullInboxPreferences: (owner, known) =>
          native().pullReadingPreferences(owner, known),
        pushInboxPreferences: (owner, record) =>
          native().pushReadingPreferences(owner, record),
      },
    },
  );

  // Each Mail Profile's compose preferences, such as the addresses its Recent Recipient Suggestions
  // leave out, kept and synchronized as its Inbox preferences are, in their own file and record.
  const composePreferences = createInboxPreferences(
    {
      openInboxPreferences: () => native().openComposePreferences(),
      commitInboxPreferences: (owner, expectedRevision, document) =>
        native().commitComposePreferences(owner, expectedRevision, document),
    },
    registration,
    {
      removed,
      adoptKeyRotation: () => registration.adoptKeyRotation(),
      native: {
        pullInboxPreferences: (owner, known) =>
          native().pullComposePreferences(owner, known),
        pushInboxPreferences: (owner, record) =>
          native().pushComposePreferences(owner, record),
      },
    },
  );

  // One Inbox per Mailbox Connection, from Gmail or Microsoft Graph; each forgets its mail when its
  // connection or owner leaves.
  const gmailMailboxes = createMailboxes(
    {
      gmailRequest: (path, query, { signal, progress, ...mailbox }) =>
        cancellable({ signal, progress }, (request) => {
          const scope = named(mailbox, request, progress);
          return observe('sync', 'sync-failed', () =>
            native().gmailRequest(path, query, scope),
          );
        }),
      graphRequest: (url, { signal, progress, ...mailbox }) =>
        cancellable({ signal, progress }, (request) => {
          const scope = named(mailbox, request, progress);
          return observe('sync', 'sync-failed', () =>
            native().graphRequest(url, scope),
          );
        }),
      gmailModify: (change, mailbox) => native().gmailModify(change, mailbox),
      graphModify: (change, mailbox) => native().graphModify(change, mailbox),
      gmailCreateLabel: (name, mailbox) =>
        native().gmailCreateLabel(name, mailbox),
      gmailSaveVacation: (vacation, mailbox) =>
        native().gmailSaveVacation(vacation, mailbox),
      graphSaveAutomaticReplies: (automaticReplies, mailbox) =>
        native().graphSaveAutomaticReplies(automaticReplies, mailbox),
      graphChangeCategory: (change, mailbox) =>
        native().graphChangeCategory(change, mailbox),
      gmailSend: (message, mailbox) =>
        observe('send', 'send-failed', () =>
          native().gmailSend(message, mailbox),
        ),
      graphSend: (message, mailbox) =>
        observe('send', 'send-failed', () =>
          native().graphSend(message, mailbox),
        ),
      graphPrepare: (draft, mailbox) =>
        observe('send', 'send-failed', () =>
          native().graphPrepare(draft, mailbox),
        ),
      graphDiscard: (messageId, mailbox) =>
        native().graphDiscard(messageId, mailbox),
      openMailbox: (connection) => native().openMailbox(connection),
      openCachedMailbox: (connection) => native().openCachedMailbox(connection),
      openSavedMailboxes: (connections) =>
        native().openSavedMailboxes(connections),
      imapOpen: (mailbox) => native().imapOpen(mailbox),
      imapCapabilities: (mailbox, session) =>
        native().imapCapabilities(mailbox, session),
      imapListFolders: (mailbox, session) =>
        native().imapListFolders(mailbox, session),
      imapClose: (mailbox, session) => native().imapClose(mailbox, session),
      imapExamine: (mailbox, request) =>
        observe('sync', 'sync-failed', () =>
          native().imapExamine(mailbox, request),
        ),
      imapEnvelopes: (mailbox, request) =>
        observe('sync', 'sync-failed', () =>
          native().imapEnvelopes(mailbox, request),
        ),
      imapFlags: (mailbox, request) =>
        observe('sync', 'sync-failed', () =>
          native().imapFlags(mailbox, request),
        ),
      imapHistory: (mailbox, request) => native().imapHistory(mailbox, request),
      imapMessage: ({ signal, ...mailbox }, message) =>
        cancellable({ signal }, (request) => {
          const scope = { ...mailbox, request };
          return native().imapMessage(scope, message);
        }),
      imapHeaders: (mailbox, request) => native().imapHeaders(mailbox, request),
      imapSelect: (mailbox, request) => native().imapSelect(mailbox, request),
      imapStore: (mailbox, request) => native().imapStore(mailbox, request),
      imapMove: (mailbox, request) => native().imapMove(mailbox, request),
      imapCopy: (mailbox, request) => native().imapCopy(mailbox, request),
      imapExpunge: (mailbox, request) => native().imapExpunge(mailbox, request),
      imapSearch: (mailbox, request) => native().imapSearch(mailbox, request),
      imapIdle: (mailbox, request) => native().imapIdle(mailbox, request),
      imapSend: (message, mailbox) =>
        observe('send', 'send-failed', () =>
          native().imapSend(message, mailbox),
        ),
      imapAppend: (mailbox, request) => native().imapAppend(mailbox, request),
      // oxlint-disable-next-line eslint/max-params -- The history write rides on the native commit.
      commitMailbox: (mailbox, expectedRevision, document, history) =>
        native().commitMailbox(
          mailbox,
          expectedRevision,
          document,
          history ?? null,
        ),
      openMailboxSegment: (mailbox, name) =>
        native().openMailboxSegment(mailbox, name),
      openMessageBody: (mailbox, id) => native().openMessageBody(mailbox, id),
      commitMessageBody: (mailbox, id, admission) =>
        native().commitMessageBody(mailbox, id, admission),
      listMessageBodies: (mailbox, ids) =>
        native().listMessageBodies(mailbox, ids),
      readMessageBodies: (mailbox, ids) =>
        native().readMessageBodies(mailbox, ids),
      retainMessageBodies: (mailbox, ids, protectedIds) =>
        native().retainMessageBodies(mailbox, ids, protectedIds),
      saveAttachment: (mailbox, attachment) =>
        native().saveAttachment(mailbox, attachment),
      discardAttachment: (mailbox, file) =>
        native().discardAttachment(mailbox, file),
      // oxlint-disable-next-line eslint/max-params -- A repeated presentation's name rides on the native call.
      presentAttachment: (mailbox, file, action, request) =>
        native().presentAttachment(mailbox, file, action, request),
      openRemoteContent: (mailbox, resource) =>
        native().openRemoteContent(mailbox, resource),
      touchRemoteContent: (mailbox, resource) =>
        native().touchRemoteContent(mailbox, resource),
      fetchRemoteContent: (mailbox, url, request) =>
        native().fetchRemoteContent(mailbox, url, request),
      cancelRemoteContent: (mailbox, session, finished) =>
        native().cancelRemoteContent(mailbox, session, finished),
      commitRemoteContent: (mailbox, resource, admission) =>
        native().commitRemoteContent(mailbox, resource, admission),
    },
    registration,
    {
      removed,
      // A connection its Mail Profile hides in the sidebar, here or on another device first, is
      // muted: it posts none, nor does any while the preferences cannot be read here or pulled
      // from Private Sync. They are synchronized once the notification settings are read, and the
      // Profile the connection is in then is checked as it posts, so a hide or move meanwhile counts.
      arrived: (mailbox, messages, eligible) =>
        notifications.arrived(mailbox, messages, {
          settle: async () => {
            await inboxPreferences.synchronize();
            await inboxPreferences.load();
          },
          eligible: (profile) => {
            const sections = inboxPreferences.sections(profile);
            return (
              eligible() &&
              inboxPreferences.pulled(profile) &&
              sections !== undefined &&
              sectionShown(sections, mailbox.connection)
            );
          },
        }),
      screen: blockedSenders.screen,
      // A Pin follows its IMAP message to the ID a move gave it.
      relocated: (connection, from, to) => pins.move(connection, from, to),
    },
  );
  inboxes = gmailMailboxes;

  // The signed-in Product Account's encrypted Drafts on this device, synchronized through Product
  // Sync with its other Trusted Devices.
  const drafts = createDrafts(
    {
      openDrafts: () => native().openDrafts(),
      commitDrafts: (owner, expectedRevision, commit) =>
        native().commitDrafts(owner, expectedRevision, commit),
      importDraftAsset: (owner, id, source) =>
        native().importDraftAsset(owner, id, source),
      readDraftAsset: (owner, asset) => native().readDraftAsset(owner, asset),
      discardDraftAsset: (owner, id) => native().discardDraftAsset(owner, id),
      openComposerRecovery: () => native().openComposerRecovery(),
      writeComposerRecovery: (owner, id, record) =>
        native().writeComposerRecovery(owner, id, record),
      removeComposerRecovery: (owner, id) =>
        native().removeComposerRecovery(owner, id),
      pickDraftFiles: (source) => native().pickDraftFiles(source),
      discardPickedDraftFiles: (uris) => native().discardPickedDraftFiles(uris),
    },
    registration,
    {
      removed,
      adoptKeyRotation: () => registration.adoptKeyRotation(),
      native: {
        pullDrafts: (owner, known) => native().pullDrafts(owner, known),
        pushDraft: (owner, record) => native().pushDraft(owner, record),
        uploadDraftAsset: (owner, asset) =>
          native().uploadDraftAsset(owner, asset),
        downloadDraftAsset: (owner, asset) =>
          native().downloadDraftAsset(owner, asset),
      },
    },
    { signed },
  );

  // Each Mail Profile's Mail Templates, stored encrypted on this device and synchronized through
  // Product Sync with its other Trusted Devices.
  const mailTemplates = createMailTemplates(
    {
      openMailTemplates: () => native().openMailTemplates(),
      commitMailTemplates: (owner, expectedRevision, document) =>
        native().commitMailTemplates(owner, expectedRevision, document),
    },
    registration,
    {
      removed,
      adoptKeyRotation: () => registration.adoptKeyRotation(),
      native: {
        pullMailTemplates: (owner, known) =>
          native().pullMailTemplates(owner, known),
        pushMailTemplate: (owner, record) =>
          native().pushMailTemplate(owner, record),
      },
    },
  );

  // Each Draft's Send Reminder, stored encrypted on this device and synchronized through Product
  // Sync with its other Trusted Devices.
  const sendReminders = createSendReminders(
    {
      openSendReminders: () => native().openSendReminders(),
      commitSendReminders: (owner, expectedRevision, document) =>
        native().commitSendReminders(owner, expectedRevision, document),
    },
    registration,
    {
      removed,
      adoptKeyRotation: () => registration.adoptKeyRotation(),
      native: {
        pullSendReminders: (owner, known) =>
          native().pullSendReminders(owner, known),
        pushSendReminder: (owner, record) =>
          native().pushSendReminder(owner, record),
      },
    },
  );

  // Unsubscribe requests, each recorded encrypted on this device once sent.
  const unsubscribe = createUnsubscribe(
    {
      requestUnsubscribe: (url) => native().requestUnsubscribe(url),
      openUnsubscribeRequests: () => native().openUnsubscribeRequests(),
      commitUnsubscribeRequests: (owner, expectedRevision, document) =>
        native().commitUnsubscribeRequests(owner, expectedRevision, document),
    },
    registration,
  );

  // Each Mail Profile's Saved Searches, stored encrypted on this device and synchronized through
  // Product Sync with its other Trusted Devices.
  const savedSearches = createSavedSearches(
    {
      openSavedSearches: () => native().openSavedSearches(),
      commitSavedSearches: (owner, expectedRevision, document) =>
        native().commitSavedSearches(owner, expectedRevision, document),
    },
    registration,
    {
      removed,
      adoptKeyRotation: () => registration.adoptKeyRotation(),
      native: {
        pullSavedSearches: (owner, known) =>
          native().pullSavedSearches(owner, known),
        pushSavedSearch: (owner, record) =>
          native().pushSavedSearch(owner, record),
      },
    },
  );

  // Messages sent on this device: each waits out the Undo Send Window, is claimed through Convex so no
  // other Trusted Device sends the same Draft, and is handed to Gmail once.
  const delivery = createOutbox({
    drafts,
    mailboxes: gmailMailboxes,
    registration,
    claims: {
      claimDraftDelivery: (owner, id) => native().claimDraftDelivery(owner, id),
    },
    requests: unsubscribe,
  });
  // The host's application lifecycle grants execution; constructing stores grants none.
  delivery.pause();
  // Writing to an address again, once Send admits the Draft, suggests it again.
  const outbox: typeof delivery = {
    ...delivery,
    send: async (expected, ...rest) => {
      const draft = expected();
      const refusal = await delivery.send(expected, ...rest);
      if (refusal === undefined) {
        void composePreferences.restoreSuggestions(
          profileOf(
            draft.connection,
            mailboxesOf(registration.getSnapshot().snapshot),
          ),
          [...draft.to, ...draft.cc, ...draft.bcc].map(
            ({ address }) => address,
          ),
        );
      }
      return refusal;
    },
  };

  // This device's remote content policies and the Authorized Remote Content Cache.
  const remoteContent = createRemoteContentSettings({
    remoteContentSettings: () => native().remoteContentSettings(),
    setRemoteContentSettings: (settings) =>
      native().setRemoteContentSettings(settings),
    clearRemoteContent: () => native().clearRemoteContent(),
  });

  const freshness = createFreshness(gmailMailboxes, registration.refreshInbox);

  let started: Promise<unknown> | undefined = undefined;
  let following = false;
  let followingActions = false;
  let followingBadge = false;
  let followingReminders = false;
  let followingOutbox = false;
  return {
    // Removing connections everywhere, alone or with their Profile, forgets their sections.
    registration: {
      ...registration,
      removeMailbox: (connection: string) =>
        inboxPreferences.forgetRemoved([connection], () =>
          registration.removeMailbox(connection),
        ),
      removeProfile: (profile: string, confirmed: readonly string[] = []) =>
        inboxPreferences.forgetRemoved(confirmed, () =>
          registration.removeProfile(profile, confirmed),
        ),
    },
    gmailMailboxes,
    drafts,
    mailTemplates,
    sendReminders,
    blockedSenders,
    inboxPreferences,
    readingPreferences,
    composePreferences,
    pins,
    outbox,
    wakes,
    freshness,
    remoteContent,
    unsubscribe,
    savedSearches,
    errorReporting,
    notifications,
    // Restores Registration and reads the saved remote content policies once per process, however
    // many windows or screens open.
    start: () => {
      started ??= Promise.all([
        registration.restoreOnce(),
        remoteContent.load(),
        errorReporting.load(),
      ]);
      return started;
    },
    // Hands a native `mailboxReadProgress` event, `{ request, received }`, to its running read.
    readProgress: (event: unknown) => {
      const read = decodeReadProgress(event);
      if (Option.isSome(read)) {
        progressing.get(read.value.request)?.(read.value.received);
      }
    },
    // Reads push wakes for the life of the process; a later call starts no second reader.
    followWakes: () => {
      if (!following) {
        following = true;
        void followWakes(freshness, wakes);
      }
    },
    // Keeps the App Icon Badge on the unread Inbox count for the life of the process; a later call
    // starts no second follower.
    followBadge: () => {
      if (!followingBadge) {
        followingBadge = true;
        notifications.followBadge({ registration, mailboxes: gmailMailboxes });
      }
    },
    // Keeps this device's Send Reminder notifications on the reminders it set for the life of the
    // process; a later call starts no second follower.
    followReminderNotifications: () => {
      if (!followingReminders) {
        followingReminders = true;
        followReminderNotifications(
          {
            scheduleReminderNotifications: (owner, scheduled) =>
              native().scheduleReminderNotifications(owner, scheduled),
          },
          {
            reminders: sendReminders,
            drafts,
            settings: notifications,
            translate,
          },
        );
        void notifications.load();
      }
    },
    // Posts a notification for each send that reaches refused or unknown while `active` says the
    // application is not, for the life of the process, and hands `posting` each post until it
    // settles; a later call starts no second follower.
    followOutboxNotifications: (
      active: () => boolean,
      posting: (posted: Promise<unknown>) => void = () => undefined,
    ) => {
      if (!followingOutbox) {
        followingOutbox = true;
        followOutboxNotifications(
          {
            postOutboxNotification: (notification) => {
              const posted = native().postOutboxNotification(notification);
              posting(posted);
              return posted;
            },
          },
          { outbox, registration, translate, active },
        );
      }
    },
    // Reads the actions chosen on notifications for the life of the process: Archive, Mark as
    // Read, and a typed reply, whose Open Draft `openDraft` opens; `admitted` hears each typed
    // reply the Outbox admits, and a tapped Outbox notification's Profile `openOutbox` opens.
    followNotificationActions: (
      openDraft: (
        draft: string,
        profile: string,
        current: () => string | undefined,
      ) => void = () => undefined,
      admitted: () => void = () => undefined,
      openOutbox: (profile: string, current: () => boolean) => void = () =>
        undefined,
    ) => {
      if (!followingActions) {
        followingActions = true;
        void followNotificationActions(
          {
            nextNotificationAction: () => native().nextNotificationAction(),
            completeNotificationAction: (id) => {
              native().completeNotificationAction(id);
            },
            notificationSettings: () => native().notificationSettings(),
            postReplyNotification: (posted, actions) =>
              native().postReplyNotification(posted, actions),
            withdrawNotification: (id) => native().withdrawNotification(id),
            withdrawSendingReplies: () => native().withdrawSendingReplies(),
          },
          {
            snapshot: () => registration.getSnapshot().snapshot,
            verify: registration.refreshInbox,
            mailbox: (connection) =>
              gmailMailboxes
                .getConnections()
                .find(({ id }) => id === connection),
            showSaved: gmailMailboxes.showSaved,
            replies: {
              drafts,
              outbox,
              translate,
              openDraft,
              admitted,
              openOutbox,
            },
          },
        );
      }
    },
  };
}
