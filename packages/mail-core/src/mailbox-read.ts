import * as Effect from 'effect/Effect';
import * as Option from 'effect/Option';
import * as Schema from 'effect/Schema';

import type { GraphCategoryChange, GraphChange } from './microsoft-graph.ts';
import type {
  DraftFile,
  MessageSegment,
  OutgoingSend,
} from './outgoing-message.ts';

import {
  decodeDiagnostic,
  rejectionCode,
  rejectionDiagnostic,
} from './diagnostics.ts';

// Hears how many bytes of a provider read have arrived so far.
export type ReadProgress = (received: number) => void;

// Hears a file's bytes received so far from the bytes of the base64 answer serving it, which
// encodes three bytes in four characters.
export const decodedProgress = (
  progress: ReadProgress | undefined,
): ReadProgress | undefined =>
  progress === undefined
    ? undefined
    : (received) => {
        progress(Math.floor((received * 3) / 4));
      };

// The native Registration module's Gmail requests. Native code attaches the Gmail credential.
export interface NativeGmailRequests {
  // Resolves `{ status, body }` for a read of `gmail/v1/users/me/<path>`. `progress` hears how many
  // bytes of Gmail's answer have arrived.
  readonly gmailRequest: (
    path: string,
    query: ReadonlyArray<readonly [string, string]>,
    mailbox: Readonly<{
      address: string;
      generation: string;
      signal?: Readonly<AbortSignal>;
      progress?: ReadProgress;
    }>,
  ) => Promise<unknown>;
  // Resolves `{ status, body }` for Gmail's modify of one message's labels.
  readonly gmailModify: (
    change: Readonly<{
      message: string;
      add: readonly string[];
      remove: readonly string[];
    }>,
    mailbox: Readonly<{ address: string; generation: string }>,
  ) => Promise<unknown>;
  // Resolves `{ status, body }` for Gmail's creation of a user label named `name`.
  readonly gmailCreateLabel: (
    name: string,
    mailbox: Readonly<{ address: string; generation: string }>,
  ) => Promise<unknown>;
  // Resolves `{ status, body }` for Gmail's replacement of the vacation responder with `vacation`,
  // a JSON object that native code sends as the body of `PUT settings/vacation`.
  readonly gmailSaveVacation: (
    vacation: Readonly<Record<string, unknown>>,
    mailbox: Readonly<{ address: string; generation: string }>,
  ) => Promise<unknown>;
  // Sends one message through Gmail's messages.send upload, inserting each asset segment's
  // verified bytes, and joins `threadId` when given. Resolves `{ status, body }` once Gmail
  // answers. Rejects with 'delivery-unknown' when the request may have reached Gmail without an
  // answer; any other rejection means it never left this device.
  readonly gmailSend: (
    message: OutgoingSend,
    mailbox: Readonly<{ address: string; generation: string }>,
  ) => Promise<unknown>;
}

