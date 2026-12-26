import type {
  MailboxConnection,
  Registration,
} from '@private-email/mail-core/registration';
import type {
  Link,
  Mark,
  SemanticDocument,
} from '@private-email/mail-core/semantic-document';

import { mailboxesOf } from '@private-email/mail-core/registration';
import {
  applyText,
  displayOf,
  editableLinkAt,
  emptyDocument,
  marksAt,
  plainText,
  setLink,
  toggled,
  toggleMark,
} from '@private-email/mail-core/semantic-document';
import { radius, spacing } from '@private-email/mail-core/theme';
import {
  useEffect,
  useEffectEvent,
  useLayoutEffect,
  useRef,
  useState,
  useSyncExternalStore,
} from 'react';
import { StyleSheet, Text, TextInput, View } from 'react-native';

import {
  DisplayLines,
  LinkEditor,
  markIcons,
  useLinkEditor,
} from './composer-controls.tsx';
import { ScaledToolbar, SFSymbol, ToolbarButton } from './design.tsx';
import { useLocalization } from './localization.ts';
import {
  SettingsActionRow,
  SettingsBlock,
  SettingsGroup,
  SettingsRow,
  settingsColumns,
} from './settings.tsx';
import { textStyles, usePalette } from './theme.ts';

const styles = StyleSheet.create({
  format: { flexDirection: 'row', alignItems: 'center', gap: spacing.xs },
  body: {
    ...textStyles.body,
    minHeight: 78,
    padding: spacing.m,
    borderWidth: StyleSheet.hairlineWidth,
    borderRadius: radius.control,
    borderCurve: 'continuous',
  },
  summary: { ...textStyles.body, flexShrink: 1 },
});

const marks: readonly Mark[] = ['bold', 'italic', 'underline'];

// A connection's primary address is a Sending Identity unless it is a receive-only IMAP one.
const sends = ({ provider, smtp }: MailboxConnection) =>
  provider !== 'imap' || smtp !== undefined;

const stored = (signature: SemanticDocument | undefined) =>
  JSON.stringify(signature ?? null);

const chosenOf = (document: SemanticDocument) =>
  plainText(document).trim() === '' ? undefined : document;

// Signatures saved but not yet stored, by Product Account and identity, with their unfinished
// saves and the end of the newest: an editor opened again, or left without an edit, shows it.
const pending = new Map<
  string,
  { saves: number; document: SemanticDocument; ended: Promise<void> }
>();

