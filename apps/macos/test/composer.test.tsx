import { ok } from 'node:assert/strict';
import { setTimeout as delay } from 'node:timers/promises';

import type { NativeAssistance } from '@private-email/mail-core/assistance';
import type { Draft } from '@private-email/mail-core/drafts';
import type { createMailTemplates } from '@private-email/mail-core/mail-templates';
import type { RegistrationSnapshot } from '@private-email/mail-core/registration';
import type { SemanticDocument } from '@private-email/mail-core/semantic-document';
import type { NativeSendReminderSync } from '@private-email/mail-core/send-reminders';
import type { NativeTranslation } from '@private-email/mail-core/translation';
import type { TextStyle, TurboModule, useColorScheme } from 'react-native';

import { captureDraftText } from '@private-email/mail-core/assistance';
import { createMailAssistanceEnablement } from '@private-email/mail-core/assistance-enablement';
import { createDrafts, draftsOf } from '@private-email/mail-core/drafts';
import { createMailboxes } from '@private-email/mail-core/mailboxes';
import {
  defaultProfile,
  mailboxesOf,
} from '@private-email/mail-core/registration';
import { typedBody } from '@private-email/mail-core/responses';
import {
  imageCharacter,
  imagesOf,
  imageWidthOf,
  textOf,
} from '@private-email/mail-core/semantic-document';
import {
  createSendReminders,
  reminderCity,
  reminderTimes,
} from '@private-email/mail-core/send-reminders';
import {
  createSyntheticDrafts,
  createSyntheticProductSync,
  syntheticSendReminderSync,
} from '@private-email/mail-core/testing/drafts';
import {
  createSyntheticGmail,
  syntheticConnections,
} from '@private-email/mail-core/testing/gmail-mailbox';
import { createSyntheticImap } from '@private-email/mail-core/testing/imap-mailbox';
import { syntheticMailboxes } from '@private-email/mail-core/testing/registration-vault';
import { palette } from '@private-email/mail-core/theme';
import { translationInputLimit } from '@private-email/mail-core/translation';
import {
  act,
  fireEvent,
  render,
  screen,
  waitFor,
  within,
} from '@testing-library/react-native';
import * as Schema from 'effect/Schema';
import { StrictMode, useMemo, useState, useSyncExternalStore } from 'react';
import {
  AccessibilityInfo,
  AppState,
  DeviceEventEmitter,
  StyleSheet,
  TextInput,
  TurboModuleRegistry,
  View,
  processColor,
  ScrollView,
} from 'react-native';

import type { Selection } from '../src/inbox.tsx';
import type { MailboxList } from '../src/private-storage.ts';
import type { MailboxView } from '../src/sidebar.tsx';

import { CommandBar, CommandPaletteProvider } from '../src/command-palette.tsx';
import { DraftComposer } from '../src/evaluation-composer.tsx';
import { Inbox } from '../src/inbox.tsx';
import {
  MailAssistanceContext,
  MailAssistanceGate,
} from '../src/mail-assistance.tsx';
import { InboxProvider, ProfileScope } from '../src/mailbox.tsx';
import { MessageDetail } from '../src/message-detail.tsx';
import { AssistanceContext } from '../src/message-summary.tsx';
import { AccountContext } from '../src/registration-gate.tsx';
import { Mailboxes } from '../src/sidebar.tsx';
import { TranslationContext } from '../src/translation.tsx';
import { documentStorage, templateStorage } from './document-storage.ts';
import { chooseSheetButton, sheetShown } from './native-alert.ts';
import { appleContacts } from './native-contacts.ts';
import {
  chooseMenuItem,
  chooseSubmenuItem,
  dismissMenu,
  menuItems,
  menuSections,
  submenuItems,
} from './native-menu.ts';
import { remindFromSendMenu, sendMenuItem } from './send-menu.tsx';

// The shared CI runner takes seconds to warm up the first composer journey.
jest.setTimeout(30_000);

const parseJson = Schema.decodeSync(Schema.fromJsonString(Schema.Unknown));

const alex = syntheticMailboxes['alex@example.invalid'];
const other = syntheticMailboxes['other@example.invalid'];

const connected = (
  addresses: ReadonlyArray<keyof typeof syntheticMailboxes>,
): Extract<RegistrationSnapshot, { kind: 'connected' }> => ({
  kind: 'connected',
  productAccountId: 'synthetic-product-account',
  signInProvider: 'google',
  mailboxes: JSON.stringify(
    addresses.map((address) => ({
      id: syntheticMailboxes[address],
      address,
      state: 'connected',
    })),
  ),
});

// Registration with an account whose mailboxes the journey changes.
function account(initial: RegistrationSnapshot) {
  let snapshot = { snapshot: initial, busy: false, failed: false };
  const listeners = new Set<() => void>();
  return {
    getSnapshot: () => snapshot,
    subscribe: (listener: () => void) => {
      listeners.add(listener);
      return () => {
        listeners.delete(listener);
      };
    },
    change: (next: RegistrationSnapshot) => {
      snapshot = { snapshot: next, busy: false, failed: false };
      for (const listener of listeners) {
        listener();
      }
    },
  };
}

// Send Reminder storage on this device for `registration`'s account, synchronizing through `sync`
// when given.
function reminderStorage(
  registration: ReturnType<typeof account>,
  sync?: NativeSendReminderSync,
) {
  const { state, open, commit } = documentStorage();
  const native = { openSendReminders: open, commitSendReminders: commit };
  return {
    state,
    store: createSendReminders(
      native,
      registration,
      sync === undefined ? undefined : { native: sync },
    ),
  };
}

// A successful save shows no status, so wait for the store to finish saving instead.
async function savedQuietly(
  drafts: Pick<ReturnType<typeof createDrafts>, 'getSnapshot'>,
) {
  await waitFor(() => {
    expect(drafts.getSnapshot()).toMatchObject({
      kind: 'ready',
      save: 'saved',
    });
  });
  expect(screen.queryByText(/^Draft · /u)).toBeNull();
}

// The body as the composer shows it, which the store holds only after Save or Send: each line's
// spans with the marks their style shows. Linked text shows underlined.
type ShownSpan = { text: string; marks?: string[] };
const shownBody = (body = screen.getByLabelText('Message body')) =>
  body.children.flatMap((line) => {
    if (typeof line === 'string') {
      return [];
    }
    const spans = line.children.flatMap((span): ShownSpan[] => {
      if (typeof span === 'string') {
        return [];
      }
      const style = StyleSheet.flatten<TextStyle>(span.props.style);
      const decoration = style.textDecorationLine ?? '';
      const marks = [
        ...(style.fontWeight === '700' ? ['bold'] : []),
        ...(style.fontStyle === 'italic' ? ['italic'] : []),
        ...(decoration.includes('underline') ? ['underline'] : []),
        ...(decoration.includes('line-through') ? ['strikethrough'] : []),
        ...(style.fontFamily === 'Menlo' ? ['code'] : []),
      ];
      const text = [span.props.children].flat().join('');
      return [marks.length === 0 ? { text } : { text, marks }];
    });
    return [spans];
  });

// Chooses `title` in the composer's Close question.
const answer = async (title: 'Save' | 'Don’t Save' | 'Cancel') => {
  ok(sheetShown()?.title === 'Do you want to save this message as a draft?');
  await act(async () => {
    chooseSheetButton(title);
  });
};

// A promise the test settles.
function deferred() {
  let settle: (value: unknown) => void = () => undefined;
  let fail: (reason: unknown) => void = () => undefined;
  // oxlint-disable-next-line promise/avoid-new -- Hold the native answer until the test settles it.
  const promise = new Promise<unknown>((resolve, reject) => {
    settle = resolve;
    fail = reject;
  });
  return { promise, resolve: settle, reject: fail };
}

// A native model whose answers the test settles, recording each operation and its input.
function scriptedDraftAssistance() {
  const asked: Array<{
    operation: 'rewrite' | 'reply';
    request: string;
    input: string;
    answer: ReturnType<typeof deferred>;
  }> = [];
  const cancelled: string[] = [];
  const respond =
    (operation: 'rewrite' | 'reply') => (request: string, input: string) => {
      const answer = deferred();
      asked.push({ operation, request, input, answer });
      return answer.promise;
    };
  const native: NativeAssistance = {
    availability: () => Promise.resolve('available'),
    summarize: () => Promise.reject(new Error('unused')),
    rewrite: respond('rewrite'),
    suggestReply: respond('reply'),
    cancel: (request) => {
      cancelled.push(request);
      return Promise.resolve(null);
    },
  };
  return { native, asked, cancelled };
}

// Capture queued native input at the same composite-fiber boundary used by fireEvent.
const queuedPress = (label: string, event = 'onPress') => {
  let fiber = screen.getByLabelText(label).unstable_fiber;
  while (fiber !== null) {
    const handler = fiber.memoizedProps?.[event];
    if (typeof handler === 'function') {
      return (input?: unknown) => {
        handler(input);
      };
    }
    fiber = fiber.return;
  }
  throw new Error('Expected a rendered input handler');
};

// A persistent reader notice must scroll with content, outside the fixed toolbar.
function isScrollable(
  element: ReturnType<typeof screen.getByText> | null,
): boolean {
  return (
    element !== null &&
    (element.type === 'RCTScrollView' ||
      element.props.onScroll !== undefined ||
      isScrollable(element.parent))
  );
}

// The AppKit popover that holds an element.
function popoverOf(
  element: ReturnType<typeof screen.getByText> | null,
): ReturnType<typeof screen.getByText> | null {
  return element === null || element.type === 'UnwiredPopover'
    ? element
    : popoverOf(element.parent);
}

// The native scroll view that holds an element.
function scrollOf(
  element: ReturnType<typeof screen.getByText> | null,
): ReturnType<typeof screen.getByText> | null {
  return element === null || element.type === 'RCTScrollView'
    ? element
    : scrollOf(element.parent);
}

const ignore = () => undefined;
// Reads the Inbox at once, as a test's refresh does.
const refreshAtOnce = (load: () => Promise<void>) => load();

// Only the window host boundary is substituted, answering as the native module does.
const windowHostWith = (host: TurboModule) => {
  const get = TurboModuleRegistry.get.bind(TurboModuleRegistry);
  return jest
    .spyOn(TurboModuleRegistry, 'get')
    .mockImplementation((name) =>
      name === 'UnwiredCommands' ? host : get(name),
    );
};

// The native menu sends its events through the window host, which also guards closing.
const menuHost = () => {
  const host: TurboModule &
    Readonly<{
      addListener: typeof ignore;
      removeListeners: typeof ignore;
      guardClose: typeof ignore;
      setComposerIndents: typeof ignore;
      setMessagePrintable: typeof ignore;
    }> = {
    addListener: ignore,
    removeListeners: ignore,
    guardClose: ignore,
    setComposerIndents: ignore,
    setMessagePrintable: ignore,
  };
  return windowHostWith(host);
};

// A save that throws once, as when storage fails unexpectedly, then saves normally.
const failingOnce = (save: () => Promise<boolean>) => {
  let failed = false;
  return async () => {
    if (!failed) {
      failed = true;
      throw new Error('storage failed');
    }
    return save();
  };
};

// Exercise refused and unexpectedly rejected deletion with the real store underneath.
const discardOutcome =
  (discard: ReturnType<typeof createDrafts>['discard'], failure: string) =>
  async (...args: Parameters<typeof discard>) => {
    const removed = await discard(...args);
    if (!removed && failure === 'rejected') {
      throw new Error('unexpected discard failure');
    }
    return removed;
  };

// The app's composition: the Inbox column and the detail column, which shows the composer.
function App({
  registration,
  mailboxes: providedMailboxes,
  drafts,
  openAccount = ignore,
  onRebind = ignore,
  initialDraft,
  profile,
  mailTemplates,
  sendReminders,
  pending,
  refreshInbox = refreshAtOnce,
}: {
  readonly mailboxes?: MailboxList;
  readonly registration: ReturnType<typeof account>;
  readonly drafts: ReturnType<typeof createDrafts>;
  readonly mailTemplates?: ReturnType<typeof createMailTemplates>;
  readonly sendReminders?: ReturnType<typeof createSendReminders>;
  readonly openAccount?: (destination?: string) => void;
  readonly onRebind?: (id: string) => void;
  readonly initialDraft?: string;
  readonly profile?: string;
  // A menu item chosen as AppKit opened the window.
  readonly pending?: 'newMessage';
  readonly refreshInbox?: (load: () => Promise<void>) => Promise<void>;
}) {
  const { snapshot } = useSyncExternalStore(
    registration.subscribe,
    registration.getSnapshot,
  );
  const mailboxes = useMemo(
    () =>
      providedMailboxes ??
      createMailboxes(
        syntheticConnections({
          [alex]: createSyntheticGmail({ messages: 1 }),
          [other]: createSyntheticGmail({
            address: 'other@example.invalid',
            messages: 1,
          }),
        }),
        registration,
      ),
    [registration, providedMailboxes],
  );
  const [composing, setComposing] = useState<string | undefined>(initialDraft);
  const [selected, setSelected] = useState<Selection>();
  const [view, setView] = useState<MailboxView>({});
  return (
    <CommandPaletteProvider
      windowId="composer"
      pending={pending}>
      <CommandBar />
      <AccountContext
        value={{
          mailboxes: mailboxesOf(snapshot),
          openAccount,
          authorizeMailbox: () => Promise.resolve(),
          refreshInbox,
          account: 'synthetic-product-account',
          profiles: [],
          createProfile: () => Promise.resolve(undefined),
          chooseFolders: () => Promise.resolve(true),
        }}>
        <InboxProvider
          drafts={drafts}
          mailboxes={mailboxes}
          mailTemplates={mailTemplates}
          sendReminders={sendReminders}>
          <ProfileScope profile={profile}>
            <Mailboxes
              view={view}
              onView={setView}
              onProfile={() => undefined}
            />
            <Inbox
              composing={composing}
              onCompose={setComposing}
              onSelect={setSelected}
              onView={setView}
              selected={selected}
              view={view}
            />
            {composing === undefined ? null : (
              <DraftComposer
                id={composing}
                onClose={() => {
                  setComposing(undefined);
                }}
                onRebind={(id) => {
                  setComposing(id);
                  onRebind(id);
                }}
              />
            )}
          </ProfileScope>
        </InboxProvider>
      </AccountContext>
    </CommandPaletteProvider>
  );
}

const press = async (name: string) => {
  if (
    name === 'New Message' &&
    screen.queryByRole('button', { name }) === null
  ) {
    await fireEvent.press(
      screen.getByRole('button', { name: 'Open Command Palette' }),
    );
  }
  const button = await screen.findByRole('button', { name });
  await act(async () => {
    await fireEvent.press(button);
  });
};

interface AssetMenuItem {
  readonly id: string;
  readonly title: string;
  readonly checked?: boolean;
  readonly items?: readonly AssetMenuItem[];
}

// An asset row's native context menu, which a secondary click opens.
const assetMenuOf = (row: ReturnType<typeof screen.getByLabelText>) => {
  let node = row.parent;
  while (node !== null && node.type !== 'UnwiredContextMenu') {
    node = node.parent;
  }
  if (node === null) {
    throw new Error('Expected a context menu');
  }
  const sections: ReadonlyArray<{ readonly items: readonly AssetMenuItem[] }> =
    node.props.sections;
  const onSelect: (event: { nativeEvent: { id: string } }) => void =
    node.props.onSelect;
  return { sections, onSelect };
};

// The row menu's Image Size submenu items.
const imageSizesOf = (row: ReturnType<typeof screen.getByLabelText>) =>
  assetMenuOf(row).sections.flatMap(({ items }) =>
    items.flatMap((item) => item.items ?? []),
  );

const checkedSizes = (row: ReturnType<typeof screen.getByLabelText>) =>
  imageSizesOf(row)
    .filter(({ checked }) => checked === true)
    .map(({ title }) => title);

const chooseSize = async (
  row: ReturnType<typeof screen.getByLabelText>,
  title: string,
) => {
  const item = imageSizesOf(row).find((each) => each.title === title);
  ok(item, `Expected ${title}`);
  const { onSelect } = assetMenuOf(row);
  await act(async () => {
    onSelect({ nativeEvent: { id: item.id } });
  });
};

// Each body line's alignment and its spans' flattened styles.
const shownFormatting = (body: ReturnType<typeof screen.getByLabelText>) =>
  body.children.flatMap((line) =>
    typeof line === 'string'
      ? []
      : [
          {
            align: StyleSheet.flatten<TextStyle>(line.props.style).textAlign,
            spans: line.children.flatMap((span) =>
              typeof span === 'string'
                ? []
                : [
                    {
                      color: StyleSheet.flatten<TextStyle>([
                        body.props.style,
                        line.props.style,
                      ]).color,
                      ...StyleSheet.flatten<TextStyle>(span.props.style),
                    },
                  ],
            ),
          },
        ],
  );

// Stores the composer's version with Close and Save, closing it.
const saveAndClose = async () => {
  await press('Close');
  await answer('Save');
};

// Opens a Draft from alex's mailbox with the content `edit` gives it, beside Mail Template storage
// holding what `seed` saves and Send Reminder storage synchronizing through `sync` when given.
// `reopen` opens it again in a new composer.
async function composeWithTemplates(
  edit: (draft: Draft) => Draft,
  seed?: (store: ReturnType<typeof createMailTemplates>) => Promise<void>,
  sync?: NativeSendReminderSync,
) {
  const registration = account(connected(['alex@example.invalid']));
  const storage = createSyntheticDrafts(() => 'synthetic-product-account');
  const drafts = createDrafts(storage.native, registration);
  await drafts.load();
  const templates = templateStorage(registration);
  const reminders = reminderStorage(registration, sync);
  await seed?.(templates.store);
  const created = await drafts.create({
    id: alex,
    address: 'alex@example.invalid',
  });
  ok(created);
  const id: string = created;
  const draft = draftsOf(drafts.getSnapshot()).find((each) => each.id === id);
  ok(draft);
  await drafts.update(edit(draft), draft);
  const reopen = async () => {
    await render(
      <App
        drafts={drafts}
        registration={registration}
        initialDraft={id}
        mailTemplates={templates.store}
        sendReminders={reminders.store}
      />,
    );
    await screen.findByLabelText('Message body');
    // The composer reads its templates and reminder after it opens.
    await act(async () => {
      await templates.store.templates(defaultProfile);
      await reminders.store.reminders(defaultProfile);
    });
  };
  await reopen();
  return { ...templates, reminders, drafts, storage, id, reopen, registration };
}

// Chooses New Template from This Message… and Save Template with `name`.
const saveAsTemplate = async (name: string) => {
  await press('Templates');
  await chooseMenuItem('New Template from This Message…');
  expect(sheetShown()).toMatchObject({
    title: 'New Template',
    buttons: ['Save Template', 'Cancel'],
    field: 'Template name',
  });
  await act(async () => {
    chooseSheetButton('Save Template', name);
  });
};

// Dismisses the sheet saying the template was not saved because of `detail`.
const templateNotSaved = async (detail: string) => {
  await waitFor(() => {
    expect(sheetShown()).toMatchObject({ title: 'Template not saved', detail });
  });
  await act(async () => {
    chooseSheetButton('OK');
  });
};

// Chooses `title` in the format bar's Writing tools menu, or `language` in its Translate To
// submenu.
const writingTool = async (title: string, language?: string) => {
  await press('Writing tools');
  await (language === undefined
    ? chooseMenuItem(title)
    : chooseSubmenuItem(title, language));
};

// The Writing tools menu's item titled `title`; undefined while the menu is not offered.
const writingToolsItem = async (title: string) => {
  if (screen.queryByRole('button', { name: 'Writing tools' }) === null) {
    return undefined;
  }
  await press('Writing tools');
  const item = menuItems().find((each) => each.title === title);
  await dismissMenu();
  return item;
};

// Choosing a message leaves the open composer for the reader.
const chooseMessage = async () => {
  const [row] = await screen.findAllByRole('button', {
    name: /Synthetic message 0/u,
  });
  ok(row !== undefined);
  await act(async () => {
    await fireEvent.press(row);
  });
};

describe('composing Drafts', () => {
  /* oxlint-disable vitest/max-expects -- Each journey proves one composer path end to end. */
  it('does not substitute a sender for the selected receive-only mailbox', async () => {
    expect.hasAssertions();
    const initial = connected(['alex@example.invalid']);
    const registration = account({
      ...initial,
      mailboxes: JSON.stringify([
        ...mailboxesOf(initial),
        {
          id: 'imap',
          address: 'imap@example.invalid',
          provider: 'imap',
          imap: {
            host: 'imap.example.invalid',
            port: 993,
            username: 'imap',
          },
          state: 'connected',
        },
      ]),
    });
    const imap = createSyntheticImap({ address: 'imap@example.invalid' });
    const connections = createMailboxes(
      syntheticConnections(
        { [alex]: createSyntheticGmail({ messages: 1 }) },
        { imap: imap.native },
      ),
      registration,
    );
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    const drafts = createDrafts(storage.native, registration);
    await render(
      <App
        drafts={drafts}
        registration={registration}
        mailboxes={{
          ...connections,
          getSnapshot: connections.getConnections,
        }}
      />,
    );
    // The Command Palette's New Message follows the floating bar's button.
    const palette = async () => {
      await press('Open Command Palette');
      return within(screen.getByTestId('command-palette'));
    };
    await press('Inbox. In imap@example.invalid');
    expect(screen.getByRole('button', { name: 'New Message' })).toBeDisabled();
    await press('New Message');
    const receiveOnly = await palette();
    expect(
      receiveOnly.queryByRole('button', { name: 'New Message' }),
    ).toBeNull();
    await fireEvent(screen.getByPlaceholderText('Type a command'), 'keyPress', {
      nativeEvent: { key: 'Escape' },
    });
    expect(draftsOf(drafts.getSnapshot())).toHaveLength(0);
    await press('All Inboxes');
    const unified = await palette();
    const command = unified.getByRole('button', { name: 'New Message' });
    await act(async () => {
      await fireEvent.press(command);
    });
    await expect(
      screen.findByRole('button', { name: 'Send from alex@example.invalid' }),
    ).resolves.toBeEnabled();
    expect(draftsOf(drafts.getSnapshot())[0]?.connection).toBe(alex);
  });

  it('does not substitute a sender while the selected mailbox waits for authorization', async () => {
    expect.hasAssertions();
    const initial = connected([
      'alex@example.invalid',
      'other@example.invalid',
    ]);
    const registration = account(initial);
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    const drafts = createDrafts(storage.native, registration);
    await render(
      <App
        drafts={drafts}
        registration={registration}
      />,
    );
    await press('Inbox. In alex@example.invalid');
    const lapse = async (state: 'authorization' | 'connected') => {
      await act(() => {
        registration.change({
          ...initial,
          mailboxes: JSON.stringify([
            { id: alex, address: 'alex@example.invalid', state },
            { id: other, address: 'other@example.invalid', state: 'connected' },
          ]),
        });
      });
    };
    await lapse('authorization');
    expect(
      screen.getByRole('button', { name: 'Inbox. In alex@example.invalid' }),
    ).toBeSelected();
    expect(
      screen.getByText(
        'alex@example.invalid · Gmail needs your permission again',
      ),
    ).toBeVisible();
    expect(screen.getByRole('button', { name: 'New Message' })).toBeDisabled();
    await press('New Message');
    expect(draftsOf(drafts.getSnapshot())).toHaveLength(0);
    await lapse('connected');
    await press('New Message');
    await expect(
      screen.findByRole('button', { name: 'Send from alex@example.invalid' }),
    ).resolves.toBeEnabled();
    expect(draftsOf(drafts.getSnapshot())[0]?.connection).toBe(alex);
  });

  // Cold CI runs need extra time for the suite's first React Native render.
  it('creates a unified Inbox Draft only from the window’s Profile', async () => {
    expect.hasAssertions();
    const initial = connected([
      'alex@example.invalid',
      'other@example.invalid',
    ]);
    const registration = account({
      ...initial,
      mailboxes: JSON.stringify([
        { id: alex, address: 'alex@example.invalid', state: 'connected' },
        {
          id: other,
          address: 'other@example.invalid',
          state: 'connected',
          profile: 'work',
        },
      ]),
    });
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    const drafts = createDrafts(storage.native, registration);
    const view = (profile: string) => (
      <App
        drafts={drafts}
        registration={registration}
        profile={profile}
      />
    );
    const app = await render(view('work'));
    await press('New Message');
    await expect(
      screen.findByRole('button', { name: 'Send from other@example.invalid' }),
    ).resolves.toHaveProp(
      'accessibilityState',
      expect.objectContaining({ disabled: false }),
    );
    expect(
      screen.queryByRole('button', { name: 'Send from alex@example.invalid' }),
    ).toBeNull();
    expect(draftsOf(drafts.getSnapshot())[0]?.connection).toBe(other);
    await press('Close');
    await expect(
      screen.findByRole('button', { name: 'New Message' }),
    ).resolves.toBeEnabled();
    await app.rerender(view('unknown'));
    expect(screen.getByRole('button', { name: 'New Message' })).toBeDisabled();
  }, 15_000);

  it('creates a unified Inbox Draft from the Profile’s Default Sending Identity, even one that cannot send', async () => {
    expect.hasAssertions();
    const registration = account({
      ...connected(['alex@example.invalid', 'other@example.invalid']),
      mailboxes: JSON.stringify([
        { id: alex, address: 'alex@example.invalid', state: 'connected' },
        {
          id: other,
          address: 'other@example.invalid',
          state: 'authorization',
          sendingDefault: true,
        },
      ]),
    });
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    const drafts = createDrafts(storage.native, registration);
    await render(
      <App
        drafts={drafts}
        registration={registration}
      />,
    );
    await press('New Message');
    await expect(
      screen.findByRole('button', {
        name: 'other@example.invalid, cannot send',
      }),
    ).resolves.toBeOnTheScreen();
    expect(draftsOf(drafts.getSnapshot())[0]?.connection).toBe(other);
  }, 15_000);

  it('lists only the window Profile’s Drafts', async () => {
    expect.hasAssertions();
    const registration = account({
      ...connected(['alex@example.invalid', 'other@example.invalid']),
      mailboxes: JSON.stringify([
        { id: alex, address: 'alex@example.invalid', state: 'connected' },
        {
          id: other,
          address: 'other@example.invalid',
          state: 'connected',
          profile: 'work',
        },
      ]),
    });
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    const drafts = createDrafts(storage.native, registration);
    await drafts.load();
    await drafts.create({ id: alex, address: 'alex@example.invalid' });
    await drafts.create({ id: other, address: 'other@example.invalid' });
    const view = (profile: string) => (
      <App
        drafts={drafts}
        registration={registration}
        profile={profile}
      />
    );
    const personal =
      'Draft. No subject. No recipients. From alex@example.invalid';
    const work = 'Draft. No subject. No recipients. From other@example.invalid';
    const app = await render(view('work'));
    await expect(
      screen.findByRole('button', { name: work }),
    ).resolves.toBeOnTheScreen();
    expect(screen.queryByRole('button', { name: personal })).toBeNull();
    await app.rerender(view('default'));
    await expect(
      screen.findByRole('button', { name: personal }),
    ).resolves.toBeOnTheScreen();
    expect(screen.queryByRole('button', { name: work })).toBeNull();
  });

  it('closes an untouched New Message on Close and on Discard', async () => {
    expect.hasAssertions();
    const registration = account(connected(['alex@example.invalid']));
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    const drafts = createDrafts(storage.native, registration);
    await render(
      <App
        drafts={drafts}
        registration={registration}
      />,
    );
    await press('New Message');
    await screen.findByLabelText('Message body');
    await press('Close');
    await expect(
      screen.findByRole('button', { name: 'New Message' }),
    ).resolves.toBeEnabled();
    expect(screen.queryByText('This Draft is not available.')).toBeNull();
    await press('New Message');
    await screen.findByLabelText('Message body');
    await press('Compose actions');
    expect(menuItems()).toMatchObject([
      { title: 'Discard', destructive: true, disabled: false },
    ]);
    await chooseMenuItem('Discard');
    await press('Discard Draft');
    await expect(
      screen.findByRole('button', { name: 'New Message' }),
    ).resolves.toBeEnabled();
    expect(draftsOf(drafts.getSnapshot())).toHaveLength(0);
  });

  it.each([
    {
      transition: 'opens locked, then unlocks',
      refusals: ['locked'],
      kind: 'locked',
    },
    { transition: 'opens', refusals: [], kind: 'ready' },
  ])(
    'retires an open Draft for good once another Product Account $transition',
    async ({ refusals, kind }) => {
      expect.hasAssertions();
      const registration = account(connected(['alex@example.invalid']));
      let owner = 'synthetic-product-account';
      const storage = createSyntheticDrafts(() => owner);
      const open = jest.spyOn(storage.native, 'openDrafts');
      const drafts = createDrafts(storage.native, registration);
      await render(
        <App
          drafts={drafts}
          registration={registration}
        />,
      );
      await press('New Message');
      await fireEvent.changeText(screen.getByLabelText('Subject'), 'Before');
      // A locked device refuses to open Drafts until it is unlocked.
      for (const code of refusals) {
        open.mockRejectedValue(Object.assign(new Error(code), { code }));
      }
      owner = 'next-product-account';
      await act(async () => {
        registration.change({
          ...connected(['alex@example.invalid']),
          productAccountId: owner,
        });
        await drafts.load();
      });
      expect(drafts.getSnapshot()).toMatchObject({ kind });
      expect(screen.queryByLabelText('Subject')).toBeNull();
      // Unlocking shows the new account's Drafts, never the editor's version.
      open.mockRestore();
      await act(() => drafts.load());
      expect(drafts.getSnapshot()).toMatchObject({ kind: 'ready', drafts: [] });
      expect(screen.queryByLabelText('Subject')).toBeNull();
      expect(
        screen.getByText('This Draft is not available.'),
      ).toBeOnTheScreen();
    },
  );

  it('keeps forward and backward deletion attached to their marked characters', async () => {
    expect.hasAssertions();
    const registration = account(connected(['alex@example.invalid']));
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    const current = createDrafts(storage.native, registration);
    await render(
      <App
        drafts={current}
        registration={registration}
      />,
    );
    await press('New Message');
    const body = () => screen.getByLabelText('Message body');
    await fireEvent.changeText(body(), 'aa');
    await fireEvent(body(), 'selectionChange', {
      nativeEvent: { selection: { start: 0, end: 1 } },
    });
    await press('Bold');
    await fireEvent(body(), 'keyDown', {
      nativeEvent: { key: 'b', metaKey: false },
    });
    expect(shownBody()[0]).toStrictEqual([
      { text: 'a', marks: ['bold'] },
      { text: 'a' },
    ]);
    await fireEvent(body(), 'selectionChange', {
      nativeEvent: { selection: { start: 1, end: 1 } },
    });
    // keyDownEvents consumes matching native keys; it does not limit onKeyDown dispatch.
    expect(body().props.keyDownEvents).not.toContainEqual(
      expect.objectContaining({ key: 'Delete' }),
    );
    await fireEvent(body(), 'keyDown', {
      nativeEvent: { key: 'Delete', metaKey: false },
    });
    expect(shownBody()[0]).toStrictEqual([
      { text: 'a', marks: ['bold'] },
      { text: 'a' },
    ]);
    await fireEvent.changeText(body(), 'a');
    expect(shownBody()[0]).toStrictEqual([{ text: 'a', marks: ['bold'] }]);
    await press('Undo');
    await fireEvent(body(), 'selectionChange', {
      nativeEvent: { selection: { start: 1, end: 1 } },
    });
    await fireEvent(body(), 'keyDown', {
      nativeEvent: { key: 'Backspace', metaKey: false },
    });
    await fireEvent.changeText(body(), 'a');
    expect(shownBody()[0]).toStrictEqual([{ text: 'a' }]);
  });

  it('preserves native deletion, block normalization and separate Undo steps', async () => {
    expect.hasAssertions();
    const registration = account(connected(['alex@example.invalid']));
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    const current = createDrafts(storage.native, registration);
    await render(
      <App
        drafts={current}
        registration={registration}
      />,
    );
    await press('New Message');
    const body = () => screen.getByLabelText('Message body');
    const cases = [
      { text: 'e\u0301x', start: 0, end: 0, after: 'x' },
      { text: '👍🏽x', start: 0, end: 0, after: 'x' },
      { text: '👨‍👩‍👧‍👦x', start: 0, end: 0, after: 'x' },
      { text: '🙂x', start: 0, end: 0, after: 'x' },
      { text: 'abcd', start: 1, end: 3, after: 'ad' },
      { text: 'a\nb', start: 1, end: 1, after: 'ab' },
    ];
    for (const { text, start, end, after } of cases) {
      await fireEvent.changeText(body(), text);
      await fireEvent(body(), 'selectionChange', {
        nativeEvent: { selection: { start, end } },
      });
      const before = shownBody();
      await fireEvent(body(), 'keyDown', {
        nativeEvent: { key: 'Delete', metaKey: false },
      });
      // Native owns deletion and its collapsed caret. keyDown only records direction.
      expect(shownBody()).toStrictEqual(before);
      await fireEvent.changeText(body(), after);
      await fireEvent(body(), 'selectionChange', {
        nativeEvent: { selection: { start, end: start } },
      });
      expect(body()).toHaveTextContent(after);
      await press('Undo');
      expect(shownBody()).toStrictEqual(before);
      await press('Redo');
      expect(body()).toHaveTextContent(after);
    }

    await fireEvent.changeText(body(), 'aa');
    await fireEvent(body(), 'selectionChange', {
      nativeEvent: { selection: { start: 0, end: 0 } },
    });
    await press('Bulleted List');
    await fireEvent(body(), 'selectionChange', {
      nativeEvent: { selection: { start: 1, end: 1 } },
    });
    await fireEvent(body(), 'keyDown', {
      nativeEvent: { key: 'Delete', metaKey: false },
    });
    await fireEvent.changeText(body(), '•aa');
    expect(shownBody()).toStrictEqual([[{ text: 'aa' }]]);
    expect(body()).toHaveTextContent('aa', { exact: true });
    expect(body()).toHaveProp('selection', { start: 0, end: 0 });
    await press('Undo');
    expect(body()).toHaveTextContent('• aa');
    await press('Redo');
    expect(body()).toHaveTextContent('aa');

    for (const modifiers of [
      { altKey: true },
      { ctrlKey: true },
      { shiftKey: true },
      { metaKey: true },
    ]) {
      const before = shownBody();
      await fireEvent(body(), 'keyDown', {
        nativeEvent: { key: 'Delete', metaKey: false, ...modifiers },
      });
      expect(shownBody()).toStrictEqual(before);
    }

    await fireEvent(body(), 'selectionChange', {
      nativeEvent: { selection: { start: 2, end: 2 } },
    });
    const atEnd = shownBody();
    await fireEvent(body(), 'keyDown', {
      nativeEvent: { key: 'Delete', metaKey: false },
    });
    expect(shownBody()).toStrictEqual(atEnd);
    await press('Undo');
    expect(body()).toHaveTextContent('• aa');
  });

  // Tab follows Indent: a selection that starts in a quote and runs into a list nests the list's
  // items and leaves the quote alone.
  it('indents list items with Tab for a selection from a quote into a list', async () => {
    expect.hasAssertions();
    const registration = account(connected(['alex@example.invalid']));
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    const drafts = createDrafts(storage.native, registration);
    await drafts.load();
    const created = await drafts.create({
      id: alex,
      address: 'alex@example.invalid',
    });
    ok(created);
    const draft = draftsOf(drafts.getSnapshot()).find(
      ({ id }) => id === created,
    );
    ok(draft);
    await drafts.update(
      {
        ...draft,
        body: [
          { kind: 'quote', spans: [{ text: 'Note' }] },
          { kind: 'bulleted', spans: [{ text: 'Plan' }] },
          { kind: 'bulleted', spans: [{ text: 'Seats' }] },
        ],
      },
      draft,
    );
    await render(
      <App
        drafts={drafts}
        registration={registration}
        initialDraft={created}
      />,
    );
    const body = await screen.findByLabelText('Message body');
    // From inside Note to inside Plan, shown as "Note\n• Plan\n• Seats".
    await fireEvent(body, 'selectionChange', {
      nativeEvent: { selection: { start: 1, end: 8 } },
    });
    expect(screen.getByRole('button', { name: 'Indent' })).toBeEnabled();
    expect(
      body.props.keyDownEvents.filter(
        ({ key }: { key: string }) => key === 'Tab',
      ),
    ).toHaveLength(2);
    await fireEvent(body, 'keyDown', {
      nativeEvent: { key: 'Tab', shiftKey: false, metaKey: false },
    });
    expect(body).toHaveTextContent('Note\n\u2003\u2002• Plan\n• Seats', {
      normalizer: (shown) => shown,
    });
    // The text view reports no selection the editor places, so Shift-Tab outdents the moved
    // selection.
    await fireEvent(body, 'keyDown', {
      nativeEvent: { key: 'Tab', shiftKey: true, metaKey: false },
    });
    expect(body).toHaveTextContent('Note\n• Plan\n• Seats', {
      normalizer: (shown) => shown,
    });
  });

  // Outdent and Indent follow the list buttons; Format › Increase Indent and Decrease Indent
  // (Command-] and Command-[) and Tab and Shift-Tab do the same inside a list.
  it('indents and outdents list items within three levels, each as one Undo step', async () => {
    expect.hasAssertions();
    const indents = jest.fn<undefined, [string, boolean, boolean]>();
    const host: TurboModule &
      Readonly<{
        addListener: typeof ignore;
        removeListeners: typeof ignore;
        guardClose: typeof ignore;
        forgetComposerTyping: typeof ignore;
        setComposerIndents: typeof indents;
      }> = {
      addListener: ignore,
      removeListeners: ignore,
      guardClose: ignore,
      forgetComposerTyping: ignore,
      setComposerIndents: indents,
    };
    const modules = windowHostWith(host);
    try {
      const registration = account(connected(['alex@example.invalid']));
      const storage = createSyntheticDrafts(() => 'synthetic-product-account');
      await render(
        <App
          drafts={createDrafts(storage.native, registration)}
          registration={registration}
        />,
      );
      await press('New Message');
      const body = () => screen.getByLabelText('Message body');
      const bodyID: unknown = body().props.testID;
      const select = async (start: number, end = start) => {
        await fireEvent(body(), 'selectionChange', {
          nativeEvent: { selection: { start, end } },
        });
      };
      const level = (name: string) => screen.getByRole('button', { name });
      const offered = () => indents.mock.calls.at(-1)?.slice(1);
      const tab = async (shiftKey: boolean) => {
        await fireEvent(body(), 'keyDown', {
          nativeEvent: { key: 'Tab', shiftKey, metaKey: false },
        });
      };
      const tabKeys = () =>
        body().props.keyDownEvents.filter(
          ({ key }: { key: string }) => key === 'Tab',
        );
      await fireEvent.changeText(body(), 'Plan\nSeats');
      // Outside a list neither applies, and Tab stays the text view's.
      await select(6);
      expect(level('Indent')).toBeDisabled();
      expect(level('Outdent')).toBeDisabled();
      expect(offered()).toStrictEqual([false, false]);
      expect(tabKeys()).toStrictEqual([]);
      await select(0, 10);
      await press('Bulleted List');
      // At the first level only Indent applies.
      await select(9);
      expect(level('Outdent')).toBeDisabled();
      expect(level('Indent')).toBeEnabled();
      expect(offered()).toStrictEqual([false, true]);
      expect(tabKeys()).toHaveLength(2);
      const nesting = '\u2003\u2002';
      const shows = (text: string) => {
        expect(body()).toHaveTextContent(text, {
          normalizer: (shown) => shown,
        });
      };
      await press('Indent');
      shows(`• Plan\n${nesting}• Seats`);
      expect(level('Outdent')).toBeEnabled();
      // Increase Indent in the menu bar reaches the focused body by its identifier only.
      await act(async () => {
        DeviceEventEmitter.emit('indent', {
          body: 'composer-body-another',
          direction: 'indent',
        });
      });
      shows(`• Plan\n${nesting}• Seats`);
      await act(async () => {
        DeviceEventEmitter.emit('indent', {
          body: bodyID,
          direction: 'indent',
        });
      });
      shows(`• Plan\n${nesting}${nesting}• Seats`);
      // At the third level Indent switches off, and Tab changes nothing.
      expect(level('Indent')).toBeDisabled();
      expect(offered()).toStrictEqual([true, false]);
      await tab(false);
      shows(`• Plan\n${nesting}${nesting}• Seats`);
      // Each change is one Undo step, and Shift-Tab outdents.
      await press('Undo');
      shows(`• Plan\n${nesting}• Seats`);
      await tab(true);
      shows('• Plan\n• Seats');
      await tab(false);
      shows(`• Plan\n${nesting}• Seats`);
      // Command-Tab and other modified Tabs leave the list alone.
      await fireEvent(body(), 'keyDown', {
        nativeEvent: { key: 'Tab', ctrlKey: true, metaKey: false },
      });
      shows(`• Plan\n${nesting}• Seats`);
      // The text view reports no selection it was given, so the controls follow the moved caret:
      // after Plan moves out, the caret stays on Plan's line, not Seats' third level.
      await select(0, 16);
      await press('Indent');
      await select(8);
      await tab(true);
      shows(`• Plan\n${nesting}${nesting}• Seats`);
      expect(level('Outdent')).toBeDisabled();
      expect(offered()).toStrictEqual([false, true]);
      // Undo keeps the caret as far from the end as the text view does, so Tab nests Plan again.
      await tab(false);
      shows(`${nesting}• Plan\n${nesting}${nesting}• Seats`);
      await press('Undo');
      await tab(false);
      shows(`${nesting}• Plan\n${nesting}${nesting}• Seats`);
      // A caret that would fall before the start lands at the end, in Seats.
      await select(0);
      await press('Undo');
      shows(`• Plan\n${nesting}${nesting}• Seats`);
      // The editor places that caret too, so its next placement is not skipped as unchanged.
      expect(body().props.selection).toStrictEqual({ start: 18, end: 18 });
      await tab(true);
      shows(`• Plan\n${nesting}• Seats`);
      // A selection that still fits stays, so Tab nests both items again.
      await select(0, 16);
      await tab(false);
      shows(`${nesting}• Plan\n${nesting}${nesting}• Seats`);
      await select(0, 12);
      await press('Undo');
      shows(`• Plan\n${nesting}• Seats`);
      await tab(false);
      shows(`${nesting}• Plan\n${nesting}${nesting}• Seats`);
      // A composer that goes away withdraws the menu items.
      await screen.unmount();
      expect(indents).toHaveBeenLastCalledWith(bodyID, false, false);
    } finally {
      modules.mockRestore();
    }
  });

  it('closes an empty composer without deleting content saved by another window', async () => {
    expect.hasAssertions();
    const registration = account(connected(['alex@example.invalid']));
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    const current = createDrafts(storage.native, registration);
    await render(
      <App
        drafts={current}
        registration={registration}
      />,
    );
    await press('New Message');
    // Close finishes whitespace-only entry, which may rebind before empty disposal.
    await fireEvent.changeText(screen.getByLabelText('To'), ' ');
    const [initial] = draftsOf(current.getSnapshot());
    ok(initial, 'Expected a Draft');
    const completed = { ...initial, subject: 'Completed in another window' };
    await act(async () => {
      await current.update(completed, initial);
    });
    expect(screen.getByLabelText('Subject')).toHaveProp('value', '');
    await press('Close');
    const reopened = createDrafts(storage.native, registration);
    await reopened.load();
    expect(draftsOf(reopened.getSnapshot())).toHaveLength(1);
    expect(draftsOf(reopened.getSnapshot())[0]?.subject).toBe(
      'Completed in another window',
    );
  });

  it('asks to save on Close, keeps editing on Cancel and closes an unchanged Draft at once', async () => {
    expect.hasAssertions();
    const registration = account(connected(['alex@example.invalid']));
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    const drafts = createDrafts(storage.native, registration);
    const app = await render(
      <App
        drafts={drafts}
        registration={registration}
      />,
    );
    await press('New Message');
    await fireEvent.changeText(screen.getByLabelText('Subject'), 'Unsaved');
    // Editing stores nothing until Save.
    expect(draftsOf(drafts.getSnapshot())[0]?.subject).toBe('');
    await press('Close');
    // AppKit owns the sheet's focus, Return, Escape (its last button) and VoiceOver.
    expect(sheetShown()).toStrictEqual({
      title: 'Do you want to save this message as a draft?',
      detail: 'If you don’t save, this draft is deleted.',
      buttons: ['Save', 'Don’t Save', 'Cancel'],
    });
    await answer('Cancel');
    expect(sheetShown()).toBeUndefined();
    expect(screen.getByLabelText('Subject')).toHaveProp('value', 'Unsaved');
    expect(draftsOf(drafts.getSnapshot())[0]?.subject).toBe('');
    await saveAndClose();
    expect(screen.queryByLabelText('Subject')).toBeNull();
    expect(draftsOf(drafts.getSnapshot())[0]?.subject).toBe('Unsaved');

    // A Draft opened and closed unchanged closes without asking.
    await press('Draft. Unsaved. No recipients. From alex@example.invalid');
    await press('Close');
    expect(sheetShown()).toBeUndefined();
    expect(screen.queryByLabelText('Subject')).toBeNull();

    // An editor that unmounts withdraws its sheet unanswered and stores nothing.
    await press('Draft. Unsaved. No recipients. From alex@example.invalid');
    await fireEvent.changeText(screen.getByLabelText('Subject'), 'Unanswered');
    await press('Close');
    expect(sheetShown()).toBeDefined();
    await app.unmount();
    expect(sheetShown()).toBeUndefined();
    expect(draftsOf(drafts.getSnapshot())[0]?.subject).toBe('Unsaved');
  });

  it('removes an empty Draft on Close and deletes an edited one on Don’t Save', async () => {
    expect.hasAssertions();
    const registration = account(connected(['alex@example.invalid']));
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    const drafts = createDrafts(storage.native, registration);
    await render(
      <App
        drafts={drafts}
        registration={registration}
      />,
    );
    await press('New Message');
    expect(draftsOf(drafts.getSnapshot())).toHaveLength(1);
    await press('Close');
    expect(sheetShown()).toBeUndefined();
    await waitFor(() => {
      expect(draftsOf(drafts.getSnapshot())).toStrictEqual([]);
    });

    await press('New Message');
    await fireEvent.changeText(screen.getByLabelText('Subject'), 'Never mind');
    await press('Close');
    await answer('Don’t Save');
    await waitFor(() => {
      expect(screen.queryByLabelText('Subject')).toBeNull();
    });
    expect(draftsOf(drafts.getSnapshot())).toStrictEqual([]);

    // Don't Save deletes a stored Draft too, as the sheet says.
    await press('New Message');
    await fireEvent.changeText(screen.getByLabelText('Subject'), 'Stored');
    await saveAndClose();
    await press('Draft. Stored. No recipients. From alex@example.invalid');
    await fireEvent.changeText(screen.getByLabelText('Subject'), 'Edited');
    await press('Close');
    await answer('Don’t Save');
    await waitFor(() => {
      expect(draftsOf(drafts.getSnapshot())).toStrictEqual([]);
    });
    expect(screen.queryByLabelText('Subject')).toBeNull();
  });

  it('composes a rich-text Draft that Save stores and reopens after relaunch without sending', async () => {
    expect.hasAssertions();
    const registration = account(connected(['alex@example.invalid']));
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    const current = createDrafts(storage.native, registration);
    const first = await render(
      <App
        drafts={current}
        registration={registration}
      />,
    );
    await press('New Message');
    await expect(
      screen.findByRole('button', {
        name: 'Send from alex@example.invalid',
      }),
    ).resolves.toHaveProp(
      'accessibilityState',
      expect.objectContaining({ disabled: false }),
    );

    // Recipients become tokens; invalid text stays for correction and duplicates are refused.
    const to = screen.getByLabelText('To');
    await fireEvent.changeText(to, '"Maya Chen" <maya@example.com>, ');
    expect(
      screen.getByRole('button', { name: 'To: Maya Chen <maya@example.com>' }),
    ).toBeOnTheScreen();
    await fireEvent.changeText(to, 'not an address');
    await fireEvent(to, 'blur');
    expect(
      screen.getByText(
        '“not an address” is not a complete address. Correct it to send.',
      ),
    ).toBeOnTheScreen();
    expect(to).toHaveProp('value', 'not an address');
    await fireEvent.changeText(
      screen.getByLabelText('Subject'),
      'Subject edit',
    );
    await fireEvent.changeText(screen.getByLabelText('Message body'), 'a');
    await press('Undo');
    expect(screen.getByLabelText('Subject')).toHaveProp(
      'value',
      'Subject edit',
    );
    expect(screen.getByLabelText('Message body')).not.toHaveTextContent('a');
    await press('Show Cc and Bcc');
    const cc = screen.getByLabelText('Cc');
    await fireEvent.changeText(cc, 'MAYA@example.com,');
    expect(screen.getByText('Already added')).toBeOnTheScreen();

    await fireEvent.changeText(
      screen.getByLabelText('Subject'),
      'Studio review',
    );
    // A Markdown marker becomes a bulleted item; one Undo restores the literal marker.
    const body = screen.getByLabelText('Message body');
    await fireEvent.changeText(body, '-');
    await fireEvent.changeText(body, '- ');
    expect(body).toHaveTextContent('• ');
    await press('Undo');
    expect(screen.getByLabelText('Message body')).toHaveTextContent('- ');
    await press('Redo');
    await fireEvent.changeText(
      screen.getByLabelText('Message body'),
      '• Notes',
    );
    // Command-B formats the selected word, and Command-Z undoes it.
    await fireEvent(screen.getByLabelText('Message body'), 'selectionChange', {
      nativeEvent: { selection: { start: 2, end: 7 } },
    });
    // The native body shows the marks first and reports the unchanged text before the key.
    await fireEvent.changeText(
      screen.getByLabelText('Message body'),
      '• Notes',
    );
    await fireEvent(screen.getByLabelText('Message body'), 'keyDown', {
      nativeEvent: { key: 'b', metaKey: true },
    });
    expect(shownBody()[0]).toStrictEqual([{ text: 'Notes', marks: ['bold'] }]);
    await fireEvent(screen.getByLabelText('Message body'), 'keyDown', {
      nativeEvent: { key: 'z', metaKey: true },
    });
    expect(shownBody()[0]).toStrictEqual([{ text: 'Notes' }]);
    // The native same-text report must not add a step between formatting and typing.
    await fireEvent(screen.getByLabelText('Message body'), 'keyDown', {
      nativeEvent: { key: 'z', metaKey: true },
    });
    expect(shownBody()[0]).toStrictEqual([]);
    await fireEvent(screen.getByLabelText('Message body'), 'keyDown', {
      nativeEvent: { key: 'Z', metaKey: true, shiftKey: true },
    });
    // Shift-Command-Z redoes it; AppKit reports the key as an uppercase Z.
    expect(
      screen.getByLabelText('Message body').props.keyDownEvents,
    ).toContainEqual({ key: 'Z', metaKey: true, shiftKey: true });
    await fireEvent(screen.getByLabelText('Message body'), 'keyDown', {
      nativeEvent: { key: 'Z', metaKey: true, shiftKey: true },
    });
    expect(shownBody()[0]).toStrictEqual([{ text: 'Notes', marks: ['bold'] }]);
    await fireEvent(screen.getByLabelText('Message body'), 'keyDown', {
      nativeEvent: { key: 'z', metaKey: true },
    });
    // The new pop-up edits the same semantic document and history as keyboard formatting.
    // A list is no text style, so the menu checks none.
    await press('Text style');
    expect(menuItems().filter(({ checked }) => checked)).toStrictEqual([]);
    await chooseMenuItem('Heading 1');
    expect(screen.getByLabelText('Message body')).not.toHaveTextContent('•');
    await press('Text style');
    expect(menuItems().filter(({ checked }) => checked)).toMatchObject([
      { title: 'Heading 1' },
    ]);
    await dismissMenu();
    await press('Undo');
    expect(screen.getByLabelText('Message body')).toHaveTextContent('• Notes');
    // Editing stores nothing until Save.
    expect(draftsOf(current.getSnapshot())[0]?.subject).toBe('');
    // Save finishes an address still being typed, but not invalid text.
    await saveAndClose();
    expect(
      screen.getByText(
        'Correct or remove the invalid address to close this Draft.',
      ),
    ).toBeOnTheScreen();
    await fireEvent.changeText(
      screen.getByLabelText('To'),
      'oliver@example.com',
    );
    await saveAndClose();
    expect(
      screen.getByRole('button', {
        name: 'Draft. Studio review. To Maya Chen, oliver@example.com. From alex@example.invalid',
      }),
    ).toBeOnTheScreen();
    await first.unmount();

    // After relaunch the Draft is listed apart from received mail and opens for editing.
    await render(
      <App
        drafts={createDrafts(storage.native, registration)}
        registration={registration}
      />,
    );
    await press(
      'Draft. Studio review. To Maya Chen, oliver@example.com. From alex@example.invalid',
    );
    expect(screen.getByLabelText('Subject')).toHaveProp(
      'value',
      'Studio review',
    );
    expect(screen.getByLabelText('Message body')).toHaveTextContent('• Notes');

    // A refreshed address does not silently replace the Draft's chosen sender.
    const refreshed = connected(['alex@example.invalid']);
    ok(refreshed.kind === 'connected');
    await act(async () => {
      registration.change({
        ...refreshed,
        mailboxes: JSON.stringify([
          { id: alex, address: 'renamed@example.invalid', state: 'connected' },
        ]),
      });
    });
    expect(
      screen.getByLabelText('alex@example.invalid, cannot send'),
    ).toBeOnTheScreen();
    expect(
      screen.getByText(
        'This mailbox changed its address. Choose it again in From to use its current address, or choose another mailbox.',
      ),
    ).toBeOnTheScreen();
    // The From menu lists the mailbox under its current address.
    await press('alex@example.invalid, cannot send');
    expect(menuItems()).toMatchObject([
      { title: 'renamed@example.invalid', checked: false, disabled: false },
    ]);
    await dismissMenu();
    await press('Close');
    await press(
      'Draft. Studio review. To Maya Chen, oliver@example.com. From alex@example.invalid',
    );
    await press('alex@example.invalid, cannot send');
    await chooseMenuItem('renamed@example.invalid');
    expect(
      screen.queryByLabelText('alex@example.invalid, cannot send'),
    ).not.toBeOnTheScreen();
    expect(
      screen.getByRole('button', { name: 'Send from renamed@example.invalid' }),
    ).toHaveProp(
      'accessibilityState',
      expect.objectContaining({ disabled: false }),
    );
    await saveAndClose();
    await press(
      'Draft. Studio review. To Maya Chen, oliver@example.com. From renamed@example.invalid',
    );

    // Removing its sending mailbox keeps the Draft and asks for another sender.
    await act(async () => {
      registration.change(connected(['other@example.invalid']));
      await Promise.resolve();
    });
    expect(
      screen.getByText(
        'This mailbox was removed from this account. Choose another mailbox to send from.',
      ),
    ).toBeOnTheScreen();
    await press('renamed@example.invalid, cannot send');
    await chooseMenuItem('other@example.invalid');
    expect(
      screen.getByRole('button', { name: 'Send from other@example.invalid' }),
    ).toHaveProp(
      'accessibilityState',
      expect.objectContaining({ disabled: false }),
    );
  });

  it("starts a Draft with its From identity's signature and follows From changes", async () => {
    expect.hasAssertions();
    const signed = (
      signatures: Readonly<{ alex?: object; other?: object }>,
    ): RegistrationSnapshot => ({
      ...connected([]),
      mailboxes: JSON.stringify([
        {
          id: alex,
          address: 'alex@example.invalid',
          state: 'connected',
          ...signatures.alex,
        },
        {
          id: other,
          address: 'other@example.invalid',
          state: 'connected',
          ...signatures.other,
        },
      ]),
    });
    const registration = account(
      signed({
        alex: { signature: typedBody('Alex Morgan') },
        other: { signature: typedBody('Other Person') },
      }),
    );
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    const drafts = createDrafts(storage.native, registration, undefined, {
      signed: true,
    });
    await render(
      <App
        drafts={drafts}
        registration={registration}
      />,
    );
    const banner = 'You edited this signature, so it wasn’t replaced.';
    const plain = {
      shiftKey: false,
      altKey: false,
      ctrlKey: false,
      metaKey: false,
    };
    const changeFrom = async (from: string, to: string) => {
      await press(`Send from ${from}`);
      await chooseMenuItem(to);
    };
    // S1: the signature follows the body under a caption naming its identity.
    await press('New Message');
    expect(
      screen.getByLabelText('Signature for alex@example.invalid'),
    ).toBeOnTheScreen();
    expect(draftsOf(drafts.getSnapshot())[0]?.signature).toStrictEqual(
      typedBody('Alex Morgan'),
    );

    // Tab moves into the signature and Shift-Tab returns.
    const focus = jest.spyOn(TextInput.prototype, 'focus');
    const bodyField = screen.getByLabelText('Message body');
    expect(bodyField.props.keyDownEvents).toContainEqual(
      expect.objectContaining({ key: 'Tab', shiftKey: false }),
    );
    await fireEvent(bodyField, 'keyDown', { nativeEvent: { key: 'Tab' } });
    // oxlint-disable-next-line vitest/prefer-called-once -- Jest has no toHaveBeenCalledOnce matcher.
    expect(focus).toHaveBeenCalledTimes(1);
    await fireEvent(
      screen.getByLabelText('Signature for alex@example.invalid'),
      'keyDown',
      { nativeEvent: { key: 'Tab', ...plain, shiftKey: true } },
    );
    expect(focus).toHaveBeenCalledTimes(2);
    focus.mockRestore();

    // S2: changing From swaps an unedited signature, and one Undo restores both.
    await changeFrom('alex@example.invalid', 'other@example.invalid');
    // Editing the swapped signature offers nothing until From changes again.
    await fireEvent.changeText(
      screen.getByLabelText('Signature for other@example.invalid'),
      'Other',
    );
    expect(screen.getByLabelText('Edited signature')).toBeOnTheScreen();
    expect(screen.queryByText(banner)).not.toBeOnTheScreen();
    await press('Undo');
    expect(
      screen.getByLabelText('Signature for other@example.invalid'),
    ).toBeOnTheScreen();
    await press('Undo');
    expect(
      screen.getByRole('button', { name: 'Send from alex@example.invalid' }),
    ).toBeOnTheScreen();
    expect(
      screen.getByLabelText('Signature for alex@example.invalid'),
    ).toBeOnTheScreen();

    // S3: an edited signature stays through a From change, which offers the identity's instead.
    await fireEvent.changeText(
      screen.getByLabelText('Signature for alex@example.invalid'),
      'Alex',
    );
    expect(screen.getByLabelText('Edited signature')).toBeOnTheScreen();
    expect(screen.queryByText(banner)).not.toBeOnTheScreen();
    await changeFrom('alex@example.invalid', 'other@example.invalid');
    expect(screen.getByText(banner)).toBeOnTheScreen();
    // The banner stays through a body edit, and Undo past the answer brings it back.
    await fireEvent.changeText(screen.getByLabelText('Message body'), 'Hi');
    await press('Replace Signature');
    expect(screen.queryByText(banner)).not.toBeOnTheScreen();
    expect(
      screen.getByLabelText('Signature for other@example.invalid'),
    ).toBeOnTheScreen();
    // Undo brings the edited signature back with its banner; Redo replaces it again.
    await press('Undo');
    expect(screen.getByText(banner)).toBeOnTheScreen();
    await press('Redo');
    expect(screen.queryByText(banner)).not.toBeOnTheScreen();
    expect(
      screen.getByLabelText('Signature for other@example.invalid'),
    ).toBeOnTheScreen();
    await fireEvent.changeText(
      screen.getByLabelText('Signature for other@example.invalid'),
      'Other',
    );
    await changeFrom('other@example.invalid', 'alex@example.invalid');
    await press('Keep Edited Signature');
    expect(screen.queryByText(banner)).not.toBeOnTheScreen();
    // Keep holds for the rest of the Draft.
    await changeFrom('alex@example.invalid', 'other@example.invalid');
    expect(screen.queryByText(banner)).not.toBeOnTheScreen();
    expect(screen.getByLabelText('Edited signature')).toBeOnTheScreen();
    // Choosing the current sender again changes nothing.
    await changeFrom('other@example.invalid', 'other@example.invalid');
    expect(screen.queryByText(banner)).not.toBeOnTheScreen();
    // Command-Z in the signature undoes the From change.
    await fireEvent(screen.getByLabelText('Edited signature'), 'keyDown', {
      nativeEvent: { key: 'z', ...plain, metaKey: true },
    });
    expect(
      screen.getByRole('button', { name: 'Send from alex@example.invalid' }),
    ).toBeOnTheScreen();
    // Deleting all its text removes the signature.
    await fireEvent.changeText(screen.getByLabelText('Edited signature'), '');
    expect(screen.queryByLabelText('Edited signature')).not.toBeOnTheScreen();
  });

  it('starts a Draft without its identity’s signature when it cannot be read, until Try Again reads it', async () => {
    expect.hasAssertions();
    // Try Again's read finishes once `reading` does.
    let reading = Promise.resolve();
    const registration = account({
      ...connected([]),
      mailboxes: JSON.stringify([
        {
          id: alex,
          address: 'alex@example.invalid',
          state: 'connected',
          signatureUnreadable: true,
        },
        {
          id: other,
          address: 'other@example.invalid',
          state: 'connected',
        },
      ]),
    });
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    const drafts = createDrafts(storage.native, registration, undefined, {
      signed: true,
    });
    await render(
      <App
        drafts={drafts}
        registration={registration}
        refreshInbox={async (load) => {
          await reading;
          await load();
        }}
      />,
    );
    await press('New Message');
    // S5: a warning where the signature would be.
    expect(
      screen.getByText('Your signature couldn’t be read, so it wasn’t added.'),
    ).toBeOnTheScreen();
    // S4: an identity without a signature shows nothing.
    await press('Send from alex@example.invalid');
    await chooseMenuItem('other@example.invalid');
    expect(
      screen.queryByText(
        'Your signature couldn’t be read, so it wasn’t added.',
      ),
    ).not.toBeOnTheScreen();
    expect(screen.queryByLabelText(/^Signature for/u)).not.toBeOnTheScreen();
    await press('Undo');
    // Try Again's read publishes the identity's signature before it finishes.
    const publish = async (alexSignature: object) => {
      await act(async () => {
        registration.change({
          ...connected([]),
          mailboxes: JSON.stringify([
            {
              id: alex,
              address: 'alex@example.invalid',
              state: 'connected',
              ...alexSignature,
            },
            { id: other, address: 'other@example.invalid', state: 'connected' },
          ]),
        });
        await Promise.resolve();
      });
    };
    let finish: () => void = ignore;
    const holdRead = () => {
      // oxlint-disable-next-line promise/avoid-new -- Holds Try Again's read until the test finishes it.
      reading = new Promise((resolve) => {
        finish = resolve;
      });
    };
    holdRead();
    await press('Try Again to add your signature');
    await publish({ signature: typedBody('Alex Morgan') });
    expect(
      screen.getByLabelText('Signature for alex@example.invalid'),
    ).toBeOnTheScreen();
    // A read that lands while a failing Save pauses the Draft adds its signature once the Draft
    // can change again, even after Settings cleared it.
    await publish({ signatureUnreadable: true });
    await press('Undo');
    await fireEvent.changeText(screen.getByLabelText('Subject'), 'Signed');
    holdRead();
    await press('Try Again to add your signature');
    storage.hold();
    storage.setLocked(true);
    await saveAndClose();
    await publish({ signature: typedBody('Alex Morgan') });
    await act(async () => {
      finish();
      await reading;
    });
    await publish({});
    expect(screen.queryByLabelText(/^Signature for/u)).not.toBeOnTheScreen();
    await act(async () => {
      storage.release();
    });
    await expect(
      screen.findByLabelText('Signature for alex@example.invalid'),
    ).resolves.toBeOnTheScreen();
  });

  it('warns after a From change to an unreadable signature, even once the Draft’s was deleted', async () => {
    expect.hasAssertions();
    const signed = (otherSignature: object): RegistrationSnapshot => ({
      ...connected([]),
      mailboxes: JSON.stringify([
        {
          id: alex,
          address: 'alex@example.invalid',
          state: 'connected',
          signature: typedBody('Alex Morgan'),
        },
        {
          id: other,
          address: 'other@example.invalid',
          state: 'connected',
          ...otherSignature,
        },
      ]),
    });
    const registration = account(signed({ signatureUnreadable: true }));
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    const drafts = createDrafts(storage.native, registration, undefined, {
      signed: true,
    });
    await render(
      <App
        drafts={drafts}
        registration={registration}
        refreshInbox={async (load) => {
          registration.change(signed({ signature: typedBody('Other Person') }));
          await load();
        }}
      />,
    );
    await press('New Message');
    await fireEvent.changeText(
      screen.getByLabelText('Signature for alex@example.invalid'),
      '',
    );
    await press('Send from alex@example.invalid');
    await chooseMenuItem('other@example.invalid');
    expect(
      screen.getByText('Your signature couldn’t be read, so it wasn’t added.'),
    ).toBeOnTheScreen();
    await press('Try Again to add your signature');
    await expect(
      screen.findByLabelText('Signature for other@example.invalid'),
    ).resolves.toBeOnTheScreen();
    // The read settles the From change: editing the added signature raises no banner.
    await fireEvent.changeText(
      screen.getByLabelText('Signature for other@example.invalid'),
      'Other P.',
    );
    expect(
      screen.queryByText('You edited this signature, so it wasn’t replaced.'),
    ).not.toBeOnTheScreen();
  });

  it('asks for no signature after Keep Edited Signature, even from an unreadable one', async () => {
    expect.hasAssertions();
    const signed = (alexSignature: object): RegistrationSnapshot => ({
      ...connected([]),
      mailboxes: JSON.stringify([
        {
          id: alex,
          address: 'alex@example.invalid',
          state: 'connected',
          ...alexSignature,
        },
        {
          id: other,
          address: 'other@example.invalid',
          state: 'connected',
          signature: typedBody('Other Person'),
        },
      ]),
    });
    const registration = account(
      signed({ signature: typedBody('Alex Morgan') }),
    );
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    const drafts = createDrafts(storage.native, registration, undefined, {
      signed: true,
    });
    await render(
      <App
        drafts={drafts}
        registration={registration}
      />,
    );
    await press('New Message');
    await fireEvent.changeText(
      screen.getByLabelText('Signature for alex@example.invalid'),
      '',
    );
    await press('Send from alex@example.invalid');
    await chooseMenuItem('other@example.invalid');
    await press('Keep Edited Signature');
    await act(async () => {
      registration.change(signed({ signatureUnreadable: true }));
      await Promise.resolve();
    });
    await press('Send from other@example.invalid');
    await chooseMenuItem('alex@example.invalid');
    expect(
      screen.queryByText(
        'Your signature couldn’t be read, so it wasn’t added.',
      ),
    ).not.toBeOnTheScreen();
  });

  it('brings the signature banner back with Undo after the editor moves to a conflicting copy', async () => {
    expect.hasAssertions();
    const registration = account({
      ...connected([]),
      mailboxes: JSON.stringify([
        {
          id: alex,
          address: 'alex@example.invalid',
          state: 'connected',
          signature: typedBody('Alex Morgan'),
        },
        {
          id: other,
          address: 'other@example.invalid',
          state: 'connected',
          signature: typedBody('Other Person'),
        },
      ]),
    });
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    const drafts = createDrafts(storage.native, registration, undefined, {
      signed: true,
    });
    await render(
      <App
        drafts={drafts}
        registration={registration}
      />,
    );
    const banner = 'You edited this signature, so it wasn’t replaced.';
    await press('New Message');
    await fireEvent.changeText(
      screen.getByLabelText('Signature for alex@example.invalid'),
      'Alex',
    );
    await press('Send from alex@example.invalid');
    await chooseMenuItem('other@example.invalid');
    expect(screen.getByText(banner)).toBeOnTheScreen();
    await press('Replace Signature');
    expect(screen.queryByText(banner)).not.toBeOnTheScreen();
    // Another window's edit moves this editor's history to a conflicting copy.
    const [shown] = draftsOf(drafts.getSnapshot());
    ok(shown);
    await act(async () => {
      await drafts.update({ ...shown, subject: 'Other window' }, shown);
    });
    await fireEvent.changeText(screen.getByLabelText('Subject'), 'This window');
    // While storage refuses the save, the editor stays open on its conflicting copy.
    storage.setLocked(true);
    await saveAndClose();
    expect(screen.getByLabelText('Subject')).toHaveProp('value', 'This window');
    // Undo past the subject edit and Replace brings the banner back.
    await press('Undo');
    expect(screen.queryByText(banner)).not.toBeOnTheScreen();
    await press('Undo');
    expect(screen.getByText(banner)).toBeOnTheScreen();
  });

  it('keeps the signature banner on Undo of a Markdown shortcut in a full history', async () => {
    expect.hasAssertions();
    const registration = account({
      ...connected([]),
      mailboxes: JSON.stringify([
        {
          id: alex,
          address: 'alex@example.invalid',
          state: 'connected',
          signature: typedBody('Alex Morgan'),
        },
        {
          id: other,
          address: 'other@example.invalid',
          state: 'connected',
          signature: typedBody('Other Person'),
        },
      ]),
    });
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    const drafts = createDrafts(storage.native, registration, undefined, {
      signed: true,
    });
    await render(
      <App
        drafts={drafts}
        registration={registration}
      />,
    );
    const banner = 'You edited this signature, so it wasn’t replaced.';
    await press('New Message');
    await fireEvent.changeText(
      screen.getByLabelText('Signature for alex@example.invalid'),
      'Alex',
    );
    // Fill the history, whose oldest steps then give way to new ones.
    for (let step = 0; step < 100; step += 1) {
      await fireEvent.changeText(screen.getByLabelText('Subject'), `${step}`);
    }
    await fireEvent.changeText(screen.getByLabelText('Message body'), '-');
    await press('Send from alex@example.invalid');
    await chooseMenuItem('other@example.invalid');
    expect(screen.getByText(banner)).toBeOnTheScreen();
    // `- ` starts a list in two steps; Undo restores the typed marker under the same From.
    await fireEvent.changeText(screen.getByLabelText('Message body'), '- ');
    await press('Undo');
    expect(screen.getByText(banner)).toBeOnTheScreen();
  });

  it('ends a signature typing step when the caret moves', async () => {
    expect.hasAssertions();
    const registration = account({
      ...connected([]),
      mailboxes: JSON.stringify([
        {
          id: alex,
          address: 'alex@example.invalid',
          state: 'connected',
          signature: typedBody('Alex Morgan'),
        },
      ]),
    });
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    const drafts = createDrafts(storage.native, registration, undefined, {
      signed: true,
    });
    await render(
      <App
        drafts={drafts}
        registration={registration}
      />,
    );
    await press('New Message');
    const signature = () =>
      screen.getByLabelText(
        /^(?:Signature for alex@example\.invalid|Edited signature)$/u,
      );
    const select = async (start: number) => {
      await fireEvent(signature(), 'selectionChange', {
        nativeEvent: { selection: { start, end: start } },
      });
    };
    await select(11);
    await fireEvent.changeText(signature(), 'Alex MorganX');
    // The caret following typed text continues the step.
    await select(12);
    await fireEvent.changeText(signature(), 'Alex MorganXY');
    await select(0);
    await fireEvent.changeText(signature(), 'ZAlex MorganXY');
    await press('Undo');
    expect(signature()).toHaveTextContent('Alex MorganXY');
    await press('Undo');
    expect(signature()).toHaveTextContent('Alex Morgan');
    // Undo moves the caret without a selection event, so a word typed next stays one step.
    await select(5);
    await fireEvent.changeText(signature(), 'Alex XMorgan');
    await select(6);
    await fireEvent.changeText(signature(), 'Alex XYMorgan');
    await select(7);
    await press('Undo');
    expect(signature()).toHaveTextContent('Alex Morgan');
    await fireEvent.changeText(signature(), 'Alex AMorgan');
    await select(6);
    await fireEvent.changeText(signature(), 'Alex ABMorgan');
    await select(7);
    await press('Undo');
    expect(signature()).toHaveTextContent('Alex Morgan');
  });

  it('keeps Save exclusive and editing paused despite queued Discard and Close', async () => {
    expect.hasAssertions();
    const registration = account(connected(['alex@example.invalid']));
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    const drafts = createDrafts(storage.native, registration);
    await render(
      <App
        drafts={drafts}
        registration={registration}
      />,
    );
    await press('New Message');
    await fireEvent.changeText(
      screen.getByLabelText('Subject'),
      'Before Close',
    );
    // The open actions menu answers only after Close begins.
    await press('Compose actions');
    const queuedClose = queuedPress('Close');
    storage.hold();
    try {
      await fireEvent.changeText(
        screen.getByLabelText('Subject'),
        'Saving on Close',
      );
      await saveAndClose();
      expect(
        screen.getByRole('button', { name: 'Compose actions' }),
      ).toBeDisabled();
      await chooseMenuItem('Discard');
      expect(
        screen.queryByRole('button', { name: 'Discard Draft' }),
      ).toBeNull();
      expect(screen.getByRole('button', { name: 'Close' })).toBeDisabled();
      expect(screen.getByRole('button', { name: 'Send' })).toBeDisabled();
      // Typing waits while Save stores the version the person chose to save.
      expect(screen.getByLabelText('Subject')).toHaveProp('editable', false);
      await act(() => {
        queuedPress('Subject', 'onChangeText')('Typed while saving');
      });
      // A file dropped while saving is not attached or imported. The handler is called directly,
      // as AppKit delivers a drop.
      storage.addFile('/Users/alex/Desktop/brief.txt', 'brief');
      await act(() => {
        queuedPress(
          'Subject',
          'onDrop',
        )({
          nativeEvent: {
            dataTransfer: {
              files: [
                {
                  name: 'brief.txt',
                  type: 'text/plain',
                  uri: '/Users/alex/Desktop/brief.txt',
                },
              ],
            },
          },
        });
      });
      expect(storage.assets()).toHaveLength(0);
      expect(screen.getByRole('button', { name: 'Close' })).toBeDisabled();
      expect(screen.getByRole('button', { name: 'Send' })).toBeDisabled();
      await act(() => {
        queuedClose();
      });
      await act(async () => {
        storage.release();
        await drafts.save();
      });
      await waitFor(() => {
        expect(screen.queryByLabelText('Subject')).toBeNull();
      });
      expect(draftsOf(drafts.getSnapshot())).toMatchObject([
        { subject: 'Saving on Close' },
      ]);
      expect(storage.assets()).toHaveLength(0);
    } finally {
      storage.release();
    }
  });

  it('keeps a Draft open while it cannot be saved', async () => {
    expect.hasAssertions();
    const registration = account(connected(['alex@example.invalid']));
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    const openAccount = jest.fn<undefined, []>();
    await render(
      <App
        drafts={createDrafts(storage.native, registration)}
        openAccount={openAccount}
        registration={registration}
      />,
    );
    await press('New Message');
    await fireEvent.changeText(
      await screen.findByLabelText('Subject'),
      'Unsaved',
    );
    // Editing shows no save status.
    expect(screen.queryByText(/Not saved|Saving/u)).toBeNull();
    storage.setLocked(true);
    await saveAndClose();
    expect(
      screen.getByText(
        'This Draft could not be saved, so it stays open. Try again, or discard it.',
      ),
    ).toBeOnTheScreen();
    expect(
      isScrollable(
        screen.getByText(
          'This Draft could not be saved, so it stays open. Try again, or discard it.',
        ),
      ),
    ).toBe(true);
    // Its edits still ask before leaving, and a failed Save keeps the Draft open.
    await press('New Message');
    await answer('Save');
    expect(screen.getByLabelText('Subject')).toHaveProp('value', 'Unsaved');
    // Settings opens in its own window, so the Draft stays open beside it.
    await press('Settings');
    expect(openAccount).toHaveBeenCalledWith();
    expect(screen.getByLabelText('Subject')).toHaveProp('value', 'Unsaved');
    storage.setLocked(false);
    await press('Try Again');
    expect(screen.queryByLabelText('Subject')).not.toBeOnTheScreen();
    await press('New Message');
    await fireEvent.changeText(screen.getByLabelText('Subject'), 'Discard me');
    await press('Compose actions');
    await chooseMenuItem('Discard');
    storage.failNextCommit('locked');
    await press('Discard Draft');
    expect(screen.getByLabelText('Subject')).toHaveProp('value', 'Discard me');
    expect(
      screen.getByText(
        'This Draft wasn’t discarded, so it stays open. Choose Try again to discard it, or keep editing.',
      ),
    ).toBeOnTheScreen();
    await press('Try Again');
    expect(screen.queryByLabelText('Subject')).not.toBeOnTheScreen();
  });

  // The password repair opens Settings on Email Accounts.
  it.each([
    ['Settings', []],
    ['Enter the Password for imap@example.invalid Again', ['mailboxes']],
  ] as const)(
    'opens %s in Settings beside an open composer',
    async (destination, settings) => {
      expect.hasAssertions();
      const initial = connected(['alex@example.invalid']);
      const registration = account({
        ...initial,
        mailboxes: JSON.stringify([
          ...mailboxesOf(initial),
          {
            id: 'imap',
            address: 'imap@example.invalid',
            provider: 'imap',
            imap: {
              host: 'imap.example.invalid',
              port: 993,
              username: 'imap',
            },
            state: 'connected',
          },
        ]),
      });
      const imap = createSyntheticImap({ address: 'imap@example.invalid' });
      imap.server.failure = 'imap-refused';
      const connections = createMailboxes(
        syntheticConnections(
          { [alex]: createSyntheticGmail({ messages: 1 }) },
          { imap: imap.native },
        ),
        registration,
      );
      const mailboxes = {
        ...connections,
        getSnapshot: connections.getConnections,
      };
      const storage = createSyntheticDrafts(() => 'synthetic-product-account');
      const openAccount = jest.fn<undefined, [string?]>();
      await render(
        <App
          drafts={createDrafts(storage.native, registration)}
          openAccount={openAccount}
          registration={registration}
          mailboxes={mailboxes}
        />,
      );
      await press('New Message');
      await fireEvent.changeText(
        await screen.findByLabelText('To'),
        'not valid',
      );
      // Even a Draft that cannot close yet stays open and unchanged beside Settings.
      await press(destination);
      expect(openAccount).toHaveBeenCalledWith(...settings);
      // oxlint-disable-next-line vitest/prefer-called-once -- Jest has no toHaveBeenCalledOnce matcher.
      expect(openAccount).toHaveBeenCalledTimes(1);
      expect(screen.getByLabelText('To')).toHaveProp('value', 'not valid');
      expect(
        screen.queryByText(
          'Correct or remove the invalid address to close this Draft.',
        ),
      ).not.toBeOnTheScreen();
    },
  );

  it('shows saved Drafts while the Inbox loads without claiming received mail is empty', async () => {
    expect.hasAssertions();
    const registration = account(connected(['alex@example.invalid']));
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    const drafts = createDrafts(storage.native, registration);
    await drafts.load();
    await drafts.create({ id: alex, address: 'alex@example.invalid' });
    const connections = syntheticConnections({
      [alex]: createSyntheticGmail(),
    });
    let release = ignore;
    // oxlint-disable-next-line promise/avoid-new -- Hold the native cache open until the loading assertions finish.
    const loading = new Promise<undefined>((resolve) => {
      release = () => {
        resolve(undefined);
      };
    });
    const mailboxes = createMailboxes(
      {
        ...connections,
        openMailbox: async (...args) => {
          await loading;
          return connections.openMailbox(...args);
        },
      },
      registration,
    );
    await render(
      <InboxProvider
        drafts={drafts}
        mailboxes={mailboxes}>
        <Inbox
          onCompose={ignore}
          onSelect={ignore}
          selected={undefined}
        />
      </InboxProvider>,
    );
    const name = 'Draft. No subject. No recipients. From alex@example.invalid';
    await expect(
      screen.findByRole('button', { name }),
    ).resolves.toBeOnTheScreen();
    expect(screen.getByLabelText('Loading Inbox')).toBeOnTheScreen();
    expect(screen.queryByText('No Mail')).not.toBeOnTheScreen();
    expect(
      screen.queryByLabelText('Search senders and subjects'),
    ).not.toBeOnTheScreen();
    await act(async () => {
      release();
    });
    await expect(screen.findByText('No Mail')).resolves.toBeOnTheScreen();
    expect(screen.getByRole('button', { name })).toBeOnTheScreen();
  });

  it('hides Drafts during local and online search and saves before selecting a Gmail result', async () => {
    expect.hasAssertions();
    const registration = account(connected(['alex@example.invalid']));
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    const drafts = createDrafts(storage.native, registration);
    await render(
      <App
        drafts={drafts}
        registration={registration}
      />,
    );
    await press('New Message');
    await fireEvent.changeText(
      await screen.findByLabelText('Subject'),
      'Synthetic message 0',
    );
    // The list shows the stored Draft, which stays empty until Save.
    const draftName = /^Draft\. No subject\./u;
    await expect(
      screen.findByRole('button', { name: draftName }),
    ).resolves.toHaveProp('accessibilityState', { selected: true });
    await press('Open Command Palette');
    await press('Search Mail');
    const search = async (query: string) => {
      await act(async () => {
        await fireEvent.changeText(
          await screen.findByLabelText('Search senders and subjects'),
          query,
        );
      });
    };
    await search('no matching mail');
    await expect(
      screen.findByText(/^No saved mail in .+ matches “no matching mail”\./u),
    ).resolves.toBeOnTheScreen();
    expect(
      screen.queryByRole('button', { name: draftName }),
    ).not.toBeOnTheScreen();
    expect(screen.queryByText('No Mail')).not.toBeOnTheScreen();
    await search('Synthetic message 0');
    const resultName =
      'Unread. Maya Chen. Synthetic message 0. Attachment. Downloads from the mail server when opened';
    await expect(
      screen.findByRole('button', { name: resultName }),
    ).resolves.toHaveProp('accessibilityState', { selected: false });
    expect(
      screen.queryByRole('button', { name: draftName }),
    ).not.toBeOnTheScreen();
    await press('Search Mail Servers for “Synthetic message 0”');
    await expect(
      screen.findByRole('header', { name: 'From mail servers' }),
    ).resolves.toBeOnTheScreen();
    const onlineName = 'Unread. Maya Chen. Synthetic message 0. Attachment';
    await expect(
      screen.findByRole('button', { name: onlineName }),
    ).resolves.toHaveProp('accessibilityState', { selected: false });
    expect(screen.getByRole('button', { name: resultName })).toBeOnTheScreen();
    expect(
      screen.queryByRole('header', { name: 'Drafts' }),
    ).not.toBeOnTheScreen();
    expect(
      screen.getByRole('button', { name: 'New Message' }),
    ).toBeOnTheScreen();
    await fireEvent.changeText(screen.getByLabelText('To'), 'not valid');
    await press(onlineName);
    await answer('Save');
    expect(
      screen.getByText(
        'Correct or remove the invalid address to close this Draft.',
      ),
    ).toBeOnTheScreen();
    expect(screen.getByRole('button', { name: onlineName })).toHaveProp(
      'accessibilityState',
      { selected: false },
    );
    await fireEvent.changeText(
      screen.getByLabelText('To'),
      'maya@example.com,',
    );
    await fireEvent.changeText(
      screen.getByLabelText('Subject'),
      'Authored while searching',
    );
    storage.setLocked(true);
    await press(onlineName);
    await answer('Save');
    expect(screen.getByLabelText('Subject')).toHaveProp(
      'value',
      'Authored while searching',
    );
    expect(
      screen.getByText(
        'This Draft could not be saved, so it stays open. Try again, or discard it.',
      ),
    ).toBeOnTheScreen();
    expect(screen.getByRole('button', { name: onlineName })).toHaveProp(
      'accessibilityState',
      { selected: false },
    );
    // The unsaved edits ask again, and the result opens once they are saved.
    storage.setLocked(false);
    await press(onlineName);
    await answer('Save');
    expect(screen.queryByLabelText('Subject')).not.toBeOnTheScreen();
    expect(screen.getByRole('button', { name: onlineName })).toHaveProp(
      'accessibilityState',
      { selected: true },
    );
    await search('');
    expect(
      screen.queryByRole('header', { name: 'From mail servers' }),
    ).not.toBeOnTheScreen();
    await expect(
      screen.findByRole('button', {
        name: /^Draft\. Authored while searching\./u,
      }),
    ).resolves.toHaveProp('accessibilityState', { selected: false });
    const reopened = createDrafts(storage.native, registration);
    await reopened.load();
    expect(draftsOf(reopened.getSnapshot())[0]).toMatchObject({
      subject: 'Authored while searching',
      to: [{ address: 'maya@example.com' }],
    });
  });

  it('renders a long Draft list a window at a time', async () => {
    expect.hasAssertions();
    const registration = account(connected(['alex@example.invalid']));
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    const drafts = createDrafts(storage.native, registration);
    await drafts.load();
    for (let index = 0; index < 60; index += 1) {
      await drafts.create({ id: alex, address: 'alex@example.invalid' });
    }
    await render(
      <App
        drafts={drafts}
        registration={registration}
      />,
    );
    const rows = await screen.findAllByRole('button', { name: /^Draft\./u });
    expect(rows.length).toBeGreaterThan(0);
    expect(rows.length).toBeLessThan(60);
  });

  it('keeps edits made before the app ends in a recovery record, not in the Drafts', async () => {
    expect.hasAssertions();
    const registration = account(connected(['alex@example.invalid']));
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    const drafts = createDrafts(storage.native, registration);
    const first = await render(
      <App
        drafts={drafts}
        registration={registration}
      />,
    );
    await press('New Message');
    await fireEvent.changeText(
      await screen.findByLabelText('Subject'),
      'Unsaved plan',
    );
    // A few seconds after the edit, the composer journals it without storing the Draft.
    await waitFor(
      () => {
        expect(storage.recoveryRecords().size).toBe(1);
      },
      { timeout: 4000 },
    );
    // The app ends without leaving the field or closing the composer, so the Draft is unchanged.
    await first.unmount();
    const reopened = createDrafts(storage.native, registration);
    await render(
      <App
        drafts={reopened}
        registration={registration}
      />,
    );
    await press('Draft. No subject. No recipients. From alex@example.invalid');
    expect(screen.getByLabelText('Subject')).toHaveProp('value', '');
    // The record keeps the stored version the edits started from.
    await expect(reopened.recovered()).resolves.toMatchObject([
      { version: { subject: 'Unsaved plan' }, base: { subject: '' } },
    ]);
  });

  it('journals again on return to the foreground and removes the record on Save and Don’t Save', async () => {
    expect.hasAssertions();
    const registration = account(connected(['alex@example.invalid']));
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    const drafts = createDrafts(storage.native, registration);
    const listeners = jest.mocked(AppState.addEventListener).mock.calls.length;
    const activate = () =>
      act(async () => {
        for (const [, listener] of jest
          .mocked(AppState.addEventListener)
          .mock.calls.slice(listeners)) {
          listener('active');
        }
        await Promise.resolve();
      });
    const records = () => storage.recoveryRecords().size;
    const edit = async (subject: string) => {
      await fireEvent.changeText(screen.getByLabelText('Subject'), subject);
      await activate();
      await waitFor(() => {
        expect(records()).toBe(1);
      });
    };
    const row = 'Draft. Plan. No recipients. From alex@example.invalid';
    await render(
      <App
        drafts={drafts}
        registration={registration}
      />,
    );
    await press('New Message');
    // Locked storage refuses the record; the next foreground activation writes it.
    await fireEvent.changeText(screen.getByLabelText('Subject'), 'Plan');
    storage.setLocked(true);
    await activate();
    expect(records()).toBe(0);
    storage.setLocked(false);
    await edit('Plan');
    await saveAndClose();
    expect(screen.queryByLabelText('Subject')).toBeNull();
    await waitFor(() => {
      expect(records()).toBe(0);
    });
    await press(row);
    await edit('Plan, again');
    await press('Close');
    await answer('Don’t Save');
    await waitFor(() => {
      expect(screen.queryByLabelText('Subject')).toBeNull();
    });
    expect(records()).toBe(0);
    expect(draftsOf(drafts.getSnapshot())).toStrictEqual([]);
  });

  it('removes the recovery record and closes without asking once Save Drafts stores the version a refused Save kept open (#3409)', async () => {
    expect.hasAssertions();
    const registration = account(connected(['alex@example.invalid']));
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    const drafts = createDrafts(storage.native, registration);
    await render(
      <App
        drafts={drafts}
        registration={registration}
      />,
    );
    await press('New Message');
    await fireEvent.changeText(
      await screen.findByLabelText('Subject'),
      'Unsaved plan',
    );
    await waitFor(
      () => {
        expect(storage.recoveryRecords().size).toBe(1);
      },
      { timeout: 4000 },
    );
    storage.setLocked(true);
    await saveAndClose();
    expect(
      screen.getByText(
        'This Draft could not be saved, so it stays open. Try again, or discard it.',
      ),
    ).toBeOnTheScreen();
    // Save Drafts in the Inbox stores the version while the composer stays open.
    storage.setLocked(false);
    await act(async () => {
      await drafts.save();
    });
    await waitFor(() => {
      expect(storage.recoveryRecords().size).toBe(0);
    });
    expect(screen.getByLabelText('Subject')).toHaveProp(
      'value',
      'Unsaved plan',
    );
    // Storage holds the version shown, so Close asks nothing.
    await press('Close');
    await waitFor(() => {
      expect(screen.queryByLabelText('Subject')).not.toBeOnTheScreen();
    });
    expect(draftsOf(drafts.getSnapshot())).toMatchObject([
      { subject: 'Unsaved plan' },
    ]);
  });

  it('keeps the other window’s recovery record when Save Drafts moves both windows to a conflicting copy (#3409)', async () => {
    expect.hasAssertions();
    const registration = account(connected(['alex@example.invalid']));
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    let refusing = false;
    // Storage refuses every commit while armed, as an unavailable store does.
    const drafts = createDrafts(
      {
        ...storage.native,
        commitDrafts: async (...args) => {
          // oxlint-disable-next-line vitest/no-conditional-in-test -- Storage refuses only while armed.
          if (refusing) {
            throw Object.assign(new Error('unavailable'), {
              code: 'unavailable',
            });
          }
          return storage.native.commitDrafts(...args);
        },
      },
      registration,
    );
    await drafts.load();
    const id = await drafts.create({
      id: alex,
      address: 'alex@example.invalid',
    });
    ok(id);
    const [opened] = draftsOf(drafts.getSnapshot());
    ok(opened);
    await drafts.update({ ...opened, subject: 'Initial' }, opened);
    const [initial] = draftsOf(drafts.getSnapshot());
    ok(initial);
    const otherWriter = createDrafts(storage.native, registration);
    await otherWriter.load();
    const moves: string[] = [];
    const editor = (name: string) => (
      <View testID={name}>
        <App
          drafts={drafts}
          registration={registration}
          initialDraft={id}
          onRebind={(copy) => {
            moves.push(copy);
          }}
        />
      </View>
    );
    await render(
      <>
        {editor('first')}
        {editor('second')}
      </>,
    );
    const first = within(screen.getByTestId('first'));
    const second = within(screen.getByTestId('second'));
    const journaled = (subject: string) =>
      [...storage.recoveryRecords().values()].some(({ document }) =>
        document.includes(subject),
      );
    await fireEvent.changeText(first.getByLabelText('Subject'), 'First');
    await waitFor(
      () => {
        expect(journaled('First')).toBe(true);
      },
      { timeout: 4000 },
    );
    refusing = true;
    await fireEvent.press(first.getByRole('button', { name: 'Close' }));
    await answer('Save');
    expect(
      first.getByText(
        'This Draft could not be saved, so it stays open. Try again, or discard it.',
      ),
    ).toBeOnTheScreen();
    await fireEvent.changeText(second.getByLabelText('Subject'), 'Second');
    await waitFor(
      () => {
        expect(journaled('Second')).toBe(true);
      },
      { timeout: 4000 },
    );
    await otherWriter.update({ ...initial, subject: 'Other writer' }, initial);
    await fireEvent.changeText(
      second.getByLabelText('Subject'),
      'Second, edited later',
    );
    // Save Drafts in the Inbox stores the first window's version as a conflicting copy, and both
    // windows move to it.
    refusing = false;
    await act(async () => {
      await drafts.save();
    });
    const [copy] = moves;
    ok(copy);
    expect(moves).toStrictEqual([copy, copy]);
    expect(draftsOf(drafts.getSnapshot())).toStrictEqual(
      expect.arrayContaining([
        expect.objectContaining({ id, subject: 'Other writer' }),
        expect.objectContaining({ id: copy, subject: 'First' }),
      ]),
    );
    await act(async () => {
      await drafts.save();
    });
    expect(journaled('Second')).toBe(true);
  });

  it('tries a refused recovery record removal again while the composer stays open, after an earlier one it replaced', async () => {
    expect.hasAssertions();
    const registration = account(connected(['alex@example.invalid']));
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    const drafts = createDrafts(storage.native, registration);
    const listeners = jest.mocked(AppState.addEventListener).mock.calls.length;
    const activate = () =>
      act(async () => {
        for (const [, listener] of jest
          .mocked(AppState.addEventListener)
          .mock.calls.slice(listeners)) {
          listener('active');
        }
        await Promise.resolve();
      });
    const records = () => storage.recoveryRecords().size;
    await render(
      <App
        drafts={drafts}
        registration={registration}
      />,
    );
    await press('New Message');
    // Storage holds the record's write while the edit is undone and two removals queue behind it;
    // the first finds the second has replaced it, and storage refuses the second.
    storage.hold();
    await fireEvent.changeText(screen.getByLabelText('Subject'), 'Plan');
    await activate();
    await press('Undo');
    await activate();
    await activate();
    const remove = jest
      .spyOn(storage.native, 'removeComposerRecovery')
      .mockRejectedValueOnce(
        Object.assign(new Error('Draft storage: unavailable'), {
          code: 'unavailable',
        }),
      );
    await act(async () => {
      storage.release();
      await Promise.resolve();
    });
    await waitFor(() => {
      expect(remove).toHaveBeenCalledWith(
        'synthetic-product-account',
        expect.any(String),
      );
    });
    expect(records()).toBe(1);
    await activate();
    await waitFor(() => {
      expect(records()).toBe(0);
    });
  });

  it('keeps the composer open and its recovery record when a declined sender leaves the Profile (#2373)', async () => {
    expect.hasAssertions();
    const initial = connected([
      'alex@example.invalid',
      'other@example.invalid',
    ]);
    const registration = account(initial);
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    const drafts = createDrafts(storage.native, registration);
    await render(
      <App
        drafts={drafts}
        registration={registration}
      />,
    );
    await press('New Message');
    await fireEvent.changeText(await screen.findByLabelText('Subject'), 'Plan');
    await press('Send from alex@example.invalid');
    await chooseMenuItem('other@example.invalid');
    await waitFor(
      () => {
        expect(storage.recoveryRecords().size).toBe(1);
      },
      { timeout: 4000 },
    );
    // The chosen mailbox moves into another Profile before Save, so the store declines the edit.
    await act(async () => {
      registration.change({
        ...initial,
        mailboxes: JSON.stringify([
          { id: alex, address: 'alex@example.invalid', state: 'connected' },
          {
            id: other,
            address: 'other@example.invalid',
            state: 'connected',
            profile: 'work',
          },
        ]),
      });
    });
    await saveAndClose();
    await expect(
      screen.findByText(
        'This Draft could not be saved, so it stays open. Try again, or discard it.',
      ),
    ).resolves.toBeOnTheScreen();
    expect(screen.getByLabelText('Subject')).toHaveProp('value', 'Plan');
    expect(draftsOf(drafts.getSnapshot())).toMatchObject([
      { connection: alex, subject: '' },
    ]);
    // Trying again is declined again; the record keeps the edits until the person decides.
    await press('Try Again');
    await expect(
      screen.findByText(
        'This Draft could not be saved, so it stays open. Try again, or discard it.',
      ),
    ).resolves.toBeOnTheScreen();
    expect(screen.getByLabelText('Subject')).toHaveProp('value', 'Plan');
    expect(storage.recoveryRecords().size).toBe(1);
    await press('Close');
    await answer('Don’t Save');
    await waitFor(() => {
      expect(storage.recoveryRecords().size).toBe(0);
    });
  });

  it('suggests recent correspondents of the Draft’s Profile and accepts one by key', async () => {
    expect.hasAssertions();
    const initial = connected([
      'alex@example.invalid',
      'other@example.invalid',
    ]);
    const registration = account({
      ...initial,
      mailboxes: JSON.stringify([
        { id: alex, address: 'alex@example.invalid', state: 'connected' },
        {
          id: other,
          address: 'other@example.invalid',
          state: 'connected',
          profile: 'work',
        },
        {
          id: 'pending-connection',
          address: 'pending@example.invalid',
          state: 'authorization',
        },
      ]),
    });
    const personal = createSyntheticGmail();
    personal.deliver({ from: 'Pending <pending@example.invalid>' });
    personal.deliver({ from: 'Lena Ott <lena@example.invalid>' });
    personal.deliver({ from: 'Kim Lee <kim@example.invalid>' });
    personal.deliver({ from: 'Ana Kovač <ana@example.invalid>' });
    personal.deliver({ from: 'Anders Berg <anders@example.invalid>' });
    personal.deliver({ from: 'Alex <alex@example.invalid>' });
    const work = createSyntheticGmail({ address: 'other@example.invalid' });
    work.deliver({ from: 'Andrew Work <andrew@work.invalid>' });
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    await render(
      <App
        drafts={createDrafts(storage.native, registration)}
        registration={registration}
        mailboxes={createMailboxes(
          syntheticConnections({ [alex]: personal, [other]: work }),
          registration,
        )}
      />,
    );
    await press('New Message');
    const to = screen.getByLabelText('To');
    // The Profile's own addresses, even one awaiting authorization, are never suggested.
    await fireEvent.changeText(to, 'al');
    expect(screen.queryByLabelText('Recipient suggestions')).toBeNull();
    await fireEvent.changeText(to, 'pe');
    expect(screen.queryByLabelText('Recipient suggestions')).toBeNull();
    await fireEvent.changeText(to, 'an');
    // Newest first; the Profile's own address and the work Profile's correspondent never appear.
    const anders = await screen.findByRole('button', {
      name: 'Anders Berg, anders@example.invalid',
    });
    expect(anders).toHaveProp(
      'accessibilityState',
      expect.objectContaining({ selected: true }),
    );
    expect(screen.queryByText('Andrew Work')).toBeNull();
    expect(to.props.keyDownEvents).toContainEqual(
      expect.objectContaining({ key: 'ArrowDown', shiftKey: false }),
    );
    await fireEvent(to, 'keyDown', { nativeEvent: { key: 'ArrowDown' } });
    await fireEvent(to, 'keyDown', { nativeEvent: { key: 'ArrowUp' } });
    await fireEvent(to, 'keyDown', { nativeEvent: { key: 'ArrowDown' } });
    // Shift-Tab moves focus as usual instead of accepting.
    await fireEvent(to, 'keyDown', {
      nativeEvent: { key: 'Tab', shiftKey: true },
    });
    expect(
      screen.getByRole('button', { name: 'Ana Kovač, ana@example.invalid' }),
    ).toHaveProp(
      'accessibilityState',
      expect.objectContaining({ selected: true }),
    );
    await fireEvent(to, 'submitEditing');
    expect(
      screen.getByRole('button', {
        name: 'To: Ana Kovač <ana@example.invalid>',
      }),
    ).toBeOnTheScreen();
    expect(to).toHaveProp('value', '');
    expect(screen.queryByLabelText('Recipient suggestions')).toBeNull();

    // Escape dismisses them until the entry changes; Tab accepts the highlighted one.
    await press('Show Cc and Bcc');
    const cc = screen.getByLabelText('Cc');
    await fireEvent.changeText(cc, 'an');
    // A recipient already in the Draft is not suggested again.
    expect(
      screen.queryByRole('button', { name: 'Ana Kovač, ana@example.invalid' }),
    ).toBeNull();
    expect(
      screen.getByRole('button', {
        name: 'Anders Berg, anders@example.invalid',
      }),
    ).toBeOnTheScreen();
    // AppKit ends editing after Escape; the unfinished entry stays as typed.
    await fireEvent(cc, 'keyPress', { nativeEvent: { key: 'Escape' } });
    await fireEvent(cc, 'blur');
    expect(screen.queryByLabelText('Recipient suggestions')).toBeNull();
    expect(cc).toHaveProp('value', 'an');
    expect(screen.queryByText('Enter a valid email address.')).toBeNull();
    await fireEvent.changeText(cc, 'and');
    await fireEvent(cc, 'keyDown', { nativeEvent: { key: 'Tab' } });
    expect(
      screen.getByRole('button', {
        name: 'Cc: Anders Berg <anders@example.invalid>',
      }),
    ).toBeOnTheScreen();

    // A click accepts a suggestion; leaving the field hides them.
    const bcc = screen.getByLabelText('Bcc');
    await fireEvent.changeText(bcc, 'k');
    await press('Kim Lee, kim@example.invalid');
    expect(
      screen.getByRole('button', {
        name: 'Bcc: Kim Lee <kim@example.invalid>',
      }),
    ).toBeOnTheScreen();
    await fireEvent.changeText(bcc, 'le');
    expect(
      screen.getByRole('button', { name: 'Lena Ott, lena@example.invalid' }),
    ).toBeOnTheScreen();
    await fireEvent(bcc, 'blur');
    expect(screen.queryByLabelText('Recipient suggestions')).toBeNull();
  });

  it('suggests Apple Contacts after recent correspondents only once access is granted', async () => {
    expect.hasAssertions();
    const registration = account(connected(['alex@example.invalid']));
    const personal = createSyntheticGmail();
    personal.deliver({ from: 'Ana Kovač <ana@example.invalid>' });
    personal.deliver({ from: 'Anders Berg <anders@example.invalid>' });
    personal.deliver({ from: 'Anton Ek <anton@example.invalid>' });
    appleContacts.addresses = [
      { sender: 'Ana Kovač', address: 'ana@example.invalid' },
      { sender: 'Andrea Novak', address: 'andrea@northwind.invalid' },
      { sender: 'Andrea Novak', address: 'andrea@home.invalid' },
      { sender: 'Alex', address: 'alex@example.invalid' },
    ];
    const show = async () => {
      const storage = createSyntheticDrafts(() => 'synthetic-product-account');
      await render(
        <App
          drafts={createDrafts(storage.native, registration)}
          registration={registration}
          mailboxes={createMailboxes(
            syntheticConnections({ [alex]: personal }),
            registration,
          )}
        />,
      );
      await press('New Message');
      return screen.getByLabelText('To');
    };
    try {
      // Without access, only recent correspondents are suggested.
      const { requests } = appleContacts;
      let to = await show();
      await fireEvent.changeText(to, 'an');
      await expect(
        screen.findByRole('button', { name: 'Ana Kovač, ana@example.invalid' }),
      ).resolves.toBeOnTheScreen();
      expect(appleContacts.requests).toBe(requests + 1);
      expect(screen.queryByText('Contacts')).toBeNull();
      await screen.unmount();

      // With access, matching contacts follow under their own heading, each address once and
      // never the Profile's own.
      appleContacts.granted = true;
      to = await show();
      await fireEvent.changeText(to, 'ana');
      await expect(
        screen.findByRole('button', { name: 'Ana Kovač, ana@example.invalid' }),
      ).resolves.toBeOnTheScreen();
      expect(screen.queryByText('Contacts')).toBeNull();
      await fireEvent.changeText(to, 'al');
      expect(screen.queryByLabelText('Recipient suggestions')).toBeNull();

      // Three rows in all, one kept for a contact; Down moves from Recent into Contacts and
      // Return adds one named recipient.
      await fireEvent.changeText(to, 'an');
      await expect(screen.findByText('Contacts')).resolves.toBeOnTheScreen();
      expect(
        screen
          .getAllByRole('button')
          .filter(({ props }) => /, \S+@/u.test(props.accessibilityLabel)),
      ).toHaveLength(3);
      expect(
        screen.queryByRole('button', {
          name: 'Ana Kovač, ana@example.invalid',
        }),
      ).toBeNull();
      await fireEvent(to, 'keyDown', { nativeEvent: { key: 'ArrowDown' } });
      await fireEvent(to, 'keyDown', { nativeEvent: { key: 'ArrowDown' } });
      expect(
        screen.getByRole('button', {
          name: 'Andrea Novak, andrea@northwind.invalid',
        }),
      ).toHaveProp(
        'accessibilityState',
        expect.objectContaining({ selected: true }),
      );
      await fireEvent(to, 'submitEditing');
      expect(
        screen.getByRole('button', {
          name: 'To: Andrea Novak <andrea@northwind.invalid>',
        }),
      ).toBeOnTheScreen();

      // A click adds a contact too; with no recent match, Contacts is the only section.
      await fireEvent.changeText(to, 'andrea@h');
      expect(screen.queryByText('Recent')).toBeNull();
      await press('Andrea Novak, andrea@home.invalid');
      expect(
        screen.getByRole('button', {
          name: 'To: Andrea Novak <andrea@home.invalid>',
        }),
      ).toBeOnTheScreen();
      // Each field asks once, however much is typed.
      expect(appleContacts.requests).toBe(requests + 2);
    } finally {
      Object.assign(appleContacts, { granted: false, addresses: [] });
    }
  });

  it('turns @ in an empty body into a new To recipient and a greeting', async () => {
    expect.hasAssertions();
    const registration = account(connected(['alex@example.invalid']));
    const personal = createSyntheticGmail();
    personal.deliver({ from: 'Ana Kovač <ana@example.invalid>' });
    personal.deliver({ from: 'Anders Berg <anders@example.invalid>' });
    appleContacts.granted = true;
    appleContacts.addresses = [
      { sender: 'Ana Kovač', address: 'ana@example.invalid', given: 'Ana' },
      {
        sender: 'Andrea Novak',
        address: 'andrea@northwind.invalid',
        given: 'Andrea',
      },
    ];
    const frame = jest.fn(async () => ({ x: 0, y: 0, width: 8, height: 16 }));
    const host: TurboModule &
      Readonly<{
        addListener: typeof ignore;
        removeListeners: typeof ignore;
        guardClose: typeof ignore;
        forgetComposerTyping: typeof ignore;
        setComposerIndents: typeof ignore;
        composerCharacterFrame: typeof frame;
      }> = {
      addListener: ignore,
      removeListeners: ignore,
      guardClose: ignore,
      forgetComposerTyping: ignore,
      setComposerIndents: ignore,
      composerCharacterFrame: frame,
    };
    const modules = windowHostWith(host);
    const announce = jest.mocked(AccessibilityInfo.announceForAccessibility);
    const { requests } = appleContacts;
    try {
      const storage = createSyntheticDrafts(() => 'synthetic-product-account');
      await render(
        <App
          drafts={createDrafts(storage.native, registration)}
          registration={registration}
          mailboxes={createMailboxes(
            syntheticConnections({ [alex]: personal }),
            registration,
          )}
        />,
      );
      await press('New Message');
      const body = () => screen.getByLabelText('Message body');
      // The native body reports the caret after each typed character.
      const type = async (text: string) => {
        await fireEvent.changeText(body(), text);
        await fireEvent(body(), 'selectionChange', {
          nativeEvent: { selection: { start: text.length, end: text.length } },
        });
      };
      const menu = () => screen.queryByLabelText('Recipient suggestions');
      const lines = () =>
        shownBody().map((spans) => spans.map(({ text }) => text).join(''));

      // A bare @ lists recent correspondents at once, without asking for Contacts access.
      await type('@');
      await expect(
        screen.findByRole('button', {
          name: 'Anders Berg, anders@example.invalid',
        }),
      ).resolves.toBeOnTheScreen();
      expect(frame).toHaveBeenCalledWith(body().props.testID, 0);
      expect(
        screen.getByRole('button', { name: 'Ana Kovač, ana@example.invalid' }),
      ).toBeOnTheScreen();
      expect(screen.queryByText('Contacts')).toBeNull();
      expect(appleContacts.requests).toBe(requests);

      // Escape closes them and keeps the text; typing on does not reopen them.
      await fireEvent(body(), 'keyDown', { nativeEvent: { key: 'Escape' } });
      expect(menu()).toBeNull();
      await type('@a');
      expect(menu()).toBeNull();

      // Typed text filters recent people, then readable contacts; nothing matching says so,
      // and a space closes the suggestions.
      await type('');
      await type('@');
      await type('@an');
      await expect(screen.findByText('Contacts')).resolves.toBeOnTheScreen();
      expect(
        screen.getByRole('button', {
          name: 'Andrea Novak, andrea@northwind.invalid',
        }),
      ).toBeOnTheScreen();
      // Typing on moves the highlight back to the first suggestion.
      await fireEvent(body(), 'keyDown', { nativeEvent: { key: 'ArrowDown' } });
      await type('@and');
      expect(
        screen.getByRole('button', {
          name: 'Anders Berg, anders@example.invalid',
        }),
      ).toHaveProp(
        'accessibilityState',
        expect.objectContaining({ selected: true }),
      );
      await type('@ana@example.invalid');
      expect(
        screen.getByRole('button', { name: 'Ana Kovač, ana@example.invalid' }),
      ).toBeOnTheScreen();
      await type('@anz');
      expect(screen.getByText('No Matches')).toBeOnTheScreen();
      expect(
        AccessibilityInfo.announceForAccessibilityWithOptions,
      ).toHaveBeenLastCalledWith('No Matches', { queue: true });
      await type('@anz ');
      expect(menu()).toBeNull();

      // An @ inside a word opens nothing.
      await type('');
      await type('Hi');
      await type('Hi@');
      expect(menu()).toBeNull();

      // Down then Return chooses: the query becomes the greeting with the contact's given name,
      // an empty paragraph and the caret, and the person joins To.
      await type('');
      await type('@');
      await type('@an');
      await fireEvent(body(), 'keyDown', { nativeEvent: { key: 'ArrowDown' } });
      expect(
        screen.getByRole('button', { name: 'Ana Kovač, ana@example.invalid' }),
      ).toHaveProp(
        'accessibilityState',
        expect.objectContaining({ selected: true }),
      );
      await fireEvent(body(), 'keyDown', { nativeEvent: { key: 'Enter' } });
      expect(lines()).toStrictEqual(['Hi Ana,', '', '']);
      expect(body().props.selection).toStrictEqual({ start: 9, end: 9 });
      expect(
        screen.getByRole('button', {
          name: 'To: Ana Kovač <ana@example.invalid>',
        }),
      ).toBeOnTheScreen();
      expect(menu()).toBeNull();
      expect(announce).toHaveBeenLastCalledWith('Ana Kovač added to To');

      // One Undo restores the query and removes the recipient; Redo reapplies both.
      await press('Undo');
      expect(lines()).toStrictEqual(['@an']);
      expect(
        screen.queryByRole('button', {
          name: 'To: Ana Kovač <ana@example.invalid>',
        }),
      ).toBeNull();
      expect(menu()).toBeNull();
      await press('Redo');
      expect(lines()).toStrictEqual(['Hi Ana,', '', '']);
      expect(
        screen.getByRole('button', {
          name: 'To: Ana Kovač <ana@example.invalid>',
        }),
      ).toBeOnTheScreen();
      expect(appleContacts.requests).toBe(requests);
    } finally {
      modules.mockRestore();
      Object.assign(appleContacts, { granted: false, addresses: [] });
    }
  });

  it('sets a block from the body’s Slash Command Menu as one edit', async () => {
    expect.hasAssertions();
    const registration = account(connected(['alex@example.invalid']));
    const frame = jest.fn(async () => ({ x: 32, y: 34, width: 6, height: 22 }));
    const host: TurboModule &
      Readonly<{
        addListener: typeof ignore;
        removeListeners: typeof ignore;
        guardClose: typeof ignore;
        forgetComposerTyping: typeof ignore;
        setComposerIndents: typeof ignore;
        composerCharacterFrame: typeof frame;
      }> = {
      addListener: ignore,
      removeListeners: ignore,
      guardClose: ignore,
      forgetComposerTyping: ignore,
      setComposerIndents: ignore,
      composerCharacterFrame: frame,
    };
    const modules = windowHostWith(host);
    const announce = jest.mocked(
      AccessibilityInfo.announceForAccessibilityWithOptions,
    );
    try {
      const storage = createSyntheticDrafts(() => 'synthetic-product-account');
      await render(
        <App
          drafts={createDrafts(storage.native, registration)}
          registration={registration}
        />,
      );
      await press('New Message');
      const body = () => screen.getByLabelText('Message body');
      // The native body reports the caret after each typed character.
      const type = async (text: string) => {
        await fireEvent.changeText(body(), text);
        await fireEvent(body(), 'selectionChange', {
          nativeEvent: { selection: { start: text.length, end: text.length } },
        });
      };
      const key = async (name: string) => {
        await fireEvent(body(), 'keyDown', { nativeEvent: { key: name } });
      };
      const menu = () => screen.queryByLabelText('Slash commands');
      const rows = (options: Readonly<{ selected?: boolean }> = {}) => {
        const shown = menu();
        ok(shown !== null);
        return within(shown)
          .queryAllByRole('button', options)
          .map(({ props }) => props.accessibilityLabel);
      };
      const lines = () =>
        shownBody().map((spans) => spans.map(({ text }) => text).join(''));
      const sizes = () =>
        body()
          .children.filter((line) => typeof line !== 'string')
          .map(
            (line) => StyleSheet.flatten<TextStyle>(line.props.style).fontSize,
          );

      // A / first in a block opens the Basic Blocks with the first highlighted, each with its
      // Markdown marker, under the /'s line, and VoiceOver hears it open.
      await type('Hi\n');
      await type('Hi\n/');
      await waitFor(() => {
        expect(menu()).toBeOnTheScreen();
      });
      expect(frame).toHaveBeenCalledWith(body().props.testID, 3);
      expect(rows()).toStrictEqual([
        'Text',
        'Heading 1, #',
        'Heading 2, ##',
        'Heading 3, ###',
        'Bulleted List, -',
        'Numbered List, 1.',
        'Quote, >',
        'Code Block, ```',
        'Attach File…',
        'Insert Image…',
      ]);
      expect(rows({ selected: true })).toStrictEqual(['Text']);
      expect(
        within(screen.getByLabelText('Slash commands')).getByText(
          'Basic Blocks',
        ),
      ).toBeOnTheScreen();
      expect(announce).toHaveBeenCalledWith('Slash commands', {
        queue: true,
      });
      expect(announce).toHaveBeenLastCalledWith('Text', { queue: true });
      // It starts 7pt right of the / but stays inside the body near its trailing edge, and fits
      // the room the composer shows as that changes while it is open.
      const scroll = scrollOf(body());
      ok(scroll !== null);
      await fireEvent(body(), 'layout', {
        nativeEvent: { layout: { x: 0, y: 0, width: 500, height: 400 } },
      });
      await fireEvent(scroll, 'layout', {
        nativeEvent: { layout: { x: 0, y: 0, width: 500, height: 600 } },
      });
      expect(menu()).toHaveStyle({ left: 39, top: 59, height: 345 });
      await fireEvent(body(), 'layout', {
        nativeEvent: { layout: { x: 0, y: 0, width: 340, height: 400 } },
      });
      await fireEvent(scroll, 'layout', {
        nativeEvent: { layout: { x: 0, y: 0, width: 340, height: 200 } },
      });
      expect(menu()).toHaveStyle({ left: 20, top: 59, height: 116 });
      expect(body().props.keyDownEvents).toContainEqual(
        expect.objectContaining({ key: 'Enter' }),
      );

      // Typing filters; Down and Up move the highlight, which VoiceOver hears with its marker;
      // Escape closes the menu, keeping the text, and typing on does not reopen it.
      await type('Hi\n/h');
      await type('Hi\n/he');
      expect(rows()).toStrictEqual([
        'Heading 1, #',
        'Heading 2, ##',
        'Heading 3, ###',
      ]);
      expect(rows({ selected: true })).toStrictEqual(['Heading 1, #']);
      expect(announce).toHaveBeenLastCalledWith('Heading 1, #', {
        queue: true,
      });
      await key('ArrowDown');
      expect(rows({ selected: true })).toStrictEqual(['Heading 2, ##']);
      expect(announce).toHaveBeenLastCalledWith('Heading 2, ##', {
        queue: true,
      });
      await key('ArrowUp');
      expect(rows({ selected: true })).toStrictEqual(['Heading 1, #']);
      await key('Escape');
      expect(menu()).toBeNull();
      expect(body().props.keyDownEvents).not.toContainEqual(
        expect.objectContaining({ key: 'Enter' }),
      );
      await type('Hi\n/hea');
      expect(menu()).toBeNull();
      expect(lines()).toStrictEqual(['Hi', '/hea']);

      // A result with no block closes it, deleting the / closes it, and a / after text opens none.
      await type('Hi\n');
      await type('Hi\n/');
      await type('Hi\n/x');
      expect(menu()).toBeNull();
      await type('Hi\n');
      await type('Hi\n/');
      expect(menu()).toBeOnTheScreen();
      await type('Hi\n');
      expect(menu()).toBeNull();
      await type('Hi\nA /');
      expect(menu()).toBeNull();
      // A / typed over a selected line opens it too.
      await type('Hi\nab');
      await fireEvent(body(), 'selectionChange', {
        nativeEvent: { selection: { start: 3, end: 5 } },
      });
      await type('Hi\n/');
      await waitFor(() => {
        expect(menu()).toBeOnTheScreen();
      });

      // Moving the caret or leaving the body closes it.
      await type('Hi\n');
      await type('Hi\n/');
      await fireEvent(body(), 'selectionChange', {
        nativeEvent: { selection: { start: 0, end: 0 } },
      });
      expect(menu()).toBeNull();
      await type('Hi\n');
      await type('Hi\n/');
      await fireEvent(body(), 'blur');
      expect(menu()).toBeNull();

      // An Undo or Redo that restores the / does not open it.
      await type('Hi\n');
      await type('Hi\n/');
      expect(menu()).toBeOnTheScreen();
      await press('Undo');
      expect(menu()).toBeNull();
      await press('Redo');
      expect(lines()).toStrictEqual(['Hi', '/']);
      expect(menu()).toBeNull();

      // Return applies the highlighted block and removes the query as one edit; one Undo restores
      // the text as typed, and the menu stays closed.
      await type('Hi\n');
      await type('Hi\n/');
      await type('Hi\n/he');
      await key('ArrowDown');
      await key('ArrowDown');
      await key('Enter');
      expect(menu()).toBeNull();
      expect(lines()).toStrictEqual(['Hi', '']);
      expect(sizes()[1]).toBe(19);
      expect(body().props.selection).toStrictEqual({ start: 3, end: 3 });
      await press('Undo');
      expect(lines()).toStrictEqual(['Hi', '/he']);
      expect(sizes()[1]).not.toBe(19);
      expect(menu()).toBeNull();

      // A click chooses too, and Tab in a list chooses rather than indents.
      await type('Hi\n');
      await type('Hi\n/');
      await press('Quote, >');
      expect(lines()).toStrictEqual(['Hi', '']);
      expect(menu()).toBeNull();
      // Clearing the body would keep the Quote it ends at the start of, so join it into Hi first.
      await type('Hi');
      await type('');
      await type('-');
      await type('- ');
      expect(body()).toHaveTextContent('•');
      expect(body().props.keyDownEvents).toContainEqual(
        expect.objectContaining({ key: 'Tab', shiftKey: true }),
      );
      await type('• /');
      await type('• /co');
      await key('Tab');
      expect(lines()).toStrictEqual(['']);
      expect(body()).not.toHaveTextContent('•');
      expect(body().children[0]).toHaveStyle({ fontFamily: 'Menlo' });
    } finally {
      modules.mockRestore();
    }
  });

  it('offers Insert and the writing tools in the body’s Slash Command Menu and runs the chosen one', async () => {
    expect.hasAssertions();
    const registration = account(connected(['alex@example.invalid']));
    const frame = async () => ({ x: 32, y: 34, width: 6, height: 22 });
    const host: TurboModule &
      Readonly<{
        addListener: typeof ignore;
        removeListeners: typeof ignore;
        guardClose: typeof ignore;
        forgetComposerTyping: typeof ignore;
        setComposerIndents: typeof ignore;
        composerCharacterFrame: typeof frame;
      }> = {
      addListener: ignore,
      removeListeners: ignore,
      guardClose: ignore,
      forgetComposerTyping: ignore,
      setComposerIndents: ignore,
      composerCharacterFrame: frame,
    };
    const modules = windowHostWith(host);
    const scrollTo = jest.spyOn(ScrollView.prototype, 'scrollTo');
    try {
      const storage = createSyntheticDrafts(() => 'synthetic-product-account');
      const { native, asked } = scriptedDraftAssistance();
      await render(
        <AssistanceContext value={native}>
          <App
            drafts={createDrafts(storage.native, registration)}
            registration={registration}
          />
        </AssistanceContext>,
      );
      await press('New Message');
      const body = () => screen.getByLabelText('Message body');
      const type = async (text: string) => {
        await fireEvent.changeText(body(), text);
        await fireEvent(body(), 'selectionChange', {
          nativeEvent: { selection: { start: text.length, end: text.length } },
        });
      };
      const typeEach = async (before: string, typed: string) => {
        for (let end = 1; end <= typed.length; end += 1) {
          await type(before + typed.slice(0, end));
        }
      };
      const key = async (name: string) => {
        await fireEvent(body(), 'keyDown', { nativeEvent: { key: name } });
      };
      const menu = () => screen.queryByLabelText('Slash commands');
      const shown = async () =>
        within(await screen.findByLabelText('Slash commands'));
      const rows = async (options: Readonly<{ selected?: boolean }> = {}) => {
        const open = await shown();
        return open
          .queryAllByRole('button', options)
          .map(({ props }) => props.accessibilityLabel);
      };
      const lines = () =>
        shownBody().map((spans) => spans.map(({ text }) => text).join(''));

      // Without authored text only Generate a Draft… follows Insert; each section has its heading.
      await typeEach('', '/');
      let listed = await rows();
      expect(listed.slice(8)).toStrictEqual([
        'Attach File…',
        'Insert Image…',
        'Generate a Draft…',
      ]);
      const open = await shown();
      expect(open.getByText('Insert')).toBeOnTheScreen();
      expect(open.getByLabelText('Assistance · On device')).toBeOnTheScreen();

      // With text the text tools follow in the format bar's groups, in a menu no taller than 420pt.
      await type('');
      await typeEach('', 'Hi\n/');
      listed = await rows();
      expect(listed.slice(8)).toStrictEqual([
        'Attach File…',
        'Insert Image…',
        'Generate a Draft…',
        'Rewrite',
        'Proofread',
        'Break into Paragraphs',
        'Expand Text',
        'Shorten Text',
        'Make More Friendly',
        'Make More Neutral',
      ]);
      const scroll = scrollOf(body());
      ok(scroll !== null);
      await fireEvent(body(), 'layout', {
        nativeEvent: { layout: { x: 0, y: 0, width: 500, height: 400 } },
      });
      await fireEvent(scroll, 'layout', {
        nativeEvent: { layout: { x: 0, y: 0, width: 500, height: 900 } },
      });
      expect(menu()).toHaveStyle({ height: 420 });
      // Down reaches the last row, which scrolls into view past the headings and separators.
      for (let row = 1; row < 18; row += 1) {
        await key('ArrowDown');
      }
      await expect(rows({ selected: true })).resolves.toStrictEqual([
        'Make More Neutral',
      ]);
      expect(scrollTo).toHaveBeenLastCalledWith({
        y: 8 * 28 + 2 * 28 + 8 * 28 + 2 * 22 + 23 + 5 * 9 - 408,
        animated: false,
      });

      // Typing filters every section; Return on Shorten Text removes the query and runs it on the
      // body as the format bar does, and one Undo restores the query as typed.
      await typeEach('Hi\n/', 'sho');
      await expect(rows()).resolves.toStrictEqual(['Shorten Text']);
      expect(asked).toHaveLength(0);
      await key('Enter');
      expect(menu()).toBeNull();
      expect(lines()).toStrictEqual(['Hi', '']);
      expect(parseJson(asked[0]!.input)).toStrictEqual({
        operation: 'shorten',
        authoredText: 'Hi\n',
      });
      await press('Cancel writing help');
      await press('Undo');
      expect(lines()).toStrictEqual(['Hi', '/sho']);

      // Generate a Draft… opens the format bar's prompt.
      await type('Hi');
      await typeEach('Hi', '\n/gen');
      await key('Tab');
      expect(lines()).toStrictEqual(['Hi', '']);
      await fireEvent.changeText(
        screen.getByLabelText('What to write'),
        'thank Maya',
      );
      await press('Generate a draft from this description');
      expect(parseJson(asked[1]!.input)).toStrictEqual({
        operation: 'generate',
        prompt: 'thank Maya',
      });
      await press('Cancel writing help');

      // Insert Image… removes the query and opens the same panel; the image goes where the / was.
      storage.addFile('file:///chart.png', 'chart');
      storage.pickNext('photos', [
        { uri: 'file:///chart.png', name: 'chart.png', type: 'image/png' },
      ]);
      await type('Hi');
      await typeEach('Hi', '\n/ins');
      await key('Enter');
      await screen.findByLabelText('Inline image chart.png');
      expect(lines()).toStrictEqual(['Hi', '\uFFFC']);
      await press('Undo');
      expect(lines()).toStrictEqual(['Hi', '']);
      await press('Undo');
      expect(lines()).toStrictEqual(['Hi', '/ins']);

      // It goes there though the selection moved while the panel opened, unless the text changed.
      const pick = jest.spyOn(storage.native, 'pickDraftFiles');
      const chart = {
        uri: 'file:///chart.png',
        name: 'chart.png',
        type: 'image/png',
      };
      const insertHeld = async () => {
        const held = deferred();
        pick.mockReturnValueOnce(held.promise);
        await type('Hi');
        await typeEach('Hi', '\n/ins');
        await key('Enter');
        return async () => {
          await act(async () => {
            held.resolve([chart]);
            await held.promise;
          });
        };
      };
      const chosen = await insertHeld();
      await fireEvent(body(), 'selectionChange', {
        nativeEvent: { selection: { start: 0, end: 3 } },
      });
      await chosen();
      await waitFor(() => {
        expect(lines()).toStrictEqual(['Hi', '\uFFFC']);
      });
      const discard = jest.spyOn(storage.native, 'discardPickedDraftFiles');
      const late = await insertHeld();
      await type('Hi\nMaya');
      await late();
      await waitFor(() => {
        expect(discard).toHaveBeenCalledWith([chart.uri]);
      });
      expect(lines()).toStrictEqual(['Hi', 'Maya']);

      // The Undo of a list leaves the same displayed text, but not the same body.
      discard.mockClear();
      await type('');
      await typeEach('', '1. ');
      const list = deferred();
      pick.mockReturnValueOnce(list.promise);
      await typeEach('1. ', '/ins');
      await key('Enter');
      for (let step = 0; step < 3; step += 1) {
        await press('Undo');
      }
      expect(lines()).toStrictEqual(['1. ']);
      await act(async () => {
        list.resolve([chart]);
        await list.promise;
      });
      await waitFor(() => {
        expect(discard).toHaveBeenCalledWith([chart.uri]);
      });
      expect(lines()).toStrictEqual(['1. ']);
      pick.mockRestore();

      // Attach File… attaches, and a click chooses it.
      storage.addFile('file:///plan.pdf', 'plan');
      storage.pickNext('files', [
        { uri: 'file:///plan.pdf', name: 'plan.pdf', type: 'application/pdf' },
      ]);
      await type('Hi');
      await typeEach('Hi', '\n/att');
      await press('Attach File…');
      await screen.findByLabelText('plan.pdf, 4 bytes');
      expect(lines()).toStrictEqual(['Hi', '']);
    } finally {
      scrollTo.mockRestore();
      modules.mockRestore();
    }
  });

  it('translates the whole body from the Slash Command Menu once a language is chosen', async () => {
    expect.hasAssertions();
    const registration = account(connected(['alex@example.invalid']));
    const frame = async () => ({ x: 32, y: 34, width: 6, height: 22 });
    const host: TurboModule &
      Readonly<{
        addListener: typeof ignore;
        removeListeners: typeof ignore;
        guardClose: typeof ignore;
        forgetComposerTyping: typeof ignore;
        setComposerIndents: typeof ignore;
        composerCharacterFrame: typeof frame;
      }> = {
      addListener: ignore,
      removeListeners: ignore,
      guardClose: ignore,
      forgetComposerTyping: ignore,
      setComposerIndents: ignore,
      composerCharacterFrame: frame,
    };
    const modules = windowHostWith(host);
    try {
      const storage = createSyntheticDrafts(() => 'synthetic-product-account');
      const asked: Array<
        Readonly<{ input: string; answer: ReturnType<typeof deferred> }>
      > = [];
      const translation: NativeTranslation = {
        translationLanguages: () =>
          Promise.resolve([
            { code: 'en', name: 'English' },
            { code: 'de', name: 'German' },
          ]),
        translate: (_request, input) => {
          const answer = deferred();
          asked.push({ input, answer });
          return answer.promise;
        },
        cancel: () => Promise.resolve(null),
      };
      await render(
        <TranslationContext value={translation}>
          <App
            drafts={createDrafts(storage.native, registration)}
            registration={registration}
          />
        </TranslationContext>,
      );
      await press('New Message');
      const body = () => screen.getByLabelText('Message body');
      const type = async (text: string) => {
        await fireEvent.changeText(body(), text);
        await fireEvent(body(), 'selectionChange', {
          nativeEvent: { selection: { start: text.length, end: text.length } },
        });
      };
      const typeEach = async (before: string, typed: string) => {
        await type(before);
        for (let end = 1; end <= typed.length; end += 1) {
          await type(before + typed.slice(0, end));
        }
      };
      const enter = async () => {
        await fireEvent(body(), 'keyDown', { nativeEvent: { key: 'Enter' } });
      };
      const row = () => screen.queryByRole('button', { name: 'Translate to…' });
      const lines = () =>
        shownBody().map((spans) => spans.map(({ text }) => text).join(''));

      // The row needs text besides the query that fits the limit without it.
      await typeEach('', '/');
      await screen.findByLabelText('Slash commands');
      expect(row()).toBeNull();
      await typeEach(`${'a'.repeat(translationInputLimit)}\n`, '/');
      await screen.findByLabelText('Slash commands');
      expect(row()).toBeNull();
      await typeEach(`${'a'.repeat(translationInputLimit - 1)}\n`, '/tra');
      await waitFor(() => {
        expect(row()).toBeOnTheScreen();
      });

      // Choosing it removes the query and opens the languages; closing them keeps the body.
      await typeEach('Hola\n', '/tra');
      await waitFor(() => {
        expect(row()).toBeOnTheScreen();
      });
      await enter();
      expect(lines()).toStrictEqual(['Hola', '']);
      await waitFor(() => {
        expect(menuItems().map(({ title }) => title)).toStrictEqual([
          'English',
          'German',
        ]);
      });
      await dismissMenu();
      expect(asked).toHaveLength(0);
      expect(lines()).toStrictEqual(['Hola', '']);
      expect(screen.queryByLabelText('Translation of your text')).toBeNull();
      await press('Undo');
      expect(lines()).toStrictEqual(['Hola', '/tra']);

      // A language translates the whole body, whose reviewed result replaces it as one Undo step.
      await typeEach('Hola\n', '/tra');
      await enter();
      await waitFor(() => menuItems());
      await chooseMenuItem('German');
      expect(asked.map(({ input }) => input)).toStrictEqual(['Hola\n']);
      asked[0]?.answer.resolve({ source: 'es', text: 'Hallo' });
      await screen.findByText('Hallo');
      expect(
        screen.getByLabelText('Translation of your text'),
      ).toBeOnTheScreen();
      expect(lines()).toStrictEqual(['Hola', '']);
      await press('Replace your text with this translation');
      expect(lines()).toStrictEqual(['Hallo', '']);
      await press('Undo');
      expect(lines()).toStrictEqual(['Hola', '']);

      // The format bar keeps translating only the selection.
      await fireEvent(body(), 'selectionChange', {
        nativeEvent: { selection: { start: 0, end: 2 } },
      });
      await writingTool('Translate To', 'German');
      expect(asked[1]?.input).toBe('Ho');
      expect(
        screen.getByLabelText('Translation of the selected text'),
      ).toBeOnTheScreen();
    } finally {
      modules.mockRestore();
    }
  });

  it('puts only the name for @ in written text and lists people already on the Draft with their role', async () => {
    expect.hasAssertions();
    const registration = account(connected(['alex@example.invalid']));
    const personal = createSyntheticGmail();
    personal.deliver({ from: 'Ana Kovač <ana@example.invalid>' });
    personal.deliver({ from: 'Tomáš Dvořák <tomas@example.invalid>' });
    appleContacts.granted = true;
    appleContacts.addresses = [
      { sender: 'Ana Kovač', address: 'ana@example.invalid', given: 'Ana' },
    ];
    let at = { x: 400, y: 0, width: 8, height: 16 };
    const host: TurboModule &
      Readonly<{
        addListener: typeof ignore;
        removeListeners: typeof ignore;
        guardClose: typeof ignore;
        forgetComposerTyping: typeof ignore;
        setComposerIndents: typeof ignore;
        composerCharacterFrame: () => Promise<
          Readonly<{ x: number; y: number; width: number; height: number }>
        >;
      }> = {
      addListener: ignore,
      removeListeners: ignore,
      guardClose: ignore,
      forgetComposerTyping: ignore,
      setComposerIndents: ignore,
      composerCharacterFrame: async () => at,
    };
    const modules = windowHostWith(host);
    const announce = jest.mocked(AccessibilityInfo.announceForAccessibility);
    try {
      const storage = createSyntheticDrafts(() => 'synthetic-product-account');
      await render(
        <App
          drafts={createDrafts(storage.native, registration)}
          registration={registration}
          mailboxes={createMailboxes(
            syntheticConnections({ [alex]: personal }),
            registration,
          )}
        />,
      );
      await press('New Message');
      const to = screen.getByLabelText('To');
      await fireEvent.changeText(to, 'tomas@example.invalid');
      await fireEvent(to, 'submitEditing');
      const tomas = () =>
        screen.queryAllByRole('button', { name: /^To: .*tomas@example/u });
      expect(tomas()).toHaveLength(1);
      const body = () => screen.getByLabelText('Message body');
      const type = async (text: string) => {
        await fireEvent.changeText(body(), text);
        await fireEvent(body(), 'selectionChange', {
          nativeEvent: { selection: { start: text.length, end: text.length } },
        });
      };
      const menu = () => screen.queryByLabelText('Recipient suggestions');
      const lines = () =>
        shownBody().map((spans) => spans.map(({ text }) => text).join(''));
      const written = 'Hi Tomáš,\nI’ll ask ';

      // After a space in written text, @ opens the suggestions; a person already on the Draft
      // shows their role. Near the body's trailing edge the menu stays inside the body, 8 pt
      // under the @'s line.
      await fireEvent(body(), 'layout', {
        nativeEvent: { layout: { x: 0, y: 0, width: 500, height: 300 } },
      });
      await type(written);
      await type(`${written}@`);
      await expect(
        screen.findByRole('button', {
          name: 'Tomáš Dvořák, tomas@example.invalid, in To',
        }),
      ).resolves.toBeOnTheScreen();
      expect(menu()).toHaveStyle({ left: 180, top: 24 });
      // A body width change reflows the text, so the menu follows the @ to its new place.
      at = { x: 100, y: 22, width: 8, height: 16 };
      await fireEvent(body(), 'layout', {
        nativeEvent: { layout: { x: 0, y: 0, width: 420, height: 300 } },
      });
      await waitFor(() => {
        expect(menu()).toHaveStyle({ left: 92, top: 46 });
      });
      expect(screen.getByText('To')).toBeOnTheScreen();
      expect(
        screen.getByRole('button', { name: 'Ana Kovač, ana@example.invalid' }),
      ).toBeOnTheScreen();

      // Choosing a new person replaces only the query with the given name and adds them to To.
      await type(`${written}@an`);
      await fireEvent(body(), 'keyDown', { nativeEvent: { key: 'Enter' } });
      expect(lines()).toStrictEqual(['Hi Tomáš,', 'I’ll ask Ana']);
      expect(
        screen.getByRole('button', {
          name: 'To: Ana Kovač <ana@example.invalid>',
        }),
      ).toBeOnTheScreen();
      expect(menu()).toBeNull();
      expect(announce).toHaveBeenLastCalledWith('Ana Kovač added to To');

      // One Undo restores the query and removes only that person; Redo reapplies both.
      await press('Undo');
      expect(lines()).toStrictEqual(['Hi Tomáš,', 'I’ll ask @an']);
      expect(
        screen.queryByRole('button', {
          name: 'To: Ana Kovač <ana@example.invalid>',
        }),
      ).toBeNull();
      expect(tomas()).toHaveLength(1);
      await press('Redo');
      expect(lines()).toStrictEqual(['Hi Tomáš,', 'I’ll ask Ana']);

      // Choosing a person already on the Draft inserts their name and keeps their role, once.
      const more = 'Hi Tomáš,\nI’ll ask Ana and ';
      await type(more);
      await type(`${more}@`);
      await type(`${more}@to`);
      await fireEvent.press(
        await screen.findByRole('button', {
          name: 'Tomáš Dvořák, tomas@example.invalid, in To',
        }),
      );
      expect(lines()).toStrictEqual([
        'Hi Tomáš,',
        'I’ll ask Ana and Tomáš Dvořák',
      ]);
      expect(tomas()).toHaveLength(1);
      expect(announce).toHaveBeenLastCalledWith('Inserted Tomáš Dvořák');

      // Typing @ over a selected word opens the suggestions too.
      const done = 'Hi Tomáš,\nI’ll ask Ana and Tomáš Dvořák';
      const ana = done.indexOf('Ana');
      await fireEvent(body(), 'selectionChange', {
        nativeEvent: { selection: { start: ana, end: ana + 3 } },
      });
      await fireEvent.changeText(
        body(),
        `${done.slice(0, ana)}@${done.slice(ana + 3)}`,
      );
      await fireEvent(body(), 'selectionChange', {
        nativeEvent: { selection: { start: ana + 1, end: ana + 1 } },
      });
      await expect(
        screen.findByRole('button', {
          name: 'Tomáš Dvořák, tomas@example.invalid, in To',
        }),
      ).resolves.toBeOnTheScreen();
    } finally {
      modules.mockRestore();
      Object.assign(appleContacts, { granted: false, addresses: [] });
    }
  });

  it('says when the body’s @ cannot search Contacts', async () => {
    expect.hasAssertions();
    const registration = account(connected(['alex@example.invalid']));
    const personal = createSyntheticGmail();
    personal.deliver({ from: 'Ana Kovač <ana@example.invalid>' });
    Object.assign(appleContacts, { granted: true, unreadable: true });
    const host: TurboModule &
      Readonly<{
        addListener: typeof ignore;
        removeListeners: typeof ignore;
        guardClose: typeof ignore;
        forgetComposerTyping: typeof ignore;
        setComposerIndents: typeof ignore;
        composerCharacterFrame: () => Promise<
          Readonly<{ x: number; y: number; width: number; height: number }>
        >;
      }> = {
      addListener: ignore,
      removeListeners: ignore,
      guardClose: ignore,
      forgetComposerTyping: ignore,
      setComposerIndents: ignore,
      composerCharacterFrame: async () => ({
        x: 0,
        y: 0,
        width: 8,
        height: 16,
      }),
    };
    const modules = windowHostWith(host);
    try {
      const storage = createSyntheticDrafts(() => 'synthetic-product-account');
      await render(
        <App
          drafts={createDrafts(storage.native, registration)}
          registration={registration}
          mailboxes={createMailboxes(
            syntheticConnections({ [alex]: personal }),
            registration,
          )}
        />,
      );
      await press('New Message');
      const body = screen.getByLabelText('Message body');
      const type = async (text: string) => {
        await fireEvent.changeText(body, text);
        await fireEvent(body, 'selectionChange', {
          nativeEvent: { selection: { start: text.length, end: text.length } },
        });
      };
      await type('@');
      await type('@an');
      const note =
        'Contacts couldn’t be searched. Showing people from recent mail.';
      await expect(screen.findByText(note)).resolves.toBeOnTheScreen();
      const announced = jest.mocked(
        AccessibilityInfo.announceForAccessibilityWithOptions,
      );
      expect(announced).toHaveBeenLastCalledWith(note, { queue: true });
      // Each status is heard once as it appears, not again beside the other.
      await type('@anz');
      await type('@an');
      expect(
        announced.mock.calls.filter(([words]) => words === note),
      ).toHaveLength(1);
      expect(announced).toHaveBeenLastCalledWith('No Matches', {
        queue: true,
      });
      expect(
        screen.getByRole('button', { name: 'Ana Kovač, ana@example.invalid' }),
      ).toBeOnTheScreen();

      // Contacts readable by the time the suggestions reopen are searched then.
      Object.assign(appleContacts, {
        unreadable: false,
        addresses: [
          { sender: 'Andrea Novak', address: 'andrea@northwind.invalid' },
        ],
      });
      await type('');
      await type('@');
      await type('@an');
      await expect(
        screen.findByRole('button', {
          name: 'Andrea Novak, andrea@northwind.invalid',
        }),
      ).resolves.toBeOnTheScreen();
      expect(screen.queryByText(note)).toBeNull();

      // A click chooses too.
      await fireEvent.press(
        screen.getByRole('button', {
          name: 'Andrea Novak, andrea@northwind.invalid',
        }),
      );
      expect(
        shownBody().map((spans) => spans.map(({ text }) => text).join('')),
      ).toStrictEqual(['Hi Andrea Novak,', '', '']);
      expect(
        screen.getByRole('button', {
          name: 'To: Andrea Novak <andrea@northwind.invalid>',
        }),
      ).toBeOnTheScreen();
    } finally {
      modules.mockRestore();
      Object.assign(appleContacts, {
        granted: false,
        unreadable: false,
        addresses: [],
      });
    }
  });

  it('undoes recipient corrections without erasing earlier typing', async () => {
    expect.hasAssertions();
    const registration = account(connected(['alex@example.invalid']));
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    await render(
      <App
        drafts={createDrafts(storage.native, registration)}
        registration={registration}
      />,
    );
    await press('New Message');
    const to = screen.getByLabelText('To');
    for (const text of [
      'm',
      'ma',
      'may',
      'maya',
      'maya@',
      'maya@e',
      'maya@ex',
      'maya@exa',
    ]) {
      await fireEvent.changeText(to, text);
      await fireEvent(to, 'selectionChange', {
        nativeEvent: { selection: { start: text.length, end: text.length } },
      });
    }
    // Moving the caret starts a new typing step, even within the same word.
    await fireEvent(to, 'selectionChange', {
      nativeEvent: { selection: { start: 1, end: 1 } },
    });
    await fireEvent.changeText(to, 'mXaya@exa');
    await fireEvent(to, 'selectionChange', {
      nativeEvent: { selection: { start: 2, end: 2 } },
    });
    await press('Undo');
    expect(to).toHaveProp('value', 'maya@exa');
    await press('Redo');
    expect(to).toHaveProp('value', 'mXaya@exa');
    // A deletion is a separate correction too.
    await fireEvent.changeText(to, 'mXaya@ex');
    await press('Undo');
    expect(to).toHaveProp('value', 'mXaya@exa');
    await press('Redo');
    expect(to).toHaveProp('value', 'mXaya@ex');
    await press('Close');
    expect(screen.getByLabelText('To')).toBeOnTheScreen();
    await fireEvent.changeText(to, '');
    await press('Close');
    expect(screen.queryByLabelText('To')).toBeNull();
    const reopened = createDrafts(storage.native, registration);
    await reopened.load();
    expect(draftsOf(reopened.getSnapshot())).toStrictEqual([]);
  });

  it('edits and removes a Draft link with the Link Editor, each as one Undo step', async () => {
    expect.hasAssertions();
    const registration = account(connected(['alex@example.invalid']));
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    const drafts = createDrafts(storage.native, registration);
    await drafts.load();
    const created = await drafts.create({
      id: alex,
      address: 'alex@example.invalid',
    });
    ok(created);
    const id: string = created;
    const draft = draftsOf(drafts.getSnapshot()).find((each) => each.id === id);
    ok(draft);
    const lease = 'https://docs.example.invalid/lease';
    // A table the composer does not show stays through every edit.
    const table = {
      kind: 'table',
      rows: [[{ blocks: [{ kind: 'paragraph', spans: [] }], header: true }]],
    } as const;
    await drafts.update(
      {
        ...draft,
        body: [
          {
            kind: 'paragraph',
            spans: [
              { text: 'Read ' },
              { text: 'the lease', marks: ['bold'], link: lease },
              { text: ' today' },
            ],
          },
          table,
        ],
      },
      draft,
    );
    await render(
      <App
        drafts={drafts}
        registration={registration}
        initialDraft={id}
      />,
    );
    const body = await screen.findByLabelText('Message body');
    // Linked text shows underlined.
    const bodyNow = () => shownBody()[0];
    const caret = async (at: number) => {
      await fireEvent(body, 'selectionChange', {
        nativeEvent: { selection: { start: at, end: at } },
      });
    };
    // Away from a link there is nothing to edit.
    await caret(2);
    expect(screen.getByRole('button', { name: 'Edit Link' })).toBeDisabled();
    await caret(8);
    await press('Edit Link');
    const text = screen.getByLabelText('Text');
    const destination = screen.getByLabelText('Link');
    expect(text).toHaveProp('value', 'the lease');
    expect(destination).toHaveProp('value', lease);
    // Only a destination a person may open can be applied.
    await fireEvent.changeText(destination, 'ftp://docs.example.invalid/lease');
    expect(screen.getByRole('button', { name: 'Apply' })).toBeDisabled();
    await fireEvent.changeText(destination, ` ${lease}-v3 `);
    // Pasted block separators and image placeholders cannot become a text span.
    for (const invalid of ['line\nbreak', 'image\uFFFCplaceholder']) {
      await fireEvent.changeText(text, invalid);
      expect(screen.getByRole('button', { name: 'Apply' })).toBeDisabled();
      await fireEvent(text, 'submitEditing');
      expect(bodyNow()?.[1]).toHaveProperty('text', 'the lease');
    }
    await fireEvent.changeText(text, 'revised lease');
    await press('Apply');
    expect(bodyNow()).toStrictEqual([
      { text: 'Read ' },
      { text: 'revised lease', marks: ['bold', 'underline'] },
      { text: ' today' },
    ]);
    await press('Undo');
    expect(bodyNow()?.[1]).toStrictEqual({
      text: 'the lease',
      marks: ['bold', 'underline'],
    });
    await press('Redo');
    expect(bodyNow()?.[1]).toHaveProperty('text', 'revised lease');

    // Reopening the editor shows the link as it is, and Return applies it.
    await caret(10);
    await press('Edit Link');
    expect(screen.getByLabelText('Text')).toHaveProp('value', 'revised lease');
    expect(screen.getByLabelText('Link')).toHaveProp('value', `${lease}-v3`);
    await fireEvent(screen.getByLabelText('Link'), 'submitEditing');
    expect(bodyNow()?.[1]).toHaveProperty('marks', ['bold', 'underline']);
    await press('Edit Link');
    await press('Remove Link');
    expect(bodyNow()).toStrictEqual([
      { text: 'Read ' },
      { text: 'revised lease', marks: ['bold'] },
      { text: ' today' },
    ]);
    expect(screen.getByRole('button', { name: 'Edit Link' })).toBeDisabled();
    await press('Undo');
    expect(bodyNow()?.[1]).toHaveProperty('marks', ['bold', 'underline']);
    await caret(10);
    expect(screen.getByRole('button', { name: 'Edit Link' })).toBeEnabled();
    await press('Redo');
    expect(bodyNow()?.[1]).toHaveProperty('marks', ['bold']);
    await saveAndClose();
    const reopened = createDrafts(storage.native, registration);
    await reopened.load();
    expect(
      draftsOf(reopened.getSnapshot()).find((each) => each.id === id)?.body,
    ).toStrictEqual([
      {
        kind: 'paragraph',
        spans: [
          { text: 'Read ' },
          { text: 'revised lease', marks: ['bold'] },
          { text: ' today' },
        ],
      },
      table,
    ]);
  });

  it.each([
    {
      appearance: 'light',
      colors: ['#941751', '#000000', '#ff0000', '#1f3864', '#c00000'],
    },
    // Dark lightens a color below 4.5:1 along its hue and shows near-black as the text color.
    {
      appearance: 'dark',
      colors: [
        '#bf7497',
        palette.dark.textPrimary,
        '#ff3333',
        '#7988a2',
        '#d96666',
      ],
    },
  ] as const)(
    "shows a Draft's stored alignment, fonts and colors in $appearance appearance without changing them",
    async ({ appearance, colors }) => {
      expect.hasAssertions();
      const scheme = jest
        .spyOn(
          jest.requireActual<{ useColorScheme: typeof useColorScheme }>(
            'react-native',
          ),
          'useColorScheme',
        )
        .mockReturnValue(appearance);
      try {
        const registration = account(connected(['alex@example.invalid']));
        const storage = createSyntheticDrafts(
          () => 'synthetic-product-account',
        );
        const drafts = createDrafts(storage.native, registration);
        await drafts.load();
        const created = await drafts.create({
          id: alex,
          address: 'alex@example.invalid',
        });
        ok(created);
        const id: string = created;
        const draft = draftsOf(drafts.getSnapshot()).find(
          (each) => each.id === id,
        );
        ok(draft);
        // Apple Mail, Gmail and Outlook formatting, with the colors the design adapts for Dark.
        const body: SemanticDocument = [
          {
            kind: 'quote',
            spans: [
              {
                text: 'Quoted ink',
                color: '#000000',
                font: 'Georgia',
                size: 18,
                marks: ['code', 'italic', 'strikethrough'],
                link: 'https://example.invalid',
              },
              { text: ' code', marks: ['code'] },
            ],
            align: 'justify',
          },
          {
            kind: 'paragraph',
            spans: [{ text: 'Housewarming', font: 'Georgia', size: 20 }],
            align: 'center',
          },
          {
            kind: 'paragraph',
            spans: [
              { text: 'Ring twice', color: '#941751' },
              { text: ' or ', color: '#000000' },
              { text: 'call', color: '#ff0000', marks: ['bold'] },
            ],
            align: 'center',
          },
          {
            kind: 'paragraph',
            spans: [
              { text: 'Keys', background: '#ffff00' },
              { text: ' Friday', color: '#1f3864', font: 'arial, sans-serif' },
              { text: ' now', color: '#c00000', font: '"Aptos", sans-serif' },
            ],
            align: 'right',
          },
        ];
        await drafts.update({ ...draft, body }, draft);
        await render(
          <App
            drafts={drafts}
            registration={registration}
            initialDraft={id}
          />,
        );
        const field = await screen.findByLabelText('Message body');
        const shown = shownFormatting(field);
        expect(shown.map(({ align }) => align)).toStrictEqual([
          'justify',
          'center',
          'center',
          'right',
        ]);
        // Explicit near-black must override the quote's secondary ink in Dark.
        expect(shown[0]?.spans[0]).toHaveProperty('color', colors[1]);
        expect(shown[0]?.spans[0]).toMatchObject({
          fontFamily: 'Georgia',
          fontSize: 18,
          lineHeight: 24,
          fontStyle: 'italic',
          textDecorationLine: 'underline line-through',
        });
        expect(shown[0]?.spans[1]).toHaveProperty('fontFamily', 'Menlo');
        expect(shown[1]?.spans[0]).toMatchObject({
          fontFamily: 'Georgia',
          fontSize: 20,
          lineHeight: 27,
        });
        expect(shown[2]?.spans.map(({ color }) => color)).toStrictEqual(
          colors.slice(0, 3),
        );
        expect(shown[2]?.spans[2]).toHaveProperty('fontWeight', '700');
        // A highlight keeps its background and Light ink; a missing font falls back by family.
        expect(shown[3]?.spans).toStrictEqual([
          { backgroundColor: '#ffff00', color: palette.light.textPrimary },
          { color: colors[3], fontFamily: 'arial' },
          { color: colors[4], fontFamily: 'Aptos' },
        ]);

        // Typing into a formatted run keeps the authored values, which the store keeps on Save.
        await fireEvent.changeText(
          field,
          'Quoted ink code\nHousewarming\nRing twice or call\nKeys Friday now!',
        );
        await saveAndClose();
        const reopened = createDrafts(storage.native, registration);
        await reopened.load();
        expect(
          draftsOf(reopened.getSnapshot()).find((each) => each.id === id)?.body,
        ).toStrictEqual([
          body[0],
          body[1],
          body[2],
          {
            kind: 'paragraph',
            spans: [
              { text: 'Keys', background: '#ffff00' },
              { text: ' Friday', color: '#1f3864', font: 'arial, sans-serif' },
              { text: ' now!', color: '#c00000', font: '"Aptos", sans-serif' },
            ],
            align: 'right',
          },
        ]);
      } finally {
        scheme.mockRestore();
      }
    },
  );

  it('adds a link to selected text with the Link Editor as one Undo step', async () => {
    expect.hasAssertions();
    const registration = account(connected(['alex@example.invalid']));
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    const drafts = createDrafts(storage.native, registration);
    await drafts.load();
    const created = await drafts.create({
      id: alex,
      address: 'alex@example.invalid',
    });
    ok(created);
    const id: string = created;
    const draft = draftsOf(drafts.getSnapshot()).find((each) => each.id === id);
    ok(draft);
    const lease = 'https://docs.example.invalid/lease';
    await drafts.update(
      {
        ...draft,
        body: [
          {
            kind: 'paragraph',
            spans: [
              { text: 'Read ' },
              { text: 'the lease', marks: ['bold'] },
              { text: ' today' },
            ],
          },
        ],
      },
      draft,
    );
    await render(
      <App
        drafts={drafts}
        registration={registration}
        initialDraft={id}
      />,
    );
    const body = await screen.findByLabelText('Message body');
    // Linked text shows underlined.
    const bodyNow = () => shownBody()[0];
    const select = async (start: number, end: number) => {
      await fireEvent(body, 'selectionChange', {
        nativeEvent: { selection: { start, end } },
      });
    };
    // A caret has no text to link.
    await select(8, 8);
    expect(screen.getByRole('button', { name: 'Edit Link' })).toBeDisabled();
    await select(5, 14);
    const focus = jest.spyOn(TextInput.prototype, 'focus');
    const highlight = jest.fn();
    const host: TurboModule &
      Readonly<{
        showComposerSelection: typeof highlight;
        forgetComposerTyping: typeof ignore;
      }> = { showComposerSelection: highlight, forgetComposerTyping: ignore };
    const modules = windowHostWith(host);
    await press('Add Link');
    // While its fields have focus, the body draws what it links as an inactive selection.
    expect(highlight.mock.calls).toStrictEqual([
      [
        body.props.testID,
        { start: 5, end: 14 },
        processColor(palette.light.accentSelectionSubtle),
      ],
    ]);
    // Its fields take focus from the body, which drops its selection; closing puts it back.
    await select(0, 0);
    // Escape in a field closes it without a change.
    await fireEvent(screen.getByLabelText('Link'), 'keyPress', {
      nativeEvent: { key: 'Escape' },
    });
    const popover = popoverOf(screen.getByLabelText('Link'))!;
    expect(popover).toHaveProp('shown', false);
    focus.mockClear();
    await fireEvent(popover, 'close');
    expect(highlight.mock.lastCall?.[1]).toStrictEqual({ start: 5, end: 5 });
    modules.mockRestore();
    expect(body).toHaveProp('selection', { start: 5, end: 14 });
    // oxlint-disable-next-line vitest/prefer-called-once -- Jest has no toHaveBeenCalledOnce matcher.
    expect(focus).toHaveBeenCalledTimes(1);
    // A click elsewhere closes it too, and leaves focus with that click.
    await press('Add Link');
    focus.mockClear();
    await fireEvent(popoverOf(screen.getByLabelText('Link'))!, 'close');
    expect(focus).not.toHaveBeenCalled();
    focus.mockRestore();
    await press('Add Link');
    const destination = screen.getByLabelText('Link');
    expect(screen.getByLabelText('Text')).toHaveProp('value', 'the lease');
    expect(destination).toHaveProp('value', '');
    expect(destination).toHaveProp('placeholder', 'https://example.com');
    // Fabric applies this on gaining the popover's window, rather than during layout.
    expect(destination).toHaveProp('autoFocus', true);
    expect(screen.queryByRole('button', { name: 'Remove Link' })).toBeNull();
    expect(screen.getByRole('button', { name: 'Apply' })).toBeDisabled();
    const reason = 'Enter a valid web, email or phone link.';
    // Leaving the empty Link keeps the starting hint.
    await fireEvent(destination, 'blur');
    expect(screen.queryByText(reason)).toBeNull();
    // Leaving Link with a destination that cannot be applied says why, and VoiceOver hears it.
    const announce = jest.mocked(AccessibilityInfo.announceForAccessibility);
    announce.mockClear();
    await fireEvent.changeText(destination, 'ftp://docs.example.invalid/lease');
    expect(screen.queryByText(reason)).toBeNull();
    await fireEvent(destination, 'blur');
    expect(screen.getByText(reason)).toBeOnTheScreen();
    expect(announce.mock.calls).toStrictEqual([[reason]]);
    expect(screen.getByRole('button', { name: 'Apply' })).toBeDisabled();
    expect(bodyNow()?.[1]).toHaveProperty('marks', ['bold']);
    await fireEvent.changeText(destination, lease);
    expect(
      screen.getByText(
        'Enter a web, email or phone link for the selected text.',
      ),
    ).toBeOnTheScreen();
    await press('Apply');
    expect(bodyNow()).toStrictEqual([
      { text: 'Read ' },
      { text: 'the lease', marks: ['bold', 'underline'] },
      { text: ' today' },
    ]);
    // The new link opens as one to edit.
    expect(screen.getByRole('button', { name: 'Edit Link' })).toBeEnabled();
    await press('Undo');
    expect(bodyNow()?.[1]).toStrictEqual({
      text: 'the lease',
      marks: ['bold'],
    });
    await press('Redo');
    expect(bodyNow()?.[1]).toHaveProperty('marks', ['bold', 'underline']);
    await saveAndClose();
    expect(
      draftsOf(drafts.getSnapshot()).find((each) => each.id === id)?.body[0],
    ).toHaveProperty(['spans', 1], {
      text: 'the lease',
      marks: ['bold'],
      link: lease,
    });
  });

  it('inserts a template of the Draft’s Profile at the caret as one Undo step', async () => {
    expect.hasAssertions();
    const lease = {
      id: 'lease',
      name: 'Lease confirmation',
      subject: 'Lease signing on Thursday',
      body: [
        {
          kind: 'paragraph',
          spans: [{ text: 'Thursday works', marks: ['bold'] }],
        },
      ],
    } as const;
    await composeWithTemplates(
      (draft) => ({
        ...draft,
        body: [{ kind: 'paragraph', spans: [{ text: 'Hi Tomáš, ' }] }],
      }),
      async (store) => {
        await store.save(defaultProfile, lease);
        await store.save(defaultProfile, {
          ...lease,
          id: 'address',
          name: 'Shipping address',
          subject: '',
        });
        await store.save('work', { ...lease, id: 'work', name: 'Work' });
      },
    );
    await fireEvent(screen.getByLabelText('Message body'), 'selectionChange', {
      nativeEvent: { selection: { start: 10, end: 10 } },
    });
    // Only the Draft's Profile's templates are offered, each with its subject.
    await press('Templates');
    expect(menuSections()).toStrictEqual([
      {
        items: [
          {
            id: 'heading',
            title: 'Insert Template',
            disabled: true,
            header: true,
          },
          {
            id: 'template-lease',
            title: 'Lease confirmation',
            subtitle: 'Subject: Lease signing on Thursday',
          },
          {
            id: 'template-address',
            title: 'Shipping address',
            subtitle: 'No subject · body only',
          },
        ],
      },
      { items: [{ id: 'save', title: 'New Template from This Message…' }] },
    ]);
    await chooseMenuItem('Lease confirmation');
    expect(shownBody()).toStrictEqual([
      [{ text: 'Hi Tomáš, ' }, { text: 'Thursday works', marks: ['bold'] }],
    ]);
    expect(screen.getByLabelText('Subject')).toHaveProp(
      'value',
      'Lease signing on Thursday',
    );
    // An authored subject stays.
    await press('Templates');
    await chooseMenuItem('Shipping address');
    expect(screen.getByLabelText('Subject')).toHaveProp(
      'value',
      'Lease signing on Thursday',
    );
    await press('Undo');
    await press('Undo');
    expect(shownBody()).toStrictEqual([[{ text: 'Hi Tomáš, ' }]]);
    expect(screen.getByLabelText('Subject')).toHaveProp('value', '');
  });

  it('says when the Draft’s Profile’s templates cannot be read and reads them on Try Again', async () => {
    expect.hasAssertions();
    const templates = await composeWithTemplates(
      (draft) => draft,
      async (store) => {
        await store.save(defaultProfile, {
          id: 'lease',
          name: 'Lease confirmation',
          subject: '',
          body: [{ kind: 'paragraph', spans: [{ text: 'Thursday works' }] }],
        });
      },
    );
    const unavailable = [
      {
        items: [
          {
            id: 'heading',
            title: 'Templates unavailable',
            disabled: true,
            header: true,
          },
          { id: 'tryAgain', title: 'Try Again' },
        ],
      },
      { items: [{ id: 'save', title: 'New Template from This Message…' }] },
    ];
    const listed = [
      {
        items: [
          {
            id: 'heading',
            title: 'Insert Template',
            disabled: true,
            header: true,
          },
          {
            id: 'template-lease',
            title: 'Lease confirmation',
            subtitle: 'No subject · body only',
          },
        ],
      },
      { items: [{ id: 'save', title: 'New Template from This Message…' }] },
    ];
    // Reads settle before the menu opens again; it shows what it had when it opened.
    const settled = async (profile = defaultProfile) => {
      await act(async () => {
        await templates.store.templates(profile);
      });
    };
    const moveTo = async (profile: string) => {
      await act(async () => {
        templates.registration.change({
          ...connected(['alex@example.invalid']),
          mailboxes: JSON.stringify([
            {
              id: alex,
              address: 'alex@example.invalid',
              state: 'connected',
              profile,
            },
          ]),
        });
      });
      await settled(profile);
    };
    // A Profile whose read fails is never shown as empty, and one read before keeps its list.
    templates.state.unreadable = true;
    await moveTo('work');
    await press('Templates');
    expect(menuSections()).toStrictEqual(unavailable);
    await dismissMenu();
    await moveTo(defaultProfile);
    await press('Templates');
    expect(menuSections()).toStrictEqual(listed);
    await dismissMenu();
    // A composer whose first read fails offers Try Again until a read succeeds.
    await templates.reopen();
    await press('Templates');
    expect(menuSections()).toStrictEqual(unavailable);
    await chooseMenuItem('Try Again');
    await settled();
    await press('Templates');
    expect(menuSections()).toStrictEqual(unavailable);
    templates.state.unreadable = false;
    await chooseMenuItem('Try Again');
    await settled();
    await press('Templates');
    expect(menuSections()).toStrictEqual(listed);
  });

  it('saves a Draft as a new template and stores nothing it refuses', async () => {
    expect.hasAssertions();
    const body = [
      { kind: 'paragraph', spans: [{ text: 'Rent is due', marks: ['bold'] }] },
    ] as const;
    const templates = await composeWithTemplates((draft) => ({
      ...draft,
      subject: 'Rent reminder',
      to: [{ address: 'tomas@example.invalid' }],
      body,
    }));

    // A blank name and a write storage refuses store nothing.
    await saveAsTemplate('  ');
    await templateNotSaved('Give the template a name, then try again.');
    templates.state.refusing = true;
    await saveAsTemplate('Rent');
    await templateNotSaved(
      'Your message is unchanged. Choose New Template from This Message… to try again.',
    );
    await expect(
      templates.store.templates(defaultProfile),
    ).resolves.toStrictEqual([]);

    templates.state.refusing = false;
    await saveAsTemplate(' Rent ');
    await waitFor(async () => {
      await expect(
        templates.store.templates(defaultProfile),
      ).resolves.toStrictEqual([
        {
          id: expect.any(String),
          profile: defaultProfile,
          name: 'Rent',
          subject: 'Rent reminder',
          body,
          pending: true,
        },
      ]);
    });
    await press('Templates');
    expect(menuItems()).toContainEqual({
      id: expect.stringMatching(/^template-/u),
      title: 'Rent',
      subtitle: 'Subject: Rent reminder',
    });
    await dismissMenu();
    // The Draft itself is unchanged.
    expect(shownBody()).toStrictEqual([
      [{ text: 'Rent is due', marks: ['bold'] }],
    ]);
  });

  it('refuses to save a Draft with an Inline Image as a template', async () => {
    expect.hasAssertions();
    const templates = await composeWithTemplates((draft) => ({
      ...draft,
      body: [
        {
          kind: 'paragraph',
          spans: [
            { text: 'See ' },
            {
              text: imageCharacter,
              image: {
                id: 'photo',
                name: 'photo.png',
                type: 'image/png',
                state: 'cancelled',
              },
            },
          ],
        },
      ],
    }));
    await press('Templates');
    await chooseMenuItem('New Template from This Message…');
    await templateNotSaved(
      'Templates can’t hold inline images. Remove them from the message, then try again.',
    );
    await expect(
      templates.store.templates(defaultProfile),
    ).resolves.toStrictEqual([]);
  });

  it('refuses to save a Draft with a table as a template', async () => {
    expect.hasAssertions();
    const templates = await composeWithTemplates((draft) => ({
      ...draft,
      body: [
        { kind: 'paragraph', spans: [{ text: 'Rota' }] },
        {
          kind: 'table',
          rows: [
            [{ blocks: [{ kind: 'paragraph', spans: [{ text: 'Monday' }] }] }],
          ],
        },
      ],
    }));
    await press('Templates');
    await chooseMenuItem('New Template from This Message…');
    await templateNotSaved(
      'Templates can’t hold tables yet, and this message has one.',
    );
    await expect(
      templates.store.templates(defaultProfile),
    ).resolves.toStrictEqual([]);
  });

  it('shows a Send Reminder another device set, changed or removed once a pull finishes', async () => {
    expect.hasAssertions();
    // Noon in Prague on a Monday.
    const clock = jest
      .spyOn(Date, 'now')
      .mockReturnValue(Date.UTC(2026, 9, 12, 10));
    try {
      const cloud = syntheticSendReminderSync(createSyntheticProductSync());
      const { reminders, id } = await composeWithTemplates(
        (draft) => ({ ...draft, subject: 'Keys for the flat' }),
        undefined,
        cloud,
      );
      const other = reminderStorage(
        account(connected(['alex@example.invalid'])),
        cloud,
      ).store;
      const remindOther = async (dueAt: number) => {
        await other.remind(defaultProfile, {
          draft: id,
          dueAt,
          timeZone: 'Europe/Prague',
        });
        await other.synchronize();
      };
      const pulled = async () => {
        await act(async () => {
          await reminders.store.synchronize();
        });
      };

      // Tomorrow at 9:00, then today at 18:00, in Prague.
      await remindOther(Date.UTC(2026, 9, 13, 7));
      expect(screen.queryByText(/^Reminder for /u)).toBeNull();
      await pulled();
      await screen.findByText(/^Reminder for tomorrow, .+ \(Prague\)$/u);
      await remindOther(Date.UTC(2026, 9, 12, 16));
      await pulled();
      await screen.findByText(/^Reminder for today, .+ \(Prague\)$/u);
      await other.cancel(defaultProfile, id);
      await other.synchronize();
      await pulled();
      await waitFor(() => {
        expect(screen.queryByText(/^Reminder for /u)).toBeNull();
      });
    } finally {
      clock.mockRestore();
    }
  });

  it('sets, changes and removes a Draft’s Send Reminder from the Send menu without sending it', async () => {
    expect.hasAssertions();
    // Noon on a Monday, so the menu offers every time.
    const noon = new Date(2026, 9, 12, 12);
    const clock = jest.spyOn(Date, 'now').mockReturnValue(noon.getTime());
    try {
      const { timeZone } = Intl.DateTimeFormat().resolvedOptions();
      const tomorrow = reminderTimes(Date.now(), timeZone).find(
        ({ time }) => time === 'tomorrowMorning',
      );
      ok(tomorrow);
      const composed = await composeWithTemplates((draft) => ({
        ...draft,
        subject: 'Keys for the flat',
      }));
      const { reminders, drafts, id } = composed;
      const stored = () => reminders.store.reminders(defaultProfile);
      const banner = new RegExp(
        `^Reminder for tomorrow, .+ \\(${reminderCity(timeZone)}\\)$`,
        'u',
      );

      // Remind Me to Send… opens the reminder menu from Send: its times, then the note.
      await remindFromSendMenu();
      expect(menuSections()).toMatchObject([
        {
          items: [
            { title: 'This Evening' },
            // The time trails the title on its line.
            {
              title: 'Tomorrow Morning',
              detail: expect.stringMatching(/8:00/u),
            },
            { title: 'This Weekend' },
            { title: 'Next Week' },
            { title: 'Choose Date and Time…' },
          ],
        },
        {
          items: [
            {
              title:
                'One of your devices will remind you to finish this Draft. It won’t send it.',
              disabled: true,
            },
          ],
        },
      ]);
      // A reminder that storage refuses is reported and stores nothing.
      reminders.state.refusing = true;
      await chooseMenuItem('Tomorrow Morning');
      await screen.findByText(
        'The new reminder wasn’t saved on this device. Choose Remind Me to Send to try again.',
      );
      await expect(stored()).resolves.toStrictEqual([]);

      // Choosing a time saves the Draft and stores its reminder; the composer stays open.
      reminders.state.refusing = false;
      await remindFromSendMenu();
      await chooseMenuItem('Tomorrow Morning');
      await screen.findByText(banner);
      expect(
        screen.queryByText(
          'The new reminder wasn’t saved on this device. Choose Remind Me to Send to try again.',
        ),
      ).toBeNull();
      await expect(stored()).resolves.toStrictEqual([
        { draft: id, profile: defaultProfile, dueAt: tomorrow.dueAt, timeZone },
      ]);
      await savedQuietly(drafts);
      expect(draftsOf(drafts.getSnapshot())).toMatchObject([
        { id, subject: 'Keys for the flat' },
      ]);
      expect(screen.getByLabelText('Message body')).toBeOnTheScreen();

      // Change opens the reminder menu again; reopening the Draft shows its reminder.
      await press('Change');
      expect(menuItems().map(({ title }) => title)).toContain(
        'Tomorrow Morning',
      );
      await dismissMenu();
      await screen.unmount();
      await composed.reopen();
      await screen.findByText(banner);

      // Remove Reminder removes it once storage accepts the write.
      reminders.state.refusing = true;
      await press('Remove Reminder');
      await screen.findByText(
        'The reminder is still set. The change wasn’t saved on this device. Choose Remove Reminder to try again.',
      );
      await expect(stored()).resolves.toHaveLength(1);
      reminders.state.refusing = false;
      await press('Remove Reminder');
      await waitFor(() => {
        expect(screen.queryByText(banner)).toBeNull();
      });
      await expect(stored()).resolves.toStrictEqual([]);

      // Discarding the Draft removes the reminder set on it.
      await remindFromSendMenu();
      await chooseMenuItem('Tomorrow Morning');
      await screen.findByText(banner);
      await press('Compose actions');
      await chooseMenuItem('Discard');
      await press('Discard Draft');
      await waitFor(async () => {
        await expect(stored()).resolves.toStrictEqual([]);
      });
      expect(draftsOf(drafts.getSnapshot())).toHaveLength(0);
    } finally {
      clock.mockRestore();
    }
  });

  it('sets a Send Reminder at the date and time chosen in Choose Date and Time…', async () => {
    expect.hasAssertions();
    const noon = new Date();
    noon.setHours(12, 0, 0, 0);
    const clock = jest.spyOn(Date, 'now').mockReturnValue(noon.getTime());
    try {
      const { timeZone } = Intl.DateTimeFormat().resolvedOptions();
      const tomorrow = reminderTimes(Date.now(), timeZone).find(
        ({ time }) => time === 'tomorrowMorning',
      );
      ok(tomorrow);
      const { reminders, id } = await composeWithTemplates((draft) => ({
        ...draft,
        subject: 'Keys for the flat',
      }));
      const stored = () => reminders.store.reminders(defaultProfile);
      const passed = 'That time has passed. Choose a later time.';
      // AppKit's calendar, then its time field, in the open popover.
      const pickers = () => {
        const popover = popoverOf(screen.getByText('Remind Me to Send'));
        ok(popover);
        const [calendar, time] = popover.queryAll(
          (node) => node.type === 'UnwiredDatePicker',
        );
        ok(calendar);
        ok(time);
        return { calendar, time };
      };
      const choose = async (value: number) => {
        await fireEvent(pickers().time, 'change', { nativeEvent: { value } });
      };
      const setReminder = () =>
        screen.getByRole('button', { name: 'Set Reminder' });
      const closePopover = async () => {
        const popover = popoverOf(screen.getByText('Remind Me to Send'));
        ok(popover);
        expect(popover).toHaveProp('shown', false);
        await fireEvent(popover, 'close');
        expect(screen.queryByText('Remind Me to Send')).toBeNull();
      };

      // It opens from the reminder menu at tomorrow's Tomorrow Morning time, days before today
      // dimmed, with the Mac's time zone named.
      await remindFromSendMenu();
      await chooseMenuItem('Choose Date and Time…');
      expect(pickers().calendar).toHaveProp('value', tomorrow.dueAt);
      expect(pickers().calendar).toHaveProp('minimum', noon.getTime());
      expect(pickers().calendar).toHaveProp('timeZone', timeZone);
      expect(pickers().time).toHaveProp('value', tomorrow.dueAt);
      expect(pickers().time).toHaveProp('minimum', noon.getTime());
      const city = reminderCity(timeZone);
      expect(
        screen.getByText(new RegExp(`^Times in .+ \\(${city}\\)$`, 'u')),
      ).toBeOnTheScreen();

      // A time that has passed says so, also to VoiceOver, and dims Set Reminder.
      await choose(noon.getTime() - 3_600_000);
      expect(screen.getByRole('alert', { name: passed })).toBeOnTheScreen();
      expect(pickers().time).toHaveProp('hint', passed);
      expect(setReminder()).toBeDisabled();

      // A later time sets the reminder with the Mac's time zone and closes the popover.
      const chosen = tomorrow.dueAt + 90 * 60_000;
      await choose(chosen);
      expect(screen.queryByText(passed)).toBeNull();
      await press('Set Reminder');
      await waitFor(async () => {
        await expect(stored()).resolves.toStrictEqual([
          { draft: id, profile: defaultProfile, dueAt: chosen, timeZone },
        ]);
      });
      await screen.findByText(/^Reminder for tomorrow, .+$/u);
      await closePopover();

      // From Change it starts at the stored reminder, and Cancel keeps it.
      await press('Change');
      await chooseMenuItem('Choose Date and Time…');
      expect(pickers().time).toHaveProp('value', chosen);
      await choose(chosen + 3_600_000);
      await press('Cancel');
      await closePopover();
      await expect(stored()).resolves.toMatchObject([{ dueAt: chosen }]);

      // Set Reminder checks again when pressed: a time that passed while the popover was open
      // sets nothing and says so.
      await press('Change');
      await chooseMenuItem('Choose Date and Time…');
      await choose(noon.getTime() + 60_000);
      expect(screen.queryByText(passed)).toBeNull();
      clock.mockReturnValue(noon.getTime() + 61_000);
      await press('Set Reminder');
      expect(screen.getByRole('alert', { name: passed })).toBeOnTheScreen();
      expect(setReminder()).toBeDisabled();
      await expect(stored()).resolves.toMatchObject([{ dueAt: chosen }]);
    } finally {
      clock.mockRestore();
    }
  });

  it('removes the reminder another window set when the Draft is discarded or closed empty', async () => {
    expect.hasAssertions();
    const { timeZone } = Intl.DateTimeFormat().resolvedOptions();
    const reminded = { dueAt: Date.now() + 3_600_000, timeZone };
    const subject = await composeWithTemplates((draft) => ({
      ...draft,
      subject: 'Keys for the flat',
    }));
    const stored = () => subject.reminders.store.reminders(defaultProfile);

    // Another window sets the reminder after this composer read its own.
    await subject.reminders.store.remind(defaultProfile, {
      draft: subject.id,
      ...reminded,
    });
    await press('Compose actions');
    await chooseMenuItem('Discard');
    await press('Discard Draft');
    await waitFor(async () => {
      await expect(stored()).resolves.toStrictEqual([]);
    });
    expect(draftsOf(subject.drafts.getSnapshot())).toHaveLength(0);
    await screen.unmount();

    // An empty Draft that Close removes loses its reminder too.
    const empty = await composeWithTemplates((draft) => draft);
    await empty.reminders.store.remind(defaultProfile, {
      draft: empty.id,
      ...reminded,
    });
    await press('Close');
    await waitFor(async () => {
      await expect(
        empty.reminders.store.reminders(defaultProfile),
      ).resolves.toStrictEqual([]);
    });
    expect(draftsOf(empty.drafts.getSnapshot())).toHaveLength(0);
  });

  it('ignores Remove Reminder while a reminder change is pending', async () => {
    expect.hasAssertions();
    const subject = await composeWithTemplates((draft) => ({
      ...draft,
      subject: 'Keys for the flat',
    }));
    const stored = () => subject.reminders.store.reminders(defaultProfile);
    await remindFromSendMenu();
    await chooseMenuItem('Tomorrow Morning');
    await screen.findByText(/^Reminder for /u);
    // Storage holds the save that Change makes before it stores the new time.
    await fireEvent.changeText(screen.getByLabelText('Subject'), 'Keys');
    subject.storage.hold();
    await press('Change');
    await chooseMenuItem('Tomorrow Morning');
    await press('Remove Reminder');
    await expect(stored()).resolves.toHaveLength(1);
    await act(async () => {
      subject.storage.release();
    });
    await waitFor(async () => {
      await expect(stored()).resolves.toHaveLength(1);
    });
    expect(screen.getByText(/^Reminder for /u)).toBeOnTheScreen();
  });

  it('keeps the reminder of newer content another window saved when a stale editor discards or closes empty', async () => {
    expect.hasAssertions();
    const { timeZone } = Intl.DateTimeFormat().resolvedOptions();
    const reminded = { dueAt: Date.now() + 3_600_000, timeZone };
    // Another window saves newer content and sets its reminder while this editor shows the old one.
    const savedElsewhere = async (
      subject: Awaited<ReturnType<typeof composeWithTemplates>>,
    ) => {
      const [shown] = draftsOf(subject.drafts.getSnapshot());
      ok(shown);
      await act(async () => {
        await subject.drafts.update({ ...shown, subject: 'Newer' }, shown);
        await subject.reminders.store.remind(defaultProfile, {
          draft: subject.id,
          ...reminded,
        });
      });
    };

    const discarding = await composeWithTemplates((draft) => ({
      ...draft,
      subject: 'Keys for the flat',
    }));
    await savedElsewhere(discarding);
    await press('Compose actions');
    await chooseMenuItem('Discard');
    await press('Discard Draft');
    await waitFor(() => {
      expect(screen.queryByLabelText('Message body')).toBeNull();
    });
    expect(draftsOf(discarding.drafts.getSnapshot())).toMatchObject([
      { subject: 'Newer' },
    ]);
    await expect(
      discarding.reminders.store.reminders(defaultProfile),
    ).resolves.toMatchObject([{ draft: discarding.id }]);
    await screen.unmount();

    const closing = await composeWithTemplates((draft) => draft);
    await savedElsewhere(closing);
    await press('Close');
    expect(draftsOf(closing.drafts.getSnapshot())).toMatchObject([
      { subject: 'Newer' },
    ]);
    await expect(
      closing.reminders.store.reminders(defaultProfile),
    ).resolves.toMatchObject([{ draft: closing.id }]);
  });

  it('stops offering the original’s reminder once a stale editor moves to its conflicting copy', async () => {
    expect.hasAssertions();
    const { timeZone } = Intl.DateTimeFormat().resolvedOptions();
    const subject = await composeWithTemplates((draft) => ({
      ...draft,
      subject: 'Keys for the flat',
    }));
    await subject.reminders.store.remind(defaultProfile, {
      draft: subject.id,
      dueAt: Date.now() + 3_600_000,
      timeZone,
    });
    await screen.unmount();
    await subject.reopen();
    expect(screen.getByText(/^Reminder for /u)).toBeOnTheScreen();
    // The conflicting copy's own reminder cannot be read.
    const reading = jest
      .spyOn(subject.reminders.store, 'reminders')
      .mockResolvedValue(undefined);
    const [shown] = draftsOf(subject.drafts.getSnapshot());
    ok(shown);
    await act(async () => {
      await subject.drafts.update({ ...shown, subject: 'Other window' }, shown);
    });
    await fireEvent.changeText(screen.getByLabelText('Subject'), 'This window');
    // While storage refuses the save, the editor stays open on its conflicting copy.
    subject.storage.setLocked(true);
    await saveAndClose();
    expect(screen.getByLabelText('Subject')).toHaveProp('value', 'This window');
    expect(screen.queryByText(/^Reminder for /u)).toBeNull();
    reading.mockRestore();
  });

  it('removes the discarded Draft’s reminder when storage refuses the write after its removal', async () => {
    expect.hasAssertions();
    const { timeZone } = Intl.DateTimeFormat().resolvedOptions();
    const subject = await composeWithTemplates((draft) => ({
      ...draft,
      subject: 'Keys for the flat',
    }));
    await subject.reminders.store.remind(defaultProfile, {
      draft: subject.id,
      dueAt: Date.now() + 3_600_000,
      timeZone,
    });
    const [shown] = draftsOf(subject.drafts.getSnapshot());
    ok(shown);
    // Storage stores the removal, then refuses every later write.
    const { native } = subject.storage;
    const commit = native.commitDrafts;
    const committing = jest
      .spyOn(native, 'commitDrafts')
      .mockImplementation(async (...args) => {
        const committed = await commit(...args);
        subject.storage.setLocked(true);
        return committed;
      });
    subject.storage.hold();
    await press('Compose actions');
    await chooseMenuItem('Discard');
    await press('Discard Draft');
    // An edit made meanwhile is kept as a copy, which the refused write cannot store.
    await act(async () => {
      void subject.drafts.update(
        { ...shown, subject: 'Edited meanwhile' },
        shown,
      );
      subject.storage.release();
    });
    await waitFor(() => {
      expect(subject.drafts.getSnapshot()).toMatchObject({ save: 'locked' });
    });
    expect(draftsOf(subject.drafts.getSnapshot())).toMatchObject([
      { subject: 'Edited meanwhile', conflict: true },
    ]);
    await expect(
      subject.reminders.store.reminders(defaultProfile),
    ).resolves.toStrictEqual([]);
    committing.mockRestore();
  });

  it('removes the discarded Draft’s reminder when an edit made meanwhile moves the editor to a conflicting copy', async () => {
    expect.hasAssertions();
    const { timeZone } = Intl.DateTimeFormat().resolvedOptions();
    const subject = await composeWithTemplates((draft) => ({
      ...draft,
      subject: 'Keys for the flat',
    }));
    await subject.reminders.store.remind(defaultProfile, {
      draft: subject.id,
      dueAt: Date.now() + 3_600_000,
      timeZone,
    });
    const [shown] = draftsOf(subject.drafts.getSnapshot());
    ok(shown);
    subject.storage.hold();
    await press('Compose actions');
    await chooseMenuItem('Discard');
    await press('Discard Draft');
    // Another window edits the Draft while its deletion is stored, which keeps the edit as a copy.
    await act(async () => {
      void subject.drafts.update(
        { ...shown, subject: 'Edited meanwhile' },
        shown,
      );
      subject.storage.release();
    });
    await waitFor(() => {
      expect(screen.queryByLabelText('Message body')).toBeNull();
    });
    expect(draftsOf(subject.drafts.getSnapshot())).toMatchObject([
      { subject: 'Edited meanwhile', conflict: true },
    ]);
    await expect(
      subject.reminders.store.reminders(defaultProfile),
    ).resolves.toStrictEqual([]);
  });

  it('keeps a stale editor on its own conflicting copy', async () => {
    expect.hasAssertions();
    const registration = account(connected(['alex@example.invalid']));
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    const drafts = createDrafts(storage.native, registration);
    await drafts.load();
    const created = await drafts.create({
      id: alex,
      address: 'alex@example.invalid',
    });
    ok(created);
    const id: string = created;
    const editor = (name: string) => (
      <View testID={name}>
        <App
          drafts={drafts}
          registration={registration}
          initialDraft={id}
        />
      </View>
    );
    await render(
      <>
        {editor('first')}
        {editor('second')}
      </>,
    );
    const first = within(screen.getByTestId('first'));
    const second = within(screen.getByTestId('second'));
    const answerIn = async (title: 'Save' | 'Don’t Save') => {
      await act(async () => {
        chooseSheetButton(title);
      });
    };
    await fireEvent.changeText(first.getByLabelText('Subject'), 'First window');
    const staleSubject = second.getByLabelText('Subject');
    await act(() => {
      staleSubject.props.onChangeText('Second');
      staleSubject.props.onChangeText('Second window');
    });
    // Each editor keeps its edits to itself until Save.
    expect(draftsOf(drafts.getSnapshot())).toMatchObject([{ subject: '' }]);
    await act(async () => {
      await fireEvent.press(first.getByRole('button', { name: 'Close' }));
    });
    await answerIn('Save');
    expect(first.queryByLabelText('Subject')).toBeNull();
    // Saving the stale editor stores its version as a conflicting copy. While storage refuses
    // the save, the editor stays open on that copy with its own history.
    storage.setLocked(true);
    await act(async () => {
      await fireEvent.press(second.getByRole('button', { name: 'Close' }));
    });
    await answerIn('Save');
    const copy = second.getByRole('button', {
      name: /^Conflicting Draft\. Second window\./u,
    });
    expect(copy).toHaveProp('accessibilityState', { selected: true });
    expect(
      second.getByText(
        'This Draft could not be saved, so it stays open. Try again, or discard it.',
      ),
    ).toBeOnTheScreen();
    storage.setLocked(false);
    await fireEvent.press(second.getByRole('button', { name: 'Undo' }));
    expect(second.getByLabelText('Subject')).toHaveProp('value', 'Second');
    await fireEvent.press(second.getByRole('button', { name: 'Undo' }));
    expect(second.getByLabelText('Subject')).toHaveProp('value', '');
    await fireEvent.press(second.getByRole('button', { name: 'Redo' }));
    await fireEvent.press(second.getByRole('button', { name: 'Redo' }));
    expect(second.getByLabelText('Subject')).toHaveProp(
      'value',
      'Second window',
    );
    // Discarding in the stale window deletes only its own version.
    await act(async () => {
      await fireEvent.press(
        second.getByRole('button', { name: 'Compose actions' }),
      );
    });
    await chooseMenuItem('Discard');
    await act(async () => {
      await fireEvent.press(
        second.getByRole('button', { name: 'Discard Draft' }),
      );
    });
    expect(
      draftsOf(drafts.getSnapshot()).map(({ id: each, subject }) => [
        each,
        subject,
      ]),
    ).toStrictEqual([[id, 'First window']]);
  });

  it('closes an untouched Draft at once while another window cannot save', async () => {
    expect.hasAssertions();
    const registration = account(connected(['alex@example.invalid']));
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    const drafts = createDrafts(storage.native, registration);
    await drafts.load();
    const created = await drafts.create({
      id: alex,
      address: 'alex@example.invalid',
    });
    ok(created);
    const [opened] = draftsOf(drafts.getSnapshot());
    ok(opened);
    await drafts.update({ ...opened, subject: 'Opened' }, opened);
    await drafts.save();
    const editor = (name: string) => (
      <View testID={name}>
        <App
          drafts={drafts}
          registration={registration}
          initialDraft={created}
        />
      </View>
    );
    await render(
      <>
        {editor('first')}
        {editor('second')}
      </>,
    );
    const first = within(screen.getByTestId('first'));
    const second = within(screen.getByTestId('second'));
    await fireEvent.changeText(first.getByLabelText('Subject'), 'Unsaved');
    storage.setLocked(true);
    await act(async () => {
      await fireEvent.press(first.getByRole('button', { name: 'Close' }));
    });
    await answer('Save');
    expect(
      first.getByText(
        'This Draft could not be saved, so it stays open. Try again, or discard it.',
      ),
    ).toBeOnTheScreen();
    // The other window changed nothing, so its Close neither asks nor offers to delete.
    await act(async () => {
      await fireEvent.press(second.getByRole('button', { name: 'Close' }));
    });
    expect(sheetShown()).toBeUndefined();
    expect(second.queryByLabelText('Subject')).toBeNull();
    expect(first.getByLabelText('Subject')).toHaveProp('value', 'Unsaved');
  });

  it('removes a recovery record left to another window once that window closes unchanged', async () => {
    expect.hasAssertions();
    const registration = account(connected(['alex@example.invalid']));
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    const drafts = createDrafts(storage.native, registration);
    await drafts.load();
    const created = await drafts.create({
      id: alex,
      address: 'alex@example.invalid',
    });
    ok(created);
    const [opened] = draftsOf(drafts.getSnapshot());
    ok(opened);
    await drafts.update({ ...opened, subject: 'Opened' }, opened);
    await drafts.save();
    const listeners = jest.mocked(AppState.addEventListener).mock.calls.length;
    const editor = (name: string) => (
      <View testID={name}>
        <App
          drafts={drafts}
          registration={registration}
          initialDraft={created}
        />
      </View>
    );
    await render(
      <>
        {editor('first')}
        {editor('second')}
      </>,
    );
    const first = within(screen.getByTestId('first'));
    const second = within(screen.getByTestId('second'));
    await fireEvent.changeText(first.getByLabelText('Subject'), 'Unwanted');
    await act(async () => {
      for (const [, listener] of jest
        .mocked(AppState.addEventListener)
        .mock.calls.slice(listeners)) {
        listener('active');
      }
      await Promise.resolve();
    });
    await waitFor(() => {
      expect(storage.recoveryRecords().size).toBe(1);
    });
    // Don’t Save in the first window leaves the record while the second still has the Draft.
    await act(async () => {
      await fireEvent.press(first.getByRole('button', { name: 'Close' }));
    });
    await answer('Don’t Save');
    await waitFor(() => {
      expect(first.queryByLabelText('Subject')).toBeNull();
    });
    expect(storage.recoveryRecords().size).toBe(1);
    // The second window closes unchanged, without having journaled, and removes it.
    await act(async () => {
      await fireEvent.press(second.getByRole('button', { name: 'Close' }));
    });
    await waitFor(() => {
      expect(storage.recoveryRecords().size).toBe(0);
    });
  });

  it('cancels a composer’s pending recovery write when it goes, leaving another window’s', async () => {
    expect.hasAssertions();
    const registration = account(connected(['alex@example.invalid']));
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    const drafts = createDrafts(storage.native, registration);
    await drafts.load();
    const mailbox = { id: alex, address: 'alex@example.invalid' };
    const kept = await drafts.create(mailbox);
    const gone = await drafts.create(mailbox);
    ok(kept);
    ok(gone);
    await drafts.save();
    const editor = (name: string, id: string) => (
      <View
        key={name}
        testID={name}>
        <App
          drafts={drafts}
          registration={registration}
          initialDraft={id}
        />
      </View>
    );
    const app = await render(
      <>
        {editor('kept', kept)}
        {editor('gone', gone)}
      </>,
    );
    await fireEvent.changeText(
      within(screen.getByTestId('kept')).getByLabelText('Subject'),
      'Kept plan',
    );
    await fireEvent.changeText(
      within(screen.getByTestId('gone')).getByLabelText('Subject'),
      'Gone plan',
    );
    // The second composer goes before its write is due; the first still journals its edits.
    await app.rerender(<>{editor('kept', kept)}</>);
    await waitFor(
      () => {
        expect([...storage.recoveryRecords().keys()]).toStrictEqual([kept]);
      },
      { timeout: 4000 },
    );
    await delay(2500);
    expect([...storage.recoveryRecords().keys()]).toStrictEqual([kept]);
  });

  it('answers Quit only once Don’t Save has removed the recovery record', async () => {
    expect.hasAssertions();
    const registration = account(connected(['alex@example.invalid']));
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    const drafts = createDrafts(storage.native, registration);
    const host: TurboModule &
      Readonly<{
        addListener: typeof ignore;
        removeListeners: typeof ignore;
        guardClose: typeof ignore;
        setComposerIndents: typeof ignore;
        finishClose: ReturnType<typeof jest.fn>;
      }> = {
      addListener: ignore,
      removeListeners: ignore,
      guardClose: ignore,
      setComposerIndents: ignore,
      finishClose: jest.fn(),
    };
    const modules = windowHostWith(host);
    const removal = deferred();
    const remove = storage.native.removeComposerRecovery;
    const held = jest
      .spyOn(storage.native, 'removeComposerRecovery')
      .mockImplementation(async (owner, id) => {
        await removal.promise;
        return remove(owner, id);
      });
    try {
      const listeners = jest.mocked(AppState.addEventListener).mock.calls
        .length;
      await render(
        <App
          drafts={drafts}
          registration={registration}
        />,
      );
      await press('New Message');
      await fireEvent.changeText(screen.getByLabelText('Subject'), 'Unwanted');
      await act(async () => {
        for (const [, listener] of jest
          .mocked(AppState.addEventListener)
          .mock.calls.slice(listeners)) {
          listener('active');
        }
        await Promise.resolve();
      });
      await waitFor(() => {
        expect(storage.recoveryRecords().size).toBe(1);
      });
      await act(async () => {
        DeviceEventEmitter.emit('windowShouldClose', {
          window: 'inbox-window-composer',
        });
      });
      await answer('Don’t Save');
      await waitFor(() => {
        expect(held).toHaveBeenCalledWith(expect.anything(), expect.anything());
      });
      expect(host.finishClose).not.toHaveBeenCalled();
      await act(async () => {
        removal.resolve(undefined);
      });
      await waitFor(() => {
        expect(host.finishClose).toHaveBeenCalledWith(
          'inbox-window-composer',
          true,
        );
      });
      expect(storage.recoveryRecords().size).toBe(0);
    } finally {
      held.mockRestore();
      modules.mockRestore();
    }
  });

  it('keeps attachment bytes for an editor whose Draft another window deletes', async () => {
    expect.hasAssertions();
    const registration = account(connected(['alex@example.invalid']));
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    const drafts = createDrafts(storage.native, registration);
    const composing = await render(
      <App
        drafts={drafts}
        registration={registration}
      />,
    );
    await press('New Message');
    storage.addFile('file:///plan.pdf', 'plan');
    storage.pickNext('files', [
      { uri: 'file:///plan.pdf', name: 'plan.pdf', type: 'application/pdf' },
    ]);
    await press('Attach Files…');
    await screen.findByLabelText('plan.pdf, 4 bytes');
    await saveAndClose();
    await composing.unmount();
    const [saved] = draftsOf(drafts.getSnapshot());
    ok(saved, 'Expected the saved Draft');
    const editor = (name: string) => (
      <View testID={name}>
        <App
          drafts={drafts}
          registration={registration}
          initialDraft={saved.id}
        />
      </View>
    );
    await render(
      <>
        {editor('first')}
        {editor('second')}
      </>,
    );
    const first = within(screen.getByTestId('first'));
    const second = within(screen.getByTestId('second'));
    await fireEvent.changeText(second.getByLabelText('Subject'), 'Kept');
    await act(async () => {
      await fireEvent.press(
        first.getByRole('button', { name: 'Compose actions' }),
      );
    });
    await chooseMenuItem('Discard');
    await act(async () => {
      await fireEvent.press(
        first.getByRole('button', { name: 'Discard Draft' }),
      );
    });
    expect(draftsOf(drafts.getSnapshot())).toStrictEqual([]);
    // The surviving editor still holds the attachment's bytes, so Save keeps a usable copy.
    expect(storage.assets()).toHaveLength(1);
    await act(async () => {
      await fireEvent.press(second.getByRole('button', { name: 'Close' }));
    });
    await answer('Save');
    expect(draftsOf(drafts.getSnapshot())).toMatchObject([
      {
        subject: 'Kept',
        attachments: [{ name: 'plan.pdf', state: 'complete' }],
      },
    ]);
    expect(storage.assets()).toHaveLength(1);
  });

  it('undoes subject typing a word at a time wherever the caret is', async () => {
    expect.hasAssertions();
    const registration = account(connected(['alex@example.invalid']));
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    await render(
      <App
        drafts={createDrafts(storage.native, registration)}
        registration={registration}
      />,
    );
    await press('New Message');
    const subject = await screen.findByLabelText('Subject');
    await fireEvent.changeText(subject, 'Hi ');
    await fireEvent(subject, 'selectionChange', {
      nativeEvent: { selection: { start: 0, end: 0 } },
    });
    await fireEvent.changeText(subject, 'XHi ');
    await fireEvent(subject, 'selectionChange', {
      nativeEvent: { selection: { start: 1, end: 1 } },
    });
    await fireEvent.changeText(subject, 'XYHi ');
    await press('Undo');
    expect(screen.getByLabelText('Subject')).toHaveProp('value', 'Hi ');
    // A replacement with a net one-character gain is not a continued typing step.
    await fireEvent(subject, 'selectionChange', {
      nativeEvent: { selection: { start: 0, end: 3 } },
    });
    await fireEvent.changeText(subject, 'Text');
    await fireEvent(subject, 'selectionChange', {
      nativeEvent: { selection: { start: 4, end: 4 } },
    });
    await fireEvent.changeText(subject, 'Textx');
    await press('Undo');
    expect(screen.getByLabelText('Subject')).toHaveProp('value', 'Text');
  });

  it('preserves edits across fields before React renders', async () => {
    expect.hasAssertions();
    const registration = account(connected(['alex@example.invalid']));
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    const drafts = createDrafts(storage.native, registration);
    await render(
      <App
        drafts={drafts}
        registration={registration}
      />,
    );
    await press('New Message');
    const subject = await screen.findByLabelText('Subject');
    const body = screen.getByLabelText('Message body');
    const to = screen.getByLabelText('To');
    // Different-field callbacks before a render must build on the latest authored payload.
    await act(() => {
      subject.props.onChangeText('Completed subject');
      body.props.onChangeText('Completed body');
      to.props.onChangeText('maya@exa');
    });
    expect(screen.getByLabelText('Subject')).toHaveProp(
      'value',
      'Completed subject',
    );
    expect(screen.getByLabelText('Message body')).toHaveTextContent(
      'Completed body',
    );
    expect(screen.getByLabelText('To')).toHaveProp('value', 'maya@exa');
    await press('Undo');
    expect(screen.getByLabelText('Message body')).toHaveTextContent(
      'Completed body',
    );
    await press('Undo');
    expect(screen.getByLabelText('Subject')).toHaveProp(
      'value',
      'Completed subject',
    );
    await press('Redo');
    await press('Redo');
    await act(() => {
      to.props.onChangeText('maya@example.invalid');
      to.props.onSubmitEditing();
    });
    await saveAndClose();
    const reopened = createDrafts(storage.native, registration);
    await reopened.load();
    expect(draftsOf(reopened.getSnapshot())).toMatchObject([
      {
        subject: 'Completed subject',
        to: [{ address: 'maya@example.invalid' }],
      },
    ]);
  });

  it.each(['refused', 'rejected'])(
    'keeps edits accepted while a discard is %s through Close and reopen',
    async (failure) => {
      expect.hasAssertions();
      const registration = account(connected(['alex@example.invalid']));
      const storage = createSyntheticDrafts(() => 'synthetic-product-account');
      const base = createDrafts(storage.native, registration);
      const drafts = {
        ...base,
        discard: discardOutcome(base.discard, failure),
      };
      await render(
        <App
          drafts={drafts}
          registration={registration}
        />,
      );
      await press('New Message');
      await fireEvent.changeText(
        screen.getByLabelText('Subject'),
        'Before discard',
      );
      await press('Compose actions');
      await chooseMenuItem('Discard');
      await press('Keep Editing');
      await fireEvent.changeText(
        screen.getByLabelText('Message body'),
        'After cancelling discard',
      );
      await press('Compose actions');
      await chooseMenuItem('Discard');
      storage.hold();
      storage.failNextCommit('locked');
      await press('Discard Draft');
      await fireEvent.changeText(
        screen.getByLabelText('Subject'),
        'During discard',
      );
      // Leaving waits while Discard runs.
      await press('New Message');
      expect(sheetShown()).toBeUndefined();
      expect(screen.getByLabelText('Subject')).toHaveProp(
        'value',
        'During discard',
      );
      await act(async () => {
        storage.release();
      });
      await waitFor(() => {
        expect(
          screen.getByText(
            'This Draft wasn’t discarded, so it stays open. Choose Try again to discard it, or keep editing.',
          ),
        ).toBeOnTheScreen();
      });
      await saveAndClose();
      await press(
        'Draft. During discard. No recipients. From alex@example.invalid',
      );
      expect(screen.getByLabelText('Subject')).toHaveProp(
        'value',
        'During discard',
      );
      expect(screen.getByLabelText('Message body')).toHaveTextContent(
        'After cancelling discard',
      );
      // A callback already queued by this editor cannot recreate its completed discard.
      const queuedSubject = screen.getByLabelText('Subject');
      await press('Compose actions');
      await chooseMenuItem('Discard');
      await press('Discard Draft');
      await act(async () => {
        queuedSubject.props.onChangeText('After completed discard');
        await drafts.save();
      });
      const reopened = createDrafts(storage.native, registration);
      await reopened.load();
      expect(draftsOf(reopened.getSnapshot())).toStrictEqual([]);
    },
  );

  it('keeps another writer’s version when Discard removes an unsaved editor’s Draft', async () => {
    expect.hasAssertions();
    const registration = account(connected(['alex@example.invalid']));
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    const drafts = createDrafts(storage.native, registration);
    await render(
      <App
        drafts={drafts}
        registration={registration}
      />,
    );
    await press('New Message');
    const [before] = draftsOf(drafts.getSnapshot());
    ok(before !== undefined);
    const otherWriter = createDrafts(storage.native, registration);
    await otherWriter.load();
    await otherWriter.update({ ...before, subject: 'Other writer' }, before);
    storage.hold();
    await fireEvent.changeText(
      screen.getByLabelText('Subject'),
      'Before discard',
    );
    await press('Compose actions');
    await chooseMenuItem('Discard');
    await press('Discard Draft');
    // A native event accepted while Discard waits changes only the editor.
    await fireEvent.changeText(
      screen.getByLabelText('Subject'),
      'During discard',
    );
    await act(async () => {
      storage.release();
      await drafts.save();
    });
    expect(screen.queryByLabelText('Subject')).not.toBeOnTheScreen();
    const reopened = createDrafts(storage.native, registration);
    await reopened.load();
    expect(draftsOf(reopened.getSnapshot())).toMatchObject([
      { id: before.id, subject: 'Other writer' },
    ]);
  });

  it('finishes Discard after the composer unmounts, keeping another writer’s version', async () => {
    expect.hasAssertions();
    const registration = account(connected(['alex@example.invalid']));
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    const drafts = createDrafts(storage.native, registration);
    const moved: string[] = [];
    const window = await render(
      <StrictMode>
        <App
          drafts={drafts}
          registration={registration}
          onRebind={(id) => {
            moved.push(id);
          }}
        />
      </StrictMode>,
    );
    await press('New Message');
    const [before] = draftsOf(drafts.getSnapshot());
    ok(before !== undefined);
    const otherWriter = createDrafts(storage.native, registration);
    await otherWriter.load();
    await otherWriter.update({ ...before, subject: 'Other writer' }, before);
    storage.hold();
    await fireEvent.changeText(screen.getByLabelText('Subject'), 'Discard me');
    await press('Compose actions');
    await chooseMenuItem('Discard');
    await press('Discard Draft');
    // A native window close destroys the composer independently of its pending Discard.
    await window.unmount();
    await act(async () => {
      storage.release();
      await drafts.save();
    });
    expect(moved).toStrictEqual([]);
    const reopened = createDrafts(storage.native, registration);
    await reopened.load();
    expect(draftsOf(reopened.getSnapshot())).toMatchObject([
      { id: before.id, subject: 'Other writer' },
    ]);
  });

  it('lets a composer be left again after finishing it failed', async () => {
    expect.hasAssertions();
    const registration = account(connected(['alex@example.invalid']));
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    const base = createDrafts(storage.native, registration);
    const drafts = { ...base, save: failingOnce(base.save) };
    await render(
      <App
        drafts={drafts}
        registration={registration}
      />,
    );
    await press('New Message');
    await fireEvent.changeText(await screen.findByLabelText('Subject'), 'Kept');
    // Saving the open composer fails once: it stays open.
    await press('New Message');
    await answer('Save');
    expect(screen.getByLabelText('Subject')).toHaveProp('value', 'Kept');
    // The next attempt is not blocked by the failed one: storage holds the shown version by now.
    await press('New Message');
    await waitFor(() => {
      expect(screen.getByLabelText('Subject')).toHaveProp('value', '');
    });
    expect(draftsOf(drafts.getSnapshot())).toMatchObject([
      { subject: '' },
      { subject: 'Kept' },
    ]);
  });

  it('steps back once for each Undo, even before the editor renders again', async () => {
    expect.hasAssertions();
    const registration = account(connected(['alex@example.invalid']));
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    await render(
      <StrictMode>
        <App
          drafts={createDrafts(storage.native, registration)}
          registration={registration}
        />
      </StrictMode>,
    );
    await press('New Message');
    const subject = await screen.findByLabelText('Subject');
    await fireEvent.changeText(subject, 'One ');
    await fireEvent.changeText(subject, 'One Two ');
    await fireEvent.changeText(subject, 'One Two Three');
    const undoButton = screen.getByRole('button', { name: 'Undo' });
    // Accessibility activations reach Pressability without nested async act scopes.
    await act(() => {
      undoButton.props.onClick();
      undoButton.props.onClick();
    });
    expect(screen.getByLabelText('Subject')).toHaveProp('value', 'One ');
    const redoButton = screen.getByRole('button', { name: 'Redo' });
    await act(() => {
      redoButton.props.onClick();
      redoButton.props.onClick();
    });
    expect(screen.getByLabelText('Subject')).toHaveProp(
      'value',
      'One Two Three',
    );
    await saveAndClose();
    await press(
      'Draft. One Two Three. No recipients. From alex@example.invalid',
    );
    expect(screen.getByLabelText('Subject')).toHaveProp(
      'value',
      'One Two Three',
    );
  });

  it("applies an edit at the caret moved just before it, with that character's marks", async () => {
    expect.hasAssertions();
    const registration = account(connected(['alex@example.invalid']));
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    const drafts = createDrafts(storage.native, registration);
    await render(
      <App
        drafts={drafts}
        registration={registration}
      />,
    );
    await press('New Message');
    const body = await screen.findByLabelText('Message body');
    await fireEvent.changeText(body, 'aa');
    await fireEvent(body, 'selectionChange', {
      nativeEvent: { selection: { start: 0, end: 1 } },
    });
    await press('Bold');
    await fireEvent(body, 'selectionChange', {
      nativeEvent: { selection: { start: 2, end: 2 } },
    });
    // A mark toggled at the old caret must end when the caret moves, even before rendering.
    await press('Italic');
    // The caret moves to the start and a character is typed before React renders again.
    await act(async () => {
      await Promise.all([
        fireEvent(body, 'selectionChange', {
          nativeEvent: { selection: { start: 0, end: 0 } },
        }),
        fireEvent.changeText(body, 'aaa'),
      ]);
    });
    expect(shownBody()[0]).toStrictEqual([
      { text: 'aa', marks: ['bold'] },
      { text: 'a' },
    ]);
    await fireEvent(body, 'selectionChange', {
      nativeEvent: { selection: { start: 3, end: 3 } },
    });
    // A formatting command and its next typed character can also share one render.
    await act(async () => {
      await Promise.all([
        fireEvent.press(screen.getByRole('button', { name: 'Italic' })),
        fireEvent.changeText(body, 'aaab'),
      ]);
    });
    expect(shownBody()[0]).toStrictEqual([
      { text: 'aa', marks: ['bold'] },
      { text: 'a' },
      { text: 'b', marks: ['italic'] },
    ]);
    await fireEvent(body, 'selectionChange', {
      nativeEvent: { selection: { start: 4, end: 4 } },
    });
    // Undo clears the override before a following text event, too.
    await act(async () => {
      await Promise.all([
        fireEvent.press(screen.getByRole('button', { name: 'Undo' })),
        fireEvent.changeText(body, 'aaac'),
      ]);
    });
    expect(shownBody()[0]).toStrictEqual([
      { text: 'aa', marks: ['bold'] },
      { text: 'ac' },
    ]);
    // At a bold block start the control announces inherited typing marks, and disables them.
    await fireEvent(body, 'selectionChange', {
      nativeEvent: { selection: { start: 0, end: 0 } },
    });
    expect(screen.getByRole('button', { name: 'Bold' })).toHaveProp(
      'accessibilityState',
      { selected: true, disabled: false },
    );
    await press('Bold');
    expect(screen.getByRole('button', { name: 'Bold' })).toHaveProp(
      'accessibilityState',
      { selected: false, disabled: false },
    );
    await fireEvent.changeText(body, 'Xaaac');
    expect(shownBody()[0]).toStrictEqual([
      { text: 'X' },
      { text: 'aa', marks: ['bold'] },
      { text: 'ac' },
    ]);
    // Moving back into marked text clears the explicit plain-typing override.
    await fireEvent(body, 'selectionChange', {
      nativeEvent: { selection: { start: 2, end: 2 } },
    });
    expect(screen.getByRole('button', { name: 'Bold' })).toHaveProp(
      'accessibilityState',
      { selected: true, disabled: false },
    );
  });

  it('hides the Drafts heading while a search lists received mail alone', async () => {
    expect.hasAssertions();
    const registration = account(connected(['alex@example.invalid']));
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    const drafts = createDrafts(storage.native, registration);
    await drafts.load();
    const id = await drafts.create({
      id: alex,
      address: 'alex@example.invalid',
    });
    const created = draftsOf(drafts.getSnapshot()).find(
      (each) => each.id === id,
    );
    ok(created);
    await drafts.update({ ...created, subject: 'Kept Draft' }, created);
    await render(
      <App
        drafts={drafts}
        registration={registration}
      />,
    );
    await expect(screen.findByText('Drafts')).resolves.toBeOnTheScreen();
    await fireEvent.changeText(
      await screen.findByLabelText('Search senders and subjects'),
      'nothing matches this',
    );
    expect(screen.queryByText('Drafts')).not.toBeOnTheScreen();
  });

  it('starts a Draft when File › New Message is chosen in its window', async () => {
    expect.hasAssertions();
    const host = menuHost();
    const registration = account(connected(['alex@example.invalid']));
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    const drafts = createDrafts(storage.native, registration);
    const choose = async (window: string) => {
      await act(async () => {
        DeviceEventEmitter.emit('newMessage', { window });
        await Promise.resolve();
      });
    };
    try {
      await render(
        <App
          drafts={drafts}
          registration={registration}
        />,
      );
      await expect(
        screen.findByRole('button', { name: 'New Message' }),
      ).resolves.toBeEnabled();
      await choose('inbox-window-other');
      expect(draftsOf(drafts.getSnapshot())).toHaveLength(0);
      await choose('inbox-window-composer');
      await expect(
        screen.findByRole('button', { name: 'Send from alex@example.invalid' }),
      ).resolves.toBeEnabled();
      expect(draftsOf(drafts.getSnapshot())).toHaveLength(1);
    } finally {
      host.mockRestore();
    }
  });

  it('starts one Draft in a window File › New Message opened', async () => {
    expect.hasAssertions();
    const host = menuHost();
    const registration = account(connected(['alex@example.invalid']));
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    const drafts = createDrafts(storage.native, registration);
    try {
      await render(
        <StrictMode>
          <App
            drafts={drafts}
            registration={registration}
            pending="newMessage"
          />
        </StrictMode>,
      );
      await expect(
        screen.findByRole('button', { name: 'Send from alex@example.invalid' }),
      ).resolves.toBeEnabled();
      await act(async () => {
        await drafts.save();
      });
      expect(draftsOf(drafts.getSnapshot())).toHaveLength(1);
    } finally {
      host.mockRestore();
    }
  });

  it('creates one Draft when New Message is pressed again while it is pending', async () => {
    expect.hasAssertions();
    const registration = account(connected(['alex@example.invalid']));
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    const drafts = createDrafts(storage.native, registration);
    await render(
      <App
        drafts={drafts}
        registration={registration}
      />,
    );
    const newMessage = await screen.findByRole('button', {
      name: 'New Message',
    });
    // Storage is slow, so the first Draft is still being created at the second press.
    storage.hold();
    await fireEvent.press(newMessage);
    // The first press has left the Inbox and is waiting for its Draft to be saved.
    await fireEvent.press(newMessage);
    await act(async () => {
      storage.release();
      await drafts.save();
    });
    expect(draftsOf(drafts.getSnapshot())).toHaveLength(1);
  });

  it.each([
    [
      'unavailable',
      'Draft changes are not saved yet. Keep the app open and try saving again.',
    ],
    [
      'locked',
      'Draft changes are not saved while private storage is locked. Unlock your device.',
    ],
  ])(
    'saves a Draft whose Save failed from the Inbox after its composer unmounts (%s)',
    async (failure, unsaved) => {
      expect.hasAssertions();
      const registration = account(connected(['alex@example.invalid']));
      const storage = createSyntheticDrafts(() => 'synthetic-product-account');
      let refusing = false;
      // Storage refuses every commit while armed, as a locked or unavailable store does.
      const drafts = createDrafts(
        {
          ...storage.native,
          commitDrafts: async (owner, revision, commit) => {
            // oxlint-disable-next-line vitest/no-conditional-in-test -- Storage refuses only while armed.
            if (refusing) {
              throw Object.assign(new Error(failure), { code: failure });
            }
            return storage.native.commitDrafts(owner, revision, commit);
          },
        },
        registration,
      );
      const moved: string[] = [];
      const first = await render(
        <App
          drafts={drafts}
          registration={registration}
          onRebind={(id) => {
            moved.push(id);
          }}
        />,
      );
      await press('New Message');
      await fireEvent.changeText(
        await screen.findByLabelText('Subject'),
        'Kept',
      );
      const [saved] = draftsOf(drafts.getSnapshot());
      ok(saved !== undefined);
      const otherWriter = createDrafts(storage.native, registration);
      await otherWriter.load();
      await fireEvent.changeText(
        await screen.findByLabelText('Message body'),
        'Unsaved body',
      );
      // Save keeps a Draft it could not store open, with its edits waiting in memory.
      refusing = true;
      await saveAndClose();
      expect(
        screen.getByText(
          'This Draft could not be saved, so it stays open. Try again, or discard it.',
        ),
      ).toBeOnTheScreen();
      await first.unmount();
      refusing = false;
      await otherWriter.update({ ...saved, subject: 'Other writer' }, saved);
      const inbox = await render(
        <App
          drafts={drafts}
          registration={registration}
        />,
      );
      expect(screen.queryByLabelText('Subject')).not.toBeOnTheScreen();
      await expect(screen.findByText(unsaved)).resolves.toBeOnTheScreen();
      await press('Save Drafts');
      expect(screen.queryByText(unsaved)).not.toBeOnTheScreen();
      expect(moved).toStrictEqual([]);
      await inbox.unmount();
      await render(
        <App
          drafts={createDrafts(storage.native, registration)}
          registration={registration}
        />,
      );
      await press(
        'Conflicting Draft. Kept. No recipients. From alex@example.invalid',
      );
      expect(screen.getByLabelText('Subject')).toHaveDisplayValue('Kept');
      expect(screen.getByLabelText('Message body')).toHaveTextContent(
        'Unsaved body',
      );
    },
  );

  it('keeps a composer open when saving it on Close fails unexpectedly', async () => {
    expect.hasAssertions();
    const registration = account(connected(['alex@example.invalid']));
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    const base = createDrafts(storage.native, registration);
    await render(
      <App
        drafts={{ ...base, save: failingOnce(base.save) }}
        registration={registration}
      />,
    );
    await press('New Message');
    await fireEvent.changeText(await screen.findByLabelText('Subject'), 'Kept');
    await saveAndClose();
    expect(
      screen.getByText(
        'This Draft could not be saved, so it stays open. Try again, or discard it.',
      ),
    ).toBeOnTheScreen();
    await press('Try Again');
    expect(screen.queryByLabelText('Subject')).not.toBeOnTheScreen();
  });

  it('bounds row and composer metadata previews while preserving the full Draft', async () => {
    expect.hasAssertions();
    const from = `${'f'.repeat(4096)}@example.invalid`;
    const subject = `${'S'.repeat(299)}😀subject tail`;
    const recipient = `${'R'.repeat(296)}😀recipient tail`;
    const snapshot = connected(['alex@example.invalid']);
    ok(snapshot.kind === 'connected');
    const registration = account({
      ...snapshot,
      mailboxes: JSON.stringify([
        { id: alex, address: from, state: 'connected' },
      ]),
    });
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    const drafts = createDrafts(storage.native, registration);
    await drafts.load();
    const id = await drafts.create({ id: alex, address: from });
    const created = draftsOf(drafts.getSnapshot()).find(
      (each) => each.id === id,
    );
    ok(created);
    await drafts.update(
      {
        ...created,
        subject,
        to: [{ name: recipient, address: 'recipient@example.invalid' }],
        cc: [{ address: 'copy@example.invalid' }],
        conflict: true,
      },
      created,
    );
    await render(
      <App
        drafts={drafts}
        registration={registration}
      />,
    );
    const rowName = `Conflicting Draft. ${'S'.repeat(299)}. To ${'R'.repeat(296)}. From ${'f'.repeat(300)}. Preview shortened.`;
    await expect(
      screen.findByRole('button', { name: rowName }),
    ).resolves.toBeOnTheScreen();
    expect(screen.getByText(`From ${'f'.repeat(300)}`)).toBeOnTheScreen();
    expect(screen.getByText(`To ${'R'.repeat(296)}`)).toBeOnTheScreen();
    await press(rowName);
    expect(
      screen.getByRole('header', {
        name: `${'S'.repeat(299)}, subject shortened`,
      }),
    ).toBeOnTheScreen();
    expect(
      screen.getByRole('button', {
        name: `Send from ${'f'.repeat(300)}, address shortened`,
      }),
    ).toBeOnTheScreen();
    expect(screen.getByLabelText('Subject')).toHaveProp('value', subject);
    // A removed connection retains the same bounded From preview, with refusal feedback.
    await act(async () => {
      registration.change(connected([]));
    });
    expect(
      screen.getByLabelText(
        `${'f'.repeat(300)}, address shortened, cannot send`,
      ),
    ).toHaveProp('accessible', true);
    await press('Close');
    const reopened = createDrafts(storage.native, registration);
    await reopened.load();
    const restored = draftsOf(reopened.getSnapshot()).find(
      (each) => each.id === id,
    );
    expect(restored).toMatchObject({
      subject,
      from,
      to: [{ name: recipient, address: 'recipient@example.invalid' }],
      cc: [{ address: 'copy@example.invalid' }],
      conflict: true,
    });
  });

  it('shows and announces recipient roles in Bcc-only and mixed Drafts', async () => {
    expect.hasAssertions();
    const registration = account(connected(['alex@example.invalid']));
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    const drafts = createDrafts(storage.native, registration);
    await drafts.load();
    const id = await drafts.create({
      id: alex,
      address: 'alex@example.invalid',
    });
    const created = draftsOf(drafts.getSnapshot()).find(
      (each) => each.id === id,
    );
    ok(created);
    await drafts.update(
      {
        ...created,
        subject: 'Quiet',
        body: [{ kind: 'paragraph', spans: [{ text: 'Only for you' }] }],
        bcc: [{ name: 'Maya Chen', address: 'maya@example.com' }],
      },
      created,
    );
    await render(
      <App
        drafts={drafts}
        registration={registration}
      />,
    );
    await expect(
      screen.findByRole('button', {
        name: 'Draft. Quiet. Bcc Maya Chen. From alex@example.invalid',
      }),
    ).resolves.toBeOnTheScreen();
    // A Draft with body text still shows the mailbox it sends from.
    expect(screen.getByText('From alex@example.invalid')).toBeOnTheScreen();
    expect(screen.getByText('Only for you')).toBeOnTheScreen();
    expect(screen.getByText('Bcc Maya Chen')).toBeOnTheScreen();
    const saved = draftsOf(drafts.getSnapshot()).find((each) => each.id === id);
    ok(saved);
    await act(async () => {
      await drafts.update(
        {
          ...saved,
          to: [
            { name: 'Oliver', address: 'oliver@example.com' },
            { address: 'sam@example.invalid' },
          ],
          cc: [{ address: 'copy@example.invalid' }],
        },
        saved,
      );
    });
    const summary =
      'To Oliver, sam@example.invalid · Cc copy@example.invalid · Bcc Maya Chen';
    expect(screen.getByText(summary)).toBeOnTheScreen();
    expect(
      screen.getByRole('button', {
        name: `Draft. Quiet. ${summary}. From alex@example.invalid`,
      }),
    ).toBeOnTheScreen();
  });

  it('keeps the new Draft selected from its row while creation is pending', async () => {
    expect.hasAssertions();
    const registration = account(connected(['alex@example.invalid']));
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    const drafts = createDrafts(storage.native, registration);
    await render(
      <App
        drafts={drafts}
        registration={registration}
      />,
    );
    await screen.findByRole('button', { name: 'New Message' });
    storage.hold();
    await press('New Message');
    await press('Draft. No subject. No recipients. From alex@example.invalid');
    await act(async () => {
      storage.release();
      await drafts.save();
    });
    expect(screen.getByLabelText('Subject')).toHaveProp('value', '');
    expect(draftsOf(drafts.getSnapshot())).toHaveLength(1);
  });

  it('keeps content another editor adds to an abandoned New Message', async () => {
    expect.hasAssertions();
    const registration = account(connected(['alex@example.invalid']));
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    const drafts = createDrafts(storage.native, registration);
    await render(
      <App
        drafts={drafts}
        registration={registration}
      />,
    );
    await screen.findByRole('button', { name: 'New Message' });
    storage.hold();
    await press('New Message');
    const [created] = draftsOf(drafts.getSnapshot());
    ok(created !== undefined);
    const editing = drafts.update(
      { ...created, subject: 'Other window' },
      created,
    );
    await chooseMessage();
    await act(async () => {
      storage.release();
      await editing;
      await drafts.save();
    });
    expect(screen.queryByLabelText('Subject')).not.toBeOnTheScreen();
    const reopened = createDrafts(storage.native, registration);
    await reopened.load();
    expect(draftsOf(reopened.getSnapshot())).toMatchObject([
      { id: created.id, subject: 'Other window' },
    ]);
  });

  it('lets a destination chosen during a slow New Message win', async () => {
    expect.hasAssertions();
    const registration = account(connected(['alex@example.invalid']));
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    const drafts = createDrafts(storage.native, registration);
    await render(
      <App
        drafts={drafts}
        registration={registration}
      />,
    );
    const newMessage = await screen.findByRole('button', {
      name: 'New Message',
    });
    storage.hold();
    await fireEvent.press(newMessage);
    // A message is chosen while the Draft is still being created.
    await chooseMessage();
    await act(async () => {
      storage.release();
      await drafts.save();
    });
    expect(screen.queryByLabelText('Subject')).not.toBeOnTheScreen();
    expect(draftsOf(drafts.getSnapshot())).toStrictEqual([]);
  });

  it('removes an abandoned New Message after locked storage recovers from Save Drafts', async () => {
    expect.hasAssertions();
    const registration = account(connected(['alex@example.invalid']));
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    let commit = storage.native.commitDrafts;
    const drafts = createDrafts(
      {
        ...storage.native,
        commitDrafts: (...args) => commit(...args),
      },
      registration,
    );
    await render(
      <App
        drafts={drafts}
        registration={registration}
      />,
    );
    const newMessage = await screen.findByRole('button', {
      name: 'New Message',
    });
    storage.hold();
    await fireEvent.press(newMessage);
    await chooseMessage();
    // Refuse both the held creation and every cleanup save until the person retries.
    storage.failNextCommit('locked');
    commit = async () => {
      throw Object.assign(new Error('Storage locked'), { code: 'locked' });
    };
    await act(async () => {
      storage.release();
    });
    await waitFor(() => {
      expect(
        screen.getByRole('button', { name: 'New Message' }),
      ).not.toBeDisabled();
    });
    expect(screen.queryByLabelText('Subject')).not.toBeOnTheScreen();
    expect(draftsOf(drafts.getSnapshot())).toStrictEqual([]);
    await screen.findByRole('button', { name: 'Save Drafts' });
    commit = storage.native.commitDrafts;
    await press('Save Drafts');
    await waitFor(() => {
      expect(
        screen.queryByRole('button', { name: 'Save Drafts' }),
      ).not.toBeOnTheScreen();
    });
    const reopened = createDrafts(storage.native, registration);
    await reopened.load();
    expect(draftsOf(reopened.getSnapshot())).toStrictEqual([]);
  });

  it('translates selected Draft text and applies it only after review as one undoable edit', async () => {
    expect.hasAssertions();
    const registration = account(connected(['alex@example.invalid']));
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    const asked: Array<{
      request: string;
      input: string;
      answer: ReturnType<typeof deferred>;
    }> = [];
    const cancelled: string[] = [];
    const translation: NativeTranslation = {
      translationLanguages: () =>
        Promise.resolve([
          { code: 'en', name: 'English' },
          { code: 'de', name: 'German' },
        ]),
      translate: (request, input) => {
        const answer = deferred();
        asked.push({ request, input, answer });
        return answer.promise;
      },
      cancel: (request) => {
        cancelled.push(request);
        return Promise.resolve(null);
      },
    };
    await render(
      <TranslationContext value={translation}>
        <App
          drafts={createDrafts(storage.native, registration)}
          registration={registration}
        />
      </TranslationContext>,
    );
    await press('New Message');
    await fireEvent.changeText(
      screen.getByLabelText('To'),
      'maya@example.com, ',
    );
    const recipient = screen.getByRole('button', {
      name: 'To: maya@example.com',
    });
    const body = screen.getByLabelText('Message body');
    await fireEvent.changeText(body, 'Hola. Nos vemos el viernes.');
    // Only selected text can be translated.
    await expect(writingToolsItem('Translate To')).resolves.toMatchObject({
      accessibilityLabel: 'Translate the selected text',
      disabled: true,
    });
    const select = async (start: number, end: number) => {
      await fireEvent(
        screen.getByLabelText('Message body'),
        'selectionChange',
        {
          nativeEvent: { selection: { start, end } },
        },
      );
    };
    const translateSelection = async () => {
      await writingTool('Translate To', 'English');
    };
    await select(6, 27);
    await translateSelection();
    expect(asked[0]?.input).toBe('Nos vemos el viernes.');
    asked[0]?.answer.resolve({ source: 'es', text: 'See you on Friday.' });
    await screen.findByText('See you on Friday.');
    // The Draft is unchanged until the translation is applied.
    expect(screen.getByLabelText('Message body')).toHaveTextContent(
      'Hola. Nos vemos el viernes.',
      { exact: true },
    );
    await press('Replace the selected text with this translation');
    expect(screen.getByLabelText('Message body')).toHaveTextContent(
      'Hola. See you on Friday.',
      { exact: true },
    );
    expect(
      screen.queryByLabelText('Translation of the selected text'),
    ).toBeNull();
    expect(recipient).toBeOnTheScreen();
    // One Undo restores the original selection text.
    await press('Undo');
    expect(screen.getByLabelText('Message body')).toHaveTextContent(
      'Hola. Nos vemos el viernes.',
      { exact: true },
    );

    // Keeping the original changes nothing.
    await select(0, 5);
    await translateSelection();
    asked[1]?.answer.resolve({ source: 'es', text: 'Hello.' });
    await screen.findByText('Hello.');
    // Capture the actual handler as native input queued before React removes the control.
    const dismissedReplace = queuedPress(
      'Replace the selected text with this translation',
    );
    const keepOriginal = queuedPress(
      'Keep the original text and close the translation',
    );
    await act(() => {
      keepOriginal();
      dismissedReplace();
    });
    expect(screen.queryByText('Hello.')).toBeNull();
    expect(screen.getByLabelText('Message body')).toHaveTextContent(
      'Hola. Nos vemos el viernes.',
      { exact: true },
    );

    // Choosing another language invalidates the ready result before React removes its Replace
    // button.
    await translateSelection();
    asked[2]?.answer.resolve({ source: 'es', text: 'Hello.' });
    await screen.findByText('Hello.');
    const supersededReplace = queuedPress(
      'Replace the selected text with this translation',
    );
    const chooseLanguage = queuedPress('Writing tools', 'onSelect');
    await act(() => {
      chooseLanguage({ nativeEvent: { id: 'language:de' } });
      supersededReplace();
    });
    expect(screen.getByLabelText('Message body')).toHaveTextContent(
      'Hola. Nos vemos el viernes.',
      { exact: true },
    );
    asked[3]?.answer.resolve({ source: 'es', text: 'Hallo.' });
    await screen.findByText('Hallo.');
    const editedReplace = queuedPress(
      'Replace the selected text with this translation',
    );
    const undoEdit = queuedPress('Undo');
    const editBody = queuedPress('Message body', 'onChangeText');
    await act(() => {
      editBody('Hola! Nos vemos el viernes.');
      undoEdit();
      editedReplace();
    });
    expect(screen.getByLabelText('Message body')).toHaveTextContent(
      'Hola. Nos vemos el viernes.',
      { exact: true },
    );
    expect(
      screen.queryByLabelText('Translation of the selected text'),
    ).toBeNull();

    // Editing the Draft while a translation is pending makes it stale: it is cancelled and its
    // late result is never offered.
    await translateSelection();
    await screen.findByLabelText('Cancel translation');
    await fireEvent.changeText(
      screen.getByLabelText('Message body'),
      'Hola! Nos vemos el viernes.',
    );
    expect(
      screen.queryByLabelText('Translation of the selected text'),
    ).toBeNull();
    expect(cancelled).toStrictEqual([asked[4]?.request]);
    asked[4]?.answer.resolve({ source: 'es', text: 'Hello!' });
    await expect(
      screen.findByLabelText('Writing tools'),
    ).resolves.toBeOnTheScreen();
    expect(screen.queryByText('Hello!')).toBeNull();
    expect(screen.getByLabelText('Message body')).toHaveTextContent(
      'Hola! Nos vemos el viernes.',
      { exact: true },
    );

    // The selection's boundary whitespace survives, though the preview trims the translation.
    await select(0, 6);
    await translateSelection();
    expect(asked[5]?.input).toBe('Hola! ');
    asked[5]?.answer.resolve({ source: 'es', text: 'Hello! ' });
    await screen.findByText('Hello!');
    await press('Replace the selected text with this translation');
    expect(screen.getByLabelText('Message body')).toHaveTextContent(
      'Hello! Nos vemos el viernes.',
      { exact: true },
    );
  });

  it('offers each Writing tool in its group and applies its reviewed result like Rewrite', async () => {
    expect.hasAssertions();
    const registration = account(connected(['alex@example.invalid']));
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    const { native, asked } = scriptedDraftAssistance();
    const translation: NativeTranslation = {
      translationLanguages: () =>
        Promise.resolve([{ code: 'en', name: 'English' }]),
      translate: () => Promise.reject(new Error('unused')),
      cancel: () => Promise.resolve(null),
    };
    await render(
      <AssistanceContext value={native}>
        <TranslationContext value={translation}>
          <App
            drafts={createDrafts(storage.native, registration)}
            registration={registration}
          />
        </TranslationContext>
      </AssistanceContext>,
    );
    await press('New Message');
    await press('Writing tools');
    // The approved groups, in order, each tool with its symbol; nothing to edit yet.
    expect(
      menuSections().map(({ items }) =>
        items.map(({ title, symbol, disabled }) => [title, symbol, disabled]),
      ),
    ).toStrictEqual([
      [
        ['Generate a Draft…', 'square.and.pencil', undefined],
        ['Rewrite', 'pencil', true],
      ],
      [
        ['Proofread', 'text.badge.checkmark', true],
        ['Break into Paragraphs', 'text.alignleft', true],
      ],
      [['Translate To', 'translate', true]],
      [
        ['Expand Text', 'arrow.up.and.down.text.horizontal', true],
        ['Shorten Text', 'arrow.down.and.line.horizontal.and.arrow.up', true],
      ],
      [
        ['Make More Friendly', 'face.smiling', true],
        ['Make More Neutral', 'face.dashed', true],
      ],
    ]);
    await dismissMenu();
    const original = 'lets meet friday. thanks';
    const body = () => screen.getByLabelText('Message body');
    await fireEvent.changeText(body(), original);
    await expect(writingToolsItem('Proofread')).resolves.toMatchObject({
      accessibilityLabel: 'Proofread the message body',
      disabled: false,
    });

    // Each tool sends its own operation; the panel is titled and labelled for that tool.
    await writingTool('Proofread');
    expect(asked[0]?.operation).toBe('rewrite');
    expect(parseJson(asked[0]!.input)).toStrictEqual({
      operation: 'proofread',
      authoredText: original,
    });
    asked[0]?.answer.resolve("Let's meet Friday. Thanks");
    await screen.findByText("Let's meet Friday. Thanks");
    expect(
      screen.getByLabelText('Proofread version of your text'),
    ).toBeOnTheScreen();
    expect(
      jest.mocked(AccessibilityInfo.announceForAccessibilityWithOptions),
    ).toHaveBeenLastCalledWith("Proofread\nLet's meet Friday. Thanks", {
      queue: true,
    });
    expect(body()).toHaveTextContent(original, { exact: true });
    await press('Replace your text with this rewrite');
    expect(body()).toHaveTextContent("Let's meet Friday. Thanks", {
      exact: true,
    });
    await press('Undo');
    expect(body()).toHaveTextContent(original, { exact: true });

    // A selection is edited alone.
    await fireEvent(body(), 'selectionChange', {
      nativeEvent: { selection: { start: 0, end: 17 } },
    });
    await expect(writingToolsItem('Make More Friendly')).resolves.toMatchObject(
      { accessibilityLabel: 'Make the selected text more friendly' },
    );
    await writingTool('Shorten Text');
    expect(parseJson(asked[1]!.input)).toStrictEqual({
      operation: 'shorten',
      authoredText: 'lets meet friday.',
    });
    asked[1]?.answer.resolve('Friday?');
    await screen.findByLabelText('Shortened version of your text');
    await press('Replace your text with this rewrite');
    expect(body()).toHaveTextContent('Friday? thanks', { exact: true });
  });

  it('generates a draft from a prompt and inserts it at the caret only after review', async () => {
    expect.hasAssertions();
    const registration = account(connected(['alex@example.invalid']));
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    const { native, asked, cancelled } = scriptedDraftAssistance();
    await render(
      <AssistanceContext value={native}>
        <App
          drafts={createDrafts(storage.native, registration)}
          registration={registration}
        />
      </AssistanceContext>,
    );
    await press('New Message');
    const body = () => screen.getByLabelText('Message body');
    const prompt = () => screen.getByLabelText('What to write');
    // AppKit shows the popover once its content has a size; Jest lays out nothing.
    const popover = async () => {
      await fireEvent(prompt(), 'layout', {
        nativeEvent: { layout: { width: 360, height: 122 } },
      });
      return popoverOf(prompt());
    };
    // An empty Draft can be generated into.
    await expect(writingToolsItem('Generate a Draft…')).resolves.toStrictEqual({
      id: 'generate',
      title: 'Generate a Draft…',
      symbol: 'square.and.pencil',
      accessibilityLabel:
        'Generate a draft from a description of what to write',
    });
    await writingTool('Generate a Draft…');
    await expect(popover()).resolves.toHaveProp('shown', true);
    expect(prompt()).toHaveProp(
      'placeholder',
      'Describe what to write, for example, “confirm Thursday’s lease signing and ask about parking”.',
    );
    const action = () =>
      screen.getByRole('button', {
        name: 'Generate a draft from this description',
      });
    expect(action()).toBeDisabled();
    await fireEvent.changeText(prompt(), '   ');
    expect(action()).toBeDisabled();

    // Close and Escape dismiss the popover without asking the model or changing the Draft.
    await fireEvent.changeText(prompt(), 'thank Maya');
    const dismissedGenerate = queuedPress(
      'Generate a draft from this description',
    );
    const closeGenerate = queuedPress('Close Generate a Draft');
    const dismissedTyping = queuedPress('What to write', 'onChangeText');
    await act(() => {
      closeGenerate();
      dismissedTyping('a late edit');
      dismissedGenerate();
    });
    expect(asked).toHaveLength(0);
    await expect(popover()).resolves.toHaveProp('shown', false);
    await writingTool('Generate a Draft…');
    expect(prompt()).toHaveProp('value', '');
    await act(() => {
      dismissedGenerate();
    });
    expect(asked).toHaveLength(0);
    await fireEvent.changeText(prompt(), 'thank Maya');
    await fireEvent(prompt(), 'keyPress', { nativeEvent: { key: 'Escape' } });
    await expect(popover()).resolves.toHaveProp('shown', false);
    expect(asked).toHaveLength(0);
    expect(body()).toHaveTextContent('', { exact: true });

    // A native click-outside dismissal retires Generate before an already-queued press arrives.
    await writingTool('Generate a Draft…');
    await fireEvent.changeText(prompt(), 'thank Maya');
    const outsideGenerate = queuedPress(
      'Generate a draft from this description',
    );
    const outsideClose = (await popover())!.props.onClose;
    await act(() => {
      outsideClose();
      outsideGenerate();
    });
    expect(asked).toHaveLength(0);
    expect(screen.queryByLabelText('Generated draft')).toBeNull();

    // The model reads only the trimmed prompt; the Draft stays as it is while the draft is reviewed.
    await fireEvent.changeText(body(), 'Hi Maya,  Best, Alex');
    await fireEvent(body(), 'selectionChange', {
      nativeEvent: { selection: { start: 9, end: 9 } },
    });
    const description = 'confirm Thursday’s lease signing';
    await writingTool('Generate a Draft…');
    await fireEvent.changeText(prompt(), ` ${description} `);
    await press('Generate a draft from this description');
    await expect(popover()).resolves.toHaveProp('shown', false);
    expect(asked[0]?.operation).toBe('rewrite');
    expect(parseJson(asked[0]!.input)).toStrictEqual({
      operation: 'generate',
      prompt: description,
    });
    await press('Cancel writing help');
    expect(cancelled).toStrictEqual([asked[0]?.request]);
    expect(body()).toHaveTextContent('Hi Maya,  Best, Alex', { exact: true });

    // Return in the prompt generates too, and Insert places the draft at the caret.
    await writingTool('Generate a Draft…');
    await fireEvent.changeText(prompt(), description);
    await fireEvent(prompt(), 'submitEditing');
    asked[1]?.answer.resolve('I can confirm the signing on Thursday.');
    await screen.findByText('I can confirm the signing on Thursday.');
    expect(screen.getByLabelText('Generated draft')).toBeOnTheScreen();
    expect(body()).toHaveTextContent('Hi Maya,  Best, Alex', { exact: true });
    await press('Insert this draft at the cursor');
    expect(body()).toHaveTextContent(
      'Hi Maya, I can confirm the signing on Thursday. Best, Alex',
      { exact: true },
    );
    expect(screen.queryByLabelText('Generated draft')).toBeNull();
    await press('Undo');
    expect(body()).toHaveTextContent('Hi Maya,  Best, Alex', { exact: true });

    // Discard closes a generated draft without inserting it.
    await writingTool('Generate a Draft…');
    await fireEvent.changeText(prompt(), description);
    await press('Generate a draft from this description');
    asked[2]?.answer.resolve('Thursday works.');
    await screen.findByText('Thursday works.');
    await press('Close this draft without inserting it');
    expect(screen.queryByText('Thursday works.')).toBeNull();
    expect(body()).toHaveTextContent('Hi Maya,  Best, Alex', { exact: true });

    // A prompt beyond the model's input bound is refused before the model is asked.
    await writingTool('Generate a Draft…');
    await fireEvent.changeText(prompt(), 'a'.repeat(6000));
    await press('Generate a draft from this description');
    await screen.findByText(
      'Describe what to write in fewer words. Up to 6,000 characters can be read.',
    );
    expect(asked).toHaveLength(3);

    // While a request runs, Escape in the body cancels it and closes the card.
    await writingTool('Generate a Draft…');
    await fireEvent.changeText(prompt(), description);
    await press('Generate a draft from this description');
    expect(body().props.keyDownEvents).toContainEqual(
      expect.objectContaining({ key: 'Escape' }),
    );
    await fireEvent(body(), 'keyDown', { nativeEvent: { key: 'Escape' } });
    expect(cancelled.at(-1)).toBe(asked[3]?.request);
    expect(screen.queryByLabelText('Cancel writing help')).toBeNull();
    expect(body()).toHaveTextContent('Hi Maya,  Best, Alex', { exact: true });

    // Cancel closes the card even while a Save that then fails is still storing the Draft.
    await writingTool('Generate a Draft…');
    await fireEvent.changeText(prompt(), description);
    await press('Generate a draft from this description');
    storage.hold();
    storage.setLocked(true);
    try {
      await saveAndClose();
      await press('Cancel writing help');
      expect(cancelled.at(-1)).toBe(asked[4]?.request);
      expect(screen.queryByLabelText('Cancel writing help')).toBeNull();
    } finally {
      storage.release();
    }
    await expect(
      screen.findByText(
        'This Draft could not be saved, so it stays open. Try again, or discard it.',
      ),
    ).resolves.toBeOnTheScreen();
    expect(screen.queryByLabelText('Cancel writing help')).toBeNull();
    expect(body()).toHaveTextContent('Hi Maya,  Best, Alex', { exact: true });
  });

  it('rewrites the body or a selection and applies it only after review as one undoable edit', async () => {
    expect.hasAssertions();
    const registration = account(connected(['alex@example.invalid']));
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    const { native, asked, cancelled } = scriptedDraftAssistance();
    await render(
      <AssistanceContext value={native}>
        <App
          drafts={createDrafts(storage.native, registration)}
          registration={registration}
        />
      </AssistanceContext>,
    );
    await press('New Message');
    await fireEvent.changeText(
      screen.getByLabelText('To'),
      'maya@example.com, ',
    );
    const recipient = screen.getByRole('button', {
      name: 'To: maya@example.com',
    });
    // Nothing to rewrite in an empty body.
    await expect(writingToolsItem('Rewrite')).resolves.toMatchObject({
      accessibilityLabel: 'Rewrite the message body',
      disabled: true,
    });
    const original = 'lets meet friday. thanks';
    await fireEvent.changeText(screen.getByLabelText('Message body'), original);
    const body = () => screen.getByLabelText('Message body');

    // With nothing selected, the whole authored body is rewritten.
    await writingTool('Rewrite');
    expect(asked[0]?.operation).toBe('rewrite');
    expect(parseJson(asked[0]!.input)).toStrictEqual({
      operation: 'rewrite',
      authoredText: original,
    });
    await screen.findByLabelText('Cancel writing help');
    asked[0]?.answer.resolve('Let us meet on Friday. Thanks!');
    await screen.findByText('Let us meet on Friday. Thanks!');
    // Every finished rewrite says what the checks cover and leave to the person.
    expect(screen.getByText('Kept: friday')).toBeOnTheScreen();
    expect(
      screen.getByText(
        'These checks compare details only. Read the rewrite for meaning, questions and commitments before you use it.',
      ),
    ).toBeOnTheScreen();
    const announce = jest.mocked(
      AccessibilityInfo.announceForAccessibilityWithOptions,
    );
    // VoiceOver hears the result after current speech, and a failure at once.
    expect(announce).toHaveBeenLastCalledWith(
      'Rewrite\nLet us meet on Friday. Thanks!',
      { queue: true },
    );
    // The Draft is unchanged until the result is applied.
    expect(body()).toHaveTextContent(original, { exact: true });
    await press('Replace your text with this rewrite');
    expect(body()).toHaveTextContent('Let us meet on Friday. Thanks!', {
      exact: true,
    });
    expect(screen.queryByLabelText('Rewrite of your text')).toBeNull();
    expect(recipient).toBeOnTheScreen();
    // One Undo restores the original text.
    await press('Undo');
    expect(body()).toHaveTextContent(original, { exact: true });

    // A selection is rewritten alone; keeping the original changes nothing.
    await fireEvent(body(), 'selectionChange', {
      nativeEvent: { selection: { start: 0, end: 17 } },
    });
    await expect(writingToolsItem('Rewrite')).resolves.toMatchObject({
      accessibilityLabel: 'Rewrite the selected text',
    });
    await writingTool('Rewrite');
    expect(parseJson(asked[1]!.input)).toStrictEqual({
      operation: 'rewrite',
      authoredText: 'lets meet friday.',
    });
    asked[1]?.answer.resolve('Shall we meet on Friday?');
    await screen.findByText('Shall we meet on Friday?');
    const replace = queuedPress('Replace your text with this rewrite');
    const keep = queuedPress('Keep your text and close this suggestion');
    await act(() => {
      keep();
      replace();
    });
    expect(screen.queryByText('Shall we meet on Friday?')).toBeNull();
    expect(body()).toHaveTextContent(original, { exact: true });

    // A refusal leaves the text unchanged and offers no retry.
    await writingTool('Rewrite');
    await act(async () => {
      asked[2]?.answer.reject(
        Object.assign(new Error('refused'), { code: 'refused' }),
      );
      await asked[2]?.answer.promise.catch(() => undefined);
    });
    await screen.findByText(
      'This request cannot be answered. Your text is unchanged.',
    );
    expect(
      jest.mocked(AccessibilityInfo.announceForAccessibility),
    ).toHaveBeenLastCalledWith(
      'This request cannot be answered. Your text is unchanged.',
    );
    expect(screen.queryByLabelText('Try Again to get writing help')).toBeNull();
    await press('Keep your text and close this suggestion');

    // The running card shows its marker over the progress; Cancel stops the native request and
    // closes the card with the Draft unchanged.
    await writingTool('Rewrite');
    expect(screen.getByLabelText('Rewrite · On device')).toBeOnTheScreen();
    expect(screen.getByText('Rewriting on this Mac…')).toBeOnTheScreen();
    await press('Cancel writing help');
    expect(cancelled).toStrictEqual([asked[3]?.request]);
    expect(screen.queryByLabelText('Rewrite of your text')).toBeNull();
    expect(body()).toHaveTextContent(original, { exact: true });
    await writingTool('Rewrite');
    expect(asked).toHaveLength(5);

    // Editing the Draft while a rewrite is pending makes it stale: it is cancelled, its late
    // result is never offered, and the panel says so.
    await fireEvent.changeText(body(), 'lets meet saturday. thanks');
    expect(screen.queryByLabelText('Rewrite of your text')).toBeNull();
    expect(cancelled).toStrictEqual([asked[3]?.request, asked[4]?.request]);
    const dropped =
      'Your Draft changed while this rewrite was being made, so it wasn’t used. Your text is as you left it.';
    expect(screen.getByText(dropped)).toBeOnTheScreen();
    expect(screen.getByLabelText('Rewrite · On device')).toBeOnTheScreen();
    expect(
      jest.mocked(AccessibilityInfo.announceForAccessibility),
    ).toHaveBeenLastCalledWith(dropped);
    asked[4]?.answer.resolve('Too late.');
    await expect(
      screen.findByRole('button', { name: 'Writing tools' }),
    ).resolves.toBeOnTheScreen();
    expect(screen.queryByText('Too late.')).toBeNull();
    expect(body()).toHaveTextContent('lets meet saturday. thanks', {
      exact: true,
    });
    // Rewrite Again starts over from the current text and selection, as the menu does; a shown
    // result is dropped the same way.
    await press('Rewrite your current text again');
    expect(screen.queryByText(dropped)).toBeNull();
    expect(parseJson(asked[5]!.input)).toStrictEqual({
      operation: 'rewrite',
      authoredText: 'lets meet saturda',
    });
    asked[5]?.answer.resolve('Let us meet on Saturday.');
    await screen.findByText('Let us meet on Saturday.');
    await fireEvent.changeText(body(), 'lets meet sunday. thanks');
    expect(screen.queryByText('Let us meet on Saturday.')).toBeNull();
    expect(screen.getByText(dropped)).toBeOnTheScreen();
    // With no text left to rewrite, Rewrite Again is unavailable, as in the menu.
    await fireEvent.changeText(body(), ' ');
    expect(
      screen.getByLabelText('Rewrite your current text again'),
    ).toBeDisabled();
    await fireEvent.changeText(body(), 'lets meet sunday. thanks');
    await press('Close this notice');
    expect(screen.queryByText(dropped)).toBeNull();
    // A failure has no result to drop, so an edit just closes it.
    await writingTool('Rewrite');
    await act(async () => {
      asked[6]?.answer.reject(new Error('failed'));
      await asked[6]?.answer.promise.catch(() => undefined);
    });
    await screen.findByText(
      'The suggestion didn’t finish. Your text is unchanged. Choose Try Again to get writing help.',
    );
    await fireEvent.changeText(body(), 'lets meet monday. thanks');
    expect(
      screen.queryByText(
        'The suggestion didn’t finish. Your text is unchanged. Choose Try Again to get writing help.',
      ),
    ).toBeNull();
    expect(screen.queryByText(dropped)).toBeNull();

    // Account replacement retires the composer and its pending assistance, even with the same mailbox.
    await writingTool('Rewrite');
    const oldWritingTools = queuedPress('Writing tools', 'onSelect');
    await act(() => {
      registration.change({
        ...connected(['alex@example.invalid']),
        productAccountId: 'replacement-product-account',
      });
    });
    await act(() => {
      oldWritingTools({ nativeEvent: { id: 'rewrite' } });
    });
    asked[7]?.answer.resolve('Late for the old account.');
    await act(async () => {
      await asked[7]?.answer.promise;
    });
    expect(screen.queryByLabelText('Message body')).toBeNull();
    expect(screen.queryByText('Late for the old account.')).toBeNull();
    expect(asked).toHaveLength(8);
    expect(cancelled).toStrictEqual([
      asked[3]?.request,
      asked[4]?.request,
      asked[7]?.request,
    ]);
  });

  it('uses live request state when Cancel or Retry precedes a body edit before rendering', async () => {
    expect.hasAssertions();
    const registration = account(connected(['alex@example.invalid']));
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    const { native, asked } = scriptedDraftAssistance();
    await render(
      <AssistanceContext value={native}>
        <App
          drafts={createDrafts(storage.native, registration)}
          registration={registration}
        />
      </AssistanceContext>,
    );
    await press('New Message');
    const body = () => screen.getByLabelText('Message body');
    await fireEvent.changeText(body(), 'lets meet monday. thanks');
    const dropped =
      'Your Draft changed while this rewrite was being made, so it wasn’t used. Your text is as you left it.';
    await writingTool('Rewrite');
    const cancel = queuedPress('Cancel writing help');
    const edit = body().props.onChangeText;
    await act(() => {
      cancel();
      edit('lets meet tuesday. thanks');
    });
    expect(screen.queryByText(dropped)).toBeNull();
    await writingTool('Rewrite');
    await act(async () => {
      asked[1]?.answer.reject(
        Object.assign(new Error('needs-clarification'), {
          code: 'needs-clarification',
        }),
      );
      await asked[1]?.answer.promise.catch(() => undefined);
    });
    const retry = queuedPress('Try Again to get writing help');
    await act(() => {
      retry();
      edit('lets meet wednesday. thanks');
    });
    expect(screen.getByText(dropped)).toBeOnTheScreen();
    expect(body()).toHaveTextContent('lets meet wednesday. thanks', {
      exact: true,
    });
    const oldRewrite = queuedPress('Rewrite your current text again');
    const close = queuedPress('Close this notice');
    await act(() => {
      close();
      oldRewrite();
    });
    expect(screen.queryByLabelText('Cancel writing help')).toBeNull();
    await act(() => {
      oldRewrite();
    });
    expect(screen.queryByLabelText('Cancel writing help')).toBeNull();
  });

  it('says an unexplained failed rewrite didn’t finish, and asks again on Try Again', async () => {
    expect.hasAssertions();
    const logged = jest.spyOn(console, 'error').mockReturnValue(undefined);
    const registration = account(connected(['alex@example.invalid']));
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    const { native, asked } = scriptedDraftAssistance();
    try {
      await render(
        <AssistanceContext value={native}>
          <App
            drafts={createDrafts(storage.native, registration)}
            registration={registration}
          />
        </AssistanceContext>,
      );
      await press('New Message');
      const original = 'lets meet friday. thanks';
      const body = () => screen.getByLabelText('Message body');
      await fireEvent.changeText(body(), original);
      const announce = jest.mocked(AccessibilityInfo.announceForAccessibility);
      announce.mockClear();
      const failure =
        'The suggestion didn’t finish. Your text is unchanged. Choose Try Again to get writing help.';
      await writingTool('Rewrite');
      await act(async () => {
        asked[0]?.answer.reject(new Error('rewrite stopped'));
        await asked[0]?.answer.promise.catch(() => undefined);
      });
      await expect(screen.findByText(failure)).resolves.toBeOnTheScreen();
      expect(announce.mock.calls).toStrictEqual([[failure]]);
      expect(body()).toHaveTextContent(original, { exact: true });
      await press('Try Again to get writing help');
      expect(asked).toHaveLength(2);
      expect(asked[1]?.input).toBe(asked[0]?.input);
      asked[1]?.answer.resolve('Let us meet on Friday. Thanks!');
      await expect(
        screen.findByText('Let us meet on Friday. Thanks!'),
      ).resolves.toBeOnTheScreen();
      expect(screen.queryByText(failure)).toBeNull();
    } finally {
      logged.mockRestore();
    }
  });

  it('asks for a clearer original when a rewrite needs clarification, leaving the Draft and Undo alone', async () => {
    expect.hasAssertions();
    const registration = account(connected(['alex@example.invalid']));
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    const { native, asked } = scriptedDraftAssistance();
    await render(
      <AssistanceContext value={native}>
        <App
          drafts={createDrafts(storage.native, registration)}
          registration={registration}
        />
      </AssistanceContext>,
    );
    await press('New Message');
    const body = () => screen.getByLabelText('Message body');
    await fireEvent.changeText(body(), 'see you then');
    await fireEvent.changeText(body(), 'see you then. or the other one');
    const clarification =
      'Couldn’t rewrite this. Your Draft is unchanged — edit your original to make it clearer, then try again.';
    const dropped =
      'Your Draft changed while this rewrite was being made, so it wasn’t used. Your text is as you left it.';
    const clarify = async (index: number) => {
      await act(async () => {
        asked[index]?.answer.reject(
          Object.assign(new Error('needs-clarification'), {
            code: 'needs-clarification',
          }),
        );
        await asked[index]?.answer.promise.catch(() => undefined);
      });
    };
    const announce = jest.mocked(AccessibilityInfo.announceForAccessibility);
    announce.mockClear();
    await writingTool('Shorten Text');
    await clarify(0);
    await expect(screen.findByText(clarification)).resolves.toBeOnTheScreen();
    expect(announce.mock.calls).toStrictEqual([[clarification]]);
    expect(screen.getByText('Rewrite · Shorter · On device')).toBeOnTheScreen();
    expect(screen.queryByLabelText(/^Replace your text/u)).toBeNull();
    expect(
      screen.queryByLabelText('Keep your text and close this suggestion'),
    ).toBeNull();
    expect(body()).toHaveTextContent('see you then. or the other one', {
      exact: true,
    });

    // Try Again asks for the same text again; Close leaves the Draft and its Undo history as they
    // were.
    await press('Try Again to get writing help');
    expect(asked).toHaveLength(2);
    expect(asked[1]?.input).toBe(asked[0]?.input);
    await clarify(1);
    await press('Close this notice');
    expect(screen.queryByText(clarification)).toBeNull();
    await press('Undo');
    expect(body()).toHaveTextContent('see you then', { exact: true });

    // A Draft edit closes the card without the stale-result card.
    await writingTool('Shorten Text');
    await clarify(2);
    await screen.findByText(clarification);
    await fireEvent.changeText(body(), 'see you then, Saturday');
    expect(screen.queryByText(clarification)).toBeNull();
    expect(screen.queryByText(dropped)).toBeNull();
  });

  it('flags the details a rewrite changed and applies it only when chosen with its changes', async () => {
    expect.hasAssertions();
    const registration = account(connected(['alex@example.invalid']));
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    const { native, asked } = scriptedDraftAssistance();
    await render(
      <AssistanceContext value={native}>
        <App
          drafts={createDrafts(storage.native, registration)}
          registration={registration}
        />
      </AssistanceContext>,
    );
    await press('New Message');
    const original =
      'Dinner at 8 pm on Saturday. Pay the €40 deposit by 5:30 at https://example.com/r/4821.';
    const rewrite =
      'Dinner at 8 pm on Saturday, 1 Nov. Pay the €45 deposit at https://example.com/r/4812. Ask reservas@example.com.';
    await fireEvent.changeText(screen.getByLabelText('Message body'), original);
    const body = () => screen.getByLabelText('Message body');

    await writingTool('Rewrite');
    asked[0]?.answer.resolve(rewrite);
    await screen.findByText(rewrite);
    const differ =
      '5 details differ from your original. Compare them before using this rewrite.';
    expect(screen.getByText(differ)).toBeOnTheScreen();
    expect(
      jest.mocked(AccessibilityInfo.announceForAccessibilityWithOptions),
    ).toHaveBeenLastCalledWith(`Rewrite\n${rewrite}\n${differ}`, {
      queue: true,
    });
    // Each row reads as one text element: the detail, both versions and what happened to it.
    for (const row of [
      'Date. Original: Saturday. Rewrite: Saturday, 1 Nov. Can’t confirm it’s the same date',
      'Amount. Original: €40. Rewrite: €45. Changed',
      'Time. Original: 5:30. Rewrite: —. Removed',
      'Link. Original: https://example.com/r/4821. Rewrite: https://example.com/r/4812. Link goes somewhere else',
      'Email address. Original: —. Rewrite: reservas@example.com. Added',
    ]) {
      expect(screen.getByRole('text', { name: row })).toBeOnTheScreen();
    }
    expect(screen.getByText('Kept: 8 pm')).toBeOnTheScreen();
    // A rewrite with changed details is never applied by the plain Replace action.
    expect(
      screen.queryByLabelText('Replace your text with this rewrite'),
    ).toBeNull();
    expect(body()).toHaveTextContent(original, { exact: true });
    // Keep Original takes the accent tint; neither button answers Return, which the body keeps.
    expect(
      screen.getByLabelText('Keep your text and close this suggestion').props,
    ).toMatchObject({ tint: expect.any(Number), returnKey: false });
    expect(
      screen.getByLabelText(
        'Replace your text with this rewrite, including its changed details',
      ).props,
    ).toMatchObject({ returnKey: false });

    // Keeping the original changes nothing; applying the changes is a separate, explicit choice.
    await press('Keep your text and close this suggestion');
    expect(body()).toHaveTextContent(original, { exact: true });
    await writingTool('Rewrite');
    asked[1]?.answer.resolve(rewrite);
    await press(
      'Replace your text with this rewrite, including its changed details',
    );
    expect(body()).toHaveTextContent(rewrite, { exact: true });
    await press('Undo');
    expect(body()).toHaveTextContent(original, { exact: true });
  });

  it('announces a Draft language list that fails again after Try Again', async () => {
    expect.hasAssertions();
    const logged = jest.spyOn(console, 'error').mockReturnValue(undefined);
    const busy = new Error('Translation is busy');
    const registration = account(connected(['alex@example.invalid']));
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    const translation: NativeTranslation = {
      translationLanguages: jest
        .fn<ReturnType<NativeTranslation['translationLanguages']>, []>()
        .mockRejectedValueOnce(busy)
        .mockRejectedValueOnce(busy)
        .mockResolvedValueOnce([{ code: 'en', name: 'English' }]),
      translate: () => Promise.reject(new Error('unused')),
      cancel: () => Promise.resolve(null),
    };
    const announce = jest.mocked(AccessibilityInfo.announceForAccessibility);
    announce.mockClear();
    try {
      await render(
        <TranslationContext value={translation}>
          <App
            drafts={createDrafts(storage.native, registration)}
            registration={registration}
          />
        </TranslationContext>,
      );
      await press('New Message');
      await fireEvent.changeText(
        screen.getByLabelText('Message body'),
        'Nos vemos el viernes.',
      );
      await fireEvent(
        screen.getByLabelText('Message body'),
        'selectionChange',
        {
          nativeEvent: { selection: { start: 0, end: 21 } },
        },
      );
      // Opening a Draft stays quiet; the menu itself names the failure.
      await press('Writing tools');
      expect(submenuItems('Translate To')).toContainEqual(
        expect.objectContaining({
          title:
            'Translation languages didn’t load. Choose Try Again to load them again.',
          disabled: true,
        }),
      );
      expect(announce).not.toHaveBeenCalled();
      await chooseSubmenuItem('Translate To', 'Try Again');
      await waitFor(() => {
        expect(announce.mock.calls).toStrictEqual([
          [
            'Translation languages didn’t load. Choose Try Again to load them again.',
          ],
        ]);
      });

      await writingTool('Translate To', 'Try Again');
      await press('Writing tools');
      expect(submenuItems('Translate To').map(({ title }) => title)).toContain(
        'English',
      );
      await dismissMenu();
      expect(announce.mock.calls).toStrictEqual([
        [
          'Translation languages didn’t load. Choose Try Again to load them again.',
        ],
      ]);
    } finally {
      logged.mockRestore();
    }
  });

  it('offers Draft assistance only while enabled and retires a pending request when it turns off', async () => {
    expect.hasAssertions();
    const registration = account(connected(['alex@example.invalid']));
    const drafts = createDrafts(
      createSyntheticDrafts(() => 'synthetic-product-account').native,
      registration,
    );
    const { native, asked, cancelled } = scriptedDraftAssistance();
    const translation: NativeTranslation = {
      translationLanguages: () => Promise.resolve([]),
      translate: () => Promise.reject(new Error('unused')),
      cancel: () => Promise.resolve(null),
    };
    const owner = 'synthetic-product-account';
    const enablement = createMailAssistanceEnablement({
      mailAssistance: () => Promise.resolve({ owner, profiles: [] }),
      setMailAssistance: (account, profiles) =>
        Promise.resolve({ owner: account, profiles }),
    });
    await enablement.load(owner);
    await render(
      <MailAssistanceContext value={enablement}>
        <MailAssistanceGate
          account={owner}
          assistance={native}
          translation={translation}>
          <App
            drafts={drafts}
            registration={registration}
          />
        </MailAssistanceGate>
      </MailAssistanceContext>,
    );
    await press('New Message');
    await fireEvent.changeText(
      screen.getByLabelText('Message body'),
      'lets meet friday. thanks',
    );
    expect(screen.queryByRole('button', { name: 'Writing tools' })).toBeNull();

    await act(async () => {
      await enablement.setEnabled(owner, 'default', true);
    });
    await writingTool('Rewrite');
    await screen.findByLabelText('Cancel writing help');
    // Turning it off cancels the request and closes its panel.
    await act(async () => {
      const off = enablement.setEnabled(owner, 'default', false);
      // Cancellation precedes both storage completion and React's hidden-panel commit.
      expect(cancelled).toStrictEqual([asked[0]?.request]);
      fireEvent(
        screen.getByRole('button', { name: 'Writing tools' }),
        'select',
        {
          nativeEvent: { id: 'rewrite' },
        },
      );
      await off;
    });
    expect(cancelled).toStrictEqual([asked[0]?.request]);
    expect(screen.queryByLabelText('Cancel writing help')).toBeNull();
    // Turning it on again offers the action without restarting the retired request.
    await act(async () => {
      await enablement.setEnabled(owner, 'default', true);
    });
    await expect(writingToolsItem('Rewrite')).resolves.toMatchObject({
      disabled: false,
    });
    expect(screen.queryByLabelText('Cancel writing help')).toBeNull();
    expect(asked).toHaveLength(1);

    // Turning assistance off also destroys an unfinished prompt instead of reopening it on On.
    await writingTool('Generate a Draft…');
    await fireEvent.changeText(
      screen.getByLabelText('What to write'),
      'thank Maya',
    );
    const disabledGenerate = queuedPress(
      'Generate a draft from this description',
    );
    await act(async () => {
      await enablement.setEnabled(owner, 'default', false);
    });
    await act(async () => {
      await enablement.setEnabled(owner, 'default', true);
    });
    expect(screen.queryByLabelText('What to write')).toBeNull();
    await act(() => {
      disabledGenerate();
    });
    expect(asked).toHaveLength(1);
    await writingTool('Generate a Draft…');
    expect(screen.getByLabelText('What to write')).toHaveProp('value', '');
    expect(asked).toHaveLength(1);
  });

  it('keeps the sender Profile’s consent after the open Draft is removed elsewhere', async () => {
    expect.hasAssertions();
    const registration = account({
      ...connected(['alex@example.invalid']),
      mailboxes: JSON.stringify([
        {
          id: alex,
          address: 'alex@example.invalid',
          state: 'connected',
          profile: 'work',
        },
      ]),
    });
    const drafts = createDrafts(
      createSyntheticDrafts(() => 'synthetic-product-account').native,
      registration,
    );
    const { native } = scriptedDraftAssistance();
    const translation: NativeTranslation = {
      translationLanguages: () => Promise.resolve([]),
      translate: () => Promise.reject(new Error('unused')),
      cancel: () => Promise.resolve(null),
    };
    const owner = 'synthetic-product-account';
    const enablement = createMailAssistanceEnablement({
      mailAssistance: () => Promise.resolve({ owner, profiles: ['default'] }),
      setMailAssistance: (account, profiles) =>
        Promise.resolve({ owner: account, profiles }),
    });
    await enablement.load(owner);
    await render(
      <MailAssistanceContext value={enablement}>
        <MailAssistanceGate
          account={owner}
          assistance={native}
          translation={translation}>
          <App
            drafts={drafts}
            registration={registration}
            profile="work"
          />
        </MailAssistanceGate>
      </MailAssistanceContext>,
    );
    await press('New Message');
    await fireEvent.changeText(
      screen.getByLabelText('Message body'),
      'lets meet friday. thanks',
    );
    await expect(writingToolsItem('Rewrite')).resolves.toBeUndefined();
    const stored = draftsOf(drafts.getSnapshot()).map(({ id }) => id);
    expect(stored).toHaveLength(1);
    await act(() => Promise.all(stored.map((id) => drafts.discard(id))));
    // The kept editor still answers to the Work Profile, not the Default one.
    expect(screen.getByLabelText('Message body')).toBeDefined();
    await expect(writingToolsItem('Rewrite')).resolves.toBeUndefined();
  });

  it('follows the shown sender’s Profile, saved or not, after the Draft is removed elsewhere', async () => {
    expect.hasAssertions();
    const owned = (alexProfile: string, otherProfile: string) => ({
      ...connected(['alex@example.invalid', 'other@example.invalid']),
      mailboxes: JSON.stringify([
        {
          id: alex,
          address: 'alex@example.invalid',
          state: 'connected',
          profile: alexProfile,
        },
        {
          id: other,
          address: 'other@example.invalid',
          state: 'connected',
          profile: otherProfile,
        },
      ]),
    });
    const registration = account(owned('work', 'work'));
    const drafts = createDrafts(
      createSyntheticDrafts(() => 'synthetic-product-account').native,
      registration,
    );
    const { native } = scriptedDraftAssistance();
    const translation: NativeTranslation = {
      translationLanguages: () => Promise.resolve([]),
      translate: () => Promise.reject(new Error('unused')),
      cancel: () => Promise.resolve(null),
    };
    const owner = 'synthetic-product-account';
    const enablement = createMailAssistanceEnablement({
      mailAssistance: () =>
        Promise.resolve({ owner, profiles: ['default', 'personal'] }),
      setMailAssistance: (account, profiles) =>
        Promise.resolve({ owner: account, profiles }),
    });
    await enablement.load(owner);
    await render(
      <MailAssistanceContext value={enablement}>
        <MailAssistanceGate
          account={owner}
          assistance={native}
          translation={translation}>
          <App
            drafts={drafts}
            registration={registration}
            profile="work"
          />
        </MailAssistanceGate>
      </MailAssistanceContext>,
    );
    await press('New Message');
    await fireEvent.changeText(
      screen.getByLabelText('Message body'),
      'lets meet friday. thanks',
    );
    const stored = draftsOf(drafts.getSnapshot());
    expect(stored.map(({ connection }) => connection)).toStrictEqual([alex]);
    // An unsaved sender change, then the stored Draft is removed elsewhere.
    await press('Send from alex@example.invalid');
    await chooseMenuItem('other@example.invalid');
    await act(() => Promise.all(stored.map(({ id }) => drafts.discard(id))));
    // Moving the stored sender's mailbox grants nothing to the Work sender shown.
    await act(async () => {
      registration.change(owned('personal', 'work'));
    });
    await expect(writingToolsItem('Rewrite')).resolves.toBeUndefined();
    // Moving the shown sender's mailbox applies its new Profile's consent.
    await act(async () => {
      registration.change(owned('work', 'personal'));
    });
    await expect(writingToolsItem('Rewrite')).resolves.toBeDefined();
    // Removing the shown sender's mailbox leaves no Profile, so not the Default one's consent.
    await act(async () => {
      registration.change({
        ...connected(['alex@example.invalid']),
        mailboxes: JSON.stringify([
          {
            id: alex,
            address: 'alex@example.invalid',
            state: 'connected',
            profile: 'work',
          },
        ]),
      });
    });
    await expect(writingToolsItem('Rewrite')).resolves.toBeUndefined();
  });

  it('answers to the next opened Draft’s sender Profile after the last one is removed', async () => {
    expect.hasAssertions();
    const registration = account({
      ...connected(['alex@example.invalid', 'other@example.invalid']),
      mailboxes: JSON.stringify([
        {
          id: alex,
          address: 'alex@example.invalid',
          state: 'connected',
          profile: 'work',
        },
        {
          id: other,
          address: 'other@example.invalid',
          state: 'connected',
          profile: 'personal',
        },
      ]),
    });
    const drafts = createDrafts(
      createSyntheticDrafts(() => 'synthetic-product-account').native,
      registration,
    );
    await drafts.load();
    const work = await drafts.create({
      id: alex,
      address: 'alex@example.invalid',
    });
    const personal = await drafts.create({
      id: other,
      address: 'other@example.invalid',
    });
    ok(work);
    ok(personal);
    const mailboxes = createMailboxes(
      syntheticConnections({
        [alex]: createSyntheticGmail({ messages: 1 }),
        [other]: createSyntheticGmail({
          address: 'other@example.invalid',
          messages: 1,
        }),
      }),
      registration,
    );
    const { native } = scriptedDraftAssistance();
    const translation: NativeTranslation = {
      translationLanguages: () => Promise.resolve([]),
      translate: () => Promise.reject(new Error('unused')),
      cancel: () => Promise.resolve(null),
    };
    const owner = 'synthetic-product-account';
    const enablement = createMailAssistanceEnablement({
      mailAssistance: () => Promise.resolve({ owner, profiles: ['personal'] }),
      setMailAssistance: (account, profiles) =>
        Promise.resolve({ owner: account, profiles }),
    });
    await enablement.load(owner);
    // One mounted composer that the window switches from Draft to Draft.
    const view = (id: string) => (
      <MailAssistanceContext value={enablement}>
        <MailAssistanceGate
          account={owner}
          assistance={native}
          translation={translation}>
          <AccountContext
            value={{
              mailboxes: mailboxesOf(registration.getSnapshot().snapshot),
              openAccount: ignore,
              authorizeMailbox: () => Promise.resolve(),
              refreshInbox: (load) => load(),
              account: owner,
              profiles: [],
              createProfile: () => Promise.resolve(undefined),
              chooseFolders: () => Promise.resolve(true),
            }}>
            <InboxProvider
              drafts={drafts}
              mailboxes={mailboxes}>
              <DraftComposer
                id={id}
                onClose={ignore}
                onRebind={ignore}
              />
            </InboxProvider>
          </AccountContext>
        </MailAssistanceGate>
      </MailAssistanceContext>
    );
    const app = await render(view(work));
    await fireEvent.changeText(
      await screen.findByLabelText('Message body'),
      'lets meet friday. thanks',
    );
    await expect(writingToolsItem('Rewrite')).resolves.toBeUndefined();
    await act(() => drafts.discard(work));
    await app.rerender(view(personal));
    await fireEvent.changeText(
      await screen.findByLabelText('Message body'),
      'lets meet saturday. thanks',
    );
    // The Personal Profile's consent now applies, not the removed Work Draft's.
    await expect(writingToolsItem('Rewrite')).resolves.toBeDefined();
    // Removing this Draft too keeps the editor on Personal, not the Default Profile.
    await act(() => drafts.discard(personal));
    expect(screen.getByLabelText('Message body')).toBeDefined();
    await expect(writingToolsItem('Rewrite')).resolves.toBeDefined();
  });

  it.each([
    { profiles: ['default'], offered: false },
    { profiles: ['default', 'personal'], offered: true },
  ])(
    'applies the sender Profile’s consent and retires its request on a move with destination consent $offered',
    async ({ profiles, offered }) => {
      expect.hasAssertions();
      const owned = (profile: string) => ({
        ...connected(['alex@example.invalid']),
        mailboxes: JSON.stringify([
          {
            id: alex,
            address: 'alex@example.invalid',
            state: 'connected',
            profile,
          },
        ]),
      });
      const registration = account(owned('work'));
      const drafts = createDrafts(
        createSyntheticDrafts(() => 'synthetic-product-account').native,
        registration,
      );
      const { native, asked, cancelled } = scriptedDraftAssistance();
      const translation: NativeTranslation = {
        translationLanguages: () => Promise.resolve([]),
        translate: () => Promise.reject(new Error('unused')),
        cancel: () => Promise.resolve(null),
      };
      const owner = 'synthetic-product-account';
      const enablement = createMailAssistanceEnablement({
        mailAssistance: () =>
          Promise.resolve({
            owner,
            profiles,
          }),
        setMailAssistance: (account, profiles) =>
          Promise.resolve({ owner: account, profiles }),
      });
      await enablement.load(owner);
      await render(
        <MailAssistanceContext value={enablement}>
          <MailAssistanceGate
            account={owner}
            assistance={native}
            translation={translation}>
            <App
              drafts={drafts}
              registration={registration}
              profile="work"
            />
          </MailAssistanceGate>
        </MailAssistanceContext>,
      );
      await press('New Message');
      await fireEvent.changeText(
        screen.getByLabelText('Message body'),
        'lets meet friday. thanks',
      );
      // The Default Profile's consent does not reach a Draft sending from the Work Profile.
      await expect(writingToolsItem('Rewrite')).resolves.toBeUndefined();
      await act(async () => {
        await enablement.setEnabled(owner, 'work', true);
      });
      await writingTool('Rewrite');
      await screen.findByLabelText('Cancel writing help');

      // An unfinished prompt belongs to this Profile too, even when the destination permits it.
      await writingTool('Generate a Draft…');
      await fireEvent.changeText(
        screen.getByLabelText('What to write'),
        'thank Maya',
      );
      const movedGenerate = queuedPress(
        'Generate a draft from this description',
      );
      // A move retires the request even when the destination Profile also permits assistance.
      await act(async () => {
        registration.change(owned('personal'));
      });
      expect(cancelled).toStrictEqual([asked[0]?.request]);
      expect(screen.queryByLabelText('Cancel writing help')).toBeNull();
      expect(screen.queryByLabelText('What to write')).toBeNull();
      await act(() => {
        movedGenerate();
      });
      expect(asked).toHaveLength(1);
      expect((await writingToolsItem('Rewrite')) !== undefined).toBe(offered);
      // A later edit cannot drop the request already retired by the Profile move.
      await fireEvent.changeText(
        screen.getByLabelText('Message body'),
        'lets meet saturday. thanks',
      );
      expect(
        screen.queryByText(
          'Your Draft changed while this rewrite was being made, so it wasn’t used. Your text is as you left it.',
        ),
      ).toBeNull();
      expect(screen.getByLabelText('Message body')).toHaveTextContent(
        'lets meet saturday. thanks',
        { exact: true },
      );
    },
  );
  /* oxlint-enable vitest/max-expects */
});

// The reader and composer of one window, with a Downloaded Attachment to attach.
function ReaderApp({
  registration,
  drafts,
  gmail,
  message,
  senders,
  mailboxes: providedMailboxes,
}: {
  readonly registration: ReturnType<typeof account>;
  readonly drafts: ReturnType<typeof createDrafts>;
  readonly gmail: ReturnType<typeof createSyntheticGmail>;
  readonly message: string;
  readonly senders?: ReturnType<typeof mailboxesOf>;
  readonly mailboxes?: MailboxList;
}) {
  const { snapshot } = useSyncExternalStore(
    registration.subscribe,
    registration.getSnapshot,
  );
  const mailboxes = useMemo(
    () =>
      providedMailboxes ??
      createMailboxes(syntheticConnections({ [alex]: gmail }), registration),
    [gmail, registration, providedMailboxes],
  );
  const [composing, setComposing] = useState<string>();
  return (
    <AccountContext
      value={{
        mailboxes: senders ?? mailboxesOf(snapshot),
        openAccount: ignore,
        authorizeMailbox: () => Promise.resolve(),
        refreshInbox: (load) => load(),
        account: 'synthetic-product-account',
        profiles: [],
        createProfile: () => Promise.resolve(undefined),
        chooseFolders: () => Promise.resolve(true),
      }}>
      <InboxProvider
        drafts={drafts}
        mailboxes={mailboxes}>
        <Inbox
          composing={composing}
          onCompose={setComposing}
          onSelect={ignore}
          selected={undefined}
        />
        {composing === undefined ? (
          <View testID="message-reader">
            <MessageDetail
              id={message}
              mailbox={alex}
              onCompose={setComposing}
            />
          </View>
        ) : (
          <DraftComposer
            id={composing}
            onClose={() => {
              setComposing(undefined);
            }}
            onRebind={setComposing}
          />
        )}
      </InboxProvider>
    </AccountContext>
  );
}

describe('adding files and images to a Draft', () => {
  /* oxlint-disable vitest/max-expects -- Each journey proves one asset path end to end. */
  it('refuses image-containing translations and preserves assets when translating surrounding text', async () => {
    expect.hasAssertions();
    const registration = account(connected(['alex@example.invalid']));
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    const drafts = createDrafts(storage.native, registration);
    const inputs: string[] = [];
    const answers = new Map([
      ['Hola', 'Hello'],
      ['mundo', 'world'],
    ]);
    const translation: NativeTranslation = {
      translationLanguages: () =>
        Promise.resolve([{ code: 'en', name: 'English' }]),
      translate: (_request, input) => {
        inputs.push(input);
        return Promise.resolve({
          source: 'es',
          text: answers.get(input),
        });
      },
      cancel: () => Promise.resolve(null),
    };
    const app = await render(
      <TranslationContext value={translation}>
        <App
          drafts={drafts}
          registration={registration}
        />
      </TranslationContext>,
    );
    await press('New Message');
    await fireEvent.changeText(
      screen.getByLabelText('Message body'),
      'Hola mundo',
    );
    const select = async (start: number, end: number) => {
      await fireEvent(
        screen.getByLabelText('Message body'),
        'selectionChange',
        {
          nativeEvent: { selection: { start, end } },
        },
      );
    };
    await select(5, 5);
    storage.addFile('file:///chart.png', 'chart');
    storage.pickNext('photos', [
      { uri: 'file:///chart.png', name: 'chart.png', type: 'image/png' },
    ]);
    await press('Insert Image…');
    await expect(
      screen.findByLabelText('Inline image chart.png'),
    ).resolves.toHaveProp('source', {
      uri: `data:image/png;base64,${btoa('chart')}`,
    });
    const before = shownBody();
    const guidance =
      'Select text without inline images to translate. Your images are unchanged.';
    // Neither a mixed selection nor an image alone starts a native request or changes the Draft.
    for (const [start, end] of [
      [0, 11],
      [5, 6],
    ] as const) {
      await select(start, end);
      await writingTool('Translate To', 'English');
      await screen.findByText(guidance);
      expect(shownBody()).toStrictEqual(before);
      await press('Keep the original text and close the translation');
    }
    expect(inputs).toStrictEqual([]);
    // Text entirely before and after the image still translates and keeps its reference.
    for (const [start, end] of [
      [0, 4],
      [7, 12],
    ] as const) {
      await select(start, end);
      await writingTool('Translate To', 'English');
      await screen.findByLabelText(
        'Replace the selected text with this translation',
      );
      await press('Replace the selected text with this translation');
    }
    expect(inputs).toStrictEqual(['Hola', 'mundo']);
    expect(screen.getByLabelText('Message body')).toHaveTextContent(
      'Hello \uFFFCworld',
      { exact: true },
    );
    await press('Undo');
    expect(screen.getByLabelText('Message body')).toHaveTextContent(
      'Hello \uFFFCmundo',
      { exact: true },
    );
    await press('Redo');
    await saveAndClose();
    await app.unmount();
    storage.relaunch();
    const reopened = createDrafts(storage.native, registration);
    await reopened.load();
    const [saved] = draftsOf(reopened.getSnapshot());
    ok(saved, 'Expected the saved Draft');
    expect(saved.body).toHaveLength(1);
    const [image, ...others] = imagesOf(textOf(saved.body));
    expect(others).toStrictEqual([]);
    ok(image?.state === 'complete', 'Expected the complete saved inline image');
    await expect(reopened.readAsset(image)).resolves.toMatchObject({
      kind: 'ready',
    });
  });

  it('shows an inline image at the size chosen from its row’s Image Size menu, each choice one Undo step (#2696)', async () => {
    expect.hasAssertions();
    const image = (id: string, name: string) =>
      ({
        text: imageCharacter,
        image: { id, name, type: 'image/png', state: 'cancelled' },
      }) as const;
    const photo = image('photo0001', 'photo.png');
    const { drafts, id } = await composeWithTemplates((draft) => ({
      ...draft,
      body: [{ kind: 'paragraph', spans: [photo] }],
      quoted: [
        { kind: 'paragraph', spans: [image('quoted0001', 'quoted.png')] },
      ],
    }));
    const row = () => screen.getByLabelText(/^photo\.png, /u);
    expect(assetMenuOf(row()).sections).toMatchObject([
      {
        items: [
          {
            title: 'Image Size',
            items: [
              { title: 'Small · 320 px', checked: false },
              { title: 'Medium · 640 px', checked: false },
              { title: 'Large · 1024 px', checked: false },
              { title: 'Original', checked: true },
            ],
          },
        ],
      },
      { items: [{ title: 'Remove Image', destructive: true }] },
    ]);
    await chooseSize(row(), 'Medium · 640 px');
    expect(checkedSizes(row())).toStrictEqual(['Medium · 640 px']);
    // Choosing the current size again is not an edit, so one Undo returns to Original.
    await chooseSize(row(), 'Medium · 640 px');
    await press('Undo');
    expect(checkedSizes(row())).toStrictEqual(['Original']);
    // VoiceOver offers each size as an action on the row, speaking its name.
    expect(row()).toHaveProp(
      'accessibilityActions',
      expect.arrayContaining([
        expect.objectContaining({ name: 'Show photo.png at Large size' }),
      ]),
    );
    await act(async () => {
      await fireEvent(row(), 'accessibilityAction', {
        nativeEvent: { actionName: 'Show photo.png at Large size' },
      });
    });
    expect(checkedSizes(row())).toStrictEqual(['Large · 1024 px']);
    // An image only in the quoted correspondence offers no size.
    const quoted = screen.getByLabelText(/^quoted\.png, /u);
    expect(() => assetMenuOf(quoted)).toThrow('Expected a context menu');
    const quotedSize = expect.objectContaining({
      name: expect.stringMatching(/^Show quoted\.png at /u),
    });
    expect(quoted).not.toHaveProp(
      'accessibilityActions',
      expect.arrayContaining([quotedSize]),
    );
    await saveAndClose();
    const saved = draftsOf(drafts.getSnapshot()).find((each) => each.id === id);
    ok(saved, 'Expected the saved Draft');
    expect(imageWidthOf(textOf(saved.body), photo.image.id)).toBe(1024);
  });

  it('names an inline image’s own width beside Original once its preview reads it (#2729)', async () => {
    expect.hasAssertions();
    const registration = account(connected(['alex@example.invalid']));
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    jest.spyOn(storage.native, 'readDraftAsset').mockResolvedValue({
      uri: 'data:image/png;base64,AA==',
      width: 4032,
      height: 2688,
    });
    await render(
      <App
        drafts={createDrafts(storage.native, registration)}
        registration={registration}
      />,
    );
    await press('New Message');
    storage.addFile('file:///chart.png', 'chart');
    storage.pickNext('photos', [
      { uri: 'file:///chart.png', name: 'chart.png', type: 'image/png' },
    ]);
    await press('Insert Image…');
    await screen.findByLabelText('Inline image chart.png');
    expect(checkedSizes(screen.getByLabelText(/^chart\.png, /u))).toStrictEqual(
      ['Original · 4032 px'],
    );
    expect(screen.getByLabelText(/^chart\.png, /u)).toHaveProp(
      'accessibilityActions',
      expect.arrayContaining([
        expect.objectContaining({
          name: 'Show chart.png at Original size, 4032 × 2688',
        }),
      ]),
    );
  });

  it('checks no size while an image’s uses differ, and resizes them together as one edit (#2696)', async () => {
    expect.hasAssertions();
    const photo = {
      text: imageCharacter,
      image: {
        id: 'photo0001',
        name: 'photo.png',
        type: 'image/png',
        state: 'cancelled',
      },
    } as const;
    await composeWithTemplates((draft) => ({
      ...draft,
      body: [
        {
          kind: 'paragraph',
          spans: [{ ...photo, width: 320 }, { text: ' and ' }, photo],
        },
      ],
    }));
    const row = () => screen.getByLabelText(/^photo\.png, /u);
    expect(checkedSizes(row())).toStrictEqual([]);
    await chooseSize(row(), 'Large · 1024 px');
    expect(checkedSizes(row())).toStrictEqual(['Large · 1024 px']);
    // One Undo restores both uses, leaving nothing to undo.
    await press('Undo');
    expect(checkedSizes(row())).toStrictEqual([]);
    expect(screen.getByRole('button', { name: 'Undo' })).toBeDisabled();
  });

  it('attaches files, places an inline image, and keeps them through relaunch', async () => {
    expect.hasAssertions();
    const registration = account(connected(['alex@example.invalid']));
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    const drafts = createDrafts(storage.native, registration);
    const first = await render(
      <App
        drafts={drafts}
        registration={registration}
      />,
    );
    await press('New Message');
    await fireEvent.changeText(screen.getByLabelText('Subject'), 'Files');
    const body = screen.getByLabelText('Message body');
    await fireEvent.changeText(body, 'See chart');
    await fireEvent(body, 'selectionChange', {
      nativeEvent: { selection: { start: 4, end: 4 } },
    });

    // A file from the Files picker is attached; a photo inserted inline goes at the caret.
    storage.addFile('file:///plan.pdf', 'plan');
    storage.pickNext('files', [
      { uri: 'file:///plan.pdf', name: 'plan.pdf', type: 'application/pdf' },
    ]);
    await press('Attach Files…');
    await expect(
      screen.findByLabelText('plan.pdf, 4 bytes'),
    ).resolves.toBeOnTheScreen();
    storage.addFile('file:///chart.png', 'chart');
    storage.pickNext('photos', [
      { uri: 'file:///chart.png', name: 'chart.png', type: 'image/png' },
    ]);
    await press('Insert Image…');
    await expect(
      screen.findByLabelText('Inline image chart.png'),
    ).resolves.toHaveProp('source', {
      uri: `data:image/png;base64,${btoa('chart')}`,
    });
    expect(screen.getByLabelText('Message body')).toHaveTextContent(
      'See ￼chart',
    );
    // Dismissing the open panel adds nothing.
    await press('Attach Files…');
    expect(screen.queryByText('Not added', { exact: false })).toBeNull();

    // An import in progress can be cancelled; a cancelled file is never sent and its bytes go.
    storage.holdImports();
    storage.addFile('file:///large.mov', 'movie');
    storage.pickNext('files', [
      { uri: 'file:///large.mov', name: 'large.mov', type: 'video/quicktime' },
    ]);
    await press('Attach Files…');
    await press('Cancel adding large.mov');
    await act(async () => {
      storage.releaseImports();
      await drafts.save();
    });
    expect(
      screen.getByLabelText('large.mov, Not added: cancelled'),
    ).toBeOnTheScreen();
    expect(storage.assets()).toHaveLength(2);
    await press('Remove large.mov');
    expect(screen.queryByLabelText('large.mov', { exact: false })).toBeNull();

    // Editing while an import completes neither loses the edit nor creates a conflicting copy.
    storage.holdImports();
    storage.addFile('file:///notes.txt', 'notes');
    storage.pickNext('files', [
      { uri: 'file:///notes.txt', name: 'notes.txt', type: 'text/plain' },
    ]);
    await press('Attach Files…');
    await fireEvent.changeText(
      screen.getByLabelText('Subject'),
      'Files and notes',
    );
    await act(async () => {
      storage.releaseImports();
      await drafts.save();
    });
    await expect(
      screen.findByLabelText('notes.txt, 5 bytes'),
    ).resolves.toBeOnTheScreen();
    await fireEvent.changeText(
      screen.getByLabelText('Subject'),
      'Files, notes',
    );
    await savedQuietly(drafts);
    expect(draftsOf(drafts.getSnapshot())).toHaveLength(1);
    expect(screen.queryByText('DRAFT · CONFLICT')).toBeNull();

    // An import the app quits during is shown as interrupted after relaunch.
    storage.holdImports();
    storage.addFile('file:///late.txt', 'late');
    storage.pickNext('files', [
      { uri: 'file:///late.txt', name: 'late.txt', type: 'text/plain' },
    ]);
    await press('Attach Files…');
    await saveAndClose();
    await first.unmount();
    storage.relaunch();
    const [saved] = draftsOf(drafts.getSnapshot());
    ok(saved, 'Expected the saved Draft');
    await render(
      <App
        drafts={createDrafts(storage.native, registration)}
        initialDraft={saved.id}
        registration={registration}
      />,
    );
    await expect(
      screen.findByLabelText('late.txt, Not added: adding was interrupted'),
    ).resolves.toBeOnTheScreen();
    expect(screen.getByLabelText('plan.pdf, 4 bytes')).toBeOnTheScreen();
    expect(screen.getByLabelText('notes.txt, 5 bytes')).toBeOnTheScreen();
    await expect(
      screen.findByLabelText('Inline image chart.png'),
    ).resolves.toBeOnTheScreen();
    expect(
      screen.queryByRole('button', { name: 'Cancel adding late.txt' }),
    ).toBeNull();
    // Send Now names only a file still being added, never an interrupted one.
    expect(sendMenuItem('sendNow')).toMatchObject({
      title: 'Send Now',
      disabled: true,
    });
  });

  it('says why a file was not added, and Try Again adds it without a picker', async () => {
    expect.hasAssertions();
    const registration = account(connected(['alex@example.invalid']));
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    const drafts = createDrafts(storage.native, registration);
    await render(
      <App
        drafts={drafts}
        registration={registration}
      />,
    );
    await press('New Message');
    storage.addFile('file:///notes.txt', 'notes');
    storage.pickNext('files', [
      { uri: 'file:///notes.txt', name: 'notes.txt', type: 'text/plain' },
    ]);
    storage.failNextImport('locked');
    await press('Attach Files…');
    // An unknown reason reads "Wasn't added"; Try Again reads the same file again.
    await expect(
      screen.findByLabelText('notes.txt, Wasn’t added'),
    ).resolves.toBeOnTheScreen();
    storage.holdImports();
    await press('Try Again to add notes.txt');
    await expect(
      screen.findByLabelText('notes.txt, Importing…'),
    ).resolves.toBeOnTheScreen();
    expect(screen.getByLabelText('Cancel adding notes.txt')).toBeOnTheScreen();
    expect(screen.queryByLabelText('Try Again to add notes.txt')).toBeNull();
    // Native code reports the fraction it has read; another import's report changes nothing.
    const [id] = drafts.getImports();
    await act(async () => {
      DeviceEventEmitter.emit('draftImportProgress', { id, fraction: 0.64 });
      DeviceEventEmitter.emit('draftImportProgress', {
        id: 'another-import',
        fraction: 0.9,
      });
    });
    expect(
      screen.getByLabelText('notes.txt, Importing… 64%'),
    ).toBeOnTheScreen();
    // Named above the body even while To says why Send is unavailable.
    expect(
      screen.getByLabelText(
        '“notes.txt” is still importing. Wait for it, or remove it, to send.',
      ),
    ).toBeOnTheScreen();
    await act(async () => {
      storage.releaseImports();
    });
    await expect(
      screen.findByLabelText('notes.txt, 5 bytes'),
    ).resolves.toBeOnTheScreen();
    expect(storage.discardedPicks()).toStrictEqual([]);
  });

  it('pastes an inline image, attaches a dropped file, and shows damaged bytes as unavailable', async () => {
    expect.hasAssertions();
    const registration = account(connected(['alex@example.invalid']));
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    const drafts = createDrafts(storage.native, registration);
    const first = await render(
      <App
        drafts={drafts}
        registration={registration}
      />,
    );
    await press('New Message');
    // A pasted image arrives as data and goes inline; a dropped file is attached.
    await fireEvent(screen.getByLabelText('Message body'), 'paste', {
      nativeEvent: {
        dataTransfer: {
          files: [
            {
              name: 'Pasted image.png',
              // A pasteboard item may carry no type; its data URL still does.
              uri: `data:image/png;base64,${btoa('chart')}`,
            },
            {
              name: 'Pasted image.jpg',
              type: '',
              uri: `data:image/jpg;base64,${btoa('photo')}`,
            },
          ],
        },
      },
    });
    await screen.findByLabelText('Inline image Pasted image.png');
    await screen.findByLabelText('Inline image Pasted image.jpg');
    storage.addFile('/Users/alex/Desktop/brief.txt', 'brief');
    await fireEvent(screen.getByTestId('composer'), 'drop', {
      nativeEvent: {
        dataTransfer: {
          files: [
            {
              name: 'brief.txt',
              type: 'text/plain',
              uri: '/Users/alex/Desktop/brief.txt',
            },
          ],
        },
      },
    });
    await expect(
      screen.findByLabelText('brief.txt, 5 bytes'),
    ).resolves.toBeOnTheScreen();
    await saveAndClose();
    await first.unmount();
    const [saved] = draftsOf(drafts.getSnapshot());
    ok(saved, 'Expected the saved Draft');
    const image = imagesOf(textOf(saved.body)).find(
      ({ name }) => name === 'Pasted image.png',
    );
    ok(image, 'Expected an inline image');
    expect(imagesOf(textOf(saved.body))).toContainEqual(
      expect.objectContaining({ name: 'Pasted image.jpg', type: 'image/jpeg' }),
    );
    storage.damage(image.id);
    // An ordinary attachment is verified too, without its bytes being shown.
    ok(saved.attachments, 'Expected attachments');
    const [attachment] = saved.attachments;
    ok(attachment, 'Expected an attachment');
    storage.damage(attachment.id);
    // Checks refused while storage is locked say so, and run again when asked.
    storage.setLocked(true);
    const listenersBeforeRender = jest.mocked(AppState.addEventListener).mock
      .calls.length;
    await render(
      <App
        drafts={createDrafts(storage.native, registration)}
        initialDraft={saved.id}
        registration={registration}
      />,
    );
    await expect(
      screen.findByLabelText(
        'brief.txt, 5 bytes · Not checked while private storage is locked',
      ),
    ).resolves.toBeOnTheScreen();
    await screen.findByLabelText(
      'Pasted image.png, 5 bytes · Not checked while private storage is locked',
    );
    storage.setLocked(false);
    await press('Try Again to check brief.txt');
    await expect(
      screen.findByLabelText('brief.txt, 5 bytes · Damaged on this device'),
    ).resolves.toBeOnTheScreen();
    // A foreground activation retries the image without pressing its retry control.
    await act(async () => {
      for (const [, activate] of jest
        .mocked(AppState.addEventListener)
        .mock.calls.slice(listenersBeforeRender)) {
        activate('active');
      }
      await Promise.resolve();
    });
    await expect(
      screen.findByLabelText(
        'Pasted image.png, 5 bytes · Damaged on this device',
      ),
    ).resolves.toBeOnTheScreen();
    expect(screen.queryByLabelText('Inline image Pasted image.png')).toBeNull();
    await expect(
      screen.findByLabelText('brief.txt, 5 bytes · Damaged on this device'),
    ).resolves.toBeOnTheScreen();
    await press('Remove Pasted image.png');
    expect(screen.getByLabelText('Message body')).toHaveTextContent(/^￼$/u);
    await press('Undo');
    expect(screen.getByLabelText('Message body')).toHaveTextContent(/^￼￼$/u);
  });

  it('keeps verified inline bytes without a thumbnail available after reopening', async () => {
    expect.hasAssertions();
    const registration = account(connected(['alex@example.invalid']));
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    const read = jest
      .spyOn(storage.native, 'readDraftAsset')
      .mockResolvedValue({ uri: null });
    const drafts = createDrafts(storage.native, registration);
    const first = await render(
      <App
        drafts={drafts}
        registration={registration}
      />,
    );
    await press('New Message');
    storage.addFile('file:///chart.png', 'chart');
    storage.pickNext('photos', [
      { uri: 'file:///chart.png', name: 'chart.png', type: 'image/png' },
    ]);
    await press('Insert Image…');
    await screen.findByLabelText('chart.png, 5 bytes');
    await saveAndClose();
    await first.unmount();
    const [saved] = draftsOf(drafts.getSnapshot());
    ok(saved, 'Expected the saved Draft');
    await render(
      <App
        drafts={createDrafts(storage.native, registration)}
        initialDraft={saved.id}
        registration={registration}
      />,
    );
    await expect(
      screen.findByLabelText('chart.png, 5 bytes'),
    ).resolves.toBeOnTheScreen();
    expect(screen.queryByLabelText('Inline image chart.png')).toBeNull();
    expect(imagesOf(textOf(saved.body))[0]?.state).toBe('complete');
    expect(screen.getByLabelText('Message body')).toHaveTextContent('￼');
    read.mockRestore();
  });

  it('offers attaching a downloaded file only while a sending mailbox is available', async () => {
    expect.hasAssertions();
    const registration = account(connected(['alex@example.invalid']));
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    const gmail = createSyntheticGmail({ messages: 0 });
    const message = gmail.deliver({
      content: {
        text: 'Invoice attached.',
        attachments: [
          {
            filename: 'invoice.pdf',
            mimeType: 'application/pdf',
            bytes: [...Buffer.from('%PDF invoice')],
          },
        ],
      },
    });
    const drafts = createDrafts(storage.native, registration);
    const shown = (senders: ReturnType<typeof mailboxesOf>) => (
      <ReaderApp
        drafts={drafts}
        gmail={gmail}
        message={message}
        registration={registration}
        senders={senders}
      />
    );
    // Keep the downloaded reader alive while changing the host's sending eligibility.
    const senders = mailboxesOf(registration.getSnapshot().snapshot);
    await render(shown(senders));
    await press('Download invoice.pdf');
    await expect(
      screen.findByRole('button', {
        name: 'Attach invoice.pdf to a new message',
      }),
    ).resolves.toBeOnTheScreen();
    await screen.rerender(
      shown(senders.map((mailbox) => ({ ...mailbox, state: 'authorization' }))),
    );
    expect(
      screen.queryByRole('button', {
        name: 'Attach invoice.pdf to a new message',
      }),
    ).not.toBeOnTheScreen();
    expect(
      screen.getByRole('button', { name: 'Open invoice.pdf' }),
    ).toBeOnTheScreen();
    expect(draftsOf(drafts.getSnapshot())).toHaveLength(0);
    // A Default Sending Identity that cannot send here still starts the Draft, as New Message does.
    await screen.rerender(
      shown(
        senders.map((mailbox) => ({
          ...mailbox,
          state: 'authorization',
          sendingDefault: true,
        })),
      ),
    );
    await expect(
      screen.findByRole('button', {
        name: 'Attach invoice.pdf to a new message',
      }),
    ).resolves.toBeOnTheScreen();
    await screen.rerender(shown(senders));
    await expect(
      screen.findByRole('button', {
        name: 'Attach invoice.pdf to a new message',
      }),
    ).resolves.toBeOnTheScreen();
  });

  it.each(['locked', 'failed'])(
    'keeps unavailable %s Draft storage retryable in the reader',
    async (failure) => {
      expect.hasAssertions();
      const registration = account(connected(['alex@example.invalid']));
      const storage = createSyntheticDrafts(() => 'synthetic-product-account');
      const gmail = createSyntheticGmail({ messages: 0 });
      const message = gmail.deliver({
        content: {
          text: 'Invoice attached.',
          attachments: [
            {
              filename: 'invoice.pdf',
              mimeType: 'application/pdf',
              bytes: [...Buffer.from('%PDF invoice')],
            },
          ],
        },
      });
      let open: typeof storage.native.openDrafts = () =>
        Promise.reject(
          Object.assign(new Error('synthetic storage refusal'), {
            code: failure,
          }),
        );
      const drafts = createDrafts(
        {
          ...storage.native,
          openDrafts: () => open(),
          importDraftAsset: async (owner, id, source) => {
            // oxlint-disable-next-line vitest/no-conditional-in-test -- Only received sources read a download.
            if (source.kind === 'received') {
              const downloaded = gmail.savedFiles.get(source.file);
              ok(downloaded, 'Expected the Downloaded Attachment');
              storage.addFile(
                source.file,
                Buffer.from(downloaded.bytes).toString('latin1'),
              );
            }
            return storage.native.importDraftAsset(owner, id, source);
          },
        },
        registration,
      );
      await render(
        <ReaderApp
          drafts={drafts}
          gmail={gmail}
          message={message}
          registration={registration}
        />,
      );
      await press('Download invoice.pdf');
      const reader = within(screen.getByTestId('message-reader'));
      await expect(reader.findByRole('alert')).resolves.toBeOnTheScreen();
      expect(drafts.getSnapshot()).toMatchObject({ kind: failure });
      expect(
        reader.queryByRole('button', {
          name: 'Attach invoice.pdf to a new message',
        }),
      ).not.toBeOnTheScreen();
      expect(
        reader.getByRole('button', { name: 'Open invoice.pdf' }),
      ).toBeOnTheScreen();
      open = storage.native.openDrafts;
      await act(async () => {
        await fireEvent.press(
          reader.getByRole('button', { name: 'Try Again' }),
        );
      });
      await press('Attach invoice.pdf to a new message');
      await expect(
        screen.findByLabelText('invoice.pdf, 12 bytes'),
      ).resolves.toBeOnTheScreen();
      expect(draftsOf(drafts.getSnapshot())).toHaveLength(1);
      expect(drafts.getSnapshot()).toMatchObject({
        kind: 'ready',
        save: 'saved',
      });
      expect(storage.stored()?.document).toContain('invoice.pdf');
    },
  );

  it('says so when attaching a received attachment fails unexpectedly', async () => {
    expect.hasAssertions();
    const registration = account(connected(['alex@example.invalid']));
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    const gmail = createSyntheticGmail({ messages: 0 });
    const message = gmail.deliver({
      content: {
        text: 'Invoice attached.',
        attachments: [
          {
            filename: 'invoice.pdf',
            mimeType: 'application/pdf',
            bytes: [...Buffer.from('%PDF invoice')],
          },
        ],
      },
    });
    const drafts = createDrafts(storage.native, registration);
    // Fault injection for the defensive catch; native storage refusal is covered separately.
    const failing = {
      ...drafts,
      create: () => Promise.reject(new Error('host failure')),
    };
    await render(
      <ReaderApp
        drafts={failing}
        gmail={gmail}
        message={message}
        registration={registration}
      />,
    );
    await press('Download invoice.pdf');
    await press('Attach invoice.pdf to a new message');
    await expect(
      screen.findByRole('alert', {
        name: 'The new message with this attachment didn’t open. Choose Attach to New Message again.',
      }),
    ).resolves.toBeOnTheScreen();
    expect(draftsOf(drafts.getSnapshot())).toHaveLength(0);
  });

  it('attaches a received attachment to a new message without keeping its mailbox', async () => {
    expect.hasAssertions();
    const registration = account(connected(['alex@example.invalid']));
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    const gmail = createSyntheticGmail({ messages: 0 });
    const message = gmail.deliver({
      content: {
        text: 'Invoice attached.',
        attachments: [
          {
            filename: 'invoice.pdf',
            mimeType: 'application/pdf',
            bytes: [...Buffer.from('%PDF invoice')],
          },
        ],
      },
    });
    const copied: string[] = [];
    const drafts = createDrafts(
      {
        ...storage.native,
        // The Downloaded Attachment's file, as native code reads it for the current generation.
        importDraftAsset: async (owner, id, source) => {
          // oxlint-disable-next-line vitest/no-conditional-in-test -- Only received sources read a download.
          if (source.kind === 'received') {
            const downloaded = gmail.savedFiles.get(source.file);
            ok(downloaded, 'Expected the Downloaded Attachment');
            copied.push(source.file);
            storage.addFile(
              source.file,
              Buffer.from(downloaded.bytes).toString('latin1'),
            );
          }
          return storage.native.importDraftAsset(owner, id, source);
        },
      },
      registration,
    );
    await render(
      <ReaderApp
        drafts={drafts}
        gmail={gmail}
        message={message}
        registration={registration}
      />,
    );
    await press('Download invoice.pdf');
    // Storage refusing the save still opens the one Draft that holds the attachment.
    storage.setLocked(true);
    await press('Attach invoice.pdf to a new message');
    await expect(
      screen.findByLabelText(
        'invoice.pdf, 12 bytes · Not checked while private storage is locked',
      ),
    ).resolves.toBeOnTheScreen();
    expect(draftsOf(drafts.getSnapshot())).toHaveLength(1);
    expect(drafts.getSnapshot()).toMatchObject({ save: 'locked' });
    storage.setLocked(false);
    await act(async () => {
      await drafts.save();
    });
    expect(draftsOf(drafts.getSnapshot())).toHaveLength(1);
    const document = storage.stored()?.document;
    ok(document, 'Expected a stored Draft document');
    expect(document).toContain('invoice.pdf');
    // Neither the downloaded file nor the mailbox it was read through is kept.
    expect(copied).toHaveLength(1);
    expect(document).not.toContain(copied[0]);
    expect(document).not.toMatch(/"(?:generation|mailbox|file)"/u);
    // Leaving the reader deleted its download; the Draft keeps its own copy of the bytes.
    expect(gmail.savedFiles.size).toBe(0);
    expect(storage.assets()).toHaveLength(1);
  });

  it('keeps an attachment-only Draft after Close and relaunch', async () => {
    expect.hasAssertions();
    const registration = account(connected(['alex@example.invalid']));
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    const drafts = createDrafts(storage.native, registration);
    const first = await render(
      <App
        drafts={drafts}
        registration={registration}
      />,
    );
    await press('New Message');
    storage.addFile('file:///plan.pdf', 'plan');
    storage.pickNext('files', [
      { uri: 'file:///plan.pdf', name: 'plan.pdf', type: 'application/pdf' },
    ]);
    await press('Attach Files…');
    await screen.findByLabelText('plan.pdf, 4 bytes');
    await saveAndClose();
    await first.unmount();
    const [saved] = draftsOf(drafts.getSnapshot());
    ok(saved, 'Expected the attachment-only Draft');
    const reopened = createDrafts(storage.native, registration);
    await render(
      <App
        drafts={reopened}
        initialDraft={saved.id}
        registration={registration}
      />,
    );
    await screen.findByLabelText('plan.pdf, 4 bytes');
    expect(storage.assets()).toHaveLength(1);
  });

  it('restores verified image bytes with Undo after deleting an importing image', async () => {
    expect.hasAssertions();
    const registration = account(connected(['alex@example.invalid']));
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    const drafts = createDrafts(storage.native, registration);
    await render(
      <App
        drafts={drafts}
        registration={registration}
      />,
    );
    await press('New Message');
    storage.holdImports();
    storage.addFile('file:///chart.png', 'chart');
    storage.pickNext('photos', [
      { uri: 'file:///chart.png', name: 'chart.png', type: 'image/png' },
    ]);
    await press('Insert Image…');
    await screen.findByLabelText('chart.png, Importing…');
    await fireEvent.changeText(screen.getByLabelText('Message body'), '');
    await act(async () => {
      storage.releaseImports();
    });
    await waitFor(() => {
      expect(drafts.getImports().size).toBe(0);
    });
    await press('Undo');
    await expect(
      screen.findByLabelText('Inline image chart.png'),
    ).resolves.toHaveProp('source', {
      uri: `data:image/png;base64,${btoa('chart')}`,
    });
    expect(storage.assets()).toHaveLength(1);
    expect(draftsOf(drafts.getSnapshot())).toHaveLength(1);
  });

  it('discards a picker result when its composer closed while choosing', async () => {
    expect.hasAssertions();
    const registration = account(connected(['alex@example.invalid']));
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    let finish: (
      files: ReadonlyArray<{ uri: string; name: string; type: string }>,
    ) => void = () => undefined;
    // oxlint-disable-next-line promise/avoid-new -- The test controls native picker completion.
    const picked = new Promise<
      ReadonlyArray<{ uri: string; name: string; type: string }>
    >((resolve) => {
      finish = resolve;
    });
    const drafts = createDrafts(
      { ...storage.native, pickDraftFiles: () => picked },
      registration,
    );
    await render(
      <App
        drafts={drafts}
        registration={registration}
      />,
    );
    await press('New Message');
    await press('Attach Files…');
    await press('Close');
    storage.addFile('file:///late.pdf', 'late');
    await act(async () => {
      finish([
        { uri: 'file:///late.pdf', name: 'late.pdf', type: 'application/pdf' },
      ]);
      await picked;
    });
    await act(async () => {
      await drafts.save();
    });
    expect(draftsOf(drafts.getSnapshot())).toStrictEqual([]);
    expect(storage.assets()).toStrictEqual([]);
    expect(screen.queryByLabelText('Subject')).toBeNull();
  });
  /* oxlint-enable vitest/max-expects */
});

// Maya's message open in the reader of an IMAP connection, which sends through `sending`'s SMTP
// server when it has one; returns the Draft store a response starts in.
async function readImapPlans(sending: Readonly<{ smtp?: object }>) {
  const initial = connected(['alex@example.invalid']);
  const registration = account({
    ...initial,
    mailboxes: JSON.stringify([
      ...mailboxesOf(initial),
      {
        id: 'imap',
        address: 'imap@example.invalid',
        provider: 'imap',
        imap: { host: 'imap.example.invalid', port: 993, username: 'imap' },
        ...sending,
        state: 'connected',
      },
    ]),
  });
  const imap = createSyntheticImap({ address: 'imap@example.invalid' });
  imap.deliver('INBOX', {
    subject: 'Plans',
    raw: [
      'From: Maya Chen <maya@example.invalid>',
      'To: imap@example.invalid, Bob <bob@example.invalid>',
      'Subject: Plans',
      'Message-ID: <imap-plans@example.invalid>',
      'Content-Type: text/plain; charset=utf-8',
      '',
      'Shall we meet on Friday?',
    ].join('\r\n'),
  });
  const mailboxes = createMailboxes(
    syntheticConnections(
      { [alex]: createSyntheticGmail({ messages: 0 }) },
      { imap: imap.native },
    ),
    registration,
  );
  await mailboxes.load();
  const inbox = mailboxes
    .getConnections()
    .find(({ id }) => id === 'imap')?.inbox;
  const state = inbox?.getSnapshot();
  const message = state?.kind === 'ready' ? state.messages[0]?.id : undefined;
  ok(message !== undefined, 'Expected the IMAP message');
  const storage = createSyntheticDrafts(() => 'synthetic-product-account');
  const drafts = createDrafts(storage.native, registration);
  function Reader() {
    const [composing, setComposing] = useState<string>();
    return (
      <AccountContext
        value={{
          mailboxes: mailboxesOf(registration.getSnapshot().snapshot),
          openAccount: ignore,
          authorizeMailbox: () => Promise.resolve(),
          refreshInbox: (load) => load(),
          account: 'synthetic-product-account',
          profiles: [],
          createProfile: () => Promise.resolve(undefined),
          chooseFolders: () => Promise.resolve(true),
        }}>
        <InboxProvider
          drafts={drafts}
          mailboxes={{
            ...mailboxes,
            getSnapshot: mailboxes.getConnections,
          }}>
          {composing === undefined ? (
            <MessageDetail
              id={message}
              mailbox="imap"
              onCompose={setComposing}
            />
          ) : (
            <DraftComposer
              id={composing}
              onClose={() => {
                setComposing(undefined);
              }}
              onRebind={setComposing}
            />
          )}
        </InboxProvider>
      </AccountContext>
    );
  }
  await render(<Reader />);
  await expect(
    screen.findByText('Shall we meet on Friday?'),
  ).resolves.toBeOnTheScreen();
  return drafts;
}
const imapSmtp = {
  smtp: {
    host: 'smtp.example.invalid',
    port: 465,
    security: 'tls',
    username: 'imap',
  },
};

describe('replying to and forwarding from the reader', () => {
  /* oxlint-disable vitest/max-expects -- One journey from the reader through the composer. */
  it('replies to an archived message opened from online search', async () => {
    expect.hasAssertions();
    const registration = account(connected(['alex@example.invalid']));
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    const gmail = createSyntheticGmail({ messages: 0 });
    const message = gmail.deliver({
      subject: 'Archived plans',
      content: { text: 'Shall we meet on Friday?' },
      headers: { 'Message-ID': '<archived-plans@example.invalid>' },
    });
    gmail.archive(message);
    const drafts = createDrafts(storage.native, registration);
    await render(
      <ReaderApp
        drafts={drafts}
        gmail={gmail}
        message={message}
        registration={registration}
      />,
    );
    await fireEvent.changeText(
      await screen.findByLabelText('Search senders and subjects'),
      'Archived plans',
    );
    await press('Search Mail Servers for “Archived plans”');
    await expect(
      screen.findByText('Shall we meet on Friday?'),
    ).resolves.toBeOnTheScreen();
    await press('Reply');
    await expect(screen.findByLabelText('Subject')).resolves.toHaveProp(
      'value',
      'Re: Archived plans',
    );
    expect(draftsOf(drafts.getSnapshot())[0]?.response).toMatchObject({
      kind: 'reply',
      inReplyTo: '<archived-plans@example.invalid>',
    });
  });

  it.each([
    ['reply', 'Re: Plans'],
    ['replyAll', 'Re: Plans'],
    ['forward', 'Fwd: Plans'],
  ])(
    'starts the %s File’s hidden menu item names in its own window',
    async (kind, subject) => {
      expect.hasAssertions();
      const host = menuHost();
      const registration = account(connected(['alex@example.invalid']));
      const storage = createSyntheticDrafts(() => 'synthetic-product-account');
      const gmail = createSyntheticGmail({ messages: 0 });
      const message = gmail.deliver({
        subject: 'Plans',
        content: { text: 'Shall we meet on Friday?' },
        headers: { 'Message-ID': '<plans@example.invalid>' },
      });
      const drafts = createDrafts(storage.native, registration);
      const choose = async (window: string, direction: string) => {
        await act(async () => {
          DeviceEventEmitter.emit('respond', { window, direction });
          await Promise.resolve();
        });
      };
      try {
        await render(
          <ReaderApp
            drafts={drafts}
            gmail={gmail}
            message={message}
            registration={registration}
          />,
        );
        await expect(
          screen.findByRole('button', { name: 'Forward' }),
        ).resolves.toBeEnabled();
        await choose('inbox-window-other', kind);
        await choose('inbox-window-', 'unknown');
        expect(draftsOf(drafts.getSnapshot())).toHaveLength(0);
        await choose('inbox-window-', kind);
        await expect(screen.findByLabelText('Subject')).resolves.toHaveProp(
          'value',
          subject,
        );
        expect(draftsOf(drafts.getSnapshot())).toMatchObject([
          { response: { kind } },
        ]);
      } finally {
        host.mockRestore();
      }
    },
  );

  it('offers no response to an IMAP message from a receive-only connection', async () => {
    expect.hasAssertions();
    const host = menuHost();
    try {
      const drafts = await readImapPlans({});
      expect(screen.queryByRole('button', { name: 'Reply' })).toBeNull();
      expect(screen.queryByRole('button', { name: 'Forward' })).toBeNull();
      await act(async () => {
        DeviceEventEmitter.emit('respond', {
          window: 'inbox-window-',
          direction: 'reply',
        });
        await Promise.resolve();
      });
      expect(draftsOf(drafts.getSnapshot())).toHaveLength(0);
    } finally {
      host.mockRestore();
    }
  });

  it('replies to an IMAP message from a connection with SMTP', async () => {
    expect.hasAssertions();
    const drafts = await readImapPlans(imapSmtp);
    await press('Reply All');
    await expect(screen.findByLabelText('Subject')).resolves.toHaveProp(
      'value',
      'Re: Plans',
    );
    const [draft] = draftsOf(drafts.getSnapshot());
    expect(draft).toMatchObject({
      connection: 'imap',
      from: 'imap@example.invalid',
      to: [
        { name: 'Maya Chen', address: 'maya@example.invalid' },
        { name: 'Bob', address: 'bob@example.invalid' },
      ],
      response: {
        kind: 'replyAll',
        inReplyTo: '<imap-plans@example.invalid>',
      },
    });
    expect(draft?.response).not.toHaveProperty('thread');
  });

  it('keeps the saved-only notice in reader content and opens Reply All without sending', async () => {
    expect.hasAssertions();
    const registration = account(connected(['alex@example.invalid']));
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    const gmail = createSyntheticGmail({ messages: 0 });
    const message = gmail.deliver({
      subject: 'Plans',
      content: { text: 'Shall we meet on Friday?' },
      headers: {
        To: 'alex@example.invalid, Bob <bob@example.invalid>',
        Cc: 'carol@example.invalid',
        'Message-ID': '<plans@example.invalid>',
      },
    });
    const drafts = createDrafts(storage.native, registration);
    const mailboxes = createMailboxes(
      syntheticConnections({ [alex]: gmail }),
      registration,
    );
    await render(
      <ReaderApp
        drafts={drafts}
        gmail={gmail}
        mailboxes={mailboxes}
        message={message}
        registration={registration}
      />,
    );
    await screen.findByText('Shall we meet on Friday?');
    const [connection] = mailboxes.getConnections();
    ok(connection, 'Expected the reader mailbox');
    const { openMailbox } = gmail.native;
    gmail.native.openMailbox = async () => ({
      ...(await openMailbox()),
      availability: 'retry',
    });
    await act(connection.inbox.load);
    expect(
      isScrollable(
        screen.getByText(
          'Organizing mail waits until Gmail can be checked again. Try again to reconnect.',
        ),
      ),
    ).toBe(true);
    await press('Reply All');
    await expect(screen.findByLabelText('Subject')).resolves.toHaveProp(
      'value',
      'Re: Plans',
    );
    const [draft] = draftsOf(drafts.getSnapshot());
    expect(draft).toMatchObject({
      connection: alex,
      from: 'alex@example.invalid',
      to: [
        { name: 'Maya Chen', address: 'maya@example.invalid' },
        { name: 'Bob', address: 'bob@example.invalid' },
      ],
      cc: [{ address: 'carol@example.invalid' }],
      response: { kind: 'replyAll', inReplyTo: '<plans@example.invalid>' },
    });
    // Reply All reveals its populated Cc; the quoted text stays out of the editable body.
    expect(screen.getByLabelText('Cc')).toBeOnTheScreen();
    expect(screen.getByLabelText('Message body')).toHaveTextContent('');
    expect(screen.queryByText(/Shall we meet/u)).not.toBeOnTheScreen();
    await press('Show Quoted Text');
    expect(screen.getByText(/Shall we meet on Friday\?/u)).toBeOnTheScreen();

    await fireEvent.changeText(screen.getByLabelText('Message body'), 'Yes!');
    await press('Undo');
    expect(screen.getByLabelText('Message body')).toHaveTextContent('');
    await press('Redo');
    expect(screen.getByLabelText('Message body')).toHaveTextContent('Yes!');
    await press('Hide Quoted Text');
    expect(screen.queryByText(/Shall we meet/u)).not.toBeOnTheScreen();
    await saveAndClose();
    // Saving on Close keeps the reply as a Draft; nothing was sent.
    await waitFor(() => {
      expect(storage.stored()?.document).toContain('Yes!');
    });
    expect(draftsOf(drafts.getSnapshot())[0]?.quoted).toStrictEqual(
      draft?.quoted,
    );
  });

  it('suggests a reply from local context and applies it only to the authored body', async () => {
    expect.hasAssertions();
    const registration = account(connected(['alex@example.invalid']));
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    const gmail = createSyntheticGmail({ messages: 0 });
    const message = gmail.deliver({
      subject: 'Plans',
      content: { text: 'Shall we meet on Friday?' },
      headers: {
        To: 'alex@example.invalid, Bob <bob@example.invalid>',
        Cc: 'carol@example.invalid',
        'Message-ID': '<plans@example.invalid>',
      },
    });
    const drafts = createDrafts(storage.native, registration);
    const { native, asked, cancelled } = scriptedDraftAssistance();
    await render(
      <AssistanceContext value={native}>
        <ReaderApp
          drafts={drafts}
          gmail={gmail}
          message={message}
          registration={registration}
        />
      </AssistanceContext>,
    );
    await press('Reply All');
    await screen.findByLabelText('Subject');
    const [draft] = draftsOf(drafts.getSnapshot());
    const requests = gmail.requests.length;
    const oversized = '"'.repeat(3000);
    await fireEvent.changeText(
      screen.getByLabelText('Message body'),
      oversized,
    );
    await writingTool('Suggest Reply');
    await expect(
      screen.findByText(
        'Your reply is too long for a suggestion. Up to 6,000 characters can be read.',
      ),
    ).resolves.toHaveProp('selectable', true);
    expect(screen.getByLabelText('Message body')).toHaveTextContent(oversized, {
      exact: true,
    });
    expect(asked).toHaveLength(0);
    expect(gmail.requests).toHaveLength(requests);
    await press('Keep your text and close this suggestion');
    await fireEvent.changeText(screen.getByLabelText('Message body'), 'Yes');
    await writingTool('Suggest Reply');
    // Only display names, the authored text and the quoted message already in the Draft are read.
    expect(asked[0]?.operation).toBe('reply');
    expect(parseJson(asked[0]!.input)).toMatchObject({
      operation: 'reply',
      recipientNames: 'Maya Chen, Bob',
      authoredText: 'Yes',
      quotedText: expect.stringContaining('Shall we meet on Friday?'),
    });
    expect(asked[0]?.input).toContain('Shall we meet on Friday?');
    // No raw address is admitted, including the sender in the quoted attribution line.
    expect(asked[0]?.input).not.toContain('@');
    expect(gmail.requests).toHaveLength(requests);
    asked[0]?.answer.resolve('Yes, Friday works. See you then.');
    await screen.findByText('Yes, Friday works. See you then.');
    expect(screen.getByLabelText('Message body')).toHaveTextContent('Yes', {
      exact: true,
    });
    await press('Replace your reply with this suggestion');
    expect(screen.getByLabelText('Message body')).toHaveTextContent(
      'Yes, Friday works. See you then.',
      { exact: true },
    );
    expect(gmail.requests).toHaveLength(requests);
    await press('Undo');
    expect(screen.getByLabelText('Message body')).toHaveTextContent('Yes', {
      exact: true,
    });

    // Recipient edits retire the captured reply input even when Undo restores it before commit.
    await writingTool('Suggest Reply');
    asked[1]?.answer.resolve('Ready for the old recipients.');
    await screen.findByText('Ready for the old recipients.');
    const apply = queuedPress('Replace your reply with this suggestion');
    const removeBob = queuedPress('To: Bob <bob@example.invalid>');
    const undo = queuedPress('Undo');
    await act(() => {
      removeBob();
      undo();
      apply();
    });
    expect(screen.queryByText('Ready for the old recipients.')).toBeNull();
    expect(screen.getByLabelText('Message body')).toHaveTextContent('Yes', {
      exact: true,
    });

    // A pending request is also cancelled on recipient editing; its late result stays hidden.
    await writingTool('Suggest Reply');
    await press('To: Bob <bob@example.invalid>');
    asked[2]?.answer.resolve('Late for the old recipients.');
    await act(async () => {
      await asked[2]?.answer.promise;
    });
    expect(screen.queryByLabelText('Suggested reply')).toBeNull();
    expect(screen.queryByText('Late for the old recipients.')).toBeNull();
    expect(cancelled).toStrictEqual([asked[2]?.request]);
    await press('Undo');

    // Closing the Draft while a suggestion is pending cancels it.
    await writingTool('Suggest Reply');
    await screen.findByLabelText('Cancel writing help');
    await saveAndClose();
    await waitFor(() => {
      expect(cancelled).toStrictEqual([asked[2]?.request, asked[3]?.request]);
    });
    // Recipients, sender, quoted text and threading are unchanged.
    const [saved] = draftsOf(drafts.getSnapshot());
    expect(saved).toMatchObject({
      from: draft?.from,
      to: draft?.to,
      cc: draft?.cc,
      bcc: draft?.bcc,
      quoted: draft?.quoted,
      response: draft?.response,
      body: [{ kind: 'paragraph', spans: [{ text: 'Yes' }] }],
    });
  });

  it('says when a long reply leaves no room for the quoted message, without offering Try Again', async () => {
    expect.hasAssertions();
    const registration = account(connected(['alex@example.invalid']));
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    const gmail = createSyntheticGmail({ messages: 0 });
    const message = gmail.deliver({
      subject: 'Plans',
      content: { text: 'Shall we meet on Friday?' },
    });
    const drafts = createDrafts(storage.native, registration);
    const { native, asked } = scriptedDraftAssistance();
    await render(
      <AssistanceContext value={native}>
        <ReaderApp
          drafts={drafts}
          gmail={gmail}
          message={message}
          registration={registration}
        />
      </AssistanceContext>,
    );
    await press('Reply All');
    await screen.findByLabelText('Subject');
    const [draft] = draftsOf(drafts.getSnapshot());
    ok(draft, 'Expected the reply Draft');
    // The longest reply that is not refused as too long leaves no room for any quoted text.
    const capture = (length: number) =>
      captureDraftText(
        'reply',
        {
          ...draft,
          body: [{ kind: 'paragraph', spans: [{ text: 'a'.repeat(length) }] }],
        },
        { start: 0, end: 0 },
      );
    const longest = Array.from(
      { length: 6000 },
      (_, index) => 6000 - index,
    ).find((length) => capture(length).issue === undefined);
    ok(longest !== undefined, 'Expected a reply that is not too long');
    expect(capture(longest).input).toBeUndefined();
    const authored = 'a'.repeat(longest);
    await fireEvent.changeText(screen.getByLabelText('Message body'), authored);
    const announce = jest.mocked(AccessibilityInfo.announceForAccessibility);
    announce.mockClear();
    const refusal =
      'Not enough of the quoted message can be read to suggest a reply. Your text is unchanged. If your reply is long, shorten it and choose Suggest Reply again.';
    await writingTool('Suggest Reply');
    await expect(screen.findByText(refusal)).resolves.toBeOnTheScreen();
    expect(announce.mock.calls).toStrictEqual([[refusal]]);
    expect(screen.queryByLabelText('Try Again to get writing help')).toBeNull();
    expect(asked).toHaveLength(0);
  });

  it('opens a forward at once while its file downloads, and Send waits for it', async () => {
    expect.hasAssertions();
    const registration = account(connected(['alex@example.invalid']));
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    const gmail = createSyntheticGmail({ messages: 0 });
    const message = gmail.deliver({
      subject: 'Notes',
      content: { text: 'Notes attached.' },
    });
    storage.readSavedAttachments(gmail.savedFiles);
    // The original file's download stays open until released.
    const save = gmail.native.saveAttachment;
    const saveHeld = deferred();
    gmail.native.saveAttachment = async (...args) => {
      await saveHeld.promise;
      return save(...args);
    };
    const drafts = createDrafts(storage.native, registration);
    await render(
      <ReaderApp
        drafts={drafts}
        gmail={gmail}
        message={message}
        registration={registration}
      />,
    );
    await press('Forward');
    await expect(screen.findByLabelText('Subject')).resolves.toHaveProp(
      'value',
      'Fwd: Notes',
    );
    expect(screen.getByLabelText('notes.txt, Importing…')).toBeOnTheScreen();
    expect(
      screen.getByLabelText(
        '“notes.txt” is still importing. Wait for it, or remove it, to send.',
      ),
    ).toBeOnTheScreen();
    await act(async () => {
      saveHeld.resolve(undefined);
    });
    await expect(
      screen.findByLabelText('notes.txt, 12 bytes'),
    ).resolves.toBeOnTheScreen();
  });

  it("shows a forwarded file's download progress while its provider serves it", async () => {
    expect.hasAssertions();
    const registration = account(connected(['alex@example.invalid']));
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    const gmail = createSyntheticGmail({ messages: 0 });
    const message = gmail.deliver({
      subject: 'Notes',
      content: { text: 'Notes attached.' },
    });
    storage.readSavedAttachments(gmail.savedFiles);
    // Gmail reports 8 bytes of its base64 answer, 6 of the file's 12, then holds the rest.
    const request = gmail.native.gmailRequest;
    const served = deferred();
    gmail.native.gmailRequest = async (path, query, owner) => {
      // oxlint-disable-next-line vitest/no-conditional-in-test -- Only the attachment read reports progress.
      if (path.includes('/attachments/')) {
        owner.progress?.(8);
        await served.promise;
      }
      return request(path, query, owner);
    };
    const drafts = createDrafts(storage.native, registration);
    await render(
      <ReaderApp
        drafts={drafts}
        gmail={gmail}
        message={message}
        registration={registration}
      />,
    );
    await press('Forward');
    await expect(
      screen.findByLabelText('notes.txt, Downloading 6 of 12 bytes'),
    ).resolves.toBeOnTheScreen();
    await act(async () => {
      served.resolve(undefined);
    });
    await expect(
      screen.findByLabelText('notes.txt, 12 bytes'),
    ).resolves.toBeOnTheScreen();
  });

  it('shows a rejected response in scrolling content and permits retry', async () => {
    expect.hasAssertions();
    const registration = account(connected(['alex@example.invalid']));
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    const gmail = createSyntheticGmail({ messages: 0 });
    const message = gmail.deliver({
      subject: 'Plans',
      content: { text: 'Reply to me.' },
    });
    const drafts = createDrafts(storage.native, registration);
    const app = await render(
      <ReaderApp
        drafts={drafts}
        gmail={gmail}
        message={message}
        registration={registration}
      />,
    );
    // Only the unexpected host rejection is substituted; response preparation and retry use real stores.
    const create = jest
      .spyOn(drafts, 'create')
      .mockRejectedValueOnce(new TypeError('Synthetic host failure'));
    try {
      await press('Forward');
      const failure = await screen.findByText(
        'The reply or forward didn’t open. Choose Reply or Forward again.',
      );
      expect(isScrollable(failure)).toBe(true);
      expect(screen.getByRole('alert')).toBeVisible();
      await press('Forward');
      await expect(screen.findByLabelText('Subject')).resolves.toHaveProp(
        'value',
        'Fwd: Plans',
      );
    } finally {
      create.mockRestore();
      await app.unmount();
    }
  });

  it('starts only the first queued response and ignores its old reader callback', async () => {
    expect.hasAssertions();
    const registration = account(connected(['alex@example.invalid']));
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    const gmail = createSyntheticGmail({ messages: 0 });
    const message = gmail.deliver({
      subject: 'Plans',
      content: { text: 'Forward me.' },
    });
    const drafts = createDrafts(storage.native, registration);
    await render(
      <ReaderApp
        drafts={drafts}
        gmail={gmail}
        message={message}
        registration={registration}
      />,
    );
    await screen.findByRole('button', { name: 'Forward' });
    const forward = queuedPress('Forward');
    const reply = queuedPress('Reply');
    storage.hold();
    await act(() => {
      forward();
      reply();
      forward();
    });
    storage.release();
    await expect(screen.findByLabelText('Subject')).resolves.toHaveProp(
      'value',
      'Fwd: Plans',
    );
    expect(draftsOf(drafts.getSnapshot())).toHaveLength(1);
    await act(() => {
      reply();
    });
    await drafts.save();
    expect(draftsOf(drafts.getSnapshot())).toHaveLength(1);
    expect(draftsOf(drafts.getSnapshot())[0]?.response?.kind).toBe('forward');
  });
  /* oxlint-enable vitest/max-expects */
});
