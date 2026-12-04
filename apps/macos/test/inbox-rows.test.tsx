import { fixtureMessages } from '@private-email/mail-core';
import { render, screen } from '@testing-library/react-native';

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
