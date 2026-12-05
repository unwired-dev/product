import { execFileSync } from 'node:child_process';
import { setImmediate } from 'node:timers/promises';

import { createLocalization, english } from '@private-email/localization';
import * as Schema from 'effect/Schema';

import type {
  AssetSource,
  Download,
  Draft,
  DraftsState,
  SlashCommand,
} from '../src/drafts.ts';
import type { RegistrationSnapshot } from '../src/registration.ts';
import type {
  Asset,
  Block,
  BlockKind,
  SemanticDocument,
  Table,
  TableDocument,
} from '../src/semantic-document.ts';

import { slashTools } from '../src/assistance.ts';
import { createComposerNavigation } from '../src/composer-navigation.ts';
import {
  acceptRecipient,
  addBodyRecipient,
  addRecipients,
  applySlashBlock,
  assetsOf,
  bodyRecipientQuery,
  bodySuggestionSections,
  recipientRole,
  createDrafts,
  draftSummary,
  isEmptyDraft,
  keepSignature,
  leftOutQuestion,
  prepareFiles,
  recipientSuggestions,
  recipientSummary,
  slashCommands,
  slashQuery,
  draftOf,
  draftsOf,
  greetingName,
  newMessageSender,
  onlyQueryIn,
  profileOf,
  sendingMailboxes,
  sendingStateOf,
  signatureChoice,
  unsendableAssets,
  withAsset,
  withEditedSignature,
  withIdentitySignature,
  withMailLink,
  withSender,
  withSignedSender,
} from '../src/drafts.ts';
import { defaultProfile, mailboxesOf } from '../src/registration.ts';
import {
  applyText,
  BlockKindSchema,
  displayOf,
  editableLinkAt,
  emptyDocument,
  historyOf,
  imageCharacter,
  imagesOf,
  imageWidthOf,
  indentList,
  insertImage,
  linkAt,
  listIndentAt,
  marksAt,
  plainText,
  previewOf,
  record,
  redo,
  replaceSelection,
  selectedText,
  SemanticDocumentSchema,
  setBlockKind,
  setLink,
  textOf,
  toggled,
  toggleMark,
  undo,
  withText,
  withImageWidth,
  withoutImage,
} from '../src/semantic-document.ts';
import { createSyntheticDrafts } from '../src/testing/drafts.ts';
import { translationInputLimit } from '../src/translation.ts';

const alex = { id: 'connection-alex', address: 'alex@example.invalid' };
const other = { id: 'connection-other', address: 'other@example.invalid' };

const connected = (
  productAccountId: string,
  mailboxes: ReadonlyArray<
    Readonly<{
      id: string;
      address: string;
      state?: 'authorization';
      // Only a test lists a connection in another Mail Profile; native entries carry none.
      profile?: string;
      sendingDefault?: true;
    }>
  > = [alex, other],
): RegistrationSnapshot => ({
  kind: 'connected',
  productAccountId,
  signInProvider: 'google',
  mailboxes: JSON.stringify(
    mailboxes.map(
      ({ id, address, state = 'connected', profile, sendingDefault }) => ({
        id,
        address,
        state,
        ...(profile === undefined ? {} : { profile }),
        ...(sendingDefault === undefined ? {} : { sendingDefault }),
      }),
    ),
  ),
});

// Registration as the Draft store follows it, with an account the test can change.
function account(initial: RegistrationSnapshot) {
  let snapshot = initial;
  const listeners = new Set<() => void>();
  return {
    registration: {
      getSnapshot: () => ({ snapshot, busy: false, failed: false }),
      subscribe: (listener: () => void) => {
        listeners.add(listener);
        return () => {
          listeners.delete(listener);
        };
      },
    },
    productAccount: () =>
      snapshot.kind === 'signed-out' ? undefined : snapshot.productAccountId,
    change: (next: RegistrationSnapshot) => {
      snapshot = next;
      for (const listener of listeners) {
        listener();
      }
    },
    mailboxes: () => mailboxesOf(snapshot),
  };
}

const ready = (state: DraftsState) => {
  if (state.kind !== 'ready') {
    throw new Error(`Expected ready Drafts, received ${state.kind}`);
  }
  return state;
};

const typed = (document: SemanticDocument, text: string) =>
  applyText(document, text).document;

// A complete asset's verified fields, or a failed test.
const completed = (asset: Asset | undefined) => {
  if (asset?.state !== 'complete') {
    throw new Error('Expected a complete asset');
  }
  return asset;
};

const present = <T>(value: T | undefined, what: string): T => {
  if (value === undefined) {
    throw new Error(`Expected ${what}`);
  }
  return value;
};

