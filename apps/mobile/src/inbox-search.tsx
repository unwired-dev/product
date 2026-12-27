import type { Translate } from '@private-email/localization';
import type {
  searchMessages,
  ViewScope,
} from '@private-email/mail-core/mailboxes';
import type { ComponentProps, ReactNode, RefObject } from 'react';
import type { TextInputInstance } from 'react-native';

import { Host, RNHostView, Button as SwiftUIButton } from '@expo/ui/swift-ui';
import {
  buttonStyle,
  accessibilityLabel as spokenLabel,
} from '@expo/ui/swift-ui/modifiers';
import { inboxFolder } from '@private-email/mail-core/imap-inbox';
import {
  inboxMessages,
  inboxUnlisted,
  withoutSearchLeft,
} from '@private-email/mail-core/mailboxes';
import { spacing } from '@private-email/mail-core/theme';
import { use, useDeferredValue, useEffect, useMemo, useState } from 'react';
import {
  ActivityIndicator,
  Keyboard,
  StyleSheet,
  Text,
  useWindowDimensions,
  View,
} from 'react-native';

import type { BarHidden } from './inbox-bar.tsx';
import type { useInboxFilter } from './inbox-filters.tsx';
import type { InboxMailbox } from './private-storage.ts';

import { useCommandPalette, usePaletteHeader } from './command-palette.tsx';
import {
  ArrowKeys,
  SearchToolbar,
  SFSymbol,
  useOutcomeAnnouncement,
} from './design.tsx';
import {
  BarButton,
  BarNotices,
  barHeight,
  BarSpacer,
  FloatingBar,
  KeyboardLift,
  NewMessageButton,
  ReaderSenderContext,
  ScrollEdge,
  SearchField,
  useBarBottomInset,
  useNewMessage,
  WindowBarContext,
} from './inbox-bar.tsx';
import { InboxFilterButton } from './inbox-filters.tsx';
import { SearchScope } from './inbox-heading.tsx';
import { ipad, styles } from './inbox-styles.ts';
import { useLocalization } from './localization.ts';
import { useSearchedHistory } from './mailbox-folders.tsx';
import { useGmailSearch, useSavedResults } from './mailbox.tsx';
import { SidebarToggleContext } from './sidebar-toggle.tsx';
import { textStyles, usePalette } from './theme.ts';

// How far UIKit floats the toolbar's open search field above the keyboard.
const fieldLift = 10;

/**
 * Search's state and results. Search stays open from focusing its field until
 * Close, so editing the query never shows the Inbox in its place. It searches
 * the shown mailbox or folder, or every Inbox of the Profile when a narrower
 * view widens it.
 *
 * @param {RefObject} field - The toolbar's search field.
 * @param {object} options - What Search reads.
 * @param {InboxMailbox[]} options.mailboxes - The Profile's mailboxes.
 * @param {InboxMailbox[]} options.shown - The mailboxes the Inbox shows.
 * @param {object[]} options.listed - The shown mailbox's or folder's messages.
 * @param {object[]} options.history - The Gmail views the shown list reveals
 *   history in.
 * @param {string} options.profile - The Profile's id.
 * @param {ViewScope} options.scoped - The shown view's scope.
 * @param {boolean} options.several - Whether the Profile has several
 *   connections.
 * @param {string | undefined} options.folder - The shown IMAP folder, if any.
 * @returns {object} The query, its results and the field's actions.
 */
