import type { NativeAssistance } from '@private-email/mail-core/assistance';
import type { ReactNode } from 'react';

import { createInboxStore } from '@private-email/mail-core/inbox-store';
import { singleMailbox } from '@private-email/mail-core/mailboxes';
import { createPersistentInbox } from '@private-email/mail-core/persistent-inbox';
import { createSyntheticGmail } from '@private-email/mail-core/testing/gmail-mailbox';
import { createMockMailSession } from '@private-email/mail-core/testing/mock-session';
import { makeMockInboxStorage } from '@private-email/mail-core/testing/mock-storage';
import { act, fireEvent, render, screen } from '@testing-library/react-native';
import { StrictMode, useLayoutEffect } from 'react';

import { InboxProvider } from '../src/mailbox.tsx';
import { MessageBody } from '../src/message-body.tsx';
import { MessageDetail } from '../src/message-detail.tsx';
import { AssistanceContext, MessageSummary } from '../src/message-summary.tsx';

// oxlint-disable-next-line vitest/prefer-import-in-mock -- Jest's host adapter boundary.
jest.mock('../src/private-storage.ts', () => ({
  __esModule: true,
  mailboxes: undefined,
}));

// The application callback behind a rendered control, as delayed native input would invoke it.
const pressHandler = (
  element: Parameters<typeof fireEvent.press>[0],
): (() => void) => {
  let fiber = element.unstable_fiber;
  while (fiber !== null) {
    const handler = fiber.memoizedProps?.onPress;
    if (typeof handler === 'function') {
      return () => {
        handler();
      };
    }
    fiber = fiber.return;
  }
  throw new Error('Expected a rendered press handler');
};

// A native model whose answers the test releases, recording what it was asked.
function scriptedAssistance() {
  const asked: Array<{
    request: string;
    input: string;
    answer: (summary: string) => void;
  }> = [];
  const cancelled: string[] = [];
  const native: NativeAssistance = {
    availability: () => Promise.resolve('available'),
    summarize: (request, input) =>
      // oxlint-disable-next-line promise/avoid-new -- Hold the model until the test answers.
      new Promise((resolve) => {
        asked.push({ request, input, answer: resolve });
      }),
    // The reader never asks for Draft assistance.
    rewrite: () => Promise.reject(new Error('unused')),
    suggestReply: () => Promise.reject(new Error('unused')),
    cancel: (request) => {
      cancelled.push(request);
      return Promise.resolve(null);
    },
  };
  return { native, asked, cancelled };
}

// Observe the native cancellation boundary during commit, before act flushes passive effects.
function CommitObservation({
  children,
  observe,
}: {
  readonly children: ReactNode;
  readonly observe: () => void;
}) {
  useLayoutEffect(observe, [children, observe]);
  return children;
}

async function openReader(assistance: NativeAssistance) {
  const gmail = createSyntheticGmail();
  const venue = gmail.deliver({
    subject: 'Venue',
    content: { text: 'Please confirm the venue by Friday.' },
  });
  const lunch = gmail.deliver({
    subject: 'Lunch',
    content: { text: 'Lunch at noon on Tuesday?' },
  });
  const inbox = createInboxStore(gmail.native);
  await inbox.load();
  const reader = (id: string, subject: string) => (
    <AssistanceContext value={assistance}>
      <MessageBody
        inbox={inbox}
        id={id}
        subject={subject}
      />
    </AssistanceContext>
  );
  const app = await render(reader(venue, 'Venue'));
  await expect(
    screen.findByText('Please confirm the venue by Friday.'),
  ).resolves.toBeOnTheScreen();
  return {
    gmail,
    app,
    showLunch: () => app.rerender(reader(lunch, 'Lunch')),
    showVenue: (subject: string) => app.rerender(reader(venue, subject)),
  };
}

