import type { StoredMailTemplate } from '@private-email/mail-core/mail-templates';
import type {
  BlockKind,
  DisplayLine,
  Link,
  Mark,
  Selection,
  SemanticDocument,
} from '@private-email/mail-core/semantic-document';
import type { ReactNode } from 'react';
import type {
  ColorValue,
  NativeSyntheticEvent,
  TextStyle,
  ViewProps,
} from 'react-native';

import { vettedHref } from '@private-email/mail-core/link-inspection';
import {
  formatStyleOf,
  isLinkText,
} from '@private-email/mail-core/semantic-document';
import { radius, spacing } from '@private-email/mail-core/theme';
import { useContext, useLayoutEffect, useRef, useState } from 'react';
import {
  processColor,
  requireNativeComponent,
  RootTagContext,
  StyleSheet,
  Text,
  TextInput,
  useColorScheme,
  View,
} from 'react-native';

import {
  Button,
  Popover,
  ToolbarButton,
  useOutcomeAnnouncement,
} from './design.tsx';
import { Label } from './label.tsx';
import { useLocalization } from './localization.ts';
import { windowHost } from './settings-window-client.ts';
import { textStyles, usePalette } from './theme.ts';

const styles = StyleSheet.create({
  // The "Link Editor" popover frame.
  linkPopover: { width: 340, gap: 10, padding: 14 },
  // The popover glass darkens over a dark window behind it, where the hint would fail contrast;
  // the panel surface, nearly opaque, keeps it readable (#1794).
  linkBacking: { ...StyleSheet.absoluteFill, opacity: 0.92 },
  linkField: { flexDirection: 'row', alignItems: 'center', gap: spacing.s },
  linkLabel: { ...textStyles.body, width: 36 },
  linkInput: {
    ...textStyles.body,
    flex: 1,
    height: 26,
    paddingHorizontal: spacing.s,
    borderRadius: radius.control,
  },
  linkActions: {
    flexDirection: 'row',
    justifyContent: 'flex-end',
    gap: spacing.s,
  },
  // The frame's Text Style sits 24pt in and draws its symbol 8pt inside that; AppKit's borderless
  // pop-up draws it 3pt in.
  formatBar: {
    flexDirection: 'row',
    flexWrap: 'wrap',
    alignItems: 'center',
    gap: spacing.xs,
    paddingLeft: 29,
    paddingRight: spacing.l,
    paddingVertical: spacing.xs,
    borderTopWidth: StyleSheet.hairlineWidth,
    borderBottomWidth: StyleSheet.hairlineWidth,
  },
  divider: { width: StyleSheet.hairlineWidth, height: 16, marginHorizontal: 2 },
  // AppKit's regular pop-up is 24pt tall and 49pt wider than its title, for insets and chevrons.
  // Its 28pt target overhangs the 24pt line by 2pt on each side.
  popUp: {
    height: 28,
    marginVertical: -2,
    flexShrink: 1,
    justifyContent: 'center',
  },
  pullDown: { width: 46 },
  fieldPopUp: { flex: 1 },
  toolbarPullDown: { width: 32, marginVertical: 0 },
  popUpSizing: { opacity: 0, paddingHorizontal: 25 },
  // A titled pull-down also draws its symbol, about 20pt with its gap, before the title.
  symbolSizing: { paddingLeft: 45 },
  // Without a bezel AppKit insets the title 3pt, or the symbol 3pt and the title 25pt, and draws
  // its chevrons just after the title. A Settings value leaves 7pt after them, which centres them
  // where the frames centre theirs; Text Style keeps AppKit's own fit. Its 28pt target takes a 20pt
  // line.
  inlinePopUp: { height: 28, marginVertical: -4 },
  inlineSizing: { paddingLeft: 3, paddingRight: spacing.xxl },
  inlineSymbolSizing: { paddingLeft: 25, paddingRight: 17 },
  // AppKit's split button is 75pt wider than its label, for the symbol, insets and arrow, and
  // 14pt more than a name beside the arrow.
  split: { flexDirection: 'row' },
  splitSizing: { paddingLeft: 56, paddingRight: 19 },
  splitMenuSizing: { paddingLeft: 14, paddingRight: 0 },
});

