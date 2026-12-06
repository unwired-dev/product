import type { Pins } from '@private-email/mail-core/pins';
import type { RefObject } from 'react';
import type { View } from 'react-native';

import { pinnedThread } from '@private-email/mail-core/pins';
import { createContext, use, useEffect, useState } from 'react';

import { askInSheet } from './design.tsx';
import { useLocalization } from './localization.ts';
import { pins } from './registration.ts';

export const PinsContext = createContext<Pins>(pins);

// A listed message: its ID and, unless it has none, its provider conversation.
type Listed = Parameters<typeof pinnedThread>[0];

const key = (connection: string, thread: string) => `${connection}\n${thread}`;

// Whether a message's Thread is pinned in its Mailbox Connection, among `connections`. Storage is
// read again after every Pin or Unpin; until it is read, nothing is pinned.
export function usePinned(connections: readonly string[]) {
  const store = use(PinsContext);
  const [pinned, setPinned] = useState<ReadonlySet<string>>(new Set());
  const listed = connections.join('\n');
  useEffect(() => {
    let read = 0;
    const load = async () => {
      read += 1;
      const reading = read;
      const stored = await store.pins(listed.split('\n'));
      if (reading === read && stored !== undefined) {
        setPinned(
          new Set(
            stored.map(({ connection, thread }) => key(connection, thread)),
          ),
        );
      }
    };
    void load();
    const unsubscribe = store.subscribe(() => {
      void load();
    });
    return () => {
      read += 1;
      unsubscribe();
    };
  }, [store, listed]);
  return (connection: string, message: Listed) =>
    pinned.has(key(connection, pinnedThread(message)));
}

// Pins, or unpins when `pinned`, each listed message's Thread once, as the selection pane does, and
// resolves to the messages whose Threads storage refused. The changes it refuses are explained in
// one sheet on `anchor`'s window, which counts them when more than one Thread changed.
export function usePinMessages(anchor: RefObject<View | null>) {
  const store = use(PinsContext);
  const { t } = useLocalization();
  return async (
    messages: ReadonlyArray<Readonly<{ connection: string; message: Listed }>>,
    pinned: boolean,
  ) => {
    const threads = new Map(
      messages.map(({ connection, message }) => {
        const thread = pinnedThread(message);
        return [key(connection, thread), { connection, thread }] as const;
      }),
    );
    const changed = await store.changeEach([...threads.values()], pinned);
    // Another account signed in, so the change was stopped, not refused.
    if (changed === undefined) {
      return [];
    }
    const refused = new Set(
      changed.refused.map(({ connection, thread }) => key(connection, thread)),
    );
    const failed = refused.size;
    if (failed === 0) {
      return [];
    }
    const name = pinned ? 'unpin' : 'pin';
    await askInSheet(anchor.current, {
      title:
        changed.asked === 1
          ? t(`pins.${name}Failed`)
          : t(`pins.${name}FailedCount`, { count: failed }),
      detail:
        failed === changed.asked
          ? t('pins.tryAgain')
          : t('pins.tryAgainCount', { count: failed }),
      buttons: [t('common.ok')],
    }).answer;
    return messages.filter(({ connection, message }) =>
      refused.has(key(connection, pinnedThread(message))),
    );
  };
}

// Pin, or Unpin when `pinned`, for a message's Thread in `connection`, as a row or toolbar action.
// A change storage refuses is explained in a sheet on `anchor`'s window.
export function usePinAction(anchor: RefObject<View | null>) {
  const { t } = useLocalization();
  const pin = usePinMessages(anchor);
  return (connection: string, message: Listed, pinned: boolean) => {
    const name = pinned ? 'unpin' : 'pin';
    return {
      name,
      label: t(`contextMenu.${name}`),
      run: () => {
        void pin([{ connection, message }], pinned);
      },
    } as const;
  };
}
