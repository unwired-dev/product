import type { MailTemplate } from '@private-email/mail-core/mail-templates';
import type {
  NativeMailTemplateSync,
  NativeMailTemplates,
} from '@private-email/mail-core/mail-templates';
import type { RegistrationSnapshot } from '@private-email/mail-core/registration';
import type { SemanticDocument } from '@private-email/mail-core/semantic-document';

import {
  applyTemplate,
  createMailTemplates,
} from '@private-email/mail-core/mail-templates';
import {
  displayOf,
  emptyDocument,
  imageCharacter,
} from '@private-email/mail-core/semantic-document';
import * as Option from 'effect/Option';
import * as Schema from 'effect/Schema';

import type { SyntheticProductSync } from '../src/testing/drafts.ts';

import { createSyntheticProductSync } from '../src/testing/drafts.ts';

const template: MailTemplate = {
  name: 'Invoice reminder',
  subject: 'Invoice due',
  body: [
    { kind: 'heading2', spans: [{ text: 'Reminder' }], align: 'center' },
    {
      kind: 'bulleted',
      spans: [
        { text: 'Pay ', marks: ['bold'] },
        { text: 'here', link: 'https://example.invalid/pay' },
      ],
    },
  ],
};
const imaged: SemanticDocument = [
  {
    kind: 'paragraph',
    spans: [
      {
        text: imageCharacter,
        image: {
          id: 'image0001',
          name: 'a.png',
          type: 'image/png',
          state: 'importing',
        },
      },
    ],
  },
];
const line = (text: string): SemanticDocument => [
  { kind: 'paragraph', spans: [{ text }] },
];
// A Draft to Anna Novak from Mara.
const draft: Parameters<typeof applyTemplate>[0] = {
  subject: '',
  body: emptyDocument,
  from: 'mara@example.invalid',
  locale: 'en-US',
  to: [
    { name: 'Novak, Anna Marie', address: 'anna@example.invalid' },
    { name: 'Ben', address: 'ben@example.invalid' },
  ],
  cc: [],
  bcc: [],
};

