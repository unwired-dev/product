import type { ComponentProps, ReactNode } from 'react';

import {
  Host,
  Picker,
  Button as SwiftUIButton,
  Text as SwiftUIText,
} from '@expo/ui/swift-ui';
import {
  accessibilityIdentifier,
  buttonStyle,
  controlSize,
  pickerStyle,
  tag,
  tint,
} from '@expo/ui/swift-ui/modifiers';
import {
  inboxCommands,
  mergeCommands,
  sidebarCommands,
} from '@private-email/mail-core/commands';
import { allInboxes, favoriteView } from '@private-email/mail-core/mailboxes';
import { use } from 'react';
import { Text, useWindowDimensions, View } from 'react-native';

import type { SelectionKey } from './design.tsx';
import type { MailboxView } from './sidebar.tsx';

import {
  CommandInput,
  RegisterCommands,
  useCommandPalette,
  useCommandRegistry,
  usePaletteHeader,
} from './command-palette.tsx';
import { ArrowKeys, NavigationChrome } from './design.tsx';
import { WindowBarContext } from './inbox-bar.tsx';
import { barMenuInset, ipad, styles } from './inbox-styles.ts';
import { useLocalization } from './localization.ts';
import { undoNewest } from './organize-status.tsx';
import { SettingsCoveredContext } from './registration-gate.tsx';
import { SidebarToggle, SidebarToggleContext } from './sidebar-toggle.tsx';
import { useLargeText, usePalette } from './theme.ts';

// The Inbox's title and status line, centered in iPhone's navigation bar clear of its Back. The
// bar keeps them at its own size, as UIKit's bar titles do; elsewhere they take up to two lines at
// accessibility text sizes.
export function HeadingTitle({
  title,
  subtitle,
  bar,
  selectAll,
}: {
  readonly title: string;
  // None on iPhone while selecting, whose count is the title alone.
  readonly subtitle: string | undefined;
  readonly bar: boolean | undefined;
  // iPad's Select All, at the title row's trailing end while selecting.
  readonly selectAll?: SelectControl | undefined;
}) {
  const colors = usePalette();
  const header = usePaletteHeader();
  const { width } = useWindowDimensions();
  // The heading stays put above the list, so a long folder name leaves the list room.
  const lines = useLargeText() && !bar ? 2 : 1;
  const scale = bar ? 1 : undefined;
  const text = (
    // The bar takes one native view as its title, so layout must not flatten this one away.
    <View
      collapsable={false}
      style={
        bar
          ? [
              styles.barTitle,
              // Clear of Back and More (…) on both sides, so the title stays centered as the frames
              // draw it. The count alone fits beside Select All and Done, and sits where the title
              // sits above its status line.
              subtitle === undefined
                ? styles.barCount
                : { width: width - 2 * barMenuInset },
            ]
          : styles.headingText
      }>
      <Text
        accessibilityRole="header"
        maxFontSizeMultiplier={scale}
        numberOfLines={lines}
        style={[styles.title, { color: colors.textPrimary }]}
        {...header.action}>
        {title}
      </Text>
      {subtitle === undefined ? null : (
        <View style={styles.subtitle}>
          <Text
            accessibilityLiveRegion="polite"
            // Between Back with More and the bar's trailing edge, a long scope shortens before
            // the status does.
            ellipsizeMode={bar ? 'middle' : 'tail'}
            maxFontSizeMultiplier={scale}
            numberOfLines={lines}
            style={[styles.subtitleText, { color: colors.textSecondary }]}>
            {subtitle}
          </Text>
        </View>
      )}
    </View>
  );
  return bar ? (
    text
  ) : (
    <View style={styles.heading}>
      {text}
      <SelectButton
        control={selectAll}
        testID="select-all"
      />
    </View>
  );
}

// iPad's Select, Done or Select All.
type SelectControl = Readonly<{
  label: string;
  onPress: () => void;
  // Done, which ends selecting.
  done?: boolean;
}>;