export function useInboxSearch(
  field: RefObject<TextInputInstance | null>,
  {
    mailboxes,
    shown,
    listed,
    history,
    profile,
    scoped,
    several,
    folder,
    folderOf,
  }: Readonly<{
    mailboxes: readonly InboxMailbox[];
    shown: readonly InboxMailbox[];
    // The shown mailbox's or folder's messages.
    listed: Parameters<typeof searchMessages<InboxMailbox>>[0];
    // The folder or view each listed message is in.
    folderOf: (mailbox: string, id: string) => string;
    history: Parameters<typeof useSearchedHistory>[1];
    profile: string;
    scoped: ViewScope;
    // Whether the Profile has several connections.
    several: boolean;
    // The shown IMAP folder, if any.
    folder: string | undefined;
  }>,
) {
  const [query, setQuery] = useState('');
  const [opened, setOpened] = useState(false);
  const [all, setAll] = useState(false);
  // Counts Search Mail's requests to focus a field that React Native doesn't own.
  const [focusRequest, setFocusRequest] = useState(0);
  // Counts the field's focus requests and focusings, which show an iPad Saved Search's field.
  const [focusings, setFocusings] = useState(0);
  // Counts the searches a Saved Search starts, each showing its query in the field.
  const [queryRequest, setQueryRequest] = useState(0);
  // A filtered Inbox shows a Search button, so its field appears only once search opens.
  useEffect(() => {
    if (opened) {
      field.current?.focus();
    }
  }, [opened, field]);
  // Typing stays responsive while the list catches up with the latest query.
  const searched = useDeferredValue(query.trim());
  // A narrower view, one connection or one of its folders, can widen search to every Inbox.
  const widens =
    scoped.mailbox !== undefined &&
    (several || (folder !== undefined && folder !== inboxFolder));
  const searchesAll = widens && all;
  const everyInbox = useMemo(() => ({ profile }), [profile]);
  // Search leaves out the rows a mailbox's search leaves out, which the list keeps (#3958).
  const searchable = useMemo(
    () =>
      searchesAll
        ? withoutSearchLeft(
            inboxMessages(mailboxes, everyInbox),
            () => inboxFolder,
          )
        : withoutSearchLeft(listed, folderOf),
    [searchesAll, mailboxes, everyInbox, listed, folderOf],
  );
  // Searches only the mail saved on this device, so it works offline and asks Gmail nothing.
  const { results, bodiesSearched } = useSavedResults(searchable, searched);
  // Saved search covers the downloaded history of each Inbox, or of the shown views.
  const savedAnswered = useSearchedHistory(
    searched,
    searchesAll
      ? mailboxes.map((mailbox) => ({ mailbox, label: inboxFolder }))
      : history,
    bodiesSearched,
  );
  const online = useGmailSearch(
    searchesAll ? mailboxes : shown,
    searched,
    searchesAll ? everyInbox : scoped,
  );
  const type = (text: string) => {
    online.typed(text);
    setQuery(text);
  };
  return {
    query,
    setQuery: type,
    searching: opened || query !== '',
    searched,
    results,
    // Saved mail matches nothing, its bodies and downloaded history included.
    noSavedResults: savedAnswered && results?.length === 0,
    online,
    widens,
    all,
    setAll,
    searchesAll,
    focused: () => {
      setOpened(true);
      setFocusings((count) => count + 1);
    },
    focusRequest,
    focusings: focusRequest + focusings,
    queryRequest,
    // Searches the shown view for `text` as typing it would, and shows it in the field.
    searchFor: (text: string) => {
      setAll(false);
      type(text);
      setQueryRequest((count) => count + 1);
    },
    open: () => {
      setOpened(true);
      setFocusRequest((count) => count + 1);
      field.current?.focus();
    },
    close: () => {
      field.current?.clear();
      type('');
      setOpened(false);
      setAll(false);
      Keyboard.dismiss();
    },
  };
}

// Whether the list is filtered, and whether the bar offers Filter: only while the list is ready
// and no search is open, and never where Filter has no rows to narrow.
const filterState = ({
  on,
  filterable,
  ready,
  searching,
}: Readonly<{
  on: boolean;
  filterable: boolean;
  ready: boolean;
  searching: boolean;
}>) => ({
  filtered: on && filterable,
  offered: filterable && ready && !searching,
});

