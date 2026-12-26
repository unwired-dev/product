import type { Translate } from '@private-email/localization';

import * as Arr from 'effect/Array';
import * as DateTime from 'effect/DateTime';
import * as Effect from 'effect/Effect';
import * as Option from 'effect/Option';
import * as Semaphore from 'effect/Semaphore';

import type { Draft, Recipient } from './draft-model.ts';
import type { ImapInbox } from './imap-inbox.ts';
import type { GmailInbox, SendOutcome } from './inbox-store.ts';
import type {
  AnsweredRevision,
  InvitationAnswer,
} from './invitation-record.ts';
import type { InvitationResponse } from './mailbox-document.ts';
import type { BodyDocument } from './message-body.ts';
import type { Outbox, OutboxSnapshotEntry } from './outbox.ts';
import type { MailProvider } from './registration-snapshot.ts';

import { firstNameOf } from './drafts.ts';
import { imapPresetOf } from './imap-setup.ts';
import { listedMessage } from './inbox-store.ts';
import { sameMeeting } from './invitation-record.ts';
import {
  boundaryOf,
  outgoingMessage,
  randomBoundary,
  sendableAddress,
} from './outgoing-message.ts';
import { instantAt, wallClock } from './wall-clock.ts';
import { windowsZones } from './windows-zones.ts';
import { zoneLinks } from './zone-links.ts';

// The response a person chooses for a meeting invitation, as its iCalendar participation status.
export type InvitationChoice = 'accepted' | 'tentative' | 'declined';

// An event time as an instant; an all-day date is its UTC midnight.
export type InvitationTime = Readonly<{ at: number; allDay: boolean }>;

export type InvitationDetails = Readonly<{
  summary?: string;
  start: InvitationTime;
  end?: InvitationTime;
  location?: string;
  organizer: Recipient;
  // The IANA zone a timed start names with its TZID, the organizer's own as far as the invitation
  // tells; a UTC or all-day start names none.
  zone?: string;
  // Every meeting's start, the first included, when the invitation is a weekly series.
  starts?: readonly number[];
  // The original start of the one meeting of a series the invitation is for (its RECURRENCE-ID),
  // which identifies that meeting.
  recurrence?: number;
  // That start's wall-clock time as if in UTC, when it names a time zone.
  recurrenceWallClock?: number;
}>;

// One iCalendar content line: its name, its raw parameters and its value.
type Line = Readonly<{
  name: string;
  parameters: readonly string[];
  value: string;
}>;

// An invitation to one meeting, a weekly series or one meeting of a series, addressed to the owning
// mailbox, with what its reply repeats.
export type Invitation = Readonly<{
  kind: 'invited';
  details: InvitationDetails;
  // The owning mailbox's address, which the invitation names as an attendee.
  address: string;
  // Every attendee address, lowercase.
  attendees: readonly string[];
  uid: string;
  sequence: number;
  // The received message it answers and its Message-ID header, for threading.
  message: string;
  messageId?: string;
  lines: Readonly<{
    organizer: Line;
    attendee: Line;
    summary?: Line;
  }>;
}>;

// What a received message's calendar part offers: nothing, a response the owning mailbox can
// send, a meeting that names only other addresses, a cancelled meeting, a series update that
// doesn't say which of its meetings it changes, or an invitation Unwired cannot read.
type InvitationOffer =
  | Invitation
  | Readonly<{
      kind: 'elsewhere';
      details: InvitationDetails;
      invited: readonly string[];
    }>
  | Readonly<{ kind: 'cancelled'; details: InvitationDetails }>
  | Readonly<{ kind: 'ambiguous'; details: InvitationDetails }>
  | Readonly<{ kind: 'unreadable' }>;

const unreadable = { kind: 'unreadable' } as const;

