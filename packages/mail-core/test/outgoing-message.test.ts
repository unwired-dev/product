import PostalMime from 'postal-mime';

import type { Draft } from '../src/drafts.ts';

import { outgoingMessage, plainOf } from '../src/outgoing-message.ts';
import { assembled } from '../src/testing/gmail-mailbox.ts';
import { present } from './draft-sync-fixture.ts';

const draft = (patch: Partial<Draft> = {}): Draft => ({
  id: 'd1',
  connection: 'connection-alex',
  from: 'alex@example.invalid',
  to: [{ address: 'sam@example.invalid' }],
  cc: [],
  bcc: [],
  subject: 'Hello',
  body: [{ kind: 'paragraph', spans: [{ text: 'Hi' }] }],
  updatedAt: 0,
  ...patch,
});

const bytes = new Map([
  ['a1b2c3d4e5', new TextEncoder().encode('x'.repeat(200))],
]);
const assemble = (message: ReturnType<typeof outgoingMessage>) =>
  present(
    assembled(message.segments, (id) => bytes.get(id)),
    'the assembled message',
  );
const build = (next: Draft) =>
  outgoingMessage(next, { date: Date.UTC(2026, 9, 9, 8, 5, 3), boundary: 'b' });

describe('building an outgoing message', () => {
  /* oxlint-disable vitest/max-expects -- Each message checks its whole header block and parsed result. */
  it('keeps headers on folded lines, encodes what is not ASCII and counts its exact size', async () => {
    expect.hasAssertions();
    const recipients = [
      { name: 'Ševčík, Jan', address: 'person0@example.invalid' },
      ...Array.from({ length: 11 }, (_, index) => ({
        name: `Person "${index + 1}"`,
        address: `person${index + 1}@example.invalid`,
      })),
    ];
    const message = build(
      draft({
        to: recipients,
        // A line break in a name or subject must not start another header.
        subject: 'Plán\r\nBcc: someone@example.invalid',
        // A received identifier that is not ASCII is left out; native code sends ASCII only.
        response: {
          kind: 'reply',
          message: 'm-1',
          thread: { connection: 'connection-alex', id: 'thread-1' },
          inReplyTo: '<m-1@example.invalid>',
          references: ['<starý@example.invalid>', '<m-1@example.invalid>'],
        },
        attachments: [
          {
            id: 'a1b2c3d4e5',
            name: 'zpráva o stavu.txt',
            type: 'text/plain\r\nX-Injected: yes',
            state: 'complete',
            size: 200,
            digest: '0'.repeat(64),
          },
        ],
      }),
    );
    const raw = assemble(message);

    expect(message.size).toBe(new TextEncoder().encode(raw).length);
    const [head = ''] = raw.split('\r\n\r\n');
    const lines = head.split('\r\n');
    expect(lines.every((line) => line.length <= 78)).toBe(true);
    expect(lines.filter((line) => line.startsWith('Bcc:'))).toStrictEqual([]);
    expect(raw).not.toContain('X-Injected');
    expect([...raw].every((character) => character <= '\u007F')).toBe(true);
    expect(head).toContain('References: <m-1@example.invalid>\r\n');
    expect(head).toContain('Date: Fri, 09 Oct 2026 08:05:03 +0000');
    const parsed = await PostalMime.parse(raw);
    expect(parsed.subject).toBe('Plán Bcc: someone@example.invalid');
    expect(parsed.to).toStrictEqual(recipients);
    expect(parsed.bcc).toBeUndefined();
    expect(
      parsed.attachments.map(({ filename, mimeType }) => ({
        filename,
        mimeType,
      })),
    ).toStrictEqual([
      { filename: 'zpráva o stavu.txt', mimeType: 'application/octet-stream' },
    ]);
  });

  it('renders headings, lists, quotes and code with a readable plain-text alternative', async () => {
    expect.hasAssertions();
    const parsed = await PostalMime.parse(
      assemble(
        build(
          draft({
            body: [
              { kind: 'heading2', spans: [{ text: 'Agenda' }] },
              { kind: 'numbered', spans: [{ text: 'First' }] },
              {
                kind: 'numbered',
                spans: [{ text: 'Second', marks: ['italic'] }],
              },
              { kind: 'bulleted', spans: [{ text: 'a < b & c' }] },
              { kind: 'paragraph', spans: [] },
              { kind: 'code', spans: [{ text: 'let x = 1;' }] },
              { kind: 'code', spans: [{ text: 'x += 1;' }] },
              { kind: 'quote', spans: [{ text: 'Quoted', marks: ['code'] }] },
            ],
          }),
        ),
      ),
    );

    expect(parsed.html).toBe(
      '<!DOCTYPE html><html><body><h2>Agenda</h2><ol><li>First</li><li><em>Second</em></li></ol>' +
        '<ul><li>a &lt; b &amp; c</li></ul><p><br></p><pre><code>let x = 1;\nx += 1;</code></pre>' +
        '<blockquote><p><code>Quoted</code></p></blockquote></body></html>',
    );
    expect(parsed.text).toBe(
      'Agenda\n1. First\n2. Second\n- a < b & c\n\nlet x = 1;\nx += 1;\n> Quoted',
    );
  });

  it('nests indented list items inside the item before them, in HTML and plain text', async () => {
    expect.hasAssertions();
    const parsed = await PostalMime.parse(
      assemble(
        build(
          draft({
            body: [
              { kind: 'numbered', spans: [{ text: 'Pilot' }] },
              { kind: 'bulleted', spans: [{ text: 'Scope' }], indent: 1 },
              { kind: 'numbered', spans: [{ text: 'Seats' }], indent: 2 },
              { kind: 'numbered', spans: [{ text: 'Rooms' }], indent: 2 },
              { kind: 'numbered', spans: [{ text: 'Venue' }] },
              { kind: 'numbered', spans: [{ text: 'Dates' }], indent: 1 },
              { kind: 'paragraph', spans: [{ text: 'Thanks' }] },
              { kind: 'bulleted', spans: [{ text: 'Deep' }], indent: 2 },
              { kind: 'bulleted', spans: [{ text: 'Out' }] },
            ],
          }),
        ),
      ),
    );

    expect(parsed.html).toBe(
      '<!DOCTYPE html><html><body><ol><li>Pilot<ul><li>Scope<ol><li>Seats</li><li>Rooms</li></ol>' +
        '</li></ul></li><li>Venue<ol><li>Dates</li></ol></li></ol><p>Thanks</p>' +
        // A list that starts at the third level opens each level's list directly inside the last.
        '<ul><ul><ul><li>Deep</li></ul></ul><li>Out</li></ul></body></html>',
    );
    // Each level counts on its own, across the items nested between its own.
    expect(parsed.text).toBe(
      '1. Pilot\n  - Scope\n    1. Seats\n    2. Rooms\n2. Venue\n  1. Dates\nThanks\n    - Deep\n- Out',
    );
  });

  it('sends the signature after the authored body and before the quoted correspondence', async () => {
    expect.hasAssertions();
    const parsed = await PostalMime.parse(
      assemble(
        build(
          draft({
            body: [
              { kind: 'quote', spans: [{ text: 'Next steps' }] },
              { kind: 'numbered', spans: [{ text: 'Agenda' }] },
            ],
            signature: [
              { kind: 'numbered', spans: [{ text: 'Alex', marks: ['bold'] }] },
            ],
            response: { kind: 'replyAll', message: 'm-1', references: [] },
            quoted: [{ kind: 'quote', spans: [{ text: 'Earlier' }] }],
          }),
        ),
      ),
    );

    // A list ending the body and one starting the signature stay separate lists.
    expect(parsed.html).toBe(
      '<!DOCTYPE html><html><body><blockquote><p>Next steps</p></blockquote>' +
        '<ol><li>Agenda</li></ol><ol><li><strong>Alex</strong></li></ol>' +
        '<div class="gmail_quote"><blockquote><p>Earlier</p></blockquote></div></body></html>',
    );
    expect(parsed.text).toBe('> Next steps\n1. Agenda\n1. Alex\n> Earlier');
  });

  it('links each linked run once and names its destination in the plain-text alternative', async () => {
    expect.hasAssertions();
    const plan = 'https://example.invalid/plan?a=1&b=2';
    const parsed = await PostalMime.parse(
      assemble(
        build(
          draft({
            body: [
              {
                kind: 'paragraph',
                spans: [
                  { text: 'Read ' },
                  { text: 'the ', link: plan },
                  { text: 'big', marks: ['bold'], link: plan },
                  { text: ' plan', link: plan },
                  { text: ' or write to ' },
                  {
                    text: 'mailto:sam@example.invalid',
                    link: 'mailto:sam@example.invalid',
                  },
                ],
              },
            ],
          }),
        ),
      ),
    );

    expect(parsed.html).toBe(
      '<!DOCTYPE html><html><body><p>Read <a href="https://example.invalid/plan?a=1&amp;b=2">' +
        'the <strong>big</strong> plan</a> or write to ' +
        '<a href="mailto:sam@example.invalid">mailto:sam@example.invalid</a></p></body></html>',
    );
    expect(parsed.text).toBe(
      'Read the big plan <https://example.invalid/plan?a=1&b=2> or write to mailto:sam@example.invalid',
    );
  });

  it('writes a table in the plain-text alternative as one line per row with a tab between cells', () => {
    expect.hasAssertions();

    expect(
      plainOf([
        { kind: 'numbered', spans: [{ text: 'First' }] },
        {
          kind: 'table',
          rows: [
            [
              {
                blocks: [
                  {
                    kind: 'paragraph',
                    spans: [{ text: 'Date', marks: ['bold'] }],
                  },
                ],
              },
              {
                blocks: [{ kind: 'paragraph', spans: [{ text: 'Place' }] }],
                rows: 2,
              },
            ],
            [
              {
                blocks: [
                  { kind: 'numbered', spans: [{ text: 'One' }] },
                  { kind: 'numbered', spans: [{ text: 'Two' }] },
                  {
                    kind: 'paragraph',
                    spans: [{ text: 'Plan', link: 'https://example.invalid' }],
                  },
                ],
              },
            ],
            [{ blocks: [{ kind: 'paragraph', spans: [] }], columns: 2 }],
            [
              { blocks: [{ kind: 'paragraph', spans: [{ text: 'Total' }] }] },
              { blocks: [{ kind: 'paragraph', spans: [{ text: '2' }] }] },
            ],
          ],
        },
        { kind: 'numbered', spans: [{ text: 'Next' }] },
      ]),
    ).toBe(
      '1. First\r\nDate\tPlace\r\n1. One\r\n2. Two\r\nPlan <https://example.invalid>\r\n\r\nTotal\t2\r\n1. Next',
    );
  });

  it('aligns paragraphs, headings, list items and quotes in HTML and leaves plain text as written', async () => {
    expect.hasAssertions();
    const parsed = await PostalMime.parse(
      assemble(
        build(
          draft({
            body: [
              { kind: 'heading1', spans: [{ text: 'Menu' }], align: 'center' },
              { kind: 'paragraph', spans: [], align: 'right' },
              { kind: 'bulleted', spans: [{ text: 'Soup' }], align: 'justify' },
              { kind: 'quote', spans: [{ text: 'Yum' }], align: 'right' },
              { kind: 'code', spans: [{ text: 'x' }], align: 'center' },
            ],
          }),
        ),
      ),
    );

    expect(parsed.html).toBe(
      '<!DOCTYPE html><html><body><h1 style="text-align:center">Menu</h1>' +
        '<p style="text-align:right"><br></p><ul><li style="text-align:justify">Soup</li></ul>' +
        '<blockquote><p style="text-align:right">Yum</p></blockquote>' +
        '<pre><code>x</code></pre></body></html>',
    );
    expect(parsed.text).toBe('Menu\n\n- Soup\n> Yum\nx');
  });

  it('colors text and backgrounds and sets fonts in paragraphs, links, list items, quotes and code in HTML and leaves plain text as written', async () => {
    expect.hasAssertions();
    const parsed = await PostalMime.parse(
      assemble(
        build(
          draft({
            body: [
              {
                kind: 'paragraph',
                spans: [
                  { text: 'See ', color: '#d1242f' },
                  {
                    text: 'plan',
                    marks: ['bold'],
                    link: 'https://example.invalid/plan',
                    color: '#1f6feb',
                    background: '#fff8c5',
                    font: '"Helvetica Neue", Arial',
                    size: 13.5,
                  },
                ],
              },
              {
                kind: 'bulleted',
                spans: [{ text: 'Soup', color: '#1a7f37', font: 'Georgia' }],
              },
              {
                kind: 'quote',
                spans: [{ text: 'Yum', background: '#ddf4ff', size: 18 }],
              },
              {
                kind: 'code',
                spans: [{ text: 'x', font: 'Menlo, monospace' }],
              },
            ],
          }),
        ),
      ),
    );

    expect(parsed.html).toBe(
      '<!DOCTYPE html><html><body><p><span style="color:#d1242f">See </span>' +
        '<a href="https://example.invalid/plan"><span style="color:#1f6feb;background-color:#fff8c5;font-family:&quot;Helvetica Neue&quot;, Arial;font-size:13.5px"><strong>plan</strong></span></a></p>' +
        '<ul><li><span style="color:#1a7f37;font-family:Georgia">Soup</span></li></ul>' +
        '<blockquote><p><span style="background-color:#ddf4ff;font-size:18px">Yum</span></p></blockquote>' +
        '<pre><code><span style="font-family:Menlo, monospace">x</span></code></pre></body></html>',
    );
    expect(parsed.text).toBe(
      'See plan <https://example.invalid/plan>\n- Soup\n> Yum\nx',
    );
  });

  it('preserves long subjects, recipient names and UTF-8 filenames within MIME line limits', async () => {
    expect.hasAssertions();
    const subject = 'x'.repeat(1200);
    const recipient = {
      name: 'Sam '.repeat(300).trim(),
      address: 'sam@example.invalid',
    };
    const filename = `${'ž'.repeat(240)}.txt`;
    const raw = assemble(
      build(
        draft({
          subject,
          to: [recipient],
          attachments: [
            {
              id: 'a1b2c3d4e5',
              name: filename,
              type: 'text/plain',
              state: 'complete',
              size: 200,
              digest: '0'.repeat(64),
            },
          ],
        }),
      ),
    );
    expect(raw.split('\r\n').every((line) => line.length <= 998)).toBe(true);
    const parsed = await PostalMime.parse(raw);
    expect(parsed.subject).toBe(subject);
    expect(parsed.to).toStrictEqual([recipient]);
    expect(parsed.attachments[0]?.filename).toBe(filename);
  });

  it('shows a sized inline image at its display width and sends its original bytes', async () => {
    expect.hasAssertions();
    const image = {
      id: 'a1b2c3d4e5',
      name: 'room.png',
      type: 'image/png',
      state: 'complete',
      size: 200,
      digest: '0'.repeat(64),
    } as const;
    const parsed = await PostalMime.parse(
      assemble(
        build(
          draft({
            body: [
              {
                kind: 'paragraph',
                spans: [
                  { text: 'Room ' },
                  { text: '\uFFFC', image, width: 640 },
                  { text: '\uFFFC', image },
                ],
              },
            ],
          }),
        ),
      ),
      { attachmentEncoding: 'utf8' },
    );
    // Only the shown width changes: its height follows the aspect ratio, and an image without a
    // width keeps its original size.
    expect(parsed.html).toContain(
      '<p>Room <img src="cid:a1b2c3d4e5@unwired.invalid" alt="room.png" width="640"><img src="cid:a1b2c3d4e5@unwired.invalid" alt="room.png"></p>',
    );
    expect(parsed.text).toBe('Room [room.png][room.png]');
    expect(
      parsed.attachments.map(({ disposition, content }) => ({
        disposition,
        content,
      })),
    ).toStrictEqual([{ disposition: 'inline', content: 'x'.repeat(200) }]);
  });
});
