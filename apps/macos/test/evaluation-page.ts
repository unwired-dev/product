import { ok } from 'node:assert/strict';

import type {
  Asset,
  TableDocument,
} from '@private-email/mail-core/semantic-document';

import { AssetSchema } from '@private-email/mail-core/semantic-document';
import { act, fireEvent, screen } from '@testing-library/react-native';
import * as Schema from 'effect/Schema';

import { chooseSheetButton } from './native-alert.ts';
import { injectedScripts } from './webview.tsx';

// fallow-ignore-start code-duplication -- Each host keeps its own simulated page; iPhone and iPad repeat it.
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
// fallow-ignore-end code-duplication

// Each open page's body revision, which only grows until the page closes.
const revisions = new WeakMap<object, number>();

// The native WebView boundary acknowledges a finishing command after queued edits.
const acknowledgeFinish = async () => {
  if (lastSent()?.request === undefined) {
    return;
  }
  const page = screen.queryByTestId('message-webview', {
    includeHiddenElements: true,
  });
  if (page !== null) {
    await simulatedPage(() => page).report({ frozen: true, undo: false });
  }
};

export const press = async (name: string | Readonly<RegExp>, flush = true) => {
  const button = await screen.findByRole('button', { name });
  await act(async () => {
    await fireEvent.press(button);
    if (flush) {
      await acknowledgeFinish();
    }
  });
};

// Answers the open save sheet, as `press` does a button.
export const answer = async (title: string, flush = true) => {
  await act(async () => {
    chooseSheetButton(title);
  });
  if (flush) {
    await act(acknowledgeFinish);
  }
};

// fallow-ignore-start code-duplication -- Each host keeps its own simulated page; iPhone and iPad repeat it.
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
      undo?: boolean;
      indents?: Readonly<{ outdent: boolean; indent: boolean }>;
      // The caret's line and its /, which the page reports while that line starts with a slash.
      caret?: Readonly<{ top: number; bottom: number; left: number }>;
      restored?: true;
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
// fallow-ignore-end code-duplication
