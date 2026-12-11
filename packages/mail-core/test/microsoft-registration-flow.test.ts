import * as Schema from 'effect/Schema';

import {
  createRegistration,
  defaultProfile,
  mailboxesOf,
  RegistrationSnapshotSchema,
} from '../src/registration.ts';
import { launch } from './registration-flow-fixture.ts';

const snapshot = Schema.decodeUnknownSync(RegistrationSnapshotSchema);

describe('microsoft registration flow', () => {
  it.each(['google'] as const)(
    'connects Microsoft mail first after %s sign-in without Gmail and retains the account on refusal',
    async (provider) => {
      /* oxlint-disable vitest/max-expects -- One journey proves each Microsoft consent outcome and reauthorization. */
      expect.hasAssertions();
      const { flow, relaunch, google, microsoft } = launch();
      await expect(flow.signIn(provider)).resolves.toMatchObject({
        kind: 'mailbox-needed',
        signInProvider: provider,
      });
      const productHints = [...google.hints];
      for (const outcome of ['cancelled', 'declined']) {
        microsoft.outcome = outcome;
        await expect(
          flow.addMailbox('microsoft-graph', false),
        ).resolves.toMatchObject({ kind: 'mailbox-needed', reason: outcome });
      }
      microsoft.outcome = undefined;
      // A Microsoft grant without mail access cannot connect a mailbox.
      microsoft.scopes = ['User.Read', 'offline_access'];
      await expect(
        flow.addMailbox('microsoft-graph', false),
      ).resolves.toMatchObject({ reason: 'declined' });
      // Graph names its scopes in full; an account or tenant without an Outlook mailbox is refused.
      microsoft.scopes = ['https://graph.microsoft.com/Mail.Read'];
      microsoft.mailboxAvailable = false;
      await expect(
        flow.addMailbox('microsoft-graph', false),
      ).resolves.toMatchObject({
        kind: 'mailbox-needed',
        reason: 'microsoft-unavailable',
      });
      microsoft.mailboxAvailable = true;
      const connected = snapshot(
        await relaunch().addMailbox('microsoft-graph', false),
      );
      expect(connected).toMatchObject({
        kind: 'connected',
        signInProvider: provider,
      });
      expect(mailboxesOf(connected)).toStrictEqual([
        {
          id: 'synthetic-connection-casey',
          provider: 'microsoft-graph',
          address: 'casey@example.invalid',
          state: 'connected',
          epoch: expect.any(String),
          profile: defaultProfile,
        },
      ]);
      // Google was never asked for Gmail.
      expect(google.hints).toStrictEqual(productHints);
      await expect(relaunch().restore()).resolves.toStrictEqual(connected);

      // Microsoft refusing the saved grant asks for Microsoft again, never for Gmail.
      microsoft.refreshFailure = 'gmail-unavailable';
      await expect(relaunch().restore()).resolves.toMatchObject({
        kind: 'mailbox-needed',
        reason: 'microsoft-unavailable',
      });
      microsoft.refreshFailure = undefined;
      await expect(
        relaunch().authorizeMailbox('synthetic-connection-casey'),
      ).resolves.toMatchObject({ kind: 'connected' });
      expect(microsoft.hints.at(-1)).toBe('casey@example.invalid');
      expect(google.hints).toStrictEqual(productHints);
    },
  );

  it('asks a Microsoft connection for mailbox settings only when a feature needs it and renews only its grant', async () => {
    expect.hasAssertions();
    const { vault, flow, relaunch, device, microsoft } = launch();
    await flow.signIn('google');
    await flow.addMailbox('gmail', false);
    const casey = 'synthetic-connection-casey';
    await flow.addMailbox('microsoft-graph', false);
    // Neither adding a mailbox nor authorizing it again asks for a settings grant.
    await flow.authorizeMailbox(casey);
    expect(microsoft.settings).toStrictEqual([]);
    const connected = await flow.snapshot();
    const store = createRegistration(vault);
    const credential = () =>
      device.record?.connections.find(
        ({ address }) => address === microsoft.address,
      )?.credential;
    const saved = credential();

    // A removed connection asks nothing, and a Gmail one never asks Microsoft.
    await expect(
      store.authorizeMailboxSettings('removed-connection', 'read'),
    ).resolves.toBe(false);
    await store.authorizeMailboxSettings('synthetic-connection-alex', 'write');
    expect(microsoft.settings).toStrictEqual([]);
    // Reading a Gmail connection's settings needs its own mailbox reachable, whatever the others.
    await vault.markMailbox('synthetic-connection-alex', 'cached');
    await expect(
      store.authorizeMailboxSettings('synthetic-connection-alex', 'read'),
    ).resolves.toBe(false);
    // A cancelled or declined consent, a grant without the settings scope, or another account
    // keeps the connection, its grant and mail as they were, and shows no failure.
    microsoft.grantsSettings = false;
    for (const outcome of ['cancelled', 'declined', undefined]) {
      microsoft.outcome = outcome;
      await expect(store.authorizeMailboxSettings(casey, 'read')).resolves.toBe(
        false,
      );
    }
    microsoft.grantsSettings = true;
    const { subject, scopes } = microsoft;
    microsoft.subject = 'synthetic-microsoft-other';
    await expect(store.authorizeMailboxSettings(casey, 'read')).resolves.toBe(
      false,
    );
    microsoft.subject = subject;
    // A grant that cannot read mail, or a mailbox the provider refuses, saves nothing either.
    microsoft.scopes = ['User.Read', 'offline_access'];
    await expect(store.authorizeMailboxSettings(casey, 'read')).resolves.toBe(
      false,
    );
    // A fully qualified mail scope reads mail, as native code accepts it.
    microsoft.scopes = [
      'https://graph.microsoft.com/Mail.Read',
      'User.Read',
      'offline_access',
    ];
    microsoft.mailboxAvailable = false;
    await expect(store.authorizeMailboxSettings(casey, 'read')).resolves.toBe(
      false,
    );
    microsoft.mailboxAvailable = true;
    expect(credential()).toBe(saved);
    await expect(relaunch().snapshot()).resolves.toStrictEqual(connected);
    expect(store.getSnapshot()).toMatchObject({ busy: false, failed: false });

    // Granted, the connection's own account renews its grant in place, replacing a revoked
    // grant and a pending authorization.
    microsoft.revokedGrants.add(subject);
    await vault.markMailbox(casey, 'authorization');
    await expect(store.authorizeMailboxSettings(casey, 'write')).resolves.toBe(
      true,
    );
    microsoft.scopes = scopes;
    expect(microsoft.settings).toStrictEqual([
      'read',
      'read',
      'read',
      'read',
      'read',
      'read',
      'write',
    ]);
    expect(microsoft.hints.at(-1)).toBe('casey@example.invalid');
    expect(credential()).toBe(Number(saved) + 1);
    await expect(relaunch().restore()).resolves.toStrictEqual(connected);
  });

  it('asks a revoked device for no mailbox settings grant', async () => {
    expect.hasAssertions();
    const { vault, flow, backend, microsoft } = launch();
    await flow.signIn('google');
    await flow.addMailbox('microsoft-graph', false);
    backend.revoked = true;
    const store = createRegistration(vault);
    await expect(
      store.authorizeMailboxSettings('synthetic-connection-casey', 'read'),
    ).resolves.toBe(false);
    expect(microsoft.settings).toStrictEqual([]);
    expect(store.getSnapshot().snapshot).toStrictEqual({
      kind: 'signed-out',
      notice: 'revoked',
    });
  });
});