export const kindStyles: Record<BlockKind, TextStyle> = {
  paragraph: {},
  heading1: { fontSize: 26, lineHeight: 34, fontWeight: '700' },
  heading2: { fontSize: 22, lineHeight: 30, fontWeight: '700' },
  heading3: { fontSize: 19, lineHeight: 28, fontWeight: '600' },
  bulleted: {},
  numbered: {},
  quote: { fontStyle: 'italic' },
  code: { fontFamily: 'Menlo' },
};

const decorations = {
  underline: 'underline',
  strikethrough: 'line-through',
  both: 'underline line-through',
} as const;

// Linked text shows underlined, as the Link Editor frames draw it.
export const markStyle = (
  marks: readonly Mark[] = [],
  linked = false,
): TextStyle => {
  const underline = linked || marks.includes('underline');
  const strikethrough = marks.includes('strikethrough');
  let decoration: (typeof decorations)[keyof typeof decorations] | undefined =
    undefined;
  if (underline && strikethrough) {
    decoration = decorations.both;
  } else if (underline) {
    decoration = decorations.underline;
  } else if (strikethrough) {
    decoration = decorations.strikethrough;
  }
  return {
    ...(marks.includes('bold') ? { fontWeight: '700' } : {}),
    ...(marks.includes('italic') ? { fontStyle: 'italic' } : {}),
    ...(marks.includes('code') ? { fontFamily: 'Menlo' } : {}),
    ...(decoration === undefined ? {} : { textDecorationLine: decoration }),
  };
};

// Where the text view leaves the selection, without reporting it, when JavaScript replaces its
// text (RCTTextInputComponentView's _setAttributedString on macOS): a caret stays as far from the
// end, or goes to the end; a selection stays while it fits, else collapses to the end.
export const keptByTextView = (
  at: Selection,
  before: number,
  after: number,
): Selection => {
  if (at.start !== at.end) {
    return at.end <= after ? at : { start: after, end: after };
  }
  const caret = after - before + at.start;
  return caret < 0
    ? { start: after, end: after }
    : { start: caret, end: caret };
};

// A signature editor's lines as a text view's children, one per block, with `linkColor` on links.
export function DisplayLines({
  lines,
  linkColor,
}: {
  readonly lines: readonly DisplayLine[];
  readonly linkColor?: ColorValue | undefined;
}) {
  const appearance = useColorScheme() === 'dark' ? 'dark' : 'light';
  // fallow-ignore-next-line code-duplication -- Mobile keeps its own copy: the apps share no UI package.
  return lines.map((line, index) => (
    <Text
      // oxlint-disable-next-line react/no-array-index-key -- Blocks are positional.
      key={index}
      style={[
        kindStyles[line.kind],
        line.align === undefined ? null : { textAlign: line.align },
      ]}>
      {line.marker}
      {line.spans.map((span, at) => (
        <Text
          // oxlint-disable-next-line react/no-array-index-key -- Spans are positional.
          key={at}
          style={[
            markStyle(span.marks, 'link' in span),
            'link' in span && linkColor !== undefined
              ? { color: linkColor }
              : null,
            formatStyleOf(span, appearance),
          ]}>
          {span.text}
        </Text>
      ))}
      {index < lines.length - 1 ? '\n' : ''}
    </Text>
  ));
}

type MarkName = `drafts.marks.${Mark}`;
const markControls: ReadonlyArray<readonly [Mark, MarkName]> = [
  ['bold', 'drafts.marks.bold'],
  ['italic', 'drafts.marks.italic'],
  ['underline', 'drafts.marks.underline'],
  ['strikethrough', 'drafts.marks.strikethrough'],
  ['code', 'drafts.marks.code'],
];

