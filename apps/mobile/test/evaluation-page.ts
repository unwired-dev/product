import { ok } from 'node:assert/strict';

import type {
  Asset,
  TableDocument,
} from '@private-email/mail-core/semantic-document';

import { AssetSchema } from '@private-email/mail-core/semantic-document';
import { act, fireEvent, screen } from '@testing-library/react-native';
import * as Schema from 'effect/Schema';

import { queuedChoice } from './system-menu.tsx';
import { injectedScripts } from './webview.tsx';

// The command the host last sent its page.
export const lastCommand = () => injectedScripts.at(-1);

// That command as the page receives it.
const Assets = Schema.optionalKey(Schema.Array(AssetSchema));
const Previews = Schema.optionalKey(
  Schema.Record(Schema.String, Schema.NullOr(Schema.String)),
);
const SentSchema = Schema.fromJsonString(
  Schema.Struct({
    type: Schema.String,
    id: Schema.optionalKey(Schema.String),
    images: Assets,
    attachments: Assets,
    previews: Previews,
    request: Schema.optionalKey(Schema.Finite),
  }),
);
const sentOf = (script = '') => {
  const [, json] =
    /^globalThis\.draftCommand\?\.\((?<json>.*)\); true;$/su.exec(script) ?? [];
  return json === undefined ? undefined : Schema.decodeSync(SentSchema)(json);
};
export const lastSent = () => sentOf(lastCommand());

// The latest numbered freeze the host sent its page, which the page names when it reports frozen.
export const lastFreeze = () =>
  injectedScripts.flatMap((script) => sentOf(script)?.request ?? []).at(-1);

// The assets the host last asked the page to add.
export const lastAdded = () => {
  const sent = lastSent();
  ok(sent?.type === 'add', 'Expected the page to add assets');
  return { images: sent.images ?? [], attachments: sent.attachments ?? [] };
};

// Each open page's body revision, which only grows until the page closes.
const revisions = new WeakMap<object, number>();

// Runs `fire`, then answers a finishing command as the page does.
async function finish(fire: () => unknown, flush: boolean) {
  await act(async () => {
    await fire();
    // The native WebView boundary acknowledges a finishing command after queued edits.
    const request = lastSent()?.request;
    if (flush && request !== undefined) {
      const page = screen.queryByTestId('message-webview', {
        includeHiddenElements: true,
      });
      if (page !== null) {
        void fireEvent(page, 'message', {
          nativeEvent: {
            data: JSON.stringify({
              type: 'update',
              frozen: true,
              request,
              revision: revisions.get(page) ?? 0,
              selection: { start: 0, end: 0 },
              marks: [],
              kind: 'paragraph',
              undo: false,
              redo: false,
              indents: { outdent: false, indent: false },
            }),
          },
        });
      }
    }
  });
}

export const press = async (name: string | Readonly<RegExp>, flush = true) => {
  const button = await screen.findByRole('button', { name });
  await finish(() => fireEvent.press(button), flush);
};

// A hardware keyboard's Command-Return in the page, which the composer's key view around it takes.
export const commandReturn = (flush = true) =>
  finish(() => {
    let node = screen.getByTestId('message-webview').parent;
    while (
      node !== null &&
      !(node.type === 'UnwiredArrowKeys' && node.props.send === true)
    ) {
      node = node.parent;
    }
    ok(node !== null, 'Expected a key view that sends');
    return fireEvent(node, 'send');
  }, flush);

// Chooses `item`, Save Draft or Delete Draft, in Close's system menu.
export const chooseClose = (item: string, flush = true) =>
  finish(queuedChoice('Close', item), flush);

// The packaged page, as the host sees it: after each edit or selection change it reports its
// state, with the whole body after an edit. `revision` counts its body edits.
export function simulatedPage(
  target = () => screen.getByTestId('message-webview'),
) {
  const report = async (
    state: Readonly<{
      // An earlier revision, for a report WebKit delivers late.
      revision?: number;
      frozen?: boolean;
      // The freeze the frozen report answers; the latest one unless given.
      request?: number;
      document?: TableDocument;
      attachments?: readonly Asset[];
      selection?: Readonly<{ start: number; end: number }>;
      // The selection is in a table.
      table?: true;
      marks?: readonly string[];
      kind?: string;
      indents?: Readonly<{ outdent: boolean; indent: boolean }>;
      // The caret's line, which the page reports while it starts with a slash, or the line of the
      // @ the text before the caret ends in a query of.
      caret?: Readonly<{ top: number; bottom: number; left: number }>;
      // An Undo or Redo made the edit, or the host's replacement from this revision did.
      restored?: true;
      // With an Undo or Redo, the revisions the host's replacements in effect were computed from.
      replacements?: readonly number[];
      replaced?: number;
    }>,
  ) => {
    const page = target();
    const latest = revisions.get(page) ?? 0;
    const revision =
      state.revision ?? latest + (state.document === undefined ? 0 : 1);
    revisions.set(page, Math.max(latest, revision));
    await act(async () => {
      await fireEvent(page, 'message', {
        nativeEvent: {
          data: JSON.stringify({
            type: 'update',
            revision,
            selection: { start: 0, end: 0 },
            marks: [],
            kind: 'paragraph',
            undo: revision > 0,
            redo: false,
            indents: { outdent: false, indent: false },
            request: state.frozen === true ? lastFreeze() : undefined,
            ...state,
          }),
        },
      });
    });
  };
  return {
    report,
    typed: async (text: string) =>
      report({ document: [{ kind: 'paragraph', spans: [{ text }] }] }),
    revision: () => revisions.get(target()) ?? 0,
  };
}
