import { v } from 'convex/values';
import * as Option from 'effect/Option';
import * as Schema from 'effect/Schema';

export const apnsEnvironmentValidator = v.union(
  v.literal('production'),
  v.literal('sandbox'),
);

export const apnsRecipientValidator = v.object({
  apnsEnvironment: apnsEnvironmentValidator,
  apnsToken: v.string(),
  pushCleanupGeneration: v.number(),
  routeId: v.string(),
  trustedDeviceId: v.id('trustedDevices'),
});

const GmailMinimalPushMetadataSchema = Schema.Struct({
  emailAddress: Schema.NonEmptyString,
  // Gmail also emits JSON integers; watch proofs retain their canonical string IDs.
  historyId: Schema.Union([
    Schema.NonEmptyString,
    Schema.Natural.pipe(Schema.decodeTo(Schema.flip(Schema.FiniteFromString))),
  ]),
});
export type GmailMinimalPushMetadata =
  typeof GmailMinimalPushMetadataSchema.Type;

// Pub/Sub encodes message data as base64; URL-safe encoding is accepted too.
const decodePubSubEnvelope = Schema.decodeUnknownOption(
  Schema.Struct({
    message: Schema.Struct({
      data: Schema.Union([
        Schema.StringFromBase64,
        Schema.StringFromBase64Url,
      ]).pipe(
        Schema.decodeTo(Schema.fromJsonString(GmailMinimalPushMetadataSchema)),
      ),
    }),
  }),
);

export function decodeGmailPushEnvelope(
  envelope: unknown,
): GmailMinimalPushMetadata | null {
  return Option.getOrNull(
    Option.map(decodePubSubEnvelope(envelope), ({ message }) => message.data),
  );
}
