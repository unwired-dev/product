// Finding, ordering and offering Command Palette commands: contextual actions first, then
// app-wide actions, then destinations, in a fixed order that typing only narrows. The registry
// holds what the mounted screens offer now; a palette snapshots it when opening and rechecks it
// before running, so a command never acts on a message other than the one it was opened for.
import type { Translate } from '@private-email/localization';

import * as Arr from 'effect/Array';
import * as Effect from 'effect/Effect';
import * as Option from 'effect/Option';
import * as Order from 'effect/Order';
import * as Schema from 'effect/Schema';
import * as Semaphore from 'effect/Semaphore';

import type { allInboxes, Favorite } from './mailbox-views.ts';
import type { ResponseKind } from './responses.ts';

import { rejectionDiagnostic, runLogged } from './diagnostics.ts';
import { allMail } from './gmail-actions.ts';
import { favoriteRow, pinsMailbox, unifiedRoles } from './mailbox-views.ts';
import { createSubscribable } from './subscribable.ts';

export type CommandSection = 'draft' | 'selection' | 'app' | 'navigation';

// Every command the palette can list, in the fixed order within each section.
const commandOrder = [
  'send',
  'attach',
  'copies',
  'discard',
  'reply',
  'replyAll',
  'forward',
  'archive',
  'restore',
  'trash',
  'move',
  'pin',
  'unpin',
  'star',
  'unstar',
  'read',
  'unread',
  'spam',
  'zoomIn',
  'zoomOut',
  'actualSize',
  'compose',
  'search',
  'favorites',
  'inbox',
  'pinsMailbox',
  'sentMailbox',
  'archiveMailbox',
  'allMailMailbox',
  'spamMailbox',
  'trashMailbox',
  'account',
] as const;

export type CommandId = (typeof commandOrder)[number];

export interface SearchableCommand {
  readonly title: string;
  // Common synonyms, space separated, that also match the command.
  readonly keywords?: string | undefined;
}

// The message a contextual command acts on. The palette fixes it when opening; a command that
// later names another message never runs in its place.
export interface CommandTarget {
  readonly id: string;
  readonly subject: string;
}

// A destination a command needs first, such as the folder a message moves to.
export interface CommandChoice extends SearchableCommand {
  readonly id: string;
  // The SF Symbol shown beside the title; a folder unless the choice says otherwise.
  readonly icon?: string | undefined;
  // Why the choice cannot be taken, such as the message's current folder.
  readonly disabled?: string | undefined;
  readonly run: () => void;
}

export interface Command extends SearchableCommand {
  readonly id: CommandId;
  readonly section: CommandSection;
  // The SF Symbol shown beside the title.
  readonly icon: string;
  readonly target?: CommandTarget | undefined;
  // Why the command cannot run now; it stays listed.
  readonly disabled?: string | undefined;
  readonly run?: (() => void | Promise<void>) | undefined;
  // The choices the command needs first, with what choosing one does.
  readonly choices?: readonly CommandChoice[] | undefined;
  readonly choosing?: string | undefined;
  // What the input's chip says while choosing, when the title's ellipsis would not fit.
  readonly chip?: string | undefined;
  // Shown in the destructive color, as Discard Draft is.
  readonly destructive?: boolean | undefined;
}

const sectionOrder: Record<CommandSection, number> = {
  draft: 0,
  selection: 1,
  app: 2,
  navigation: 3,
};

const byPlace = Order.combine(
  Order.mapInput(
    Order.Number,
    (command: Command) => sectionOrder[command.section],
  ),
  Order.mapInput(Order.Number, (command: Command) =>
    commandOrder.indexOf(command.id),
  ),
);

/**
 * Orders commands for an empty query: contextual actions, then app actions,
 * then destinations, each in the palette's fixed order.
 *
 * @param {readonly Command[]} commands - The commands as their owners offered
 *   them.
 * @returns {Command[]} The same commands, grouped by section and ordered.
 */
