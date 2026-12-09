import type {
  MailTemplate,
  StoredMailTemplate,
} from '@private-email/mail-core/mail-templates';
import type { MailProfile } from '@private-email/mail-core/registration';
import type {
  SemanticDocument,
  Selection,
} from '@private-email/mail-core/semantic-document';

import {
  randomId,
  sameContent,
  templateVariables,
} from '@private-email/mail-core/mail-templates';
import { profileName } from '@private-email/mail-core/profile-windows';
import { defaultProfile } from '@private-email/mail-core/registration';
import {
  applyText,
  displayOf,
  editableLinkAt,
  emptyDocument,
  replaceSelection,
  setLink,
} from '@private-email/mail-core/semantic-document';
import { radius, spacing } from '@private-email/mail-core/theme';
import {
  use,
  useCallback,
  useEffect,
  useLayoutEffect,
  useRef,
  useState,
} from 'react';
import { AppState, StyleSheet, Text, TextInput, View } from 'react-native';

import { useCloseGuard } from './command-palette.tsx';
import {
  DisplayLines,
  keptByTextView,
  LinkEditor,
  PopUp,
} from './composer-controls.tsx';
import { askForText, askInSheet, Button, SFSymbol } from './design.tsx';
import { useLocalization } from './localization.ts';
import { useMailTemplates } from './mail-templates-context.ts';
import {
  mayLeave,
  SettingsGroup,
  SettingsLeave,
  SettingsRow,
  SettingsRowButton,
} from './settings.tsx';
import { textStyles, usePalette } from './theme.ts';

const styles = StyleSheet.create({
  editor: {
    gap: 10,
    padding: 14,
    borderRadius: radius.card,
    borderCurve: 'continuous',
  },
  subject: {
    flexDirection: 'row',
    alignItems: 'center',
    gap: spacing.s,
    paddingHorizontal: 10,
    paddingVertical: 6,
    borderWidth: 1,
    borderRadius: radius.control,
    borderCurve: 'continuous',
  },
  subjectInput: { ...textStyles.body, flex: 1, padding: 0 },
  body: {
    ...textStyles.body,
    minHeight: 90,
    padding: spacing.m,
    borderWidth: 1,
    borderRadius: 8,
    borderCurve: 'continuous',
  },
  actions: { flexDirection: 'row', alignItems: 'center', gap: spacing.s },
  chevron: { width: 8, height: 13 },
  spacer: { flex: 1 },
});

// Says a template was not saved, and why.
const askNotSaved = (
  anchor: View | null,
  t: ReturnType<typeof useLocalization>['t'],
  detail: string,
) =>
  askInSheet(anchor, {
    title: t('drafts.templates.notSaved'),
    detail,
    buttons: [t('common.ok')],
  });

// While mounted, closing Settings or quitting first asks about the unsaved changes.
function CloseGuard({ leave }: { readonly leave: () => Promise<boolean> }) {
  useCloseGuard(leave);
  return null;
}

