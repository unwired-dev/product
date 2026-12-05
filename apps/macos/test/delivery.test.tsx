import type { createHost } from '@private-email/mail-core/host';
import type { RegistrationSnapshot } from '@private-email/mail-core/registration';

import { draftOf } from '@private-email/mail-core/drafts';
import { undoSendWindow } from '@private-email/mail-core/outbox';
import {
  createRegistration,
  defaultProfile,
} from '@private-email/mail-core/registration';
import {
  createSyntheticDrafts,
  createSyntheticProductSync,
} from '@private-email/mail-core/testing/drafts';
import {
  createSyntheticGmail,
  syntheticConnections,
} from '@private-email/mail-core/testing/gmail-mailbox';
import {
  createSyntheticVault,
  syntheticMailboxes,
} from '@private-email/mail-core/testing/registration-vault';
import { AppState, TurboModuleRegistry } from 'react-native';

// oxlint-disable-next-line vitest/prefer-import-in-mock -- Jest requires a module name.
jest.mock('@private-email/mail-core/registration-mode', () => ({
  previewInbox: true,
}));

const present = <T,>(value: T | undefined): T => {
  if (value === undefined) {
    throw new Error('Expected a value');
  }
  return value;
};
const ownerOf = (snapshot: RegistrationSnapshot) =>
  'productAccountId' in snapshot ? snapshot.productAccountId : undefined;

describe('application-owned Outbox execution', () => {
  /* oxlint-disable vitest/max-expects -- One process follows the Outbox from its first import. */
  it('sends in preview without mounted windows while the app is in the background, and tells of a refusal there with a notification', async () => {
    expect.hasAssertions();
    const { vault } = createSyntheticVault();
    const registered = createRegistration(vault);
    await registered.register('google');
    await registered.addMailbox();
    const { snapshot } = registered.getSnapshot();
    const storage = createSyntheticDrafts(() => ownerOf(snapshot), {
      server: createSyntheticProductSync(),
    });
    const gmail = createSyntheticGmail();
    const connection = syntheticMailboxes['alex@example.invalid'];
    const posts = jest.fn<Promise<null>, [unknown]>(async () => null);
    const notices = { postOutboxNotification: posts };
    const bridge = jest
      .spyOn(TurboModuleRegistry, 'getEnforcing')
      .mockReturnValue({
        getConstants: () => ({}),
        ...vault,
        ...storage.native,
        ...storage.sync,
        ...storage.delivery,
        ...syntheticConnections({ [connection]: gmail }),
        ...notices,
      });
    const initial = AppState.currentState;
    AppState.currentState = 'background';
    jest.useFakeTimers();
    try {
      const host = jest.requireActual<ReturnType<typeof createHost>>(
        '../src/registration.ts',
      );
      try {
        const firstListener = jest.mocked(AppState.addEventListener).mock.calls
          .length;
        jest.requireActual('../src/delivery.ts');
        const change = (state: 'active' | 'inactive' | 'background') => {
          for (const [, listener] of jest
            .mocked(AppState.addEventListener)
            .mock.calls.slice(firstListener)) {
            listener(state);
          }
        };
        await host.registration.restoreOnce();
        await host.drafts.load();
        // Sends a new Draft and waits out its Undo Send Window while the app is in `state`.
        const send = async (state: 'active' | 'background') => {
          const id = present(
            await host.drafts.create({
              id: connection,
              address: 'alex@example.invalid',
            }),
          );
          // The Draft sync that creating it queued runs on the fake clock, ahead of the edit.
          await jest.advanceTimersByTimeAsync(0);
          const draft = present(draftOf(host.drafts.getSnapshot(), id));
          const addressed = {
            ...draft,
            to: [{ address: 'sam@example.invalid' }],
          };
          await host.drafts.update(addressed, draft);
          const current = present(draftOf(host.drafts.getSnapshot(), id));
          await expect(
            host.outbox.send(() => current),
          ).resolves.toBeUndefined();
          // No React root exists: closing the last window has no owner to dispose.
          AppState.currentState = state;
          change(state);
          await jest.advanceTimersByTimeAsync(undoSendWindow);
          await host.outbox.process();
          return current.id;
        };
        await send('background');
        expect(gmail.sends).toHaveLength(1);
        AppState.currentState = 'active';
        change('active');
        await host.outbox.process();
        expect(gmail.sends).toHaveLength(1);
        expect(host.drafts.getOutbox()).toStrictEqual([]);
        expect(posts).not.toHaveBeenCalled();

        // A refusal while the app is active leaves telling to the toast; one in the background
        // posts its outcome alone.
        gmail.failSend({ status: 400, body: '{}' });
        await send('active');
        expect(posts).not.toHaveBeenCalled();
        gmail.failSend({ status: 400, body: '{}' });
        const refused = await send('background');
        const { sendAt } = present(
          host.outbox.getSnapshot().find(({ id }) => id === refused),
        );
        expect(host.outbox.getSnapshot()).toMatchObject([
          { state: 'failed' },
          { id: refused, state: 'failed' },
        ]);
        expect(posts.mock.calls).toStrictEqual([
          [
            {
              id: `outbox-notice.${refused}:${sendAt}`,
              owner: ownerOf(snapshot),
              profile: defaultProfile,
              body: 'Message wasn’t sent',
            },
          ],
        ]);
      } finally {
        host.outbox.dispose();
      }
    } finally {
      AppState.currentState = initial;
      jest.useRealTimers();
      bridge.mockRestore();
    }
  });
  /* oxlint-enable vitest/max-expects */
});
