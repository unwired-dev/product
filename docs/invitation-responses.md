# Invitation Responses

[#1640](https://github.com/unwired-dev/product/issues/1640), a slice of
[#1277](https://github.com/unwired-dev/product/issues/1277), lets the Mac reader
send an [Invitation Response](domain/organization.md) to a single Gmail meeting
invitation, and [#1815](https://github.com/unwired-dev/product/issues/1815) brings
the same card to the iPhone and iPad reader. [Microsoft](#microsoft) and
[IMAP](#imap) mailboxes follow. The Swift apps also
[add an invitation to a calendar](#add-to-calendar)
([#1280](https://github.com/unwired-dev/product/issues/1280)) and
[keep it up to date](#organizer-updates)
([#1281](https://github.com/unwired-dev/product/issues/1281)).

## Behavior

- An opened Gmail message whose `text/calendar` part (or, without one, its
  `application/ics` part; up to 256 KiB) is an
  iCalendar `METHOD:REQUEST` with exactly one meeting shows an invitation card
  above the message body: the organizer, title, **When** in this device's time zone,
  **Where**, **Organizer** and **Invited**. The end comes from `DTEND` or
  `DURATION`. The calendar attachment stays listed
  below the body.
- When the start names a time zone (`TZID`, or the Windows zone Exchange writes)
  other than this device's, **When** adds the organizer's time
  beneath it, such as _Your time (Prague). For Lena in Lisbon: 13:00–14:00._, with
  their days too when the meeting falls on other days for them. The start's zone
  stands for the organizer's, the place is the zone's city, and the name is the
  organizer's first name, or their address without one. A UTC or all-day start,
  or this device's own zone by any of its names (Europe/Kiev for Europe/Kyiv),
  adds no line; a zone whose clock reads the same, such as Berlin on a device in
  Prague, still names the organizer's time.
- The card offers **Accept**, **Maybe** and **Decline** only when the invitation
  names the opened mailbox's address as an attendee. Nothing is sent until the
  person chooses. For any other attendee list it says **You can’t respond from
  here** and names the invited addresses.
- When the invitation also names another mailbox address of the same Mail
  Profile, **Invited** lists each of the Profile's invited addresses with its
  provider, the opened mailbox first. Until a response is chosen the status
  reads **Responding as {address}**: **You’re invited at two of your addresses.
  This copy responds only for {address}.** At three or more addresses the
  detail gives the count, such as **You’re invited at 3 of your addresses.**
  Each copy responds only from its own mailbox, and another Profile's addresses
  are never listed.
- Choosing a response sends one iCalendar `METHOD:REPLY` from the invited
  address to the organizer, in the invitation's Gmail thread, as a reply to the
  invitation message, with the invitation's subject prefixed `Re:` so Gmail keeps
  it in that conversation. The reply carries the event's UID, SEQUENCE, start, end when it
  has one, and organizer, and the attendee line with only its participation status changed. A second
  press while sending, or the same choice after Gmail confirmed it, sends
  nothing. Choosing another response sends that one.
- After Gmail confirms, the card says **Accepted**, **Tentatively accepted** or
  **Declined** with the confirmation time, and the chosen button shows a check.
- When Gmail refuses the message the card says **Not sent** and the buttons
  stay available. Offline, it says **You’re offline** and keeps nothing to send
  later. When Gmail needs a new sign-in it says so with **Sign In…**; after
  signing in, the card shows the earlier confirmed response again, if any. The
  Swift apps keep **Try Again** beside it, which reads the response again after
  signing in.
- When the mailbox is removed from Unwired while the response is sending, the
  card says **Not sent**, names the removed address and offers no buttons:
  Unwired never sends the response from another mailbox
  ([#1868](https://github.com/unwired-dev/product/issues/1868)).
- In the Swift apps, a response that has not left yet is not sent when the
  message's files load meanwhile and show another meeting, or that this one
  changed or is cancelled. The card then shows the new invitation from the start.
- When Gmail may have sent the response but did not confirm it, the card says
  **Delivery unknown** and never sends it again on its own. **Check Again** looks
  for the message in Gmail's Sent; **Respond Again…** asks first, because a second
  response could reach the organizer. When that second response is refused or
  finds no connection, the card keeps **Delivery unknown**; when it needs a new
  sign-in, **Delivery unknown** returns after signing in.
- Responses survive relaunch
  ([#1642](https://github.com/unwired-dev/product/issues/1642)). Before sending,
  the response is recorded in the mailbox's encrypted cache, which the Apple host
  stores and removes on this device: the invitation's UID and SEQUENCE, the choice,
  the meeting's start and end, the Gmail message that carried the revision
  ([#1852](https://github.com/unwired-dev/product/issues/1852)), and the MIME
  boundary that finds it in Sent, plus the confirmation time once
  Gmail confirms. After relaunch a confirmed response shows its choice and time,
  and choosing it again sends nothing. A response the app quit while sending shows
  **Delivery unknown**, as above. When the record cannot be saved, nothing is sent
  and the card says **Not sent**, or keeps **Delivery unknown** after **Respond
  Again…**. The host removes records with the mailbox when
  it is removed, on sign-out and with the account; a refused or offline response
  leaves the earlier record. If saving Gmail's confirmation fails, relaunch
  restores **Delivery unknown**; **Check Again** can confirm it without sending
  another response.
- A revision that moved the meeting after a confirmed response
  ([#1834](https://github.com/unwired-dev/product/issues/1834)) shows an
  **Updated** badge, **Was** and the earlier time under **When**, and
  **{organizer} changed the time** with **You accepted the earlier time. Respond
  to the new time.** (or tentatively accepted, declined). No choice is selected,
  since the earlier answer was for the old time; after a response the card shows
  it and keeps the badge and the earlier time. This status takes the place of
  **Responding as**; **Invited** still lists every invited address. The card takes the highest earlier
  SEQUENCE this device answered for the opened address and shows the update only
  when that answer was confirmed and its start or end differs. An unknown delivery
  there, or a record saved before #1834 without a time or before
  [#4717](https://github.com/unwired-dev/product/issues/4717) with a time that may be
  misread, shows the plain unanswered card rather than an older answer that may no
  longer stand. A revision that
  changes only other details is unchanged.
- The approved frames name the organizer by first name in **{organizer} changed
  the time**, **Ask {organizer} to send it again** and **{organizer} invited
  {addresses}**. The Swift client does so; the Expo client still writes the full name.
- An older revision ([#1851](https://github.com/unwired-dev/product/issues/1851)),
  opened after this device recorded a response (confirmed or delivery unknown) to a
  higher SEQUENCE of the same meeting for the opened address, shows an **Older
  version** badge, **When** and **Organizer** without **Invited**, and **There’s a
  newer version of this invitation** with **Respond from the latest invitation so
  your answer matches it.** It offers no response, and a choice made on a card
  shown before the newer response was recorded sends nothing. A newer revision
  this device never answered does not mark the opened one as older.
- **Show Latest** ([#1852](https://github.com/unwired-dev/product/issues/1852)) on
  an older revision opens the message carrying the newest revision this device
  answered in the reader, in the same mailbox; an open Mac composer stays open
  over it. When the message left the Inbox, as when it was archived, the card asks
  Gmail for it first. The button is absent when Gmail no longer has the message,
  or when the response was recorded before #1852 without its message.
- A `METHOD:CANCEL` for one meeting
  ([#1826](https://github.com/unwired-dev/product/issues/1826)) shows the same
  details under **Cancelled by** the organizer, with a **Cancelled** badge, the
  title struck through and **This meeting was cancelled**. It offers no response,
  so it shows whether or not it names the opened mailbox as an attendee. Its
  `STATUS`, when present, must be `CANCELLED`.
- A weekly series ([#1836](https://github.com/unwired-dev/product/issues/1836))
  shows **When** as the weekday and times, such as **Fridays, 14:00–15:00**, then
  **Every week from 6 Nov to 18 Dec 2026**. If the meetings span local days or a
  clock change makes their local weekdays, start times or end times differ,
  **When** names the first meeting's date and times instead, retaining the series
  line. The unanswered card says **Your
  response applies to every meeting in the series.** The response is the same single
  `METHOD:REPLY` without a `RECURRENCE-ID`, so it answers every meeting. A cancellation
  of the whole series shows the same lines. The series must be a timed meeting with
  one `RRULE` of `FREQ=WEEKLY`, an `INTERVAL` of 1 if any, a `BYDAY` naming only the
  start's weekday if any, an optional `WKST`, and exactly one of a UTC `UNTIL` or a
  `COUNT`, and at most 9999 meetings. The last meeting is counted in the meeting's time zone, so it
  keeps its local time across daylight-saving changes.
- One meeting of a series ([#1847](https://github.com/unwired-dev/product/issues/1847)),
  sent alone with its `RECURRENCE-ID`, reads **Invitation from {organizer} · one
  meeting**, shows that meeting's date and times with **One meeting in a series**
  below, and the unanswered card says **Your response applies only to {date}.**
  The reply repeats the `RECURRENCE-ID`, in UTC for a timed meeting so it needs no
  `VTIMEZONE`, so it answers that meeting only, and its
  response is recorded apart from the series' and other meetings'. A cancellation or
  an invitation for another address of that meeting shows the same line. The
  invitation carries no rule, so the card does not say how the series repeats. The
  `RECURRENCE-ID` must be the only one, without a `RANGE`, the same timed or all-day
  type as the start and in a readable time zone, with no `RRULE`, `RDATE` or `EXDATE`.
  A response saved before [#4717](https://github.com/unwired-dev/product/issues/4717) may
  hold that time misread as UTC, so every client matches it by the wall-clock time of the
  `RECURRENCE-ID`. The Swift clients also match it by the message it answered.
  Swift builds from before then saved the right time without marking it, and the record alone
  can't tell which it holds. Such a response reads as unanswered when its invitation arrives
  again as another message, and it can match another meeting of the series on the same day
  whose clock time differs by exactly the zone's offset.
- An update that names one meeting with its `RECURRENCE-ID` but also carries a
  readable weekly series' `RRULE`
  ([#1875](https://github.com/unwired-dev/product/issues/1875)) doesn't say which
  meeting it changes. It shows the meeting under **Invitation from {organizer}**
  with **When** as for the series but no series line and no **Invited** row, then
  **Unwired can’t tell which meeting this is** and **This update doesn’t identify
  one meeting in the series, so you can’t respond to it or add it here. Ask
  {organizer} to send it again.** It offers no response, so it shows the same way
  for a cancellation and whether or not it names the opened mailbox. A `RANGE` or
  an unreadable rule still shows **Unwired can’t read this invitation**.
- Other recurring meetings, a range of a series' meetings (`RANGE`), series
  with `RDATE` or `EXDATE`, all-day series, floating or unknown time zones,
  a timed meeting whose `DURATION` counts days, and damaged calendar text show
  **Unwired can’t read this invitation**, with no response.

## Microsoft

[#2703](https://github.com/unwired-dev/product/issues/2703), the first slice of
[#1278](https://github.com/unwired-dev/product/issues/1278), shows the same card
for an Outlook.com or Microsoft 365 mailbox on Mac, iPhone and iPad and answers it
through the Gmail journey above, sent directly through the owning connection.

- Outlook files a meeting request or cancellation as an event message, whose
  Graph JSON carries no calendar text, so opening one also reads its MIME and
  takes its calendar part as for Gmail, decoding only its calendar-typed parts
  ([#3428](https://github.com/unwired-dev/product/issues/3428)). A meeting
  message whose attachments exceed 4 MiB, or whose MIME holds no calendar part
  that fits, opens without a card. A calendar attached as an ordinary file is read as for Gmail.
  The React Native apps can save such a file's calendar for a meeting message above the limit.
  So the Swift apps show the calendar of a copy that lists files without Graph attachment IDs
  only after Graph confirms it. When a read of a message succeeds but its calendar or its list
  of files does not, the message opens without a card.
- Exchange names a meeting's time zone by its Windows ID, such as `Pacific
  Standard Time`; the card reads it as the matching IANA zone from CLDR's
  `windowsZones.xml`, as for any invitation that names one.
- A choice sends one `METHOD:REPLY` through Graph's `sendMail` with a Message-ID
  made from its MIME boundary. **Check Again** looks for that Message-ID in Sent
  Items, which Microsoft fills only after accepting the message.
- Exchange delivers a reply that names no meeting start with an empty calendar
  part, so the organizer's calendar never learns the answer; every reply names the
  meeting's start, and its end when the invitation gives one ([#3024](https://github.com/unwired-dev/product/issues/3024)).
- The card names an Outlook.com, Hotmail, Live or MSN address's provider
  **Outlook.com** and any other Microsoft address's **Microsoft 365**, as in
  **{address} · Outlook.com** and **Outlook.com confirmed it sent your
  response…**. Other states keep the Gmail copy with that name, except one.
- When Microsoft refused the mailbox's grant, for a response or for the mailbox,
  the card reads **{provider} needs your permission** and **Sign in to {address}
  again and allow sending mail. Nothing has been sent.**, with **Sign In…**
  ([#3136](https://github.com/unwired-dev/product/issues/3136)), as the
  connection's **Microsoft needs your permission again** does. An organization's
  restriction on sending (state M4 on the #1278 boards) is not told apart: Graph
  answers it with the same 403 as a missing grant.

## IMAP

[#2109](https://github.com/unwired-dev/product/issues/2109), the first slice of
[#1279](https://github.com/unwired-dev/product/issues/1279), reads an IMAP
message's calendar part the same way, from the message source Unwired already
downloads, and shows the cards that offer no response: a cancelled meeting, an
invitation for another address, a series update that names no one meeting and an
invitation Unwired can't read.

[#2114](https://github.com/unwired-dev/product/issues/2114) handles an invitation
the opened IMAP mailbox could answer when that mailbox has no outgoing server: the
card lists **Invited** as **You** and **{address} · Receive only**, and says **This
mailbox can’t send** with **{address} has no outgoing server, so Unwired can’t
respond from it. It won’t use another address.** It offers no response;
**Mailbox Settings…** opens Settings at the mailboxes, where entering the password
again sets up sending. Nothing is sent.
The Swift clients show the same card, but their Settings cannot give such a mailbox an
outgoing server yet. It affects only mailboxes saved before Unwired could send from IMAP,
because connecting one now always sets up both servers.

[#2439](https://github.com/unwired-dev/product/issues/2439) adds the shared
(`mail-core`) path that the card for a sending IMAP mailbox uses;
[#2446](https://github.com/unwired-dev/product/issues/2446) shows it on the Mac
and [#2460](https://github.com/unwired-dev/product/issues/2460) on iPhone and
iPad.

- A choice builds the same `METHOD:REPLY` reply as for Gmail, with a Message-ID,
  and admits it to the [Outbox](outbox.md) from the invited mailbox's own
  connection. It is never a Draft. It waits out the Undo Send Window
  (`waiting`); **Undo** removes it and restores the earlier state. When storage
  refuses Undo, the Outbox marks the waiting response (`undo-refused`) until it
  leaves the waiting state or a later Undo succeeds. After the
  window it waits until it can be handed off (`queued`), then is claimed and
  submitted to SMTP once, and its copy is filed in Sent, as for any IMAP message.
- When the mail server accepts it, the choice and time are recorded in the
  mailbox's encrypted cache with the same fields as a Gmail response, so the
  response survives relaunch and a later or older revision reads it as for
  Gmail. The response leaves the Outbox only once that record is saved, and
  reads as sending until then.
- A refusal reads as **Not sent**, and the next choice replaces it in the
  Outbox. A handoff without a confirmed answer reads as **Delivery unknown**:
  it is never submitted again on its own and further choices are ignored;
  **Check Again** looks for it in Sent by its Message-ID.
- When the mail server can't be reached, the Swift apps check the saved folder list
  for a Sent folder instead, and the response waits in the Outbox. An invitation that
  was opened once is [saved on the device](private-inbox-storage.md#message-body-cache),
  so it can also be opened and answered after an offline relaunch. An answer to an
  earlier revision does not hold this up when its own message, which names its
  organizer, can't be read.
- A response under way ignores further choices, the confirmed choice is not sent
  twice, and an older revision cannot respond. A mailbox without an outgoing
  server or a Sent folder refuses the choice; no other address sends it.
- Each Outbox message carries its invitation's revision, choice, received message
  and title, which the Outbox row needs.

On Mac, iPhone and iPad, the card of a sending IMAP mailbox offers **Accept**, **Maybe** and
**Decline** and names the mail server that sends the response: **iCloud’s mail server** or
**Fastmail’s mail server** for a reviewed provider, **The mail server** for any other.

- While the response waits out the Undo Send Window the card reads **In the
  Outbox** · _Your {choice} response is queued. Undo is available._, with
  **Undo** and **View in Outbox**; while it is sending the status shows progress
  and **View in Outbox** stays. The choices are unavailable meanwhile.
- When storage refuses Undo, the card shows an amber warning triangle and reads
  **Couldn’t undo your response** · _Your {choice} response is still in the
  Outbox. Choose Try Again to undo it._ **Try Again** replaces **Undo** and asks
  again; **View in Outbox** stays and the choices stay unavailable. The notice
  clears when the response leaves the waiting state. There is no toast
  ([#2462](https://github.com/unwired-dev/product/issues/2462)). When storage
  neither confirms Undo nor can be read since, as when the device locks, the Swift
  card claims neither: it reads **Couldn’t check your response** until the Outbox
  can be read again.
- **Accepted** (or the other choice) names the mail server's acceptance time and
  checks the chosen button; another choice changes it. The Outbox keeps that time
  while it files the copy in Sent. Where that time is not known, the card reads
  _{server} accepted your response._ without one: a response of unknown delivery
  that is found in Sent later, and each one that the Expo or React Native app or an
  older Swift build saved, since they kept the time it was found in the same field.
  A known acceptance time ends in half a millisecond in the saved record, which
  marks it without a field that older Swift builds refuse.
  The copy of a response in Sent shows no invitation card.
  Once a newer revision is answered, a waiting, queued or refused response to an
  earlier one leaves the Outbox. A response to another organizer's meeting with the
  same UID stays there and never shows on this card. A saved answer names no organizer, so the
  Swift apps read the message it answered from the mail server and keep one answer for each
  organizer. Without that message, an answer counts as this meeting's unless another one is. While the
  message can't be read, the card reads **Couldn’t check your response** and nothing is sent,
  unless the answer was to an earlier revision than the open one.
  **Not sent** says the mail
  server refused the response and leaves every choice; a response to an organizer
  address the [Outbox](outbox.md) could not send to is refused the same way before
  anything is sent. **Delivery unknown** offers
  no choice, only **View in Outbox**.
- When the mail server refused the password, the card reads **{provider} needs
  you to sign in again** · _{address} can’t send responses until you sign in.
  Nothing has been sent._ and leaves every choice
  ([#2463](https://github.com/unwired-dev/product/issues/2463)). Either of the
  mailbox's servers can refuse the password, so the Swift apps name iCloud or
  Fastmail only when it runs both, and **IMAP** otherwise, whatever the address.
  **Mailbox Settings…** below them opens
  Settings at the mailboxes, scrolled to that mailbox's password entry, which
  opens in place beneath its row among the other mailboxes. Once the person has
  signed in again, the card reads **Not sent** · _Nothing was sent. Choose a
  response to try again._ The Outbox row says the same sentence then.
  This is the accepted reading of the owner's
  [decision](https://github.com/unwired-dev/product/issues/2463): no separate
  mailbox page exists.
- **View in Outbox** shows the window's Outbox, ending any search that would hide
  it. On Mac that is the sidebar's Outbox; on iPhone and iPad, until the rest of
  [#2101](https://github.com/unwired-dev/product/issues/2101), it is the Outbox at
  the top of the message list, which the list scrolls to, and iPhone returns from
  the message to that list. There the response has its own row:
  the meeting's title, **Invitation response · {choice}**, its status and time,
  with **Undo** while it waits, **Check Again** when delivery is unknown and
  **Open Invitation**, which opens the invitation message. After a refused Undo
  it reads _Couldn’t undo. Still waiting to send._ with the amber triangle, and
  **Try Again** replaces **Undo**. It has no **Edit**.
  On iPhone and iPad its actions are capsules under its words, as the frames
  draw them.
- In the Swift clients, **View in Outbox** opens the Outbox in place of the message list, and
  the row's actions are capsules on Mac too. **Open Invitation** leaves the Outbox for the
  mailbox's Inbox with the message open. A message that has left the Inbox opens from saved
  mail, and one that was only found by a search on the mail server opens from there. The message
  stays open when the response is sent and empties the Outbox.
- In the Swift clients, **Undo** and its **Try Again** end 10 seconds after the response, also
  while another message's delivery holds it back. It then reads _Waiting to send your response._
  An **Undo** chosen in time holds, even when that delivery ends only after the 10 seconds.
  VoiceOver hears how **Undo** and **Check Again** end once, from the window where the person
  chose them; the card in another window changes in silence.
- In the Swift clients, a response never enters the Outbox when SMTP cannot carry the organizer's
  or the mailbox's own address, such as one with more than 64 characters before the `@`. The card reads
  **Not sent** · _Nothing was sent. Choose a response to try again._
- In the Swift clients, a mailbox whose Sent folder Unwired cannot identify reads **Not sent** ·
  _Unwired can’t identify one Sent folder for {address}, so it can’t send your response._

## Limitations

- Bodies cached before this change open without the card until the cache is
  refreshed.
- A missing or temporarily unavailable calendar part leaves the message readable
  without the card; a later open retries temporary failures. A rejected Gmail
  grant still asks for sign-in. A storage lock, removed mailbox or stale mailbox
  generation keeps that body unavailable.
- In the Expo and React Native macOS clients, the chosen button does not show a spinner while
  sending, nor stand out while an IMAP response waits in the Outbox; the status row does. The
  Mac card's buttons are AppKit push buttons, which hold no spinner, and the iPhone and iPad
  card matches the Mac. The Swift clients show both, as the frames do.
- The Expo and React Native macOS cards do not offer **Add to Calendar…**.
- An organizer's update that names several meetings, a repetition other than weekly, or some later
  meetings of a series (`RANGE=THISANDFUTURE`) changes no event.
- [Organizer updates](#organizer-updates) were tested with synthetic mail and the calendars of a
  simulator. Real mailboxes, calendar accounts that synchronize, and real devices are qualified in
  [#1282](https://github.com/unwired-dev/product/issues/1282).

## Add to Calendar

- In the Swift apps the card of a Gmail, Microsoft or IMAP invitation ends with a calendar section.
  It reads **Not in your calendars** · _Adding doesn’t send a response._ and offers
  **Add to Calendar…**, whoever was invited and whatever was answered. An ambiguous invitation and one
  that cannot be read have no section, and a cancelled or older one has one only when it tells what
  became of [an added event](#organizer-updates). Nor
  has a weekly series with a meeting in an hour that a clock change skips, because a calendar would
  add other meetings than those.
  A Gmail or Microsoft mailbox keeps one answer for all organizers that use one UID, so its card can
  call another organizer's invitation older. The calendar section tells the organizers apart, and
  still offers that meeting.
- Only **Add to Calendar…** asks for access to the device's calendars, the first time. Then a sheet
  on iPhone, or a popover on iPad and Mac, shows the meeting and the calendars that take events,
  under their accounts, with the device's default chosen. Accounts with one name each have their own
  heading, as in the Calendar app. **Add** adds the meeting, and **Cancel** adds nothing. Neither
  sends a response, and responding adds nothing.
- The app needs full access, because write-only access can neither list calendars nor find an event
  again. Without it the section reads **Unwired can’t use your calendars** and opens Settings.
- After **Add** the section reads **In your {calendar} calendar**, or **Already in your {calendar}
  calendar** when another copy of the invitation was added, such as one in another mailbox of the
  Mail Profile. Both offer **Show in Calendar**. Unwired adds a meeting once in a Mail Profile: it
  matches the UID, the organizer and the `RECURRENCE-ID`. A weekly series holds each of its meetings
  that was not deleted from it, also one that was moved by less than 730 days, and leaves out those
  that were added on their own. **Show in Calendar** opens the meeting that the invitation is for on
  the Mac. On iPhone and iPad it opens the Calendar app at the meeting's time, because iOS has no link
  to an event.
- Another Mail Profile learns nothing of what was added, so its copy can add the meeting again.
- Unwired knows only the events that it added. It does not look for one that the person or another app
  put in a calendar, so a meeting that is in another calendar that way can be added too.
- **Couldn’t add to “{calendar}”** means that the calendar was removed or became read-only.
  **Couldn’t add the event** means that the calendar did not save it, that every calendar is
  read-only, or that Unwired could not check or record it. **Try Again** uses the same calendar.
  Nothing was added in either case. Unwired also adds nothing while it cannot tell whether a newer
  version of the invitation was answered. An answer that is given while the calendar saves the event
  counts as given after it, so the event stays. An event that Unwired cannot record is removed again. The
  event's identifier is recorded before the calendar saves the event, so an addition that was
  interrupted is found and not repeated. A calendar saves a series before meetings can be left out of
  it, so if the app ends or the calendar becomes read-only just then, those that were added on their
  own are there twice. Records that
  cannot be read, such as those of a newer
  version, show no section and add nothing. The same holds while the calendar account that has the
  event is turned off or removed from the device, also right after the event was saved, or when
  another account has a copy of it. An
  event that was saved but not found since counts as deleted once the app starts again, because a
  meeting whose event never appears could otherwise never be added. No section is shown either
  when a calendar server replaced the event's identifier, the calendar it was added to no longer has
  it, and several others have a copy. A message that stayed open while its mailbox was removed,
  connected again or moved to another Mail Profile adds nothing.
- An event that is deleted in the Calendar app, alone or with its calendar, can be added again, and so
  can one meeting that is deleted from a series. Once a card of its invitation found it gone, that
  stays so after its calendar account is turned off.
- What was added is [recorded on this device](private-inbox-storage.md) for each mailbox, and
  removing the mailbox removes the record but keeps the event. A copy of the invitation in another
  mailbox that finds the event records it for its own mailbox too, so removing the first one does not
  offer the meeting again. What could not be recorded, such as an event that came back, is kept until
  it is written or the app ends. Nothing about calendars or events
  reaches the backend or Private Sync, so another device can add the meeting again. A calendar
  account, such as iCloud, syncs the event itself.
- An event that is moved in the Calendar app, also to another account, is recorded at its new place
  when the card of any copy of its invitation finds it there.

### Organizer updates

- What an organizer changes or cancels is applied by itself, but only to an event that was added
  with **Add to Calendar…**. Unwired reads the invitation's calendar part for this, never the text
  of a message. Of a message with several calendar parts, it is the one that the card shows and that
  a response answers.
- A change counts when it has the UID and the organizer of the added meeting, comes from the
  organizer's address and is newer than what the calendar has. `SEQUENCE` decides that first, then
  `DTSTAMP`. Two versions with the same `SEQUENCE` and no later `DTSTAMP` are one version, except
  that a cancellation counts when it or the other version has no time stamp, because nobody cancels
  a meeting before inviting to it. When they name different times, the calendar keeps the one it
  has, and the card says nothing. Of two such versions that differ, a synchronization applies
  neither, and one that waits for the calendar is not made. Opening one of them later does not apply
  it either. Both give way to a newer version. An update with a `DTSTAMP` that is repeated or cannot
  be read changes nothing either. The sender's address is the one in `From`, which the mail provider
  checks but Unwired does not. A message in Spam or with several senders changes nothing, and its
  card says nothing of it.
- An update of one meeting of a series, by its `RECURRENCE-ID`, changes only that meeting. An update
  of the series changes its other meetings. When it gives the series other times, it also moves
  those that were changed alone, which keep their own title, place, notes and alerts. When the
  series only gets more or fewer meetings, those stay as they are, and a meeting that the person
  added on its own is left out of it, also when they deleted it. A meeting that was added on its own
  follows only its own updates, and a cancellation of the whole series that is newer than its own
  version.
- Only what the organizer changed is written: the title, the place or the time. A title or a place
  that the person edited stays until the organizer changes that one too. Alerts, notes and invited
  people are not touched, nor are the gaps of meetings that the person deleted from a series. A
  deleted meeting that a shorter version of the series leaves out stays deleted when a later one has
  it again.
- Updates are applied when a card with one opens, and after each synchronization of the mailbox,
  also one that a push starts, for messages in the Inbox that were not opened. Unwired then reads
  only mail from the organizers of added events that arrived since it last looked. Only the last
  version of a meeting is applied. While a message of an organizer could not be read, the other
  updates of that organizer wait in every mailbox of the Mail Profile, because it can have the last
  version. They are still applied when a card with one opens. A message that could not be read, or a
  change that could not be made, is tried again at the next synchronization, and a message that the
  provider cannot give is not asked for again after three times until the app starts again. Without
  background activity, such as after the app was closed, updates wait for the next time it runs.
- A change is recorded before the calendar saves it. If the app ends between the two, the change is
  made again, which gives the same event, and never a second one. A change that waits is made before a
  later one of the same meeting or series.
- An event that an earlier version of the app added keeps its title and place, because nothing tells
  whether the person edited them. Such a series that now repeats otherwise than weekly on one day
  stays as it is.
- The card of the update tells what became of it:

  | Card                                          | When                                                                                                |
  | --------------------------------------------- | --------------------------------------------------------------------------------------------------- |
  | **Moved in your {calendar} calendar**         | The event has the new time. A change that was found after the mailbox could not be reached says so. |
  | **One meeting moved in your … calendar**      | Only that meeting of the series has the new time.                                                   |
  | **Removed from your {calendar} calendar**     | The organizer cancelled it.                                                                         |
  | **Your calendar already has a newer version** | This version is older than the change that was applied.                                             |
  | **Update not applied**                        | See below. The event stays as it was.                                                               |
  | **No longer kept up to date**                 | The mailbox was removed from Unwired while its message was open. The event stays.                   |

  **Update not applied** gives the reason: calendar access is off, the calendar did not save the
  change, the calendar is no longer on the device, the person deleted the event, or the sender is not
  the organizer. The first two are tried again. A deleted event is never added back by itself, but
  the card offers **Add to Calendar…** for the new version.

- An update that changes only the title or the place shows **In your {calendar} calendar** again.
- An update never changes the response. The card asks for a new one as
  [after any moved meeting](#behavior).
- Removing the mailbox removes the record, so its organizers' changes are no longer applied. Another
  mailbox of the Mail Profile that recorded the event goes on.
- While the calendar account that has the event is turned off, the card says nothing and the change
  waits.

The pilot's invitation fixtures add to synthetic calendars. Launch with `-DeviceCalendarFixture` and
`undecided`, `refused`, `readOnly`, `unsaved` or `copied` for the other states, or `device` for the real
calendars of the device. The [invitation tests](../apps/apple/Tests/PilotInvitationTests.swift) use
`device` on a simulator. `-InvitationUpdate` shows the card of an organizer's update after the meeting
was added: `moved`, `cancelled`, `meeting`, `deleted`, `accessOff`, `calendarGone`, `older`, `offline`,
`stranger`, `unsaved` or `unsavedCancellation`. With `arrives` the Inbox has the invitation and its
update, and nothing is added yet.

## iPhone and iPad

- The card follows the iPhone and iPad frames: Subheadline rows in a quiet card
  (18pt corners on iPhone, 10pt on iPad), and native capsule **Accept**, **Maybe** and **Decline** buttons in one row;
  the chosen one takes the accent fill. With larger text each value moves below its
  label, and from the first accessibility size the buttons stack at full width.
  They also stack when the row cannot keep each title on one line, such as the
  chosen one's checkmark in iPad's narrow three-column reader.
- **Respond Again…** asks in the system alert, with **Respond Again** and
  **Cancel**. Closing the message dismisses the alert without sending.
  In the Swift client, **Respond Again** repeats only the unknown response that the alert
  asked about. If the response saved on this device has changed since, as from another
  window, it sends nothing and shows the current one. **Cancel** also shows it.
  Another meeting can use the same UID, so the card offers **Respond Again…** only for the
  message that the response answered, or for one with the same start, end, `RECURRENCE-ID`,
  weekly series and organizer. The client reads these from the answered message on this device,
  because the saved response does not name the organizer and an older build may have saved a
  wrong time. When it cannot, as for older records, the card offers only **Check Again**.
  Otherwise the open card shows such a change at the mailbox's next update. An update that
  arrives during a response, a check or the open alert shows as soon as that ends. A first
  response that ends in **Not sent** is the exception: that card stays until the person acts
  again, also when another window has sent a response since.
  The frames fill **Respond Again** in graphite. The system
  [alert card](../DESIGN.md#known-frame-differences) does not, but it stacks the buttons
  as the frames do, because **Respond Again** is too long to sit beside **Cancel**.
- In the Swift client, **Check Again** and **Respond Again…** are capsules in one
  row, stacked when they do not fit. A second response that fails, as when the
  provider refuses it, the mailbox needs signing in or the device is offline, keeps
  **Delivery unknown**, because it says nothing about the first one
  ([#4730](https://github.com/unwired-dev/product/issues/4730)).
  The device keeps one saved response for each revision, so a second response replaces the
  first one before it is sent, and a failed one puts it back. If that last save fails too,
  or the app stops before it, the card still shows **Delivery unknown**, but **Check Again**
  can no longer find the first response. Keeping both needs a new stored format
  ([#4756](https://github.com/unwired-dev/product/issues/4756)).
- VoiceOver hears each status change once, since iOS ignores live regions. In the
  Swift client it hears how each action ends, also when delivery stays unknown, and
  any later change that the card shows, but not the status that the card opens with.
  When two windows show the same invitation, only one of them announces each change,
  but the end of each window's own action is heard.
- In the Swift client, a choice made while another window is still answering the same
  invitation sends nothing of its own, so the organizer gets one of two answers chosen
  at once. Both windows show how that one ends, also when it fails.

## Validation

- `packages/mail-core/test/invitations.test.ts` parses invitations and drives
  responses through a synthetic Gmail mailbox, including lost and refused sends,
  a send the app quit during, restore after relaunch and mailbox removal, a
  revision that moved the meeting after an earlier answer, and the message an
  older revision's **Show Latest** opens.
- The same suite reads an Outlook meeting request from its MIME through a
  synthetic Graph mailbox without decoding the file beside its calendar, answers
  it and finds a lost send in Sent Items by its Message-ID;
  `apps/mobile/test/invitation.test.tsx` answers an Outlook.com invitation in the
  iPhone and iPad reader, names Outlook.com and asks for Microsoft's permission
  when Outlook.com refuses the response.
- `packages/mail-core/test/imap-invitations.test.ts` reads an IMAP invitation's
  calendar part from a synthetic IMAP server, and
  `packages/mail-core/test/imap-invitation-responses.test.ts` drives IMAP
  responses through the Outbox and a synthetic SMTP server: the Undo Send Window,
  Undo, the Sent copy and the record after relaunch, a choice made while the
  Sent copy files, a refusal replaced by the
  next choice, an unconfirmed handoff confirmed from Sent, and mailboxes that
  cannot send.
- `apps/macos/test/imap-invitation.test.tsx` and
  `apps/mobile/test/imap-invitation.test.tsx` drive the Mac, and the iPhone and
  iPad, card and Outbox row for a sending iCloud Mail mailbox through the
  synthetic IMAP and SMTP servers: Undo and **View in Outbox** during the window,
  a refused Undo with **Try Again** on the card and the row,
  an accepted, a refused and an unconfirmed response, each row's actions with
  **Open Invitation**, and **View in Outbox** ending a search.
- `apps/macos/test/invitation.test.tsx` and `apps/mobile/test/invitation.test.tsx`
  render each reader with a synthetic Gmail mailbox, and an IMAP cancellation and an
  invitation for a receive-only IMAP mailbox with a synthetic IMAP server; they are component tests, not native evidence.
- `native/mail-client/Tests/MailClientTests/MessageActionTests.swift` drives the
  Swift client's responses through synthetic Gmail and Microsoft mailboxes: after an
  unknown delivery, a second response only with consent, a failed one that stays
  unknown, and none once the message is closed. It also drives IMAP responses through the
  Outbox: each state's words on the card, **Undo**, and a refused Undo with **Try Again**.
- `apps/apple/Tests/PilotInvitationTests.swift` answers an iCloud Mail invitation in the Swift
  iPhone and iPad app against an in-memory mail server: **Undo** on the card and in the
  Outbox, **Open Invitation**, and an accepted, a refused and an unknown response with
  **Check Again**. It also adds the meeting to a simulator's own calendar that is not the default
  one, finds it there, deletes it, and refuses the system's access prompt.
- The iPhone and iPad `registration-invitation`
  [Mock Mail journey](mock-mail-sessions.md) opens a Gmail invitation and accepts
  it, keeping captures of the card before and after. It also captures an invitation
  for another address, a cancellation, a weekly series, one meeting of a series, an
  ambiguous series update and an invitation Unwired can't read. Last, it captures a
  revision at a new time as **Updated** after the declined answer, accepts it,
  captures the original as an **Older version** and follows **Show Latest** back
  to the revision. Then synthetic Gmail fails the supplier walkthrough's responses
  in turn, and the journey captures **You’re offline**, **Not sent**, **Delivery
  unknown**, **Check Again** checking Sent and, after **Respond Again**, the
  sign-in Gmail needs.
- The Mac `registration-invitation` journey opens the same invitation in Dark,
  captures the card, accepts and declines it, then captures the kept answer in
  Light, accepts again and declines once more. In both appearances it captures
  each of the other invitations. In Light it then captures the revision, which
  names the declined answer, accepts it, captures the original as an **Older version**, follows
  **Show Latest** and captures each supplier walkthrough failure as on iPhone and
  iPad.
- On iPhone, iPad and the Mac, live iCloud Mail and Seznam Email mailboxes answered
  real meeting requests through the app, and each organizer received one
  `METHOD:REPLY`. On iPhone, the app also answered a synthetic meeting request from a
  mailbox on the controlled standards server entered by hand, and its organizer received
  one `METHOD:REPLY`. See the [run records](imap-mailboxes.md#certification-runs-through-the-app).
- On iPhone, a live personal Outlook.com mailbox answered a real meeting request
  with **Maybe** through the app, and the organizer received one `METHOD:REPLY` with
  `PARTSTAT=TENTATIVE`; two earlier **Accept** attempts, before the fix in
  [#3024](https://github.com/unwired-dev/product/issues/3024), reached the organizer
  with an empty calendar part
  ([run record](microsoft-mail.md#protected-outlookcom-runs)). On 8 December 2026
  the owner accepted that evidence and waived the remaining checks that need a real
  Outlook.com account
  ([#855](https://github.com/unwired-dev/product/issues/855)). Live Outlook.com runs
  on iPad and the Mac, and the iPhone run's unrun states (**Decline**, a cancelled,
  someone-else's or ambiguous invitation, a refused or unconfirmed response and
  **Check Again**), stay qualification limitations. The iPhone and iPad reader tests
  cover Outlook.com's confirmation and refused permission, the synthetic Graph
  mailbox test covers **Delivery unknown** and **Check Again**, and the shared Gmail
  tests cover the other states.
- On 31 December 2026 test code sent the Swift Outbox's answers to synthetic meeting requests
  through live mail servers, without the app or its storage. An iCloud Mail mailbox answered a
  Seznam Email organizer, and a Seznam mailbox an iCloud organizer; each received one
  `METHOD:REPLY`. In the second run the test removed the Seznam mailbox between the server's
  acceptance and the Outbox's record, and connecting it again sent nothing more. Two
  responses from iCloud reached a Gmail organizer, whose mailbox lists them as calendar mail
  reading "Accepted". Gmail filed both in Spam.
- A mailbox removed in the app while its response is sending on the Mac, iPhone and iPad,
  and a meeting that a Gmail organizer made in Google Calendar showing the response, remain
  required before release. Only revoking
  the device removes a mailbox mid-send, and that also removes the Mail Profile's
  mail, so no Mock Mail journey can show it.
