import {
  isEmptyDraft,
  newMessageSender,
  withMailLink,
} from '@private-email/mail-core/drafts';
import { windowProfile } from '@private-email/mail-core/profile-windows';
import { clearInitialURL, getLinkingURL } from 'expo-linking';
import { router } from 'expo-router';
import {
  use,
  useEffect,
  useLayoutEffect,
  useRef,
  useSyncExternalStore,
} from 'react';

import { useCommandPalette } from './command-palette.tsx';
import { useComposerNavigation, useDrafts, useDraftStore } from './mailbox.tsx';
import { profileChoices } from './profile-choices.ts';
import { AccountContext } from './registration-gate.tsx';
import { registration } from './registration.ts';

// The `mailto:` link the system opened last, kept only in memory until a Draft takes it. It belongs
// to the Product Account signed in when it arrived, or else the first one signed in afterwards;
// signing that account out, or into another, drops it.
let waiting: { readonly link: string; owner: string | undefined } | undefined =
  undefined;
// Stops following registration for the waiting link.
let unwatch: (() => void) | undefined = undefined;
const listeners = new Set<() => void>();
const subscribe = (listener: () => void) => {
  listeners.add(listener);
  return () => {
    listeners.delete(listener);
  };
};
const linkWaiting = () => waiting !== undefined;
const publish = () => {
  for (const listener of listeners) {
    listener();
  }
};

// The Product Account signed in now, also during setup.
const signedInAccount = () => {
  const { snapshot } = registration.getSnapshot();
  return snapshot.kind === 'signed-out' ? undefined : snapshot.productAccountId;
};

// Ends the waiting link and returns it.
function settle() {
  const settled = waiting;
  unwatch?.();
  unwatch = undefined;
  waiting = undefined;
  publish();
  return settled;
}

export const isMailLink = (url: string) => /^mailto:/iu.test(url);

// Keeps `url` for a New Message when it is a `mailto:` link; anything else is not for it.
export function receivedMailLink(url: string) {
  if (!isMailLink(url)) {
    return false;
  }
  // Expo keeps the last link for a Router that starts again in this process; this one is held here.
  if (getLinkingURL() === url) {
    clearInitialURL();
  }
  settle();
  const received = { link: url, owner: signedInAccount() };
  waiting = received;
  unwatch = registration.subscribe(() => {
    const account = signedInAccount();
    received.owner ??= account;
    if (account !== received.owner) {
      settle();
    }
  });
  publish();
  return true;
}

// The waiting link for `account`; another account's is dropped.
function takeMailLink(account: string) {
  const taken = settle();
  return taken?.owner === account ? taken.link : undefined;
}

// Starts a Draft holding a waiting `mailto:` link's fields once a Draft can start, from the Startup
// Profile's Default Sending Identity, and opens it in that Profile, as Open Draft does.
export function OpenedMailLinks({
  onTarget,
}: Readonly<{ onTarget: () => void }>) {
  const account = use(AccountContext);
  const store = useDraftStore();
  const state = useDrafts();
  const navigation = useComposerNavigation();
  const { close } = useCommandPalette();
  // The palette's `close` changes as it opens; a starting Draft outlives that.
  const closing = useRef(close);
  useLayoutEffect(() => {
    closing.current = close;
  }, [close]);
  const owner = account?.account;
  const pending = useSyncExternalStore(subscribe, linkWaiting);
  const choices = useSyncExternalStore(profileChoices.subscribe, () =>
    owner === undefined ? undefined : profileChoices.getSnapshot(owner),
  );
  useEffect(() => {
    if (owner !== undefined && choices === undefined) {
      void profileChoices.load(owner);
    }
  }, [owner, choices]);
  const profile =
    account === undefined || choices === undefined
      ? undefined
      : windowProfile({ startup: choices.startup, profiles: account.profiles });
  const sender =
    profile === undefined
      ? undefined
      : newMessageSender(account?.mailboxes ?? [], profile);
  const ready = pending && state.kind === 'ready' && sender !== undefined;
  useEffect(() => {
    const link =
      !ready || owner === undefined ? undefined : takeMailLink(owner);
    if (link === undefined || sender === undefined || profile === undefined) {
      return;
    }
    const start = async () => {
      let draft: string | undefined = undefined;
      try {
        // Creating leaves an open composer first; one that cannot finish stays and drops the link.
        draft = await navigation.create(store, sender, {
          prepare: (created) =>
            store.fill(
              created,
              (each) =>
                isEmptyDraft(each) ? (withMailLink(each, link) ?? each) : each,
              [],
            ),
        });
      } catch {
        // An unexpected rejection, such as a throwing Draft subscriber, drops the link.
      }
      if (draft !== undefined) {
        closing.current();
        onTarget();
        router.navigate({
          pathname: '/compose/[draft]',
          params: { draft, profileId: profile },
        });
      }
    };
    void start();
  }, [ready, owner, sender, profile, navigation, store, onTarget]);
  return null;
}
