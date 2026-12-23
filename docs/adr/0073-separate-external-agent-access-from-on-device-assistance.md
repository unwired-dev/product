---
status: accepted
---

# Separate External Agent access from On-Device Mail Assistance

## Private Cloud Mail Assistance amendment — 2026-10-28

[ADR 0075](assistance.md#adr-0075-prefer-private-cloud-compute-for-separately-authorized-mail-assistance)
qualifies the built-in assistance privacy boundary below with separately opted-in
PCC. The existing on-device mode retains its contract. External Agent consent,
permissions and milestone remain separate and unchanged; neither opt-in
authorizes the other.

## Agent sending amendment — 2026-12-22

**Accepted by the product owner on 2026-12-23.** Nothing here is implemented yet.

An External Agent may send the Drafts it created, after the person grants its Agent
Connection a separate send permission. This is the future sending contract that the
[Decision](#decision) below asks for. It replaces that section's statement
that sending remains an action the person performs, for granted connections only.
Deletion, organization and attachment access stay as they are. The first Agent
access milestone does not change: sending follows it
([#1320](https://github.com/unwired-dev/product/issues/1320)).

**Permission.** The send permission is part of the connection's
[Mail Automation Grant](../domain/agent-access.md#language). It is off by default and
local to one Mac. It names one Mail Profile, one Sending Identity and one recipient
scope. Permission to read mail or create Drafts never includes it, and only an
approval inside Unwired grants or widens it. The approval says that messages leave
without being reviewed, and that mail the agent reads can influence what it sends.

**Recipient scope.** The person picks one of three scopes. The scope applies to
everyone in To, Cc and Bcc. One address outside it holds the whole Draft.

- **People in the Thread** is the default. It covers the visible senders and
  recipients of the messages in the Thread the Draft replies to. It counts only
  Threads in which the person has already sent a message themselves. It excludes
  hidden recipients, an address known only from Reply-To, and any address that comes
  from generated text or a message body. A new message has no Thread, so it is held.
- **Selected Addresses** covers only the addresses the person entered.
- **Anyone** has no recipient limit. It needs an explicit choice with a warning.

**Sending.** The Apple app on the granting Mac enforces the grant, outside the agent,
the model and the TypeScript backend, which takes no part in the decision. Immediately
before admission it checks the grant, the creating connection, the current Draft
revision, the Sending Identity, every recipient, Profile Lock, device trust and the
ordinary send warnings. A Draft that passes uses the ordinary Outbox under
[ADR 0062](outbox.md#adr-0062-keep-queued-delivery-on-its-originating-device): the
granting Mac owns delivery, the person's Undo Send setting applies, and an uncertain
outcome is never resubmitted automatically. Unwired also recognizes a repeated request
to send the same Draft. A lost response or the person's Undo never leads to a second
send from the original request.

**Held Drafts.** A Draft that fails a check is not sent. It stays editable in Drafts
under Needs Attention with the reason. The person can send it, which does not widen
the grant.

**Turning it off.** Revoking the permission takes effect at once and stops messages
still waiting in the Outbox. Messages already handed to the provider cannot be
recalled. Activity history records each send and hold without message text.

**Remaining risk.** Mail is untrusted, and a message can try to steer an agent.
Recipient scope limits who can receive the result, not what the agent writes: a
participant in an allowed Thread could still receive content from other mail the
connection can read. Requiring the person's own earlier message keeps a stranger who
starts a new Thread from opening that path. It does not stop someone who joins a Thread
the person has already written in: they become a participant like any other. The
permission sets no limit on the number of messages.

Apple Shortcuts follow the same recipient scopes, checks and holds with their own
grant on each device
([#1322](https://github.com/unwired-dev/product/issues/1322),
[#1324](https://github.com/unwired-dev/product/issues/1324)). The Apple app on that
device enforces it. A Draft made by a Shortcut is an ordinary Draft: the person can
review and send it from any of their devices. A Shortcut can also send it, on any device
whose own Shortcuts grant is active and covers the Draft. That replaces the
creating-connection check, and the sending device owns the delivery. The Outbox's single
ownership claim for a Draft keeps two devices from both sending it. A limit already set
for creating Drafts also caps sending. A Shortcut is not an Agent Connection, and neither
grant authorizes the other.

## Context

On 2026-10-19 the product owner confirmed the privacy and access boundaries
below during the [Agent access interview](../product/agent-access.md).
The interview and complete feature contract are confirmed. This record does not
approve runtime implementation or provide implementation or qualification
evidence. Agent access is a separate post-launch milestone under those
requirements.

## Decision

Allow users to authorize [External Agents](../domain/agent-access.md), such as
Codex and Claude, to access connected mail through Unwired. Require a separate,
explicit Agent Connection opt-in that discloses that retrieved mail may be
processed by the external agent or its model provider.

This consent qualifies the product's general on-device AI privacy promise for
External Agent access only. Built-in
[On-Device Mail Assistance](../domain/assistance.md) retains its no-cloud-fallback
contract and its existing input boundaries under
[ADR 0052](assistance.md#adr-0052-keep-mail-assistance-on-device-and-input-bound).
Mail Assistance Enablement does not authorize an Agent Connection.

The first version serves External Agents through Unwired running on the user's
Mac. Agent access is unavailable when that Mac is unavailable. This decision
does not authorize new backend-readable mail or provider credentials, preserving
the backend privacy boundary in
[ADR 0002](notifications.md#adr-0002-device-held-mail-provider-tokens-with-push-relay).

Restrict each Agent Connection to one [Mail Profile](../domain/identity.md) and
explicitly selected [Mailbox Connections](../domain/mailboxes.md). An Agent
Connection does not implicitly expose another Profile or an unselected connection.

The first version permits provider-mail search, fetching missing message bodies,
reading Threads, and creating or editing Drafts within that scope. It may expose
attachment names and basic metadata, but not attachment contents. Sending and
mailbox organization remain actions the user performs in Unwired. Future
Settings-configurable sending, deletion, and other actions require their own
permission and execution contracts.

## Consequences and implementation scope

External Agent access has an explicit external-processing privacy boundary
separate from built-in On-Device Mail Assistance. The first version depends
on the user's Mac and cannot promise access while that Mac is unavailable.

The [confirmed requirements](../product/agent-access.md) own the MCP helper,
connection approval and lifecycle, permissions, activity history, Draft safety,
and failure contracts. Keep those observable requirements there rather than
duplicating them in this decision. Concrete implementation mechanisms and
qualification remain work for the linked delivery tickets. Future sending,
deletion, and organization contracts remain outside the initial milestone.
