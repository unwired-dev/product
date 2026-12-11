import type {
  Asset,
  ImageWidth,
  Selection,
  TableDocument,
} from '@private-email/mail-core/semantic-document';

import {
  AssetSchema,
  BlockKindSchema,
  editableLinkAt,
  imagesOf,
  MarkSchema,
  TableDocumentSchema,
  textOf,
  withImage,
  withoutImage,
  withText,
} from '@private-email/mail-core/semantic-document';
import * as Option from 'effect/Option';
import * as Schema from 'effect/Schema';

const Offset = Schema.Int.check(Schema.isGreaterThanOrEqualTo(0));

// The page's messages. After every edit or selection change it reports the formatting at the
// selection, and the body and Attachments when they changed; `revision` counts its body edits. A
// paste or drop carrying files asks the host to read the pasteboard instead: the page never reads
// them. While the host's Slash Command Menu or Recipient Suggestions show, the keys that drive them
// reach the host instead of the body.
const PageMessageSchema = Schema.fromJsonString(
  Schema.Union([
    Schema.Struct({
      type: Schema.Literal('update'),
      revision: Offset,
      // The page is read-only and has flushed every preceding edit before the host finishes.
      frozen: Schema.optionalKey(Schema.Literal(true)),
      // The numbered freeze request that frozen report answers.
      request: Schema.optionalKey(Offset),
      document: Schema.optionalKey(TableDocumentSchema),
      attachments: Schema.optionalKey(Schema.Array(AssetSchema)),
      // Display offsets, as the current composer counts them: blocks joined by line breaks, list
      // items after their shown marker, and tables left out, as `textOf` leaves them out.
      selection: Schema.Struct({ start: Offset, end: Offset }),
      // The selection is a table or cells, or has an end in a cell, which the offsets do not name.
      table: Schema.optionalKey(Schema.Literal(true)),
      marks: Schema.Array(MarkSchema),
      kind: BlockKindSchema,
      undo: Schema.Boolean,
      redo: Schema.Boolean,
      // Whether Outdent and Indent can move the selected list items, as in the current composer.
      indents: Schema.Struct({
        outdent: Schema.Boolean,
        indent: Schema.Boolean,
      }),
      // An Undo or Redo made this edit, not typing.
      restored: Schema.optionalKey(Schema.Literal(true)),
      // With an Undo or Redo, the revisions the host's replacements still in effect were computed
      // from.
      replacements: Schema.optionalKey(Schema.Array(Offset)),
      // The host's replacement computed from this revision made this edit.
      replaced: Schema.optionalKey(Offset),
      // The caret's line in the page's viewport, while the text before the caret ends in an @
      // query or else starts with `/`, for Recipient Suggestions or the Slash Command Menu to hang
      // from, and where that @ or `/` starts.
      caret: Schema.optionalKey(
        Schema.Struct({
          top: Schema.Finite,
          bottom: Schema.Finite,
          left: Schema.Finite,
        }),
      ),
    }),
    // Where the body's last line ends, padding included, apart from the empty space the page's
    // minimum height adds, so a host that sizes the page to it can show what follows right after.
    Schema.Struct({ type: Schema.Literal('height'), height: Schema.Finite }),
    Schema.Struct({ type: Schema.Literal('paste') }),
    Schema.Struct({ type: Schema.Literal('drop') }),
    Schema.Struct({
      type: Schema.Literal('key'),
      key: Schema.Literals(['Enter', 'Tab', 'ArrowUp', 'ArrowDown', 'Escape']),
      // The Escape the body posts as it loses focus, which closes a menu but stops no request.
      left: Schema.optionalKey(Schema.Literal(true)),
    }),
  ]),
);
export type PageMessage = typeof PageMessageSchema.Type;
export type Update = Extract<PageMessage, { type: 'update' }>;

// The link the Link control edits at the page's selection: none in a table, whose links the page
// does not report.
export const linkAt = (
  body: TableDocument,
  { selection, table }: Pick<Update, 'selection' | 'table'>,
) => (table ? undefined : editableLinkAt(textOf(body), selection));

// The page message, or undefined for any malformed message.
export const decodeMessage = (message: string) =>
  Option.getOrUndefined(Schema.decodeOption(PageMessageSchema)(message));