describe('editing a Semantic Message Document', () => {
  /* oxlint-disable vitest/max-expects -- Each journey proves one editing path end to end. */
  it('continues lists on Return, applies Markdown markers with a literal Undo step, and keeps marks', () => {
    expect.hasAssertions();
    let document = typed(emptyDocument, 'Plan');
    document = typed(document, 'Plan\n');
    document = typed(document, 'Plan\n-');
    // A Markdown marker at the start of a block applies its list semantics without storing it.
    const marker = applyText(document, 'Plan\n- ');
    expect(plainText(present(marker.literal, 'a literal marker'))).toBe(
      'Plan\n- ',
    );
    ({ document } = marker);
    expect(document.map(({ kind }) => kind)).toStrictEqual([
      'paragraph',
      'bulleted',
    ]);
    expect(displayOf(document).text).toBe('Plan\n• ');
    expect(marker.selection).toStrictEqual({ start: 7, end: 7 });
    document = typed(document, 'Plan\n• Milk');
    document = typed(document, 'Plan\n• Milk\n');
    expect(displayOf(document).text).toBe('Plan\n• Milk\n• ');
    // Deleting into a marker turns the item back into a paragraph.
    const removed = applyText(document, 'Plan\n• Milk\n•');
    expect(removed.document.map(({ kind }) => kind)).toStrictEqual([
      'paragraph',
      'bulleted',
      'paragraph',
    ]);
    expect(displayOf(removed.document).text).toBe('Plan\n• Milk\n');
    expect(removed.selection).toStrictEqual({ start: 12, end: 12 });

    // Marks apply to a selection, and text typed after marked text continues them.
    const bold = toggleMark(document, { start: 7, end: 11 }, 'bold');
    expect(bold[1]?.spans).toStrictEqual([{ text: 'Milk', marks: ['bold'] }]);
    const more = typed(bold, 'Plan\n• Milks\n• ');
    expect(more[1]?.spans).toStrictEqual([{ text: 'Milks', marks: ['bold'] }]);
    expect(
      toggleMark(more, { start: 7, end: 12 }, 'bold')[1]?.spans,
    ).toStrictEqual([{ text: 'Milks' }]);

    // Numbered items count from one, and a block kind applies to every selected block.
    const numbered = setBlockKind(more, { start: 0, end: 12 }, 'numbered');
    expect(displayOf(numbered.document).text).toBe('1. Plan\n2. Milks\n• ');
    expect(numbered.selection).toStrictEqual({ start: 3, end: 16 });
    // Return at the start of a heading keeps the heading and inserts a paragraph above it.
    const heading = setBlockKind(
      typed(emptyDocument, 'Title'),
      { start: 0, end: 0 },
      'heading1',
    );
    const above = typed(heading.document, '\nTitle');
    expect(above.map(({ kind }) => kind)).toStrictEqual([
      'paragraph',
      'heading1',
    ]);
  });

  it('indents and outdents the selected list items within three levels as one edit each', () => {
    expect.hasAssertions();
    const agenda: SemanticDocument = [
      { kind: 'paragraph', spans: [{ text: 'Agenda' }] },
      { kind: 'numbered', spans: [{ text: 'Pilot', marks: ['bold'] }] },
      { kind: 'numbered', spans: [{ text: 'Start' }] },
      { kind: 'numbered', spans: [{ text: 'Seats' }] },
      { kind: 'numbered', spans: [{ text: 'Venue' }] },
    ];
    const em = '\u2003\u2002';
    // Outside a list neither applies; at the first level only Indent does.
    expect(listIndentAt(agenda, { start: 2, end: 2 })).toStrictEqual({
      outdent: false,
      indent: false,
    });
    expect(indentList(agenda, { start: 2, end: 2 }, 'indent').document).toBe(
      agenda,
    );
    expect(listIndentAt(agenda, { start: 12, end: 12 })).toStrictEqual({
      outdent: false,
      indent: true,
    });
    // Indent moves the selected items only, keeping their text, marks and the selected text.
    const start = displayOf(agenda).text.indexOf('Start');
    const once = indentList(agenda, { start, end: start + 14 }, 'indent');
    expect(once.document.map(({ indent }) => indent)).toStrictEqual([
      undefined,
      undefined,
      1,
      1,
      undefined,
    ]);
    expect(once.document[1]).toBe(agenda[1]);
    // Each level counts from one, and the first level continues after its nested items.
    expect(displayOf(once.document).text).toBe(
      `Agenda\n1. Pilot\n${em}1. Start\n${em}2. Seats\n2. Venue`,
    );
    const selection = present(once.selection, 'a selection');
    expect(selectedText(once.document, selection)).toBe('Start\nSeats');
    // A selected line with its line break, as a triple tap selects it, leaves the next item alone.
    const pilot = displayOf(agenda).text.indexOf('Pilot');
    const line = {
      start: pilot,
      end: displayOf(agenda).text.indexOf('\n', pilot) + 1,
    };
    expect(
      indentList(agenda, line, 'indent').document.map(({ indent }) => indent),
    ).toStrictEqual([undefined, 1, undefined, undefined, undefined]);
    // The third level is the deepest: Indent stops there, and Outdent comes back out.
    const seats = displayOf(once.document).text.indexOf('Seats');
    const twice = indentList(
      once.document,
      { start: seats, end: seats },
      'indent',
    ).document;
    expect(displayOf(twice).text).toBe(
      `Agenda\n1. Pilot\n${em}1. Start\n${em}${em}1. Seats\n2. Venue`,
    );
    const deepest = displayOf(twice).text.indexOf('Seats');
    expect(listIndentAt(twice, { start: deepest, end: deepest })).toStrictEqual(
      { outdent: true, indent: false },
    );
    expect(
      indentList(twice, { start: deepest, end: deepest }, 'indent').document,
    ).toBe(twice);
    // A selection reaching the deepest item cannot indent any of them.
    expect(
      listIndentAt(twice, { start: start + 3, end: deepest + 2 }).indent,
    ).toBe(false);
    expect(
      displayOf(
        indentList(twice, { start: deepest, end: deepest }, 'outdent').document,
      ).text,
    ).toBe(displayOf(once.document).text);
    // Return continues an item at its level; turning it into a paragraph, by deleting into its
    // marker or with its list button, ends the nesting.
    const { text } = displayOf(twice);
    const end = text.indexOf('\n2. Venue');
    const continued = applyText(
      twice,
      `${text.slice(0, end)}\n${text.slice(end)}`,
      { selection: { start: end, end } },
    ).document;
    expect(continued[4]).toStrictEqual({
      kind: 'numbered',
      spans: [],
      indent: 2,
    });
    expect(
      setBlockKind(twice, { start: deepest, end: deepest }, 'numbered')
        .document[3],
    ).toStrictEqual({ kind: 'paragraph', spans: [{ text: 'Seats' }] });
    expect(
      setBlockKind(twice, { start: deepest, end: deepest }, 'bulleted')
        .document[3],
    ).toStrictEqual({
      kind: 'bulleted',
      spans: [{ text: 'Seats' }],
      indent: 2,
    });
    const removed = applyText(
      twice,
      text.replace(`${em}${em}1. Seats`, `${em}${em}1.Seats`),
    ).document;
    expect(removed[3]).toStrictEqual({
      kind: 'paragraph',
      spans: [{ text: 'Seats' }],
    });
  });

  it('reports the marks typed text inherits at every caret, including block starts and list markers', () => {
    expect.hasAssertions();
    const bold = toggleMark(
      typed(emptyDocument, 'Hi'),
      { start: 0, end: 2 },
      'bold',
    );
    // The Bold control shows what typing at the caret applies, so toggling it turns bold off.
    expect(marksAt(bold, { start: 0, end: 0 })).toStrictEqual(['bold']);
    const typedAtStart = applyText(bold, 'XHi').document;
    expect(typedAtStart[0]?.spans).toStrictEqual([
      { text: 'XHi', marks: ['bold'] },
    ]);
    const plain = applyText(bold, 'XHi', {
      marks: toggled(marksAt(bold, { start: 0, end: 0 }), 'bold'),
    });
    expect(plain.document[0]?.spans).toStrictEqual([
      { text: 'X' },
      { text: 'Hi', marks: ['bold'] },
    ]);

    const document: SemanticDocument = [
      { kind: 'paragraph', spans: [] },
      ...BlockKindSchema.literals.flatMap((kind) => [
        {
          kind,
          spans: [
            { text: 'B', marks: ['bold'] as const },
            { text: 'P' },
            { text: 'I😀', marks: ['italic'] as const },
          ],
        },
        { kind, spans: [] },
      ]),
      // Marker width changes at the tenth consecutive numbered item.
      ...Array.from({ length: 11 }, () => ({
        kind: 'numbered' as const,
        spans: [{ text: 'N', marks: ['bold'] as const }],
      })),
    ];
    const before = displayOf(document).text;
    for (let at = 0; at <= before.length; at += 1) {
      const selection = { start: at, end: at };
      const marks = marksAt(document, selection);
      const next = `${before.slice(0, at)}X${before.slice(at)}`;
      const inserted = applyText(document, next, { selection }).document;
      // Check the actual inserted character after marker normalization, not another caret lookup.
      const insertedMarks = (edited: SemanticDocument) =>
        edited.flatMap(({ spans }) =>
          spans
            .filter(({ text }) => text.includes('X'))
            .map(({ marks = [] }) => marks),
        );
      expect(insertedMarks(inserted)).toStrictEqual([marks]);
      const override = toggled(marks, 'bold');
      expect(
        insertedMarks(
          applyText(document, next, { selection, marks: override }).document,
        ),
      ).toStrictEqual([override]);
    }
  });

  it('keeps link destinations through typing, marks, block kinds, images and replacements', () => {
    expect.hasAssertions();
    const link = 'https://example.invalid/plan?a=1&b=2';
    const linked: SemanticDocument = [
      {
        kind: 'paragraph',
        spans: [
          { text: 'Read ' },
          { text: 'the plan', link },
          { text: ' today' },
        ],
      },
    ];
    // Typing inside the link extends it; typing at either edge stays outside it.
    const inside = applyText(linked, 'Read the big plan today', {
      selection: { start: 9, end: 9 },
    }).document;
    expect(inside[0].spans).toStrictEqual([
      { text: 'Read ' },
      { text: 'the big plan', link },
      { text: ' today' },
    ]);
    expect(
      applyText(inside, 'Read the big plans today', {
        selection: { start: 17, end: 17 },
      }).document[0].spans,
    ).toStrictEqual([
      { text: 'Read ' },
      { text: 'the big plan', link },
      { text: 's today' },
    ]);
    expect(
      applyText(inside, 'Read Xthe big plan today', {
        selection: { start: 5, end: 5 },
      }).document[0].spans,
    ).toStrictEqual([
      { text: 'Read X' },
      { text: 'the big plan', link },
      { text: ' today' },
    ]);
    // Marks split the link into spans that keep it, and rejoin when removed.
    const bold = toggleMark(inside, { start: 9, end: 12 }, 'bold');
    expect(bold[0].spans).toStrictEqual([
      { text: 'Read ' },
      { text: 'the ', link },
      { text: 'big', marks: ['bold'], link },
      { text: ' plan', link },
      { text: ' today' },
    ]);
    expect(toggleMark(bold, { start: 9, end: 12 }, 'bold')).toStrictEqual(
      inside,
    );
    expect(
      setBlockKind(inside, { start: 0, end: 0 }, 'heading1').document[0].spans,
    ).toStrictEqual(inside[0].spans);
    // A line break inside the link leaves the destination on both lines.
    expect(
      applyText(inside, 'Read the big\n plan today', {
        selection: { start: 12, end: 12 },
      }).document.map(({ spans }) => spans),
    ).toStrictEqual([
      [{ text: 'Read ' }, { text: 'the big', link }],
      [{ text: ' plan', link }, { text: ' today' }],
    ]);
    // An image splits the link without carrying it; removing the image rejoins it.
    const image = {
      id: 'image0001',
      name: 'chart.png',
      type: 'image/png',
      state: 'importing',
    } as const;
    const withPicture = insertImage(
      inside,
      { start: 9, end: 9 },
      image,
    ).document;
    expect(withPicture[0].spans).toStrictEqual([
      { text: 'Read ' },
      { text: 'the ', link },
      { text: imageCharacter, image },
      { text: 'big plan', link },
      { text: ' today' },
    ]);
    expect(withoutImage(withPicture, image.id)).toStrictEqual(inside);
    // Replacing a link's whole text, or its start or end, keeps the destination.
    expect(
      replaceSelection(inside, { start: 5, end: 17 }, 'the proposal')
        .document[0].spans,
    ).toStrictEqual([
      { text: 'Read ' },
      { text: 'the proposal', link },
      { text: ' today' },
    ]);
    expect(
      applyText(inside, 'Read the big draft today', {
        selection: { start: 13, end: 17 },
      }).document[0].spans,
    ).toStrictEqual([
      { text: 'Read ' },
      { text: 'the big draft', link },
      { text: ' today' },
    ]);
    // An accepted rewrite of other text leaves the link as it was.
    expect(
      replaceSelection(inside, { start: 18, end: 23 }, 'tomorrow').document[0]
        .spans,
    ).toStrictEqual([
      { text: 'Read ' },
      { text: 'the big plan', link },
      { text: ' tomorrow' },
    ]);
  });

  it('keeps block alignment through typing, line breaks, marks, block kinds, images, links and replacements', () => {
    expect.hasAssertions();
    const aligned: SemanticDocument = [
      { kind: 'paragraph', spans: [{ text: 'Dear Sam' }], align: 'right' },
      { kind: 'paragraph', spans: [{ text: 'Thanks' }], align: 'center' },
    ];
    const alignments = (document: SemanticDocument) =>
      document.map(({ align }) => align);
    expect(Schema.is(SemanticDocumentSchema)(aligned)).toBe(true);
    expect(
      Schema.is(SemanticDocumentSchema)([
        { kind: 'paragraph', spans: [], align: 'middle' },
      ]),
    ).toBe(false);
    const typedAligned = applyText(aligned, 'Dear Sam!\nThanks', {
      selection: { start: 8, end: 8 },
    }).document;
    expect(alignments(typedAligned)).toStrictEqual(['right', 'center']);
    // A line break keeps the alignment of the block it splits; joining keeps the first block's.
    expect(
      alignments(
        applyText(aligned, 'Dear\n Sam\nThanks', {
          selection: { start: 4, end: 4 },
        }).document,
      ),
    ).toStrictEqual(['right', 'right', 'center']);
    expect(
      applyText(aligned, 'Dear SamThanks', {
        selection: { start: 9, end: 9 },
        deletion: 'backward',
      }).document,
    ).toStrictEqual([
      {
        kind: 'paragraph',
        spans: [{ text: 'Dear SamThanks' }],
        align: 'right',
      },
    ]);
    expect(
      alignments(toggleMark(aligned, { start: 0, end: 15 }, 'bold')),
    ).toStrictEqual(['right', 'center']);
    expect(
      setBlockKind(aligned, { start: 0, end: 0 }, 'heading1').document[0],
    ).toStrictEqual({
      kind: 'heading1',
      spans: [{ text: 'Dear Sam' }],
      align: 'right',
    });
    // A Markdown shortcut changes the kind and keeps the alignment.
    const empty: SemanticDocument = [
      { kind: 'paragraph', spans: [], align: 'center' },
    ];
    const dash = applyText(empty, '-', { selection: { start: 0, end: 0 } });
    expect(
      applyText(dash.document, '- ', { selection: { start: 1, end: 1 } })
        .document,
    ).toStrictEqual([{ kind: 'bulleted', spans: [], align: 'center' }]);
    const image = {
      id: 'image0002',
      name: 'logo.png',
      type: 'image/png',
      state: 'importing',
    } as const;
    const withPicture = insertImage(
      aligned,
      { start: 4, end: 4 },
      image,
    ).document;
    expect(alignments(withPicture)).toStrictEqual(['right', 'center']);
    expect(withoutImage(withPicture, image.id)).toStrictEqual(aligned);
    const linked = setLink(
      aligned,
      { start: 5, end: 8, text: 'Sam', href: 'mailto:sam@example.invalid' },
      { text: 'Sam', href: 'mailto:sam@example.invalid' },
    ).document;
    expect(alignments(linked)).toStrictEqual(['right', 'center']);
    // A replacement across blocks keeps each block's alignment.
    expect(
      replaceSelection(aligned, { start: 0, end: 15 }, 'Hi Sam\nCheers')
        .document,
    ).toStrictEqual([
      { kind: 'paragraph', spans: [{ text: 'Hi Sam' }], align: 'right' },
      { kind: 'paragraph', spans: [{ text: 'Cheers' }], align: 'center' },
    ]);
    const history = record(historyOf(aligned), typedAligned);
    expect(undo(history).present).toBe(aligned);
    expect(redo(undo(history)).present).toBe(typedAligned);
  });

  it('keeps text colors, backgrounds and fonts through typing, line breaks, marks, block kinds, images, links and replacements', () => {
    expect.hasAssertions();
    const blue = '#1f6feb';
    const red = '#d1242f';
    const yellow = '#fff8c5';
    const font = '"Helvetica Neue", Arial, sans-serif';
    const samStyle = { color: red, background: yellow, font, size: 13.5 };
    const colored: SemanticDocument = [
      {
        kind: 'paragraph',
        spans: [
          { text: 'Dear ', color: blue },
          { text: 'Sam', marks: ['bold'], ...samStyle },
        ],
      },
      { kind: 'paragraph', spans: [{ text: 'Thanks' }] },
    ];
    expect(Schema.is(SemanticDocumentSchema)(colored)).toBe(true);
    for (const color of ['red', '#D1242F', '#d12']) {
      expect(
        Schema.is(SemanticDocumentSchema)([
          { kind: 'paragraph', spans: [{ text: 'Sam', color }] },
        ]),
      ).toBe(false);
      expect(
        Schema.is(SemanticDocumentSchema)([
          { kind: 'paragraph', spans: [{ text: 'Sam', background: color }] },
        ]),
      ).toBe(false);
    }
    // A family is a CSS family list and a size a positive number of pixels.
    for (const paint of [
      { font: 'Arial,sans-serif' },
      { font: 'Arial;color:red' },
      { font: String.raw`"Helvetica\"Neue"` },
      { font: '"Helvetica\nNeue"' },
      { font: '' },
      { size: 0 },
      { size: Number.POSITIVE_INFINITY },
      { size: Number.NaN },
    ]) {
      expect(
        Schema.is(SemanticDocumentSchema)([
          { kind: 'paragraph', spans: [{ text: 'Sam', ...paint }] },
        ]),
      ).toBe(false);
    }
    // Typed text takes the color of the text before it, at a block's start the text after it,
    // whichever marks it takes.
    const typed = applyText(colored, 'Dear Sam!\nThanks', {
      selection: { start: 8, end: 8 },
      marks: ['italic'],
    }).document;
    expect(typed[0].spans).toStrictEqual([
      { text: 'Dear ', color: blue },
      { text: 'Sam', marks: ['bold'], ...samStyle },
      { text: '!', marks: ['italic'], ...samStyle },
    ]);
    expect(
      applyText(colored, 'Oh Dear Sam\nThanks', {
        selection: { start: 0, end: 0 },
      }).document[0].spans[0],
    ).toStrictEqual({ text: 'Oh Dear ', color: blue });
    // A line break splits colored text; joining blocks keeps each color separate.
    expect(
      applyText(colored, 'Dear\n Sam\nThanks', {
        selection: { start: 4, end: 4 },
      }).document.map(({ spans }) => spans),
    ).toStrictEqual([
      [{ text: 'Dear', color: blue }],
      [
        { text: ' ', color: blue },
        { text: 'Sam', marks: ['bold'], ...samStyle },
      ],
      [{ text: 'Thanks' }],
    ]);
    expect(
      applyText(colored, 'Dear SamThanks', {
        selection: { start: 9, end: 9 },
        deletion: 'backward',
      }).document,
    ).toStrictEqual([
      {
        kind: 'paragraph',
        spans: [
          { text: 'Dear ', color: blue },
          { text: 'Sam', marks: ['bold'], ...samStyle },
          { text: 'Thanks' },
        ],
      },
    ]);
    expect(
      toggleMark(colored, { start: 0, end: 15 }, 'italic').map(
        ({ spans }) => spans,
      ),
    ).toStrictEqual([
      [
        { text: 'Dear ', marks: ['italic'], color: blue },
        {
          text: 'Sam',
          marks: ['bold', 'italic'],
          ...samStyle,
        },
      ],
      [{ text: 'Thanks', marks: ['italic'] }],
    ]);
    // Text of one color on another background, or in another font family or size, stays apart.
    expect(
      toggleMark(
        [
          {
            kind: 'paragraph',
            spans: [
              { text: 'Dear ', color: blue },
              { text: 'Sam', marks: ['bold'], color: blue, background: yellow },
            ],
          },
        ],
        { start: 5, end: 8 },
        'bold',
      )[0].spans,
    ).toStrictEqual([
      { text: 'Dear ', color: blue },
      { text: 'Sam', color: blue, background: yellow },
    ]);
    for (const other of [{ font: 'Georgia' }, { size: 16 }]) {
      const spans = [
        { text: 'Dear ', font, size: 13.5 },
        { text: 'Sam', marks: ['bold'], font, size: 13.5, ...other },
      ] as const;
      expect(
        toggleMark(
          [{ kind: 'paragraph', spans }],
          { start: 5, end: 8 },
          'bold',
        )[0].spans,
      ).toStrictEqual([spans[0], { text: 'Sam', font, size: 13.5, ...other }]);
    }
    expect(
      setBlockKind(colored, { start: 0, end: 0 }, 'heading1').document[0],
    ).toStrictEqual({ ...colored[0], kind: 'heading1' });
    // A Markdown shortcut keeps the color of the text it turns into a list item.
    const note: SemanticDocument = [
      { kind: 'paragraph', spans: [{ text: 'Note', color: blue }] },
    ];
    const dash = applyText(note, '-Note', { selection: { start: 0, end: 0 } });
    expect(
      applyText(dash.document, '- Note', { selection: { start: 1, end: 1 } })
        .document,
    ).toStrictEqual([
      { kind: 'bulleted', spans: [{ text: 'Note', color: blue }] },
    ]);
    const image = {
      id: 'image0003',
      name: 'logo.png',
      type: 'image/png',
      state: 'importing',
    } as const;
    const withPicture = insertImage(
      colored,
      { start: 4, end: 4 },
      image,
    ).document;
    expect(withPicture[0].spans[1]).toStrictEqual({
      text: imageCharacter,
      image,
    });
    expect(withoutImage(withPicture, image.id)).toStrictEqual(colored);
    // Linking, relabelling and unlinking keep the linked text's colors.
    const sam = {
      start: 5,
      end: 8,
      text: 'Sam',
      href: 'mailto:sam@example.invalid',
    };
    const linked = setLink(colored, sam, {
      text: 'Sam',
      href: sam.href,
    }).document;
    expect(linked[0].spans[1]).toStrictEqual({
      text: 'Sam',
      marks: ['bold'],
      link: sam.href,
      ...samStyle,
    });
    expect(
      setLink(linked, sam, { text: 'Samuel', href: sam.href }).document[0]
        .spans[1],
    ).toStrictEqual({
      text: 'Samuel',
      marks: ['bold'],
      link: sam.href,
      ...samStyle,
    });
    expect(setLink(linked, sam, { text: 'Sam' }).document).toStrictEqual(
      colored,
    );
    // A replacement takes the color of the text before it.
    expect(
      replaceSelection(colored, { start: 5, end: 8 }, 'Alex').document[0].spans,
    ).toStrictEqual([{ text: 'Dear Alex', color: blue }]);
    const history = record(historyOf(colored), typed);
    expect(undo(history).present).toBe(colored);
    expect(redo(undo(history)).present).toBe(typed);
  });

  it('finds the link at a caret or selection and edits or removes it as one step', () => {
    expect.hasAssertions();
    const link = 'https://example.invalid/lease';
    // The second line is a list item, so its marker shifts editor offsets by three.
    const document: SemanticDocument = [
      { kind: 'paragraph', spans: [{ text: 'Notes' }] },
      {
        kind: 'numbered',
        spans: [
          { text: 'Sign ' },
          { text: 'the ', link },
          { text: 'lease', marks: ['bold'], link },
          { text: ' today' },
        ],
      },
    ];
    const found = { start: 14, end: 23, text: 'the lease', href: link };
    expect(linkAt(document, { start: 17, end: 17 })).toStrictEqual(found);
    expect(linkAt(document, { start: 14, end: 23 })).toStrictEqual(found);
    // A caret at either end touches the link; a selection reaching past it does not.
    expect(linkAt(document, { start: 14, end: 14 })).toStrictEqual(found);
    expect(linkAt(document, { start: 23, end: 23 })).toStrictEqual(found);
    expect(linkAt(document, { start: 13, end: 13 })).toBeUndefined();
    expect(linkAt(document, { start: 12, end: 18 })).toBeUndefined();
    expect(linkAt(document, { start: 3, end: 3 })).toBeUndefined();

    for (const text of [
      '',
      'line\nbreak',
      `image${imageCharacter}placeholder`,
    ]) {
      expect(setLink(document, found, { text, href: link }).document).toBe(
        document,
      );
    }

    // Changing only the destination keeps the text's marks.
    const moved = setLink(document, found, {
      text: 'the lease',
      href: `${link}-v3`,
    });
    expect(moved.document[1]?.spans).toStrictEqual([
      { text: 'Sign ' },
      { text: 'the ', link: `${link}-v3` },
      { text: 'lease', marks: ['bold'], link: `${link}-v3` },
      { text: ' today' },
    ]);
    expect(moved.document[0]).toBe(document[0]);
    // New text takes the marks of the link's start, and the caret follows it.
    const renamed = setLink(document, found, {
      text: 'revised lease',
      href: link,
    });
    expect(renamed.document[1]?.spans).toStrictEqual([
      { text: 'Sign ' },
      { text: 'revised lease', link },
      { text: ' today' },
    ]);
    expect(renamed.selection).toStrictEqual({ start: 27, end: 27 });
    // Removing the link keeps its text and marks, merged with the text around it.
    expect(
      setLink(document, found, { text: 'the lease' }).document[1]?.spans,
    ).toStrictEqual([
      { text: 'Sign the ' },
      { text: 'lease', marks: ['bold'] },
      { text: ' today' },
    ]);

    // Each change is one Undo step.
    const history = record(historyOf(document), renamed.document);
    expect(undo(history).present).toBe(document);
    expect(redo(undo(history)).present).toBe(renamed.document);
  });

  it('links selected unlinked text in one block as one edit', () => {
    expect.hasAssertions();

    const link = 'https://docs.example.com/lease';
    const document: SemanticDocument = [
      { kind: 'paragraph', spans: [{ text: 'Notes' }] },
      {
        kind: 'numbered',
        spans: [
          { text: 'Sign ' },
          { text: 'the ', marks: ['italic'] },
          { text: 'lease', marks: ['bold'] },
          { text: ' today', link },
        ],
      },
    ];
    // A selection in either direction, but not one starting in the list marker past its text.
    const found = { start: 14, end: 23, text: 'the lease', href: '' };
    expect(editableLinkAt(document, { start: 14, end: 23 })).toStrictEqual(
      found,
    );
    expect(editableLinkAt(document, { start: 23, end: 14 })).toStrictEqual(
      found,
    );
    expect(editableLinkAt(document, { start: 7, end: 9 })).toBeUndefined();
    expect(editableLinkAt(document, { start: 7, end: 11 })).toStrictEqual({
      start: 9,
      end: 11,
      text: 'Si',
      href: '',
    });
    // No caret, nothing across blocks, and nothing partly linked.
    expect(editableLinkAt(document, { start: 17, end: 17 })).toBeUndefined();
    expect(editableLinkAt(document, { start: 2, end: 12 })).toBeUndefined();
    expect(editableLinkAt(document, { start: 20, end: 25 })).toBeUndefined();
    // The link at a caret or selection opens as it is.
    expect(editableLinkAt(document, { start: 25, end: 27 })).toStrictEqual({
      start: 23,
      end: 29,
      text: ' today',
      href: link,
    });

    // Applying a destination keeps the selected text's marks and puts the caret after it.
    const linked = setLink(document, found, { text: 'the lease', href: link });
    expect(linked.document[1]?.spans).toStrictEqual([
      { text: 'Sign ' },
      { text: 'the ', marks: ['italic'], link },
      { text: 'lease', marks: ['bold'], link },
      { text: ' today', link },
    ]);
    expect(linked.selection).toStrictEqual({ start: 23, end: 23 });
    const history = record(historyOf(document), linked.document);
    expect(undo(history).present).toBe(document);
    expect(redo(undo(history)).present).toBe(linked.document);
  });

  it('undoes typing a word at a time and redoes it', () => {
    expect.hasAssertions();
    let history = historyOf('');
    for (const text of ['H', 'Hi', 'Hi ', 'Hi t', 'Hi th', 'Hi there']) {
      history = record(history, text, !text.endsWith(' '));
    }
    history = record(history, 'Hi there', false);
    history = undo(history);
    expect(history.present).toBe('Hi there');
    history = undo(history);
    expect(history.present).toBe('Hi ');
    history = undo(history);
    expect(history.present).toBe('Hi');
    history = redo(history);
    expect(history.present).toBe('Hi ');
    expect(redo(redo(redo(history))).present).toBe('Hi there');
  });

  it('previews the start of a body on one line without reading the rest', () => {
    expect.hasAssertions();
    const short: SemanticDocument = [
      { kind: 'heading1', spans: [{ text: 'Plan' }] },
      {
        kind: 'paragraph',
        spans: [{ text: 'Ship ' }, { text: 'today', marks: ['bold'] }],
      },
    ];
    expect(previewOf(short)).toBe(plainText(short).replaceAll('\n', ' '));
    const blank: Block = { kind: 'paragraph', spans: [] };
    const text: Block = { kind: 'paragraph', spans: [{ text: ' text ' }] };
    for (const [body, expected] of [
      [[blank], ''],
      [[blank, blank, blank], '  '],
      [[blank, text, blank], '  text  '],
      [[{ kind: 'paragraph', spans: [{ text: ' \t\r ' }] }], ' \t\r '],
    ] satisfies ReadonlyArray<readonly [SemanticDocument, string]>) {
      expect(previewOf(body)).toBe(expected);
      expect(previewOf(body)).toBe(plainText(body).replaceAll('\n', ' '));
    }
    // A complete emoji at the cut stays intact, even when its pair crosses marked spans.
    const split: SemanticDocument = [
      {
        kind: 'paragraph',
        spans: [{ text: 'a\uD83D' }, { text: '\uDE00b', marks: ['bold'] }],
      },
    ];
    expect(previewOf(split, 2)).toBe('a');
    expect(previewOf(split, 3)).toBe('a😀');
    // A bounded prefix is read, and a surrogate pair is never split.
    const reads: number[] = [];
    const counted = (text: string): Block => ({
      kind: 'paragraph',
      spans: [
        {
          get text() {
            reads.push(text.length);
            return text;
          },
        },
      ],
    });
    const long: SemanticDocument = [
      counted(`${'a'.repeat(9)}😀`),
      ...Array.from({ length: 1000 }, () => counted('b'.repeat(1000))),
    ];
    expect(previewOf(long, 10)).toBe('a'.repeat(9));
    expect(reads).toStrictEqual([11]);
    expect(previewOf(long, 30)).toHaveLength(30);
    expect(reads).toHaveLength(3);
  });

  it('rebuilds only the edited block, so history versions share the rest', () => {
    expect.hasAssertions();
    const before: SemanticDocument = [
      { kind: 'paragraph', spans: [{ text: 'First' }] },
      { kind: 'quote', spans: [{ text: 'Second', marks: ['bold'] }] },
      { kind: 'paragraph', spans: [{ text: 'Third' }] },
    ];
    const after = applyText(before, 'First\nSecond!\nThird', {
      selection: { start: 13, end: 13 },
    }).document;
    expect(after[0]).toBe(before[0]);
    expect(after[2]).toBe(before[2]);
    expect(after[1]).toStrictEqual({
      kind: 'quote',
      spans: [{ text: 'Second!', marks: ['bold'] }],
    });
    const marked = toggleMark(after, { start: 6, end: 13 }, 'italic');
    const quoted = setBlockKind(
      marked,
      { start: 6, end: 13 },
      'heading1',
    ).document;
    const history = record(record(historyOf(before), after), quoted);
    expect(undo(history).present).toBe(after);
    expect(redo(undo(history)).present).toBe(quoted);
    for (const version of [...history.past, history.present]) {
      expect(version[0]).toBe(before[0]);
      expect(version[2]).toBe(before[2]);
    }
    expect(before[1]?.spans).toStrictEqual([
      { text: 'Second', marks: ['bold'] },
    ]);
  });

  it('keeps the block a text edit ends at the start of, and the table before it', () => {
    expect.hasAssertions();
    const intro = { kind: 'paragraph', spans: [{ text: 'Intro' }] } as const;
    const alpha = { kind: 'paragraph', spans: [{ text: 'Alpha' }] } as const;
    const headline = {
      kind: 'heading1',
      spans: [{ text: 'Headline' }],
      align: 'center',
    } as const;
    const end = { kind: 'paragraph', spans: [{ text: 'End' }] } as const;
    const document: SemanticDocument = [intro, alpha, headline, end];
    const table: Table = {
      kind: 'table',
      rows: [[{ blocks: [{ kind: 'paragraph', spans: [{ text: 'Cell' }] }] }]],
    };
    const body: TableDocument = [intro, alpha, table, headline, end];
    const selection = { start: 6, end: 12 };
    const one = { kind: 'paragraph', spans: [{ text: 'One' }] } as const;
    const two = { kind: 'paragraph', spans: [{ text: 'Two' }] } as const;

    // Deleting `Alpha\n` keeps Headline's kind and alignment, and the table before it.
    for (const deleted of [
      applyText(document, 'Intro\nHeadline\nEnd', { selection }).document,
      replaceSelection(document, selection, '').document,
    ]) {
      expect(deleted).toStrictEqual([intro, headline, end]);
      expect(withText(body, deleted)).toStrictEqual([
        intro,
        table,
        headline,
        end,
      ]);
    }
    // Pasting over it keeps Headline too, and the pasted lines take Alpha's kind.
    for (const pasted of [
      applyText(document, 'Intro\nOne\nTwo\nHeadline\nEnd', { selection })
        .document,
      replaceSelection(document, selection, 'One\nTwo\n').document,
    ]) {
      expect(pasted).toStrictEqual([intro, one, two, headline, end]);
      expect(withText(body, pasted)).toStrictEqual([
        intro,
        one,
        two,
        table,
        headline,
        end,
      ]);
    }
    // A replacement that repeats the selected lines keeps the table before Headline too.
    expect(
      withText(
        body,
        replaceSelection(document, selection, 'Alpha\nTwo\n').document,
        selection,
      ),
    ).toStrictEqual([intro, alpha, two, table, headline, end]);
    const notes = { kind: 'heading1', spans: [{ text: 'Notes' }] } as const;
    const noted: SemanticDocument = [intro, alpha, notes, headline, end];
    const both = { start: 6, end: 18 };
    expect(
      withText(
        [intro, alpha, notes, table, headline, end],
        replaceSelection(noted, both, 'Alpha\nNotes\nNotes\n').document,
        both,
      ),
    ).toStrictEqual([
      intro,
      alpha,
      notes,
      { kind: 'paragraph', spans: [{ text: 'Notes' }] },
      table,
      headline,
      end,
    ]);
    // Tables among and after the replaced lines keep their order, before the block that stays, and
    // follow a block joined to the kept start of the first line.
    const later: Table = {
      kind: 'table',
      rows: [[{ blocks: [{ kind: 'paragraph', spans: [{ text: 'Later' }] }] }]],
    };
    const split = {
      kind: 'heading1',
      spans: [{ text: 'Head' }, { text: 'line' }],
    } as const;
    const rewritten = replaceSelection(
      [intro, alpha, notes, split, end],
      both,
      'One\n',
    ).document;
    expect(
      withText(
        [intro, alpha, table, notes, later, split, end],
        rewritten,
        both,
      ),
    ).toStrictEqual([
      rewritten[0],
      rewritten[1],
      table,
      later,
      rewritten[2],
      rewritten[3],
    ]);
    const inside = { start: 8, end: 18 };
    const joined = replaceSelection(noted, inside, 'X').document;
    expect(joined[1]).toStrictEqual({
      kind: 'paragraph',
      spans: [{ text: 'AlXHeadline' }],
    });
    expect(
      withText(
        [intro, alpha, table, notes, later, headline, end],
        joined,
        inside,
      ),
    ).toStrictEqual([intro, joined[1], table, later, end]);
    // An edit that rebuilds a block equal to the first one it replaced keeps the tables in order.
    const repeat = { kind: 'paragraph', spans: [{ text: 'Repeat' }] } as const;
    const remove = { kind: 'paragraph', spans: [{ text: 'Remove' }] } as const;
    const peat = { kind: 'paragraph', spans: [{ text: 'peat' }] } as const;
    const lines = { start: 0, end: 14 };
    const repeated = replaceSelection(
      [repeat, remove, peat, end],
      lines,
      'Re',
    ).document;
    expect(repeated).toStrictEqual([repeat, end]);
    expect(
      withText([repeat, table, remove, later, peat, end], repeated, lines),
    ).toStrictEqual([table, later, repeated[0], end]);
    // An indented list item after the selection keeps its kind and indent.
    const item = {
      kind: 'bulleted',
      spans: [{ text: 'Item' }],
      indent: 1,
    } as const;
    const listed: SemanticDocument = [intro, alpha, item];
    const display = displayOf(listed).text;
    const marker = display.indexOf('Item') - 12;
    expect(
      applyText(listed, `Intro\n${display.slice(12)}`, { selection }).document,
    ).toStrictEqual([intro, item]);
    expect(
      replaceSelection(listed, { start: 6, end: 12 + marker }, '').document,
    ).toStrictEqual([intro, item]);
    // Deleting the line break before Headline joins it to Alpha as Alpha's kind.
    expect(
      applyText(document, 'Intro\nAlphaHeadline\nEnd', {
        selection: { start: 11, end: 12 },
      }).document,
    ).toStrictEqual([
      intro,
      { kind: 'paragraph', spans: [{ text: 'AlphaHeadline' }] },
      end,
    ]);
  });

  it(
    'keeps long-paragraph undo history compact instead of retaining expanded character arrays',
    () => {
      expect.hasAssertions();
      // An isolated Node heap and explicit GC make this a retained-memory check, not a timing test.
      const source = new URL('../src/semantic-document.ts', import.meta.url)
        .href;
      const retained = Number(
        execFileSync(
          process.execPath,
          [
            '--expose-gc',
            '--input-type=module',
            '--eval',
            `
        import { applyText, historyOf, record } from ${JSON.stringify(source)};
        let history = historyOf([{ kind: 'paragraph', spans: [{ text: 'x'.repeat(100_000) }] }]);
        globalThis.gc();
        const before = process.memoryUsage().heapUsed;
        for (let i = 0; i < 100; i += 1) {
          const text = history.present[0].spans.map(({ text }) => text).join('') + ' word';
          history = record(history, applyText(history.present, text).document);
        }
        globalThis.gc();
        console.log(process.memoryUsage().heapUsed - before);
        if (history.past.length !== 100 || history.present[0].spans[0].text.length !== 100_500) {
          process.exitCode = 1;
        }
      `,
          ],
          { encoding: 'utf8', timeout: 20_000 },
        ),
      );
      // The strings need roughly 10 MiB; expanded arrays retained by the old cache need over 120 MiB.
      expect(retained).toBeLessThan(64 * 1024 * 1024);
    },
    // The child process may take up to its own 20 s limit on a busy CI runner.
    30_000,
  );

  it('edits beside a long run of text without rebuilding it', () => {
    expect.hasAssertions();
    // Rebuilding an edited block from one object per code unit cost about 100 ms per keystroke
    // in a 1,000,000-character paragraph. Reusing the untouched run is the deterministic sign
    // that an edit costs the block's runs, not its characters.
    const long = { text: 'x'.repeat(1_000_000) };
    const before: SemanticDocument = [
      { kind: 'paragraph', spans: [long, { text: 'tail', marks: ['bold'] }] },
    ];
    const end = 1_000_004;
    const typed = applyText(before, `${displayOf(before).text}s`, {
      selection: { start: end, end },
    }).document;
    expect(typed[0].spans[0]).toBe(long);
    expect(typed[0].spans[1]).toStrictEqual({ text: 'tails', marks: ['bold'] });
    const italic = toggleMark(
      typed,
      { start: 1_000_000, end: end + 1 },
      'italic',
    );
    expect(italic[0].spans).toStrictEqual([
      long,
      { text: 'tails', marks: ['bold', 'italic'] },
    ]);
    expect(italic[0].spans[0]).toBe(long);
    expect(marksAt(italic, { start: 1_000_000, end: end + 1 })).toStrictEqual([
      'bold',
      'italic',
    ]);
    expect(marksAt(italic, { start: 500_000, end: 500_000 })).toStrictEqual([]);
  });

  it('edits the selected occurrence of repeated characters without moving their marks', () => {
    expect.hasAssertions();
    const document: SemanticDocument = [
      {
        kind: 'paragraph',
        spans: [{ text: 'a', marks: ['bold'] }, { text: 'a' }],
      },
    ];
    expect(
      applyText(document, 'a', { selection: { start: 0, end: 1 } }).document[0]
        .spans,
    ).toStrictEqual([{ text: 'a' }]);
    expect(
      applyText(document, 'a', { selection: { start: 1, end: 1 } }).document[0]
        .spans,
    ).toStrictEqual([{ text: 'a' }]);
    expect(
      applyText(document, 'a', {
        selection: { start: 1, end: 1 },
        deletion: 'forward',
      }).document[0].spans,
    ).toStrictEqual([{ text: 'a', marks: ['bold'] }]);
    expect(
      applyText(document, 'aaa', { marks: [], selection: { start: 0, end: 0 } })
        .document[0].spans,
    ).toStrictEqual([
      { text: 'a' },
      { text: 'a', marks: ['bold'] },
      { text: 'a' },
    ]);
  });
  /* oxlint-enable vitest/max-expects */
});

// A regular expression result as Hermes can return it: positional captures without `groups`.
const nativeExec = RegExp.prototype.exec;
function withoutNamedGroups(this: RegExp, text: string) {
  const result = nativeExec.call(this, text);
  if (result !== null) {
    delete result.groups;
  }
  return result;
}

