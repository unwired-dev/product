import type {
  MailTemplate,
  StoredMailTemplate,
} from '@private-email/mail-core/mail-templates';
import type {
  MailProfile,
  Registration,
} from '@private-email/mail-core/registration';
import type {
  SemanticDocument,
  Selection,
} from '@private-email/mail-core/semantic-document';
import type { ReactElement, RefObject } from 'react';

import {
  Host,
  Button as SwiftUIButton,
  Text as SwiftUIText,
} from '@expo/ui/swift-ui';
import {
  background,
  buttonStyle,
  contentShape,
  font,
  foregroundStyle,
  frame,
  disabled as inactive,
  shapes,
} from '@expo/ui/swift-ui/modifiers';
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
import {
  ipadListScale,
  radius,
  spacing,
  typography,
} from '@private-email/mail-core/theme';
import * as Struct from 'effect/Struct';
import {
  useCallback,
  useEffect,
  useLayoutEffect,
  useRef,
  useState,
} from 'react';
import {
  AppState,
  Pressable,
  StyleSheet,
  Alert as SystemAlert,
  Text,
  TextInput,
  View,
} from 'react-native';

import {
  DisplayLines,
  LinkEditor,
  useLinkEditor,
} from './composer-controls.tsx';
import { MenuButton, SFSymbol } from './design.tsx';
import { useLocalization } from './localization.ts';
import { useMailTemplates } from './mail-templates-context.ts';
import {
  settingsButton,
  SettingsActionRow,
  InlinePushButtons,
  SettingsGroup,
  SettingsRow,
  settingsColumns,
} from './settings.tsx';
import { textStyles, useLargeText, usePalette } from './theme.ts';

// iPad scales the Mac editor by 1.15, as its Settings do.
const scaled = (value: number) =>
  settingsColumns ? value * ipadListScale : value;
const fieldText = settingsColumns ? typography.ipadList.body : textStyles.body;

const actionSlop = (44 - 28 * ipadListScale) / 2;
// What iPad's Subject input reaches past its box so it is 44pt tall.
const subjectSlop = (44 - fieldText.lineHeight - 12 * ipadListScale) / 2;

const styles = StyleSheet.create({
  editor: { gap: scaled(10), padding: scaled(14) },
  subject: {
    flexDirection: 'row',
    alignItems: 'center',
    gap: settingsColumns ? spacing.s * ipadListScale : 10,
    paddingHorizontal: settingsColumns ? 10 * ipadListScale : spacing.l,
    paddingVertical: settingsColumns ? 0 : 15,
  },
  bordered: {
    borderWidth: ipadListScale,
    borderRadius: radius.control * ipadListScale,
    borderCurve: 'continuous',
  },
  // On iPad the input reaches past its 34pt box, so its hit area is 44pt tall.
  subjectInput: {
    ...fieldText,
    flex: 1,
    padding: 0,
    paddingVertical: settingsColumns ? 6 * ipadListScale + subjectSlop : 0,
    marginVertical: settingsColumns ? -subjectSlop : 0,
    minHeight: settingsColumns ? 44 : 0,
  },
  body: {
    ...fieldText,
    minHeight: scaled(90),
    padding: settingsColumns ? spacing.m * ipadListScale : 0,
  },
  bodyBorder: { borderRadius: 8 * ipadListScale },
  // iPhone's body under a rule that runs from the text to the group's trailing edge.
  bodyBlock: {
    borderTopWidth: 1,
    marginLeft: spacing.l,
    paddingRight: spacing.l,
    paddingTop: 13,
    paddingBottom: 15,
  },
  actions: {
    flexDirection: 'row',
    flexWrap: 'wrap',
    alignItems: 'center',
    columnGap: spacing.s * ipadListScale,
    // Wrapped rows keep their 44pt targets apart.
    rowGap: 2 * actionSlop,
  },
  // A push button's 44pt hit area around its drawn bounds; `slop` on the view that takes the touch
  // keeps the row at the drawn height.
  target: { paddingVertical: actionSlop, alignItems: 'flex-start' },
  slop: { marginVertical: settingsColumns ? -actionSlop : 0 },
  // At large text sizes Add Link's host takes the row's width, so a long title wraps inside it.
  wide: { width: '100%' },
  // The Settings list's disclosure: a 17pt semibold chevron centred in a 13pt slot.
  disclosure: { width: 13, alignItems: 'center' },
  // The Mac push button at 1.15, as Settings' own push buttons draw it.
  pushButton: {
    maxWidth: '100%',
    minHeight: 28 * ipadListScale,
    justifyContent: 'center',
    paddingHorizontal: spacing.m * ipadListScale,
    borderRadius: radius.control * ipadListScale,
    borderCurve: 'continuous',
  },
  pushLabel: { fontSize: 13 * ipadListScale, lineHeight: 16 * ipadListScale },
  spacer: { flex: 1 },
  // The frames set Save Template 26pt below the actions.
  save: { marginTop: 16 },
  disabled: { opacity: 0.4 },
});

