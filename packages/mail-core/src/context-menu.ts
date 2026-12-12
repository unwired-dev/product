import type { Translate } from '@private-email/localization';

import type { Command, CommandId, CommandTarget } from './commands.ts';

import { mergeCommands } from './commands.ts';

// A context menu's items as the hosts' native menu views receive them. An action's key names what
// it does to which message or destination, so an open menu runs that action's latest callback after
// a live update, never another action, and nothing once the action is gone.
export type MenuAction = () => void | Promise<void>;

type Monogram = Readonly<{ color: string; symbol: string; letter: string }>;

// A context menu item: an action, or a submenu of further items, optionally in groups.
export type MenuItem = Readonly<{
  title: string;
  symbol: string;
  // A `#RRGGBB` color drawing the symbol, such as a swatch, on iPhone and iPad.
  symbolColor?: string;
  destructive?: boolean;
  // A second line beneath the title, and a checkmark for the chosen item.
  subtitle?: string;
  checked?: boolean;
  // On the Mac, a value such as a time trailing the title on its line, in a right-aligned column.
  detail?: string;
  // On the Mac, the key the app answers with this action, shown in the menu's shortcut column; the
  // item itself never handles it.
  shortcut?: Shortcut;
  // An action shown but unavailable now, and a spoken name fuller than its title.
  disabled?: boolean;
  accessibilityLabel?: string;
  // A Mail Profile monogram in place of the symbol: its symbol, or with none its letter, in white
  // on a circle of its hex color.
  monogram?: Monogram;
}> &
  (
    | Readonly<{ key: string; run: MenuAction }>
    | Readonly<{ items: readonly MenuItem[] }>
    | Readonly<{ sections: readonly MenuSection[] }>
  );

// A key equivalent as shown: a character, or Delete, optionally with Shift.
export type Shortcut = Readonly<{ key: string; shift?: boolean }>;

// A group of items set apart by separators; a palette shows them side by side on iPhone and iPad,
// where a title heads the group.
export type MenuSection = Readonly<{
  palette?: boolean;
  title?: string | undefined;
  items: readonly MenuItem[];
}>;

export type NativeMenuItem = Readonly<{
  id: string;
  title: string;
  symbol: string;
  symbolColor?: string | undefined;
  destructive?: boolean | undefined;
  subtitle?: string | undefined;
  checked?: boolean | undefined;
  detail?: string | undefined;
  shortcut?: Shortcut | undefined;
  disabled?: boolean | undefined;
  accessibilityLabel?: string | undefined;
  monogram?: Monogram | undefined;
  items?: readonly NativeMenuItem[];
  sections?: ReadonlyArray<
    Readonly<{ title?: string | undefined; items: readonly NativeMenuItem[] }>
  >;
}>;

// The native items, each action identified by its key, and the latest callback for each key.
export const menuState = (sections: readonly MenuSection[]) => {
  const runs = new Map<string, MenuAction>();
  const native = (item: MenuItem): NativeMenuItem => {
    const { title, symbol, destructive } = item;
    if ('run' in item) {
      runs.set(item.key, item.run);
      const {
        symbolColor,
        subtitle,
        checked,
        detail,
        shortcut,
        disabled,
        accessibilityLabel,
        monogram,
      } = item;
      return {
        id: item.key,
        title,
        symbol,
        ...(symbolColor === undefined ? {} : { symbolColor }),
        destructive,
        subtitle,
        checked,
        ...(detail === undefined ? {} : { detail }),
        ...(shortcut === undefined ? {} : { shortcut }),
        disabled,
        accessibilityLabel,
        monogram,
      };
    }
    return 'items' in item
      ? { id: '', title, symbol, items: item.items.map(native) }
      : {
          id: '',
          title,
          symbol,
          sections: item.sections.map(({ title: heading, items }) => ({
            ...(heading === undefined ? {} : { title: heading }),
            items: items.map(native),
          })),
        };
  };
  return {
    sections: sections
      .filter(({ items }) => items.length > 0)
      .map(({ palette, title, items }) => ({
        palette,
        ...(title === undefined ? {} : { title }),
        items: items.map(native),
      })),
    runs,
  };
};

// The enabled commands the mounted screens offer for one message now.
export const messageCommands = (
  commands: readonly Command[],
  target: CommandTarget,
) =>
  mergeCommands(commands).filter(
    (command) =>
      command.target?.id === target.id && command.disabled === undefined,
  );

// The keys the Mac answers for the open message, which its menus show as the frames draw them.
const shortcuts: Readonly<Partial<Record<string, Shortcut>>> = {
  reply: { key: 'r' },
  replyAll: { key: 'r', shift: true },
  forward: { key: 'f' },
  archive: { key: 'e' },
  trash: { key: 'delete' },
  pin: { key: 'l', shift: true },
  unpin: { key: 'l', shift: true },
};
const shortcutOf = (name: string) => {
  const shortcut = shortcuts[name];
  return shortcut === undefined ? {} : { shortcut };
};