describe('entering Draft recipients', () => {
  /* oxlint-disable vitest/max-expects -- One journey proves recipient entry end to end. */
  const draft: Draft = {
    id: 'draft',
    connection: alex.id,
    from: alex.address,
    to: [],
    cc: [],
    bcc: [],
    subject: '',
    body: emptyDocument,
    updatedAt: 0,
  };

  it('accepts names and addresses, keeps invalid text, and never adds an address twice', () => {
    expect.hasAssertions();
    const named = addRecipients(draft, {
      field: 'to',
      text: '"Chen, Maya" <maya@example.com>, oliver@example.com; partial',
    });
    expect(named.draft.to).toStrictEqual([
      { name: 'Chen, Maya', address: 'maya@example.com' },
      { address: 'oliver@example.com' },
    ]);
    expect(named.text).toBe('partial');
    // The entry still being typed is part of the Draft, so it is saved with every edit.
    expect(named.draft.entries).toStrictEqual({ to: 'partial' });
    expect(named.notice).toBeUndefined();

    const invalid = addRecipients(named.draft, {
      field: 'cc',
      text: 'not an address',
      all: true,
    });
    expect(invalid.notice).toBe('invalid');
    expect(invalid.text).toBe('not an address');
    expect(invalid.draft.cc).toStrictEqual([]);
    expect(invalid.draft.entries).toStrictEqual({
      to: 'partial',
      cc: 'not an address',
    });

    const duplicate = addRecipients(named.draft, {
      field: 'bcc',
      text: 'MAYA@example.com',
      all: true,
    });
    expect(duplicate.notice).toBe('duplicate');
    expect(duplicate.text).toBe('');
    expect(duplicate.draft.bcc).toStrictEqual([]);
  });

  it('suggests recent correspondents for the entry and accepts one in its place', () => {
    expect.hasAssertions();
    // Newest first, as the Inbox lists them.
    const correspondents = [
      { sender: 'Ana Kovač', address: 'ana.kovac@example.com' },
      { sender: 'me@example.com', address: 'me@example.com' },
      { sender: 'andrea@example.com', address: 'andrea@example.com' },
      { sender: 'Old Name', address: 'ANA.KOVAC@example.com' },
      { sender: 'Oliver Anders', address: 'oliver@example.com' },
      { sender: 'Maya Chen', address: 'maya@example.com' },
      { sender: 'Broken', address: 'not an address' },
    ];
    const typing = (text: string, typed = draft) =>
      addRecipients(typed, { field: 'cc', text }).draft;
    const suggested = (typed: Draft, limit?: number) =>
      recipientSuggestions(typed, 'cc', {
        correspondents,
        excluded: ['ME@example.com'],
        limit,
      });

    // A name, a word of it or the address may start with the entry; each address appears once,
    // under its newest name, and the Draft's own address never appears.
    expect(suggested(typing('an'))).toStrictEqual([
      { name: 'Ana Kovač', address: 'ana.kovac@example.com' },
      { address: 'andrea@example.com' },
      { name: 'Oliver Anders', address: 'oliver@example.com' },
    ]);
    expect(suggested(typing('ana k'))).toStrictEqual([
      { name: 'Ana Kovač', address: 'ana.kovac@example.com' },
    ]);
    expect(suggested(typing('an'), 1)).toHaveLength(1);
    expect(suggested(typing(''))).toStrictEqual([]);
    // Invalid addresses and the Draft's own address are never suggested.
    expect(suggested(typing('bro'))).toStrictEqual([]);
    expect(suggested(typing('me'))).toStrictEqual([]);
    // Only the unfinished entry is matched, and recipients already added are not suggested.
    const withMaya = typing('maya@example.com, an');
    expect(withMaya.cc).toStrictEqual([{ address: 'maya@example.com' }]);
    expect(suggested(typing('ma', withMaya))).toStrictEqual([]);

    // Accepting replaces the unfinished entry; invalid text before it stays for correction.
    const accepted = acceptRecipient(typing('nope, an'), 'cc', {
      name: 'Ana Kovač',
      address: 'ana.kovac@example.com',
    });
    expect(accepted.cc).toStrictEqual([
      { name: 'Ana Kovač', address: 'ana.kovac@example.com' },
    ]);
    expect(accepted.entries).toStrictEqual({ cc: 'nope' });
    expect(
      acceptRecipient(typing('an'), 'cc', { address: 'andrea@example.com' })
        .entries,
    ).toBeUndefined();
    // An address the Draft gained meanwhile is not added twice.
    expect(
      acceptRecipient(typing('ma', withMaya), 'to', {
        address: 'MAYA@example.com',
      }).to,
    ).toStrictEqual([]);
  });

  it('opens the Slash Command Menu at a block start and applies a block as one edit', () => {
    expect.hasAssertions();
    const block = (kind: BlockKind, text: string) => ({
      kind,
      spans: [{ text }].filter((span) => span.text !== ''),
    });
    const body: SemanticDocument = [
      block('paragraph', 'Hi'),
      block('paragraph', '  /he'),
    ];
    const at = (document: SemanticDocument, caret: number) =>
      slashQuery(document, { start: caret, end: caret });

    // A / first in its block, after any whitespace, and the text after it up to the caret.
    expect(at(body, 8)).toStrictEqual({ start: 5, end: 8, text: 'he' });
    expect(at([block('bulleted', '/')], 3)).toStrictEqual({
      start: 2,
      end: 3,
      text: '',
    });
    // Never after other text, in code or across a selection.
    expect(at([block('paragraph', 'a /he')], 5)).toBeUndefined();
    expect(at([block('code', '/usr')], 4)).toBeUndefined();
    expect(
      at([{ kind: 'paragraph', spans: [{ text: '/he', marks: ['code'] }] }], 3),
    ).toBeUndefined();
    expect(slashQuery(body, { start: 5, end: 8 })).toBeUndefined();

    // Typing filters the Basic Blocks, then the Insert commands, by the title or a word of it,
    // ignoring case.
    const titles: Record<SlashCommand, string> = {
      paragraph: 'Text',
      heading1: 'Heading 1',
      heading2: 'Heading 2',
      heading3: 'Heading 3',
      bulleted: 'Bulleted List',
      numbered: 'Numbered List',
      quote: 'Quote',
      code: 'Code Block',
      attachFile: 'Attach File…',
      insertImage: 'Insert Image…',
      generate: 'Generate a Draft…',
      rewrite: 'Rewrite',
      reply: 'Suggest Reply',
      proofread: 'Proofread',
      paragraphs: 'Break into Paragraphs',
      translate: 'Translate to…',
      expand: 'Expand Text',
      shorten: 'Shorten Text',
      friendly: 'Make More Friendly',
      neutral: 'Make More Neutral',
    };
    const titleOf = (command: SlashCommand) => titles[command];
    expect(slashCommands('', titleOf)).toHaveLength(10);
    expect(slashCommands('', titleOf).slice(-2)).toStrictEqual([
      'attachFile',
      'insertImage',
    ]);
    expect(slashCommands('He', titleOf)).toStrictEqual([
      'heading1',
      'heading2',
      'heading3',
    ]);
    expect(slashCommands('list', titleOf)).toStrictEqual([
      'bulleted',
      'numbered',
    ]);
    expect(slashCommands('heading 2', titleOf)).toStrictEqual(['heading2']);
    expect(slashCommands('i', titleOf)).toStrictEqual(['insertImage']);
    expect(slashCommands('file', titleOf)).toStrictEqual(['attachFile']);
    expect(slashCommands('x', titleOf)).toStrictEqual([]);
    // The writing tools that apply follow Insert and filter the same way.
    const offered = { assistance: true, translation: true, reply: false };
    const tools = slashTools(body, { start: 5, end: 8 }, offered);
    expect(slashCommands('', titleOf, tools).slice(10)).toStrictEqual([
      'generate',
      'rewrite',
      'proofread',
      'paragraphs',
      'translate',
      'expand',
      'shorten',
      'friendly',
      'neutral',
    ]);
    expect(slashCommands('more', titleOf, tools)).toStrictEqual([
      'friendly',
      'neutral',
    ]);
    expect(slashCommands('re', titleOf, ['reply'])).toStrictEqual(['reply']);
    // Without authored text besides the query only Generate a Draft and Suggest Reply apply.
    expect(
      slashTools(
        [block('paragraph', ' /'), block('paragraph', '')],
        { start: 1, end: 2 },
        { ...offered, reply: true },
      ),
    ).toStrictEqual(['generate', 'reply']);
    // Without Mail Assistance's model only Translate applies, while the body without the query fits
    // its limit.
    const translation = { assistance: false, translation: true, reply: true };
    const atLength = (length: number) =>
      slashTools(
        [block('paragraph', 'a'.repeat(length)), block('paragraph', '/tra')],
        { start: length + 1, end: length + 5 },
        translation,
      );
    expect(atLength(translationInputLimit - 1)).toStrictEqual(['translate']);
    expect(atLength(translationInputLimit)).toStrictEqual([]);
    expect(
      slashTools(
        body,
        { start: 5, end: 8 },
        { ...offered, translation: false },
      ),
    ).not.toContain('translate');

    // Applying removes the query and sets the caret's block; its kind already set stays.
    const query = { start: 5, end: 8, text: 'he' };
    expect(applySlashBlock(body, query, 'heading2')).toStrictEqual({
      document: [block('paragraph', 'Hi'), block('heading2', '  ')],
      selection: { start: 5, end: 5 },
    });
    expect(
      applySlashBlock(
        [block('heading2', '/')],
        { start: 0, end: 1, text: '' },
        'heading2',
      ).document,
    ).toStrictEqual([block('heading2', '')]);
  });

  it('turns @ in an otherwise empty body into a new To recipient and a greeting', () => {
    expect.hasAssertions();
    const paragraph = (text: string) => ({
      kind: 'paragraph' as const,
      spans: [{ text }].filter((span) => span.text !== ''),
    });
    const lines = (
      first: string,
      ...rest: readonly string[]
    ): SemanticDocument => [paragraph(first), ...rest.map(paragraph)];
    const at = (body: SemanticDocument, caret: number) =>
      bodyRecipientQuery(body, { start: caret, end: caret });

    // An @ at a paragraph start or after whitespace starts a query up to the caret.
    expect(at(lines('@'), 1)).toStrictEqual({ start: 0, end: 1, text: '' });
    expect(at(lines('', '  @an'), 6)).toStrictEqual({
      start: 3,
      end: 6,
      text: 'an',
    });
    expect(at(lines('Hi @an'), 6)).toStrictEqual({
      start: 3,
      end: 6,
      text: 'an',
    });
    // Never inside an address or a word, after whitespace, or in code.
    expect(at(lines('ana@ex'), 6)).toBeUndefined();
    expect(at(lines('@an a'), 5)).toBeUndefined();
    // A typed address keeps the query.
    expect(at(lines('@a@b'), 4)).toStrictEqual({
      start: 0,
      end: 4,
      text: 'a@b',
    });
    expect(at([{ kind: 'code', spans: [{ text: '@an' }] }], 3)).toBeUndefined();
    expect(
      at([{ kind: 'paragraph', spans: [{ text: '@an', marks: ['code'] }] }], 3),
    ).toBeUndefined();
    expect(
      bodyRecipientQuery(lines('@an'), { start: 0, end: 3 }),
    ).toBeUndefined();

    // Only the query and whitespace make the body empty; text or an image does not.
    const query = { start: 3, end: 6, text: 'an' };
    expect(onlyQueryIn(lines(' ', '  @an', ''), query)).toBe(true);
    expect(onlyQueryIn(lines('Hi @an'), query)).toBe(false);
    expect(
      onlyQueryIn(
        [
          {
            kind: 'paragraph',
            spans: [
              {
                text: '\uFFFC',
                image: {
                  id: 'image0001',
                  name: 'a.png',
                  type: '',
                  state: 'importing',
                },
              },
              { text: ' @an' },
            ],
          },
        ],
        query,
      ),
    ).toBe(false);

    // A table is content too.
    const table = {
      kind: 'table',
      rows: [[{ blocks: lines('Schedule') }]],
    } as const;
    expect(onlyQueryIn([table, ...lines('@an')], query)).toBe(false);

    const withTomas = { ...draft, to: [{ address: 'tomas@example.com' }] };

    // The greeting uses a recorded given name, else the display name; never the address.
    const anna = { name: 'Anna Svobodová', address: 'anna@example.com' };
    const contacts = [
      { address: 'other@example.com', given: 'Other' },
      { address: 'ANNA@example.com', given: 'Anna' },
    ];
    expect(greetingName(anna, contacts)).toBe('Anna');
    expect(greetingName(anna, [])).toBe('Anna Svobodová');
    expect(greetingName({ address: 'anna@example.com' }, [])).toBeUndefined();

    // Choosing replaces only the query with the greeting, an empty paragraph and the caret,
    // and adds the person to To once.
    const typed = { ...withTomas, body: lines('', '@an') };
    const choice = {
      query: { start: 1, end: 4, text: 'an' },
      recipient: anna,
      greeting: 'Hi Anna,',
      name: 'Anna',
    };
    const added = addBodyRecipient(typed, choice);
    expect(added.draft.body).toStrictEqual(lines('', 'Hi Anna,', '', ''));
    expect(added.selection).toStrictEqual({ start: 11, end: 11 });
    expect(added.draft.to).toStrictEqual([
      { address: 'tomas@example.com' },
      anna,
    ]);
    expect(
      addBodyRecipient(
        { ...typed, cc: [{ address: 'ANNA@example.com' }] },
        choice,
      ).draft.to,
    ).toStrictEqual([{ address: 'tomas@example.com' }]);
    // After a table, the query is written text, so it becomes the name.
    expect(
      addBodyRecipient({ ...typed, body: [table, ...lines('', '@an')] }, choice)
        .draft.body,
    ).toStrictEqual([table, ...lines('', 'Anna')]);
  });

  it('puts only the name in written text and lists people already on the Draft with their role', () => {
    expect.hasAssertions();
    const anna = { name: 'Anna Svobodová', address: 'anna@example.com' };
    const tomas = { name: 'Tomáš Dvořák', address: 'tomas@example.com' };
    const lena = { address: 'lena@example.com' };
    const onDraft = { ...draft, to: [tomas], cc: [lena] };

    // People already on the Draft follow the recent correspondents, once each, with their role;
    // the To field's suggestions still leave them out.
    const correspondents = [
      { sender: 'Anna Svobodová', address: 'anna@example.com' },
      { sender: 'Tomáš Dvořák', address: 'TOMAS@example.com' },
      { sender: 'Me', address: 'me@example.com' },
    ];
    const sections = (text: string, contacts = correspondents.slice(0, 0)) =>
      bodySuggestionSections(
        onDraft,
        { start: 0, end: text.length + 1, text },
        { correspondents, contacts, excluded: ['me@example.com'] },
      );
    expect(sections('')).toStrictEqual({
      query: { start: 0, end: 1, text: '' },
      recent: [anna, tomas, lena],
      contacts: [],
    });
    expect(recipientRole(onDraft, 'tomas@EXAMPLE.com')).toBe('to');
    expect(recipientRole(onDraft, 'lena@example.com')).toBe('cc');
    expect(recipientRole(onDraft, 'anna@example.com')).toBeUndefined();
    // Contacts never repeat a recent row, and find a person on the Draft by their Contacts name.
    expect(
      sections('l', [
        { sender: 'Lena Fischer', address: 'lena@example.com' },
        { sender: 'Lukas', address: 'lukas@example.com' },
      ]),
    ).toStrictEqual({
      query: { start: 0, end: 2, text: 'l' },
      recent: [lena],
      contacts: [{ name: 'Lukas', address: 'lukas@example.com' }],
    });
    expect(
      sections('fi', [{ sender: 'Lena Fischer', address: 'lena@example.com' }]),
    ).toStrictEqual({
      query: { start: 0, end: 3, text: 'fi' },
      recent: [],
      contacts: [{ name: 'Lena Fischer', address: 'lena@example.com' }],
    });
    // A Mail Profile address already on the Draft, such as a self-Bcc, is listed with its role.
    expect(
      bodySuggestionSections(
        { ...onDraft, bcc: [{ address: 'me@example.com' }] },
        { start: 0, end: 3, text: 'me' },
        { correspondents, contacts: [], excluded: ['me@example.com'] },
      ).recent,
    ).toStrictEqual([{ name: 'Me', address: 'me@example.com' }]);
    // People on the Draft follow other recent people even when they sent the newest message, once
    // each, under their newest name from their mail, else the Draft's, and match by any of them.
    const ana = { name: 'Ana Kovač', address: 'kovac@example.com' };
    const named = (text: string, sender: string) =>
      bodySuggestionSections(
        {
          ...draft,
          to: [ana],
          cc: [{ name: 'Bob', address: 'KOVAC@example.com' }],
        },
        { start: 0, end: text.length + 1, text },
        {
          correspondents: [
            { sender: '', address: 'KOVAC@example.com' },
            { sender, address: 'kovac@example.com' },
            { sender: anna.name, address: anna.address },
          ],
          contacts: [],
        },
      ).recent;
    const bob = { name: 'Bob Kovač', address: ana.address };
    expect(named('', '')).toStrictEqual([anna, ana]);
    expect(named('', bob.name)).toStrictEqual([anna, bob]);
    expect(named('an', bob.name)).toStrictEqual([anna, bob]);
    expect(named('bob', bob.name)).toStrictEqual([bob]);
    expect(named('bob', '')).toStrictEqual([ana]);
    expect(
      bodySuggestionSections(
        { ...draft, to: [ana], cc: [ana] },
        { start: 0, end: 1, text: '' },
        { correspondents: [], contacts: [] },
      ).recent,
    ).toStrictEqual([ana]);
    expect(
      recipientSuggestions({ ...onDraft, entries: { to: 't' } }, 'to', {
        correspondents,
      }),
    ).toStrictEqual([]);

    // In written text only the query is replaced, by the name, keeping marks, other text and
    // images; a new person goes to To once.
    const image = {
      text: '\uFFFC',
      image: { id: 'image0001', name: 'a.png', type: '', state: 'importing' },
    } as const;
    const written: Draft = {
      ...onDraft,
      body: [
        { kind: 'paragraph' as const, spans: [{ text: 'Hi Tomáš,' }] },
        {
          kind: 'paragraph' as const,
          spans: [
            image,
            { text: ' I’ll ask @an', marks: ['bold' as const] },
            { text: ' today' },
          ],
        },
      ],
    };
    const query = { start: 21, end: 24, text: 'an' };
    const added = addBodyRecipient(written, {
      query,
      recipient: anna,
      greeting: 'Hi Anna,',
      name: 'Anna',
    });
    expect(added.draft.body).toStrictEqual([
      written.body[0],
      {
        kind: 'paragraph',
        spans: [
          image,
          { text: ' I’ll ask Anna', marks: ['bold'] },
          { text: ' today' },
        ],
      },
    ]);
    expect(added.selection).toStrictEqual({ start: 25, end: 25 });
    expect(added.draft.to).toStrictEqual([tomas, anna]);
    expect(added.draft.cc).toStrictEqual([lena]);

    // A person already on the Draft keeps their role and is not added again, in written text and
    // in an otherwise empty body, which still gets the greeting.
    const again = addBodyRecipient(written, {
      query,
      recipient: lena,
      greeting: 'Hi,',
      name: 'lena@example.com',
    });
    expect(again.draft.to).toStrictEqual([tomas]);
    expect(again.draft.cc).toStrictEqual([lena]);
    const empty = addBodyRecipient(
      { ...onDraft, body: [{ kind: 'paragraph', spans: [{ text: '@to' }] }] },
      {
        query: { start: 0, end: 3, text: 'to' },
        recipient: tomas,
        greeting: 'Hi Tomáš,',
        name: 'Tomáš',
      },
    );
    expect(empty.draft.body).toStrictEqual([
      { kind: 'paragraph', spans: [{ text: 'Hi Tomáš,' }] },
      { kind: 'paragraph', spans: [] },
      { kind: 'paragraph', spans: [] },
    ]);
    expect(empty.draft.to).toStrictEqual([tomas]);
  });

  it('summarizes recipients by their To, Cc and Bcc roles', () => {
    expect.hasAssertions();
    expect(recipientSummary(english, draft)).toBe('No recipients');
    expect(
      recipientSummary(english, {
        ...draft,
        bcc: [{ name: 'Maya Chen', address: 'maya@example.com' }],
      }),
    ).toBe('Bcc Maya Chen');
    expect(
      recipientSummary(english, {
        ...draft,
        to: [
          { name: 'Oliver', address: 'oliver@example.com' },
          { address: 'alex@example.invalid' },
        ],
        cc: [{ name: 'Maya Chen', address: 'maya@example.com' }],
        bcc: [{ address: 'private@example.invalid' }],
      }),
    ).toBe(
      'To Oliver, alex@example.invalid · Cc Maya Chen · Bcc private@example.invalid',
    );
    // A row shows one line: the summary stops reading recipients once that line is full.
    let reads = 0;
    const many = Array.from({ length: 10_000 }, (_, index) => ({
      get address() {
        reads += 1;
        return `person-${index}@example.invalid`;
      },
    }));
    const summary = recipientSummary(english, { ...draft, to: many }, 40);
    expect(summary).toBe('To person-0@example.invalid, person-1@ex');
    expect(reads).toBe(2);
    // A shortened row cannot mistake a surrogate cut for an exact-length summary.
    expect(
      draftSummary(english, {
        ...draft,
        to: [
          { name: `${'x'.repeat(297)}😀tail`, address: 'a@example.invalid' },
        ],
      }),
    ).toMatchObject({
      recipients: `To ${'x'.repeat(297)}`,
      shortened: true,
    });
    expect(
      draftSummary(english, {
        ...draft,
        to: [{ name: 'x'.repeat(297), address: 'a@example.invalid' }],
      }),
    ).toMatchObject({
      recipients: `To ${'x'.repeat(297)}`,
      shortened: false,
    });
  });

  it('uses complete translated recipient groups in visible and accessible Draft summaries', () => {
    expect.hasAssertions();
    const settings = {
      preference: null,
      language: 'en',
      locale: 'en-US',
      timeZone: 'UTC',
    };
    const { i18n } = createLocalization(settings, {
      getSettings: async () => settings,
      setLanguage: async () => settings,
    });
    i18n.addResourceBundle(
      'en',
      'translation',
      {
        drafts: {
          recipientGroups: {
            to: '{{recipients}} (To)',
            cc: '{{recipients}} (Cc)',
            bcc: '{{recipients}} (Bcc)',
          },
        },
      },
      true,
      true,
    );
    const translated = i18n.getFixedT('en');
    const addressed = {
      ...draft,
      to: [{ name: 'Oliver', address: 'oliver@example.invalid' }],
      cc: [{ address: 'maya@example.invalid' }],
      bcc: [{ name: 'Private', address: 'private@example.invalid' }],
    };
    const recipients =
      'Oliver (To) · maya@example.invalid (Cc) · Private (Bcc)';
    expect(recipientSummary(translated, addressed)).toBe(recipients);
    expect(draftSummary(translated, addressed).recipients).toBe(recipients);
    expect(recipientSummary(translated, { ...draft, bcc: addressed.bcc })).toBe(
      'Private (Bcc)',
    );
  });

  it('decides emptiness from the first non-whitespace character without joining the body', () => {
    expect.hasAssertions();
    const reads: string[] = [];
    const span = (text: string) => ({
      get text() {
        reads.push(text);
        return text;
      },
    });
    const body: SemanticDocument = [
      { kind: 'paragraph', spans: [span('  ')] },
      { kind: 'paragraph', spans: [span('Kept'), span('unread')] },
      { kind: 'paragraph', spans: [span('unread')] },
    ];
    expect(isEmptyDraft({ ...draft, body })).toBe(false);
    expect(reads).toStrictEqual(['  ', 'Kept']);
    expect(
      isEmptyDraft({
        ...draft,
        subject: ' \n',
        body: [{ kind: 'quote', spans: [span(' ')] }],
      }),
    ).toBe(true);
    // trim() treats BOM/ZWNBSP as whitespace, but preserves a zero-width space.
    for (const text of ['\uFEFF', '\u00A0\u2028\u2029', '\u200B']) {
      expect(isEmptyDraft({ ...draft, subject: text })).toBe(
        text.trim() === '',
      );
      expect(
        isEmptyDraft({
          ...draft,
          body: [{ kind: 'code', spans: [span(text)] }],
        }),
      ).toBe(text.trim() === '');
    }
  });

  it('treats a Draft holding only a signature as empty', () => {
    expect.hasAssertions();
    expect(
      isEmptyDraft({ ...draft, signature: typed(emptyDocument, 'Alex') }),
    ).toBe(true);
  });

  it("follows the From identity's signature until the person edits it", () => {
    expect.hasAssertions();
    const home = {
      id: 'home',
      address: 'alex@example.invalid',
      signature: typed(emptyDocument, 'Alex'),
    };
    const work = {
      id: 'work',
      address: 'alex@work.invalid',
      signature: typed(emptyDocument, 'Alex, Example Ltd'),
    };
    const unsigned = { id: 'bare', address: 'bare@example.invalid' };
    const unreadable = {
      id: 'locked',
      address: 'locked@example.invalid',
      signatureUnreadable: true as const,
    };
    const started = withIdentitySignature(draft, home);
    expect(started.signature).toStrictEqual(home.signature);

    // An unedited signature follows From without asking, and goes for an identity without one.
    // Choosing the current sender again changes nothing, even after Settings changed its signature.
    const again = {
      id: draft.connection,
      address: draft.from,
      signature: typed(emptyDocument, 'Alex N.'),
    };
    expect(withSignedSender(started, again)).toBe(started);
    // Changing the sender alone leaves the signature to withSignedSender.
    expect(withSender(started, work).signature).toStrictEqual(home.signature);
    const swapped = withSignedSender(started, work);
    expect(swapped).toMatchObject({
      from: work.address,
      signature: work.signature,
    });
    expect(swapped.signatureEdit).toBe('unedited');
    expect(signatureChoice(started, work)).toBeUndefined();
    expect(withSignedSender(started, unsigned)).not.toHaveProperty('signature');
    expect(withSignedSender(started, unreadable)).not.toHaveProperty(
      'signature',
    );

    // An edited signature stays, and the change offers replacing or removing it.
    const edited = withEditedSignature(started, typed(emptyDocument, 'Al'))!;
    expect(edited.signatureEdit).toBe('edited');
    expect(withSignedSender(edited, work)).toMatchObject({
      from: work.address,
      signature: edited.signature,
      signatureEdit: 'edited',
    });
    expect(signatureChoice(edited, work)).toBe('replace');
    expect(signatureChoice(edited, {})).toBe('remove');
    // Nothing is offered when the identity's signature cannot be read or is the edited one.
    expect(signatureChoice(edited, unreadable)).toBeUndefined();
    expect(
      signatureChoice(edited, { signature: typed(emptyDocument, 'Al') }),
    ).toBeUndefined();
    // Nor when the identity's signature differs only in how its text is split into spans, or in
    // indentation that only a list item keeps.
    expect(
      signatureChoice(edited, {
        signature: [
          {
            kind: 'paragraph',
            indent: 1,
            spans: [{ text: 'A' }, { text: 'l' }],
          },
        ],
      }),
    ).toBeUndefined();
    // Or in the order of the same marks.
    const bold = withEditedSignature(started, [
      {
        kind: 'paragraph',
        spans: [{ text: 'Al', marks: ['bold', 'italic'] }],
      },
    ])!;
    expect(
      signatureChoice(bold, {
        signature: [
          {
            kind: 'paragraph',
            spans: [{ text: 'Al', marks: ['italic', 'bold'] }],
          },
        ],
      }),
    ).toBeUndefined();
    // Replace Signature puts in the identity's signature, unedited again.
    const replaced = withIdentitySignature(
      withSignedSender(edited, work),
      work,
    );
    expect(replaced.signature).toStrictEqual(work.signature);
    expect(replaced.signatureEdit).toBe('unedited');

    // A Draft without its edit state, as a client predating it saves one, counts as edited: From
    // changes keep its signature and offer the identity's.
    const { signatureEdit: _, ...unknown } = swapped;
    expect(withSignedSender(unknown, home)).toMatchObject({
      from: home.address,
      signature: work.signature,
    });
    expect(signatureChoice(unknown, home)).toBe('replace');

    // Deleting all its text removes the signature and counts as an edit.
    const deleted = withEditedSignature(started, [
      { kind: 'paragraph', spans: [{ text: ' ' }] },
      { kind: 'paragraph', spans: [] },
    ])!;
    expect(deleted).not.toHaveProperty('signature');
    expect(deleted.signatureEdit).toBe('edited');
    expect(signatureChoice(deleted, work)).toBe('replace');
    expect(signatureChoice(deleted, {})).toBeUndefined();

    // Keep Edited Signature: later From changes keep it without asking, even after more edits.
    const kept = withEditedSignature(
      keepSignature(edited),
      typed(emptyDocument, 'A'),
    )!;
    // An edit a signature cannot hold is refused and changes nothing.
    expect(
      withEditedSignature(edited, [
        { kind: 'paragraph', spans: [{ text: ' \n' }] },
      ]),
    ).toBeUndefined();
    // A signature cannot hold an Inline Image: that edit is refused.
    expect(
      withEditedSignature(edited, [
        {
          kind: 'paragraph',
          spans: [
            {
              text: '\uFFFC',
              image: {
                id: 'logo0001',
                name: 'logo.png',
                type: 'image/png',
                state: 'importing',
              },
            },
          ],
        },
      ]),
    ).toBeUndefined();
    expect(kept.signatureEdit).toBe('kept');
    expect(withSignedSender(kept, unsigned).signature).toStrictEqual(
      kept.signature,
    );
    expect(signatureChoice(kept, {})).toBeUndefined();
    // Keeping applies only to an edited signature.
    expect(keepSignature(started)).toBe(started);
  });

  it('parses named recipients when regular expression results carry no named groups, as on Hermes', () => {
    expect.hasAssertions();
    const spy = vi
      .spyOn(RegExp.prototype, 'exec')
      .mockImplementation(withoutNamedGroups);
    const added = addRecipients(draft, {
      field: 'to',
      text: 'Maya Chen <maya@example.com>, "Park, Oliver" <oliver@example.com>',
      all: true,
    });
    spy.mockRestore();
    expect(added.draft.to).toStrictEqual([
      { name: 'Maya Chen', address: 'maya@example.com' },
      { name: 'Park, Oliver', address: 'oliver@example.com' },
    ]);
    expect(added.notice).toBeUndefined();
  });
  /* oxlint-enable vitest/max-expects */

  it('reads a mailto link’s recipients, subject and body, and nothing else', () => {
    expect.hasAssertions();
    const paragraph = (text: string) => ({
      kind: 'paragraph' as const,
      spans: [{ text }],
    });
    const signed: Draft = { ...draft, signature: [paragraph('Alex')] };
    const filled = withMailLink(
      signed,
      'MAILTO:maya@example.com,bad%FF@example.com,%22Park%2C%20Oliver%22%20%3Coliver@example.com%3E,not%20an%20address' +
        '?CC=ana@example.com&cc=MAYA@example.com&bcc=sam@example.com' +
        '&subject=Q4%20plan%0D%0Adraft+v2%E2%80%A8=final&body=Hi%2C%0D%0A%0D%0Asee%20you%20%EF%BF%BC' +
        '&from=boss@example.com&in-reply-to=%3Cid@example.com%3E&x=%E0%A4%A&to=%ZZ',
    );
    expect(filled).toStrictEqual({
      ...signed,
      to: [
        { address: 'maya@example.com' },
        { name: 'Park, Oliver', address: 'oliver@example.com' },
      ],
      cc: [{ address: 'ana@example.com' }],
      bcc: [{ address: 'sam@example.com' }],
      // Invalid text stays for correction, as typed text does.
      entries: { to: 'not an address' },
      subject: 'Q4 plan draft+v2 =final',
      body: [
        paragraph('Hi,'),
        { kind: 'paragraph', spans: [] },
        paragraph('see you '),
      ],
    });
    expect(withMailLink(draft, 'mailto:')).toStrictEqual(draft);
    expect(withMailLink(draft, 'https://example.com')).toBeUndefined();
  });
});

