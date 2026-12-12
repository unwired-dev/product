import type { Command, Update } from '@private-email/draft-editor/messages';
import type { DraftTextPurpose } from '@private-email/mail-core/assistance';
import type { MenuSection } from '@private-email/mail-core/context-menu';
import type { Draft, PickSource } from '@private-email/mail-core/drafts';
import type { Link } from '@private-email/mail-core/semantic-document';
import type { ReactNode } from 'react';

import { linkAt } from '@private-email/draft-editor/messages';
import { canSuggestReply } from '@private-email/mail-core/assistance';
import { clip } from '@private-email/mail-core/semantic-document';
import { spacing } from '@private-email/mail-core/theme';
import { use } from 'react';
import { Platform, StyleSheet, Text, TextInput, View } from 'react-native';

import type {
  GeneratePromptState,
  LinkEditorState,
} from './composer-controls.tsx';
import type {
  Presentation,
  useFieldsBelowBody,
  useTemplateItems,
} from './composer.tsx';

import { Action } from './action.tsx';
import { CommandInput, InSheet, usePaletteHeader } from './command-palette.tsx';
import {
  FormatBar,
  formatBarLinkSize,
  LinkEditor,
  OverflowMenu,
} from './composer-controls.tsx';
import {
  assetPickers,
  CloseButton,
  ComposerLayoutContext,
  composerStyles,
  copiesShownOf,
  fieldSlop,
  layoutStyles,
  padTemplateSections,
  Recipients,
  SignInBanner,
  WritingTools,
} from './composer.tsx';
import {
  Glass,
  GlassGroup,
  MenuButton,
  scaledToolbar,
  SFSymbol,
  ToolbarButton,
  useMenuMotion,
} from './design.tsx';
import { useLocalization } from './localization.ts';
import { AssistanceContext } from './message-summary.tsx';
import { useLargeText, usePalette } from './theme.ts';
import { TranslationContext } from './translation.tsx';

const s = composerStyles;
const iphone = Platform.OS === 'ios' && !Platform.isPad;
const styles = StyleSheet.create({
  // The frame holds the header's side insets, so the row's percentages resolve against its inner
  // width as a basis did.
  headerFrame: { zIndex: 3, paddingHorizontal: spacing.l },
  headerRow: { paddingHorizontal: 0 },
  header: { flexWrap: 'wrap' },
  headerLeading: {
    flex: 1,
    flexDirection: 'row',
    alignItems: 'center',
    gap: spacing.s,
  },
  // A minimum rather than a 50% basis: Yoga keeps a resolved basis after the style changes, so
  // narrowing the window to compact width kept the regular width's half and pushed Send out (#2924).
  regularHeaderLeading: { minWidth: '50%' },
  headerTrailing: {
    flexDirection: 'row',
    alignItems: 'center',
    gap: spacing.s,
    maxWidth: '100%',
    marginLeft: 'auto',
  },
  sender: { flexShrink: 1 },
  close: {
    width: 44,
    height: 44,
    alignItems: 'center',
    justifyContent: 'center',
  },
});

export type PageState = Omit<Update, 'type' | 'document' | 'attachments'>;
// On iPhone, the Format panel in place of the keyboard.
export type Open = 'format';
type Add = (source: PickSource, inline: boolean) => void;
type Capture = (purpose: DraftTextPurpose) => void;
type EditLink = (link: Link, text: string, href?: string) => void;
type Templates = ReturnType<typeof useTemplateItems>;

// The current composer's template rows, unavailable while the page's selection is in a table;
// Try Again stays available.
const templateItems = (templates: Templates, page: PageState) =>
  templates.templates.map((item) => ({
    ...item,
    disabled: page.table === true && item.key.startsWith('template-'),
  }));