describe('the Mail Template model', () => {
  it('adds only the recipients a Draft does not hold yet and reports each one', () => {
    expect.hasAssertions();
    const billing = { address: 'billing@kestrel.invalid' };
    const accounts = { name: 'Accounts', address: 'accounts@kestrel.invalid' };
    const petra = { name: 'Petra Dvořák', address: 'petra@kestrel.invalid' };
    const applied = applyTemplate(
      { ...draft, cc: [petra] },
      { start: 0, end: 0 },
      {
        ...template,
        to: [billing, { name: 'Petra', address: 'PETRA@kestrel.invalid' }],
        cc: [{ address: 'Billing@Kestrel.invalid' }],
        bcc: [accounts, { address: 'ben@example.invalid' }],
      },
    );
    expect(applied.recipients).toStrictEqual([
      { recipient: billing, field: 'to' },
      {
        recipient: { name: 'Petra', address: 'PETRA@kestrel.invalid' },
        field: 'to',
        held: 'cc',
      },
      { recipient: accounts, field: 'bcc' },
      {
        recipient: { address: 'ben@example.invalid' },
        field: 'bcc',
        held: 'to',
      },
    ]);
    expect(applied.to).toStrictEqual([...draft.to, billing]);
    expect(applied.cc).toStrictEqual([petra]);
    expect(applied.bcc).toStrictEqual([accounts]);
    expect(applied.subject).toBe('Invoice due');
  });

  it('keeps the Draft recipients for a template without any', () => {
    expect.hasAssertions();
    const applied = applyTemplate(draft, { start: 0, end: 0 }, template);
    expect(applied.recipients).toStrictEqual([]);
    expect([applied.to, applied.cc, applied.bcc]).toStrictEqual([
      draft.to,
      [],
      [],
    ]);
  });

  it('gives an empty Draft the template subject and exactly its body', () => {
    expect.hasAssertions();
    const { subject, edit } = applyTemplate(
      draft,
      { start: 0, end: 0 },
      template,
    );
    expect(subject).toBe('Invoice due');
    expect(edit.document).toStrictEqual(template.body);
    const end = displayOf(edit.document).text.length;
    expect(edit.selection).toStrictEqual({ start: end, end });
  });

  it('keeps authored text, the selection and subject, and the template formatting', () => {
    expect.hasAssertions();
    const body = line('Hello there');
    // "there" is selected: the template goes after it.
    const { subject, edit } = applyTemplate(
      { ...draft, subject: 'Re: March', body },
      { start: 6, end: 11 },
      template,
    );
    expect(subject).toBe('Re: March');
    expect(edit.document).toStrictEqual([...body, ...template.body]);

    // Inside a line, the line splits around the template.
    const split = applyTemplate(
      { ...draft, body },
      { start: 5, end: 5 },
      template,
    ).edit;
    expect(split.document).toStrictEqual([
      { kind: 'paragraph', spans: [{ text: 'Hello' }] },
      ...template.body,
      { kind: 'paragraph', spans: [{ text: ' there' }] },
    ]);
    expect(
      displayOf(split.document).text.slice(0, split.selection?.start),
    ).toBe('Hello\nReminder\n• Pay here');
  });

  it('fills the built-in variables the Draft answers, keeping their formatting', () => {
    expect.hasAssertions();
    const variables: MailTemplate = {
      name: 'Pilot follow-up',
      subject: 'Plan for {First Name}',
      body: [
        {
          kind: 'paragraph',
          spans: [
            { text: 'Hi ' },
            { text: '{First Name}', marks: ['bold'] },
            { text: ' ({Full Name}),' },
          ],
        },
        {
          kind: 'paragraph',
          spans: [
            { text: 'Reply to {Profile Email} by ' },
            { text: "{Today's Date}", link: 'https://example.invalid/plan' },
          ],
        },
        {
          kind: 'paragraph',
          spans: [{ text: 'Best, {My Name}. Starts {Start date}.' }],
        },
      ],
    };
    vi.useFakeTimers({ toFake: ['Date'] });
    vi.setSystemTime(new Date(2026, 11, 8, 12));
    const { subject, edit } = applyTemplate(
      draft,
      { start: 0, end: 0 },
      variables,
    );
    vi.useRealTimers();
    expect(subject).toBe('Plan for Anna');
    expect(edit.document).toStrictEqual([
      {
        kind: 'paragraph',
        spans: [
          { text: 'Hi ' },
          { text: 'Anna', marks: ['bold'] },
          { text: ' (Novak, Anna Marie),' },
        ],
      },
      {
        kind: 'paragraph',
        spans: [
          { text: 'Reply to mara@example.invalid by ' },
          { text: 'December 8, 2026', link: 'https://example.invalid/plan' },
        ],
      },
      {
        kind: 'paragraph',
        spans: [{ text: 'Best, {My Name}. Starts {Start date}.' }],
      },
    ]);
  });

  it('leaves a variable without a value as written and never reads a value as a variable', () => {
    expect.hasAssertions();
    const greeting: MailTemplate = {
      name: 'Greeting',
      subject: '',
      body: line('Hi {First Name} {Full Name}'),
    };
    const apply = (to: (typeof draft)['to']) =>
      applyTemplate(
        { ...draft, subject: 'Kept', to },
        { start: 0, end: 0 },
        greeting,
      );
    expect(apply([]).edit.document).toStrictEqual(
      line('Hi {First Name} {Full Name}'),
    );
    expect(
      apply([{ address: 'anna@example.invalid' }]).edit.document,
    ).toStrictEqual(line('Hi {First Name} {Full Name}'));
    const literal = apply([
      { name: '{Full Name}', address: 'anna@example.invalid' },
    ]);
    expect(literal.subject).toBe('Kept');
    expect(literal.edit.document).toStrictEqual(line('Hi {Full {Full Name}'));
  });

  it('fills a variable split between formats, keeps doubled braces and other names, and keeps a value on one line', () => {
    expect.hasAssertions();
    const tricky: MailTemplate = {
      name: 'Tricky',
      subject: '{{Full Name}} {Full Name} {constructor}',
      body: [
        {
          kind: 'paragraph',
          spans: [
            { text: 'Hi {First' },
            { text: ' Name}', marks: ['bold'] },
            { text: '! {Profile Email} {toString} {__proto__}' },
          ],
        },
      ],
    };
    const { subject, edit } = applyTemplate(
      {
        ...draft,
        from: '',
        to: [{ name: 'Anna\r\nNovak', address: 'anna@example.invalid' }],
      },
      { start: 0, end: 0 },
      tricky,
    );
    expect(subject).toBe('{{Full Name}} Anna Novak {constructor}');
    expect(edit.document).toStrictEqual([
      {
        kind: 'paragraph',
        spans: [
          { text: 'Hi Anna' },
          { text: '! {Profile Email} {toString} {__proto__}' },
        ],
      },
    ]);
  });
});