// The system's glass capsule, as the iPad Bulk Selection frames draw Select, Done and Select All;
// nothing without a control.
function SelectButton({
  control,
  testID,
}: {
  readonly control: SelectControl | undefined;
  readonly testID: string;
}) {
  const colors = usePalette();
  if (control === undefined) {
    return null;
  }
  const { label, onPress } = control;
  return (
    <Host
      matchContents
      style={[styles.select, control.done === true && styles.selectDone]}>
      <SwiftUIButton
        label={label}
        modifiers={[
          accessibilityIdentifier(testID),
          buttonStyle('glass'),
          tint(colors.textPrimary),
        ]}
        onPress={onPress}
      />
    </Host>
  );
}

// Search's choice between the shown mailbox and every Inbox of the Profile: the system segmented
// control, its chosen segment in the selected chip's graphite with a white label, as
// `UnwiredDesign.m` draws every segmented control.
export function SearchScope({
  all,
  onAll,
}: {
  readonly all: boolean;
  readonly onAll: (all: boolean) => void;
}) {
  const { t } = useLocalization();
  return (
    <Host
      matchContents={{ vertical: true }}
      style={styles.segments}>
      <Picker
        selection={all ? 'all' : 'current'}
        onSelectionChange={(chosen: string) => {
          onAll(chosen === 'all');
        }}
        // The system's extra large size keeps a 44pt touch target.
        modifiers={[pickerStyle('segmented'), controlSize('extraLarge')]}>
        <SwiftUIText modifiers={[tag('all')]}>
          {t('search.allMailboxes')}
        </SwiftUIText>
        <SwiftUIText modifiers={[tag('current')]}>
          {t('search.currentMailbox')}
        </SwiftUIText>
      </Picker>
    </Host>
  );
}

// A hardware keyboard's Command-F runs Search Mail, Command-1 shows All Inboxes (#3437) and
// Command-N runs New Message while the palette offers it (#2174), as on the Mac, outside the Command
// Palette, Settings and a compact window's New Message sheet. Command-Z runs the newest Undo toast's
// Undo, as Edit › Undo does on the Mac (#2188), outside them and a reader or composer that hides the
// toasts. The receiver stays mounted under them: one mounted while iPhone's reader covers the Inbox
// would be out of the window, which takes no keys.
function InboxKeys({
  search,
  show,
  detail,
}: Readonly<{
  search: (() => Promise<void>) | undefined;
  show: (view: MailboxView) => Promise<void>;
  detail: 'reader' | 'composer' | undefined;
}>) {
  const registry = useCommandRegistry();
  const covered = useInboxCovered(detail === 'composer');
  // The compact window, whose composer is a sheet.
  const compact = use(WindowBarContext) === undefined;
  // A composer, or a reader in the compact window, hides the toasts.
  const toasts =
    !covered && (detail === undefined || (detail === 'reader' && !compact));
  return (
    <ArrowKeys
      testID="inbox-keys"
      onInboxKey={(key) => {
        if (key === 'undo') {
          if (toasts) {
            undoNewest();
          }
          return;
        }
        if (covered) {
          return;
        }
        if (key === 'newMessage') {
          void mergeCommands(registry.getSnapshot())
            .find(
              ({ id, disabled }) => id === 'compose' && disabled === undefined,
            )
            ?.run?.();
          return;
        }
        void (key === 'search' ? search?.() : show(favoriteView(allInboxes)));
      }}
    />
  );
}

// Whether the Command Palette, Settings or a compact window's New Message sheet covers the Inbox.
function useInboxCovered(composing: boolean) {
  const palette = useCommandPalette();
  const settingsCovered = use(SettingsCoveredContext);
  // The compact window, whose composer is a sheet.
  const compact = use(WindowBarContext) === undefined;
  return palette.isOpen || settingsCovered || (composing && compact);
}

// While selecting, a hardware keyboard's Command-A runs Select All without deselecting and Escape
// runs Done, as on the Mac (#3527, #3576), outside the covers Command-F and Command-1 keep out of.
export function SelectionKeys({
  keys,
  composing,
}: Readonly<{
  keys: Readonly<Record<SelectionKey, () => void>> | undefined;
  composing: boolean;
}>) {
  const covered = useInboxCovered(composing);
  return (
    <ArrowKeys
      testID="selection-keys"
      onSelectionKey={
        keys === undefined || covered
          ? undefined
          : (key) => {
              keys[key]();
            }
      }
    />
  );
}