// One identity's signature editor: leaving it, or a format or link change, stores the signature
// through Product Sync, and empty text clears it. A refused edit shows the stored signature again.
// The body stays editable while registration work runs: a non-editable field gives up focus, so
// verification starting mid-word would end typing (#2934). The store queues the save on leaving.
function SignatureEditor({
  mailbox: { id, address, signature },
  store,
}: {
  readonly mailbox: MailboxConnection;
  readonly store: Registration;
}) {
  const colors = usePalette();
  const { t } = useLocalization();
  const { busy } = useSyncExternalStore(store.subscribe, store.getSnapshot);
  const linkEditor = useLinkEditor();
  const { setShown: showLinkEditor } = linkEditor;
  // The Product Account the editor opened under: a replacement account can hold the same
  // mailbox under the same connection, and must not receive this editor's signature.
  const ownerOf = () => {
    const { snapshot } = store.getSnapshot();
    return snapshot.kind === 'signed-out'
      ? undefined
      : snapshot.productAccountId;
  };
  const owner = useRef(ownerOf());
  const [document, setDocument] = useState(
    () =>
      pending.get(`${ownerOf()}/${id}`)?.document ?? signature ?? emptyDocument,
  );
  const [selection, setSelection] = useState({ start: 0, end: 0 });
  const [placed, setPlaced] = useState<typeof selection>();
  // Marks toggled at the caret for the next typed text.
  const [typing, setTyping] = useState<readonly Mark[]>();
  // The latest text and selection, ahead of rendering, and whether the editor has focus.
  const documentNow = useRef(document);
  const selectionNow = useRef(selection);
  const focused = useRef(false);
  const show = (next: SemanticDocument) => {
    documentNow.current = next;
    setDocument(next);
  };
  // A signature another device stores shows here while it is not being edited, as restore()
  // below does. An earlier save finishing does not replace text a later save still holds.
  useEffect(() => {
    const next = signature ?? emptyDocument;
    if (
      !focused.current &&
      !pending.has(`${owner.current}/${id}`) &&
      stored(next) !== stored(documentNow.current)
    ) {
      documentNow.current = next;
      setDocument(next);
      showLinkEditor(false);
    }
  }, [id, signature, showLinkEditor]);
  const storedNow = () =>
    mailboxesOf(store.getSnapshot().snapshot).find(
      (mailbox) => mailbox.id === id,
    )?.signature;
  // The document when editing began, or the last one stored or shown as stored. Leaving without
  // an edit stores nothing, so a signature another device stored meanwhile is kept and shows here.
  const editing = useRef(document);
  // Shows the stored signature, or the newest one still being saved, in place of different text. A
  // Link Editor open on the replaced text would apply to other characters, so it closes, as when
  // another device stores one.
  const restore = () => {
    const next =
      pending.get(`${owner.current}/${id}`)?.document ??
      storedNow() ??
      emptyDocument;
    editing.current = next;
    if (stored(next) !== stored(documentNow.current)) {
      show(next);
      showLinkEditor(false);
    }
  };
  // After the save of `next` ended. A refused save, or one that stored nothing, as when
  // authentication is cancelled, shows the stored signature again. Text typed since the save stays,
  // and leaving stores it.
  const settle = (next: SemanticDocument) => {
    if (
      stored(documentNow.current) === stored(next) &&
      (store.getSnapshot().signatureFailure === id ||
        (!focused.current && stored(chosenOf(next)) !== stored(storedNow())))
    ) {
      restore();
    }
  };
  // The store runs saves in order, across editors, and skips one that changes nothing.
  const commit = async (next: SemanticDocument) => {
    if (ownerOf() !== owner.current) {
      return;
    }
    const key = `${owner.current}/${id}`;
    const ended = store.chooseSignature(id, chosenOf(next));
    const saving = pending.get(key) ?? { saves: 0, document: next, ended };
    saving.saves += 1;
    saving.document = next;
    saving.ended = ended;
    pending.set(key, saving);
    await ended;
    saving.saves -= 1;
    if (saving.saves === 0) {
      pending.delete(key);
    }
    settle(next);
  };
  // An editor opened again before a save it shows ended settles with it, after the editor that
  // made the save.
  const settled = useEffectEvent(settle);
  useEffect(() => {
    const saving = pending.get(`${owner.current}/${id}`);
    if (saving !== undefined) {
      const { document: shown, ended } = saving;
      void (async () => {
        await ended;
        settled(shown);
      })();
    }
  }, [id]);
  const leave = () => {
    if (stored(documentNow.current) === stored(editing.current)) {
      restore();
    } else {
      void commit(documentNow.current);
    }
  };
  // Leaving Settings while typing still stores the signature.
  const leaveNow = useRef(leave);
  useLayoutEffect(() => {
    leaveNow.current = leave;
  });
  useEffect(
    () => () => {
      if (focused.current) {
        leaveNow.current();
      }
    },
    [],
  );
  const select = (at: typeof selection) => {
    selectionNow.current = at;
    setSelection(at);
    setPlaced(at);
  };
  // A format or link change stores the signature at once, though the body keeps focus.
  const change = (next: SemanticDocument, at?: typeof selection) => {
    show(next);
    if (at !== undefined) {
      select(at);
    }
    editing.current = next;
    void commit(next);
  };
  const format = (mark: Mark) => {
    const at = selectionNow.current;
    if (at.start === at.end) {
      setTyping(toggled(typing ?? marksAt(document, at), mark));
    } else {
      // Rendering the marks collapses the body's selection; keep it for the next control.
      change(toggleMark(document, at, mark), { ...at });
    }
  };
  const active = typing ?? marksAt(document, selection);
  const display = displayOf(document);
  return (
    <SettingsGroup title={t('signatures.edit', { address })}>
      <SettingsBlock>
        <View
          accessibilityLabel={t('drafts.formatting')}
          accessibilityRole="toolbar"
          style={styles.format}>
          <ScaledToolbar value={settingsColumns}>
            {marks.map((mark) => (
              <ToolbarButton
                key={mark}
                disabled={busy}
                icon={markIcons[mark]}
                label={t(`drafts.marks.${mark}`)}
                selected={active.includes(mark)}
                onPress={() => {
                  format(mark);
                }}
              />
            ))}
          </ScaledToolbar>
          <LinkEditor
            state={linkEditor}
            disabled={busy}
            link={editableLinkAt(document, selection)}
            popover={settingsColumns}
            onChange={(link: Link, text, href) => {
              const result = setLink(document, link, { text, href });
              change(result.document, result.selection);
            }}
          />
        </View>
        <TextInput
          accessibilityLabel={t('signatures.signature', { address })}
          multiline
          onBlur={() => {
            focused.current = false;
            leave();
          }}
          onChangeText={(text) => {
            const result = applyText(documentNow.current, text, {
              marks: typing,
              selection: selectionNow.current,
            });
            show(result.document);
            if (result.selection !== undefined) {
              // fallow-ignore-next-line code-duplication -- Mac Settings edits signatures the same way: the apps share no UI package.
              select(result.selection);
            }
          }}
          onFocus={() => {
            focused.current = true;
            editing.current = documentNow.current;
          }}
          onSelectionChange={({ nativeEvent }) => {
            const next = nativeEvent.selection;
            if (next.start !== next.end || next.start !== selection.start) {
              setTyping(undefined);
            }
            selectionNow.current = next;
            setSelection(next);
            setPlaced(undefined);
          }}
          scrollEnabled={false}
          selection={placed}
          style={[
            styles.body,
            {
              backgroundColor: colors.surfaceContent,
              borderColor: colors.separator,
              color: colors.textPrimary,
            },
          ]}>
          <DisplayLines
            lines={display.lines}
            linkColor={colors.accentInk}
          />
        </TextInput>
      </SettingsBlock>
      <SettingsActionRow
        label={t('signatures.delete')}
        disabled={busy || signature === undefined}
        onPress={() => {
          change(emptyDocument);
        }}>
        <SettingsRow
          title={t('signatures.delete')}
          titleTone="destructive"
        />
      </SettingsActionRow>
    </SettingsGroup>
  );
}