// The current composer's Writing tools, on the selection the page reports; unavailable while it is
// in a table.
function PageWritingTools({
  draft,
  page,
  popover,
  prompt,
  onCapture,
  onGenerate,
}: {
  readonly draft: Draft;
  readonly page: PageState;
  readonly popover: boolean;
  readonly prompt: GeneratePromptState;
  readonly onCapture: Capture;
  readonly onGenerate: (prompt: string) => void;
}) {
  const assistance = use(AssistanceContext);
  const translation = use(TranslationContext);
  return (
    <WritingTools
      assistance={assistance !== undefined}
      translation={translation !== undefined}
      reply={canSuggestReply(draft)}
      body={draft.body}
      selection={page.selection}
      disabled={page.table === true}
      popover={popover}
      prompt={prompt}
      onGenerate={onGenerate}
      onTextTool={onCapture}
      onTranslate={() => {
        onCapture('translate');
      }}
      onReply={() => {
        onCapture('reply');
      }}
    />
  );
}

// Finishing retires input immediately while the controls' menus complete their exit.
export function useRetainedControls(
  page: PageState | undefined,
  active: boolean,
  size: 'compact' | 'regular',
) {
  const motion = useMenuMotion(active, 'menu');
  const retained = motion.shown ? page : undefined;
  const pointerEvents: 'box-none' | 'none' = active ? 'box-none' : 'none';
  return {
    phone: size === 'compact' ? retained : undefined,
    pad: size === 'regular' ? retained : undefined,
    input: {
      accessibilityElementsHidden: !active,
      pointerEvents,
    },
  };
}

// Leave room to scroll the final field above the 52pt controls and their 8pt insets.
export function phoneControlsInset(
  page: PageState | undefined,
  open: Open | undefined,
) {
  return page === undefined || open === 'format'
    ? 0
    : 44 + 2 * spacing.xs + 2 * spacing.s;
}

// iPhone adds files and offers writing tools from a floating Liquid Glass pill and button, whose
// Format control opens the panel that replaces the keyboard.
export function PhoneControls({
  draft,
  page,
  open,
  run,
  onOpen,
  prompt,
  templates,
  onAdd,
  onCapture,
  onGenerate,
  inSignature,
}: {
  readonly draft: Draft;
  readonly page: PageState;
  readonly open: Open | undefined;
  readonly run: (command: Command) => void;
  readonly prompt: GeneratePromptState;
  readonly templates: Templates;
  readonly onOpen: (open: Open | undefined) => void;
  readonly onAdd: Add;
  readonly onCapture: Capture;
  readonly onGenerate: (prompt: string) => void;
  // A signature holds no Inline Image.
  readonly inSignature: boolean;
}) {
  const colors = usePalette();
  const { t } = useLocalization();
  return open === 'format' ? null : (
    <View
      collapsable={!iphone}
      pointerEvents="box-none"
      style={s.pill}>
      <GlassGroup style={[s.pillGroup, iphone && s.formatPill]}>
        <ToolbarButton
          icon="textformat"
          label={t('drafts.format')}
          onPress={() => {
            run({ type: 'blur' });
            onOpen('format');
          }}
        />
        <MenuButton
          accessibilityLabel={t('drafts.assets.toolbar')}
          alignMenuToRowEnd={iphone}
          sections={[
            {
              items: assetPickers.map(([label, from, inline, icon]) => ({
                key: label,
                title: t(label),
                // The paperclip opens this menu, so its Attach File row shows a document.
                symbol: from === 'files' ? 'doc' : icon,
                disabled: inline && inSignature,
                run: () => {
                  onAdd(from, inline);
                },
              })),
            },
            {
              items: [
                {
                  title: t('drafts.assets.insertTemplate'),
                  symbol: 'doc.on.doc',
                  sections: [
                    {
                      title: templates.unavailable,
                      items: templateItems(templates, page),
                    },
                    { items: templates.actions },
                  ],
                },
              ],
            },
          ]}
          style={s.menuControl}>
          <SFSymbol
            name="paperclip"
            size={20}
            color={colors.textPrimary}
          />
        </MenuButton>
      </GlassGroup>
      <PageWritingTools
        draft={draft}
        page={page}
        popover={false}
        prompt={prompt}
        onCapture={onCapture}
        onGenerate={onGenerate}
      />
    </View>
  );
}