describe('storing Drafts', () => {
  /* oxlint-disable vitest/max-expects -- Each journey proves one storage path end to end. */
  it('preserves unfinished recipients across concurrent saves and refuses empty-only disposal', async () => {
    expect.hasAssertions();
    const session = account(connected('account-a'));
    const storage = createSyntheticDrafts(session.productAccount);
    const first = createDrafts(storage.native, session.registration);
    await first.load();
    const id = await first.create(alex);
    const second = createDrafts(storage.native, session.registration);
    await second.load();
    // A document written before entries existed still opens with no pending text.
    const before = present(draftOf(second.getSnapshot(), id), 'legacy Draft');
    expect(before.entries).toBeUndefined();

    storage.hold();
    const initialEntry = addRecipients(before, {
      field: 'to',
      text: 'm',
    }).draft;
    const initialSave = first.update(initialEntry, before);
    const latestEntry = addRecipients(initialEntry, {
      field: 'to',
      text: 'maya@exa',
    }).draft;
    const latestSave = first.update(latestEntry, initialEntry);
    storage.release();
    await Promise.all([initialSave, latestSave]);

    // An older storage writer's entry must preserve both independently authored versions.
    const otherEntry = addRecipients(before, {
      field: 'cc',
      text: 'oliv',
    }).draft;
    await second.update(otherEntry, before);
    const reopened = createDrafts(storage.native, session.registration);
    await reopened.load();
    expect(ready(reopened.getSnapshot()).drafts).toStrictEqual(
      expect.arrayContaining([
        expect.objectContaining({ id, entries: { to: 'maya@exa' } }),
        expect.objectContaining({ conflict: true, entries: { cc: 'oliv' } }),
      ]),
    );
    await expect(
      reopened.discard(before.id, { onlyIfEmpty: true }),
    ).resolves.toBe(true);
    expect(draftOf(reopened.getSnapshot(), id)?.entries).toStrictEqual({
      to: 'maya@exa',
    });

    // The shared store also preserves entries from two stale editors in one process.
    const current = present(
      draftOf(reopened.getSnapshot(), id),
      'current Draft',
    );
    await reopened.update(
      addRecipients(current, { field: 'to', text: 'maya@exam' }).draft,
      current,
    );
    // The stale editor's version becomes a copy it is told about, so it keeps editing its own.
    const moved: string[] = [];
    const saving = reopened.update(
      addRecipients(current, { field: 'to', text: 'maya@examp' }).draft,
      current,
      (copy) => {
        moved.push(copy);
      },
    );
    expect(moved).toStrictEqual([`${id}-conflict-1`]);
    await saving;
    const final = createDrafts(storage.native, session.registration);
    await final.load();
    expect(ready(final.getSnapshot()).drafts).toStrictEqual(
      expect.arrayContaining([
        expect.objectContaining({ id, entries: { to: 'maya@exam' } }),
        expect.objectContaining({
          id: `${id}-conflict-1`,
          entries: { to: 'maya@examp' },
          conflict: true,
        }),
      ]),
    );
  });

  it('saves every edit in order, reopens the same Draft, and keeps unsaved edits through a failure', async () => {
    expect.hasAssertions();
    const session = account(connected('account-a'));
    const storage = createSyntheticDrafts(session.productAccount);
    const drafts = createDrafts(storage.native, session.registration);
    await drafts.load();
    const id = await drafts.create(alex);
    const created = present(draftOf(drafts.getSnapshot(), id), 'the new Draft');

    // Edits made while a save is in flight are saved after it, never dropped.
    storage.hold();
    const first = drafts.update({ ...created, subject: 'Studio' });
    const second = drafts.update({
      ...created,
      subject: 'Studio review',
      body: typed(emptyDocument, 'Notes'),
    });
    expect(ready(drafts.getSnapshot()).save).toBe('saving');
    storage.release();
    await Promise.all([first, second]);
    expect(ready(drafts.getSnapshot()).save).toBe('saved');

    // A failed save keeps the edit in memory and reports it; the next save stores it.
    storage.failNextCommit('unavailable');
    const failed = await drafts.update({
      ...created,
      subject: 'Studio review on Thursday',
      body: typed(emptyDocument, 'Notes'),
    });
    expect(failed).toBe(false);
    expect(ready(drafts.getSnapshot()).save).toBe('failed');
    expect(draftOf(drafts.getSnapshot(), id)?.subject).toBe(
      'Studio review on Thursday',
    );
    await expect(drafts.save()).resolves.toBe(true);

    // A link destination outside the safe schemes is never stored; a safe one is.
    const linked = (link: string): SemanticDocument => [
      {
        kind: 'paragraph',
        spans: [
          {
            text: 'Notes',
            link,
            color: '#1f6feb',
            background: '#fff8c5',
            font: '"Helvetica Neue", Arial',
            size: 13.5,
          },
        ],
        align: 'center',
      },
    ];
    await expect(
      drafts.update({
        ...created,
        subject: 'Studio review on Thursday',
        body: linked('data:text/html,notes'),
      }),
    ).resolves.toBe(false);
    await expect(
      drafts.update({
        ...created,
        subject: 'Studio review on Thursday',
        body: linked('https://example.invalid/notes'),
      }),
    ).resolves.toBe(true);
    // Nor is an alignment the document does not define.
    await expect(
      drafts.update({
        ...created,
        subject: 'Studio review on Thursday',
        body: [
          {
            kind: 'paragraph',
            spans: [{ text: 'Notes' }],
            // @ts-expect-error -- not an alignment the document defines
            align: 'middle',
          },
        ],
      }),
    ).resolves.toBe(false);
    // Nor is a color or background outside lowercase hexadecimal red, green and blue, a font
    // family outside a CSS family list or a size that is not a positive number of pixels.
    for (const paint of [
      { color: 'blue' },
      { background: 'yellow' },
      { font: 'Arial;color:red' },
      { size: -1 },
    ]) {
      await expect(
        drafts.update({
          ...created,
          subject: 'Studio review on Thursday',
          body: [{ kind: 'paragraph', spans: [{ text: 'Notes', ...paint }] }],
        }),
      ).resolves.toBe(false);
    }

    // A new store, as after relaunch, reopens the same Draft without sending it.
    const relaunched = createDrafts(storage.native, session.registration);
    await relaunched.load();
    const reopened = present(
      draftOf(relaunched.getSnapshot(), id),
      'the reopened Draft',
    );
    expect(reopened.subject).toBe('Studio review on Thursday');
    expect(reopened.body).toStrictEqual([
      {
        kind: 'paragraph',
        spans: [
          {
            text: 'Notes',
            link: 'https://example.invalid/notes',
            color: '#1f6feb',
            background: '#fff8c5',
            font: '"Helvetica Neue", Arial',
            size: 13.5,
          },
        ],
        align: 'center',
      },
    ]);
    expect(reopened.connection).toBe(alex.id);
    // A connection listed before Mail Profiles, and so its Draft, belongs to the Default Profile.
    expect(
      session.mailboxes().find(({ id }) => id === reopened.connection)?.profile,
    ).toBe(defaultProfile);
  });

  it('keeps a table with its header cells, merged cells and cell marks through text edits and reopening', async () => {
    expect.hasAssertions();
    const session = account(connected('account-a'));
    const storage = createSyntheticDrafts(session.productAccount);
    const drafts = createDrafts(storage.native, session.registration);
    await drafts.load();
    const id = await drafts.create(alex);
    const created = present(draftOf(drafts.getSnapshot(), id), 'the new Draft');
    const table: Table = {
      kind: 'table',
      rows: [
        [
          {
            blocks: [
              { kind: 'paragraph', spans: [{ text: 'Date', marks: ['bold'] }] },
            ],
            header: true,
          },
          {
            blocks: [
              {
                kind: 'paragraph',
                spans: [{ text: 'Place', marks: ['italic'] }],
              },
            ],
            header: true,
            rows: 2,
          },
        ],
        [{ blocks: [{ kind: 'paragraph', spans: [{ text: 'Monday' }] }] }],
        [{ blocks: [{ kind: 'paragraph', spans: [] }], columns: 2 }],
      ],
    };
    const after = { kind: 'paragraph', spans: [{ text: 'After' }] } as const;
    const body: TableDocument = [
      { kind: 'paragraph', spans: [{ text: 'Before' }] },
      table,
      after,
    ];

    // A composer edits the text around the table it does not show, and the table stays.
    const edited = withText(body, typed(textOf(body), 'Before you go\nAfter'));
    expect(edited).toStrictEqual([
      { kind: 'paragraph', spans: [{ text: 'Before you go' }] },
      table,
      after,
    ]);
    expect(withText(body, typed(textOf(body), 'Before\nLater'))).toStrictEqual([
      body[0],
      table,
      { kind: 'paragraph', spans: [{ text: 'Later' }] },
    ]);
    // Deleting one of several equal paragraphs keeps the table beside the ones that stay.
    const same = { kind: 'paragraph', spans: [{ text: 'TBD' }] } as const;
    const repeated: TableDocument = [
      same,
      { ...same },
      table,
      { ...same },
      { ...same },
    ];
    expect(
      withText(
        repeated,
        applyText(textOf(repeated), 'TBD\nTBD\nTBD', {
          selection: { start: 0, end: 4 },
        }).document,
      ),
    ).toStrictEqual([same, table, same, same]);
    // Deleting from the end of a paragraph keeps the table after it, beside equal text.
    const intro = { kind: 'paragraph', spans: [{ text: 'Intro' }] } as const;
    const keep = { kind: 'paragraph', spans: [{ text: 'Keep' }] } as const;
    const end = { kind: 'paragraph', spans: [{ text: 'End' }] } as const;
    const deleted = {
      kind: 'paragraph',
      spans: [{ text: 'Delete this' }],
    } as const;
    expect(
      withText(
        [intro, keep, table, deleted, { ...keep }, end],
        applyText(
          [intro, keep, deleted, { ...keep }, end],
          'Intro\nKeep\nEnd',
          {
            selection: { start: 10, end: 27 },
          },
        ).document,
      ),
    ).toStrictEqual([intro, keep, table, end]);
    // Pasting a copy of a line before it keeps the table after the line itself.
    const pasted = applyText(
      [intro, keep, end],
      'Intro\nKeep\nNew\nKeep\nEnd',
      {
        selection: { start: 6, end: 6 },
      },
    ).document;
    expect(pasted[3]).toBe(keep);
    expect(withText([intro, keep, table, end], pasted)).toStrictEqual([
      intro,
      keep,
      { kind: 'paragraph', spans: [{ text: 'New' }] },
      keep,
      table,
      end,
    ]);
    // A rewrite that repeats the line it replaces stays on that line's side of the table.
    const twice = (text: string) =>
      replaceSelection([intro, end], { start: 0, end: 5 }, text).document;
    const added = { kind: 'paragraph', spans: [{ text: 'New' }] } as const;
    expect(
      withText([intro, table, end], twice('Intro\nNew'), { start: 0, end: 5 }),
    ).toStrictEqual([intro, added, table, end]);
    const preceded = replaceSelection(
      [intro, keep],
      { start: 6, end: 10 },
      'New\nIntro\nKeep',
    ).document;
    expect(
      withText([intro, table, keep], preceded, { start: 6, end: 10 }),
    ).toStrictEqual([intro, table, added, intro, keep]);
    // Rewriting the lines before the table keeps it before the next line.
    const meet = {
      kind: 'paragraph',
      spans: [{ text: 'We can meet.' }],
    } as const;
    const talk = {
      kind: 'paragraph',
      spans: [{ text: 'We can talk.' }],
    } as const;
    const agenda = { kind: 'paragraph', spans: [{ text: 'Agenda' }] } as const;
    const thanks = { kind: 'paragraph', spans: [{ text: 'Thanks' }] } as const;
    const rewritten = replaceSelection(
      [meet, talk, agenda, thanks],
      { start: 0, end: 26 },
      'Let’s meet to talk.\n',
    ).document;
    expect(
      withText([meet, talk, table, agenda, thanks], rewritten),
    ).toStrictEqual([
      { kind: 'paragraph', spans: [{ text: 'Let’s meet to talk.' }] },
      table,
      agenda,
      thanks,
    ]);
    // Formatting across a table keeps it in place.
    const both: TableDocument = [
      { kind: 'paragraph', spans: [{ text: 'First' }] },
      table,
      { kind: 'paragraph', spans: [{ text: 'Next' }] },
    ];
    expect(
      withText(both, toggleMark(textOf(both), { start: 0, end: 10 }, 'bold')),
    ).toStrictEqual([
      { kind: 'paragraph', spans: [{ text: 'First', marks: ['bold'] }] },
      table,
      { kind: 'paragraph', spans: [{ text: 'Next', marks: ['bold'] }] },
    ]);
    // Deleting the paragraph before the table keeps the table before the next one.
    const first = { kind: 'paragraph', spans: [{ text: 'First' }] } as const;
    const next = { kind: 'paragraph', spans: [{ text: 'Next' }] } as const;
    expect(
      withText(
        [first, table, next, after],
        applyText([first, next, after], 'Next\nAfter', {
          selection: { start: 0, end: 6 },
        }).document,
      ),
    ).toStrictEqual([table, next, after]);
    expect(withText(body, typed(textOf(body), ''))).toStrictEqual([
      { kind: 'paragraph', spans: [] },
      table,
    ]);

    await expect(
      drafts.update({ ...created, subject: 'Rota', body: edited }),
    ).resolves.toBe(true);
    const relaunched = createDrafts(storage.native, session.registration);
    await relaunched.load();
    expect(
      present(draftOf(relaunched.getSnapshot(), id), 'the reopened Draft').body,
    ).toStrictEqual(edited);
  });

  it('starts no Draft from a sender that stopped sending while the open composer saved', async () => {
    expect.hasAssertions();
    const cases: ReadonlyArray<readonly RegistrationSnapshot[]> = [
      [connected('account-a', [alex, { ...other, state: 'authorization' }])],
      [connected('account-a', [alex])],
      [
        connected('account-b', [
          { id: 'connection-b', address: 'b@example.invalid' },
        ]),
      ],
      [connected('account-b', [{ ...other, address: 'b@example.invalid' }])],
      [connected('account-b', [other])],
      [{ kind: 'signed-out' }, connected('account-a')],
    ];
    for (const changes of cases) {
      const session = account(connected('account-a'));
      const storage = createSyntheticDrafts(session.productAccount);
      const drafts = createDrafts(storage.native, session.registration);
      await drafts.load();
      const navigation = createComposerNavigation();
      // The open composer's save finishes after replacement Drafts are already ready, including
      // a replacement with the same sender and sign-out/re-entry into the same Product Account.
      const unregister = navigation.register(async () => {
        for (const next of changes) {
          session.change(next);
        }
        await drafts.load();
        return true;
      });
      await expect(navigation.create(drafts, other)).resolves.toBeUndefined();
      expect(ready(drafts.getSnapshot()).drafts).toStrictEqual([]);
      unregister();
      const reopened = createDrafts(storage.native, session.registration);
      await reopened.load();
      expect(ready(reopened.getSnapshot()).drafts).toStrictEqual([]);
    }
  });

  it("starts a new message from its Profile's Default Sending Identity, even one that cannot send here", async () => {
    expect.hasAssertions();
    const third = { id: 'connection-third', address: 'third@example.invalid' };
    const personal = {
      id: 'connection-personal',
      address: 'personal@example.invalid',
      profile: 'personal',
      sendingDefault: true,
    } as const;
    const sender = (
      mailboxes: Parameters<typeof connected>[1],
      preferred?: string,
    ) =>
      newMessageSender(
        mailboxesOf(connected('account-a', mailboxes)),
        defaultProfile,
        preferred,
      )?.id;
    // Without a default, the first connection that can send; another Profile's default never counts.
    expect(sender([alex, other, personal])).toBe(alex.id);
    // The default, unless the new message starts from a mailbox that can send itself.
    expect(sender([alex, { ...other, sendingDefault: true }])).toBe(other.id);
    expect(sender([alex, { ...other, sendingDefault: true }], alex.id)).toBe(
      alex.id,
    );
    expect(
      sender(
        [
          { ...alex, state: 'authorization' },
          other,
          { ...third, sendingDefault: true },
        ],
        alex.id,
      ),
    ).toBe(third.id);
    // A default that cannot send here is still the sender, never another identity in its place.
    const blocked = [
      alex,
      { ...other, state: 'authorization', sendingDefault: true },
    ] as const;
    expect(sender(blocked)).toBe(other.id);
    expect(sender(blocked, alex.id)).toBe(alex.id);

    // Its Draft starts, and the composer explains why it cannot send.
    const session = account(connected('account-a', blocked));
    const drafts = createDrafts(
      createSyntheticDrafts(session.productAccount).native,
      session.registration,
    );
    await drafts.load();
    const id = present(
      await createComposerNavigation().create(drafts, other),
      'a Draft from the Default Sending Identity',
    );
    const draft = present(draftOf(drafts.getSnapshot(), id), 'the Draft');
    expect(draft.connection).toBe(other.id);
    expect(sendingStateOf(draft, session.mailboxes())).toBe('authorization');
  });

  it("starts a Draft with its From identity's signature only in a signed store", async () => {
    expect.hasAssertions();
    const signature = typed(emptyDocument, 'Alex');
    const session = account({
      kind: 'connected',
      productAccountId: 'account-a',
      signInProvider: 'google',
      mailboxes: JSON.stringify([
        { ...alex, state: 'connected', signature },
        { ...other, state: 'connected', signatureUnreadable: true },
      ]),
    });
    const storage = createSyntheticDrafts(session.productAccount);
    const started = async (signed: boolean, sender: typeof alex) => {
      const drafts = createDrafts(
        storage.native,
        session.registration,
        undefined,
        { signed },
      );
      await drafts.load();
      const id = present(await drafts.create(sender), 'a new Draft');
      return present(draftOf(drafts.getSnapshot(), id), 'the Draft');
    };
    const signed = await started(true, alex);
    expect(signed.signature).toStrictEqual(signature);
    expect(signed.signatureEdit).toBe('unedited');
    expect(isEmptyDraft(signed)).toBe(true);
    // A signature that cannot be read is not added; the composer says so.
    const unreadable = await started(true, other);
    expect(unreadable.signature).toBeUndefined();
    // A host whose composer does not show signatures starts Drafts without one.
    const unsigned = await started(false, alex);
    expect(unsigned.signature).toBeUndefined();
  });

  it('does not start a stale New Message when replacement Drafts are still opening', async () => {
    expect.hasAssertions();
    const session = account(connected('account-a'));
    const storage = createSyntheticDrafts(session.productAccount);
    const opening = Promise.withResolvers<undefined>();
    let held: Promise<undefined> | undefined = undefined;
    const drafts = createDrafts(
      {
        ...storage.native,
        openDrafts: async () => {
          await held;
          return storage.native.openDrafts();
        },
      },
      session.registration,
    );
    await drafts.load();
    held = opening.promise;
    const navigation = createComposerNavigation();
    navigation.register(async () => {
      session.change(connected('account-b', [other]));
      return true;
    });
    await expect(navigation.create(drafts, other)).resolves.toBeUndefined();
    expect(drafts.getSnapshot()).toStrictEqual({ kind: 'loading' });
    opening.resolve(undefined);
    await drafts.load();
    expect(ready(drafts.getSnapshot()).drafts).toStrictEqual([]);
    const reopened = createDrafts(storage.native, session.registration);
    await reopened.load();
    expect(ready(reopened.getSnapshot()).drafts).toStrictEqual([]);
  });

  it('keeps a Draft whose sending mailbox was removed, without substituting another sender', async () => {
    expect.hasAssertions();
    const session = account(connected('account-a'));
    const storage = createSyntheticDrafts(session.productAccount);
    const drafts = createDrafts(storage.native, session.registration);
    await drafts.load();
    const id = await drafts.create(other);
    expect(
      sendingStateOf(
        { connection: other.id, from: other.address },
        session.mailboxes(),
      ),
    ).toBe('available');
    session.change(
      connected('account-a', [alex, { ...other, state: 'authorization' }]),
    );
    expect(
      sendingStateOf(
        { connection: other.id, from: other.address },
        session.mailboxes(),
      ),
    ).toBe('authorization');
    // Address casing is equivalent; a different address requires explicit selection again.
    const draft = present(draftOf(drafts.getSnapshot(), id), 'chosen sender');
    session.change(
      connected('account-a', [
        alex,
        { ...other, address: other.address.toUpperCase() },
      ]),
    );
    expect(sendingStateOf(draft, session.mailboxes())).toBe('available');
    const renamed = { ...other, address: 'renamed@example.invalid' };
    session.change(
      connected('account-a', [alex, { ...renamed, state: 'authorization' }]),
    );
    expect(sendingStateOf(draft, session.mailboxes())).toBe('authorization');
    session.change(connected('account-a', [alex, renamed]));
    expect(sendingStateOf(draft, session.mailboxes())).toBe('renamed');
    await drafts.update(withSender(draft, renamed), draft);
    const selected = present(
      draftOf(drafts.getSnapshot(), id),
      'selected sender',
    );
    expect(sendingStateOf(selected, session.mailboxes())).toBe('available');
    expect(selected.from).toBe(renamed.address);
    // Removing the connection still retains the explicitly selected sender.
    session.change(connected('account-a', [alex]));
    const kept = draftOf(drafts.getSnapshot(), id);
    expect(kept?.connection).toBe(other.id);
    expect(kept?.from).toBe(renamed.address);
    expect(
      sendingStateOf(
        { connection: other.id, from: other.address },
        session.mailboxes(),
      ),
    ).toBe('removed');
  });

  it('preserves concurrent Drafts and conflicting editor versions, including after relaunch', async () => {
    expect.hasAssertions();
    const session = account(connected('account-a'));
    const storage = createSyntheticDrafts(session.productAccount);
    const first = createDrafts(storage.native, session.registration);
    const second = createDrafts(storage.native, session.registration);
    await Promise.all([first.load(), second.load()]);
    const firstId = await first.create(alex);
    const secondId = await second.create(other);
    expect(ready(second.getSnapshot()).drafts.map(({ id }) => id)).toContain(
      firstId,
    );
    const before = present(
      draftOf(second.getSnapshot(), secondId),
      'Draft shared by windows',
    );
    await second.update({ ...before, subject: 'Window A subject' }, before);
    await expect(
      second.discard(before.id, { onlyIfEmpty: true }),
    ).resolves.toBe(true);
    expect(draftOf(second.getSnapshot(), before.id)?.subject).toBe(
      'Window A subject',
    );
    await second.update(
      { ...before, body: typed(emptyDocument, 'Window B body') },
      before,
    );
    const reopened = createDrafts(storage.native, session.registration);
    await reopened.load();
    expect(ready(reopened.getSnapshot()).drafts).toStrictEqual(
      expect.arrayContaining([
        expect.objectContaining({ id: firstId }),
        expect.objectContaining({
          id: secondId,
          subject: 'Window A subject',
        }),
        expect.objectContaining({
          body: typed(emptyDocument, 'Window B body'),
          conflict: true,
        }),
      ]),
    );
    // A stale store's later edit must preserve the durable conflicting version too.
    const stale = present(draftOf(first.getSnapshot(), firstId), 'first Draft');
    const recent = present(
      draftOf(reopened.getSnapshot(), firstId),
      'reopened first Draft',
    );
    await reopened.update({ ...recent, subject: 'Durable version' }, recent);
    await first.update({ ...stale, subject: 'Stale editor version' }, stale);
    const final = createDrafts(storage.native, session.registration);
    await final.load();
    expect(
      ready(final.getSnapshot()).drafts.map(({ subject }) => subject),
    ).toStrictEqual(
      expect.arrayContaining([
        'Durable version',
        'Stale editor version',
        'Window A subject',
      ]),
    );
  });

  it('ignores a previous account editor after the next account has loaded', async () => {
    expect.hasAssertions();
    const session = account(connected('account-a'));
    const storage = createSyntheticDrafts(session.productAccount);
    const drafts = createDrafts(storage.native, session.registration);
    await drafts.load();
    const id = present(await drafts.create(alex), 'Draft id');
    const before = present(draftOf(drafts.getSnapshot(), id), 'Draft');
    session.change(connected('account-b'));
    await drafts.load();
    const revision = storage.stored()?.revision;
    await expect(
      drafts.update({ ...before, subject: 'Previous account content' }, before),
    ).resolves.toBe(true);
    expect(ready(drafts.getSnapshot()).drafts).toStrictEqual([]);
    expect(storage.stored()?.revision).toBe(revision);
  });

  it('deletes the Draft its editor holds when deletion runs, after earlier saves', async () => {
    expect.hasAssertions();
    const session = account(connected('account-a'));
    const storage = createSyntheticDrafts(session.productAccount);
    const drafts = createDrafts(storage.native, session.registration);
    await drafts.load();
    const id = present(await drafts.create(alex), 'Draft');
    const before = present(draftOf(drafts.getSnapshot(), id), 'Draft');
    const other = createDrafts(storage.native, session.registration);
    await other.load();
    await other.update({ ...before, subject: 'Other writer' }, before);
    // The held autosave rebases this editor onto its own conflict copy.
    let target = id;
    storage.hold();
    const saving = drafts.update(
      { ...before, subject: 'Queued' },
      before,
      (copy) => {
        target = copy;
      },
    );
    const deletion = drafts.discard(() => target);
    storage.release();
    await Promise.all([saving, deletion]);
    const reopened = createDrafts(storage.native, session.registration);
    await reopened.load();
    expect(
      ready(reopened.getSnapshot()).drafts.map(({ id: each, subject }) => [
        each,
        subject,
      ]),
    ).toStrictEqual([[id, 'Other writer']]);
  });

  it('discards a Draft after another store saved a newer revision', async () => {
    expect.hasAssertions();
    const session = account(connected('account-a'));
    const storage = createSyntheticDrafts(session.productAccount);
    const first = createDrafts(storage.native, session.registration);
    await first.load();
    const discarded = present(await first.create(alex), 'discarded Draft');
    const second = createDrafts(storage.native, session.registration);
    await second.load();
    // The first store saves again, so the second store's revision is stale.
    const other = present(await first.create(alex), 'other Draft');
    await expect(second.discard(discarded)).resolves.toBe(true);
    const reopened = createDrafts(storage.native, session.registration);
    await reopened.load();
    expect(
      ready(reopened.getSnapshot()).drafts.map(({ id }) => id),
    ).toStrictEqual([other]);
  });

  it("keeps another store's completed Draft on empty-only disposal and finishes saving", async () => {
    expect.hasAssertions();
    const session = account(connected('account-a'));
    const storage = createSyntheticDrafts(session.productAccount);
    const first = createDrafts(storage.native, session.registration);
    await first.load();
    const id = present(await first.create(alex), 'Draft');
    const before = present(draftOf(first.getSnapshot(), id), 'empty Draft');
    const second = createDrafts(storage.native, session.registration);
    await second.load();
    await first.update({ ...before, subject: 'Completed elsewhere' }, before);
    await expect(second.discard(id, { onlyIfEmpty: true })).resolves.toBe(true);
    expect(ready(second.getSnapshot()).save).toBe('saved');
    const reopened = createDrafts(storage.native, session.registration);
    await reopened.load();
    expect(draftOf(reopened.getSnapshot(), id)?.subject).toBe(
      'Completed elsewhere',
    );
  });

  it("keeps another store's edit to a Draft this store discards from a stale revision", async () => {
    expect.hasAssertions();
    const session = account(connected('account-a'));
    const storage = createSyntheticDrafts(session.productAccount);
    const first = createDrafts(storage.native, session.registration);
    await first.load();
    const id = present(await first.create(alex), 'Draft');
    const second = createDrafts(storage.native, session.registration);
    await second.load();
    // The first store completes an edit the second store has not seen; the second discards.
    const before = present(draftOf(first.getSnapshot(), id), 'shared Draft');
    await first.update({ ...before, subject: 'Edited elsewhere' }, before);
    await expect(second.discard(id)).resolves.toBe(true);
    const reopened = createDrafts(storage.native, session.registration);
    await reopened.load();
    expect(draftOf(reopened.getSnapshot(), id)?.subject).toBe(
      'Edited elsewhere',
    );
  });

  it('stops moving an editor released after a refused save, and keeps its edit', async () => {
    expect.hasAssertions();
    const session = account(connected('account-a'));
    const storage = createSyntheticDrafts(session.productAccount);
    const first = createDrafts(storage.native, session.registration);
    await first.load();
    const id = present(await first.create(alex), 'Draft');
    const second = createDrafts(storage.native, session.registration);
    await second.load();
    const before = present(draftOf(second.getSnapshot(), id), 'shared Draft');
    const moves: string[] = [];
    const moved = (copy: string) => {
      moves.push(copy);
    };
    storage.failNextCommit('locked');
    await expect(
      second.update({ ...before, subject: 'Closed window' }, before, moved),
    ).resolves.toBe(false);
    // The window closes while storage refused its edit; recovery later copies that edit.
    second.release(moved);
    await first.update({ ...before, subject: 'Other store' }, before);
    await expect(second.save()).resolves.toBe(true);
    expect(moves).toStrictEqual([]);
    const reopened = createDrafts(storage.native, session.registration);
    await reopened.load();
    expect(
      ready(reopened.getSnapshot()).drafts.map(({ subject }) => subject),
    ).toStrictEqual(expect.arrayContaining(['Other store', 'Closed window']));
  });

  it('moves every editor bound to an unsaved version when storage recovery copies it', async () => {
    expect.hasAssertions();
    const session = account(connected('account-a'));
    const storage = createSyntheticDrafts(session.productAccount);
    const first = createDrafts(storage.native, session.registration);
    await first.load();
    const id = present(await first.create(alex), 'Draft');
    const second = createDrafts(storage.native, session.registration);
    await second.load();
    const before = present(draftOf(second.getSnapshot(), id), 'shared Draft');
    await first.update({ ...before, subject: 'Other store' }, before);
    // Two editors of the second store write the same version before its save completes.
    const moves: string[] = [];
    storage.hold();
    const firstEditor = second.update(
      { ...before, subject: 'Same' },
      before,
      (copy) => {
        moves.push(`first ${copy}`);
      },
    );
    const secondEditor = second.update(
      { ...before, subject: 'Same' },
      before,
      (copy) => {
        moves.push(`second ${copy}`);
      },
    );
    storage.release();
    await Promise.all([firstEditor, secondEditor]);
    const copy = present(
      ready(second.getSnapshot()).drafts.find(
        ({ subject }) => subject === 'Same',
      ),
      'bound copy',
    );
    expect(moves).toStrictEqual([`first ${copy.id}`, `second ${copy.id}`]);
    await second.discard(() =>
      present(moves[0]?.split(' ')[1], 'editor target'),
    );
    const reopened = createDrafts(storage.native, session.registration);
    await reopened.load();
    expect(ready(reopened.getSnapshot()).drafts).toMatchObject([
      { id, subject: 'Other store' },
    ]);
  });

  it('does not notify an editor for a version it left during another editor notification', async () => {
    expect.hasAssertions();
    const session = account(connected('account-a'));
    const storage = createSyntheticDrafts(session.productAccount);
    const first = createDrafts(storage.native, session.registration);
    await first.load();
    const id = present(await first.create(alex), 'Draft');
    const otherId = present(await first.create(other), 'other Draft');
    const second = createDrafts(storage.native, session.registration);
    await second.load();
    const before = present(draftOf(second.getSnapshot(), id), 'shared Draft');
    const otherBefore = present(
      draftOf(second.getSnapshot(), otherId),
      'other Draft',
    );
    await first.update({ ...before, subject: 'Other store' }, before);
    const moves: string[] = [];
    const moved = (copy: string) => {
      moves.push(copy);
    };
    let following: Promise<boolean> | undefined = undefined;
    storage.hold();
    const firstEditor = second.update(
      { ...before, subject: 'Same' },
      before,
      () => {
        following = second.update(
          { ...otherBefore, subject: 'New editor target' },
          otherBefore,
          moved,
        );
      },
    );
    const secondEditor = second.update(
      { ...before, subject: 'Same' },
      before,
      moved,
    );
    storage.release();
    await Promise.all([firstEditor, secondEditor]);
    await present(following, 'reentrant edit');
    expect(moves).toStrictEqual([]);
    expect(draftOf(second.getSnapshot(), otherId)?.subject).toBe(
      'New editor target',
    );
  });

  it('writes nothing for an editor that changed nothing while another editor or store moved on', async () => {
    expect.hasAssertions();
    const session = account(connected('account-a'));
    const storage = createSyntheticDrafts(session.productAccount);
    const first = createDrafts(storage.native, session.registration);
    await first.load();
    const id = present(await first.create(alex), 'Draft');
    const second = createDrafts(storage.native, session.registration);
    await second.load();
    const before = present(draftOf(second.getSnapshot(), id), 'shared Draft');
    await first.update({ ...before, subject: 'Other store' }, before);
    const revision = storage.stored()?.revision;
    // Equal content, even in a fresh payload with a different edit time, is not an edit.
    for (const editor of [first, second]) {
      await expect(
        editor.update({ ...before, updatedAt: before.updatedAt + 1 }, before),
      ).resolves.toBe(true);
      expect(storage.stored()?.revision).toBe(revision);
      expect(
        ready(editor.getSnapshot()).drafts.map(({ id: each }) => each),
      ).toStrictEqual([id]);
    }
  });

  it('keeps the later edit time when two stores save the same content', async () => {
    expect.hasAssertions();
    const earlier = 1_800_000_000_000;
    const committing = Promise.withResolvers<undefined>();
    const held = Promise.withResolvers<undefined>();
    vi.useFakeTimers({ now: earlier, toFake: ['Date'] });
    try {
      const session = account(connected('account-a'));
      const storage = createSyntheticDrafts(session.productAccount);
      const first = createDrafts(storage.native, session.registration);
      await first.load();
      const id = present(await first.create(alex), 'Draft');
      const otherId = present(await first.create(other), 'other Draft');
      const second = createDrafts(
        {
          ...storage.native,
          commitDrafts: async (...args) => {
            committing.resolve(undefined);
            await held.promise;
            return storage.native.commitDrafts(...args);
          },
        },
        session.registration,
      );
      await second.load();
      const before = present(draftOf(second.getSnapshot(), id), 'shared Draft');
      // Hold only the earlier writer until both later edits are durable.
      const stale = second.update({ ...before, subject: 'Same' }, before);
      await committing.promise;
      vi.setSystemTime(earlier + 30_000);
      const between = present(
        draftOf(first.getSnapshot(), otherId),
        'other Draft',
      );
      await first.update({ ...between, subject: 'Between' }, between);
      const later = earlier + 60_000;
      vi.setSystemTime(later);
      await first.update({ ...before, subject: 'Same' }, before);
      held.resolve(undefined);
      await stale;
      const reopened = createDrafts(storage.native, session.registration);
      await reopened.load();
      expect(draftOf(reopened.getSnapshot(), id)?.updatedAt).toBe(later);
      expect(
        draftsOf(reopened.getSnapshot()).map(({ id: each }) => each),
      ).toStrictEqual([id, otherId]);
    } finally {
      held.resolve(undefined);
      vi.useRealTimers();
    }
  });

  it("keeps another editor's newer content when a stale editor of the same store discards", async () => {
    expect.hasAssertions();
    const session = account(connected('account-a'));
    const storage = createSyntheticDrafts(session.productAccount);
    const drafts = createDrafts(storage.native, session.registration);
    await drafts.load();
    const id = present(await drafts.create(alex), 'Draft');
    const shown = present(
      draftOf(drafts.getSnapshot(), id),
      'stale editor view',
    );
    // Another window of this store saves an edit; the stale window still shows the old version.
    await drafts.update({ ...shown, subject: 'Newer edit' }, shown);
    await expect(drafts.discard(id, { expected: () => shown })).resolves.toBe(
      true,
    );
    expect(draftOf(drafts.getSnapshot(), id)?.subject).toBe('Newer edit');
  });

  it('discards the rebound copy when an edit arrives during a stale deletion', async () => {
    expect.hasAssertions();
    const session = account(connected('account-a'));
    const storage = createSyntheticDrafts(session.productAccount);
    const first = createDrafts(storage.native, session.registration);
    await first.load();
    const id = present(await first.create(alex), 'Draft');
    const before = present(draftOf(first.getSnapshot(), id), 'shared Draft');
    const waiting = Promise.withResolvers<undefined>();
    const entered = Promise.withResolvers<undefined>();
    let held = false;
    const second = createDrafts(
      {
        ...storage.native,
        commitDrafts: async (...args) => {
          // oxlint-disable-next-line vitest/no-conditional-in-test -- Hold only the stale deletion at the native boundary.
          if (held) {
            held = false;
            entered.resolve(undefined);
            await waiting.promise;
          }
          return storage.native.commitDrafts(...args);
        },
      },
      session.registration,
    );
    await second.load();
    held = true;
    let target = id;
    const deleting = second.discard(() => target);
    await entered.promise;
    const editing = second.update(
      { ...before, subject: 'This editor' },
      before,
      (copy) => {
        target = copy;
      },
    );
    await first.update({ ...before, subject: 'Other editor' }, before);
    waiting.resolve(undefined);
    await expect(deleting).resolves.toBe(true);
    await editing;
    expect(target).not.toBe(id);
    const reopened = createDrafts(storage.native, session.registration);
    await reopened.load();
    expect(ready(reopened.getSnapshot()).drafts).toStrictEqual([
      expect.objectContaining({ id, subject: 'Other editor' }),
    ]);
  });

  it.each([
    ['conflict', 'failed'],
    ['unavailable', 'failed'],
    ['locked', 'locked'],
  ] as const)(
    'publishes %s after the single stale-deletion retry and keeps the Draft retryable',
    async (code, save) => {
      expect.hasAssertions();
      const session = account(connected('account-a'));
      const storage = createSyntheticDrafts(session.productAccount);
      const first = createDrafts(storage.native, session.registration);
      await first.load();
      const id = present(await first.create(alex), 'Draft');
      let failAfterRebase = false;
      const second = createDrafts(
        {
          ...storage.native,
          openDrafts: async () => {
            const opened = await storage.native.openDrafts();
            // oxlint-disable-next-line vitest/no-conditional-in-test -- Fail the retry after opening the conflicting revision.
            if (failAfterRebase) {
              failAfterRebase = false;
              storage.failNextCommit(code);
            }
            return opened;
          },
        },
        session.registration,
      );
      await second.load();
      const other = present(await first.create(alex), 'other Draft');
      failAfterRebase = true;
      await expect(second.discard(id)).resolves.toBe(false);
      expect(ready(second.getSnapshot()).save).toBe(save);
      expect(draftOf(second.getSnapshot(), id)?.id).toBe(id);
      await expect(second.discard(id)).resolves.toBe(true);
      const reopened = createDrafts(storage.native, session.registration);
      await reopened.load();
      expect(
        ready(reopened.getSnapshot()).drafts.map(({ id: each }) => each),
      ).toStrictEqual([other]);
    },
  );

  it.each([
    { transition: 'signed-out', next: [{ kind: 'signed-out' }] as const },
    { transition: 'different-account', next: [connected('account-b')] },
    {
      transition: 'same-account-return',
      next: [{ kind: 'signed-out' } as const, connected('account-a')],
    },
  ])(
    'returns no Draft for a New Message started before the account changed ($transition)',
    async ({ next }) => {
      expect.hasAssertions();
      const session = account(connected('account-a'));
      const storage = createSyntheticDrafts(session.productAccount);
      const drafts = createDrafts(storage.native, session.registration);
      await drafts.load();
      storage.hold();
      const pending = drafts.create(alex);
      for (const snapshot of next) {
        session.change(snapshot);
      }
      storage.release();
      await expect(pending).resolves.toBeUndefined();
    },
  );

  it('keeps an authored edit that arrives after its Draft was deleted', async () => {
    expect.hasAssertions();
    const session = account(connected('account-a'));
    const storage = createSyntheticDrafts(session.productAccount);
    const drafts = createDrafts(storage.native, session.registration);
    await drafts.load();
    const id = present(await drafts.create(alex), 'Draft id');
    const before = present(draftOf(drafts.getSnapshot(), id), 'Draft');
    await expect(drafts.discard(id, { onlyIfEmpty: true })).resolves.toBe(true);
    const revision = storage.stored()?.revision;
    // An empty late edit changes nothing, not even storage.
    await expect(drafts.update(before, before)).resolves.toBe(true);
    expect(storage.stored()?.revision).toBe(revision);
    // An authored one survives as a copy its editor is told about.
    const moved: string[] = [];
    await drafts.update({ ...before, subject: 'Late edit' }, before, (copy) => {
      moved.push(copy);
    });
    expect(moved).toStrictEqual([`${id}-conflict-1`]);
    expect(ready(drafts.getSnapshot()).drafts).toStrictEqual([
      expect.objectContaining({
        id: `${id}-conflict-1`,
        subject: 'Late edit',
        conflict: true,
      }),
    ]);
  });

  it('flushes earlier failed work when an empty late edit changes nothing', async () => {
    expect.hasAssertions();
    const session = account(connected('account-a'));
    const storage = createSyntheticDrafts(session.productAccount);
    const drafts = createDrafts(storage.native, session.registration);
    await drafts.load();
    const id = present(await drafts.create(alex), 'Draft id');
    const empty = present(draftOf(drafts.getSnapshot(), id), 'Empty Draft');
    await drafts.discard(id);
    const keptId = present(await drafts.create(alex), 'Kept Draft id');
    const kept = present(draftOf(drafts.getSnapshot(), keptId), 'Kept Draft');
    storage.failNextCommit('locked');
    await expect(
      drafts.update({ ...kept, subject: 'Still needs saving' }, kept),
    ).resolves.toBe(false);
    await expect(drafts.update(empty, empty)).resolves.toBe(true);
    const reopened = createDrafts(storage.native, session.registration);
    await reopened.load();
    expect(ready(reopened.getSnapshot()).drafts).toStrictEqual([
      expect.objectContaining({ id: keptId, subject: 'Still needs saving' }),
    ]);
  });

  it('keeps a refused deletion visible and retryable without losing the durable Draft', async () => {
    expect.hasAssertions();
    const session = account(connected('account-a'));
    const storage = createSyntheticDrafts(session.productAccount);
    const drafts = createDrafts(storage.native, session.registration);
    await drafts.load();
    const id = present(await drafts.create(alex), 'Draft id');
    storage.failNextCommit('locked');
    await expect(drafts.discard(id)).resolves.toBe(false);
    expect(draftOf(drafts.getSnapshot(), id)).toBeDefined();
    await expect(drafts.discard(id)).resolves.toBe(true);
    expect(draftOf(drafts.getSnapshot(), id)).toBeUndefined();
    // A repeated discard still confirms deletion durably and reports refused storage.
    storage.failNextCommit('locked');
    await expect(drafts.discard(id)).resolves.toBe(false);
    expect(ready(drafts.getSnapshot()).save).toBe('locked');
    await expect(drafts.discard(id)).resolves.toBe(true);
    const reopened = createDrafts(storage.native, session.registration);
    await reopened.load();
    expect(ready(reopened.getSnapshot()).drafts).toStrictEqual([]);
    // Another window's completed edit while deletion is in flight survives as a copy.
    const racingId = present(await drafts.create(alex), 'racing Draft');
    const before = present(
      draftOf(drafts.getSnapshot(), racingId),
      'racing editor',
    );
    storage.hold();
    const deletion = drafts.discard(racingId);
    let followed = racingId;
    const edit = drafts.update(
      { ...before, subject: 'Edited during discard' },
      before,
      (copy) => {
        followed = copy;
      },
    );
    storage.release();
    await Promise.all([deletion, edit]);
    const after = createDrafts(storage.native, session.registration);
    await after.load();
    expect(ready(after.getSnapshot()).drafts).toStrictEqual([
      expect.objectContaining({
        id: followed,
        subject: 'Edited during discard',
        conflict: true,
      }),
    ]);
  });

  it('cleans up failed New Message preparation without losing authored or selected Drafts', async () => {
    expect.hasAssertions();
    const session = account(connected('account-a'));
    const storage = createSyntheticDrafts(session.productAccount);
    const drafts = createDrafts(storage.native, session.registration);
    const navigation = createComposerNavigation();
    await drafts.load();
    await expect(
      navigation.create(drafts, alex, { prepare: async () => false }),
    ).resolves.toBeUndefined();
    expect(draftsOf(drafts.getSnapshot())).toStrictEqual([]);
    const emptyReopened = createDrafts(storage.native, session.registration);
    await emptyReopened.load();
    expect(draftsOf(emptyReopened.getSnapshot())).toStrictEqual([]);

    // Another editor's authored content survives failed preparation and relaunch.
    await expect(
      navigation.create(drafts, alex, {
        prepare: async (id) => {
          const before = present(
            draftOf(drafts.getSnapshot(), id),
            'authored Draft',
          );
          await drafts.update(
            { ...before, subject: 'Typed meanwhile' },
            before,
          );
          return false;
        },
      }),
    ).resolves.toBeUndefined();
    // Selecting the new row before preparation fails keeps even its empty Draft.
    await expect(
      navigation.create(drafts, alex, {
        prepare: async (id) => {
          await navigation.leave(id);
          return false;
        },
      }),
    ).resolves.toBeUndefined();
    const reopened = createDrafts(storage.native, session.registration);
    await reopened.load();
    expect(
      draftsOf(reopened.getSnapshot())
        .map(({ subject }) => subject)
        .toSorted(),
    ).toStrictEqual(['', 'Typed meanwhile']);
  });

  it('drops an abandoned empty Draft at the next save after storage refused it', async () => {
    expect.hasAssertions();
    const session = account(connected('account-a'));
    const storage = createSyntheticDrafts(session.productAccount);
    const drafts = createDrafts(storage.native, session.registration);
    await drafts.load();
    storage.failNextCommit('locked');
    const id = present(await drafts.create(alex), 'Draft id');
    storage.failNextCommit('locked');
    await expect(drafts.abandon(id)).resolves.toBe(false);
    expect(draftOf(drafts.getSnapshot(), id)).toBeUndefined();
    // Recovery saves without the abandoned Draft, while a Draft that gained content stays.
    const kept = present(await drafts.create(alex), 'kept Draft');
    const empty = present(draftOf(drafts.getSnapshot(), kept), 'kept editor');
    await drafts.update({ ...empty, subject: 'Typed meanwhile' }, empty);
    await expect(drafts.abandon(kept)).resolves.toBe(true);
    const reopened = createDrafts(storage.native, session.registration);
    await reopened.load();
    expect(ready(reopened.getSnapshot()).drafts).toStrictEqual([
      expect.objectContaining({ id: kept, subject: 'Typed meanwhile' }),
    ]);
  });

  it('leaves no blank Draft behind when a subscriber rejects its creation', async () => {
    expect.hasAssertions();
    const logged = vi.spyOn(console, 'error').mockReturnValue(undefined);
    const session = account(connected('account-a'));
    const storage = createSyntheticDrafts(session.productAccount);
    const drafts = createDrafts(storage.native, session.registration);
    await drafts.load();
    const kept = present(await drafts.create(alex), 'kept Draft');
    const once = drafts.subscribe(() => {
      once();
      throw new Error('subscriber failed');
    });
    await expect(drafts.create(alex)).rejects.toThrow('subscriber failed');
    // Cleanup must preserve the original rejection and log only safe diagnostics.
    const creationFailure = new Error('private creation content');
    const removalFailure = new Error('private removal content');
    const retried = drafts.subscribe(
      vi
        .fn<() => void>()
        .mockImplementationOnce(() => {
          throw creationFailure;
        })
        .mockImplementationOnce(() => {
          throw removalFailure;
        }),
    );
    await expect(drafts.create(alex)).rejects.toBe(creationFailure);
    retried();
    // The removal's failure is logged even though the retried save succeeds.
    expect(JSON.stringify(logged.mock.calls)).toContain(
      'Draft creation cleanup failed:',
    );
    const subscriber = vi
      .fn<() => void>(() => {
        throw removalFailure;
      })
      .mockImplementationOnce(() => {
        throw creationFailure;
      });
    const unsubscribe = drafts.subscribe(subscriber);
    await expect(drafts.create(alex)).rejects.toBe(creationFailure);
    await expect(drafts.create(other)).rejects.toBe(removalFailure);
    unsubscribe();
    expect(logged).toHaveBeenCalledTimes(5);
    expect(JSON.stringify(logged.mock.calls)).toContain(
      'Draft creation cleanup failed:',
    );
    expect(JSON.stringify(logged.mock.calls)).not.toContain('private');
    expect(
      ready(drafts.getSnapshot()).drafts.map(({ id }) => id),
    ).toStrictEqual([kept]);
    await expect(drafts.save()).resolves.toBe(true);
    const reopened = createDrafts(storage.native, session.registration);
    await reopened.load();
    expect(
      ready(reopened.getSnapshot()).drafts.map(({ id }) => id),
    ).toStrictEqual([kept]);
  });

  it('stores the removal of a saved blank Draft when every later notification throws', async () => {
    expect.hasAssertions();
    vi.spyOn(console, 'error').mockReturnValue(undefined);
    const session = account(connected('account-a'));
    const storage = createSyntheticDrafts(session.productAccount);
    const drafts = createDrafts(storage.native, session.registration);
    await drafts.load();
    const failure = new Error('subscriber failed after saving');
    // Accepts the creation's first notification, so the blank Draft is stored before it throws.
    drafts.subscribe(
      vi
        .fn<() => void>(() => {
          throw failure;
        })
        .mockReturnValueOnce(undefined),
    );
    await expect(drafts.create(alex)).rejects.toBe(failure);
    const reopened = createDrafts(storage.native, session.registration);
    await reopened.load();
    expect(ready(reopened.getSnapshot()).drafts).toStrictEqual([]);
  });

  it('keeps content authored before a subscriber rejects the first save', async () => {
    expect.hasAssertions();
    const session = account(connected('account-a'));
    const storage = createSyntheticDrafts(session.productAccount);
    const drafts = createDrafts(storage.native, session.registration);
    await drafts.load();
    storage.hold();
    const creating = drafts.create(alex);
    const empty = present(draftsOf(drafts.getSnapshot())[0], 'new Draft');
    const editing = drafts.update(
      { ...empty, subject: 'Typed meanwhile' },
      empty,
    );
    const failure = new Error('subscriber failed after saving');
    const unsubscribe = drafts.subscribe(() => {
      unsubscribe();
      throw failure;
    });
    storage.release();
    await expect(creating).rejects.toBe(failure);
    await editing;
    await expect(drafts.save()).resolves.toBe(true);
    const reopened = createDrafts(storage.native, session.registration);
    await reopened.load();
    expect(ready(reopened.getSnapshot()).drafts).toStrictEqual([
      expect.objectContaining({ id: empty.id, subject: 'Typed meanwhile' }),
    ]);
  });

  it('keeps a late authored edit after abandoning an unsaved empty Draft', async () => {
    expect.hasAssertions();
    const session = account(connected('account-a'));
    const storage = createSyntheticDrafts(session.productAccount);
    const drafts = createDrafts(storage.native, session.registration);
    await drafts.load();
    storage.failNextCommit('locked');
    const id = present(await drafts.create(alex), 'Draft id');
    const empty = present(draftOf(drafts.getSnapshot(), id), 'empty editor');
    storage.failNextCommit('locked');
    await drafts.abandon(id);
    storage.failNextCommit('locked');
    await expect(drafts.update(empty, empty)).resolves.toBe(false);
    expect(ready(drafts.getSnapshot()).drafts).toStrictEqual([]);
    let followed = id;
    storage.failNextCommit('locked');
    await expect(
      drafts.update({ ...empty, subject: 'Late content' }, empty, (copy) => {
        followed = copy;
      }),
    ).resolves.toBe(false);
    expect(followed).not.toBe(id);
    await expect(drafts.save()).resolves.toBe(true);
    const reopened = createDrafts(storage.native, session.registration);
    await reopened.load();
    expect(ready(reopened.getSnapshot()).drafts).toStrictEqual([
      expect.objectContaining({
        id: followed,
        subject: 'Late content',
        conflict: true,
      }),
    ]);
  });

  it.each([
    { subject: '', retained: [] },
    { subject: 'Other writer', retained: [{ subject: 'Other writer' }] },
  ])(
    'rebases abandoned deletion without losing concurrent content ($subject)',
    async ({ subject, retained }) => {
      expect.hasAssertions();
      const session = account(connected('account-a'));
      const storage = createSyntheticDrafts(session.productAccount);
      const first = createDrafts(storage.native, session.registration);
      await first.load();
      const id = present(await first.create(alex), 'Draft id');
      const second = createDrafts(storage.native, session.registration);
      await second.load();
      const empty = present(draftOf(second.getSnapshot(), id), 'other editor');
      const independent = present(
        await second.create(other),
        'independent Draft',
      );
      await second.update({ ...empty, subject }, empty);
      await expect(first.abandon(id)).resolves.toBe(true);
      expect(ready(first.getSnapshot()).save).toBe('saved');
      const reopened = createDrafts(storage.native, session.registration);
      await reopened.load();
      expect(ready(reopened.getSnapshot()).drafts).toStrictEqual([
        ...retained.map((content) =>
          expect.objectContaining({ id, ...content }),
        ),
        expect.objectContaining({ id: independent }),
      ]);
    },
  );

  it('keeps an editor bound to its copy when another storage writer chose the same copy ID', async () => {
    expect.hasAssertions();
    const session = account(connected('account-a'));
    const storage = createSyntheticDrafts(session.productAccount);
    const first = createDrafts(storage.native, session.registration);
    await first.load();
    const id = present(await first.create(alex), 'Draft id');
    const before = present(draftOf(first.getSnapshot(), id), 'shared Draft');
    const second = createDrafts(storage.native, session.registration);
    await second.load();
    await first.update({ ...before, subject: 'First latest' }, before);
    await second.update({ ...before, subject: 'Second latest' }, before);
    await first.update({ ...before, subject: 'First stale' }, before);
    let followed = id;
    // Retain the binding through a failed save: Retry may be the operation that rebases it.
    storage.failNextCommit('unavailable');
    await expect(
      second.update({ ...before, subject: 'Second stale' }, before, (copy) => {
        followed = copy;
      }),
    ).resolves.toBe(false);
    await second.save();
    expect(draftOf(second.getSnapshot(), followed)?.subject).toBe(
      'Second stale',
    );
    await second.discard(followed);
    const reopened = createDrafts(storage.native, session.registration);
    await reopened.load();
    expect(
      ready(reopened.getSnapshot()).drafts.map(({ subject }) => subject),
    ).toStrictEqual(
      expect.arrayContaining(['First latest', 'Second latest', 'First stale']),
    );
    expect(ready(reopened.getSnapshot()).drafts).toHaveLength(3);
  });

  it('shows each Product Account only its own Drafts', async () => {
    expect.hasAssertions();
    const session = account(connected('account-a'));
    const storage = createSyntheticDrafts(session.productAccount);
    const drafts = createDrafts(storage.native, session.registration);
    await drafts.load();
    const id = await drafts.create(alex);
    expect(ready(drafts.getSnapshot()).drafts).toHaveLength(1);

    // Signing out forgets the Drafts in memory; another account opens none of them.
    session.change({ kind: 'signed-out' });
    expect(drafts.getSnapshot()).toStrictEqual({ kind: 'closed' });
    session.change(connected('account-b'));
    await drafts.load();
    expect(ready(drafts.getSnapshot()).drafts).toStrictEqual([]);
    await drafts.create(alex);
    expect(storage.stored()?.owner).toBe('account-b');
    expect(storage.stored()?.document).not.toContain(id);

    // A save started for one account never reaches the next one's storage.
    storage.hold();
    const pending = drafts.create(other);
    session.change(connected('account-c'));
    storage.release();
    await pending;
    expect(storage.stored()?.owner).toBe('account-b');
  });

  it('reports locked storage and opens once the device is unlocked', async () => {
    expect.hasAssertions();
    const session = account(connected('account-a'));
    const storage = createSyntheticDrafts(session.productAccount);
    let locked = true;
    const drafts = createDrafts(
      {
        ...storage.native,
        openDrafts: () =>
          // oxlint-disable-next-line vitest/no-conditional-in-test -- Storage stays locked until the device unlocks.
          locked
            ? Promise.reject(
                Object.assign(new Error('locked'), { code: 'locked' }),
              )
            : storage.native.openDrafts(),
      },
      session.registration,
    );
    await drafts.load();
    expect(drafts.getSnapshot()).toStrictEqual({ kind: 'locked' });
    locked = false;
    await drafts.load();
    expect(ready(drafts.getSnapshot()).drafts).toStrictEqual([]);
  });
  /* oxlint-enable vitest/max-expects */
});

