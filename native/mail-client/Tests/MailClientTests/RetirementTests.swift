#if os(macOS)
  import Foundation
  import Testing

  // Executable references for the #4267 ledger. Keep the protected outcomes independent
  // of the evidence list so deleting the last scenario cannot also erase the obligation.
  private enum Outcome: String, CaseIterable {
    case mobileNavigation, incomingLink, mobileMoveShortcut
    case unsupportedInvite, responseRecovery, imapAnswer, oneClick, requestUndo, staleReader,
      cancelledExport
    case writerExclusion, latestRollback, incompatibleUpgrade
    case scopedSearch, openUnreadResult, partialCoverage, groupedUndo, savedConflicts, pinnedHistory
    case windowHistory, historyGap, mixedFailures, combinedProgress, limitRecovery, refreshRecovery,
      backfillCancellation
    case automaticLimits, backfillLimits, queueLimits, concurrentLimits, unsentAttempt,
      supersededRead
    case combinedWake, staleNotification, executionExpiry, alertPrivacy, badgeCoverage,
      reminderOwnership
    case offlineConflict, profileSettings, blockedSender, languageFallback, withdrawal, redaction
    case markReadSettings, signatureRevision, templateRecipients, previewRetry
    case authorizedRecovery, rotationRecovery, revokedRead, profileAssignment
    case identitySeparation, removalFence, redirectBinding, macSignIn, macEnrollment, macConsent
    case scopedCommit, lockedStore, restart, singleEffect, passiveDocument, plainFallback
    case imapReset, imapIdle, imapMove, passwordRepair, hiddenBcc, lostAppend, smtpEvidence
    case graphCheckpoint, graphMove, graphSearch, graphFiles, graphBodyCache, graphHandoff,
      graphPreparation
    case gmailOfflineRestore, gmailSearchOpen, gmailBodyCache, gmailBodyOwner
    case gmailComposerUndo, gmailClaimRestart, gmailSentReceipt
    case historyExpiry, backfillRestart, moveRecovery, blockedQueue, pageExpiry
    case gmailWindowViews, graphWindowViews
    case labelRecovery, remoteConsent, sendAuthorization, noResubmission, gmailDelivery
    case originalBytes, attachmentRead, repeatedHeaders, scopedCID, remoteWithdrawal
    case composeResponse, finalEdit, staleSend, editorUndo
    case deviceConsent, localInput, stalePreview, installedTranslation, acceptedEdit
    case capturedRange, hiddenDestination
    case draftRecovery, assetRecovery, draftConflict, deliveryRetention, draftReplay
    case atomicAdmission, syntheticHandoff, answerRetention, encryptedQueue, actionIsolation,
      pendingUndo, scopedSelection
  }

  private struct Reference {
    let path: String
    let marker: String

    init(_ path: String, _ marker: String) {
      self.path = path
      self.marker = marker
    }

    func exists(in root: URL) throws -> Bool {
      let file = root.appending(path: path)
      guard FileManager.default.fileExists(atPath: file.path) else { return false }
      return try String(contentsOf: file, encoding: .utf8).contains(marker)
    }
  }

  private struct Scenario {
    let test: Reference
    let covers: Set<Outcome>
  }

  private struct Workflow {
    var inputs: [Reference] = []
    let owner: Reference
    let scenarios: [Scenario]
  }

  private let core = "packages/mail-core"
  private let client = "native/mail-client"
  private let bridge = "native/private-inbox/bridge"
  private let registration = "\(bridge)/UnwiredRegistration.swift"
  private let archive = "\(client)/Tests/MailClientTests/ArchiveTests.swift"
  private let mime = "\(client)/Tests/MailClientTests/MIMETests.swift"
  private let gmail = "\(client)/Tests/MailClientTests/GmailTests.swift"
  private let gmailBeta = Reference(
    "native/private-inbox/integration/GmailBetaTests.swift",
    "func gmailFromRegistrationThroughDelivery(")
  private let composer = "\(client)/Tests/MailClientTests/ComposerTests.swift"
  private let drafts = "\(client)/Tests/MailClientTests/DraftTests.swift"
  private let reader = "\(client)/Tests/MailClientTests/ReaderTests.swift"

  private func maintained(_ suite: String, _ name: String) -> Reference {
    Reference("\(core)/test/\(suite).test.ts", "it('\(name)'")
  }

  private let sessions = "native/private-inbox/integration/SessionTests.swift"
  private let sync = "native/private-inbox/integration/SyncTests.swift"
  private let settings = "\(client)/Tests/MailClientTests/SettingsTests.swift"
  private let graph = "\(client)/Tests/MailClientTests/GraphTests.swift"
  private let send = "\(client)/Tests/MailClientTests/SendTests.swift"
  private let imap = "\(client)/Tests/MailClientTests/IMAPTests.swift"
  private let assistance = "\(client)/Tests/MailClientTests/AssistanceTests.swift"
  private let alerts = "\(client)/Tests/MailClientTests/NotificationPolicyTests.swift"
  private let queries = "\(client)/Tests/MailClientTests/QueryTests.swift"
  private let actions = "\(client)/Tests/MailClientTests/MessageActionTests.swift"
  private let pilot = [
    Workflow(
      owner: Reference(
        "\(client)/Sources/MailPresentation/MobileScene.swift", "final class MobileScene"),
      scenarios: [
        Scenario(
          test: Reference(
            archive, "func coldNotificationAndCancelledNavigationStayInTheReceivingScene("),
          covers: [.mobileNavigation]),
        Scenario(
          test: Reference(archive, "func incomingLinkCannotChooseSenderOrSend("),
          covers: [.incomingLink]),
        Scenario(
          test: Reference(
            "\(client)/Tests/MailClientTests/TransferTests.swift",
            "func mobileMoveShortcutRespectsAvailabilityAndFocus("),
          covers: [.mobileMoveShortcut]),
      ]),
    Workflow(
      inputs: [
        Reference("\(core)/src/invitations.ts", "function invitationReply(")
      ],
      owner: Reference(
        "\(client)/Sources/MailEngine/Reader/InvitationResponses.swift", "func respond("),
      scenarios: [
        Scenario(
          test: Reference(actions, "func unsupportedInvitationsHaveNoEffects("),
          covers: [.unsupportedInvite]),
        Scenario(
          test: Reference(actions, "func interruptedInvitationOnlyChecksSent("),
          covers: [.responseRecovery]),
        Scenario(
          test: Reference(actions, "func imapResponseNeedsSendingAndSentFolder("),
          covers: [.imapAnswer]),
      ]),
    Workflow(
      inputs: [Reference("\(core)/src/unsubscribe.ts", "function unsubscribeOf(")],
      owner: Reference(
        "\(client)/Sources/MailEngine/Delivery/MessageRequests.swift", "func unsubscribe("),
      scenarios: [
        Scenario(
          test: Reference(actions, "func oneClickRequiresCurrentConfirmation("), covers: [.oneClick]
        ),
        Scenario(
          test: Reference(actions, "func mailtoUndoAndReceiptDoNotCreateDrafts("),
          covers: [.requestUndo]),
      ]),
    Workflow(
      owner: Reference(
        "\(client)/Sources/MailEngine/Reader/MessageReader.swift", "func exportAttachment("),
      scenarios: [
        Scenario(
          test: Reference(actions, "func readerActionsRejectReplacement("), covers: [.staleReader]),
        Scenario(
          test: Reference(mime, "func explicitDownloadRechecksSourceAndNeverPublishesRawMIME("),
          covers: [.cancelledExport]),
      ]),
    Workflow(
      inputs: [
        Reference("\(core)/src/drafts.ts", "function createDrafts("),
        Reference(
          "native/private-inbox/Sources/PrivateInbox/RegistrationProviders.swift",
          "applicationStore(runtime: .swift)"),
        Reference("native/private-inbox/integration/upgrade.zsh", "test/upgrade.mjs"),
      ],
      owner: Reference(
        "native/private-inbox/Sources/PrivateInbox/PrivateInboxStore.swift", "func takeOwnership("),
      scenarios: [
        Scenario(
          test: Reference(
            "native/private-inbox/integration/UpgradeProbe.swift", "Second writer admitted"),
          covers: [.writerExclusion]),
        Scenario(
          test: Reference("\(core)/test/upgrade.mjs", "async function journey("),
          covers: [.latestRollback]),
        Scenario(
          test: Reference(
            "native/private-inbox/integration/UpgradeProbe.swift",
            "Incompatible installation admitted"),
          covers: [.incompatibleUpgrade]),
      ]),
    Workflow(
      inputs: [
        Reference("apps/apple/iOS/UnwiredMobile.swift", "MobileWindow()"),
        Reference("apps/apple/iOS/MobileWindow.swift", "MobileInbox(scene: scene)"),
        Reference(
          "\(client)/Sources/MailPresentation/MobileInbox.swift",
          "model: scene.inbox, connections: scene.connections"),
        Reference("apps/apple/macOS/UnwiredMac.swift", "MacRuntime.shared.start()"),
        Reference("apps/apple/macOS/MacRuntime.swift", "try await pilotConnections()"),
        Reference("apps/apple/macOS/DesktopContent.swift", "inbox.view {"),
        Reference("\(client)/Sources/MailPresentation/MacInbox.swift", "MailWindow("),
        Reference("\(client)/Sources/MailPresentation/InboxView.swift", "model.showOlder(page)"),
        Reference("\(core)/src/mailbox-views.ts", "const unifiedFolders ="),
        Reference("\(core)/src/saved-body-search.ts", "function savedBodyTexts"),
        Reference(
          "\(client)/Sources/MailEngine/Queries/MailboxProjection.swift", "struct MailboxProjection"
        ),
        maintained(
          "bulk-selection", "reports one outcome, whose one Undo returns every message and ends it"),
        maintained(
          "saved-body-search",
          "finds Gmail messages by the words of their saved bodies, in list order, until the Inbox closes"
        ),
      ],
      owner: Reference(
        "\(client)/Sources/MailEngine/Queries/SearchCoordinator.swift", "actor SearchCoordinator"),
      scenarios: [
        Scenario(
          test: Reference(queries, "func historyFollowsTheWindowAndProfile("),
          covers: [.windowHistory]),
        Scenario(
          test: Reference(queries, "func historyContinuesPastMissingSegments("),
          covers: [.historyGap]),
        Scenario(
          test: Reference(queries, "func backfillLimitSurvivesAStorageLock("),
          covers: [.limitRecovery]),
        Scenario(
          test: Reference(queries, "func automaticGmailRetriesWaitLongerUntilManualRecovery("),
          covers: [.automaticLimits]),
        Scenario(
          test: Reference(queries, "func backfillWaitSurvivesSuccessfulInboxRefresh("),
          covers: [.backfillLimits]),
        Scenario(
          test: Reference(queries, "func queueWaitSurvivesPartialDrain("), covers: [.queueLimits]),
        Scenario(
          test: Reference(queries, "func queuedWriteExtendsConcurrentBackfillLimit("),
          covers: [.concurrentLimits]),
        Scenario(
          test: Reference(queries, "func pauseDuringWritePreparationDoesNotSpendAnAttempt("),
          covers: [.unsentAttempt]),
        Scenario(
          test: Reference(queries, "func supersededReadKeepsTheNewerInbox("),
          covers: [.supersededRead]),
        Scenario(
          test: Reference(queries, "func cancelledBackfillKeepsTheOpenReader("),
          covers: [.backfillCancellation]),
        Scenario(
          test: Reference(queries, "func refreshPublishesProgressAndClearsRecoveredBackfill("),
          covers: [.refreshRecovery]),
        Scenario(
          test: Reference(queries, "func gmailPauseCannotHideStorageFailure("),
          covers: [.mixedFailures]),
        Scenario(
          test: Reference(queries, "func combinedHistoryCountsOnlyIncompletePasses("),
          covers: [.combinedProgress]),
        Scenario(
          test: Reference(queries, "func partialHistoryKeepsMetadataAndDisclosesCoverage("),
          covers: [.partialCoverage]),
        Scenario(
          test: Reference(queries, "func providerMatchesStaySeparateAndScoped("),
          covers: [.scopedSearch]),
        Scenario(
          test: Reference(
            "\(client)/Tests/MailClientTests/ReadOnOpenTests.swift",
            "func unreadSearchKeepsTheOpenResult("),
          covers: [.openUnreadResult]),
        Scenario(
          test: Reference(queries, "func groupedUndoStaysInItsWindow("), covers: [.groupedUndo]),
        Scenario(
          test: Reference(queries, "func savedSearchConflictsAndPinsStayScoped("),
          covers: [.savedConflicts, .pinnedHistory]),
      ]),
    Workflow(
      inputs: [
        Reference("\(core)/src/freshness.ts", "function createFreshness(")
      ],
      owner: Reference(
        "\(client)/Sources/MailEngine/Background/RefreshCoordinator.swift",
        "class RefreshCoordinator"),
      scenarios: [
        Scenario(
          test: Reference(gmail, "func concurrentWakesAndActionsAfterLastWindowCloses("),
          covers: [.combinedWake, .staleNotification]),
        Scenario(
          test: Reference(send, "func mobileExpiryKeepsTheOriginalDeadlineAndClaim("),
          covers: [.executionExpiry]),
      ]),
    Workflow(
      inputs: [
        Reference("\(core)/src/notifications.ts", "function createNotifications("),
        Reference("\(core)/src/send-reminders.ts", "function followReminderNotifications("),
      ],
      owner: Reference(
        "\(client)/Sources/MailEngine/Background/NotificationPolicy.swift",
        "class NotificationPolicy"),
      scenarios: [
        Scenario(
          test: Reference(sync, "func encryptedNotificationRuleFollowsTheLiveMailbox("),
          covers: [.alertPrivacy]),
        Scenario(
          test: Reference(alerts, "func onlyVisibleUnreadArrivalsExposeOptedInContent("),
          covers: [.alertPrivacy]),
        Scenario(
          test: Reference(alerts, "func badgeWaitsForCountedProfilesAndClearsWhenDisabled("),
          covers: [.badgeCoverage]),
        Scenario(
          test: Reference(alerts, "func reminderOwnershipDeadlinesAndLockedDrafts("),
          covers: [.reminderOwnership]),
      ]),
    Workflow(
      inputs: [
        Reference("\(core)/src/assistance.ts", "function createAssistanceRequest"),
        Reference("\(core)/src/translation.ts", "const createTranslation"),
      ],
      owner: Reference(
        "\(client)/Sources/MailEngine/Assistance/AssistanceSession.swift", "class AssistanceSession"
      ),
      scenarios: [
        Scenario(
          test: Reference(assistance, "func assistanceConsentAndAvailability("),
          covers: [.deviceConsent, .installedTranslation]),
        Scenario(
          test: Reference(assistance, "func assistanceBoundsAndReplyPrivacy("),
          covers: [.localInput]),
        Scenario(
          test: Reference(archive, "func assistanceStaysInTheOpenReader("), covers: [.stalePreview]),
        Scenario(
          test: Reference(assistance, "func assistanceRejectsStaleDraftAndUndo("),
          covers: [.stalePreview, .acceptedEdit]),
        Scenario(
          test: Reference(assistance, "func composerKeepsTheCapturedRangeAcrossRetry("),
          covers: [.capturedRange, .stalePreview, .acceptedEdit]),
        Scenario(
          test: Reference(
            "\(client)/Tests/MailClientTests/DraftDetailTests.swift",
            "func rewriteComparesAppliedLinksAndPreservesOccurrences("),
          covers: [.hiddenDestination]),
        Scenario(
          test: Reference(sync, "func losingAssignmentInvalidatesOldMailAndKeepsWinner("),
          covers: [.deviceConsent]),
      ]),
    Workflow(
      inputs: [
        Reference("\(core)/src/imap-inbox.ts", "function createImapInbox("),
        Reference("\(core)/src/imap-history.ts", "function applyHistoryRead("),
        Reference("\(core)/src/imap-actions.ts", "const imapRoleFolder ="),
        maintained(
          "imap-organize",
          "reuses a durable COPYUID after interrupted deletion instead of copying again"),
        maintained(
          "imap-history",
          "replaces a paused Archive page when a new UIDVALIDITY reuses its UIDs on relaunch"),
        maintained(
          "imap-send",
          "files the copy again after a lost answer or a relaunch, without a second copy or submission"
        ),
        Reference(
          "native/private-inbox/Tests/PrivateInboxTests/ProviderMailboxTests.swift",
          "func swiftMailUsesTheCertificationMailboxes("),
      ],
      owner: Reference("\(client)/Sources/MailEngine/IMAP/IMAPReader.swift", "struct IMAPReader"),
      scenarios: [
        Scenario(
          test: Reference(imap, "func imapResetSearchAndCancellation("),
          covers: [.imapReset, .imapIdle]),
        Scenario(test: Reference(imap, "func imapInterruptedMove("), covers: [.imapMove]),
        Scenario(
          test: Reference(send, "func smtpLostAppendOnlyReconcilesFiling("),
          covers: [.hiddenBcc, .lostAppend]),
        Scenario(
          test: Reference(send, "func smtpUnknownRequiresOneCopy("), covers: [.smtpEvidence]),
        Scenario(
          test: Reference(
            "native/private-inbox/integration/MailboxAdapterTests.swift",
            "func encryptedIMAPRepairAndSMTPFiling("),
          covers: [.passwordRepair, .hiddenBcc, .scopedCommit]),
      ]),
    Workflow(
      inputs: [
        Reference("\(core)/src/graph-reader.ts", "function createGraphReader("),
        Reference("\(core)/src/microsoft-graph.ts", "const graphDelta ="),
        Reference("\(core)/src/graph-history.ts", "const reconciledFolder ="),
        maintained(
          "microsoft-history",
          "keeps a completed Inbox download when another store saves a late history page"),
        maintained(
          "microsoft-organize", "archives once after a lost reply, without moving the message twice"
        ),
        maintained(
          "microsoft-send",
          "never sends a lost answer again and confirms it only once Sent Items holds its copy"),
      ],
      owner: Reference(
        "\(client)/Sources/MailEngine/Graph/GraphReader.swift", "struct GraphReader"),
      scenarios: [
        Scenario(
          test: Reference(graph, "func graphDeltaExpiryAndStalePages("), covers: [.graphCheckpoint]),
        Scenario(
          test: Reference(graph, "func graphLostMoveAndLateSearch("),
          covers: [.graphMove, .graphSearch, .graphFiles]),
        Scenario(
          test: Reference(graph, "func graphBodyCacheAndTransientSearch("),
          covers: [.graphBodyCache]),
        Scenario(
          test: Reference(send, "func graphLostReplyRequiresOneCompleteSentItemsMatch("),
          covers: [.graphHandoff]),
        Scenario(
          test: Reference(send, "func graphLargeAttachmentPreparesOnlyAfterDurableIntent("),
          covers: [.graphPreparation]),
        Scenario(
          test: Reference(
            "native/private-inbox/integration/MailboxAdapterTests.swift",
            "func encryptedGraphMailboxAndInterruptedSend("),
          covers: [.graphHandoff, .scopedCommit]),
      ]),
    Workflow(
      inputs: [
        maintained(
          "inbox-preferences", "carries a density to another device in the same Profile only"),
        maintained(
          "blocked-senders",
          "carries a block and its unblock to another device in the same Profile only"),
      ],
      owner: Reference(
        "\(client)/Sources/MailEngine/Preferences/PreferenceStore.swift", "struct PreferenceStore"),
      scenarios: [
        Scenario(
          test: Reference(sync, "func offlineSettingsKeepBothChoicesAndIsolateProfiles("),
          covers: [.offlineConflict, .profileSettings, .blockedSender])
      ]),
    Workflow(
      inputs: [
        Reference("apps/mobile/src/mark-read.tsx", "function MarkReadSettings("),
        Reference("apps/macos/src/mark-read.tsx", "function MarkReadSettings("),
      ],
      owner: Reference(
        "\(client)/Sources/MailPresentation/MarkReadSettings.swift", "class MarkReadSettings"),
      scenarios: [
        Scenario(
          test: Reference(settings, "func markReadRetriesLocallyAndFollowsTheProfile("),
          covers: [.markReadSettings])
      ]),
    Workflow(
      inputs: ["mobile", "macos"].flatMap { host in
        [
          Reference("apps/\(host)/src/signature-settings.tsx", "function SignatureSettings("),
          Reference("apps/\(host)/src/template-settings.tsx", "function TemplateSettings("),
          Reference("apps/\(host)/src/appearance-settings.tsx", "function AppearanceSettings("),
        ]
      },
      owner: Reference(
        "\(client)/Sources/MailPresentation/WritingSettings.swift", "class WritingSettings"),
      scenarios: [
        Scenario(
          test: Reference(
            sync, "func defaultSenderRequiresTheDisplayedMailboxAndCurrentProfileChoice("),
          covers: [.signatureRevision]),
        Scenario(
          test: Reference(
            "\(client)/Tests/MailClientTests/TemplateStoreTests.swift",
            "func preservesRecipientsAndRejectsStaleOrForeignEdits("), covers: [.templateRecipients]
        ),
        Scenario(
          test: Reference(settings, "func previewLengthRetriesWithoutChangingReading("),
          covers: [.previewRetry]),
      ]),
    Workflow(
      inputs: [
        Reference("packages/localization/catalogs.bundle/en.json", "updatedMinutes_other")
      ],
      owner: Reference(
        "\(client)/Sources/MailPresentation/InterfaceCatalog.swift", "class InterfaceCatalog"),
      scenarios: [
        Scenario(
          test: Reference(settings, "func shippedCatalogAndRegionalFallback("),
          covers: [.languageFallback])
      ]),
    Workflow(
      inputs: [
        Reference("\(core)/src/error-reporting.ts", "function createErrorReporting("),
        maintained(
          "error-reporting",
          "revokes immediately while a capture is in flight and rejects late work across relaunch"),
      ],
      owner: Reference(
        "\(client)/Sources/MailEngine/Preferences/ReportingPolicy.swift", "class ReportingPolicy"),
      scenarios: [
        Scenario(
          test: Reference(settings, "func withdrawalCancelsAndPurgesBeforeReopening("),
          covers: [.withdrawal]),
        Scenario(
          test: Reference(
            "native/private-inbox/Tests/PrivateInboxTests/ErrorReportingTests.swift",
            "func publicNativeProjectionExcludesArbitraryMessagesPathsAndImageNames("),
          covers: [.redaction]),
      ]),
    Workflow(
      inputs: [
        Reference("\(core)/src/product-sync-devices.ts", "function createDeviceTrustProgram("),
        Reference("\(core)/src/product-sync.ts", "function createProductSyncProgram("),
        maintained(
          "device-revocation",
          "keeps a committed activation until this device durably adopts its ring"),
        maintained("product-sync", "converges concurrent additions on the compare-and-set winner"),
      ],
      owner: Reference(
        "\(client)/Sources/MailEngine/PrivateSync/SyncCoordinator.swift", "struct SyncCoordinator"),
      scenarios: [
        Scenario(
          test: Reference(sync, "func authorizedDevicesRecoverAndRotateAcrossRestart("),
          covers: [.authorizedRecovery, .rotationRecovery, .revokedRead])
      ]),
    Workflow(
      inputs: [
        Reference("\(core)/src/mail-profiles.ts", "function createMailProfileProgram"),
        maintained(
          "mail-profiles",
          "moves a connection in one compare-and-set write and keeps it only for that incarnation"),
      ],
      owner: Reference(
        "\(client)/Sources/MailEngine/PrivateSync/ProfileDirectory.swift", "struct ProfileDirectory"
      ),
      scenarios: [
        Scenario(
          test: Reference(sync, "func losingAssignmentInvalidatesOldMailAndKeepsWinner("),
          covers: [.profileAssignment])
      ]),
    Workflow(
      inputs: [
        Reference("apps/macos/src/registration-onboarding.tsx", "function SignedOutPage("),
        Reference("apps/macos/src/registration-onboarding.tsx", "function FirstMailbox("),
      ],
      owner: Reference("apps/apple/macOS/MacSetup.swift", "struct MacSetup: View"),
      scenarios: [
        Scenario(
          test: Reference(sessions, "func freshInstallationReachesSignIn("), covers: [.macSignIn]),
        Scenario(
          test: Reference(sync, "func pendingAppleRefreshRenewsExpiredSignInAndCode("),
          covers: [.macEnrollment]),
        Scenario(test: gmailBeta, covers: [.macConsent]),
      ]),
    Workflow(
      inputs: [
        Reference("\(core)/src/registration-flow.ts", "function createRegistrationFlow("),
        Reference("\(core)/src/registration-native.ts", "function nativeSteps("),
        maintained(
          "registration-flow",
          "composes the vault flow with the shared store through registration, offline restore and sign-out"
        ),
        maintained(
          "registration-flow",
          "links after verifying both identities and opens the account from either provider"),
        maintained(
          "registration-removal-flow",
          "signs out only after unregistering and never before the Recovery Key is backed up"),
      ],
      owner: Reference(
        "\(client)/Sources/MailEngine/Session/SessionCoordinator.swift", "class SessionCoordinator"),
      scenarios: [
        Scenario(test: gmailBeta, covers: [.gmailOfflineRestore]),
        Scenario(
          test: Reference(sessions, "func sessionRestoresWithoutGrantingOrLinkingByAddress("),
          covers: [.identitySeparation]),
        Scenario(
          test: Reference(sessions, "func unansweredDeletionFencesEveryNewCommand("),
          covers: [.removalFence]),
        Scenario(
          test: Reference(sessions, "func googleRedirectBelongsToThisHost("),
          covers: [.redirectBinding]),
      ]),
    Workflow(
      inputs: [
        Reference("\(core)/src/persistent-inbox.ts", "function createPersistentInbox("),
        maintained(
          "persistent-inbox",
          "hides stale mail on failed writes and retries the preserved store after unlock"),
      ],
      owner: Reference(
        "\(client)/Sources/AppleAdapters/AppleAdapters.swift", "struct AppleMailbox:"),
      scenarios: [
        Scenario(
          test: Reference(
            "native/private-inbox/integration/MailboxAdapterTests.swift",
            "@Test @MainActor func swiftAndBridgeShareOneEncryptedMailbox("),
          covers: [.scopedCommit, .lockedStore])
      ]),
    Workflow(
      inputs: [
        Reference("\(core)/src/message-body.ts", "function receivedAttachments("),
        Reference("\(core)/src/gmail-reader.ts", "function createGmailReader("),
        Reference("\(core)/src/gmail-history.ts", "export const foldStep"),
        Reference("\(core)/src/gmail-actions.ts", "export const gmailAction"),
        maintained(
          "gmail-inbox", "opens a cache-only mailbox without using unverified provider access"),
        maintained(
          "gmail-inbox", "lists again after Gmail expires the history, keeping cached mail visible"),
        maintained(
          "gmail-history",
          "resumes an interrupted backfill after relaunch without rewinding or duplicating mail"),
        maintained(
          "gmail-history",
          "rejects a queued move of older mail when Gmail recreates the label under the same name"),
      ],
      owner: Reference("\(client)/Sources/MailEngine/GmailReader.swift", "struct GmailReader:"),
      scenarios: [
        Scenario(test: gmailBeta, covers: [.gmailSearchOpen, .gmailBodyCache]),
        Scenario(
          test: Reference(gmailBeta.path, "func gmailRejectsBodyAfterProfileMove("),
          covers: [.gmailBodyOwner]),
        Scenario(
          test: Reference(gmail, "func expiredHistoryRetainsCacheAndCommitsArrivalsOnce("),
          covers: [.historyExpiry]),
        Scenario(
          test: Reference(gmail, "func interruptedBackfillReopensAtCommittedPageAndFoldsChanges("),
          covers: [.backfillRestart]),
        Scenario(
          test: Reference(gmail, "func lostMoveAndRecreatedLabelKeepLaterActions("),
          covers: [.moveRecovery]),
        Scenario(
          test: Reference(gmail, "func blockedActionResumesTheTailAfterRecovery("),
          covers: [.blockedQueue]),
        Scenario(
          test: Reference(gmail, "func expiredPageKeepsEarlierPassUntilReplacementFinishes("),
          covers: [.pageExpiry]),
      ]),
    Workflow(
      owner: Reference(
        "\(client)/Sources/MailPresentation/ComposerModel.swift", "final class ComposerModel"),
      scenarios: [
        Scenario(test: gmailBeta, covers: [.gmailComposerUndo]),
        Scenario(
          test: Reference(
            composer, "func replyAllAndForwardKeepTheReceivingMailboxAndSeparateCorrespondence("),
          covers: [.composeResponse]),
        Scenario(
          test: Reference(
            composer, "func immediateCloseThenSaveReadsNativeInputAndRefusalKeepsEditing("),
          covers: [.finalEdit]),
        Scenario(
          test: Reference(
            composer, "func sendReadsFinalInputOnlyOnceAndRejectsLateAcknowledgements("),
          covers: [.staleSend]),
        Scenario(
          test: Reference(composer, "func nativeUndoAndPlainPasteStayWithTheFocusedComposer("),
          covers: [.editorUndo]),
      ]),
    Workflow(
      inputs: [
        Reference("\(core)/src/drafts.ts", "function createDrafts("),
        Reference("\(core)/src/draft-sync.ts", "function createDraftSynchronizer("),
        Reference("\(core)/src/recovery-journal.ts", "function createRecoveryJournal("),
        Reference(
          "\(client)/Sources/MailEngine/Composition/DraftSession.swift", "final class DraftSession"),
        maintained(
          "drafts", "recovers only the records an earlier run left, as read when storage opened"),
        maintained(
          "draft-sync", "retries interrupted asset uploads before publishing complete references"),
      ],
      owner: Reference(
        "\(client)/Sources/MailEngine/Composition/DraftRepository.swift",
        "final class DraftRepository"),
      scenarios: [
        Scenario(
          test: Reference(
            "native/private-inbox/integration/DraftRepositoryTests.swift",
            "func draftsSurviveInterruptionAndCompetingDevices("),
          covers: [.draftRecovery, .assetRecovery, .draftConflict]),
        Scenario(
          test: Reference(
            drafts, "func semanticSaveRebasesOverDeliveryAndPreservesCompetingEditors("),
          covers: [.deliveryRetention]),
        Scenario(
          test: Reference(drafts, "func lostDraftReplyAndDeleteRaceKeepTheEditAndVersionFloor("),
          covers: [.draftReplay]),
      ]),
    Workflow(
      inputs: [
        Reference("\(core)/src/inbox-store.ts", "const retainedViews ="),
        maintained(
          "gmail-views",
          "protects concurrent window views and releases only the closing window lease"),
      ],
      owner: Reference("\(client)/Sources/MailEngine/MailboxWorker.swift", "func trimViews("),
      scenarios: [
        Scenario(
          test: Reference(
            "\(client)/Tests/MailClientTests/FolderViewTests.swift",
            "func gmailKeepsTheLabelInTheOtherWindow("), covers: [.gmailWindowViews]),
        Scenario(
          test: Reference(
            "\(client)/Tests/MailClientTests/FolderViewTests.swift",
            "func microsoftKeepsTheFolderInTheOtherWindow("), covers: [.graphWindowViews]),
      ]),
    Workflow(
      inputs: [
        Reference("\(core)/src/inbox-store.ts", "function createInboxStore("),
        Reference("\(core)/src/testing/gmail-mailbox.ts", "function createSyntheticGmail("),
        Reference("\(core)/scripts/replay-archive.ts", "archive-v1.json"),
        Reference("\(client)/Tests/Fixtures/archive-v1.json", "pilot-archive-v1"),
        maintained(
          "gmail-organize",
          "shows each change at once, keeps it through an outage and relaunch, and applies Gmail label semantics"
        ),
      ],
      owner: Reference(
        "\(client)/Sources/MailEngine/MailboxWorker.swift", "public actor MailboxWorker"),
      scenarios: [
        Scenario(
          test: Reference(archive, "@Test(.hangLimit) func archiveAcrossRestart("),
          covers: [.restart, .singleEffect]),
        Scenario(test: gmailBeta, covers: [.encryptedQueue]),
        Scenario(
          test: Reference(
            archive, "func recreatedTargetAndReplacementOwnersCannotConsumePendingWork("),
          covers: [.actionIsolation]),
        Scenario(
          test: Reference(archive, "func pendingUndoKeepsTheRefreshedInboxRow("),
          covers: [.pendingUndo]),
        Scenario(
          test: maintained(
            "gmail-history",
            "moves older mail between saved labels when a paused backfill resumes after relaunch"),
          covers: [.labelRecovery]),
      ]),
    Workflow(
      owner: Reference(
        "\(client)/Sources/MailPresentation/MailPresentation.swift", "final class InboxModel"),
      scenarios: [
        Scenario(
          test: Reference(
            archive,
            "@Test(.hangLimit) @MainActor\n  func windowsShareMailButNotSelection("),
          covers: [.scopedSelection])
      ]),
    Workflow(
      inputs: [
        Reference("\(core)/src/mime.ts", "function parseMime("),
        Reference("\(core)/src/message-body.ts", "function inlineImageParts("),
        Reference("\(core)/src/inline-images.ts", "const inlineImageLimits"),
        Reference("\(core)/src/attachment-downloads.ts", "function createAttachmentDownloads"),
        maintained("mime", "keeps every leaf byte through the one-byte-per-character view"),
      ],
      owner: Reference(
        "\(client)/Sources/MailEngine/Reader/MessageReader.swift", "actor MessageReader"),
      scenarios: [
        Scenario(
          test: Reference(mime, "func originalBytesAndMIMELimits("), covers: [.originalBytes]),
        Scenario(
          test: Reference(mime, "func repeatedHeadersLegacyTextAndSelectiveCalendar("),
          covers: [.repeatedHeaders]),
        Scenario(
          test: Reference(mime, "func inlineImagesFollowOnlyTheSelectedBranch("),
          covers: [.scopedCID]),
        Scenario(
          test: Reference(mime, "func explicitDownloadRechecksSourceAndNeverPublishesRawMIME("),
          covers: [.attachmentRead]),
        Scenario(
          test: Reference(mime, "func consentAndCancellationBelongToOneOpenMessage("),
          covers: [.remoteConsent, .remoteWithdrawal]),
      ]),
    Workflow(
      inputs: [
        Reference("\(core)/src/html-sanitizer.ts", "function sanitizeHtml("),
        maintained(
          "rich-reader",
          "admits only passive markup, app colors, vetted links and non-loading placeholders"),
      ],
      owner: Reference("\(client)/Sources/MailContent/MailContent.swift", "func readerBody("),
      scenarios: [
        Scenario(
          test: Reference(reader, "@Test func cachedReaderKeepsDestinationsOutsideTheDocument("),
          covers: [.passiveDocument]),
        Scenario(
          test: Reference(
            reader, "@Test func unsupportedOrExcessiveHTMLDiscardsTheWholePresentation("),
          covers: [.plainFallback]),
        Scenario(
          test: maintained(
            "remote-content",
            "loads nothing until a presentation authorizes it, then shows validated bytes from the cache"
          ),
          covers: [.remoteConsent]),
      ]),
    Workflow(
      inputs: [
        Reference("\(core)/src/outbox.ts", "function createOutbox("),
        Reference("\(core)/src/outgoing-message.ts", "function outgoingMessage("),
        Reference("\(client)/Sources/MailContent/OutgoingMessage.swift", "func freezeMessage("),
        Reference(
          "\(client)/Sources/MailEngine/Delivery/DeliveryReconciler.swift",
          "struct DeliveryReconciler"),
        Reference(
          "native/private-inbox/Sources/PrivateInbox/DeliveryExecution.swift",
          "class DeliveryExecution"),
        maintained(
          "outbox",
          "keeps a message queued while its claim is unreachable or uncertain, then sends it once"),
        maintained(
          "outbox-recovery",
          "retains unknown for conflicting Sent evidence and a failed check, without resubmission"),
      ],
      owner: Reference(
        "\(client)/Sources/MailEngine/Delivery/OutboxProcessor.swift", "final class OutboxProcessor"
      ),
      scenarios: [
        Scenario(
          test: Reference(
            "\(client)/Tests/MailClientTests/SendTests.swift", "func gmailHandoffAcrossRestart("),
          covers: [.syntheticHandoff]),
        Scenario(
          test: Reference(
            "\(client)/Tests/MailClientTests/SendTests.swift",
            "func atomicAdmissionAndUndoKeepTheVerifiedDraft("),
          covers: [.atomicAdmission]),
        Scenario(
          test: Reference(
            "\(client)/Tests/MailClientTests/SendTests.swift",
            "func interruptedHandoffOnlyChecksSent("),
          covers: [.noResubmission]),
        Scenario(
          test: Reference(
            "\(client)/Tests/MailClientTests/SendTests.swift", "func knownAnswerRetriesOnlyStorage("
          ),
          covers: [.answerRetention]),
        Scenario(
          test: Reference(
            "native/private-inbox/integration/DraftRepositoryTests.swift",
            "func encryptedOutboxFencesExpiryAndRevocationDuringRenewal("),
          covers: [.sendAuthorization]),
        Scenario(test: gmailBeta, covers: [.gmailClaimRestart, .gmailDelivery, .gmailSentReceipt]),
        // Retained by both maintained hosts until Swift delivery and rollback are qualified.
        Scenario(
          test: maintained(
            "outbox-authorization",
            "stops delivery when native device removal is reported through Registration during held verification"
          ),
          covers: [.sendAuthorization]),
        Scenario(
          test: Reference(
            "\(core)/test/outbox-recovery.test.ts",
            "'sends a message the app stopped $point once across relaunches'"),
          covers: [.noResubmission]),
      ]),
  ]

  // The fallback hosts' side of the ledger. #4295 removes this list and both legacyHost tests
  // with the hosts. The pilot's owners and protected outcomes stay.
  private let legacyInputs =
    [
      Reference("apps/mobile/src/mail-link.tsx", "function OpenedMailLinks("),
      Reference("apps/mobile/src/scene-place.ts", "function useScenePlace("),
      Reference("apps/mobile/src/command-palette.tsx", "function PaletteHint("),
      Reference("apps/mobile/src/invitation.tsx", "function InvitationCard("),
      Reference("apps/macos/src/invitation.tsx", "function InvitationCard("),
      Reference("apps/mobile/src/message-print.tsx", "function useOffersPrint("),
      Reference("apps/macos/src/message-print.tsx", "function useOffersPrint("),
      Reference("apps/mobile/src/sync-status.tsx", "const syncStatusOf ="),
      Reference("apps/macos/src/sync-status.tsx", "const syncStatusOf ="),
      Reference("apps/mobile/src/mailbox-folders.tsx", "function useSearchedHistory("),
      Reference("apps/macos/src/mailbox-folders.tsx", "function useSearchedHistory("),
      Reference("apps/mobile/src/delivery.ts", "hold(true)"),
      Reference("apps/macos/src/freshness.ts", "freshness.keepAlive("),
      Reference("apps/mobile/src/scene-place.ts", "function useKeptPlace("),
      Reference("apps/macos/src/inbox.tsx", "export type Selection"),
      Reference("apps/mobile/src/message-body.tsx", "<WebView"),
      Reference("apps/macos/src/message-body.tsx", "<WebView"),
      Reference(registration, "PrivateInboxStore.applicationStore()"),
      Reference("\(bridge)/UnwiredPushWakes.swift", "PushWakes.shared"),
      Reference("\(bridge)/UnwiredNotifications.swift", "func scheduleReminderNotifications("),
      Reference("\(bridge)/UnwiredAssistance.swift", "LocalMailModels.generate"),
      Reference("native/localization/UnwiredLanguagePreferences.m", "interfaceLanguage"),
      Reference(registration, "func signInIdentity("), Reference(registration, "func call("),
      Reference("\(bridge)/UnwiredPrivateInbox.swift", "PrivateInboxStore.applicationStore()"),
      Reference(registration, "func openMailbox("),
      Reference(registration, "func commitMailbox("),
      Reference(registration, "func gmailRequest("), Reference(registration, "func gmailModify("),
      Reference(registration, "func imapMessage("),
      Reference(registration, "func saveAttachment("),
      Reference(registration, "func fetchRemoteContent("),
    ]
    + ["mobile", "macos"].flatMap { host in
      [
        Reference("apps/\(host)/src/account-settings.tsx", "function AccountSettings("),
        Reference("apps/\(host)/src/composer.tsx", "function Composer("),
        Reference("apps/\(host)/src/evaluation-composer.tsx", "function DraftComposer("),
        Reference(
          "apps/\(host)/src/mail-assistance-lifetime.ts", "function useMailAssistanceLifetime"),
        Reference("apps/\(host)/src/profile-settings.tsx", "function MailProfilesSettings("),
        Reference(
          "apps/\(host)/test/send.test.tsx",
          "it('sends from the composer after the Undo Send Window, and Undo returns the Draft to edit'"
        ),
      ]
    }

  private let root = URL(filePath: #filePath).deletingLastPathComponent()
    .appending(path: "../../../..").standardizedFileURL

  @Test func pilotRetirement() throws {
    var covered = Set<Outcome>()
    for workflow in pilot {
      for reference in workflow.inputs + [workflow.owner] {
        #expect(try reference.exists(in: root), "Missing \(reference.path) · \(reference.marker)")
      }
      for scenario in workflow.scenarios {
        if try scenario.test.exists(in: root) {
          covered.formUnion(scenario.covers)
        } else {
          Issue.record("Missing scenario \(scenario.test.path) · \(scenario.test.marker)")
        }
      }
    }
    let missing = Set(Outcome.allCases).subtracting(covered)
    #expect(missing.isEmpty, "Uncovered pilot outcomes: \(missing.map(\.rawValue).sorted())")
  }

  @Test func legacyHostInputs() throws {
    let fixtures = try JSONDecoder().decode(
      [String: [String]].self,
      from: Data(contentsOf: root.appending(path: "scripts/mock-mail-scenarios.json")))
    for list in ["build", "nativeJourney"] {
      #expect(fixtures[list]?.contains("open-read-relaunch") == true)
    }

    for reference in legacyInputs {
      #expect(try reference.exists(in: root), "Missing \(reference.path) · \(reference.marker)")
    }
  }

  @Test(arguments: ["mobile", "macos"])
  func legacyHostBuild(host: String) throws {
    struct Manifest: Decodable {
      let scripts, dependencies: [String: String]
    }
    let app = root.appending(path: "apps/\(host)")
    let manifest = try JSONDecoder().decode(
      Manifest.self, from: Data(contentsOf: app.appending(path: "package.json")))
    #expect(manifest.scripts["native:build"]?.contains("scripts/build-native.zsh") == true)
    #expect(
      FileManager.default.fileExists(atPath: app.appending(path: "scripts/build-native.zsh").path))

    // The composer still needs WebView even if the reader moves first.
    let webView = "react-native-webview"
    #expect(manifest.dependencies[webView] != nil)
    let consumers = ["message-body", "evaluation-composer"]
    let live = try consumers.filter {
      try Reference("src/\($0).tsx", "from '\(webView)'").exists(in: app)
    }
    #expect(!live.isEmpty, "Stale \(webView) dependency in \(host)")
  }
#endif
