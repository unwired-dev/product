import type { Draft } from '@private-email/mail-core/drafts';
import type {
  Block,
  SemanticDocument,
  Table,
  TableDocument,
} from '@private-email/mail-core/semantic-document';

import { documentFromHtml } from '@private-email/mail-core/draft-html';
import { outgoingMessage } from '@private-email/mail-core/outgoing-message';
import { formatStyleOf } from '@private-email/mail-core/semantic-document';
import { palette } from '@private-email/mail-core/theme';
import PostalMime from 'postal-mime';

const sentHtml = async (body: TableDocument) => {
  const draft: Draft = {
    id: 'd1',
    connection: 'connection-alex',
    from: 'alex@example.invalid',
    to: [{ address: 'sam@example.invalid' }],
    cc: [],
    bcc: [],
    subject: 'Hello',
    body,
    updatedAt: 0,
  };
  const message = outgoingMessage(draft, { date: 0, boundary: 'b' });
  const raw = message.segments
    .map((segment) => ('text' in segment ? segment.text : ''))
    .join('');
  const parsed = await PostalMime.parse(raw);
  return parsed.html ?? '';
};

describe('a Semantic Message Document from Draft HTML', () => {
  it('reads back every block kind, mark, link, alignment, color and font that outgoing mail writes', async () => {
    expect.hasAssertions();
    const document: SemanticDocument = [
      { kind: 'heading1', spans: [{ text: 'Menu' }], align: 'center' },
      { kind: 'heading2', spans: [{ text: 'Starters' }] },
      { kind: 'heading3', spans: [], align: 'right' },
      {
        kind: 'paragraph',
        spans: [
          { text: 'Plain, ' },
          {
            text: 'all marks',
            marks: ['bold', 'italic', 'underline', 'strikethrough', 'code'],
            font: 'Arial',
          },
          { text: ' and ' },
          {
            text: 'a & b < c',
            link: 'https://example.invalid/plan?a=1&b=2',
            marks: ['bold'],
            color: '#d1242f',
          },
          { text: ' then ' },
          {
            text: 'painted',
            color: '#0969da',
            background: '#fff8c5',
            font: '"Times New Roman", serif',
            size: 14.5,
          },
          { text: 'named', font: '"Family,Inc.", serif' },
        ],
        align: 'justify',
      },
      { kind: 'paragraph', spans: [] },
      { kind: 'bulleted', spans: [{ text: 'One' }] },
      { kind: 'bulleted', spans: [], align: 'center' },
      {
        kind: 'numbered',
        spans: [{ text: 'First', link: 'mailto:sam@example.invalid' }],
      },
      { kind: 'numbered', spans: [{ text: 'Second', marks: ['italic'] }] },
      {
        kind: 'quote',
        spans: [{ text: 'Quoted', font: 'Menlo' }],
        align: 'right',
      },
      { kind: 'quote', spans: [] },
      { kind: 'code', spans: [{ text: '  indented  code' }] },
      { kind: 'code', spans: [] },
      { kind: 'code', spans: [{ text: 'tel', link: 'tel:+420123456789' }] },
      { kind: 'paragraph', spans: [{ text: 'Last' }] },
    ];

    expect(documentFromHtml(await sentHtml(document))).toStrictEqual({
      document,
    });
  });

  it('reads a Gmail Draft', () => {
    expect.hasAssertions();

    const html =
      '<div dir="ltr"><div>Hi <b>Sam</b>,</div><div><br></div>' +
      '<div style="text-align:center"><font color="#ff0000" face="arial, sans-serif" size="4">Big red</font></div>' +
      '<div><span style="background-color:rgb(255,255,0)">marked</span> <i>and</i> <u>more</u> <strike>gone</strike></div>' +
      '<ul><li style="margin-left:15px">Item</li></ul>' +
      '<blockquote class="gmail_quote" style="margin:0px 0px 0px 0.8ex;border-left:1px solid rgb(204,204,204);padding-left:1ex">Quote</blockquote>' +
      '<div><font face="monospace">code</font> <a href="https://example.invalid">link</a></div></div>';

    expect(documentFromHtml(html)).toStrictEqual({
      document: [
        {
          kind: 'paragraph',
          spans: [
            { text: 'Hi ' },
            { text: 'Sam', marks: ['bold'] },
            { text: ',' },
          ],
        },
        { kind: 'paragraph', spans: [] },
        {
          kind: 'paragraph',
          spans: [
            {
              text: 'Big red',
              color: '#ff0000',
              font: 'arial, sans-serif',
              size: 18,
            },
          ],
          align: 'center',
        },
        {
          kind: 'paragraph',
          spans: [
            { text: 'marked', background: '#ffff00' },
            { text: ' ' },
            { text: 'and', marks: ['italic'] },
            { text: ' ' },
            { text: 'more', marks: ['underline'] },
            { text: ' ' },
            { text: 'gone', marks: ['strikethrough'] },
          ],
        },
        { kind: 'bulleted', spans: [{ text: 'Item' }] },
        { kind: 'quote', spans: [{ text: 'Quote' }] },
        {
          kind: 'paragraph',
          spans: [
            { text: 'code', font: 'monospace' },
            { text: ' ' },
            { text: 'link', link: 'https://example.invalid' },
          ],
        },
      ],
    });
  });

  it('reports rendering attributes and styles on line breaks instead of silently changing them', () => {
    expect.hasAssertions();
    for (const [html, unsupported] of [
      ['<ol reversed><li>one</li><li>two</li></ol>', ['reversed']],
      ['<ul><li>one<br>continuation</li></ul>', ['li']],
      ['<ol><li><p>one</p><p>continuation</p></li></ol>', ['li']],
      ['<body bgcolor="#000000"><p>dark</p></body>', ['bgcolor']],
      ['<p>a<br style="display:none">b</p>', ['display']],
      ['<p>a<br clear="all">b</p>', ['clear']],
      ['<p popover>hidden</p>', ['popover']],
      ['<font size="+1">relative</font>', ['size']],
      ['<p style="font-weight:500">medium</p>', ['font-weight']],
      ['<p style="font-weight:800">heavy</p>', ['font-weight']],
      ['<p style="font-weight:0x190">invalid</p>', ['font-weight']],
      ['<p style="color:rgb(1\u00A0 2 3)">invalid</p>', ['color']],
      ['<p style="color:rgb(1,2 3)">invalid</p>', ['color']],
      ['<p style="color:rgb(1,2,3 / 1)">invalid</p>', ['color']],
      ['<p style="font-style:oblique">slanted</p>', ['font-style']],
      [
        '<p style="text-decoration:none underline">invalid</p>',
        ['text-decoration'],
      ],
      [
        '<p style="text-decoration:underline\u00A0line-through">invalid</p>',
        ['text-decoration'],
      ],
      [
        '<span style="background-color:#123456;background-color:none">text</span>',
        ['background-color'],
      ],
      ['<font color="rgb(1,2,3)">text</font>', ['color']],
      ['<body text="rgb(1,2,3)">text</body>', ['text']],
      [
        '<body link="rgb(1,2,3)"><a href="https://example.invalid">text</a></body>',
        ['link'],
      ],
      [String.raw`<p style="font-family:foo\ bar">font</p>`, ['style']],
    ] as const) {
      expect(documentFromHtml(html)).toStrictEqual({ unsupported });
    }
  });

  it('refuses styles the declaration parser cannot inspect within its nesting budget', () => {
    expect.hasAssertions();
    const nested = `${'calc('.repeat(513)}1${')'.repeat(513)}`;
    expect(
      documentFromHtml(`<p style="font-size:${nested}">text</p>`),
    ).toStrictEqual({ unsupported: ['style'] });
  });

  it('ignores HTML hidden content and traverses deeply nested wrappers without throwing', () => {
    expect.hasAssertions();
    const document: SemanticDocument = [
      { kind: 'paragraph', spans: [{ text: 'visible' }] },
    ];
    expect(
      documentFromHtml('<p hidden>hidden</p><p>visible</p>'),
    ).toStrictEqual({ document });
    expect(
      documentFromHtml('<p hidden style="display:block">visible</p>'),
    ).toStrictEqual({ unsupported: ['hidden', 'display'] });
    expect(
      documentFromHtml(
        `${'<span>'.repeat(4000)}visible${'</span>'.repeat(4000)}`,
      ),
    ).toStrictEqual({ document });
  });

  it('reads formatting when the host transform omits named capture groups', () => {
    expect.hasAssertions();

    const original = RegExp.prototype.exec;
    const exec = vi
      .spyOn(RegExp.prototype, 'exec')
      .mockImplementation(function (this: RegExp, value: string) {
        const match = original.call(this, value);
        delete match?.groups;
        return match;
      });
    try {
      expect(
        documentFromHtml(
          '<p style="color:#abc;font-size:12pt"><span style="background:rgb(1,2,3);font-family:\'Family,Inc.\'">named</span></p>',
        ),
      ).toStrictEqual({
        document: [
          {
            kind: 'paragraph',
            spans: [
              {
                text: 'named',
                color: '#aabbcc',
                background: '#010203',
                font: '"Family,Inc."',
                size: 16,
              },
            ],
          },
        ],
      });
    } finally {
      exec.mockRestore();
    }
  });

  it('reads an Apple Mail Draft', () => {
    expect.hasAssertions();

    const html = `<html><head><meta http-equiv="content-type" content="text/html; charset=utf-8"></head>
<body style="overflow-wrap: break-word; -webkit-nbsp-mode: space; line-break: after-white-space;">
<div>Hello</div>
<div><br></div>
<div><span style="caret-color: rgb(255, 38, 0); color: rgb(255, 38, 0);">Red</span>
  <font face="Menlo" size="3">mono</font></div>
<div style="text-align: right;"><span style="font-size: 18px; font-weight: 700;">Right</span></div>
<blockquote type="cite"><div>Earlier</div></blockquote>
<div><ol><li>Step</li></ol></div>
</body></html>`;

    expect(documentFromHtml(html)).toStrictEqual({
      document: [
        { kind: 'paragraph', spans: [{ text: 'Hello' }] },
        { kind: 'paragraph', spans: [] },
        {
          kind: 'paragraph',
          spans: [
            { text: 'Red', color: '#ff2600' },
            { text: ' ' },
            { text: 'mono', font: 'Menlo', size: 16 },
          ],
        },
        {
          kind: 'paragraph',
          spans: [{ text: 'Right', marks: ['bold'], size: 18 }],
          align: 'right',
        },
        { kind: 'quote', spans: [{ text: 'Earlier' }] },
        { kind: 'numbered', spans: [{ text: 'Step' }] },
      ],
    });
  });

  it('reads an Outlook Draft', () => {
    expect.hasAssertions();

    const html = `<html xmlns:o="urn:schemas-microsoft-com:office:office"><head>
<style><!-- p.MsoNormal {margin:0in; font-size:11.0pt; font-family:"Calibri",sans-serif;} --></style></head>
<body lang=EN-US link="#0563C1" vlink="#954F72" style='word-wrap:break-word'>
<div class=WordSection1>
<p class=MsoNormal><span style='font-size:12.0pt;font-family:"Calibri",sans-serif;color:#1F497D;mso-fareast-font-family:Calibri'>Dear Sam,<o:p></o:p></span></p>
<p class=MsoNormal><o:p>&nbsp;</o:p></p>
<p class=MsoNormal align=center style='text-align:center'><b><span style='font-family:"Times New Roman",serif'>Agenda<o:p></o:p></span></b></p>
</div></body></html>`;

    expect(documentFromHtml(html)).toStrictEqual({
      document: [
        {
          kind: 'paragraph',
          spans: [
            {
              text: 'Dear Sam,',
              color: '#1f497d',
              font: '"Calibri", sans-serif',
              size: 16,
            },
          ],
        },
        { kind: 'paragraph', spans: [{ text: '\u00A0' }] },
        {
          kind: 'paragraph',
          spans: [
            {
              text: 'Agenda',
              marks: ['bold'],
              font: '"Times New Roman", serif',
            },
          ],
          align: 'center',
        },
      ],
    });
  });

  it('names what the document cannot hold instead of approximating it', () => {
    expect.hasAssertions();

    expect(
      documentFromHtml(
        '<table><caption>Cells</caption><tr><td>Cell</td></tr></table><p><img src="cid:x"></p><h4>Small</h4><hr>',
      ),
    ).toStrictEqual({ unsupported: ['caption', 'img', 'h4', 'hr'] });
    expect(
      documentFromHtml(
        '<ul><li>One<ul><li>Nested</li></ul></li></ul><blockquote><h1>Title</h1></blockquote>' +
          '<ol start="3"><li>Three</li></ol><p dir="rtl">x</p>',
      ),
    ).toStrictEqual({ unsupported: ['ul', 'h1', 'start', 'dir'] });
    expect(
      documentFromHtml(
        '<p style="color:red;font-size:1.2em;background:#fff;text-indent:1em;text-align:end">x</p>',
      ),
    ).toStrictEqual({
      unsupported: [
        'color',
        'font-size',
        'background',
        'text-indent',
        'text-align',
      ],
    });
    expect(
      documentFromHtml(
        '<a href="javascript:alert(1)">x</a><font size="9" color="rgba(0,0,0,0.5)">y</font>' +
          '<blockquote style="margin:0 0 0 40px;border:none;padding:0px">indent</blockquote>' +
          '<span style="font-family:var(--font)">z</span>￼',
      ),
    ).toStrictEqual({
      unsupported: ['href', 'size', 'color', 'border', 'font-family', 'U+FFFC'],
    });
    expect(
      documentFromHtml('<p style="text-decoration:overline">x</p>'),
    ).toStrictEqual({ unsupported: ['text-decoration'] });
  });

  it('collapses whitespace as a browser shows it', () => {
    expect.hasAssertions();

    expect(documentFromHtml('')).toStrictEqual({
      document: [{ kind: 'paragraph', spans: [] }],
    });
    expect(
      documentFromHtml(
        '\n<p>  Two \n spaces <b> bold </b> end  </p>\n<pre>  a\n\n b\n</pre>',
      ),
    ).toStrictEqual({
      document: [
        {
          kind: 'paragraph',
          spans: [
            { text: 'Two spaces ' },
            { text: 'bold ', marks: ['bold'] },
            { text: 'end' },
          ],
        },
        { kind: 'code', spans: [{ text: '  a' }] },
        { kind: 'code', spans: [] },
        { kind: 'code', spans: [{ text: ' b' }] },
      ],
    });
  });

  it('refuses adjacent ordered-list restarts that the document would renumber', () => {
    expect.hasAssertions();
    expect(
      documentFromHtml(
        '<ol><li>one</li></ol><div><ol><li>one again</li></ol></div>',
      ),
    ).toStrictEqual({ unsupported: ['ol'] });
    expect(documentFromHtml('<ol><li>one</li></ol><ol></ol>')).toStrictEqual({
      document: [{ kind: 'numbered', spans: [{ text: 'one' }] }],
    });
    expect(
      documentFromHtml(
        '<ol><li>one</li></ol><p><br></p><ol><li>one again</li></ol>',
      ),
    ).toStrictEqual({
      document: [
        { kind: 'numbered', spans: [{ text: 'one' }] },
        { kind: 'paragraph', spans: [] },
        { kind: 'numbered', spans: [{ text: 'one again' }] },
      ],
    });
  });

  it('takes the intrinsic presentation of links, code and headings as outgoing mail sends them', async () => {
    expect.hasAssertions();
    const link = 'https://example.invalid';
    const cases: ReadonlyArray<readonly [string, Block]> = [
      // A link shows the default link color, not the text color it inherits.
      [
        `<p style="color:#ff0000"><a href="${link}">x</a></p>`,
        { kind: 'paragraph', spans: [{ text: 'x', link }] },
      ],
      // A link is underlined, and its descendants cannot remove that.
      [
        `<p><a href="${link}"><span style="text-decoration:none">x</span></a></p>`,
        { kind: 'paragraph', spans: [{ text: 'x', link }] },
      ],
      [
        `<p><a href="${link}" style="text-decoration:underline line-through">x</a></p>`,
        {
          kind: 'paragraph',
          spans: [{ text: 'x', link, marks: ['underline', 'strikethrough'] }],
        },
      ],
      [
        `<p><a href="${link}" style="text-decoration:none;text-decoration-line:underline">x</a></p>`,
        {
          kind: 'paragraph',
          spans: [{ text: 'x', link, marks: ['underline'] }],
        },
      ],
      // <code> shows its own monospace font, which outgoing mail sets inside any font.
      [
        '<p><span style="font-family:Arial"><code>x</code></span></p>',
        { kind: 'paragraph', spans: [{ text: 'x', marks: ['code'] }] },
      ],
      [
        '<p><code style="font-family:Arial">x</code></p>',
        {
          kind: 'paragraph',
          spans: [{ text: 'x', marks: ['code'], font: 'Arial' }],
        },
      ],
      [
        '<p style="font-family:Arial"><code style="font-family:inherit">x</code></p>',
        {
          kind: 'paragraph',
          spans: [{ text: 'x', marks: ['code'], font: 'Arial' }],
        },
      ],
      [
        '<p><code><font face="Arial">x</font></code></p>',
        {
          kind: 'paragraph',
          spans: [{ text: 'x', marks: ['code'], font: 'Arial' }],
        },
      ],
      [
        '<pre style="font-family:Arial"><code>x</code></pre>',
        { kind: 'code', spans: [{ text: 'x' }] },
      ],
      // A code block shows its monospace font unless it sets its own.
      [
        '<div style="font-family:Arial"><pre>x</pre></div>',
        { kind: 'code', spans: [{ text: 'x' }] },
      ],
      [
        '<pre style="font-family:Menlo">x</pre>',
        { kind: 'code', spans: [{ text: 'x', font: 'Menlo' }] },
      ],
      // Only a heading's own size is sent, so a size around it does not apply.
      [
        '<div style="font-size:12px"><h1 style="font-size:20px">x</h1></div>',
        { kind: 'heading1', spans: [{ text: 'x', size: 20 }] },
      ],
      [
        '<h2><span style="font-size:20px">x</span></h2>',
        { kind: 'heading2', spans: [{ text: 'x', size: 20 }] },
      ],
    ];

    for (const [html, block] of cases) {
      const document: SemanticDocument = [block];
      expect(documentFromHtml(html)).toStrictEqual({ document });
      // Outgoing mail sends what the document holds, so it reads back unchanged.
      expect(documentFromHtml(await sentHtml(document))).toStrictEqual({
        document,
      });
    }
  });

  it('refuses valid CSS values the style parser cannot vet instead of dropping them', () => {
    expect.hasAssertions();
    expect(
      documentFromHtml(
        '<p style="font-size:calc(2em + 4px);line-height:calc(1em + 2px)">x</p>',
      ),
    ).toStrictEqual({ unsupported: ['font-size'] });
  });

  it('refuses quoted CSS values that browsers close at the end of the style attribute', () => {
    expect.hasAssertions();
    for (const style of ['font-family:"Arial', "font-family:'Arial"]) {
      expect(
        documentFromHtml(`<p style="${style.replaceAll('"', '&quot;')}">x</p>`),
      ).toStrictEqual({ unsupported: ['font-family'] });
    }
  });

  it('refuses hidden content when an unvetted display value can make it visible', () => {
    expect.hasAssertions();
    for (const style of [
      'display:var(--missing, block)',
      'display:var(--missing, block)!important',
    ]) {
      expect(
        documentFromHtml(`<p hidden style="${style}">x</p>`),
      ).toStrictEqual({ unsupported: ['hidden', 'display'] });
    }
    expect(
      documentFromHtml('<p hidden style="font-family:&quot;Arial">x</p>'),
    ).toStrictEqual({ document: [{ kind: 'paragraph', spans: [] }] });
  });
});

