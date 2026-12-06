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
  it.each(['google', 'apple'] as const)(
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

  it('asks a Microsoft connection for mailbox settings only when a feature needs it and changes nothing when that fails', async () => {
    /* oxlint-disable vitest/max-expects -- One journey proves each outcome of the settings request. */
    expect.hasAssertions();
    const { vault, flow, relaunch, microsoft } = launch();
    await flow.signIn('google');
    await flow.addMailbox('gmail', false);
    const casey = 'synthetic-connection-casey';
    await flow.addMailbox('microsoft-graph', false);
    // Neither adding a mailbox nor authorizing it again asks for a settings grant.
    await flow.authorizeMailbox(casey);
    expect(microsoft.settings).toStrictEqual([]);
    const connected = await flow.snapshot();
    expect(connected).toMatchObject({ kind: 'connected' });
    const store = createRegistration(vault);

    // Only a saved Microsoft connection is asked.
    for (const other of ['synthetic-connection-alex', 'removed-connection']) {
      await expect(store.authorizeMailboxSettings(other, 'read')).resolves.toBe(
        false,
      );
    }
    // A cancelled or declined consent, or a grant without the settings scope, keeps the
    // connection, its grant and mail as they were, and shows no failure.
    microsoft.grantsSettings = false;
    for (const outcome of ['cancelled', 'declined', undefined]) {
      microsoft.outcome = outcome;
      await expect(store.authorizeMailboxSettings(casey, 'read')).resolves.toBe(
        false,
      );
      await expect(relaunch().snapshot()).resolves.toStrictEqual(connected);
      expect(store.getSnapshot()).toMatchObject({ busy: false, failed: false });
    }
    expect(microsoft.settings).toStrictEqual(['read', 'read', 'read']);

    // Granted, the connection's own account holds it on the same connection.
    microsoft.grantsSettings = true;
    await expect(store.authorizeMailboxSettings(casey, 'write')).resolves.toBe(
      true,
    );
    expect(microsoft.settings.at(-1)).toBe('write');
    expect(microsoft.hints.at(-1)).toBe('casey@example.invalid');
    expect(microsoft.scopes).toContain('MailboxSettings.ReadWrite');
    await expect(relaunch().restore()).resolves.toStrictEqual(connected);
  });
});