// Says a template was not saved, and why.
const notSaved = (
  t: ReturnType<typeof useLocalization>['t'],
  detail: string,
) => {
  SystemAlert.alert(t('drafts.templates.notSaved'), detail, [
    { text: t('common.ok') },
  ]);
};

// Changes left in an editor whose save was refused, by Profile and template: the template opens
// with them again.
const kept = new Map<
  string,
  Readonly<{
    subject: string;
    body: SemanticDocument;
    expected: MailTemplate | null;
  }>
>();
const keyOf = ({ profile, id }: StoredMailTemplate) => `${profile}\n${id}`;
// Saves in flight, by Profile and template, to whether each stored and the version a later save
// replaces: the one it stored, or after a refusal the one it expected. A later save waits for them.
const inFlight = new Map<
  string,
  Promise<Readonly<{ saved: boolean; version: MailTemplate | null }>>
>();

// Sign-out keeps nothing of the account: it ends the session, whose kept changes and saves in
// flight go with it, and whose editors keep, store and say nothing more.
let session = 0;
const watched = new WeakSet<object>();
const forgetOnSignOut = (
  registration: Pick<Registration, 'getSnapshot' | 'subscribe'>,
) => {
  if (watched.has(registration)) {
    return;
  }
  watched.add(registration);
  registration.subscribe(() => {
    if (registration.getSnapshot().snapshot.kind === 'signed-out') {
      session += 1;
      kept.clear();
      inFlight.clear();
    }
  });
};

// Resolves whether the open editor may be left, asking about its changes first.
type Leave = RefObject<(() => Promise<boolean>) | undefined>;

// An action of the editor: an iPhone row with its symbol, or an iPad push button.
function Action({
  label,
  icon,
  disabled,
  onPress,
}: {
  readonly label: string;
  readonly icon: string;
  readonly disabled: boolean;
  readonly onPress?: (() => void) | undefined;
}) {
  const colors = usePalette();
  const look: ReactElement = settingsColumns ? (
    <View style={styles.target}>
      <View
        style={[
          styles.pushButton,
          { backgroundColor: colors.fillQuiet },
          disabled && styles.disabled,
        ]}>
        <Text style={[styles.pushLabel, { color: colors.textPrimary }]}>
          {label}
        </Text>
      </View>
    </View>
  ) : (
    <SettingsRow
      icon={icon}
      title={label}
      titleTone="accent"
      disabled={disabled}
    />
  );
  return onPress === undefined ? (
    look
  ) : (
    <Pressable
      accessibilityLabel={label}
      accessibilityRole="button"
      accessibilityState={{ disabled }}
      disabled={disabled}
      onPress={onPress}>
      {look}
    </Pressable>
  );
}

// iPad's Add Link in the action row, with the push buttons' hit area.
function LinkSlot({
  wide,
  children,
}: {
  readonly wide: boolean;
  readonly children: ReactElement;
}) {
  return <View style={[styles.slop, wide && styles.wide]}>{children}</View>;
}

// iPhone's Save Template: the capsule below the editor.
function SaveCapsule({
  disabled,
  onPress,
}: {
  readonly disabled: boolean;
  readonly onPress: () => void;
}) {
  const colors = usePalette();
  const { t } = useLocalization();
  return (
    <Host
      matchContents={{ vertical: true }}
      style={styles.save}>
      <SwiftUIButton
        onPress={onPress}
        modifiers={[buttonStyle('plain'), inactive(disabled)]}>
        <SwiftUIText
          modifiers={[
            font({ textStyle: 'headline' }),
            foregroundStyle(colors.accentOnFill),
            frame({ maxWidth: Infinity, minHeight: 50 }),
            background(colors.accentFill, shapes.capsule()),
            contentShape(shapes.capsule()),
          ]}>
          {t('drafts.templates.save')}
        </SwiftUIText>
      </SwiftUIButton>
    </Host>
  );
}