export const orderCommands = (commands: readonly Command[]) =>
  Arr.sort(commands, byPlace);

const words = (text: string) =>
  text
    .normalize('NFD')
    .replaceAll(/\p{M}/gu, '')
    .toLowerCase()
    .split(/[^\p{L}\p{N}]+/u)
    .filter((word) => word !== '');

// Each query word starts one word of the command's name or synonyms and continues as a
// subsequence of it, so "arch" finds Archive but not Search.
const subsequence = (query: string, word: string) => {
  const [first] = query;
  if (first === undefined || !word.startsWith(first)) {
    return false;
  }
  let at = 0;
  for (const character of word) {
    if (character === query[at]) {
      at += 1;
    }
  }
  return at === query.length;
};

/**
 * Narrows commands or choices to those matching a query, keeping their order.
 *
 * @param {string} query - What the person typed; blank keeps every command.
 * @param {readonly C[]} commands - The commands in their listed order.
 * @returns {C[]} The commands whose name or synonyms match every query word.
 */
export const matchCommands = <C extends SearchableCommand>(
  query: string,
  commands: readonly C[],
) => {
  const typed = words(query);
  if (typed.length === 0) {
    return [...commands];
  }
  return commands.filter((command) => {
    const names = words(`${command.title} ${command.keywords ?? ''}`);
    return typed.every((word) => names.some((name) => subsequence(word, name)));
  });
};

/**
 * Keeps one command per id: the one that can run over a disabled placeholder,
 * the latest otherwise.
 *
 * @param {readonly Command[]} commands - The commands every owner offers, in
 *   order.
 * @returns {Command[]} One command per id.
 */
export const mergeCommands = (commands: readonly Command[]) => {
  const byId = new Map<CommandId, Command>();
  for (const command of commands) {
    const known = byId.get(command.id);
    if (
      known === undefined ||
      known.disabled !== undefined ||
      command.disabled === undefined
    ) {
      byId.set(command.id, command);
    }
  }
  return [...byId.values()];
};

/**
 * Finds a snapshotted command as its owner offers it now, when it still names
 * the same message and can run.
 *
 * @param {readonly Command[]} live - What the mounted screens offer now.
 * @param {Command} opened - The command as the palette listed it.
 * @returns {Command | undefined} The live command, or undefined once its
 *   message left.
 */
export const offeredCommand = (live: readonly Command[], opened: Command) => {
  const found = mergeCommands(live).find(({ id }) => id === opened.id);
  return found !== undefined &&
    found.target?.id === opened.target?.id &&
    found.disabled === undefined
    ? found
    : undefined;
};

// Each registry's command waiting to be offered.
const waiting = new WeakMap<object, () => void>();

/**
 * Runs a command once the mounted screens offer it, enabled, for one message,
 * as a notification's Reply waits for its message's reader. A later wait on the
 * same registry replaces this one, and waiting ends after a minute.
 *
 * @param {object} registry - The window's command registry.
 * @param {CommandId} id - The command.
 * @param {string} target - The message, as `commandTarget` names it.
 * @param {Function} current - Whether the originating owner still admits the
 *   command.
 */
export const runWhenOffered = (
  registry: Pick<CommandRegistry, 'subscribe' | 'getSnapshot'>,
  {
    id,
    target,
    current = () => true,
  }: Readonly<{
    id: CommandId;
    target: string;
    current?: () => boolean;
  }>,
) => {
  waiting.get(registry)?.();
  let unsubscribe: (() => void) | undefined = undefined;
  let timer: ReturnType<typeof setTimeout> | undefined = undefined;
  const stop = () => {
    clearTimeout(timer);
    unsubscribe?.();
  };
  const attempt = () => {
    if (!current()) {
      stop();
      return;
    }
    const offered = mergeCommands(registry.getSnapshot()).find(
      (command) =>
        command.id === id &&
        command.target?.id === target &&
        command.disabled === undefined,
    );
    if (offered?.run !== undefined) {
      stop();
      void offered.run();
    }
  };
  unsubscribe = registry.subscribe(attempt);
  timer = setTimeout(stop, 60_000);
  waiting.set(registry, stop);
  attempt();
};