// A rendered host/store test of the reader's on-device summary. Only WebKit and the Apple model
// are substituted.
describe('on-device message summaries in the reader', () => {
  /* oxlint-disable vitest/max-expects -- Each journey proves one summary path end to end. */
  it('retires pending availability before replacement and unmount commits', async () => {
    expect.hasAssertions();
    const { native, asked, cancelled } = scriptedAssistance();
    let makeAvailable: (value: unknown) => void = () => {
      throw new Error('Expected a pending availability check');
    };
    // oxlint-disable-next-line promise/avoid-new -- Hold availability across the reader commit.
    const availability = new Promise<unknown>((resolve) => {
      makeAvailable = resolve;
    });
    const assistance = {
      ...native,
      availability: () => availability,
    };
    const source = {};
    const commits: string[][] = [];
    const observe = () => {
      commits.push([...cancelled]);
    };
    const summary = (id: string) => (
      <MessageSummary
        source={source}
        id={id}
        body="Already-local text."
      />
    );
    const reader = (children: ReactNode) => (
      <StrictMode>
        <AssistanceContext value={assistance}>
          <CommitObservation observe={observe}>{children}</CommitObservation>
        </AssistanceContext>
      </StrictMode>
    );
    const app = await render(reader(summary('first')));
    try {
      // The same store is still usable after StrictMode's setup/cleanup/setup replay.
      expect(commits).toHaveLength(2);
      await fireEvent.press(screen.getByLabelText('Summarize this message'));
      await screen.findByLabelText('Cancel summary');
      await app.rerender(reader(summary('second')));
      expect(cancelled).toHaveLength(1);
      expect(commits.at(-1)).toStrictEqual(cancelled);
      expect(screen.getByLabelText('Summarize this message')).toBeOnTheScreen();

      await fireEvent.press(screen.getByLabelText('Summarize this message'));
      await screen.findByLabelText('Cancel summary');
      await app.rerender(reader(null));
      expect(cancelled).toHaveLength(2);
      expect(commits.at(-1)).toStrictEqual(cancelled);
      await act(async () => {
        makeAvailable('available');
        await availability;
      });
      expect(asked).toHaveLength(0);
      expect(screen.queryByText('Summarizing on this device…')).toBeNull();
    } finally {
      makeAvailable('available');
      await app.unmount();
    }
  });

  it('cancels on request and discards a summary that finishes after the message changed', async () => {
    expect.hasAssertions();
    const { native, asked, cancelled } = scriptedAssistance();
    const { app, showLunch } = await openReader(native);
    try {
      await fireEvent.press(screen.getByLabelText('Summarize this message'));
      await fireEvent.press(await screen.findByLabelText('Cancel summary'));
      expect(screen.getByText('Summary cancelled.')).toBeOnTheScreen();
      expect(cancelled).toStrictEqual([asked[0]?.request]);

      await fireEvent.press(
        screen.getByLabelText('Summarize this message again'),
      );
      await screen.findByLabelText('Cancel summary');
      // The reader moves to another message before the model answers.
      await showLunch();
      await expect(
        screen.findByText('Lunch at noon on Tuesday?'),
      ).resolves.toBeOnTheScreen();
      expect(cancelled).toStrictEqual([asked[0]?.request, asked[1]?.request]);
      asked[1]?.answer('Confirm the venue by Friday.');
      await expect(
        screen.findByLabelText('Summarize this message'),
      ).resolves.toBeOnTheScreen();
      expect(screen.queryByText('Confirm the venue by Friday.')).toBeNull();
    } finally {
      await app.unmount();
    }
  });

  it('ignores a Summarize press delivered after the reader moved to another message', async () => {
    expect.hasAssertions();
    const { native, asked } = scriptedAssistance();
    const session = createMockMailSession('open-read-relaunch');
    const fixture = singleMailbox(
      createPersistentInbox(makeMockInboxStorage(), session.mail.list),
      'preview',
    );
    const reader = (id: string) => (
      <AssistanceContext value={native}>
        <InboxProvider mailboxes={fixture}>
          <MessageDetail
            mailbox="preview"
            id={id}
          />
        </InboxProvider>
      </AssistanceContext>
    );
    const app = await render(reader('studio-review'));
    try {
      const stale = pressHandler(
        await screen.findByLabelText('Summarize this message'),
      );
      await app.rerender(reader('weekend-walk'));
      await expect(
        screen.findByText('Saturday, by the river?'),
      ).resolves.toBeOnTheScreen();
      await act(() => {
        stale();
      });
      expect(asked).toHaveLength(0);
      expect(screen.getByLabelText('Summarize this message')).toBeOnTheScreen();
    } finally {
      await app.unmount();
    }
  });
  /* oxlint-enable vitest/max-expects */
});
