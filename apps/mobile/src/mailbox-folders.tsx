import type { UnifiedRole } from '@private-email/mail-core/mailboxes';

import { inboxFolder } from '@private-email/mail-core/imap-inbox';
import {
  createPinsMailbox,
  createUnifiedMailboxRetention,
  favoriteRow,
  folderListing,
  gmailMailbox,
  historyMailbox,
  folderUnlisted,
  inboxUnlisted,
  listedFolder,
  notIncludedDetail,
  pinsMailbox,
  unifiedFolders,
  unifiedRow,
} from '@private-email/mail-core/mailboxes';
import { restoredSelection } from '@private-email/mail-core/profile-windows';
import {
  use,
  useEffect,
  useLayoutEffect,
  useMemo,
  useEffectEvent,
  useReducer,
  useState,
  useSyncExternalStore,
} from 'react';

import type { InboxMailbox } from './private-storage.ts';
import type { MailboxView } from './sidebar.tsx';

import { useLocalization } from './localization.ts';
import { PinsContext } from './pins.tsx';

const noSubscription = () => () => undefined;

// A provider view whose downloaded history the list and saved search can reveal.
type HistoryView = Readonly<{
  mailbox: InboxMailbox | undefined;
  label: string;
}>;

// Wait for one local lookup before clearing a selection beyond the first page.
export function useRestoredSelection(
  onRestored: ((listed: boolean) => void) | undefined,
  options: Parameters<typeof restoredSelection>[0],
) {
  const [checked, setChecked] = useState(false);
  const result = onRestored && restoredSelection(options, checked);
  const id = options.selected?.id;
  const folder = options.selected?.folder ?? inboxFolder;
  const finish = useEffectEvent((listed: boolean) => onRestored?.(listed));
  useEffect(() => {
    if (typeof result === 'boolean') {
      finish(result);
      return undefined;
    }
    if (result === undefined || id === undefined) {
      return undefined;
    }
    let current = true;
    const restore = async () => {
      try {
        await result.showOlder(folder, { id });
      } catch {
        // An unreadable history leaves the original list in place.
      }
      if (current) {
        setChecked(true);
      }
    };
    void restore();
    return () => {
      current = false;
    };
  }, [result, folder, id]);
}

// Reveals `count` more of each view's downloaded history, a page by default; settles once shown.
const revealHistory = (views: readonly HistoryView[], count?: number) =>
  Promise.all(
    views.flatMap(({ mailbox, label }) => {
      const store = historyMailbox(mailbox)?.inbox;
      return store === undefined ? [] : [store.showOlder(label, count)];
    }),
  );

// A searched view, whether it has listed and how much history its mailbox has stored.
const historyState = ({ mailbox, label }: HistoryView) =>
  mailbox === undefined
    ? label
    : [
        mailbox.id,
        label,
        folderUnlisted(mailbox, label),
        JSON.stringify(historyMailbox(mailbox)?.history),
      ].join('\t');

/**
 * Whether saved search has answered `query`: its saved bodies, as
 * `bodiesSearched` says, and the downloaded history of the views searched.
 * While a query is typed, each view reveals all of that history, as scrolling
 * to its end would, so saved results cover it without asking the mail server.
 *
 * @param {string} query - The query typed, if any.
 * @param {HistoryView[]} views - The views and IMAP folders searched.
 * @param {boolean} bodiesSearched - Whether the saved bodies have answered.
 * @returns {boolean} False until the bodies have answered and the views' stored
 *   history is shown.
 */
