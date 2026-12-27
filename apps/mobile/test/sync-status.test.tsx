import { createInboxStore } from '@private-email/mail-core/inbox-store';
import { createSyntheticGmail } from '@private-email/mail-core/testing/gmail-mailbox';
import { render, screen } from '@testing-library/react-native';

import type { InboxMailbox } from '../src/private-storage.ts';

import { languageStorage } from '../src/language-storage.ts';
import { localization } from '../src/localization.ts';
import { SyncStatusCapsule } from '../src/sync-status.tsx';

const until = '2026-11-24T07:12:00Z';

// The capsule at `now` over one Gmail mailbox at its usage limit until 07:12, and others in `states`.
const pausedAt = async (
  now: number,
  ...states: Array<InboxMailbox['state']>
) => {
  const inbox = createInboxStore(createSyntheticGmail().native);
  await inbox.load();
  const ready = inbox.getSnapshot();
  if (ready.kind !== 'ready') {
    throw new Error('Expected a loaded Inbox');
  }
  const limited: InboxMailbox['state'] = {
    ...ready,
    sync: 'retry',
    limit: { until, times: 1 },
  };
  await render(
    <SyncStatusCapsule
      shown={[limited, ...states].map((state, index) => ({
        id: `mailbox-${index}`,
        provider: 'gmail',
        address: `mailbox${index}@example.invalid`,
        profile: 'default',
        inbox,
        state,
      }))}
      refreshing={false}
      now={now}
      onTryAgain={() => Promise.resolve()}
      onAuthorize={undefined}
    />,
  );
};

const paused = (...states: Array<InboxMailbox['state']>) =>
  pausedAt(Date.parse(until), ...states);

describe('sync Status capsule', () => {
  it('writes Gmail’s time with an unpadded 24-hour clock, as message rows do', async () => {
    expect.hasAssertions();
    jest.spyOn(languageStorage, 'getSettings').mockResolvedValueOnce({
      preference: null,
      language: 'en',
      locale: 'en-US-u-hc-h23',
      timeZone: 'UTC',
    });
    await localization.refresh();
    await paused();
    expect(
      screen.getByRole('button', { name: 'Gmail paused, until 7:12' }),
    ).toBeOnTheScreen();
  });

  it.each(['locked', 'failed'] as const)(
    'asks for attention, not a pause, while another mailbox’s storage is %s',
    async (kind) => {
      expect.hasAssertions();
      await paused({ kind });
      expect(
        screen.getByRole('button', { name: '2 accounts need attention' }),
      ).toBeOnTheScreen();
    },
  );

  it('offers Try Again beside locked storage only once Gmail’s time has come', async () => {
    expect.hasAssertions();
    await pausedAt(Date.parse(until) - 1, { kind: 'locked' });
    expect(
      screen.getByRole('button', { name: '2 accounts need attention' }),
    ).toBeOnTheScreen();
    expect(screen.queryByRole('button', { name: 'Try Again' })).toBeNull();
    await pausedAt(Date.parse(until), { kind: 'locked' });
    expect(screen.getByRole('button', { name: 'Try Again' })).toBeOnTheScreen();
  });
});
