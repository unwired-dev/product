import type { GmailInbox } from '@private-email/mail-core/inbox-store';
import type { ResponseState } from '@private-email/mail-core/invitations';
import type { BodyDocument } from '@private-email/mail-core/message-body';

import { english } from '@private-email/localization';
import { createInboxStore } from '@private-email/mail-core/inbox-store';
import {
  alsoInvited,
  createInvitationFormats,
  invitationOf,
  invitationOrganizerTime,
  invitationReply,
  invitationResponding,
  invitationResponses,
  invitationWhen,
} from '@private-email/mail-core/invitations';
import { calendarPart } from '@private-email/mail-core/message-body';
import { createSyntheticGmail } from '@private-email/mail-core/testing/gmail-mailbox';
import { createSyntheticGraph } from '@private-email/mail-core/testing/graph-mailbox';

import { splitOffsets } from './hermes-fixture.ts';

const me = 'alex@example.invalid';

const calendar = (event: readonly string[], method = 'REQUEST') =>
  [
    'BEGIN:VCALENDAR',
    'VERSION:2.0',
    `METHOD:${method}`,
    'BEGIN:VTIMEZONE',
    'TZID:Europe/Prague',
    'END:VTIMEZONE',
    'BEGIN:VEVENT',
    ...event,
    'END:VEVENT',
    'END:VCALENDAR',
  ].join('\r\n');

const meeting = [
  'UID:roadmap-42@northwind.example',
  'SEQUENCE:2',
  String.raw`SUMMARY:Q4 roadmap review\, final`,
  'DTSTART;TZID=Europe/Prague:20261106T140000',
  'DTEND;TZID=Europe/Prague:20261106T150000',
  'LOCATION:Room 4',
  'ORGANIZER;CN="Fischer, Lena":mailto:lena@northwind.example',
  'ATTENDEE;CN=Alex;PARTSTAT=NEEDS-ACTION;RSVP=TRUE:mailto:Alex@example.invalid',
  'ATTENDEE;CN=Team:mailto:team@northwind.example',
];

const documentOf = (text: string | undefined): BodyDocument => ({
  version: 2,
  id: 'm1',
  ...(text === undefined ? {} : { calendar: text }),
  headers: { messageId: '<invite-1@northwind.example>' },
});

// The invitation the mailbox can answer in `text`.
const offered = (text: string) => {
  const offer = invitationOf(documentOf(text), me);
  if (offer?.kind !== 'invited') {
    throw new Error('Expected an invitation for the mailbox');
  }
  return offer;
};

// The decoded MIME part of a sent message with the given content type.
const partOf =
  (type: string) => (send: Readonly<{ raw: string }> | undefined) => {
    const match = new RegExp(
      `Content-Type: ${type}; charset=UTF-8\\r\\nContent-Transfer-Encoding: base64\\r\\n\\r\\n(?<data>[A-Za-z0-9+/=\\r\\n]+?)\\r\\n(?:\\r\\n|--)`,
      'u',
    ).exec(send?.raw ?? '');
    return Buffer.from(match?.groups?.data ?? '', 'base64').toString('utf8');
  };
const replyOf = partOf('text/calendar; method=REPLY');
const textOf = partOf('text/plain');

// A Gmail mailbox whose separately stored attachments cannot be fetched.
const withoutAttachments = (
  native: ReturnType<typeof createSyntheticGmail>['native'],
  failure: number | Readonly<{ code: string }>,
): ReturnType<typeof createSyntheticGmail>['native'] => ({
  ...native,
  gmailRequest: (path, query, request) => {
    if (!path.includes('/attachments/')) {
      return native.gmailRequest(path, query, request);
    }
    return typeof failure === 'number'
      ? Promise.resolve({ status: failure, body: '{}' })
      : Promise.reject(Object.assign(new Error('Attachment refused'), failure));
  },
});

// The organizer's next revision of the invitation `invited` delivers.
const updatedInvitation = {
  from: 'Lena Fischer <lena@northwind.example>',
  subject: 'Updated invitation: Q4 roadmap review',
  content: {
    text: 'Moved.',
    attachments: [
      {
        filename: 'invite.ics',
        mimeType: 'text/calendar',
        bytes: [
          ...Buffer.from(
            calendar(
              meeting.map((line) => line.replace('SEQUENCE:2', 'SEQUENCE:3')),
            ),
          ),
        ],
      },
    ],
  },
};

type NativeGmail = ReturnType<typeof createSyntheticGmail>['native'];

// An Inbox showing one received invitation and the mailbox's responses to it.
async function invited(
  native: (gmail: NativeGmail) => NativeGmail = (gmail) => gmail,
  event: readonly string[] = meeting,
) {
  const gmail = createSyntheticGmail();
  const id = gmail.deliver({
    from: 'Lena Fischer <lena@northwind.example>',
    subject: 'Invitation: Q4 roadmap review',
    headers: { 'Message-ID': '<invite-1@northwind.example>' },
    content: {
      text: 'Join us.',
      attachments: [
        {
          filename: 'invite.ics',
          mimeType: 'text/calendar',
          bytes: [...Buffer.from(calendar(event))],
        },
      ],
    },
  });
  const inbox = createInboxStore(native(gmail.native));
  await inbox.load();
  const close = inbox.retainMessage(id);
  return {
    gmail,
    id,
    inbox,
    close,
    invitation: await invitationIn(inbox, id),
    responses: invitationResponses(inbox, () => Date.UTC(2026, 10, 2, 9, 52)),
  };
}

// The invitation a retained message offers the mailbox.
async function invitationIn(inbox: GmailInbox, id: string) {
  await inbox.readMessage(id);
  const document = inbox.responseSource(id);
  const offer = document === undefined ? undefined : invitationOf(document, me);
  if (offer?.kind !== 'invited') {
    throw new Error('Expected an invitation for the mailbox');
  }
  return offer;
}

// The same mailbox's responses after the app relaunches and opens the invitation again.
async function relaunched(
  gmail: ReturnType<typeof createSyntheticGmail>,
  id: string,
) {
  const inbox = createInboxStore(gmail.native);
  await inbox.load();
  const close = inbox.retainMessage(id);
  await inbox.readMessage(id);
  return {
    close,
    inbox,
    responses: invitationResponses(inbox, () => Date.UTC(2026, 10, 2, 10, 5)),
  };
}

