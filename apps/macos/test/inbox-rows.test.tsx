import { fixtureMessages } from '@private-email/mail-core';
import { createInboxStore } from '@private-email/mail-core/inbox-store';
import { createSyntheticGraph } from '@private-email/mail-core/testing/graph-mailbox';
import { fireEvent, render, screen } from '@testing-library/react-native';

import { MessageRow } from '../src/inbox-rows.tsx';

const [message] = fixtureMessages;

type Node = {
  readonly props: { name?: unknown };
  readonly children: ReadonlyArray<Node | string>;
};
const symbols = (node: Node): unknown[] => [
  node.props.name,
  ...node.children.flatMap((child) =>
    typeof child === 'string' ? [] : symbols(child),
  ),
];

describe('inbox rows on Mac', () => {
  it.each([
    [
      { ...message!, attachment: true as const },
      'Unread. Maya Chen. A little more room to think. Attachment',
      1,
    ],
    [message!, 'Unread. Maya Chen. A little more room to think', 0],
  ])(
    'draws a paperclip and names it only when the message has an attachment (%#)',
    async (shown, name, paperclips) => {
      expect.hasAssertions();
      await render(
        <MessageRow
          message={shown}
          mailbox={undefined}
          status={undefined}
          selected={false}
          onSelect={jest.fn()}
          now={Date.parse(shown.receivedAt)}
        />,
      );
      const row = screen.getByRole('button', { name });
      expect(row).toBeVisible();
      expect(
        symbols(row).filter((symbol) => symbol === 'paperclip'),
      ).toHaveLength(paperclips);
    },
  );
});

type MenuNode = Parameters<typeof fireEvent.press>[0];
// The native context menu a row's button sits in.
const contextMenuOf = (element: MenuNode): MenuNode => {
  const menu = element.parent;
  if (menu === null) {
    throw new Error('Expected the row context menu');
  }
  return menu.type === 'UnwiredContextMenu' ? menu : contextMenuOf(menu);
};
const menuItem = (menu: MenuNode, title: string) => {
  const sections: ReadonlyArray<{
    items: ReadonlyArray<{ id: string; title: string }>;
  }> = menu.props.sections;
  const item = sections
    .flatMap((section) => section.items)
    .find((each) => each.title === title);
  if (item === undefined) {
    throw new Error(`Expected ${title}`);
  }
  return item;
};

// The Inbox hands each row new handlers on every render; a row that does not draw again for them
// must still run the newest.
describe('mac row handlers', () => {
  it('runs the Inbox’s latest click, menu and accessibility handlers after it renders again', async () => {
    expect.hasAssertions();
    const row = (onSelect: () => void, archive: () => void) => (
      <MessageRow
        message={message!}
        mailbox={undefined}
        status={undefined}
        selected={false}
        onSelect={onSelect}
        actions={[{ name: 'archive', label: 'Archive', run: archive }]}
        now={Date.parse(message!.receivedAt)}
      />
    );
    const [firstSelect, firstArchive, select, archive] = [
      jest.fn(),
      jest.fn(),
      jest.fn(),
      jest.fn(),
    ];
    const app = await render(row(firstSelect, firstArchive));
    await app.rerender(row(select, archive));
    const button = screen.getByRole('button', {
      name: 'Unread. Maya Chen. A little more room to think',
    });
    await fireEvent.press(button, { nativeEvent: {} });
    await fireEvent(button, 'accessibilityAction', {
      nativeEvent: { actionName: 'archive' },
    });
    const menu = contextMenuOf(button);
    const archiveItem = menuItem(menu, 'Archive');
    await fireEvent(menu, 'select', { nativeEvent: { id: archiveItem.id } });
    expect({
      select: select.mock.calls,
      archive: archive.mock.calls.length,
      earlier: [firstSelect, firstArchive].map((fn) => fn.mock.calls.length),
    }).toStrictEqual({ select: [[false]], archive: 2, earlier: [0, 0] });
  });
});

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
