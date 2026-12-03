import type { TurboModule } from 'react-native';

import { useEffect, useRef, useState } from 'react';
import { TurboModuleRegistry } from 'react-native';

type ContactAddress = Readonly<{
  sender: string;
  address: string;
  // The contact's recorded given name, empty when none is recorded.
  given?: string;
}>;

type ContactsModule = TurboModule & {
  // With `ask`, asks for Contacts access when the person has not decided yet; without it, never
  // asks. Then reads every email address of the readable contacts, or none without access.
  readonly addresses: (ask: boolean) => Promise<readonly ContactAddress[]>;
};

// Every email address of the Apple Contacts this app may read, under the contact's name. With
// `ask`, they are read the first time `reading` is true, requesting Contacts access then; without
// it, only contacts already readable are read, each time `reading` turns true or `attempt` changes
// while it is, so access granted meanwhile counts, and they are dropped when it turns false. Until access is granted there are none; `failed` tells that
// reading them failed, and `settled` that the read of this `attempt` finished. They stay in memory on this device,
// never saved or synchronized.
export function useContactAddresses(
  reading: boolean,
  ask = true,
  attempt = 0,
): Readonly<{
  addresses: readonly ContactAddress[];
  failed: boolean;
  settled: boolean;
}> {
  const [read, setRead] = useState<{
    addresses: readonly ContactAddress[];
    failed: boolean;
    attempt?: number;
  }>({ addresses: [], failed: false });
  const asked = useRef(false);
  useEffect(() => {
    if (!reading || (ask && asked.current)) {
      return;
    }
    if (ask) {
      asked.current = true;
    }
    // A read still running when `reading` turns false or a newer attempt starts is dropped without asking.
    let current = true;
    const keep = (next: Readonly<typeof read>) => {
      if (current || ask) {
        setRead(next);
      }
    };
    void (async () => {
      try {
        keep({
          addresses:
            await TurboModuleRegistry.getEnforcing<ContactsModule>(
              'UnwiredContacts',
            ).addresses(ask),
          failed: false,
          attempt,
        });
      } catch {
        // Unreadable contacts leave recent correspondents as the only suggestions.
        keep({ addresses: [], failed: true, attempt });
      }
    })();
    return () => {
      current = false;
      if (!ask) {
        setRead({ addresses: [], failed: false });
      }
    };
  }, [reading, ask, attempt]);
  // A new attempt is pending until its own read finishes.
  return {
    addresses: read.addresses,
    failed: read.failed,
    settled: read.attempt === attempt,
  };
}