/**
 * The commands the mounted screens can run now, by the component that owns each
 * set; a store for the host's palette.
 *
 * @returns {object} The registry's subscription, snapshot and registration.
 */
export const createCommandRegistry = () => {
  const owners = new Map<symbol, readonly Command[]>();
  const snapshot = createSubscribable<readonly Command[]>([]);
  const notify = () => {
    snapshot.set([...owners.values()].flat());
  };
  return {
    subscribe: snapshot.subscribe,
    getSnapshot: snapshot.getSnapshot,
    register: (owner: symbol, commands: readonly Command[]) => {
      owners.set(owner, commands);
      notify();
      return () => {
        owners.delete(owner);
        notify();
      };
    },
  };
};

export type CommandRegistry = ReturnType<typeof createCommandRegistry>;

// Gmail message IDs are unique only within their mailbox.
export const commandTarget = (
  mailbox: string | undefined,
  message: Readonly<{ id: string; subject: string }>,
): CommandTarget => ({
  id: `${mailbox}\n${message.id}`,
  subject: message.subject,
});

const icons: Record<CommandId, string> = {
  send: 'paperplane',
  attach: 'paperclip',
  copies: 'person.2',
  discard: 'trash',
  reply: 'arrowshape.turn.up.left',
  replyAll: 'arrowshape.turn.up.left.2',
  forward: 'arrowshape.turn.up.right',
  archive: 'archivebox',
  restore: 'tray.and.arrow.down',
  trash: 'trash',
  move: 'folder',
  pin: 'pin',
  unpin: 'pin.slash',
  star: 'star',
  unstar: 'star.slash',
  read: 'envelope.open',
  unread: 'envelope.badge',
  spam: 'xmark.bin',
  zoomIn: 'plus.magnifyingglass',
  zoomOut: 'minus.magnifyingglass',
  actualSize: '1.magnifyingglass',
  compose: 'square.and.pencil',
  search: 'magnifyingglass',
  favorites: 'pencil',
  inbox: 'tray',
  pinsMailbox: 'pin',
  sentMailbox: 'paperplane',
  archiveMailbox: 'archivebox',
  allMailMailbox: 'tray.2',
  spamMailbox: 'xmark.bin',
  trashMailbox: 'trash',
  account: 'gearshape',
};

const command = (
  t: Translate,
  details: Omit<Command, 'icon' | 'keywords'>,
): Command => ({
  ...details,
  icon: icons[details.id],
  keywords: t(`commands.keywords.${details.id}`),
});

/**
 * The contextual commands that stay listed, disabled with a reason, until a
 * message offers them.
 *
 * @param {Translate} t - The current translation.
 * @param {object} placeholder - The message they name, if the reader shows one,
 *   and the reason.
 * @returns {readonly Command[]} Reply, Forward, Archive and Move to…, disabled.
 */
export const expectedCommands = (
  t: Translate,
  placeholder: Readonly<{
    target?: CommandTarget | undefined;
    disabled: string;
  }>,
): readonly Command[] =>
  (
    [
      ['reply', 'message.reply'],
      ['forward', 'message.forward'],
      ['archive', 'gmailActions.label.archive'],
      ['move', 'commands.move'],
    ] as const
  ).map(([id, title]) =>
    command(t, { id, section: 'selection', title: t(title), ...placeholder }),
  );

/**
 * Reply, Reply All and Forward for the open message.
 *
 * @param {Translate} t - The current translation.
 * @param {CommandTarget} target - The open message.
 * @param {object} reader - The reader's response handler, and whether it is
 *   already starting a response; the commands are disabled then, as its buttons
 *   are.
 * @returns {readonly Command[]} The response commands.
 */