export interface NativeGraphMailbox {
  // Deletes only Drafts-folder messages with this frozen Message-ID. A 204 status/body reply
  // confirms the complete lookup and cleanup; failures retain the device-local cleanup intent.
  readonly graphDiscard: (
    messageId: string,
    mailbox: Readonly<{ address: string; generation: string }>,
  ) => Promise<unknown>;
  // Resolves `{ status, body }` for a Microsoft Graph read of the signed-in person's own mail at
  // `url`; native code refuses any other URL. `progress` hears how many bytes of Graph's answer
  // have arrived.
  readonly graphRequest: (
    url: string,
    mailbox: Readonly<{
      address: string;
      generation: string;
      signal?: Readonly<AbortSignal>;
      progress?: ReadProgress;
    }>,
  ) => Promise<unknown>;
  // Applies one change to one of the signed-in person's own messages: its read state, its whole
  // list of Outlook categories, or a move to a well-known folder name or a folder ID. Native code
  // writes the request, so only these values cross. Resolves `{ status, body }`, the body Graph's view of the message afterwards.
  readonly graphModify: (
    change: Readonly<{ message: string } & GraphChange>,
    mailbox: Readonly<{ address: string; generation: string }>,
  ) => Promise<unknown>;
  // Resolves `{ status, body }` for Graph's update of the automatic replies with `automaticReplies`,
  // the fields to change, which native code sends as the `automaticRepliesSetting` of one
  // `PATCH me/mailboxSettings`. Graph keeps every field it is not sent.
  readonly graphSaveAutomaticReplies: (
    automaticReplies: Readonly<Record<string, unknown>>,
    mailbox: Readonly<{ address: string; generation: string }>,
  ) => Promise<unknown>;
  // Resolves `{ status, body }` for one change to the mailbox's Outlook category list: native code
  // POSTs a new category to `me/outlook/masterCategories`, or PATCHes the colour of, or DELETEs,
  // the category that `category` names there.
  readonly graphChangeCategory: (
    change: GraphCategoryChange,
    mailbox: Readonly<{ address: string; generation: string }>,
  ) => Promise<unknown>;
  // Sends one message through Graph's sendMail as MIME, inserting each asset segment's verified
  // bytes, or sends the Outlook draft `draft` that graphPrepare kept. Resolves `{ status, body }`
  // once Graph answers. Rejects with 'delivery-unknown' when the request may have reached Graph
  // without an answer; any other rejection means it never left this device.
  readonly graphSend: (
    message: Readonly<
      { segments: readonly MessageSegment[] } | { draft: string }
    >,
    mailbox: Readonly<{ address: string; generation: string }>,
  ) => Promise<unknown>;
  // Keeps a message too large for one sendMail request as an Outlook draft in the person's Drafts
  // folder: first deletes the drafts an interrupted attempt left with the same `messageId`, saves
  // the MIME `segments` without files, then attaches each file with its verified bytes, through an
  // upload session when it is too large for one request. Resolves `{ status, body }`: Graph's
  // draft once every file is attached, or the first refused request's answer after deleting the
  // new draft. Nothing is sent, so a failure only tries again.
  readonly graphPrepare: (
    draft: Readonly<{
      segments: readonly MessageSegment[];
      messageId: string;
      files: readonly DraftFile[];
    }>,
    mailbox: Readonly<{ address: string; generation: string }>,
  ) => Promise<unknown>;
}

export const decodeResponse = Schema.decodeUnknownEffect(
  Schema.Struct({ status: Schema.Int, body: Schema.String }),
);
// Gmail's documented 403 usage limits; authorizing Gmail again cannot resolve them.
export const rateLimited = Schema.decodeUnknownOption(
  Schema.fromJsonString(
    Schema.Struct({
      error: Schema.Struct({
        errors: Schema.NonEmptyArray(
          Schema.Struct({
            reason: Schema.Literals([
              'dailyLimitExceeded',
              'rateLimitExceeded',
              'userRateLimitExceeded',
            ]),
          }),
        ),
      }),
    }),
  ),
);
// Gmail's refusal of a request for a scope the grant does not include.
export const missingScope = Schema.decodeUnknownOption(
  Schema.fromJsonString(
    Schema.Struct({
      error: Schema.Struct({
        errors: Schema.NonEmptyArray(
          Schema.Struct({ reason: Schema.Literal('insufficientPermissions') }),
        ),
      }),
    }),
  ),
);
// The time a usage limit's message asks to wait until, as Gmail words it: "Retry after <instant>".
const retryAfter = (body: string) =>
  Schema.decodeOption(
    Schema.fromJsonString(
      Schema.Struct({ error: Schema.Struct({ message: Schema.String }) }),
    ),
  )(body).pipe(
    // Positional capture: Hermes leaves `groups` unset on some named-group results.
    Option.flatMapNullishOr(
      ({ error }) =>
        /Retry after (?<until>\d{4}-\d{2}-\d{2}T\S+?(?:Z|[+-]\d{2}:\d{2}))/u.exec(
          error.message,
        )?.[1],
    ),
    Option.map(Date.parse),
    Option.filter(Number.isFinite),
    Option.map((at) => new Date(at).toISOString()),
  );

// 'authentication' needs Gmail authorized again; 'retry' may succeed on a later synchronization.
export class SyncFailure extends Schema.TaggedError<
  SyncFailure,
  { readonly brand: unique symbol }
>()('SyncFailure', {
  kind: Schema.Literals([
    'authentication',
    'retry',
    'locked',
    'conflict',
    // Native work started before a registration change; a new synchronization opens the cache again.
    'invalidated',
    'revoked',
    'failed',
  ]),
  cause: Schema.Defect(),
  // Logged instead of the cause; see rejectionDiagnostic.
  diagnostic: Schema.String,
  // A 'retry' because of the provider's usage limit, with the ISO instant its answer asked to
  // wait until, when it named one.
  limit: Schema.optional(
    Schema.Struct({ until: Schema.optional(Schema.String) }),
  ),
}) {}

// An answer for another Thread cannot confirm which held replies were deleted.
export const threadMismatch = () =>
  new SyncFailure({
    kind: 'retry',
    cause: 'thread mismatch',
    diagnostic: 'another thread',
  });

