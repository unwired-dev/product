import { crc32 } from 'node:zlib';

import type { GmailInbox, MessageBodyState } from '../src/inbox-store.ts';
import type { createSyntheticGmail } from '../src/testing/gmail-mailbox.ts';

export const ascii = (text: string) => [...Buffer.from(text, 'latin1')];
export const u32 = (value: number) => {
  const bytes = Buffer.alloc(4);
  bytes.writeUInt32BE(value);
  return [...bytes];
};
export const chunk = (type: string, data: readonly number[]) => {
  const content = [...ascii(type), ...data];
  return [...u32(data.length), ...content, ...u32(crc32(Buffer.from(content)))];
};
// Valid zlib-compressed 5-byte IDAT payload; inline-images inspects PNG chunks and IHDR dimensions without decoding pixels.
const emptyIdat = [120, 156, 99, 96, 0, 2, 0, 0, 5, 0, 1];
export const pngBytes = (
  width: number,
  height: number,
  idat: readonly number[] = emptyIdat,
) => [
  ...ascii('\u0089PNG\r\n\u001A\n'),
  ...chunk('IHDR', [...u32(width), ...u32(height), 8, 6, 0, 0, 0]),
  ...chunk('IDAT', idat),
  ...chunk('IEND', []),
];
export const png = (width: number, height: number) =>
  Buffer.from(pngBytes(width, height)).toString('base64');

export const sources = (prefix: string, count: number) =>
  Array.from(
    { length: count },
    (_, index) => `https://images.example/${prefix}/${index}.png`,
  );
export const html = (urls: readonly string[]) =>
  urls.map((url) => `<img src="${url}" alt="Photo">`).join('');

// Delivers a message that shows a small image from each URL.
export const deliverGallery = (
  gmail: Readonly<
    Pick<ReturnType<typeof createSyntheticGmail>, 'deliver' | 'serveRemote'>
  >,
  urls: readonly string[],
) => {
  for (const url of urls) {
    gmail.serveRemote(url, { data: png(2, 2) });
  }
  return gmail.deliver({ content: { html: html(urls) } });
};

export const remote = (state: MessageBodyState | undefined) => {
  if (state?.kind !== 'ready' || state.presentation.rich === undefined) {
    throw new Error(`Expected a rich body, received ${state?.kind}`);
  }
  return state.presentation.rich;
};

// Opens a message in one reader, as the reader view does.
export const open = async (inbox: Readonly<GmailInbox>, id: string) => {
  const reader = Symbol('reader');
  const release = inbox.retainMessage(id, reader);
  await inbox.readMessage(id);
  return {
    reader,
    release,
    shown: () => remote(inbox.messageBody(id, reader)),
  };
};

// Synchronize with observable paused transfers, independent of scheduler turn counts.
export const waitForFetches = (active: () => number, count: number) =>
  vi.waitFor(() => {
    expect(active()).toBe(count);
  });