// iPad keeps the current composer's format bar, with Writing tools in place of its separate
// assistance buttons.
export function PadFormatBar({
  draft,
  page,
  run,
  prompt,
  templates,
  onAdd,
  onCapture,
  onGenerate,
  onLink,
  linkEditor,
  inSignature,
}: {
  readonly draft: Draft;
  readonly page: PageState;
  readonly run: (command: Command) => void;
  readonly prompt: GeneratePromptState;
  readonly templates: Templates;
  readonly onAdd: Add;
  readonly onCapture: Capture;
  readonly onGenerate: (prompt: string) => void;
  readonly onLink: EditLink;
  readonly linkEditor: LinkEditorState;
  // A signature holds no Inline Image.
  readonly inSignature: boolean;
}) {
  const colors = usePalette();
  const { t } = useLocalization();
  const travels = [
    {
      key: 'undo',
      title: t('drafts.undo'),
      symbol: 'arrow.uturn.backward',
      disabled: !page.undo,
      run: () => {
        run({ type: 'undo' });
      },
    },
    {
      key: 'redo',
      title: t('drafts.redo'),
      symbol: 'arrow.uturn.forward',
      disabled: !page.redo,
      run: () => {
        run({ type: 'redo' });
      },
    },
  ];
  const templateSections = padTemplateSections(
    templates.heading,
    templateItems(templates, page),
    templates.actions,
  );
  const assets = assetPickers.map(([label, from, inline, icon]) => ({
    key: label,
    title: t(label),
    symbol: icon,
    disabled: inline && inSignature,
    run: () => {
      onAdd(from, inline);
    },
  }));
  // fallow-ignore-start code-duplication -- The current composer's format bar shows its files the same way.
  return (
    <FormatBar
      active={page.marks}
      kind={page.kind}
      disabled={false}
      indents={page.indents}
      onBlock={(kind) => {
        run({ type: 'block', kind });
      }}
      onIndent={(direction) => {
        run({ type: 'indent', direction });
      }}
      onMark={(mark) => {
        run({ type: 'mark', mark });
      }}>
      {(lists) => (
        <>
          <LinkEditor
            state={linkEditor}
            disabled={false}
            link={linkAt(draft.body, page)}
            popover
            size={formatBarLinkSize}
            {...(lists === undefined
              ? {}
              : {
                  renderMenu: (link) => (
                    <OverflowMenu
                      accessibilityLabel={t('drafts.moreLists')}
                      disabled={false}
                      sections={[
                        { items: [...lists, link] },
                        { items: travels },
                      ]}
                    />
                  ),
                })}
            onChange={onLink}
          />
          {lists === undefined ? (
            <>
              <View
                style={[s.divider, { backgroundColor: colors.separator }]}
              />
              {travels.map((item) => (
                <ToolbarButton
                  key={item.key}
                  disabled={item.disabled}
                  icon={item.symbol}
                  label={item.title}
                  onPress={() => {
                    item.run();
                  }}
                />
              ))}
            </>
          ) : null}
          <View style={s.grow} />
          <PageWritingTools
            draft={draft}
            page={page}
            popover
            prompt={prompt}
            onCapture={onCapture}
            onGenerate={onGenerate}
          />
          <View style={[s.divider, { backgroundColor: colors.separator }]} />
          {assets.slice(0, lists === undefined ? undefined : 1).map((item) => (
            <ToolbarButton
              key={item.key}
              disabled={item.disabled}
              icon={item.symbol}
              label={item.title}
              onPress={() => {
                item.run();
              }}
            />
          ))}
          {lists === undefined ? (
            <MenuButton
              accessibilityLabel={t('drafts.templates.menu')}
              sections={templateSections}
              style={s.menuControl}>
              <SFSymbol
                name="doc.on.doc"
                size={scaledToolbar.symbol}
                color={colors.textPrimary}
              />
            </MenuButton>
          ) : (
            <OverflowMenu
              accessibilityLabel={t('drafts.moreFiles')}
              disabled={false}
              sections={[
                { items: assets.slice(1) },
                {
                  items: [
                    {
                      title: t('drafts.templates.menu'),
                      symbol: 'doc.on.doc',
                      sections: templateSections,
                    },
                  ],
                },
              ]}
            />
          )}
        </>
      )}
    </FormatBar>
  );
  // fallow-ignore-end code-duplication
}

