import type {
  NativeInboxPreferenceSync,
  NativeInboxPreferences,
} from '@private-email/mail-core/inbox-preferences';
import type {
  FavoriteEntries,
  SectionFolders,
  Sections,
} from '@private-email/mail-core/mailboxes';
import type { RegistrationSnapshot } from '@private-email/mail-core/registration';

import { createInboxPreferences } from '@private-email/mail-core/inbox-preferences';
import {
  favoriteRows,
  folderRows,
  moveFavorite,
  moveFolder,
  sectionFolders,
  sectionShown,
  showFavorite,
  showFolder,
} from '@private-email/mail-core/mailboxes';
import * as Option from 'effect/Option';
import * as Schema from 'effect/Schema';

import type { SyntheticProductSync } from '../src/testing/drafts.ts';

import { createSyntheticProductSync } from '../src/testing/drafts.ts';

const november8 = Date.UTC(2026, 10, 8);
const prefix = 'profile-inbox-preferences.';

const decodePulled = Schema.decodeUnknownSync(
  Schema.Struct({
    records: Schema.Array(
      Schema.Struct({ preferences: Schema.fromJsonString(Schema.Unknown) }),
    ),
  }),
);
const decodeFields = Schema.decodeUnknownSync(
  Schema.fromJsonString(
    Schema.Struct({
      fields: Schema.Record(
        Schema.String,
        Schema.Record(Schema.String, Schema.Unknown),
      ),
    }),
  ),
);
const openRecord = Schema.decodeUnknownOption(
  Schema.fromJsonString(
    Schema.Struct({
      id: Schema.String,
      version: Schema.Finite,
      preferences: Schema.String,
    }),
  ),
);

// Product Sync as native code moves Inbox preference records for `owner`: one record per Mail
// Profile under an identifier derived from its own.
const remote = (server: SyntheticProductSync): NativeInboxPreferenceSync => ({
  pullInboxPreferences: (owner, known) => {
    const refused = server.reach();
    if (refused !== undefined) {
      return Promise.reject(refused);
    }
    const opened = server
      .list(owner, prefix)
      .map(({ identifier, sealed, updatedAt }) => {
        const record = Option.getOrUndefined(
          openRecord(server.open(sealed, owner, identifier) ?? ''),
        );
        return record === undefined || identifier !== `${prefix}${record.id}`
          ? { identifier }
          : { identifier, record: { ...record, updatedAt } };
      });
    return Promise.resolve({
      owner,
      records: opened.flatMap(({ record }) =>
        record === undefined ? [] : [record],
      ),
      unreadable: known.filter((id) =>
        opened.some(
          ({ identifier, record }) =>
            identifier === `${prefix}${id}` && record === undefined,
        ),
      ),
    });
  },
  pushInboxPreferences: async (
    owner,
    { id, version, preferences, expectedUpdatedAt },
  ) => {
    const refused = server.reach();
    if (refused !== undefined) {
      throw refused;
    }
    const identifier = `${prefix}${id}`;
    return {
      owner,
      ...server.put(owner, identifier, {
        sealed: server.seal(
          owner,
          identifier,
          JSON.stringify({ id, version, preferences }),
        ),
        expected: expectedUpdatedAt,
      }),
    };
  },
});

// Native Inbox preference storage as the store sees it: one document for the signed-in account,
// replaced only from the revision read. The clock starts on 8 November. With `server`, the store
// also synchronizes through it.
const storage = (server?: SyntheticProductSync) => {
  vi.useFakeTimers({ toFake: ['Date'] });
  vi.setSystemTime(november8);
  onTestFinished(() => {
    vi.useRealTimers();
  });
  const state: {
    account: string;
    locked: boolean;
    revision: number;
    owner?: string;
    document?: string;
    commits: number;
    // The registration's Mailbox Connections, as JSON, none once it needs one, and Mail Profiles.
    mailboxes?: string;
    profiles: string;
  } = {
    account: 'account-1',
    locked: false,
    revision: 0,
    commits: 0,
    mailboxes: '[]',
    profiles: '[]',
  };
  const refuse = (code: string) =>
    Promise.reject(Object.assign(new Error(code), { code }));
  const native: NativeInboxPreferences = {
    openInboxPreferences: () =>
      state.locked
        ? refuse('locked')
        : Promise.resolve({
            owner: state.account,
            revision: state.revision,
            document: state.owner === state.account ? state.document : null,
          }),
    commitInboxPreferences: (owner, expectedRevision, document) => {
      if (state.locked) {
        return refuse('locked');
      }
      if (owner !== state.account) {
        return refuse('mailbox-invalidated');
      }
      if (state.revision !== expectedRevision) {
        return refuse('conflict');
      }
      state.commits += 1;
      Object.assign(state, { revision: expectedRevision + 1, owner, document });
      return Promise.resolve({ owner, revision: state.revision });
    },
  };
  const registration = {
    getSnapshot: () => ({
      snapshot: (state.mailboxes === undefined
        ? {
            kind: 'mailbox-needed',
            productAccountId: state.account,
            signInProvider: 'google',
            profiles: state.profiles,
          }
        : {
            kind: 'connected',
            productAccountId: state.account,
            signInProvider: 'google',
            mailboxes: state.mailboxes,
            profiles: state.profiles,
          }) satisfies RegistrationSnapshot,
      busy: false,
      failed: false,
    }),
  };
  const sync = server === undefined ? undefined : remote(server);
  const relaunch = () =>
    createInboxPreferences(
      native,
      registration,
      sync === undefined ? undefined : { native: sync },
    );
  return { state, store: relaunch(), relaunch, sync };
};

