# Google Calendar

The Swift apps for iPhone, iPad and Mac read Google calendars beside mail
([#1703](https://github.com/unwired-dev/product/issues/1703)) and add events to them
([#1749](https://github.com/unwired-dev/product/issues/1749)). Nothing here changes,
deletes or answers an event. The Expo and React Native clients have no calendar.

## Permission

Connect Calendar asks Google for its own permission, with the two scopes in the
[authorization inventory](google-registration.md#what-the-hosts-request). It
suggests the Mail Profile's Gmail address, but any Google account can connect.
One consent covers reading and adding events. A grant from before the apps added
events only reads, so its account asks to sign in again once.

- A **Calendar grant** belongs to one Google account in one Mail Profile. Other
  Profiles do not see its calendars or events. Removing the Profile, here or on
  another device, removes the grant as the removal arrives. Its cached events
  leave when the app next updates its Profiles or opens, without the calendar
  being shown and also without a mailbox.
- The grant is separate from the mailbox. Declining it, disconnecting it or
  losing it leaves Gmail as it was, and removing the mailbox leaves the calendar.
  Google merges the permissions of one account, so a Gmail credential can carry
  Calendar scopes; the apps still read calendars only with a Calendar grant.
- Disconnecting forgets the grant and everything read with it on this device.
  The apps do not revoke it at Google, because Google revokes an account's
  permissions together and Gmail would end too. The person can remove both in
  their Google Account.
- A new grant selects the account's own calendar. The person chooses the others.
  The apps read events only for selected calendars, and drop the events of a
  calendar that is no longer selected. When the device cannot delete them, such as
  with a full disk, that calendar can be chosen again only once they are deleted.

## Reading and freshness

The device talks to Google directly. The grant, the calendar list and the events
stay on the device, encrypted as [storage](private-inbox-storage.md) describes,
and do not synchronize to the person's other devices.

While a window shows the calendar, it reads the shown week again every five
minutes, and at once on Refresh or pull to refresh. Moving to another week shows
what the device holds, then reads it. The device keeps the four most recently
read 28-day blocks of each calendar, and an open app also those it read before.
Blocks overlap by two days, where the newest read decides which events still
exist. A damaged cache is removed and read again. Windows that show the same week share one
read, which stops when the last of them closes, moves on or changes its Profile.
That includes a read that the person asked for in one of them. Settings reads only the lists of
calendars, never events. When an account's list,
or this device's own record of the accounts, cannot be read, Settings says so and
offers Retry.

A selected calendar that its account no longer lists keeps its last name in the
lists of calendars. It leaves them with the next list after the person unselects
it. One that no list saved on this device names, as before the first list
arrives, shows by its Google ID, which for an account's own calendar is its
address.

Each account reports its own state, and its cached events stay visible:

| State                           | What the calendar says                                                     |
| ------------------------------- | -------------------------------------------------------------------------- |
| Read successfully               | How long ago the oldest of the shown days was read                         |
| Offline or a failed read        | In that week, that the account could not be updated, and the time it shows |
| Permission expired or removed   | Sign In for that account; no request until the person does so              |
| Days that were never read       | That they are not loaded, never that the day is free                       |
| No connection, or none selected | Connect Calendar, or Choose Calendars                                      |

Setting the device's clock changes neither that age nor when the next read is due.
Only an app that opens before the time of its last read says at what time that was,
not how long ago, until the next read. An app that was closed until the clock passed
that time again cannot tell, and counts from the clock.

Notices take at most two fifths of the pane and scroll beyond that. One calendar's
failure does not hide the others. Events that the person declined
do not show. Times use the device's time zone; an all-day event keeps its dates.

## Adding an event

An event is timed, all-day or covers several days. Only **Add** sends it: opening the
form, choosing a calendar or a date and closing the form contact no one.

- **Calendars:** the form offers the calendars that are shown and that Google says the
  account can add events to. It names those that are only readable. An account that
  needs its permission again offers none.
- **Dates and zone:** an all-day event is sent as dates without a time zone, so its days
  are the same everywhere. Its last day is part of it. A timed event is sent with the
  zone of the device from when the form opened.
- **People:** an event has no guests, and each request tells Google to mail no one.
- **Once only:** the event gets its ID when the form opens, and every try sends the same
  one. When no answer arrives, or Google's answer can follow a save, the form says that
  the event may have been added and keeps its fields as they are. Another try first looks
  for that ID, and sends the event only when Google does not have it. When the event was
  deleted or moved to another calendar since, the form says so and does not add it again.
- **Refused:** nothing is added when the calendar is gone or became read-only, when the
  device is offline, or when Google refuses. The form keeps what was entered, and a
  calendar that refused takes no more events until its account lists it again. A permission
  that Google withdrew asks the person to sign in again, also from the form.
- **Disconnected meanwhile:** an account that is disconnected before the request starts
  receives nothing. Unselecting a calendar only hides it, so an event that was added just
  before can still reach it. An unconfirmed event whose calendar is gone or unselected
  cannot be looked for: the form says to look in Google Calendar.
- **Same name:** a calendar that shares its name with another one of the account shows its
  Google calendar ID too.

The saved event shows at once and stays visible offline. The next read decides what
Google has.

## Where it is

Calendar follows Pins in the sidebar and in iPhone's Mailboxes. iPhone shows a
week or a [month](#the-month-on-iphone-and-ipad) to choose a day from and the rest of the day's
week as a list, or one day where a large iPhone in landscape has room for the sidebar. iPad and Mac
show a [week or a day](#the-week-on-ipad-and-mac), and iPad also a month. iPad opens a small month
and the calendars from
the button beside the month's name, and Mac keeps them in the middle column. On iPad an event shorter than 44pt
also takes touches from the free space around it, and the small month keeps the
37pt days of its frame. Settings › Calendar connects,
selects and disconnects calendars for every Mail Profile. iPhone and iPad open a
Profile's calendar once it has a mailbox, and Settings says so where it has none.
After the last mailbox is removed they open Settings no more, so the page that adds
one offers Calendar, which selects and disconnects calendars as Settings does.

[#1754](https://github.com/unwired-dev/product/issues/1754) owns the display settings.

## The week on iPad and Mac

The calendar opens on the current week. Day and Week above it change
how much shows, beside the place and short name of the device's time zone. On iPad a swipe to
the side, or VoiceOver's three-finger swipe, shows the week or the day before or after. A day in
the small month opens its week, whose row is marked there. Both choices last as long
as the window's Profile.

- **All-day events** stand above the hours and run over the days they cover.
- **Overlapping events** share the width of their day.
- **Narrow windows:** a day too narrow for its name beside its date shows the date below it.
  Where only such a day is not loaded, the message that names its account spans the week.
- **Clock changes:** every event is where clocks show its time, because the seven days
  share one column of hours. No event begins in a skipped hour, though one can run through
  it. The two passes of a repeated hour share one place, all of which an event from one pass
  into the other takes up. Times in that hour name their zone, such as 2:15 CEST. The one-day
  view counts the hours that really pass instead.
- **Incomplete weeks:** the days that an account has not read are shaded and name that
  account, below any event that would cover the name, or over the rest of a long one where
  events leave it no place, but never over an event's title and time. Where titles fill
  those days, only the shading, the day headings and any notice tell. An account that is
  loading is named before one that failed, which has a notice. The events of other
  calendars stay visible on them. The line below the calendars that says how old the
  events are leaves out accounts that could not refresh: they have their own, with the
  time of what they show.
- **Keyboard, on the Mac:** Tab reaches the events. Up and Down move through a day, and Left and
  Right to the nearest time on the next day that has an event. Return or Space opens
  the details beside the event, and Escape closes them.
- **VoiceOver:** each day is a heading that says when it has no events or is not loaded,
  and an event says its date with its time.

On the Mac, the Calendar row's context menu opens the Profile's calendar in a new window, and
Settings › Calendar.

## The month on iPhone and iPad

The month, the week and the day keep one selected day. A month shows whole weeks, so it can begin
and end with days of its neighbors, and a tap on one of those brings its month. A swipe to the side
shows the month before or after, on the same day of it or the last one of a shorter month.

- **iPhone:** the month's name above the week opens the month in its place and closes it again. A dot
  stands below a day for each calendar with events on it, for up to three. The month scrolls with
  the list. Today is beside the name once another day is selected.
- **iPad:** Month is beside Day and Week. All-day events run over their days, each on one line. The
  others take the lines that these leave free on their day, also one between two all-day events, so
  that as many as possible fit, and show their start. A day with more than fits says how many more
  it has. A tap anywhere in a day lists its events, where one opens its details and Show Day opens
  the day.
- **Incomplete months:** the days that an account has not read are shaded. iPad names the account and
  the dates in the week with the most room, and iPhone above the list. Where none of an account's
  days were read, its notice says so without dates. Google is read for all of the month's weeks at
  once.
- **VoiceOver:** each day is a button that says its events, that it has none or that it is not
  loaded.

## Checks

The pilot's fixture answers like Google and contacts no server. Launch it with
`-CalendarFixture` and `connected`, `unconnected`, `expired` or `offline`. With `unsaved`,
`unconfirmed` or `revoked` the first new event fails that way. The fixture does
not show that Google accepts the scopes or the events. Check that with a
[test account](gmail-provider-test-tenant.md) and the testing project, which needs
the Google Calendar API enabled beside the scopes. Those grants expire after seven
days.