// Subject, To, and Cc and Bcc once shown, below the body.
export function DraftFields({
  draft,
  getDraft,
  editable,
  required,
  below,
  onChange,
  onCaretMove,
}: {
  readonly draft: Draft;
  readonly getDraft: () => Draft;
  readonly editable: boolean;
  // Whether Send waits for a recipient, which To then asks for.
  readonly required: boolean;
  // The fields a blocked Send on iPhone scrolls to and focuses, as in the current composer.
  readonly below: ReturnType<typeof useFieldsBelowBody>;
  readonly onChange: (draft: Draft) => void;
  readonly onCaretMove: () => void;
}) {
  const colors = usePalette();
  const { t } = useLocalization();
  const { size } = use(ComposerLayoutContext);
  const sized = layoutStyles[size];
  // Once Cc or Bcc is shown or holds a recipient or text, both stay shown for the Draft.
  const copiesShown = copiesShownOf(draft);
  const recipients = (field: 'to' | 'cc' | 'bcc', trailing?: ReactNode) => (
    <Recipients
      draft={draft}
      getDraft={getDraft}
      editable={editable}
      field={field}
      ref={{ to: below.toRef, cc: below.ccRef, bcc: below.bccRef }[field]}
      block={below.blocks[field]}
      revealed={below.revealed(field)}
      onFocus={below.handleFieldFocus}
      onBlur={below.handleFieldBlur}
      required={required && field === 'to'}
      // An edit in Cc or Bcc keeps both shown for the Draft, even once they are empty.
      onChange={
        field === 'to'
          ? onChange
          : (next: Draft) => {
              onChange({ ...next, copies: true });
            }
      }
      onCaretMove={onCaretMove}
      trailing={trailing}
    />
  );
  return (
    <View style={[s.fields, sized.fields]}>
      <View
        style={[s.field, sized.field, { borderTopColor: colors.separator }]}>
        <Text
          style={[
            s.fieldLabel,
            sized.fieldLabel,
            { color: colors.textSecondary },
          ]}>
          {`${t('drafts.subject')}:`}
        </Text>
        <TextInput
          accessibilityLabel={t('drafts.subject')}
          editable={editable}
          accessibilityState={{ disabled: !editable }}
          onChangeText={(subject) => {
            onChange({ ...getDraft(), subject });
          }}
          hitSlop={fieldSlop[size]}
          // iPad's Subject label already names the empty field.
          placeholder={size === 'regular' ? undefined : t('drafts.subject')}
          placeholderTextColor={colors.textSecondary}
          style={[s.input, sized.input, { color: colors.textPrimary }]}
          value={draft.subject}
        />
      </View>
      {recipients(
        'to',
        copiesShown ? undefined : (
          <Action
            variant="composer"
            disabled={!editable}
            accessibilityLabel={t('drafts.showCcBcc')}
            label={t('drafts.ccBcc')}
            onPress={() => {
              onChange({ ...getDraft(), copies: true });
            }}
          />
        ),
      )}
      {copiesShown ? (
        <>
          {recipients('cc')}
          {recipients('bcc')}
        </>
      ) : null}
    </View>
  );
}

