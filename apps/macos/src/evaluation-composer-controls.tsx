import type { Command, Update } from '@private-email/draft-editor/messages';
import type { DraftTextPurpose } from '@private-email/mail-core/assistance';
import type { Draft, PickSource } from '@private-email/mail-core/drafts';
import type { MailTemplate } from '@private-email/mail-core/mail-templates';
import type { Link } from '@private-email/mail-core/semantic-document';
import type { TranslationLanguage } from '@private-email/mail-core/translation';
import type { ReactNode, Ref } from 'react';

import { linkAt } from '@private-email/draft-editor/messages';
import { Text, TextInput, View } from 'react-native';

import type { WritingToolsHandle } from './composer.tsx';

import { Action } from './action.tsx';
import { FormatBar, LinkEditor } from './composer-controls.tsx';
import {
  composerStyles,
  DraftTemplates,
  Recipients,
  showsCopies,
  WritingTools,
} from './composer.tsx';
import { ToolbarButton } from './design.tsx';
import { useLocalization } from './localization.ts';
import { usePalette } from './theme.ts';

const s = composerStyles;

export type PageState = Omit<Update, 'type' | 'document' | 'attachments'>;
export type CaptureRequest =
  | { readonly purpose: DraftTextPurpose }
  | { readonly purpose: 'generate'; readonly prompt: string };
type Capture = (
  request: CaptureRequest,
  target?: TranslationLanguage,
  whole?: boolean,
) => void;

// The current composer's file controls, through the system open panel. Native code reads the
// chosen files.
const pickers = [
  ['drafts.assets.attachFilesPanel', 'files', false, 'paperclip'],
  ['drafts.assets.insertImagePanel', 'photos', true, 'photo.on.rectangle'],
] as const;

// The current composer's format bar, with Writing tools in place of its separate assistance
// buttons; each control is one page command. Writing tools and Templates are unavailable while the
// selection is in a table.
export function PageFormatBar({
  draft,
  page,
  run,
  getDraft,
  onTemplate,
  onAdd,
  onCapture,
  onLink,
  writingTools,
}: {
  readonly draft: Draft;
  readonly page: PageState;
  readonly run: (command: Command) => void;
  readonly getDraft: () => Draft;
  readonly onTemplate: (template: MailTemplate) => void;
  readonly onAdd: (source: PickSource, inline: boolean) => void;
  readonly onCapture: Capture;
  readonly onLink: (link: Link, text: string, href?: string) => void;
  readonly writingTools: Ref<WritingToolsHandle>;
}) {
  const colors = usePalette();
  const { t } = useLocalization();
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
      <LinkEditor
        disabled={false}
        link={linkAt(draft.body, page)}
        onChange={onLink}
      />
      <View style={[s.divider, { backgroundColor: colors.separator }]} />
      <ToolbarButton
        disabled={!page.undo}
        icon="arrow.uturn.backward"
        label={t('drafts.undo')}
        onPress={() => {
          run({ type: 'undo' });
        }}
      />
      <ToolbarButton
        disabled={!page.redo}
        icon="arrow.uturn.forward"
        label={t('drafts.redo')}
        onPress={() => {
          run({ type: 'redo' });
        }}
      />
      <View style={s.grow} />
      <WritingTools
        ref={writingTools}
        draft={draft}
        selection={page.selection}
        disabled={page.table === true}
        onCapture={(purpose, target, whole) => {
          onCapture({ purpose }, target, whole);
        }}
        onGenerate={(prompt) => {
          onCapture({ purpose: 'generate', prompt });
        }}
      />
      <View style={[s.divider, { backgroundColor: colors.separator }]} />
      {pickers.map(([label, from, inline, icon]) => (
        <ToolbarButton
          key={label}
          icon={icon}
          label={t(label)}
          onPress={() => {
            onAdd(from, inline);
          }}
        />
      ))}
      <DraftTemplates
        connection={draft.connection}
        disabled={page.table === true}
        getDraft={getDraft}
        onInsert={onTemplate}
      />
    </FormatBar>
  );
}

// Subject, To, and Cc and Bcc once shown, below the body.
export function DraftFields({
  draft,
  getDraft,
  focusTo,
  required,
  editable,
  onChange,
  onCaretMove,
}: {
  readonly draft: Draft;
  readonly getDraft: () => Draft;
  // Whether To takes keyboard focus when it opens.
  readonly focusTo: boolean;
  // Whether To says Send needs a recipient.
  readonly required: boolean;
  readonly editable: boolean;
  readonly onChange: (draft: Draft) => void;
  readonly onCaretMove: () => void;
}) {
  const colors = usePalette();
  const { t } = useLocalization();
  const recipients = (field: 'to' | 'cc' | 'bcc', trailing?: ReactNode) => (
    <Recipients
      draft={draft}
      getDraft={getDraft}
      editable={editable}
      field={field}
      focusOnOpen={field === 'to' && focusTo}
      required={field === 'to' && required}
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
    <View style={s.fields}>
      <View style={[s.field, { borderTopColor: colors.separator }]}>
        <Text style={[s.fieldLabel, { color: colors.textSecondary }]}>
          {`${t('drafts.subject')}:`}
        </Text>
        <TextInput
          accessibilityLabel={t('drafts.subject')}
          editable={editable}
          accessibilityState={{ disabled: !editable }}
          onChangeText={(subject) => {
            onChange({ ...getDraft(), subject });
          }}
          placeholder={t('drafts.subject')}
          placeholderTextColor={colors.textSecondary}
          style={[s.input, { color: colors.textPrimary }]}
          value={draft.subject}
        />
      </View>
      {recipients(
        'to',
        showsCopies(draft) ? undefined : (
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
      {showsCopies(draft) ? (
        <>
          {recipients('cc')}
          {recipients('bcc')}
        </>
      ) : null}
    </View>
  );
}
