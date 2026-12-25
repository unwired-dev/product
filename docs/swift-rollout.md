# Swift client rollout

The staged TestFlight rollout from the legacy hosts to the Swift clients.
**Proposed, not started.** Only the owner's decision on
[#4294](https://github.com/unwired-dev/product/issues/4294) starts a stage.
The current evidence, open gaps and decisions are recorded there, not here.

This plan opens no App Store release, removes nothing from
[legacy host removal](legacy-host-removal.md) and changes no required check.

## Runtime and write ownership

- Both clients ship as `dev.unwired.mail`, signed by the same team, and open the same
  encrypted store. A device has one of them installed: the newest build it accepted from
  TestFlight. That installed build is the only runtime that writes mail, Drafts and the Outbox there.
- The choice is made per host by upload. There is no switch inside the app and no side-by-side
  install. On the Mac, `writer.lock` also refuses a second running copy. See
  [encrypted upgrades and rollback](architecture/swift-client-architecture.md#encrypted-upgrades-and-rollback).
- During the rollout, a host in a stage receives Swift uploads only. A legacy upload to that host is
  a [reversal](#reverse-or-repair), decided by the owner.
- Merging the **Version packages** pull request uploads the legacy hosts to every tester. Leave it
  unmerged while any host is in a stage, until [versioned releases](testflight.md#versioned-releases)
  upload Swift.

Nightly builds already upload Swift to the internal group, which distributes automatically. A
device with **Automatic Updates** on is therefore already running Swift, whatever its stage.
Turn automatic updates off on every device. A device in a stage moves to a newer Swift build only by
hand, and only when the [signed transition](#before-a-stage-starts) passed at that build's commit.

## Before a stage starts

1. The owner has recorded a go for that host on #4294, with any accepted gaps named.
2. The [signed transition](architecture/swift-client-architecture.md#encrypted-upgrades-and-rollback)
   passes, with no skipped journey, at the commit of the build to install.
3. The build's commit includes `fd4980da6` (#4345), which added the writer lock, so a legacy build
   of the same commit can take the device back.
4. On the device, the Outbox is empty or every entry in it is written down, and the Draft count of
   each Mail Profile is recorded.

## Stages

One host moves at a time. A stage ends after its days pass with no [stop](#stop) and its checks
recorded on #4294. The next one needs the owner's go.

| Stage | Devices                                            | Days | Extra exit check                                                                    |
| ----- | -------------------------------------------------- | ---- | ----------------------------------------------------------------------------------- |
| 1     | The owner's iPhone                                 | 3    | Update over the legacy build keeps mail, Drafts, Outbox and sign-in                 |
| 2     | The owner's iPad                                   | 3    | Drafts and settings agree with the iPhone                                           |
| 3     | The owner's Mac                                    | 7    | The Mac gaps in the go are closed or accepted; Drafts survive two windows and sleep |
| 4     | Every internal tester; versioned releases go Swift | 14   | No legacy upload was needed on any host                                             |

Stage 4 changes the `client` default for called workflows in
[`testflight.yml`](../.github/workflows/testflight.yml) from `legacy` to `swift`, in its own pull
request after the go. External testers need a different export and Beta App Review, so they are
outside this plan.

After stage 4, the owner decides on retirement in #4294. Only then can
[#4295](https://github.com/unwired-dev/product/issues/4295) start.

### Daily check

The Swift client has no control that turns error reporting on, so nothing reports a problem by
itself. On each day of a stage, on each device in it:

- Compare the last day's sent messages in the provider's own web client with the Outbox. Each was
  sent once, to the right people, with its attachments.
- Compare the Draft count of each Mail Profile with the last recorded one. Open the newest Draft.
- Open one message from each connected mailbox offline.
- Note any mail, address or name shown under the wrong account or Mail Profile.

## Stop

Any one of these stops the rollout on every host:

- **Privacy:** mail, an address or a credential appears under another account or Mail Profile,
  leaves the device outside its provider or Private Sync, or a remote image loads without permission.
- **Data loss:** a Draft, attachment, queued message, mailbox or sign-in is missing or older than
  before, or the app refuses to open its storage after an update.
- **Duplicate delivery:** a recipient gets a message twice, or a message whose outcome is unknown is
  submitted again.
- **Trust:** a removed or unapproved device can still read or send.

**Who decides.** The owner is the escalation contact. Anyone, including an agent, can and must stop
on a signal. Only the owner restarts, reverses or expands.

**How to stop:**

1. Quit the app on the affected device and take the device offline. Keep the app installed: removing
   it deletes local Drafts and the Outbox.
2. Install no other build on any device, and check that automatic updates are still off.
3. Stop the nightly upload: `gh workflow disable testflight.yml`.
4. Record the build number, host, time and signal on #4294. Leave out mail content and addresses.

## Reverse or repair

Follow the [recovery rules](architecture/swift-client-architecture.md#encrypted-upgrades-and-rollback).
Reverse only to a legacy build of the same commit as the installed Swift build, because that is the
pair the signed transition proved. The commit is in the build's **What to Test** notes. If the
transition did not pass at that commit, or the stored data itself is damaged, keep the device
offline and ship a forward repair in Swift. Never restore a backup of the store or resend an
uncertain message by hand.

```sh
gh workflow enable testflight.yml
gh workflow run testflight.yml --ref main -f platform=<ios|macos> -f client=legacy -f ref=<commit>
```

The upload also reaches any device on that platform with automatic updates on. Install it over
the Swift build without deleting the app, then repeat the [daily check](#daily-check). The next
nightly uploads Swift again, so disable the workflow once more until the owner restarts.

## Keep during the rollout

- Both legacy hosts, buildable and uploadable, with their tests and required checks.
- The [protected rollback artifacts](legacy-host-removal.md#protected-rollback-artifacts).
- Storage formats that both clients can read and update. A change that the legacy client cannot
  read waits until after retirement.
- Safety fixes on both clients.