// The current composer's header: the glass Close, the title, which opens the Command Palette by a
// downward swipe as other screens' do, the window's expand control and Send. On iPad,
// From stays beside Send; that pair wraps together when the reading pane is narrow. Close opens
// the system menu of `closeItems` when it `asks`, and otherwise closes at once.
// The Authorization Needed banner under From, which EditorHeader ends with, as in the current
// composer. At the accessibility text sizes it scrolls with the Draft among the notices instead.
export function PageSignIn({ draft }: { readonly draft: Draft }) {
  const regular = use(ComposerLayoutContext).size === 'regular';
  return useLargeText() ? null : (
    <SignInBanner
      draft={draft}
      style={regular ? s.cardSignIn : s.phoneSignIn}
    />
  );
}

export function EditorHeader({
  subject,
  busy,
  asks,
  closeItems,
  sender,
  send,
  expanded = false,
  presentation,
  onExpand,
  onClose,
}: {
  readonly subject: string;
  // Save Draft, Delete Draft or Send is running.
  readonly busy: boolean;
  // Whether the Draft has changes to keep or delete, which Close's menu of `closeItems` offers.
  readonly asks: boolean;
  readonly closeItems: MenuSection['items'];
  readonly sender: ReactNode;
  // The Send control.
  readonly send: ReactNode;
  readonly expanded?: boolean | undefined;
  // An iPad reply docked beneath its message keeps a tighter header than the New Message card's.
  readonly presentation: Presentation;
  readonly onExpand?: (() => void) | undefined;
  readonly onClose: () => void;
}) {
  const colors = usePalette();
  const { t } = useLocalization();
  const paletteHeader = usePaletteHeader();
  const regular = use(ComposerLayoutContext).size === 'regular';
  // The iPhone sheet keeps room above the header for its grabber, as the current composer does.
  const sheet = use(InSheet) && Platform.OS === 'ios' && !Platform.isPad;
  const title = clip(subject) || t('drafts.newMessage');
  const titleLabel =
    title.length < subject.length
      ? t('drafts.titleShortened', { title })
      : title;
  return (
    <>
      <View
        style={styles.headerFrame}
        {...paletteHeader.swipe}>
        <View
          style={[
            s.header,
            styles.headerRow,
            {
              compact: null,
              card: [styles.header, s.cardHeader],
              docked: styles.header,
            }[presentation],
            sheet ? s.sheetHeader : null,
          ]}>
          <View
            style={[
              styles.headerLeading,
              regular ? styles.regularHeaderLeading : null,
            ]}>
            {asks ? (
              <MenuButton
                accessibilityLabel={t('drafts.close')}
                disabled={busy}
                sections={[{ items: closeItems }]}>
                <Glass
                  cornerRadius={22}
                  style={[
                    styles.close,
                    { boxShadow: colors.smallGlassShadow },
                  ]}>
                  <SFSymbol
                    name="xmark"
                    color={colors.textPrimary}
                  />
                </Glass>
              </MenuButton>
            ) : (
              <CloseButton
                disabled={busy}
                onPress={onClose}
              />
            )}
            <Text
              accessibilityLabel={titleLabel}
              accessibilityRole="header"
              numberOfLines={1}
              style={[s.grow, s.title, { color: colors.textPrimary }]}
              {...paletteHeader.action}>
              {title}
            </Text>
            <CommandInput />
            {onExpand === undefined ? null : (
              <ToolbarButton
                icon={
                  expanded
                    ? 'arrow.down.right.and.arrow.up.left'
                    : 'arrow.up.left.and.arrow.down.right'
                }
                label={t(expanded ? 'drafts.collapse' : 'drafts.expand')}
                onPress={onExpand}
              />
            )}
          </View>
          <View style={styles.headerTrailing}>
            {regular ? <View style={styles.sender}>{sender}</View> : null}
            {send}
          </View>
        </View>
      </View>
      {regular ? null : (
        <View style={[s.fromRow, sheet ? s.sheetFromRow : null]}>
          <View style={s.bar}>{sender}</View>
        </View>
      )}
    </>
  );
}