// The floating bar. Unfiltered: Filter, the search field and New Message. Filtered: what the Inbox
// is filtered by, then Search and New Message; a regular-width window keeps its field instead.
// Searching: the field and Close. The field keeps its place in each, so focusing it never
// remounts it. While `onMessage` is given, a hardware keyboard's Down and Up Arrow in the field
// open the next and previous message, as J and K do (#3858).
export function InboxBar({
  hidden,
  ready,
  field,
  onMessage,
  search: {
    searching,
    query,
    queryRequest,
    focusRequest,
    setQuery,
    focused,
    open,
    close,
  },
  filter,
  filterable,
  onCompose,
  scope,
  notice,
  listNotice,
}: {
  readonly hidden: BarHidden;
  readonly ready: boolean;
  readonly field: RefObject<TextInputInstance | null>;
  readonly onMessage?:
    | ((next: boolean, keepFocus: boolean) => void)
    | undefined;
  readonly search: ReturnType<typeof useInboxSearch>;
  readonly filter: ReturnType<typeof useInboxFilter>;
  // False where Filter has no rows to narrow, such as on the Drafts screen, which offers none.
  readonly filterable: boolean;
  readonly onCompose: ((id: string) => void) | undefined;
  readonly scope: string | undefined;
  readonly notice: ReactNode;
  readonly listNotice?: ReactNode;
}) {
  const { t } = useLocalization();
  const header = usePaletteHeader();
  const inWindow = use(WindowBarContext) !== undefined;
  const bottomInset = useBarBottomInset();
  const { filtered, offered } = filterState({
    on: filter.on,
    filterable,
    ready,
    searching,
  });
  const compact = filtered && !searching && !inWindow;
  // Searching or filtering acts on the list, so it shows where Mailboxes takes its place (#2193).
  const showList = use(SidebarToggleContext)?.showList;
  const listFilter = {
    ...filter,
    setOn: (on: Parameters<typeof filter.setOn>[0]) => {
      showList?.();
      filter.setOn(on);
    },
    setFilter: (next: Parameters<typeof filter.setFilter>[0]) => {
      showList?.();
      filter.setFilter(next);
    },
  };
  let trailing = null;
  if (searching) {
    trailing = (
      <BarButton
        icon="xmark"
        label={t('search.close')}
        onPress={close}
      />
    );
  } else if (onCompose !== undefined) {
    trailing = (
      <NewMessageButton
        onCompose={onCompose}
        scope={scope}
      />
    );
  }
  return (
    <FloatingBar
      hidden={hidden}
      centered={filtered}
      notice={notice}
      listNotice={listNotice}
      bottomInset={bottomInset}
      leading={offered ? <InboxFilterButton state={listFilter} /> : null}
      trailing={trailing}>
      {compact ? <BarSpacer /> : null}
      {compact ? (
        <BarButton
          icon="magnifyingglass"
          label={t('search.title')}
          onPress={open}
        />
      ) : (
        <View
          // Always a native view: gaining the swipe handlers must not re-parent the focused field,
          // which would dismiss its keyboard.
          collapsable={false}
          style={styles.searchField}
          {...(!ipad && searching ? header.swipe : {})}>
          <ArrowKeys
            testID="search-keys"
            style={styles.searchField}
            contentStyle={styles.searchField}
            enabled={onMessage !== undefined}
            onArrow={(key) => {
              onMessage?.(key === 'ArrowDown', true);
            }}>
            <SearchField
              // Match the mount seed to the native field's readiness lifetime, and seed it again
              // with a Saved Search's query.
              key={
                ready || searching ? `field\n${queryRequest}` : 'placeholder'
              }
              onFocus={() => {
                showList?.();
                focused();
              }}
              onQuery={(next) => {
                showList?.();
                setQuery(next);
              }}
              query={query}
              ready={ready || searching}
              search={field}
              unseen={hidden === 'controls'}
              focusRequest={focusRequest}
            />
          </ArrowKeys>
        </View>
      )}
    </FloatingBar>
  );
}

const toolbarEdge = StyleSheet.create({ edge: { left: 0, right: 0 } });