const cell = (
  text: string,
  more: Readonly<{ columns?: number; rows?: number }> = {},
): Table['rows'][number][number] => ({
  blocks: [{ kind: 'paragraph', spans: text === '' ? [] : [{ text }] }],
  ...more,
});

describe('tables in a Semantic Message Document from Draft HTML', () => {
  it('reads back rows, header cells, merged cells and formatted cell text that outgoing mail writes', async () => {
    expect.hasAssertions();

    const document: TableDocument = [
      { kind: 'paragraph', spans: [{ text: 'Before' }] },
      {
        kind: 'table',
        rows: [
          [
            {
              blocks: [
                {
                  kind: 'paragraph',
                  spans: [{ text: 'Date', marks: ['bold'] }],
                  align: 'center',
                },
              ],
              header: true,
            },
            cell('Place', { rows: 2 }),
          ],
          [
            {
              blocks: [
                { kind: 'bulleted', spans: [{ text: 'One' }] },
                { kind: 'bulleted', spans: [{ text: 'Two' }] },
                {
                  kind: 'paragraph',
                  spans: [
                    { text: 'Link', link: 'https://example.invalid' },
                    { text: ' red', color: '#d1242f', font: 'Arial' },
                  ],
                },
              ],
            },
          ],
          [cell('', { columns: 2 })],
        ],
      },
      { kind: 'table', rows: [[cell('Second')]] },
      { kind: 'paragraph', spans: [{ text: 'After' }] },
    ];

    const html = await sentHtml(document);
    expect(html).toContain('<th style="font-weight:normal;text-align:left">');
    expect(documentFromHtml(html)).toStrictEqual({ document });
  });

  it('reads an Apple Mail Draft table', () => {
    expect.hasAssertions();

    const html =
      '<html><body style="overflow-wrap: break-word; -webkit-nbsp-mode: space; line-break: after-white-space;">' +
      '<div>Schedule:</div><div><br></div>' +
      '<table cellspacing="0" cellpadding="0" style="border-collapse: collapse;"><tbody>' +
      '<tr><td valign="middle" style="width: 120px; padding: 4px;"><div><b>Date</b></div></td>' +
      '<td style="width: 120px; padding: 4px;"><div><b>Place</b></div></td></tr>\n' +
      '<tr><td style="padding: 4px;"><div>2 Dec</div></td><td style="padding: 4px;"><div>Oslo</div></td></tr>' +
      '</tbody></table><div>Thanks</div></body></html>';

    expect(documentFromHtml(html)).toStrictEqual({
      unsupported: ['valign'],
    });
    expect(
      documentFromHtml(html.replace(' valign="middle"', '')),
    ).toStrictEqual({
      document: [
        { kind: 'paragraph', spans: [{ text: 'Schedule:' }] },
        { kind: 'paragraph', spans: [] },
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
                blocks: [
                  {
                    kind: 'paragraph',
                    spans: [{ text: 'Place', marks: ['bold'] }],
                  },
                ],
              },
            ],
            [cell('2 Dec'), cell('Oslo')],
          ],
        },
        { kind: 'paragraph', spans: [{ text: 'Thanks' }] },
      ],
    });
  });

  it('reports tables the document cannot hold yet instead of flattening them', () => {
    expect.hasAssertions();

    const row = '<tr><td>x</td></tr>';

    expect(
      [
        `<table>${row}<tfoot>${row}</tfoot></table>`,
        `<table><tr><td><table>${row}</table></td></tr></table>`,
        `<table><tr><td><img src="cid:x"></td></tr></table>`,
        `<ul><li><table>${row}</table></li></ul>`,
        `<blockquote><table>${row}</table></blockquote>`,
        `<b><table>${row}</table></b>`,
        `<div style="text-align:center"><table>${row}</table></div>`,
        `<table align="center">${row}</table>`,
        `<table style="border:1px solid #000000">${row}</table>`,
        `<table><tr><td bgcolor="#ffffff">x</td></tr></table>`,
        `<table><tr><td style="background:#ffffff">x</td></tr></table>`,
        '<table></table>',
        '<table><tr></tr></table>',
        '<table><tr><td rowspan="0">x</td></tr></table>',
        '<table><tr><td rowspan="1001">x</td></tr></table>',
        '<font color="#ff0000"><table><tr><td>x</td></tr></table></font>',
        '<h1><table><tr><td>x</td></tr></table></h1>',
        '<table style="border:1px solid rgba(0,0,0,0.5)"><tr><td>x</td></tr></table>',
        '<table><tr><td style="border-width:0 1px">x</td></tr></table>',
        '<table style="margin:0 auto"><tr><td>x</td></tr></table>',
        '<table><tbody bgcolor="#ff0000"><tr><td>x</td></tr></tbody></table>',
        '<table><tr background="a.png"><td>x</td></tr></table>',
        '<table><tbody><tr><td>B</td></tr></tbody><thead><tr><td>A</td></tr></thead></table>',
        '<table><thead><tr><th rowspan="2">A</th></tr></thead><tbody><tr><td>C</td></tr></tbody></table>',
      ].map(documentFromHtml),
    ).toStrictEqual(
      [
        'tfoot',
        'table',
        'img',
        'table',
        'table',
        'table',
        'table',
        'align',
        'border',
        'bgcolor',
        'background',
        'table',
        'tr',
        'rowspan',
        'rowspan',
        'table',
        'table',
        'border',
        'border-width',
        'margin',
        'bgcolor',
        'background',
        'thead',
        'rowspan',
      ].map((name) => ({ unsupported: [name] })),
    );
  });
});

