import { fixtureMessages } from '@private-email/mail-core';
import { render, screen } from '@testing-library/react-native';

import { MessageRow } from '../src/inbox-rows.tsx';

const [message] = fixtureMessages;

type Node = {
  readonly props: { name?: unknown };
  readonly children: readonly (Node | string)[];
};
const symbols = (node: Node): unknown[] => [
  node.props.name,
  ...node.children.flatMap((child) =>
    typeof child === 'string' ? [] : symbols(child),
  ),
];

describe('Mac Inbox rows', () => {
  it.each([
    [true, 'Unread. Maya Chen. A little more room to think. Attachment', 1],
    [false, 'Unread. Maya Chen. A little more room to think', 0],
  ])(
    'draws a paperclip and names it only when the message has an attachment (%s)',
    async (attachment, name, paperclips) => {
      expect.hasAssertions();
      await render(
        <MessageRow
          message={{ ...message!, ...(attachment ? { attachment } : {}) }}
          mailbox={undefined}
          status={undefined}
          selected={false}
          onSelect={jest.fn()}
          now={Date.parse(message!.receivedAt)}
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