// The compact Inbox's system toolbar in place of the floating bar: Filter, the system search field
// and New Message, which UIKit arranges for each state.
export function InboxToolbar({
  hidden,
  ready,
  search: {
    searching,
    query,
    focusRequest,
    queryRequest,
    setQuery,
    focused,
    close,
  },
  filter,
  onCompose,
  scope,
  notice,
  listNotice,
  paused,
  selection,
  savedName,
}: {
  readonly hidden: boolean;
  readonly ready: boolean;
  readonly search: ReturnType<typeof useInboxSearch>;
  readonly filter: ReturnType<typeof useInboxFilter>;
  readonly onCompose: (id: string) => void;
  readonly scope: string | undefined;
  readonly notice: ReactNode;
  readonly listNotice?: ReactNode;
  // Gmail's usage limit paused synchronization: the toolbar shows the capsule in Filter's place.
  readonly paused?:
    | Readonly<{
        label: string;
        detail?: string;
        spoken?: string;
        onOpen: () => void;
      }>
    | undefined;
  // While messages are selected, their changes take the toolbar.
  readonly selection?:
    | Pick<
        ComponentProps<typeof SearchToolbar>,
        'selectionItems' | 'onSelectionItem'
      >
    | undefined;
  // The opened Saved Search's name, which the field shows until editing begins.
  readonly savedName?: string | undefined;
}) {
  const { t } = useLocalization();
  const colors = usePalette();
  // iPhone's reader covers this single column with its own New Message.
  const reader = use(ReaderSenderContext).sender;
  const message = useNewMessage({
    onCompose,
    scope,
    reader,
    // A covering reader offers its own New Message, whatever search shows beneath it.
    registerCommand: !searching || reader !== undefined,
  });
  const { open: openPalette } = useCommandPalette();
  const bottomInset = useBarBottomInset();
  return (
    <>
      {message?.command}
      {/* Rows fade out over the window's last 72pt, beneath the toolbar's glass. */}
      <ScrollEdge
        style={[toolbarEdge.edge, { display: hidden ? 'none' : 'flex' }]}
      />
      {/* The safe area ends a spacing above the toolbar's glass, so notices sit on it. Above the
          keyboard, search's field takes the bar's place, floated above the keyboard by UIKit. */}
      <KeyboardLift opened={bottomInset - barHeight - spacing.m - fieldLift}>
        <BarNotices
          bottom={bottomInset}
          hidden={hidden}>
          {listNotice}
          {notice}
        </BarNotices>
      </KeyboardLift>
      <InboxFilterButton
        state={filter}
        renderControl={({ label, onToggle, onOpen }) => (
          <SearchToolbar
            accent={colors.accentFill}
            accentInk={colors.accentInk}
            accentOnFill={colors.accentOnFill}
            composeEnabled={message !== undefined && !message.disabled}
            composeLabel={t('drafts.newMessage')}
            covered={hidden}
            filterHint={t('filters.openHint')}
            filterLabel={t('filters.filter')}
            filterSummary={label}
            filterSummaryLabel={
              label === undefined
                ? undefined
                : t('filters.filteredByLabel', { label })
            }
            filteredBy={t('filters.filteredBy')}
            filtered={label !== undefined}
            focusRequest={focusRequest}
            query={query}
            queryRequest={queryRequest}
            savedName={savedName}
            onCompose={() => message?.compose()}
            onFilterOpen={onOpen}
            onFilterToggle={onToggle}
            onPalette={() => {
              openPalette();
            }}
            onSearchClose={close}
            onSearchFocus={focused}
            onSearchText={({ nativeEvent: { text } }) => {
              setQuery(text);
            }}
            paletteLabel={t('commands.openPalette')}
            pausedCaption={paused?.label}
            pausedDetail={paused?.detail}
            pausedHint={t('syncStatus.showDetails')}
            pausedLabel={paused?.spoken}
            pausedTint={colors.statusWarning}
            onPausedOpen={() => paused?.onOpen()}
            placeholder={t('search.placeholder')}
            ready={ready}
            searchLabel={t('search.label')}
            searching={searching}
            destructiveTint={colors.statusDestructive}
            {...selection}
          />
        )}
      />
    </>
  );
}