// The format bar's SF Symbols for each mark, and the block kinds its Text Style menu offers.
const markIcons: Readonly<Record<Mark, string>> = {
  bold: 'bold',
  italic: 'italic',
  underline: 'underline',
  strikethrough: 'strikethrough',
  code: 'chevron.left.forwardslash.chevron.right',
};
const blockNames = {
  paragraph: 'drafts.blocks.body',
  heading1: 'drafts.blocks.heading1',
  heading2: 'drafts.blocks.heading2',
  heading3: 'drafts.blocks.heading3',
  bulleted: 'drafts.blocks.bulleted',
  numbered: 'drafts.blocks.numbered',
  quote: 'drafts.blocks.quote',
  code: 'drafts.blocks.code',
} as const satisfies Record<BlockKind, string>;
// Outdent and Indent, after the list buttons.
export type IndentDirection = 'outdent' | 'indent';
const indentControls = [
  ['outdent', 'decrease.indent', 'drafts.outdent'],
  ['indent', 'increase.indent', 'drafts.indent'],
] as const;
const textStyleKinds: readonly BlockKind[] = [
  'paragraph',
  'heading1',
  'heading2',
  'heading3',
  'quote',
  'code',
];

// One item of a control's native menu; its key names the command, so a choice runs the latest
// callback for that key while the control is mounted, and nothing once the item is gone. An item
// without `run` is a heading, or opens the submenu of its `items` or of its `sections`, groups of
// items set apart by separators.
export type PopUpItem = Readonly<{
  key: string;
  title: string;
  // A second line AppKit shows under the title.
  subtitle?: string | undefined;
  // A value AppKit shows after the title, on the same line at the menu's trailing edge.
  detail?: string;
  accessibilityLabel?: string;
  // An SF Symbol beside the title, in its own color when given.
  symbol?: string;
  symbolColor?: ColorValue;
  checked?: boolean;
  disabled?: boolean;
  // A disabled heading AppKit draws as the menu's section header.
  header?: boolean;
  destructive?: boolean;
  run?: () => void;
  items?: readonly PopUpItem[];
  sections?: ReadonlyArray<Readonly<{ items: readonly PopUpItem[] }>>;
}>;

type NativePopUpItem = Omit<
  PopUpItem,
  'key' | 'run' | 'symbolColor' | 'items' | 'sections'
> & {
  readonly id: string;
  readonly symbolColor?: ReturnType<typeof processColor>;
  readonly items?: readonly NativePopUpItem[];
  readonly sections?: ReadonlyArray<{ readonly items: NativePopUpItem[] }>;
};

const nativeItems = (items: readonly PopUpItem[]): NativePopUpItem[] =>
  items.map(
    ({ key, run: _run, symbolColor, items: submenu, sections, ...item }) => ({
      ...item,
      id: key,
      ...(symbolColor === undefined
        ? {}
        : { symbolColor: processColor(symbolColor) }),
      ...(submenu === undefined ? {} : { items: nativeItems(submenu) }),
      ...(sections === undefined
        ? {}
        : {
            sections: sections.map((section) => ({
              items: nativeItems(section.items),
            })),
          }),
    }),
  );

const enabledItems = (items: readonly PopUpItem[]): PopUpItem[] =>
  items.flatMap((item) =>
    item.disabled === true
      ? []
      : [
          item,
          ...enabledItems([
            ...(item.items ?? []),
            ...(item.sections ?? []).flatMap((section) => section.items),
          ]),
        ],
  );

const NativePopUpButton = requireNativeComponent<
  ViewProps & {
    readonly sections: ReadonlyArray<{ readonly items: NativePopUpItem[] }>;
    readonly text: string | undefined;
    readonly symbol: string | undefined;
    readonly pullsDown: boolean;
    readonly toolbar: boolean;
    readonly borderless: boolean;
    readonly label: string;
    readonly destructiveColor: ReturnType<typeof processColor>;
    readonly enabled: boolean;
    readonly onSelect: (event: NativeSyntheticEvent<{ id: string }>) => void;
  }
>('UnwiredPopUpButton');

