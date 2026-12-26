import * as Vitest from '@effect/vitest';
import * as Effect from 'effect/Effect';
import * as Base64 from 'effect/encoding/Base64';
import * as Base64Url from 'effect/encoding/Base64Url';
import PostalMime from 'postal-mime';

import type { GmailPart } from '../src/message-body.ts';

import {
  bodyParts,
  partText,
  receivedAttachments,
} from '../src/message-body.ts';
import { parseMime } from '../src/mime.ts';

// A part's text as the reader decodes it; absent parts read as undefined.
const decoded = (part: GmailPart | undefined) =>
  part === undefined ? Effect.void : partText(part, part.body?.data ?? '');

const treeOf = (bytes: Readonly<Uint8Array>) => {
  const tree = parseMime(bytes);
  if (tree === undefined) {
    throw new Error('Expected a MIME tree');
  }
  return tree;
};

const crlf = (lines: readonly string[]) => lines.join('\r\n');

describe('parsing raw IMAP messages into MIME trees', () => {
  const corpus = [
    crlf([
      'Subject: Plain',
      'Content-Type: text/plain; charset=utf-8',
      'Content-Transfer-Encoding: quoted-printable',
      '',
      'Soft =',
      'break and =C3=A9 accent',
    ]),
    crlf([
      'Subject: Alternative',
      'Content-Type: multipart/alternative; boundary=b1',
      '',
      'preamble',
      '--b1',
      'Content-Type: text/plain',
      '',
      'Plain text',
      '--b1',
      'Content-Type: text/html; charset="utf-8"',
      'Content-Transfer-Encoding: base64',
      '',
      btoa('<b>Bold</b>'),
      '--b1--',
      'epilogue',
    ]),
    // LF line endings and a missing close delimiter still end the last part.
    [
      'Subject: Unclosed',
      'Content-Type: multipart/mixed; boundary="u"',
      '',
      '--u',
      'Content-Type: text/plain',
      '',
      'Last part',
    ].join('\n'),
    // A part without headers is plain text, whichever line ending its message uses.
    ...['\r\n', '\n'].map((ending) =>
      [
        'Subject: Bare part',
        'Content-Type: multipart/mixed; boundary=b2',
        '',
        '--b2',
        '',
        'First paragraph',
        '',
        'Second paragraph: with a colon',
        '--b2--',
      ].join(ending),
    ),
  ];

  // oxlint-disable-next-line vitest/require-hook -- This @effect/vitest call declares parameterized tests, not setup work.
  Vitest.it.effect.each(corpus)(
    'reads the same readable text as a reference parser (%#)',
    (raw) =>
      Effect.gen(function* () {
        /* oxlint-disable vitest/no-standalone-expect -- Oxlint does not recognize the @effect/vitest effect callback. */
        expect.hasAssertions();
        const bytes = new TextEncoder().encode(raw);
        const { text, html } = bodyParts(treeOf(bytes));
        const reference = yield* Effect.promise(() => PostalMime.parse(bytes));
        const [plain, rich] = yield* Effect.all([decoded(text), decoded(html)]);
        // The reference parser reads text with LF line endings.
        expect(plain?.trim().replaceAll('\r\n', '\n')).toBe(
          reference.text?.trim(),
        );
        expect(rich?.trim()).toBe(reference.html?.trim());
        /* oxlint-enable vitest/no-standalone-expect */
      }),
  );

  const names = [
    ["Content-Disposition: attachment; filename*=UTF-8''a%20b.pdf"],
    // Named only this way, an inline file is still an attachment.
    [
      'Content-Type: application/pdf',
      "Content-Disposition: inline; filename*=utf-8'cs'%C4%8Des.pdf",
    ],
    ["Content-Type: application/pdf; name*=ISO-8859-1''r%E9sum%E9.pdf"],
    [
      'Content-Disposition: attachment;',
      " filename*0*=UTF-8''%C4%8Desk%C3%BD%20;",
      ' filename*1="report %41";',
      ' filename*2*=%C4%8D.pdf',
    ],
    ['Content-Disposition: attachment; filename*1="nual.pdf"; filename*0="an"'],
    ['Content-Type: application/pdf; name="=?UTF-8?B?xI1lcy5wZGY=?="'],
    [
      'Content-Disposition: attachment; filename="=?utf-8?Q?dva_=C4=8D?=',
      ' =?utf-8?Q?esk=C3=A9=2Epdf?="',
    ],
    [
      'Content-Disposition: attachment; filename="=?UTF-8?B?xI1lcy5wZGY=?=";',
      " filename*=UTF-8''%C4%8Des.pdf",
    ],
    [String.raw`Content-Disposition: attachment; filename="100% \"a\".pdf"`],
    // A name inside another parameter's value or a comment is not the part's own.
    [
      `Content-Disposition: attachment; filename="report.txt"; x-note="debug; filename*=UTF-8''other.txt; end"`,
    ],
    [
      'Content-Disposition: attachment; x-note="; filename=other.txt"; filename=report.txt',
    ],
  ].map((headers) => crlf(headers));

  // oxlint-disable-next-line vitest/require-hook -- This @effect/vitest call declares parameterized tests, not setup work.
  Vitest.it.effect.each(names)(
    'names an attachment as a reference parser does (%#)',
    (headers) =>
      Effect.gen(function* () {
        /* oxlint-disable vitest/no-standalone-expect -- Oxlint does not recognize the @effect/vitest effect callback. */
        expect.hasAssertions();
        const bytes = new TextEncoder().encode(
          crlf([
            'Content-Type: multipart/mixed; boundary=n',
            '',
            '--n',
            'Content-Type: text/plain',
            '',
            'See the file.',
            '--n',
            headers,
            '',
            'file',
            '--n--',
          ]),
        );
        const reference = yield* Effect.promise(() => PostalMime.parse(bytes));
        expect(
          receivedAttachments(treeOf(bytes)).map(({ name }) => name),
        ).toStrictEqual(reference.attachments.map(({ filename }) => filename));
        /* oxlint-enable vitest/no-standalone-expect */
      }),
  );

  it.each([
    [`filename="report.txt"; filename*=UTF-8''`, 'report.txt'],
    [`filename*0*=UTF-8''; filename="report.txt"`, 'report.txt'],
    ['filename="=?UTF-8?B?A?="', 'attachment'],
    ["filename*=UTF-8''", 'attachment'],
    ['filename*1="report.txt"', 'attachment'],
    ['(5" screen); filename="report.txt"', 'report.txt'],
    // Unquoted names outside the grammar are read as far as they go.
    ['filename=report(1).txt; size=4', 'report(1).txt'],
    ['size; filename=résumé.txt', 'résumé.txt'],
    ['(; filename=other.txt) ; (a) filename=report.txt', 'report.txt'],
  ])('keeps a part with %s out of the readable body', (parameters, name) => {
    expect.hasAssertions();
    const tree = treeOf(
      new TextEncoder().encode(
        crlf([
          'Content-Type: text/plain',
          `Content-Disposition: inline; ${parameters}`,
          '',
          'file',
        ]),
      ),
    );
    expect(bodyParts(tree).text).toBeUndefined();
    expect(receivedAttachments(tree).map((file) => file.name)).toStrictEqual([
      name,
    ]);
  });

  it('retains multipart and HTML media types when the host omits named capture groups', () => {
    expect.hasAssertions();
    const { exec } = RegExp.prototype;
    const transformed = vi
      .spyOn(RegExp.prototype, 'exec')
      .mockImplementation(function (this: RegExp, text: string) {
        const match = exec.call(this, text);
        // oxlint-disable-next-line vitest/no-conditional-in-test -- Simulates the host transform only for successful regex matches.
        if (match !== null) {
          delete match.groups;
        }
        return match;
      });
    try {
      const tree = treeOf(new TextEncoder().encode(corpus[1]));
      const { text, html } = bodyParts(tree);
      expect(tree.mimeType).toBe('multipart/alternative');
      expect(text?.mimeType).toBe('text/plain');
      expect(html?.mimeType).toBe('text/html');
      // A quoted boundary with a quoted-pair still unescapes to the delimiter the parts use.
      const escaped = treeOf(
        new TextEncoder().encode(
          crlf([
            String.raw`Content-Type: multipart/mixed; boundary="part\=one"`,
            '',
            '--part=one',
            'Content-Type: text/plain',
            '',
            'Escaped boundary',
            '--part=one--',
          ]),
        ),
      );
      expect(escaped.parts?.map(({ mimeType }) => mimeType)).toStrictEqual([
        'text/plain',
      ]);
    } finally {
      transformed.mockRestore();
    }
  });

  it('keeps every leaf byte through the one-byte-per-character view', () => {
    expect.hasAssertions();
    // Empty, all 256 values, and lengths around the 32 KiB chunks the previous decoder used.
    for (const length of [
      0,
      256,
      0x80_00 - 1,
      0x80_00,
      0x80_00 + 1,
      0x4_00_01,
    ]) {
      const bytes = Uint8Array.from({ length }, (_, index) => index % 256);
      const raw = (encoding: string, body: Readonly<Uint8Array>) => {
        const head = new TextEncoder().encode(
          `Content-Type: application/octet-stream\r\nContent-Transfer-Encoding: ${encoding}\r\n\r\n`,
        );
        const message = new Uint8Array(head.length + body.length);
        message.set(head);
        message.set(body, head.length);
        return message;
      };
      const base64 = new TextEncoder().encode(Base64.encode(bytes));
      for (const message of [raw('binary', bytes), raw('base64', base64)]) {
        expect(treeOf(message).body).toStrictEqual({
          size: length,
          data: Base64Url.encode(bytes),
        });
      }
    }
  });

  it('refuses a tree deeper than the reader walks', () => {
    expect.hasAssertions();
    const nested = Array.from(
      { length: 40 },
      (_, depth) =>
        `Content-Type: multipart/mixed; boundary="d${depth}"\r\n\r\n--d${depth}\r\n`,
    ).join('');
    expect(parseMime(new TextEncoder().encode(nested))).toBeUndefined();
  });

  it('refuses excessive MIME parts before walking the remaining siblings', () => {
    expect.hasAssertions();
    const raw = `Content-Type: multipart/mixed; boundary=p\r\n\r\n${'--p\r\n\r\nx\r\n'.repeat(20_000)}--p--\r\n`;
    const bytes = new TextEncoder().encode(raw);
    const encoder = vi.spyOn(Uint8Array, 'from');
    try {
      expect(parseMime(bytes)).toBeUndefined();
      // Header and leaf decoding must stop at the cap rather than visit all siblings.
      expect(encoder.mock.calls.length).toBeLessThan(20_000);
    } finally {
      encoder.mockRestore();
    }
  });
});
