import type { ImapFolderView } from '../src/imap-inbox.ts';
import type { MessageBodyState } from '../src/inbox-store.ts';
import type { Asset } from '../src/semantic-document.ts';

type State = Readonly<{ kind: string }>;

const isReady = <S extends State>(
  state: S | undefined,
): state is Extract<S, { kind: 'ready' }> => state?.kind === 'ready';

// Each helper narrows a value, or fails the test with what it found instead.
export const ready = <S extends State>(state: S | undefined) => {
  if (!isReady(state)) {
    throw new Error(`Expected a ready state, received ${state?.kind}`);
  }
  return state;
};

export const present = <T>(
  value: T | null | undefined,
  what = 'a value',
): T => {
  if (value === undefined || value === null) {
    throw new Error(`Expected ${what}`);
  }
  return value;
};

export const first = <T>(items: readonly T[]) => present(items[0], 'an item');

export const pair = <T>([one, two]: readonly T[]) =>
  [present(one, 'two items'), present(two, 'two items')] as const;

export const completed = (asset: Asset | undefined) => {
  if (asset?.state !== 'complete') {
    throw new Error('Expected a complete asset');
  }
  return asset;
};

export const mailbox = <M extends Readonly<{ id: string }>>(
  mailboxes: readonly M[],
  id: string,
) =>
  present(
    mailboxes.find((item) => item.id === id),
    `mailbox ${id}`,
  );

// The messages of an open IMAP folder.
export const listed = (
  inbox: Readonly<{ folder: (name: string) => ImapFolderView }>,
  folder: string,
) => ready(inbox.folder(folder)).messages;

export const rich = (state: MessageBodyState | undefined) =>
  present(ready(state).presentation.rich, 'a rich body');