describe('stored Inbox preferences', () => {
  it("keeps each Profile's list density across a relaunch, Comfortable by default", async () => {
    expect.hasAssertions();
    const { store, relaunch } = storage();
    const initial = store.listDensity('work');
    const listener = vi.fn<() => void>();
    store.subscribe(listener);
    const stored = await store.setListDensity('work', 'compact');
    const relaunched = relaunch();
    const unread = relaunched.listDensity('work');
    await relaunched.load();
    expect({
      initial,
      stored,
      notified: listener.mock.calls.length > 0,
      chosen: [store.listDensity('work'), store.listDensity('home')],
      unread,
      relaunched: relaunched.listDensity('work'),
    }).toStrictEqual({
      initial: 'comfortable',
      stored: true,
      notified: true,
      chosen: ['compact', 'comfortable'],
      unread: 'comfortable',
      relaunched: 'compact',
    });
  });

  it("keeps each Profile's Mark as Read choice across a relaunch, unknown until read and Immediately by default", async () => {
    expect.hasAssertions();
    const { state, store, relaunch } = storage();
    const unread = store.markRead('work');
    await store.load();
    const initial = store.markRead('work');
    const stored = await store.setMarkRead('work', 'manually');
    const relaunched = relaunch();
    const beforeRead = relaunched.markRead('work');
    await relaunched.load();
    state.locked = true;
    const locked = relaunch();
    await locked.load();
    expect({
      unread,
      initial,
      stored,
      beforeRead,
      relaunched: [relaunched.markRead('work'), relaunched.markRead('home')],
      // A read storage refused leaves the default, as signing out does.
      locked: locked.markRead('work'),
      waiting: store.waiting('work'),
    }).toStrictEqual({
      unread: undefined,
      initial: 'immediately',
      stored: true,
      beforeRead: undefined,
      relaunched: ['manually', 'immediately'],
      locked: 'immediately',
      // Without Private Sync, nothing waits to be published.
      waiting: false,
    });
  });

  it('keeps the choice while the device is locked, and shows none of another account', async () => {
    expect.hasAssertions();
    const error = vi.spyOn(console, 'error');
    const { state, store } = storage();
    await store.setListDensity('work', 'compact');
    state.locked = true;
    const whileLocked = await store.setListDensity('work', 'comfortable');
    const kept = store.listDensity('work');
    state.locked = false;
    state.account = 'account-2';
    const signedOver = store.listDensity('work');
    await store.load();
    expect({
      whileLocked,
      kept,
      signedOver,
      loaded: store.listDensity('work'),
      logged: error.mock.calls,
    }).toStrictEqual({
      whileLocked: false,
      kept: 'compact',
      signedOver: 'comfortable',
      loaded: 'comfortable',
      logged: [],
    });
  });

  it('logs where a stored hidden suggestion is malformed without its address', async () => {
    expect.hasAssertions();
    const error = vi.spyOn(console, 'error').mockReturnValue(undefined);
    const { state, store } = storage();
    Object.assign(state, {
      owner: state.account,
      revision: 1,
      document: JSON.stringify({
        profiles: [
          {
            profile: 'work',
            fields: {
              'hiddenSuggestion:ana@example.invalid': { value: true, at: 'x' },
            },
          },
        ],
      }),
    });
    await store.load();
    const logged = JSON.stringify(error.mock.calls);
    expect(logged).toContain('<address>');
    expect(logged).not.toContain('ana@example.invalid');
  });

  it('reports a failed read as unreadable for its own account only, until a read succeeds', async () => {
    expect.hasAssertions();
    const { state, store } = storage();
    await store.load();
    state.locked = true;
    await store.load();
    const failed = [store.unreadable(), store.sections('work')];
    state.account = 'account-2';
    const signedOver = store.unreadable();
    // Another account's failure keeps this one's, so its earlier read stays unused.
    await store.load();
    state.account = 'account-1';
    const back = [store.unreadable(), store.sections('work')];
    state.locked = false;
    await store.load();
    expect({
      failed,
      signedOver,
      back,
      read: [store.unreadable(), store.sections('work')],
    }).toStrictEqual({
      failed: [true, undefined],
      signedOver: false,
      back: [true, undefined],
      read: [false, {}],
    });
  });
});