// AppKit draws, focuses and opens the control. Icon controls default to pull-downs; a selected
// choice can retain its icon as a pop-up. A choice runs the latest item while mounted.
export function PopUp({
  label,
  accessibilityLabel,
  icon,
  pullsDown,
  variant = 'compact',
  disabled = false,
  items,
  sections,
}: {
  readonly label?: string;
  readonly accessibilityLabel: string;
  readonly icon?: string | undefined;
  readonly pullsDown?: boolean;
  // A reader toolbar's pull-down is a symbol-only 32×28 button beside the toolbar's others; an
  // inline pop-up, a Settings row's value or the format bar's Text Style, has no bezel.
  readonly variant?: 'compact' | 'field' | 'inline' | 'toolbar';
  readonly disabled?: boolean;
  readonly items?: readonly PopUpItem[];
  // Groups of items set apart by separators, in place of `items`.
  readonly sections?: ReadonlyArray<Readonly<{ items: readonly PopUpItem[] }>>;
}) {
  const colors = usePalette();
  const groups = sections ?? [{ items: items ?? [] }];
  const shown = groups.flatMap((section) => section.items);
  const latest = useRef(shown);
  useLayoutEffect(() => {
    latest.current = disabled ? [] : shown;
    return () => {
      latest.current = [];
    };
  });
  return (
    <View
      style={[
        styles.popUp,
        label === undefined ? styles.pullDown : null,
        variant === 'field' ? styles.fieldPopUp : null,
        variant === 'toolbar' ? styles.toolbarPullDown : null,
        variant === 'inline' ? styles.inlinePopUp : null,
      ]}>
      {/* The hidden label sizes the pop-up, which AppKit draws over it. */}
      {label === undefined ? null : (
        <Text
          numberOfLines={1}
          style={[
            textStyles.body,
            styles.popUpSizing,
            icon === undefined ? null : styles.symbolSizing,
            variant === 'inline' &&
              styles[
                icon === undefined ? 'inlineSizing' : 'inlineSymbolSizing'
              ],
          ]}>
          {label}
        </Text>
      )}
      {/* The accessibility props serve Testing Library; VoiceOver reads the AppKit pop-up. */}
      <NativePopUpButton
        accessible
        accessibilityLabel={accessibilityLabel}
        accessibilityRole="button"
        accessibilityState={{ disabled }}
        accessibilityValue={label === undefined ? undefined : { text: label }}
        destructiveColor={processColor(colors.statusDestructive)}
        enabled={!disabled}
        pullsDown={pullsDown ?? icon !== undefined}
        toolbar={variant === 'toolbar'}
        borderless={variant === 'inline'}
        sections={groups.map((section) => ({
          items: nativeItems(section.items),
        }))}
        label={accessibilityLabel}
        onSelect={({ nativeEvent }) => {
          enabledItems(latest.current)
            .find((item) => item.key === nativeEvent.id)
            ?.run?.();
        }}
        style={StyleSheet.absoluteFill}
        symbol={icon}
        text={label}
      />
    </View>
  );
}

const NativeSplitButton = requireNativeComponent<
  ViewProps & {
    readonly sections: ReadonlyArray<{ readonly items: NativePopUpItem[] }>;
    readonly text: string;
    readonly symbol: string;
    readonly menuText: string | undefined;
    readonly label: string;
    readonly menuLabel: string;
    readonly destructiveColor: ReturnType<typeof processColor>;
    readonly enabled: boolean;
    readonly onPress: () => void;
    readonly onSelect: (event: NativeSyntheticEvent<{ id: string }>) => void;
  }
>('UnwiredSplitButton');