describe('adding files and images to Drafts', () => {
  /* oxlint-disable vitest/max-expects -- Each journey proves one asset path end to end. */
  const file = (uri: string, name: string, type = 'application/pdf') =>
    ({ name, type, source: { kind: 'file', uri } }) as const;

  // A store, its storage and a new Draft from alex's mailbox.
  const opened = async () => {
    const session = account(connected('account-a'));
    const storage = createSyntheticDrafts(session.productAccount);
    const drafts = createDrafts(storage.native, session.registration);
    await drafts.load();
    const id = present(await drafts.create(alex), 'a new Draft');
    const draft = () => present(draftOf(drafts.getSnapshot(), id), 'the Draft');
    return { session, storage, drafts, id, draft };
  };

  it('places, removes and restores an inline image with the text around it', () => {
    expect.hasAssertions();
    const image = {
      id: 'image0001',
      name: 'chart.png',
      type: 'image/png',
      state: 'importing',
    } as const;
    const before = typed(emptyDocument, 'Before after');
    const inserted = insertImage(before, { start: 7, end: 7 }, image);
    expect(displayOf(inserted.document).text).toBe(
      `Before ${imageCharacter}after`,
    );
    expect(inserted.selection).toStrictEqual({ start: 8, end: 8 });
    expect(imagesOf(inserted.document)).toStrictEqual([image]);
    // The stored form round-trips, and typed text around it keeps the reference.
    const encoded = Schema.encodeSync(
      Schema.fromJsonString(SemanticDocumentSchema),
    )(inserted.document);
    expect(
      Schema.decodeSync(Schema.fromJsonString(SemanticDocumentSchema))(encoded),
    ).toStrictEqual(inserted.document);
    const typedAround = applyText(
      inserted.document,
      `Before ${imageCharacter}and after`,
    ).document;
    expect(imagesOf(typedAround)).toStrictEqual([image]);
    // A typed or pasted replacement character never becomes an image.
    const pasted = applyText(before, `Before ${imageCharacter}after`).document;
    expect(imagesOf(pasted)).toStrictEqual([]);
    expect(displayOf(pasted).text).toBe('Before after');
    // Deleting the character removes the image; Undo restores the same reference.
    const history = record(
      historyOf(typedAround),
      typed(typedAround, 'Before and after'),
    );
    expect(imagesOf(history.present)).toStrictEqual([]);
    expect(imagesOf(undo(history).present)).toStrictEqual([image]);
    // Previews leave images out, and a body with only an image is not empty.
    expect(previewOf(inserted.document)).toBe('Before after');
    expect(
      isEmptyDraft({
        id: 'd',
        connection: alex.id,
        from: alex.address,
        to: [],
        cc: [],
        bcc: [],
        subject: '',
        body: insertImage(emptyDocument, { start: 0, end: 0 }, image).document,
        updatedAt: 0,
      }),
    ).toBe(false);
  });

  it('keeps an inline image display width through formatting, typing, line breaks and storage', () => {
    expect.hasAssertions();
    const image = {
      id: 'image0001',
      name: 'room.png',
      type: 'image/png',
      state: 'importing',
    } as const;
    const sized: SemanticDocument = [
      {
        kind: 'paragraph',
        spans: [
          { text: 'Before ' },
          { text: imageCharacter, image, width: 320 },
          { text: 'after' },
        ],
      },
    ];
    const bold = toggleMark(sized, { start: 0, end: 13 }, 'bold');
    const typedAround = applyText(
      bold,
      `Before and\n${imageCharacter}after`,
    ).document;
    const codec = Schema.fromJsonString(SemanticDocumentSchema);
    expect({
      bold: bold[0].spans[1],
      typed: typedAround.map(({ spans }) => spans.map(({ text }) => text)),
      image: typedAround[1]?.spans[0],
      stored: Schema.decodeSync(codec)(Schema.encodeSync(codec)(typedAround)),
    }).toStrictEqual({
      bold: { text: imageCharacter, image, width: 320, marks: ['bold'] },
      typed: [['Before and'], [imageCharacter, 'after']],
      image: { text: imageCharacter, image, width: 320, marks: ['bold'] },
      stored: typedAround,
    });
    // Only the Small, Medium and Large widths are stored.
    expect(
      Schema.is(SemanticDocumentSchema)([
        {
          kind: 'paragraph',
          spans: [{ text: imageCharacter, image, width: 500 }],
        },
      ]),
    ).toBe(false);
  });

  it('sets the display width of every use of an inline image, and reads it only when they share one', () => {
    expect.hasAssertions();
    const image = {
      id: 'image0001',
      name: 'room.png',
      type: 'image/png',
      state: 'cancelled',
    } as const;
    const mixed: SemanticDocument = [
      {
        kind: 'paragraph',
        spans: [
          { text: imageCharacter, image, width: 320 },
          { text: ' and ' },
          { text: imageCharacter, image, marks: ['bold'] },
        ],
      },
    ];
    const medium = withImageWidth(mixed, image.id, 640);
    expect({
      mixed: imageWidthOf(mixed, image.id),
      medium: imageWidthOf(medium, image.id),
      original: imageWidthOf(
        withImageWidth(medium, image.id, undefined),
        image.id,
      ),
      absent: imageWidthOf(mixed, 'image0002'),
      unchanged: withImageWidth(medium, image.id, 640) === medium,
      spans: medium[0]?.spans,
    }).toStrictEqual({
      mixed: null,
      medium: 640,
      original: undefined,
      absent: null,
      unchanged: true,
      spans: [
        { text: imageCharacter, image, width: 640 },
        { text: ' and ' },
        { text: imageCharacter, image, width: 640, marks: ['bold'] },
      ],
    });
  });

  it('stores verified bytes under the Draft through relaunch, Undo and deletion', async () => {
    expect.hasAssertions();
    const { session, storage, drafts, id, draft } = await opened();
    storage.addFile('file:///plan.pdf', 'plan bytes');
    storage.addFile('file:///chart.png', 'chart bytes');
    const attachment = drafts.prepare({
      name: ' plan.pdf ',
      type: 'application/pdf',
    });
    const image = drafts.prepare({ name: 'chart.png', type: 'image/png' });
    expect(attachment.name).toBe('plan.pdf');
    const created = draft();
    await drafts.update(
      {
        ...created,
        attachments: [attachment],
        body: insertImage(textOf(created.body), { start: 0, end: 0 }, image)
          .document,
      },
      created,
    );
    expect(unsendableAssets(draft())).toHaveLength(2);
    await Promise.all([
      drafts.importAsset(attachment, { kind: 'file', uri: 'file:///plan.pdf' }),
      drafts.importAsset(image, { kind: 'file', uri: 'file:///chart.png' }),
    ]);
    const [stored, inline] = assetsOf(draft());
    expect(stored).toMatchObject({ state: 'complete', size: 10 });
    expect(inline).toMatchObject({ id: image.id, state: 'complete', size: 11 });
    expect(unsendableAssets(draft())).toStrictEqual([]);
    expect(storage.assets().toSorted()).toStrictEqual(
      [attachment.id, image.id].toSorted(),
    );
    // The document names the asset; its bytes never enter it.
    expect(storage.stored()?.document).toContain(attachment.id);
    expect(storage.stored()?.document).not.toContain('plan bytes');

    // Removing the image keeps its bytes for Undo while the Draft exists in this session.
    const complete = draft();
    const removed = { ...complete, body: typed(textOf(complete.body), '') };
    await drafts.update(removed, complete);
    expect(storage.assets()).toContain(image.id);
    await drafts.update(complete, removed);
    await expect(drafts.readAsset(completed(inline))).resolves.toStrictEqual({
      kind: 'ready',
      uri: `data:image/png;base64,${btoa('chart bytes')}`,
    });

    // After a relaunch, the reopened Draft keeps both. An image removed then stays for Undo
    // until the next relaunch, whose first save removes it.
    const relaunch = async () => {
      storage.relaunch();
      const store = createDrafts(storage.native, session.registration);
      await store.load();
      return store;
    };
    let relaunched = await relaunch();
    const reopened = present(
      draftOf(relaunched.getSnapshot(), id),
      'the reopened Draft',
    );
    expect(assetsOf(reopened)).toStrictEqual(assetsOf(complete));
    const withoutImage = {
      ...reopened,
      body: typed(textOf(reopened.body), ''),
    };
    await relaunched.update(withoutImage, reopened);
    expect(storage.assets()).toHaveLength(2);
    relaunched = await relaunch();
    await relaunched.update({ ...withoutImage, subject: 'Plan' }, withoutImage);
    expect(storage.assets()).toStrictEqual([attachment.id]);

    // Discarding the Draft removes its bytes with it.
    await expect(relaunched.discard(id)).resolves.toBe(true);
    expect(storage.assets()).toStrictEqual([]);
  });

  it('keeps cancelled, failed and interrupted imports out of what can be sent', async () => {
    expect.hasAssertions();
    const { session, storage, drafts, id, draft } = await opened();
    storage.addFile('file:///large.mov', 'movie');
    storage.addFile('file:///notes.txt', 'notes');
    const cancelling = drafts.prepare({
      name: 'large.mov',
      type: 'video/quicktime',
    });
    const failing = drafts.prepare({ name: 'missing.txt', type: 'text/plain' });
    const created = draft();
    await drafts.update(
      { ...created, attachments: [cancelling, failing] },
      created,
    );

    // Cancelling while native code copies leaves the asset cancelled and discards its bytes.
    storage.holdImports();
    const copying = drafts.importAsset(cancelling, {
      kind: 'file',
      uri: 'file:///large.mov',
    });
    expect(drafts.getImports().has(cancelling.id)).toBe(true);
    await drafts.cancelImport(cancelling.id);
    expect(drafts.getImports().has(cancelling.id)).toBe(false);
    storage.releaseImports();
    await copying;
    expect(assetsOf(draft())[0]).toMatchObject({ state: 'cancelled' });
    expect(storage.assets()).toStrictEqual([]);

    // Unreadable source bytes fail the import once its bytes are discarded; until then it reads
    // as importing, never as neither importing nor failed, and Try Again waits.
    const seen: Array<
      Readonly<{ state: string; importing: boolean; retry: boolean }>
    > = [];
    const discard = vi
      .spyOn(storage.native, 'discardDraftAsset')
      .mockImplementationOnce(() => {
        seen.push({
          state: present(assetsOf(draft())[1], 'the failing file').state,
          importing: drafts.getImports().has(failing.id),
          retry: drafts.getRetries().has(failing.id),
        });
        return Promise.resolve({});
      });
    await drafts.importAsset(failing, {
      kind: 'file',
      uri: 'file:///missing.txt',
    });
    discard.mockRestore();
    expect(seen).toStrictEqual([
      { state: 'importing', importing: true, retry: false },
    ]);
    expect(assetsOf(draft())[1]).toMatchObject({ state: 'failed' });
    // Bytes written before native code rejected the import are discarded, so they never hold
    // the Outgoing Content Store's space until relaunch.
    storage.failNextImportAfterWrite('locked');
    await drafts.importAsset(failing, {
      kind: 'file',
      uri: 'file:///notes.txt',
    });
    expect(storage.assets()).toStrictEqual([]);
    expect(unsendableAssets(draft()).map(({ state }) => state)).toStrictEqual([
      'cancelled',
      'failed',
    ]);

    // An import that a relaunch interrupts stays importing, and its stray bytes never survive.
    const interrupted = drafts.prepare({
      name: 'notes.txt',
      type: 'text/plain',
    });
    const current = draft();
    await drafts.update(
      {
        ...current,
        // This Draft has attachments only, so its assets are its attachments.
        attachments: [...assetsOf(current), interrupted],
      },
      current,
    );
    await storage.native.importDraftAsset('account-a', interrupted.id, {
      kind: 'file',
      uri: 'file:///notes.txt',
    });
    storage.relaunch();
    const relaunched = createDrafts(storage.native, session.registration);
    await relaunched.load();
    expect(relaunched.getImports().size).toBe(0);
    const reopened = present(
      draftOf(relaunched.getSnapshot(), id),
      'the reopened Draft',
    );
    expect(assetsOf(reopened)[2]).toMatchObject({ state: 'importing' });
    await relaunched.update({ ...reopened, subject: 'Notes' }, reopened);
    expect(storage.assets()).toStrictEqual([]);
    expect(unsendableAssets(reopened)).toHaveLength(3);
  });

  it('reads a failed file again on Try Again, deleting its copy once no Draft lists it', async () => {
    expect.hasAssertions();
    const { storage, drafts, id, draft } = await opened();
    const pick = { kind: 'file', uri: 'file:///notes.txt' } as const;
    storage.addFile(pick.uri, 'notes');
    const attachFailing = async (target: string, code: string) => {
      const asset = drafts.prepare({ name: 'notes.txt', type: 'text/plain' });
      const before = present(
        draftOf(drafts.getSnapshot(), target),
        'the Draft',
      );
      await drafts.update(
        { ...before, attachments: [...assetsOf(before), asset] },
        before,
      );
      storage.failNextImport(code);
      await drafts.importAsset(asset, pick, { keep: true });
      return asset;
    };

    // A failed import keeps the picked copy, and Try Again adds it without a picker.
    const retried = await attachFailing(id, 'locked');
    expect(assetsOf(draft())[0]).toStrictEqual({
      ...retried,
      state: 'failed',
    });
    expect(drafts.getRetries().has(retried.id)).toBe(true);
    storage.holdImports();
    const retrying = drafts.retryImport(retried.id);
    await vi.waitFor(() => {
      expect(assetsOf(draft())[0]).toMatchObject({ state: 'importing' });
    });
    expect(drafts.getImports().has(retried.id)).toBe(true);
    storage.releaseImports();
    await expect(retrying).resolves.toBe(true);
    expect(assetsOf(draft())[0]).toMatchObject({ state: 'complete' });
    expect(drafts.getRetries().size).toBe(0);
    await expect(drafts.retryImport(retried.id)).resolves.toBe(false);
    expect(storage.discardedPicks()).toStrictEqual([]);

    // Removing a failed file deletes its copy at once.
    const removed = await attachFailing(id, 'locked');
    const before = draft();
    await drafts.update(
      {
        ...before,
        attachments: assetsOf(before).filter(
          ({ id: each }) => each !== removed.id,
        ),
      },
      before,
    );
    expect(drafts.getRetries().size).toBe(0);
    expect(storage.discardedPicks()).toStrictEqual([pick.uri]);

    // A failed file its Draft still lists keeps its copy when another Draft is created, and
    // discarding its Draft deletes it, also while an editor holds that Draft.
    const kept = await attachFailing(id, 'locked');
    const other = present(await drafts.create(alex), 'another Draft');
    expect([...drafts.getRetries()]).toStrictEqual([kept.id]);
    const editor = vi.fn<(id: string) => void>();
    drafts.hold(id, editor);
    await expect(drafts.discard(id)).resolves.toBe(true);
    expect(drafts.getRetries().size).toBe(0);
    expect(storage.discardedPicks()).toStrictEqual([pick.uri, pick.uri]);
    drafts.release(editor);

    // A failed file only an open editor shows, before it saved, keeps its copy until that editor
    // removes it or closes.
    const shown = present(draftOf(drafts.getSnapshot(), other), 'the Draft');
    let history: readonly Draft[] = [];
    const showing = vi.fn<(id: string) => void>();
    drafts.hold(other, showing);
    const stop = drafts.onSettle((asset, next) => {
      history = history.map((each) => withAsset(each, asset, next));
      return history;
    });
    const failUnsaved = async () => {
      const unsaved = drafts.prepare({ name: 'notes.txt', type: 'text/plain' });
      history = [{ ...shown, attachments: [unsaved] }];
      storage.failNextImport('locked');
      await drafts.importAsset(unsaved, pick, { keep: true });
      expect([...drafts.getRetries()]).toStrictEqual([unsaved.id]);
      return unsaved;
    };
    const removedUnsaved = await failUnsaved();
    // A Cancel that arrives once the import failed leaves Try Again in place.
    await expect(drafts.cancelImport(removedUnsaved.id)).resolves.toBe(false);
    expect([...drafts.getRetries()]).toStrictEqual([removedUnsaved.id]);
    await expect(
      drafts.cancelImport(removedUnsaved.id, { removed: true }),
    ).resolves.toBe(false);
    expect(drafts.getRetries().size).toBe(0);
    expect(storage.discardedPicks()).toHaveLength(3);
    await failUnsaved();
    expect(storage.discardedPicks()).toHaveLength(3);
    stop();
    drafts.release(showing);
    expect(drafts.getRetries().size).toBe(0);
    expect(storage.discardedPicks()).toHaveLength(4);

    // A client without Try Again keeps no copy of a failed file.
    const plain = drafts.prepare({ name: 'notes.txt', type: 'text/plain' });
    const listing = present(draftOf(drafts.getSnapshot(), other), 'the Draft');
    await drafts.update({ ...listing, attachments: [plain] }, listing);
    storage.failNextImport('locked');
    await drafts.importAsset(plain, pick);
    expect(drafts.getRetries().size).toBe(0);
    expect(storage.discardedPicks()).toHaveLength(5);

    // A file too large for Drafts can't be tried again, so its copy goes at once.
    await attachFailing(other, 'too-large');
    expect(drafts.getRetries().size).toBe(0);
    expect(storage.discardedPicks()).toHaveLength(6);

    // An import that fails after its Draft was discarded leaves no copy behind.
    const asset = drafts.prepare({ name: 'notes.txt', type: 'text/plain' });
    const last = present(draftOf(drafts.getSnapshot(), other), 'the Draft');
    await drafts.update({ ...last, attachments: [asset] }, last);
    storage.holdImports();
    storage.failNextImport('locked');
    const importing = drafts.importAsset(asset, pick, { keep: true });
    await expect(drafts.discard(other)).resolves.toBe(true);
    storage.releaseImports();
    await importing;
    expect(drafts.getRetries().size).toBe(0);
    expect(storage.discardedPicks()).toHaveLength(7);
  });

  it('names why each file was left out, and downloads a forwarded attachment again on Try Again', async () => {
    expect.hasAssertions();
    const { storage, drafts, id, draft } = await opened();
    const mailbox = {
      connection: alex.id,
      address: alex.address,
      generation: 'generation-1',
    };
    // A Downloaded Attachment no longer on this device, and a forward whose file didn't download.
    storage.failNextImport('attachment-missing');
    await drafts.attach(id, [
      {
        name: 'invoice.pdf',
        type: 'application/pdf',
        source: { kind: 'received', mailbox, file: 'downloaded-file' },
      },
    ]);
    const release = vi.fn<() => void>();
    // The Draft store downloads the forwarded file first, which fails, then again on Try Again.
    const download = vi
      .fn<Download>(async () => {
        storage.addFile('downloaded-again', 'plan');
        return {
          source: {
            kind: 'received',
            mailbox,
            file: 'downloaded-again',
          } satisfies AssetSource,
          release,
        };
      })
      .mockResolvedValueOnce({
        source: { kind: 'unavailable' },
        release: () => undefined,
      });
    const plan = drafts.prepare({
      name: 'plan.key',
      type: 'application/x-iwork-keynote-sffkey',
    });
    await drafts.fill(
      id,
      (each) => ({ ...each, attachments: [...assetsOf(each), plan] }),
      [{ asset: plan, source: { kind: 'unavailable' }, download, keep: true }],
    );
    await vi.waitFor(() => {
      expect(assetsOf(draft())).toMatchObject([
        { state: 'failed', notDownloaded: true },
        { state: 'failed', notDownloaded: true },
      ]);
    });
    expect(leftOutQuestion(english, draft(), new Set())?.detail).toBe(
      'invoice.pdf couldn’t be downloaded and plan.key couldn’t be downloaded. No attachments will be sent.',
    );

    // Reading the same missing file again can't succeed; downloading the forward again can.
    expect([...drafts.getRetries()]).toStrictEqual([plan.id]);
    await expect(drafts.retryImport(plan.id)).resolves.toBe(true);
    expect(download).toHaveBeenCalledTimes(2);
    expect(release).toHaveBeenCalledWith();
    expect(assetsOf(draft())[1]).toMatchObject({ state: 'complete', size: 4 });
  });

  it('keeps Try Again for a forwarded attachment whose download again failed', async () => {
    expect.hasAssertions();
    const { drafts, id, draft } = await opened();
    const download = vi.fn<Download>(async () => {
      throw new Error('cached body unreadable');
    });
    const plan = drafts.prepare({ name: 'plan.key', type: 'application/pdf' });
    await drafts.fill(
      id,
      (each) => ({ ...each, attachments: [...assetsOf(each), plan] }),
      [{ asset: plan, source: { kind: 'unavailable' }, download, keep: true }],
    );
    await vi.waitFor(() => {
      expect(assetsOf(draft())).toMatchObject([{ state: 'failed' }]);
    });

    await expect(drafts.retryImport(plan.id)).resolves.toBe(true);
    expect(download).toHaveBeenCalledWith(expect.any(Function));
    expect(assetsOf(draft())).toMatchObject([
      { state: 'failed', notDownloaded: true },
    ]);
    expect([...drafts.getRetries()]).toStrictEqual([plan.id]);
  });

  it('copies nothing of a forwarded attachment cancelled while it downloads', async () => {
    expect.hasAssertions();
    const { storage, drafts, id, draft } = await opened();
    const fetched = Promise.withResolvers<undefined>();
    const release = vi.fn<() => void>();
    const download = vi.fn<Download>(async () => {
      await fetched.promise;
      storage.addFile('downloaded', 'plan');
      return {
        source: {
          kind: 'received',
          mailbox: {
            connection: alex.id,
            address: alex.address,
            generation: 'generation-1',
          },
          file: 'downloaded',
        } satisfies AssetSource,
        release,
      };
    });
    const imports = vi.spyOn(storage.native, 'importDraftAsset');
    const plan = drafts.prepare({ name: 'plan.key', type: 'application/pdf' });
    await drafts.fill(
      id,
      (each) => ({ ...each, attachments: [...assetsOf(each), plan] }),
      [{ asset: plan, source: { kind: 'unavailable' }, download, keep: true }],
    );
    await vi.waitFor(() => {
      expect(download).toHaveBeenCalledWith(expect.any(Function));
    });
    const report = (received: number) => {
      download.mock.calls[0]?.[0]?.(received, 4);
    };
    report(2);
    expect(drafts.getDownloads().get(plan.id)).toStrictEqual({
      received: 2,
      size: 4,
    });
    // Cancelling forgets the download's progress, and a later report from it shows nothing.
    await expect(drafts.cancelImport(plan.id)).resolves.toBe(true);
    expect(drafts.getDownloads().has(plan.id)).toBe(false);
    report(3);
    expect(drafts.getDownloads().has(plan.id)).toBe(false);
    fetched.resolve(undefined);
    await vi.waitFor(() => {
      expect(release).toHaveBeenCalledWith();
    });
    expect(assetsOf(draft())).toMatchObject([{ state: 'cancelled' }]);
    expect(imports).not.toHaveBeenCalled();
  });

  it('releases each received file once it is added or can no longer be tried again', async () => {
    expect.hasAssertions();
    const { session, storage, drafts, id, draft } = await opened();
    const received = (file: string, keep?: true, from = alex) => {
      const mailbox = {
        connection: from.id,
        address: from.address,
        generation: 'generation-1',
      };
      storage.addFile(file, 'bytes');
      const release = vi.fn<() => void>();
      return {
        release,
        file: {
          name: `${file}.txt`,
          type: 'text/plain',
          source: { kind: 'received', mailbox, file } satisfies AssetSource,
          release,
          keep,
        },
      };
    };
    // One file of a forward failing keeps only its own file for Try Again.
    const failing = received('failing', true);
    const added = received('added', true);
    storage.failNextImport('locked');
    await drafts.attach(id, [failing.file, added.file]);
    await vi.waitFor(() => {
      expect(assetsOf(draft()).map(({ state }) => state)).toStrictEqual([
        'failed',
        'complete',
      ]);
    });
    expect(added.release).toHaveBeenCalledWith();
    expect(failing.release).not.toHaveBeenCalled();
    // Removing it from the Draft releases it.
    const listed = draft();
    await drafts.update(
      { ...listed, attachments: assetsOf(listed).slice(1) },
      listed,
    );
    await vi.waitFor(() => {
      expect(failing.release).toHaveBeenCalledWith();
    });

    // Try Again never adds a file whose mailbox moved into another Mail Profile meanwhile.
    const moved = received('moved', true, other);
    storage.failNextImport('locked');
    await drafts.attach(id, [moved.file]);
    await vi.waitFor(() => {
      expect(drafts.getRetries().size).toBe(1);
    });
    session.change(
      connected('account-a', [alex, { ...other, profile: 'personal' }]),
    );
    const [retried] = [...drafts.getRetries()];
    await drafts.retryImport(present(retried, 'the failed file'));
    expect(assetsOf(draft()).at(-1)).toMatchObject({ state: 'failed' });
    expect(moved.release).toHaveBeenCalledWith();
    expect(storage.assets()).toHaveLength(1);
    // Nor one whose mailbox moves while its file is read.
    session.change(connected('account-a', [alex, other]));
    const moving = received('moving', true, other);
    storage.failNextImport('locked');
    await drafts.attach(id, [moving.file]);
    await vi.waitFor(() => {
      expect(drafts.getRetries().size).toBe(1);
    });
    storage.holdImports();
    const native = vi.spyOn(storage.native, 'importDraftAsset');
    const [reading] = [...drafts.getRetries()];
    const retrying = drafts.retryImport(present(reading, 'the failed file'));
    await vi.waitFor(() => {
      expect(native).toHaveBeenCalledWith(
        expect.anything(),
        reading,
        expect.anything(),
      );
    });
    native.mockRestore();
    session.change(
      connected('account-a', [alex, { ...other, profile: 'personal' }]),
    );
    storage.releaseImports();
    await retrying;
    expect(assetsOf(draft()).at(-1)).toMatchObject({ state: 'failed' });
    expect(moving.release).toHaveBeenCalledWith();
    expect(storage.assets()).toHaveLength(1);

    // A client without Try Again keeps no failed file, nor downloads a forward again.
    const plain = received('plain');
    const download = vi.fn<Download>();
    const forwarded = drafts.prepare({ name: 'plain.txt', type: 'text/plain' });
    storage.failNextImport('locked');
    await drafts.fill(
      id,
      (each) => ({ ...each, attachments: [...assetsOf(each), forwarded] }),
      [
        {
          asset: forwarded,
          source: plain.file.source,
          download,
          release: plain.release,
        },
      ],
    );
    await vi.waitFor(() => {
      expect(plain.release).toHaveBeenCalledWith();
    });
    expect(drafts.getRetries().size).toBe(0);
    expect(download).not.toHaveBeenCalled();
  });

  it('refuses files over the limits and reports damaged or missing bytes', async () => {
    expect.hasAssertions();
    const session = account(connected('account-a'));
    const storage = createSyntheticDrafts(session.productAccount, {
      outgoingLimit: 600,
    });
    const drafts = createDrafts(storage.native, session.registration);
    await drafts.load();
    const id = await drafts.create(alex);
    storage.addFile('file:///big.bin', 'x'.repeat(400));
    storage.addFile('file:///small.txt', 'small');
    const big = drafts.prepare({ name: 'big.bin', type: '' });
    const small = drafts.prepare({ name: 'small.txt', type: 'text/plain' });
    const created = present(draftOf(drafts.getSnapshot(), id), 'the Draft');
    await drafts.update({ ...created, attachments: [big, small] }, created);
    // The Outgoing Content Store refuses rather than evicting anything.
    await drafts.importAsset(big, { kind: 'file', uri: 'file:///big.bin' });
    await drafts.importAsset(small, { kind: 'file', uri: 'file:///small.txt' });
    const [refused, stored] = assetsOf(
      present(draftOf(drafts.getSnapshot(), id), 'the Draft'),
    );
    const kept = completed(stored);
    expect(refused).toMatchObject({ state: 'failed', reason: 'too-large' });
    // An attachment's bytes verify without crossing the bridge; an image returns a thumbnail.
    await expect(
      drafts.readAsset(kept, { preview: false }),
    ).resolves.toStrictEqual({ kind: 'verified' });
    // An empty verification reply cannot stand in for requested image bytes.
    const read = vi
      .spyOn(storage.native, 'readDraftAsset')
      .mockResolvedValueOnce({});
    await expect(drafts.readAsset(kept)).resolves.toStrictEqual({
      kind: 'damaged',
    });
    // Verified bytes without a decodable thumbnail are explicit, distinct from a malformed reply.
    read.mockResolvedValueOnce({ uri: null });
    await expect(drafts.readAsset(kept)).resolves.toStrictEqual({
      kind: 'verified',
    });
    // A thumbnail carries the full image's pixel size; a size that is not one is refused.
    read.mockResolvedValueOnce({
      uri: 'data:image/png;base64,AA==',
      width: 4032,
      height: 2688,
    });
    await expect(drafts.readAsset(kept)).resolves.toStrictEqual({
      kind: 'ready',
      uri: 'data:image/png;base64,AA==',
      dimensions: { width: 4032, height: 2688 },
    });
    read.mockResolvedValueOnce({
      uri: 'data:image/png;base64,AA==',
      width: 0,
      height: 2688,
    });
    await expect(drafts.readAsset(kept)).resolves.toStrictEqual({
      kind: 'damaged',
    });
    read.mockRestore();
    // Damaged bytes and bytes the device lost read as unavailable, never as the file.
    storage.damage(kept.id);
    await expect(drafts.readAsset(kept)).resolves.toStrictEqual({
      kind: 'damaged',
    });
    await expect(
      drafts.readAsset({ ...kept, id: 'notstored0' }),
    ).resolves.toStrictEqual({ kind: 'missing' });
  });

  it('keeps a Draft, its sender choices and received files within its Mail Profile', async () => {
    expect.hasAssertions();
    // Multiple Profiles cannot be created yet; a test lists one connection in a second Profile.
    const personal = {
      id: 'connection-personal',
      address: 'personal@example.invalid',
      profile: 'personal',
    };
    const { session, storage, drafts, id, draft } = await opened();
    session.change(connected('account-a', [alex, other, personal]));
    const listed = session.mailboxes();
    // A Draft from alex may send only from its own Profile's connections.
    expect(profileOf(draft().connection, listed)).toBe(defaultProfile);
    expect(
      sendingMailboxes(listed, profileOf(draft().connection, listed)).map(
        ({ id: each }) => each,
      ),
    ).toStrictEqual([alex.id, other.id]);

    // The store refuses moving the Draft into another Profile, as editors can ask first, and keeps
    // a same-Profile choice.
    const before = draft();
    expect(drafts.declines(withSender(before, personal), before)).toBe(true);
    expect(drafts.declines(withSender(before, other), before)).toBe(false);
    // A version unchanged from the one it edits stores nothing, so it is never declined.
    const elsewhere = withSender(before, personal);
    expect(drafts.declines({ ...elsewhere }, elsewhere)).toBe(false);
    await drafts.update(withSender(before, personal), before);
    expect(draft().connection).toBe(alex.id);
    await drafts.update(withSender(before, other), before);
    expect(draft().connection).toBe(other.id);

    // A file received in another Profile never enters this Draft.
    storage.addFile('downloaded-file', 'received bytes');
    const received = {
      name: 'invoice.pdf',
      type: 'application/pdf',
      source: {
        kind: 'received',
        mailbox: {
          connection: personal.id,
          address: personal.address,
          generation: 'generation-1',
        },
        file: 'downloaded-file',
      },
    } as const;
    await expect(drafts.attach(id, [received])).resolves.toBe(false);
    expect(assetsOf(draft())).toStrictEqual([]);
    expect(storage.assets()).toStrictEqual([]);
    // Nor does a fill that moves the Draft into that Profile while bringing its own Profile's file.
    const ownFile = {
      ...received.source,
      mailbox: { ...received.source.mailbox, connection: other.id },
    };
    await expect(
      drafts.fill(id, (each) => withSender(each, personal), [
        {
          asset: {
            id: 'asset0001',
            name: 'a.pdf',
            type: 'application/pdf',
            state: 'importing',
          },
          source: ownFile,
        },
      ]),
    ).resolves.toBe(false);
    expect(draft().connection).toBe(other.id);
    expect(storage.assets()).toStrictEqual([]);

    // Attaching it from the reader starts a Draft in the reader's Profile, and none when that
    // Profile cannot send, rather than falling back to another Profile's sender.
    const saved = {
      name: 'invoice.pdf',
      type: 'application/pdf',
      address: personal.address,
      generation: 'generation-1',
      file: 'downloaded-file',
      release: () => undefined,
    };
    const navigation = createComposerNavigation();
    const started = present(
      await navigation.attachReceived(drafts, {
        mailbox: personal.id,
        mailboxes: listed,
        saved: () => Promise.resolve(saved),
      }),
      'a Draft in the personal Profile',
    );
    const personalDraft = present(
      draftOf(drafts.getSnapshot(), started),
      'the personal Draft',
    );
    expect(personalDraft.connection).toBe(personal.id);
    await vi.waitFor(() => {
      expect(assetsOf(personalDraft)).toHaveLength(1);
    });
    session.change(
      connected('account-a', [
        alex,
        other,
        { ...personal, state: 'authorization' },
      ]),
    );
    const count = draftsOf(drafts.getSnapshot()).length;
    await expect(
      navigation.attachReceived(drafts, {
        mailbox: personal.id,
        mailboxes: session.mailboxes(),
        saved: () => Promise.resolve(saved),
      }),
    ).resolves.toBeUndefined();
    expect(draftsOf(drafts.getSnapshot())).toHaveLength(count);

    // A late edit to a deleted Draft keeps its content as a copy only within the same Profile.
    const last = draft();
    await drafts.discard(id);
    await drafts.update(
      { ...withSender(last, personal), subject: 'Moved' },
      last,
    );
    expect(
      draftsOf(drafts.getSnapshot()).filter(
        ({ subject }) => subject === 'Moved',
      ),
    ).toStrictEqual([]);
    await drafts.update({ ...last, subject: 'Kept' }, last);
    expect(
      draftsOf(drafts.getSnapshot()).find(({ subject }) => subject === 'Kept'),
    ).toMatchObject({ connection: other.id, conflict: true });
  });

  it('copies a received attachment without keeping its mailbox, and only for its account', async () => {
    expect.hasAssertions();
    const { session, storage, drafts, id, draft } = await opened();
    storage.addFile('downloaded-file', 'received bytes');
    // The attachment came from another mailbox than the Draft sends from.
    const received = {
      name: 'invoice.pdf',
      type: 'application/pdf',
      source: {
        kind: 'received',
        mailbox: {
          connection: other.id,
          address: other.address,
          generation: 'generation-1',
        },
        file: 'downloaded-file',
      },
    } as const;
    await drafts.attach(id, [received]);
    await vi.waitFor(() => {
      expect(assetsOf(draft())[0]).toMatchObject({
        state: 'complete',
        size: 14,
      });
    });
    expect(storage.stored()?.document).not.toContain(other.id);
    expect(storage.stored()?.document).not.toContain('generation-1');
    expect(storage.stored()?.document).not.toContain('downloaded-file');

    // Another Product Account neither reads nor keeps the first account's bytes.
    const asset = completed(assetsOf(draft())[0]);
    await expect(drafts.save()).resolves.toBe(true);
    session.change(connected('account-b'));
    await drafts.load();
    await expect(drafts.readAsset(asset)).resolves.toStrictEqual({
      kind: 'damaged',
    });
    await drafts.create(alex);
    expect(storage.assets()).toStrictEqual([]);
    // Picking files that the person dismissed adds nothing.
    await expect(drafts.pick('files')).resolves.toStrictEqual([]);
    // One pick adds at most twenty files; the store gives back the copies past that.
    storage.pickNext(
      'files',
      Array.from({ length: 23 }, (_, index) => ({
        uri: `file:///${index}.txt`,
        name: `${index}.txt`,
        type: 'text/plain',
      })),
    );
    await expect(drafts.pick('files')).resolves.toHaveLength(20);
    // A file over the per-file limit is listed without a copy and fails as too large.
    storage.pickNext('photos', [
      { name: 'huge.heic', type: 'image/heic', oversized: 'true' },
    ]);
    const [huge] = await drafts.pick('photos');
    expect(huge).toStrictEqual({
      name: 'huge.heic',
      type: 'image/heic',
      source: { kind: 'oversized' },
    });
    expect(storage.discardedPicks()).toStrictEqual([
      'file:///20.txt',
      'file:///21.txt',
      'file:///22.txt',
    ]);
    // Adding it fails at once as too large, without asking native code to read it.
    const target = present(await drafts.create(alex), 'a Draft');
    await drafts.attach(target, [present(huge, 'the oversized pick')]);
    await vi.waitFor(() => {
      expect(
        assetsOf(
          present(draftOf(drafts.getSnapshot(), target), 'the Draft'),
        )[0],
      ).toMatchObject({ state: 'failed', reason: 'too-large' });
    });
    // Insert Image uses the same refused representation inside the body.
    const before = present(draftOf(drafts.getSnapshot(), target), 'the Draft');
    const prepared = prepareFiles(before, {
      selection: { start: 0, end: 0 },
      files: [present(huge, 'the oversized pick')],
      inline: true,
    });
    await drafts.update(prepared.draft, before);
    for (const { asset, file: picked } of prepared.imports) {
      await drafts.importAsset(asset, picked.source);
    }
    const refused = present(draftOf(drafts.getSnapshot(), target), 'the Draft');
    expect(imagesOf(textOf(refused.body))).toHaveLength(1);
    expect(imagesOf(textOf(refused.body))[0]).toMatchObject({
      state: 'failed',
      reason: 'too-large',
    });
    expect(unsendableAssets(refused)).toHaveLength(2);
    expect(storage.assets()).toStrictEqual([]);
    storage.pickNext('photos', [
      { uri: 'file:///a.png', name: 'a.png', type: 'image/png' },
    ]);
    await expect(drafts.pick('photos')).resolves.toStrictEqual([
      file('file:///a.png', 'a.png', 'image/png'),
    ]);
  });

  it('preserves completed asset bytes for an edit racing with Draft deletion', async () => {
    expect.hasAssertions();
    const { storage, drafts, id, draft } = await opened();
    storage.addFile('file:///plan.pdf', 'plan');
    await drafts.attach(id, [file('file:///plan.pdf', 'plan.pdf')]);
    await vi.waitFor(() => {
      expect(assetsOf(draft())[0]).toMatchObject({ state: 'complete' });
    });
    const before = draft();
    storage.hold();
    const deleting = drafts.discard(id, { expected: () => before });
    await vi.waitFor(() => {
      expect(drafts.getSnapshot()).toMatchObject({ save: 'saving' });
    });
    const editing = drafts.update(
      { ...before, subject: 'Keep this version' },
      before,
    );
    storage.release();
    await Promise.all([deleting, editing]);
    const [copy] = draftsOf(drafts.getSnapshot());
    expect(copy).toMatchObject({
      conflict: true,
      subject: 'Keep this version',
    });
    expect(storage.assets()).toHaveLength(1);
    await expect(
      drafts.readAsset(completed(copy?.attachments?.[0])),
    ).resolves.toMatchObject({ kind: 'ready' });
  });

  it('drops picked files after a Product Account changes while choosing', async () => {
    expect.hasAssertions();
    const { session, storage } = await opened();
    const { promise: picked, resolve: finish } =
      Promise.withResolvers<
        ReadonlyArray<{ uri: string; name: string; type: string }>
      >();
    const drafts = createDrafts(
      { ...storage.native, pickDraftFiles: () => picked },
      session.registration,
    );
    await drafts.load();
    const choosing = drafts.pick('photos');
    session.change(connected('account-b'));
    finish([{ uri: 'file:///a.png', name: 'a.png', type: 'image/png' }]);
    await expect(choosing).resolves.toStrictEqual([]);
  });

  it('keeps a Draft chosen while a received attachment downloads again', async () => {
    expect.hasAssertions();
    const { drafts, id } = await opened();
    const navigation = createComposerNavigation();
    const count = draftsOf(drafts.getSnapshot()).length;
    // The download starts after leaving and waits until a Draft is chosen.
    const started = Promise.withResolvers<undefined>();
    const downloaded = Promise.withResolvers<undefined>();
    const creating = navigation.attachReceived(drafts, {
      mailbox: alex.id,
      mailboxes: [
        {
          ...alex,
          provider: 'gmail',
          state: 'connected' as const,
          profile: defaultProfile,
        },
      ],
      saved: async () => {
        started.resolve(undefined);
        await downloaded.promise;
        return {
          name: 'invoice.pdf',
          type: 'application/pdf',
          address: alex.address,
          generation: 'generation-2',
          file: 'downloaded-file',
          release: () => undefined,
        };
      },
    });
    await started.promise;
    await expect(navigation.leave(id)).resolves.toBe(true);
    downloaded.resolve(undefined);
    await expect(creating).resolves.toBeUndefined();
    expect(draftsOf(drafts.getSnapshot())).toHaveLength(count);
  });

  it('keeps later navigation after received-attachment preparation and fences account replacement', async () => {
    expect.hasAssertions();
    const { session, storage, drafts } = await opened();
    const navigation = createComposerNavigation();
    storage.addFile('downloaded-file', 'received');
    const saved = {
      name: 'invoice.pdf',
      type: 'application/pdf',
      address: alex.address,
      generation: 'generation-1',
      file: 'downloaded-file',
      release: () => undefined,
    };
    let attaching: () => void = () => undefined;
    // oxlint-disable-next-line promise/avoid-new -- Signals when the real attach reaches held storage.
    const prepared = new Promise<void>((resolve) => {
      attaching = resolve;
    });
    const controlled = {
      ...drafts,
      attach: async (...args: Readonly<Parameters<typeof drafts.attach>>) => {
        storage.hold();
        const result = drafts.attach(...args);
        attaching();
        return result;
      },
    };
    const creating = navigation.attachReceived(controlled, {
      mailbox: alex.id,
      mailboxes: [
        {
          ...alex,
          provider: 'gmail',
          state: 'connected' as const,
          profile: defaultProfile,
        },
      ],
      saved: () => Promise.resolve(saved),
    });
    await prepared;
    await navigation.leave();
    storage.release();
    await expect(creating).resolves.toBeUndefined();
    await drafts.save();
    expect(draftsOf(drafts.getSnapshot())).toHaveLength(2);

    // oxlint-disable-next-line promise/avoid-new -- A fresh signal fences the second attachment operation.
    const secondPrepared = new Promise<void>((resolve) => {
      attaching = resolve;
    });
    const replacement = createComposerNavigation();
    const preparing = replacement.attachReceived(controlled, {
      mailbox: alex.id,
      mailboxes: [
        {
          ...alex,
          provider: 'gmail',
          state: 'connected' as const,
          profile: defaultProfile,
        },
      ],
      saved: () => Promise.resolve(saved),
    });
    await secondPrepared;
    session.change(connected('account-b'));
    storage.release();
    await expect(preparing).resolves.toBeUndefined();
    await drafts.load();
    expect(draftsOf(drafts.getSnapshot())).toStrictEqual([]);
  });
  /* oxlint-enable vitest/max-expects */
});

