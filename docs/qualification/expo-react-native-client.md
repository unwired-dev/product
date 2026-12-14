# Expo and React Native platform qualification

**Release qualification is incomplete.** Follow the [required release checks](../agents/native-validation.md#required-release-checks)
for [#623](https://github.com/unwired-dev/product/issues/623) and the
[launch requirements](../product/power-user-launch.md) for [#855](https://github.com/unwired-dev/product/issues/855).
A pass applies only to the revision, environment and boundary exercised.
Unrun or waived checks are not passes.

## Evidence by boundary

The [dated run log through 14 December 2026](https://github.com/unwired-dev/product/blob/420990da93c9261fb480783835b9135941f4dffc/docs/qualification/expo-react-native-client.md)
retains commands, revisions, measurements, failures, reruns and outstanding
checks. Its bootstrap versions and early dependency probes are historical.

- **Packaged clients:** [mobile bootstrap](https://github.com/unwired-dev/product/blob/420990da93c9261fb480783835b9135941f4dffc/docs/qualification/expo-react-native-client.md#mobile-bootstrap-evidence--2026-09-28),
  [Mac journeys](https://github.com/unwired-dev/product/blob/420990da93c9261fb480783835b9135941f4dffc/docs/qualification/expo-react-native-client.md#signed-mac-mock-mail-session-journeys-2026-10-03)
  and [native journeys](../native-journeys.md). Mock Mail Sessions exercise the
  hosts, not real provider access. Verify keyboard, accessibility, relaunch,
  mobile layout changes and Mac window lifecycle on release candidates.
- **Storage and identity:** [storage checks](../private-inbox-storage.md#verification)
  and [recovery runs](https://github.com/unwired-dev/product/blob/420990da93c9261fb480783835b9135941f4dffc/docs/qualification/expo-react-native-client.md#recovery-key-evidence-2026-10-04).
  Signed Mac history tests use encrypted storage with controlled responses;
  they do not prove live mail, UI or physical-device protection and restore.
- **Provider coverage:** [Gmail](../gmail-inbox.md#protected-gmail-qualification),
  [IMAP and SMTP](../imap-mailboxes.md#certification-status) and
  [Microsoft](../microsoft-mail.md#certification-status). Apply the precise
  [ADR 0069 acceptances and waivers](../adr/0069-expand-the-apple-launch-to-power-user-mail.md).
- **Physical devices and distribution:** [performance](../agents/native-validation.md#performance-qualification),
  [assistance](../assistance-qualification.md) and [distribution](../testflight.md)
  require separate evidence. Simulator runs and bundle checks are not substitutes.

## Updating evidence

When qualification changes, update the affected boundary with the date, revision,
host, result, remaining limits and a durable link to the full run. Keep routine
reruns in the issue or PR. Preserve failures and deferrals until a comparable
rerun or an explicit owner decision resolves them.