// While searching, the heading gives way to the scope choice where the view offers one.
export function SearchHeading({
  search: { searching, widens, all, setAll },
  children,
}: {
  readonly search: ReturnType<typeof useInboxSearch>;
  // The Inbox's own heading.
  readonly children: ReactNode;
}) {
  if (!searching) {
    return children;
  }
  return widens ? (
    <SearchScope
      all={all}
      onAll={setAll}
    />
  ) : null;
}

// A mail server search that failed, left IMAP folders out or has another page has not answered
// whether nothing matches.
const searchIncomplete = (search: ReturnType<typeof useGmailSearch>) =>
  search.found !== undefined &&
  (search.found.failures.length > 0 ||
    search.found.limited.length > 0 ||
    search.found.next.size > 0);

// What Searching names. iPhone names the shown scope, as its approved frames do. iPad names what the
// mail servers search, as the Mac does: a single mailbox by its address and several as All
// Mailboxes. Only ready mailboxes that search their server are asked, as the search store does, and
// More from Mail Servers asks only those with another page.
function searchingScope(
  t: Translate,
  {
    searchesAll,
    searched,
    scopeName,
    more,
  }: Readonly<{
    searchesAll: boolean;
    // The mailboxes the online search was given.
    searched: readonly InboxMailbox[];
    scopeName: string;
    more: Readonly<{ next: ReadonlyMap<string, string> }> | undefined;
  }>,
) {
  if (!ipad) {
    return searchesAll ? t('inbox.allInboxes') : scopeName;
  }
  const asked = searched.filter(
    ({ id, state, inbox }) =>
      state.kind === 'ready' &&
      'searchGmail' in inbox &&
      inbox.searchGmail !== undefined &&
      (more === undefined || more.next.has(id)),
  );
  const [only] = asked;
  return asked.length > 1
    ? t('search.allMailboxes')
    : (only?.address ?? scopeName);
}

// A mail server search action as the system button, with its accent text as the label (#3169). It
// spans the column, so the hosted label wraps at the width it is measured at. The host keeps the hosted label within the height it
// first measured, so a longer query, a narrower column or a text size changed while the results
// show would clip the label; a fresh host for each label, width and text size measures it again.
function SearchAction({
  label,
  onPress,
}: {
  readonly label: string;
  readonly onPress: () => void;
}) {
  const colors = usePalette();
  const { fontScale } = useWindowDimensions();
  const [width, setWidth] = useState(0);
  return (
    <View
      style={styles.noticeAction}
      onLayout={(event) => {
        setWidth(Math.round(event.nativeEvent.layout.width));
      }}>
      <Host
        key={`${fontScale} ${width} ${label}`}
        matchContents={{ vertical: true }}>
        <SwiftUIButton
          onPress={onPress}
          modifiers={[buttonStyle('plain'), spokenLabel(label)]}>
          <RNHostView
            boundedByHost
            matchContents={{ vertical: true }}>
            <View
              accessibilityElementsHidden
              style={styles.searchAction}>
              <Text style={[textStyles.body, { color: colors.accentInk }]}>
                {label}
              </Text>
            </View>
          </RNHostView>
        </SwiftUIButton>
      </Host>
    </View>
  );
}

// Gmail's own search, asked once typing pauses, below the results saved on this device, which it
// never replaces. Each mailbox that Gmail could not search says why. While the mail servers are searched,
// Searching names the scope.
function OnlineResults({
  search,
  query,
  scope,
}: {
  readonly search: ReturnType<typeof useGmailSearch>;
  readonly query: string;
  readonly scope: string;
}) {
  const colors = usePalette();
  const { t } = useLocalization();
  const { found, searching } = search;
  if (!search.available || (found === undefined && !searching)) {
    return null;
  }
  return (
    <View style={searching ? styles.fill : undefined}>
      {found?.results.length === 0 && !searchIncomplete(search) ? (
        <Text style={[styles.notice, { color: colors.textSecondary }]}>
          {t('search.onlineEmpty', { query })}
        </Text>
      ) : null}
      {searching ? (
        <View
          accessible
          accessibilityRole="progressbar"
          style={styles.searchState}>
          <ActivityIndicator style={styles.searchingIndicator} />
          <Text
            style={[
              styles.emptyText,
              styles.searchStateText,
              { color: colors.textSecondary },
            ]}>
            {t('search.searchingScope', { scope })}
          </Text>
        </View>
      ) : null}
      {!searching && found !== undefined && found.next.size > 0 ? (
        <SearchAction
          label={t('search.more')}
          onPress={() => {
            void search.more();
          }}
        />
      ) : null}
      {!searching && found !== undefined && found.failures.length > 0 ? (
        <SearchAction
          label={t('search.retry')}
          onPress={() => {
            void search.search();
          }}
        />
      ) : null}
    </View>
  );
}

