import { ok } from 'node:assert/strict';

import { act, screen } from '@testing-library/react-native';
import * as Predicate from 'effect/Predicate';
import { Alert } from 'react-native';

interface TemplateItem {
  readonly id: string;
  readonly title: string;
  readonly subtitle?: string;
  readonly disabled?: boolean;
  readonly sections?: ReadonlyArray<{
    readonly title?: string;
    readonly items: readonly TemplateItem[];
  }>;
}
const isTemplateMenu = (
  props: unknown,
): props is {
  readonly sections: ReadonlyArray<{
    readonly title?: string;
    readonly items: readonly TemplateItem[];
  }>;
  readonly onSelect: (event: { nativeEvent: { id: string } }) => void;
} =>
  Predicate.hasProperty(props, 'sections') &&
  Predicate.hasProperty(props, 'onSelect');

// The Templates menu as the system receives it: the iPad format bar's Templates button, or on
// iPhone the Add files menu's Insert Template… submenu.
const templatesMenu = () => {
  const button = screen.queryByLabelText('Templates');
  const props: unknown = (button ?? screen.getByLabelText('Add files')).props;
  ok(isTemplateMenu(props));
  if (button !== null) {
    return props;
  }
  const submenu = props.sections
    .flatMap(({ items }) => items)
    .find(({ title }) => title === 'Insert Template…');
  ok(submenu?.sections);
  return { sections: submenu.sections, onSelect: props.onSelect };
};
// Each group as its section title alone, if it has one, then its items as their title, subtitle and
// whether they are disabled.
export const templateGroups = () =>
  templatesMenu().sections.map(({ title: heading, items }) => [
    ...(heading === undefined || heading === '' ? [] : [[heading]]),
    ...items.map(({ title, subtitle, disabled }) => [
      title,
      subtitle,
      disabled,
    ]),
  ]);
export const chooseTemplateItem = async (title: string) => {
  const { sections, onSelect } = templatesMenu();
  const item = sections
    .flatMap(({ items }) => items)
    .find((each) => each.title === title && each.disabled !== true);
  ok(item);
  await act(async () => {
    onSelect({ nativeEvent: { id: item.id } });
  });
};

// Chooses New Template from This Message… and answers the name prompt with `name`, if given.
export const saveAsTemplate = async (name?: string) => {
  const prompt = jest.spyOn(Alert, 'prompt').mockReturnValue(undefined);
  await chooseTemplateItem('New Template from This Message…');
  if (name === undefined) {
    expect(prompt).not.toHaveBeenCalled();
    prompt.mockRestore();
    return;
  }
  const [title, detail, buttons] = prompt.mock.calls[0] ?? [];
  prompt.mockRestore();
  expect([title, detail]).toStrictEqual([
    'New Template',
    'Saves this message’s subject and body, without recipients or files, as a template for this Profile.',
  ]);
  ok(Array.isArray(buttons));
  expect(buttons.map(({ text }) => text)).toStrictEqual([
    'Cancel',
    'Save Template',
  ]);
  await act(async () => {
    buttons[1]?.onPress?.(name);
  });
};
