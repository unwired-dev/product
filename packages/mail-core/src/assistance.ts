import * as Effect from 'effect/Effect';
import * as Option from 'effect/Option';
import * as Schema from 'effect/Schema';

import type { Draft, Recipient } from './draft-model.ts';
import type { ReadableBody } from './readable-text.ts';
import type { Selection, SemanticDocument } from './semantic-document.ts';

import {
  decodeDiagnostic,
  rejectionDiagnostic,
  runLogged,
} from './diagnostics.ts';
import { hasVisibleText } from './readable-text.ts';
import {
  displayOf,
  imageCharacter,
  replaceSelection,
  selectedText,
  textOf,
} from './semantic-document.ts';

export { checkDetails, draftReplacement } from './draft-details.ts';
export type { DetailChange, DetailCheck, DetailKind } from './draft-details.ts';

// The host's on-device Apple model. It reads only the text it is given and has no cloud fallback.
export interface NativeAssistance {
  readonly availability: () => Promise<unknown>;
  readonly summarize: (request: string, input: string) => Promise<unknown>;
  // A Writing tools edit of authored Draft text, or a draft from a prompt; the request names its
  // operation.
  readonly rewrite: (request: string, input: string) => Promise<unknown>;
  // One full reply from a reply Draft's authored text, recipient names and quoted message.
  readonly suggestReply: (request: string, input: string) => Promise<unknown>;
  readonly cancel: (request: string) => Promise<unknown>;
}

// The host's Apple Private Cloud Compute. Only its readiness is read; nothing is generated there.
export interface NativePrivateCloud {
  readonly readiness: () => Promise<unknown>;
}

// Whether Private Cloud Compute could serve this device now; `unavailable` is every other reason,
// including a failed check.
const Readiness = Schema.Literals([
  'ready',
  'limit-reached',
  'device-ineligible',
  'unavailable',
]);
export type PrivateCloudReadiness = typeof Readiness.Type;

const decodeReadiness = Schema.decodeUnknownEffect(Readiness);

// Why the system model cannot run now. Mail stays readable in every case.
const Unavailable = Schema.Literals([
  'device-ineligible',
  'assistance-disabled',
  'model-not-ready',
  'unsupported-locale',
]);
// Why it cannot answer one request: the model cannot write the language of its text, so it
// reports that rather than answering in another language.
const RequestUnavailable = Schema.Union([
  Unavailable,
  Schema.Literal('unsupported-language'),
]);
export type AssistanceUnavailable = typeof RequestUnavailable.Type;

