# Unwired Mail documentation

Start with the [Apple launch requirements](product/power-user-launch.md) for what
we plan to ship, the guides below for current behavior and limitations, and
[GitHub issues](https://github.com/unwired-dev/product/issues) for delivery status.
Use the [glossary](../GLOSSARY.md) for terms and product rules.

## Build and validate

- [Local setup](../README.md#local-development) · [Worktrees](worktrees.md) · [Expo on iPhone and iPad](expo-client.md) · [React Native macOS](macos-client.md)
- [Architecture and Swift migration](architecture/README.md) · [Legacy host removal](legacy-host-removal.md) · [Decision records](adr/README.md) · [Agent workflow](../AGENTS.md)
- [Testing policy](agents/testing.md) · [Swift](agents/swift.md) and [SwiftUI conventions](agents/swiftui.md) · [Mock Mail Sessions](mock-mail-sessions.md) · [Native journeys](native-journeys.md) · [Visual reports](visual-report.md)
- [Release checks](agents/native-validation.md#required-release-checks) · [Qualification evidence](qualification/expo-react-native-client.md) · [Gmail test accounts](gmail-provider-test-tenant.md)
- [TestFlight](testflight.md) · [Swift client rollout](swift-rollout.md) · [Convex deployments](convex-deploy.md) · [Telemetry](telemetry.md)

## Feature guides

- **Identity:** [Google](google-registration.md), [Apple](apple-registration.md), [linked sign-in](linked-sign-in.md), [sign-out and deletion](account-removal.md)
- **Privacy:** [Profiles, local storage and credentials](private-inbox-storage.md), [Private Sync and recovery](private-product-sync.md)
- **Providers:** [Gmail](gmail-inbox.md), [Microsoft Graph](microsoft-mail.md), [IMAP and SMTP](imap-mailboxes.md)
- **Writing:** [Drafts and composer](drafts.md), [editor evaluation](draft-editor-evaluation.md), [Outbox](outbox.md)
- **Inbox:** [notifications](new-mail-notifications.md), [invitation responses](invitation-responses.md), [Google Calendar](google-calendar.md), [unsubscribe](unsubscribe.md), [Command Palette](command-palette.md)
- **Language:** [interface localization](localization.md), [message translation](message-translation.md)
- **On-device assistance:** [summaries](message-summaries.md), [writing and replies](draft-assistance.md), [hardware qualification](assistance-qualification.md)

## Product decisions and release records

- [Design](../DESIGN.md) · [Approved screen changes](product/mail-design-review.md) · [Motion](product/interaction-motion.md) · [iPhone Duo](product/iphone-duo.md)
- [System integration and legal readiness](product/apple-system-and-legal-readiness.md) · [App Privacy proposal](app-privacy.md) · [Encryption annex](compliance/encryption-annex.md) · [Archive review](compliance/archive-review-2026-11-15.md)
- Planned: [Catch Up](catch-up.md) and [Private Cloud Mail Assistance](product/private-cloud-mail-assistance.md)
- Post-launch: [mail capabilities](product/mail-capability-expansion.md), [Mail Commitments](product/mail-commitments.md) and [External Agent access](product/agent-access.md)

The [browser client and extension](https://github.com/unwired-dev/product/blob/420990da93c9261fb480783835b9135941f4dffc/docs/browser-client-evaluation.md)
and [standalone provider assistant](https://github.com/unwired-dev/product/blob/420990da93c9261fb480783835b9135941f4dffc/docs/provider-assistant-evaluation.md)
evaluations concluded against proceeding under the existing privacy model.
