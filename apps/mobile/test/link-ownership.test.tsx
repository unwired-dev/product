import { createImapInbox } from '@private-email/mail-core/imap-inbox';
import { createInboxStore } from '@private-email/mail-core/inbox-store';
import { createSyntheticGmail } from '@private-email/mail-core/testing/gmail-mailbox';
import { createSyntheticImap } from '@private-email/mail-core/testing/imap-mailbox';
import { act, fireEvent, render, screen } from '@testing-library/react-native';
import { setStringAsync } from 'expo-clipboard';
import { useLayoutEffect } from 'react';
import { Linking } from 'react-native';

import { ImapMessageBody } from '../src/imap-message-body.tsx';
import {
  GmailMessageBody,
  LinkConfirmationProvider,
  openLink,
  QuotedHistoryContext,
} from '../src/message-body.tsx';

// oxlint-disable-next-line vitest/prefer-import-in-mock -- Jest requires string module names.
jest.mock('expo-clipboard', () => ({ setStringAsync: jest.fn() }));

// Capture the application callback through the same composite-fiber boundary as fireEvent.
// Host nodes expose responder handlers rather than the Pressable's onPress prop.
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

function CommitProbe({ inspect }: { readonly inspect: () => void }) {
  useLayoutEffect(inspect, [inspect]);
  return null;
}

const oldHref = 'https://phish.invalid/private?ticket=synthetic-secret';
const view = (store: ReturnType<typeof createInboxStore>, id: string) => (
  <LinkConfirmationProvider
    inbox={store}
    ids={[id]}>
    <GmailMessageBody
      inbox={store}
      id={id}
    />
  </LinkConfirmationProvider>
);

const linkMailbox = (
  provider: 'gmail' | 'imap',
  address = 'alex@example.invalid',
) => {
  if (provider === 'imap') {
    const native = createSyntheticImap({ address });
    return {
      store: createImapInbox(native.native),
      deliver: (html: string) =>
        `7.${native.deliver('INBOX', {
          subject: 'Synthetic link message',
          raw: `Content-Type: text/html; charset=utf-8\r\n\r\n${html}`,
        })}.INBOX`,
    };
  }
  const native = createSyntheticGmail({ address });
  return {
    store: createInboxStore(native.native),
    deliver: (html: string) => native.deliver({ content: { html } }),
  };
};

const reader = (store: ReturnType<typeof linkMailbox>['store'], id: string) =>
  'openFolder' in store ? (
    <ImapMessageBody
      inbox={store}
      id={id}
    />
  ) : (
    <GmailMessageBody
      inbox={store}
      id={id}
    />
  );

