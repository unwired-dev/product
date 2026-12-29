// Links a person may choose to open from a message, and the warnings shown before they do.
// Inspection is local: no lookup, persistence or logging of the destination.

const schemes = /^(?:https?:\/\/|mailto:|tel:)[^\s\p{Cc}]+$/iu;

// A web address whose authority ends where both URL parsers end it: WebKit also ends it at a
// backslash and skips extra slashes, which Foundation reads as part of the authority or path.
const unambiguousWeb = /^https?:\/\/[^/\\?#]+(?:[/?#]|$)/iu;

// Scheme, user information and host of a web address, with the authority boundary WebKit uses;
// React Native has no complete URL parser.
const webAddress =
  /^(?<scheme>https?):[/\\]*(?<authority>[^/\\?#]*)(?<path>[^?#]*)(?<query>\?[^#]*)?/iu;

interface ParsedAddress {
  readonly scheme: string;
  readonly credentials: boolean;
  readonly host: string;
  readonly query: string;
}

const parse = (address: string): ParsedAddress | undefined => {
  // Positional captures: Hermes leaves `groups` unset on some named-group results.
  const [, scheme, authority = '', , query = ''] =
    webAddress.exec(address.trim()) ?? [];
  if (scheme === undefined) {
    return undefined;
  }
  const at = authority.lastIndexOf('@');
  const hostPort = authority.slice(at + 1);
  // A bracket opens an IPv6 host that must close before an optional port.
  const bracketed = /^(?<host>\[[^\]]*\])(?::\d*)?$/u.exec(hostPort);
  if (hostPort.startsWith('[') && bracketed === null) {
    return undefined;
  }
  const host = (bracketed?.[1] ?? hostPort.replace(/:\d*$/u, ''))
    .toLowerCase()
    .replace(/\.$/u, '');
  return host === ''
    ? undefined
    : { scheme: scheme.toLowerCase(), credentials: at !== -1, host, query };
};

// A web, mail or telephone address, as stored Drafts accepted before the authority check below.
export const linkDestination = (raw: string) => {
  const href = raw.trim();
  return schemes.test(href) ? href : undefined;
};

// A destination the person may open: web, mail and telephone addresses only, and web addresses
// only with a host every URL parser agrees on.
export const vettedHref = (raw: string) => {
  const href = linkDestination(raw);
  return href !== undefined &&
    (!/^https?:/iu.test(href) ||
      (unambiguousWeb.test(href) && parse(href) !== undefined))
    ? href
    : undefined;
};

const site = (host: string) => host.replace(/^www\./u, '');

// The addresses in a link's label. An address has a scheme, or is a bare domain whose final label
// is letters or punycode (xn--), an IPv4 address or a bracketed IPv6 address, with an optional
// port and path. The other alternatives pass over other runs of text, such as an email address or a
// file path, so that no part of one reads as an address, but not over the domain after a "//".
// LinkInspection.swift has the same rule.
const labelAddress =
  /(?<full>https?:[/\\]{2}(?:(?:[^\s/\\?#]*@)?\[[\da-f:.]+\](?::\d+)?(?:[/\\?#]\S*)?|\S*[\p{L}\p{M}\p{N}/\\]))|"(?:[^"\\]|\\.){1,64}"@[\p{L}\p{M}\p{N}.-]+|(?<host>(?:[\p{L}\p{N}-]+\.)+(?:\p{L}{2,}|xn--[\da-z-]+)|\d{1,3}(?:\.\d{1,3}){3}|\[(?=[\da-f:.]*::|(?:[\da-f]*:){6})[\da-f:.]+\])(?!\.?[\p{L}\p{M}\p{N}@_-]|[!$%&'’*+=^`{|}~][^\s@]{0,64}@)(?<tail>(?::\d+)?(?:[/\\]\S*|[?#]\S+)?)|[/\\]{2,}|\.{0,2}[/\\]\S*|[\p{L}\p{M}\p{N}@_+%-][\p{L}\p{M}\p{N}@._+%&'’-]*(?:[/\\]\S*)?/giu;

const fileName =
  /\.(?:pdf|docx?|xlsx?|pptx?|odt|ods|odp|rtf|txt|csv|pages|numbers|key|epub|ics|vcf|eml|log|rar|tar|gz|tgz|iso|dmg|pkg|exe|msi|apk|ipa|jpe?g|png|gif|svg|webp|heic|tiff?|bmp|psd|dwg|avi|mkv|wav|aac|flac|webm|html?|css|jsx?|tsx?|json|xml|ya?ml|sql|php|rb|swift)$/iu;

// These file extensions are also top-level domains.
const fileNameOrDomain = /\.(?:java|md|mov|py|sh|zip)$/iu;

// Wording rather than an address: a file name anywhere, and beside other words a file name that
// could be a domain, a dotted number, which can be a version, or a capital after the dot of a
// lowercase word, as in "today.Open".
const wording = (host: string, tail: string, alone: boolean) =>
  !/^www\./iu.test(host) &&
  (fileName.test(host) ||
    (!alone &&
      (fileNameOrDomain.test(host) ||
        (tail === '' && /^[\d.]+$/u.test(host)) ||
        /\p{Ll}\.(?!X[Nn]--)\p{Lu}[^.]*$/u.test(host))));

const labelAddresses = (text: string) => {
  // Invisible characters, such as soft hyphens and emoji variation selectors, do not divide the
  // address that a person reads. An emoji made from a digit or letter, "1️⃣" or "ℹ️", does. An
  // address with a scheme keeps its emoji, because a "#" in one can start the fragment, and its
  // joiners, which Persian and Indic domains can contain.
  const label = text
    .replaceAll(/(?![\u200C\u200D])\p{Cf}/gu, '')
    .replaceAll(
      /(?<full>https?:[/\\]{2}\S*)|(?<emoji>[\d#*]\uFE0F?\u20E3|\u2139\uFE0F)|\u200C|\u200D|[\uFE00-\uFE0F]/giu,
      (_, full?: string, emoji?: string) =>
        full ?? (emoji === undefined ? '' : '•'),
    )
    .trim();
  // Punctuation around an address, as in "(bank.zip)", is not another word.
  const alone =
    (label.match(labelAddress) ?? []).filter((run) => /[\p{L}\p{N}]/u.test(run))
      .length === 1;
  // A closing mark or separator directly before a scheme or "<" ends an address, as in
  // "<https://a.example/b>,<c.example>". An address in a query or fragment is an argument, not
  // another address, until an angle bracket closes it.
  const divided = label.replaceAll(
    /(?<argument>[?#][^\s<>]*)|[)\]}>,;|](?=[([{"'‘“«]?https?:[/\\]{2}|<)/giu,
    (mark, argument?: string) => argument ?? `${mark} `,
  );
  return [...divided.matchAll(labelAddress)].flatMap(
    ([, full, host = '', tail = '']) => {
      if (full !== undefined) {
        return [full];
      }
      return host === '' || wording(host, tail, alone)
        ? []
        : [`https://${host}${tail}`];
    },
  );
};

const numericHost =
  /^(?:\[[\da-f:.]+\]|(?:0x[\da-f]*|\d+)(?:\.(?:0x[\da-f]*|\d+)){0,3})$/iu;

const directionControls = /[‎‏‪-‮⁦-⁩]/u;

const decoded = (value: string, query = false) => {
  try {
    return decodeURIComponent(query ? value.replaceAll('+', ' ') : value);
  } catch {
    return value;
  }
};

// Comparison keys only: React Native's URL implementation does not normalize IP hosts.
const ipv4Key = (host: string) => {
  if (!numericHost.test(host) || host.startsWith('[')) {
    return undefined;
  }
  const words = host.split('.').map((word) => {
    let radix = 10;
    if (/^0x/iu.test(word)) {
      radix = 16;
    } else if (/^0\d/u.test(word)) {
      radix = 8;
    }
    const digits = radix === 16 ? word.slice(2) : word;
    if (radix === 8 && /[89]/u.test(digits)) {
      return Number.NaN;
    }
    return digits === '' ? 0 : Number.parseInt(digits, radix);
  });
  const last = words.pop();
  if (
    last === undefined ||
    !Number.isFinite(last) ||
    last >= 256 ** (4 - words.length) ||
    words.some((word) => !Number.isFinite(word) || word > 255)
  ) {
    return undefined;
  }
  return words.reduce(
    (key, word, index) => key + word * 256 ** (3 - index),
    last,
  );
};

// An embedded IPv4 tail uses four decimal octets, without compact or radix forms.
const ipv6HexTail = (content: string) => {
  if (content.includes('.')) {
    const at = content.lastIndexOf(':');
    const octets = content.slice(at + 1).split('.');
    if (
      octets.length !== 4 ||
      octets.some(
        (word) => !/^(?:0|[1-9]\d{0,2})$/u.test(word) || Number(word) > 255,
      )
    ) {
      return undefined;
    }
    const [a = 0, b = 0, c = 0, d = 0] = octets.map(Number);
    return `${content.slice(0, at + 1)}${(a * 256 + b).toString(16)}:${(c * 256 + d).toString(16)}`;
  }
  return content;
};

const ipv6Key = (host: string) => {
  if (!/^\[[\da-f:.]+\]$/iu.test(host)) {
    return undefined;
  }
  const content = ipv6HexTail(host.slice(1, -1));
  if (content === undefined) {
    return undefined;
  }
  const halves = content
    .split('::')
    .map((half) => (half === '' ? [] : half.split(':')));
  if (halves.length > 2) {
    return undefined;
  }
  const [left = [], right = []] = halves;
  const count = left.length + right.length;
  if (
    (halves.length === 1 ? count !== 8 : count >= 8) ||
    [...left, ...right].some((word) => !/^[\da-f]{1,4}$/iu.test(word))
  ) {
    return undefined;
  }
  return [...left, ...Array.from({ length: 8 - count }, () => '0'), ...right]
    .map((word) => Number.parseInt(word, 16).toString(16))
    .join(':');
};

// Characters that browsers map, ignore or refuse in a domain, so a label that encodes one is invalid.
const neverEncoded =
  /(?![ßς\u200C\u200D])[\p{Changes_When_NFKC_Casefolded}\p{Cs}\u3002]/u;

// The readable form of an encoded international label (xn--), by the Punycode decoding procedure of
// RFC 3492, section 6.2. A malformed label stays as written, so it equals no other host.
const readableLabel = (label: string) => {
  const [, basic = '', digits = ''] =
    /^xn--(?:(?<basic>[\da-z-]+)-)?(?<digits>[\da-z]+)$/u.exec(label) ?? [];
  if (digits === '' || label.length > 63) {
    return label;
  }
  const characters = [...basic];
  let codePoint = 128;
  let index = 0;
  let bias = 72;
  let read = 0;
  while (read < digits.length) {
    const start = index;
    let weight = 1;
    for (let base = 36; ; base += 36) {
      if (read === digits.length) {
        return label;
      }
      // The digits are a to z, then 0 to 9.
      const digit = (Number.parseInt(digits.charAt(read), 36) + 26) % 36;
      read += 1;
      index += digit * weight;
      const threshold = Math.min(Math.max(base - bias, 1), 26);
      if (digit < threshold) {
        break;
      }
      weight *= 36 - threshold;
    }
    const length = characters.length + 1;
    let delta = Math.floor((index - start) / (start === 0 ? 700 : 2));
    delta += Math.floor(delta / length);
    bias = 0;
    while (delta > 455) {
      delta = Math.floor(delta / 35);
      bias += 36;
    }
    bias += Math.floor((36 * delta) / (delta + 38));
    codePoint += Math.floor(index / length);
    index %= length;
    if (codePoint > 0x10_ff_ff) {
      return label;
    }
    const character = String.fromCodePoint(codePoint);
    if (neverEncoded.test(character)) {
      return label;
    }
    characters.splice(index, 0, character);
    index += 1;
  }
  return characters.join('');
};

const comparisonHost = (host: string) => {
  // Domain names ignore variation selectors, but not every invisible character.
  const normalized = decoded(host)
    .replaceAll(/[\uFE00-\uFE0F]/gu, '')
    .normalize('NFC')
    .toLowerCase()
    .replace(/\.$/u, '');
  const ip = ipv4Key(normalized) ?? ipv6Key(normalized);
  return ip === undefined
    ? site(normalized.split('.').map(readableLabel).join('.'))
    : `ip:${ip}`;
};

// Another host than the expected one, or a web address that parsers could read as another host,
// including one whose backslash leaves WebKit no host.
const elsewhere = (address: string, expected: string) => {
  const target = parse(address);
  return target === undefined
    ? /^\s*https?:[^?#]*\\/iu.test(address)
    : !unambiguousWeb.test(address.trim()) ||
        comparisonHost(target.host) !== comparisonHost(expected);
};

// Another site named in the query string, as redirect links do.
const forwardsElsewhere = (address: ParsedAddress) =>
  address.query
    .slice(1)
    .split('&')
    .map((pair) => decoded(pair.slice(pair.indexOf('=') + 1), true))
    .some((value) => elsewhere(value, address.host));

// Each kind of caution, which the hosts describe in the person's language.
export const linkWarnings = {
  text: 'text',
  insecure: 'insecure',
  international: 'international',
  numeric: 'numeric',
  credentials: 'credentials',
  direction: 'direction',
  forwards: 'forwards',
} as const;

// Reasons for caution about a link, given the text it was shown with. An empty list never means
// the destination is safe; it only means none of these signals were found.
export function inspectLink(
  href: string,
  text: string,
): ReadonlyArray<(typeof linkWarnings)[keyof typeof linkWarnings]> {
  const reasons: Array<(typeof linkWarnings)[keyof typeof linkWarnings]> = [];
  if (directionControls.test(decoded(href)) || directionControls.test(text)) {
    reasons.push(linkWarnings.direction);
  }
  const address = parse(href);
  if (address === undefined) {
    return reasons;
  }
  if (labelAddresses(text).some((shown) => elsewhere(shown, address.host))) {
    reasons.push(linkWarnings.text);
  }
  if (/^\s*https:\/\//iu.test(text) && address.scheme === 'http') {
    reasons.push(linkWarnings.insecure);
  }
  const host = decoded(address.host);
  if (/[^\p{ASCII}]/u.test(host) || /(?:^|\.)xn--/u.test(host)) {
    reasons.push(linkWarnings.international);
  }
  if (numericHost.test(host)) {
    reasons.push(linkWarnings.numeric);
  }
  if (address.credentials) {
    reasons.push(linkWarnings.credentials);
  }
  if (forwardsElsewhere(address)) {
    reasons.push(linkWarnings.forwards);
  }
  return reasons;
}

// App-owned destinations keep WebKit URL normalization from losing visible link text.
export const messageLinkHref = (index: number) =>
  `about:blank#unwired-link-${index}`;

export function messageLinkAt<Link>(links: readonly Link[], url: string) {
  const match = /^about:blank#unwired-link-(?<index>0|[1-9]\d*)$/u.exec(url);
  return match === null ? undefined : links[Number(match[1])];
}
