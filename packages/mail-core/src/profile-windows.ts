import type { Translate } from '@private-email/localization';

import * as Effect from 'effect/Effect';
import * as Option from 'effect/Option';
import * as Schema from 'effect/Schema';
import * as Semaphore from 'effect/Semaphore';

import type { NativePreferences } from './commands.ts';
import type { MenuSection } from './context-menu.ts';
import type { BrowsableMailbox } from './mailbox-views.ts';
import type {
  MailboxConnection,
  MailProfile,
  ProfileStyle,
} from './registration-snapshot.ts';
import type { ProfileFailure } from './registration.ts';

import { savedPreference, savePreference } from './commands.ts';
import { runLogged } from './diagnostics.ts';
import {
  malformed,
  native as stored,
  ownerMismatch,
  report,
} from './draft-native.ts';
import { inboxFolder } from './imap-inbox.ts';
import {
  folderUnlisted,
  historyMailbox,
  mailboxSidebar,
  profileMailboxes,
  unifiedRoles,
} from './mailbox-views.ts';
import { readingProfile } from './mailboxes.ts';
import {
  defaultProfile,
  ProfileColorSchema,
  ProfileIconSchema,
} from './registration-snapshot.ts';

// A window's Mail Profile: a targeted deep link's, then the Profile the window restores, then the
// device's Startup Profile, then the Default Profile. A restored or Startup Profile this device no
// longer lists is skipped, and is kept for when it is listed again; a link is never skipped.
export const windowProfile = ({
  link,
  restored,
  startup,
  profiles,
}: Readonly<{
  link?: unknown;
  restored?: string | undefined;
  startup?: string | undefined;
  profiles: readonly MailProfile[];
}>) => {
  if (link !== undefined) {
    return readingProfile(link);
  }
  const listed = (profile: string | undefined): profile is string =>
    profile === defaultProfile || profiles.some(({ id }) => id === profile);
  if (listed(restored)) {
    return restored;
  }
  return listed(startup) ? startup : defaultProfile;
};

// The name the Profile Switcher and Profile Menu show; the Default Profile is the Primary Profile.
export const profileName = (
  t: Translate,
  profile: string,
  profiles: readonly MailProfile[],
) =>
  profile === defaultProfile
    ? t('profiles.primary')
    : (profiles.find(({ id }) => id === profile)?.name ?? '');

// A Mail Profile's Color and Icon; the Default Profile has no record, so it keeps neither.
export const profileStyle = (
  profiles: readonly MailProfile[],
  profile: string,
): ProfileStyle => profiles.find(({ id }) => id === profile) ?? {};

// The letter a Mail Profile's monogram shows without an Icon.
export const profileLetter = (name: string) =>
  [...name][0]?.toLocaleUpperCase() ?? '';

// The Colors and Icons a Mail Profile can choose, in menu order. A Profile without a Color shows
// Graphite, and one without an Icon shows its name's first letter.
export const profileColors = ProfileColorSchema.literals;
export const profileIcons = ProfileIconSchema.literals;

// The SF Symbol each Icon shows.
export const profileIconSymbol = {
  person: 'person.fill',
  people: 'person.2',
  laptop: 'laptopcomputer',
  book: 'text.book.closed',
  airplane: 'airplane',
  cart: 'cart',
  paintbrush: 'paintbrush',
  star: 'star',
} satisfies Record<(typeof profileIcons)[number], string>;

type Listed = Parameters<typeof mailboxSidebar>[0]['mailboxes'][number] &
  Readonly<{ profile: string }>;

// A Mail Profile's connections by provider, or that it has none.
export const profileConnections = (
  t: Translate,
  connections: readonly MailboxConnection[],
  profile: string,
) => {
  const owned = profileMailboxes(connections, profile);
  return owned.length === 0
    ? t('profiles.noMailboxes')
    : owned
        .map(({ provider }) => t(`mailProviders.${provider}`))
        .reduce((names, provider) =>
          t('profiles.connections', { connections: names, provider }),
        );
};