// AppKit draws, focuses and tracks a split button: its label runs `onPress` and its arrow, which
// can name a choice, opens the items. A press or choice runs the latest callback while mounted.
export function SplitButton({
  label,
  accessibilityLabel,
  icon,
  onPress,
  menuText,
  menuAccessibilityLabel,
  items,
}: {
  readonly label: string;
  readonly accessibilityLabel: string;
  readonly icon: string;
  readonly onPress: () => void;
  readonly menuText?: string | undefined;
  readonly menuAccessibilityLabel: string;
  readonly items: readonly PopUpItem[];
}) {
  const colors = usePalette();
  const latest = useRef({ onPress, items });
  useLayoutEffect(() => {
    latest.current = { onPress, items };
    return () => {
      latest.current = { onPress: () => undefined, items: [] };
    };
  });
  return (
    <View style={[styles.popUp, styles.split]}>
      {/* The hidden labels size the control, which AppKit draws over them. */}
      <Text
        numberOfLines={1}
        style={[textStyles.body, styles.popUpSizing, styles.splitSizing]}>
        {label}
      </Text>
      {menuText === undefined ? null : (
        <Text
          numberOfLines={1}
          style={[textStyles.body, styles.popUpSizing, styles.splitMenuSizing]}>
          {menuText}
        </Text>
      )}
      {/* The accessibility props serve Testing Library; VoiceOver reads the AppKit segments. */}
      <NativeSplitButton
        accessible
        accessibilityLabel={accessibilityLabel}
        accessibilityRole="button"
        destructiveColor={processColor(colors.statusDestructive)}
        enabled
        sections={[{ items: nativeItems(items) }]}
        text={label}
        symbol={icon}
        menuText={menuText}
        label={accessibilityLabel}
        menuLabel={menuAccessibilityLabel}
        onPress={() => {
          latest.current.onPress();
        }}
        onSelect={({ nativeEvent }) => {
          enabledItems(latest.current.items)
            .find((item) => item.key === nativeEvent.id)
            ?.run?.();
        }}
        style={StyleSheet.absoluteFill}
      />
    </View>
  );
}

// Presentation owns the menu; the editor supplies semantic commands and composes its other actions.
export function ComposerActions({
  disabled,
  onDiscard,
}: {
  readonly disabled: boolean;
  readonly onDiscard: () => void;
}) {
  const { t } = useLocalization();
  return (
    <PopUp
      accessibilityLabel={t('drafts.actions')}
      icon="ellipsis"
      disabled={disabled}
      items={[
        {
          key: 'discard',
          title: t('drafts.discard'),
          destructive: true,
          disabled,
          run: onDiscard,
        },
      ]}
    />
  );
}

export function FormatBar({
  active,
  kind,
  indents,
  disabled,
  onBlock,
  onIndent,
  onMark,
  children,
}: {
  readonly active: readonly Mark[];
  readonly kind: BlockKind;
  // Outdent and Indent, after the list buttons, when the composer offers them: which of them the
  // selected list items allow.
  readonly indents?: Readonly<Record<IndentDirection, boolean>>;
  readonly disabled: boolean;
  readonly onBlock: (kind: BlockKind) => void;
  readonly onIndent?: (direction: IndentDirection) => void;
  readonly onMark: (mark: Mark) => void;
  readonly children: ReactNode;
}) {
  const colors = usePalette();
  const { t } = useLocalization();
  return (
    <View
      accessibilityLabel={t('drafts.formatting')}
      accessibilityRole="toolbar"
      style={[styles.formatBar, { borderColor: colors.separator }]}>
      <PopUp
        accessibilityLabel={t('drafts.textStyle')}
        disabled={disabled}
        icon="textformat"
        pullsDown={false}
        variant="inline"
        label={t(blockNames[kind])}
        items={textStyleKinds.map((value) => ({
          key: value,
          title: t(blockNames[value]),
          checked: kind === value,
          disabled,
          run: () => {
            onBlock(value);
          },
        }))}
      />
      <View style={[styles.divider, { backgroundColor: colors.separator }]} />
      {markControls.map(([mark, name]) => (
        <ToolbarButton
          key={mark}
          disabled={disabled}
          icon={markIcons[mark]}
          label={t(name)}
          selected={active.includes(mark)}
          onPress={() => {
            onMark(mark);
          }}
        />
      ))}
      <View style={[styles.divider, { backgroundColor: colors.separator }]} />
      <ToolbarButton
        disabled={disabled}
        icon="list.bullet"
        label={t('drafts.blocks.bulleted')}
        selected={kind === 'bulleted'}
        onPress={() => {
          onBlock('bulleted');
        }}
      />
      <ToolbarButton
        disabled={disabled}
        icon="list.number"
        label={t('drafts.blocks.numbered')}
        selected={kind === 'numbered'}
        onPress={() => {
          onBlock('numbered');
        }}
      />
      {onIndent === undefined
        ? null
        : indentControls.map(([direction, icon, name]) => (
            <ToolbarButton
              key={direction}
              disabled={disabled || indents?.[direction] !== true}
              icon={icon}
              label={t(name)}
              onPress={() => {
                onIndent(direction);
              }}
            />
          ))}
      {children}
    </View>
  );
}