describe('meeting invitations', () => {
  it('reads an invitation when the host omits named capture groups', () => {
    expect.hasAssertions();
    const nativeExec = RegExp.prototype.exec;
    const spy = vi
      .spyOn(RegExp.prototype, 'exec')
      .mockImplementation(function withoutNamedGroups(this: RegExp, input) {
        const result = nativeExec.call(this, input);
        // oxlint-disable-next-line vitest/no-conditional-in-test -- Only matches carry groups to remove.
        if (result !== null) {
          delete result.groups;
        }
        return result;
      });
    try {
      expect(invitationOf(documentOf(calendar(meeting)), me)).toMatchObject({
        kind: 'invited',
        details: {
          organizer: { address: 'lena@northwind.example' },
          start: { at: Date.UTC(2026, 10, 6, 13), allDay: false },
        },
      });
    } finally {
      spy.mockRestore();
    }
  });

  it('reads one meeting for the mailbox the invitation names', () => {
    expect.hasAssertions();
    const offer = invitationOf(documentOf(calendar(meeting)), me);

    expect(offer).toMatchObject({
      kind: 'invited',
      uid: 'roadmap-42@northwind.example',
      sequence: 2,
      messageId: '<invite-1@northwind.example>',
      details: {
        summary: 'Q4 roadmap review, final',
        location: 'Room 4',
        organizer: { name: 'Fischer, Lena', address: 'lena@northwind.example' },
        start: { at: Date.UTC(2026, 10, 6, 13), allDay: false },
        end: { at: Date.UTC(2026, 10, 6, 14), allDay: false },
      },
    });
  });

  // Prague leaves summer time on 25 October 2026, so the last Fridays start an hour later in UTC.
  const series = meeting.map((line) => line.replace('20261106', '20261016'));

  // Prague has no 02:30 on 28 March 2027, and Apia skipped Friday 30 December 2011, so those
  // weeks' meetings don't happen or count; a first meeting in the gap keeps the declared time later.
  it.each([
    ['Europe/Prague:20270321T0230', 'COUNT=3', Date.UTC(2027, 3, 11, 0, 30)],
    [
      'Europe/Prague:20270321T0230',
      'UNTIL=20270328T020000Z',
      Date.UTC(2027, 2, 21, 1, 30),
    ],
    ['Europe/Prague:20270328T0230', 'COUNT=2', Date.UTC(2027, 3, 4, 0, 30)],
    ['Pacific/Apia:20111223T1400', 'COUNT=3', Date.UTC(2012, 0, 13)],
  ])(
    'skips meetings a time-zone gap removes from a series from %s, %s',
    (from, end, lastStart) => {
      expect.hasAssertions();
      const gap = meeting.map((line) =>
        line
          .replace('Europe/Prague:20261106T1400', from)
          .replace('Europe/Prague:20261106T1500', `${from.slice(0, -4)}2359`),
      );
      expect(
        offered(
          calendar([...gap, `RRULE:FREQ=WEEKLY;${end}`]),
        ).details.starts?.at(-1),
      ).toBe(lastStart);
    },
  );

  it.each([
    ['until a time', 'RRULE:FREQ=WEEKLY;BYDAY=FR;UNTIL=20261106T130000Z'],
    ['for a count', 'RRULE:FREQ=WEEKLY;COUNT=4;WKST=MO;INTERVAL=1'],
  ])('reads a weekly series that ends %s', (_, rrule) => {
    expect.hasAssertions();
    const offer = offered(calendar([...series, rrule]));

    expect(offer.details).toMatchObject({
      start: { at: Date.UTC(2026, 9, 16, 12), allDay: false },
      starts: [
        Date.UTC(2026, 9, 16, 12),
        Date.UTC(2026, 9, 23, 12),
        Date.UTC(2026, 9, 30, 13),
        Date.UTC(2026, 10, 6, 13),
      ],
    });
    // One response answers the whole series, so the reply names no single meeting.
    expect(invitationReply(offer, 'accepted', 0)).not.toContain(
      'RECURRENCE-ID',
    );
    expect(
      invitationOf(documentOf(calendar([...series, rrule], 'CANCEL')), me),
    ).toMatchObject({
      kind: 'cancelled',
      details: { starts: expect.arrayContaining([Date.UTC(2026, 10, 6, 13)]) },
    });
  });

  // Gmail sends a change to one meeting of a series as that meeting alone, named by its original start.
  const occurrence = 'RECURRENCE-ID;TZID=Europe/Prague:20261113T140000';
  const moved = [
    ...meeting.map((line) => line.replace('20261106', '20261113')),
    occurrence,
  ];

  it('reads one meeting of a series and answers only that meeting', () => {
    expect.hasAssertions();
    const offer = offered(calendar(moved));

    expect(offer.details).toMatchObject({
      start: { at: Date.UTC(2026, 10, 13, 13), allDay: false },
      recurrence: Date.UTC(2026, 10, 13, 13),
    });
    expect(offer.details.starts).toBeUndefined();
    // In UTC, so the reply needs no VTIMEZONE for Europe/Prague.
    expect(invitationReply(offer, 'declined', 0)).toContain(
      'SEQUENCE:2\r\nRECURRENCE-ID:20261113T130000Z\r\nDTSTAMP:',
    );
    for (const [address, method, kind] of [
      [me, 'CANCEL', 'cancelled'],
      ['mara@example.invalid', 'REQUEST', 'elsewhere'],
    ] as const) {
      expect(
        invitationOf(documentOf(calendar(moved, method)), address),
      ).toMatchObject({
        kind,
        details: { recurrence: Date.UTC(2026, 10, 13, 13) },
      });
    }
  });

  it('answers one all-day meeting of a series by its date', () => {
    expect.hasAssertions();
    const offer = offered(
      calendar([
        ...meeting.slice(0, 3),
        'DTSTART;VALUE=DATE:20261113',
        ...meeting.slice(5),
        'RECURRENCE-ID;VALUE=DATE:20261113',
      ]),
    );

    expect(offer.details.recurrence).toBe(Date.UTC(2026, 10, 13));
    expect(invitationReply(offer, 'accepted', 0)).toContain(
      'SEQUENCE:2\r\nRECURRENCE-ID;VALUE=DATE:20261113\r\nDTSTAMP:19700101T000000Z\r\nDTSTART;VALUE=DATE:20261113\r\nORGANIZER',
    );
  });

  it.each([
    ['a range of meetings', occurrence.replace(';', ';RANGE=THISANDFUTURE;')],
    [
      'an all-day meeting of a timed series',
      'RECURRENCE-ID;VALUE=DATE:20261113',
    ],
    ['a floating original start', 'RECURRENCE-ID:20261113T140000'],
  ])('keeps one meeting of a series with %s unreadable', (_, lines) => {
    expect.hasAssertions();
    expect(
      invitationOf(
        documentOf(calendar([...moved.slice(0, -1), ...lines.split('\r\n')])),
        me,
      ),
    ).toStrictEqual({ kind: 'unreadable' });
  });

  it('offers no response to an update that names one meeting but carries the whole series', () => {
    expect.hasAssertions();
    const ambiguous = [...series, 'RRULE:FREQ=WEEKLY;COUNT=4', occurrence];
    for (const [address, method] of [
      [me, 'REQUEST'],
      [me, 'CANCEL'],
      ['mara@example.invalid', 'REQUEST'],
    ] as const) {
      const offer = invitationOf(
        documentOf(calendar(ambiguous, method)),
        address,
      );

      expect(offer).toMatchObject({
        kind: 'ambiguous',
        details: {
          starts: expect.arrayContaining([Date.UTC(2026, 9, 16, 12)]),
        },
      });
      expect(offer).not.toHaveProperty('details.recurrence');
    }
  });

  it('reads a series of up to 9999 meetings', () => {
    expect.hasAssertions();
    expect(
      offered(calendar([...series, 'RRULE:FREQ=WEEKLY;COUNT=9999'])).details
        .starts,
    ).toHaveLength(9999);
  });

  // The last two are in the hour Prague repeats, whose first pass counts, and the one New York skips.
  it.each([
    ['Europe/Prague:20261106T140000', Date.UTC(2026, 10, 6, 13)],
    ['Europe/Prague:20260706T140000', Date.UTC(2026, 6, 6, 12)],
    ['Central Europe Standard Time:20261106T140000', Date.UTC(2026, 10, 6, 13)],
    ['America/New_York:20261106T140000', Date.UTC(2026, 10, 6, 19)],
    ['Asia/Kolkata:20261106T140015', Date.UTC(2026, 10, 6, 8, 30, 15)],
    ['Europe/Prague:20261025T023000', Date.UTC(2026, 9, 25, 0, 30)],
    ['America/New_York:20260308T023000', Date.UTC(2026, 2, 8, 7, 30)],
  ])(
    'reads a start at %s where the engine splits the time zone offset into parts, as Hermes does',
    (from, at) => {
      expect.hasAssertions();
      const split = splitOffsets();
      try {
        expect(
          offered(
            calendar(
              meeting
                .filter((line) => !line.startsWith('DTEND'))
                .map((line) =>
                  line.replace('Europe/Prague:20261106T140000', from),
                ),
            ),
          ).details.start,
        ).toStrictEqual({ at, allDay: false });
      } finally {
        split.mockRestore();
      }
    },
  );

  it.each(['UNTIL=20261106T130000Z', 'COUNT=4'])(
    'reads a weekly series that ends with %s where the engine splits the time zone offset into parts, as Hermes does',
    (end) => {
      expect.hasAssertions();
      const split = splitOffsets();
      try {
        expect(
          offered(calendar([...series, `RRULE:FREQ=WEEKLY;${end}`])).details
            .starts,
        ).toStrictEqual([
          Date.UTC(2026, 9, 16, 12),
          Date.UTC(2026, 9, 23, 12),
          Date.UTC(2026, 9, 30, 13),
          Date.UTC(2026, 10, 6, 13),
        ]);
      } finally {
        split.mockRestore();
      }
    },
  );

  it.each([
    ['daily', 'FREQ=DAILY;COUNT=4'],
    [
      'with both a count and an end',
      'FREQ=WEEKLY;COUNT=4;UNTIL=20261106T130000Z',
    ],
    ['for more than 9999 meetings', 'FREQ=WEEKLY;COUNT=10000'],
    ['until after 9999 meetings', 'FREQ=WEEKLY;UNTIL=99991231T235959Z'],
  ])('keeps a series repeating %s unreadable', (_, rule) => {
    expect.hasAssertions();
    expect(
      invitationOf(documentOf(calendar([...series, `RRULE:${rule}`])), me),
    ).toStrictEqual({ kind: 'unreadable' });
  });

  it('reads a cancellation even when it names only other addresses', () => {
    expect.hasAssertions();
    expect(
      invitationOf(
        documentOf(calendar([...meeting, 'STATUS:CANCELLED'], 'CANCEL')),
        'mara@example.invalid',
      ),
    ).toStrictEqual({
      kind: 'cancelled',
      details: expect.objectContaining({
        summary: 'Q4 roadmap review, final',
        organizer: { name: 'Fischer, Lena', address: 'lena@northwind.example' },
        start: { at: Date.UTC(2026, 10, 6, 13), allDay: false },
      }),
    });
    expect(
      invitationOf(documentOf(calendar(meeting, 'CANCEL')), me)?.kind,
    ).toBe('cancelled');
  });

  it('answers only an address the invitation names', () => {
    expect.hasAssertions();
    expect(
      invitationOf(documentOf(calendar(meeting)), 'mara@example.invalid'),
    ).toStrictEqual({
      kind: 'elsewhere',
      details: expect.objectContaining({ summary: 'Q4 roadmap review, final' }),
      invited: ['Alex@example.invalid', 'team@northwind.example'],
    });
  });

  it('lists only the Profile’s other mailboxes the invitation also names', () => {
    expect.hasAssertions();
    const invitation = offered(calendar(meeting));
    const mailboxes = [
      { id: 'opened', address: 'alex@EXAMPLE.invalid' },
      { id: 'preview' },
      { id: 'team', address: 'Team@northwind.example' },
      { id: 'uninvited', address: 'mara@example.invalid' },
    ];

    expect(
      alsoInvited(invitation, mailboxes).map(({ id }) => id),
    ).toStrictEqual(['team']);
    expect(invitation.address).toBe(me);
  });

  it.each([
    ['20261025T023000', Date.UTC(2026, 9, 25, 0, 30)],
    ['20260329T023000', Date.UTC(2026, 2, 29, 1, 30)],
  ])('uses iCalendar daylight-saving rules for %s', (local, at) => {
    expect.hasAssertions();
    const event = meeting
      .filter((line) => !line.startsWith('DTEND'))
      .map((line) => line.replace('20261106T140000', local));

    expect(offered(calendar(event)).details.start).toStrictEqual({
      at,
      allDay: false,
    });
  });

  const withoutEnd = meeting.filter((line) => !line.startsWith('DTEND'));

  it.each([
    [
      'a timed meeting',
      [...withoutEnd, 'DURATION:PT1H30M'],
      { at: Date.UTC(2026, 10, 6, 14, 30), allDay: false },
    ],
    [
      'an all-day meeting',
      [
        ...withoutEnd.map((line) =>
          line.replace(
            'DTSTART;TZID=Europe/Prague:20261106T140000',
            'DTSTART;VALUE=DATE:20261106',
          ),
        ),
        'DURATION:P3D',
      ],
      { at: Date.UTC(2026, 10, 9), allDay: true },
    ],
  ])('ends %s after its DURATION', (_, event, end) => {
    expect.hasAssertions();
    expect(offered(calendar(event)).details.end).toStrictEqual(end);
  });

  it.each([
    ['a recurring meeting', calendar([...meeting, 'RRULE:FREQ=WEEKLY'])],
    [
      'a weekly series with an exception',
      calendar([
        ...meeting,
        'RRULE:FREQ=WEEKLY;COUNT=4',
        'EXDATE;TZID=Europe/Prague:20261113T140000',
      ]),
    ],
    [
      'a cancellation whose status is not cancelled',
      calendar([...meeting, 'STATUS:CONFIRMED'], 'CANCEL'),
    ],
    ['an unsupported method', calendar(meeting, 'PUBLISH')],
    [
      'a floating time',
      calendar(meeting.map((line) => line.replace(';TZID=Europe/Prague', ''))),
    ],
    [
      'an unknown time zone',
      calendar(
        meeting.map((line) => line.replace('Europe/Prague', 'Mars/Olympus')),
      ),
    ],
    ['a negative duration', calendar([...withoutEnd, 'DURATION:-PT1H'])],
    ['a truncated event', calendar(meeting).replace('END:VEVENT\r\n', '')],
    ['two event identifiers', calendar([...meeting, 'UID:other-meeting'])],
    [
      'an end before the start',
      calendar(
        meeting.map((line) =>
          line.replace('20261106T150000', '20261106T120000'),
        ),
      ),
    ],
    [
      'an organizer address list',
      calendar(
        meeting.map((line) =>
          line.replace(
            'mailto:lena@northwind.example',
            'mailto:lena@northwind.example,other@northwind.example',
          ),
        ),
      ),
    ],
  ])('cannot read %s', (_, text) => {
    expect.hasAssertions();
    expect(invitationOf(documentOf(text), me)).toStrictEqual({
      kind: 'unreadable',
    });
  });

  it.each([
    [
      'a damaged line of unquoted lists',
      `ATTENDEE;CN=${'a,'.repeat(60_000)}":mailto:${me}`,
      'unreadable',
    ],
    [
      'a line of many parameters',
      `X-NOTE${';a=b'.repeat(30_000)}:x`,
      'invited',
    ],
  ])('classifies %s', (_, line, kind) => {
    expect.hasAssertions();

    expect(
      invitationOf(documentOf(calendar([...meeting, line])), me)?.kind,
    ).toBe(kind);
  });

  it.each([
    [
      'nested calendar data',
      calendar([
        ...meeting,
        ...Array.from({ length: 1000 }, () => 'BEGIN:X'),
        'X-NOTE:nested',
        ...Array.from({ length: 1000 }, () => 'END:X'),
      ]),
    ],
    [
      'a long extension component name',
      calendar(meeting).replace(
        'END:VCALENDAR',
        [
          `BEGIN:X-${'A'.repeat(1000)}`,
          ...Array.from({ length: 1000 }, () => 'X-NOTE:x'),
          `END:X-${'A'.repeat(1000)}`,
          'END:VCALENDAR',
        ].join('\r\n'),
      ),
    ],
  ])('keeps component scope work linear for %s', (_, input) => {
    expect.hasAssertions();
    const { join } = Array.prototype;
    let joinedCharacters = 0;
    const spy = vi
      .spyOn(Array.prototype, 'join')
      .mockImplementation(function countJoinedCharacters(
        this: unknown[],
        separator?: string,
      ) {
        const result = join.call(this, separator);
        joinedCharacters += result.length;
        return result;
      });
    try {
      expect(invitationOf(documentOf(input), me)?.kind).toBe('invited');
      expect(joinedCharacters).toBeLessThanOrEqual(input.length);
    } finally {
      spy.mockRestore();
    }
  });

  it('reads a message’s first calendar part, whether or not it is a named file', () => {
    expect.hasAssertions();
    const part = (filename: string) => ({
      mimeType: 'text/calendar',
      filename,
      headers: [{ name: 'Content-Type', value: 'text/calendar' }],
      body: { data: '', size: 0 },
    });
    const named = part('invite.ics');

    expect(
      calendarPart({
        mimeType: 'multipart/mixed',
        headers: [{ name: 'Content-Type', value: 'multipart/mixed' }],
        parts: [named, part('')],
      }),
    ).toBe(named);
  });

  it('replies with the invitation identity, times and only the chosen status', () => {
    expect.hasAssertions();

    expect(
      invitationReply(
        offered(calendar(meeting)),
        'tentative',
        Date.UTC(2026, 10, 2, 9, 52),
      ),
    ).toBe(
      [
        'BEGIN:VCALENDAR',
        'PRODID:-//Unwired//Unwired Mail//EN',
        'VERSION:2.0',
        'METHOD:REPLY',
        'BEGIN:VEVENT',
        'UID:roadmap-42@northwind.example',
        'SEQUENCE:2',
        'DTSTAMP:20261102T095200Z',
        // With the times, Exchange keeps the reply's calendar part (#3024).
        'DTSTART:20261106T130000Z',
        'DTEND:20261106T140000Z',
        'ORGANIZER;CN="Fischer, Lena":mailto:lena@northwind.example',
        'ATTENDEE;CN=Alex;PARTSTAT=TENTATIVE:mailto:Alex@example.invalid',
        String.raw`SUMMARY:Q4 roadmap review\, final`,
        'END:VEVENT',
        'END:VCALENDAR',
        '',
      ].join('\r\n'),
    );
  });

  /* oxlint-disable vitest/max-expects -- Each journey proves one response path end to end. */
  it('sends one chosen response to the organizer in the invitation thread', async () => {
    expect.hasAssertions();
    const { gmail, id, invitation, responses, close } = await invited();

    const first = responses.respond(invitation, 'accepted', english);
    const repeated = responses.respond(invitation, 'accepted', english);

    expect(responses.state(invitation)).toStrictEqual({
      kind: 'sending',
      choice: 'accepted',
    });

    await Promise.all([first, repeated]);

    expect(gmail.sends).toHaveLength(1);

    const [sent] = gmail.sends;

    expect(sent?.threadId).toBe(id);
    expect(sent?.raw).toContain('From: alex@example.invalid');
    expect(sent?.raw).toContain('To: "Fischer, Lena" <lena@northwind.example>');
    expect(sent?.raw).toContain('In-Reply-To: <invite-1@northwind.example>');
    expect(sent?.raw).toContain('Subject: Re: Invitation: Q4 roadmap review');
    expect(textOf(sent)).toContain(
      'alex@example.invalid accepted this invitation.',
    );
    expect(replyOf(sent)).toContain(
      'ATTENDEE;CN=Alex;PARTSTAT=ACCEPTED:mailto:Alex@example.invalid',
    );
    expect(responses.state(invitation)).toStrictEqual({
      kind: 'sent',
      choice: 'accepted',
      at: Date.UTC(2026, 10, 2, 9, 52),
    });

    await responses.respond(invitation, 'accepted', english);
    await responses.respond(invitation, 'declined', english);

    expect(gmail.sends).toHaveLength(2);
    expect(replyOf(gmail.sends[1])).toContain('PARTSTAT=DECLINED');

    close();
  });

  it('refuses a response to an organizer address the Outbox could not send to', async () => {
    expect.hasAssertions();
    const { gmail, invitation, responses, close } = await invited();
    const unsendable = {
      ...invitation,
      details: {
        ...invitation.details,
        organizer: { address: 'lena..fischer@northwind.example' },
      },
    };
    await responses.respond(unsendable, 'accepted', english);
    expect(responses.state(unsendable)).toStrictEqual({
      kind: 'refused',
      choice: 'accepted',
    });
    expect(gmail.sends).toStrictEqual([]);
    close();
  });

  it('writes a full-length MIME boundary when the random value is short', async () => {
    expect.hasAssertions();
    const { gmail, invitation, responses, close } = await invited();
    // 0.5 is "0.i" in base 36: a boundary sliced from it would be one character long.
    const random = vi.spyOn(Math, 'random').mockReturnValue(0.5);
    await responses.respond(invitation, 'accepted', english);
    random.mockRestore();
    expect(gmail.sends[0]?.raw).toContain('boundary="=_iiiiiiiiiiii_');
    close();
  });

  it('answers an Outlook meeting request read from its MIME and finds an unknown delivery in Sent Items', async () => {
    expect.hasAssertions();
    const graph = createSyntheticGraph({ address: me });
    const id = graph.deliver({
      from: { name: 'Lena Fischer', address: 'lena@northwind.example' },
      subject: 'Q4 roadmap review',
      // Exchange names the zone by its Windows ID.
      calendar: calendar(
        meeting.map((line) =>
          line.replace(
            'TZID=Europe/Prague',
            'TZID=Central Europe Standard Time',
          ),
        ),
      ),
    });
    const inbox = createInboxStore(graph.native, {
      provider: 'microsoft-graph',
    });
    await inbox.load();
    const close = inbox.retainMessage(id);
    const invitation = await invitationIn(inbox, id);
    const responses = invitationResponses(inbox, () =>
      Date.UTC(2026, 10, 2, 9, 52),
    );
    graph.failSend({ lost: true });

    expect(invitation.details.start).toStrictEqual({
      at: Date.UTC(2026, 10, 6, 13),
      allDay: false,
    });

    await responses.respond(invitation, 'accepted', english);

    expect(responses.state(invitation)).toMatchObject({
      kind: 'unknown',
      choice: 'accepted',
    });

    const [sent] = graph.sends;

    expect(sent?.raw).toContain('Subject: Re: Q4 roadmap review');
    expect(sent?.raw).toMatch(/^Message-ID: <[\da-z]+@example\.invalid>\r$/mu);
    expect(replyOf(sent)).toContain(
      'ATTENDEE;CN=Alex;PARTSTAT=ACCEPTED:mailto:Alex@example.invalid',
    );

    await responses.check(invitation);

    expect(graph.sends).toHaveLength(1);
    expect(responses.state(invitation)).toStrictEqual({
      kind: 'sent',
      choice: 'accepted',
      at: Date.UTC(2026, 10, 2, 9, 52),
    });

    close();
  });

  it('shows an Outlook meeting request’s own calendar ahead of an attached calendar file', async () => {
    expect.hasAssertions();
    const graph = createSyntheticGraph({ address: me });
    const other = calendar(
      meeting.map((line) =>
        line.replace('roadmap-42@northwind.example', 'other@example.invalid'),
      ),
    );
    const id = graph.deliver({
      calendar: calendar(meeting),
      // Graph lists an inline file only for a body that references one.
      body: { contentType: 'html', content: '<img src="cid:other">' },
      attachments: [
        {
          name: 'other.ics',
          contentType: 'text/calendar',
          bytes: [...new TextEncoder().encode(other)],
          isInline: false,
          contentId: 'other',
        },
      ],
    });
    const inbox = createInboxStore(graph.native, {
      provider: 'microsoft-graph',
    });
    await inbox.load();
    const close = inbox.retainMessage(id);

    const invitation = await invitationIn(inbox, id);

    expect(invitation.uid).toBe('roadmap-42@northwind.example');

    close();
  });

  it('leaves an Outlook meeting request readable without a card when its calendar cannot decode', async () => {
    expect.hasAssertions();
    const graph = createSyntheticGraph({ address: me });
    const id = graph.deliver({ calendar: calendar(meeting) });
    const inbox = createInboxStore(
      {
        ...graph.native,
        // Base64 that cannot decode in place of the MIME's calendar line.
        graphRequest: async (url, owner) => {
          const reply = await graph.native.graphRequest(url, owner);
          return {
            ...reply,
            body: reply.body.replace(/^[\d+/=A-Za-z]+\r$/mu, 'x\r'),
          };
        },
      },
      { provider: 'microsoft-graph' },
    );
    await inbox.load();
    const close = inbox.retainMessage(id);
    await inbox.readMessage(id);

    expect(inbox.responseSource(id)).toMatchObject({
      text: expect.stringContaining('Synthetic body.'),
    });
    expect(inbox.responseSource(id)?.calendar).toBeUndefined();

    close();
  });

  it('reads an Outlook meeting request’s calendar without decoding the file beside it', async () => {
    expect.hasAssertions();
    const graph = createSyntheticGraph({ address: me });
    const id = graph.deliver({ calendar: calendar(meeting) });
    // Each byte of a decoded part is one character before it is re-encoded.
    const file = '\0'.repeat(3 * 1024 * 1024);
    const inbox = createInboxStore(
      {
        ...graph.native,
        // Outlook's MIME carries the message's files beside its calendar.
        graphRequest: async (url, owner) => {
          const reply = await graph.native.graphRequest(url, owner);
          return {
            ...reply,
            body: reply.body.replace(
              '--meeting--',
              [
                '--meeting',
                'Content-Type: application/pdf; name="deck.pdf"',
                'Content-Disposition: attachment; filename="deck.pdf"',
                'Content-Transfer-Encoding: base64',
                '',
                btoa(file),
                '--meeting--',
              ].join('\r\n'),
            ),
          };
        },
      },
      { provider: 'microsoft-graph' },
    );
    await inbox.load();
    const close = inbox.retainMessage(id);
    const decoded = vi.spyOn(Uint8Array, 'from');
    try {
      const invitation = await invitationIn(inbox, id);

      expect(invitation.uid).toBe('roadmap-42@northwind.example');
      expect(decoded).not.toHaveBeenCalledWith(file, expect.any(Function));
    } finally {
      decoded.mockRestore();
      close();
    }
  });

  it('asks again for a revised meeting after answering the earlier one', async () => {
    expect.hasAssertions();
    const { gmail, invitation, responses, close } = await invited();
    await responses.respond(invitation, 'accepted', english);
    const revised = { ...invitation, sequence: invitation.sequence + 1 };

    expect(responses.state(revised)).toStrictEqual({ kind: 'unanswered' });

    await responses.respond(revised, 'accepted', english);

    expect(gmail.sends).toHaveLength(2);
    expect(replyOf(gmail.sends[1])).toContain('SEQUENCE:3');

    close();
  });

  it('sends nothing from an older revision once a newer one was answered', async () => {
    expect.hasAssertions();
    const { gmail, id, invitation, responses, close } = await invited();
    await responses.respond(invitation, 'accepted', english);
    const revised = { ...invitation, sequence: invitation.sequence + 1 };
    await responses.respond(revised, 'declined', english);

    expect(responses.state(invitation)).toStrictEqual({ kind: 'older' });
    expect(responses.earlier(invitation)).toBeUndefined();

    await responses.respond(invitation, 'tentative', english);
    await responses.respondAgain(invitation, 'tentative', english);

    expect(gmail.sends).toHaveLength(2);

    close();
    const later = await relaunched(gmail, id);

    expect(later.responses.state(invitation)).toStrictEqual({ kind: 'older' });
    expect(later.responses.state(revised)).toMatchObject({
      kind: 'sent',
      choice: 'declined',
    });

    later.close();
  });

  it('opens the newest answered revision’s message from an older one while the mailbox has it', async () => {
    expect.hasAssertions();
    const { gmail, id, inbox, invitation, responses, close } = await invited();
    const newer = gmail.deliver(updatedInvitation);
    await inbox.load();
    const release = inbox.retainMessage(newer);
    const revised = await invitationIn(inbox, newer);
    release();

    expect(revised).toMatchObject({ sequence: 3, message: newer });

    expect(responses.latest(invitation)).toBeUndefined();

    await responses.respond(invitation, 'accepted', english);
    await responses.respond(revised, 'declined', english);

    expect(responses.latest(invitation)).toBe(newer);
    expect(responses.latest(revised)).toBeUndefined();

    close();
    const later = await relaunched(gmail, id);

    expect(later.responses.latest(invitation)).toBe(newer);

    later.close();
    // An archived message is still in the mailbox, so Gmail is asked for it.
    gmail.archive(newer);
    await inbox.load();

    expect(responses.latest(invitation)).toBeUndefined();

    await responses.findLatest(invitation);

    expect(responses.latest(invitation)).toBe(newer);

    // The answered message left the mailbox, so nothing opens it.
    gmail.remove(newer);
    await inbox.load();

    expect(responses.latest(invitation)).toBeUndefined();

    await responses.findLatest(invitation);

    expect(responses.latest(invitation)).toBeUndefined();
  });

  it('stops offering the newer invitation Gmail deleted while the history was expired', async () => {
    expect.hasAssertions();
    const { gmail, inbox, invitation, responses, close } = await invited();
    const newer = gmail.deliver(updatedInvitation);
    await inbox.load();
    const release = inbox.retainMessage(newer);
    const revised = await invitationIn(inbox, newer);
    release();
    await responses.respond(invitation, 'accepted', english);
    await responses.respond(revised, 'declined', english);
    gmail.archive(newer);
    await inbox.load();
    await responses.findLatest(invitation);

    expect(responses.latest(invitation)).toBe(newer);

    // Gmail reports no deletions for the expired gap, so the held message is checked again.
    gmail.expireHistory();
    gmail.remove(newer);
    await inbox.load();

    expect(responses.latest(invitation)).toBeUndefined();

    close();
  });

  it('does not hold a message Gmail deleted while it was being looked up', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail();
    const id = gmail.deliver({ subject: 'Updated invitation' });
    gmail.archive(id);
    const lookup = Promise.withResolvers<undefined>();
    const answered = Promise.withResolvers<undefined>();
    const native: NativeGmail = {
      ...gmail.native,
      gmailRequest: async (path, query, request) => {
        const reply = gmail.native.gmailRequest(path, query, request);
        // oxlint-disable-next-line vitest/no-conditional-in-test -- Only the lookup's answer is held.
        if (path === `messages/${id}`) {
          answered.resolve(undefined);
          await lookup.promise;
        }
        return reply;
      },
    };
    const inbox = createInboxStore(native);
    await inbox.load();
    const found = inbox.findMessage(id);
    await answered.promise;
    gmail.remove(id);
    const synchronized = inbox.load();
    lookup.resolve(undefined);
    await Promise.all([found, synchronized]);

    expect(inbox.getSnapshot()).toMatchObject({ kind: 'ready' });
    expect(inbox.getSnapshot()).not.toHaveProperty('found');
  });

  it('treats a revision as older when a newer response’s delivery is unknown', async () => {
    expect.hasAssertions();
    const { inbox, invitation, responses, close } = await invited();
    const { uid, sequence } = invitation;
    const { start } = invitation.details;
    await inbox.recordResponse(
      { uid, sequence: sequence + 1 },
      {
        kind: 'unknown',
        uid,
        sequence: sequence + 1,
        choice: 'accepted',
        boundary: 'newer',
        start,
      },
    );

    expect(responses.state(invitation)).toStrictEqual({ kind: 'older' });
    expect(
      responses.state({ ...invitation, sequence: sequence + 2 }),
    ).toStrictEqual({ kind: 'unanswered' });
    expect(
      responses.state({
        ...invitation,
        details: { ...invitation.details, recurrence: start.at },
      }),
    ).toStrictEqual({ kind: 'unanswered' });

    close();
  });

  it('keeps a response to one meeting of a series apart from the others', async () => {
    expect.hasAssertions();
    const { gmail, id, invitation, responses, close } = await invited();
    const meetingOn = (at: number) => ({
      ...invitation,
      details: { ...invitation.details, recurrence: at },
    });
    const friday = meetingOn(Date.UTC(2026, 10, 13, 13));
    await responses.respond(friday, 'declined', english);

    expect(replyOf(gmail.sends[0])).toContain('RECURRENCE-ID:20261113T130000Z');
    expect(responses.state(invitation)).toStrictEqual({ kind: 'unanswered' });
    expect(
      responses.state(meetingOn(Date.UTC(2026, 10, 20, 13))),
    ).toStrictEqual({ kind: 'unanswered' });

    await responses.respond(invitation, 'accepted', english);
    close();
    const later = await relaunched(gmail, id);

    expect([
      later.responses.state(friday),
      later.responses.state(invitation),
    ]).toStrictEqual([
      { kind: 'sent', choice: 'declined', at: Date.UTC(2026, 10, 2, 9, 52) },
      { kind: 'sent', choice: 'accepted', at: Date.UTC(2026, 10, 2, 9, 52) },
    ]);
    expect(gmail.sends).toHaveLength(2);

    later.close();
  });

  describe('responses saved with a series meeting’s time misread as UTC', () => {
    const original = Date.UTC(2026, 10, 13, 13);
    const misread = Date.UTC(2026, 10, 13, 14);
    const occurrence = [
      ...meeting.map((line) => line.replace('20261106', '20261113')),
      'RECURRENCE-ID;TZID=Europe/Prague:20261113T140000',
    ];

    it('keeps an unknown delivery and replaces it when the person responds again', async () => {
      expect.hasAssertions();
      const { gmail, id, inbox, invitation, close } = await invited(
        undefined,
        occurrence,
      );
      const { uid, sequence } = invitation;
      const old = { uid, sequence, recurrence: misread };
      await inbox.recordResponse(old, {
        ...old,
        kind: 'unknown',
        choice: 'accepted',
        boundary: 'old',
      });
      close();
      const later = await relaunched(gmail, id);

      expect(later.responses.state(invitation)).toMatchObject({
        kind: 'unknown',
        choice: 'accepted',
      });

      await later.responses.respond(invitation, 'declined', english);

      expect(gmail.sends).toHaveLength(0);

      await later.responses.respondAgain(invitation, 'declined', english);

      expect(replyOf(gmail.sends.at(-1))).toContain(
        'RECURRENCE-ID:20261113T130000Z',
      );
      expect(later.inbox.getSnapshot()).toMatchObject({
        responses: [{ kind: 'sent', choice: 'declined', recurrence: original }],
      });

      later.close();
    });

    it('counts for the meeting at that wall-clock time, not one that starts at the misread instant', async () => {
      expect.hasAssertions();
      const { inbox, invitation, responses, close } = await invited(
        undefined,
        occurrence,
      );
      const { uid, sequence } = invitation;
      const old = { uid, sequence, recurrence: misread };
      await inbox.recordResponse(old, {
        ...old,
        kind: 'unknown',
        choice: 'accepted',
        boundary: 'old',
      });
      // 15:00 in Prague is 14:00 UTC, the instant the 14:00 meeting was misread as.
      const nextHour = {
        ...invitation,
        details: {
          ...invitation.details,
          recurrence: misread,
          recurrenceWallClock: misread + 60 * 60 * 1000,
        },
      };

      expect(responses.state(invitation)).toMatchObject({ kind: 'unknown' });
      expect(responses.state(nextHour)).toStrictEqual({ kind: 'unanswered' });

      await responses.respond(nextHour, 'declined', english);

      expect(responses.state(invitation)).toMatchObject({
        kind: 'unknown',
        choice: 'accepted',
      });

      close();
    });
  });

  it('keeps an unknown delivery when the same series meeting arrives with its time in UTC', async () => {
    expect.hasAssertions();
    const { gmail, id, invitation, responses, close } = await invited(
      undefined,
      [...meeting, 'RECURRENCE-ID;TZID=Europe/Prague:20261113T140000'],
    );
    gmail.failSend({ lost: true });
    await responses.respond(invitation, 'accepted', english);
    close();
    const sends = gmail.sends.length;
    const later = await relaunched(gmail, id);
    const { recurrenceWallClock: _inUtc, ...details } = invitation.details;
    const inUtc = { ...invitation, details };

    expect(later.responses.state(inUtc)).toMatchObject({
      kind: 'unknown',
      choice: 'accepted',
    });

    await later.responses.respond(inUtc, 'declined', english);

    expect(gmail.sends).toHaveLength(sends);
    // The meeting an hour later starts at 14:00 UTC, the wall-clock time of the answered one.
    expect(
      later.responses.state({
        ...inUtc,
        details: { ...details, recurrence: Date.UTC(2026, 10, 13, 14) },
      }),
    ).toStrictEqual({ kind: 'unanswered' });

    later.close();
  });

  it('does not say a meeting moved from a time an older build may have misread', async () => {
    expect.hasAssertions();
    const { inbox, invitation, responses, close } = await invited();
    const { uid, sequence, details } = invitation;
    const answered = {
      kind: 'sent' as const,
      uid,
      sequence: sequence - 1,
      choice: 'accepted' as const,
      start: { ...details.start, at: details.start.at + 60 * 60 * 1000 },
      at: 0,
    };
    await inbox.recordResponse(answered, answered);

    expect(responses.earlier(invitation)).toBeUndefined();

    // An all-day time names no zone to misread.
    const allDay = { ...answered.start, allDay: true };
    await inbox.recordResponse(answered, { ...answered, start: allDay });

    expect(responses.earlier(invitation)).toMatchObject({ start: allDay });

    await inbox.recordResponse(answered, { ...answered, zoned: true });

    expect(responses.earlier(invitation)).toMatchObject({ choice: 'accepted' });

    close();
  });

  it('names the earlier answer to a revision that moved the meeting', async () => {
    expect.hasAssertions();
    const { gmail, id, invitation, responses, close } = await invited();
    const hour = 60 * 60 * 1000;
    // The fixture meeting has an end.
    const { start, end = start } = invitation.details;
    const later = (time: typeof start) => ({
      ...time,
      at: time.at + 20 * hour,
    });
    const moved = {
      ...invitation,
      sequence: 3,
      details: {
        ...invitation.details,
        start: later(start),
        end: later(end),
      },
    };
    await responses.respond(invitation, 'accepted', english);

    expect(responses.earlier(moved)).toMatchObject({
      choice: 'accepted',
      start,
      end,
    });
    expect(responses.earlier({ ...invitation, sequence: 3 })).toBeUndefined();
    expect(responses.state(moved)).toStrictEqual({ kind: 'unanswered' });

    close();
    const relaunch = await relaunched(gmail, id);
    await relaunch.responses.respond(moved, 'declined', english);

    expect(relaunch.responses.earlier(moved)).toMatchObject({
      choice: 'accepted',
      start,
    });
    expect(relaunch.responses.state(moved)).toMatchObject({
      kind: 'sent',
      choice: 'declined',
    });

    relaunch.close();
  });

  it('never sends again on its own after an unknown delivery', async () => {
    expect.hasAssertions();
    const { gmail, invitation, responses, close } = await invited();
    gmail.failSend({ lost: true });

    await responses.respond(invitation, 'accepted', english);

    expect(responses.state(invitation)).toMatchObject({
      kind: 'unknown',
      choice: 'accepted',
    });

    await responses.respond(invitation, 'declined', english);

    expect(gmail.sends).toHaveLength(1);

    await responses.check(invitation);

    expect(responses.state(invitation)).toMatchObject({
      kind: 'sent',
      choice: 'accepted',
    });

    close();
  });

  it('sends after an unknown delivery only when asked to respond again', async () => {
    expect.hasAssertions();
    const { gmail, invitation, responses, close } = await invited();
    gmail.failSend({ code: 'delivery-unknown' });

    await responses.respond(invitation, 'accepted', english);
    await responses.check(invitation);

    expect(responses.state(invitation)).toMatchObject({ kind: 'unknown' });
    expect(gmail.sends).toHaveLength(0);

    await responses.respondAgain(invitation, 'accepted', english);

    expect(gmail.sends).toHaveLength(1);
    expect(responses.state(invitation)).toMatchObject({ kind: 'sent' });

    close();
  });
  /* oxlint-enable vitest/max-expects */

  it('shows a response the app quit while sending as an unknown delivery', async () => {
    expect.hasAssertions();
    const sending = Promise.withResolvers<undefined>();
    const unanswered = Promise.withResolvers<never>();
    const { gmail, id, invitation, responses, close } = await invited(
      (native) => ({
        ...native,
        gmailSend: () => {
          sending.resolve(undefined);
          return unanswered.promise;
        },
      }),
    );
    void responses.respond(invitation, 'declined', english);
    await sending.promise;
    close();

    const later = await relaunched(gmail, id);

    expect(later.responses.state(invitation)).toMatchObject({
      kind: 'unknown',
      choice: 'declined',
    });

    later.close();
  });

  it('sends nothing it cannot record', async () => {
    expect.hasAssertions();
    const { gmail, invitation, responses, close } = await invited();
    gmail.failCommit('storage-unavailable');

    await responses.respond(invitation, 'accepted', english);

    expect(gmail.sends).toHaveLength(0);
    expect(responses.state(invitation)).toStrictEqual({
      kind: 'refused',
      choice: 'accepted',
    });

    close();
  });

  it('keeps an unknown delivery when responding again cannot be recorded', async () => {
    expect.hasAssertions();
    const { gmail, invitation, responses, close } = await invited();
    gmail.failSend({ code: 'delivery-unknown' });
    await responses.respond(invitation, 'accepted', english);
    const unknown = responses.state(invitation);
    gmail.failCommit('storage-unavailable');

    await responses.respondAgain(invitation, 'declined', english);

    expect(gmail.sends).toHaveLength(0);
    expect(responses.state(invitation)).toStrictEqual(unknown);

    close();
  });

  it('restores unknown delivery when saving the confirmation fails and checks it without resending', async () => {
    expect.hasAssertions();
    let refuseConfirmation: () => void = () => undefined;
    const { gmail, id, invitation, responses, close } = await invited(
      (native) => ({
        ...native,
        gmailSend: async (message, scope) => {
          const reply = await native.gmailSend(message, scope);
          refuseConfirmation();
          return reply;
        },
      }),
    );
    refuseConfirmation = () => gmail.failCommit('unavailable');
    await responses.respond(invitation, 'accepted', english);
    close();

    const later = await relaunched(gmail, id);

    expect(later.responses.state(invitation)).toMatchObject({
      kind: 'unknown',
    });

    await later.responses.check(invitation);

    expect(later.responses.state(invitation)).toMatchObject({ kind: 'sent' });
    expect(gmail.sends).toHaveLength(1);

    later.close();
  });

  it('keeps a confirmed response when a quick second response follows a refused one', async () => {
    expect.hasAssertions();
    const restoring = Promise.withResolvers<undefined>();
    const proceed = Promise.withResolvers<undefined>();
    let held = -1;
    const { gmail, id, invitation, responses, close } = await invited(
      (native) => ({
        ...native,
        commitMailbox: async (...commit) => {
          held -= 1;
          // oxlint-disable-next-line vitest/no-conditional-in-test -- Hold only the refused response's restore at the storage boundary.
          if (held === 0) {
            restoring.resolve(undefined);
            await proceed.promise;
          }
          return native.commitMailbox(...commit);
        },
      }),
    );
    await responses.respond(invitation, 'accepted', english);
    gmail.failSend({ status: 400 }, { status: 400 });
    held = 2;
    const declining = responses.respond(invitation, 'declined', english);
    await restoring.promise;
    const retrying = responses.respond(invitation, 'tentative', english);
    proceed.resolve(undefined);
    await Promise.all([declining, retrying]);
    close();

    const later = await relaunched(gmail, id);

    expect(later.responses.state(invitation)).toStrictEqual({
      kind: 'sent',
      choice: 'accepted',
      at: Date.UTC(2026, 10, 2, 9, 52),
    });

    later.close();
  });

  it('keeps an unknown response after recording more than one metadata window of responses', async () => {
    expect.hasAssertions();
    const { gmail, id, inbox, invitation, responses, close } = await invited();
    gmail.failSend({ lost: true });
    await responses.respond(invitation, 'accepted', english);
    for (let index = 0; index < 200; index += 1) {
      const revision = { uid: `other-${index}`, sequence: 0 };
      await inbox.recordResponse(revision, {
        ...revision,
        kind: 'sent',
        choice: 'accepted',
        at: Date.UTC(2026, 10, 2, 10),
      });
    }
    close();

    const later = await relaunched(gmail, id);

    expect(later.responses.state(invitation)).toMatchObject({
      kind: 'unknown',
      choice: 'accepted',
    });

    later.close();
  });

  it('does not resurrect a removed response when a concurrent synchronization rebases', async () => {
    expect.hasAssertions();
    const reading = Promise.withResolvers<undefined>();
    const proceed = Promise.withResolvers<undefined>();
    let hold = false;
    const { gmail, id, inbox, invitation, responses, close } = await invited(
      (native) => ({
        ...native,
        gmailRequest: async (path, query, scope) => {
          // oxlint-disable-next-line vitest/no-conditional-in-test -- Hold only the next history request at the provider boundary.
          if (hold && path === 'history') {
            hold = false;
            reading.resolve(undefined);
            await proceed.promise;
          }
          return native.gmailRequest(path, query, scope);
        },
      }),
    );
    await responses.respond(invitation, 'accepted', english);
    hold = true;
    const loading = inbox.load();
    await reading.promise;
    await inbox.recordResponse(invitation, undefined);
    proceed.resolve(undefined);
    await loading;
    close();

    const later = await relaunched(gmail, id);

    expect(later.responses.state(invitation)).toStrictEqual({
      kind: 'unanswered',
    });

    later.close();
  });

  it.each([
    ['locked', { kind: 'locked' }],
    ['gmail-unavailable', { kind: 'ready', sync: 'authentication' }],
  ] as const)(
    'recovers mailbox access when recording discovers %s',
    async (code, expected) => {
      expect.hasAssertions();
      const { gmail, inbox, invitation, responses, close } = await invited();
      gmail.failOpen(code);

      await responses.respond(invitation, 'accepted', english);

      expect(inbox.getSnapshot()).toMatchObject(expected);
      expect(gmail.sends).toHaveLength(0);

      close();
    },
  );

  it('removes recorded responses with the mailbox', async () => {
    expect.hasAssertions();
    const { gmail, id, invitation, responses, close } = await invited();
    await responses.respond(invitation, 'accepted', english);
    close();
    gmail.reselect(me);

    const later = await relaunched(gmail, id);

    expect(later.responses.state(invitation)).toStrictEqual({
      kind: 'unanswered',
    });

    later.close();
  });

  it.each([
    [{ code: 'mailbox-invalidated' }, 'offline'],
    [{ status: 400 }, 'refused'],
  ] as const)(
    'keeps nothing to send later when Gmail does not take it',
    async (failure, kind) => {
      expect.hasAssertions();
      const { gmail, id, invitation, responses, close } = await invited();
      gmail.failSend(failure);

      await responses.respond(invitation, 'declined', english);

      expect(gmail.sends).toHaveLength(0);
      expect(responses.state(invitation)).toStrictEqual({
        kind,
        choice: 'declined',
      });

      close();

      const later = await relaunched(gmail, id);

      expect(later.responses.state(invitation)).toStrictEqual({
        kind: 'unanswered',
      });

      later.close();
    },
  );

  it('never sends again for a mailbox removed while sending', async () => {
    expect.hasAssertions();
    const { gmail, invitation, responses, close } = await invited();
    gmail.failSend({ code: 'mailbox-revoked' });
    await responses.respond(invitation, 'accepted', english);

    await responses.respond(invitation, 'declined', english);

    expect(gmail.sends).toHaveLength(0);
    expect(responses.state(invitation)).toStrictEqual({
      kind: 'removed',
      choice: 'accepted',
    });

    close();
  });

  it('lets the person respond again after signing in', async () => {
    expect.hasAssertions();
    const { gmail, invitation, responses, close } = await invited();
    gmail.failSend({ status: 401 });
    await responses.respond(invitation, 'accepted', english);

    responses.signedIn(invitation);
    await responses.respond(invitation, 'accepted', english);

    expect(gmail.sends).toHaveLength(1);
    expect(responses.state(invitation)).toMatchObject({ kind: 'sent' });

    close();
  });

  it.each([
    [401, 'authentication', expect.objectContaining({ text: 'Join us.' })],
    [{ code: 'locked' }, 'current', undefined],
  ] as const)(
    'preserves body access and sign-in state after invitation fetch failure %s',
    async (failure, sync, source) => {
      expect.hasAssertions();
      const gmail = createSyntheticGmail();
      const id = gmail.deliver({
        from: 'Lena Fischer <lena@northwind.example>',
        subject: 'Invitation: Q4 roadmap review',
        content: {
          text: 'Join us.',
          attachments: [
            {
              filename: 'invite.ics',
              mimeType: 'text/calendar',
              bytes: [...Buffer.from(calendar(meeting))],
            },
          ],
        },
      });
      const inbox = createInboxStore(withoutAttachments(gmail.native, failure));
      await inbox.load();
      const close = inbox.retainMessage(id);
      await inbox.readMessage(id);

      expect(inbox.responseSource(id)).toStrictEqual(source);
      expect(inbox.responseSource(id)?.calendar).toBeUndefined();
      expect(inbox.getSnapshot()).toMatchObject({ kind: 'ready', sync });

      close();
    },
  );

  it('lists the attachments of a message whose calendar part cannot decode', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail();
    const bytes = [...Buffer.from(calendar(meeting))];
    const id = gmail.deliver({
      from: 'Lena Fischer <lena@northwind.example>',
      subject: 'Invitation',
      content: {
        text: 'Join us.',
        attachments: [
          {
            filename: 'invite.ics',
            mimeType: 'text/calendar',
            bytes,
            size: bytes.length + 1,
          },
        ],
      },
    });
    const inbox = createInboxStore(gmail.native);
    await inbox.load();
    const close = inbox.retainMessage(id);
    await inbox.readMessage(id);

    expect(inbox.responseSource(id)?.calendar).toBeUndefined();
    expect(inbox.messageAttachments(id)).toContainEqual(
      expect.objectContaining({ name: 'invite.ics' }),
    );

    close();
  });

  it('keeps a cached invitation readable and asks for sign-in before fetching more parts', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail();
    const id = gmail.deliver({
      from: 'Lena Fischer <lena@northwind.example>',
      subject: 'Invitation',
      content: {
        html: '<p>Join us.</p><img src="cid:logo">',
        images: [{ contentId: 'logo', mimeType: 'image/png', bytes: [1] }],
        attachments: [
          {
            filename: 'invite.ics',
            mimeType: 'text/calendar',
            bytes: [...Buffer.from(calendar(meeting))],
          },
        ],
      },
    });
    const native = { ...withoutAttachments(gmail.native, 503) };
    const inbox = createInboxStore(native);
    await inbox.load();
    const first = inbox.retainMessage(id);
    await inbox.readMessage(id);
    first();
    const requests: string[] = [];
    native.gmailRequest = (path, query, request) => {
      requests.push(path);
      // oxlint-disable-next-line vitest/no-conditional-in-test -- Only the calendar is refused; a successful image read must not hide the rejected grant.
      return path.endsWith('/attachments/file-0')
        ? Promise.resolve({ status: 401, body: '{}' })
        : gmail.native.gmailRequest(path, query, request);
    };
    const second = inbox.retainMessage(id);
    try {
      await inbox.readMessage(id);

      expect(inbox.responseSource(id)?.html).toContain('Join us.');
      expect(inbox.getSnapshot()).toMatchObject({
        kind: 'ready',
        sync: 'authentication',
      });
      expect(requests).not.toContain(`messages/${id}/attachments/image-0`);
    } finally {
      second();
    }
  });

  it('shows the invitation once Gmail can send it after an earlier open failed', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail();
    const id = gmail.deliver({
      from: 'Lena Fischer <lena@northwind.example>',
      subject: 'Invitation: Q4 roadmap review',
      content: {
        text: 'Join us.',
        attachments: [
          {
            filename: 'invite.ics',
            mimeType: 'text/calendar',
            bytes: [...Buffer.from(calendar(meeting))],
          },
        ],
      },
    });
    const failing = withoutAttachments(gmail.native, 503);
    const native = { ...gmail.native };
    const inbox = createInboxStore(native);
    native.gmailRequest = failing.gmailRequest;
    await inbox.load();
    const first = inbox.retainMessage(id);
    await inbox.readMessage(id);
    const missing = inbox.responseSource(id)?.calendar;
    first();
    native.gmailRequest = gmail.native.gmailRequest;
    const second = inbox.retainMessage(id);
    await inbox.readMessage(id);

    expect(missing).toBeUndefined();
    expect(inbox.responseSource(id)?.calendar).toContain(
      'UID:roadmap-42@northwind.example',
    );

    second();
  });

  it('hides a shown invitation when its cached calendar retry discovers mailbox-revoked', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail();
    const id = gmail.deliver({
      from: 'Lena Fischer <lena@northwind.example>',
      subject: 'Invitation',
      content: {
        text: 'Join us.',
        attachments: [
          {
            filename: 'invite.ics',
            mimeType: 'text/calendar',
            bytes: [...Buffer.from(calendar(meeting))],
          },
        ],
      },
    });
    const native = { ...withoutAttachments(gmail.native, 503) };
    const inbox = createInboxStore(native);
    await inbox.load();
    const close = inbox.retainMessage(id);
    await inbox.readMessage(id);
    native.gmailRequest = withoutAttachments(gmail.native, {
      code: 'mailbox-revoked',
    }).gmailRequest;
    try {
      await inbox.readMessage(id, { refresh: true });

      expect(inbox.responseSource(id)).toBeUndefined();
      expect(inbox.messageBody(id)).toMatchObject({ kind: 'unavailable' });
    } finally {
      close();
    }
  });

  it('prevents simultaneous readers of one Inbox from sending twice', async () => {
    expect.hasAssertions();
    const { inbox, invitation, gmail, responses, close } = await invited();
    const otherReader = invitationResponses(inbox);

    await Promise.all([
      responses.respond(invitation, 'accepted', english),
      otherReader.respond(invitation, 'declined', english),
    ]);

    expect(gmail.sends).toHaveLength(1);
    expect(otherReader.state(invitation)).toMatchObject({
      kind: 'sent',
      choice: 'accepted',
    });

    close();
  });

  describe('card text shared by the Mac, iPhone and iPad readers', () => {
    const utc = (options: Intl.DateTimeFormatOptions) =>
      new Intl.DateTimeFormat('en-US', { ...options, timeZone: 'UTC' });
    // Pinned to UTC so the expected text doesn't depend on the test machine's time zone.
    const formats = {
      ...createInvitationFormats('en-US'),
      day: utc({
        weekday: 'short',
        day: 'numeric',
        month: 'short',
        year: 'numeric',
      }),
      time: utc({ hour: 'numeric', minute: '2-digit' }),
      weekday: utc({ weekday: 'short' }),
      dayMonth: utc({ day: 'numeric', month: 'short' }),
      date: utc({ day: 'numeric', month: 'short', year: 'numeric' }),
      year: utc({ year: 'numeric' }),
      earlierDay: utc({ weekday: 'short', day: 'numeric', month: 'short' }),
    };
    const organizer = {
      name: 'Lena Fischer',
      address: 'lena@northwind.example',
    };
    const when = (
      start: { at: number; allDay: boolean },
      end?: { at: number; allDay: boolean },
    ) =>
      invitationWhen(english, formats, {
        organizer,
        start,
        ...(end === undefined ? {} : { end }),
      } as Parameters<typeof invitationWhen>[2]).replaceAll('\u202F', ' ');

    it('reads an all-day end as exclusive', () => {
      expect.hasAssertions();

      const allDay = (date: number) => ({
        at: Date.UTC(2026, 10, date),
        allDay: true,
      });
      expect(when(allDay(6), allDay(7))).toBe('Fri, Nov 6, 2026, all day');
      expect(when(allDay(6), allDay(9))).toBe(
        'Fri, Nov 6, 2026 – Sun, Nov 8, 2026, all day',
      );
    });

    it('keeps weekly weekday labels in the interface language with cs-CZ regional formats', () => {
      expect.hasAssertions();
      const regional = createInvitationFormats('cs-CZ');
      const labels = [
        'Sundays',
        'Mondays',
        'Tuesdays',
        'Wednesdays',
        'Thursdays',
        'Fridays',
        'Saturdays',
      ];
      for (const [index, label] of labels.entries()) {
        const start = new Date(2026, 10, 8 + index, 14).getTime();
        expect(
          invitationWhen(english, regional, {
            start: { at: start, allDay: false },
            end: { at: start + 3_600_000, allDay: false },
            starts: [start, start + 7 * 86_400_000],
          }),
        ).toBe(`${label}, 14:00–15:00`);
      }
    });

    it('names the first meeting when a clock change moves only a later end', () => {
      expect.hasAssertions();
      const prague = (options: Intl.DateTimeFormatOptions) =>
        new Intl.DateTimeFormat('en-US', {
          ...options,
          timeZone: 'Europe/Prague',
        });
      const { details } = offered(
        calendar([
          ...meeting.map((line) =>
            line
              .replace('20261106T140000', '20270321T013000')
              .replace('20261106T150000', '20270321T033000'),
          ),
          'RRULE:FREQ=WEEKLY;COUNT=3',
        ]),
      );

      expect(
        invitationWhen(
          english,
          {
            ...formats,
            day: prague({
              weekday: 'short',
              day: 'numeric',
              month: 'short',
              year: 'numeric',
            }),
            time: prague({ hour: 'numeric', minute: '2-digit' }),
            weekday: prague({ weekday: 'short' }),
          },
          details,
        ).replaceAll('\u202F', ' '),
      ).toBe('Sun, Mar 21, 2027, 1:30 AM–3:30 AM');
    });

    it('gives the organizer’s time beneath the device’s when their zone differs', () => {
      expect.hasAssertions();
      // The card's formats on a device in Prague, in 24-hour British English.
      const device = createInvitationFormats('en-GB', 'Europe/Prague');
      // The fixture's meeting, 14:00–15:00 Prague time, with its times as `edit` makes them.
      const organizerTime = (edit: (line: string) => string) =>
        invitationOrganizerTime(
          english,
          device,
          offered(calendar(meeting.map(edit))).details,
        );
      const inZone = (zone: string, start = '140000', end = '150000') =>
        organizerTime((line) =>
          line
            .replace(
              'Europe/Prague:20261106T140000',
              `${zone}:20261106T${start}`,
            )
            .replace(
              'Europe/Prague:20261106T150000',
              `${zone}:20261106T${end}`,
            ),
        );

      // A zone whose clock reads the same as the device's still names it.
      expect([
        inZone('Europe/Lisbon', '130000', '140000'),
        inZone('Europe/Berlin'),
      ]).toStrictEqual([
        'Your time (Prague). For Lena in Lisbon: 13:00–14:00.',
        'Your time (Prague). For Lena in Berlin: 14:00–15:00.',
      ]);
      // Exchange names the zone by its Windows ID.
      expect(inZone('GMT Standard Time', '130000', '140000')).toBe(
        'Your time (Prague). For Lena in London: 13:00–14:00.',
      );
      // On another day for the organizer, their days too.
      expect(inZone('America/Los_Angeles', '160000', '170000')).toBe(
        'Your time (Prague). For Lena in Los Angeles: Fri, 6 Nov 2026, 16:00–17:00.',
      );
      expect(
        organizerTime((line) =>
          line
            .replace(
              'Europe/Prague:20261106T140000',
              'Asia/Tokyo:20261107T070000',
            )
            .replace(
              'Europe/Prague:20261106T150000',
              'Asia/Tokyo:20261107T080000',
            )
            .replace('ORGANIZER;CN="Fischer, Lena"', 'ORGANIZER'),
        ),
      ).toBe(
        'Your time (Prague). For lena@northwind.example in Tokyo: Sat, 7 Nov 2026, 7:00–8:00.',
      );
      // The device's own zone, a UTC time and an all-day meeting add no line.
      expect([
        organizerTime((line) => line),
        organizerTime((line) =>
          line
            .replace(
              'DTSTART;TZID=Europe/Prague:20261106T140000',
              'DTSTART:20261106T130000Z',
            )
            .replace(
              'DTEND;TZID=Europe/Prague:20261106T150000',
              'DTEND:20261106T140000Z',
            ),
        ),
        organizerTime((line) =>
          line
            .replace(
              'DTSTART;TZID=Europe/Prague:20261106T140000',
              'DTSTART;VALUE=DATE:20261106',
            )
            .replace(
              'DTEND;TZID=Europe/Prague:20261106T150000',
              'DTEND;VALUE=DATE:20261107',
            ),
        ),
      ]).toStrictEqual([undefined, undefined, undefined]);
    });

    it('adds no organizer time for the device’s zone by another name', () => {
      expect.hasAssertions();
      // The device's formats keep its zone's name as given, as Hermes does; Node's ICU merges them.
      const asGiven = (device: string, organizer: string) => {
        const formats = createInvitationFormats('en-GB', device);
        return invitationOrganizerTime(
          english,
          {
            ...formats,
            time: Object.assign(formats.time, {
              resolvedOptions: () => ({
                ...Intl.DateTimeFormat.prototype.resolvedOptions.call(
                  formats.time,
                ),
                timeZone: device,
              }),
            }),
          },
          offered(
            calendar(
              meeting.map((line) =>
                line.replace('TZID=Europe/Prague', `TZID=${organizer}`),
              ),
            ),
          ).details,
        );
      };
      expect([
        asGiven('Europe/Kyiv', 'Europe/Kiev'),
        asGiven('Europe/Kyiv', 'FLE Standard Time'),
        asGiven('Asia/Kolkata', 'India Standard Time'),
        asGiven('UTC', 'GMT'),
      ]).toStrictEqual([undefined, undefined, undefined, undefined]);
    });

    it('blocks only a response that could be sent while offline or signed out', () => {
      expect.hasAssertions();
      const invitation = offered(calendar(meeting));
      const responding = (state: ResponseState, sync: string) =>
        invitationResponding(english, formats, {
          invitation,
          state,
          sync,
          provider: 'Gmail',
          others: 0,
          earlier: undefined,
        });

      expect([
        responding({ kind: 'unanswered' }, 'retry'),
        responding({ kind: 'refused', choice: 'declined' }, 'authentication'),
        responding({ kind: 'sending', choice: 'accepted' }, 'retry'),
        responding({ kind: 'unanswered' }, 'idle'),
      ]).toMatchObject([
        { blocked: 'offline', status: { title: 'You’re offline' } },
        {
          blocked: 'authentication',
          status: { title: 'Gmail needs you to sign in again' },
        },
        { blocked: undefined, status: { title: 'Sending your response…' } },
        { blocked: undefined, status: { title: 'Not answered yet' } },
      ]);
    });
  });
});
