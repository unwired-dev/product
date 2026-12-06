import type { ReactNode } from 'react';

import { act, screen, within } from '@testing-library/react-native';
import { useSyncExternalStore } from 'react';
import { DeviceEventEmitter, TurboModuleRegistry, View } from 'react-native';

import type { InboxProvider } from '../src/mailbox.tsx';
import type { DomainSender } from '../src/settings-window-client.ts';

import {
  BlockDomainWindowRoot,
  FolderChoiceWindowRoot,
  SettingsWindowRoot,
} from '../src/window.tsx';

// AppKit's Settings window beside the Inbox windows: UnwiredCommands' openSettings shows its React
// surface, and closeSettings or its close button removes it.
let shown = false;
let focused = 0;
let openings = 0;
let requestSerial = 0;
let holdOpen = false;
let pendingOpen: (() => void) | undefined = undefined;
// The New Message windows Expand asked AppKit to open, and the windows JavaScript closed.
const composers: Array<{ draft: string; profile: string; origin?: string }> =
  [];
const closed: string[] = [];
// The windows JavaScript brought forward, and the Inbox windows it opened for a returning Draft.
const forward: string[] = [];
const inboxes: Array<{ profile: string; draft: string }> = [];
// The Inbox windows whose sidebar JavaScript asked AppKit to show or hide.
const sidebarToggles: string[] = [];
// The Choose Folders… sheet AppKit shows on an Inbox window or the Settings window.
let sheet: { window: string; connection: string; profile: string } | undefined =
  undefined;
// The Block Domain… sheet AppKit shows on an Inbox window.
let blockSheet: { window: string; sender: DomainSender } | undefined =
  undefined;
const listeners = new Set<() => void>();
const show = (next: boolean) => {
  shown = next;
  for (const listener of listeners) {
    listener();
  }
};
const host = {
  openSettings: (serial?: number) => {
    openings += 1;
    const open = () => {
      requestSerial = serial ?? requestSerial;
      show(true);
    };
    if (holdOpen) {
      pendingOpen = open;
    } else {
      open();
    }
  },
  closeSettings: () => {
    DeviceEventEmitter.emit('settingsClosed', requestSerial);
    requestSerial = 0;
    show(false);
  },
  focusInbox: () => {
    focused += 1;
  },
  // The rest of UnwiredCommands, which the windows' Command Palettes use.
  addListener: () => undefined,
  removeListeners: () => undefined,
  saveFocus: () => undefined,
  restoreFocus: () => undefined,
  guardClose: () => undefined,
  finishClose: (window: string, allowed: boolean) => {
    if (allowed) {
      closed.push(window);
    }
  },
  setWindowProfile: () => undefined,
  openComposer: (draft: string, profile: string, origin: string | null) => {
    composers.push(
      origin === null ? { draft, profile } : { draft, profile, origin },
    );
  },
  openInbox: (profile: string, draft: string) => {
    inboxes.push({ profile, draft });
  },
  focusWindow: (window: string) => {
    forward.push(window);
  },
  toggleSidebar: (window: string) => {
    sidebarToggles.push(window);
  },
  forgetComposerTyping: () => undefined,
  showComposerSelection: () => undefined,
  setComposerIndents: () => undefined,
  setMessageZoomable: () => undefined,
  setMessagePrintable: () => undefined,
  setInboxSelecting: () => undefined,
  printMessage: async () => null,
  exportMessagePDF: async () => null,
  openFolderChoice: (window: string, connection: string, profile: string) => {
    if (sheet === undefined) {
      sheet = { window: `${window}-folder-choice`, connection, profile };
      show(shown);
    }
  },
  openBlockDomain: (window: string, sender: DomainSender) => {
    if (blockSheet === undefined) {
      blockSheet = { window: `${window}-block-domain`, sender };
      show(shown);
    }
  },
  fitSheet: () => undefined,
  closeSheet: (window: string) => {
    if (sheet?.window === window) {
      sheet = undefined;
      show(shown);
    }
    if (blockSheet?.window === window) {
      blockSheet = undefined;
      show(shown);
    }
  },
};

const { get } = TurboModuleRegistry;
beforeEach(() => {
  Reflect.set(TurboModuleRegistry, 'get', (name: string) =>
    name === 'UnwiredCommands' ? host : get(name),
  );
});
afterEach(() => {
  host.closeSettings();
  Reflect.set(TurboModuleRegistry, 'get', get);
  shown = false;
  focused = 0;
  openings = 0;
  requestSerial = 0;
  holdOpen = false;
  pendingOpen = undefined;
  composers.length = 0;
  closed.length = 0;
  forward.length = 0;
  inboxes.length = 0;
  sidebarToggles.length = 0;
  sheet = undefined;
  blockSheet = undefined;
});