export const responseCommands = (
  t: Translate,
  target: CommandTarget,
  reader: Readonly<{
    start: (kind: ResponseKind) => Promise<void>;
    starting: boolean;
  }>,
): readonly Command[] =>
  (
    [
      ['reply', 'message.reply'],
      ['replyAll', 'message.replyAll'],
      ['forward', 'message.forward'],
    ] as const
  ).map(([kind, title]) =>
    command(t, {
      id: kind,
      section: 'selection',
      title: t(title),
      target,
      disabled: reader.starting ? t('commands.starting') : undefined,
      run: () => reader.start(kind),
    }),
  );

/**
 * The provider actions the reader's toolbar offers, as commands, plus Move to…,
 * which chooses its destination inside the palette before anything moves.
 *
 * @param {Translate} t - The current translation.
 * @param {object} toolbar - The open message; the toolbar's actions, as
 *   `quickActions` or `imapQuickActions` list them, with its handler for one of
 *   them; and the folders or labels the message can move to, none of which
 *   leaves Move to… out.
 * @returns {readonly Command[]} The organizing commands.
 */
export const organizeCommands = <A>(
  t: Translate,
  toolbar: Readonly<{
    target: CommandTarget;
    actions: ReadonlyArray<
      Readonly<{ name: CommandId; label: string; action: A }>
    >;
    act: (action: A) => void;
    destinations: readonly CommandChoice[];
  }>,
): readonly Command[] => [
  ...toolbar.actions.map(({ name, label, action }) =>
    command(t, {
      id: name,
      section: 'selection',
      title: label,
      target: toolbar.target,
      run: () => {
        toolbar.act(action);
      },
    }),
  ),
  ...(toolbar.destinations.length === 0
    ? []
    : [
        command(t, {
          id: 'move',
          section: 'selection',
          title: t('commands.move'),
          target: toolbar.target,
          choosing: t('commands.moveOne'),
          chip: t('commands.moveChip'),
          choices: toolbar.destinations,
        }),
      ]),
];

/**
 * Zoom In, Zoom Out and Actual Size for the open formatted message, as View
 * offers them.
 *
 * @param {Translate} t - The current translation.
 * @param {CommandTarget} target - The open message.
 * @param {Function} zoom - Zooms that message one Message zoom level in or out,
 *   or back to 100%.
 * @returns {readonly Command[]} The three zoom commands.
 */
export const zoomCommands = (
  t: Translate,
  target: CommandTarget,
  zoom: (direction: 'in' | 'out' | 'actual') => void,
): readonly Command[] =>
  (
    [
      ['zoomIn', 'in'],
      ['zoomOut', 'out'],
      ['actualSize', 'actual'],
    ] as const
  ).map(([id, direction]) =>
    command(t, {
      id,
      section: 'selection',
      title: t(`reading.${id}`),
      target,
      run: () => {
        zoom(direction);
      },
    }),
  );

/**
 * The Inbox's app-wide and navigation commands, each offered while its control
 * is.
 *
 * @param {Translate} t - The current translation.
 * @param {object} handlers - What each command does, or undefined while it is
 *   unavailable: focusing the search field, leaving to the Inbox, and opening
 *   the Account.
 * @returns {readonly Command[]} The commands the Inbox offers now.
 */
export const inboxCommands = (
  t: Translate,
  handlers: Readonly<{
    search?: (() => void | Promise<void>) | undefined;
    inbox?: (() => void | Promise<void>) | undefined;
    account?: (() => void) | undefined;
  }>,
): readonly Command[] => [
  ...(handlers.search === undefined
    ? []
    : [
        command(t, {
          id: 'search',
          section: 'app',
          title: t('commands.search'),
          run: handlers.search,
        }),
      ]),
  ...(handlers.inbox === undefined
    ? []
    : [
        command(t, {
          id: 'inbox',
          section: 'navigation',
          title: t('commands.inbox'),
          run: handlers.inbox,
        }),
      ]),
  ...(handlers.account === undefined
    ? []
    : [
        command(t, {
          id: 'account',
          section: 'navigation',
          title: t('inbox.account'),
          run: handlers.account,
        }),
      ]),
];

