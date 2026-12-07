import { ok } from 'node:assert/strict';

import type { NativeAssistance } from '@private-email/mail-core/assistance';
import type { Draft } from '@private-email/mail-core/drafts';
import type { RegistrationSnapshot } from '@private-email/mail-core/registration';
import type { SemanticDocument } from '@private-email/mail-core/semantic-document';
import type { NativeSendReminderSync } from '@private-email/mail-core/send-reminders';
import type { NativeTranslation } from '@private-email/mail-core/translation';
import type { Component } from 'react';
import type {
  StyleProp,
  TextInputProps,
  TextStyle,
  useColorScheme,
} from 'react-native';

import { captureDraftText } from '@private-email/mail-core/assistance';
import { createMailAssistanceEnablement } from '@private-email/mail-core/assistance-enablement';
import { createDrafts, draftsOf } from '@private-email/mail-core/drafts';
import { createMailTemplates } from '@private-email/mail-core/mail-templates';
import { createMailboxes } from '@private-email/mail-core/mailboxes';
import { createOutbox } from '@private-email/mail-core/outbox';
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
import * as Predicate from 'effect/Predicate';
import * as Schema from 'effect/Schema';
import { StrictMode, useMemo, useState, useSyncExternalStore } from 'react';
import {
  AccessibilityInfo,
  Alert,
  Animated,
  AppState,
  DeviceEventEmitter,
  Dimensions,
  ScrollView,
  StyleSheet,
  TextInput,
  View,
} from 'react-native';

import type { Selection } from '../src/inbox.tsx';
import type { MailboxList } from '../src/private-storage.ts';
import type { MailboxView } from '../src/sidebar.tsx';

import { redirectSystemPath } from '../app/+native-intent.tsx';
import { CommandPaletteProvider } from '../src/command-palette.tsx';
import { CloseQuestion, ComposerLayoutContext } from '../src/composer.tsx';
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
import { appleContacts } from './contacts.ts';
import { remindFromSendMenu } from './send-menu.tsx';
import { choose, queuedChoice, systemMenu } from './system-menu.tsx';
import {
  chooseTemplateItem,
  saveAsTemplate,
  templateGroups,
} from './templates-menu.tsx';
import { targetChoice, translateInto } from './translation-menu.tsx';
import {
  addFilesChoice,
  chooseWritingTool,
  menuGroups,
  writingTool,
  writingToolChoice,
  writingToolGroups,
} from './writing-tools.ts';

// Allow cold component rendering even when a focused run skips the first test.
jest.setTimeout(10_000);

const parseJson = Schema.decodeSync(Schema.fromJsonString(Schema.Unknown));

// oxlint-disable-next-line vitest/prefer-import-in-mock -- Jest requires a module name, not a dynamic import.
jest.mock('react-native-screens/experimental', () => ({
  SafeAreaView: jest.requireActual('react-native').View,
}));

// oxlint-disable-next-line vitest/prefer-import-in-mock -- The palette sheet clears the status bar itself; the host has no inset here.
jest.mock('react-native-safe-area-context', () => ({
  useSafeAreaInsets: () => ({ top: 0, left: 0, right: 0, bottom: 0 }),
}));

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
    // The Outbox resumes the account before it retries; nothing here waits to resume.
    resume: () => Promise.resolve(),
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

