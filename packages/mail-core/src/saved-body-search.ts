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

// The text the reader shows of a saved body, folded: its plain text and its HTML's, each shown
// once, as the HTML can hold words its plain alternative leaves out.
const searchedText = ({ text, html, ...body }: BodyDocument) =>
  folded(
    [
      ...(text === undefined ? [] : [shownText({ ...body, text })]),
      ...(html === undefined ? [] : [shownText({ ...body, html })]),
    ].join('\n'),
  );

// The searchable text of one Inbox's saved bodies, read from its encrypted cache once and kept in
// memory only, never written anywhere. `forget` drops it when that Inbox closes or changes, and
// `drop` one body's when the cache saves it again; one clock orders both against each search.
export function savedBodyTexts<E>(malformed: (error: Schema.SchemaError) => E) {
  const texts = new Map<string, string>();
  const saved = new Map<string, number>();
  let clock = 0;
  let forgotten = 0;
  return {
    drop: (id: string) => {
      clock += 1;
      saved.set(id, clock);
      texts.delete(id);
    },
    forget: () => {
      clock += 1;
      forgotten = clock;
      saved.clear();
      texts.clear();
    },
    // A search begun before its caller lists which bodies are saved: which of these saved bodies,
    // read with `read` when not yet known, contain every one of `words`, already folded. A search
    // the Inbox was forgotten since answers nothing, and a body saved again while it was read keeps
    // no text from that read.
    search: () => {
      const since = clock;
      return Effect.fnUntraced(function* (
        read: (ids: readonly string[]) => Effect.Effect<unknown, E>,
        ids: readonly string[],
        words: readonly string[],
      ) {
        for (const chunk of Arr.chunksOf(
          ids.filter((id) => !texts.has(id)),
          readLimit,
        )) {
          if (forgotten > since) {
            return new Set<string>();
          }
          const asked = clock;
          const reply = yield* read(chunk);
          if (forgotten > since) {
            return new Set<string>();
          }
          const { documents } = yield* decodeDocuments(reply).pipe(
            Effect.mapError(malformed),
          );
          for (const [index, id] of chunk.entries()) {
            const document = Option.fromNullishOr(documents[index]).pipe(
              Option.filter(() => (saved.get(id) ?? 0) <= asked),
              Option.flatMap(decodeBodyDocument),
              Option.filter((body) => body.id === id && body.excluded !== true),
            );
            if (Option.isSome(document)) {
              texts.set(id, searchedText(document.value));
            }
          }
        }
        if (forgotten > since) {
          return new Set<string>();
        }
        return new Set(
          ids.filter((id) => {
            const text = texts.get(id);
            return (
              text !== undefined && words.every((word) => text.includes(word))
            );
          }),
        );
      });
    },
  };
}
