import { createInboxStore } from '@private-email/mail-core/inbox-store';
import { createSyntheticGraph } from '@private-email/mail-core/testing/graph-mailbox';
import { render, screen } from '@testing-library/react-native';

import { MessageRow } from '../src/inbox-rows.tsx';

// The messages a loaded Inbox lists.
const readyMessages = (
  state: ReturnType<ReturnType<typeof createInboxStore>['getSnapshot']>,
) => (state.kind === 'ready' ? state.messages : []);

describe('outlook categories on Mac rows', () => {
  it('shows a Microsoft message’s categories before its preview, and only its preview without them', async () => {
    expect.hasAssertions();
    const graph = createSyntheticGraph({ messages: 0 });
    graph.deliver({
      subject: 'Q4 planning offsite',
      preview: 'The offsite is confirmed',
      categories: ['Travel', 'Planning'],
    });
    graph.deliver({ subject: 'Budget', preview: '', categories: ['Finance'] });
    graph.deliver({ subject: 'Laptop', preview: 'Ready for pickup' });
    const inbox = createInboxStore(graph.native, {
      provider: 'microsoft-graph',
    });
    await inbox.load();
    const listed = readyMessages(inbox.getSnapshot());
    expect(listed).toHaveLength(3);
    await render(
      <>
        {listed.map((shown) => (
          <MessageRow
            key={shown.id}
            message={shown}
            mailbox={undefined}
            status={undefined}
            selected={false}
            onSelect={jest.fn()}
            now={Date.parse(shown.receivedAt)}
          />
        ))}
      </>,
    );
    expect(
      screen.getByText('Travel · Planning — The offsite is confirmed'),
    ).toBeVisible();
    expect(screen.getByText('Finance')).toBeVisible();
    expect(screen.getByText('Ready for pickup')).toBeVisible();
    expect(
      screen.getByRole('button', {
        name: /Q4 planning offsite\. Categories: Travel, Planning$/u,
      }),
    ).toBeVisible();
  });
});
