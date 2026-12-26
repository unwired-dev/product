import type * as Schema from 'effect/Schema';

import * as Effect from 'effect/Effect';
import * as Predicate from 'effect/Predicate';
import * as References from 'effect/References';
import * as SchemaIssue from 'effect/SchemaIssue';

// Codes the native Private Inbox, Registration and Assistance bridges reject with.
const nativeCodes = new Set([
  'assistance-disabled',
  'attachment-missing',
  'cancelled',
  'conflict',
  'declined',
  'delivery-unknown',
  'device-ineligible',
  'enrollment-unavailable',
  'gmail-unavailable',
  'identity-owned',
  'imap-changed',
  'imap-insecure',
  'imap-interrupted',
  'imap-missing',
  'imap-refused',
  'imap-rejected',
  'imap-unsupported',
  'invalid-identity',
  'key-rotation-required',
  'locked',
  'mailbox-invalidated',
  'mailbox-revoked',
  'model-not-ready',
  'not-installed',
  'offline',
  'profile-changed',
  'profile-in-use',
  'refused',
  'removal-refused',
  'same-language',
  'smtp-insecure',
  'smtp-refused',
  'smtp-rejected',
  'stale-authentication',
  'too-large',
  'unavailable',
  'unidentified-language',
  'unsupported-language',
  'unsupported-locale',
  'unsupported-pair',
]);
const errorNames = new Set([
  'AbortError',
  'Error',
  'RangeError',
  'SyntaxError',
  'TimeoutError',
  'TypeError',
]);

// A native rejection's string code, if any.
export const rejectionCode = (cause: unknown) =>
  Predicate.hasProperty(cause, 'code') && Predicate.isString(cause.code)
    ? cause.code
    : undefined;

// Rejections from native hosts and seed providers can carry account data in any
// field, so logs keep only allow-listed codes and error names.
export function rejectionDiagnostic(cause: unknown): string {
  // DOMException has a numeric code, so only string codes are reported as codes.
  if (Predicate.hasProperty(cause, 'code') && Predicate.isString(cause.code)) {
    return nativeCodes.has(cause.code)
      ? `code ${cause.code}`
      : 'unrecognized code';
  }
  if (Predicate.isError(cause)) {
    return errorNames.has(cause.name) ? cause.name : 'unrecognized error';
  }
  return typeof cause;
}

const issueEntries = SchemaIssue.makeFormatterStandardSchemaV1();

// Issue messages can quote the rejected input, so decode failures log only where
// the input failed.
export function decodeDiagnostic(error: Schema.SchemaError): string {
  const paths = issueEntries(error.issue).issues.map(({ path = [] }) =>
    path.length === 0
      ? '(root)'
      : path
          .map((segment) =>
            String(Predicate.isObject(segment) ? segment.key : segment),
          )
          // A record key can hold an email address, such as a hidden Recipient Suggestion's.
          .map((segment) => (segment.includes('@') ? '<address>' : segment))
          .join('.'),
  );
  return `invalid at ${[...new Set(paths)].join(', ')}`;
}

// A content-free progress note, such as why New Mail Notifications did not post. It stays on
// console.log, which hosts do not surface as a failure; React Native forwards it to the unified log.
export const logNote = (...message: ReadonlyArray<string | number>) =>
  Effect.logInfo(...message).pipe(
    Effect.provideService(References.LogToStderr, false),
  );

// Hosts surface console.error as failures (React Native LogBox, Xcode); Effect's
// default logger writes through console.log.
export async function runLogged<A>(
  program: Effect.Effect<A>,
  options?: Readonly<{ signal?: Readonly<AbortSignal> }>,
): Promise<A> {
  return Effect.runPromise(
    program.pipe(Effect.provideService(References.LogToStderr, true)),
    options,
  );
}