describe('keeping composer recovery records', () => {
  /* oxlint-disable vitest/max-expects -- One journey proves a record's lifecycle end to end. */
  it('keeps records apart from the Drafts, with their assets, through locking, relaunch and an account change', async () => {
    expect.hasAssertions();
    const session = account(connected('account-a'));
    const storage = createSyntheticDrafts(session.productAccount);
    const relaunch = async () => {
      storage.relaunch();
      const store = createDrafts(storage.native, session.registration);
      await store.load();
      return store;
    };
    let drafts = await relaunch();
    const id = present(await drafts.create(alex), "the Draft's identifier");
    const created = present(draftOf(drafts.getSnapshot(), id), 'the Draft');
    storage.addFile('file:///plan.pdf', 'plan bytes');
    const attachment = drafts.prepare({
      name: 'plan.pdf',
      type: 'application/pdf',
    });
    await drafts.update({ ...created, attachments: [attachment] }, created);
    await drafts.importAsset(attachment, {
      kind: 'file',
      uri: 'file:///plan.pdf',
    });
    const saved = present(draftOf(drafts.getSnapshot(), id), 'the saved Draft');

    // A record holds the composer's unsaved edit; the Drafts and their document do not.
    const unsaved = {
      ...saved,
      subject: 'Unsaved plan',
      body: typed(emptyDocument, 'Unsaved notes'),
    };
    await expect(drafts.journal(unsaved)).resolves.toBe(true);
    expect(draftOf(drafts.getSnapshot(), id)?.subject).toBe('');
    expect(storage.stored()?.document).not.toContain('Unsaved');

    // After relaunches, a save that dropped the attachment keeps its bytes while the record
    // names them.
    drafts = await relaunch();
    await expect(drafts.recovered()).resolves.toStrictEqual([
      { version: unsaved },
    ]);
    const reopened = present(draftOf(drafts.getSnapshot(), id), 'the Draft');
    const dropped = { ...reopened, attachments: [] };
    await drafts.update(dropped, reopened);
    drafts = await relaunch();
    await drafts.update({ ...dropped, subject: 'Plan' }, dropped);
    expect(storage.assets()).toStrictEqual([attachment.id]);

    // While locked, the records read when storage opened stay listed and none is written, and the
    // stored one is kept; the next write stores both.
    storage.setLocked(true);
    await expect(drafts.recovered()).resolves.toStrictEqual([
      { version: unsaved },
    ]);
    const later = { ...unsaved, subject: 'Unsaved plan, later' };
    await expect(drafts.journal(later)).resolves.toBe(false);
    expect(storage.recoveryRecords().get(id)?.document).toContain(
      'Unsaved plan"',
    );
    storage.setLocked(false);
    const secondId = present(await drafts.create(alex), 'the second Draft');
    const second = { ...later, id: secondId, attachments: [] };
    await expect(drafts.journal(second)).resolves.toBe(true);
    expect([...storage.recoveryRecords().keys()]).toStrictEqual([id, secondId]);
    expect(storage.recoveryRecords().get(id)?.document).toContain('later');

    // Removing a record works while locked, and the next save then drops the bytes.
    storage.setLocked(true);
    await expect(drafts.forget(id)).resolves.toBe(true);
    storage.setLocked(false);
    expect([...storage.recoveryRecords().keys()]).toStrictEqual([secondId]);
    await drafts.update(
      { ...dropped, subject: 'Plan review' },
      { ...dropped, subject: 'Plan' },
    );
    expect(storage.assets()).toStrictEqual([]);

    // Another Product Account reads none of them, and opening its Drafts removes them.
    session.change(connected('account-b'));
    await expect(drafts.recovered()).resolves.toStrictEqual([]);
    expect(storage.recoveryRecords().size).toBe(0);
  });
  /* oxlint-enable vitest/max-expects */

  // A Draft whose next save `hold` keeps in flight, so record calls queue behind it.
  const savingDraft = async () => {
    const session = account(connected('account-a'));
    const storage = createSyntheticDrafts(session.productAccount);
    const drafts = createDrafts(storage.native, session.registration);
    await drafts.load();
    const id = present(await drafts.create(alex), "the Draft's identifier");
    const draft = present(draftOf(drafts.getSnapshot(), id), 'the Draft');
    storage.hold();
    const saving = drafts.update({ ...draft, subject: 'Saved' }, draft);
    // The records the next launch recovers.
    const recovered = async () => {
      const next = createDrafts(storage.native, session.registration);
      await next.load();
      return next.recovered();
    };
    return { storage, drafts, draft, saving, recovered, session };
  };

  it('stores the edit journaled after a forget while an earlier record waited for a save', async () => {
    expect.hasAssertions();
    const { storage, drafts, draft, saving, recovered } = await savingDraft();
    const second = { ...draft, subject: 'Second' };

    const writing = drafts.journal({ ...draft, subject: 'First' });
    const forgetting = drafts.forget(draft.id);
    const journaling = drafts.journal(second);
    storage.release();

    await expect(
      Promise.all([saving, writing, forgetting, journaling]),
    ).resolves.toStrictEqual([true, true, true, true]);
    await expect(recovered()).resolves.toStrictEqual([{ version: second }]);
  });

  it('keeps a record journaled after a forget even when it reaches storage first', async () => {
    expect.hasAssertions();
    const { storage, drafts, draft, saving, recovered } = await savingDraft();
    const latest = { ...draft, subject: 'Latest' };

    // A journal called as the save ends can take the storage permit ahead of the queued forget.
    const queued = [
      drafts.journal({ ...draft, subject: 'First' }),
      drafts.forget(draft.id),
    ];
    storage.release();
    await saving;
    await expect(drafts.journal(latest)).resolves.toBe(true);

    await expect(Promise.all(queued)).resolves.toStrictEqual([true, true]);
    await expect(recovered()).resolves.toStrictEqual([{ version: latest }]);
  });

  it('omits a record stored under another Draft id', async () => {
    expect.hasAssertions();
    const { storage, drafts, draft, saving, recovered } = await savingDraft();
    storage.release();
    await saving;
    await drafts.journal(draft);
    const { owner, document } = present(
      storage.recoveryRecords().get(draft.id),
      'the record',
    );

    await storage.native.writeComposerRecovery(owner, 'another-draft', {
      document,
      assets: [],
    });
    await expect(recovered()).resolves.toStrictEqual([{ version: draft }]);
  });

  it('keeps the stored version a record’s edits started from, and reads a record without one (#2332)', async () => {
    expect.hasAssertions();
    const { storage, drafts, draft, saving, recovered } = await savingDraft();
    storage.release();
    await saving;
    const saved = present(
      draftOf(drafts.getSnapshot(), draft.id),
      'the saved Draft',
    );
    const unsaved = { ...saved, subject: 'Unsaved' };
    await drafts.journal(unsaved, saved);
    await expect(recovered()).resolves.toStrictEqual([
      { version: unsaved, base: saved },
    ]);

    // A record written before #2332 holds the unsaved version alone.
    const { owner } = present(
      storage.recoveryRecords().get(draft.id),
      'the record',
    );
    await storage.native.writeComposerRecovery(owner, draft.id, {
      document: JSON.stringify(unsaved),
      assets: [],
    });
    await expect(recovered()).resolves.toStrictEqual([{ version: unsaved }]);
  });

  it('recovers only the records an earlier run left, as read when storage opened', async () => {
    expect.hasAssertions();
    const { storage, drafts, draft, saving, session } = await savingDraft();
    storage.release();
    await saving;
    const left = { ...draft, subject: 'Left' };
    await drafts.journal(left);
    const next = createDrafts(storage.native, session.registration);
    await next.load();

    // This run's record reaches storage and is not offered.
    const id = present(await next.create(alex), "the Draft's identifier");
    const current = present(draftOf(next.getSnapshot(), id), 'the Draft');
    await expect(next.journal(current)).resolves.toBe(true);
    await expect(next.recovered()).resolves.toStrictEqual([{ version: left }]);

    // Another account's storage removes the records, so returning offers none it erased.
    session.change(connected('account-b'));
    await vi.waitFor(() => ready(next.getSnapshot()));
    expect(storage.recoveryRecords().size).toBe(0);
    session.change(connected('account-a'));
    await vi.waitFor(() => ready(next.getSnapshot()));
    await expect(next.recovered()).resolves.toStrictEqual([]);
  });

  it('keeps no records an account read after the Product Account changed', async () => {
    expect.hasAssertions();
    const { storage, drafts, draft, saving, session } = await savingDraft();
    storage.release();
    await saving;
    await drafts.journal({ ...draft, subject: 'Left' });
    // The first records read waits for `reading`.
    const reading = Promise.withResolvers<unknown>();
    const waits = [reading.promise];
    const native = {
      ...storage.native,
      openComposerRecovery: async () => {
        const opened = await storage.native.openComposerRecovery();
        await waits.shift();
        return opened;
      },
    };
    const next = createDrafts(native, session.registration);
    await next.load();
    session.change(connected('account-b'));
    await vi.waitFor(() => ready(next.getSnapshot()));
    await expect(next.recovered()).resolves.toStrictEqual([]);
    reading.resolve(undefined);
    await setImmediate();
    await expect(next.recovered()).resolves.toStrictEqual([]);
  });

  it('recovers the records the opening read took although storage locked meanwhile', async () => {
    expect.hasAssertions();
    const { storage, drafts, draft, saving, session } = await savingDraft();
    storage.release();
    await saving;
    const left = { ...draft, subject: 'Left' };
    await drafts.journal(left);
    // The opening read takes the records, then waits for `reading`.
    const reading = Promise.withResolvers<unknown>();
    const waits = [reading.promise];
    const native = {
      ...storage.native,
      openComposerRecovery: async () => {
        const opened = await storage.native.openComposerRecovery();
        await waits.shift();
        return opened;
      },
    };
    const next = createDrafts(native, session.registration);
    await next.load();
    storage.setLocked(true);
    const recovered = next.recovered();
    reading.resolve(undefined);
    await expect(recovered).resolves.toStrictEqual([{ version: left }]);
  });

  it('reads the records when the Drafts open after a locked launch', async () => {
    expect.hasAssertions();
    const { storage, drafts, draft, saving, session } = await savingDraft();
    storage.release();
    await saving;
    const left = { ...draft, subject: 'Left' };
    await drafts.journal(left);
    // The first open finds storage locked; the second opens the Drafts.
    const native = {
      ...storage.native,
      openDrafts: vi
        .fn<typeof storage.native.openDrafts>(storage.native.openDrafts)
        .mockRejectedValueOnce(
          Object.assign(new Error('locked'), { code: 'locked' }),
        ),
    };
    storage.setLocked(true);
    const next = createDrafts(native, session.registration);
    await next.load();
    storage.setLocked(false);
    await next.load();
    await setImmediate();
    storage.setLocked(true);
    await expect(next.recovered()).resolves.toStrictEqual([{ version: left }]);
  });

  it('tells a locked read of the records from an empty one and reads them again', async () => {
    expect.hasAssertions();
    const { storage, drafts, draft, saving, session } = await savingDraft();
    storage.release();
    await saving;
    const left = { ...draft, subject: 'Left' };
    await drafts.journal(left);
    // Storage locks between the Drafts opening and the records read.
    const native = {
      ...storage.native,
      openDrafts: async () => {
        const opened = await storage.native.openDrafts();
        storage.setLocked(true);
        return opened;
      },
    };
    const next = createDrafts(native, session.registration);
    await next.load();
    await expect(next.recovered()).resolves.toBeUndefined();

    storage.setLocked(false);
    const id = present(await next.create(alex), "the Draft's identifier");
    await next.journal(present(draftOf(next.getSnapshot(), id), 'the Draft'));
    await expect(next.recovered()).resolves.toStrictEqual([{ version: left }]);
    storage.setLocked(true);
    await expect(next.recovered()).resolves.toStrictEqual([{ version: left }]);
  });

  it('keeps a record the previous run left until its offer is answered', async () => {
    expect.hasAssertions();
    const { storage, drafts, draft, saving, recovered, session } =
      await savingDraft();
    storage.release();
    await saving;
    const left = { ...draft, subject: 'Left' };
    await drafts.journal(left);
    const next = createDrafts(storage.native, session.registration);
    await next.load();

    // Closing its Draft unchanged before the offer keeps the record, also for the next launch.
    await next.forget(draft.id);
    await expect(next.recovered()).resolves.toStrictEqual([{ version: left }]);
    await expect(recovered()).resolves.toStrictEqual([{ version: left }]);

    // An answered offer leaves the record out, and closing the Draft then removes it.
    next.take(draft.id);
    await expect(next.recovered()).resolves.toStrictEqual([]);
    await expect(next.forget(draft.id)).resolves.toBe(true);
    await expect(recovered()).resolves.toStrictEqual([]);
  });

  it('removes a record the previous run left once its Draft is deleted', async () => {
    expect.hasAssertions();
    const { storage, drafts, draft, saving, recovered, session } =
      await savingDraft();
    storage.release();
    await saving;
    await drafts.journal({ ...draft, subject: 'Left' });
    const next = createDrafts(storage.native, session.registration);
    await next.load();

    await expect(next.discard(draft.id)).resolves.toBe(true);
    await expect(next.forget(draft.id)).resolves.toBe(true);
    await expect(recovered()).resolves.toStrictEqual([]);
  });

  it('writes no record for a Draft an editor opened before the Product Account changed', async () => {
    expect.hasAssertions();
    const session = account(connected('account-a'));
    const storage = createSyntheticDrafts(session.productAccount);
    const drafts = createDrafts(storage.native, session.registration);
    await drafts.load();
    const id = present(await drafts.create(alex), "the Draft's identifier");
    const draft = present(draftOf(drafts.getSnapshot(), id), 'the Draft');

    session.change(connected('account-b'));
    await drafts.load();
    await expect(
      drafts.journal({ ...draft, subject: 'Account A notes' }),
    ).resolves.toBe(false);
    expect(storage.recoveryRecords().size).toBe(0);
  });

  it('leaves a record to another editor still open on its Draft', async () => {
    expect.hasAssertions();
    const { storage, drafts, draft, saving } = await savingDraft();
    storage.release();
    await saving;
    const closing = () => undefined;
    const open = () => undefined;
    drafts.hold(draft.id, closing);
    drafts.hold(draft.id, open);
    await drafts.journal({ ...draft, subject: 'Unsaved' });

    await expect(drafts.forget(draft.id, closing)).resolves.toBe(true);
    expect(storage.recoveryRecords().has(draft.id)).toBe(true);
    drafts.release(open);
    await expect(drafts.forget(draft.id, closing)).resolves.toBe(true);
    expect(storage.recoveryRecords().size).toBe(0);
  });

  // An editor whose edit became a conflicting copy while storage was locked, with the original's
  // record holding those edits and another editor still open on the original.
  const reboundCopy = async () => {
    const { storage, drafts, draft, saving } = await savingDraft();
    storage.release();
    await saving;
    const saved = present(draftOf(drafts.getSnapshot(), draft.id), 'the Draft');
    let copy = draft.id;
    const rebinding = (id: string) => {
      copy = id;
    };
    const closing = () => undefined;
    drafts.hold(draft.id, rebinding);
    drafts.hold(draft.id, closing);
    const edited = { ...saved, subject: 'Unsaved edits' };
    await drafts.journal(edited);
    await drafts.update({ ...saved, subject: 'Saved elsewhere' }, saved);
    storage.setLocked(true);
    await drafts.update(edited, saved, rebinding);
    expect(copy).not.toBe(draft.id);
    return {
      storage,
      drafts,
      draft,
      saved,
      closing,
      copied: { ...edited, id: copy },
    };
  };

  it('keeps a record until the conflicting copy holding its edits is stored or recorded', async () => {
    expect.hasAssertions();
    const { storage, drafts, draft, closing, copied } = await reboundCopy();

    // The copy reaches neither the Drafts nor its own record while locked.
    await expect(drafts.journal(copied)).resolves.toBe(false);
    await expect(drafts.forget(draft.id, closing)).resolves.toBe(true);
    expect(storage.recoveryRecords().has(draft.id)).toBe(true);

    // Once the copy has its own record, the original's goes.
    storage.setLocked(false);
    await expect(drafts.journal(copied)).resolves.toBe(true);
    expect([...storage.recoveryRecords().keys()]).toStrictEqual([copied.id]);
  });

  it('leaves a kept record to a later journal of its Draft', async () => {
    expect.hasAssertions();
    const { storage, drafts, draft, saved, closing, copied } =
      await reboundCopy();
    await drafts.forget(draft.id, closing);

    // Another editor's record replaces the kept one, then the copy is stored.
    storage.setLocked(false);
    const newer = { ...saved, subject: 'Newer edits' };
    await drafts.journal(newer);
    await drafts.update({ ...copied, subject: 'Copy saved' }, copied);

    // Its next record is refused; the stored one stays.
    storage.setLocked(true);
    await drafts.journal({ ...newer, subject: 'Newest edits' });
    expect(storage.recoveryRecords().get(draft.id)?.document).toContain(
      'Newer edits',
    );
  });

  it('keeps no removal for a forget whose later journal reached storage first', async () => {
    expect.hasAssertions();
    const { storage, drafts, draft, saved, closing, copied } =
      await reboundCopy();
    storage.setLocked(false);
    storage.hold();
    const first = drafts.journal({ ...saved, subject: 'First' });
    const forgetting = drafts.forget(draft.id, closing);
    storage.release();
    await first;
    const newer = { ...saved, subject: 'Newer edits' };
    await drafts.journal(newer);
    await forgetting;

    // Once the copy is stored, a refused record leaves the stored one in place.
    await drafts.update({ ...copied, subject: 'Copy saved' }, copied);
    storage.setLocked(true);
    await drafts.journal({ ...newer, subject: 'Newest edits' });
    expect(storage.recoveryRecords().get(draft.id)?.document).toContain(
      'Newer edits',
    );
  });

  it('removes the older record for a forget whose later journal storage refused', async () => {
    expect.hasAssertions();
    const { storage, drafts, draft, saving, recovered } = await savingDraft();
    storage.release();
    await saving;
    await drafts.journal({ ...draft, subject: 'Older' });
    const later = { ...draft, subject: 'Later' };

    storage.hold();
    const resaving = drafts.update({ ...draft, subject: 'Saved again' }, draft);
    storage.setLocked(true);
    const forgetting = drafts.forget(draft.id);
    const journaling = drafts.journal(later);
    storage.release();
    await expect(
      Promise.all([resaving, forgetting, journaling]),
    ).resolves.toStrictEqual([false, true, false]);
    expect(storage.recoveryRecords().size).toBe(0);

    // The refused record stays pending and lands with the next write once storage opens.
    storage.setLocked(false);
    await expect(drafts.journal(later)).resolves.toBe(true);
    await expect(recovered()).resolves.toStrictEqual([{ version: later }]);
  });
});