// Capture queued native input at the same composite-fiber boundary used by fireEvent. With the
// compact Reply picker open, its choice shares the toolbar button's label and renders last.
const queuedPress = (label: string, event = 'onPress') => {
  let fiber = screen.getAllByLabelText(label).at(-1)?.unstable_fiber ?? null;
  while (fiber !== null) {
    const handler = fiber.memoizedProps?.[event];
    if (typeof handler === 'function') {
      return (text?: string) => {
        handler(text);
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

const ignore = () => undefined;
// The titles the reader's More menu lists.
const moreTitles = () =>
  screen
    .getByLabelText('More')
    .props.sections.flatMap(
      ({ items }: { items: ReadonlyArray<{ title: string }> }) =>
        items.map(({ title }) => title),
    );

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

const authorized = () => Promise.resolve();
// Reads the Inbox at once, as a test's refresh does.
const refreshAtOnce = (load: () => Promise<void>) => load();

// The app's composition: the Inbox column and the detail column, which shows the composer.
function App({
  registration,
  mailboxes: providedMailboxes,
  drafts,
  openAccount = ignore,
  onRebind = ignore,
  onCompose = ignore,
  initialDraft,
  profile,
  composeFrom = 'inbox',
  nativeToolbar = false,
  mailTemplates,
  sendReminders,
  outbox,
  authorizeMailbox = authorized,
  expandable = false,
  refreshInbox = refreshAtOnce,
}: {
  readonly mailboxes?: MailboxList;
  // The Outbox Send admits to; without one, Send waits as for a mailbox this device cannot use.
  readonly outbox?: ReturnType<typeof createOutbox>;
  readonly authorizeMailbox?: (connection: string) => Promise<void>;
  readonly registration: ReturnType<typeof account>;
  readonly drafts: ReturnType<typeof createDrafts>;
  readonly openAccount?: (destination?: string) => void;
  readonly onRebind?: (id: string) => void;
  readonly onCompose?: (id: string) => void;
  readonly initialDraft?: string;
  readonly profile?: string;
  readonly composeFrom?: 'inbox' | 'mailboxes' | 'both';
  readonly nativeToolbar?: boolean;
  readonly mailTemplates?: ReturnType<typeof createMailTemplates>;
  readonly sendReminders?: ReturnType<typeof createSendReminders>;
  // Offers the window-level Expand, as a regular-width iPad window does.
  readonly expandable?: boolean;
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
  const [expanded, setExpanded] = useState(false);
  const [selected, setSelected] = useState<Selection>();
  const [view, setView] = useState<MailboxView>({});
  const compose = (id: string) => {
    setComposing(id);
    onCompose(id);
  };
  return (
    <CommandPaletteProvider>
      <AccountContext
        value={{
          mailboxes: mailboxesOf(snapshot),
          openAccount,
          authorizeMailbox,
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
          sendReminders={sendReminders}
          {...(outbox === undefined ? {} : { outbox })}>
          <ProfileScope profile={profile}>
            <Mailboxes
              {...(composeFrom === 'inbox' ? {} : { onCompose: compose })}
              view={view}
              onView={setView}
              onProfile={() => undefined}
            />
            <Inbox
              bar={nativeToolbar}
              composing={composing}
              onCompose={composeFrom === 'mailboxes' ? undefined : compose}
              onSelect={setSelected}
              onView={setView}
              selected={selected}
              view={view}
            />
            {composing === undefined ? null : (
              <DraftComposer
                id={composing}
                expanded={expanded}
                onExpand={
                  expandable
                    ? () => {
                        setExpanded((current) => !current);
                      }
                    : undefined
                }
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

const formatPanelControls = new Set([
  'Undo',
  'Redo',
  'Bold',
  'Italic',
  'Add Link',
  'Edit Link',
  'Title',
]);
const press = async (name: string) => {
  if (
    name === 'New Message' &&
    screen.queryByRole('button', { name }) === null
  ) {
    await fireEvent(
      screen.getByRole('header', { name: 'Mailboxes' }),
      'accessibilityAction',
      { nativeEvent: { actionName: 'openCommandPalette' } },
    );
  }
  // iPhone offers its file controls in the Add files menu, and Undo, Redo and formatting in the
  // Format panel the pill opens.
  const choice = addFilesChoice(name);
  if (choice !== undefined) {
    await act(async () => {
      choice();
    });
    return;
  }
  const formatting =
    formatPanelControls.has(name) &&
    screen.queryByRole('button', { name }) === null &&
    screen.queryByRole('button', { name: 'Format' }) !== null;
  if (formatting) {
    await press('Format');
  }
  const button = await screen.findByRole('button', { name });
  await act(async () => {
    await fireEvent.press(button);
  });
  // Closing the panel brings back the pill and Writing tools; a Link sheet keeps it open.
  if (formatting && !name.endsWith('Link')) {
    await press('Close Format');
  }
};

// On iPhone, keeps the Format panel's controls on screen until closeFormat.
const openFormat = async (on: Pick<typeof screen, 'queryByRole'> = screen) => {
  const format = on.queryByRole('button', { name: 'Format' });
  if (format !== null) {
    await act(async () => {
      await fireEvent.press(format);
    });
  }
};

interface StyleMenu {
  readonly sections: ReadonlyArray<{
    readonly items: ReadonlyArray<{
      readonly id: string;
      readonly title: string;
      readonly subtitle?: string;
      readonly checked?: boolean;
    }>;
  }>;
  readonly onSelect: (event: { nativeEvent: { id: string } }) => void;
}
const isStyleMenu = (props: unknown): props is StyleMenu =>
  Predicate.hasProperty(props, 'sections') &&
  Predicate.hasProperty(props, 'onSelect');

// The iPad format bar's Text style system menu, as its native button receives it.
const textStyleMenu = () => {
  const props: unknown = screen.getByLabelText('Text style').props;
  ok(isStyleMenu(props));
  return props;
};

// The native context menu around a rendered control.
const contextMenuAround = (element: Parameters<typeof fireEvent.press>[0]) => {
  let node = element.parent;
  while (node !== null && node.type !== 'UnwiredContextMenu') {
    node = node.parent;
  }
  ok(node, 'Expected a context menu');
  return node;
};

// The scroll view around a rendered control.
const scrollViewAround = (element: Parameters<typeof fireEvent.press>[0]) => {
  let node = element.parent;
  while (node !== null && node.type !== 'RCTScrollView') {
    node = node.parent;
  }
  ok(node, 'Expected a scroll view');
  return node;
};

// An asset row's context menu, which a touch and hold opens.
const assetMenuOf = (row: Parameters<typeof fireEvent.press>[0]) => {
  const props: unknown = contextMenuAround(row).props;
  ok(isStyleMenu(props));
  return props;
};

const checkedInAssetMenu = (row: Parameters<typeof fireEvent.press>[0]) =>
  assetMenuOf(row)
    .sections.flatMap(({ items }) => items)
    .filter((item) => item.checked === true)
    .map(({ title }) => title);

const chooseFromAssetMenu = async (
  row: Parameters<typeof fireEvent.press>[0],
  title: string,
) => {
  const { sections, onSelect } = assetMenuOf(row);
  const item = sections
    .flatMap(({ items }) => items)
    .find((each) => each.title === title);
  ok(item);
  await act(async () => {
    onSelect({ nativeEvent: { id: item.id } });
  });
};

// The native view taking a hardware keyboard's arrow keys around a rendered field.
const arrowKeysAround = (element: Parameters<typeof fireEvent.press>[0]) => {
  let node = element.parent;
  while (node !== null && node.type !== 'UnwiredArrowKeys') {
    node = node.parent;
  }
  ok(node !== null);
  return node;
};

const closeFormat = async () => {
  if (screen.queryByRole('button', { name: 'Close Format' }) !== null) {
    await press('Close Format');
  }
};

// One encrypted document on this device for the synthetic account, as native code keeps Mail
// Templates and Send Reminders; `refusing` makes a write fail as locked storage does.
function documentStorage() {
  const state = {
    revision: 0,
    document: null as string | null,
    refusing: false,
    unreadable: false,
  };
  return {
    state,
    open: () =>
      state.unreadable
        ? Promise.reject(Object.assign(new Error('locked'), { code: 'locked' }))
        : Promise.resolve({
            owner: 'synthetic-product-account',
            revision: state.revision,
            document: state.document,
          }),
    commit: (owner: string, expectedRevision: number, document: string) => {
      if (state.refusing || expectedRevision !== state.revision) {
        return Promise.reject(
          Object.assign(new Error('locked'), { code: 'locked' }),
        );
      }
      Object.assign(state, { revision: expectedRevision + 1, document });
      return Promise.resolve({ owner, revision: state.revision });
    },
  };
}

// Mail Template storage on this device for `registration`'s account.
function templateStorage(registration: ReturnType<typeof account>) {
  const { state, open, commit } = documentStorage();
  const native = { openMailTemplates: open, commitMailTemplates: commit };
  return { state, store: createMailTemplates(native, registration) };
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

// Opens a Draft from alex's mailbox in the `size` layout with the content `edit` gives it, beside
// Mail Template storage holding what `seed` saves and Send Reminder storage synchronizing through
// `sync` when given. `reopen` opens it again in a new composer.
async function composeWithTemplates(
  size: 'compact' | 'regular',
  edit: (draft: Draft) => Draft,
  {
    seed,
    sync,
  }: Readonly<{
    seed?: (store: ReturnType<typeof createMailTemplates>) => Promise<void>;
    sync?: NativeSendReminderSync;
  }> = {},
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
    // StrictMode replays effects, as development builds do.
    await render(
      <StrictMode>
        <ComposerLayoutContext value={{ size, avoidKeyboard: true, top: 0 }}>
          <App
            drafts={drafts}
            registration={registration}
            initialDraft={id}
            mailTemplates={templates.store}
            sendReminders={reminders.store}
          />
        </ComposerLayoutContext>
      </StrictMode>,
    );
    await screen.findByLabelText('Message body');
    // The composer reads its templates and reminder after it opens.
    await act(async () => {
      await templates.store.templates(defaultProfile);
      await reminders.store.reminders(defaultProfile);
    });
  };
  await reopen();
  return { ...templates, registration, reminders, drafts, id, reopen };
}

// Close asks about a changed Draft; Save Draft stores it and closes.
const saveDraft = async () => {
  await press('Close');
  await press('Save Draft');
};

// Nothing is stored while editing, so read the body as the editor draws it: each span with the
// marks its style shows. A link draws underlined; its destination is not drawn.
type Shown = ReturnType<typeof screen.getByLabelText>;
const leaves = (node: Shown): Shown[] =>
  node.children.flatMap((child) => {
    if (typeof child === 'string') {
      return [];
    }
    return child.type === 'Text' && typeof child.props.children === 'string'
      ? [child]
      : leaves(child);
  });
const spanOf = ({ props }: Shown) => {
  const style = StyleSheet.flatten(props.style) ?? {};
  const marks = [
    style.fontWeight === '700' ? 'bold' : undefined,
    style.fontStyle === 'italic' ? 'italic' : undefined,
    style.fontFamily === 'Menlo' ? 'code' : undefined,
  ].filter((mark) => mark !== undefined);
  return {
    text: String(props.children),
    ...(marks.length === 0 ? {} : { marks }),
    ...(style.textDecorationLine?.includes('underline') === true
      ? { underlined: true }
      : {}),
  };
};
// Each line with its list marker as drawn.
const shownLines = () =>
  screen
    .getByLabelText('Message body')
    .children.filter((line) => typeof line !== 'string')
    .map((line) => ({
      marker: line.children
        .filter((child) => typeof child === 'string')
        .join('')
        .replace(/\n$/u, ''),
      spans: leaves(line).map(spanOf),
    }));
const shownSpans = () => shownLines().flatMap(({ spans }) => spans);
// Each body line's own line height.
const lineHeights = () =>
  screen
    .getByLabelText('Message body')
    .children.flatMap((line) =>
      typeof line === 'string'
        ? []
        : [
            StyleSheet.flatten<StyleProp<TextStyle>>(line.props.style)
              ?.lineHeight,
          ],
    );
// Each body line's alignment and its spans' flattened styles, the span color over the line's.
const shownFormatting = (body: Shown) =>
  body.children.flatMap((line) =>
    typeof line === 'string'
      ? []
      : [
          {
            align: StyleSheet.flatten<StyleProp<TextStyle>>(line.props.style)
              ?.textAlign,
            spans: line.children.flatMap((span) =>
              typeof span === 'string'
                ? []
                : [
                    {
                      color: StyleSheet.flatten<StyleProp<TextStyle>>([
                        body.props.style,
                        line.props.style,
                      ])?.color,
                      ...StyleSheet.flatten<StyleProp<TextStyle>>(
                        span.props.style,
                      ),
                    },
                  ],
            ),
          },
        ],
  );

// Gmail answers each body download once `answer` settles, and fails it when `answer` rejects.
const answerBodies = (
  gmail: ReturnType<typeof createSyntheticGmail>,
  answer: () => Promise<undefined>,
) => {
  const { gmailRequest } = gmail.native;
  gmail.native.gmailRequest = async (...request) => {
    if (
      request[1].some(([key, value]) => key === 'format' && value === 'full')
    ) {
      await answer();
    }
    return gmailRequest(...request);
  };
};

// With the compact Reply picker open, its choice shares the toolbar button's name and renders last.
const pressLast = async (name: string) => {
  const button = screen.getAllByRole('button', { name }).at(-1);
  if (button === undefined) {
    throw new Error(`Expected a last button named ${name}`);
  }
  await act(async () => {
    await fireEvent.press(button);
  });
};

// Delegate replacements emit a synthetic key; delegate-bypassing edits do not.
const deletionKey = async (
  body: Parameters<typeof fireEvent>[0],
  reported: boolean,
) => {
  if (reported) {
    await fireEvent(body, 'keyPress', { nativeEvent: { key: 'Backspace' } });
  }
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

// Two sending mailboxes, each with the signature fields given.
const signedMailboxes = (
  signatures: Readonly<{ alex: object; other: object }>,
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
// Drafts that start with their From identity's signature, as the app's host makes them.
const signedDrafts = (registration: ReturnType<typeof account>) =>
  createDrafts(
    createSyntheticDrafts(() => 'synthetic-product-account').native,
    registration,
    undefined,
    { signed: true },
  );
const changeFrom = async (from: string, to: string) =>
  choose(`Send from ${from}`, `Send from ${to}`);
const signatureKept = 'You edited this signature, so it wasn’t replaced.';
const signatureUnread = 'Your signature couldn’t be read, so it wasn’t added.';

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
        composeFrom="both"
        mailboxes={{
          ...connections,
          getSnapshot: connections.getConnections,
        }}
      />,
    );
    // The Command Palette's New Message follows the floating bar's button.
    const palette = async () => {
      await fireEvent(
        screen.getByRole('header', { name: 'Inbox' }),
        'accessibilityAction',
        { nativeEvent: { actionName: 'openCommandPalette' } },
      );
      return within(screen.getByTestId('command-palette'));
    };
    await press('Inbox. In imap@example.invalid');
    const newMessage = screen.getByRole('button', {
      name: 'New Message',
      disabled: true,
    });
    expect(newMessage).toBeDisabled();
    await act(async () => {
      await fireEvent.press(newMessage);
    });
    const receiveOnly = await palette();
    expect(
      receiveOnly.queryByRole('button', { name: 'New Message' }),
    ).toBeNull();
    await press('Cancel');
    expect(draftsOf(drafts.getSnapshot())).toHaveLength(0);
    await press('All Inboxes');
    const unified = await palette();
    const command = unified.getByRole('button', { name: 'New Message' });
    await act(async () => {
      await fireEvent.press(command);
    });
    await expect(
      screen.findByRole('button', { name: 'Send from alex@example.invalid' }),
    ).resolves.toBeSelected();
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
    ).resolves.toBeSelected();
    expect(draftsOf(drafts.getSnapshot())[0]?.connection).toBe(alex);
  });

  it.each(['inbox', 'mailboxes'] as const)(
    'creates a Draft from %s only in the window’s Profile',
    async (origin) => {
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
          composeFrom={origin}
          drafts={drafts}
          registration={registration}
          profile={profile}
        />
      );
      const app = await render(view('work'));
      await press('New Message');
      await expect(
        screen.findByRole('button', {
          name: 'Send from other@example.invalid',
        }),
      ).resolves.toHaveProp(
        'accessibilityState',
        // The From pop-up also reports whether its menu is open.
        expect.objectContaining({ selected: true, disabled: false }),
      );
      expect(
        screen.queryByRole('button', {
          name: 'Send from alex@example.invalid',
        }),
      ).toBeNull();
      expect(draftsOf(drafts.getSnapshot())[0]?.connection).toBe(other);
      await press('Close');
      await app.rerender(view('unknown'));
      expect(
        screen.getByRole('button', { name: 'New Message' }),
      ).toBeDisabled();
    },
  );

  it('creates a Draft from the Profile’s Default Sending Identity, even one that cannot send', async () => {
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
  });

  it("starts a Draft with its From identity's signature and follows From changes", async () => {
    expect.hasAssertions();
    const registration = account(
      signedMailboxes({
        alex: { signature: typedBody('Alex Morgan') },
        other: { signature: typedBody('Other Person') },
      }),
    );
    const drafts = signedDrafts(registration);
    const announce = jest.spyOn(
      AccessibilityInfo,
      'announceForAccessibilityWithOptions',
    );
    await render(
      <App
        drafts={drafts}
        registration={registration}
      />,
    );
    // S1: the signature follows the body under a caption naming its identity.
    await press('New Message');
    expect(
      screen.getByLabelText('Signature for alex@example.invalid'),
    ).toBeOnTheScreen();
    expect(draftsOf(drafts.getSnapshot())[0]?.signature).toStrictEqual(
      typedBody('Alex Morgan'),
    );

    // S2: changing From swaps an unedited signature and says so, and one Undo restores both.
    await changeFrom('alex@example.invalid', 'other@example.invalid');
    expect(
      screen.getByLabelText('Signature for other@example.invalid'),
    ).toHaveTextContent('Other Person');
    expect(announce).toHaveBeenCalledWith(
      'Signature changed to the one for other@example.invalid.',
      { queue: true },
    );
    announce.mockRestore();
    // Editing the swapped signature offers nothing until From changes again.
    await fireEvent.changeText(
      screen.getByLabelText('Signature for other@example.invalid'),
      'Other',
    );
    expect(screen.getByLabelText('Edited signature')).toBeOnTheScreen();
    expect(screen.queryByText(signatureKept)).not.toBeOnTheScreen();
    await press('Undo');
    await press('Undo');
    expect(
      screen.getByLabelText('Signature for alex@example.invalid'),
    ).toHaveTextContent('Alex Morgan');

    // S3: an edited signature stays through a From change, which offers the identity's instead.
    await fireEvent.changeText(
      screen.getByLabelText('Signature for alex@example.invalid'),
      'Alex',
    );
    await changeFrom('alex@example.invalid', 'other@example.invalid');
    expect(screen.getByText(signatureKept)).toBeOnTheScreen();
    // The banner stays through a body edit, and Undo past the answer brings it back.
    await fireEvent.changeText(screen.getByLabelText('Message body'), 'Hi');
    expect(screen.getByText(signatureKept)).toBeOnTheScreen();
    await press('Replace Signature');
    expect(screen.queryByText(signatureKept)).not.toBeOnTheScreen();
    expect(
      screen.getByLabelText('Signature for other@example.invalid'),
    ).toBeOnTheScreen();
    await press('Undo');
    expect(screen.getByText(signatureKept)).toBeOnTheScreen();
    await press('Redo');
    expect(screen.queryByText(signatureKept)).not.toBeOnTheScreen();
    await fireEvent.changeText(
      screen.getByLabelText('Signature for other@example.invalid'),
      'Other',
    );
    await changeFrom('other@example.invalid', 'alex@example.invalid');
    await press('Keep Edited Signature');
    expect(screen.queryByText(signatureKept)).not.toBeOnTheScreen();
    // Keep holds for the rest of the Draft.
    await changeFrom('alex@example.invalid', 'other@example.invalid');
    expect(screen.queryByText(signatureKept)).not.toBeOnTheScreen();
    expect(screen.getByLabelText('Edited signature')).toHaveTextContent(
      'Other',
    );
    // Deleting all its text removes the signature, which the saved Draft leaves out.
    await fireEvent.changeText(screen.getByLabelText('Edited signature'), '');
    expect(screen.queryByLabelText('Edited signature')).not.toBeOnTheScreen();
    await saveDraft();
    expect(draftsOf(drafts.getSnapshot())[0]?.signature).toBeUndefined();
  });

  it('moves between the body and its signature with an iPad hardware keyboard, where Command-Z undoes a From change with its signature swap', async () => {
    expect.hasAssertions();
    const platform = jest.replaceProperty(
      jest.requireActual<{ ipad: boolean }>('../src/inbox-styles.ts'),
      'ipad',
      true,
    );
    try {
      const registration = account(
        signedMailboxes({
          alex: { signature: typedBody('Alex Morgan') },
          other: { signature: typedBody('Other Person') },
        }),
      );
      await render(
        <ComposerLayoutContext
          value={{ size: 'compact', avoidKeyboard: true, top: 0 }}>
          <App
            drafts={signedDrafts(registration)}
            registration={registration}
          />
        </ComposerLayoutContext>,
      );
      await press('New Message');
      const body = screen.getByLabelText('Message body');
      const signature = () =>
        screen.getByLabelText('Signature for alex@example.invalid');
      // Tab outside a list and Down Arrow from the body's last line move into the signature, and
      // Shift-Tab moves back; the keyboard keeps the other direction.
      expect(arrowKeysAround(body).props).toMatchObject({
        tabs: false,
        forwardTab: true,
        backTab: false,
        down: true,
      });
      expect(arrowKeysAround(signature()).props).toMatchObject({
        tabs: false,
        forwardTab: false,
        backTab: true,
      });
      const focus = jest.spyOn(TextInput.prototype, 'focus');
      await act(async () => {
        arrowKeysAround(body).props.onTab({ nativeEvent: { shift: false } });
        arrowKeysAround(body).props.onDown();
        arrowKeysAround(signature()).props.onTab({
          nativeEvent: { shift: true },
        });
      });
      expect(
        focus.mock.contexts.map(
          (field: { props: { accessibilityLabel?: string } }) =>
            field.props.accessibilityLabel,
        ),
      ).toStrictEqual([
        'Signature for alex@example.invalid',
        'Signature for alex@example.invalid',
        'Message body',
      ]);
      focus.mockRestore();
      // The signature holds no Inline Image, until it loses the caret or its last character.
      const insertImage = (disabled: boolean) => [
        'Insert Image',
        'photo.on.rectangle',
        disabled,
      ];
      const shownInsertImage = () => menuGroups('Add files')?.[0]?.[2];
      await fireEvent(signature(), 'focus');
      expect(shownInsertImage()).toStrictEqual(insertImage(true));
      await fireEvent(signature(), 'blur');
      expect(shownInsertImage()).toStrictEqual(insertImage(false));
      await fireEvent(signature(), 'focus');
      await fireEvent.changeText(signature(), '');
      expect(screen.queryByLabelText('Edited signature')).not.toBeOnTheScreen();
      expect(shownInsertImage()).toStrictEqual(insertImage(false));
      // Command-Z undoes a step, here the deletion and then a From change with its signature swap;
      // Shift-Command-Z redoes it.
      await act(async () => {
        arrowKeysAround(body).props.onUndo({ nativeEvent: { redo: false } });
      });
      expect(signature()).toHaveTextContent('Alex Morgan');
      await changeFrom('alex@example.invalid', 'other@example.invalid');
      await act(async () => {
        arrowKeysAround(body).props.onUndo({ nativeEvent: { redo: false } });
      });
      expect(signature()).toHaveTextContent('Alex Morgan');
      expect(
        screen.getByLabelText('Send from alex@example.invalid'),
      ).toBeOnTheScreen();
      await act(async () => {
        arrowKeysAround(signature()).props.onUndo({
          nativeEvent: { redo: true },
        });
      });
      expect(
        screen.getByLabelText('Signature for other@example.invalid'),
      ).toHaveTextContent('Other Person');
    } finally {
      platform.restore();
    }
  });

  it('announces each From change that keeps an edited signature', async () => {
    expect.hasAssertions();
    const registration = account(
      signedMailboxes({
        alex: { signature: typedBody('Alex Morgan') },
        other: { signature: typedBody('Other Person') },
      }),
    );
    await render(
      <App
        drafts={signedDrafts(registration)}
        registration={registration}
      />,
    );
    await press('New Message');
    await fireEvent.changeText(
      screen.getByLabelText('Signature for alex@example.invalid'),
      'Alex',
    );
    const announce = jest.spyOn(
      AccessibilityInfo,
      'announceForAccessibilityWithOptions',
    );
    await changeFrom('alex@example.invalid', 'other@example.invalid');
    await changeFrom('other@example.invalid', 'alex@example.invalid');
    expect(
      announce.mock.calls.filter(([words]) => words === signatureKept),
    ).toHaveLength(2);
    announce.mockRestore();
  });

  it('starts a Draft without its identity’s signature when it cannot be read, until Try Again reads it', async () => {
    expect.hasAssertions();
    const registration = account(
      signedMailboxes({ alex: { signatureUnreadable: true }, other: {} }),
    );
    await render(
      <App
        drafts={signedDrafts(registration)}
        registration={registration}
        refreshInbox={async (load) => {
          registration.change(
            signedMailboxes({
              alex: { signature: typedBody('Alex Morgan') },
              other: {},
            }),
          );
          await load();
        }}
      />,
    );
    await press('New Message');
    // S5: a warning where the signature would be.
    expect(screen.getByText(signatureUnread)).toBeOnTheScreen();
    // S4: an identity without a signature shows nothing.
    await changeFrom('alex@example.invalid', 'other@example.invalid');
    expect(screen.queryByText(signatureUnread)).not.toBeOnTheScreen();
    expect(screen.queryByLabelText(/^Signature for/u)).not.toBeOnTheScreen();
    await press('Undo');
    await press('Try Again to add your signature');
    await expect(
      screen.findByLabelText('Signature for alex@example.invalid'),
    ).resolves.toHaveTextContent('Alex Morgan');
    expect(screen.queryByText(signatureUnread)).not.toBeOnTheScreen();
  });

  it('warns after a From change to an unreadable signature, even once the Draft’s was deleted, and not after Keep', async () => {
    expect.hasAssertions();
    const registration = account(
      signedMailboxes({
        alex: { signature: typedBody('Alex Morgan') },
        other: { signatureUnreadable: true },
      }),
    );
    await render(
      <App
        drafts={signedDrafts(registration)}
        registration={registration}
      />,
    );
    await press('New Message');
    await fireEvent.changeText(
      screen.getByLabelText('Signature for alex@example.invalid'),
      '',
    );
    await changeFrom('alex@example.invalid', 'other@example.invalid');
    expect(screen.getByText(signatureUnread)).toBeOnTheScreen();
    // Send stays available while it warns.
    expect(screen.getByRole('button', { name: 'Send' })).toBeEnabled();
    // Keep Edited Signature asks for none later, even from an unreadable one.
    await changeFrom('other@example.invalid', 'alex@example.invalid');
    expect(screen.queryByText(signatureUnread)).not.toBeOnTheScreen();
    await press('Keep Edited Signature');
    await changeFrom('alex@example.invalid', 'other@example.invalid');
    expect(screen.queryByText(signatureUnread)).not.toBeOnTheScreen();
    expect(screen.queryByText(signatureKept)).not.toBeOnTheScreen();
  });

  it('asks for sign-in under From on iPhone while the Draft’s mailbox cannot send', async () => {
    expect.hasAssertions();
    const graph = (state: 'authorization' | 'connected') =>
      JSON.stringify([
        { id: alex, address: 'alex@example.invalid', state: 'connected' },
        {
          id: other,
          address: 'other@example.invalid',
          provider: 'microsoft-graph',
          state,
          sendingDefault: true,
        },
      ]);
    const initial = {
      ...connected(['alex@example.invalid', 'other@example.invalid']),
      mailboxes: graph('authorization'),
    };
    const registration = account(initial);
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    const drafts = createDrafts(storage.native, registration);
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
    const outbox = createOutbox({
      drafts,
      mailboxes,
      registration,
      claims: undefined,
    });
    const authorizeMailbox = jest.fn(() => Promise.resolve());
    try {
      await render(
        <ComposerLayoutContext
          value={{ size: 'compact', avoidKeyboard: true, top: 0 }}>
          <App
            drafts={drafts}
            mailboxes={mailboxes}
            outbox={outbox}
            authorizeMailbox={authorizeMailbox}
            registration={registration}
          />
        </ComposerLayoutContext>,
      );
      await press('New Message');
      await fireEvent.changeText(
        await screen.findByLabelText('To'),
        'sam@example.invalid',
      );
      await fireEvent(screen.getByLabelText('To'), 'submitEditing');
      const reason =
        'Microsoft 365 needs you to sign in again before this address can send.';
      const send = () => screen.getByRole('button', { name: 'Send' });
      expect(screen.getByText(reason)).toBeOnTheScreen();
      expect(send()).toBeDisabled();
      expect(send()).toHaveProp('accessibilityHint', reason);
      await press('Sign In…');
      expect(authorizeMailbox).toHaveBeenCalledWith(other);
      // Signed in again, the banner goes and Send is available.
      await act(() => {
        registration.change({ ...initial, mailboxes: graph('connected') });
      });
      expect(screen.queryByText(reason)).toBeNull();
      expect(send()).not.toBeDisabled();
    } finally {
      outbox.dispose();
    }
  });

  it('takes a Send that waits for a recipient to the field it waits for on iPhone', async () => {
    expect.hasAssertions();
    const focus = jest.spyOn(TextInput.prototype, 'focus');
    const registration = account(connected(['alex@example.invalid']));
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    const drafts = createDrafts(storage.native, registration);
    const mailboxes = createMailboxes(
      syntheticConnections({ [alex]: createSyntheticGmail({ messages: 1 }) }),
      registration,
    );
    const outbox = createOutbox({
      drafts,
      mailboxes,
      registration,
      claims: undefined,
    });
    // The fields focused, by name: each call's receiver is the mocked input.
    const focused = () =>
      focus.mock.contexts.map(
        (input: Component<TextInputProps>) => input.props.accessibilityLabel,
      );
    try {
      await render(
        <ComposerLayoutContext
          value={{ size: 'compact', avoidKeyboard: true, top: 0 }}>
          <App
            drafts={drafts}
            mailboxes={mailboxes}
            outbox={outbox}
            registration={registration}
          />
        </ComposerLayoutContext>,
      );
      await press('New Message');
      await screen.findByLabelText('To');
      const send = () => screen.getByRole('button', { name: 'Send' });
      // Send is dimmed and names the reason, and pressing it focuses To, which says it too.
      expect(send()).toHaveProp(
        'accessibilityHint',
        'Add a recipient to send.',
      );
      focus.mockClear();
      await act(async () => {
        await fireEvent.press(send());
      });
      expect(focused()).toStrictEqual(['To']);
      expect(screen.getByText('Add a recipient to send.')).toBeOnTheScreen();
      // Unfinished text still being typed in Cc: Send focuses Cc, which then says why.
      await fireEvent.changeText(
        screen.getByLabelText('To'),
        'sam@example.invalid',
      );
      await fireEvent(screen.getByLabelText('To'), 'submitEditing');
      await press('Show Cc and Bcc');
      await fireEvent.changeText(screen.getByLabelText('Cc'), 'kim@example');
      // A valid address still being typed in To leaves Cc the field Send waits for.
      await fireEvent.changeText(
        screen.getByLabelText('To'),
        'lee@example.invalid',
      );
      const incomplete =
        '“kim@example” is not a complete address. Correct it to send.';
      expect(screen.queryByText(incomplete)).toBeNull();
      focus.mockClear();
      await act(async () => {
        await fireEvent.press(send());
      });
      expect(focused()).toStrictEqual(['Cc']);
      expect(screen.getByText(incomplete)).toBeOnTheScreen();
    } finally {
      focus.mockRestore();
      outbox.dispose();
    }
  });

  it('says why Send waits on one line above a docked iPad reply’s Send', async () => {
    expect.hasAssertions();
    const registration = account(connected(['alex@example.invalid']));
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    const drafts = createDrafts(storage.native, registration);
    const mailboxes = createMailboxes(
      syntheticConnections({ [alex]: createSyntheticGmail({ messages: 1 }) }),
      registration,
    );
    const outbox = createOutbox({
      drafts,
      mailboxes,
      registration,
      claims: undefined,
    });
    await drafts.load();
    const created = await drafts.create({
      id: alex,
      address: 'alex@example.invalid',
    });
    ok(created);
    const id: string = created;
    const draft = draftsOf(drafts.getSnapshot()).find((each) => each.id === id);
    ok(draft);
    await drafts.update(
      {
        ...draft,
        subject: 'Re: Plans',
        response: {
          kind: 'reply',
          message: 'plans',
          inReplyTo: '<plans@example.invalid>',
          references: [],
        },
      },
      draft,
    );
    try {
      await render(
        <ComposerLayoutContext
          value={{ size: 'regular', avoidKeyboard: true, top: 0 }}>
          <App
            drafts={drafts}
            mailboxes={mailboxes}
            outbox={outbox}
            registration={registration}
            initialDraft={id}
          />
        </ComposerLayoutContext>,
      );
      await screen.findByLabelText('Message body');
      const required = 'Add a recipient to send.';
      const send = () => screen.getByRole('button', { name: 'Send' });
      // The line above Send says it once; To does not repeat it.
      expect(screen.getAllByText(required)).toHaveLength(1);
      expect(send()).toBeDisabled();
      expect(send()).toHaveProp('accessibilityHint', required);
      // Unfinished text: Send's hint names it, and the line above Send stays short.
      await fireEvent.changeText(screen.getByLabelText('To'), 'sam@example');
      expect(send()).toHaveProp(
        'accessibilityHint',
        '“sam@example” is not a complete address. Correct it to send.',
      );
      expect(screen.getByText(required)).toBeOnTheScreen();
      await fireEvent.changeText(
        screen.getByLabelText('To'),
        'sam@example.invalid',
      );
      await fireEvent(screen.getByLabelText('To'), 'submitEditing');
      expect(screen.queryByText(required)).toBeNull();
      expect(send()).not.toBeDisabled();
    } finally {
      outbox.dispose();
    }
  });

  // A stored Draft from Alex's mailbox, now in `state` at `address`, as a reply when `reply`,
  // opened in the composer.
  const openStored = async ({
    reply,
    state = 'connected',
    address = 'alex@example.invalid',
    to = [],
  }: {
    readonly reply: boolean;
    readonly state?: 'authorization' | 'connected';
    readonly address?: string;
    readonly to?: Draft['to'];
  }) => {
    const initial = connected(['alex@example.invalid']);
    const registration = account(initial);
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    const drafts = createDrafts(storage.native, registration);
    const mailboxes = createMailboxes(
      syntheticConnections({ [alex]: createSyntheticGmail({ messages: 1 }) }),
      registration,
    );
    const outbox = createOutbox({
      drafts,
      mailboxes,
      registration,
      claims: undefined,
    });
    await drafts.load();
    const created = await drafts.create({
      id: alex,
      address: 'alex@example.invalid',
    });
    ok(created);
    const id: string = created;
    const draft = draftsOf(drafts.getSnapshot()).find((each) => each.id === id);
    ok(draft);
    await drafts.update(
      {
        ...draft,
        to,
        subject: 'Re: Plans',
        ...(reply && {
          response: {
            kind: 'reply',
            message: 'plans',
            inReplyTo: '<plans@example.invalid>',
            references: [],
          },
        }),
      },
      draft,
    );
    // The mailbox needs sign-in only after the Draft is made, which it would refuse.
    registration.change({
      ...initial,
      mailboxes: JSON.stringify([{ id: alex, address, state }]),
    });
    const authorizeMailbox = jest.fn(() => Promise.resolve());
    await render(
      <ComposerLayoutContext
        value={{
          size: reply ? 'regular' : 'compact',
          avoidKeyboard: true,
          top: 0,
        }}>
        <App
          drafts={drafts}
          mailboxes={mailboxes}
          outbox={outbox}
          authorizeMailbox={authorizeMailbox}
          registration={registration}
          initialDraft={id}
        />
      </ComposerLayoutContext>,
    );
    await screen.findByLabelText('Message body');
    return { outbox, authorizeMailbox };
  };

  it.each([
    ['on iPhone', false],
    ['in a docked iPad reply', true],
  ])(
    'says why Send waits for an address among the notices %s',
    async (_, reply) => {
      expect.hasAssertions();
      const { outbox } = await openStored({
        reply,
        to: [{ address: 'žofie@example.invalid' }],
      });
      try {
        const reason =
          'An address in this message uses characters this app cannot send yet. Use a plain email address.';
        const send = screen.getByRole('button', { name: 'Send' });
        expect(screen.getByText(reason)).toBeOnTheScreen();
        expect(send).toBeDisabled();
        expect(send).toHaveProp('accessibilityHint', reason);
      } finally {
        outbox.dispose();
      }
    },
  );

  const from = 'alex@example.invalid, cannot send';

  it.each([
    {
      place: 'beside Send at the default text size',
      fontScale: 1,
      large: false,
      order: ['Message body', from, 'Send'],
    },
    {
      place: 'above the fields at an accessibility text size',
      fontScale: 2,
      large: true,
      order: [from, 'Message body', 'Send'],
    },
  ])(
    'asks for sign-in with a docked iPad reply’s From $place',
    async ({ fontScale, large, order }) => {
      expect.hasAssertions();
      const window = Dimensions.get('window');
      Dimensions.set({ window: { ...window, fontScale } });
      try {
        const { outbox, authorizeMailbox } = await openStored({
          reply: true,
          state: 'authorization',
          to: [{ address: 'sam@example.invalid' }],
        });
        try {
          // Queries list matches in the order they render.
          expect(
            screen
              .getAllByLabelText(/^(?:.*, cannot send|Message body|Send)$/u)
              .map(({ props }) => String(props.accessibilityLabel)),
          ).toStrictEqual(order);
          // The banner stays under From and Send, and at that size scrolls among the notices.
          const reason =
            'Gmail needs you to sign in again before this address can send.';
          expect(screen.getAllByText(reason)).toHaveLength(1);
          expect(isScrollable(screen.getByText(reason))).toBe(large);
          expect(screen.getByRole('button', { name: 'Send' })).toBeDisabled();
          await press('Sign In…');
          expect(authorizeMailbox).toHaveBeenCalledWith(alex);
        } finally {
          outbox.dispose();
        }
      } finally {
        Dimensions.set({ window });
      }
    },
  );

  it.each([
    ['stays under From at the default text size', 1, false],
    ['scrolls with the Draft at an accessibility text size', 2, true],
  ])(
    'asks for sign-in on iPhone in a banner that %s',
    async (_, fontScale, scrolls) => {
      expect.hasAssertions();
      const window = Dimensions.get('window');
      Dimensions.set({ window: { ...window, fontScale } });
      try {
        const { outbox } = await openStored({
          reply: false,
          state: 'authorization',
          to: [{ address: 'sam@example.invalid' }],
        });
        try {
          expect(
            isScrollable(screen.getByRole('button', { name: 'Sign In…' })),
          ).toBe(scrolls);
        } finally {
          outbox.dispose();
        }
      } finally {
        Dimensions.set({ window });
      }
    },
  );

  it('keeps another sender warning among a docked iPad reply’s notices', async () => {
    expect.hasAssertions();
    const { outbox } = await openStored({
      reply: true,
      address: 'alex.new@example.invalid',
      to: [{ address: 'sam@example.invalid' }],
    });
    try {
      const reason =
        'This mailbox changed its address. Choose it again in From to use its current address, or choose another mailbox.';
      expect(isScrollable(screen.getByText(reason))).toBe(true);
      expect(screen.getByRole('button', { name: 'Send' })).toBeDisabled();
    } finally {
      outbox.dispose();
    }
  });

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

  it('keeps New Message usable after a Draft subscriber throws', async () => {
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
    const unsubscribe = drafts.subscribe(() => {
      throw new Error('subscriber failed');
    });
    await press('New Message');
    unsubscribe();
    expect(screen.queryByLabelText('Message body')).not.toBeOnTheScreen();
    expect(screen.getByRole('button', { name: 'New Message' })).toBeEnabled();
    await press('New Message');
    await expect(screen.findByLabelText('Message body')).resolves.toBeVisible();
  });

  // #2925: the iPhone frames space paragraphs 12pt apart.
  it('draws an empty line between written lines as a 12pt paragraph gap', async () => {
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
    // Until the next paragraph is written, its empty line and the caret's are whole lines.
    await fireEvent.changeText(
      screen.getByLabelText('Message body'),
      'Hi Tomáš,\n\n',
    );
    expect(lineHeights()).toStrictEqual([undefined, undefined, undefined]);
    await fireEvent.changeText(
      screen.getByLabelText('Message body'),
      'Hi Tomáš,\n\nThe lease',
    );
    expect(lineHeights()).toStrictEqual([undefined, 12, undefined]);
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
    // Removing the empty Draft unmounts the editor before Close finishes.
    await press('New Message');
    await press('Close');
    expect(screen.queryByLabelText('Message body')).not.toBeOnTheScreen();
    expect(
      screen.queryByText('This Draft is not available.'),
    ).not.toBeOnTheScreen();
    await press('New Message');
    await choose('Compose actions', 'Discard');
    await press('Discard Draft');
    expect(screen.queryByLabelText('Message body')).not.toBeOnTheScreen();
    expect(
      screen.queryByText('This Draft is not available.'),
    ).not.toBeOnTheScreen();
    expect(draftsOf(drafts.getSnapshot())).toStrictEqual([]);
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

  it('closes an empty composer without deleting content saved by another editor', async () => {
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
    const completed = { ...initial, subject: 'Completed in another editor' };
    await act(async () => {
      await current.update(completed, initial);
    });
    expect(screen.getByLabelText('Subject')).toHaveProp('value', '');
    await press('Close');
    const reopened = createDrafts(storage.native, registration);
    await reopened.load();
    expect(draftsOf(reopened.getSnapshot())).toHaveLength(1);
    expect(draftsOf(reopened.getSnapshot())[0]?.subject).toBe(
      'Completed in another editor',
    );
  });

  it('composes a rich-text Draft that is stored on Save Draft and reopens after relaunch without sending', async () => {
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
    await expect(
      screen.findByRole('button', {
        name: 'Send from alex@example.invalid',
      }),
    ).resolves.toHaveProp(
      'accessibilityState',
      // The From pop-up also reports whether its menu is open.
      expect.objectContaining({ selected: true, disabled: false }),
    );

    // Recipients become tokens; invalid text stays for correction and duplicates are refused.
    const to = screen.getByLabelText('To');
    await fireEvent.changeText(to, '"Maya Chen" <maya@example.com>, ');
    const maya = screen.getByRole('button', {
      name: 'To: Maya Chen <maya@example.com>',
    });
    expect(maya).toHaveProp('accessibilityHint', 'Removes this recipient');
    // A tap on the token removes the recipient.
    await fireEvent.press(maya);
    expect(
      screen.queryByRole('button', {
        name: 'To: Maya Chen <maya@example.com>',
      }),
    ).toBeNull();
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
    // The Format panel applies a semantic block change and closes without losing history.
    await press('Title');
    expect(screen.getByLabelText('Message body')).not.toHaveTextContent('•');
    expect(screen.queryByRole('button', { name: 'Title' })).toBeNull();
    await press('Undo');
    expect(screen.getByLabelText('Message body')).toHaveTextContent('• Notes');
    // Edits stay in the editor until Save Draft.
    expect(draftsOf(drafts.getSnapshot())[0]?.subject).toBe('');
    // Save Draft finishes an address still being typed, but not invalid text.
    await saveDraft();
    expect(
      screen.getByText(
        'Correct or remove the invalid address to close this Draft.',
      ),
    ).toBeOnTheScreen();
    await fireEvent.changeText(
      screen.getByLabelText('To'),
      'oliver@example.com',
    );
    await saveDraft();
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
    expect(systemMenu('alex@example.invalid, cannot send')).toStrictEqual([
      expect.objectContaining({
        title: 'renamed@example.invalid',
        accessibilityLabel: 'Send from renamed@example.invalid',
        checked: false,
      }),
    ]);
    await press('Close');
    await press(
      'Draft. Studio review. To Maya Chen, oliver@example.com. From alex@example.invalid',
    );
    await choose(
      'alex@example.invalid, cannot send',
      'Send from renamed@example.invalid',
    );
    expect(
      screen.queryByLabelText('alex@example.invalid, cannot send'),
    ).not.toBeOnTheScreen();
    expect(
      screen.getByRole('button', { name: 'Send from renamed@example.invalid' }),
    ).toHaveProp(
      'accessibilityState',
      expect.objectContaining({ selected: true, disabled: false }),
    );
    expect(systemMenu('Send from renamed@example.invalid')).toStrictEqual([
      expect.objectContaining({
        title: 'renamed@example.invalid',
        checked: true,
      }),
    ]);
    await saveDraft();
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
    await choose(
      'renamed@example.invalid, cannot send',
      'Send from other@example.invalid',
    );
    expect(
      screen.getByRole('button', { name: 'Send from other@example.invalid' }),
    ).toHaveProp(
      'accessibilityState',
      expect.objectContaining({ selected: true, disabled: false }),
    );
  });

  it('keeps Save Draft exclusive while saving despite queued Discard and later typing, and stores that typing', async () => {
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
    const queuedDiscard = queuedChoice('Compose actions', 'Discard');
    const queuedClose = queuedPress('Close');
    storage.hold();
    try {
      await fireEvent.changeText(
        screen.getByLabelText('Subject'),
        'Saving on Close',
      );
      await saveDraft();
      expect(
        screen.getByRole('button', { name: 'Compose actions' }),
      ).toBeDisabled();
      await act(() => {
        queuedDiscard();
      });
      expect(
        screen.queryByRole('button', { name: 'Discard Draft' }),
      ).toBeNull();
      expect(screen.getByRole('button', { name: 'Close' })).toBeDisabled();
      expect(screen.getByRole('button', { name: 'Send' })).toBeDisabled();
      await fireEvent.changeText(
        screen.getByLabelText('Subject'),
        'Typed while closing',
      );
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
        { subject: 'Typed while closing' },
      ]);
    } finally {
      storage.release();
    }
  });

  it('finishes recipient text entered while Save Draft waits and keeps invalid text open', async () => {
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
    await fireEvent.changeText(screen.getByLabelText('Subject'), 'Recipients');
    await press('Show Cc and Bcc');
    storage.hold();
    try {
      await saveDraft();
      await fireEvent.changeText(screen.getByLabelText('To'), 'not an address');
      await act(async () => {
        storage.release();
        await drafts.save();
      });
      await expect(
        screen.findByText(
          'Correct or remove the invalid address to close this Draft.',
        ),
      ).resolves.toBeOnTheScreen();
      expect(screen.getByLabelText('To')).toHaveProp('value', 'not an address');
      await fireEvent.changeText(
        screen.getByLabelText('To'),
        'maya@example.com',
      );
      storage.hold();
      await saveDraft();
      await fireEvent.changeText(
        screen.getByLabelText('Cc'),
        'oliver@example.com',
      );
      await act(async () => {
        storage.release();
        await drafts.save();
      });
      await waitFor(() => {
        expect(screen.queryByLabelText('Subject')).toBeNull();
      });
      const reopened = createDrafts(storage.native, registration);
      await reopened.load();
      expect(draftsOf(reopened.getSnapshot())).toMatchObject([
        {
          to: [{ address: 'maya@example.com' }],
          cc: [{ address: 'oliver@example.com' }],
        },
      ]);
      expect(draftsOf(reopened.getSnapshot())[0]?.entries).toBeUndefined();
    } finally {
      storage.release();
    }
  });

  it('suggests recent correspondents of the Draft’s Profile and accepts one by Return or tap', async () => {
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
        {
          id: 'pending-connection',
          address: 'pending@example.invalid',
          state: 'authorization',
        },
      ]),
    });
    const personal = createSyntheticGmail();
    personal.deliver({ from: 'Pending <pending@example.invalid>' });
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
    // Newest first, and Return takes the highlighted first; the Profile's own address and the
    // work Profile's correspondent never appear.
    await expect(
      screen.findByRole('button', {
        name: 'Anders Berg, anders@example.invalid',
      }),
    ).resolves.toHaveProp(
      'accessibilityState',
      expect.objectContaining({ selected: true }),
    );
    expect(screen.queryByText('Andrew Work')).toBeNull();
    await fireEvent(to, 'submitEditing');
    expect(
      screen.getByRole('button', {
        name: 'To: Anders Berg <anders@example.invalid>',
      }),
    ).toBeOnTheScreen();
    expect(to).toHaveProp('value', '');
    expect(screen.queryByLabelText('Recipient suggestions')).toBeNull();

    // A tap accepts a suggestion; one already in the Draft is not suggested again.
    await press('Show Cc and Bcc');
    const cc = screen.getByLabelText('Cc');
    await fireEvent.changeText(cc, 'an');
    expect(
      screen.queryByRole('button', {
        name: 'Anders Berg, anders@example.invalid',
      }),
    ).toBeNull();
    await press('Ana Kovač, ana@example.invalid');
    expect(
      screen.getByRole('button', {
        name: 'Cc: Ana Kovač <ana@example.invalid>',
      }),
    ).toBeOnTheScreen();

    // Typing on updates them, and leaving the field hides them.
    const bcc = screen.getByLabelText('Bcc');
    await fireEvent.changeText(bcc, 'k');
    expect(
      screen.getByRole('button', { name: 'Kim Lee, kim@example.invalid' }),
    ).toBeOnTheScreen();
    await fireEvent.changeText(bcc, 'kx');
    expect(screen.queryByLabelText('Recipient suggestions')).toBeNull();
    await fireEvent.changeText(bcc, 'k');
    await fireEvent(bcc, 'blur');
    expect(screen.queryByLabelText('Recipient suggestions')).toBeNull();
  });

  it('suggests Apple Contacts after recent correspondents only once access is granted', async () => {
    expect.hasAssertions();
    const registration = account(connected(['alex@example.invalid']));
    const personal = createSyntheticGmail();
    personal.deliver({ from: 'Ana Kovač <ana@example.invalid>' });
    appleContacts.contacts = [
      {
        id: 'ana',
        fullName: 'Ana Kovač',
        emails: [{ id: 'ana-home', address: 'ana@example.invalid' }],
      },
      {
        id: 'andrea',
        fullName: 'Andrea Novak',
        emails: [
          { id: 'andrea-work', address: 'andrea@northwind.invalid' },
          { id: 'andrea-home', address: 'andrea@home.invalid' },
        ],
      },
      {
        id: 'alex',
        fullName: 'Alex',
        emails: [{ id: 'alex-home', address: 'alex@example.invalid' }],
      },
      { id: 'blank', fullName: null, emails: [{ id: 'blank-home' }] },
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
      expect(appleContacts).toMatchObject({
        requests: requests + 1,
        reads: 0,
      });
      expect(screen.queryByText('Contacts')).toBeNull();
      await screen.unmount();

      // With access, matching contacts follow under their own heading, each address once and
      // never the Profile's own; the first recent correspondent stays highlighted for Return.
      appleContacts.granted = true;
      to = await show();
      await fireEvent.changeText(to, 'an');
      await expect(screen.findByText('Contacts')).resolves.toBeOnTheScreen();
      expect(
        screen.getAllByRole('button', { name: /^Ana Kovač, /u }),
      ).toHaveLength(1);
      expect(
        screen.getByRole('button', { name: 'Ana Kovač, ana@example.invalid' }),
      ).toHaveProp(
        'accessibilityState',
        expect.objectContaining({ selected: true }),
      );
      expect(
        screen.getByRole('button', {
          name: 'Andrea Novak, andrea@home.invalid',
        }),
      ).toBeOnTheScreen();
      await fireEvent.changeText(to, 'al');
      expect(screen.queryByLabelText('Recipient suggestions')).toBeNull();

      // A contact is accepted like a correspondent, as one named recipient.
      await fireEvent.changeText(to, 'andrea');
      await press('Andrea Novak, andrea@northwind.invalid');
      expect(
        screen.getByRole('button', {
          name: 'To: Andrea Novak <andrea@northwind.invalid>',
        }),
      ).toBeOnTheScreen();
      // Each field asks and reads once, however much is typed.
      expect(appleContacts).toMatchObject({
        requests: requests + 2,
        reads: 1,
      });
    } finally {
      Object.assign(appleContacts, { granted: false, contacts: [], reads: 0 });
    }
  });

  it('turns @ in an empty body into a new To recipient and a greeting', async () => {
    expect.hasAssertions();
    const registration = account(connected(['alex@example.invalid']));
    const personal = createSyntheticGmail();
    personal.deliver({ from: 'Ana Kovač <ana@example.invalid>' });
    personal.deliver({ from: 'Anders Berg <anders@example.invalid>' });
    appleContacts.granted = true;
    appleContacts.contacts = [
      {
        id: 'ana',
        fullName: 'Ana Kovač',
        givenName: 'Ana',
        emails: [{ id: 'ana-home', address: 'ana@example.invalid' }],
      },
      {
        id: 'andrea',
        fullName: 'Andrea Novak',
        givenName: 'Andrea',
        emails: [{ id: 'andrea-work', address: 'andrea@northwind.invalid' }],
      },
    ];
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
        shownLines().map(({ spans }) => spans.map(({ text }) => text).join(''));

      // A bare @ lists recent correspondents at once, without asking for Contacts access.
      await type('@');
      await expect(
        screen.findByRole('button', {
          name: 'Anders Berg, anders@example.invalid',
        }),
      ).resolves.toBeOnTheScreen();
      expect(
        screen.getByRole('button', { name: 'Ana Kovač, ana@example.invalid' }),
      ).toBeOnTheScreen();
      expect(screen.queryByText('Contacts')).toBeNull();
      expect(appleContacts.requests).toBe(requests);

      // Moving the caret closes them and keeps the text; typing on does not reopen them.
      await fireEvent(body(), 'selectionChange', {
        nativeEvent: { selection: { start: 0, end: 0 } },
      });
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

      // An @ typed over the body's only character opens them.
      await type(' ');
      await fireEvent(body(), 'selectionChange', {
        nativeEvent: { selection: { start: 0, end: 1 } },
      });
      await type('@');
      await expect(
        screen.findByLabelText('Recipient suggestions'),
      ).resolves.toBeOnTheScreen();

      // A tap chooses: the query becomes the greeting with the contact's given name, an empty
      // paragraph and the caret, and the person joins To.
      await type('');
      await type('@');
      await type('@an');
      await press('Ana Kovač, ana@example.invalid');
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
      await openFormat();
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
      Object.assign(appleContacts, { granted: false, contacts: [], reads: 0 });
    }
  });

  it('puts only the name for @ in written text and lists people already on the Draft with their role', async () => {
    expect.hasAssertions();
    const registration = account(connected(['alex@example.invalid']));
    const personal = createSyntheticGmail();
    personal.deliver({ from: 'Ana Kovač <ana@example.invalid>' });
    personal.deliver({ from: 'Tomáš Dvořák <tomas@example.invalid>' });
    appleContacts.granted = true;
    appleContacts.contacts = [
      {
        id: 'ana',
        fullName: 'Ana Kovač',
        givenName: 'Ana',
        emails: [{ id: 'ana-home', address: 'ana@example.invalid' }],
      },
    ];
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
      // The native body reports the caret after each typed character.
      const type = async (text: string) => {
        await fireEvent.changeText(body(), text);
        await fireEvent(body(), 'selectionChange', {
          nativeEvent: { selection: { start: text.length, end: text.length } },
        });
      };
      const menu = () => screen.queryByLabelText('Recipient suggestions');
      const lines = () =>
        shownLines().map(({ spans }) => spans.map(({ text }) => text).join(''));
      const written = 'Hi Tomáš,\nI’ll ask ';

      // After a space in written text, @ opens the suggestions; a person already on the Draft
      // shows their role at the row's trailing edge.
      await type(written);
      await type(`${written}@`);
      await expect(
        screen.findByRole('button', {
          name: 'Tomáš Dvořák, tomas@example.invalid, in To',
        }),
      ).resolves.toBeOnTheScreen();
      expect(
        // Drawn in the row, which VoiceOver reads as its button's label.
        within(screen.getByLabelText('Recipient suggestions')).getByText('To', {
          includeHiddenElements: true,
        }),
      ).toBeOnTheScreen();
      expect(
        screen.getByRole('button', { name: 'Ana Kovač, ana@example.invalid' }),
      ).toBeOnTheScreen();

      // Choosing a new person replaces only the query with the given name and adds them to To.
      await type(`${written}@an`);
      await press('Ana Kovač, ana@example.invalid');
      expect(lines()).toStrictEqual(['Hi Tomáš,', 'I’ll ask Ana']);
      expect(
        screen.getByRole('button', {
          name: 'To: Ana Kovač <ana@example.invalid>',
        }),
      ).toBeOnTheScreen();
      expect(menu()).toBeNull();
      expect(announce).toHaveBeenLastCalledWith('Ana Kovač added to To');

      // One Undo restores the query and removes only that person; Redo reapplies both.
      await openFormat();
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
      await press('Tomáš Dvořák, tomas@example.invalid, in To');
      expect(lines()).toStrictEqual([
        'Hi Tomáš,',
        'I’ll ask Ana and Tomáš Dvořák',
      ]);
      expect(tomas()).toHaveLength(1);
      expect(announce).toHaveBeenLastCalledWith('Inserted Tomáš Dvořák');
    } finally {
      Object.assign(appleContacts, { granted: false, contacts: [], reads: 0 });
    }
  });

  it('says when the body’s @ cannot search Contacts, and chooses by Return', async () => {
    expect.hasAssertions();
    const registration = account(connected(['alex@example.invalid']));
    const personal = createSyntheticGmail();
    personal.deliver({ from: 'Ana Kovač <ana@example.invalid>' });
    personal.deliver({ from: 'Bob Stone <bob@example.invalid>' });
    Object.assign(appleContacts, { granted: true, unreadable: true });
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

      // Contacts readable by the time the suggestions reopen are searched then.
      Object.assign(appleContacts, {
        unreadable: false,
        contacts: [
          {
            id: 'andrea',
            fullName: 'Andrea Novak',
            emails: [
              { id: 'andrea-work', address: 'andrea@northwind.invalid' },
            ],
          },
        ],
      });
      await type('');
      await type('@');
      await type('@and');
      await expect(
        screen.findByRole('button', {
          name: 'Andrea Novak, andrea@northwind.invalid',
        }),
      ).resolves.toHaveProp(
        'accessibilityState',
        expect.objectContaining({ selected: true }),
      );
      expect(screen.queryByText(note)).toBeNull();

      const lines = () =>
        shownLines().map(({ spans }) => spans.map(({ text }) => text).join(''));
      const to = () =>
        screen.queryByRole('button', {
          name: 'To: Andrea Novak <andrea@northwind.invalid>',
        });
      // A pasted line break is text, not a choice.
      await type('@and\n');
      expect(lines()).toStrictEqual(['@and', '']);
      expect(to()).toBeNull();

      // A hardware keyboard's Down and Up Arrow move the highlight, and Return chooses the
      // highlighted person instead of breaking the line; without a given name the greeting uses
      // the full name. The caret stays in the greeting's empty paragraph though the field reports
      // where its Return left it.
      await type('');
      await type('@');
      await type('@an');
      const andrea = await screen.findByRole('button', {
        name: 'Andrea Novak, andrea@northwind.invalid',
      });
      const keys = arrowKeysAround(body);
      expect(keys.props).toHaveProperty('enabled', true);
      const highlighted = () =>
        within(screen.getByLabelText('Recipient suggestions'))
          .getAllByRole('button', { selected: true })
          .map(({ props }) => props.accessibilityLabel);
      expect(highlighted()).toStrictEqual(['Ana Kovač, ana@example.invalid']);
      await fireEvent(keys, 'arrow', { nativeEvent: { key: 'ArrowDown' } });
      expect(highlighted()).toStrictEqual([andrea.props.accessibilityLabel]);
      await fireEvent(keys, 'arrow', { nativeEvent: { key: 'ArrowUp' } });
      expect(highlighted()).toStrictEqual(['Ana Kovač, ana@example.invalid']);
      // A tap on a row the latest typed text no longer lists, before React removes it, adds no one.
      const staleAna = queuedPress('Ana Kovač, ana@example.invalid');
      await act(async () => {
        body.props.onChangeText('@and');
        body.props.onSelectionChange({
          nativeEvent: { selection: { start: 4, end: 4 } },
        });
        staleAna();
        await Promise.resolve();
      });
      expect(lines()).toStrictEqual(['@and']);
      expect(
        screen.queryByRole('button', {
          name: 'To: Ana Kovač <ana@example.invalid>',
        }),
      ).toBeNull();
      // Typing, Down and Return in one native batch, before React commits: Down moves through the
      // list the typed text filters (Ana, Andrea), not the rendered one for the bare @ (Ana, Bob).
      await type('');
      await type('@');
      // The bare @ lists Ana and Bob, so the keyboard's arrows are taken.
      expect(arrowKeysAround(body).props).toHaveProperty('enabled', true);
      await act(async () => {
        body.props.onChangeText('@an');
        body.props.onSelectionChange({
          nativeEvent: { selection: { start: 3, end: 3 } },
        });
        keys.props.onArrow({ nativeEvent: { key: 'ArrowDown' } });
        body.props.onKeyPress({ nativeEvent: { key: 'Enter' } });
        body.props.onChangeText('@an\n');
        body.props.onSelectionChange({
          nativeEvent: { selection: { start: 4, end: 4 } },
        });
        await Promise.resolve();
      });
      expect(lines()).toStrictEqual(['Hi Andrea Novak,', '', '']);
      expect(to()).toBeOnTheScreen();
      expect(body.props.selection).toStrictEqual({ start: 18, end: 18 });
      await type('Hi Andrea Novak,\n\nThanks');
      expect(lines()).toStrictEqual(['Hi Andrea Novak,', '', 'Thanks']);
    } finally {
      Object.assign(appleContacts, {
        granted: false,
        unreadable: false,
        contacts: [],
        reads: 0,
      });
    }
  });

  it('applies a block from the body’s Slash Command Menu as one edit', async () => {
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
    const body = () => screen.getByLabelText('Message body');
    // The native body reports the caret after each typed character.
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
    const menu = () => screen.queryByLabelText('Slash commands');
    const inMenu = () => {
      const shown = menu();
      ok(shown !== null);
      return within(shown);
    };
    const rows = (options: Readonly<{ selected?: boolean }> = {}) =>
      inMenu()
        .queryAllByRole('button', options)
        .map(({ props }) => props.accessibilityLabel);
    const lines = () =>
      shownLines().map(
        ({ marker, spans }) => marker + spans.map(({ text }) => text).join(''),
      );
    const sizes = () =>
      body()
        .children.filter((line) => typeof line !== 'string')
        .map(
          (line) =>
            StyleSheet.flatten<StyleProp<TextStyle>>(line.props.style)
              ?.fontSize,
        );
    const keys = () => arrowKeysAround(body());

    // A / first in a block opens the Basic Blocks and Insert commands, unhighlighted, and VoiceOver
    // hears it open.
    await typeEach('', 'Hi\n/');
    expect(rows()).toStrictEqual([
      'Text',
      'Heading 1',
      'Heading 2',
      'Heading 3',
      'Bulleted List',
      'Numbered List',
      'Quote',
      'Code Block',
      'Attach File…',
      'Insert Image…',
    ]);
    expect(inMenu().getByText('Insert')).toBeOnTheScreen();
    expect(rows({ selected: true })).toStrictEqual([]);
    expect(AccessibilityInfo.announceForAccessibility).toHaveBeenLastCalledWith(
      'Slash commands',
    );

    // Typing filters and highlights the row Return takes; Down and Up move it; Escape closes the
    // menu, keeping the text, and typing on does not reopen it.
    await typeEach('Hi\n/', 'he');
    expect(rows()).toStrictEqual(['Heading 1', 'Heading 2', 'Heading 3']);
    expect(rows({ selected: true })).toStrictEqual(['Heading 1']);
    expect(keys().props).toHaveProperty('enabled', true);
    await fireEvent(keys(), 'arrow', { nativeEvent: { key: 'ArrowDown' } });
    expect(rows({ selected: true })).toStrictEqual(['Heading 2']);
    expect(AccessibilityInfo.announceForAccessibility).toHaveBeenLastCalledWith(
      'Heading 2',
    );
    await fireEvent(keys(), 'arrow', { nativeEvent: { key: 'ArrowUp' } });
    expect(rows({ selected: true })).toStrictEqual(['Heading 1']);
    expect(keys().props).toHaveProperty('escape', true);
    await fireEvent(keys(), 'escape');
    expect(menu()).toBeNull();
    expect(keys().props).toHaveProperty('escape', false);
    await type('Hi\n/hea');
    expect(menu()).toBeNull();
    expect(lines()).toStrictEqual(['Hi', '/hea']);

    // A result with no block closes it, and a / after text opens none.
    await type('Hi\n');
    await typeEach('Hi\n', '/x');
    expect(menu()).toBeNull();
    await type('Hi');
    await typeEach('Hi', ' /');
    expect(menu()).toBeNull();

    // Return applies the highlighted block in place of a line break.
    await type('Hi');
    await typeEach('Hi', '\n/li');
    await act(async () => {
      body().props.onKeyPress({ nativeEvent: { key: 'Enter' } });
      body().props.onChangeText('Hi\n/li\n');
      body().props.onSelectionChange({
        nativeEvent: { selection: { start: 7, end: 7 } },
      });
      await Promise.resolve();
    });
    expect(lines()).toStrictEqual(['Hi', '• ']);
    expect(menu()).toBeNull();

    // A tap applies its block; one Undo restores the text as typed.
    await typeEach('Hi\n• ', '/he');
    await press('Heading 2');
    expect(lines()).toStrictEqual(['Hi', '']);
    expect(sizes()[1]).toBe(22);
    expect(menu()).toBeNull();
    await openFormat();
    await press('Undo');
    expect(lines()).toStrictEqual(['Hi', '• /he']);
    expect(sizes()[1]).toBeUndefined();

    // Before existing text the menu hangs from the caret's line: its measured copy ends there.
    await type('Hi\nthere');
    await fireEvent(body(), 'selectionChange', {
      nativeEvent: { selection: { start: 3, end: 3 } },
    });
    await fireEvent.changeText(body(), 'Hi\n/there');
    await fireEvent(body(), 'selectionChange', {
      nativeEvent: { selection: { start: 4, end: 4 } },
    });
    expect(menu()).not.toBeNull();
    expect(
      screen.queryAllByText('/', { includeHiddenElements: true }),
    ).not.toHaveLength(0);

    // Typing filters the Insert commands too, hiding the Basic Blocks without a match.
    await type('Hi');
    await typeEach('Hi', '\n/im');
    expect(rows()).toStrictEqual(['Insert Image…']);
    expect(inMenu().queryByText('Basic Blocks')).toBeNull();

    // Insert Image… removes the query and opens the photo picker, whose image goes at the /.
    storage.addFile('file:///chart.png', 'chart');
    storage.pickNext('photos', [
      { uri: 'file:///chart.png', name: 'chart.png', type: 'image/png' },
    ]);
    await press('Insert Image…');
    await screen.findByLabelText('Inline image chart.png');
    expect(menu()).toBeNull();
    expect(lines()).toStrictEqual(['Hi', '￼']);
    // The removed query and the image are separate Undo steps.
    await openFormat();
    await press('Undo');
    expect(lines()).toStrictEqual(['Hi', '']);
    await press('Undo');
    expect(lines()).toStrictEqual(['Hi', '/im']);

    // Down Arrow moves on from the Basic Blocks into Insert, and Return opens Attach File…'s picker.
    await type('Hi');
    await typeEach('Hi', '\n/');
    for (let step = 0; step < 8; step += 1) {
      await fireEvent(keys(), 'arrow', { nativeEvent: { key: 'ArrowDown' } });
    }
    expect(rows({ selected: true })).toStrictEqual(['Attach File…']);
    storage.addFile('file:///plan.pdf', 'plan');
    storage.pickNext('files', [
      { uri: 'file:///plan.pdf', name: 'plan.pdf', type: 'application/pdf' },
    ]);
    await act(async () => {
      body().props.onKeyPress({ nativeEvent: { key: 'Enter' } });
      body().props.onChangeText('Hi\n/\n');
      body().props.onSelectionChange({
        nativeEvent: { selection: { start: 5, end: 5 } },
      });
      await Promise.resolve();
    });
    await expect(
      screen.findByLabelText('plan.pdf, 4 bytes'),
    ).resolves.toBeOnTheScreen();
    expect(menu()).toBeNull();
    expect(lines()).toStrictEqual(['Hi', '']);
  });

  it('offers the Writing tools in the body’s Slash Command Menu and runs the chosen one', async () => {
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
    const menu = () => screen.queryByLabelText('Slash commands');
    const rows = () => {
      const shown = menu();
      ok(shown !== null);
      return within(shown)
        .queryAllByRole('button')
        .map(({ props }) => props.accessibilityLabel);
    };
    const lines = () =>
      shownLines().map(
        ({ marker, spans }) => marker + spans.map(({ text }) => text).join(''),
      );

    // Without authored text only Generate a Draft… applies, after Insert.
    await typeEach('', '/');
    expect(rows().slice(10)).toStrictEqual(['Generate a Draft…']);

    // With text the text tools follow in the format bar's groups, and typing filters them too.
    await type('');
    await typeEach('', 'Hi\n/');
    expect(rows().slice(10)).toStrictEqual([
      'Generate a Draft…',
      'Rewrite',
      'Proofread',
      'Break into Paragraphs',
      'Expand Text',
      'Shorten Text',
      'Make More Friendly',
      'Make More Neutral',
    ]);
    await typeEach('Hi\n/', 'sho');
    expect(rows()).toStrictEqual(['Shorten Text']);

    // Choosing one removes the query and runs it on the body as the format bar does.
    await press('Shorten Text');
    expect(menu()).toBeNull();
    expect(lines()).toStrictEqual(['Hi', '']);
    expect(parseJson(asked[0]!.input)).toStrictEqual({
      operation: 'shorten',
      authoredText: 'Hi\n',
    });
    await press('Keep your text and close this suggestion');
    // One Undo restores the query as typed.
    await openFormat();
    await press('Undo');
    expect(lines()).toStrictEqual(['Hi', '/sho']);
    await closeFormat();

    // Generate a Draft… opens its prompt.
    await type('Hi');
    await typeEach('Hi', '\n/gen');
    await press('Generate a Draft…');
    expect(lines()).toStrictEqual(['Hi', '']);
    await expect(
      screen.findByLabelText('What to write'),
    ).resolves.toBeOnTheScreen();
    expect(asked).toHaveLength(1);
  });

  it('translates the whole authored body from the Slash Command Menu', async () => {
    expect.hasAssertions();
    const registration = account(connected(['alex@example.invalid']));
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    const asked: string[] = [];
    const translation: NativeTranslation = {
      translationLanguages: () =>
        Promise.resolve([{ code: 'en', name: 'English' }]),
      translate: (_request, input) => {
        asked.push(input);
        return Promise.resolve({ source: 'es', text: 'Hello\nSee you' });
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
      for (let end = 1; end <= typed.length; end += 1) {
        await type(before + typed.slice(0, end));
      }
    };
    const menu = () => screen.queryByLabelText('Slash commands');
    const row = () => screen.queryByLabelText('Translate to…');
    const lines = () =>
      shownLines().map(({ spans }) => spans.map(({ text }) => text).join(''));

    // The row needs text besides the query, within the limit the query does not count toward.
    await type('');
    await typeEach('', '/');
    expect(menu()).not.toBeNull();
    expect(row()).toBeNull();
    const longest = 'a'.repeat(translationInputLimit - 1);
    await type(`${longest}\n`);
    await type(`${longest}\n/`);
    expect(row()).not.toBeNull();
    await type(`${longest}a\n`);
    await type(`${longest}a\n/`);
    expect(menu()).not.toBeNull();
    expect(row()).toBeNull();

    // Choosing it removes the query and asks for a language before translating anything.
    await type('Hola');
    await typeEach('Hola', '\nNos vemos\n/tra');
    expect(row()).not.toBeNull();
    await press('Translate to…');
    expect(menu()).toBeNull();
    expect(lines()).toStrictEqual(['Hola', 'Nos vemos', '']);
    await screen.findByLabelText('Translate into');
    expect(asked).toStrictEqual([]);

    // Keep Original leaves the body, and one Undo restores the query.
    await press('Keep the original text and close the translation');
    expect(lines()).toStrictEqual(['Hola', 'Nos vemos', '']);
    await openFormat();
    await press('Undo');
    expect(lines()).toStrictEqual(['Hola', 'Nos vemos', '/tra']);
    await closeFormat();
    await type('Hola\nNos vemos');

    // The accepted result replaces the whole body, not the query, as one Undo step.
    await typeEach('Hola\nNos vemos', '\n/tra');
    await press('Translate to…');
    await translateInto('English');
    await screen.findByText('Hello\nSee you');
    expect(asked).toStrictEqual(['Hola\nNos vemos\n']);
    await press('Replace your text with this translation');
    expect(lines()).toStrictEqual(['Hello', 'See you', '']);
    await openFormat();
    await press('Undo');
    expect(lines()).toStrictEqual(['Hola', 'Nos vemos', '']);
  });

  it('stores edits made while retrying a refused Save Draft', async () => {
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
      'Before retry',
    );
    storage.setLocked(true);
    await saveDraft();
    await screen.findByText(
      'This Draft could not be saved, so it stays open. Try again, or discard it.',
    );
    storage.setLocked(false);
    storage.hold();
    try {
      await press('Try Again');
      await fireEvent.changeText(
        screen.getByLabelText('Subject'),
        'Typed while retrying',
      );
      await act(async () => {
        storage.release();
        await drafts.save();
      });
      await waitFor(() => {
        expect(screen.queryByLabelText('Subject')).toBeNull();
      });
      const reopened = createDrafts(storage.native, registration);
      await reopened.load();
      expect(draftsOf(reopened.getSnapshot())).toMatchObject([
        { subject: 'Typed while retrying' },
      ]);
    } finally {
      storage.release();
    }
  });

  it('keeps a Draft open while it cannot be saved', async () => {
    expect.hasAssertions();
    const registration = account(connected(['alex@example.invalid']));
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    const openAccount = jest.fn<undefined, [string?, (() => void)?, string?]>();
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
    // Nothing is saved while editing, so no save status shows.
    expect(screen.queryByText(/Not saved/u)).toBeNull();
    // A failed write is retried, so a refusal needs storage that stays locked.
    storage.setLocked(true);
    // The notice heads the content, so the content scrolls back to show it (#3295).
    const scrollTo = jest.mocked(ScrollView.prototype.scrollTo);
    scrollTo.mockClear();
    await saveDraft();
    expect(
      screen.getByText(
        'This Draft could not be saved, so it stays open. Try again, or discard it.',
      ),
    ).toBeOnTheScreen();
    expect(scrollTo).toHaveBeenCalledWith({ y: 0 });
    expect(
      isScrollable(
        screen.getByText(
          'This Draft could not be saved, so it stays open. Try again, or discard it.',
        ),
      ),
    ).toBe(true);
    // The unsaved edits still ask before New Message; Keep Editing keeps them.
    await press('New Message');
    expect(
      screen.getByRole('button', { name: 'Save Draft' }),
    ).toBeOnTheScreen();
    await press('Keep Editing');
    expect(screen.getByLabelText('Subject')).toHaveProp('value', 'Unsaved');
    // Settings opens over the Inbox, so the Draft stays open beneath it.
    await press('Account');
    expect(openAccount).toHaveBeenCalledWith(undefined, expect.any(Function), {
      profile: defaultProfile,
    });
    expect(screen.getByLabelText('Subject')).toHaveProp('value', 'Unsaved');
    // Asking again replaces the notice; the next refused Save Draft offers Try again.
    await saveDraft();
    storage.setLocked(false);
    await press('Try Again');
    expect(screen.queryByLabelText('Subject')).not.toBeOnTheScreen();
    await press('New Message');
    await fireEvent.changeText(screen.getByLabelText('Subject'), 'Discard me');
    await choose('Compose actions', 'Discard');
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

  it('stores a Draft only on Save Draft and asks on Close only when it changed', async () => {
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
    const subjects = () =>
      draftsOf(drafts.getSnapshot()).map(({ subject }) => subject);
    // An empty new Draft closes without asking and is removed.
    await press('New Message');
    await screen.findByLabelText('Subject');
    await press('Close');
    expect(screen.queryByLabelText('Subject')).toBeNull();
    expect(subjects()).toStrictEqual([]);
    // Edits store nothing; Close asks, and Keep Editing, outside the question, keeps them.
    await press('New Message');
    await fireEvent.changeText(screen.getByLabelText('Subject'), 'Asked');
    expect(subjects()).toStrictEqual(['']);
    await press('Close');
    expect(
      screen.getByRole('button', { name: 'Delete Draft' }),
    ).toBeOnTheScreen();
    expect(
      screen.getByRole('button', { name: 'Save Draft' }),
    ).toBeOnTheScreen();
    // While the question closes, a press the system still delivers to an answer does nothing.
    jest.mocked(Animated.timing).mockReturnValueOnce({
      start: () => undefined,
      stop: () => undefined,
      reset: () => undefined,
    });
    await press('Keep Editing');
    const closing = screen.getByRole('button', {
      name: 'Delete Draft',
      includeHiddenElements: true,
    });
    await act(() => {
      closing.props.onClick({ nativeEvent: {} });
    });
    expect(subjects()).toStrictEqual(['']);
    expect(screen.getByLabelText('Subject')).toHaveProp('value', 'Asked');
    // The next question opens and closes as before.
    await press('Close');
    await press('Keep Editing');
    expect(screen.queryByRole('button', { name: 'Save Draft' })).toBeNull();
    expect(screen.getByLabelText('Subject')).toHaveProp('value', 'Asked');
    expect(subjects()).toStrictEqual(['']);
    // Leaving for New Message asks too, and leaves only once Save Draft stores the Draft.
    await press('New Message');
    expect(
      screen.getByLabelText('Subject', { includeHiddenElements: true }),
    ).toHaveProp('value', 'Asked');
    await press('Save Draft');
    await waitFor(() => {
      expect(screen.getByLabelText('Subject')).toHaveProp('value', '');
    });
    expect(subjects()).toContain('Asked');
    await press('Close');
    expect(subjects()).toStrictEqual(['Asked']);
    // An unchanged saved Draft closes at once.
    const row = 'Draft. Asked. No recipients. From alex@example.invalid';
    await press(row);
    await press('Close');
    expect(screen.queryByLabelText('Subject')).toBeNull();
    // A Draft removed elsewhere while open keeps the editor's version for Save Draft.
    await press(row);
    await fireEvent.changeText(screen.getByLabelText('Subject'), 'Kept');
    const stored = draftsOf(drafts.getSnapshot()).map(({ id }) => id);
    await act(() => Promise.all(stored.map((id) => drafts.discard(id))));
    expect(subjects()).toStrictEqual([]);
    expect(screen.getByLabelText('Subject')).toHaveProp('value', 'Kept');
    await press('Close');
    await press('Save Draft');
    await waitFor(() => {
      expect(screen.queryByLabelText('Subject')).toBeNull();
    });
    expect(draftsOf(drafts.getSnapshot())).toMatchObject([
      { subject: 'Kept', conflict: true },
    ]);
    // Delete Draft removes a changed one and continues to the requested New Message.
    await fireEvent.press(screen.getByRole('button', { name: /Kept/u }));
    await fireEvent.changeText(screen.getByLabelText('Subject'), 'Gone');
    await press('New Message');
    await press('Delete Draft');
    await waitFor(() => {
      expect(screen.getByLabelText('Subject')).toHaveProp('value', '');
    });
    expect(subjects()).toStrictEqual(['']);
    await press('Close');
    expect(screen.queryByLabelText('Subject')).toBeNull();
    expect(subjects()).toStrictEqual([]);
  });

  it('answers the Close question once when Keep Editing and an answer arrive together', async () => {
    expect.hasAssertions();
    const remove = jest.fn();
    function Question() {
      const [open, setOpen] = useState(true);
      return (
        <CloseQuestion
          open={open}
          anchor={{ current: null }}
          onCancel={() => {
            setOpen(false);
          }}
          onDelete={remove}
          onSave={remove}
        />
      );
    }
    await render(<Question />);
    const keepEditing = screen.getByRole('button', { name: 'Keep Editing' });
    const deleteDraft = screen.getByRole('button', { name: 'Delete Draft' });
    // One touch batch delivers both presses before React renders the closed question.
    await act(() => {
      keepEditing.props.onClick({ nativeEvent: {} });
      deleteDraft.props.onClick({ nativeEvent: {} });
    });
    expect(screen.queryByRole('button', { name: 'Keep Editing' })).toBeNull();
    expect(remove).not.toHaveBeenCalled();
  });

  // The password repair opens Settings on Email Accounts; both name the window's Mail Profile.
  it.each([
    ['Account', [undefined, expect.any(Function), { profile: defaultProfile }]],
    [
      'Enter the Password for imap@example.invalid Again',
      ['mailboxes', undefined, { profile: defaultProfile }],
    ],
  ] as const)(
    'opens %s in Settings over an open composer',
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
      const openAccount = jest.fn<
        undefined,
        [string?, (() => void)?, string?]
      >();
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
      // Even a Draft that cannot close yet stays open and unchanged beneath Settings.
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

  it('offers New Message only outside native toolbar search', async () => {
    expect.hasAssertions();
    const registration = account(connected(['alex@example.invalid']));
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    const drafts = createDrafts(storage.native, registration);
    await render(
      <App
        drafts={drafts}
        registration={registration}
        nativeToolbar
      />,
    );
    await screen.findByRole('button', { name: /Synthetic message 0/u });
    // Substitute UIKit's events only; the Inbox, Draft store and palette remain real.
    const toolbar = () => {
      const [control] = screen.container.queryAll(
        ({ type }) => type === 'UnwiredSearchToolbar',
      );
      ok(control);
      return control;
    };
    const palette = async () => {
      await fireEvent(toolbar(), 'palette');
      return within(screen.getByTestId('command-palette'));
    };
    const initial = await palette();
    expect(initial.getByRole('button', { name: 'New Message' })).toBeEnabled();
    await press('Cancel');
    await fireEvent(toolbar(), 'searchFocus');
    const searching = await palette();
    expect(searching.queryByRole('button', { name: 'New Message' })).toBeNull();
    await press('Cancel');
    await fireEvent(toolbar(), 'searchClose');
    const closed = await palette();
    expect(closed.getByRole('button', { name: 'New Message' })).toBeEnabled();
  });

  it('hides Drafts and New Message during local and online search and asks to save before selecting a message', async () => {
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
    const draftName = /^Draft\. Synthetic message 0\./u;
    await saveDraft();
    await expect(
      screen.findByRole('button', { name: draftName }),
    ).resolves.toHaveProp('accessibilityState', { selected: false });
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
      screen.findByText(
        'No mail saved on this device matches “no matching mail”.',
      ),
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
    // Search offers Close in place of New Message, which returns with the Drafts once it closes.
    expect(
      screen.queryByRole('button', { name: 'New Message' }),
    ).not.toBeOnTheScreen();
    await press('Close Search');
    await expect(
      screen.findByRole('button', { name: draftName }),
    ).resolves.toBeOnTheScreen();
    const inboxName =
      /^Unread\. Maya Chen\. Synthetic message 0\. Attachment$/u;
    const inboxRow = () => screen.getByRole('button', { name: inboxName });
    const pressRow = async () => {
      await act(async () => {
        await fireEvent.press(inboxRow());
      });
    };
    await press('New Message');
    await fireEvent.changeText(screen.getByLabelText('To'), 'not valid');
    // Selecting a message asks first; Save Draft keeps invalid text for correction.
    await pressRow();
    await press('Save Draft');
    expect(
      screen.getByText(
        'Correct or remove the invalid address to close this Draft.',
      ),
    ).toBeOnTheScreen();
    expect(inboxRow()).toHaveProp('accessibilityState', { selected: false });
    await fireEvent.changeText(
      screen.getByLabelText('To'),
      'maya@example.com,',
    );
    await fireEvent.changeText(
      screen.getByLabelText('Subject'),
      'Authored while searching',
    );
    storage.setLocked(true);
    await pressRow();
    await press('Save Draft');
    expect(screen.getByLabelText('Subject')).toHaveProp(
      'value',
      'Authored while searching',
    );
    expect(
      screen.getByText(
        'This Draft could not be saved, so it stays open. Try again, or discard it.',
      ),
    ).toBeOnTheScreen();
    expect(inboxRow()).toHaveProp('accessibilityState', { selected: false });
    // The message opens once the Draft is saved.
    storage.setLocked(false);
    await pressRow();
    await press('Save Draft');
    expect(screen.queryByLabelText('Subject')).not.toBeOnTheScreen();
    expect(inboxRow()).toHaveProp('accessibilityState', { selected: true });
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

  it('keeps edits that were not saved when the app ends in a recovery record, not in the Drafts', async () => {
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
    await savedQuietly(drafts);
    // A few seconds after the edit, the composer journals it without storing the Draft.
    await waitFor(
      () => {
        expect(storage.recoveryRecords().size).toBe(1);
      },
      { timeout: 4000 },
    );
    // The app ends without Save Draft, so reopening shows the stored version.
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

  it('removes the recovery record once a refused Send stores the version shown', async () => {
    expect.hasAssertions();
    const registration = account(connected(['alex@example.invalid']));
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    const drafts = createDrafts(storage.native, registration);
    const mailboxes = createMailboxes(
      syntheticConnections({ [alex]: createSyntheticGmail({ messages: 1 }) }),
      registration,
    );
    const outbox = createOutbox({
      drafts,
      mailboxes,
      registration,
      claims: undefined,
    });
    try {
      await render(
        <App
          drafts={drafts}
          mailboxes={mailboxes}
          outbox={outbox}
          registration={registration}
        />,
      );
      await press('New Message');
      await fireEvent.changeText(
        await screen.findByLabelText('Subject'),
        'Unsent plan',
      );
      await waitFor(
        () => {
          expect(storage.recoveryRecords().size).toBe(1);
        },
        { timeout: 4000 },
      );
      // Storage refuses the Send, and the composer stays open on the stored version.
      await fireEvent.changeText(
        screen.getByLabelText('To'),
        'sam@example.invalid',
      );
      await fireEvent(screen.getByLabelText('To'), 'submitEditing');
      jest.spyOn(outbox, 'send').mockResolvedValueOnce('storage');
      await press('Send');
      await expect(
        screen.findByRole('alert', {
          name: 'This message wasn’t sent. It stays open. Choose Send to try again.',
        }),
      ).resolves.toBeOnTheScreen();
      await waitFor(() => {
        expect(storage.recoveryRecords().size).toBe(0);
      });
      expect(screen.getByLabelText('Subject')).toHaveProp(
        'value',
        'Unsent plan',
      );
    } finally {
      outbox.dispose();
    }
  });

  it('removes the recovery record once a retry elsewhere stores the version a refused Save Draft kept open', async () => {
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
    await saveDraft();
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
  });

  it('tries a refused recovery record removal again, and an older removal leaves a newer record', async () => {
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
    await fireEvent.changeText(
      await screen.findByLabelText('Subject'),
      'Unsaved plan',
    );
    await waitFor(
      () => {
        expect(records()).toBe(1);
      },
      { timeout: 4000 },
    );
    // A refused Save Draft keeps the composer open; storage then refuses the removal once Save
    // Drafts stores the version shown.
    storage.setLocked(true);
    await saveDraft();
    storage.setLocked(false);
    const { removeComposerRecovery } = storage.native;
    const remove = jest
      .spyOn(storage.native, 'removeComposerRecovery')
      .mockRejectedValueOnce(
        Object.assign(new Error('Draft storage: unavailable'), {
          code: 'unavailable',
        }),
      );
    await act(async () => {
      await drafts.save();
    });
    await waitFor(() => {
      expect(remove).toHaveBeenCalledWith(
        'synthetic-product-account',
        expect.any(String),
      );
    });
    expect(records()).toBe(1);
    // The next write tries again; this removal is still pending when newer edits are journaled.
    let release: () => void = () => undefined;
    remove.mockImplementationOnce(
      async (...call) =>
        // oxlint-disable-next-line promise/avoid-new -- The test releases the removal.
        new Promise((resolve) => {
          release = () => {
            resolve(removeComposerRecovery(...call));
          };
        }),
    );
    const journal = jest.spyOn(drafts, 'journal');
    await activate();
    expect(remove).toHaveBeenCalledTimes(2);
    await fireEvent.changeText(screen.getByLabelText('Subject'), 'Newer plan');
    await waitFor(
      () => {
        expect(journal).toHaveBeenCalledWith(
          expect.objectContaining({ subject: 'Newer plan' }),
          expect.objectContaining({ subject: 'Unsaved plan' }),
          expect.any(Function),
        );
      },
      { timeout: 4000 },
    );
    await act(async () => {
      release();
      await drafts.recovered();
    });
    expect(records()).toBe(1);
    // Storing the newer version removes its record.
    storage.setLocked(true);
    await saveDraft();
    storage.setLocked(false);
    await act(async () => {
      await drafts.save();
    });
    await waitFor(() => {
      expect(records()).toBe(0);
    });
  });

  it('journals again on return to the foreground and removes the record on Save Draft and Delete Draft', async () => {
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
    await fireEvent.changeText(await screen.findByLabelText('Subject'), 'Plan');
    // Locked storage refuses the record; the next foreground activation writes it.
    storage.setLocked(true);
    await activate();
    expect(records()).toBe(0);
    storage.setLocked(false);
    await activate();
    await waitFor(() => {
      expect(records()).toBe(1);
    });
    await press('Close');
    await press('Save Draft');
    await waitFor(() => {
      expect(screen.queryByLabelText('Subject')).toBeNull();
    });
    expect(records()).toBe(0);
    await press('Draft. Plan. No recipients. From alex@example.invalid');
    await fireEvent.changeText(screen.getByLabelText('Subject'), 'Gone');
    await activate();
    await waitFor(() => {
      expect(records()).toBe(1);
    });
    await press('Close');
    await press('Delete Draft');
    await waitFor(() => {
      expect(screen.queryByLabelText('Subject')).toBeNull();
    });
    expect(records()).toBe(0);
    expect(draftsOf(drafts.getSnapshot())).toStrictEqual([]);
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
    await choose(
      'Send from alex@example.invalid',
      'Send from other@example.invalid',
    );
    await waitFor(
      () => {
        expect(storage.recoveryRecords().size).toBe(1);
      },
      { timeout: 4000 },
    );
    // The chosen mailbox moves into another Profile before Save Draft, so the store declines it.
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
    await saveDraft();
    await expect(
      screen.findByText(
        'This Draft could not be saved, so it stays open. Try again, or discard it.',
      ),
    ).resolves.toBeOnTheScreen();
    expect(screen.getByLabelText('Subject')).toHaveProp('value', 'Plan');
    expect(draftsOf(drafts.getSnapshot())).toMatchObject([
      { connection: alex, subject: '' },
    ]);
    expect(storage.recoveryRecords().size).toBe(1);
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
    // Close asks about the changes; Keep Editing keeps them open.
    await press('Close');
    expect(
      screen.getByRole('button', { name: 'Save Draft' }),
    ).toBeOnTheScreen();
    await press('Keep Editing');
    expect(screen.getByLabelText('To')).toBeOnTheScreen();
    // A Draft emptied again is removed without asking.
    await fireEvent.changeText(to, '');
    await press('Close');
    expect(screen.queryByLabelText('To')).toBeNull();
    const reopened = createDrafts(storage.native, registration);
    await reopened.load();
    expect(draftsOf(reopened.getSnapshot())).toStrictEqual([]);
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
    const inWindow = async (
      window: ReturnType<typeof within>,
      name: string,
    ) => {
      await act(async () => {
        await fireEvent.press(window.getByRole('button', { name }));
      });
    };
    await fireEvent.changeText(first.getByLabelText('Subject'), 'First window');
    await inWindow(first, 'Close');
    await inWindow(first, 'Save Draft');
    expect(first.queryByLabelText('Subject')).toBeNull();
    const staleSubject = second.getByLabelText('Subject');
    // Native text events can arrive before React has committed a render.
    await act(() => {
      staleSubject.props.onChangeText('Second');
      staleSubject.props.onChangeText('Second window');
    });
    // Save Draft in the stale window keeps its version as a conflicting copy, also when storage
    // refuses it.
    storage.setLocked(true);
    await inWindow(second, 'Close');
    await inWindow(second, 'Save Draft');
    storage.setLocked(false);
    const copy = second.getByRole('button', {
      name: /^Conflicting Draft\. Second window\./u,
    });
    expect(copy).toHaveProp('accessibilityState', { selected: true });
    expect(
      second.getByRole('button', { name: /^Draft\. First window\./u }),
    ).toHaveProp('accessibilityState', { selected: false });
    // Following the copy retains the mounted editor's history, not just its saved payload.
    await openFormat(second);
    await fireEvent.press(second.getByRole('button', { name: 'Undo' }));
    expect(second.getByLabelText('Subject')).toHaveProp('value', 'Second');
    await fireEvent.press(second.getByRole('button', { name: 'Undo' }));
    expect(second.getByLabelText('Subject')).toHaveProp('value', '');
    await fireEvent.press(second.getByRole('button', { name: 'Redo' }));
    expect(second.getByLabelText('Subject')).toHaveProp('value', 'Second');
    await fireEvent.press(second.getByRole('button', { name: 'Redo' }));
    expect(second.getByLabelText('Subject')).toHaveProp(
      'value',
      'Second window',
    );
    expect(draftsOf(drafts.getSnapshot())).toHaveLength(2);
    // Discarding in the stale window deletes only its own version.
    await choose('Compose actions', 'Discard', second);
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

  it('closes an unchanged stored Draft while another Draft cannot save', async () => {
    expect.hasAssertions();
    const registration = account(connected(['alex@example.invalid']));
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    const drafts = createDrafts(storage.native, registration);
    await drafts.load();
    const mailbox = { id: alex, address: 'alex@example.invalid' };
    const first = await drafts.create(mailbox);
    const second = await drafts.create(mailbox);
    const original = draftsOf(drafts.getSnapshot()).find(
      ({ id }) => id === first,
    );
    const otherDraft = draftsOf(drafts.getSnapshot()).find(
      ({ id }) => id === second,
    );
    ok(first);
    ok(original);
    ok(otherDraft);
    await drafts.update({ ...original, subject: 'Stored' }, original);
    await render(
      <App
        drafts={drafts}
        registration={registration}
        initialDraft={first}
      />,
    );
    storage.setLocked(true);
    await act(() =>
      drafts.update({ ...otherDraft, subject: 'Waiting' }, otherDraft),
    );
    expect(drafts.getSnapshot()).toMatchObject({ save: 'locked' });
    await press('Close');
    expect(screen.queryByLabelText('Subject')).toBeNull();
    expect(screen.queryByRole('button', { name: 'Save Draft' })).toBeNull();
    expect(drafts.getSnapshot()).toMatchObject({ save: 'locked' });
  });

  it("does not reopen another Product Account's editor once the new account is ready", async () => {
    expect.hasAssertions();
    const registration = account(connected(['alex@example.invalid']));
    let owner = 'synthetic-product-account';
    const drafts = createDrafts(
      createSyntheticDrafts(() => owner).native,
      registration,
    );
    await render(
      <App
        drafts={drafts}
        registration={registration}
      />,
    );
    await press('New Message');
    await fireEvent.changeText(screen.getByLabelText('Subject'), 'Old account');
    owner = 'replacement-product-account';
    await act(() => {
      registration.change({
        ...connected(['alex@example.invalid']),
        productAccountId: 'replacement-product-account',
      });
    });
    await waitFor(() => {
      expect(drafts.getSnapshot().kind).toBe('ready');
    });
    expect(screen.queryByDisplayValue('Old account')).toBeNull();
  });

  it('asks on Close when typing reaches an empty Draft while it is removed', async () => {
    expect.hasAssertions();
    const registration = account(connected(['alex@example.invalid']));
    const base = createDrafts(
      createSyntheticDrafts(() => 'synthetic-product-account').native,
      registration,
    );
    const slow = deferred();
    const drafts = {
      ...base,
      discard: async (...args: Parameters<typeof base.discard>) => {
        await slow.promise;
        return base.discard(...args);
      },
    };
    await render(
      <App
        drafts={drafts}
        registration={registration}
      />,
    );
    await press('New Message');
    await press('Close');
    await fireEvent.changeText(screen.getByLabelText('Subject'), 'Late');
    await act(async () => {
      slow.resolve(undefined);
      await slow.promise;
    });
    // The typed version is not lost: Close asks, and Save Draft keeps it as a copy of the removed
    // Draft.
    await press('Save Draft');
    expect(screen.queryByLabelText('Subject')).toBeNull();
    expect(
      draftsOf(base.getSnapshot()).map(({ subject, conflict }) => ({
        subject,
        conflict,
      })),
    ).toStrictEqual([{ subject: 'Late', conflict: true }]);
  });

  it('keeps a stale editor on one conflicting copy after a refused Send', async () => {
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
    const mailboxes = createMailboxes(
      syntheticConnections({ [alex]: createSyntheticGmail({ messages: 1 }) }),
      registration,
    );
    const outbox = createOutbox({
      drafts,
      mailboxes,
      registration,
      claims: undefined,
    });
    const editor = (name: string) => (
      <View testID={name}>
        <App
          drafts={drafts}
          mailboxes={mailboxes}
          outbox={outbox}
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
    const inWindow = async (
      window: ReturnType<typeof within>,
      name: string,
    ) => {
      await act(async () => {
        await fireEvent.press(window.getByRole('button', { name }));
      });
    };
    await fireEvent.changeText(first.getByLabelText('Subject'), 'First window');
    await inWindow(first, 'Close');
    await inWindow(first, 'Save Draft');
    await fireEvent.changeText(
      second.getByLabelText('To'),
      'sam@example.invalid',
    );
    await fireEvent(second.getByLabelText('To'), 'submitEditing');
    await fireEvent.changeText(
      second.getByLabelText('Subject'),
      'Second window',
    );
    // Send stores the stale version as a conflicting copy; storage then refuses the Send.
    storage.setLocked(true);
    await inWindow(second, 'Send');
    storage.setLocked(false);
    expect(
      second.getByRole('alert', {
        name: 'This message wasn’t sent. It stays open. Choose Send to try again.',
      }),
    ).toBeOnTheScreen();
    expect(second.getByLabelText('Subject')).toHaveProp(
      'value',
      'Second window',
    );
    await fireEvent.changeText(second.getByLabelText('Subject'), 'Second edit');
    await inWindow(second, 'Close');
    await inWindow(second, 'Save Draft');
    // Later edits continue that copy rather than adding another.
    expect(
      draftsOf(drafts.getSnapshot())
        .map(({ subject }) => subject)
        .toSorted(),
    ).toStrictEqual(['First window', 'Second edit']);
    outbox.dispose();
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
    await saveDraft();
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
    'keeps edits accepted while a discard is %s through Save Draft and reopen',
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
      await choose('Compose actions', 'Discard');
      await press('Keep Editing');
      await fireEvent.changeText(
        screen.getByLabelText('Message body'),
        'After cancelling discard',
      );
      await choose('Compose actions', 'Discard');
      storage.hold();
      storage.failNextCommit('locked');
      await press('Discard Draft');
      await fireEvent.changeText(
        screen.getByLabelText('Subject'),
        'During discard',
      );
      await press('New Message');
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
      await saveDraft();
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
      await choose('Compose actions', 'Discard');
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

  it('discards its own version when a late keystroke arrives during Discard', async () => {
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
    storage.hold();
    await fireEvent.changeText(
      screen.getByLabelText('Subject'),
      'Before discard',
    );
    await choose('Compose actions', 'Discard');
    await press('Discard Draft');
    // This accepted native event changes the editor while Discard holds it.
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
    expect(draftsOf(reopened.getSnapshot())).toStrictEqual([]);
  });

  it('finishes discarding its conflict copy after the composer unmounts', async () => {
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
    await choose('Compose actions', 'Discard');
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
    await press('Save Draft');
    expect(screen.getByLabelText('Subject')).toHaveProp('value', 'Kept');
    // The next attempt is not blocked by the failed one: storage holds the shown version by now.
    await press('New Message');
    await waitFor(() => {
      expect(screen.getByLabelText('Subject')).toHaveProp('value', '');
    });
    expect(
      draftsOf(drafts.getSnapshot()).map(({ subject }) => subject),
    ).toContain('Kept');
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
    await openFormat();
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
    await saveDraft();
    await press(
      'Draft. One Two Three. No recipients. From alex@example.invalid',
    );
    expect(screen.getByLabelText('Subject')).toHaveProp(
      'value',
      'One Two Three',
    );
  });

  it('formats in the Format panel the iPhone pill opens in place of the keyboard, and adds files from its menu', async () => {
    expect.hasAssertions();
    const registration = account(connected(['alex@example.invalid']));
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    await render(
      <ComposerLayoutContext
        value={{ size: 'compact', avoidKeyboard: true, top: 0 }}>
        <App
          drafts={createDrafts(storage.native, registration)}
          registration={registration}
        />
      </ComposerLayoutContext>,
    );
    await press('New Message');
    const body = await screen.findByLabelText('Message body');
    await fireEvent.changeText(body, 'Plan');
    // The pill holds Format and Add files in place of the format bar.
    expect(screen.queryByRole('button', { name: 'Bold' })).toBeNull();
    expect(menuGroups('Add files')).toStrictEqual([
      [
        ['Attach File', 'doc', false],
        ['Attach Photo', 'photo', false],
        ['Insert Image', 'photo.on.rectangle', false],
        ['Paste Image', 'doc.on.doc', false],
      ],
      [['Insert Template…', 'doc.on.doc', undefined]],
    ]);
    await press('Format');
    expect(screen.getByLabelText('Formatting')).toBeOnTheScreen();
    expect(screen.queryByRole('button', { name: 'Format' })).toBeNull();
    expect(screen.getByRole('button', { name: 'Body' })).toBeSelected();
    await fireEvent(body, 'selectionChange', {
      nativeEvent: { selection: { start: 0, end: 4 } },
    });
    await press('Bold');
    expect(screen.getByRole('button', { name: 'Bold' })).toBeSelected();
    await press('Title');
    expect(screen.getByRole('button', { name: 'Title' })).toBeSelected();
    expect(shownSpans()).toStrictEqual([{ text: 'Plan', marks: ['bold'] }]);
    // Tapping into the body brings the keyboard back in place of the panel.
    await act(async () => {
      DeviceEventEmitter.emit('keyboardWillShow', {
        duration: 0,
        easing: 'keyboard',
        isEventFromThisApp: true,
        startCoordinates: { screenX: 0, screenY: 874, width: 402, height: 0 },
        endCoordinates: { screenX: 0, screenY: 542, width: 402, height: 332 },
      });
    });
    expect(screen.queryByLabelText('Formatting')).toBeNull();
    expect(screen.getByRole('button', { name: 'Format' })).toBeOnTheScreen();
    // Undo in the panel steps back the heading but keeps the bold text.
    await openFormat();
    await press('Undo');
    expect(screen.getByRole('button', { name: 'Body' })).toBeSelected();
    expect(screen.getByRole('button', { name: 'Bold' })).toBeSelected();
  });

  // iPhone's Format panel and iPad's format bar pair Outdent and Indent with the list buttons; a
  // hardware keyboard's Tab and Shift-Tab do the same inside a list.
  it.each(['compact', 'regular'] as const)(
    'indents and outdents list items within three levels, each as one Undo step, on %s',
    async (size) => {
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
      await render(
        <ComposerLayoutContext value={{ size, avoidKeyboard: true, top: 0 }}>
          <App
            drafts={drafts}
            registration={registration}
            initialDraft={created}
          />
        </ComposerLayoutContext>,
      );
      const body = await screen.findByLabelText('Message body');
      await fireEvent.changeText(body, 'Plan\nSeats');
      const select = async (start: number, end = start) => {
        await fireEvent(body, 'selectionChange', {
          nativeEvent: { selection: { start, end } },
        });
      };
      const tap = async (name: string) => {
        await act(async () => {
          await fireEvent.press(screen.getByRole('button', { name }));
        });
      };
      const level = (name: string) => screen.getByRole('button', { name });
      await openFormat();
      // Outside a list neither applies, and Tab types as usual.
      await select(6);
      expect(level('Indent')).toBeDisabled();
      expect(level('Outdent')).toBeDisabled();
      expect(arrowKeysAround(body).props).toHaveProperty('tabs', false);
      await select(0, 10);
      await tap('Bulleted List');
      expect(shownLines().map(({ marker }) => marker)).toStrictEqual([
        '• ',
        '• ',
      ]);
      // At the first level only Indent applies.
      await select(9);
      expect(level('Outdent')).toBeDisabled();
      expect(level('Indent')).toBeEnabled();
      expect(arrowKeysAround(body).props).toHaveProperty('tabs', true);
      const nesting = '\u2003\u2002';
      await tap('Indent');
      expect(shownLines()[1]).toStrictEqual({
        marker: `${nesting}• `,
        spans: [{ text: 'Seats' }],
      });
      expect(level('Outdent')).toBeEnabled();
      // Tab indents to the third level, where Indent switches off.
      await act(async () => {
        arrowKeysAround(body).props.onTab({ nativeEvent: { shift: false } });
      });
      expect(shownLines()[1]?.marker).toBe(`${nesting}${nesting}• `);
      expect(level('Indent')).toBeDisabled();
      await act(async () => {
        arrowKeysAround(body).props.onTab({ nativeEvent: { shift: false } });
      });
      expect(shownLines()[1]?.marker).toBe(`${nesting}${nesting}• `);
      // Each change is one Undo step, and Shift-Tab outdents.
      await tap('Undo');
      expect(shownLines()[1]?.marker).toBe(`${nesting}• `);
      await act(async () => {
        arrowKeysAround(body).props.onTab({ nativeEvent: { shift: true } });
      });
      expect(shownLines()[1]?.marker).toBe('• ');
      await tap('Undo');
      await tap('Indent');
      expect(shownLines()[1]?.marker).toBe(`${nesting}${nesting}• `);
      // The Draft keeps the levels.
      await closeFormat();
      await saveDraft();
      expect(
        draftsOf(drafts.getSnapshot()).find(({ id }) => id === created)?.body,
      ).toStrictEqual([
        { kind: 'bulleted', spans: [{ text: 'Plan' }] },
        { kind: 'bulleted', spans: [{ text: 'Seats' }], indent: 2 },
      ]);
    },
  );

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
          { kind: 'paragraph', spans: [{ text: 'Seats' }] },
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
    const markers = () => shownLines().map(({ marker }) => marker);
    const [quote, plan, seats] = markers();
    await fireEvent(body, 'selectionChange', {
      // From inside Note to inside Plan, shown as "Note\n• Plan\nSeats".
      nativeEvent: { selection: { start: 1, end: 8 } },
    });
    await openFormat();
    expect(screen.getByRole('button', { name: 'Indent' })).toBeEnabled();
    expect(arrowKeysAround(body).props).toHaveProperty('tabs', true);
    await act(async () => {
      arrowKeysAround(body).props.onTab({ nativeEvent: { shift: false } });
    });
    expect(markers()).toStrictEqual([quote, `\u2003\u2002${plan}`, seats]);
    // The field reports no selection the editor places, so Shift-Tab outdents the moved selection.
    expect(arrowKeysAround(body).props).toHaveProperty('tabs', true);
    await act(async () => {
      arrowKeysAround(body).props.onTab({ nativeEvent: { shift: true } });
    });
    expect(markers()).toStrictEqual([quote, plan, seats]);
    // Undo keeps a caret as far from the end, so Tab still indents the item the caret ends.
    await fireEvent(body, 'selectionChange', {
      nativeEvent: { selection: { start: 11, end: 11 } },
    });
    await act(async () => {
      arrowKeysAround(body).props.onTab({ nativeEvent: { shift: false } });
    });
    expect(markers()).toStrictEqual([quote, `\u2003\u2002${plan}`, seats]);
    await fireEvent.press(screen.getByRole('button', { name: 'Undo' }));
    expect(markers()).toStrictEqual([quote, plan, seats]);
    expect(arrowKeysAround(body).props).toHaveProperty('tabs', true);
  });

  // iPhone's submenu carries the heading as its title; iPad's menu section has it as its title.
  it.each([
    ['compact', []],
    ['regular', [['Insert Template']]],
  ] as const)(
    'inserts a template of the Draft’s Profile at the caret as one Undo step on %s',
    async (size, heading) => {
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
        size,
        (draft) => ({
          ...draft,
          body: [{ kind: 'paragraph', spans: [{ text: 'Hi Tomáš, ' }] }],
        }),
        {
          seed: async (store) => {
            await store.save(defaultProfile, lease);
            await store.save(defaultProfile, {
              ...lease,
              id: 'address',
              name: 'Shipping address',
              subject: '',
            });
            await store.save('work', { ...lease, id: 'work', name: 'Work' });
          },
        },
      );
      // Only the Draft's Profile's templates are offered, each with its subject.
      expect(templateGroups()).toStrictEqual([
        [
          ...heading,
          [
            'Lease confirmation',
            'Subject: Lease signing on Thursday',
            undefined,
          ],
          ['Shipping address', 'No subject · body only', undefined],
        ],
        [['New Template from This Message…', undefined, undefined]],
      ]);
      await chooseTemplateItem('Lease confirmation');
      expect(shownSpans()).toStrictEqual([
        { text: 'Hi Tomáš, ' },
        { text: 'Thursday works', marks: ['bold'] },
      ]);
      expect(screen.getByLabelText('Subject')).toHaveProp(
        'value',
        'Lease signing on Thursday',
      );
      // An authored subject stays.
      await chooseTemplateItem('Shipping address');
      expect(screen.getByLabelText('Subject')).toHaveProp(
        'value',
        'Lease signing on Thursday',
      );
      await press('Undo');
      await press('Undo');
      expect(shownSpans()).toStrictEqual([{ text: 'Hi Tomáš, ' }]);
      expect(screen.getByLabelText('Subject')).toHaveProp('value', '');
    },
  );

  // iPhone's submenu keeps an empty group for no templates, which the system menu does not draw.
  it.each([
    ['compact', [], [[]]],
    ['regular', [['Insert Template']], []],
  ] as const)(
    'says when the Draft’s Profile’s templates cannot be read and reads them on Try Again on %s',
    async (size, heading, empty) => {
      expect.hasAssertions();
      const templates = await composeWithTemplates(size, (draft) => draft, {
        seed: async (store) => {
          await store.save(defaultProfile, {
            id: 'lease',
            name: 'Lease confirmation',
            subject: '',
            body: [{ kind: 'paragraph', spans: [{ text: 'Thursday works' }] }],
          });
        },
      });
      const save = [['New Template from This Message…', undefined, undefined]];
      const unavailable = [
        [['Templates unavailable'], ['Try Again', undefined, undefined]],
        save,
      ];
      const listed = [
        [
          ...heading,
          ['Lease confirmation', 'No subject · body only', undefined],
        ],
        save,
      ];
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
      expect(templateGroups()).toStrictEqual(unavailable);
      await moveTo(defaultProfile);
      expect(templateGroups()).toStrictEqual(listed);
      // A composer whose first read fails offers Try Again until a read succeeds.
      await templates.reopen();
      expect(templateGroups()).toStrictEqual(unavailable);
      await chooseTemplateItem('Try Again');
      await settled();
      expect(templateGroups()).toStrictEqual(unavailable);
      templates.state.unreadable = false;
      await chooseTemplateItem('Try Again');
      await settled();
      expect(templateGroups()).toStrictEqual(listed);
      // A Profile without templates read on Try Again keeps iPad's Insert Template, with New
      // Template from This Message… under it.
      templates.state.unreadable = true;
      await moveTo('work');
      expect(templateGroups()).toStrictEqual(unavailable);
      templates.state.unreadable = false;
      await chooseTemplateItem('Try Again');
      await settled('work');
      expect(templateGroups()).toStrictEqual([...empty, [...heading, ...save]]);
    },
  );

  it.each(['compact', 'regular'] as const)(
    'saves a Draft as a new template on %s and stores nothing it refuses',
    async (size) => {
      expect.hasAssertions();
      const body = [
        {
          kind: 'paragraph',
          spans: [{ text: 'Rent is due', marks: ['bold'] }],
        },
      ] as const;
      const templates = await composeWithTemplates(size, (draft) => ({
        ...draft,
        subject: 'Rent reminder',
        to: [{ address: 'tomas@example.invalid' }],
        body,
      }));
      const notSaved = jest.spyOn(Alert, 'alert').mockReturnValue(undefined);

      // A blank name and a write storage refuses store nothing.
      await saveAsTemplate('  ');
      templates.state.refusing = true;
      await saveAsTemplate('Rent');
      await waitFor(() => {
        expect(notSaved.mock.calls).toStrictEqual([
          [
            'Template not saved',
            'Give the template a name, then try again.',
            [{ text: 'OK' }],
          ],
          [
            'Template not saved',
            'Your message is unchanged. Choose New Template from This Message… to try again.',
            [{ text: 'OK' }],
          ],
        ]);
      });
      await expect(
        templates.store.templates(defaultProfile),
      ).resolves.toStrictEqual([]);

      templates.state.refusing = false;
      await saveAsTemplate(' Rent ');
      await waitFor(async () => {
        await expect(
          templates.store.templates(defaultProfile),
        ).resolves.toMatchObject([
          {
            profile: defaultProfile,
            name: 'Rent',
            subject: 'Rent reminder',
            body,
          },
        ]);
      });
      await waitFor(() => {
        expect(templateGroups()[0]).toContainEqual([
          'Rent',
          'Subject: Rent reminder',
          undefined,
        ]);
      });
      expect(notSaved).toHaveBeenCalledTimes(2);
      notSaved.mockRestore();
      // The Draft itself is unchanged.
      expect(shownSpans()).toStrictEqual([
        { text: 'Rent is due', marks: ['bold'] },
      ]);
      expect(screen.getByLabelText('Subject')).toHaveProp(
        'value',
        'Rent reminder',
      );
    },
  );

  it('refuses to save a Draft with an Inline Image as a template', async () => {
    expect.hasAssertions();
    const templates = await composeWithTemplates('regular', (draft) => ({
      ...draft,
      body: [
        {
          kind: 'paragraph',
          spans: [
            { text: 'See ' },
            {
              text: imageCharacter,
              image: {
                id: 'photo0001',
                name: 'photo.png',
                type: 'image/png',
                state: 'cancelled',
              },
            },
          ],
        },
      ],
    }));
    const notSaved = jest.spyOn(Alert, 'alert').mockReturnValue(undefined);
    await saveAsTemplate();
    expect(notSaved).toHaveBeenCalledWith(
      'Template not saved',
      'Templates can’t hold inline images. Remove them from the message, then try again.',
      [{ text: 'OK' }],
    );
    notSaved.mockRestore();
    await expect(
      templates.store.templates(defaultProfile),
    ).resolves.toStrictEqual([]);
  });

  it('refuses to save a Draft with a table as a template', async () => {
    expect.hasAssertions();
    const templates = await composeWithTemplates('regular', (draft) => ({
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
    const notSaved = jest.spyOn(Alert, 'alert').mockReturnValue(undefined);
    await saveAsTemplate();
    expect(notSaved).toHaveBeenCalledWith(
      'Template not saved',
      'Templates can’t hold tables yet, and this message has one.',
      [{ text: 'OK' }],
    );
    notSaved.mockRestore();
    await expect(
      templates.store.templates(defaultProfile),
    ).resolves.toStrictEqual([]);
  });

  // An iPhone row sets its time; on iPad a choice is selected, then Set Reminder sets it.
  it.each([
    {
      size: 'compact',
      confirm: async () => undefined,
    },
    {
      size: 'regular',
      confirm: async () => press('Set Reminder'),
    },
  ] as const)(
    'sets, changes and removes a Draft’s Send Reminder from the Send menu on $size without sending it',
    async ({ size, confirm }) => {
      expect.hasAssertions();
      // Noon on a Monday, so every choice is offered.
      const noon = new Date(2026, 9, 12, 12);
      const clock = jest.spyOn(Date, 'now').mockReturnValue(noon.getTime());
      try {
        const { timeZone } = Intl.DateTimeFormat().resolvedOptions();
        const tomorrow = reminderTimes(Date.now(), timeZone).find(
          ({ time }) => time === 'tomorrowMorning',
        );
        ok(tomorrow);
        const composed = await composeWithTemplates(size, (draft) => ({
          ...draft,
          subject: 'Keys for the flat',
        }));
        const { reminders, drafts, id } = composed;
        const stored = () => reminders.store.reminders(defaultProfile);
        const banner = new RegExp(
          `^Reminder for tomorrow, .+ \\(${reminderCity(timeZone)}\\)$`,
          'u',
        );
        const chooseTomorrow = async () => {
          await act(async () => {
            await fireEvent.press(
              screen.getByRole('button', { name: /^Tomorrow Morning, /u }),
            );
          });
          await confirm();
        };

        // Remind Me to Send… opens the choices from Send, under the note that nothing is sent.
        await remindFromSendMenu();
        expect(
          screen.getByText(
            'Keeps this message in Drafts and reminds you to send it. Nothing is sent automatically.',
          ),
        ).toBeOnTheScreen();
        expect(
          screen.getAllByRole('button', {
            name: /^(?:This Evening|Tomorrow Morning|This Weekend|Next Week), /u,
          }),
        ).toHaveLength(4);
        // A reminder that storage refuses is reported and stores nothing.
        reminders.state.refusing = true;
        await chooseTomorrow();
        await screen.findByText(
          'The new reminder wasn’t saved on this device. Choose Remind Me to Send to try again.',
        );
        await expect(stored()).resolves.toStrictEqual([]);

        // Choosing a time saves the Draft and stores its reminder; the composer stays open.
        reminders.state.refusing = false;
        await remindFromSendMenu();
        await chooseTomorrow();
        await screen.findByText(banner);
        expect(
          screen.queryByText(
            'The new reminder wasn’t saved on this device. Choose Remind Me to Send to try again.',
          ),
        ).toBeNull();
        await expect(stored()).resolves.toStrictEqual([
          {
            draft: id,
            profile: defaultProfile,
            dueAt: tomorrow.dueAt,
            timeZone,
          },
        ]);
        await savedQuietly(drafts);
        expect(draftsOf(drafts.getSnapshot())).toMatchObject([
          { id, subject: 'Keys for the flat' },
        ]);
        expect(screen.getByLabelText('Message body')).toBeOnTheScreen();

        // Change offers the choices again; reopening the Draft shows its reminder.
        await press('Change');
        expect(
          screen.getAllByRole('button', { name: /^Tomorrow Morning, /u }),
        ).toHaveLength(1);
        await screen.unmount();
        await composed.reopen();
        await screen.findByText(banner);

        // Remove Reminder removes it once storage accepts the write.
        reminders.state.refusing = true;
        await press('Remove Reminder');
        await screen.findByText(
          'The reminder is still set. The change wasn’t saved on this device. Choose Remove Reminder to try again.',
        );
        expect(screen.getByText(banner)).toBeOnTheScreen();
        reminders.state.refusing = false;
        await press('Remove Reminder');
        await waitFor(() => {
          expect(screen.queryByText(banner)).toBeNull();
        });
        await expect(stored()).resolves.toStrictEqual([]);
      } finally {
        clock.mockRestore();
      }
    },
  );

  // Choose Date and Time… shows the picker in the same sheet or popover, starting at Tomorrow
  // Morning or the stored reminder; a time that has passed can't be set. Cancel on iPad, or a
  // swipe down on iPhone, keeps the earlier reminder.
  it.each([
    {
      size: 'compact',
      close: async () => {
        const sheet = screen
          .getAllByTestId('bottom-sheet')
          .find((each) => each.props.style === undefined);
        ok(sheet);
        await act(async () => {
          await fireEvent(sheet, 'accessibilityEscape');
        });
      },
    },
    { size: 'regular', close: () => press('Cancel') },
  ] as const)(
    'sets a Send Reminder at a picked date and time on $size',
    async ({ size, close }) => {
      expect.hasAssertions();
      // Noon on a Monday.
      const noon = new Date(2026, 9, 12, 12);
      const clock = jest.spyOn(Date, 'now').mockReturnValue(noon.getTime());
      try {
        const { timeZone } = Intl.DateTimeFormat().resolvedOptions();
        const tomorrow = reminderTimes(Date.now(), timeZone).find(
          ({ time }) => time === 'tomorrowMorning',
        );
        ok(tomorrow);
        const { reminders, id } = await composeWithTemplates(size, (draft) => ({
          ...draft,
          subject: 'Keys for the flat',
        }));
        const stored = () => reminders.store.reminders(defaultProfile);
        const picker = () =>
          screen.getByRole('adjustable', { name: 'Remind Me to Send' });
        const pick = async (at: Date) => {
          await act(async () => {
            await fireEvent(picker(), 'dateChange', at);
          });
        };
        const passed = 'That time has passed. Choose a later time.';

        // The picker starts at Tomorrow Morning, and Back returns to the times.
        await remindFromSendMenu();
        await press('Choose Date and Time…');
        expect(picker()).toHaveAccessibilityValue({
          text: new Date(tomorrow.dueAt).toISOString(),
        });
        await press('Back');
        await press('Choose Date and Time…');

        // A time that has passed can't be set.
        await pick(new Date(2026, 9, 12, 9));
        expect(screen.getByText(passed)).toBeOnTheScreen();
        expect(
          screen.getByRole('button', { name: 'Set Reminder' }),
        ).toBeDisabled();

        // A later time sets the reminder.
        const later = new Date(2026, 9, 14, 16, 30);
        await pick(later);
        expect(screen.queryByText(passed)).toBeNull();
        await press('Set Reminder');
        await screen.findByText(/^Reminder for /u);
        await expect(stored()).resolves.toStrictEqual([
          {
            draft: id,
            profile: defaultProfile,
            dueAt: later.getTime(),
            timeZone,
          },
        ]);

        // Change starts at the stored reminder; closing keeps it.
        await press('Change');
        await press('Choose Date and Time…');
        expect(picker()).toHaveAccessibilityValue({
          text: later.toISOString(),
        });
        await pick(new Date(2026, 9, 20, 8));
        await close();
        await expect(stored()).resolves.toStrictEqual([
          {
            draft: id,
            profile: defaultProfile,
            dueAt: later.getTime(),
            timeZone,
          },
        ]);
        // Opening again offers the times first.
        await press('Change');
        expect(
          screen.getByRole('button', { name: 'Choose Date and Time…' }),
        ).toBeOnTheScreen();
      } finally {
        clock.mockRestore();
      }
    },
  );

  it.each(['compact', 'regular'] as const)(
    'shows a Send Reminder another device set, changed or removed once a pull finishes on %s',
    async (size) => {
      expect.hasAssertions();
      // Noon in Prague on a Monday.
      const clock = jest
        .spyOn(Date, 'now')
        .mockReturnValue(Date.UTC(2026, 9, 12, 10));
      try {
        const cloud = syntheticSendReminderSync(createSyntheticProductSync());
        const { reminders, id } = await composeWithTemplates(
          size,
          (draft) => ({ ...draft, subject: 'Keys for the flat' }),
          { sync: cloud },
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
    },
  );

  it('removes the reminder of a Draft it discards', async () => {
    expect.hasAssertions();
    const { reminders, drafts } = await composeWithTemplates(
      'compact',
      (draft) => ({ ...draft, subject: 'Keys for the flat' }),
    );
    await remindFromSendMenu();
    await act(async () => {
      await fireEvent.press(
        screen.getByRole('button', { name: /^Tomorrow Morning, /u }),
      );
    });
    await screen.findByText(/^Reminder for tomorrow/u);
    await expect(
      reminders.store.reminders(defaultProfile),
    ).resolves.toHaveLength(1);

    await choose('Compose actions', 'Discard');
    await press('Discard Draft');
    await waitFor(() => {
      expect(draftsOf(drafts.getSnapshot())).toStrictEqual([]);
    });
    await expect(
      reminders.store.reminders(defaultProfile),
    ).resolves.toStrictEqual([]);
  });

  // #1801: iOS puts the caret after an opened body without a selection event, and a tap there
  // sends none either.
  it.each(['compact', 'regular'] as const)(
    'edits the link that ends an opened Draft from the caret it opens with on %s',
    async (size) => {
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
      const draft = draftsOf(drafts.getSnapshot()).find(
        (each) => each.id === id,
      );
      ok(draft);
      await drafts.update(
        {
          ...draft,
          body: [
            {
              kind: 'paragraph',
              spans: [
                { text: 'Keyboard ' },
                { text: 'reply', link: 'https://example.com' },
              ],
            },
          ],
        },
        draft,
      );
      await render(
        <ComposerLayoutContext value={{ size, avoidKeyboard: true, top: 0 }}>
          <App
            drafts={drafts}
            registration={registration}
            initialDraft={id}
          />
        </ComposerLayoutContext>,
      );
      await screen.findByLabelText('Message body');
      await openFormat();
      await press('Edit Link');
      expect(screen.getByLabelText('Text')).toHaveProp('value', 'reply');
      expect(screen.getByLabelText('Link')).toHaveProp(
        'value',
        'https://example.com',
      );
    },
  );

  // The iPad format bar's Text style is a system menu that checks the style in effect.
  it('sets the block kind from the iPad Text style menu', async () => {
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
    await render(
      <ComposerLayoutContext
        value={{ size: 'regular', avoidKeyboard: true, top: 0 }}>
        <App
          drafts={drafts}
          registration={registration}
          initialDraft={created}
        />
      </ComposerLayoutContext>,
    );
    await fireEvent.changeText(
      await screen.findByLabelText('Message body'),
      'Plan',
    );
    const checked = () =>
      textStyleMenu()
        .sections.flatMap(({ items }) => items)
        .filter((item) => item.checked === true)
        .map(({ title }) => title);
    expect(checked()).toStrictEqual(['Body']);
    const heading = textStyleMenu()
      .sections.flatMap(({ items }) => items)
      .find(({ title }) => title === 'Heading 1');
    ok(heading);
    await act(() => {
      textStyleMenu().onSelect({ nativeEvent: { id: heading.id } });
    });
    expect(checked()).toStrictEqual(['Heading 1']);
  });

  it('folds a narrow iPad format bar into each section overflow menu and keeps every item', async () => {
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
    await render(
      <ComposerLayoutContext
        value={{ size: 'regular', avoidKeyboard: true, top: 0 }}>
        <App
          drafts={drafts}
          registration={registration}
          initialDraft={created}
        />
      </ComposerLayoutContext>,
    );
    const body = await screen.findByLabelText('Message body');
    await fireEvent.changeText(body, 'Plan');
    const layout = async (width: number) => {
      await fireEvent(screen.getByLabelText('Formatting'), 'layout', {
        nativeEvent: { layout: { x: 0, y: 0, width, height: 44 } },
      });
    };
    const shown = [
      'Bold',
      'Italic',
      'Underline',
      'Numbered List',
      'Undo',
      'Paste Image',
    ];
    const buttons = () =>
      shown.filter((name) => screen.queryByRole('button', { name }) !== null);
    // The 531pt landscape inline composer shows every section in full.
    await layout(531);
    expect(buttons()).toStrictEqual(shown);
    expect(screen.queryByLabelText('More Formatting')).toBeNull();
    // The 442pt portrait one ends each crowded section with its own menu.
    await layout(442);
    expect(buttons()).toStrictEqual(['Bold', 'Italic']);
    expect(menuGroups('More Formatting')).toStrictEqual([
      [
        ['Underline', 'underline', undefined],
        ['Strikethrough', 'strikethrough', undefined],
        ['Inline code', 'chevron.left.forwardslash.chevron.right', undefined],
      ],
    ]);
    expect(menuGroups('More Lists and Links')).toStrictEqual([
      [
        ['Numbered List', 'list.number', undefined],
        ['Outdent', 'decrease.indent', true],
        ['Indent', 'increase.indent', true],
        ['Edit Link', 'link', true],
      ],
      [
        ['Undo', 'arrow.uturn.backward', false],
        ['Redo', 'arrow.uturn.forward', true],
      ],
    ]);
    expect(menuGroups('More Files and Templates')).toStrictEqual([
      [
        ['Attach Photo', 'photo', false],
        ['Insert Image', 'photo.on.rectangle', false],
        ['Paste Image', 'doc.on.doc', false],
      ],
      [['Templates', 'doc.on.doc', undefined]],
    ]);
    // A menu item does what its button does: Underline marks the selection, and Numbered List
    // and Undo apply to the Draft.
    const choose = async (menu: string, title: string) => {
      const props: unknown = screen.getByLabelText(menu).props;
      ok(isStyleMenu(props));
      const item = props.sections
        .flatMap(({ items }) => items)
        .find((each) => each.title === title);
      ok(item);
      await act(async () => {
        props.onSelect({ nativeEvent: { id: item.id } });
      });
    };
    await fireEvent(body, 'selectionChange', {
      nativeEvent: { selection: { start: 0, end: 4 } },
    });
    await choose('More Formatting', 'Underline');
    expect(shownSpans()).toStrictEqual([{ text: 'Plan', underlined: true }]);
    const formatMenu: unknown = screen.getByLabelText('More Formatting').props;
    ok(isStyleMenu(formatMenu));
    expect(
      formatMenu.sections
        .flatMap(({ items }) => items)
        .filter((item) => item.checked === true)
        .map(({ title }) => title),
    ).toStrictEqual(['Underline']);
    await choose('More Lists and Links', 'Numbered List');
    expect(shownLines()[0]?.marker).toBe('1. ');
    // The longest Text style title truncates instead of pushing the files menu off the bar: the
    // title shrinks and the rail keeps its controls' width (#2892).
    expect(screen.getByText('Numbered List')).toBeOnTheScreen();
    expect(screen.getByLabelText('Text style')).toHaveStyle({ flexShrink: 1 });
    expect(
      scrollViewAround(screen.getByLabelText('More Files and Templates')),
    ).toHaveStyle({ flexGrow: 1, flexShrink: 0 });
    await choose('More Lists and Links', 'Undo');
    expect(shownLines()[0]?.marker).toBe('');
    // Add Link opens the Link Editor from the menu.
    await choose('More Lists and Links', 'Add Link');
    expect(screen.getByLabelText('Text')).toHaveProp('value', 'Plan');
  });

  it.each([
    ['compact', 'bottom-sheet'],
    ['regular', 'popover'],
  ] as const)(
    'edits and removes a Draft link with the Link Editor on %s, each as one Undo step',
    async (size, presenter) => {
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
      const draft = draftsOf(drafts.getSnapshot()).find(
        (each) => each.id === id,
      );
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
        <ComposerLayoutContext value={{ size, avoidKeyboard: true, top: 0 }}>
          <App
            drafts={drafts}
            registration={registration}
            initialDraft={id}
          />
        </ComposerLayoutContext>,
      );
      const body = await screen.findByLabelText('Message body');
      const caret = async (at: number) => {
        await fireEvent(body, 'selectionChange', {
          nativeEvent: { selection: { start: at, end: at } },
        });
      };
      await openFormat();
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
      await fireEvent.changeText(
        destination,
        'ftp://docs.example.invalid/lease',
      );
      expect(screen.getByRole('button', { name: 'Apply' })).toBeDisabled();
      await fireEvent.changeText(destination, ` ${lease}-v3 `);
      // Pasted block separators and image placeholders cannot become a text span.
      for (const invalid of ['line\nbreak', 'image\uFFFCplaceholder']) {
        await fireEvent.changeText(text, invalid);
        expect(screen.getByRole('button', { name: 'Apply' })).toBeDisabled();
        await fireEvent(text, 'submitEditing');
        expect(shownSpans()[1]).toHaveProperty('text', 'the lease');
      }
      await fireEvent.changeText(text, 'revised lease');
      await press('Apply');
      expect(shownSpans()).toStrictEqual([
        { text: 'Read ' },
        { text: 'revised lease', marks: ['bold'], underlined: true },
        { text: ' today' },
      ]);
      expect(screen.queryByLabelText('Text')).toBeNull();
      await press('Undo');
      expect(shownSpans()[1]).toStrictEqual({
        text: 'the lease',
        marks: ['bold'],
        underlined: true,
      });
      await press('Redo');
      expect(shownSpans()[1]).toHaveProperty('text', 'revised lease');

      // Closing the editor changes nothing, and reopening it shows the link as it is.
      await caret(10);
      await press('Edit Link');
      await fireEvent.changeText(screen.getByLabelText('Text'), 'other');
      await act(async () => {
        await fireEvent(screen.getByTestId(presenter), 'accessibilityEscape');
      });
      expect(shownSpans()[1]).toHaveProperty('text', 'revised lease');
      await press('Edit Link');
      expect(screen.getByLabelText('Text')).toHaveProp(
        'value',
        'revised lease',
      );
      // The destination Apply chose is the one Edit Link shows.
      expect(screen.getByLabelText('Link')).toHaveProp('value', `${lease}-v3`);
      await press('Remove Link');
      expect(shownSpans()).toStrictEqual([
        { text: 'Read ' },
        { text: 'revised lease', marks: ['bold'] },
        { text: ' today' },
      ]);
      expect(screen.getByRole('button', { name: 'Edit Link' })).toBeDisabled();
      await press('Undo');
      expect(shownSpans()[1]).toHaveProperty('underlined', true);
      expect(screen.getByRole('button', { name: 'Edit Link' })).toBeEnabled();
      await press('Redo');
      expect(shownSpans()[1]).not.toHaveProperty('underlined');
      await saveDraft();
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
    },
  );

  it.each([
    ['compact', 'bottom-sheet'],
    ['regular', 'popover'],
  ] as const)(
    'adds a link to selected text with the Link Editor on %s as one Undo step',
    async (size, presenter) => {
      expect.hasAssertions();
      const focus = jest.spyOn(TextInput.prototype, 'focus');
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
      const draft = draftsOf(drafts.getSnapshot()).find(
        (each) => each.id === id,
      );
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
        <ComposerLayoutContext value={{ size, avoidKeyboard: true, top: 0 }}>
          <App
            drafts={drafts}
            registration={registration}
            initialDraft={id}
          />
        </ComposerLayoutContext>,
      );
      const body = await screen.findByLabelText('Message body');
      const select = async (start: number, end: number) => {
        await fireEvent(body, 'selectionChange', {
          nativeEvent: { selection: { start, end } },
        });
      };
      await openFormat();
      // A caret has no text to link.
      await select(8, 8);
      expect(screen.getByRole('button', { name: 'Edit Link' })).toBeDisabled();
      await select(5, 14);
      await press('Add Link');
      const destination = screen.getByLabelText('Link');
      // Layout can precede native presentation. Only appearance requests focus. Native layout
      // reaches the field alone, where fireEvent would bubble it to the format bar's width.
      focus.mockClear();
      await act(async () => {
        destination.props.onLayout?.({
          nativeEvent: { layout: { x: 0, y: 0, width: 278, height: 22 } },
        });
      });
      expect(focus).not.toHaveBeenCalled();
      await fireEvent(destination, 'appear');
      expect(focus).toHaveBeenCalledWith();
      expect(screen.getByLabelText('Text')).toHaveProp('value', 'the lease');
      expect(destination).toHaveProp('value', '');
      expect(destination).toHaveProp('placeholder', 'https://example.com');
      expect(screen.queryByText('Remove Link')).toBeNull();
      expect(screen.queryByRole('header', { name: 'Add Link' }) !== null).toBe(
        size === 'compact',
      );
      const reason = 'Enter a valid web, email or phone link.';
      // Return on the empty Link keeps the starting hint.
      await fireEvent(destination, 'submitEditing');
      expect(screen.queryByText(reason)).toBeNull();
      // Return with a destination that cannot be applied says why, and VoiceOver hears it.
      const announce = jest.mocked(AccessibilityInfo.announceForAccessibility);
      announce.mockClear();
      await fireEvent.changeText(
        destination,
        'ftp://docs.example.invalid/lease',
      );
      await fireEvent(destination, 'submitEditing');
      expect(screen.getByText(reason)).toBeOnTheScreen();
      expect(announce.mock.calls).toStrictEqual([[reason]]);
      expect(shownSpans()[1]).not.toHaveProperty('underlined');
      // Closing the editor changes nothing.
      await act(async () => {
        await fireEvent(screen.getByTestId(presenter), 'accessibilityEscape');
      });
      expect(shownSpans()[1]).toStrictEqual({
        text: 'the lease',
        marks: ['bold'],
      });
      await press('Add Link');
      focus.mockClear();
      await fireEvent(screen.getByLabelText('Link'), 'appear');
      expect(focus).toHaveBeenCalledWith();
      expect(screen.getByLabelText('Link')).toHaveProp('value', '');
      expect(
        screen.queryByText('Enter a valid web, email or phone link.'),
      ).toBeNull();
      await fireEvent.changeText(screen.getByLabelText('Link'), lease);
      await press('Apply');
      expect(shownSpans()).toStrictEqual([
        { text: 'Read ' },
        { text: 'the lease', marks: ['bold'], underlined: true },
        { text: ' today' },
      ]);
      expect(screen.getByRole('button', { name: 'Edit Link' })).toBeEnabled();
      await press('Undo');
      expect(shownSpans()[1]).toStrictEqual({
        text: 'the lease',
        marks: ['bold'],
      });
      await press('Redo');
      expect(shownSpans()[1]).toHaveProperty('underlined', true);
      // Save Draft stores the link with its destination.
      await saveDraft();
      expect(
        draftsOf(drafts.getSnapshot()).find((each) => each.id === id)?.body[0],
      ).toHaveProperty('spans', [
        { text: 'Read ' },
        { text: 'the lease', marks: ['bold'], link: lease },
        { text: ' today' },
      ]);
    },
  );

  // #980: the native field drops a render that reaches it after further typing, so each keystroke
  // arrives on the literal marker and the previous line instead of the shown bullets.
  it.each([
    { end: 16, kind: 'paragraph', marker: '' },
    { end: 14, kind: 'bulleted', marker: '• ' },
  ])(
    'keeps a typed list when the field types ahead of its render (selection end: $end)',
    async ({ end, kind, marker }) => {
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
      await press('Bold');
      for (const text of [
        '-',
        '- ',
        '- O',
        '- On',
        '- One',
        '- One\n',
        '- One\nT',
        '- One\nTw',
        '- One\nTwo',
      ]) {
        const selection = { start: text.length, end: text.length };
        await act(async () => {
          await fireEvent(body, 'change', { nativeEvent: { text, selection } });
          await fireEvent.changeText(body, text);
          await fireEvent(body, 'selectionChange', {
            nativeEvent: { selection },
          });
        });
      }
      expect(shownLines()).toStrictEqual([
        { marker: '• ', spans: [{ text: 'One', marks: ['bold'] }] },
        { marker: '• ', spans: [{ text: 'Two', marks: ['bold'] }] },
      ]);
      // Rebased keystrokes still form one word-sized Undo step.
      await press('Undo');
      expect(shownLines()[1]).toStrictEqual({ marker: '• ', spans: [] });
      await press('Redo');
      // Once the field shows the bullets again, typing continues the item.
      await fireEvent.changeText(body, '• One\n• Two!');
      expect(shownLines()[1]).toStrictEqual({
        marker: '• ',
        spans: [{ text: 'Two!', marks: ['bold'] }],
      });
      // A later Return can race the render again after the field caught up.
      await fireEvent.changeText(body, '• One\n• Two!\n');
      await fireEvent.changeText(body, '• One\n• Two!\nT');
      expect(shownLines()[2]).toStrictEqual({
        marker: '• ',
        spans: [{ text: 'T' }],
      });
      // A caught-up selection includes the marker; a selection in the stale field replaces only T.
      await fireEvent(body, 'selectionChange', {
        nativeEvent: { selection: { start: 13, end } },
      });
      await fireEvent.changeText(body, '• One\n• Two!\n-');
      expect(shownLines()[2]).toStrictEqual({
        marker,
        spans: [{ text: '-' }],
      });
      await saveDraft();
      const stored = [
        { kind: 'bulleted', spans: [{ text: 'One', marks: ['bold'] }] },
        { kind: 'bulleted', spans: [{ text: 'Two!', marks: ['bold'] }] },
        { kind, spans: [{ text: '-' }] },
      ];
      expect(draftsOf(drafts.getSnapshot())[0]?.body).toStrictEqual(stored);
      const reopened = createDrafts(storage.native, registration);
      await reopened.load();
      expect(draftsOf(reopened.getSnapshot())[0]?.body).toStrictEqual(stored);
    },
  );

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
    await openFormat();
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
    expect(shownSpans()).toStrictEqual([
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
    expect(shownSpans()).toStrictEqual([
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
    expect(shownSpans()).toStrictEqual([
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
    expect(shownSpans()).toStrictEqual([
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
    await saveDraft();
    expect(draftsOf(drafts.getSnapshot())[0]?.body[0]).toHaveProperty('spans', [
      { text: 'X' },
      { text: 'aa', marks: ['bold'] },
      { text: 'ac' },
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
        await saveDraft();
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

  it.each([true, false])(
    'keeps the formatting of the character deletion leaves (key event: %s)',
    async (keyEvent) => {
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
        nativeEvent: { selection: { start: 1, end: 1 } },
      });
      // RN can synthesize Backspace for any empty delegate replacement, including forward deletion.
      await deletionKey(body, keyEvent);
      // Fabric supplies the post-edit caret in onChange; its wrapper then calls onChangeText.
      await fireEvent(body, 'change', {
        nativeEvent: { text: 'a', selection: { start: 1, end: 1 } },
      });
      await fireEvent.changeText(body, 'a');
      expect(shownSpans()).toStrictEqual([{ text: 'a', marks: ['bold'] }]);
      await press('Undo');
      await fireEvent(body, 'selectionChange', {
        nativeEvent: { selection: { start: 1, end: 1 } },
      });
      // Backward deletion moves the caret, including edits that bypass the key-emitting delegate.
      await deletionKey(body, keyEvent);
      await fireEvent(body, 'change', {
        nativeEvent: { text: 'a', selection: { start: 0, end: 0 } },
      });
      await fireEvent.changeText(body, 'a');
      expect(shownSpans()).toStrictEqual([{ text: 'a' }]);
      await saveDraft();
      expect(draftsOf(drafts.getSnapshot())[0]?.body[0]).toHaveProperty(
        'spans',
        [{ text: 'a' }],
      );
    },
  );

  it('reveals the selected Draft again without leaving unsaved invalid recipient text', async () => {
    expect.hasAssertions();
    const registration = account(connected(['alex@example.invalid']));
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    const drafts = createDrafts(storage.native, registration);
    const shown: string[] = [];
    await render(
      <App
        drafts={drafts}
        registration={registration}
        onCompose={(id) => {
          shown.push(id);
        }}
      />,
    );
    await press('New Message');
    const [id] = shown;
    expect(id).toBeDefined();
    await fireEvent.changeText(await screen.findByLabelText('Subject'), 'Kept');
    await saveDraft();
    await press('Draft. Kept. No recipients. From alex@example.invalid');
    await fireEvent.changeText(
      await screen.findByLabelText('To'),
      'unfinished',
    );
    // Selecting the Draft that is already open neither asks nor finishes its recipients.
    await press('Draft. Kept. No recipients. From alex@example.invalid');
    expect(shown).toStrictEqual([id, id, id]);
    expect(screen.getByLabelText('To')).toHaveDisplayValue('unfinished');
    expect(
      screen.queryByRole('button', { name: 'Save Draft' }),
    ).not.toBeOnTheScreen();
    expect(
      screen.queryByText(
        'Correct or remove the invalid address to close this Draft.',
      ),
    ).not.toBeOnTheScreen();
  });

  it('keeps a composer open when Save Draft fails unexpectedly', async () => {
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
    await saveDraft();
    expect(
      screen.getByText(
        'This Draft could not be saved, so it stays open. Try again, or discard it.',
      ),
    ).toBeOnTheScreen();
    await press('Try Again');
    expect(screen.queryByLabelText('Subject')).not.toBeOnTheScreen();
  });

  it('keeps a composer open when a delivered link cannot leave it', async () => {
    expect.hasAssertions();
    const registration = account(connected(['alex@example.invalid']));
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    await render(
      <App
        drafts={createDrafts(storage.native, registration)}
        registration={registration}
      />,
    );
    const link = { path: 'unwired-mail://message/m1', initial: false };
    let opened: ReturnType<typeof redirectSystemPath> = Promise.resolve(null);
    // The link waits for the answer to the question Close asks.
    const deliver = async () => {
      await act(async () => {
        opened = redirectSystemPath(link);
      });
      await press('Save Draft');
    };
    await press('New Message');
    await fireEvent.changeText(
      await screen.findByLabelText('To'),
      'unfinished',
    );
    await deliver();
    await expect(opened).resolves.toBeNull();
    expect(
      screen.getByText(
        'Correct or remove the invalid address to close this Draft.',
      ),
    ).toBeOnTheScreen();
    await fireEvent.changeText(screen.getByLabelText('To'), '');
    await fireEvent.changeText(screen.getByLabelText('Subject'), 'Unsaved');
    storage.setLocked(true);
    await deliver();
    await expect(opened).resolves.toBeNull();
    expect(screen.getByLabelText('Subject')).toHaveProp('value', 'Unsaved');
    storage.setLocked(false);
    await deliver();
    await expect(opened).resolves.toBe(link.path);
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
    expect(writingTool('Translate the selected text')?.disabled).toBe(true);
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
      await chooseWritingTool('Translate the selected text');
      await translateInto('English');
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

    // Changing the target invalidates the ready result before React removes its Replace button.
    await translateSelection();
    asked[2]?.answer.resolve({ source: 'es', text: 'Hello.' });
    await screen.findByText('Hello.');
    const supersededReplace = queuedPress(
      'Replace the selected text with this translation',
    );
    const chooseGerman = await targetChoice('German');
    await act(() => {
      chooseGerman();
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
    await openFormat();
    const undoEdit = queuedPress('Undo');
    const editBody = queuedPress('Message body', 'onChangeText');
    await act(() => {
      editBody('Hola! Nos vemos el viernes.');
      undoEdit();
      editedReplace();
    });
    await closeFormat();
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
    await waitFor(() => {
      expect(writingTool('Translate the selected text')).toBeDefined();
    });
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
    expect(writingTool('Rewrite the message body')?.disabled).toBe(true);
    const original = 'lets meet friday. thanks';
    await fireEvent.changeText(screen.getByLabelText('Message body'), original);
    const body = () => screen.getByLabelText('Message body');

    // With nothing selected, the whole authored body is rewritten.
    await chooseWritingTool('Rewrite the message body');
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
    await chooseWritingTool('Rewrite the selected text');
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
    await chooseWritingTool('Rewrite the selected text');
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

    // Cancelling stops the native request; Try again asks once more.
    await chooseWritingTool('Rewrite the selected text');
    await press('Cancel writing help');
    expect(cancelled).toStrictEqual([asked[3]?.request]);
    await screen.findByText('Cancelled. Your text is unchanged.');
    await press('Try Again to get writing help');
    expect(asked).toHaveLength(5);

    // Editing the Draft while a rewrite is pending makes it stale: it is cancelled and its late
    // result is never offered.
    await fireEvent.changeText(body(), 'lets meet saturday. thanks');
    expect(screen.queryByLabelText('Rewrite of your text')).toBeNull();
    expect(cancelled).toStrictEqual([asked[3]?.request, asked[4]?.request]);
    asked[4]?.answer.resolve('Too late.');
    await waitFor(() => {
      expect(writingTool('Rewrite the selected text')).toBeDefined();
    });
    expect(screen.queryByText('Too late.')).toBeNull();
    expect(body()).toHaveTextContent('lets meet saturday. thanks', {
      exact: true,
    });

    // Account replacement retires the composer and its pending assistance, even with the same mailbox.
    await chooseWritingTool('Rewrite the selected text');
    const oldRewrite = writingToolChoice('Rewrite the selected text');
    await act(() => {
      registration.change({
        ...connected(['alex@example.invalid']),
        productAccountId: 'replacement-product-account',
      });
    });
    await act(() => {
      oldRewrite();
    });
    asked[5]?.answer.resolve('Late for the old account.');
    await act(async () => {
      await asked[5]?.answer.promise;
    });
    expect(screen.queryByLabelText('Message body')).toBeNull();
    expect(screen.queryByText('Late for the old account.')).toBeNull();
    expect(asked).toHaveLength(6);
    expect(cancelled).toStrictEqual([
      asked[3]?.request,
      asked[4]?.request,
      asked[5]?.request,
    ]);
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
      await chooseWritingTool('Rewrite the message body');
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

  it.each([false, true])(
    'asks for a clearer original when a rewrite needs clarification, leaving the Draft and Undo alone (isPad=%s)',
    async (isPad) => {
      expect.hasAssertions();
      const platform = jest.replaceProperty(
        jest.requireActual<{ ipad: boolean }>('../src/inbox-styles.ts'),
        'ipad',
        isPad,
      );
      try {
        const registration = account(connected(['alex@example.invalid']));
        const storage = createSyntheticDrafts(
          () => 'synthetic-product-account',
        );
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
        const announce = jest.mocked(
          AccessibilityInfo.announceForAccessibility,
        );
        announce.mockClear();
        await chooseWritingTool('Rewrite the message body');
        await clarify(0);
        await expect(
          screen.findByText(clarification),
        ).resolves.toBeOnTheScreen();
        expect(announce.mock.calls).toStrictEqual([[clarification]]);
        expect(screen.getByText('Rewrite · On device')).toBeOnTheScreen();
        expect(screen.queryByLabelText(/^Replace your text/u)).toBeNull();
        expect(
          screen.queryByLabelText('Keep your text and close this suggestion'),
        ).toBeNull();
        expect(body()).toHaveTextContent('see you then. or the other one', {
          exact: true,
        });

        // Try Again asks for the same text again; Close leaves the Draft and its Undo history as
        // they were.
        await press('Try Again to get writing help');
        expect(asked).toHaveLength(2);
        expect(asked[1]?.input).toBe(asked[0]?.input);
        await clarify(1);
        await press('Close this notice');
        expect(screen.queryByText(clarification)).toBeNull();
        await press('Undo');
        expect(body()).toHaveTextContent('see you then', { exact: true });

        // A Draft edit closes the card without the stale-result card.
        await chooseWritingTool('Rewrite the message body');
        await clarify(2);
        await screen.findByText(clarification);
        await fireEvent.changeText(body(), 'see you then, Saturday');
        expect(screen.queryByText(clarification)).toBeNull();
        expect(screen.queryByText(dropped)).toBeNull();
      } finally {
        platform.restore();
      }
    },
  );

  it.each([false, true])(
    'says when an edit drops a rewrite and rewrites the current text again (isPad=%s)',
    async (isPad) => {
      expect.hasAssertions();
      const platform = jest.replaceProperty(
        jest.requireActual<{ ipad: boolean }>('../src/inbox-styles.ts'),
        'ipad',
        isPad,
      );
      try {
        const registration = account(connected(['alex@example.invalid']));
        const storage = createSyntheticDrafts(
          () => 'synthetic-product-account',
        );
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
          screen.getByLabelText('Message body'),
          'lets meet friday. thanks',
        );
        const body = () => screen.getByLabelText('Message body');
        const dropped =
          'Your Draft changed while this rewrite was being made, so it wasn’t used. Your text is as you left it.';

        // An edit while the rewrite is made drops it, and the panel says so once.
        await chooseWritingTool('Rewrite the message body');
        await fireEvent.changeText(body(), 'lets meet saturday. thanks');
        expect(cancelled).toStrictEqual([asked[0]?.request]);
        expect(screen.getByText(dropped)).toBeOnTheScreen();
        expect(screen.getByText('Rewrite · On device')).toBeOnTheScreen();
        expect(
          jest.mocked(AccessibilityInfo.announceForAccessibility),
        ).toHaveBeenLastCalledWith(dropped);
        asked[0]?.answer.resolve('Too late.');
        await act(async () => {
          await asked[0]?.answer.promise;
        });
        expect(screen.queryByText('Too late.')).toBeNull();

        // Rewrite Again starts over from the current text; a shown result is dropped the same way.
        await press('Rewrite your current text again');
        expect(screen.queryByText(dropped)).toBeNull();
        expect(parseJson(asked[1]!.input)).toStrictEqual({
          operation: 'rewrite',
          authoredText: 'lets meet saturday. thanks',
        });
        asked[1]?.answer.resolve('Let us meet on Saturday.');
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
        expect(body()).toHaveTextContent('lets meet sunday. thanks', {
          exact: true,
        });

        // A failure has no result to drop, so an edit just closes it.
        await chooseWritingTool('Rewrite the message body');
        const failed =
          'The suggestion didn’t finish. Your text is unchanged. Choose Try Again to get writing help.';
        await act(async () => {
          asked[2]?.answer.reject(new Error('failed'));
          await asked[2]?.answer.promise.catch(() => undefined);
        });
        await screen.findByText(failed);
        await fireEvent.changeText(body(), 'lets meet monday. thanks');
        expect(screen.queryByText(failed)).toBeNull();
        expect(screen.queryByText(dropped)).toBeNull();

        // Cancel and Try Again request ownership before React commits the next panel.
        await chooseWritingTool('Rewrite the message body');
        const cancel = queuedPress('Cancel writing help');
        const edit = body().props.onChangeText;
        await act(() => {
          cancel();
          edit('lets meet tuesday. thanks');
        });
        expect(screen.queryByText(dropped)).toBeNull();
        await chooseWritingTool('Rewrite the message body');
        await press('Cancel writing help');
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
      } finally {
        platform.restore();
      }
    },
  );

  it.each([false, true])(
    'flags the details a rewrite changed and applies it only when chosen with its changes (isPad=%s)',
    async (isPad) => {
      expect.hasAssertions();
      const platform = jest.replaceProperty(
        jest.requireActual<{ ipad: boolean }>('../src/inbox-styles.ts'),
        'ipad',
        isPad,
      );
      try {
        const registration = account(connected(['alex@example.invalid']));
        const storage = createSyntheticDrafts(
          () => 'synthetic-product-account',
        );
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
        await fireEvent.changeText(
          screen.getByLabelText('Message body'),
          original,
        );
        const body = () => screen.getByLabelText('Message body');

        await chooseWritingTool('Rewrite the message body');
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
        // Each row reads as one element: the detail, both versions and what happened to it.
        for (const row of [
          'Date. Original: Saturday. Rewrite: Saturday, 1 Nov. Can’t confirm it’s the same date',
          'Amount. Original: €40. Rewrite: €45. Changed',
          'Time. Original: 5:30. Rewrite: —. Removed',
          'Link. Original: https://example.com/r/4821. Rewrite: https://example.com/r/4812. Link goes somewhere else',
          'Email address. Original: —. Rewrite: reservas@example.com. Added',
        ]) {
          expect(screen.getByLabelText(row)).toBeOnTheScreen();
        }
        // iPhone reads each change as one line; iPad sets the versions out in columns.
        expect(screen.queryByText('€40 → €45') !== null).toBe(!isPad);
        // The column headings are left to sight: each row's label already names both versions.
        expect(
          screen.queryByText('Original', { includeHiddenElements: true }) !==
            null,
        ).toBe(isPad);
        expect(screen.getByText('Kept: 8 pm')).toBeOnTheScreen();
        // A rewrite with changed details is never applied by the plain Replace action.
        expect(
          screen.queryByLabelText('Replace your text with this rewrite'),
        ).toBeNull();
        expect(body()).toHaveTextContent(original, { exact: true });

        // Keeping the original changes nothing; applying the changes is a separate, explicit choice.
        await press('Keep your text and close this suggestion');
        expect(body()).toHaveTextContent(original, { exact: true });
        await chooseWritingTool('Rewrite the message body');
        asked[1]?.answer.resolve(rewrite);
        await press(
          'Replace your text with this rewrite, including its changed details',
        );
        expect(body()).toHaveTextContent(rewrite, { exact: true });
        await press('Undo');
        expect(body()).toHaveTextContent(original, { exact: true });
      } finally {
        platform.restore();
      }
    },
  );

  it('opens a text tool review over the whole iPad window, which Collapse returns', async () => {
    expect.hasAssertions();
    const registration = account(connected(['alex@example.invalid']));
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    const { native, asked } = scriptedDraftAssistance();
    await render(
      <ComposerLayoutContext
        value={{ size: 'regular', avoidKeyboard: true, top: 0 }}>
        <AssistanceContext value={native}>
          <App
            drafts={createDrafts(storage.native, registration)}
            registration={registration}
            expandable
          />
        </AssistanceContext>
      </ComposerLayoutContext>,
    );
    await press('New Message');
    const collapse = () => screen.queryByRole('button', { name: 'Collapse' });
    // Generate a Draft keeps the floating composer.
    await chooseWritingTool(
      'Generate a draft from a description of what to write',
    );
    await fireEvent.changeText(
      screen.getByLabelText('What to write'),
      'thank Maya',
    );
    await press('Generate a draft from this description');
    await screen.findByLabelText('Cancel writing help');
    expect(collapse()).toBeNull();
    await press('Cancel writing help');
    await fireEvent.changeText(
      screen.getByLabelText('Message body'),
      'lets meet friday',
    );

    // A text tool's progress and review take the whole window.
    await chooseWritingTool('Rewrite the message body');
    await screen.findByLabelText('Cancel writing help');
    expect(collapse()).toBeOnTheScreen();
    // Collapse returns the floating composer with the request still running.
    await press('Collapse');
    expect(collapse()).toBeNull();
    asked.at(-1)?.answer.resolve('Let us meet on Friday.');
    await screen.findByText('Let us meet on Friday.');
    // The next text tool expands again, and one on an expanded composer keeps it expanded.
    await press('Keep your text and close this suggestion');
    await chooseWritingTool('Rewrite the message body');
    expect(collapse()).toBeOnTheScreen();
    await press('Cancel writing help');
    await chooseWritingTool('Rewrite the message body');
    expect(collapse()).toBeOnTheScreen();
  });

  it.each([
    ['compact', 'bottom-sheet'],
    ['regular', 'popover'],
  ] as const)(
    'generates a draft from a prompt on %s and inserts it at the caret only after review',
    async (size, presenter) => {
      expect.hasAssertions();
      const registration = account(connected(['alex@example.invalid']));
      const storage = createSyntheticDrafts(() => 'synthetic-product-account');
      const { native, asked, cancelled } = scriptedDraftAssistance();
      await render(
        <ComposerLayoutContext value={{ size, avoidKeyboard: true, top: 0 }}>
          <AssistanceContext value={native}>
            <App
              drafts={createDrafts(storage.native, registration)}
              registration={registration}
            />
          </AssistanceContext>
        </ComposerLayoutContext>,
      );
      await press('New Message');
      const body = () => screen.getByLabelText('Message body');
      const prompt = () => screen.getByLabelText('What to write');
      const open = () =>
        chooseWritingTool(
          'Generate a draft from a description of what to write',
        );
      const shown = () => screen.queryByTestId(presenter);

      // Generate needs no Draft text, and stays unavailable until there is a prompt.
      await open();
      expect(shown()).toBeOnTheScreen();
      expect(
        screen.getByRole('header', { name: 'Generate a Draft' }),
      ).toBeOnTheScreen();
      expect(
        screen.getByRole('button', {
          name: 'Generate a draft from this description',
        }),
      ).toBeDisabled();
      await fireEvent.changeText(prompt(), '   ');
      expect(
        screen.getByRole('button', {
          name: 'Generate a draft from this description',
        }),
      ).toBeDisabled();
      // Close dismisses it without asking the model or changing the Draft.
      await fireEvent.changeText(prompt(), 'thank Maya');
      const queuedText = queuedPress('What to write', 'onChangeText');
      await press('Close Generate a Draft');
      await act(() => {
        queuedText('late input');
      });
      expect(shown()).toBeNull();
      // Native presenters keep their content mounted, but dismissal must forget the prompt.
      expect(
        screen.getByLabelText('What to write', { includeHiddenElements: true }),
      ).toHaveDisplayValue('');
      expect(asked).toHaveLength(0);
      expect(body()).toHaveTextContent('', { exact: true });
      // A system dismissal retires Generate before an already-queued Return arrives.
      await open();
      await fireEvent.changeText(prompt(), 'thank Maya');
      const queued = queuedPress('What to write', 'onSubmitEditing');
      await act(() => {
        fireEvent(shown()!, 'accessibilityEscape');
        queued();
      });
      expect(shown()).toBeNull();
      expect(
        screen.getByLabelText('What to write', { includeHiddenElements: true }),
      ).toHaveDisplayValue('');
      expect(asked).toHaveLength(0);
      // Input queued in a closed prompt cannot generate once a new one opens, nor close it.
      await open();
      await fireEvent.changeText(prompt(), 'thank Maya');
      const stale = queuedPress('What to write', 'onSubmitEditing');
      await press('Close Generate a Draft');
      await open();
      await act(() => {
        stale();
      });
      expect(shown()).toBeOnTheScreen();
      expect(asked).toHaveLength(0);
      await press('Close Generate a Draft');

      // The model reads only the trimmed prompt; the Draft stays as it is during review.
      await fireEvent.changeText(body(), 'Hi Maya,  Best, Alex');
      await fireEvent(body(), 'selectionChange', {
        nativeEvent: { selection: { start: 9, end: 9 } },
      });
      const description = 'confirm Thursday’s lease signing';
      await open();
      await fireEvent.changeText(prompt(), ` ${description} `);
      await press('Generate a draft from this description');
      expect(shown()).toBeNull();
      expect(asked[0]?.operation).toBe('rewrite');
      expect(parseJson(asked[0]!.input)).toStrictEqual({
        operation: 'generate',
        prompt: description,
      });
      await press('Cancel writing help');
      expect(cancelled).toStrictEqual([asked[0]?.request]);

      // Return in the prompt generates too; a new opening starts with an empty prompt.
      await open();
      expect(prompt()).toHaveDisplayValue('');
      await fireEvent.changeText(prompt(), description);
      await fireEvent(prompt(), 'submitEditing');
      asked[1]?.answer.resolve('I can confirm the signing on Thursday.');
      await screen.findByText('I can confirm the signing on Thursday.');
      expect(screen.getByLabelText('Generated draft')).toBeOnTheScreen();
      expect(body()).toHaveTextContent('Hi Maya,  Best, Alex', { exact: true });
      // Insert places the draft at the caret as one undoable edit.
      await press('Insert this draft at the cursor');
      expect(body()).toHaveTextContent(
        'Hi Maya, I can confirm the signing on Thursday. Best, Alex',
        { exact: true },
      );
      expect(screen.queryByLabelText('Generated draft')).toBeNull();
      await press('Undo');
      expect(body()).toHaveTextContent('Hi Maya,  Best, Alex', { exact: true });

      // Discard closes a generated draft without inserting it.
      await open();
      await fireEvent.changeText(prompt(), description);
      await press('Generate a draft from this description');
      asked[2]?.answer.resolve('Thursday works.');
      await screen.findByText('Thursday works.');
      await press('Close this draft without inserting it');
      expect(screen.queryByText('Thursday works.')).toBeNull();
      expect(body()).toHaveTextContent('Hi Maya,  Best, Alex', { exact: true });

      // A prompt beyond the model's input bound is refused before the model is asked.
      await open();
      await fireEvent.changeText(prompt(), 'a'.repeat(6000));
      await press('Generate a draft from this description');
      await screen.findByText(
        'Describe what to write in fewer words. Up to 6,000 characters can be read.',
      );
      expect(asked).toHaveLength(3);
    },
  );

  it.each([
    ['regular', 'compact'],
    ['compact', 'regular'],
  ] as const)(
    'keeps an open Generate a Draft prompt and Link Editor with their edits through a resize from %s to %s',
    async (from, to) => {
      expect.hasAssertions();
      const presenters = { compact: 'bottom-sheet', regular: 'popover' };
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
      const draft = draftsOf(drafts.getSnapshot()).find(
        (each) => each.id === id,
      );
      ok(draft);
      const lease = 'https://docs.example.invalid/lease';
      await drafts.update(
        {
          ...draft,
          body: [
            {
              kind: 'paragraph',
              spans: [{ text: 'Read ' }, { text: 'the lease', link: lease }],
            },
          ],
        },
        draft,
      );
      const { native } = scriptedDraftAssistance();
      const view = (size: 'compact' | 'regular') => (
        <ComposerLayoutContext value={{ size, avoidKeyboard: true, top: 0 }}>
          <AssistanceContext value={native}>
            <App
              drafts={drafts}
              registration={registration}
              initialDraft={id}
            />
          </AssistanceContext>
        </ComposerLayoutContext>
      );
      await render(view(from));
      const body = await screen.findByLabelText('Message body');

      await chooseWritingTool(
        'Generate a draft from a description of what to write',
      );
      await fireEvent.changeText(
        screen.getByLabelText('What to write'),
        'thank Maya',
      );
      await screen.rerender(view(to));
      expect(screen.getByTestId(presenters[to])).toBeOnTheScreen();
      expect(screen.getByLabelText('What to write')).toHaveDisplayValue(
        'thank Maya',
      );
      await press('Close Generate a Draft');
      await screen.rerender(view(from));

      await fireEvent(body, 'selectionChange', {
        nativeEvent: { selection: { start: 8, end: 8 } },
      });
      await openFormat();
      await press('Edit Link');
      await fireEvent.changeText(screen.getByLabelText('Text'), 'new lease');
      await fireEvent.changeText(screen.getByLabelText('Link'), `${lease}-v3`);
      await screen.rerender(view(to));
      expect(screen.getByTestId(presenters[to])).toBeOnTheScreen();
      expect(screen.getByLabelText('Text')).toHaveDisplayValue('new lease');
      expect(screen.getByLabelText('Link')).toHaveDisplayValue(`${lease}-v3`);
      await press('Apply');
      expect(shownSpans()).toStrictEqual([
        { text: 'Read ' },
        { text: 'new lease', underlined: true },
      ]);
      await press('Edit Link');
      expect(screen.getByLabelText('Link')).toHaveDisplayValue(`${lease}-v3`);
    },
  );

  it('offers each Writing tool in its group and applies its reviewed result like Rewrite', async () => {
    expect.hasAssertions();
    const registration = account(connected(['alex@example.invalid']));
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    const { native, asked } = scriptedDraftAssistance();
    const translation: NativeTranslation = {
      translationLanguages: () => Promise.resolve([]),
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
    await screen.findByLabelText('Writing tools');
    // The approved groups, in order, each tool with its symbol; nothing to edit yet.
    expect(writingToolGroups()).toStrictEqual([
      [
        ['Generate a Draft…', 'square.and.pencil', undefined],
        ['Rewrite', 'pencil', true],
      ],
      [
        ['Proofread', 'text.badge.checkmark', true],
        ['Break into Paragraphs', 'text.alignleft', true],
      ],
      [['Translate', 'translate', true]],
      [
        ['Expand Text', 'arrow.up.and.down.text.horizontal', true],
        ['Shorten Text', 'arrow.down.and.line.horizontal.and.arrow.up', true],
      ],
      [
        ['Make More Friendly', 'face.smiling', true],
        ['Make More Neutral', 'face.dashed', true],
      ],
    ]);
    const original = 'lets meet friday. thanks';
    const body = () => screen.getByLabelText('Message body');
    await fireEvent.changeText(body(), original);
    expect(writingTool('Proofread the message body')).toMatchObject({
      disabled: false,
    });

    // Each tool sends its own operation; the panel is titled and labelled for that tool.
    await chooseWritingTool('Proofread the message body');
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
    expect(writingTool('Make the selected text more friendly')).toBeDefined();
    await chooseWritingTool('Shorten the selected text');
    expect(parseJson(asked[1]!.input)).toStrictEqual({
      operation: 'shorten',
      authoredText: 'lets meet friday.',
    });
    asked[1]?.answer.resolve('Friday?');
    await screen.findByLabelText('Shortened version of your text');
    await press('Replace your text with this rewrite');
    expect(body()).toHaveTextContent('Friday? thanks', { exact: true });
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
    // Without assistance or translation, the composer offers no Writing tools.
    expect(screen.queryByLabelText('Writing tools')).toBeNull();

    await act(async () => {
      await enablement.setEnabled(owner, 'default', true);
    });
    await chooseWritingTool('Rewrite the message body');
    await screen.findByLabelText('Cancel writing help');
    // Turning it off cancels the request and closes its panel.
    await act(async () => {
      const off = enablement.setEnabled(owner, 'default', false);
      // Cancellation precedes both storage completion and React's hidden-panel commit.
      expect(cancelled).toStrictEqual([asked[0]?.request]);
      writingToolChoice('Rewrite the message body')();
      await off;
    });
    expect(cancelled).toStrictEqual([asked[0]?.request]);
    expect(screen.queryByLabelText('Cancel writing help')).toBeNull();
    // Turning it on again offers the action without restarting the retired request.
    await act(async () => {
      await enablement.setEnabled(owner, 'default', true);
    });
    expect(writingTool('Rewrite the message body')).toBeDefined();
    expect(screen.queryByLabelText('Cancel writing help')).toBeNull();
    expect(asked).toHaveLength(1);

    // Turning assistance off also retires an unfinished prompt and its queued input.
    await chooseWritingTool(
      'Generate a draft from a description of what to write',
    );
    await fireEvent.changeText(
      screen.getByLabelText('What to write'),
      'thank Maya',
    );
    const generate = queuedPress('What to write', 'onSubmitEditing');
    await act(async () => {
      const off = enablement.setEnabled(owner, 'default', false);
      generate();
      await off;
    });
    expect(screen.queryByLabelText('What to write')).toBeNull();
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
    expect(writingTool('Rewrite the message body')).toBeUndefined();
    const stored = draftsOf(drafts.getSnapshot()).map(({ id }) => id);
    await act(() => Promise.all(stored.map((id) => drafts.discard(id))));
    // The kept editor still answers to the Work Profile, not the Default one.
    expect(screen.getByLabelText('Message body')).toBeDefined();
    expect(writingTool('Rewrite the message body')).toBeUndefined();
  });

  // Work mailbox alex and Personal mailbox other, unless a test moves them.
  const senderProfiles = (alexProfile: string, otherProfile: string) => ({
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

  const renderWithConsent = async (
    registration: ReturnType<typeof account>,
    profiles: readonly string[],
    isPad: boolean,
  ) => {
    const drafts = createDrafts(
      createSyntheticDrafts(() => 'synthetic-product-account').native,
      registration,
    );
    const scripted = scriptedDraftAssistance();
    const translation: NativeTranslation = {
      translationLanguages: () => Promise.resolve([]),
      translate: () => Promise.reject(new Error('unused')),
      cancel: () => Promise.resolve(null),
    };
    const owner = 'synthetic-product-account';
    const enablement = createMailAssistanceEnablement({
      mailAssistance: () => Promise.resolve({ owner, profiles: [...profiles] }),
      setMailAssistance: (account, profiles) =>
        Promise.resolve({ owner: account, profiles }),
    });
    await enablement.load(owner);
    await render(
      <MailAssistanceContext value={enablement}>
        <MailAssistanceGate
          account={owner}
          assistance={scripted.native}
          translation={translation}>
          <ComposerLayoutContext
            value={{
              size: isPad ? 'regular' : 'compact',
              avoidKeyboard: true,
              top: 0,
            }}>
            <App
              drafts={drafts}
              registration={registration}
              profile="work"
            />
          </ComposerLayoutContext>
        </MailAssistanceGate>
      </MailAssistanceContext>,
    );
    await press('New Message');
    await fireEvent.changeText(
      screen.getByLabelText('Message body'),
      'lets meet friday. thanks',
    );
    return { drafts, enablement, owner, ...scripted };
  };

  it.each([false, true])(
    'applies the Profile of the sender shown after an unsaved From change and retires its request (isPad=%s)',
    async (isPad) => {
      expect.hasAssertions();
      const platform = jest.replaceProperty(
        jest.requireActual<{ ipad: boolean }>('../src/inbox-styles.ts'),
        'ipad',
        isPad,
      );
      try {
        const registration = account(senderProfiles('work', 'work'));
        const { drafts, enablement, owner, asked, cancelled } =
          await renderWithConsent(registration, ['work', 'personal'], isPad);
        // The From change stays in the editor; the stored Draft keeps sending from alex.
        await changeFrom('alex@example.invalid', 'other@example.invalid');
        expect(
          draftsOf(drafts.getSnapshot()).map(({ connection }) => connection),
        ).toStrictEqual([alex]);
        await chooseWritingTool('Rewrite the message body');
        await screen.findByLabelText('Cancel writing help');
        // The shown sender moving to Personal retires the request made for Work, even though
        // Personal permits assistance too, while the stored sender stays in Work.
        await act(async () => {
          registration.change(senderProfiles('work', 'personal'));
        });
        expect(cancelled).toStrictEqual([asked[0]?.request]);
        expect(screen.queryByLabelText('Cancel writing help')).toBeNull();
        // Assistance now answers to Personal's consent, not the stored sender's Work.
        await act(async () => {
          await enablement.setEnabled(owner, 'work', false);
        });
        expect(writingTool('Rewrite the message body')).toBeDefined();
        await act(async () => {
          await enablement.setEnabled(owner, 'work', true);
          await enablement.setEnabled(owner, 'personal', false);
        });
        expect(writingTool('Rewrite the message body')).toBeUndefined();
      } finally {
        platform.restore();
      }
    },
  );

  it.each([false, true])(
    'follows the shown sender’s Profile, saved or not, after the Draft is removed elsewhere (isPad=%s)',
    async (isPad) => {
      expect.hasAssertions();
      const platform = jest.replaceProperty(
        jest.requireActual<{ ipad: boolean }>('../src/inbox-styles.ts'),
        'ipad',
        isPad,
      );
      try {
        const registration = account(senderProfiles('work', 'work'));
        const { drafts } = await renderWithConsent(
          registration,
          ['default', 'personal'],
          isPad,
        );
        const stored = draftsOf(drafts.getSnapshot());
        expect(stored.map(({ connection }) => connection)).toStrictEqual([
          alex,
        ]);
        // An unsaved sender change, then the stored Draft is removed elsewhere.
        await changeFrom('alex@example.invalid', 'other@example.invalid');
        await act(() =>
          Promise.all(stored.map(({ id }) => drafts.discard(id))),
        );
        expect(screen.getByLabelText('Message body')).toBeDefined();
        // Moving the stored sender's mailbox grants nothing to the Work sender shown.
        await act(async () => {
          registration.change(senderProfiles('personal', 'work'));
        });
        expect(writingTool('Rewrite the message body')).toBeUndefined();
        // Moving the shown sender's mailbox applies its new Profile's consent.
        await act(async () => {
          registration.change(senderProfiles('work', 'personal'));
        });
        expect(writingTool('Rewrite the message body')).toBeDefined();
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
        expect(writingTool('Rewrite the message body')).toBeUndefined();
      } finally {
        platform.restore();
      }
    },
  );

  it('keeps assistance on the shown sender’s Profile after following a conflicting copy', async () => {
    expect.hasAssertions();
    const registration = account(senderProfiles('work', 'work'));
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    const drafts = createDrafts(storage.native, registration);
    await drafts.load();
    const id = await drafts.create({
      id: alex,
      address: 'alex@example.invalid',
    });
    ok(id);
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
    const editor = (name: string) => (
      <View testID={name}>
        <App
          drafts={drafts}
          registration={registration}
          profile="work"
          initialDraft={id}
        />
      </View>
    );
    await render(
      <MailAssistanceContext value={enablement}>
        <MailAssistanceGate
          account={owner}
          assistance={native}
          translation={translation}>
          {editor('first')}
          {editor('second')}
        </MailAssistanceGate>
      </MailAssistanceContext>,
    );
    const first = within(screen.getByTestId('first'));
    const second = within(screen.getByTestId('second'));
    const inWindow = async (
      window: ReturnType<typeof within>,
      name: string,
    ) => {
      await act(async () => {
        await fireEvent.press(window.getByRole('button', { name }));
      });
    };
    await fireEvent.changeText(first.getByLabelText('Subject'), 'First window');
    await inWindow(first, 'Close');
    await inWindow(first, 'Save Draft');
    await fireEvent.changeText(
      second.getByLabelText('Message body'),
      'lets meet friday. thanks',
    );
    // Save Draft in the stale window keeps its version as a conflicting copy, which the editor
    // follows while storage refuses the copy's save.
    storage.setLocked(true);
    await inWindow(second, 'Close');
    await inWindow(second, 'Save Draft');
    storage.setLocked(false);
    expect(
      second.getByRole('button', { name: /^Conflicting Draft\./u }),
    ).toHaveProp('accessibilityState', { selected: true });
    expect(draftsOf(drafts.getSnapshot())).toHaveLength(2);
    // An unsaved From change on the copy, then the shown sender moves to Personal while every
    // stored version still sends from Work's alex.
    await choose(
      'Send from alex@example.invalid',
      'Send from other@example.invalid',
      second,
    );
    const senders = draftsOf(drafts.getSnapshot()).map(
      ({ connection }) => connection,
    );
    expect(senders).toStrictEqual([alex, alex]);
    expect(writingTool('Rewrite the message body')).toBeUndefined();
    await act(async () => {
      registration.change(senderProfiles('work', 'personal'));
    });
    expect(writingTool('Rewrite the message body')).toBeDefined();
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
      expect(writingTool('Rewrite the message body')).toBeUndefined();
      await act(async () => {
        await enablement.setEnabled(owner, 'work', true);
      });
      await chooseWritingTool('Rewrite the message body');
      await screen.findByLabelText('Cancel writing help');

      // A queued choice belongs to the Profile that offered it.
      const openPrompt = writingToolChoice(
        'Generate a draft from a description of what to write',
      );
      // A move retires the request even when the destination Profile also permits assistance.
      await act(async () => {
        registration.change(owned('personal'));
      });
      await act(() => openPrompt());
      expect(screen.queryByLabelText('What to write')).toBeNull();
      expect(cancelled).toStrictEqual([asked[0]?.request]);
      expect(screen.queryByLabelText('Cancel writing help')).toBeNull();
      expect(asked).toHaveLength(1);
      expect(writingTool('Rewrite the message body') !== undefined).toBe(
        offered,
      );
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

      // An unfinished prompt is also retired when its Draft moves, even with target consent.
      await act(() => registration.change(owned('work')));
      await act(() => openPrompt());
      expect(screen.queryByLabelText('What to write')).toBeNull();
      await chooseWritingTool(
        'Generate a draft from a description of what to write',
      );
      await fireEvent.changeText(
        screen.getByLabelText('What to write'),
        'thank Maya',
      );
      const generate = queuedPress('What to write', 'onSubmitEditing');
      await act(() => registration.change(owned('personal')));
      await act(() => generate());
      expect(screen.queryByLabelText('What to write')).toBeNull();
      expect(asked).toHaveLength(1);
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
  folder,
  senders,
  mailboxes: providedMailboxes,
}: {
  readonly registration: ReturnType<typeof account>;
  readonly drafts: ReturnType<typeof createDrafts>;
  readonly gmail: ReturnType<typeof createSyntheticGmail>;
  readonly message: string;
  readonly folder?: string;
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
          view={folder === undefined ? {} : { mailbox: alex, folder }}
        />
        {composing === undefined ? (
          <View testID="message-reader">
            <MessageDetail
              id={message}
              mailbox={alex}
              folder={folder}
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
    await press('Insert Image');
    await screen.findByLabelText('Inline image chart.png');
    // Store the Draft with its image and reopen it, to compare later versions with that one.
    await saveDraft();
    const [before] = draftsOf(drafts.getSnapshot());
    ok(before, 'Expected a Draft with an image');
    const originalImages = imagesOf(textOf(before.body));
    expect(originalImages[0]?.state).toBe('complete');
    await act(async () => {
      await fireEvent.press(screen.getByRole('button', { name: /^Draft\./u }));
    });
    const guidance =
      'Select text without inline images to translate. Your images are unchanged.';
    // Neither a mixed selection nor an image alone starts a native request or changes the Draft.
    for (const [start, end] of [
      [0, 11],
      [5, 6],
    ] as const) {
      await select(start, end);
      await chooseWritingTool('Translate the selected text');
      await screen.findByText(guidance);
      expect(screen.queryByLabelText('Translate into')).toBeNull();
      expect(screen.getByLabelText('Message body')).toHaveTextContent(
        'Hola \uFFFCmundo',
        { exact: true },
      );
      await press('Keep the original text and close the translation');
    }
    expect(inputs).toStrictEqual([]);
    // Text entirely before and after the image still translates and keeps its reference.
    for (const [start, end] of [
      [0, 4],
      [7, 12],
    ] as const) {
      await select(start, end);
      await chooseWritingTool('Translate the selected text');
      await translateInto('English');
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
    await saveDraft();
    await app.unmount();
    storage.relaunch();
    const reopened = createDrafts(storage.native, registration);
    await reopened.load();
    const [saved] = draftsOf(reopened.getSnapshot());
    ok(saved, 'Expected the saved Draft');
    expect(imagesOf(textOf(saved.body))).toStrictEqual(originalImages);
    const [image] = imagesOf(textOf(saved.body));
    ok(image?.state === 'complete', 'Expected the complete saved inline image');
    await expect(reopened.readAsset(image)).resolves.toMatchObject({
      kind: 'ready',
    });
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
    await press('Attach File');
    await expect(
      screen.findByLabelText('plan.pdf, 4 bytes'),
    ).resolves.toBeOnTheScreen();
    storage.addFile('file:///chart.png', 'chart');
    storage.pickNext('photos', [
      { uri: 'file:///chart.png', name: 'chart.png', type: 'image/png' },
    ]);
    await press('Insert Image');
    await expect(
      screen.findByLabelText('Inline image chart.png'),
    ).resolves.toHaveProp('source', {
      uri: `data:image/png;base64,${btoa('chart')}`,
    });
    expect(screen.getByLabelText('Message body')).toHaveTextContent(
      'See ￼chart',
    );
    // Dismissing a picker adds nothing.
    await press('Attach Photo');
    expect(screen.queryByText('Not added', { exact: false })).toBeNull();

    // An import in progress can be cancelled; a cancelled file is never sent and its bytes go.
    storage.holdImports();
    storage.addFile('file:///large.mov', 'movie');
    storage.pickNext('files', [
      { uri: 'file:///large.mov', name: 'large.mov', type: 'video/quicktime' },
    ]);
    await press('Attach File');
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
    await press('Attach File');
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
    expect(screen.queryByText('DRAFT · CONFLICT')).toBeNull();

    // An import the app quits during is shown as interrupted after relaunch.
    storage.holdImports();
    storage.addFile('file:///late.txt', 'late');
    storage.pickNext('files', [
      { uri: 'file:///late.txt', name: 'late.txt', type: 'text/plain' },
    ]);
    await press('Attach File');
    await saveDraft();
    expect(draftsOf(drafts.getSnapshot())).toHaveLength(1);
    await first.unmount();
    storage.relaunch();
    const [saved] = draftsOf(drafts.getSnapshot());
    ok(saved, 'Expected the saved Draft');
    expect(saved.subject).toBe('Files, notes');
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
  });

  it('says why a file was not added, and Try Again adds it again with its progress', async () => {
    expect.hasAssertions();
    const registration = account(connected(['alex@example.invalid']));
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    const drafts = createDrafts(
      {
        ...storage.native,
        // Native code reports the fraction it has read as soon as the read begins, before the row
        // renders as importing; another import's report changes nothing.
        importDraftAsset: async (owner, id, source) => {
          DeviceEventEmitter.emit('draftImportProgress', {
            id,
            fraction: 0.64,
          });
          DeviceEventEmitter.emit('draftImportProgress', {
            id: 'another-import',
            fraction: 0.9,
          });
          return storage.native.importDraftAsset(owner, id, source);
        },
      },
      registration,
    );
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
    await press('Attach File');
    // R3: an unknown reason reads "Wasn't added", and the picked copy stays for Try Again.
    await expect(
      screen.findByLabelText('notes.txt, Wasn’t added'),
    ).resolves.toBeOnTheScreen();
    expect(storage.discardedPicks()).toStrictEqual([]);
    storage.holdImports();
    await press('Try Again to add notes.txt');
    // R2: the same file imports again, without a picker, and Send waits for it.
    await expect(
      screen.findByLabelText('notes.txt, Importing… 64%'),
    ).resolves.toBeOnTheScreen();
    expect(screen.getByLabelText('Cancel adding notes.txt')).toBeOnTheScreen();
    expect(screen.queryByLabelText('Try Again to add notes.txt')).toBeNull();
    const importing =
      '“notes.txt” is still importing. Wait for it, or remove it, to send.';
    expect(screen.getByText(importing)).toBeOnTheScreen();
    // Send's hint names the file after the missing recipient.
    expect(screen.getByRole('button', { name: 'Send' })).toHaveProp(
      'accessibilityHint',
      `Add a recipient to send. ${importing}`,
    );
    await act(async () => {
      storage.releaseImports();
    });
    await expect(
      screen.findByLabelText('notes.txt, 5 bytes'),
    ).resolves.toBeOnTheScreen();
    expect(
      screen.queryByText('is still importing', { exact: false }),
    ).toBeNull();
    expect(storage.discardedPicks()).toStrictEqual([]);
  });

  it('shows a new file’s progress reported before its row is shown', async () => {
    expect.hasAssertions();
    const registration = account(connected(['alex@example.invalid']));
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    const drafts = createDrafts(
      {
        ...storage.native,
        importDraftAsset: async (owner, id, source) => {
          DeviceEventEmitter.emit('draftImportProgress', { id, fraction: 0.5 });
          return storage.native.importDraftAsset(owner, id, source);
        },
      },
      registration,
    );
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
    storage.holdImports();
    await press('Attach File');
    await expect(
      screen.findByLabelText('notes.txt, Importing… 50%'),
    ).resolves.toBeOnTheScreen();
    await act(async () => {
      storage.releaseImports();
    });
    await expect(
      screen.findByLabelText('notes.txt, 5 bytes'),
    ).resolves.toBeOnTheScreen();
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
    await press('Insert Image');
    await screen.findByLabelText('chart.png, 5 bytes');
    await saveDraft();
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

  it('shows damaged image bytes as unavailable and removes an inline image', async () => {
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
    storage.addFile('file:///chart.png', 'chart');
    storage.pickNext('paste', [
      { uri: 'file:///chart.png', name: 'Pasted image.png', type: 'image/png' },
    ]);
    await press('Paste Image');
    await screen.findByLabelText('Inline image Pasted image.png');
    storage.addFile('file:///brief.txt', 'brief');
    storage.pickNext('files', [
      { uri: 'file:///brief.txt', name: 'brief.txt', type: 'text/plain' },
    ]);
    await press('Attach File');
    await screen.findByLabelText('brief.txt, 5 bytes');
    await saveDraft();
    await first.unmount();
    const [saved] = draftsOf(drafts.getSnapshot());
    ok(saved, 'Expected the saved Draft');
    const [image] = imagesOf(textOf(saved.body));
    ok(image, 'Expected an inline image');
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
    expect(screen.getByLabelText('Message body')).not.toHaveTextContent('￼');
    await press('Undo');
    expect(screen.getByLabelText('Message body')).toHaveTextContent('￼');
  });

  it('shows an inline image at the size chosen from its row’s menu, each choice one Undo step (#2577)', async () => {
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
    storage.addFile('file:///chart.png', 'chart');
    storage.pickNext('paste', [
      { uri: 'file:///chart.png', name: 'Pasted image.png', type: 'image/png' },
    ]);
    await press('Paste Image');
    await screen.findByLabelText('Inline image Pasted image.png');
    const row = () => screen.getByLabelText(/^Pasted image\.png, /u);
    const shown = () =>
      assetMenuOf(row()).sections.map(({ items }) =>
        items.map(({ title, subtitle, checked }) => [
          title,
          subtitle,
          checked === true,
        ]),
      );
    const choose = async (title: string) => chooseFromAssetMenu(row(), title);
    const checked = () => checkedInAssetMenu(row());
    expect(shown()).toStrictEqual([
      [
        ['Small', '320 px', false],
        ['Medium', '640 px', false],
        ['Large', '1024 px', false],
        ['Original', undefined, true],
      ],
      [['Remove Image', undefined, false]],
    ]);
    await choose('Medium');
    expect(checked()).toStrictEqual(['Medium']);
    // Choosing the current size again is not an edit, so one Undo returns to Original.
    await choose('Medium');
    await press('Undo');
    expect(checked()).toStrictEqual(['Original']);
    // VoiceOver offers each size as an action on the row.
    const { accessibilityActions } = row().props;
    const large = accessibilityActions.find(
      ({ label }: { label: string }) =>
        label === 'Show Pasted image.png at Large size',
    );
    ok(large);
    await act(async () => {
      await fireEvent(row(), 'accessibilityAction', {
        nativeEvent: { actionName: large.name },
      });
    });
    expect(checked()).toStrictEqual(['Large']);
    await saveDraft();
    const [saved] = draftsOf(drafts.getSnapshot());
    ok(saved, 'Expected the saved Draft');
    const [image] = imagesOf(textOf(saved.body));
    ok(image, 'Expected an inline image');
    expect(imageWidthOf(textOf(saved.body), image.id)).toBe(1024);
  });

  it('names an inline image’s own dimensions under Original once its preview reads them (#2729)', async () => {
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
    storage.pickNext('paste', [
      { uri: 'file:///chart.png', name: 'Pasted image.png', type: 'image/png' },
    ]);
    await press('Paste Image');
    await screen.findByLabelText('Inline image Pasted image.png');
    const original = assetMenuOf(
      screen.getByLabelText(/^Pasted image\.png, /u),
    ).sections[0]?.items.at(-1);
    expect(original).toMatchObject({
      title: 'Original',
      subtitle: '4032 × 2688',
      checked: true,
      accessibilityLabel: 'Show Pasted image.png at Original size, 4032 × 2688',
    });
  });

  it('checks no size while an image’s uses differ, resizes them together and offers no size for a quoted image (#2577)', async () => {
    expect.hasAssertions();
    const image = (id: string, name: string) =>
      ({
        text: imageCharacter,
        image: { id, name, type: 'image/png', state: 'cancelled' },
      }) as const;
    const photo = image('photo0001', 'photo.png');
    const { drafts, id } = await composeWithTemplates('compact', (draft) => ({
      ...draft,
      body: [
        {
          kind: 'paragraph',
          spans: [{ ...photo, width: 320 }, { text: ' and ' }, photo],
        },
      ],
      quoted: [
        { kind: 'paragraph', spans: [image('quoted0001', 'quoted.png')] },
      ],
    }));
    const row = () => screen.getByLabelText(/^photo\.png, /u);
    expect(checkedInAssetMenu(row())).toStrictEqual([]);
    await chooseFromAssetMenu(row(), 'Large');
    expect(checkedInAssetMenu(row())).toStrictEqual(['Large']);
    // An image only in the quoted correspondence offers no size.
    const quoted = screen.getByLabelText(/^quoted\.png, /u);
    expect(() => contextMenuAround(quoted)).toThrow('Expected a context menu');
    const sizeAction = expect.objectContaining({
      label: expect.stringMatching(/^Show quoted\.png at /u),
    });
    expect(quoted).not.toHaveProp(
      'accessibilityActions',
      expect.arrayContaining([sizeAction]),
    );
    // One Undo restores both uses, leaving nothing to undo or save.
    await openFormat();
    await press('Undo');
    expect(screen.getByRole('button', { name: 'Undo' })).toBeDisabled();
    await press('Close Format');
    expect(checkedInAssetMenu(row())).toStrictEqual([]);
    await press('Close');
    expect(screen.queryByRole('button', { name: 'Save Draft' })).toBeNull();
    const saved = draftsOf(drafts.getSnapshot()).find((each) => each.id === id);
    ok(saved, 'Expected the saved Draft');
    expect(textOf(saved.body)[0]?.spans).toStrictEqual([
      { ...photo, width: 320 },
      { text: ' and ' },
      photo,
    ]);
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

  it('keeps an attachment-only Draft after Save Draft and relaunch', async () => {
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
    await press('Attach File');
    await screen.findByLabelText('plan.pdf, 4 bytes');
    // An attachment alone is not an empty Draft, so Close asks.
    await saveDraft();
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
    // Removed elsewhere while open, the Draft keeps its file for the editor's Save Draft.
    await fireEvent.changeText(screen.getByLabelText('Subject'), 'Kept');
    await act(() => reopened.discard(saved.id));
    expect(draftsOf(reopened.getSnapshot())).toStrictEqual([]);
    await saveDraft();
    expect(draftsOf(reopened.getSnapshot())).toMatchObject([
      { subject: 'Kept', conflict: true },
    ]);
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
    await press('Insert Image');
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
    const { promise: picked, resolve: finish } =
      Promise.withResolvers<
        ReadonlyArray<{ uri: string; name: string; type: string }>
      >();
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
    await press('Attach File');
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
  it('offers no response to an IMAP message from a receive-only connection', async () => {
    expect.hasAssertions();
    await readImapPlans({});
    expect(screen.queryByRole('button', { name: 'Reply' })).toBeNull();
    expect(screen.queryByRole('button', { name: 'Forward' })).toBeNull();
  });

  it('replies to an IMAP message from a connection with SMTP', async () => {
    expect.hasAssertions();
    const drafts = await readImapPlans(imapSmtp);
    await press('Reply');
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

  it.each([
    ['TRASH', 'Move to Inbox'],
    ['SPAM', 'Not Spam'],
  ])(
    'restores mail from %s through the iPhone Reply sheet',
    async (folder, restore) => {
      expect.hasAssertions();
      const registration = account(connected(['alex@example.invalid']));
      const storage = createSyntheticDrafts(() => 'synthetic-product-account');
      const drafts = createDrafts(storage.native, registration);
      const gmail = createSyntheticGmail({ messages: 0 });
      const message = gmail.deliver({
        subject: 'Recover these plans',
        content: { text: 'Meet on Friday?' },
        headers: { 'Message-ID': '<recover@example.invalid>' },
      });
      gmail.setLabel(message, folder, true);
      gmail.setLabel(message, 'INBOX', false);
      await render(
        <ReaderApp
          drafts={drafts}
          gmail={gmail}
          message={message}
          folder={folder}
          registration={registration}
        />,
      );
      await screen.findByRole('button', { name: 'Reply' });
      await press('Reply');
      expect(screen.queryByRole('button', { name: 'Archive' })).toBeNull();
      expect(screen.queryByRole('button', { name: 'Move to Spam' })).toBeNull();
      expect(screen.queryByRole('button', { name: 'Delete' })).toBeNull();
      await press(restore);
      await waitFor(() => {
        expect(gmail.labelsOf(message)).toContain('INBOX');
        expect(gmail.labelsOf(message)).not.toContain(folder);
      });
      expect(screen.queryByRole('button', { name: 'Close' })).toBeNull();
      expect(screen.queryByLabelText('Subject')).toBeNull();
    },
  );

  it('offers the Thread actions and Gmail labels in the iPhone Reply sheet instead of More', async () => {
    expect.hasAssertions();
    const registration = account(connected(['alex@example.invalid']));
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    const drafts = createDrafts(storage.native, registration);
    const gmail = createSyntheticGmail({ messages: 0 });
    const message = gmail.deliver({
      subject: 'Sheet plans',
      content: { text: 'Meet on Friday?' },
      headers: { 'Message-ID': '<sheet@example.invalid>' },
    });
    await render(
      <ReaderApp
        drafts={drafts}
        gmail={gmail}
        message={message}
        registration={registration}
      />,
    );
    await screen.findByRole('button', { name: 'Reply' });
    // The Reply sheet offers More's other actions, so More beside it lists only Message Zoom….
    expect(moreTitles()).toStrictEqual(['Message Zoom…']);
    await press('Reply');
    expect(
      screen.getAllByRole('button', { name: 'Move to Spam' }),
    ).toHaveLength(1);
    expect(
      [
        'Reply',
        'Forward',
        'Archive',
        'Mark as Unread',
        'Move to…',
        'Labels',
        'Delete',
        'Move to Spam',
      ].map((name) => screen.getAllByRole('button', { name }).at(-1)),
    ).toHaveLength(8);
    // The provider's star is offered only by the Command Palette (#2084).
    expect(screen.queryByRole('button', { name: 'Star' })).toBeNull();
    expect(
      screen
        .getAllByRole('button', {
          name: /^(?:Move to…|Labels|Move to Spam|Delete)$/u,
        })
        .slice(-4)
        .map((button) => button.props.accessibilityLabel),
    ).toStrictEqual(['Move to…', 'Labels', 'Move to Spam', 'Delete']);
    // Choosing an action runs it and closes the sheet.
    await pressLast('Mark as Unread');
    expect(screen.queryByRole('button', { name: 'Close' })).toBeNull();
    await press('Reply');
    expect(screen.getByRole('button', { name: 'Mark as Read' })).toBeVisible();
    await press('Close');
    expect(screen.queryByRole('button', { name: 'Move to Spam' })).toBeNull();
    // Labels opens the label checkboxes alone, without the actions the sheet already offers.
    await press('Reply');
    await press('Labels');
    expect(screen.queryByRole('button', { name: 'Close' })).toBeNull();
    const labels = screen.getByText(
      'This Gmail mailbox has no labels of its own yet.',
    );
    expect(labels).toBeVisible();
    expect(screen.getByRole('header', { name: 'Labels' })).toBeVisible();
    expect(screen.queryByRole('button', { name: 'Move to Spam' })).toBeNull();
    // VoiceOver's escape gesture closes them, with no More button to press.
    await act(async () => {
      await fireEvent(labels.parent!, 'accessibilityEscape');
    });
    expect(screen.queryByRole('header', { name: 'Labels' })).toBeNull();
    // Reply closes open labels rather than opening over them, and the sheet's Folders opens the
    // Move picker in their place.
    await press('Reply');
    await press('Labels');
    await press('Reply');
    expect(screen.queryByRole('header', { name: 'Labels' })).toBeNull();
    await pressLast('Move to…');
    expect(screen.queryByRole('button', { name: 'Move to Spam' })).toBeNull();
    expect(screen.getByRole('button', { name: 'Hide Folders' })).toBeVisible();
    expect(
      within(screen.getByTestId('move-sheet')).getByText(
        'This Gmail mailbox has no labels of its own yet.',
      ),
    ).toBeVisible();
  });

  it.each([
    ['body', 'drafts'],
    ['drafts', 'body'],
  ] as const)(
    'keeps the iPhone reader toolbar when %s loads before %s (#1449)',
    async (first, last) => {
      expect.hasAssertions();
      const registration = account(connected(['alex@example.invalid']));
      const storage = createSyntheticDrafts(() => 'synthetic-product-account');
      // Drafts open only when the test releases them.
      const opened = Promise.withResolvers<undefined>();
      const drafts = createDrafts(
        {
          ...storage.native,
          openDrafts: async () => {
            await opened.promise;
            return storage.native.openDrafts();
          },
        },
        registration,
      );
      const gmail = createSyntheticGmail({ messages: 0 });
      const message = gmail.deliver({
        subject: 'Slow plans',
        content: { text: 'Meet on Saturday?' },
        headers: { 'Message-ID': '<slow@example.invalid>' },
      });
      // Gmail answers the body download only when the test answers it.
      const answered = Promise.withResolvers<undefined>();
      answerBodies(gmail, () => answered.promise);
      const prerequisites = {
        body: {
          release: answered.resolve,
          wait: () => screen.findByText('Meet on Saturday?'),
        },
        drafts: {
          release: opened.resolve,
          wait: () =>
            waitFor(() => {
              expect(drafts.getSnapshot().kind).toBe('ready');
            }),
        },
      };
      await render(
        <ReaderApp
          drafts={drafts}
          gmail={gmail}
          message={message}
          registration={registration}
        />,
      );
      await screen.findByLabelText('Loading message…');
      // Each prerequisite keeps Reply unavailable when it is the last one still loading.
      expect(screen.getByRole('button', { name: 'Reply' })).toBeDisabled();
      expect(moreTitles()).toStrictEqual(['Message Zoom…']);
      expect(screen.getByRole('button', { name: 'Archive' })).toBeEnabled();
      await act(() => {
        prerequisites[first].release(undefined);
      });
      await prerequisites[first].wait();
      expect(screen.getByRole('button', { name: 'Reply' })).toBeDisabled();
      expect(moreTitles()).toStrictEqual(['Message Zoom…']);
      await act(() => {
        prerequisites[last].release(undefined);
      });
      await waitFor(() => {
        expect(screen.getByRole('button', { name: 'Reply' })).toBeEnabled();
      });
      expect(moreTitles()).toStrictEqual(['Message Zoom…']);
    },
  );

  it('offers More in place of Reply when the iPhone reader cannot open the body (#1449)', async () => {
    expect.hasAssertions();
    const registration = account(connected(['alex@example.invalid']));
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    const drafts = createDrafts(storage.native, registration);
    const gmail = createSyntheticGmail({ messages: 0 });
    const message = gmail.deliver({
      subject: 'Lost plans',
      content: { text: 'Meet on Saturday?' },
      headers: { 'Message-ID': '<lost@example.invalid>' },
    });
    answerBodies(gmail, () =>
      Promise.reject(new Error('Gmail is unreachable')),
    );
    await render(
      <ReaderApp
        drafts={drafts}
        gmail={gmail}
        message={message}
        registration={registration}
      />,
    );
    // The Thread actions stay reachable without the Reply sheet that would hold them.
    await expect(screen.findByLabelText('More')).resolves.toBeEnabled();
    expect(screen.queryByRole('button', { name: 'Reply' })).toBeNull();
  });

  it('keeps the Reply picker on a landscape iPhone and ignores a choice after the reader closes', async () => {
    expect.hasAssertions();
    const window = Dimensions.get('window');
    Dimensions.set({ window: { ...window, width: 844, height: 390 } });
    try {
      const registration = account(connected(['alex@example.invalid']));
      const storage = createSyntheticDrafts(() => 'synthetic-product-account');
      const drafts = createDrafts(storage.native, registration);
      const gmail = createSyntheticGmail({ messages: 0 });
      const message = gmail.deliver({
        subject: 'Compact plans',
        content: { text: 'Meet on Friday?' },
        headers: {
          To: 'alex@example.invalid, Bob <bob@example.invalid>',
          'Message-ID': '<compact@example.invalid>',
        },
      });
      const app = await render(
        <ReaderApp
          drafts={drafts}
          gmail={gmail}
          message={message}
          registration={registration}
        />,
      );
      await screen.findByRole('button', { name: 'Reply' });
      expect(screen.queryByRole('button', { name: 'Reply All' })).toBeNull();
      // Organizer panels must open above this bottom toolbar in landscape too.
      await press('Reply');
      await press('Labels');
      const panel = screen.getByText(
        'This Gmail mailbox has no labels of its own yet.',
      ).parent?.parent?.parent?.parent?.parent;
      expect(panel).not.toHaveStyle({ position: 'absolute' });
      await press('Reply');
      expect(screen.getAllByRole('button', { name: 'Reply' })[0]).toHaveProp(
        'accessibilityState',
        { disabled: false, expanded: true },
      );
      await press('Close');
      expect(screen.getByRole('button', { name: 'Reply' })).toHaveProp(
        'accessibilityState',
        { disabled: false, expanded: false },
      );
      expect(screen.queryByRole('button', { name: 'Reply All' })).toBeNull();
      expect(screen.queryByRole('button', { name: 'Close' })).toBeNull();
      expect(screen.queryByLabelText('Subject')).toBeNull();
      await press('Reply');
      await press('Reply All');
      await expect(screen.findByLabelText('Subject')).resolves.toHaveProp(
        'value',
        'Re: Compact plans',
      );
      expect(draftsOf(drafts.getSnapshot())[0]).toMatchObject({
        response: { kind: 'replyAll' },
        to: [
          { name: 'Maya Chen', address: 'maya@example.invalid' },
          { name: 'Bob', address: 'bob@example.invalid' },
        ],
      });
      await press('Close');
      await press('Reply');
      const choose = queuedPress('Reply All');
      await app.unmount();
      await act(async () => {
        choose();
        await drafts.save();
      });
      expect(draftsOf(drafts.getSnapshot())).toHaveLength(1);
    } finally {
      await act(() => {
        Dimensions.set({ window });
      });
    }
  });

  it('uses a sending mailbox in the compact reader Profile and does not open after the reader closes during creation', async () => {
    expect.hasAssertions();
    const initial = connected([
      'other@example.invalid',
      'alex@example.invalid',
    ]);
    const registration = account({
      ...initial,
      mailboxes: JSON.stringify([
        { id: other, address: 'other@example.invalid', state: 'connected' },
        {
          id: alex,
          address: 'alex@example.invalid',
          state: 'connected',
          profile: 'work',
        },
        {
          id: 'imap',
          address: 'imap@example.invalid',
          provider: 'imap',
          profile: 'work',
          imap: { host: 'imap.example.invalid', port: 993, username: 'imap' },
          state: 'connected',
        },
      ]),
    });
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    const drafts = createDrafts(storage.native, registration);
    const imap = createSyntheticImap({ address: 'imap@example.invalid' });
    const message = `7.${imap.deliver('INBOX', {
      subject: 'Compact reader sender fallback',
      body: 'Read me.',
    })}.INBOX`;
    const connections = createMailboxes(
      syntheticConnections(
        {
          [alex]: createSyntheticGmail({ messages: 0 }),
          [other]: createSyntheticGmail({
            address: 'other@example.invalid',
            messages: 0,
          }),
        },
        { imap: imap.native },
      ),
      registration,
    );
    const mailboxes = {
      ...connections,
      getSnapshot: connections.getConnections,
    };
    const onCompose = jest.fn();
    try {
      const reader = await render(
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
            mailboxes={mailboxes}>
            <ProfileScope profile="work">
              <MessageDetail
                id={message}
                mailbox="imap"
                onCompose={onCompose}
              />
            </ProfileScope>
          </InboxProvider>
        </AccountContext>,
      );
      await screen.findByText('Read me.');
      await waitFor(() => {
        expect(
          screen.getByRole('button', { name: 'New Message' }),
        ).toBeEnabled();
      });
      storage.hold();
      await press('New Message');
      await waitFor(() => {
        expect(drafts.getSnapshot()).toMatchObject({
          kind: 'ready',
          save: 'saving',
        });
      });
      expect(draftsOf(drafts.getSnapshot())).toMatchObject([
        { connection: alex, from: 'alex@example.invalid' },
      ]);
      await reader.unmount();
      await act(async () => {
        storage.release();
        await drafts.save();
      });
      expect(onCompose).not.toHaveBeenCalled();
    } finally {
      storage.release();
    }
  });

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
    await expect(
      screen.findByText('Shall we meet on Friday?'),
    ).resolves.toBeOnTheScreen();
    // The compact reader's Reply opens its picker first; its Reply choice renders last.
    await press('Reply');
    await pressLast('Reply');
    await expect(screen.findByLabelText('Subject')).resolves.toHaveProp(
      'value',
      'Re: Archived plans',
    );
    expect(draftsOf(drafts.getSnapshot())[0]?.response).toMatchObject({
      kind: 'reply',
      inReplyTo: '<archived-plans@example.invalid>',
    });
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
    await press('Reply');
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
    await saveDraft();
    // Save Draft keeps the reply as a Draft; nothing was sent.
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
    await press('Reply');
    await press('Reply All');
    await screen.findByLabelText('Subject');
    const [draft] = draftsOf(drafts.getSnapshot());
    const requests = gmail.requests.length;
    const oversized = '"'.repeat(3000);
    await fireEvent.changeText(
      screen.getByLabelText('Message body'),
      oversized,
    );
    await chooseWritingTool('Suggest a reply to the quoted message');
    await screen.findByText(
      'Your reply is too long for a suggestion. Up to 6,000 characters can be read.',
    );
    expect(screen.getByLabelText('Message body')).toHaveTextContent(oversized, {
      exact: true,
    });
    expect(asked).toHaveLength(0);
    expect(gmail.requests).toHaveLength(requests);
    await press('Keep your text and close this suggestion');
    await fireEvent.changeText(screen.getByLabelText('Message body'), 'Yes');
    await chooseWritingTool('Suggest a reply to the quoted message');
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
    await chooseWritingTool('Suggest a reply to the quoted message');
    asked[1]?.answer.resolve('Ready for the old recipients.');
    await screen.findByText('Ready for the old recipients.');
    const apply = queuedPress('Replace your reply with this suggestion');
    const removeBob = queuedPress('To: Bob <bob@example.invalid>');
    await openFormat();
    const undo = queuedPress('Undo');
    await act(() => {
      removeBob();
      undo();
      apply();
    });
    await closeFormat();
    expect(screen.queryByText('Ready for the old recipients.')).toBeNull();
    expect(screen.getByLabelText('Message body')).toHaveTextContent('Yes', {
      exact: true,
    });

    // A pending request is also cancelled on recipient editing; its late result stays hidden.
    await chooseWritingTool('Suggest a reply to the quoted message');
    await press('To: Bob <bob@example.invalid>');
    asked[2]?.answer.resolve('Late for the old recipients.');
    await act(async () => {
      await asked[2]?.answer.promise;
    });
    expect(screen.queryByLabelText('Suggested reply')).toBeNull();
    expect(screen.queryByText('Late for the old recipients.')).toBeNull();
    expect(cancelled).toStrictEqual([asked[2]?.request]);
    await press('Undo');

    // Saving the Draft while a suggestion is pending cancels it.
    await chooseWritingTool('Suggest a reply to the quoted message');
    await screen.findByLabelText('Cancel writing help');
    await saveDraft();
    await waitFor(() => {
      expect(cancelled).toStrictEqual([asked[2]?.request, asked[3]?.request]);
    });
    // Recipients, sender, quoted text and threading are unchanged, and nothing was sent.
    expect(draftsOf(drafts.getSnapshot())[0]).toMatchObject({
      from: draft?.from,
      to: draft?.to,
      cc: draft?.cc,
      bcc: draft?.bcc,
      quoted: draft?.quoted,
      response: draft?.response,
      body: [{ kind: 'paragraph', spans: [{ text: 'Yes' }] }],
    });
    // Back in the reader the mailbox refreshes, but nothing is sent.
    expect(
      gmail.requests.filter(({ path }) => path.includes('send')),
    ).toStrictEqual([]);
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
    await press('Reply');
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
    await chooseWritingTool('Suggest a reply to the quoted message');
    await expect(screen.findByText(refusal)).resolves.toBeOnTheScreen();
    expect(announce.mock.calls).toStrictEqual([[refusal]]);
    expect(screen.queryByLabelText('Try Again to get writing help')).toBeNull();
    expect(asked).toHaveLength(0);
  });

  it('names a forwarded file that couldn’t be downloaded, and Try Again downloads it again', async () => {
    expect.hasAssertions();
    const registration = account(connected(['alex@example.invalid']));
    const storage = createSyntheticDrafts(() => 'synthetic-product-account');
    const gmail = createSyntheticGmail({ messages: 0 });
    const message = gmail.deliver({
      subject: 'Invoice',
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
    // The Downloaded Attachment is gone until Try Again downloads it again.
    let available = false;
    const drafts = createDrafts(
      {
        ...storage.native,
        importDraftAsset: async (owner, id, source) => {
          // oxlint-disable-next-line vitest/no-conditional-in-test -- Only received sources read a download.
          if (source.kind === 'received' && available) {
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
    await press('Reply');
    await press('Forward');
    // R1: the reason is named, with Try Again.
    await expect(
      screen.findByLabelText('invoice.pdf, Couldn’t be downloaded'),
    ).resolves.toBeOnTheScreen();
    available = true;
    await press('Try Again to add invoice.pdf');
    await expect(
      screen.findByLabelText('invoice.pdf, 12 bytes'),
    ).resolves.toBeOnTheScreen();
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
    const saveHeld = Promise.withResolvers<undefined>();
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
    await press('Reply');
    await press('Forward');
    await expect(screen.findByLabelText('Subject')).resolves.toHaveProp(
      'value',
      'Fwd: Notes',
    );
    expect(screen.getByLabelText('notes.txt, Importing…')).toBeOnTheScreen();
    expect(
      screen.getByText(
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
    const served = Promise.withResolvers<undefined>();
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
    await press('Reply');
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
      await press('Reply');
      await press('Forward');
      const failure = await screen.findByText(
        'The reply or forward didn’t open. Choose Reply or Forward again.',
      );
      expect(isScrollable(failure)).toBe(true);
      expect(screen.getByRole('alert')).toBeVisible();
      await press('Reply');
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
    // The compact reader's Reply opens its picker, where every response is a choice.
    await press('Reply');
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