// VoiceOver hears why mail servers could not be searched once the search has settled.
function useFailureAnnouncement(
  searching: boolean,
  failure: string | undefined,
) {
  useOutcomeAnnouncement(
    searching || failure === '' ? undefined : failure,
    true,
  );
}

// Below the results: No Results when neither saved mail nor a complete mail server answer matches,
// which VoiceOver hears once as it appears and which says alone that the mail servers found
// nothing, as the frames draw it; otherwise the mail server search. iPhone draws No Results
// with the Profile Locked recipe's icon tile and the saved-search line; iPad, as the Mac, names the
// scope and the query.
export function SearchFooter({
  search: { online: search, searched: query, noSavedResults, searchesAll },
  mailboxes,
  shown,
  ready,
  unlisted,
  scopeName,
  folderName,
  failure,
}: {
  readonly search: ReturnType<typeof useInboxSearch>;
  // What search widened to every Inbox covers; undefined while that is unknown, so it has not answered.
  readonly mailboxes: readonly InboxMailbox[] | undefined;
  readonly shown: readonly InboxMailbox[];
  readonly ready: boolean;
  // The listed folder or view is still opening or could not be read, so it has not answered.
  readonly unlisted: boolean;
  readonly scopeName: string;
  readonly folderName: string | undefined;
  // Why mail servers could not be searched, as the list says above their results.
  readonly failure: string | undefined;
}) {
  const colors = usePalette();
  const { t } = useLocalization();
  // Search widened to every Inbox has answered once each of them has listed.
  const answered =
    ready &&
    noSavedResults &&
    !(searchesAll
      ? mailboxes === undefined ||
        mailboxes.some(({ state }) => inboxUnlisted(state))
      : unlisted);
  const noResults =
    answered &&
    !search.searching &&
    !search.found?.results.length &&
    !searchIncomplete(search);
  const title = t('search.noResults');
  useOutcomeAnnouncement(noResults ? title : undefined, true);
  useFailureAnnouncement(search.searching, failure);
  const online = (
    <OnlineResults
      query={query}
      search={search}
      scope={searchingScope(t, {
        searchesAll,
        searched: searchesAll ? (mailboxes ?? []) : shown,
        scopeName,
        more: search.found,
      })}
    />
  );
  if (!noResults) {
    return online;
  }
  return (
    <View style={[styles.searchState, styles.noResults]}>
      <View
        style={
          ipad
            ? styles.noResultsGlyph
            : [styles.noResultsTile, { backgroundColor: colors.fillQuiet }]
        }>
        <SFSymbol
          name="magnifyingglass"
          size={ipad ? 34 : 36}
          color={ipad ? colors.textSecondary : colors.textPrimary}
        />
      </View>
      <Text
        accessibilityRole="header"
        style={[
          styles.emptyTitle,
          styles.noResultsTitle,
          { color: colors.textPrimary },
        ]}>
        {title}
      </Text>
      <Text
        style={[
          styles.emptyText,
          styles.searchStateText,
          { color: colors.textSecondary },
        ]}>
        {ipad
          ? t('search.noResultsDetail', {
              scope: searchesAll
                ? t('inbox.allInboxes')
                : (folderName ?? scopeName),
              query,
            })
          : t('search.empty', { query })}
      </Text>
    </View>
  );
}