// These are rendered host/store tests. Only WebKit and the native clipboard/opener are substituted.
describe('queued message link privacy', () => {
  it('retires quoted links, confirmation and renderer failures when history is collapsed', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail();
    const id = gmail.deliver({
      at: Date.UTC(2020, 0, 1),
      content: {
        html: `<p>New reply.</p><div class="gmail_quote"><a href="${oldHref}">https://bank.invalid</a></div>`,
      },
    });
    const store = createInboxStore(gmail.native);
    await store.load();
    await render(
      <QuotedHistoryContext value="collapsible">
        {view(store, id)}
      </QuotedHistoryContext>,
    );
    await fireEvent.press(
      await screen.findByRole('button', { name: 'Show Quoted Text' }),
    );
    const link = await screen.findByRole('link', {
      name: 'https://bank.invalid',
    });
    const queuedPress = pressHandler(link);
    const queuedNavigation =
      screen.getByTestId('message-webview').props.onShouldStartLoadWithRequest;
    const queuedFailure = screen.getByTestId('message-webview').props.onError;
    // The system alert is modal, so collapsing arrives as input queued before it opened.
    const queuedHide = pressHandler(
      screen.getByRole('button', { name: 'Hide Quoted Text' }),
    );
    await fireEvent.press(link);
    expect(screen.getByText(oldHref, { exact: false })).toBeVisible();
    await act(() => {
      queuedHide();
    });
    await act(() => {
      queuedPress();
      queuedNavigation({
        url: 'about:blank#unwired-link-0',
        navigationType: 'click',
      });
      queuedFailure();
    });
    expect(screen.queryByText(oldHref, { exact: false })).toBeNull();
    expect(screen.getByTestId('message-webview').props.source.html).toContain(
      'New reply.',
    );
  });

  // #2909: the system can close the alert without a choice; the link it asked about goes with it,
  // so choosing a link again asks again.
  it('asks again after the system closes the confirmation without a choice', async () => {
    expect.hasAssertions();
    const open = jest.spyOn(Linking, 'openURL').mockResolvedValue(undefined);
    const gmail = createSyntheticGmail();
    const id = gmail.deliver({
      at: Date.UTC(2020, 0, 1),
      content: {
        html: '<a href="https://garden.invalid/plan">garden plan</a>',
      },
    });
    const store = createInboxStore(gmail.native);
    await store.load();
    const app = await render(view(store, id));
    try {
      const link = await screen.findByRole('link', { name: 'garden plan' });
      await fireEvent.press(link);
      await fireEvent(
        screen.getByTestId('link-confirmation'),
        'accessibilityEscape',
      );
      expect(screen.queryByTestId('link-confirmation')).toBeNull();
      await fireEvent.press(link);
      await fireEvent.press(screen.getByRole('button', { name: 'Open Link' }));
      expect(open.mock.calls).toStrictEqual([['https://garden.invalid/plan']]);
    } finally {
      await app.unmount();
      open.mockRestore();
    }
  });

  it.each(['forget', 'message', 'account', 'unmount'] as const)(
    'never reveals queued keyboard or WebKit links after %s',
    async (transition) => {
      expect.hasAssertions();
      const open = jest.spyOn(Linking, 'openURL').mockResolvedValue(undefined);
      const copy = jest.mocked(setStringAsync).mockResolvedValue(true);
      const gmail = createSyntheticGmail();
      const id = gmail.deliver({
        at: Date.UTC(2020, 0, 1),
        content: { html: `<a href="${oldHref}">https://bank.invalid</a>` },
      });
      const next = gmail.deliver({
        at: Date.UTC(2020, 0, 1),
        content: { html: '<p>Another message</p>' },
      });
      const store = createInboxStore(gmail.native);
      const other = createSyntheticGmail({
        address: 'another@example.invalid',
      });
      const otherId = other.deliver({
        at: Date.UTC(2020, 0, 1),
        content: { html: '<p>Another owner</p>' },
      });
      const otherStore = createInboxStore(other.native);
      await store.load();
      await otherStore.load();
      const app = await render(view(store, id));
      try {
        const link = await screen.findByRole('link', {
          name: 'https://bank.invalid',
        });
        const queuedPress = pressHandler(link);
        const queuedNavigation =
          screen.getByTestId('message-webview').props
            .onShouldStartLoadWithRequest;
        await fireEvent.press(link);
        expect(screen.getByText(oldHref, { exact: false })).toBeVisible();
        const queuedCopy = pressHandler(
          screen.getByRole('button', { name: 'Copy Link' }),
        );
        const queuedProceed = pressHandler(
          screen.getByRole('button', { name: 'Proceed' }),
        );
        const transitions = {
          forget: async () => {
            await act(() => store.forget());
          },
          message: async () => {
            await app.rerender(view(store, next));
          },
          account: async () => {
            await app.rerender(view(otherStore, otherId));
          },
          unmount: async () => {
            await app.rerender(
              <LinkConfirmationProvider
                inbox={store}
                ids={[id]}>
                {null}
              </LinkConfirmationProvider>,
            );
          },
        };
        await transitions[transition]();
        expect(screen.queryByText(oldHref, { exact: false })).toBeNull();
        await act(() => {
          queuedPress();
          queuedNavigation({
            url: 'about:blank#unwired-link-0',
            navigationType: 'click',
          });
        });
        expect({
          url: screen.queryByText(oldHref, { exact: false }),
          copy: screen.queryByRole('button', { name: 'Copy Link' }),
          proceed: screen.queryByRole('button', { name: 'Proceed' }),
        }).toStrictEqual({ url: null, copy: null, proceed: null });
        await act(() => {
          queuedCopy();
          queuedProceed();
        });
        expect({
          copied: copy.mock.calls,
          opened: open.mock.calls,
        }).toStrictEqual({ copied: [], opened: [] });
      } finally {
        await app.unmount();
        copy.mockRestore();
        open.mockRestore();
      }
    },
  );
});