// The question asked before removing a Mail Profile, naming the mailboxes removed with it.
export const profileRemoval = (
  t: Translate,
  name: string,
  owned: readonly MailboxConnection[],
) => {
  const [only] = owned;
  if (only === undefined) {
    return {
      title: t('profiles.removeQuestion', { name }),
      message: t('profiles.removeEmpty', { name }),
    };
  }
  return {
    title: t('profiles.removeQuestionMailboxes', { name }),
    message: t('profiles.removeMailboxes', {
      count: owned.length,
      addresses: owned.map(({ address }) => address).join(', '),
      provider:
        only.provider === 'imap'
          ? t('profiles.mailServer')
          : t(`mailProviders.${only.provider}`),
    }),
  };
};

// Why a Mail Profile change did not complete.
export const profileRefusalText = (
  t: Translate,
  change: 'new' | 'rename' | 'restyle' | 'move' | 'remove',
  failure: ProfileFailure,
) => {
  if (failure === 'upgrade-required') {
    return {
      title: t('profiles.upgradeTitle'),
      message: t(
        change === 'new' ? 'profiles.upgradeMessage' : 'profiles.upgradeRetry',
      ),
    };
  }
  const title = t(`profiles.${change}Title`);
  if (failure === 'offline') {
    return { title, message: t('profiles.offline') };
  }
  return {
    title,
    message: t(
      failure === 'failed' ? `profiles.${change}Failed` : 'profiles.changed',
    ),
  };
};

// The Profile Menu: every Mail Profile with its connections and unread mail, the window's own
// checked, then New Mail Profile… and Manage Mail Profiles…. Choosing a Profile switches only the
// window that asked.
export const profileMenu = (
  t: Translate,
  {
    profiles,
    connections,
    mailboxes,
    current,
    onSwitch,
    onCreate,
    onManage,
    fills,
  }: Readonly<{
    profiles: readonly MailProfile[];
    connections: readonly MailboxConnection[];
    mailboxes: readonly Listed[];
    current: string;
    onSwitch: (profile: string) => void;
    onCreate: () => void;
    // Opens Settings › Mail Profiles.
    onManage: () => void;
    // The Profile Colors in the current appearance; with them, each Profile shows its monogram.
    fills?: Readonly<Record<(typeof profileColors)[number], string>>;
  }>,
): readonly MenuSection[] => [
  {
    items: [defaultProfile, ...profiles.map(({ id }) => id)].map((id) => {
      const { unread } = mailboxSidebar({
        mailboxes: profileMailboxes(mailboxes, id),
        connections,
        profile: id,
        view: {},
      });
      const title = profileName(t, id, profiles);
      const { color = 'graphite', icon } = profileStyle(profiles, id);
      return {
        key: `profile\n${id}`,
        title,
        symbol: '',
        ...(fills === undefined
          ? {}
          : {
              monogram: {
                color: fills[color],
                symbol: icon === undefined ? '' : profileIconSymbol[icon],
                letter: profileLetter(title),
              },
            }),
        subtitle: t(
          profileMailboxes(connections, id).some(
            ({ state }) => state === 'authorization',
          )
            ? 'profiles.detail_authorization'
            : 'profiles.detail',
          {
            connections: profileConnections(t, connections, id),
            count: unread,
          },
        ),
        checked: id === current,
        // The window's own Profile changes nothing, so an open composer and reader stay.
        run: () => {
          if (id !== current) {
            onSwitch(id);
          }
        },
      };
    }),
  },
  {
    items: [
      {
        key: 'profile\nnew',
        title: t('profiles.new'),
        symbol: 'plus',
        run: onCreate,
      },
      {
        key: 'profile\nmanage',
        title: t('profiles.manage'),
        symbol: 'gearshape',
        run: onManage,
      },
    ],
  },
];

// The device-local choices behind each window's Profile, never synchronized: the Profile the
// iPhone and iPad window last showed, and each Product Account's Startup Profile for new windows.
const restoredKey = 'window-profile';
const startupKey = (account: string) => `startup-profile:${account}`;

export type ProfileChoices = Readonly<{
  restored: string | undefined;
  startup: string | undefined;
}>;

/**
 * The saved window Profile choices by Product Account, undefined until loaded.
 * A store for the host.
 *
 * @param {NativePreferences} native - The device's saved preferences.
 * @returns {object} The choices, their loading and the window's restored
 *   Profile.
 */