// A message or history that Gmail no longer has.
export class GmailNotFound extends Schema.TaggedError<
  GmailNotFound,
  { readonly brand: unique symbol }
>()('GmailNotFound', {}) {}

// Google refused a settings write for a scope the mail grant does not include. Authorizing mail
// again cannot resolve it.
export class GmailMissingScope extends Schema.TaggedError<
  GmailMissingScope,
  { readonly brand: unique symbol }
>()('GmailMissingScope', {}) {}

// Gmail refused the mailbox's grant; authorizing Gmail again is the only remedy.
export const rejectedGrant = (error: unknown) =>
  error instanceof SyncFailure && error.kind === 'authentication';

export class GmailInvalidPage extends Schema.TaggedError<
  GmailInvalidPage,
  { readonly brand: unique symbol }
>()('GmailInvalidPage', {}) {}

export const rejected = (
  cause: unknown,
  otherwise: 'retry' | 'failed',
): SyncFailure => {
  const code = rejectionCode(cause);
  let kind: SyncFailure['kind'] = otherwise;
  if (code === 'gmail-unavailable') {
    kind = 'authentication';
  } else if (code === 'locked' || code === 'conflict') {
    kind = code;
  } else if (code === 'mailbox-revoked') {
    kind = 'revoked';
  } else if (code === 'mailbox-invalidated') {
    kind = 'invalidated';
  }
  return new SyncFailure({
    kind,
    cause,
    diagnostic: rejectionDiagnostic(cause),
  });
};

export const malformed = (
  error: Schema.SchemaError,
  kind: 'retry' | 'failed',
) =>
  new SyncFailure({ kind, cause: error, diagnostic: decodeDiagnostic(error) });

// One Gmail request's `{ status, body }`; a rejected or malformed reply may pass on a later try.
export const gmailResponse = (
  request: (signal: Readonly<AbortSignal>) => Promise<unknown>,
) =>
  Effect.tryPromise({
    try: request,
    catch: (cause) => rejected(cause, 'retry'),
  }).pipe(
    Effect.flatMap(decodeResponse),
    Effect.mapError((failure) =>
      Schema.isSchemaError(failure) ? malformed(failure, 'retry') : failure,
    ),
  );

// Gmail refusing the grant needs authorization again; other HTTP failures may pass on a later try,
// a usage limit's after the time Gmail named.
const httpFailure = (status: number, body: string) => {
  const limited =
    status === 429 || (status === 403 && Option.isSome(rateLimited(body)));
  return new SyncFailure({
    kind:
      status === 401 || (status === 403 && !limited)
        ? 'authentication'
        : 'retry',
    cause: status,
    diagnostic: `status ${status}`,
    ...(limited
      ? {
          limit: Option.match(retryAfter(body), {
            onNone: () => ({}),
            onSome: (until) => ({ until }),
          }),
        }
      : {}),
  });
};

// One provider write's reply: none when the provider refuses it for good because the message or
// its target no longer exists, the decoded body when `accepted` reads its status as success, and
// other HTTP failures classified.
export const providerWrite = Effect.fnUntraced(function* <A>(
  request: () => Promise<unknown>,
  accepted: (status: number) => boolean,
  decode: (body: unknown) => Effect.Effect<A, Schema.SchemaError>,
) {
  const { status, body } = yield* gmailResponse(request);
  if (status === 400 || status === 404) {
    return Option.none<A>();
  }
  if (!accepted(status)) {
    return yield* httpFailure(status, body);
  }
  return Option.some(
    yield* decode(body).pipe(
      Effect.mapError((error) => malformed(error, 'retry')),
    ),
  );
});

// One provider read. A missing resource is GmailNotFound, a continuation the provider no longer
// accepts is GmailInvalidPage, and other HTTP failures are classified.
export const providerRead = Effect.fnUntraced(function* <A>(
  request: (signal: Readonly<AbortSignal>) => Promise<unknown>,
  expired: (status: number) => boolean,
  decode: (body: unknown) => Effect.Effect<A, Schema.SchemaError>,
) {
  const { status, body } = yield* gmailResponse(request);
  if (status === 404) {
    return yield* new GmailNotFound();
  }
  if (expired(status)) {
    return yield* new GmailInvalidPage();
  }
  if (status !== 200) {
    return yield* httpFailure(status, body);
  }
  return yield* decode(body).pipe(
    Effect.mapError((error) => malformed(error, 'retry')),
  );
});