describe('synchronized Inbox preferences', () => {
  // Two Trusted Devices of one Product Account sharing Product Sync.
  const devices = () => {
    const server = createSyntheticProductSync();
    return { server, mac: storage(server), phone: storage(server) };
  };

  it('keeps single messages across relaunch and sync until the Profile groups by Thread again', async () => {
    expect.hasAssertions();
    const { mac, phone } = devices();
    expect(mac.store.groupByThread('work')).toBe(true);
    await mac.store.setListDensity('work', 'compact');
    await mac.store.setGroupByThread('work', false);
    const relaunched = mac.relaunch();
    await relaunched.load();
    expect(relaunched.groupByThread('work')).toBe(false);
    await mac.store.synchronize();
    await phone.store.synchronize();
    expect([
      phone.store.groupByThread('work'),
      phone.store.groupByThread('home'),
    ]).toStrictEqual([false, true]);
    expect(phone.store.listDensity('work')).toBe('compact');

    await phone.store.setGroupByThread('work', true);
    await phone.store.synchronize();
    await relaunched.synchronize();
    expect(relaunched.groupByThread('work')).toBe(true);
  });

  it('carries a density to another device in the same Profile only', async () => {
    expect.hasAssertions();
    const { server, mac, phone } = devices();
    await mac.store.setListDensity('work', 'compact');
    await mac.store.synchronize();
    await phone.store.synchronize();
    expect(phone.store.listDensity('work')).toBe('compact');
    expect(phone.store.listDensity('home')).toBe('comfortable');
    // Convex names the record by its Profile alone.
    expect(server.identifiers('account-1')).toStrictEqual([`${prefix}work`]);

    vi.setSystemTime(november8 + 1000);
    await phone.store.setListDensity('work', 'comfortable');
    await phone.store.synchronize();
    await mac.store.synchronize();
    expect(mac.store.listDensity('work')).toBe('comfortable');
  });

  it("carries a Profile's Mark as Read choice to another device, waiting across a relaunch until a pass publishes it", async () => {
    expect.hasAssertions();
    const { server, mac, phone } = devices();
    server.setReachable(false);
    await mac.store.setMarkRead('work', 'afterTwoSeconds');
    await mac.store.synchronize();
    const offline = [mac.store.waiting('work'), mac.store.waiting('home')];
    const relaunched = mac.relaunch();
    await relaunched.load();
    const afterRelaunch = relaunched.waiting('work');
    server.setReachable(true);
    await relaunched.synchronize();
    const published = relaunched.waiting('work');
    await phone.store.synchronize();
    // Choosing what is already chosen writes nothing, so nothing waits.
    await phone.store.setMarkRead('work', 'afterTwoSeconds');
    expect({
      offline,
      afterRelaunch,
      published,
      phone: [phone.store.markRead('work'), phone.store.markRead('home')],
      unchanged: phone.store.waiting('work'),
    }).toStrictEqual({
      offline: [true, false],
      afterRelaunch: true,
      published: false,
      phone: ['afterTwoSeconds', 'immediately'],
      unchanged: false,
    });
  });

  it("sets several Profiles' preview length in one write, kept across a relaunch and carried to another device", async () => {
    expect.hasAssertions();
    const { mac, phone } = devices();
    const initial = mac.store.previewLines('work');
    const stored = await mac.store.setPreviewLines(['default', 'work'], 3);
    const { commits } = mac.state;
    const relaunched = mac.relaunch();
    await relaunched.load();
    await mac.store.synchronize();
    await phone.store.synchronize();
    expect({
      initial,
      stored,
      commits,
      relaunched: [
        relaunched.previewLines('default'),
        relaunched.previewLines('work'),
        relaunched.previewLines('home'),
      ],
      phone: [
        phone.store.previewLines('work'),
        phone.store.listDensity('work'),
      ],
    }).toStrictEqual({
      initial: undefined,
      stored: true,
      commits: 1,
      relaunched: [3, 3, undefined],
      phone: [3, 'comfortable'],
    });
  });

  it("carries a Profile's Favorites, kept across a relaunch, to another device, keeping a row a newer build added", async () => {
    expect.hasAssertions();
    const { mac, phone } = devices();
    // Two edits sent before either is read both stand, and a newer build's row keeps its place.
    const [stored] = await Promise.all([
      mac.store.changeFavorites('work', (entries) =>
        showFavorite(
          [{ row: 'UNREAD', shown: false }, ...entries],
          'SPAM',
          false,
        ),
      ),
      mac.store.changeFavorites('work', (entries) =>
        moveFavorite(entries, 'TRASH', 1),
      ),
    ]);
    const relaunched = mac.relaunch();
    await relaunched.load();
    await mac.store.synchronize();
    await phone.store.synchronize();
    // The rows the sidebar shows, in order.
    const rows = (entries: FavoriteEntries) =>
      favoriteRows(entries)
        .filter(({ shown }) => shown)
        .map(({ row }) => row);
    const initial = rows(phone.store.favorites('home'));
    expect({
      initial,
      stored,
      relaunched: rows(relaunched.favorites('work')),
      phone: phone.store.favorites('work'),
      home: phone.store.favorites('home'),
    }).toStrictEqual({
      initial: [
        'ALL_INBOXES',
        'PINS',
        'SENT',
        'ARCHIVE',
        'ALL_MAIL',
        'SPAM',
        'TRASH',
      ],
      stored: true,
      relaunched: [
        'ALL_INBOXES',
        'TRASH',
        'PINS',
        'SENT',
        'ARCHIVE',
        'ALL_MAIL',
      ],
      phone: [
        { row: 'UNREAD', shown: false },
        { row: 'ALL_INBOXES', shown: true },
        { row: 'TRASH', shown: true },
        { row: 'PINS', shown: true },
        { row: 'SENT', shown: true },
        { row: 'ARCHIVE', shown: true },
        { row: 'ALL_MAIL', shown: true },
        { row: 'SPAM', shown: false },
      ],
      home: [],
    });
  });

  it("carries a Profile's hidden accounts and its folders' order to another device; edits each device made before either pulled all stand, an Inbox stays shown and a folder another device lists keeps its place", async () => {
    expect.hasAssertions();
    const { mac, phone } = devices();
    const names = ['INBOX', 'Archive', 'Receipts', 'Travel'];
    // Before either pulls, the phone hides an account while the Mac hides one of that account's
    // folders and edits the other account's, hiding one that only it lists.
    const stored = await phone.store.showSection('work', 'fastmail', false);
    await Promise.all([
      mac.store.changeFolders('work', 'fastmail', (folders) =>
        showFolder(folders, ['INBOX', 'Spam'], { name: 'Spam', shown: false }),
      ),
      mac.store.changeFolders('work', 'gmail', (folders) =>
        showFolder(folders, ['Elsewhere'], { name: 'Elsewhere', shown: false }),
      ),
      mac.store.changeFolders('work', 'gmail', (folders) =>
        showFolder(folders, names, { name: 'Travel', shown: false }),
      ),
      mac.store.changeFolders('work', 'gmail', (folders) =>
        showFolder(folders, names, { name: 'INBOX', shown: false }),
      ),
      mac.store.changeFolders('work', 'gmail', (folders) =>
        moveFolder(folders, names, { name: 'Receipts', to: () => 0 }),
      ),
    ]);
    await phone.store.synchronize();
    await mac.store.synchronize();
    await phone.store.synchronize();
    const sections = { ...mac.store.sections('work') };
    expect({
      stored,
      unread: phone.relaunch().sections('work'),
      shown: ['gmail', 'fastmail'].map((id) => sectionShown(sections, id)),
      folders: folderRows(sectionFolders(sections, 'gmail'), [...names, 'New']),
      kept: sectionFolders(sections, 'gmail').at(-1),
      fastmail: sectionFolders(sections, 'fastmail'),
      same: phone.store.sections('work'),
      home: phone.store.sections('home'),
    }).toStrictEqual({
      stored: true,
      unread: undefined,
      shown: [true, false],
      folders: [
        { name: 'Receipts', shown: true },
        { name: 'INBOX', shown: true },
        { name: 'Archive', shown: true },
        { name: 'Travel', shown: false },
        { name: 'New', shown: true },
      ],
      kept: { name: 'Elsewhere', shown: false },
      fastmail: [
        { name: 'INBOX', shown: true },
        { name: 'Spam', shown: false },
      ],
      same: sections,
      home: {},
    });
  });

  it('keeps a folder this device has yet to list in its stored place when it hides another', async () => {
    expect.hasAssertions();
    const { mac, phone } = devices();
    const names = ['INBOX', 'Receipts', 'Project'];
    await mac.store.changeFolders('work', 'gmail', (folders) =>
      moveFolder(folders, names, { name: 'Project', to: () => 0 }),
    );
    await mac.store.synchronize();
    await phone.store.synchronize();
    // The phone has yet to list Project.
    vi.setSystemTime(november8 + 1000);
    await phone.store.changeFolders('work', 'gmail', (folders) =>
      showFolder(folders, ['INBOX', 'Receipts'], {
        name: 'Receipts',
        shown: false,
      }),
    );
    await phone.store.synchronize();
    await mac.store.synchronize();
    expect(
      folderRows(
        sectionFolders({ ...mac.store.sections('work') }, 'gmail'),
        names,
      ),
    ).toStrictEqual([
      { name: 'Project', shown: true },
      { name: 'INBOX', shown: true },
      { name: 'Receipts', shown: false },
    ]);
  });

  // Registers Gmail and the `rest` of the connections in Work, named only by them, and the Home
  // Profile, on `device`; resolves removing Gmail everywhere there.
  const removing = (
    device: ReturnType<typeof storage>,
    rest: readonly string[] = ['fastmail'],
  ) => {
    const connections = (...ids: readonly string[]) =>
      JSON.stringify(
        ids.map((id) => ({
          id,
          address: `${id}@example.invalid`,
          state: 'connected',
          profile: 'work',
        })),
      );
    Object.assign(device.state, {
      mailboxes: connections('gmail', ...rest),
      profiles: JSON.stringify([{ id: 'home', name: 'Home' }]),
    });
    return () =>
      device.store.forgetRemoved(['gmail'], () => {
        device.state.mailboxes =
          rest.length === 0 ? undefined : connections(...rest);
        return Promise.resolve();
      });
  };

  it("forgets a removed connection's section in every Profile on every device, one this device has not pulled yet too, over an earlier edit another device publishes later, while a later hide and another connection's stand", async () => {
    expect.hasAssertions();
    const { server, mac, phone } = devices();
    const remove = removing(mac);
    const names = ['INBOX', 'Archive', 'Receipts'];
    // In Work, Gmail is hidden with its folders reordered, and Fastmail is hidden too. It is also
    // hidden in a Profile only the stored preferences still name.
    await mac.store.showSection('old', 'gmail', false);
    await mac.store.showSection('work', 'gmail', false);
    await mac.store.changeFolders('work', 'gmail', (folders) =>
      moveFolder(folders, names, { name: 'Receipts', to: () => 0 }),
    );
    await mac.store.showSection('work', 'fastmail', false);
    await mac.store.synchronize();
    await phone.store.synchronize();
    // The phone hides Gmail in Home too, which the Mac has not pulled when it removes Gmail.
    await phone.store.showSection('home', 'gmail', false);
    await phone.store.synchronize();
    // Offline, the phone hides a folder of Gmail's before the Mac removes Gmail everywhere.
    server.setReachable(false);
    vi.setSystemTime(november8 + 1000);
    await phone.store.changeFolders('work', 'gmail', (folders) =>
      showFolder(folders, names, { name: 'Archive', shown: false }),
    );
    vi.setSystemTime(november8 + 2000);
    await remove();
    server.setReachable(true);
    await phone.store.synchronize();
    await mac.store.synchronize();
    await phone.store.synchronize();
    const forgotten = (profile: string) => {
      const sections = { ...phone.store.sections(profile) };
      return {
        gmail: sectionShown(sections, 'gmail'),
        folders: folderRows(sectionFolders(sections, 'gmail'), names),
        fastmail: sectionShown(sections, 'fastmail'),
      };
    };
    const after = {
      work: forgotten('work'),
      home: forgotten('home'),
      old: sectionShown({ ...mac.store.sections('old') }, 'gmail'),
    };
    // Added again and hidden on the phone, Gmail stays hidden on the Mac.
    vi.setSystemTime(november8 + 3000);
    await phone.store.showSection('work', 'gmail', false);
    await phone.store.synchronize();
    await mac.store.synchronize();
    expect({
      after,
      hidden: sectionShown({ ...mac.store.sections('work') }, 'gmail'),
    }).toStrictEqual({
      after: {
        work: {
          gmail: true,
          folders: names.map((name) => ({ name, shown: true })),
          fastmail: false,
        },
        home: {
          gmail: true,
          folders: names.map((name) => ({ name, shown: true })),
          fastmail: true,
        },
        old: true,
      },
      hidden: false,
    });
  });

  it('forgets the section of the last connection removed on one device on another at once', async () => {
    expect.hasAssertions();
    const { mac, phone } = devices();
    const remove = removing(mac, []);
    // Hidden on the phone in Work, which only the connection names, before the Mac pulls it.
    await phone.store.showSection('work', 'gmail', false);
    await phone.store.synchronize();
    const hidden = sectionShown({ ...phone.store.sections('work') }, 'gmail');
    vi.setSystemTime(november8 + 1000);
    await remove();
    await mac.store.synchronize();
    // Added again on the phone, Gmail shows there.
    await phone.store.synchronize();
    expect({
      hidden,
      shown: sectionShown({ ...phone.store.sections('work') }, 'gmail'),
    }).toStrictEqual({ hidden: false, shown: true });
  });

  it('forgets a section removed while storage is locked once it opens, over choices made before the clock went back, while a choice made since stands', async () => {
    expect.hasAssertions();
    const { mac, phone } = devices();
    const remove = removing(mac);
    const names = ['INBOX', 'Receipts', 'Travel'];
    await mac.store.changeFolders('work', 'gmail', (folders) =>
      showFolder(folders, names, { name: 'Receipts', shown: false }),
    );
    // Hidden after it was shown the same millisecond, Gmail is hidden a millisecond later.
    await mac.store.showSection('work', 'gmail', true);
    await mac.store.showSection('work', 'gmail', false);
    await mac.store.synchronize();
    await phone.store.synchronize();
    // Removed after the clock went back, while storage is locked, then added again, Gmail has a
    // folder hidden on the phone before the Mac's storage opens.
    vi.setSystemTime(november8 - 1000);
    mac.state.locked = true;
    await remove();
    vi.setSystemTime(november8 + 2000);
    await phone.store.changeFolders('work', 'gmail', () => [
      { name: 'Travel', shown: false },
    ]);
    await phone.store.synchronize();
    vi.setSystemTime(november8 + 3000);
    mac.state.locked = false;
    await mac.store.synchronize();
    await phone.store.synchronize();
    const section = (sections: Sections | undefined) => ({
      shown: sectionShown({ ...sections }, 'gmail'),
      folders: folderRows(sectionFolders({ ...sections }, 'gmail'), names),
    });
    const travel = {
      shown: true,
      folders: [
        { name: 'Travel', shown: false },
        { name: 'INBOX', shown: true },
        { name: 'Receipts', shown: true },
      ],
    };
    expect({
      mac: section(mac.store.sections('work')),
      phone: section(phone.store.sections('work')),
    }).toStrictEqual({ mac: travel, phone: travel });
  });

  it("writes nothing for a tap that changes nothing, so another device's newer hide stands", async () => {
    expect.hasAssertions();
    const { mac, phone } = devices();
    const names = ['INBOX', 'Travel', 'Archive'];
    const hide =
      (name: string, listed: readonly string[]) => (folders: SectionFolders) =>
        showFolder(folders, listed, { name, shown: false });
    await mac.store.changeFolders('work', 'gmail', hide('Travel', names));
    await mac.store.synchronize();
    await phone.store.synchronize();
    vi.setSystemTime(november8 + 1000);
    await mac.store.changeFolders('work', 'gmail', hide('Archive', names));
    await mac.store.synchronize();
    // The phone, which also lists New and has yet to pull the Archive hide, hides Travel again.
    vi.setSystemTime(november8 + 2000);
    await phone.store.changeFolders(
      'work',
      'gmail',
      hide('Travel', [...names, 'New']),
    );
    await phone.store.synchronize();
    expect(
      folderRows(
        sectionFolders({ ...phone.store.sections('work') }, 'gmail'),
        names,
      ),
    ).toStrictEqual([
      { name: 'INBOX', shown: true },
      { name: 'Travel', shown: false },
      { name: 'Archive', shown: false },
    ]);
  });

  it("writes nothing for an All Inboxes tap, so another device's Favorites hide stands", async () => {
    expect.hasAssertions();
    const { mac, phone } = devices();
    await mac.store.changeFavorites('work', (entries) =>
      showFavorite(entries, 'SPAM', false),
    );
    await mac.store.synchronize();
    // The phone has yet to pull the hide when its All Inboxes row is tapped, later.
    vi.setSystemTime(november8 + 1000);
    await phone.store.changeFavorites('work', (entries) =>
      showFavorite(entries, 'ALL_INBOXES', false),
    );
    await phone.store.synchronize();
    expect(
      favoriteRows(phone.store.favorites('work')).find(
        ({ row }) => row === 'SPAM',
      ),
    ).toStrictEqual({ row: 'SPAM', shown: false });
  });

  it("writes nothing for an Inbox tap, so another device's folder hide stands", async () => {
    expect.hasAssertions();
    const { mac, phone } = devices();
    const names = ['INBOX', 'Travel'];
    await mac.store.changeFolders('work', 'gmail', (folders) =>
      showFolder(folders, names, { name: 'Travel', shown: false }),
    );
    await mac.store.synchronize();
    // The phone has yet to pull the hide when its Inbox row is tapped, later.
    vi.setSystemTime(november8 + 1000);
    await phone.store.changeFolders('work', 'gmail', (folders) =>
      showFolder(folders, names, { name: 'INBOX', shown: false }),
    );
    await phone.store.synchronize();
    expect(
      folderRows(
        sectionFolders({ ...phone.store.sections('work') }, 'gmail'),
        names,
      ),
    ).toStrictEqual([
      { name: 'INBOX', shown: true },
      { name: 'Travel', shown: false },
    ]);
  });

  it('gives way to an order another device published after the one a move was made from', async () => {
    expect.hasAssertions();
    const { mac, phone } = devices();
    const names = ['INBOX', 'Archive', 'Receipts'];
    const order = (device: typeof mac) => ({
      favorites: favoriteRows(device.store.favorites('work')).map(
        ({ row }) => row,
      ),
      folders: folderRows(
        sectionFolders({ ...device.store.sections('work') }, 'gmail'),
        names,
      ).map(({ name }) => name),
    });
    await mac.store.changeFavorites('work', (entries) =>
      moveFavorite(entries, 'TRASH', 1),
    );
    await mac.store.changeFolders('work', 'gmail', (folders) =>
      moveFolder(folders, names, { name: 'Receipts', to: () => 0 }),
    );
    await mac.store.synchronize();
    // Later, before it pulls, the phone moves rows of the orders it still shows.
    vi.setSystemTime(november8 + 1000);
    await phone.store.changeFavorites('work', (entries) =>
      moveFavorite(entries, 'ARCHIVE', 1),
    );
    await phone.store.changeFavorites('work', (entries) =>
      moveFavorite(entries, 'SPAM', 1),
    );
    await phone.store.changeFolders('work', 'gmail', (folders) =>
      moveFolder(folders, names, { name: 'Archive', to: () => 2 }),
    );
    await phone.store.synchronize();
    await mac.store.synchronize();
    const stale = [order(mac), order(phone)];
    // A move made from the order the phone now shows stands.
    vi.setSystemTime(november8 + 2000);
    await phone.store.changeFavorites('work', (entries) =>
      moveFavorite(entries, 'ARCHIVE', 1),
    );
    await phone.store.synchronize();
    await mac.store.synchronize();
    const macOrder = {
      favorites: [
        'ALL_INBOXES',
        'TRASH',
        'PINS',
        'SENT',
        'ARCHIVE',
        'ALL_MAIL',
        'SPAM',
      ],
      folders: ['Receipts', 'INBOX', 'Archive'],
    };
    const moved = {
      ...macOrder,
      favorites: [
        'ALL_INBOXES',
        'ARCHIVE',
        'TRASH',
        'PINS',
        'SENT',
        'ALL_MAIL',
        'SPAM',
      ],
    };
    expect({ stale, moved: [order(mac), order(phone)] }).toStrictEqual({
      stale: [macOrder, macOrder],
      moved: [moved, moved],
    });
  });

  it('keeps every move one device makes, even one made while an earlier one is published', async () => {
    expect.hasAssertions();
    const { mac, phone } = devices();
    const push = mac.sync!.pushInboxPreferences;
    const pushes = vi.spyOn(mac.sync!, 'pushInboxPreferences');
    pushes.mockImplementationOnce(async (owner, record) => {
      const pushed = await push(owner, record);
      await mac.store.changeFavorites('work', (entries) =>
        moveFavorite(entries, 'SPAM', 2),
      );
      return pushed;
    });
    await mac.store.changeFavorites('work', (entries) =>
      moveFavorite(entries, 'TRASH', 1),
    );
    await mac.store.synchronize();
    vi.setSystemTime(november8 + 1000);
    await mac.store.changeFavorites('work', (entries) =>
      moveFavorite(entries, 'SENT', 6),
    );
    await mac.store.synchronize();
    await phone.store.synchronize();
    expect({
      // Private Sync holds what an older build reads: each field's value and when it was chosen.
      published: [
        ...new Set(
          pushes.mock.calls.flatMap(([, { preferences }]) =>
            Object.values(decodeFields(preferences).fields).map((field) =>
              Object.keys(field).join(','),
            ),
          ),
        ),
      ],
      phone: favoriteRows(phone.store.favorites('work')).map(({ row }) => row),
    }).toStrictEqual({
      published: ['value,at'],
      phone: [
        'ALL_INBOXES',
        'TRASH',
        'SPAM',
        'PINS',
        'ARCHIVE',
        'ALL_MAIL',
        'SENT',
      ],
    });
  });

  it('gives way to another order chosen at the same instant while the clocks run behind it', async () => {
    expect.hasAssertions();
    const { server, mac, phone } = devices();
    const ahead = november8 + 120_000;
    const rows = (device: typeof mac) =>
      favoriteRows(device.store.favorites('work')).map(({ row }) => row);
    vi.setSystemTime(ahead);
    await mac.store.changeFavorites('work', (entries) =>
      moveFavorite(entries, 'TRASH', 1),
    );
    await mac.store.synchronize();
    vi.setSystemTime(november8);
    await phone.store.synchronize();
    // Both devices choose `ahead + 1`. The Mac publishes between the phone's read and its write,
    // and the phone moves again before it retries.
    const push = phone.sync!.pushInboxPreferences;
    vi.spyOn(phone.sync!, 'pushInboxPreferences').mockImplementationOnce(
      async (owner, record) => {
        await mac.store.changeFavorites('work', (entries) =>
          moveFavorite(entries, 'ARCHIVE', 1),
        );
        await mac.store.synchronize();
        const pushed = await push(owner, record);
        await phone.store.changeFavorites('work', (entries) =>
          moveFavorite(entries, 'SPAM', 2),
        );
        return pushed;
      },
    );
    await phone.store.changeFavorites('work', (entries) =>
      moveFavorite(entries, 'SENT', 6),
    );
    await phone.store.synchronize();
    await mac.store.synchronize();
    const raced = [rows(mac), rows(phone)];

    // An older build replaces the order at the instant of the one the phone then moves a row of.
    const at = ahead + 1;
    const older = [
      'ALL_INBOXES',
      'SPAM',
      'ARCHIVE',
      'TRASH',
      'SENT',
      'ALL_MAIL',
    ].map((row) => ({ row, shown: true }));
    server.replace(
      'account-1',
      `${prefix}work`,
      server.seal(
        'account-1',
        `${prefix}work`,
        JSON.stringify({
          id: 'work',
          version: 9,
          preferences: JSON.stringify({
            profile: 'work',
            fields: { favorites: { value: older, at } },
          }),
        }),
      ),
    );
    await phone.store.changeFavorites('work', (entries) =>
      moveFavorite(entries, 'SENT', 1),
    );
    await phone.store.synchronize();
    const macOrder = [
      'ALL_INBOXES',
      'ARCHIVE',
      'TRASH',
      'PINS',
      'SENT',
      'ALL_MAIL',
      'SPAM',
    ];
    expect({ raced, replaced: rows(phone) }).toStrictEqual({
      raced: [macOrder, macOrder],
      // An order stored before Pins gains it after All Inboxes.
      replaced: [
        'ALL_INBOXES',
        'PINS',
        ...older.slice(1).map(({ row }) => row),
      ],
    });
  });

  it.each([
    ['the Mac', ['mac', 'phone', 'mac']],
    ['the phone', ['phone', 'mac', 'phone']],
  ] as const)(
    'converges on the later choice when %s synchronizes first, and publishes offline choices',
    async (_first, order) => {
      expect.hasAssertions();
      const { server, mac, phone } = devices();
      server.setReachable(false);
      await mac.store.setListDensity('work', 'compact');
      vi.setSystemTime(november8 + 10);
      await phone.store.setListDensity('work', 'comfortable');
      await phone.store.setListDensity('work', 'compact');
      vi.setSystemTime(november8 + 20);
      await mac.store.setListDensity('work', 'comfortable');
      await mac.store.synchronize();
      expect(server.identifiers('account-1')).toStrictEqual([]);

      server.setReachable(true);
      const named = { mac, phone };
      for (const device of order) {
        await named[device].store.synchronize();
      }
      expect(mac.store.listDensity('work')).toBe('comfortable');
      expect(phone.store.listDensity('work')).toBe('comfortable');
    },
  );

  it('keeps the Mail View fields that only the Swift clients use when it publishes', async () => {
    expect.assertions(2);
    const { mac, phone } = devices();
    const views = {
      importantCategories: { value: ['system:people'], at: november8 },
      mailViewSlots: { value: ['system:flights'], at: november8 },
    };
    await expect(
      mac.sync!.pushInboxPreferences('account-1', {
        id: 'work',
        version: 1,
        preferences: JSON.stringify({ profile: 'work', fields: views }),
      }),
    ).resolves.toMatchObject({ committed: true });
    await phone.store.synchronize();
    await phone.store.setListDensity('work', 'compact');
    await phone.store.synchronize();

    const { records } = decodePulled(
      await mac.sync!.pullInboxPreferences('account-1', []),
    );
    expect(records).toMatchObject([
      {
        preferences: { fields: { ...views, density: { value: 'compact' } } },
      },
    ]);
  });

  it('writes again from the newer record when another device wrote meanwhile', async () => {
    expect.hasAssertions();
    const { mac, phone } = devices();
    await mac.store.setListDensity('work', 'compact');
    await mac.store.synchronize();
    // The Mac writes the record between the phone's read and its write.
    const pull = phone.sync!.pullInboxPreferences;
    vi.spyOn(phone.sync!, 'pullInboxPreferences').mockImplementationOnce(
      async (owner, known) => {
        const stale = await pull(owner, known);
        vi.setSystemTime(november8 + 500);
        await mac.store.setListDensity('home', 'compact');
        await mac.store.synchronize();
        return stale;
      },
    );
    const push = vi.spyOn(phone.sync!, 'pushInboxPreferences');
    vi.setSystemTime(november8 + 1000);
    await phone.store.setListDensity('home', 'comfortable');
    await phone.store.synchronize();
    await expect(
      Promise.all(push.mock.results.map(({ value }) => value)),
    ).resolves.toMatchObject([{ committed: false }, { committed: true }]);
    await mac.store.synchronize();
    for (const device of [mac, phone]) {
      expect(device.store.listDensity('work')).toBe('compact');
      expect(device.store.listDensity('home')).toBe('comfortable');
    }
  });

  it('suggests an address again once a Draft to it is admitted, on a device that has yet to pull its hide, also from a send made offline, while a hide made since stands and an address never hidden is not written', async () => {
    expect.hasAssertions();
    const { server, mac, phone } = devices();
    const written = () => JSON.stringify(phone.state.document);
    await mac.store.hideSuggestion('work', 'Ana@example.invalid');
    await mac.store.hideSuggestion('work', 'sam@example.invalid');
    await mac.store.synchronize();

    // The phone has not pulled either hide when its message to Ana is admitted.
    vi.setSystemTime(november8 + 1000);
    await phone.store.restoreSuggestions('work', ['ana@example.invalid']);
    await mac.store.synchronize();
    expect(mac.store.hiddenSuggestions('work')).toStrictEqual(
      new Set(['sam@example.invalid']),
    );
    await phone.store.restoreSuggestions('work', ['zoe@example.invalid']);
    expect(written()).not.toContain('zoe@');

    // The Mac hides Ana again and Lee; offline, the phone sends to both and to Kim, who was never
    // hidden, before it hears of that. Then the Mac hides Sam's colleague Max after those sends.
    vi.setSystemTime(november8 + 2000);
    await mac.store.hideSuggestion('work', 'ana@example.invalid');
    await mac.store.hideSuggestion('work', 'lee@example.invalid');
    await mac.store.synchronize();
    server.setReachable(false);
    vi.setSystemTime(november8 + 3000);
    await phone.store.restoreSuggestions('work', [
      'ana@example.invalid',
      'lee@example.invalid',
      'kim@example.invalid',
      'max@example.invalid',
    ]);
    server.setReachable(true);
    vi.setSystemTime(november8 + 4000);
    await mac.store.hideSuggestion('work', 'max@example.invalid');
    await mac.store.synchronize();
    await phone.store.synchronize();
    await mac.store.synchronize();
    for (const device of [mac, phone]) {
      expect(device.store.hiddenSuggestions('work')).toStrictEqual(
        new Set(['sam@example.invalid', 'max@example.invalid']),
      );
    }
    expect(written()).not.toContain('kim@');

    // A send admitted for one account suggests nothing again in the account signed in after it.
    server.setReachable(false);
    await phone.store.restoreSuggestions('work', ['sam@example.invalid']);
    phone.state.account = 'account-2';
    server.setReachable(true);
    await phone.store.synchronize();
    expect(phone.state.owner).toBe('account-1');
    phone.state.account = 'account-1';
    await phone.store.synchronize();
    expect(phone.store.hiddenSuggestions('work')).toStrictEqual(
      new Set(['max@example.invalid']),
    );
  });

  it('undoes a hide pulled after a Draft admitted while an earlier pull was under way', async () => {
    expect.hasAssertions();
    const { mac, phone } = devices();
    await mac.store.hideSuggestion('work', 'ana@example.invalid');
    await mac.store.synchronize();
    vi.setSystemTime(november8 + 1000);
    await phone.store.restoreSuggestions('work', ['ana@example.invalid']);
    await mac.store.synchronize();
    expect(mac.store.hiddenSuggestions('work')).toStrictEqual(new Set());

    // While the phone's pull is under way, the Mac hides Ana again and then the phone admits a
    // Draft to her: the pull read neither.
    const pull = phone.sync!.pullInboxPreferences;
    const admitted: Array<Promise<void>> = [];
    vi.spyOn(phone.sync!, 'pullInboxPreferences').mockImplementationOnce(
      async (owner, known) => {
        const pulled = await pull(owner, known);
        vi.setSystemTime(november8 + 2000);
        await mac.store.hideSuggestion('work', 'ana@example.invalid');
        await mac.store.synchronize();
        vi.setSystemTime(november8 + 3000);
        admitted.push(
          phone.store.restoreSuggestions('work', ['ana@example.invalid']),
        );
        return pulled;
      },
    );
    await phone.store.synchronize();
    await Promise.all(admitted);
    await phone.store.synchronize();
    await mac.store.synchronize();
    expect(mac.store.hiddenSuggestions('work')).toStrictEqual(new Set());
  });

  it('suggests a hidden address again here at once when a Draft to it is admitted after the clock went back, and keeps a hide made here since', async () => {
    expect.hasAssertions();
    const { server, mac, phone } = devices();
    // The Mac hides Lee, then suggests him again, then hides Ana; the phone hears of all three.
    vi.setSystemTime(november8 + 1000);
    await mac.store.hideSuggestion('work', 'lee@example.invalid');
    vi.setSystemTime(november8 + 4500);
    await mac.store.restoreSuggestions('work', ['lee@example.invalid']);
    vi.setSystemTime(november8 + 5000);
    await mac.store.hideSuggestion('work', 'ana@example.invalid');
    await mac.store.synchronize();
    await phone.store.synchronize();

    // Offline, the phone hides Lee again.
    server.setReachable(false);
    await phone.store.hideSuggestion('work', 'lee@example.invalid');

    // With its clock gone back, the phone admits a Draft to both, then hides Lee once more.
    vi.setSystemTime(november8 + 4000);
    await phone.store.restoreSuggestions('work', [
      'ana@example.invalid',
      'lee@example.invalid',
    ]);
    expect(phone.store.hiddenSuggestions('work')).toStrictEqual(new Set());
    vi.setSystemTime(november8 + 4100);
    await phone.store.hideSuggestion('work', 'lee@example.invalid');
    server.setReachable(true);
    await phone.store.synchronize();
    await mac.store.synchronize();
    for (const device of [mac, phone]) {
      expect(device.store.hiddenSuggestions('work')).toStrictEqual(
        new Set(['lee@example.invalid']),
      );
    }
  });

  it('keeps a hide this device had not stored when a Draft was admitted, whatever the clocks say', async () => {
    expect.hasAssertions();
    const { server, mac, phone } = devices();
    // Offline, the phone admits a Draft to Ana, then hides her once its clock went back.
    server.setReachable(false);
    vi.setSystemTime(november8 + 5000);
    await phone.store.restoreSuggestions('work', ['ana@example.invalid']);
    vi.setSystemTime(november8 + 4000);
    await phone.store.hideSuggestion('work', 'ana@example.invalid');
    server.setReachable(true);

    // The Mac hides Lee; the phone, its clock behind, admits a Draft to him while it pulls that.
    vi.setSystemTime(november8 + 4500);
    await mac.store.hideSuggestion('work', 'lee@example.invalid');
    await mac.store.synchronize();
    vi.setSystemTime(november8 + 4000);
    const pull = phone.sync!.pullInboxPreferences;
    const admitted: Array<Promise<void>> = [];
    vi.spyOn(phone.sync!, 'pullInboxPreferences').mockImplementationOnce(
      async (owner, known) => {
        const pulled = await pull(owner, known);
        admitted.push(
          phone.store.restoreSuggestions('work', ['lee@example.invalid']),
        );
        return pulled;
      },
    );
    await phone.store.synchronize();
    await Promise.all(admitted);
    await phone.store.synchronize();
    await mac.store.synchronize();
    for (const device of [mac, phone]) {
      expect(device.store.hiddenSuggestions('work')).toStrictEqual(
        new Set(['ana@example.invalid', 'lee@example.invalid']),
      );
    }
  });

  it('suggests a hidden address again after a relaunch, another account or a failed hide', async () => {
    expect.hasAssertions();
    // A Draft admitted before anything read storage since a relaunch, the clock gone back since
    // the hide.
    const device = storage();
    vi.setSystemTime(november8 + 5000);
    await device.store.hideSuggestion('work', 'ana@example.invalid');
    const relaunched = device.relaunch();
    vi.setSystemTime(november8 + 4000);
    await relaunched.restoreSuggestions('work', ['ana@example.invalid']);
    expect(relaunched.hiddenSuggestions('work')).toStrictEqual(new Set());

    // Offline, the phone admits a Draft to Lee before hearing that the Mac hid him. A hide in
    // another account, and one storage refuses, leave that admission waiting.
    const { server, mac, phone } = devices();
    vi.setSystemTime(november8 + 3000);
    await mac.store.hideSuggestion('work', 'lee@example.invalid');
    await mac.store.synchronize();
    server.setReachable(false);
    vi.setSystemTime(november8 + 5000);
    await phone.store.restoreSuggestions('work', ['lee@example.invalid']);
    phone.state.account = 'account-2';
    await phone.store.hideSuggestion('work', 'lee@example.invalid');
    phone.state.account = 'account-1';
    phone.state.locked = true;
    const refused = await phone.store.hideSuggestion(
      'work',
      'lee@example.invalid',
    );
    phone.state.locked = false;
    server.setReachable(true);
    await phone.store.synchronize();
    await mac.store.synchronize();
    expect({
      refused,
      phone: phone.store.hiddenSuggestions('work'),
      mac: mac.store.hiddenSuggestions('work'),
    }).toStrictEqual({ refused: false, phone: new Set(), mac: new Set() });
  });

  it('suggests an address again when another device’s earlier hide overtakes the pass that admitted it', async () => {
    expect.hasAssertions();
    const { server, mac, phone } = devices();
    server.setReachable(false);
    vi.setSystemTime(november8 + 1000);
    await mac.store.hideSuggestion('work', 'lee@example.invalid');
    vi.setSystemTime(november8 + 2000);
    await phone.store.setListDensity('work', 'compact');
    await phone.store.restoreSuggestions('work', ['lee@example.invalid']);
    server.setReachable(true);
    // The Mac publishes its hide after the phone pulled, so the phone's write conflicts.
    const pull = phone.sync!.pullInboxPreferences;
    vi.spyOn(phone.sync!, 'pullInboxPreferences').mockImplementationOnce(
      async (owner, known) => {
        const pulled = await pull(owner, known);
        await mac.store.synchronize();
        return pulled;
      },
    );
    await phone.store.synchronize();
    await phone.store.synchronize();
    await mac.store.synchronize();
    for (const device of [mac, phone]) {
      expect(device.store.hiddenSuggestions('work')).toStrictEqual(new Set());
    }
  });

  it('keeps a hide chosen after an admission when another device’s earlier hide arrived first', async () => {
    expect.hasAssertions();
    const { server, mac, phone } = devices();
    vi.setSystemTime(november8 + 3000);
    await mac.store.hideSuggestion('work', 'lee@example.invalid');
    await mac.store.synchronize();
    // The phone admits a Draft to Lee while it pulls the Mac's hide, then hides him itself.
    vi.setSystemTime(november8 + 5000);
    const pull = phone.sync!.pullInboxPreferences;
    const admitted: Array<Promise<void>> = [];
    vi.spyOn(phone.sync!, 'pullInboxPreferences').mockImplementationOnce(
      async (owner, known) => {
        const pulled = await pull(owner, known);
        admitted.push(
          phone.store.restoreSuggestions('work', ['lee@example.invalid']),
        );
        // Offline before the next pass.
        server.setReachable(false);
        return pulled;
      },
    );
    await phone.store.synchronize();
    await Promise.all(admitted);
    vi.setSystemTime(november8 + 6000);
    await phone.store.hideSuggestion('work', 'lee@example.invalid');
    server.setReachable(true);
    await phone.store.synchronize();
    await mac.store.synchronize();
    for (const device of [mac, phone]) {
      expect(device.store.hiddenSuggestions('work')).toStrictEqual(
        new Set(['lee@example.invalid']),
      );
    }
  });

  it('suggests an address again once its Profile reads, when a Draft to it was admitted while the record did not open', async () => {
    expect.hasAssertions();
    const { mac, phone } = devices();
    vi.setSystemTime(november8 + 1000);
    await mac.store.hideSuggestion('work', 'ana@example.invalid');
    await mac.store.synchronize();
    vi.spyOn(phone.sync!, 'pullInboxPreferences').mockResolvedValueOnce({
      owner: 'account-1',
      records: [],
      unreadable: ['work'],
    });
    vi.setSystemTime(november8 + 2000);
    await phone.store.restoreSuggestions('work', ['ana@example.invalid']);
    await phone.store.synchronize();
    await phone.store.synchronize();
    await mac.store.synchronize();
    for (const device of [mac, phone]) {
      expect(device.store.hiddenSuggestions('work')).toStrictEqual(new Set());
    }
  });

  it('changes nothing for a record that does not open or names another Profile, and keeps it', async () => {
    expect.hasAssertions();
    const { server, mac, phone } = devices();
    await mac.store.setListDensity('work', 'compact');
    await mac.store.setListDensity('home', 'compact');
    await mac.store.synchronize();
    await phone.store.synchronize();

    // The work record served under the home Profile's identifier.
    const work = String(server.get('account-1', `${prefix}work`)?.sealed);
    server.replace('account-1', `${prefix}home`, work);
    // A record that opens but names another Profile.
    server.replace(
      'account-1',
      `${prefix}work`,
      server.seal(
        'account-1',
        `${prefix}work`,
        JSON.stringify({
          id: 'work',
          version: 9,
          preferences: JSON.stringify({
            profile: 'home',
            fields: { density: { value: 'comfortable', at: november8 + 5 } },
          }),
        }),
      ),
    );
    const replaced = server.get('account-1', `${prefix}work`)?.sealed;
    vi.setSystemTime(november8 + 1000);
    await phone.store.setListDensity('home', 'comfortable');
    await phone.store.synchronize();
    expect(phone.store.listDensity('work')).toBe('compact');
    expect(phone.store.listDensity('home')).toBe('comfortable');
    expect(server.get('account-1', `${prefix}home`)?.sealed).toBe(work);
    expect(server.get('account-1', `${prefix}work`)?.sealed).toBe(replaced);
  });

  it('keeps and publishes a preference a newer build wrote', async () => {
    expect.hasAssertions();
    const { server, mac } = devices();
    const newer = {
      density: { value: 'compact', at: november8 },
      previewLines: { value: 3, at: november8 },
    };
    const sealed = (fields: object) =>
      server.seal(
        'account-1',
        `${prefix}work`,
        JSON.stringify({
          id: 'work',
          version: 1,
          preferences: JSON.stringify({ profile: 'work', fields }),
        }),
      );
    server.put('account-1', `${prefix}work`, {
      sealed: sealed(newer),
      expected: undefined,
    });
    await mac.store.synchronize();
    expect(mac.store.listDensity('work')).toBe('compact');

    vi.setSystemTime(november8 + 1000);
    await mac.store.setListDensity('work', 'comfortable');
    await mac.store.synchronize();
    const pulled = decodePulled(
      await remote(server).pullInboxPreferences('account-1', []),
    );
    expect(pulled.records).toStrictEqual([
      {
        preferences: {
          profile: 'work',
          fields: {
            density: { value: 'comfortable', at: november8 + 1000 },
            previewLines: { value: 3, at: november8 },
          },
        },
      },
    ]);
  });
});