export const createProfileChoices = (native: NativePreferences) => {
  const choices = new Map<string, ProfileChoices>();
  const listeners = new Set<() => void>();
  const publish = (account: string, next: ProfileChoices) => {
    choices.set(account, next);
    for (const listener of listeners) {
      listener();
    }
  };
  const save =
    (choice: keyof ProfileChoices) => (account: string, profile: string) => {
      const current = choices.get(account);
      if (current === undefined || current[choice] === profile) {
        return Promise.resolve();
      }
      publish(account, { ...current, [choice]: profile });
      return runLogged(
        savePreference(
          native,
          choice === 'startup' ? startupKey(account) : restoredKey,
          profile,
        ),
      );
    };
  return {
    getSnapshot: (account: string) => choices.get(account),
    subscribe: (listener: () => void) => {
      listeners.add(listener);
      return () => {
        listeners.delete(listener);
      };
    },
    // Each window reads the saved choices when it opens; an unreadable one reads as none, so the
    // window falls back to the next.
    load: (account: string) =>
      runLogged(
        Effect.all([
          savedPreference(native, restoredKey),
          savedPreference(native, startupKey(account)),
        ]).pipe(
          Effect.tap(([restored, startup]) =>
            Effect.sync(() => {
              publish(account, { restored, startup });
            }),
          ),
          Effect.asVoid,
        ),
      ),
    // The window's last active Profile, which the next launch restores.
    restore: save('restored'),
    // The Startup Profile, chosen in Settings, which new windows open.
    chooseStartup: save('startup'),
  };
};

export type ProfileChoicesStore = ReturnType<typeof createProfileChoices>;

// A view of a Mail Profile's mail: its chosen mailbox, folder, Gmail view, Unified Mailbox, Pins,
// Outbox or Drafts. With none chosen it is All Inboxes.
export const MailViewSchema = Schema.Struct({
  mailbox: Schema.optional(Schema.String),
  folder: Schema.optional(Schema.String),
  unified: Schema.optional(Schema.Literals(unifiedRoles)),
  pins: Schema.optional(Schema.Boolean),
  outbox: Schema.optional(Schema.Boolean),
  drafts: Schema.optional(Schema.Boolean),
});

// Where a Mac Inbox window was in its Mail Profile's mail: its view and its selected message.
const WindowPlaceSchema = Schema.Struct({
  profile: Schema.NonEmptyString,
  view: MailViewSchema,
  selected: Schema.optional(
    Schema.Struct({
      mailbox: Schema.String,
      id: Schema.String,
      folder: Schema.optionalKey(Schema.String),
    }),
  ),
});
export type WindowPlace = typeof WindowPlaceSchema.Type;

// Only the saved connection and a folder contributing to this view can supply a
// missing row. After the local lookup the list decides, including pending moves.
export function restoredSelection(
  {
    selected,
    history,
    listed,
    connections,
    unlisted,
    shown,
    reading,
    unreadable,
  }: Readonly<{
    selected: WindowPlace['selected'];
    history: ReadonlyArray<
      Readonly<{
        mailbox: (BrowsableMailbox & Readonly<{ id: string }>) | undefined;
        label: string;
      }>
    >;
    listed: ReadonlyArray<
      Readonly<{
        mailbox: Readonly<{ id: string }>;
        message: Readonly<{ id: string }>;
      }>
    >;
    connections: ReadonlyArray<Readonly<{ id: string; state: string }>>;
    unlisted: boolean;
    shown: number;
    reading?: boolean;
    unreadable?: boolean;
  }>,
  checked: boolean,
) {
  if (
    selected === undefined ||
    !connections.some(
      ({ id, state }) => id === selected.mailbox && state !== 'authorization',
    )
  ) {
    return false;
  }
  const folder = selected.folder ?? inboxFolder;
  const view = history.find(
    ({ mailbox, label }) =>
      mailbox?.id === selected.mailbox && label === folder,
  );
  const waiting =
    view?.mailbox === undefined
      ? unlisted
      : folderUnlisted(view.mailbox, folder);
  if (waiting || reading || unreadable || shown === 0) {
    return undefined;
  }
  if (
    listed.some(
      ({ mailbox, message }) =>
        mailbox.id === selected.mailbox && message.id === selected.id,
    )
  ) {
    return true;
  }
  if (checked) {
    return false;
  }
  return historyMailbox(view?.mailbox)?.inbox ?? false;
}
// Each window's place under the token AppKit saves with the window. One that does not decode
// reads as none.
const SavedPlaceSchema = Schema.Struct({
  window: Schema.NonEmptyString,
  place: WindowPlaceSchema,
});
const isSavedPlace = Schema.is(SavedPlaceSchema);
const PlacesSchema = Schema.fromJsonString(
  Schema.Struct({ places: Schema.Array(Schema.Unknown) }),
);
const decodePlaces = Schema.decodeUnknownOption(PlacesSchema);
const encodePlaces = (places: readonly unknown[]) =>
  Schema.encodeEffect(PlacesSchema)({ places }).pipe(
    Effect.mapError(malformed),
  );