// The open template's editor: its subject and formatted body, which Save Template stores. A
// version another device stores shows here while there are no changes; with changes, Save Template
// says it changed and stores them on the next try. Leaving Settings stores the changes, and a
// refused save keeps them for the next time the template opens.
// fallow-ignore-next-line complexity -- The template settings suite covers each save, refusal and leave.
function TemplateEditor({
  template,
  latest,
  leaveRef,
  onSaved,
  onNew,
  onGone,
  onDiscard,
  readList,
  profileRemoved,
  locked,
  signedIn,
}: {
  readonly template: StoredMailTemplate;
  // The stored version as last read, or null once another device removed it.
  readonly latest: StoredMailTemplate | null;
  readonly leaveRef: Leave;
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
  // Whether the Product Account the destination opened under is still signed in, in that session.
  readonly signedIn: () => boolean;
}) {
  const colors = usePalette();
  // At large text sizes the iPad push buttons take the row's width and wrap their titles.
  const large = useLargeText();
  const { t } = useLocalization();
  // An editor of an ended session says nothing more.
  const say = (detail: string) => {
    if (signedIn()) {
      notSaved(t, detail);
    }
  };
  const store = useMailTemplates();
  const linkEditor = useLinkEditor();
  // The version the changes are made from, and the stored version a save replaces: after a
  // refused save, the one it found, or null when it found the template removed.
  const opening = latest ?? template;
  // Read on every render, but only the first one's states take it.
  const restored = kept.get(keyOf(template));
  const [base, setBase] = useState<MailTemplate>(opening);
  const [expected, setExpected] = useState<MailTemplate | null>(
    restored === undefined ? opening : restored.expected,
  );
  const [subject, setSubject] = useState(restored?.subject ?? opening.subject);
  const [body, setBody] = useState<SemanticDocument>(
    restored?.body ?? opening.body,
  );
  const [selection, setSelection] = useState<Selection>({ start: 0, end: 0 });
  const [placed, setPlaced] = useState<Selection>();
  // Reopened while its changes still save from an editor left meanwhile, the fields wait for it.
  const waitFor = useRef(inFlight.get(keyOf(template)));
  const [saving, setSaving] = useState(() => inFlight.has(keyOf(template)));
  const busy = saving || locked;
  // The latest body and selection, ahead of rendering; opening a menu takes the body's focus.
  const bodyNow = useRef(body);
  const selectionNow = useRef(selection);
  const mounted = useRef(true);
  const show = (next: SemanticDocument, at?: Selection) => {
    bodyNow.current = next;
    setBody(next);
    if (at !== undefined) {
      selectionNow.current = at;
      setSelection(at);
      setPlaced(at);
    }
  };
  // The version the changes are made from, ahead of rendering once a save stores them.
  const baseNow = useRef(base);
  useLayoutEffect(() => {
    bodyNow.current = body;
    baseNow.current = base;
  });
  // A synced version places the caret at its end, where Insert Variable writes next.
  useLayoutEffect(() => {
    selectionNow.current = selection;
  });
  // A field being edited; a synced version waits until none is, so no keystroke races it.
  const [focused, setFocused] = useState(false);
  const focus = {
    onBlur: () => {
      setFocused(false);
    },
    onFocus: () => {
      setFocused(true);
    },
  };
  const edited = !sameContent(base, { ...base, subject, body });
  const name = latest?.name ?? template.name;
  // Another device's version shows while there are no changes, outside the fields; its removal
  // closes the editor.
  const [read, setRead] = useState(latest);
  if (read !== latest && !edited && !focused) {
    setRead(latest);
    if (latest !== null) {
      setExpected(latest);
    }
    if (latest !== null && !sameContent(latest, base)) {
      const end = displayOf(latest.body).text.length;
      setBase(latest);
      setSubject(latest.subject);
      setBody(latest.body);
      setSelection({ start: end, end });
      setPlaced({ start: end, end });
      // Add Link open on the replaced text would apply to other characters.
      linkEditor.setShown(false);
    }
  }
  const gone = !edited && latest === null;
  useEffect(() => {
    if (gone) {
      onGone();
    }
  }, [gone, onGone]);
  const keep = (next: MailTemplate) => {
    const entry = { subject: next.subject, body: next.body, expected };
    kept.set(keyOf(template), entry);
    return entry;
  };
  // Stores the changes after any earlier save of the template; a refused save keeps them for the
  // template's next opening, and a newer edit kept meanwhile stays.
  const persist = async (next: MailTemplate & { id: string }) => {
    if (!signedIn()) {
      return false;
    }
    const key = keyOf(template);
    const entry = keep(next);
    const earlier = inFlight.get(key);
    const run = (async () => {
      const before = await earlier;
      const against = before === undefined ? expected : before.version;
      // A session that ended while an earlier save ran stores nothing.
      if (!signedIn()) {
        return { saved: false, version: against };
      }
      const saved = await store
        .save(template.profile, next, against)
        .catch(() => false);
      if (saved && kept.get(key) === entry) {
        kept.delete(key);
      }
      return { saved, version: saved ? next : against };
    })();
    inFlight.set(key, run);
    const { saved } = await run;
    if (inFlight.get(key) === run) {
      inFlight.delete(key);
    }
    return saved;
  };
  const onSavedNow = useRef(onSaved);
  const signedInNow = useRef(signedIn);
  useEffect(() => {
    const earlier = waitFor.current;
    if (earlier === undefined) {
      return;
    }
    void (async () => {
      const { saved, version } = await earlier;
      if (!mounted.current || !signedInNow.current()) {
        return;
      }
      waitFor.current = undefined;
      // Its stored changes are the version the next save replaces; refused, they stay changes.
      if (saved && version !== null) {
        setBase(version);
        setExpected(version);
        onSavedNow.current({ ...version, id: template.id });
      }
      setSaving(false);
    })();
  }, [template.id]);
  // The changes as Save Template stores them. Settings edits no recipients: they stay as the
  // version this edit replaces has them.
  const changes = () => ({
    ...Struct.pick(expected ?? base, ['to', 'cc', 'bcc']),
    id: template.id,
    name,
    subject,
    body: bodyNow.current,
  });
  // fallow-ignore-next-line complexity -- The template settings suite covers a save and a refused save; the removed-Profile branch is the Mac pane's.
  const write = async () => {
    if (profileRemoved) {
      say(t('templates.profileRemoved'));
      return false;
    }
    const next = changes();
    const saved = await persist(next);
    if (!mounted.current) {
      // Settings closed while it saved; the changes wait for the template's next opening.
      if (!saved) {
        say(t('templates.notSavedDetail'));
      }
      return saved;
    }
    if (saved) {
      baseNow.current = next;
      setBase(next);
      setExpected(next);
      onSaved(next);
      return true;
    }
    // Why it was refused: another device's change keeps these changes, which the next try stores.
    const list = await readList();
    if (!mounted.current) {
      say(t('templates.notSavedDetail'));
      return false;
    }
    const current = list?.find(({ id }) => id === template.id);
    if (list !== undefined && expected !== null && current === undefined) {
      setExpected(null);
      say(t('templates.removedElsewhere'));
    } else if (
      current !== undefined &&
      (expected === null || !sameContent(current, expected))
    ) {
      setExpected(current);
      say(t('templates.changedElsewhere'));
    } else {
      say(t('templates.notSavedDetail'));
    }
    return false;
  };
  // One save at a time: Save Template and the leave question share the one in flight.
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
  // Don't Save discards the changes, so leaving stores nothing.
  const discarded = useRef(false);
  // Resolves whether to leave for another template: at once without changes, after a save in
  // flight with its result, otherwise as the person answers.
  // fallow-ignore-next-line complexity -- The template settings suite covers leaving with and without changes.
  const leave = async () => {
    if (pending.current !== undefined) {
      return pending.current;
    }
    // Reopened while its changes save, it leaves once they are stored; refused, they stay here.
    if (waitFor.current !== undefined) {
      const { saved } = await waitFor.current;
      return saved;
    }
    if (!edited) {
      return true;
    }
    // oxlint-disable-next-line promise/avoid-new -- The alert answers through its button callbacks.
    const choice = await new Promise<number>((resolve) => {
      SystemAlert.alert(
        t('templates.saveQuestion', { name }),
        t('templates.saveQuestionDetail'),
        [
          {
            text: t('drafts.saveAction'),
            onPress: () => {
              resolve(0);
            },
          },
          {
            text: t('drafts.dontSave'),
            onPress: () => {
              resolve(1);
            },
          },
          {
            text: t('common.cancel'),
            style: 'cancel',
            onPress: () => {
              resolve(2);
            },
          },
        ],
        {
          cancelable: true,
          onDismiss: () => {
            resolve(2);
          },
        },
      );
    });
    if (!mounted.current || !signedIn()) {
      return false;
    }
    if (choice === 1) {
      discarded.current = true;
      kept.delete(keyOf(template));
      onDiscard();
    }
    if (choice !== 0) {
      return choice === 1;
    }
    return save();
  };
  // Leaving Settings with changes stores them; a refused save says so. Another Product Account
  // signed in meanwhile receives nothing.
  // fallow-ignore-next-line complexity -- The template settings suite covers leaving Settings with kept, stored and refused changes.
  const leaveSettings = () => {
    const next = changes();
    const changed = !sameContent(baseNow.current, {
      ...baseNow.current,
      subject,
      body: next.body,
    });
    // Changes undone back to the stored version leave nothing kept.
    if (!changed && !pending.current && !saving) {
      kept.delete(keyOf(template));
    }
    // A save in flight, this editor's or the one it waits for, reports its own result.
    if (
      !changed ||
      discarded.current ||
      profileRemoved ||
      pending.current ||
      saving ||
      !signedIn()
    ) {
      return;
    }
    // After a refused save only Save Template replaces the stored version, so leaving keeps them.
    // Changes kept by a save still in flight are stored after it.
    if (kept.has(keyOf(template)) && !inFlight.has(keyOf(template))) {
      keep(next);
      say(t('templates.notSavedDetail'));
      return;
    }
    void (async () => {
      if (await persist(next)) {
        onSaved(next);
      } else {
        say(t('templates.notSavedDetail'));
      }
    })();
  };
  const leaveNow = useRef(leaveSettings);
  useLayoutEffect(() => {
    leaveNow.current = leaveSettings;
    leaveRef.current = leave;
    onSavedNow.current = onSaved;
    signedInNow.current = signedIn;
  });
  useLayoutEffect(
    () => () => {
      mounted.current = false;
      leaveRef.current = undefined;
      leaveNow.current();
    },
    [leaveRef],
  );
  const insertVariable = (variable: string) => {
    const result = replaceSelection(
      bodyNow.current,
      selectionNow.current,
      `{${variable}}`,
    );
    show(result.document, result.selection);
  };
  const field = settingsColumns
    ? [
        styles.bordered,
        {
          backgroundColor: colors.surfaceContent,
          borderColor: colors.separator,
        },
      ]
    : null;
  const subjectField = (
    <View style={[styles.subject, field]}>
      <Text style={[fieldText, { color: colors.textSecondary }]}>
        {t('templates.subject')}
      </Text>
      <TextInput
        accessibilityLabel={t('templates.subject')}
        {...focus}
        editable={!busy}
        onChangeText={setSubject}
        style={[styles.subjectInput, { color: colors.textPrimary }]}
        value={subject}
      />
    </View>
  );
  const bodyField = (
    <TextInput
      accessibilityLabel={t('templates.body', { name })}
      {...focus}
      editable={!busy}
      multiline
      onChangeText={(text) => {
        const result = applyText(bodyNow.current, text, {
          selection: selectionNow.current,
        });
        show(result.document, result.selection);
      }}
      onSelectionChange={({ nativeEvent }) => {
        selectionNow.current = nativeEvent.selection;
        setSelection(nativeEvent.selection);
        setPlaced(undefined);
      }}
      scrollEnabled={false}
      selection={placed}
      style={[
        styles.body,
        field,
        settingsColumns && styles.bodyBorder,
        { color: colors.textPrimary },
      ]}>
      <DisplayLines
        lines={displayOf(body).lines}
        linkColor={colors.accentInk}
      />
    </TextInput>
  );
  const insert = (
    <MenuButton
      accessibilityLabel={t('templates.insertVariable')}
      disabled={busy}
      style={styles.slop}
      sections={[
        {
          items: templateVariables.map((variable) => ({
            key: variable,
            title: variable,
            symbol: '',
            run: () => {
              insertVariable(variable);
            },
          })),
        },
      ]}>
      <Action
        label={t('templates.insertVariable')}
        icon="curlybraces"
        disabled={busy}
      />
    </MenuButton>
  );
  const link = (
    <LinkEditor
      state={linkEditor}
      disabled={busy}
      link={editableLinkAt(body, selection)}
      popover={settingsColumns}
      fill
      renderMenu={(item) => (
        <Action
          label={t('templates.addLink')}
          icon="link"
          disabled={item.disabled === true}
          onPress={
            'run' in item
              ? () => {
                  void item.run();
                }
              : undefined
          }
        />
      )}
      onChange={(target, text, href) => {
        const result = setLink(body, target, { text, href });
        show(result.document, result.selection);
      }}
    />
  );
  const button = settingsButton(busy);
  if (settingsColumns) {
    return (
      <SettingsGroup title={t('templates.edit', { name })}>
        <View style={styles.editor}>
          <Text
            style={[
              typography.ipadList.subheadline,
              { color: colors.textSecondary },
            ]}>
            {t('templates.hint')}
          </Text>
          {subjectField}
          {bodyField}
          <InlinePushButtons value={!large}>
            <View style={styles.actions}>
              {button(t('templates.new'), async () => {
                onNew();
              })}
              <LinkSlot wide={large}>{link}</LinkSlot>
              {insert}
              <View style={styles.spacer} />
              {button(
                t('drafts.templates.save'),
                // oxlint-disable-next-line react/refs, react-hooks-js/refs -- settingsButton calls the action only from its button's onPress, never during render.
                async () => {
                  await save();
                },
                { prominent: true },
              )}
            </View>
          </InlinePushButtons>
        </View>
      </SettingsGroup>
    );
  }
  return (
    <>
      <SettingsGroup title={t('templates.edit', { name })}>
        {subjectField}
        <View style={[styles.bodyBlock, { borderTopColor: colors.separator }]}>
          {bodyField}
        </View>
      </SettingsGroup>
      <SettingsGroup>
        {insert}
        {link}
        <Action
          label={t('templates.new')}
          icon="plus"
          disabled={busy}
          onPress={onNew}
        />
      </SettingsGroup>
      <SaveCapsule
        disabled={busy}
        onPress={() => {
          void save();
        }}
      />
    </>
  );
}