// What the host asks the page to do. A replacement applies only to the body revision it was
// computed from, as one undoable edit.
export type Command =
  | Readonly<{ type: 'mark'; mark: typeof MarkSchema.Type }>
  | Readonly<{ type: 'block'; kind: typeof BlockKindSchema.Type }>
  // Moves every selected list item one level in or out, as one undoable edit.
  | Readonly<{ type: 'indent'; direction: 'indent' | 'outdent' }>
  // With a revision, only while the body is still that revision, so a later edit stays.
  | Readonly<{ type: 'undo'; revision?: number }>
  | Readonly<{ type: 'redo' }>
  // Ends editing in the page, which hides the software keyboard, or resumes it at the selection.
  | Readonly<{ type: 'blur' }>
  | Readonly<{ type: 'focus' }>
  // A numbered `editable: false` asks the page to name that request in its frozen report.
  | Readonly<{ type: 'editable'; editable: boolean; request?: number }>
  // Whether the Slash Command Menu or Recipient Suggestions show, so the page hands their keys to
  // the host; 'escape' while Recipient Suggestions show No Matches, or a Writing tools request
  // runs, which take Escape alone.
  | Readonly<{ type: 'menu'; open: boolean | 'escape' }>
  | Readonly<{
      type: 'replace';
      revision: number;
      document: TableDocument;
      selection: Selection;
    }>
  // One undoable edit: the images go inline at the selection, or at `at` in the body revision it
  // names, and the rest become Attachments.
  | Readonly<{
      type: 'add';
      images: readonly Asset[];
      attachments: readonly Asset[];
      at?: Readonly<{ revision: number; offset: number }>;
    }>
  // One undoable edit each: removes every use of an asset, or turns an Inline Image into an
  // Attachment and an Attachment into an Inline Image at the selection.
  | Readonly<{ type: 'remove'; id: string }>
  | Readonly<{ type: 'convert'; id: string }>
  // One undoable edit: every use of an Inline Image shows at a display width, or with null at its
  // original size.
  | Readonly<{ type: 'resize'; id: string; width: ImageWidth | null }>
  // Verified native thumbnails; null revokes bytes that are no longer available or verified.
  | Readonly<{
      type: 'previews';
      previews: Readonly<Record<string, string | null>>;
    }>;

// How long a host waits for the page to confirm `editable: false` before Close, Save Draft or Send
// fails instead: a page that never answers, as a hung script, must not keep the editor saving.
const freezeLimit = 5000;

let requests = 0;

// Sends the page a numbered `editable: false` through `run` and resolves whether it confirmed that
// request in time. `hold` receives the answer, which the host calls with the request a frozen
// report names, or with false when the page stops or goes away. A report for an earlier request,
// late or never sent, answers nothing.
export const frozenPage = (
  hold: (answer: (reply: number | false) => void) => void,
  run: (command: Command) => void,
) =>
  // oxlint-disable-next-line promise/avoid-new -- The page acknowledges its ordered edit flush.
  new Promise<boolean>((resolve) => {
    requests += 1;
    const request = requests;
    const limit = setTimeout(() => {
      resolve(false);
    }, freezeLimit);
    hold((reply) => {
      if (reply === false || reply === request) {
        clearTimeout(limit);
        resolve(reply === request);
      }
    });
    run({ type: 'editable', editable: false, request });
  });

// The script that runs a command in the page; the page defines `draftCommand`.
export const commandScript = (command: Command) =>
  `globalThis.draftCommand?.(${JSON.stringify(command)}); true;`;

// The body and Attachments the page reported, holding only assets the host gave it, as the host
// knows them now: the page cannot name bytes it was never given, and an import that completed
// since the page received its asset stays complete.
export const knownAssets = (
  known: ReadonlyMap<string, Asset>,
  {
    document,
    attachments,
  }: Readonly<{
    document: TableDocument;
    attachments: readonly Asset[];
  }>,
) => ({
  // A table cell holds no Inline Image.
  body: withText(
    document,
    imagesOf(textOf(document)).reduce((body, { id }) => {
      const asset = known.get(id);
      return asset === undefined
        ? withoutImage(body, id)
        : withImage(body, id, () => asset);
    }, textOf(document)),
  ),
  attachments: attachments.flatMap(({ id }) => {
    const asset = known.get(id);
    return asset === undefined ? [] : [asset];
  }),
});