// The Favorites rows Go To offers, in their order: Pins and the Unified Mailboxes.
type GoToMailbox = Exclude<Favorite, typeof allInboxes>;
const goToMailboxes: readonly GoToMailbox[] = [pinsMailbox, ...unifiedRoles];

const mailboxCommands = {
  [pinsMailbox]: 'pinsMailbox',
  SENT: 'sentMailbox',
  ARCHIVE: 'archiveMailbox',
  [allMail]: 'allMailMailbox',
  SPAM: 'spamMailbox',
  TRASH: 'trashMailbox',
} as const satisfies Record<GoToMailbox, CommandId>;

/**
 * The sidebar's commands: Edit Favorites, and going to Pins and each Unified
 * Mailbox, which stay reachable here when Favorites hides them.
 *
 * @param {Translate} t - The current translation.
 * @param {object} handlers - What editing Favorites and opening Pins or a
 *   Unified Mailbox do.
 * @returns {readonly Command[]} The sidebar's commands.
 */
export const sidebarCommands = (
  t: Translate,
  handlers: Readonly<{
    favorites?: (() => void) | undefined;
    unified?: ((row: GoToMailbox) => void | Promise<void>) | undefined;
  }>,
): readonly Command[] => [
  ...(handlers.favorites === undefined
    ? []
    : [
        command(t, {
          id: 'favorites',
          section: 'app',
          title: t('commands.favorites'),
          run: handlers.favorites,
        }),
      ]),
  ...(handlers.unified === undefined
    ? []
    : goToMailboxes.map((row) =>
        command(t, {
          id: mailboxCommands[row],
          section: 'navigation',
          title: favoriteRow(t, row).title,
          run: () => handlers.unified?.(row),
        }),
      )),
];

/**
 * New Message, while a mailbox can send.
 *
 * @param {Translate} t - The current translation.
 * @param {Function} run - What starting a new message does.
 * @returns {Command} The compose command.
 */
export const composeCommand = (t: Translate, run: () => void): Command =>
  command(t, {
    id: 'compose',
    section: 'app',
    title: t('drafts.newMessage'),
    run,
  });

/**
 * The open Draft's commands, each offered while its control is.
 *
 * @param {Translate} t - The current translation.
 * @param {CommandTarget} target - The Draft they act on, named over them.
 * @param {object} handlers - What each command does, or undefined while it is
 *   unavailable: sending, attaching files, showing Cc and Bcc, and discarding.
 * @returns {readonly Command[]} The commands the Draft offers now.
 */
export const draftCommands = (
  t: Translate,
  target: CommandTarget,
  handlers: Readonly<{
    send?: (() => void) | undefined;
    attach?: (() => void) | undefined;
    copies?: (() => void) | undefined;
    discard?: (() => void) | undefined;
  }>,
): readonly Command[] =>
  (
    [
      { id: 'send', title: t('drafts.send'), run: handlers.send },
      { id: 'attach', title: t('commands.attach'), run: handlers.attach },
      { id: 'copies', title: t('commands.copies'), run: handlers.copies },
      {
        id: 'discard',
        title: t('drafts.discardDraft'),
        run: handlers.discard,
        destructive: true,
      },
    ] as const
  ).flatMap(({ run, ...details }) =>
    run === undefined
      ? []
      : [command(t, { ...details, section: 'draft', target, run })],
  );

/**
 * The heading over a section of listed commands.
 *
 * @param {Translate} t - The current translation.
 * @param {CommandSection} section - The section.
 * @param {string | undefined} subject - The open message's subject, named over
 *   its commands.
 * @returns {string} The heading.
 */
export const sectionTitle = (
  t: Translate,
  section: CommandSection,
  subject: string | undefined,
) => {
  if (section === 'draft') {
    return subject === undefined || subject === ''
      ? t('commands.draft')
      : t('commands.draftWith', { subject });
  }
  if (section === 'selection') {
    return subject === undefined
      ? t('commands.selection')
      : t('commands.selectionWith', { subject });
  }
  return t(section === 'app' ? 'commands.app' : 'commands.navigation');
};

