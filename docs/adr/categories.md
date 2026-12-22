# Classification, categories and learning

- [ADR 0024: Allow multiple Categories per message](#adr-0024-allow-multiple-categories-per-message)
- [ADR 0007: Classification engine interface](#adr-0007-classification-engine-interface)
- [ADR 0049: Synchronize category policy and learning generation](#adr-0049-synchronize-category-policy-and-learning-generation)

## ADR 0024: Allow multiple Categories per message

A message may belong to multiple Categories so one classification can appear in several Category-backed Mail Views and users can edit membership through a message-level multiselect control. System Categorization may assign every confidently matching purpose Category while People remains a fallback; user additions and removals create positive and negative future-only learning signals. Concurrent membership changes merge per Category, with user actions beating system actions and concurrent user removal beating addition. After that merge, the client removes only system-generated People membership whenever any purpose-specific system membership remains; an explicit user-added People membership is retained. Legacy single-category records migrate idempotently to compatible one-member sets in a new Product Sync namespace. Activating that namespace requires a synchronized minimum-client generation: old clients reject it and stop category writes, while updated clients retain legacy records until every trusted device acknowledges the generation or is revoked; only then may they retire legacy records. This fence prevents a mixed-version client from decoding or overwriting a multi-category set as one scalar assignment.

The collection implementation keeps the deployed `system:invoices` and `system:promotions`
identifiers so synchronized assignments and preferences remain stable while their display names become
Orders and Newsletters & Promotions. Multi-membership assignments, per-Category learning signals,
and Custom Category definitions use separate versioned Product Sync namespaces. Legacy assignment
payloads decode as one-member sets, and the legacy single Custom Category receives a default symbol
and color before being dual-written into the collection namespace. Classification remains
device-local, and every assignment, learning signal, and Custom Category value remains inside an
end-to-end encrypted payload. Assignment identifiers expose only an HMAC, under the account's key,
of the Mailbox Connection and Stable Provider Message Identity, learning-signal identifiers expose
only an HMAC of the Category-and-sender identity, and Custom Category identifiers expose the
Category ID in reversible base64url form. The Apple Product Sync client owns enforcement of the minimum-client
generation fence and legacy dual-write lifecycle; the TypeScript backend stores and compares only
opaque encrypted records and
generation acknowledgements.

### Amendment — 2026-12-22: the first synchronized format needs no fence

Memberships first synchronize as one `mailbox-message-categories.` record per message, a record
type that no released app reads or writes. The retired prototype was the only writer of
single-category records, and its data was cleared. There is therefore no older client that could
collapse a Category set and nothing to migrate, so this format ships without the minimum-client
generation described above. This was decided by the owner on
[#4469](https://github.com/unwired-dev/product/issues/4469#issuecomment-7939645680).

A later format that a released client would misread or overwrite must add that fence before any
client writes it. Until then, a client that meets a Category it does not know treats the record as
unreadable and never replaces it.

End-to-end encryption and what the server can see do not change. Memberships, corrections and
message identities stay inside the sealed payload, and identifiers stay opaque. They are an
HMAC under the account's key rather than the SHA-256 digest this ADR first specified, so Convex
cannot test a guessed message identity.

## ADR 0007: Classification engine interface

Future Learning Signals are independently keyed and merged for each normalized sender and Category. A new positive or negative signal for Orders therefore cannot replace the current signal for Newsletters & Promotions from the same sender.

When concurrent User Overrides add and remove the same membership, the associated Future Learning Signal follows the same causal remove-wins result; devices resolve the membership and sender-and-Category signal together before publishing either outcome.

The Apple client will place email categorization behind a local Classification Engine interface rather than binding product logic directly to one Apple on-device AI API. Apple on-device AI is the preferred implementation, but the interface allows rule-based, platform-version-specific, or local model fallbacks while preserving the same output contract and keeping category immutability outside the classifier.

The first implementation is a deterministic local rule-based engine. Provider metadata sync sends available subject, snippet, and selected headers as Minimized Classification Input. The engine explicitly requests body text when metadata is insufficient; only then may the categorization service read an existing entry from the **Bounded Encrypted Body Cache**. Categorization never fetches a missing body from any provider, and classification or learning-signal load failures leave the message in Uncategorized State. Historical messages bypass the engine unless the user explicitly selects a bounded date range, using received timestamps for received messages and sent timestamps for sent messages, and already categorized messages always bypass it.

Assigned Message Category memberships are encrypted on device and written to Product Sync using an opaque payload identifier derived from the Mailbox Connection and Stable Provider Message Identity. A synced membership is loaded before local classification so a local System Categorization cannot replace an existing System Categorization from another trusted device. User Override precedence and concurrent User Override conflict rules remain active. The Apple client's typed Product Sync record-family boundary owns bounded exact-read batching and concurrency, key access, associated-data binding, encryption, conditional-write orchestration, and retry limits for these records. It hands only opaque ciphertext, identifiers, and write preconditions to the TypeScript Product Sync service, which stores the ciphertext and applies the conditional writes without inspecting categories or plaintext. The categorization domain continues to derive the compatible opaque identifier, validate the complete decoded Stable Provider Message Identity, apply the Category Conflict Rule, and map sustained contention to its domain error.

A batch membership read omits an individual record that fails decryption, decoding, or identifier binding while returning the remaining valid records. A single-record read stays strict and surfaces the failure. Consequently, a corrupt membership leaves its message in Uncategorized State during a batch read instead of failing categorization for the entire batch; every returned record still passes identifier binding and identity validation.

A user may add or remove any Message Category membership, including on Uncategorized historical mail. The encrypted membership records each Category's User Override state and, for received messages only, carries a Future Learning Signal derived from the message's From address; sent-message overrides never create a Future Learning Signal. The signal uses the later of the user-action time and the overridden message's provider timestamp as its lower bound, while a separate unclamped user-action timestamp orders repeated overrides for both the message and its sender. Trusted devices may use that signal when categorizing Uncategorized messages received later from the same sender, but System Categorization never applies it to messages received before the override or to messages that already have that Category. Future Learning Signal synchronization supplies normalized sender-and-Category logical identities to the typed keyed Product Sync record-family boundary. The boundary derives the deployed sender-address HMAC under the current and retained legacy account keys, deduplicates overlapping exact lookups, owns bounded read concurrency, associated-data binding, encryption, and conditional-write retries, and mirrors only legacy-key records that already exist. Categorization validates the decrypted sender-and-Category identity and continues to own newest-override ordering, lower-bound preservation, generation checks, and merge decisions. This retains existing opaque identifiers, ciphertext payloads, and backend data without a migration while keeping raw account-key bytes out of categorization code. Clients derive identifiers only for senders and Categories in the current eligible message batch and fetch those exact payloads in bounded requests, so they neither expose sender addresses, scan unrelated sender signals or per-message memberships, nor grow one unbounded index document. Reapplying the same Category membership preserves its original learning-signal lower bound regardless of trusted-device write order; changing membership establishes a new lower bound. User Override state and learning data remain inside end-to-end encrypted payloads; the backend continues to store only opaque ciphertext and identifiers.

The Category Conflict Rule is enforced on trusted devices after decrypting competing membership sets. Atomic create-if-absent writes keep the first System Categorization for the same Category when devices classify the same message before sync converges. A User Override replaces a System Categorization for that Category regardless of arrival order. Concurrent changes to different Categories merge. When a conditional write reveals competing User Overrides for the same Category, concurrent removal wins over addition; otherwise every device converges on the first stored user action instead of falling back to last-write-wins. A later user action that begins after observing the prior override can still replace it and is ordered by its user-action timestamp. The backend participates only through opaque conditional writes and cannot inspect assignment sources, timestamps, or categories.

## ADR 0049: Synchronize category policy and learning generation

### Context

Category controls must behave consistently across trusted devices while keeping category names,
configuration, and learning state opaque to the backend. Disabling automatic categorization or a
single category must affect future work without deleting existing message assignments. Resetting
learned senders must also prevent a classification already in flight, or a stale background cache,
from restoring an older learning result.

Historical categorization can be expensive, so Settings must bound each run to an explicit provider
connection, mailbox collection, date range, and optional set of category targets.

### Decision

Store one encrypted, Mail Profile-scoped category-configuration record alongside the existing
encrypted Custom Category records. The configuration contains the global automatic-categorization
switch, disabled System Category identifiers, and a monotonic learning generation with its most
recent reset time. The Default Profile retains the deployed Product Account record scope; other
Profiles use their opaque Profile scope.

Classification reads the configuration before it starts, excludes disabled categories and learning
signals older than the reset time, and verifies the captured learning generation before persisting an
automatic result. Background categorization caches the encrypted configuration snapshot with the
categories and learning signals, and a configuration update invalidates that cache.

Historical categorization accepts the bounded scope through the provider-neutral mailbox capability.
Providers filter the locally observed messages to that scope before classification. Cancellation
stops future work but does not roll back assignments already persisted.

### Consequences

- Policy changes synchronize end to end without exposing plaintext category configuration to Convex.
- Turning categorization or a category off affects future assignments while preserving existing
  Message Categories.
- A learning reset fences stale and in-flight work without deleting category definitions.
- Mailbox providers that do not advertise historical categorization expose no historical controls.
- The configuration record can evolve independently from Custom Category definitions, while both
  retain the same Mail Profile ownership boundary.