// The format bar's Templates pull-down: the Draft's Mail Profile's templates to insert, then saving
// the Draft as a new one and managing them in Settings. `templates` is undefined when they could
// not be read: the menu then says so and offers Try Again, never an empty Profile.
export function TemplatesMenu({
  templates,
  disabled,
  onInsert,
  onTryAgain,
  onSave,
  onManage,
}: {
  readonly templates: readonly StoredMailTemplate[] | undefined;
  readonly disabled: boolean;
  readonly onInsert: (template: StoredMailTemplate) => void;
  readonly onTryAgain: () => void;
  readonly onSave: () => void;
  readonly onManage: () => void;
}) {
  const { t } = useLocalization();
  return (
    <PopUp
      accessibilityLabel={t('drafts.templates.menu')}
      icon="doc.on.doc"
      disabled={disabled}
      sections={[
        {
          items: [
            {
              key: 'heading',
              title: t(
                templates === undefined
                  ? 'drafts.templates.unavailable'
                  : 'drafts.templates.insert',
              ),
              disabled: true,
              header: true,
            },
            ...(templates === undefined
              ? [
                  {
                    key: 'tryAgain',
                    title: t('drafts.templates.tryAgain'),
                    run: onTryAgain,
                  },
                ]
              : []),
            ...(templates ?? []).map((template) => ({
              key: `template-${template.id}`,
              title: template.name,
              subtitle:
                template.subject.trim() === ''
                  ? t('drafts.templates.bodyOnly')
                  : t('drafts.templates.subject', {
                      subject: template.subject,
                    }),
              run: () => {
                onInsert(template);
              },
            })),
          ],
        },
        {
          items: [
            {
              key: 'save',
              title: t('drafts.templates.newFromMessage'),
              run: onSave,
            },
            {
              key: 'manage',
              title: t('drafts.templates.manage'),
              run: onManage,
            },
          ],
        },
      ]}
    />
  );
}