export function useSearchedHistory(
  query: string,
  views: readonly HistoryView[],
  bodiesSearched: boolean,
) {
  // While a query is typed, each view also shows the saved mail its list leaves out to keep its
  // downloaded mail contiguous, until the query is cleared.
  const searching =
    query === ''
      ? undefined
      : views
          .map(({ mailbox, label }) =>
            [mailbox?.id, label, historyMailbox(mailbox) !== undefined].join(
              '\t',
            ),
          )
          .join('\n');
  const search = useEffectEvent(() =>
    views.flatMap(
      ({ mailbox, label }) =>
        historyMailbox(mailbox)?.inbox.searchHistory(label) ?? [],
    ),
  );
  useEffect(() => {
    if (searching === undefined) {
      return undefined;
    }
    const ends = search();
    return () => {
      for (const end of ends) {
        end();
      }
    };
  }, [searching]);
  // Asks again as a searched view first lists or its mailbox stores more history, since only
  // listed views reveal and only what is stored by then.
  const key =
    query === ''
      ? undefined
      : [query, ...views.map((view) => historyState(view))].join('\n');
  const [read, setRead] = useState<string>();
  const reveal = useEffectEvent(() => revealHistory(views, Infinity));
  useEffect(() => {
    if (key === undefined) {
      return undefined;
    }
    let current = true;
    void (async () => {
      try {
        await reveal();
      } catch {
        // A history that cannot be read leaves the listed mail searched.
      }
      if (current) {
        setRead(key);
      }
    })();
    return () => {
      current = false;
    };
  }, [key]);
  return bodiesSearched && (key === undefined || read === key);
}

// A mailbox shown on its own lists the IMAP folder or Gmail view its window chose; the Inbox is
// listed otherwise. A choice the mailbox no longer offers is dropped from the window's view.
function useMailboxFolder<E>(
  shown: readonly InboxMailbox[],
  // The Inbox entries listed when no other folder is chosen.
  inbox: readonly E[],
  {
    view,
    onView,
  }: Readonly<{
    view: MailboxView;
    onView: (view: MailboxView) => void;
  }>,
) {
  const { t } = useLocalization();
  const { chosen, folder, dropped } = listedFolder(shown, view);
  useEffect(() => {
    if (dropped) {
      onView({ mailbox: view.mailbox });
    }
  }, [dropped, onView, view.mailbox]);
  useFolderUpdates(chosen, folder);
  useRetainedView(chosen, folder);
  const listing = folderListing(t, chosen, folder);
  const messages = listing?.messages;
  const entries = useMemo(
    () =>
      chosen === undefined || messages === undefined
        ? undefined
        : messages.map((message) => ({ mailbox: chosen, message })),
    [chosen, messages],
  );
  // Page the chosen view or each shown mailbox's Inbox.
  const history =
    folder === inboxFolder
      ? shown.map((mailbox) => ({ mailbox, label: inboxFolder }))
      : [{ mailbox: chosen, label: folder }];
  const showOlder = () => {
    void revealHistory(history);
  };
  if (listing === undefined || entries === undefined) {
    return {
      folder,
      history,
      showOlder,
      title: folder === inboxFolder ? undefined : folder,
      listed: inbox,
      // An Inbox not yet listed has not answered a search.
      unlisted: shown.some(({ state }) => inboxUnlisted(state)),
      failure: undefined,
      limited: undefined,
      downloading: undefined,
    };
  }
  const { title, unlisted, failure, limited, downloading } = listing;
  return {
    folder,
    history,
    showOlder,
    title,
    listed: entries,
    unlisted,
    failure,
    limited,
    downloading,
  };
}

// Re-renders as the chosen IMAP folder changes; its listing reads the folder through the store.
function useFolderUpdates(mailbox: InboxMailbox | undefined, folder: string) {
  const inbox =
    mailbox !== undefined && 'openFolder' in mailbox.inbox
      ? mailbox.inbox
      : undefined;
  useSyncExternalStore(inbox?.subscribe ?? noSubscription, () =>
    inbox === undefined || folder === inboxFolder
      ? undefined
      : inbox.folder(folder),
  );
}

// A window retains its chosen Gmail view before requesting it, so another cannot evict it.
function useRetainedView(mailbox: InboxMailbox | undefined, folder: string) {
  const store =
    folder === inboxFolder ? undefined : gmailMailbox(mailbox)?.inbox;
  useLayoutEffect(() => {
    if (store === undefined) {
      return undefined;
    }
    const release = store.retainView(folder);
    void store.openView(folder);
    return release;
  }, [store, folder]);
}

// The folder each listed row is in: its own in a Unified Mailbox or Pins, or else the chosen one.
const folderLookup = (
  entries:
    | ReadonlyArray<
        Readonly<{
          mailbox: Readonly<{ id: string }>;
          message: Readonly<{ id: string }>;
          folder: string;
        }>
      >
    | undefined,
  chosen: string,
) => {
  if (entries === undefined) {
    return (_mailbox: string, _id: string) => chosen;
  }
  const folders = new Map(
    entries.map(({ mailbox, message, folder }) => [
      `${mailbox.id}\n${message.id}`,
      folder,
    ]),
  );
  return (mailbox: string, id: string) =>
    folders.get(`${mailbox}\n${id}`) ?? inboxFolder;
};