// The Inbox heading, which opens the Command Palette by a downward swipe, its accessibility
// action or, on iPad, its command input; and the app-wide and navigation commands the Inbox offers
// while each of their controls is available.
export function InboxHeading({
  children,
  detail,
  account,
  onClose,
  bar,
  searching,
  onLeave,
  onSearch,
  onView,
  covered,
  chrome,
  select,
}: {
  // The title, or search's scope while searching.
  readonly children: ReactNode;
  // On iPhone's single column, the system navigation bar shows the title and owns Back to
  // Mailboxes and its edge swipe; searching hides it.
  readonly bar: boolean | undefined;
  readonly searching: boolean;
  // The open reader or composer; Search Mail leaves it first, since on iPhone and in compact iPad
  // layouts it covers the Inbox. There the composer is a sheet.
  readonly detail: 'reader' | 'composer' | undefined;
  readonly account: Readonly<{ openAccount: () => void }> | undefined;
  readonly onClose: (() => void) | undefined;
  readonly onLeave: () => Promise<boolean>;
  // Opens search; absent until the Inbox can search.
  readonly onSearch: (() => void) | undefined;
  // Shows another mailbox in the list.
  readonly onView: (view: MailboxView) => void;
  // Whether the composer, expanded to the regular-width window, covers the list.
  readonly covered: boolean | undefined;
  // The navigation bar's More menu, or Select All and Done while selecting.
  readonly chrome?:
    | Omit<
        ComponentProps<typeof NavigationChrome>,
        'backLabel' | 'backCount' | 'surface' | 'children'
      >
    | undefined;
  // iPad's Select, or Done while selecting, beside the command input.
  readonly select?: SelectControl | undefined;
}) {
  const { t } = useLocalization();
  const sidebar = use(SidebarToggleContext);
  // The regular-width shell, whose list stays in view beside the reader and the composer.
  const regular = use(WindowBarContext) !== undefined;
  const colors = usePalette();
  const header = usePaletteHeader();
  const inBar = bar === true && !searching;
  const search =
    onSearch === undefined
      ? undefined
      : async () => {
          // Closing also brings the list forward when Mailboxes covers it on iPhone.
          if (onClose !== undefined) {
            if (detail && !(await onLeave())) {
              return;
            }
            onClose();
          }
          sidebar?.showList?.();
          onSearch();
        };
  // Where a reader or composer covers the list, leaves it first; beside them, shows the mailbox, as
  // its row does.
  const show = async (view: MailboxView) => {
    if ((!regular || covered === true) && onClose !== undefined) {
      if (detail && !(await onLeave())) {
        return;
      }
      onClose();
    }
    sidebar?.showList?.();
    onView(view);
  };
  return (
    <>
      <InboxKeys
        search={search}
        show={show}
        detail={detail}
      />
      <RegisterCommands
        offer={() =>
          inboxCommands(t, {
            search,
            inbox:
              onClose === undefined
                ? undefined
                : async () => {
                    if (await onLeave()) {
                      sidebar?.showList?.();
                      onClose();
                    }
                  },
            account:
              account === undefined
                ? undefined
                : () => {
                    account.openAccount();
                  },
          })
        }
      />
      {/* Go To Pins and each Unified Mailbox, which stay reachable here when Favorites hides them. */}
      <RegisterCommands
        offer={() =>
          sidebarCommands(t, {
            unified: (row) => show(favoriteView(row)),
          })
        }
      />
      {/* The bar's title stays inside the swipe's responder, which follows React's tree. */}
      <View {...header.swipe}>
        {bar === true ? (
          <NavigationChrome
            {...(inBar ? chrome : {})}
            backLabel={inBar ? t('mailboxes.back') : undefined}
            surface={colors.surfaceContent}>
            {inBar ? children : null}
          </NavigationChrome>
        ) : null}
        {ipad ? (
          // While Mailboxes hides, its toggle leads the list's command row.
          <View style={styles.commandRow}>
            {sidebar?.shown === false ? <SidebarToggle /> : null}
            <CommandInput style={styles.commands} />
            <SelectButton
              control={select}
              testID="select-messages"
            />
          </View>
        ) : null}
        {inBar ? null : children}
      </View>
    </>
  );
}
