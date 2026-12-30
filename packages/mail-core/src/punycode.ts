// RFC 3492's Punycode parameters, for reading an `xn--` label.
const base = 36;
const tMin = 1;
const tMax = 26;
const adapt = (delta: number, points: number, first: boolean) => {
  let scaled = first ? Math.floor(delta / 700) : Math.floor(delta / 2);
  scaled += Math.floor(scaled / points);
  let k = 0;
  while (scaled > ((base - tMin) * tMax) / 2) {
    scaled = Math.floor(scaled / (base - tMin));
    k += base;
  }
  return k + Math.floor(((base - tMin + 1) * scaled) / (scaled + 38));
};
// A Punycode digit's value: a to z are 0 to 25, 0 to 9 are 26 to 35.
const digit = (character: string) => {
  const code = character.codePointAt(0) ?? 0;
  if (code >= 97 && code <= 122) {
    return code - 97;
  }
  return code >= 48 && code <= 57 ? code - 22 : base;
};
// Whether a code point is a character: in Unicode's range, and not half of a surrogate pair.
const isCharacter = (code: number) =>
  code <= 1_114_111 && (code < 55_296 || code > 57_343);
// The Unicode form of the Punycode after a label's `xn--`, or undefined when it does not decode.
export const decodePunycode = (input: string) => {
  const delimiter = Math.max(0, input.lastIndexOf('-'));
  const output = [...input]
    .slice(0, delimiter)
    .map((character) => character.codePointAt(0) ?? 0);
  let code = 128;
  let index = 0;
  let bias = 72;
  for (let at = delimiter > 0 ? delimiter + 1 : 0; at < input.length;) {
    const old = index;
    for (let k = base, weight = 1; ; k += base) {
      const value = digit(input[at] ?? '');
      at += 1;
      if (value >= base || index >= 2 ** 31) {
        return undefined;
      }
      index += value * weight;
      const threshold = Math.min(tMax, Math.max(tMin, k - bias));
      if (value < threshold) {
        break;
      }
      weight *= base - threshold;
    }
    bias = adapt(index - old, output.length + 1, old === 0);
    code += Math.floor(index / (output.length + 1));
    index %= output.length + 1;
    if (!isCharacter(code)) {
      return undefined;
    }
    output.splice(index, 0, code);
    index += 1;
  }
  return String.fromCodePoint(...output);
};
