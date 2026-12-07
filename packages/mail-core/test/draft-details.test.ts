import type { DetailChange } from '@private-email/mail-core/assistance';
import type { SemanticDocument } from '@private-email/mail-core/semantic-document';

import { checkDetails } from '@private-email/mail-core/assistance';

const whole = (
  text: string,
  body: SemanticDocument = [{ kind: 'paragraph', spans: [{ text }] }],
) => ({ text, draft: { body }, selection: { start: 0, end: text.length } });

describe('the Writing tools detail check', () => {
  it('lists changed, removed and added details and the kept ones', () => {
    expect.hasAssertions();
    // Callers can read the compared values after narrowing the reported outcome.
    expectTypeOf<DetailChange>()
      .extract<{ status: 'changed' | 'uncertain' }>()
      .toHaveProperty('result')
      .toBeString();
    expectTypeOf<DetailChange>()
      .extract<{ status: 'removed' }>()
      .toHaveProperty('original')
      .toBeString();
    expectTypeOf<DetailChange>()
      .extract<{ status: 'added' }>()
      .toHaveProperty('result')
      .toBeString();
    expect(
      checkDetails(
        whole(
          'Done — I booked Taberna da Graça for 8 pm on Saturday and paid the €40 deposit. Taxi at 5:30 works. See https://tabernadagraca.pt/r/4821.',
        ),
        'Booked Taberna da Graça for 8 pm Saturday, 1 Nov, and paid the €45 deposit. https://tabernadagraca.pt/r/4812 Questions: reservas@tabernadagraca.pt',
      ),
    ).toStrictEqual({
      kept: ['8 pm'],
      changes: [
        {
          kind: 'date',
          status: 'uncertain',
          original: 'Saturday',
          result: 'Saturday, 1 Nov',
        },
        { kind: 'amount', status: 'changed', original: '€40', result: '€45' },
        { kind: 'time', status: 'removed', original: '5:30' },
        {
          kind: 'link',
          status: 'changed',
          original: 'https://tabernadagraca.pt/r/4821',
          result: 'https://tabernadagraca.pt/r/4812',
        },
        {
          kind: 'email',
          status: 'added',
          result: 'reservas@tabernadagraca.pt',
        },
      ],
    });
  });

  it('accepts only unambiguous differences in writing', () => {
    expect.hasAssertions();
    // Spacing, letter case, a currency's side and sentence punctuation after a link are equal.
    expect(
      checkDetails(
        whole(
          'Call at 8 P.M. or write to Ana.Kovac@Example.com. It costs 40 € (see www.example.com/menu_(2026)).',
        ),
        'Call at 8pm or write to ana.kovac@example.com; it costs €40, see www.example.com/menu_(2026)',
      ),
    ).toStrictEqual({
      kept: [
        '8 P.M.',
        'Ana.Kovac@Example.com',
        '40 €',
        'www.example.com/menu_(2026)',
      ],
      changes: [],
    });
    // A number written as a word is removed; a regrouped number and a reformatted date may be the
    // same and stay uncertain; an edited quote changed.
    expect(
      checkDetails(whole('We need 3 rooms.'), 'We need three rooms.').changes,
    ).toStrictEqual([{ kind: 'number', status: 'removed', original: '3' }]);
    expect(
      checkDetails(
        whole('For 1,000 guests on 2026-11-01, “the whole team”.'),
        'For 1000 guests on 1 November 2026, “the team”.',
      ).changes,
    ).toStrictEqual([
      {
        kind: 'number',
        status: 'uncertain',
        original: '1,000',
        result: '1000',
      },
      {
        kind: 'date',
        status: 'uncertain',
        original: '2026-11-01',
        result: '1 November 2026',
      },
      {
        kind: 'quote',
        status: 'changed',
        original: 'the whole team',
        result: 'the team',
      },
    ]);
  });

  it('compares whole numbers, bare addresses with ports and link punctuation', () => {
    expect.hasAssertions();
    const changes = (original: string, result: string) =>
      checkDetails(whole(original), result).changes;
    expect(changes('Balance: -40.', 'Balance: 40.')).toStrictEqual([
      { kind: 'number', status: 'changed', original: '-40', result: '40' },
    ]);
    expect(
      changes('Refund -€40 and .5 mg', 'Refund €40 and 5 mg'),
    ).toStrictEqual([
      { kind: 'amount', status: 'changed', original: '-€40', result: '€40' },
      { kind: 'number', status: 'changed', original: '.5', result: '5' },
    ]);
    expect(
      changes(
        'See example.com/old and example.com:8080/old.',
        'See example.com/new and example.com:8080/new.',
      ),
    ).toStrictEqual([
      {
        kind: 'link',
        status: 'changed',
        original: 'example.com/old',
        result: 'example.com/new',
      },
      {
        kind: 'link',
        status: 'changed',
        original: 'example.com:8080/old',
        result: 'example.com:8080/new',
      },
    ]);
    expect(
      changes(
        'See https://example.com/approve!',
        'See https://example.com/approve',
      ),
    ).toStrictEqual([
      {
        kind: 'link',
        status: 'uncertain',
        original: 'https://example.com/approve!',
        result: 'https://example.com/approve',
      },
    ]);
  });

  it('compares compact, qualified and punctuation currency markers as complete amounts', () => {
    expect.hasAssertions();
    expect(
      checkDetails(
        whole('Pay 40USD, USD-40, C$40, S/40 or 40 zł.'),
        'Pay 40EUR, USD+40, A$40, S$40 or 40 kr.',
      ).changes,
    ).toStrictEqual([
      { kind: 'amount', status: 'changed', original: '40USD', result: '40EUR' },
      {
        kind: 'amount',
        status: 'changed',
        original: 'USD-40',
        result: 'USD+40',
      },
      { kind: 'amount', status: 'changed', original: 'C$40', result: 'A$40' },
      { kind: 'amount', status: 'changed', original: 'S/40', result: 'S$40' },
      { kind: 'amount', status: 'changed', original: '40 zł', result: '40 kr' },
    ]);
    expect(checkDetails(whole('PAY $40'), 'PAY $45').changes).toStrictEqual([
      { kind: 'amount', status: 'changed', original: '$40', result: '$45' },
    ]);
    expect(
      checkDetails(whole('Pay C$40 at 8.30 am.'), 'Pay 40 C$ at 8.30am.'),
    ).toStrictEqual({ kept: ['C$40', '8.30 am'], changes: [] });
  });

  it('reads ambiguous lowercase standalone names as words and flags unambiguous lowercase dates', () => {
    expect.hasAssertions();
    expect(
      checkDetails(
        whole(
          'You may want to march on, sat by the sun. An august guest watched.',
        ),
        'You might want to go on. An esteemed guest watched.',
      ).changes,
    ).toStrictEqual([]);
    expect(
      checkDetails(whole('See you in May.'), 'See you in June.').changes,
    ).toStrictEqual([
      { kind: 'date', status: 'changed', original: 'May', result: 'June' },
    ]);
    for (const date of ['monday', 'january']) {
      expect(
        checkDetails(whole(`Meet on ${date}.`), 'Meet soon.').changes,
      ).toStrictEqual([{ kind: 'date', status: 'removed', original: date }]);
      expect(
        checkDetails(
          whole(`Meet on ${date}.`),
          `Meet on ${date.toUpperCase()}.`,
        ),
      ).toStrictEqual({ kept: [date], changes: [] });
    }
  });

  it('compares yearless dates, addresses with apostrophes and quotes across lines whole', () => {
    expect.hasAssertions();
    const changes = (original: string, result: string) =>
      checkDetails(whole(original), result).changes;
    expect(changes('Meet on 11/01.', 'Meet on 01/11.')).toStrictEqual([
      { kind: 'date', status: 'changed', original: '11/01', result: '01/11' },
    ]);
    expect(
      changes(
        "Write to o'connor@example.com.",
        "Write to d'connor@example.com.",
      ),
    ).toStrictEqual([
      {
        kind: 'email',
        status: 'changed',
        original: "o'connor@example.com",
        result: "d'connor@example.com",
      },
    ]);
    expect(
      changes("Write to 'bob@example.com'.", 'Write to bob@example.com.'),
    ).toStrictEqual([]);
    expect(
      changes(
        'He said “Please approve\nthe full budget”.',
        'He said “Please reject\nthe full budget”.',
      ),
    ).toStrictEqual([
      {
        kind: 'quote',
        status: 'changed',
        original: 'Please approve the full budget',
        result: 'Please reject the full budget',
      },
    ]);
  });

  it('compares complete details across email, mailto link and zoned time forms', () => {
    expect.hasAssertions();
    for (const { kind, original, result } of [
      {
        kind: 'email',
        original: '!bob@example.com',
        result: '?bob@example.com',
      },
      {
        kind: 'link',
        original: 'mailto:bob@example.com?subject=Approve',
        result: 'mailto:bob@example.com?subject=Reject',
      },
      { kind: 'time', original: '12:30+01:00', result: '12:30-01:00' },
    ] satisfies ReadonlyArray<{
      kind: DetailChange['kind'];
      original: string;
      result: string;
    }>) {
      expect(checkDetails(whole(original), result)).toStrictEqual({
        kept: [],
        changes: [{ kind, status: 'changed', original, result }],
      });
    }
  });

  it('keeps space and apostrophe thousands grouping separate from ordinary spacing', () => {
    expect.hasAssertions();
    expect(checkDetails(whole('1 500'), '500 1').changes).not.toStrictEqual([]);
    expect(checkDetails(whole('1 500'), '1500').changes).toStrictEqual([
      {
        kind: 'number',
        status: 'uncertain',
        original: '1 500',
        result: '1500',
      },
    ]);
    expect(checkDetails(whole('€1\u202F500'), '€1500').changes).toStrictEqual([
      {
        kind: 'amount',
        status: 'uncertain',
        original: '€1\u202F500',
        result: '€1500',
      },
    ]);
    expect(
      checkDetails(whole("Pay CHF 1'500."), 'Pay CHF 1500.').changes,
    ).toMatchObject([{ kind: 'amount', status: 'uncertain' }]);
    expect(
      checkDetails(
        whole('1 / 200 and 12:30 P.M. UTC and 10 %'),
        '1/200 and 12:30pm UTC and 10%',
      ).changes,
    ).toStrictEqual([]);
  });

  it('does not let an inch mark consume the next quoted passage across lines', () => {
    expect.hasAssertions();
    expect(
      checkDetails(
        whole('Use 12" pipe.\nHe said "approve".'),
        'Use 12" pipe.\nHe said "reject".',
      ),
    ).toStrictEqual({
      kept: ['12'],
      changes: [
        {
          kind: 'quote',
          status: 'changed',
          original: 'approve',
          result: 'reject',
        },
      ],
    });
    expect(
      checkDetails(whole('" approve "'), '" reject "').changes,
    ).toStrictEqual([
      {
        kind: 'quote',
        status: 'changed',
        original: 'approve',
        result: 'reject',
      },
    ]);
  });

  it('keeps an added or removed year uncertain without matching part of a day or year', () => {
    expect.hasAssertions();
    for (const [original, result, status] of [
      ['3 Nov', '3 Nov 2026', 'uncertain'],
      ['3 Nov 2026', '3 Nov', 'uncertain'],
      ['Nov 3', 'Nov 31', 'changed'],
      ['3 Nov 2026', '3 Nov 2027', 'changed'],
    ] as const) {
      expect(checkDetails(whole(original), result)).toStrictEqual({
        kept: [],
        changes: [{ kind: 'date', status, original, result }],
      });
    }
  });

  it('compares the complete date, time and zone of an ISO timestamp', () => {
    expect.hasAssertions();
    for (const [original, result] of [
      ['2026-11-01T12:30Z', '2026-11-01T13:30Z'],
      ['2026-11-01T12:30+01:00', '2026-11-01T12:30+02:00'],
      ['2026-11-01T12:30:00.125Z', '2026-11-01T12:30:00.126Z'],
    ] as const) {
      expect(checkDetails(whole(original), result)).toStrictEqual({
        kept: [],
        changes: [{ kind: 'date', status: 'changed', original, result }],
      });
    }
  });

  it('preserves complete amounts when dates take precedence', () => {
    expect.hasAssertions();
    for (const [original, result] of [
      ['€1.50', '€1.60'],
      ['12.10 EUR', '12.20 EUR'],
    ] as const) {
      expect(checkDetails(whole(original), result)).toStrictEqual({
        kept: [],
        changes: [{ kind: 'amount', status: 'changed', original, result }],
      });
    }
  });

  it('distinguishes amount signs from exponent signs and reads signed exponents without word suffixes', () => {
    expect.hasAssertions();
    for (const [original, result] of [
      ['$1e-3', '-$1e-3'],
      ['USD1E-3', 'USD-1E-3'],
    ] as const) {
      expect(checkDetails(whole(original), result)).toStrictEqual({
        kept: [],
        changes: [{ kind: 'amount', status: 'changed', original, result }],
      });
    }
    for (const [original, result] of [
      ['1E+3', '1E+4'],
      ['.5e-3', '.5e-4'],
      ['-1e3s', '-1e4s'],
    ] as const) {
      expect(checkDetails(whole(original), result).changes).toStrictEqual([
        {
          kind: 'number',
          status: 'changed',
          original: original.replace(/s$/u, ''),
          result: result.replace(/s$/u, ''),
        },
      ]);
    }
    for (const [original, result, kept] of [
      ['3e place', '3e rue', ['3']],
      ['2e-mail', '2e-letter', ['2']],
      ['0x1e3', '0x1e4', ['0']],
      ['ref1e3', 'ref1e4', []],
    ] as const) {
      expect(checkDetails(whole(original), result)).toStrictEqual({
        kept,
        changes: [],
      });
    }
  });

  it('recognizes web schemes and punycode prefixes in any letter case', () => {
    expect.hasAssertions();
    for (const address of ['shop.XN--P1AI', 'HTTPS://127.0.0.1']) {
      const original = `${address}/old`;
      const result = `${address}/new`;
      expect(checkDetails(whole(original), result)).toStrictEqual({
        kept: [],
        changes: [{ kind: 'link', status: 'changed', original, result }],
      });
    }
  });

  it('keeps the destinations of selected links that their words do not show', () => {
    expect.hasAssertions();
    const body: SemanticDocument = [
      {
        kind: 'paragraph',
        spans: [
          { text: 'Here is the ' },
          {
            text: 'booking',
            link: 'https://tabernadagraca.pt/r/4821',
            marks: ['bold'],
          },
          { text: ' confirmation', link: 'https://tabernadagraca.pt/r/4821' },
          { text: '. Ask ' },
          { text: 'the restaurant', link: 'mailto:reservas@tabernadagraca.pt' },
          { text: '.' },
        ],
      },
      {
        kind: 'paragraph',
        spans: [{ text: 'Not selected', link: 'https://example.com/' }],
      },
    ];
    const text = 'Here is the booking confirmation. Ask the restaurant.';
    const original = {
      text,
      draft: { body },
      selection: { start: 0, end: text.length },
    };
    // Plain result text cannot carry a link, so it is removed unless written out.
    expect(
      checkDetails(original, 'The booking confirmation is attached.'),
    ).toStrictEqual({
      kept: [],
      changes: [
        {
          kind: 'link',
          status: 'removed',
          label: 'booking confirmation',
          original: 'https://tabernadagraca.pt/r/4821',
        },
        {
          kind: 'email',
          status: 'removed',
          label: 'the restaurant',
          original: 'reservas@tabernadagraca.pt',
        },
      ],
    });
    expect(
      checkDetails(
        original,
        'Booking: https://tabernadagraca.pt/r/4821. Ask reservas@tabernadagraca.pt.',
      ),
    ).toStrictEqual({
      kept: ['https://tabernadagraca.pt/r/4821', 'reservas@tabernadagraca.pt'],
      changes: [],
    });
  });

  it("decides by a link's own destination and keeps mismatched destinations visible", () => {
    expect.hasAssertions();
    const linked = (spans: SemanticDocument[number]['spans']) => {
      const words = spans.map((span) => span.text).join('');
      return whole(words, [{ kind: 'paragraph', spans }]);
    };
    expect(
      checkDetails(
        linked([
          { text: 'See ' },
          { text: 'example.com', link: 'https://example.com/' },
        ]),
        'See example.com',
      ),
    ).toStrictEqual({ kept: ['example.com'], changes: [] });
    for (const { text, href, kind, originalTarget } of [
      {
        text: 'https://example.com/approve.',
        href: 'https://example.com/approve.',
        kind: 'link',
        originalTarget: 'https://example.com/approve.',
      },
      {
        text: 'https://example.com/reviewed',
        href: 'https://example.com/review',
        kind: 'link',
        originalTarget: 'https://example.com/review',
      },
      {
        text: 'ana@example.com',
        href: 'mailto:ana@example.com?cc=other@example.com',
        kind: 'link',
        originalTarget: 'mailto:ana@example.com?cc=other@example.com',
      },
    ] as const) {
      expect(
        checkDetails(
          linked([{ text: 'Open ' }, { text, link: href }]),
          `Open ${text.replace(/\.$/u, '')}`,
        ).changes,
      ).toStrictEqual([
        { kind, status: 'removed', label: text, original: originalTarget },
      ]);
    }
  });

  it('compares the links the applied result carries', () => {
    expect.hasAssertions();
    // Replaced text keeps the link of its first replaced character.
    const linked = (text: string, link: string) =>
      whole(text, [{ kind: 'paragraph', spans: [{ text, link }] }]);
    expect(
      checkDetails(
        linked('https://example.com/old', 'https://example.com/old'),
        'https://example.com/new',
      ),
    ).toStrictEqual({
      kept: ['https://example.com/old'],
      changes: [
        { kind: 'link', status: 'added', result: 'https://example.com/new' },
      ],
    });
    expect(
      checkDetails(linked('read here', 'https://example.com/x'), 'see this'),
    ).toStrictEqual({ kept: ['https://example.com/x'], changes: [] });
  });

  it('retains zones after meridiem full stops and time parts in ranges', () => {
    expect.hasAssertions();
    expect(
      checkDetails(whole('8:30:05.2 PM. UTC'), '8:30:05.2 PM. PST'),
    ).toStrictEqual({
      kept: [],
      changes: [
        {
          kind: 'time',
          status: 'changed',
          original: '8:30:05.2 PM. UTC',
          result: '8:30:05.2 PM. PST',
        },
      ],
    });
    expect(
      checkDetails(whole('8:30:05.2 PM. UTC'), '8:30:05.2pm UTC'),
    ).toStrictEqual({ kept: ['8:30:05.2 PM. UTC'], changes: [] });
    for (const [original, result] of [
      ['8h30 CEST', '8h30 AEDT'],
      ['8h30 a.m.–9h30 a.m.', '9h30 a.m.–8h30 a.m.'],
    ] as const) {
      expect(checkDetails(whole(original), result)).toStrictEqual({
        kept: [],
        changes: [{ kind: 'time', status: 'changed', original, result }],
      });
    }
  });

  it('compares time, date and amount ranges as single details and flags reversals', () => {
    expect.hasAssertions();
    expect(
      checkDetails(
        whole('Available 09:00–17:00, 8am–9am, Mon–Fri.'),
        'Available 17:00–09:00, 9am–8am, Fri–Mon.',
      ).changes.map(({ kind, status }) => `${kind} ${status}`),
    ).toStrictEqual(['time changed', 'time changed', 'date changed']);
    expect(
      checkDetails(
        whole('€40 – €50, 8 P.M. until 9 P.M.'),
        '40€–50€, 8pm until 9pm',
      ),
    ).toStrictEqual({
      kept: ['€40 – €50', '8 P.M. until 9 P.M.'],
      changes: [],
    });
    for (const [original, result] of [
      ['3 Nov–4 Nov', '3 Nov to 4 Nov'],
      ['3 Nov–4 Nov', '3 Nov–4pm'],
      ['1,000–2,000', '1000–3000'],
      ['€40/€50', '€50/€40'],
      ['€40 – €-50', '€-40 – €50'],
    ] as const) {
      const { changes } = checkDetails(whole(original), result);
      expect(changes).not.toHaveLength(0);
      expect(changes.map(({ status }) => status)).not.toContain('uncertain');
    }
  });

  it('keeps changes inside Unicode minus values, phone numbers and fraction ranges visible', () => {
    expect.hasAssertions();
    for (const [original, result] of [
      ['−40', '40'],
      ['555-123-4567', '555-456-1237'],
      ['1/2–3/4', '3/4–1/2'],
    ] as const) {
      expect(checkDetails(whole(original), result).changes).not.toHaveLength(0);
      expect(checkDetails(whole(original), original).changes).toStrictEqual([]);
    }
  });

  it('preserves a complete date or time after a word that is also a currency code', () => {
    expect.hasAssertions();
    for (const [original, result] of [
      ['Try 8.30 am', 'Try 8.30 pm'],
      ['all 3 November and 4 December', 'all 4 November and 3 December'],
      ['TRY8h30', 'USD8h30'],
    ] as const) {
      expect(checkDetails(whole(original), result).changes).not.toHaveLength(0);
    }
    expect(checkDetails(whole('for 8 pm'), 'for 8 am')).toStrictEqual({
      kept: [],
      changes: [
        { kind: 'time', status: 'changed', original: '8 pm', result: '8 am' },
      ],
    });
  });

  it('keeps adjacent date and time separate and gives bare-start ranges the kind of their typed end', () => {
    expect.hasAssertions();
    expect(
      checkDetails(whole('Meet Monday: 9am.'), 'Meet Monday at 9am.'),
    ).toStrictEqual({ kept: ['Monday', '9am'], changes: [] });
    expect(
      checkDetails(whole('Stay 3–5 Nov.'), 'Stay 3 Nov–5 Nov.').changes,
    ).toMatchObject([
      { kind: 'date', status: 'uncertain', original: '3–5 Nov' },
    ]);
    expect(
      checkDetails(whole('Pay 40–50€.'), 'Pay 40€–50€.').changes,
    ).toMatchObject([
      { kind: 'amount', original: '40–50€', result: '40€–50€' },
    ]);
    expect(
      checkDetails(whole('Open 9–5pm.'), 'Open 9–6pm.').changes,
    ).toMatchObject([{ kind: 'time', status: 'changed' }]);
    expect(checkDetails(whole('3–5–7pm'), '3–5–7am').changes).not.toHaveLength(
      0,
    );
  });

  it('keeps abbreviated calendar parts and two-digit year mismatches visible', () => {
    expect.hasAssertions();
    for (const [original, result] of [
      ['Mon., 11/2 and Tue., 11/3', 'Tue., 11/2 and Mon., 11/3'],
      ['2 Nov.2026 and 3 Dec.2027', '2 Nov.2027 and 3 Dec.2026'],
    ] as const) {
      expect(checkDetails(whole(original), result).changes).toMatchObject([
        { kind: 'date', status: 'changed' },
        { kind: 'date', status: 'changed' },
      ]);
    }
    for (const [original, result] of [
      ['26 Nov 2026', '26/11/25'],
      ['1 Nov 2026', '01/11/0026'],
      ['Nov 26', '2026-11-05'],
    ] as const) {
      expect(checkDetails(whole(original), result).changes).toMatchObject([
        { kind: 'date', status: 'changed' },
      ]);
      expect(checkDetails(whole(result), original).changes).toMatchObject([
        { kind: 'date', status: 'changed' },
      ]);
    }
    expect(
      checkDetails(whole('Meet 3 Nov 26.'), 'Meet 2026-11-03.').changes,
    ).toMatchObject([{ kind: 'date', status: 'uncertain' }]);
  });

  it('compares the day and month separately when they have the same number', () => {
    expect.hasAssertions();
    for (const [original, result] of [
      ['11 Nov 2026', '12/11/26'],
      ['11 Nov 2026', '11/12/26'],
      ['11 Nov 2026', '2026-11-12'],
      ['11 Nov 2026 to 12 Dec 2026', '12/11/26 to 12/12/26'],
    ] as const) {
      expect(checkDetails(whole(original), result).changes).toMatchObject([
        { kind: 'date', status: 'changed' },
      ]);
    }
    expect(
      checkDetails(whole('11 Nov 2026'), '11/11/26').changes,
    ).toMatchObject([{ kind: 'date', status: 'uncertain' }]);
  });

  it('reads comma-separated times, leading decimals, plus signs and compact trailing-currency ranges', () => {
    expect.hasAssertions();
    expect(
      checkDetails(whole('Available 8am,9am.'), 'Available 8pm,9am.').changes,
    ).toMatchObject([
      { kind: 'time', status: 'changed', original: '8am', result: '8pm' },
    ]);
    expect(checkDetails(whole('40€.50€'), '40€ 50€').changes).toContainEqual({
      kind: 'amount',
      status: 'changed',
      original: '.50€',
      result: '50€',
    });
    expect(checkDetails(whole('40€+50€'), '40€ 50€').changes).toMatchObject([
      { kind: 'amount', status: 'changed' },
    ]);
    expect(
      checkDetails(
        whole('Pay 40€-50€ and 60€-70€.'),
        'Pay 40€-70€ and 60€-50€.',
      ).changes.map(({ kind, status }) => [kind, status]),
    ).toStrictEqual([
      ['amount', 'changed'],
      ['amount', 'changed'],
    ]);
  });
});