const openRecord = Schema.decodeUnknownOption(
  Schema.fromJsonString(
    Schema.Struct({
      id: Schema.String,
      version: Schema.Finite,
      template: Schema.NullOr(Schema.String),
    }),
  ),
);

// Product Sync as native code moves template records for `owner`: one record per template under
// an identifier derived from its own.
const remote = (server: SyntheticProductSync): NativeMailTemplateSync => ({
  pullMailTemplates: (owner, known) => {
    const refused = server.reach();
    if (refused !== undefined) {
      return Promise.reject(refused);
    }
    const opened = server
      .list(owner, 'profile-template.')
      .map(({ identifier, sealed, updatedAt }) => {
        const record = Option.getOrUndefined(
          openRecord(server.open(sealed, owner, identifier) ?? ''),
        );
        return record === undefined ||
          identifier !== `profile-template.${record.id}`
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
            identifier === `profile-template.${id}` && record === undefined,
        ),
      ),
    });
  },
  pushMailTemplate: async (
    owner,
    { id, version, template, expectedUpdatedAt },
  ) => {
    const refused = server.reach();
    if (refused !== undefined) {
      throw refused;
    }
    const identifier = `profile-template.${id}`;
    return {
      owner,
      ...server.put(owner, identifier, {
        sealed: server.seal(
          owner,
          identifier,
          JSON.stringify({ id, version, template }),
        ),
        expected: expectedUpdatedAt,
      }),
    };
  },
});