const decodeAvailability = Schema.decodeUnknownEffect(
  Schema.Union([Schema.Literal('available'), Unavailable]),
);
const jsonObject = Schema.decodeUnknownOption(
  Schema.fromJsonString(Schema.Record(Schema.String, Schema.Unknown)),
);
// A serialized object, bare or in a Markdown code fence, such as the model echoing its JSON
// request or wrapping its answer in a field, is never readable prose.
const notJsonObject = Schema.makeFilter((text: string) =>
  Option.isNone(
    jsonObject(
      text.replace(
        /^\s*(?<fence>(?<marker>[`~])\k<marker>{2,})[^\r\n]*(?:\r\n?|\n)(?<body>[\s\S]*?)\s*\k<fence>\k<marker>*\s*$/u,
        '$<body>',
      ),
    ),
  ),
);
const decodeSummary = Schema.decodeUnknownEffect(
  Schema.String.check(Schema.isMaxLength(4000), notJsonObject),
);
// Rewritten text can be longer than its source, but not without bound: twice the input limit.
// Applying text drops image placeholders, so a result containing one could delete authored text.
// A JSON object would replace the Draft's text with braces and field names.
const decodeDraftText = Schema.decodeUnknownEffect(
  Schema.String.check(
    Schema.isMaxLength(12_000),
    Schema.makeFilter((text) => !text.includes(imageCharacter)),
    notJsonObject,
  ),
);
const decodeOutcome = Schema.decodeUnknownOption(
  Schema.Struct({
    code: Schema.Union([
      RequestUnavailable,
      Schema.Literals(['refused', 'cancelled', 'needs-clarification']),
    ]),
  }),
);

// The most message text one summary or translation reads.
// ponytail: a character bound well inside the system model's context window; count tokens if
// long messages are refused for their size.
export const summaryInputLimit = 6000;

// The most To and Cc recipients a reply suggestion inspects for display names, so a Draft with
// very many address-only recipients is never walked whole.
const recipientLimit = 100;

export type SummaryInput = Readonly<{ text: string; omitted: boolean }>;

// Writing tools that edit authored Draft text in place, each its own on-device model operation.
export const textTools = [
  'rewrite',
  'proofread',
  'paragraphs',
  'expand',
  'shorten',
  'friendly',
  'neutral',
] as const;
const TextToolSchema = Schema.Literals(textTools);
export type TextTool = typeof TextToolSchema.Type;
export const isTextTool = Schema.is(TextToolSchema);

const ModelRequest = Schema.Union([
  Schema.Struct({
    operation: Schema.Literal('summary'),
    subject: Schema.String,
    body: Schema.String,
  }),
  Schema.Struct({
    operation: TextToolSchema,
    authoredText: Schema.String,
  }),
  Schema.Struct({
    operation: Schema.Literal('reply'),
    recipientNames: Schema.String,
    authoredText: Schema.String,
    quotedText: Schema.String,
  }),
  Schema.Struct({
    operation: Schema.Literal('generate'),
    prompt: Schema.String,
  }),
]);
// oxlint-disable-next-line node/no-sync -- Pure JSON serialization of locally constructed string fields, not synchronous I/O.
const encodeModelRequest = Schema.encodeSync(
  Schema.fromJsonString(ModelRequest),
);
// oxlint-disable-next-line node/no-sync -- Pure string escaping for the model input budget, not synchronous I/O.
const encodeString = Schema.encodeSync(Schema.fromJsonString(Schema.String));

// Fit the escaped string, not its raw length, without cutting a surrogate pair.
function jsonBoundedInput(text: string, limit: number): SummaryInput {
  let low = 0;
  let high = Math.min(text.length, limit);
  while (low < high) {
    const middle = Math.ceil((low + high) / 2);
    if (encodeString(boundedInput(text, middle).text).length - 2 <= limit) {
      low = middle;
    } else {
      high = middle - 1;
    }
  }
  return boundedInput(text, low);
}

export const readableBodyText = (body: ReadableBody) =>
  body.paragraphs
    .map((spans) => spans.map(({ text }) => text).join(''))
    .join('\n\n');

// The already-local text one summary admits: the subject and the readable body, cut at the limit.
// No readable body means nothing to summarize.
export function summaryInput({
  subject,
  body,
}: Readonly<{ subject?: string | undefined; body: string }>):
  | SummaryInput
  | undefined {
  if (!hasVisibleText(body)) {
    return undefined;
  }
  const empty = { operation: 'summary', subject: '', body: '' } as const;
  const budget = summaryInputLimit - encodeModelRequest(empty).length;
  const title = jsonBoundedInput(subject ?? '', budget);
  const text = jsonBoundedInput(
    body.trim(),
    budget - (encodeString(title.text).length - 2),
  );
  return {
    text: encodeModelRequest({
      ...empty,
      subject: title.text,
      body: text.text,
    }),
    omitted: title.omitted || text.omitted,
  };
}

// At most `limit` code units of `text`, and whether the rest was left out.
export function boundedInput(
  text: string,
  limit = summaryInputLimit,
): SummaryInput {
  if (text.length <= limit) {
    return { text, omitted: false };
  }
  const cut = text.slice(0, limit);
  return {
    // Never end on half of a surrogate pair.
    text: /[\uD800-\uDBFF]$/u.test(cut) ? cut.slice(0, -1) : cut,
    omitted: true,
  };
}

// One generated preview's state, with `Pending` while the model works.
export type AssistanceState<Pending extends string> =
  | { readonly kind: 'idle' }
  | { readonly kind: Pending }
  | { readonly kind: 'refused' | 'failed' | 'cancelled' }
  | { readonly kind: 'unavailable'; readonly reason: AssistanceUnavailable }
  | {
      readonly kind: 'ready';
      readonly text: string;
      // Part of the input was beyond the input limit and not read.
      readonly omitted: boolean;
    };

export type SummaryState = AssistanceState<'summarizing'>;

class AssistanceFailure extends Schema.TaggedError<
  AssistanceFailure,
  { readonly brand: unique symbol }
>()('AssistanceFailure', {
  outcome: Schema.Union([
    RequestUnavailable,
    Schema.Literals(['refused', 'cancelled', 'failed', 'needs-clarification']),
  ]),
  cause: Schema.Defect(),
  // Logged instead of the cause; see rejectionDiagnostic.
  diagnostic: Schema.String,
}) {}

// A native rejection's fields for an assistance failure: its allow-listed code as the outcome,
// or `failed` for anything else.
export const rejectionFields =
  <Code extends string>(
    decode: (cause: unknown) => Option.Option<Readonly<{ code: Code }>>,
  ) =>
  (cause: unknown) => ({
    outcome: Option.match(decode(cause), {
      onNone: () => 'failed' as const,
      onSome: ({ code }) => code,
    }),
    cause,
    diagnostic: rejectionDiagnostic(cause),
  });

// A malformed native result's fields for an assistance failure.
export const malformedFields = (error: Schema.SchemaError) => ({
  outcome: 'failed' as const,
  cause: error,
  diagnostic: decodeDiagnostic(error),
});

const rejection = rejectionFields(decodeOutcome);

const call = (operation: () => Promise<unknown>) =>
  Effect.tryPromise({
    try: operation,
    catch: (cause) => new AssistanceFailure(rejection(cause)),
  });

const malformed = (error: Schema.SchemaError) =>
  new AssistanceFailure(malformedFields(error));

const isUnavailable = Schema.is(RequestUnavailable);

// Only an operation that can ask for clarification reads `needs-clarification` as such; anywhere
// else it is a failure.
const failedState = (outcome: AssistanceFailure['outcome']) => {
  if (outcome === 'needs-clarification') {
    return { kind: 'failed' } as const;
  }
  return isUnavailable(outcome)
    ? ({ kind: 'unavailable', reason: outcome } as const)
    : ({ kind: outcome } as const);
};

const availability = (native: NativeAssistance) =>
  call(() => native.availability()).pipe(
    Effect.flatMap((value) =>
      decodeAvailability(value).pipe(Effect.mapError(malformed)),
    ),
  );

const recoverAssistanceFailure = (
  error: Readonly<Pick<AssistanceFailure, 'outcome' | 'diagnostic'>>,
) => {
  const state = failedState(error.outcome);
  return (
    state.kind === 'failed'
      ? Effect.logError('On-device assistance failed:', error.diagnostic)
      : Effect.void
  ).pipe(Effect.as(state));
};

// One model operation on captured input, once the system model is available. Its caller recovers
// a failure as the state it shows.
const generateLocal = Effect.fnUntraced(function* (
  native: NativeAssistance,
  {
    request,
    input,
    generate,
    decode,
  }: Readonly<{
    request: string;
    input: SummaryInput;
    generate: (request: string, input: string) => Promise<unknown>;
    decode: typeof decodeSummary;
  }>,
  isCurrent: () => boolean,
) {
  const available = yield* availability(native);
  if (available !== 'available') {
    return { kind: 'unavailable', reason: available } as const;
  }
  // Cancellation may have happened while availability was pending. There is no asynchronous
  // suspension between this ownership check and the native call.
  if (!isCurrent()) {
    return { kind: 'cancelled' } as const;
  }
  const text = yield* call(() => generate(request, input.text)).pipe(
    Effect.flatMap((value) => decode(value).pipe(Effect.mapError(malformed))),
  );
  if (!hasVisibleText(text)) {
    return { kind: 'failed' } as const;
  }
  return {
    kind: 'ready',
    text: text.trim(),
    omitted: input.omitted,
  } as const;
});

const recoverLocal = <A, R>(effect: Effect.Effect<A, AssistanceFailure, R>) =>
  effect.pipe(
    // oxlint-disable-next-line promise/prefer-await-to-callbacks -- Effect's typed error channel.
    Effect.catchTag('AssistanceFailure', (error) =>
      recoverAssistanceFailure(error),
    ),
  );

let requests = 0;

// One explicitly requested on-device operation on captured local input. A result belongs to the
// input it was requested for: any other input reads as idle, and a cancelled or discarded
// request's late result is dropped. Nothing is stored or written to mail.
export function createAssistanceRequest<Input, State extends { kind: string }>({
  run,
  cancel,
  same,
  idle,
  pending,
  cancelled,
}: Readonly<{
  run: (
    request: string,
    input: Input,
    isCurrent: () => boolean,
  ) => Promise<State>;
  cancel: (request: string) => Promise<unknown>;
  same: (left: Input, right: Input) => boolean;
  idle: State;
  pending: State;
  cancelled: State;
}>) {
  let shown: Readonly<{ input: Input; state: State }> | undefined = undefined;
  let running: Readonly<{ input: Input; request: string }> | undefined =
    undefined;
  const listeners = new Set<() => void>();
  const publish = (input: Input | undefined, state: State) => {
    shown = input === undefined ? undefined : { input, state };
    for (const listener of listeners) {
      listener();
    }
  };
  const stop = () => {
    if (running === undefined) {
      return undefined;
    }
    const { input, request } = running;
    running = undefined;
    void runLogged(call(() => cancel(request)).pipe(Effect.ignore));
    return input;
  };
  return {
    subscribe: (listener: () => void) => {
      listeners.add(listener);
      return () => {
        listeners.delete(listener);
      };
    },
    // The state for the caller's current input.
    getSnapshot: (input: Input) =>
      shown !== undefined && same(shown.input, input) ? shown.state : idle,
    start: async (input: Input) => {
      if (running !== undefined && same(running.input, input)) {
        return;
      }
      stop();
      requests += 1;
      const request = `assistance-${requests}`;
      running = { input, request };
      publish(input, pending);
      const state = await run(
        request,
        input,
        () => running?.request === request,
      );
      if (running?.request === request) {
        running = undefined;
        publish(input, state);
      }
    },
    cancel: () => {
      const input = stop();
      if (input !== undefined) {
        publish(input, cancelled);
      }
    },
    // Dismissal, or a caller whose message, account or input changed: forget the preview.
    discard: () => {
      stop();
      publish(undefined, idle);
    },
  };
}

// One reader's explicitly requested summary of one message.
export function createMessageSummary(native: NativeAssistance) {
  const { start, ...summary } = createAssistanceRequest<
    SummaryInput,
    SummaryState
  >({
    run: (request, input, isCurrent) =>
      runLogged(
        generateLocal(
          native,
          {
            request,
            input,
            generate: (id, text) => native.summarize(id, text),
            decode: decodeSummary,
          },
          isCurrent,
        ).pipe(recoverLocal),
      ),
    cancel: (request) => native.cancel(request),
    same: (left, right) =>
      left.text === right.text && left.omitted === right.omitted,
    idle: { kind: 'idle' },
    pending: { kind: 'summarizing' },
    cancelled: { kind: 'cancelled' },
  });
  return { ...summary, summarize: start };
}

export type MessageSummary = ReturnType<typeof createMessageSummary>;

export type AssistanceAvailabilityState =
  | Exclude<AssistanceState<'checking'>, { kind: 'ready' }>
  | { readonly kind: 'available' };

// A readiness check has no cancellable native handle; discard fences its late reply.
const explicitCheck = {
  cancel: () => Promise.resolve(null),
  same: (left: string, right: string) => left === right,
  idle: { kind: 'idle' },
  pending: { kind: 'checking' },
  cancelled: { kind: 'cancelled' },
} as const;

// An explicit, account-scoped check only: no input, prewarming or generation.
export function createAssistanceAvailability(native: NativeAssistance) {
  return createAssistanceRequest<string, AssistanceAvailabilityState>({
    run: () =>
      runLogged(
        availability(native).pipe(
          Effect.map((result) =>
            result === 'available'
              ? ({ kind: 'available' } as const)
              : ({ kind: 'unavailable', reason: result } as const),
          ),
          // oxlint-disable-next-line promise/prefer-await-to-callbacks -- Effect's typed error channel.
          Effect.catchTag('AssistanceFailure', (error) =>
            recoverAssistanceFailure(error),
          ),
        ),
      ),
    ...explicitCheck,
  });
}

export type PrivateCloudReadinessState =
  | { readonly kind: 'idle' | 'checking' | 'cancelled' }
  | { readonly kind: 'checked'; readonly readiness: PrivateCloudReadiness };

// An explicit check for one account's Mail Profile only: no session, prewarming or generation. A
// failed or malformed check fails closed as `unavailable`.
export function createPrivateCloudReadiness(native: NativePrivateCloud) {
  return createAssistanceRequest<string, PrivateCloudReadinessState>({
    run: () =>
      runLogged(
        call(() => native.readiness()).pipe(
          Effect.flatMap((value) =>
            decodeReadiness(value).pipe(Effect.mapError(malformed)),
          ),
          // oxlint-disable-next-line promise/prefer-await-to-callbacks -- Effect's typed error channel.
          Effect.catchTag('AssistanceFailure', (error) =>
            Effect.logError(
              'Private Cloud readiness check failed:',
              error.diagnostic,
            ).pipe(Effect.as('unavailable' as const)),
          ),
          Effect.map((readiness) => ({ kind: 'checked', readiness }) as const),
        ),
      ),
    ...explicitCheck,
  });
}

// Retrying cannot help an ineligible device, refused input or text in a language the model
// cannot write.
export const canRetryAssistance = (state: AssistanceState<string>) =>
  state.kind !== 'refused' &&
  !(
    'reason' in state &&
    (state.reason === 'device-ineligible' ||
      state.reason === 'unsupported-language')
  );

// Draft text --------------------------------------------------------------------------------------

// Why captured Draft text cannot go to assistance. Accepting a result replaces all of it, so it is
// never cut, and a text result cannot retain selected semantic image spans.
export const draftTextIssue = (
  text: string,
  purpose: CapturedDraftText['purpose'] = 'translate',
) => {
  if (text.length > summaryInputLimit) {
    return 'too-long';
  }
  if (text.includes(imageCharacter)) {
    return 'inline-image';
  }
  if (
    isTextTool(purpose) &&
    encodeModelRequest({ operation: purpose, authoredText: text }).length >
      summaryInputLimit
  ) {
    return 'too-long';
  }
  return undefined;
};

export type DraftAssistanceInput = Readonly<
  SummaryInput & { purpose: TextTool | 'reply' | 'generate' }
>;
// The model could not edit the text without guessing a material fact or intent. It carries no
// text: the person edits the original and tries again.
export type DraftAssistanceState =
  | AssistanceState<'generating'>
  | { readonly kind: 'clarification' };

// The Writing tools whose model may ask for clarification instead of answering. Proofread and
// Break into Paragraphs are mechanical and always answer.
const clarifyingTools: ReadonlySet<DraftAssistanceInput['purpose']> = new Set([
  'rewrite',
  'expand',
  'shorten',
  'friendly',
  'neutral',
]);

// What a Writing tool reads from the Draft's authored text; Generate a Draft reads a prompt instead.
export type DraftTextPurpose = 'translate' | TextTool | 'reply';
export type CapturedDraftText = Readonly<{
  purpose: DraftTextPurpose | 'generate';
  draft: Draft;
  selection: Selection;
  text: string;
  // Translation chooses its own language; a refused model input cannot run.
  input: DraftAssistanceInput | undefined;
  // Why a rewrite, reply or prompt input was refused, when the person can act on it.
  issue: 'too-long' | 'inline-image' | undefined;
  // Translate to… read the whole body without a selection, so its panel does not name one.
  whole?: boolean;
}>;

// Whether Rewrite and the other text tools have text: the selection's, or with a collapsed caret any authored text.
// The whole-body check stops at the first visible span without projecting document ranges.
export const canRewrite = (body: Draft['body'], at: Selection) =>
  at.start === at.end
    ? textOf(body).some(({ spans }) =>
        spans.some((span) => !('image' in span) && hasVisibleText(span.text)),
      )
    : hasVisibleText(selectedText(textOf(body), at, summaryInputLimit + 1));

// Only Reply and Reply All Drafts with local quoted correspondence admit a reply suggestion.
export const canSuggestReply = ({ quoted, response }: Draft) =>
  quoted !== undefined && response !== undefined && response.kind !== 'forward';

// The Slash Command Menu's writing tools, in the format bar's Writing tools groups.
export const slashToolGroups = [
  ['generate', 'rewrite', 'reply'],
  ['proofread', 'paragraphs'],
  ['translate'],
  ['expand', 'shorten'],
  ['friendly', 'neutral'],
] as const satisfies ReadonlyArray<
  ReadonlyArray<'generate' | 'reply' | 'translate' | TextTool>
>;
export type SlashTool = (typeof slashToolGroups)[number][number];

// The whole authored body, as a selection.
export const wholeBody = (body: Draft['body']): Selection => ({
  start: 0,
  end: displayOf(textOf(body)).text.length,
});

// The writing tools that apply at a slash query, while the format bar offers `assistance` or
// `translation`: Generate a Draft, Suggest Reply when the Draft admits one, and, while the body has
// authored text besides the query, the text tools and Translate, when that text fits its limit.
export function slashTools(
  body: Draft['body'],
  query: Selection,
  {
    assistance,
    translation,
    reply,
  }: Readonly<{ assistance: boolean; translation: boolean; reply: boolean }>,
): readonly SlashTool[] {
  if (!assistance && !translation) {
    return [];
  }
  const rest = replaceSelection(textOf(body), query, '').document;
  const text = canRewrite(rest, { start: query.start, end: query.start });
  return slashToolGroups.flat().filter((tool) => {
    if (tool === 'translate') {
      return (
        translation &&
        text &&
        selectedText(rest, wholeBody(rest), summaryInputLimit + 1).length <=
          summaryInputLimit
      );
    }
    return (
      assistance && (tool === 'generate' || (tool === 'reply' ? reply : text))
    );
  });
}

// Selected authored text, or the whole authored body, for one text tool.
export const rewriteInput = (
  text: string,
  tool: TextTool = 'rewrite',
): DraftAssistanceInput | undefined =>
  hasVisibleText(text) && draftTextIssue(text, tool) === undefined
    ? {
        purpose: tool,
        text: encodeModelRequest({ operation: tool, authoredText: text }),
        omitted: false,
      }
    : undefined;

// Whether a Generate a Draft prompt describes anything.
export const canGenerate = (prompt: string) => hasVisibleText(prompt);

// A Generate a Draft prompt within the same bound as a rewrite. The model reads only the prompt.
const generateInput = (prompt: string): DraftAssistanceInput | undefined => {
  const text = encodeModelRequest({
    operation: 'generate',
    prompt: prompt.trim(),
  });
  return canGenerate(prompt) && text.length <= summaryInputLimit
    ? { purpose: 'generate', text, omitted: false }
    : undefined;
};

// Captured text belongs to its body revision; replies also capture their admitted context.
export const sameDraftAssistanceSource = (
  captured: Draft,
  current: Draft,
  purpose: CapturedDraftText['purpose'],
) =>
  captured.body === current.body &&
  (purpose !== 'reply' ||
    (captured.to === current.to &&
      captured.cc === current.cc &&
      captured.quoted === current.quoted));

// Response Assistance never admits raw addresses, such as the one in a quoted attribution line:
// every word containing "@" is dropped. Linear in the bounded text it is given.
const withoutAddresses = (text: string) =>
  text
    .split(/(?<space>\s+)/u)
    .filter((word) => !word.includes('@'))
    .join('');

// Drop a cut word regardless of length: it may contain an address whose "@" was left out.
function redactedBoundedInput(text: string, limit: number): SummaryInput {
  const bounded = boundedInput(text, limit);
  const cut = bounded.text.length;
  let start = cut;
  if (bounded.omitted && /\S/u.test(text[cut] ?? '')) {
    while (start > 0 && /\S/u.test(bounded.text[start - 1] ?? '')) {
      start -= 1;
    }
  }
  return {
    text: withoutAddresses(bounded.text.slice(0, start)),
    omitted: bounded.omitted,
  };
}

// Read only the quoted prefix plus one lookahead character, excluding semantic images.
function quotedInput(quoted: SemanticDocument, limit: number): SummaryInput {
  const pieces = function* () {
    for (const [index, { spans }] of quoted.entries()) {
      yield index === 0 ? '' : '\n';
      for (const span of spans) {
        if (!('image' in span)) {
          yield span.text;
        }
      }
    }
  };
  let text = '';
  for (const piece of pieces()) {
    text += piece.slice(0, limit + 1 - text.length);
    if (text.length > limit) {
      break;
    }
  }
  return {
    text: redactedBoundedInput(text, limit).text.trim(),
    omitted: text.length > limit,
  };
}

// A reply Draft's admitted context: its authored text, the display names of its To and Cc
// recipients (never addresses or Bcc) and its already-local quoted message, which is cut so the
// whole input stays within the limit. Only the authored text is replaced by the result.
function captureReplyInput({
  authored,
  recipients,
  quoted,
}: Readonly<{
  authored: string;
  recipients: readonly Recipient[];
  quoted: SemanticDocument;
}>): Pick<CapturedDraftText, 'input' | 'issue'> {
  const issue = draftTextIssue(authored);
  if (issue !== undefined) {
    return { input: undefined, issue };
  }
  let names = '';
  for (const { name } of recipients.slice(0, recipientLimit)) {
    if (name !== undefined) {
      names += names === '' ? '' : ', '.slice(0, 501 - names.length);
      names += name.slice(0, 501 - names.length);
      if (names.length === 501) {
        break;
      }
    }
  }
  // Bound the raw prefix before redaction; removed addresses never refill its budget.
  const shown = redactedBoundedInput(names, 500).text.trim();
  const request = {
    operation: 'reply',
    recipientNames: shown,
    authoredText: authored.trim(),
    quotedText: '',
  } as const;
  const budget = summaryInputLimit - encodeModelRequest(request).length;
  if (budget <= 0) {
    return { input: undefined, issue: 'too-long' };
  }
  const raw = quotedInput(quoted, budget);
  const bounded = jsonBoundedInput(raw.text, budget);
  const context = redactedBoundedInput(raw.text, bounded.text.length);
  if (!hasVisibleText(context.text)) {
    return { input: undefined, issue: undefined };
  }
  return {
    input: {
      purpose: 'reply',
      text: encodeModelRequest({ ...request, quotedText: context.text.trim() }),
      omitted: raw.omitted || context.omitted,
    },
    issue: undefined,
  };
}

export const replyInput = (
  source: Parameters<typeof captureReplyInput>[0],
): DraftAssistanceInput | undefined => captureReplyInput(source).input;

// Generate a Draft reads only its prompt and inserts at the end of the selection, replacing nothing.
export function capturePrompt(
  draft: Draft,
  at: Selection,
  prompt: string,
): CapturedDraftText {
  const input = generateInput(prompt);
  return {
    purpose: 'generate',
    draft,
    selection: { start: at.end, end: at.end },
    text: '',
    input,
    issue: input === undefined && canGenerate(prompt) ? 'too-long' : undefined,
  };
}

// Capture policy is shared by both editors; hosts retain ownership and apply the reviewed edit.
export function captureDraftText(
  purpose: DraftTextPurpose,
  draft: Draft,
  at: Selection,
): CapturedDraftText {
  // A text tool defaults to the whole body; a reply suggestion always replaces the whole body.
  const selection =
    purpose === 'reply' || (isTextTool(purpose) && at.start === at.end)
      ? wholeBody(draft.body)
      : at;
  const text = selectedText(
    textOf(draft.body),
    selection,
    summaryInputLimit + 1,
  );
  let input: DraftAssistanceInput | undefined = undefined;
  let issue: CapturedDraftText['issue'] = undefined;
  if (isTextTool(purpose)) {
    input = rewriteInput(text, purpose);
    issue = input === undefined ? draftTextIssue(text, purpose) : undefined;
  } else if (purpose === 'reply' && draft.quoted !== undefined) {
    ({ input, issue } = captureReplyInput({
      authored: text,
      recipients: [
        ...draft.to.slice(0, recipientLimit),
        ...draft.cc.slice(0, recipientLimit),
      ],
      quoted: draft.quoted,
    }));
  }
  return { purpose, draft, selection, text, input, issue };
}

// One composer's explicitly requested text tool, reply suggestion or prompted draft. The preview is never stored or
// synchronized; the Draft changes only when its owner applies it.
export const createDraftAssistance = (native: NativeAssistance) =>
  createAssistanceRequest<DraftAssistanceInput, DraftAssistanceState>({
    run: (request, input, isCurrent) =>
      runLogged(
        generateLocal(
          native,
          {
            request,
            input,
            // Writing tools and Generate a Draft name their operation in the request.
            generate: (id, text) =>
              input.purpose === 'reply'
                ? native.suggestReply(id, text)
                : native.rewrite(id, text),
            decode: decodeDraftText,
          },
          isCurrent,
        ).pipe(
          Effect.catchIf(
            (error) =>
              error.outcome === 'needs-clarification' &&
              clarifyingTools.has(input.purpose),
            () => Effect.succeed({ kind: 'clarification' } as const),
          ),
          recoverLocal,
        ),
      ),
    cancel: (request) => native.cancel(request),
    same: (left, right) =>
      left.purpose === right.purpose &&
      left.text === right.text &&
      left.omitted === right.omitted,
    idle: { kind: 'idle' },
    pending: { kind: 'generating' },
    cancelled: { kind: 'cancelled' },
  });

export type DraftAssistance = ReturnType<typeof createDraftAssistance>;
