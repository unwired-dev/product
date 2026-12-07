import * as Arr from 'effect/Array';
import * as Effect from 'effect/Effect';
import * as Option from 'effect/Option';
import * as Schema from 'effect/Schema';

import type { BodyDocument } from './message-body.ts';

import { folded } from './mailbox-matching.ts';
import { decodeBodyDocument } from './message-body.ts';
import { presentation } from './message-presentation.ts';

// The native cache's reply to `readMessageBodies`: each body in the order asked, null when absent.
const decodeDocuments = Schema.decodeUnknownEffect(
  Schema.Struct({ documents: Schema.Array(Schema.NullOr(Schema.String)) }),
);

// Bodies read per native call, so a large cache never crosses the bridge at once.
const readLimit = 50;

const shownText = (document: BodyDocument) =>
  presentation(document)
    .readable.paragraphs.map((spans) => spans.map(({ text }) => text).join(''))
    .join('\n');

// The text the reader shows of a saved body, folded: its HTML's when it has both, which can hold
// words its plain alternative leaves out, and its plain text too.
const searchedText = (document: BodyDocument) => {
  const { text, ...html } = document;
  return folded(
    text === undefined
      ? shownText(document)
      : `${shownText(document)}\n${shownText(html)}`,
  );
};

// The searchable text of one Inbox's saved bodies, read from its encrypted cache once and kept in
// memory only, never written anywhere. `forget` drops it when that Inbox closes or changes, and
// `drop` one body's when the cache saves it again.
export function savedBodyTexts<E>(malformed: (error: Schema.SchemaError) => E) {
  let texts = new Map<string, string>();
  return {
    drop: (id: string) => {
      texts.delete(id);
    },
    forget: () => {
      texts = new Map();
    },
    // Which of these saved bodies, read with `read` when not yet known, contain every one of
    // `words`, already folded.
    matching: Effect.fnUntraced(function* (
      read: (ids: readonly string[]) => Effect.Effect<unknown, E>,
      ids: readonly string[],
      words: readonly string[],
    ) {
      const known = texts;
      for (const chunk of Arr.chunksOf(
        ids.filter((id) => !known.has(id)),
        readLimit,
      )) {
        const reply = yield* read(chunk);
        // An Inbox forgotten meanwhile reads no more and answers nothing.
        if (known !== texts) {
          return new Set<string>();
        }
        const { documents } = yield* decodeDocuments(reply).pipe(
          Effect.mapError(malformed),
        );
        for (const [index, id] of chunk.entries()) {
          const document = Option.fromNullishOr(documents[index]).pipe(
            Option.flatMap(decodeBodyDocument),
            Option.filter((body) => body.id === id && body.excluded !== true),
          );
          if (Option.isSome(document)) {
            known.set(id, searchedText(document.value));
          }
        }
      }
      return new Set(
        ids.filter((id) => {
          const text = known.get(id);
          return (
            text !== undefined && words.every((word) => text.includes(word))
          );
        }),
      );
    }),
  };
}
