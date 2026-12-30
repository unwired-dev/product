# Swift client rollout

The staged TestFlight rollout from the legacy hosts to the Swift clients.
**Proposed, not started.** Only the owner's decision on
[#4294](https://github.com/unwired-dev/product/issues/4294) starts a stage.
The current evidence, open gaps and decisions are recorded there, not here.

This plan opens no App Store release, removes nothing from
[legacy host removal](legacy-host-removal.md) and changes no required check.

## Runtime and write ownership

- Both clients ship as `dev.unwired.mail`, signed by the same team. A device has one of them
  installed, and that build is the only runtime that writes mail, Drafts and the Outbox there.
- Both open the same encrypted store. The exception is a device where someone chose
  [**Use Separate Storage**](private-inbox-storage.md#failure-behavior): Swift then writes a second
  store, and a legacy build reopens the first one with its old pending sends.
- The choice is made per host by upload. There is no switch inside the app and no side-by-side
  install. On the Mac, `writer.lock` also refuses a second running copy. See
  [encrypted upgrades and rollback](architecture/swift-client-architecture.md#encrypted-upgrades-and-rollback).
- During the rollout, a host in a stage receives Swift uploads only. A legacy upload to that host is
  a [reversal](#reverse-or-repair), decided by the owner.
- Merging the **Version packages** pull request uploads the legacy hosts to every tester. Leave it
  unmerged while any host is in a stage, until [versioned releases](testflight.md#versioned-releases)
  upload Swift.

An upload does not say what a device runs. Nightly builds already offer Swift to the internal group,
and a legacy or qualification upload can replace it. Turn **Automatic Updates** off on every
device, and record each one's installed client, build number and commit. A device in a stage moves
to a newer Swift build only by hand, and only after the checks below pass at that build's commit.

## Before a stage starts

1. [Qualification](https://github.com/unwired-dev/product/issues/4293) is complete and #4293 is
   closed. Partial evidence is not enough.
2. The owner has recorded a go for that host on #4294, naming each accepted gap. A gap in privacy,
   data loss, delivery, device trust, or upgrade and rollback cannot be accepted.
3. At the commit of the build to install, the
   [signed transition](architecture/swift-client-architecture.md#encrypted-upgrades-and-rollback)
   passes with nothing skipped, and the
   [hosted vault suites](private-inbox-storage.md#native-wiring-and-signing) pass. Record each test
   those suites skip and what covers it instead. A skipped safety check with no other cover blocks
   the stage.
4. The installed build and the new one both include `fd4980da6` (#4345), which added the writer lock,
   and use the same backend and Google client.
5. The device uses the original storage, not separate storage.
6. Both builds list pending, failed and uncertain messages. Swift on iPhone and iPad lists them
   since [#4688](https://github.com/unwired-dev/product/issues/4688), so an earlier build cannot
   start a stage there.

Then, on the device:

1. Close every open composer and check that its last edit is in the saved Draft.
2. Open every Mail Profile and wait until its Outbox is empty. The Outbox lists only the selected
   Profile, but delivery covers the whole account. The legacy apps hide the Outbox row when it is
   empty. Do not switch with a pending or uncertain message, or with a Profile that you cannot open.
3. Record the Draft count of each Mail Profile.
4. Note the error reporting choice and any **Delete My Error Reports** request. The Swift client
   keeps both, and Settings › Privacy & Data › Error Reporting must show them after the update.
5. Quit the app, then install the new build over it.

## Stages

One host moves at a time. A stage ends after its days pass with no [stop](#stop) and its checks
recorded on #4294. The next one needs the owner's go.

| Stage | Devices                                            | Days | Extra exit check                                                                    |
| ----- | -------------------------------------------------- | ---- | ----------------------------------------------------------------------------------- |
| 1     | The owner's iPhone                                 | 3    | Updating over the legacy build keeps mail, Drafts and sign-in                       |
| 2     | The owner's iPad                                   | 3    | Drafts and settings agree with the iPhone                                           |
| 3     | The owner's Mac                                    | 7    | The Mac gaps in the go are closed or accepted; Drafts survive two windows and sleep |
| 4     | Every internal tester; versioned releases go Swift | 14   | No legacy upload was needed on any host                                             |

Stage 4 changes the `client` default for called workflows in
[`testflight.yml`](../.github/workflows/testflight.yml) from `legacy` to `swift`, in its own pull
request after the go. That pull request also updates the trigger test in `scripts/testflight.test.mjs`,
which every upload runs first, and proves that `client=legacy` still works. It removes the "internal Gmail qualification only"
note from `scripts/testflight-notes.rb` and its test.
External testers need a different export and Beta App Review, so they are outside this plan.

After stage 4, the owner decides on retirement in #4294.
[#4295](https://github.com/unwired-dev/product/issues/4295) can start only after that decision, the
last-consumer audit (#4300) and equivalent recovery coverage.

### Daily check

Error reporting is off unless someone turned it on, so a problem may go unreported. On each
day of a stage, on each device in it:

- Write down every message you send, and include one to an address you control. Check that each is
  in the provider's Sent folder once, with its recipients and attachments, and that the
  controlled address received one copy. A sent message leaves the Outbox, so the Outbox cannot
  prove this.
- Look for pending or uncertain messages in the Outbox of every Mail Profile. Do not send an uncertain one again.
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

1. Quit the app on every device in a stage and take those devices offline. Keep the app installed:
   removing it deletes local Drafts and the Outbox. On iPhone and iPad the saved sign-in can stay in
   the Keychain, and a build for another backend or Google client then opens with R1.
2. Install no other build on any device, and check that automatic updates are still off.
3. Run `gh workflow disable testflight.yml` to stop the nightly. Runs that already exist continue, also
   queued ones. List every unfinished run, cancel each TestFlight run and each Release run that can
   still upload, then list again to check that none is left:

   ```sh
   for workflow in testflight.yml release.yml; do
     gh run list --workflow $workflow --limit 500 --json databaseId,status,workflowName \
       --jq '.[] | select(.status != "completed")'
   done
   ```

4. Record the build number, host, time and signal on #4294. Leave out mail content and addresses.

## Reverse or repair

Follow the [recovery rules](architecture/swift-client-architecture.md#encrypted-upgrades-and-rollback).
First open the same build again after an unlock or a clean exit, still offline. If the problem
remains, quit it and do not open it again before the replacement is installed.

Reverse only when all of these are true. Otherwise keep the device offline and ship a forward
repair in Swift.

- The legacy build has the same commit as the installed Swift build, and the signed transition and
  hosted vault suites passed there. The commit is in the build's **What to Test** notes.
- The device uses the original storage. With separate storage, a legacy build would hide the newer
  Drafts and could send old queued mail.
- The stored data is not damaged, and the transition covers everything that is in it.
- Open composers are saved, and the Outbox of every Mail Profile shows no pending or uncertain message.
  If that cannot be seen, treat it as not true.

Never restore a backup of the store or resend an uncertain message by hand.

Set `host` to `ios` or `macos` and `commit` to the installed Swift build's commit. Do not run the
last line until the new run is listed.

```sh
host=ios
commit=0000000
gh workflow enable testflight.yml
gh workflow run testflight.yml --ref main -f platform=$host -f client=legacy -f ref=$commit
gh run list --workflow testflight.yml --limit 3
gh workflow disable testflight.yml
```

Disabling the workflow again keeps later nightlies from uploading Swift over the reversal. A nightly
that started before the last line continues. List the unfinished runs as in [Stop](#stop), cancel
every run except the reversal, and list again to check that only it is left.

A run from `main` also deploys the current `main` backend, whatever the commit, so check first that
the legacy build works with it. An iOS upload reaches both iPhone and iPad. Connect the device only
to install the build over the Swift one, without deleting the app, then repeat the
[daily check](#daily-check). Only the owner enables the workflow again.

## Keep during the rollout

- Both legacy hosts, buildable and uploadable, with their tests and required checks.
- The [protected rollback artifacts](legacy-host-removal.md#protected-rollback-artifacts).
- Storage formats that both clients can read and update. A change that the legacy client cannot
  read waits until after retirement.
- Safety fixes on both clients.