// Settings › Signatures: each Sending Identity with its signature's first line, then the chosen
// identity's editor.
export function SignatureSettings({
  mailboxes,
  store,
}: {
  readonly mailboxes: readonly MailboxConnection[];
  readonly store: Registration;
}) {
  const colors = usePalette();
  const { t } = useLocalization();
  const { signatureFailure } = useSyncExternalStore(
    store.subscribe,
    store.getSnapshot,
  );
  const identities = mailboxes.filter(sends);
  const [chosen, setChosen] = useState<string>();
  const editing =
    identities.find(({ id }) => id === chosen) ?? identities.at(0);
  if (editing === undefined) {
    return (
      <SettingsGroup
        title={t('settings.destinations.signatures')}
        footer={t('signatures.noIdentities')}
      />
    );
  }
  return (
    <>
      <SettingsGroup title={t('settings.destinations.signatures')}>
        {identities.map(({ id, address, signature }) => {
          const summary =
            signature === undefined
              ? t('signatures.none')
              : (plainText(signature)
                  .split('\n')
                  .find((line) => line.trim() !== '') ?? '');
          const failed =
            signatureFailure === id ? t('signatures.changeFailed') : undefined;
          return (
            <SettingsActionRow
              key={id}
              label={address}
              value={summary}
              hint={failed}
              selected={id === editing.id}
              disabled={false}
              onPress={() => {
                setChosen(id);
              }}>
              <View
                style={
                  settingsColumns &&
                  id === editing.id && {
                    backgroundColor: colors.accentSelectionSubtle,
                  }
                }>
                {/* iPad shows the first line after the address, iPhone below it, as the frames do. */}
                <SettingsRow
                  title={address}
                  subtitle={settingsColumns ? failed : (failed ?? summary)}
                  subtitleTone={failed === undefined ? undefined : 'warning'}>
                  {settingsColumns ? (
                    <Text
                      numberOfLines={1}
                      style={[styles.summary, { color: colors.textSecondary }]}>
                      {summary}
                    </Text>
                  ) : null}
                  <SFSymbol
                    name="chevron.right"
                    size={12}
                    color={colors.textSecondary}
                  />
                </SettingsRow>
              </View>
            </SettingsActionRow>
          );
        })}
      </SettingsGroup>
      <SignatureEditor
        key={editing.id}
        mailbox={editing}
        store={store}
      />
    </>
  );
}