const OpenedPlacesSchema = Schema.Struct({
  owner: Schema.NonEmptyString,
  revision: Schema.Int.check(Schema.isGreaterThanOrEqualTo(0)),
  document: Schema.NullOr(Schema.String),
});
const CommittedPlacesSchema = Schema.Struct({
  owner: Schema.NonEmptyString,
  revision: Schema.Int.check(Schema.isGreaterThanOrEqualTo(1)),
});
// The places of the windows that saved one last; AppKit restores fewer windows than this.
const keptPlaces = 32;

// The signed-in Product Account's window places on this device: one document native code keeps
// encrypted for the account that wrote it, never synchronized. Every call rejects with 'locked'
// while the device is locked.
export interface NativeWindowPlaces {
  // Resolves `{ owner, revision, document }`; `document` is null when the account has none.
  readonly openWindowPlaces: () => Promise<unknown>;
  // Replaces the document only from `expectedRevision` and resolves `{ owner, revision }`.
  readonly commitWindowPlaces: (
    owner: string,
    expectedRevision: number,
    document: string,
  ) => Promise<unknown>;
}

/**
 * Each Mac Inbox window's place, which a relaunch that restores the window
 * shows again. A store for the host.
 *
 * @param {NativeWindowPlaces} storage - The device's encrypted window places.
 * @returns {object} Reading and saving a window's place.
 */
export const createWindowPlaces = (storage: NativeWindowPlaces) => {
  const semaphore = Semaphore.makeUnsafe(1);
  // The places `account` saved; another account's, or a locked device's, are an error.
  const opened = (account: string) =>
    Effect.gen(function* () {
      const { owner, revision, document } = yield* stored(
        storage.openWindowPlaces,
        OpenedPlacesSchema,
      );
      if (owner !== account) {
        return yield* ownerMismatch();
      }
      const places = Option.match(decodePlaces(document ?? ''), {
        onNone: () => [],
        onSome: (decoded) => decoded.places.filter(isSavedPlace),
      });
      return { owner, revision, places };
    });
  return {
    // The place `account` saved for the window AppKit restored with `token`; an unreadable one
    // reads as none.
    read: (account: string, token: string) =>
      runLogged(
        opened(account).pipe(
          Effect.map(
            ({ places }) =>
              places.find(({ window }) => window === token)?.place,
          ),
          semaphore.withPermit,
          // oxlint-disable-next-line promise/prefer-await-to-callbacks -- Effect's typed error channel.
          Effect.catchTag('DraftStorageFailure', (error) =>
            report(error).pipe(Effect.as(undefined)),
          ),
        ),
      ),
    // Saves the window's place for `account`, replacing the window's earlier one; an unchanged place
    // writes nothing.
    save: (account: string, token: string, place: WindowPlace) =>
      runLogged(
        Effect.gen(function* () {
          const { owner, revision, places } = yield* opened(account);
          const saved = { window: token, place };
          const earlier = places.find(({ window }) => window === token);
          if (
            earlier !== undefined &&
            (yield* encodePlaces([earlier])) === (yield* encodePlaces([saved]))
          ) {
            return;
          }
          const document = yield* encodePlaces(
            [...places.filter(({ window }) => window !== token), saved].slice(
              -keptPlaces,
            ),
          );
          yield* stored(
            () => storage.commitWindowPlaces(owner, revision, document),
            CommittedPlacesSchema,
          );
        }).pipe(
          semaphore.withPermit,
          Effect.catchTag('DraftStorageFailure', report),
        ),
      ),
  };
};

export type WindowPlacesStore = ReturnType<typeof createWindowPlaces>;