// The offered commands among `entries`, in their order; a command with choices is a submenu.
const commandItems = (
  target: CommandTarget,
  commands: readonly Command[],
  entries: ReadonlyArray<readonly [CommandId, string, string]>,
): MenuItem[] =>
  entries.flatMap(([id, title, symbol]): MenuItem[] => {
    const command = commands.find((each) => each.id === id);
    if (command === undefined) {
      return [];
    }
    const { choices = [], run } = command;
    const key = `${target.id}\n${id}`;
    const enabled = choices.filter((choice) => choice.disabled === undefined);
    if (enabled.length > 0) {
      return [
        {
          title,
          symbol,
          items: enabled.map((choice) => ({
            key: `${key}\n${choice.id}`,
            title: choice.title,
            symbol: choice.icon ?? 'folder',
            run: choice.run,
          })),
        },
      ];
    }
    return run === undefined
      ? []
      : [
          {
            key,
            title,
            symbol,
            destructive: id === 'trash',
            ...shortcutOf(id),
            run,
          },
        ];
  });

// The enabled commands for the open message, in the reader menu's fixed groups.
export const messageContextMenu = (
  t: Translate,
  target: CommandTarget,
  commands: readonly Command[],
): readonly MenuSection[] => {
  const items = (
    entries: ReadonlyArray<readonly [CommandId, string, string]>,
  ) => commandItems(target, commands, entries);
  return [
    {
      palette: true,
      items: items([
        ['reply', t('contextMenu.reply'), 'arrowshape.turn.up.left'],
        ['replyAll', t('contextMenu.replyAll'), 'arrowshape.turn.up.left.2'],
        ['forward', t('contextMenu.forward'), 'arrowshape.turn.up.right'],
      ]),
    },
    {
      items: items([
        ['read', t('contextMenu.read'), 'envelope.open'],
        ['unread', t('contextMenu.unread'), 'envelope.badge'],
        ['pin', t('contextMenu.pin'), 'pin'],
        ['unpin', t('contextMenu.unpin'), 'pin.slash'],
      ]),
    },
    {
      items: items([
        ['restore', t('contextMenu.restore'), 'tray.and.arrow.down'],
        ['move', t('contextMenu.moveTo'), 'folder'],
        ['trash', t('contextMenu.trash'), 'trash'],
      ]),
    },
  ];
};

// The row's supported organizing actions, with Delete last and Spam omitted. Keys carry the
// listed message, so a recycled row never runs an action for the message it showed before.
export const rowContextMenu = (
  t: Translate,
  message: string,
  actions: ReadonlyArray<Readonly<{ name: string; run: MenuAction }>>,
): readonly MenuSection[] => {
  const menuItems = (
    entries: ReadonlyArray<readonly [string, string, string]>,
  ): MenuItem[] =>
    entries.flatMap(([name, title, symbol]) => {
      const action = actions.find((each) => each.name === name);
      return action === undefined
        ? []
        : [
            {
              key: `${message}\n${name}`,
              title,
              symbol,
              destructive: name === 'trash',
              ...shortcutOf(name),
              run: action.run,
            },
          ];
    });
  return [
    {
      items: menuItems([
        ['archive', t('contextMenu.archive'), 'archivebox'],
        ['restore', t('contextMenu.restore'), 'tray.and.arrow.down'],
      ]),
    },
    {
      items: menuItems([
        ['read', t('contextMenu.read'), 'envelope.open'],
        ['unread', t('contextMenu.unread'), 'envelope.badge'],
        ['pin', t('contextMenu.pin'), 'pin'],
        ['unpin', t('contextMenu.unpin'), 'pin.slash'],
      ]),
    },
    { items: menuItems([['trash', t('contextMenu.trash'), 'trash']]) },
  ];
};

// The row menu of the message open in the reader: the reader's Reply, Reply All and Forward first,
// then the row's organizing actions with the reader's Move to… after Archive.
export const readerRowMenu = (
  t: Translate,
  [organize, ...rest]: readonly MenuSection[],
  reader: Readonly<{ target: CommandTarget; commands: readonly Command[] }>,
): readonly MenuSection[] => {
  const offered = (
    entries: ReadonlyArray<readonly [CommandId, string, string]>,
  ) => commandItems(reader.target, reader.commands, entries);
  return [
    {
      palette: true,
      items: offered([
        ['reply', t('contextMenu.reply'), 'arrowshape.turn.up.left'],
        ['replyAll', t('contextMenu.replyAll'), 'arrowshape.turn.up.left.2'],
        ['forward', t('contextMenu.forward'), 'arrowshape.turn.up.right'],
      ]),
    },
    {
      items: [
        ...(organize?.items ?? []),
        ...offered([['move', t('contextMenu.moveTo'), 'folder']]),
      ],
    },
    ...rest,
  ];
};
