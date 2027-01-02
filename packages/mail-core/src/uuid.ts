import * as Effect from 'effect/Effect';
import * as Random from 'effect/Random';

export const uuid = Effect.gen(function* () {
  const bytes: number[] = [];
  for (let i = 0; i < 16; i += 1) {
    bytes.push(yield* Random.nextIntBetween(0, 255));
  }
  bytes[6] = ((bytes[6] ?? 0) % 16) + 64;
  bytes[8] = ((bytes[8] ?? 0) % 64) + 128;
  const hex = bytes.map((byte) => byte.toString(16).padStart(2, '0')).join('');
  return `${hex.slice(0, 8)}-${hex.slice(8, 12)}-${hex.slice(12, 16)}-${hex.slice(16, 20)}-${hex.slice(20)}`;
});