const subscribe = (listener: () => void) => {
  listeners.add(listener);
  return () => {
    listeners.delete(listener);
  };
};

// Settings › Email Accounts without IMAP connections.
const none: readonly never[] = [];
const noMailboxes: NonNullable<
  Parameters<typeof InboxProvider>[0]['mailboxes']
> = {
  getSnapshot: () => none,
  subscribe: () => () => undefined,
  load: async () => undefined,
};

// The app's windows: the given Inbox window, the Settings window while it is open, and the
// Choose Folders… sheet over `mailboxes` and the Block Domain… sheet while AppKit shows them.
export function MacWindows({
  children,
  mailboxes,
  ...gate
}: Parameters<typeof SettingsWindowRoot>[0] & {
  readonly children: ReactNode;
  readonly mailboxes?: Parameters<typeof InboxProvider>[0]['mailboxes'];
}) {
  const open = useSyncExternalStore(subscribe, () => shown);
  const choice = useSyncExternalStore(subscribe, () => sheet);
  const blocking = useSyncExternalStore(subscribe, () => blockSheet);
  return (
    <>
      {children}
      {open ? (
        <View testID="settings-window">
          <SettingsWindowRoot
            {...gate}
            inbox={{ mailboxes: mailboxes ?? noMailboxes }}
          />
        </View>
      ) : null}
      {choice === undefined ? null : (
        <View testID="folder-choice-sheet">
          <FolderChoiceWindowRoot
            {...gate}
            {...(mailboxes === undefined ? {} : { inbox: { mailboxes } })}
            window={choice.window}
            connection={choice.connection}
            profile={choice.profile}
          />
        </View>
      )}
      {blocking === undefined ? null : (
        <View testID="block-domain-sheet">
          <BlockDomainWindowRoot
            {...gate}
            window={blocking.window}
            sender={blocking.sender}
          />
        </View>
      )}
    </>
  );
}

// The Block Domain… sheet and the window AppKit shows it on, or null while none is shown.
export const blockDomainSheet = () =>
  screen.queryByTestId('block-domain-sheet');
export const blockDomainParent = () =>
  blockSheet?.window.slice(0, -'-block-domain'.length);

export const folderChoiceSheet = () =>
  within(screen.getByTestId('folder-choice-sheet'));

// The window AppKit shows the Choose Folders… sheet on, or undefined while none is shown.
export const folderChoiceParent = () =>
  sheet?.window.slice(0, -'-folder-choice'.length);

// The Choose Folders… sheet, or null while none is shown.
export const folderChoice = () => screen.queryByTestId('folder-choice-sheet');

export const settingsWindow = () =>
  within(screen.getByTestId('settings-window'));

export const settingsOpen = () =>
  screen.queryByTestId('settings-window') !== null;

export const composerWindows = (): ReadonlyArray<{
  readonly draft: string;
  readonly profile: string;
  readonly origin?: string;
}> => composers;
export const closedWindows = (): readonly string[] => closed;
export const focusedWindows = (): readonly string[] => forward;
export const openedInboxes = (): ReadonlyArray<{
  readonly profile: string;
  readonly draft: string;
}> => inboxes;

export const toggledSidebars = (): readonly string[] => sidebarToggles;

// How often JavaScript asked AppKit to open the Settings window, or bring it forward.
export const settingsOpenings = () => openings;

// How often the Settings window brought an Inbox window forward.
export const inboxFocused = () => focused;

// Command-, opens the Settings window, or brings it forward, without naming a destination.
export const commandComma = async () => {
  await act(async () => {
    host.openSettings();
    await Promise.resolve();
  });
};

// The Settings window's close button.
export const closeSettings = async () => {
  await act(async () => {
    host.closeSettings();
    await Promise.resolve();
  });
};

// AppKit has closed the old window, but JS can render a new request before its root tears down.
// The native open and old close notification are deliberately delivered after that teardown.
export const reopenSettingsWhileClosing = async (reopen: () => void) => {
  const closedSerial = requestSerial;
  holdOpen = true;
  await act(async () => {
    reopen();
  });
  await act(async () => {
    show(false);
  });
  holdOpen = false;
  await act(async () => {
    pendingOpen?.();
    pendingOpen = undefined;
  });
  await act(async () => {
    DeviceEventEmitter.emit('settingsClosed', closedSerial);
  });
};