// Small device-local interface preferences the native host keeps, such as a hint already shown.
export interface NativePreferences {
  // Resolves `{ value }`: the saved text, or null.
  readonly preference: (key: string) => Promise<unknown>;
  readonly setPreference: (key: string, value: string) => Promise<unknown>;
}

const hintKey = 'command-palette-hint';
const decodeSaved = Schema.decodeUnknownOption(
  Schema.Struct({ value: Schema.NullOr(Schema.String) }),
);

class PreferenceFailure extends Schema.TaggedError<
  PreferenceFailure,
  { readonly brand: unique symbol }
>()('PreferenceFailure', { cause: Schema.Defect() }) {}

const call = (request: () => Promise<unknown>) =>
  Effect.tryPromise({
    try: request,
    catch: (cause) => new PreferenceFailure({ cause }),
  });

const logFailure =
  (message: string) =>
  ({ cause }: Readonly<{ cause: unknown }>) =>
    Effect.logError(message, rejectionDiagnostic(cause));

// A saved preference's text, or undefined when none is saved; an unreadable or malformed one
// reads as none.
export const savedPreference = (native: NativePreferences, key: string) =>
  call(() => native.preference(key)).pipe(
    Effect.map((reply) =>
      Option.getOrUndefined(
        Option.flatMapNullishOr(decodeSaved(reply), ({ value }) => value),
      ),
    ),
    Effect.catchTag('PreferenceFailure', (failure) =>
      logFailure('A preference could not be read:')(failure).pipe(
        Effect.as(undefined),
      ),
    ),
  );

export const savePreference = (
  native: NativePreferences,
  key: string,
  value: string,
) =>
  call(() => native.setPreference(key, value)).pipe(
    Effect.asVoid,
    Effect.catchTag(
      'PreferenceFailure',
      logFailure('A preference could not be saved:'),
    ),
  );

/**
 * The one-time hint that explains the iPhone gesture: due once loaded, until
 * dismissed or the palette first opens. A store for the host.
 *
 * @param {NativePreferences} native - The device's saved preferences.
 * @returns {object} Whether the hint is due, its loading and its dismissal.
 */
export const createPaletteHint = (native: NativePreferences) => {
  const operations = Semaphore.makeUnsafe(1);
  const due = createSubscribable(false);
  const publish = (next: boolean) => {
    if (next !== due.getSnapshot()) {
      due.set(next);
    }
  };
  return {
    getSnapshot: due.getSnapshot,
    subscribe: due.subscribe,
    // Due until the saved preference says it was seen. An unreadable or malformed preference
    // keeps it hidden.
    load: () =>
      runLogged(
        operations
          .withPermit(
            call(() => native.preference(hintKey)).pipe(
              Effect.map((reply) =>
                Option.match(decodeSaved(reply), {
                  onNone: () => false,
                  onSome: ({ value }) => value === null,
                }),
              ),
              Effect.catchTag('PreferenceFailure', (failure) =>
                logFailure(
                  'Command Palette hint preference could not be read:',
                )(failure).pipe(Effect.as(false)),
              ),
              Effect.tap((next) =>
                Effect.sync(() => {
                  publish(next);
                }),
              ),
            ),
          )
          .pipe(Effect.asVoid),
      ),
    dismiss: () =>
      runLogged(
        operations
          .withPermit(
            Effect.gen(function* () {
              if (!due.getSnapshot()) {
                return;
              }
              publish(false);
              yield* call(() => native.setPreference(hintKey, 'seen'));
            }),
          )
          .pipe(
            Effect.asVoid,
            Effect.catchTag(
              'PreferenceFailure',
              logFailure('Command Palette hint preference could not be saved:'),
            ),
          ),
      ),
  };
};

export type PaletteHintStore = ReturnType<typeof createPaletteHint>;
