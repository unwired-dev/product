# Secure transport and mail engines

- [ADR 0017: Require secure mail transport](#adr-0017-require-secure-mail-transport)
- [ADR 0028: Restore the TLS 1.2 minimum](#adr-0028-restore-the-tls-12-minimum)
- [ADR 0026: Allow legacy TLS versions](#adr-0026-allow-legacy-tls-versions)
- [ADR 0027: Use a qualified third-party mail protocol engine](#adr-0027-use-a-qualified-third-party-mail-protocol-engine)
- [ADR 0047: Stage mail-engine adoption before provider certification](#adr-0047-stage-mail-engine-adoption-before-provider-certification)

## ADR 0017: Require secure mail transport

Require TLS 1.2 or newer before authentication for IMAP, SMTP and POP3.
Prefer implicit TLS. For STARTTLS, require the protocol's positive upgrade
response and a successful TLS negotiation before sending credentials. EWS
requires HTTPS with the same minimum. Fail closed on chain or hostname errors
except for the one [ADR 0077](0077-remove-friction-that-privacy-does-not-require.md) exception: a person may accept an exact
certificate pin after a fingerprint warning for a manually entered IMAP or
SMTP endpoint. A changed certificate must not silently replace that pin.

Allow on-device [RFC 6186](https://www.rfc-editor.org/rfc/rfc6186.html) discovery
or the [reviewed catalog](../imap-mailboxes.md#catalogued-providers), with
endpoint review and manual configuration. Never upload discovery inputs to
the product backend. Sync reviewed, non-secret definitions only through
encrypted Product Sync. Failed transport, authorization or Product Account
session checks prevent Keychain persistence. This trades legacy compatibility
for credential and mail protection ([RFC 8314](https://www.rfc-editor.org/rfc/rfc8314.html)).

## ADR 0028: Restore the TLS 1.2 minimum

Restore [ADR 0017](#adr-0017-require-secure-mail-transport) and supersede [ADR 0026](#adr-0026-allow-legacy-tls-versions). Explicitly configure the
TLS 1.2 floor on every implicit TLS, STARTTLS, IDLE and auxiliary connection,
even when it is the engine default. The narrow pin exception in [ADR 0077](0077-remove-friction-that-privacy-does-not-require.md)
never allows deprecated versions ([RFC 8996](https://www.rfc-editor.org/rfc/rfc8996.html)).

## ADR 0026: Allow legacy TLS versions

**Superseded by [ADR 0028](#adr-0028-restore-the-tls-12-minimum).** The temporary compatibility allowance for
TLS 1.0 and 1.1 no longer applies.

## ADR 0027: Use a qualified third-party mail protocol engine

Use a qualified third-party IMAP/SMTP engine, not a second handwritten wire
stack. Keep protocol framing, authentication and connection lifecycle behind
the adapter. The product owns durable synchronization, identities, storage,
roles, capabilities, retries, privacy and reconciliation. The original Swift
implementation and its executable fixtures retired with the prototype. See
[ADR 0067](0067-keep-native-code-to-a-minimal-vault.md) for the maintained adapter, not the old dependency pin.

### Engine qualification

Use the [original engine contract](https://github.com/unwired-dev/product/blob/420990da93c9261fb480783835b9135941f4dffc/docs/adr/0027-qualified-third-party-mail-protocol-engine.md#acceptance-gates)
for the detailed failure matrix, not the retired Swift test commands. For the
maintained hosts, [ADR 0069](0069-expand-the-apple-launch-to-power-user-mail.md)
replaces Fastmail with Seznam Email alongside iCloud Mail and the controlled
server. It defines which checks still gate release. Apply the manual endpoint
pin exception in [ADR 0077](0077-remove-friction-that-privacy-does-not-require.md).

- Verify password and XOAUTH2 success, challenge and rejection. Check TLS before
  authentication on setup and IDLE recovery, including failed or downgraded
  STARTTLS, certificate and hostname failures. Never log credentials, mailbox
  identifiers or message content, including through protocol traces.
- Overlap IMAP and SMTP sessions for independent accounts. Prove cancellation,
  reconnect, role discovery without name inference, permitted role creation,
  newest-50 availability, paged backfill, selected body reads, body-only search
  and supported MIME encodings, alternatives, attachments and inline content.
- Scope every identity to the connection, mailbox, UIDVALIDITY and UID. Reject
  foreign or mixed batches before dispatch. Compare complete overlapping pages
  and reconcile UIDVALIDITY changes. Exercise read state, spam and reduced
  capabilities. Move, archive and trash need MOVE or targeted UIDPLUS removal
  and verified source-to-destination mappings. Never guess a missing COPYUID.
- Preserve tagged IMAP errors and distinguish retryable, permanent and unknown
  outcomes. Test SMTP rejection and transport loss at every submission phase.
  Loss of the final response invalidates the channel and cannot trigger automatic
  resubmission. Reestablish TLS and authorization on a fresh connection.
- After acceptance, retry only failed Sent filing. Append the exact accepted
  bytes to the discovered Sent role and verify APPENDUID. Never send again
  merely to repair a missing copy.

### Synchronization budget

The deterministic synchronization fixture contains one mailbox with 10,000 messages whose metadata averages 2 KiB, plus separate no-change and 100-message-change runs after a completed backfill. The server applies a fixed 100 ms round-trip delay and 20 Mbit/s transfer limit. At the 95th percentile over 20 release-build runs on the [nominated reference device](local-mail.md#reference-hardware-amendment-2026-10-21), Initial Mailbox Availability must complete within 5 seconds, no-change and 100-message reconciliation within 10 seconds, and complete metadata backfill within 5 minutes. Incremental reconciliation may use at most 20 IMAP command round trips and download 5 MiB; complete backfill pages may contain at most 500 messages and use at most two fetch or search round trips per page plus ten setup and capability round trips. Synchronization may add at most 100 MiB of peak resident memory and must retain ADR-0018's 100 ms main-thread-stall cap. The original iCloud Mail and Fastmail spikes use the same message counts and must meet the request, download, page-size, memory, and main-thread limits; their provider/network latency is recorded separately from the deterministic wall-clock thresholds.

## ADR 0047: Stage mail-engine adoption before provider certification

Dependency adoption and release certification are separate. Require deterministic
contract tests for each exact pin or adapter change. Release builds must keep
the integration disabled until the exact pin has the required provider
certification on the actual hosts. Apply only the explicit waivers in
[ADR 0069](0069-expand-the-apple-launch-to-power-user-mail.md). Limit compatibility
claims to the certified combinations.

The prototype needed reliable COPYUID mappings and distinct rejected versus
ambiguous SMTP outcomes to avoid data loss and duplicate delivery. Its
[SwiftMail 1.11.0 evidence](https://github.com/unwired-dev/product/issues/280)
for iCloud Mail and Fastmail does not certify another build, pin or provider.