// The approved Dark A rule (#1267): composers show authored colors on screen only.
describe('stored formatting as a composer shows it', () => {
  it('lifts authored colors in Dark and keeps them as stored in Light', () => {
    expect.hasAssertions();
    for (const [color, dark] of [
      ['#ff0000', '#ff3333'],
      ['#941751', '#bf7497'],
      ['#1f3864', '#7988a2'],
      ['#c00000', '#d96666'],
      ['#ffffff', '#ffffff'],
    ] as const) {
      expect(formatStyleOf({ text: 'a', color }, 'dark')).toStrictEqual({
        color: dark,
      });
      expect(formatStyleOf({ text: 'a', color }, 'light')).toStrictEqual({
        color,
      });
    }
  });

  it('shows near-black in the theme text color and highlights with Light ink', () => {
    expect.hasAssertions();
    expect(
      formatStyleOf({ text: 'a', color: '#000000' }, 'dark'),
    ).toStrictEqual({ color: palette.dark.textPrimary });
    // A color that is not #rrggbb shows in the theme text color too.
    for (const color of ['#fff', 'red', '#ff00', '']) {
      expect(formatStyleOf({ text: 'a', color }, 'dark')).toStrictEqual({
        color: palette.dark.textPrimary,
      });
    }
    expect(
      formatStyleOf({ text: 'a', background: '#ffff00' }, 'dark'),
    ).toStrictEqual({
      color: palette.light.textPrimary,
      backgroundColor: '#ffff00',
    });
    expect(
      formatStyleOf(
        { text: 'a', color: '#ff0000', background: '#ffff00' },
        'dark',
      ),
    ).toStrictEqual({ color: '#ff0000', backgroundColor: '#ffff00' });
    const image = {
      id: 'image0001',
      name: 'map.png',
      type: 'image/png',
      state: 'importing',
    } as const;
    expect(formatStyleOf({ text: '\uFFFC', image }, 'dark')).toStrictEqual({});
  });
});