// Native template storage as the store sees it: one document for the signed-in account, replaced
// only from the revision read. With `server`, the store also synchronizes through it as `sync`.
const storage = (
  server?: SyntheticProductSync,
  hooks: Readonly<{
    removed?: () => void;
    adoptKeyRotation?: () => Promise<unknown>;
  }> = {},
) => {
  const state: {
    account: string;
    // `cached` while registration has not verified again, as offline after a relaunch.
    kind: 'connected' | 'cached';
    locked: boolean;
    revision: number;
    owner?: string;
    document?: string;
    commits: number;
    // Runs before the next commit, as another writer would.
    before?: () => void;
    // Holds the next read's reply, as a slow native read would.
    reading?: Promise<undefined>;
  } = {
    account: 'account-1',
    kind: 'connected',
    locked: false,
    revision: 0,
    commits: 0,
  };
  const refuse = (code: string) =>
    Promise.reject(Object.assign(new Error(code), { code }));
  const native: NativeMailTemplates = {
    openMailTemplates: async () => {
      if (state.locked) {
        return refuse('locked');
      }
      const reply = {
        owner: state.account,
        revision: state.revision,
        document: state.owner === state.account ? state.document : null,
      };
      await state.reading;
      return reply;
    },
    commitMailTemplates: (owner, expectedRevision, document) => {
      state.before?.();
      state.before = undefined;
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
  // Registration as the store reads it: whichever account is signed in now.
  const registration = {
    getSnapshot: () => ({
      snapshot: {
        kind: state.kind,
        productAccountId: state.account,
        signInProvider: 'google',
        mailboxes: '[]',
      } satisfies RegistrationSnapshot,
      busy: false,
      failed: false,
    }),
  };
  const sync = server === undefined ? undefined : remote(server);
  const relaunch = () =>
    createMailTemplates(
      native,
      registration,
      sync === undefined ? undefined : { native: sync, ...hooks },
    );
  return { state, store: relaunch(), relaunch, sync };
};
const invoice = { ...template, id: 'invoice' };
const thanks = { ...template, id: 'thanks', name: 'Thanks' };

describe('stored Mail Templates', () => {
  it('keeps each Profile its own templates across a relaunch', async () => {
    expect.hasAssertions();
    const { store, relaunch } = storage();
    await expect(store.templates('work')).resolves.toStrictEqual([]);
    await store.save('work', invoice);
    await store.save('work', thanks);
    await store.save('home', { ...template, id: 'party', name: 'Party' });

    // Without Product Sync, every template stays pending.
    const relaunched = relaunch();
    await expect(relaunched.templates('work')).resolves.toStrictEqual([
      { ...invoice, profile: 'work', pending: true },
      { ...thanks, profile: 'work', pending: true },
    ]);
    await expect(relaunched.templates('home')).resolves.toStrictEqual([
      {
        ...template,
        id: 'party',
        name: 'Party',
        profile: 'home',
        pending: true,
      },
    ]);
  });

  it('saves and removes without a verified Product Sign-In session', async () => {
    expect.hasAssertions();
    const { state, store, relaunch } = storage();
    state.kind = 'cached';
    await expect(store.save('work', invoice)).resolves.toBe(true);
    await expect(store.save('work', thanks)).resolves.toBe(true);
    await expect(store.remove('work', 'invoice')).resolves.toBe(true);
    await expect(relaunch().templates('work')).resolves.toStrictEqual([
      { ...thanks, profile: 'work', pending: true },
    ]);
  });

  it("refuses another Profile's template", async () => {
    expect.hasAssertions();
    const { state, store } = storage();
    await store.save('work', invoice);
    const { document } = state;
    await expect(
      store.save('home', { ...invoice, name: 'Taken' }),
    ).resolves.toBe(false);
    await expect(store.remove('home', 'invoice')).resolves.toBe(false);
    expect(state.document).toBe(document);
    await expect(store.templates('home')).resolves.toStrictEqual([]);
  });

  it('never stores a template the model refuses', async () => {
    expect.hasAssertions();
    const error = vi.spyOn(console, 'error');
    const { state, store } = storage();
    await expect(store.save('work', { ...invoice, name: ' ' })).resolves.toBe(
      false,
    );
    await expect(
      store.save('work', { ...invoice, body: imaged }),
    ).resolves.toBe(false);
    await expect(store.save('work', { ...invoice, id: '' })).resolves.toBe(
      false,
    );
    await expect(
      store.save('work', { ...invoice, bcc: [{ address: 'not an address' }] }),
    ).resolves.toBe(false);
    expect(state.commits + error.mock.calls.length).toBe(0);
  });

  it('changes nothing when another write moved the revision on', async () => {
    expect.hasAssertions();
    vi.spyOn(console, 'error').mockReturnValue();
    const { state, store } = storage();
    await store.save('work', invoice);
    const { document } = state;
    state.before = () => {
      state.revision += 1;
    };
    await expect(store.save('work', thanks)).resolves.toBe(false);
    expect(state.document).toBe(document);
  });

  it('reads and writes nothing while the device is locked', async () => {
    expect.hasAssertions();
    const { state, store } = storage();
    state.locked = true;
    await expect(store.save('work', invoice)).resolves.toBe(false);
    await expect(store.templates('work')).resolves.toBeUndefined();
    expect(state.commits).toBe(0);
  });

  it('writes nothing for an account that signed in meanwhile', async () => {
    expect.hasAssertions();
    vi.spyOn(console, 'error').mockReturnValue();
    const { state, store } = storage();
    await store.save('work', invoice);
    const { document } = state;
    state.before = () => {
      state.account = 'account-2';
    };
    await expect(store.remove('work', 'invoice')).resolves.toBe(false);
    expect(state.document).toBe(document);
    await expect(store.templates('work')).resolves.toStrictEqual([]);
  });

  it('keeps a save that waited for another account out of it', async () => {
    expect.hasAssertions();
    vi.spyOn(console, 'error').mockReturnValue();
    const { state, store } = storage();
    // The first save's commit finds another account signed in; the second waited behind it.
    state.before = () => {
      state.account = 'account-2';
    };
    const first = store.save('work', invoice);
    const second = store.save('work', thanks);
    await expect(Promise.all([first, second])).resolves.toStrictEqual([
      false,
      false,
    ]);
    expect(state.commits).toBe(0);
    await expect(store.templates('work')).resolves.toStrictEqual([]);
  });

  it("returns none of an account's templates read while another signed in", async () => {
    expect.hasAssertions();
    vi.spyOn(console, 'error').mockReturnValue();
    const { state, store } = storage();
    await store.save('work', invoice);
    const { promise, resolve } = Promise.withResolvers<undefined>();
    state.reading = promise;
    const listed = store.templates('work');
    state.account = 'account-2';
    resolve(undefined);
    await expect(listed).resolves.toBeUndefined();
  });

  it('lists nothing from a document that does not decode', async () => {
    expect.hasAssertions();
    vi.spyOn(console, 'error').mockReturnValue();
    const { state, store } = storage();
    Object.assign(state, {
      revision: 1,
      owner: 'account-1',
      document: JSON.stringify({
        templates: [{ ...invoice, profile: 'work', name: '' }],
      }),
    });
    await expect(store.templates('work')).resolves.toBeUndefined();
    await expect(store.save('work', invoice)).resolves.toBe(false);
    expect(state.revision).toBe(1);
  });
});

describe('synchronized Mail Templates', () => {
  // Two Trusted Devices of one Product Account sharing Product Sync.
  const devices = () => {
    const server = createSyntheticProductSync();
    return { server, mac: storage(server).store, phone: storage(server).store };
  };

  it("carries a template's addition, edit and removal to another device", async () => {
    expect.hasAssertions();
    const { mac, phone } = devices();
    await mac.save('work', invoice);
    await mac.synchronize();
    await phone.synchronize();
    await expect(phone.templates('work')).resolves.toStrictEqual([
      { ...invoice, profile: 'work', pending: false },
    ]);

    await phone.save('work', { ...invoice, subject: 'Overdue' });
    await phone.synchronize();
    await mac.synchronize();
    await expect(mac.templates('work')).resolves.toStrictEqual([
      { ...invoice, profile: 'work', subject: 'Overdue', pending: false },
    ]);

    await mac.remove('work', 'invoice');
    await mac.synchronize();
    await phone.synchronize();
    await expect(phone.templates('work')).resolves.toStrictEqual([]);
  });

  it("carries a template's recipients and guards an edit of only them", async () => {
    expect.hasAssertions();
    const { mac, phone } = devices();
    const addressed = {
      ...invoice,
      to: [{ name: 'Billing', address: 'billing@kestrel.invalid' }],
      bcc: [{ address: 'accounts@kestrel.invalid' }],
    };
    await mac.save('work', addressed);
    await mac.synchronize();
    await phone.synchronize();
    await expect(phone.templates('work')).resolves.toStrictEqual([
      { ...addressed, profile: 'work', pending: false },
    ]);

    const moved = { ...addressed, cc: addressed.bcc, bcc: [] };
    await expect(phone.save('work', moved, addressed)).resolves.toBe(true);
    await expect(phone.templates('work')).resolves.toStrictEqual([
      { ...moved, profile: 'work', pending: true },
    ]);
    await phone.synchronize();
    await mac.synchronize();
    await expect(mac.templates('work')).resolves.toStrictEqual([
      { ...moved, profile: 'work', pending: false },
    ]);
    // An edit started from the version before the recipients moved is refused.
    await expect(
      mac.save('work', { ...addressed, subject: 'Overdue' }, addressed),
    ).resolves.toBe(false);
  });

  it('refuses an edit of a version another device changed or removed since, and a restore once it is back', async () => {
    expect.hasAssertions();
    const { mac, phone } = devices();
    await mac.save('work', invoice);
    await mac.synchronize();
    await phone.synchronize();
    await phone.save('work', { ...invoice, subject: 'Overdue' });
    await phone.synchronize();
    await mac.synchronize();

    const edit = { ...invoice, body: emptyDocument };
    await expect(mac.save('work', edit, invoice)).resolves.toBe(false);
    const newer = { ...invoice, subject: 'Overdue' };
    await expect(mac.save('work', edit, newer)).resolves.toBe(true);

    await phone.synchronize();
    await phone.remove('work', 'invoice');
    await phone.synchronize();
    await mac.synchronize();
    await expect(mac.save('work', edit, edit)).resolves.toBe(false);
    // `null` stores it again only while it is still removed.
    await expect(mac.save('work', edit, null)).resolves.toBe(true);
    await expect(mac.save('work', edit, null)).resolves.toBe(false);
  });

  it('keeps an offline edit pending and publishes it once Product Sync is back', async () => {
    expect.hasAssertions();
    const { server, mac, phone } = devices();
    server.setReachable(false);
    await expect(mac.save('work', invoice)).resolves.toBe(true);
    await mac.synchronize();
    await expect(mac.templates('work')).resolves.toStrictEqual([
      { ...invoice, profile: 'work', pending: true },
    ]);

    server.setReachable(true);
    await mac.synchronize();
    await phone.synchronize();
    await expect(mac.templates('work')).resolves.toStrictEqual([
      { ...invoice, profile: 'work', pending: false },
    ]);
    await expect(phone.templates('work')).resolves.toStrictEqual([
      { ...invoice, profile: 'work', pending: false },
    ]);
  });

  it('keeps an edit another device overtook as a conflict copy on both devices', async () => {
    expect.hasAssertions();
    const { mac, phone } = devices();
    await mac.save('work', invoice);
    await mac.synchronize();
    await phone.synchronize();

    await mac.save('work', { ...invoice, subject: 'From the Mac' });
    await mac.synchronize();
    await phone.save('work', { ...invoice, subject: 'From the phone' });
    await phone.synchronize();
    await mac.synchronize();

    const merged = [
      { ...invoice, profile: 'work', subject: 'From the Mac', pending: false },
      {
        ...invoice,
        id: 'invoice-conflict-1',
        profile: 'work',
        subject: 'From the phone',
        conflict: true,
        pending: false,
      },
    ];
    await expect(phone.templates('work')).resolves.toStrictEqual(merged);
    await expect(mac.templates('work')).resolves.toStrictEqual(merged);
  });

  it('keeps an edit made while another device removed the template', async () => {
    expect.hasAssertions();
    const { mac, phone } = devices();
    await mac.save('work', invoice);
    await mac.synchronize();
    await phone.synchronize();

    await mac.remove('work', 'invoice');
    await mac.synchronize();
    await phone.save('work', { ...invoice, subject: 'Still needed' });
    await phone.synchronize();
    await mac.synchronize();

    const kept = [
      { ...invoice, profile: 'work', subject: 'Still needed', pending: false },
    ];
    await expect(phone.templates('work')).resolves.toStrictEqual(kept);
    await expect(mac.templates('work')).resolves.toStrictEqual(kept);
  });

  it('changes nothing for a record that does not open, was moved or is older', async () => {
    expect.hasAssertions();
    const { server, mac, phone } = devices();
    await mac.save('work', invoice);
    await mac.save('work', thanks);
    await mac.synchronize();
    await phone.synchronize();
    const first = server.get('account-1', 'profile-template.invoice')?.sealed;
    await mac.save('work', { ...invoice, subject: 'Overdue' });
    await mac.synchronize();
    await phone.synchronize();
    const current = await phone.templates('work');

    // An older record of the template, replayed in place of the newer one.
    server.replace('account-1', 'profile-template.invoice', String(first));
    // Another template's record served under this one's identifier.
    const moved = server.get('account-1', 'profile-template.invoice')?.sealed;
    server.replace('account-1', 'profile-template.thanks', String(moved));
    await phone.synchronize();
    await expect(phone.templates('work')).resolves.toStrictEqual(current);

    // A record that does not open is never taken for a removal, and its template is not
    // overwritten.
    server.replace('account-1', 'profile-template.thanks', 'damaged');
    await phone.save('work', { ...thanks, subject: 'Edited' });
    await phone.synchronize();
    expect(server.get('account-1', 'profile-template.thanks')?.sealed).toBe(
      'damaged',
    );
    await expect(phone.templates('work')).resolves.toStrictEqual([
      { ...invoice, profile: 'work', subject: 'Overdue', pending: false },
      { ...thanks, profile: 'work', subject: 'Edited', pending: true },
    ]);
  });

  it('adopts a newer key epoch and publishes the change it held', async () => {
    expect.hasAssertions();
    const server = createSyntheticProductSync();
    const adoptKeyRotation = vi.fn<() => Promise<unknown>>(() =>
      Promise.resolve(),
    );
    const { store, sync } = storage(server, { adoptKeyRotation });
    vi.spyOn(sync!, 'pushMailTemplate').mockRejectedValueOnce(
      Object.assign(new Error('rotated'), { code: 'key-rotation-required' }),
    );
    await store.save('work', invoice);
    await store.synchronize();
    expect(adoptKeyRotation.mock.calls).toStrictEqual([[]]);
    await expect(store.templates('work')).resolves.toStrictEqual([
      { ...invoice, profile: 'work', pending: false },
    ]);
  });

  it('reports a device removal native code found while synchronizing', async () => {
    expect.hasAssertions();
    const removed = vi.fn<() => void>();
    const { store, sync } = storage(createSyntheticProductSync(), {
      removed,
    });
    vi.spyOn(sync!, 'pullMailTemplates').mockRejectedValue(
      Object.assign(new Error('revoked'), { code: 'mailbox-revoked' }),
    );
    vi.spyOn(console, 'error').mockReturnValue();
    await store.synchronize();
    expect(removed).toHaveBeenCalledWith();
  });

  it('keeps a removal when an edit sent earlier lands late', async () => {
    expect.hasAssertions();
    const server = createSyntheticProductSync();
    const { store: mac, sync } = storage(server);
    const phone = storage(server).store;
    await mac.save('work', invoice);
    await mac.synchronize();
    const push = sync!.pushMailTemplate;
    // The edit's request is removed while in flight, then times out but lands later, just before
    // the removal's write.
    const sending = Promise.withResolvers<undefined>();
    const timedOut = Promise.withResolvers<never>();
    let late = () => Promise.resolve<unknown>(undefined);
    vi.spyOn(sync!, 'pushMailTemplate')
      .mockImplementationOnce((owner, record) => {
        late = () => push(owner, record);
        sending.resolve(undefined);
        return timedOut.promise;
      })
      .mockImplementationOnce(async (owner, record) => {
        await late();
        return push(owner, record);
      });
    await mac.save('work', { ...invoice, subject: 'Edited' });
    await sending.promise;
    await expect(mac.remove('work', 'invoice')).resolves.toBe(true);
    timedOut.reject(
      Object.assign(new Error('timed out'), { code: 'unavailable' }),
    );
    await mac.synchronize();
    await phone.synchronize();

    await expect(mac.templates('work')).resolves.toStrictEqual([]);
    await expect(phone.templates('work')).resolves.toStrictEqual([]);
  });

  it('takes back its own write whose reply was lost without a conflict copy', async () => {
    expect.hasAssertions();
    vi.spyOn(console, 'error').mockReturnValue();
    const { server, mac, phone } = devices();
    server.loseNextReply();
    await mac.save('work', invoice);
    await mac.synchronize();
    await mac.synchronize();
    await phone.synchronize();

    const synced = [{ ...invoice, profile: 'work', pending: false }];
    await expect(mac.templates('work')).resolves.toStrictEqual(synced);
    await expect(phone.templates('work')).resolves.toStrictEqual(synced);
  });
});