// The open template's editor: its subject and formatted body, which Save Template stores. A
// version another device stores shows here while there are no changes; with changes, Save Template
// says it changed and stores them on the next try. Leaving with changes asks to save them.
// fallow-ignore-next-line complexity -- The template settings suite and journey cover each save, refusal and leave.
function TemplateEditor({
  template,
  latest,
  onSaved,
  onNew,
  onGone,
  onDiscard,
  readList,
  profileRemoved,
  locked,
}: {
  readonly template: StoredMailTemplate;
  // The stored version as last read, or null once another device removed it.
  readonly latest: StoredMailTemplate | null;
  // Takes the template as stored.
  readonly onSaved: (template: Omit<StoredMailTemplate, 'profile'>) => void;
  readonly onNew: () => void;
  // Closes the editor once another device removed its unchanged template.
  readonly onGone: () => void;
  // Reopens the template as stored, without the changes.
  readonly onDiscard: () => void;
  // Reads the Profile's list into the page and resolves it; undefined when it fails or is older.
  readonly readList: () => Promise<readonly StoredMailTemplate[] | undefined>;
  // Its Profile was removed: the changes stay here, but nothing is saved.
  readonly profileRemoved: boolean;
  // A new template is being stored, which replaces this editor.
  readonly locked: boolean;
}) {
  const colors = usePalette();
  const { t } = useLocalization();
  const store = useMailTemplates();
  const leaveRef = use(SettingsLeave);
  // The version the changes are made from, and the stored version a save replaces: after a
  // refused save, the one it found, or null when it found the template removed. Both start from the
  // latest read, so the editor Don't Save starts again shows what is stored.
  const opening = latest ?? template;
  const [base, setBase] = useState<MailTemplate>(opening);
  const [expected, setExpected] = useState<MailTemplate | null>(opening);
  const [subject, setSubject] = useState(opening.subject);
  const [body, setBody] = useState<SemanticDocument>(opening.body);
  const [selection, setSelection] = useState<Selection>({ start: 0, end: 0 });
  const [placed, setPlaced] = useState<Selection>();
  const [saving, setSaving] = useState(false);
  // Nothing changes while this template saves or a new one is being stored.
  const busy = saving || locked;
  // The latest body and selection, ahead of rendering; opening a menu takes the body's focus.
  const bodyNow = useRef(body);
  const selectionNow = useRef(selection);
  const anchor = useRef<View>(null);
  const question = useRef<{ readonly retire: () => void }>(undefined);
  const mounted = useRef(true);
  useLayoutEffect(
    () => () => {
      mounted.current = false;
      question.current?.retire();
    },
    [],
  );
  const show = (next: SemanticDocument, at?: Selection) => {
    bodyNow.current = next;
    setBody(next);
    if (at !== undefined) {
      selectionNow.current = at;
      setSelection(at);
      setPlaced(at);
    }
  };
  useLayoutEffect(() => {
    bodyNow.current = body;
  });
  useLayoutEffect(() => {
    selectionNow.current = selection;
  }, [selection]);
  // The key a deletion came from: where both read alike, Forward Delete removes what follows.
  const deletion = useRef<'backward' | 'forward'>(undefined);
  // The body text the field reported last, until the editor changes the body itself. The field
  // keeps showing it when a synced body reaches it after further typing.
  const reported = useRef<string>(undefined);
  const edited = !sameContent(base, { ...base, subject, body });
  const name = latest?.name ?? template.name;
  // Another device's version shows while there are no changes, or once they are undone, and its
  // removal closes the editor.
  const [read, setRead] = useState(latest);
  if (read !== latest && !edited) {
    setRead(latest);
    if (latest !== null) {
      setExpected(latest);
    }
    if (latest !== null && !sameContent(latest, base)) {
      setBase(latest);
      setSubject(latest.subject);
      setBody(latest.body);
      // The text view moves the caret without reporting it; Insert Variable writes where it is.
      const kept = keptByTextView(
        selection,
        displayOf(body).text.length,
        displayOf(latest.body).text.length,
      );
      setSelection(kept);
      setPlaced(kept);
    }
  }
  const gone = !edited && latest === null;
  useEffect(() => {
    if (gone) {
      onGone();
    }
  }, [gone, onGone]);
  const notSaved = (detail: string) => {
    question.current = askNotSaved(anchor.current, t, detail);
  };
  const removedNow = useRef(profileRemoved);
  useLayoutEffect(() => {
    removedNow.current = profileRemoved;
  });
  const write = async () => {
    if (removedNow.current) {
      notSaved(t('templates.profileRemoved'));
      return false;
    }
    const next = { id: template.id, name, subject, body: bodyNow.current };
    const saved = await store
      .save(template.profile, next, expected)
      .catch(() => false);
    if (!mounted.current) {
      return false;
    }
    if (saved) {
      setBase(next);
      setExpected(next);
      onSaved(next);
      return true;
    }
    // Why it was refused: another device's change keeps these changes, which the next try stores.
    const list = await readList();
    if (!mounted.current) {
      return false;
    }
    const current = list?.find(({ id }) => id === template.id);
    if (list !== undefined && expected !== null && current === undefined) {
      setExpected(null);
      notSaved(t('templates.removedElsewhere'));
    } else if (
      current !== undefined &&
      (expected === null || !sameContent(current, expected))
    ) {
      setExpected(current);
      notSaved(t('templates.changedElsewhere'));
    } else {
      notSaved(t('templates.notSavedDetail'));
    }
    return false;
  };
  // One save at a time: Save Template and the leave sheet share the one in flight.
  const pending = useRef<Promise<boolean>>(undefined);
  const save = async () => {
    pending.current ??= (async () => {
      setSaving(true);
      const saved = await write().catch(() => false);
      pending.current = undefined;
      if (mounted.current) {
        setSaving(false);
      }
      return saved;
    })();
    return pending.current;
  };
  // Resolves whether to leave: at once without changes, after a save in flight with its result,
  // otherwise as the person answers.
  const leave = async () => {
    if (pending.current !== undefined) {
      return pending.current;
    }
    if (!edited) {
      return true;
    }
    question.current?.retire();
    const asking = askInSheet(anchor.current, {
      title: t('templates.saveQuestion', { name }),
      detail: t('templates.saveQuestionDetail'),
      buttons: [
        t('drafts.saveAction'),
        t('drafts.dontSave'),
        t('common.cancel'),
      ],
    });
    question.current = asking;
    const choice = await asking.answer;
    if (!mounted.current) {
      return false;
    }
    // Don't Save discards the changes, also when the editor stays (New Template cancelled).
    if (choice === 1) {
      onDiscard();
    }
    return choice === 0 ? save() : choice === 1;
  };
  useLayoutEffect(() => {
    leaveRef.current = leave;
    return () => {
      leaveRef.current = undefined;
    };
  });
  return (
    <>
      <SettingsGroup title={t('templates.edit', { name })} />
      <View
        ref={anchor}
        collapsable={false}
        style={[styles.editor, { backgroundColor: colors.fillQuiet }]}>
        {edited ? <CloseGuard leave={leave} /> : null}
        <Text style={[textStyles.subheadline, { color: colors.textSecondary }]}>
          {t('templates.hint')}
        </Text>
        <View
          style={[
            styles.subject,
            {
              backgroundColor: colors.surfaceContent,
              borderColor: colors.separator,
            },
          ]}>
          <Text style={[textStyles.body, { color: colors.textSecondary }]}>
            {t('templates.subject')}
          </Text>
          <TextInput
            accessibilityLabel={t('templates.subject')}
            editable={!busy}
            onChangeText={setSubject}
            style={[styles.subjectInput, { color: colors.textPrimary }]}
            value={subject}
          />
        </View>
        <TextInput
          accessibilityLabel={t('templates.body', { name })}
          editable={!busy}
          multiline
          onChangeText={(text) => {
            const result = applyText(bodyNow.current, text, {
              selection: selectionNow.current,
              deletion: deletion.current,
              shown: reported.current,
            });
            deletion.current = undefined;
            reported.current = text;
            show(result.document, result.selection);
          }}
          onKeyDown={({ nativeEvent }) => {
            deletion.current = undefined;
            if (nativeEvent.key === 'Delete') {
              deletion.current = 'forward';
            } else if (nativeEvent.key === 'Backspace') {
              deletion.current = 'backward';
            }
          }}
          onSelectionChange={({ nativeEvent }) => {
            // Fabric's event carries the text it measured; one from before a synced body was
            // taken moves as the text view moved its caret.
            const text =
              'text' in nativeEvent && typeof nativeEvent.text === 'string'
                ? nativeEvent.text
                : undefined;
            const shown = displayOf(bodyNow.current).text.length;
            const at =
              text === undefined
                ? nativeEvent.selection
                : keptByTextView(nativeEvent.selection, text.length, shown);
            selectionNow.current = at;
            setSelection(at);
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
            lines={displayOf(body).lines}
            linkColor={colors.accentInk}
          />
        </TextInput>
        <View style={styles.actions}>
          <Button
            label={t('templates.new')}
            disabled={busy}
            onPress={onNew}
          />
          <LinkEditor
            title={t('templates.addLink')}
            disabled={busy}
            link={editableLinkAt(body, selection)}
            source={body}
            onChange={(link, text, href) => {
              const result = setLink(body, link, { text, href });
              reported.current = undefined;
              show(result.document, result.selection);
            }}
          />
          <PopUp
            label={t('templates.insertVariable')}
            accessibilityLabel={t('templates.insertVariable')}
            disabled={busy}
            pullsDown
            items={templateVariables.map((variable) => ({
              key: variable,
              title: variable,
              run: () => {
                const result = replaceSelection(
                  bodyNow.current,
                  selectionNow.current,
                  `{${variable}}`,
                );
                reported.current = undefined;
                show(result.document, result.selection);
              },
            }))}
          />
          <View style={styles.spacer} />
          <Button
            fill="accent"
            disabled={busy}
            label={t('drafts.templates.save')}
            onPress={() => {
              void save();
            }}
          />
        </View>
      </View>
    </>
  );
}

// Settings › Templates: each Mail Profile's templates, in a group of its own when there are
// several, then the chosen template's editor, the first one until another is chosen. They are read
// on opening, after each change, and after each synchronize on opening and returning to the app.
// fallow-ignore-next-line complexity -- The template settings suite covers each list state, Profile and New Template.
export function TemplateSettings({
  profiles,
}: {
  readonly profiles: readonly MailProfile[];
}) {
  const colors = usePalette();
  const { t } = useLocalization();
  const store = useMailTemplates();
  const leaveRef = use(SettingsLeave);
  const owners = [defaultProfile, ...profiles.map(({ id }) => id)];
  const ownersKey = owners.join('\n');
  // The Profiles listed now, for answers that arrive after a Profile was removed.
  const listed = useRef(owners);
  // Each Profile's last list read; undefined when its reads have all failed.
  const [lists, setLists] = useState<
    ReadonlyMap<string, readonly StoredMailTemplate[] | undefined>
  >(new Map());
  // A removed Profile's list goes at once, so it returns with a fresh read.
  const [listedKey, setListedKey] = useState(ownersKey);
  if (listedKey !== ownersKey) {
    setListedKey(ownersKey);
    setLists(
      (last) => new Map([...last].filter(([owner]) => owners.includes(owner))),
    );
  }
  // The open template as it was opened, so an edit outlives another device removing it.
  const [opened, setOpened] = useState<StoredMailTemplate>();
  // Changes when Don't Save discards, so the editor starts again.
  const [generation, setGeneration] = useState(0);
  // While New Template stores its template, the open one stays as it is.
  const [creating, setCreating] = useState(false);
  const anchor = useRef<View>(null);
  const question = useRef<{ readonly retire: () => void }>(undefined);
  useLayoutEffect(
    () => () => {
      question.current?.retire();
    },
    [],
  );
  // Each read is numbered as it starts; a Profile's list takes only a read newer than it shows.
  const requests = useRef(0);
  const applied = useRef(new Map<string, number>());
  // Reads started before a Profile was removed never apply to it.
  useLayoutEffect(() => {
    for (const owner of listed.current) {
      if (!owners.includes(owner)) {
        applied.current.set(owner, requests.current);
      }
    }
    listed.current = owners;
  });
  const readLists = useCallback(
    async (profilesRead: readonly string[]) => {
      requests.current += 1;
      const at = requests.current;
      const results = await Promise.all(
        profilesRead
          .filter((owner) => listed.current.includes(owner))
          .map(
            async (owner) =>
              [
                owner,
                await store.templates(owner).catch(() => undefined),
              ] as const,
          ),
      );
      const newer = results.filter(
        ([owner]) =>
          listed.current.includes(owner) &&
          (applied.current.get(owner) ?? 0) < at,
      );
      for (const [owner, list] of newer) {
        if (list !== undefined) {
          applied.current.set(owner, at);
        }
      }
      // A failed read keeps the Profile's last templates, but says No templates only when it read none.
      setLists((last) => {
        const next = new Map(last);
        for (const [owner, list] of newer) {
          const kept = last.get(owner);
          next.set(owner, list ?? (kept?.length ? kept : undefined));
        }
        return next;
      });
      return newer;
    },
    [store],
  );
  const read = useCallback(async () => {
    await readLists(ownersKey.split('\n'));
  }, [ownersKey, readLists]);
  // A stored template shows at once; reads begun before it never apply to its Profile.
  const stored = (
    profile: string,
    template: Omit<StoredMailTemplate, 'profile'>,
  ) => {
    // A save that finished after its Profile was removed leaves the cleared list alone.
    if (!listed.current.includes(profile)) {
      return;
    }
    applied.current.set(profile, requests.current);
    setLists((all) => {
      const list = all.get(profile) ?? [];
      const entry = { ...template, profile };
      return new Map(all).set(
        profile,
        list.some(({ id }) => id === template.id)
          ? list.map((each) => (each.id === template.id ? entry : each))
          : [...list, entry],
      );
    });
  };
  // Reads again once a synchronize, such as the one each change starts, has landed.
  const synchronized = useCallback(async () => {
    await store.synchronize();
    await read();
  }, [read, store]);
  useEffect(() => {
    void read();
    void synchronized();
    const subscription = AppState.addEventListener('change', (state) => {
      if (state === 'active') {
        void synchronized();
      }
    });
    return () => {
      subscription.remove();
    };
  }, [read, synchronized]);
  // Until one is chosen, the first template opens.
  const first = owners.flatMap((profile) => lists.get(profile) ?? []).at(0);
  if (opened === undefined && first !== undefined) {
    setOpened(first);
  }
  // A removed Profile's template reads as removed: it closes, or keeps its changes unsaved.
  const removed = opened !== undefined && !owners.includes(opened.profile);
  const find = (template: StoredMailTemplate) =>
    removed
      ? null
      : (lists.get(template.profile)?.find(({ id }) => id === template.id) ??
        null);
  const latest = opened === undefined ? undefined : find(opened);
  const open = async (template: StoredMailTemplate) => {
    if (creating) {
      return;
    }
    // The open template's own row keeps its edits: there is nothing to leave.
    if (opened?.profile === template.profile && opened.id === template.id) {
      return;
    }
    if (await mayLeave(leaveRef)) {
      setOpened(template);
    }
  };
  const notSaved = (detail: string) => {
    question.current = askNotSaved(anchor.current, t, detail);
  };
  // Names a new empty template of `profile`, as New Template from This Message… does, and opens it.
  const create = async (profile: string) => {
    if (creating || !(await mayLeave(leaveRef))) {
      return;
    }
    question.current?.retire();
    const naming = askForText(anchor.current, {
      title: t('drafts.templates.nameTitle'),
      detail: t('templates.newDetail'),
      buttons: [t('drafts.templates.save'), t('common.cancel')],
      field: t('drafts.templates.name'),
    });
    question.current = naming;
    const choice = await naming.answer;
    if (choice?.index !== 0 || anchor.current === null) {
      return;
    }
    const name = choice.text.trim();
    if (name === '') {
      notSaved(t('drafts.templates.needsName'));
      return;
    }
    if (!listed.current.includes(profile)) {
      notSaved(t('templates.profileRemoved'));
      return;
    }
    const template = { id: randomId(), name, subject: '', body: emptyDocument };
    setCreating(true);
    const saved = await store.save(profile, template).catch(() => false);
    if (anchor.current === null) {
      return;
    }
    setCreating(false);
    if (!saved) {
      notSaved(t('templates.newNotSaved'));
      return;
    }
    // A Profile removed meanwhile keeps the editor that is open.
    if (!listed.current.includes(profile)) {
      return;
    }
    // The row and its editor appear together; the refresh follows.
    stored(profile, template);
    setOpened({ ...template, profile });
    void synchronized();
  };
  // A Profile's templates; until its first read, nothing, and when no read succeeded, Try Again.
  const rows = (profile: string) => {
    const list = lists.get(profile);
    if (!lists.has(profile)) {
      return null;
    }
    if (list === undefined) {
      return (
        <SettingsRow title={t('drafts.templates.unavailable')}>
          <Button
            label={t('drafts.templates.tryAgain')}
            onPress={() => {
              void read();
            }}
          />
        </SettingsRow>
      );
    }
    if (list.length === 0) {
      return (
        <SettingsRow title={t('templates.none')}>
          <Button
            label={t('templates.new')}
            onPress={() => {
              void create(profile);
            }}
          />
        </SettingsRow>
      );
    }
    return list.map((template) => (
      <SettingsRowButton
        key={template.id}
        accessibilityLabel={template.name}
        accessibilityRole="button"
        accessibilityState={{
          selected: opened?.profile === profile && opened.id === template.id,
        }}
        onPress={() => {
          void open(template);
        }}>
        <SettingsRow title={template.name}>
          <SFSymbol
            name="chevron.right"
            semibold
            size={10}
            color={colors.labelTertiary}
            style={styles.chevron}
          />
        </SettingsRow>
      </SettingsRowButton>
    ));
  };
  return (
    <>
      {owners.map((profile, index) => (
        <SettingsGroup
          key={profile}
          ref={index === 0 ? anchor : null}
          title={
            owners.length === 1
              ? t('settings.destinations.templates')
              : profileName(t, profile, profiles)
          }>
          {rows(profile)}
        </SettingsGroup>
      ))}
      {opened === undefined || latest === undefined ? null : (
        <TemplateEditor
          key={`${opened.profile}\n${opened.id}\n${generation}`}
          template={opened}
          latest={latest}
          profileRemoved={removed}
          locked={creating}
          onSaved={(template) => {
            stored(opened.profile, template);
            void read();
            void synchronized();
          }}
          onNew={() => {
            void create(opened.profile);
          }}
          onGone={() => {
            setOpened(undefined);
          }}
          readList={async () => {
            const [result] = await readLists([opened.profile]);
            return result?.[1];
          }}
          onDiscard={() => {
            // A fresh editor, then a fresh read: it shows what is stored, or closes once removed.
            setGeneration((last) => last + 1);
            void read();
          }}
        />
      )}
    </>
  );
}