// The format bar's Link control and the Link Editor popover it opens below itself for the link
// at the caret, or to add one to selected unlinked text. It is unavailable otherwise.
export function LinkEditor({
  title,
  link,
  source,
  disabled,
  onChange,
  onShown,
}: {
  // A push button's text in place of the toolbar's Link symbol, as in Settings › Templates.
  readonly title?: string;
  readonly link: Link | undefined;
  // The document the link's offsets index. The popover closes when another replaces it, as when
  // another device stores a signature, since they would apply to other characters.
  readonly source?: SemanticDocument;
  readonly disabled: boolean;
  readonly onChange: (link: Link, text: string, href?: string) => void;
  // Reports the popover opening and, after any change, closing; `returning` when Escape, Apply or
  // Remove Link closed it rather than a click elsewhere, which keeps that click's focus.
  readonly onShown?: (shown: boolean, returning?: boolean) => void;
}) {
  const { t } = useLocalization();
  const colors = usePalette();
  // The popover glass darkens over a dark window behind it, where Light's secondary text fails
  // contrast; Dark's passes.
  const glassText =
    useColorScheme() === 'dark' ? colors.textSecondary : colors.textPrimary;
  const [editing, setEditing] = useState<Link>();
  const [shown, setShown] = useState(false);
  const [openedOn, setOpenedOn] = useState(source);
  const returning = useRef(false);
  const close = () => {
    returning.current = true;
    setShown(false);
  };
  const [text, setText] = useState('');
  const [destination, setDestination] = useState('');
  // Whether to say why the destination cannot be applied, once Return or leaving Link checked it.
  const [checked, setChecked] = useState(false);
  // An empty Link is the editor's starting state, not an invalid destination.
  const check = () => {
    setChecked(destination.trim() !== '');
  };
  const href = vettedHref(destination);
  const applicable = href !== undefined && isLinkText(text);
  const adding = editing?.href === '';
  const finish = (next: string, nextHref?: string) => {
    close();
    if (editing !== undefined) {
      onChange(editing, next, nextHref);
    }
  };
  const apply = () => {
    check();
    if (applicable) {
      finish(text, href);
    }
  };
  const field = (url: boolean) => {
    const label = t(url ? 'drafts.link.destination' : 'drafts.link.text');
    return (
      <View style={styles.linkField}>
        <Text style={[styles.linkLabel, { color: glassText }]}>{label}</Text>
        <TextInput
          accessibilityLabel={label}
          autoCorrect={!url}
          // oxlint-disable-next-line jsx-a11y/no-autofocus -- A user-opened Link Editor must focus Link when the popover gains its native window, after layout, so it takes keys such as Escape.
          autoFocus={url}
          onBlur={url ? check : undefined}
          onChangeText={url ? setDestination : setText}
          // AppKit reports Escape in a text input as a key press; it closes without a change.
          onKeyPress={({ nativeEvent }) => {
            if (nativeEvent.key === 'Escape') {
              close();
            }
          }}
          onSubmitEditing={apply}
          placeholder={url ? t('drafts.link.placeholder') : undefined}
          placeholderTextColor={colors.textSecondary}
          style={[
            styles.linkInput,
            { backgroundColor: colors.fillQuiet, color: colors.textPrimary },
          ]}
          value={url ? destination : text}
        />
      </View>
    );
  };
  const invalid = checked && destination.trim() !== '' && href === undefined;
  const open = () => {
    if (link !== undefined) {
      setEditing(link);
      setText(link.text);
      setDestination(link.href);
      setChecked(false);
      returning.current = false;
      setOpenedOn(source);
      setShown(true);
      onShown?.(true);
    }
  };
  // VoiceOver hears the reason when it appears, since macOS ignores live regions.
  useOutcomeAnnouncement(
    shown && invalid ? t('drafts.link.invalid') : undefined,
    false,
  );
  // Each commit of the format bar has computed its selection-dependent state, as this control's.
  const rootTag = useContext(RootTagContext);
  useLayoutEffect(() => {
    windowHost()?.recordSelectionShown?.(
      !disabled && link !== undefined,
      rootTag,
    );
  });
  return (
    <View>
      {title === undefined ? (
        <ToolbarButton
          disabled={disabled || link === undefined}
          icon="link"
          label={t(link?.href === '' ? 'drafts.link.add' : 'drafts.link.edit')}
          onPress={open}
        />
      ) : (
        <Button
          disabled={disabled || link === undefined}
          label={title}
          onPress={open}
        />
      )}
      <Popover
        below
        title={adding ? t('drafts.link.add') : t('drafts.link.edit')}
        shown={shown && openedOn === source}
        onClose={() => {
          setShown(false);
          onShown?.(false, returning.current);
        }}>
        <View style={styles.linkPopover}>
          <View
            style={[
              styles.linkBacking,
              { backgroundColor: colors.surfacePanel },
            ]}
          />
          {field(false)}
          {field(true)}
          <Label
            style={[
              textStyles.subheadline,
              {
                color: invalid ? colors.statusDestructive : glassText,
              },
            ]}>
            {t(invalid ? 'drafts.link.invalid' : 'drafts.link.hint')}
          </Label>
          <View style={styles.linkActions}>
            {adding ? null : (
              <Button
                destructive
                label={t('drafts.link.remove')}
                onPress={() => {
                  if (editing !== undefined) {
                    finish(editing.text);
                  }
                }}
              />
            )}
            <Button
              disabled={!applicable}
              fill="accent"
              label={t('drafts.link.apply')}
              onPress={apply}
            />
          </View>
        </View>
      </Popover>
    </View>
  );
}