// A layout probe observes the committed host tree and delivers queued input before passive
// retainMessage cleanup. Awaiting rerender alone would erase this regression window.
describe.each(['gmail', 'imap'] as const)(
  '%s message link ownership at commit',
  (provider) => {
    it.each(['message', 'account'] as const)(
      'hides the old destination and rejects queued input before passive cleanup after %s changes',
      async (transition) => {
        expect.hasAssertions();
        const open = jest
          .spyOn(Linking, 'openURL')
          .mockResolvedValue(undefined);
        const copy = jest.mocked(setStringAsync).mockResolvedValue(true);
        const mailbox = linkMailbox(provider);
        const id = mailbox.deliver(
          `<a href="${oldHref}">https://bank.invalid</a>`,
        );
        const next = mailbox.deliver('<p>Another message</p>');
        const { store } = mailbox;
        const other = linkMailbox(provider, 'another@example.invalid');
        const sameId = other.deliver('<p>Another owner</p>');
        const otherStore = other.store;
        await store.load();
        await otherStore.load();
        const app = await render(
          <LinkConfirmationProvider
            inbox={store}
            ids={[id]}>
            {reader(store, id)}
            <CommitProbe inspect={() => undefined} />
          </LinkConfirmationProvider>,
        );
        try {
          expect(sameId).toBe(id);
          const queuedPress = pressHandler(
            await screen.findByRole('link', {
              name: 'https://bank.invalid',
            }),
          );
          const queuedNavigation =
            screen.getByTestId('message-webview').props
              .onShouldStartLoadWithRequest;
          await fireEvent.press(
            screen.getByRole('link', {
              name: 'https://bank.invalid',
            }),
          );
          const queuedCopy = pressHandler(
            screen.getByRole('button', { name: 'Copy Link' }),
          );
          const queuedProceed = pressHandler(
            screen.getByRole('button', { name: 'Proceed' }),
          );
          const observations: Array<{ href: boolean; retained: boolean }> = [];
          const replacement = {
            message: { store, id: next },
            account: { store: otherStore, id: sameId },
          }[transition];
          await app.rerender(
            <LinkConfirmationProvider
              inbox={replacement.store}
              ids={[replacement.id]}>
              {reader(replacement.store, replacement.id)}
              <CommitProbe
                inspect={() => {
                  observations.push({
                    href: JSON.stringify(app.toJSON()).includes(oldHref),
                    retained: store.messageBody(id)?.kind === 'ready',
                  });
                  queuedPress();
                  queuedNavigation({
                    url: 'about:blank#unwired-link-0',
                    navigationType: 'click',
                  });
                  queuedCopy();
                  queuedProceed();
                }}
              />
            </LinkConfirmationProvider>,
          );
          expect({
            observations,
            copied: copy.mock.calls,
            opened: open.mock.calls,
          }).toStrictEqual({
            observations: [{ href: false, retained: true }],
            copied: [],
            opened: [],
          });
          expect(screen.queryByText(oldHref, { exact: false })).toBeNull();
        } finally {
          await app.unmount();
          copy.mockRestore();
          open.mockRestore();
        }
      },
    );
  },
);

// #3628: the system receives web, mail and telephone addresses only, whatever reaches the sink.
describe('opening a link', () => {
  it('hands the system web, mail and telephone addresses and nothing else', async () => {
    expect.hasAssertions();
    const open = jest.spyOn(Linking, 'openURL').mockResolvedValue(undefined);
    try {
      for (const href of [
        'https://garden.invalid/plan',
        'http://garden.invalid/',
        'mailto:ana@example.invalid',
        'tel:+420123456789',
        'javascript:alert(1)',
        'file:///etc/hosts',
        'shareddocuments:///Downloads/notes.txt',
        'data:text/html,hello',
        'x-apple.systempreferences:com.apple.preference.security',
      ]) {
        await openLink(href);
      }
      expect(open.mock.calls).toStrictEqual([
        ['https://garden.invalid/plan'],
        ['http://garden.invalid/'],
        ['mailto:ana@example.invalid'],
        ['tel:+420123456789'],
      ]);
    } finally {
      open.mockRestore();
    }
  });
});