// Unfolded content lines; a parameter value may quote `;`, `:` and `,`. Parameter names are
// tokens and unquoted values hold no comma, so no alternatives overlap and a damaged line
// fails in linear time.
const contentLines = (text: string): readonly Line[] | undefined => {
  const lines: Line[] = [];
  for (const raw of text
    .replaceAll(/\r?\n[ \t]/gu, '')
    .trimEnd()
    .split(/\r?\n/u)) {
    const match =
      /^(?<name>[A-Za-z0-9-]+)(?<parameters>(?:;[A-Za-z0-9-]+=(?:"[^"]*"|[^:";,]*)(?:,(?:"[^"]*"|[^:";,]*))*)*):(?<value>.*)$/u.exec(
        raw,
      );
    if (match === null || raw.includes('\r') || raw.includes('\0')) {
      return undefined;
    }
    lines.push({
      name: (match[1] ?? '').toUpperCase(),
      parameters: Array.from(
        (match[2] ?? '').matchAll(/;(?<parameter>[^";]*(?:"[^"]*"[^";]*)*)/gu),
        (parameter) => parameter[1] ?? '',
      ),
      value: match[3] ?? '',
    });
  }
  return lines;
};

const parameterOf = (line: Line, name: string) => {
  const found = line.parameters.find((parameter) =>
    parameter.toUpperCase().startsWith(`${name}=`),
  );
  return found?.slice(name.length + 1).replaceAll(/^"|"$/gu, '');
};

const text = (value: string) =>
  value.replaceAll(/\\(?<escaped>[\\;,nN])/gu, (_, escaped: string) =>
    escaped.toLowerCase() === 'n' ? '\n' : escaped,
  );

const addressOf = (line: Line) => {
  const match =
    /^mailto:(?<address>[A-Za-z0-9.!#$%&'*+/=?^_`{|}~-]+@[A-Za-z0-9.-]+)$/iu.exec(
      line.value.trim(),
    );
  return match?.[1];
};

const recipientOf = (line: Line): Recipient | undefined => {
  const address = addressOf(line);
  const name = parameterOf(line, 'CN');
  if (address === undefined) {
    return undefined;
  }
  return name === undefined || name === '' ? { address } : { name, address };
};

// A local DATE-TIME's zone: its TZID, as the IANA zone of a Windows ID that Exchange writes.
const zoneOf = (line: Line) => {
  const id = parameterOf(line, 'TZID');
  return id !== undefined && Object.hasOwn(windowsZones, id)
    ? windowsZones[id]
    : id;
};

// A DATE-TIME in the IANA zone `zone`, or undefined for a missing or unknown zone.
const zonedTime = (
  naive: number,
  zone: string | undefined,
): InvitationTime | undefined => {
  if (zone === undefined) {
    return undefined;
  }
  return wallClock(zone).pipe(
    Option.map((clock) => ({ at: instantAt(clock, naive), allDay: false })),
    Option.getOrUndefined,
  );
};

const dateTime =
  /^(?<year>\d{4})(?<month>\d{2})(?<day>\d{2})(?:T(?<hour>\d{2})(?<minute>\d{2})(?<second>\d{2})(?<utc>Z?))?$/u;

const sameDate = (date: Date, parts: readonly number[]) =>
  [
    date.getUTCFullYear(),
    date.getUTCMonth(),
    date.getUTCDate(),
    date.getUTCHours(),
    date.getUTCMinutes(),
    date.getUTCSeconds(),
  ].every((part, index) => part === parts[index]);

// DATE must be declared; a TZID belongs only to a local DATE-TIME.
const supportedTime = (line: Line, allDay: boolean, utc: boolean) => {
  const value = parameterOf(line, 'VALUE')?.toUpperCase();
  const hasZone = parameterOf(line, 'TZID') !== undefined;
  if (allDay) {
    return value === 'DATE' && !hasZone;
  }
  return (value === undefined || value === 'DATE-TIME') && !(hasZone && utc);
};

// A DATE, a UTC DATE-TIME or a DATE-TIME in an IANA or Windows zone; floating and unknown-zone
// times are unreadable.
const timeOf = (line: Line | undefined): InvitationTime | undefined => {
  const match = dateTime.exec(line?.value.trim() ?? '');
  if (line === undefined || match === null) {
    return undefined;
  }
  const [, year, month, day, hour, minute, second, utc] = match;
  const [y = 0, mo = 1, d = 1, h = 0, mi = 0, se = 0] = [
    year,
    month,
    day,
    hour,
    minute,
    second,
  ].map((field) => Number(field ?? 0));
  const naive = Date.UTC(y, mo - 1, d, h, mi, se);
  if (
    !sameDate(new Date(naive), [y, mo - 1, d, h, mi, se]) ||
    !supportedTime(line, hour === undefined, utc === 'Z')
  ) {
    return undefined;
  }
  return hour === undefined || utc === 'Z'
    ? { at: naive, allDay: hour === undefined }
    : zonedTime(naive, zoneOf(line));
};

const recurring = new Set(['RDATE', 'EXDATE']);

// Each property line's calendar or top-level component scope, and how many top-level events the
// calendar has. Deeper components cannot supply meeting properties.
const scoped = (lines: readonly Line[]) => {
  const stack: string[] = [];
  // Advance only through matching components in one outer calendar.
  const advance = (line: Line) => {
    if (line.name === 'BEGIN') {
      if (stack.length === 0 && line.value.toUpperCase() !== 'VCALENDAR') {
        return false;
      }
      stack.push(line.value.trim().toUpperCase());
      return true;
    }
    if (line.name === 'END') {
      return stack.pop() === line.value.trim().toUpperCase();
    }
    return stack.length > 0;
  };
  const properties: Array<{ path: readonly string[]; line: Line }> = [];
  const components: Array<readonly string[]> = [];
  for (const line of lines) {
    if (!advance(line)) {
      return undefined;
    }
    const path = stack.length <= 2 ? [...stack] : [];
    if (line.name === 'BEGIN') {
      components.push(path);
    } else if (line.name !== 'END') {
      properties.push({ path, line });
    }
  }
  return stack.length === 0 &&
    components.filter((path) => path.length === 1).length === 1
    ? {
        properties,
        events: components.filter((path) => path[1] === 'VEVENT').length,
      }
    : undefined;
};

// The single top-level event of a `METHOD:REQUEST` or `METHOD:CANCEL` calendar with its method,
// or undefined for anything else.
const calendarEvent = (lines: readonly Line[] | undefined) => {
  const calendar = lines === undefined ? undefined : scoped(lines);
  if (calendar === undefined) {
    return undefined;
  }
  const { properties, events } = calendar;
  const methods = properties
    .filter(({ path, line }) => path.length === 1 && line.name === 'METHOD')
    .map(({ line }) => line.value.trim().toUpperCase());
  const versions = properties.filter(
    ({ path, line }) => path.length === 1 && line.name === 'VERSION',
  );
  const method = methods.join(',');
  return (method === 'REQUEST' || method === 'CANCEL') &&
    events === 1 &&
    versions.length === 1 &&
    versions[0]?.line.value === '2.0'
    ? {
        method,
        event: properties
          .filter(({ path }) => path[1] === 'VEVENT')
          .map(({ line }) => line),
      }
    : undefined;
};

const find = (event: readonly Line[], name: string) =>
  event.find((line) => line.name === name);

// A non-negative SEQUENCE, 0 when absent.
const sequenceOf = (event: readonly Line[]) => {
  const value = find(event, 'SEQUENCE')?.value.trim() ?? '0';
  const sequence = Number(value);
  return /^\d+$/u.test(value) && Number.isSafeInteger(sequence)
    ? sequence
    : undefined;
};

// The ORGANIZER line and its recipient.
const organizerOf = (event: readonly Line[]) => {
  const line = find(event, 'ORGANIZER');
  const recipient = line === undefined ? undefined : recipientOf(line);
  return recipient === undefined || line === undefined
    ? undefined
    : { line, recipient };
};

const second = 1000;
const day = 24 * 60 * 60 * second;

// An all-day meeting lasts whole weeks or days; a timed one only hours, minutes and seconds,
// whose length doesn't change across a daylight-saving shift.
const durations = {
  allDay: {
    pattern: /^\+?P(?:(?<weeks>\d+)W|(?<days>\d+)D)$/u,
    units: [7 * day, day],
  },
  timed: {
    pattern:
      /^\+?PT(?:(?<hours>\d+)H)?(?:(?<minutes>\d+)M)?(?:(?<seconds>\d+)S)?$/u,
    units: [60 * 60 * second, 60 * second, second],
  },
};

// The end a DURATION gives `start`.
const durationEnd = (
  line: Line,
  start: InvitationTime,
): InvitationTime | undefined => {
  const { pattern, units } = start.allDay ? durations.allDay : durations.timed;
  const match = pattern.exec(line.value.trim());
  return match === null
    ? undefined
    : DateTime.make(
        units.reduce(
          (at, unit, index) => at + Number(match[index + 1] ?? 0) * unit,
          start.at,
        ),
      ).pipe(
        Option.map((end) => ({
          at: DateTime.toEpochMillis(end),
          allDay: start.allDay,
        })),
        Option.getOrUndefined,
      );
};

// The meeting's end from DTEND or DURATION, never both; `null` when it has neither.
const endOf = (
  event: readonly Line[],
  start: InvitationTime,
): InvitationTime | null | undefined => {
  const dtend = find(event, 'DTEND');
  const length = find(event, 'DURATION');
  if (dtend === undefined && length === undefined) {
    return null;
  }
  if (dtend !== undefined && length !== undefined) {
    return undefined;
  }
  const end = length === undefined ? timeOf(dtend) : durationEnd(length, start);
  return end === undefined || end.allDay !== start.allDay || end.at <= start.at
    ? undefined
    : end;
};

const weekdays = ['SU', 'MO', 'TU', 'WE', 'TH', 'FR', 'SA'] as const;

// A UTC time an UNTIL names.
const untilOf = (value: string) => {
  const until = timeOf({ name: 'UNTIL', parameters: [], value });
  return until?.allDay === false ? until.at : undefined;
};

// What each part of a readable weekly series rule may say; any other part is unreadable. Up to
// 9999 meetings keeps the last one a valid date.
const readableParts: Readonly<
  Record<string, (value: string, weekday: string | undefined) => boolean>
> = {
  FREQ: (value) => value === 'WEEKLY',
  INTERVAL: (value) => value === '1',
  BYDAY: (value, weekday) => value === weekday,
  WKST: (value) => weekdays.some((weekday) => weekday === value),
  COUNT: (value) => /^[1-9]\d{0,3}$/u.test(value),
  UNTIL: (value) => untilOf(value) !== undefined,
};

// The parts of a weekly rule on `weekday` that ends at an UNTIL or after a COUNT, or undefined for
// any other rule.
const weeklyRule = (value: string, weekday: string | undefined) => {
  const parts = value
    .trim()
    .toUpperCase()
    .split(';')
    .map((part) => part.split('='));
  const rule = new Map(parts.map(([name = '', part = '']) => [name, part]));
  const readable = parts.every(
    ([name = '', part, ...rest]) =>
      part !== undefined &&
      rest.length === 0 &&
      readableParts[name]?.(part, weekday) === true,
  );
  return readable &&
    rule.size === parts.length &&
    rule.has('FREQ') &&
    rule.has('COUNT') !== rule.has('UNTIL')
    ? rule
    : undefined;
};

// The weekday of a timed meeting's declared start and when each week of its series starts: the
// first at the meeting's start, each later one at the declared wall-clock time 7 days on, or
// undefined when its zone skips that time.
const weeklyStarts = (dtstart: Line | undefined, start: InvitationTime) => {
  const [y = 0, mo = 1, d = 1, h = 0, mi = 0, se = 0] = (
    dateTime.exec(dtstart?.value.trim() ?? '') ?? []
  )
    .slice(1, 7)
    .map(Number);
  const zoneName = (dtstart && zoneOf(dtstart)) ?? 'UTC';
  const clock = wallClock(zoneName).pipe(Option.getOrUndefined);
  if (dtstart === undefined || start.allDay || clock === undefined) {
    return undefined;
  }
  const cache = new Map<number, number | undefined>();
  const at = (week: number) => {
    if (cache.has(week)) {
      return cache.get(week);
    }
    const naive = Date.UTC(y, mo - 1, d + 7 * week, h, mi, se);
    if (zoneName === 'UTC') {
      cache.set(week, naive);
      return naive;
    }
    const meeting = instantAt(clock, naive);
    const resolved = clock(meeting) === naive ? meeting : undefined;
    cache.set(week, resolved);
    return resolved;
  };
  return {
    weekday: new Date(Date.UTC(y, mo - 1, d)).getUTCDay(),
    at: (week: number) => (week === 0 ? start.at : at(week)),
  };
};

// How many weeks after the first meeting a readable rule's last one starts; negative when an UNTIL
// comes before the first. `at` is undefined for a week whose wall-clock time a daylight-saving gap
// skips, which a COUNT doesn't count.
const lastWeekOf = (
  rule: ReadonlyMap<string, string>,
  start: InvitationTime,
  at: (week: number) => number | undefined,
) => {
  const count = rule.get('COUNT');
  if (count !== undefined) {
    let week = -1;
    let left = Number(count);
    while (left > 0) {
      week += 1;
      left -= at(week) === undefined ? 0 : 1;
    }
    return week;
  }
  const until = untilOf(rule.get('UNTIL') ?? '') ?? start.at;
  // Past an UNTIL, step back: a daylight-saving shift moves a meeting by hours, never by a week.
  let week = Math.floor((until - start.at) / (7 * day)) + 1;
  while (week >= 0 && (at(week) ?? Number.POSITIVE_INFINITY) > until) {
    week -= 1;
  }
  return week;
};

// The most meetings a readable series holds, whether a COUNT or an UNTIL ends it, which bounds the
// work of listing them.
const maxMeetings = 9999;

// Each meeting's start through the last week, or undefined for none or more than the most.
const meetingsOf = (last: number, at: (week: number) => number | undefined) => {
  const meetings: number[] = [];
  for (
    let week = 0;
    week <= last && meetings.length <= maxMeetings;
    week += 1
  ) {
    const meeting = at(week);
    if (meeting !== undefined) {
      meetings.push(meeting);
    }
  }
  return meetings.length === 0 || meetings.length > maxMeetings
    ? undefined
    : meetings;
};

// A timed meeting's weekly series: {} without a rule, undefined for a rule it can't read.
const seriesOf = (
  event: readonly Line[],
  start: InvitationTime,
): Readonly<{ starts?: readonly number[] }> | undefined => {
  const rrule = find(event, 'RRULE');
  if (rrule === undefined) {
    return {};
  }
  const starts = weeklyStarts(find(event, 'DTSTART'), start);
  const rule =
    starts === undefined
      ? undefined
      : weeklyRule(rrule.value, weekdays[starts.weekday]);
  if (starts === undefined || rule === undefined) {
    return undefined;
  }
  const meetings = meetingsOf(lastWeekOf(rule, start, starts.at), starts.at);
  return meetings === undefined ? undefined : { starts: meetings };
};

// One meeting of a series: its RECURRENCE-ID's instant, of the same value type as DTSTART. {}
// without one, undefined for a range of meetings, which it can't read.
const recurrenceOf = (
  event: readonly Line[],
  start: InvitationTime,
):
  | Pick<InvitationDetails, 'recurrence' | 'recurrenceWallClock'>
  | undefined => {
  const line = find(event, 'RECURRENCE-ID');
  if (line === undefined) {
    return {};
  }
  const time = timeOf(line);
  if (
    time === undefined ||
    time.allDay !== start.allDay ||
    parameterOf(line, 'RANGE') !== undefined
  ) {
    return undefined;
  }
  // None for a date or a time already in UTC.
  const wallClockTime = timeOf({
    ...line,
    parameters: [],
    value: `${line.value.trim()}Z`,
  });
  return {
    recurrence: time.at,
    ...(wallClockTime === undefined
      ? {}
      : { recurrenceWallClock: wallClockTime.at }),
  };
};

// The IANA zone a timed start names with its TZID; a UTC or all-day start names none.
const zoneOfStart = (event: readonly Line[], start: InvitationTime) => {
  const line = find(event, 'DTSTART');
  const zone = start.allDay || line === undefined ? undefined : zoneOf(line);
  return zone === undefined ? {} : { zone };
};

const detailsOf = (
  event: readonly Line[],
  start: InvitationTime,
  organizer: Recipient,
): InvitationDetails | undefined => {
  const end = endOf(event, start);
  const series = seriesOf(event, start);
  const recurrence = recurrenceOf(event, start);
  if (end === undefined || series === undefined || recurrence === undefined) {
    return undefined;
  }
  const summary = find(event, 'SUMMARY');
  const location = find(event, 'LOCATION');
  return {
    ...(summary === undefined ? {} : { summary: text(summary.value) }),
    start,
    ...(end === null ? {} : { end }),
    ...(location === undefined ? {} : { location: text(location.value) }),
    organizer,
    ...zoneOfStart(event, start),
    ...series,
    ...(series.starts === undefined ? recurrence : {}),
  };
};

// A meeting's, weekly series' or one series meeting's identity and details; another recurrence or a
// meeting missing its UID, organizer or start is unreadable.
const meetingOf = (event: readonly Line[]) => {
  const uid = find(event, 'UID')?.value.trim() ?? '';
  const organizer = organizerOf(event);
  const start = timeOf(find(event, 'DTSTART'));
  const sequence = sequenceOf(event);
  const singletons = [
    'UID',
    'SEQUENCE',
    'DTSTART',
    'DTEND',
    'DURATION',
    'ORGANIZER',
    'SUMMARY',
    'LOCATION',
    'RRULE',
    'RECURRENCE-ID',
  ];
  if (
    event.some((line) => recurring.has(line.name)) ||
    singletons.some(
      (name) => event.filter((line) => line.name === name).length > 1,
    ) ||
    uid === '' ||
    organizer === undefined ||
    start === undefined ||
    sequence === undefined
  ) {
    return undefined;
  }
  const details = detailsOf(event, start, organizer.recipient);
  if (details === undefined) {
    return undefined;
  }
  return {
    uid,
    sequence,
    details,
    organizerLine: organizer.line,
    summary: find(event, 'SUMMARY'),
  };
};

// The message's invitation for the owning mailbox `address`. The attendee is never guessed: only
// an ATTENDEE whose address is the mailbox's own can be answered.
export function invitationOf(
  document: Pick<BodyDocument, 'id' | 'calendar' | 'headers'>,
  address: string,
): InvitationOffer | undefined {
  if (document.calendar === undefined) {
    return undefined;
  }
  const calendar = calendarEvent(contentLines(document.calendar));
  const meeting =
    calendar === undefined ? undefined : meetingOf(calendar.event);
  if (calendar === undefined || meeting === undefined) {
    return unreadable;
  }
  const { method, event } = calendar;
  const { uid, sequence, details, organizerLine, summary } = meeting;
  // A cancellation's STATUS can only be CANCELLED, even when its meeting is ambiguous.
  const statuses = event.filter((line) => line.name === 'STATUS');
  if (
    method === 'CANCEL' &&
    (statuses.length > 1 ||
      statuses.some((line) => line.value.trim().toUpperCase() !== 'CANCELLED'))
  ) {
    return unreadable;
  }
  // A RECURRENCE-ID beside a rule names one meeting yet carries the whole series, so neither a
  // response nor a change can be matched to a meeting.
  if (
    details.starts !== undefined &&
    find(event, 'RECURRENCE-ID') !== undefined
  ) {
    return { kind: 'ambiguous', details };
  }
  // A cancellation needs no attendee: there is nothing to answer.
  if (method === 'CANCEL') {
    return { kind: 'cancelled', details };
  }
  const attendees = event.filter((line) => line.name === 'ATTENDEE');
  const attendee = attendees.find(
    (line) => addressOf(line)?.toLowerCase() === address.toLowerCase(),
  );
  if (attendee === undefined) {
    return {
      kind: 'elsewhere',
      details,
      invited: attendees.flatMap((line) => {
        const invited = addressOf(line);
        return invited === undefined ||
          invited.toLowerCase() === details.organizer.address.toLowerCase()
          ? []
          : [invited];
      }),
    };
  }
  const messageId = document.headers?.messageId?.trim();
  return {
    kind: 'invited',
    details,
    address,
    attendees: attendees.flatMap(
      (line) => addressOf(line)?.toLowerCase() ?? [],
    ),
    uid,
    sequence,
    message: document.id,
    ...(messageId === undefined || messageId === '' ? {} : { messageId }),
    lines: {
      organizer: organizerLine,
      attendee,
      ...(summary === undefined ? {} : { summary }),
    },
  };
}

// The Profile's other mailboxes the invitation also names. Each copy responds only for its own
// mailbox, so these are listed, never answered for.
export const alsoInvited = <M extends Readonly<{ address?: string }>>(
  invitation: Invitation,
  mailboxes: readonly M[],
) =>
  mailboxes.filter((mailbox): mailbox is M & Readonly<{ address: string }> => {
    const other = mailbox.address?.toLowerCase();
    return (
      other !== undefined &&
      other !== invitation.address.toLowerCase() &&
      invitation.attendees.includes(other)
    );
  });

const partStats = {
  accepted: 'ACCEPTED',
  tentative: 'TENTATIVE',
  declined: 'DECLINED',
} as const;

const written = ({ name, parameters, value }: Line) =>
  `${[name, ...parameters].join(';')}:${value}`;

// A content line folded after 75 octets without splitting a character.
const folded = (line: string) => {
  const encoder = new TextEncoder();
  const pieces: string[] = [];
  let piece = '';
  let octets = 0;
  for (const character of line) {
    const size = encoder.encode(character).length;
    if (octets + size > (pieces.length === 0 ? 75 : 74)) {
      pieces.push(piece);
      piece = '';
      octets = 0;
    }
    piece += character;
    octets += size;
  }
  return [...pieces, piece].join('\r\n ');
};

const stamp = (at: number) =>
  new Date(at).toISOString().replaceAll(/[-:]|\.\d{3}/gu, '');

// A timed meeting is named in UTC, which needs no VTIMEZONE beside it.
const timeLine = (name: string, { at, allDay }: InvitationTime) =>
  allDay
    ? `${name};VALUE=DATE:${stamp(at).slice(0, 8)}`
    : `${name}:${stamp(at)}`;

// The iTIP REPLY for `choice`: the invitation's UID, SEQUENCE, RECURRENCE-ID and times, its
// organizer, and the owning mailbox's own attendee line with the chosen participation status.
// Exchange turns a reply sent without DTSTART into an empty part (#3024).
export function invitationReply(
  invitation: Invitation,
  choice: InvitationChoice,
  at: number,
) {
  const { attendee, organizer, summary } = invitation.lines;
  const { start, end, recurrence } = invitation.details;
  const answered: Line = {
    ...attendee,
    parameters: [
      ...attendee.parameters.filter(
        (parameter) => !/^(?:PARTSTAT|RSVP)=/iu.test(parameter),
      ),
      `PARTSTAT=${partStats[choice]}`,
    ],
  };
  return `${[
    'BEGIN:VCALENDAR',
    'PRODID:-//Unwired//Unwired Mail//EN',
    'VERSION:2.0',
    'METHOD:REPLY',
    'BEGIN:VEVENT',
    `UID:${invitation.uid}`,
    `SEQUENCE:${invitation.sequence.toString()}`,
    ...(recurrence === undefined
      ? []
      : [timeLine('RECURRENCE-ID', { at: recurrence, allDay: start.allDay })]),
    `DTSTAMP:${stamp(at)}`,
    timeLine('DTSTART', start),
    ...(end === undefined ? [] : [timeLine('DTEND', end)]),
    written(organizer),
    written(answered),
    ...(summary === undefined ? [] : [written(summary)]),
    'END:VEVENT',
    'END:VCALENDAR',
  ]
    .map(folded)
    .join('\r\n')}\r\n`;
}

// A response that may have reached the organizer.
type UnknownDelivery = Readonly<{
  kind: 'unknown' | 'checking';
  choice: InvitationChoice;
  boundary: string;
}>;

// Where a response to one invitation stands on this device. `unknown` and `checking` keep the
// sent message's boundary, which finds its Sent copy. `older` is a revision older than one this
// device answered, and `removed` one whose mailbox left Unwired while sending; neither can respond.
// An IMAP response waits in the Outbox, within the Undo Send Window (`waiting`), then until it
// can be handed to the mail server (`queued`).
export type ResponseState =
  | Readonly<{ kind: 'unanswered' }>
  | Readonly<{ kind: 'older' }>
  | Readonly<{
      kind:
        | 'waiting'
        // Still waiting in the Outbox after storage refused to take it back.
        | 'undo-refused'
        | 'queued'
        | 'sending'
        | 'refused'
        | 'removed'
        | 'offline';
      choice: InvitationChoice;
    }>
  | Readonly<{
      kind: 'authentication';
      choice: InvitationChoice;
      // An earlier delivery that is still unknown, which signing in shows again.
      unresolved?: UnknownDelivery;
    }>
  | Readonly<{ kind: 'sent'; choice: InvitationChoice; at: number }>
  | UnknownDelivery;

// The plain text a response carries beside its calendar reply, in the person's language.
type ResponseInbox = Pick<
  GmailInbox,
  | 'keepsMessageIds'
  | 'send'
  | 'findSent'
  | 'findMessage'
  | 'getSnapshot'
  | 'subscribe'
  | 'recordResponse'
>;

const unanswered: ResponseState = { kind: 'unanswered' };
const older: ResponseState = { kind: 'older' };

// Where a send leaves a response. Nothing that Gmail refused or never received waits to be sent
// later.
const outcomeState = (
  outcome: SendOutcome,
  sent: Readonly<{ choice: InvitationChoice; boundary: string; at: number }>,
): ResponseState => {
  const { choice } = sent;
  if (outcome.kind === 'sent' || outcome.kind === 'accepted') {
    return { kind: 'sent', choice, at: sent.at };
  }
  if (outcome.kind === 'unknown') {
    return { kind: 'unknown', choice, boundary: sent.boundary };
  }
  if (outcome.problem === 'authorization') {
    return { kind: 'authentication', choice };
  }
  // No other mailbox ever sends it in the removed one's place.
  if (outcome.problem === 'mailbox') {
    return { kind: 'removed', choice };
  }
  return outcome.kind === 'queued' && outcome.problem === 'offline'
    ? { kind: 'offline', choice }
    : { kind: 'refused', choice };
};

// Whether a choice may be sent now: a response under way or an older revision ignores it, an
// unknown delivery needs the person to confirm, and the confirmed choice is not sent twice.
const answerable = (
  current: ResponseState,
  choice: InvitationChoice,
  again: boolean,
) =>
  current.kind !== 'waiting' &&
  current.kind !== 'undo-refused' &&
  current.kind !== 'queued' &&
  current.kind !== 'sending' &&
  current.kind !== 'older' &&
  current.kind !== 'removed' &&
  current.kind !== 'checking' &&
  (current.kind === 'unknown') === again &&
  !(current.kind === 'sent' && current.choice === choice);

// The revision a response to `invitation` answers.
const answeredRevision = ({
  uid,
  sequence,
  details: { recurrence, recurrenceWallClock },
}: Invitation): AnsweredRevision => ({
  uid,
  sequence,
  ...(recurrence === undefined ? {} : { recurrence }),
  ...(recurrenceWallClock === undefined ? {} : { recurrenceWallClock }),
  zoned: true,
});

// The earlier delivery of `state` that is still unknown, which a refused sign-in keeps.
const unresolvedOf = (state: ResponseState) => {
  if (state.kind === 'authentication') {
    return state.unresolved;
  }
  return state.kind === 'unknown' ? state : undefined;
};

// Where a further response leaves an earlier delivery that is still unknown: one that was not sent
// resolves nothing.
const stillUnresolved = (
  state: ResponseState,
  unresolved: UnknownDelivery,
): ResponseState => {
  if (state.kind === 'authentication') {
    return { ...state, unresolved };
  }
  return state.kind === 'refused' || state.kind === 'offline'
    ? unresolved
    : state;
};

// The record that restores `state` after relaunch; other states are not recorded. It keeps the
// time it answered, so a later revision can say what changed, and the message it answered, which
// an older revision opens.
const responseOf = (
  invitation: Invitation,
  state: ResponseState,
): InvitationResponse | undefined => {
  const { start, end } = invitation.details;
  const revision = {
    ...answeredRevision(invitation),
    start,
    ...(end === undefined ? {} : { end }),
    message: invitation.message,
  };
  if (state.kind === 'sent') {
    return { kind: 'sent', ...revision, choice: state.choice, at: state.at };
  }
  return state.kind === 'unknown'
    ? {
        kind: 'unknown',
        ...revision,
        choice: state.choice,
        boundary: state.boundary,
      }
    : undefined;
};

// A confirmed response to an earlier revision of an invitation, and the time it answered.
export type EarlierResponse = Readonly<{
  choice: InvitationChoice;
  start: InvitationTime;
  end?: InvitationTime;
}>;

const timed = (
  record: InvitationResponse,
): record is Extract<InvitationResponse, { kind: 'sent' }> & EarlierResponse =>
  record.kind === 'sent' &&
  record.start !== undefined &&
  // An all-day time names no zone, so older builds read it correctly.
  (record.zoned === true || record.start.allDay);

const sameTime = (
  a: InvitationTime | undefined,
  b: InvitationTime | undefined,
) => a?.at === b?.at && a?.allDay === b?.allDay;

// A revision of the meeting is a new invitation to answer, so its sequence is part of the key, as
// is the one meeting of a series it is for.
const keyOf = (invitation: Invitation) =>
  `${invitation.address.toLowerCase()}\u0000${invitation.uid}\u0000${invitation.sequence}\u0000${invitation.details.recurrence ?? ''}`;

const replySubject = (subject: string) =>
  /^\s*re:/iu.test(subject) ? subject : `Re: ${subject}`;

const domainOf = (address: string) =>
  address.slice(address.lastIndexOf('@') + 1);

// The Message-ID of a response sent from a mailbox that keeps it, which finds the response in Sent:
// the token of its MIME boundary at the invited address's domain.
const sentMessageId = (boundary: string, address: string) =>
  /^=_[\da-z]+_[a-z]$/u.test(boundary)
    ? `${boundary.slice(2, -2)}@${domainOf(address)}`
    : undefined;

// The response message: a reply to the invitation, from the invited mailbox to the organizer,
// carrying the calendar reply beside its text in the person's language. An Outbox message names
// its connection and a Message-ID that finds its Sent copy, as does a message from a mailbox that
// keeps its Message-ID; Gmail assigns its own.
const responseMessage = (
  invitation: Invitation,
  {
    choice,
    t,
    received,
    connection,
    identified = false,
  }: Readonly<{
    choice: InvitationChoice;
    t: Translate;
    received: string | undefined;
    connection?: string;
    identified?: boolean;
  }>,
  at: number,
) => {
  const boundary = randomBoundary();
  const { messageId } = invitation;
  const draft: Draft = {
    id:
      connection === undefined
        ? invitation.uid
        : `${at.toString(36)}.${boundary}`,
    connection: connection ?? invitation.address,
    from: invitation.address,
    to: [invitation.details.organizer],
    cc: [],
    bcc: [],
    // Gmail keeps a reply in the invitation's conversation only when its subject matches.
    subject:
      received === undefined
        ? t(`invitation.${choice}Subject`, {
            summary: invitation.details.summary ?? t('invitation.untitled'),
          })
        : replySubject(received),
    body: [
      {
        kind: 'paragraph',
        spans: [
          {
            text: t(`invitation.${choice}Text`, {
              address: invitation.address,
            }),
          },
        ],
      },
    ],
    response: {
      kind: 'reply',
      message: invitation.message,
      ...(messageId === undefined ? {} : { inReplyTo: messageId }),
      references: messageId === undefined ? [] : [messageId],
    },
    updatedAt: at,
  };
  // An Outbox message's Message-ID names its draft, a directly sent one its MIME boundary.
  const local = connection === undefined ? boundary : draft.id;
  const { segments, size } = outgoingMessage(draft, {
    date: at,
    boundary,
    calendar: invitationReply(invitation, choice, at),
    ...(connection === undefined && !identified
      ? {}
      : { messageId: `${local}@${domainOf(invitation.address)}` }),
  });
  return {
    draft,
    segments,
    size,
    boundary: boundaryOf(segments) ?? `=_${boundary}_a`,
  };
};

// What the opened mailbox's recorded responses say about an invitation.
const recordReader = (
  getSnapshot: () => Readonly<{
    kind: string;
    address?: string | undefined;
    responses?: readonly InvitationResponse[] | undefined;
  }>,
) => {
  // The opened mailbox's recorded responses to the invitation's meeting, most recent first. One
  // meeting of a series has its own.
  const recordsOf = (invitation: Invitation) => {
    const state = getSnapshot();
    return state.kind === 'ready' &&
      state.address?.toLowerCase() === invitation.address.toLowerCase()
      ? (state.responses ?? []).filter((saved) =>
          sameMeeting(saved, answeredRevision(invitation)),
        )
      : [];
  };
  const recordOf = (invitation: Invitation) =>
    recordsOf(invitation).find(
      ({ sequence }) => sequence === invitation.sequence,
    );
  // The record of the newest other revision of the invitation's meeting that was answered.
  const newestOtherOf = (invitation: Invitation) =>
    recordsOf(invitation)
      .filter(({ sequence }) => sequence !== invitation.sequence)
      .reduce<InvitationResponse | undefined>(
        (found, record) =>
          found === undefined || record.sequence > found.sequence
            ? record
            : found,
        undefined,
      );
  // The confirmed response to the latest earlier revision, when that revision was at another time.
  const earlierOf = (invitation: Invitation): EarlierResponse | undefined => {
    // A newer answered revision makes this one an older version, which names no earlier answer.
    const latest = newestOtherOf(invitation);
    return latest !== undefined &&
      latest.sequence < invitation.sequence &&
      timed(latest) &&
      !(
        sameTime(latest.start, invitation.details.start) &&
        sameTime(latest.end, invitation.details.end)
      )
      ? latest
      : undefined;
  };
  // One state per record, so readers see the same snapshot until it changes.
  const recorded = new WeakMap<InvitationResponse, ResponseState>();
  const restored = (record: InvitationResponse): ResponseState => {
    const existing = recorded.get(record);
    if (existing !== undefined) {
      return existing;
    }
    const state: ResponseState =
      record.kind === 'sent'
        ? { kind: 'sent', choice: record.choice, at: record.at }
        : { kind: 'unknown', choice: record.choice, boundary: record.boundary };
    recorded.set(record, state);
    return state;
  };
  return { recordsOf, recordOf, newestOtherOf, earlierOf, restored };
};

// Responses to meeting invitations sent from one Gmail Inbox, shared by every window showing it.
// Each response is sent once, only after the person chooses it: a response being sent or checked
// ignores further choices, and one whose delivery is unknown is sent again only when the person
// confirms. A sent response, or one whose delivery is unknown, is recorded in the mailbox's cache
// before it is sent, so it is restored after relaunch; this run's other states stay in memory.
function createInvitationResponses(
  inbox: ResponseInbox,
  now: () => number = Date.now,
) {
  const states = new Map<string, ResponseState>();
  const listeners = new Set<() => void>();
  const set = (invitation: Invitation, state: ResponseState | undefined) => {
    if (state === undefined) {
      states.delete(keyOf(invitation));
    } else {
      states.set(keyOf(invitation), state);
    }
    for (const listener of listeners) {
      listener();
    }
  };
  const { recordsOf, recordOf, newestOtherOf, earlierOf, restored } =
    recordReader(() => inbox.getSnapshot());
  const stateOf = (invitation: Invitation) => {
    // A response to a newer revision outdates this one, whatever it answered before.
    if (
      recordsOf(invitation).some(
        ({ sequence }) => sequence > invitation.sequence,
      )
    ) {
      return older;
    }
    const record = recordOf(invitation);
    return (
      states.get(keyOf(invitation)) ??
      (record === undefined ? unanswered : restored(record))
    );
  };
  // Resolves whether the mailbox's cache now holds `response` for the invitation's revision.
  const record = async (
    invitation: Invitation,
    response: InvitationResponse | undefined,
  ) => {
    const saved = await inbox
      .recordResponse(answeredRevision(invitation), response)
      .catch(() => false);
    return saved;
  };
  const newerMessageOf = (invitation: Invitation) => {
    const newest = newestOtherOf(invitation);
    return newest !== undefined && newest.sequence > invitation.sequence
      ? newest.message
      : undefined;
  };
  const receivedOf = (message: string) => {
    const state = inbox.getSnapshot();
    return state.kind === 'ready'
      ? (listedMessage(state, message) ??
          state.found?.find(({ id }) => id === message))
      : undefined;
  };
  const send = async (
    invitation: Invitation,
    chosen: Readonly<{ choice: InvitationChoice; t: Translate }>,
    again: boolean,
  ) => {
    const current = stateOf(invitation);
    // An earlier delivery that is still unknown stays so until a response is sent or found, so every
    // further choice needs the person to confirm.
    const unresolved = unresolvedOf(current);
    if (!answerable(unresolved ?? current, chosen.choice, again)) {
      return;
    }
    // An address the Outbox would refuse is not sent directly either.
    if (
      ![invitation.address, invitation.details.organizer.address].every(
        sendableAddress,
      )
    ) {
      set(invitation, unresolved ?? { kind: 'refused', choice: chosen.choice });
      return;
    }
    const received = receivedOf(invitation.message);
    const thread = received?.threadId;
    const { segments, boundary } = responseMessage(
      invitation,
      {
        ...chosen,
        received: received?.subject,
        identified: inbox.keepsMessageIds,
      },
      now(),
    );
    set(invitation, { kind: 'sending', choice: chosen.choice });
    const previous = recordOf(invitation);
    const pending = {
      kind: 'unknown',
      choice: chosen.choice,
      boundary,
    } as const;
    // A response that cannot be recorded is not sent, so a relaunch never offers it as unanswered.
    if (!(await record(invitation, responseOf(invitation, pending)))) {
      set(invitation, unresolved ?? { kind: 'refused', choice: chosen.choice });
      return;
    }
    const outcome = await inbox
      .send({ segments, ...(thread === undefined ? {} : { threadId: thread }) })
      .catch((): SendOutcome => ({ kind: 'unknown' }));
    const state = outcomeState(outcome, {
      choice: chosen.choice,
      boundary,
      at: now(),
    });
    // The response stays busy until its outcome is recorded, so another one cannot take the
    // temporary record as the earlier one.
    if (state.kind !== 'unknown') {
      // Unless Gmail confirmed it, nothing was sent, so the earlier record is restored.
      await record(invitation, responseOf(invitation, state) ?? previous);
    }
    set(
      invitation,
      unresolved === undefined ? state : stillUnresolved(state, unresolved),
    );
  };
  return {
    subscribe: (listener: () => void) => {
      listeners.add(listener);
      // Recorded responses arrive with the mailbox's cache.
      const unsubscribe = inbox.subscribe(listener);
      return () => {
        listeners.delete(listener);
        unsubscribe();
      };
    },
    state: stateOf,
    earlier: earlierOf,
    // The message of the newest revision this device answered after `invitation`'s, while the
    // reader can open it.
    latest: (invitation: Invitation) => {
      const message = newerMessageOf(invitation);
      return message !== undefined && receivedOf(message) !== undefined
        ? message
        : undefined;
    },
    // Asks Gmail for that message when the reader cannot open it yet, as when it was archived, so
    // `latest` finds it while the mailbox still has it.
    findLatest: async (invitation: Invitation) => {
      const message = newerMessageOf(invitation);
      if (message !== undefined && receivedOf(message) === undefined) {
        await inbox.findMessage(message).catch(() => undefined);
      }
    },
    // Sends `choice` to the organizer in `t`'s language, unless a response is under way or its delivery is unknown.
    respond: (invitation: Invitation, choice: InvitationChoice, t: Translate) =>
      send(invitation, { choice, t }, false),
    // Sends `choice` after the person confirms that an unknown delivery may already have arrived.
    respondAgain: (
      invitation: Invitation,
      choice: InvitationChoice,
      t: Translate,
    ) => send(invitation, { choice, t }, true),
    // Lets the person respond again once the mailbox is signed in after Gmail refused authorization,
    // from the response recorded before it, if any.
    signedIn: (invitation: Invitation) => {
      const current = stateOf(invitation);
      if (current.kind === 'authentication') {
        set(invitation, current.unresolved);
      }
    },
    // Looks in Sent for a response whose delivery is unknown; it stays unknown unless found.
    check: async (invitation: Invitation) => {
      const current = stateOf(invitation);
      if (current.kind !== 'unknown') {
        return;
      }
      set(invitation, { ...current, kind: 'checking' });
      const found = await inbox
        .findSent(
          current.boundary,
          sentMessageId(current.boundary, invitation.address),
        )
        .catch(() => undefined);
      if (found?.kind !== 'sent' && found?.kind !== 'accepted') {
        set(invitation, current);
        return;
      }
      const sent = { kind: 'sent', choice: current.choice, at: now() } as const;
      await record(invitation, responseOf(invitation, sent));
      set(invitation, sent);
    },
  };
}

type InvitationResponses = ReturnType<typeof createInvitationResponses>;

const responsesByInbox = new WeakMap<ResponseInbox, InvitationResponses>();

// The invitation responses of `inbox`, the same for every reader of it.
export function invitationResponses(
  inbox: ResponseInbox,
  now?: () => number,
): InvitationResponses {
  const existing = responsesByInbox.get(inbox);
  if (existing !== undefined) {
    return existing;
  }
  const created = createInvitationResponses(inbox, now);
  responsesByInbox.set(inbox, created);
  return created;
}

type ResponseOutbox = Pick<
  Outbox,
  'getSnapshot' | 'subscribe' | 'respond' | 'undo' | 'check'
>;

// Where the Outbox message carrying a response stands. One the mail server accepted is still under
// way while it files its Sent copy and records it, so no further choice is offered until it leaves.
// fallow-ignore-next-line complexity -- Each Outbox state maps to one response state.
const entryState = ({
  state,
  check,
  undo,
  problem,
  message,
  invitation,
}: OutboxSnapshotEntry): ResponseState => {
  const choice = invitation?.choice ?? 'accepted';
  switch (state) {
    case 'waiting': {
      return { kind: undo === 'refused' ? 'undo-refused' : state, choice };
    }
    case 'queued':
    case 'sending': {
      return { kind: state, choice };
    }
    case 'filing': {
      return { kind: 'sending', choice };
    }
    case 'failed': {
      if (problem === 'mailbox') {
        return { kind: 'removed', choice };
      }
      return problem === 'authorization'
        ? { kind: 'authentication', choice }
        : { kind: 'refused', choice };
    }
    case 'unknown': {
      return {
        kind: check === 'checking' ? 'checking' : 'unknown',
        choice,
        boundary: boundaryOf(message.segments) ?? '',
      };
    }
    default: {
      const exhaustive: never = state;
      return exhaustive;
    }
  }
};

// What the Outbox message answering the invitation with `choice` carries for its row and record.
const answerOf = (
  invitation: Invitation,
  choice: InvitationChoice,
): InvitationAnswer => {
  const { start, end, summary } = invitation.details;
  return {
    ...answeredRevision(invitation),
    choice,
    start,
    ...(end === undefined ? {} : { end }),
    message: invitation.message,
    ...(summary === undefined ? {} : { summary }),
  };
};

// Responses to meeting invitations sent from one IMAP Inbox through the Outbox of its connection,
// shared by every window showing it. A choice waits out the Undo Send Window in the Outbox and is
// handed to the mail server once; the Outbox message says where it stands until the server accepts
// it, when the mailbox's cache records it. A response under way or whose delivery is unknown
// ignores further choices; a refused one is replaced by the next choice.
function createImapInvitationResponses(
  inbox: Pick<ImapInbox, 'getSnapshot' | 'subscribe' | 'message'>,
  outbox: ResponseOutbox,
  connection: string,
) {
  // A choice being admitted, or one the Outbox refused, in this run.
  const states = new Map<string, ResponseState>();
  const listeners = new Set<() => void>();
  const set = (invitation: Invitation, state: ResponseState | undefined) => {
    if (state === undefined) {
      states.delete(keyOf(invitation));
    } else {
      states.set(keyOf(invitation), state);
    }
    for (const listener of listeners) {
      listener();
    }
  };
  const { recordsOf, recordOf, earlierOf, restored } = recordReader(() =>
    inbox.getSnapshot(),
  );
  // This connection's Outbox messages answering the invitation's meeting, oldest first.
  const entriesOf = (invitation: Invitation) =>
    outbox
      .getSnapshot()
      .filter(
        ({ draft, invitation: answer }) =>
          draft.connection === connection &&
          draft.from.toLowerCase() === invitation.address.toLowerCase() &&
          answer !== undefined &&
          sameMeeting(answer, answeredRevision(invitation)),
      );
  const entryOf = (invitation: Invitation) =>
    Option.getOrUndefined(
      Arr.findLast(
        entriesOf(invitation),
        (entry) => entry.invitation?.sequence === invitation.sequence,
      ),
    );
  // One state per Outbox message, so readers see the same snapshot until it changes.
  const shown = new WeakMap<OutboxSnapshotEntry, ResponseState>();
  // Whether a response to a newer revision outdates this one, whatever it answered before.
  const outdated = (invitation: Invitation) =>
    recordsOf(invitation).some(
      ({ sequence }) => sequence > invitation.sequence,
    ) ||
    entriesOf(invitation).some(
      (entry) =>
        entry.state !== 'failed' &&
        (entry.invitation?.sequence ?? 0) > invitation.sequence,
    );
  const stateOf = (invitation: Invitation): ResponseState => {
    if (outdated(invitation)) {
      return older;
    }
    const pending = states.get(keyOf(invitation));
    const entry = entryOf(invitation);
    if (pending?.kind === 'waiting' || entry === undefined) {
      const record = recordOf(invitation);
      return pending ?? (record === undefined ? unanswered : restored(record));
    }
    const memo = shown.get(entry);
    if (memo !== undefined) {
      return memo;
    }
    const state = entryState(entry);
    shown.set(entry, state);
    return state;
  };
  // Builds the response and admits it to the Outbox, resolving why it was refused.
  const enqueue = (
    invitation: Invitation,
    choice: InvitationChoice,
    t: Translate,
  ) => {
    const { draft, segments, size } = responseMessage(
      invitation,
      {
        choice,
        t,
        received: inbox.message(invitation.message)?.subject,
        connection,
      },
      Date.now(),
    );
    return outbox.respond({
      draft,
      message: { segments, size },
      invitation: answerOf(invitation, choice),
    });
  };
  // Admits `choice` to the Outbox in `t`'s language, unless a response is under way, its
  // delivery is unknown or it is the confirmed choice. A refused response leaves the Outbox first.
  const admit = async (
    invitation: Invitation,
    choice: InvitationChoice,
    t: Translate,
  ) => {
    const latest = entryOf(invitation);
    // An accepted response still filing its Sent copy is under way too.
    if (
      !answerable(stateOf(invitation), choice, false) ||
      (latest !== undefined && latest.state !== 'failed')
    ) {
      return;
    }
    set(invitation, { kind: 'waiting', choice });
    if (
      latest !== undefined &&
      (await outbox.undo(latest.id, 'failed')) === false
    ) {
      set(invitation, undefined);
      return;
    }
    // Choosing the confirmed response again only takes the refused one back.
    const record = recordOf(invitation);
    if (record?.choice === choice) {
      set(invitation, undefined);
      return;
    }
    const refusal = await enqueue(invitation, choice, t);
    set(
      invitation,
      refusal === undefined ? undefined : { kind: 'refused', choice },
    );
  };
  // One choice or Undo at a time, so each sees the Outbox messages of the choices before it.
  const admission = Semaphore.makeUnsafe(1);
  const serially = (run: () => Promise<void>) =>
    Effect.runPromise(Effect.promise(run).pipe(admission.withPermit));
  return {
    subscribe: (listener: () => void) => {
      listeners.add(listener);
      // Recorded responses arrive with the mailbox's cache, and the rest with the Outbox.
      const unsubscribeInbox = inbox.subscribe(listener);
      const unsubscribeOutbox = outbox.subscribe(listener);
      return () => {
        listeners.delete(listener);
        unsubscribeInbox();
        unsubscribeOutbox();
      };
    },
    state: stateOf,
    earlier: earlierOf,
    respond: (invitation: Invitation, choice: InvitationChoice, t: Translate) =>
      serially(() => admit(invitation, choice, t)),
    // Takes a response back during the Undo Send Window, restoring the earlier state; a choice
    // still being admitted is taken back once it is. Try Again after storage refused it asks again.
    undo: async (invitation: Invitation) => {
      if (entryOf(invitation)?.state !== 'waiting') {
        await serially(() => Promise.resolve());
      }
      const entry = entryOf(invitation);
      if (entry?.state === 'waiting') {
        await outbox.undo(entry.id, 'waiting');
      }
    },
    // Looks in Sent for a response whose delivery is unknown; it stays unknown unless found.
    check: async (invitation: Invitation) => {
      const entry = entryOf(invitation);
      if (entry?.state === 'unknown') {
        await outbox.check(entry.id);
      }
    },
  };
}

type ImapInvitationResponses = ReturnType<typeof createImapInvitationResponses>;

const imapResponsesByInbox = new WeakMap<object, ImapInvitationResponses>();

// The invitation responses of the IMAP `inbox` of `connection`, sent through `outbox` and the same
// for every reader of it.
export function imapInvitationResponses(
  inbox: Pick<ImapInbox, 'getSnapshot' | 'subscribe' | 'message'>,
  outbox: ResponseOutbox,
  connection: string,
): ImapInvitationResponses {
  const existing = imapResponsesByInbox.get(inbox);
  if (existing !== undefined) {
    return existing;
  }
  const created = createImapInvitationResponses(inbox, outbox, connection);
  imapResponsesByInbox.set(inbox, created);
  return created;
}

// The words that name each choice on its button and in status text.
export const invitationChoiceKeys = {
  accepted: 'accept',
  tentative: 'maybe',
  declined: 'decline',
} as const;

export const organizerName = ({ organizer }: InvitationDetails) =>
  organizer.name ?? organizer.address;

type InvitationFormats = Readonly<{
  day: Intl.DateTimeFormat;
  allDay: Intl.DateTimeFormat;
  time: Intl.DateTimeFormat;
  // English short weekday names in the formats' time zone, read only for their iCalendar code.
  weekday: Intl.DateTimeFormat;
  dayMonth: Intl.DateTimeFormat;
  date: Intl.DateTimeFormat;
  year: Intl.DateTimeFormat;
  // An earlier revision's day, which appears beside the current one and its year.
  earlierDay: Intl.DateTimeFormat;
  earlierAllDay: Intl.DateTimeFormat;
}>;

const days = { weekday: 'short', day: 'numeric', month: 'short' } as const;

export const createInvitationFormats = (
  locale: string,
  // The device's zone, as the person's language settings name it; the runtime's when omitted.
  timeZone?: string,
): InvitationFormats => ({
  day: new Intl.DateTimeFormat(locale, { ...days, year: 'numeric', timeZone }),
  allDay: new Intl.DateTimeFormat(locale, {
    ...days,
    year: 'numeric',
    timeZone: 'UTC',
  }),
  time: new Intl.DateTimeFormat(locale, {
    hour: 'numeric',
    minute: '2-digit',
    timeZone,
  }),
  weekday: new Intl.DateTimeFormat('en-US', { weekday: 'short', timeZone }),
  dayMonth: new Intl.DateTimeFormat(locale, {
    day: 'numeric',
    month: 'short',
    timeZone,
  }),
  date: new Intl.DateTimeFormat(locale, {
    day: 'numeric',
    month: 'short',
    year: 'numeric',
    timeZone,
  }),
  year: new Intl.DateTimeFormat(locale, { year: 'numeric', timeZone }),
  earlierDay: new Intl.DateTimeFormat(locale, { ...days, timeZone }),
  earlierAllDay: new Intl.DateTimeFormat(locale, { ...days, timeZone: 'UTC' }),
});

// Whether every meeting in a series starts, and ends, on the first meeting's local weekday and time.
const sameLocalTimes = (
  formats: InvitationFormats,
  starts: readonly number[],
  {
    start,
    end,
  }: Readonly<{ start: InvitationTime; end: InvitationTime | undefined }>,
) => {
  const local = (meeting: number) =>
    `${formats.weekday.format(meeting)} ${formats.time.format(meeting)}`;
  const first = local(start.at);
  const last = end === undefined ? undefined : local(end.at);
  const length = end === undefined ? 0 : end.at - start.at;
  return starts.every(
    (meeting) =>
      local(meeting) === first &&
      (last === undefined || local(meeting + length) === last),
  );
};

// When the meeting happens in the device's time zone: a day, or a day with its start and end. A
// weekly series names its weekday instead of a day when the meeting ends on the day it starts and
// every meeting has the same local start and end, which a daylight-saving change can break;
// otherwise it names the first meeting.
export function invitationWhen(
  t: Translate,
  formats: InvitationFormats,
  { start, end, starts }: Pick<InvitationDetails, 'start' | 'end' | 'starts'>,
): string {
  if (start.allDay) {
    // An all-day end is exclusive: the meeting's last day is the one before it.
    const last = end?.allDay === true ? end.at - day : start.at;
    return t('invitation.allDay', {
      date:
        last > start.at
          ? t('invitation.dateRange', {
              start: formats.allDay.format(start.at),
              end: formats.allDay.format(last),
            })
          : formats.allDay.format(start.at),
    });
  }
  const at = (time: InvitationTime) =>
    t('invitation.dateTime', {
      date: formats.day.format(time.at),
      time: formats.time.format(time.at),
    });
  const sameDay =
    end !== undefined &&
    formats.day.format(start.at) === formats.day.format(end.at);
  const weekly =
    starts !== undefined &&
    (end === undefined || sameDay) &&
    sameLocalTimes(formats, starts, { start, end });
  const date = weekly
    ? t('invitation.weekdays', {
        context:
          weekdays.find(
            (weekday) =>
              weekday ===
              formats.weekday.format(start.at).slice(0, 2).toUpperCase(),
          ) ?? 'SU',
      })
    : formats.day.format(start.at);
  if (end === undefined) {
    return t('invitation.dateTime', {
      date,
      time: formats.time.format(start.at),
    });
  }
  return sameDay
    ? t('invitation.timeRange', {
        date,
        start: formats.time.format(start.at),
        end: formats.time.format(end.at),
      })
    : t('invitation.dateRange', {
        start: at(start),
        end: at(end.allDay ? start : end),
      });
}

// How often a weekly series repeats and between which days, that one meeting of a series is
// shown, or undefined for a single meeting.
export function invitationRepeats(
  t: Translate,
  formats: InvitationFormats,
  { start, starts, recurrence }: InvitationDetails,
): string | undefined {
  if (recurrence !== undefined) {
    return t('invitation.oneMeeting');
  }
  const lastStart = starts?.at(-1);
  if (lastStart === undefined) {
    return undefined;
  }
  const sameYear =
    formats.year.format(start.at) === formats.year.format(lastStart);
  return t('invitation.everyWeek', {
    start: (sameYear ? formats.dayMonth : formats.date).format(start.at),
    end: formats.date.format(lastStart),
  });
}

// Which meetings an unanswered response answers, for a weekly series or one meeting of a series.
function invitationScope(
  t: Translate,
  formats: InvitationFormats,
  { start, starts, recurrence }: InvitationDetails,
): string | undefined {
  if (recurrence !== undefined) {
    return t('invitation.oneMeetingDetail', {
      date: (start.allDay ? formats.earlierAllDay : formats.earlierDay).format(
        start.at,
      ),
    });
  }
  return starts === undefined ? undefined : t('invitation.seriesDetail');
}

// When the earlier revision a response answered happened, shown beneath the current time.
export const invitationWas = (
  t: Translate,
  formats: InvitationFormats,
  earlier: EarlierResponse,
) =>
  t('invitation.was', {
    when: invitationWhen(
      t,
      { ...formats, day: formats.earlierDay, allDay: formats.earlierAllDay },
      earlier,
    ),
  });

// The place an IANA zone names, such as Lisbon for Europe/Lisbon; a zone without one names itself.
const placeOf = (zone: string) =>
  zone.includes('/') && !zone.startsWith('Etc/')
    ? (zone.split('/').at(-1) ?? zone).replaceAll('_', ' ')
    : zone;

// A zone by its current name: runtimes keep a link's name, such as US/Eastern.
const named = (zone: string) => zoneLinks[zone] ?? zone;

// The meeting's time for the organizer, beneath the device's: "Your time (Prague). For Lena in
// Lisbon: 13:00–14:00.", with the day too when theirs differs. Undefined for an all-day or UTC
// start, or when the organizer's zone is the device's.
export function invitationOrganizerTime(
  t: Translate,
  formats: InvitationFormats,
  { zone, start, end, organizer }: InvitationDetails,
): string | undefined {
  const { locale, timeZone: yours } = formats.time.resolvedOptions();
  if (zone === undefined || start.allDay || yours === undefined) {
    return undefined;
  }
  const theirs: InvitationFormats = {
    ...formats,
    day: new Intl.DateTimeFormat(locale, {
      ...days,
      year: 'numeric',
      timeZone: zone,
    }),
    time: new Intl.DateTimeFormat(locale, {
      hour: 'numeric',
      minute: '2-digit',
      timeZone: zone,
    }),
  };
  // The same zone by any of its names adds no line.
  if (named(theirs.time.resolvedOptions().timeZone) === named(yours)) {
    return undefined;
  }
  const times = end === undefined ? [start.at] : [start.at, end.at];
  // On the device's one day, only the organizer's times; otherwise their days as well.
  const oneDay =
    new Set(
      times.flatMap((at) => [theirs.day.format(at), formats.day.format(at)]),
    ).size === 1;
  const [from, to] = times.map((at) => theirs.time.format(at));
  const hours =
    to === undefined ? from : t('invitation.times', { start: from, end: to });
  return t('invitation.organizerTime', {
    yours: placeOf(yours),
    name: (organizer.name && firstNameOf(organizer.name)) ?? organizer.address,
    place: placeOf(zone),
    when: oneDay
      ? hours
      : invitationWhen(t, theirs, { start, ...(end && { end }) }),
  });
}

// An offline device or a refused sign-in, which the mailbox's sync names before anything is sent.
const blockedBy = (sync: string | undefined) => {
  if (sync === 'retry') {
    return 'offline';
  }
  return sync === 'authentication' ? 'authentication' : undefined;
};

// How a card describes a response state: its SF Symbol and palette color, or a spinner when busy.
export type InvitationStatus = Readonly<{
  icon?: string;
  tone?: 'accentInk' | 'statusDestructive' | 'statusWarning';
  busy?: boolean;
  title: string;
  detail: string;
}>;

type StatusContext = Readonly<{
  t: Translate;
  name: string;
  address: string;
  provider: string;
  time: Intl.DateTimeFormat;
  // How many of the Profile's other addresses the invitation also names.
  alsoInvited: number;
  // Which meetings of a series a response answers, from `invitationScope`.
  scope?: string | undefined;
  // The person's response to an earlier revision at another time, which an unanswered one names.
  earlier?: InvitationChoice | undefined;
  // An IMAP mailbox's mail server, as a sentence opens with it; its responses go through the Outbox.
  server?: string | undefined;
  // The mailbox's provider: Microsoft asks for permission where Gmail asks to sign in.
  mailProvider?: MailProvider | undefined;
}>;

type Kind = ResponseState['kind'];

const choiceOf = (t: Translate, state: ResponseState) =>
  'choice' in state
    ? t(`invitation.${invitationChoiceKeys[state.choice]}`)
    : '';

const statuses: {
  readonly [K in Kind]: (
    state: Extract<ResponseState, { readonly kind: K }>,
    context: StatusContext,
  ) => InvitationStatus;
} = {
  unanswered: (
    _,
    { t, name, address, alsoInvited: others, earlier, scope },
  ) => {
    // A moved meeting asks for a new answer first; the address it answers from stays in Invited.
    if (earlier !== undefined) {
      return {
        icon: 'info.circle',
        title: t('invitation.changedTime', { name }),
        detail: t(`invitation.${earlier}Earlier`),
      };
    }
    return others === 0
      ? {
          title: t('invitation.unanswered'),
          detail: scope ?? t('invitation.unansweredDetail', { name, address }),
        }
      : {
          icon: 'info.circle',
          title: t('invitation.respondingAs', { address }),
          detail: t(
            others === 1
              ? 'invitation.invitedTwice'
              : 'invitation.invitedMoreThanTwice',
            { address, count: others + 1 },
          ),
        };
  },
  older: (_, { t }) => ({
    icon: 'info.circle',
    title: t('invitation.older'),
    detail: t('invitation.olderDetail'),
  }),
  waiting: (state, { t }) => ({
    icon: 'clock',
    title: t('invitation.inOutbox'),
    detail: t('invitation.waitingDetail', { choice: choiceOf(t, state) }),
  }),
  'undo-refused': (state, { t }) => ({
    icon: 'exclamationmark.triangle.fill',
    tone: 'statusWarning',
    title: t('invitation.undoRefused'),
    detail: t('invitation.undoRefusedDetail', { choice: choiceOf(t, state) }),
  }),
  queued: (state, { t, address }) => ({
    icon: 'clock',
    title: t('invitation.inOutbox'),
    detail: t('invitation.queuedDetail', {
      choice: choiceOf(t, state),
      address,
    }),
  }),
  sending: (state, { t, address, server }) => ({
    busy: true,
    ...(server === undefined
      ? {
          title: t('invitation.sending'),
          detail: t('invitation.sendingDetail', {
            choice: choiceOf(t, state),
            address,
          }),
        }
      : {
          title: t('invitation.inOutbox'),
          detail: t('invitation.sendingDetail_imap', {
            choice: choiceOf(t, state),
            address,
          }),
        }),
  }),
  sent: (state, { t, name, provider, time, server }) => ({
    icon: 'checkmark.circle.fill',
    tone: 'accentInk',
    title: t(`invitation.${state.choice}`),
    detail:
      server === undefined
        ? t('invitation.sentDetail', {
            provider,
            name,
            time: time.format(state.at),
          })
        : t('invitation.sentDetail_imap', {
            server,
            time: time.format(state.at),
          }),
  }),
  refused: (state, { t, name, provider, server }) => ({
    icon: 'exclamationmark.triangle.fill',
    tone: 'statusDestructive',
    title: t('invitation.refused'),
    detail:
      server === undefined
        ? t('invitation.refusedDetail', {
            provider,
            choice: choiceOf(t, state),
            name,
          })
        : t('invitation.refusedDetail_imap', { server }),
  }),
  removed: (_, { t, address }) => ({
    icon: 'exclamationmark.triangle.fill',
    tone: 'statusDestructive',
    title: t('invitation.refused'),
    detail: t('invitation.removedDetail', { address }),
  }),
  unknown: (state, { t, provider, server }) => ({
    icon: 'exclamationmark.triangle.fill',
    tone: 'statusWarning',
    title: t('invitation.unknown'),
    detail:
      server === undefined
        ? t('invitation.unknownDetail', {
            provider,
            choice: choiceOf(t, state),
          })
        : t('invitation.unknownDetail_imap', { server }),
  }),
  checking: (state, { t, provider, server }) => ({
    busy: true,
    title:
      server === undefined
        ? t('invitation.checking', { provider })
        : t('invitation.checking_imap'),
    detail: t('invitation.checkingDetail', { choice: choiceOf(t, state) }),
  }),
  offline: (_, { t }) => ({
    icon: 'wifi.slash',
    title: t('invitation.offline'),
    detail: t('invitation.offlineDetail'),
  }),
  authentication: (_, { t, address, provider, mailProvider }) => ({
    icon: 'exclamationmark.triangle.fill',
    tone: 'statusWarning',
    ...(mailProvider === 'microsoft-graph'
      ? {
          title: t('invitation.authentication_microsoft', { provider }),
          detail: t('invitation.authenticationDetail_microsoft', { address }),
        }
      : {
          title: t('invitation.authentication', { provider }),
          detail: t('invitation.authenticationDetail', { address }),
        }),
  }),
};

// Microsoft's consumer mail domains, whose mailboxes are Outlook.com's.
const outlookDomain =
  /^(?:(?:outlook|hotmail|live)\.(?:com|[a-z]{2}|com?\.[a-z]{2})|msn\.com)$/u;

// How a Gmail or Microsoft mailbox's invitation card names its provider: a Microsoft address as
// Outlook.com when it is a consumer one, otherwise as Microsoft 365.
export const invitationProvider = (
  t: Translate,
  provider: MailProvider | undefined,
  address: string,
) =>
  provider === 'microsoft-graph'
    ? t(
        outlookDomain.test(domainOf(address).toLowerCase())
          ? 'invitation.providers.outlook'
          : 'invitation.providers.microsoft365',
      )
    : t(`mailProviders.${provider ?? 'gmail'}`);

// How an IMAP mailbox's invitation card names its provider and its mail server: a reviewed provider
// by its own name, any other server plainly.
export const imapServer = (
  t: Translate,
  endpoint: Readonly<{ host: string; port: number }> | undefined,
) => {
  const preset = endpoint === undefined ? 'other' : imapPresetOf(endpoint);
  if (preset === 'other') {
    return {
      provider: t('mailProviders.imap'),
      server: t('invitation.mailServer'),
    };
  }
  const provider = t(`invitation.providers.${preset}`);
  return {
    provider,
    server: t('invitation.providerMailServer', { provider }),
  };
};

const invitationStatus = <K extends Kind>(
  state: Extract<ResponseState, { readonly kind: K }>,
  context: StatusContext,
): InvitationStatus => statuses[state.kind](state, context);

// The Responding row of an invitation card, and whether an offline device or a refused sign-in
// blocks a response that could otherwise be sent.
export const invitationResponding = (
  t: Translate,
  formats: InvitationFormats,
  {
    invitation,
    state,
    sync,
    provider,
    others,
    earlier,
    server,
    mailProvider,
  }: Readonly<{
    invitation: Invitation;
    state: ResponseState;
    // The mailbox's sync state.
    sync: string | undefined;
    provider: string;
    // How many of the Profile's other addresses the invitation also names.
    others: number;
    earlier: EarlierResponse | undefined;
    // An IMAP mailbox's mail server, from `imapServer`.
    server?: string | undefined;
    mailProvider?: MailProvider | undefined;
  }>,
) => {
  const blocked =
    state.kind === 'unanswered' ||
    state.kind === 'sent' ||
    state.kind === 'refused'
      ? blockedBy(sync)
      : undefined;
  return {
    blocked,
    status: invitationStatus(
      blocked === undefined ? state : { kind: blocked, choice: 'accepted' },
      {
        t,
        name: organizerName(invitation.details),
        address: invitation.address,
        provider,
        time: formats.time,
        scope: invitationScope(t, formats, invitation.details),
        alsoInvited: others,
        earlier: earlier?.choice,
        server,
        mailProvider,
      },
    ),
  };
};