// Settings › Templates: each Mail Profile's templates, in a group of its own when there are
// several, then the chosen template's editor, the first one until another is chosen. They are read
// on opening, after each change, and after each synchronize on opening and returning to the app.
// fallow-ignore-next-line complexity -- The template settings suite covers each list state, Profile and New Template.
export function TemplateSettings({
  profiles,
  registration,
}: {
  readonly profiles: readonly MailProfile[];
  readonly registration: Pick<Registration, 'getSnapshot' | 'subscribe'>;
}) {
  const colors = usePalette();
  const { t } = useLocalization();
  const store = useMailTemplates();
  const leaveRef: Leave = useRef(undefined);
  const accountOf = () => {
    const { snapshot } = registration.getSnapshot();
    return snapshot.kind === 'signed-out'
      ? undefined
      : snapshot.productAccountId;
  };
  // The Product Account signed in on opening, which alone receives changes stored on leaving.
  const account = useRef(accountOf());
  const openedIn = useRef(session);
  const signedIn = () =>
    openedIn.current === session && accountOf() === account.current;
  useEffect(() => {
    forgetOnSignOut(registration);
  }, [registration]);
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
  const mounted = useRef(true);
  useLayoutEffect(
    () => () => {
      mounted.current = false;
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
  // fallow-ignore-start code-duplication -- Mac Settings reads templates the same way: the apps share no UI package.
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
      // A failed read keeps the Profile's last templates, but says unavailable when it read none.
      if (mounted.current) {
        // fallow-ignore-next-line complexity -- The template settings suite covers each list state.
        setLists((last) => {
          const next = new Map(last);
          for (const [owner, list] of newer) {
            const shown = last.get(owner);
            next.set(owner, list ?? (shown?.length ? shown : undefined));
          }
          return next;
        });
      }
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
    if (!mounted.current || !listed.current.includes(profile)) {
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
  // fallow-ignore-end code-duplication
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
  const mayLeave = async () => (await leaveRef.current?.()) ?? true;
  // fallow-ignore-next-line complexity -- The template settings suite covers opening with and without changes.
  const open = async (template: StoredMailTemplate) => {
    if (creating) {
      return;
    }
    // The open template's own row keeps its edits: there is nothing to leave.
    if (opened?.profile === template.profile && opened.id === template.id) {
      return;
    }
    if (await mayLeave()) {
      setOpened(template);
    }
  };
  // Names a new empty template of `profile`, as New Template from This Message… does, and opens it.
  // fallow-ignore-next-line complexity -- The template settings suite and journey cover New Template in each Profile.
  const create = async (profile: string) => {
    if (creating || !(await mayLeave()) || !mounted.current || !signedIn()) {
      return;
    }
    // oxlint-disable-next-line promise/avoid-new -- The alert answers through its button callbacks.
    const entered = await new Promise<string | undefined>((resolve) => {
      SystemAlert.prompt(
        t('drafts.templates.nameTitle'),
        t('templates.newDetail'),
        [
          {
            text: t('common.cancel'),
            style: 'cancel',
            onPress: () => {
              resolve(undefined);
            },
          },
          {
            text: t('drafts.templates.save'),
            isPreferred: true,
            onPress: (text?: string) => {
              resolve(text ?? '');
            },
          },
        ],
        'plain-text',
      );
    });
    if (entered === undefined || !mounted.current || !signedIn()) {
      return;
    }
    const name = entered.trim();
    if (name === '') {
      notSaved(t, t('drafts.templates.needsName'));
      return;
    }
    if (!listed.current.includes(profile)) {
      notSaved(t, t('templates.profileRemoved'));
      return;
    }
    const template = { id: randomId(), name, subject: '', body: emptyDocument };
    setCreating(true);
    const saved = await store.save(profile, template).catch(() => false);
    if (!mounted.current) {
      return;
    }
    setCreating(false);
    if (!signedIn()) {
      return;
    }
    if (!saved) {
      notSaved(t, t('templates.newNotSaved'));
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
  const button = settingsButton(false);
  // A Profile's templates; until its first read, nothing, and when no read succeeded, Try Again.
  const rows = (profile: string) => {
    const list = lists.get(profile);
    if (!lists.has(profile)) {
      return null;
    }
    if (list === undefined) {
      return (
        <SettingsRow title={t('drafts.templates.unavailable')}>
          {button(t('drafts.templates.tryAgain'), read)}
        </SettingsRow>
      );
    }
    if (list.length === 0) {
      return (
        <SettingsRow title={t('templates.none')}>
          {button(t('templates.new'), () => create(profile))}
        </SettingsRow>
      );
    }
    return list.map((template) => (
      <SettingsActionRow
        key={template.id}
        label={template.name}
        selected={opened?.profile === profile && opened.id === template.id}
        disabled={false}
        onPress={() => {
          void open(template);
        }}>
        <SettingsRow title={template.name}>
          {/* iPhone draws the Settings list's disclosure in its 13pt slot; iPad the Mac pane's, at 1.15. */}
          <View style={settingsColumns ? undefined : styles.disclosure}>
            <SFSymbol
              name="chevron.right"
              semibold={!settingsColumns}
              size={settingsColumns ? 12 * ipadListScale : 17}
              color={
                settingsColumns ? colors.textSecondary : colors.labelTertiary
              }
            />
          </View>
        </SettingsRow>
      </SettingsActionRow>
    ));
  };
  return (
    <>
      {/* oxlint-disable-next-line react/refs, react-hooks-js/refs -- settingsButton calls each row's action only from its button's onPress, never during render. */}
      {owners.map((profile) => (
        <SettingsGroup
          key={profile}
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
          key={`${keyOf(opened)}\n${generation}`}
          template={opened}
          latest={latest}
          leaveRef={leaveRef}
          profileRemoved={removed}
          locked={creating}
          signedIn={signedIn}
          onSaved={(template) => {
            // A session that ended meanwhile neither lists nor synchronizes it.
            if (!signedIn()) {
              return;
            }
            stored(opened.profile, template);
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