// The list a window shows: the Unified Mailbox or Pins it chose, or else its chosen mailbox's
// folder. `folderOf` names the folder or view a row is listed in, which its actions are those of.
export function useListedMailbox<E>(
  shown: readonly InboxMailbox[],
  // The Inbox entries listed when no other folder is chosen.
  inbox: readonly E[],
  options: Readonly<{
    view: MailboxView;
    onView: (view: MailboxView) => void;
  }>,
) {
  const { t } = useLocalization();
  const chosen = useMailboxFolder(shown, inbox, options);
  const role = options.view.unified;
  const unified = useUnifiedMailbox(shown, role);
  const pins = usePinsMailbox(shown, options.view.pins === true);
  const listedEntries = pins?.entries ?? unified?.entries;
  // Kept between renders, so the search entries built from it are too.
  const folderOf = useMemo(
    () => folderLookup(listedEntries, chosen.folder),
    [listedEntries, chosen.folder],
  );
  if (options.view.pins === true) {
    return {
      ...chosen,
      title: favoriteRow(t, pinsMailbox).title,
      listed: pins?.entries ?? [],
      unlisted: pins?.unlisted ?? true,
      failure: pins?.failed === true ? t('pins.listFailed') : undefined,
      // Pins lists every saved message of its Threads at once.
      history: [],
      showOlder: () => undefined,
      missing: [],
      folderOf,
    };
  }
  if (role === undefined || unified === undefined) {
    return {
      ...chosen,
      missing: [],
      folderOf,
    };
  }
  // Page each contributing folder in its own mailbox.
  const history = shown.flatMap((mailbox) =>
    (unifiedFolders(mailbox, role) ?? []).map((label) => ({ mailbox, label })),
  );
  return {
    ...chosen,
    title: unifiedRow(t, role).title,
    listed: unified.entries,
    unlisted: unified.unlisted,
    failure:
      unified.failed.length === 0 ? undefined : t('imap.foldersUnavailable'),
    history,
    showOlder: () => {
      void revealHistory(history);
    },
    // Mailboxes left out of the role, which the list names with the reason.
    missing: unified.missing.map((mailbox) => ({
      mailbox,
      detail: notIncludedDetail(mailbox, role),
    })),
    folderOf,
  };
}

// A Unified Mailbox of the window's mailboxes. Each mailbox's folders or views with the role are
// retained and opened while it is shown, and the list follows them as they sync.
function useUnifiedMailbox(
  mailboxes: readonly InboxMailbox[],
  role: UnifiedRole | undefined,
) {
  const [, changed] = useReducer((count: number) => count + 1, 0);
  const retained = useMemo(
    () => createUnifiedMailboxRetention<InboxMailbox>(changed),
    [changed],
  );
  useLayoutEffect(() => {
    retained.update(mailboxes, role);
  }, [retained, mailboxes, role]);
  useLayoutEffect(
    () => () => {
      retained.dispose();
    },
    [retained],
  );
  return role === undefined ? undefined : retained.listed(mailboxes, role);
}

// The window's Pins: the saved mail of its mailboxes' pinned Threads while `chosen`, followed as
// Pins and the stores change. Undefined while it is not chosen or has not started.
function usePinsMailbox(mailboxes: readonly InboxMailbox[], chosen: boolean) {
  const store = use(PinsContext);
  const [, changed] = useReducer((count: number) => count + 1, 0);
  const pins = useMemo(
    () =>
      chosen ? createPinsMailbox<InboxMailbox>(store, changed) : undefined,
    [store, changed, chosen],
  );
  useLayoutEffect(() => {
    if (pins === undefined) {
      return;
    }
    // A mailbox that left the window leaves the list at once.
    pins.update(mailboxes);
    changed();
  }, [pins, mailboxes]);
  useLayoutEffect(
    () => () => {
      pins?.dispose();
    },
    [pins],
  );
  return pins?.listed(mailboxes);
}
