import type { ImapInbox } from '@private-email/mail-core/imap-inbox';
import type { GmailInbox } from '@private-email/mail-core/inbox-store';
import type {
  EarlierResponse,
  Invitation,
  InvitationChoice,
  InvitationDetails,
  InvitationStatus,
} from '@private-email/mail-core/invitations';
import type { ReactNode } from 'react';

import {
  Alert,
  Button,
  Host,
  HStack,
  Label,
  Spacer,
  Text as SwiftUIText,
  VStack,
} from '@expo/ui/swift-ui';
import {
  accessibilityAddTraits,
  accessibilityLabel as spokenLabel,
  buttonBorderShape,
  buttonStyle,
  disabled,
  fixedSize,
  font,
  frame,
  tint,
} from '@expo/ui/swift-ui/modifiers';
import {
  alsoInvited,
  imapInvitationResponses,
  imapServer,
  invitationProvider,
  invitationOf,
  invitationOrganizerTime,
  invitationResponses,
  createInvitationFormats,
  invitationResponding,
  invitationChoiceKeys,
  invitationRepeats,
  invitationWas,
  invitationWhen,
  organizerName,
} from '@private-email/mail-core/invitations';
import { radius, spacing } from '@private-email/mail-core/theme';
import {
  createContext,
  use,
  useEffect,
  useMemo,
  useRef,
  useState,
  useSyncExternalStore,
} from 'react';
import {
  AccessibilityInfo,
  ActivityIndicator,
  Platform,
  StyleSheet,
  Text,
  View,
} from 'react-native';

import { SFSymbol } from './design.tsx';
import { useLocalization } from './localization.ts';
import { useMailbox, useMailboxes, useOutbox } from './mailbox.tsx';
import { AccountContext } from './registration-gate.tsx';
import { textStyles, useLargeText, usePalette } from './theme.ts';

// Opens another message of the reader's mailbox in its place, such as an invitation's newer
// version; a reader without it opens none.
export const OpenMessageContext = createContext<
  ((id: string) => void) | undefined
>(undefined);

// Shows the Outbox, where an IMAP mailbox's invitation response waits; a reader without it offers
// none.
export const ShowOutboxContext = createContext<(() => void) | undefined>(
  undefined,
);

// The iPhone and iPad card follows the Mac one in touch sizes: 14pt inset, Subheadline text, 18pt
// corners on iPhone and the 10pt card corners iPad shares with Mac.
// A row's value moves below its label when larger text leaves it too little room.
const styles = StyleSheet.create({
  card: {
    gap: spacing.m,
    padding: 14,
    borderRadius:
      Platform.OS === 'ios' && Platform.isPad ? radius.card : radius.touchCard,
    borderCurve: 'continuous',
  },
  heading: { flexDirection: 'row', alignItems: 'center', gap: spacing.s },
  headingText: { flex: 1 },
  badge: {
    paddingHorizontal: spacing.s,
    paddingVertical: 2,
    borderRadius: radius.badgeTouch,
    borderCurve: 'continuous',
  },
  title: { ...textStyles.headline },
  struck: { textDecorationLine: 'line-through' },
  details: { gap: 6 },
  row: { flexDirection: 'row', flexWrap: 'wrap', gap: spacing.s },
  label: { ...textStyles.subheadline, minWidth: 76 },
  value: { flexGrow: 1, flexShrink: 1, flexBasis: 160, gap: 2 },
  text: { ...textStyles.subheadline },
  emphasized: { ...textStyles.subheadlineEmphasized },
  smallEmphasized: { ...textStyles.footnote, fontWeight: '600' },
  status: {
    gap: 10,
    paddingTop: spacing.m,
    borderTopWidth: StyleSheet.hairlineWidth,
  },
  statusRow: { flexDirection: 'row', gap: spacing.s },
  statusText: { flex: 1, gap: 2 },
});

type InvitationInbox = Pick<
  GmailInbox,
  | 'keepsMessageIds'
  | 'send'
  | 'findSent'
  | 'findMessage'
  | 'getSnapshot'
  | 'subscribe'
  | 'responseSource'
  | 'load'
  | 'recordResponse'
>;

const choices = ['accepted', 'tentative', 'declined'] as const;
// The meeting's date and time formats in the person's language.
const useFormats = () => {
  const { settings } = useLocalization();
  return useMemo(
    () => createInvitationFormats(settings.locale),
    [settings.locale],
  );
};

// Each row is one VoiceOver element that speaks its label and values.
function DetailRow({
  label,
  spoken,
  children,
}: {
  readonly label: string;
  readonly spoken: readonly string[];
  readonly children: ReactNode;
}) {
  const colors = usePalette();
  return (
    <View
      accessible
      accessibilityLabel={[label, ...spoken].join(', ')}
      style={styles.row}>
      <Text style={[styles.label, { color: colors.textSecondary }]}>
        {label}
      </Text>
      <View style={styles.value}>{children}</View>
    </View>
  );
}

function Details({
  details,
  invited,
  earlier,
  older,
  unanswerable,
}: {
  readonly details: InvitationDetails;
  // Who was invited, then secondary lines about them; a meeting nobody can answer has no row.
  readonly invited?: readonly string[];
  // The response to an earlier revision at another time, which marks this one as updated.
  readonly earlier?: EarlierResponse | undefined;
  // A revision older than one the person answered, which has no Invited row.
  readonly older?: boolean;
  // Why nobody can answer it: a cancellation is struck through, and a series update that
  // names no one meeting has no repeats line.
  readonly unanswerable?: 'cancelled' | 'ambiguous';
}) {
  const colors = usePalette();
  const { t } = useLocalization();
  const formats = useFormats();
  const when = invitationWhen(t, formats, details);
  const theirs = invitationOrganizerTime(t, formats, details);
  const repeats =
    unanswerable === 'ambiguous'
      ? undefined
      : invitationRepeats(t, formats, details);
  const was =
    earlier === undefined ? undefined : invitationWas(t, formats, earlier);
  const cancelled = unanswerable === 'cancelled';
  const invitedBy =
    details.recurrence === undefined
      ? 'invitation.from'
      : 'invitation.fromOneMeeting';
  const from = t(cancelled ? 'invitation.cancelledBy' : invitedBy, {
    name: organizerName(details),
  });
  const revised = older
    ? t('invitation.olderVersion')
    : was && t('invitation.updated');
  const badge = cancelled ? t('invitation.cancelled') : revised;
  const title = details.summary ?? t('invitation.untitled');
  const organizer = [
    ...new Set([organizerName(details), details.organizer.address]),
  ];
  return (
    <>
      <View
        accessible
        accessibilityLabel={
          was === undefined && !older ? from : `${from}, ${badge}`
        }
        style={styles.heading}>
        <SFSymbol
          name={cancelled ? 'xmark' : 'calendar'}
          color={cancelled ? colors.textSecondary : colors.accentInk}
        />
        <Text
          style={[
            styles.smallEmphasized,
            styles.headingText,
            { color: colors.textSecondary },
          ]}>
          {from}
        </Text>
        {badge === undefined ? null : (
          <View
            style={[
              styles.badge,
              { backgroundColor: colors.accentSelectionSubtle },
            ]}>
            <Text style={[styles.smallEmphasized, { color: colors.accentInk }]}>
              {badge}
            </Text>
          </View>
        )}
      </View>
      <View
        accessible
        accessibilityRole="header"
        accessibilityLabel={title}>
        <Text
          style={[
            styles.title,
            cancelled && styles.struck,
            { color: colors.textPrimary },
          ]}>
          {title}
        </Text>
      </View>
      <View style={styles.details}>
        <DetailRow
          label={t('invitation.when')}
          spoken={[when, theirs, repeats, was].filter(
            (line) => line !== undefined,
          )}>
          <Text style={[styles.text, { color: colors.textPrimary }]}>
            {when}
          </Text>
          {theirs === undefined ? null : (
            <Text style={[styles.text, { color: colors.textSecondary }]}>
              {theirs}
            </Text>
          )}
          {repeats === undefined ? null : (
            <Text style={[styles.text, { color: colors.textSecondary }]}>
              {repeats}
            </Text>
          )}
          {was === undefined ? null : (
            <Text style={[styles.text, { color: colors.textSecondary }]}>
              {was}
            </Text>
          )}
        </DetailRow>
        {details.location === undefined ? null : (
          <DetailRow
            label={t('invitation.where')}
            spoken={[details.location]}>
            <Text style={[styles.text, { color: colors.textPrimary }]}>
              {details.location}
            </Text>
          </DetailRow>
        )}
        <DetailRow
          label={t('invitation.organizer')}
          spoken={organizer}>
          {organizer.map((line, index) => (
            <Text
              key={line}
              style={[
                styles.text,
                {
                  color:
                    index === 0 ? colors.textPrimary : colors.textSecondary,
                },
              ]}>
              {line}
            </Text>
          ))}
        </DetailRow>
        {invited === undefined || older ? null : (
          <DetailRow
            label={t('invitation.invited')}
            spoken={invited}>
            {invited.map((line, index) => (
              <Text
                key={line}
                style={[
                  styles.text,
                  {
                    color:
                      index === 0 ? colors.textPrimary : colors.textSecondary,
                  },
                ]}>
                {line}
              </Text>
            ))}
          </DetailRow>
        )}
      </View>
    </>
  );
}

// The response status row: an icon or a spinner, what happened, and what the person can do next.
function Status({
  icon,
  tone,
  busy = false,
  title,
  detail,
  children,
}: {
  readonly icon?: string;
  readonly tone?: InvitationStatus['tone'];
  readonly busy?: boolean;
  readonly title: string;
  readonly detail: string;
  readonly children?: ReactNode;
}) {
  const colors = usePalette();
  return (
    <View style={[styles.status, { borderTopColor: colors.separator }]}>
      <View style={styles.statusRow}>
        {busy ? (
          <ActivityIndicator size="small" />
        ) : (
          <SFSymbol
            name={icon ?? 'circle'}
            color={tone === undefined ? colors.textSecondary : colors[tone]}
          />
        )}
        <View
          accessible
          accessibilityLabel={`${title}. ${detail}`}
          style={styles.statusText}>
          <Text style={[styles.emphasized, { color: colors.textPrimary }]}>
            {title}
          </Text>
          <Text style={[styles.text, { color: colors.textSecondary }]}>
            {detail}
          </Text>
        </View>
      </View>
      {children}
    </View>
  );
}

// A row of native push buttons: the three choices share the width, the other actions keep theirs.
// From the first accessibility text size the buttons stack at full width, since a row would cut
// their labels short.
function Actions({
  fill = false,
  children,
}: {
  readonly fill?: boolean;
  readonly children: ReactNode;
}) {
  // The three choices also stack when the row cannot keep each title on one line (#1883): the row
  // is measured while it shows and compared with the width it has. A new width remounts the Host,
  // which then reports its first size, so the row is measured again.
  const [row, setRow] = useState(0);
  const [room, setRoom] = useState(Infinity);
  const stacked = useLargeText() || (fill && row > room + 1);
  return (
    <View
      onLayout={
        fill
          ? (event) => {
              const { width } = event.nativeEvent.layout;
              if (width !== room) {
                setRoom(width);
                setRow(0);
              }
            }
          : undefined
      }>
      <Host
        key={fill ? room : undefined}
        matchContents={{ vertical: true }}
        onLayoutContent={(event) => {
          if (fill && !stacked) {
            setRow(event.nativeEvent.width);
          }
        }}>
        {stacked ? (
          <VStack spacing={spacing.s}>{children}</VStack>
        ) : (
          <HStack spacing={spacing.s}>
            {children}
            {fill ? null : <Spacer />}
          </HStack>
        )}
      </Host>
    </View>
  );
}

function Action({
  label,
  spoken,
  chosen = false,
  fill = false,
  off = false,
  onPress,
}: {
  readonly label: string;
  readonly spoken?: string;
  readonly chosen?: boolean;
  readonly fill?: boolean;
  readonly off?: boolean;
  readonly onPress: () => void;
}) {
  const colors = usePalette();
  const large = useLargeText();
  const wide = fill || large;
  // A choice keeps its title on one line, so a row that cannot fit them stacks (#1883). A finite
  // maximum makes the chosen one, widened by its checkmark, the least flexible button, so the row
  // sizes it first and the others share what is left, wherever it stands.
  const text = [
    font({ textStyle: 'subheadline', weight: 'semibold' }),
    ...(fill && !large ? [fixedSize({ horizontal: true })] : []),
    ...(wide ? [frame({ maxWidth: chosen ? 10_000 : Infinity })] : []),
  ];
  return (
    <Button
      onPress={onPress}
      modifiers={[
        buttonStyle(chosen ? 'borderedProminent' : 'bordered'),
        buttonBorderShape('capsule'),
        tint(chosen ? colors.accentFill : colors.accentInk),
        disabled(off),
        spokenLabel(spoken ?? label),
        ...(chosen ? [accessibilityAddTraits(['isSelected'])] : []),
      ]}>
      {chosen ? (
        <Label
          title={label}
          systemImage="checkmark"
          modifiers={text}
        />
      ) : (
        <SwiftUIText modifiers={text}>{label}</SwiftUIText>
      )}
    </Button>
  );
}

// iOS ignores live regions, so VoiceOver hears the status when it changes, not when it opens.
function useStatusAnnouncement({ title, detail }: InvitationStatus) {
  const spoken = `${title}. ${detail}`;
  const previousSpoken = useRef(spoken);
  useEffect(() => {
    if (spoken !== previousSpoken.current) {
      previousSpoken.current = spoken;
      AccessibilityInfo.announceForAccessibilityWithOptions(spoken, {
        queue: true,
      });
    }
  }, [spoken]);
}

// Accept, Maybe and Decline sharing the row, the confirmed choice checked.
function Choices({
  chosen,
  off,
  onChoose,
}: {
  readonly chosen: InvitationChoice | undefined;
  readonly off: boolean;
  readonly onChoose: (choice: InvitationChoice) => void;
}) {
  const { t } = useLocalization();
  return (
    <Actions fill>
      {choices.map((choice) => (
        <Action
          key={choice}
          fill
          chosen={chosen === choice}
          label={t(`invitation.${invitationChoiceKeys[choice]}`)}
          spoken={
            chosen === choice
              ? t(`invitation.${choice}`)
              : t(`invitation.${invitationChoiceKeys[choice]}`)
          }
          off={off}
          onPress={() => {
            onChoose(choice);
          }}
        />
      ))}
    </Actions>
  );
}

function Responding({
  inbox,
  invitation,
  earlier,
  others,
  connection,
  current,
}: {
  readonly inbox: InvitationInbox;
  readonly invitation: Invitation;
  readonly earlier: EarlierResponse | undefined;
  // How many of the Profile's other addresses the invitation also names.
  readonly others: number;
  readonly connection: string | undefined;
  readonly current: () => boolean;
}) {
  const { t } = useLocalization();
  const mailProvider = useMailbox()?.provider;
  const provider = invitationProvider(t, mailProvider, invitation.address);
  const account = use(AccountContext);
  // The choice a Respond Again alert asks about; leaving the message unmounts the alert.
  const [asking, setAsking] = useState<InvitationChoice>();
  const responses = invitationResponses(inbox);
  const recorded = useSyncExternalStore(responses.subscribe, () =>
    responses.state(invitation),
  );
  const latest = useSyncExternalStore(responses.subscribe, () =>
    responses.latest(invitation),
  );
  const older = recorded.kind === 'older';
  // An archived newer revision is asked of Gmail, so Show Latest can open it.
  useEffect(() => {
    if (older && latest === undefined) {
      void responses.findLatest(invitation);
    }
  }, [responses, invitation, older, latest]);
  const open = use(OpenMessageContext);
  const sync = useSyncExternalStore(inbox.subscribe, () => {
    const state = inbox.getSnapshot();
    return state.kind === 'ready' ? state.sync : undefined;
  });
  const formats = useFormats();
  const name = organizerName(invitation.details);
  const { blocked, status: shown } = invitationResponding(t, formats, {
    invitation,
    state: recorded,
    sync,
    provider,
    others,
    earlier,
    mailProvider,
  });
  useStatusAnnouncement(shown);
  // One sign-in at a time: a second tap while the mailbox reloads starts nothing.
  const signingIn = useRef(false);
  const signIn = async (
    { authorizeMailbox }: NonNullable<typeof account>,
    mailbox: string,
  ) => {
    if (!current() || signingIn.current) {
      return;
    }
    signingIn.current = true;
    // Authorization also resolves when the person cancels it, so the buttons return only once the
    // reloaded mailbox no longer needs signing in.
    const signedIn = await authorizeMailbox(mailbox)
      .then(() => inbox.load())
      .then(() => {
        const state = inbox.getSnapshot();
        return state.kind === 'ready' && state.sync !== 'authentication';
      })
      .catch(() => false)
      .finally(() => {
        signingIn.current = false;
      });
    if (signedIn && current()) {
      responses.signedIn(invitation);
    }
  };
  // A mailbox removed while sending answers nothing, and no other mailbox answers for it.
  if (recorded.kind === 'removed') {
    return <Status {...shown} />;
  }
  // An older revision cannot respond, so it only points to the newer one.
  if (older) {
    return (
      <Status {...shown}>
        {latest === undefined || open === undefined ? undefined : (
          <Actions>
            <Action
              label={t('invitation.showLatest')}
              onPress={() => {
                if (current()) {
                  open(latest);
                }
              }}
            />
          </Actions>
        )}
      </Status>
    );
  }
  if (blocked === 'authentication' || recorded.kind === 'authentication') {
    return (
      <Status {...shown}>
        {account === undefined || connection === undefined ? undefined : (
          <Actions>
            <Action
              label={t('invitation.signIn')}
              onPress={() => {
                void signIn(account, connection);
              }}
            />
          </Actions>
        )}
      </Status>
    );
  }
  if (recorded.kind === 'unknown' || recorded.kind === 'checking') {
    const checking = recorded.kind === 'checking';
    const choice = t(`invitation.${invitationChoiceKeys[recorded.choice]}`);
    return (
      <Status {...shown}>
        <Actions>
          <Action
            label={t('invitation.checkAgain')}
            off={checking}
            onPress={() => {
              if (current()) {
                void responses.check(invitation);
              }
            }}
          />
          <Action
            label={t('invitation.respondAgain')}
            off={checking}
            onPress={() => {
              if (current()) {
                setAsking(recorded.choice);
              }
            }}
          />
          {/* The system alert owns focus and dismissal; Cancel's role makes it the dismissal choice. */}
          <Alert
            testID="respond-again"
            title={t('invitation.respondAgainTitle')}
            isPresented={asking !== undefined}
            onIsPresentedChange={(presented) => {
              if (!presented) {
                setAsking(undefined);
              }
            }}>
            {/* SwiftUI drops an alert attached to an empty view, so it anchors on a zero-size spacer. */}
            <Alert.Trigger>
              <Spacer modifiers={[frame({ width: 0, height: 0 })]} />
            </Alert.Trigger>
            <Alert.Actions>
              <Button
                label={t('invitation.respondAgainConfirm')}
                onPress={() => {
                  setAsking(undefined);
                  if (asking !== undefined && current()) {
                    void responses.respondAgain(invitation, asking, t);
                  }
                }}
              />
              <Button
                // oxlint-disable-next-line jsx-a11y/aria-role -- SwiftUI button role, not ARIA.
                role="cancel"
                label={t('common.cancel')}
                onPress={() => {
                  setAsking(undefined);
                }}
              />
            </Alert.Actions>
            <Alert.Message>
              <SwiftUIText>
                {t('invitation.respondAgainDetail', { provider, choice, name })}
              </SwiftUIText>
            </Alert.Message>
          </Alert>
        </Actions>
      </Status>
    );
  }
  return (
    <Status {...shown}>
      <Choices
        chosen={recorded.kind === 'sent' ? recorded.choice : undefined}
        off={recorded.kind === 'sending' || blocked === 'offline'}
        onChoose={(choice) => {
          if (current()) {
            void responses.respond(invitation, choice, t);
          }
        }}
      />
    </Status>
  );
}

// The opened Gmail message's meeting invitation: the meeting, and Accept, Maybe and Decline for
// the mailbox the invitation names. A response is sent only when the person chooses it.
export function InvitationCard({
  inbox,
  id,
  connection,
  current,
}: {
  readonly inbox: InvitationInbox | ImapInbox;
  readonly id: string;
  readonly connection: string | undefined;
  readonly current: () => boolean;
}) {
  const colors = usePalette();
  const { t } = useLocalization();
  const document = useSyncExternalStore(inbox.subscribe, () =>
    inbox.responseSource(id),
  );
  const address = useSyncExternalStore(inbox.subscribe, () => {
    const state = inbox.getSnapshot();
    return state.kind === 'ready' ? state.address : undefined;
  });
  const offer = useMemo(
    () =>
      document === undefined || address === undefined
        ? undefined
        : invitationOf(document, address),
    [document, address],
  );
  if (offer === undefined) {
    return null;
  }
  const card = [styles.card, { backgroundColor: colors.fillQuiet }];
  if (offer.kind === 'unreadable') {
    return (
      <View style={card}>
        <View
          accessible
          accessibilityLabel={t('invitation.heading')}
          style={styles.heading}>
          <SFSymbol
            name="exclamationmark.triangle.fill"
            color={colors.statusWarning}
          />
          <Text
            style={[styles.smallEmphasized, { color: colors.textSecondary }]}>
            {t('invitation.heading')}
          </Text>
        </View>
        <Status
          icon="exclamationmark.triangle.fill"
          tone="statusWarning"
          title={t('invitation.unreadable')}
          detail={t('invitation.unreadableDetail')}
        />
      </View>
    );
  }
  if (offer.kind === 'cancelled') {
    return (
      <View style={card}>
        <Details
          details={offer.details}
          unanswerable="cancelled"
        />
        <Status
          icon="xmark"
          title={t('invitation.meetingCancelled')}
          detail={t('invitation.meetingCancelledDetail')}
        />
      </View>
    );
  }
  if (offer.kind === 'ambiguous') {
    return (
      <View style={card}>
        <Details
          details={offer.details}
          unanswerable="ambiguous"
        />
        <Status
          icon="exclamationmark.triangle.fill"
          tone="statusWarning"
          title={t('invitation.ambiguous')}
          detail={t('invitation.ambiguousDetail', {
            name: organizerName(offer.details),
          })}
        />
      </View>
    );
  }
  if (offer.kind === 'elsewhere') {
    return (
      <View style={card}>
        <Details
          details={offer.details}
          invited={[offer.invited.join(', '), t('invitation.notYours')]}
        />
        <Status
          icon="person.crop.circle.badge.exclamationmark"
          title={t('invitation.elsewhere')}
          detail={t('invitation.elsewhereDetail', {
            name: organizerName(offer.details),
            addresses: offer.invited.join(', '),
          })}
        />
      </View>
    );
  }
  if ('openFolder' in inbox) {
    return (
      <ImapInvited
        inbox={inbox}
        invitation={offer}
        connection={connection}
        current={current}
      />
    );
  }
  return (
    <Invited
      inbox={inbox}
      invitation={offer}
      connection={connection}
      current={current}
    />
  );
}

// An IMAP invitation the opened mailbox can answer. One that can send answers through the Outbox of
// its own connection; one without an outgoing server says so, and no other mailbox answers for it.
function ImapInvited({
  inbox,
  invitation,
  connection,
  current,
}: {
  readonly inbox: ImapInbox;
  readonly invitation: Invitation;
  readonly connection: string | undefined;
  readonly current: () => boolean;
}) {
  const colors = usePalette();
  const { t } = useLocalization();
  const account = use(AccountContext);
  const mailbox = account?.mailboxes.find(({ id }) => id === connection);
  if (
    account === undefined ||
    connection === undefined ||
    mailbox?.provider !== 'imap'
  ) {
    return null;
  }
  if (mailbox.smtp !== undefined) {
    return (
      <ImapResponding
        inbox={inbox}
        invitation={invitation}
        connection={connection}
        names={imapServer(t, mailbox.imap)}
        current={current}
      />
    );
  }
  return (
    <View style={[styles.card, { backgroundColor: colors.fillQuiet }]}>
      <Details
        details={invitation.details}
        invited={[
          t('invitation.you'),
          t('invitation.yourAddress', {
            address: invitation.address,
            provider: t('invitation.receiveOnly'),
          }),
        ]}
      />
      <Status
        icon="info.circle"
        title={t('invitation.cannotSend')}
        detail={t('invitation.cannotSendDetail', {
          address: invitation.address,
        })}>
        <Actions>
          <Action
            label={t('invitation.mailboxSettings')}
            onPress={() => {
              if (current()) {
                account.openAccount('mailboxes');
              }
            }}
          />
        </Actions>
      </Status>
    </View>
  );
}

// An invitation a sending IMAP mailbox answers through the Outbox: the choice waits out the Undo Send
// Window there, then goes once through the mailbox's own mail server.
function ImapResponding({
  inbox,
  invitation,
  connection,
  names: { provider, server },
  current,
}: {
  readonly inbox: ImapInbox;
  readonly invitation: Invitation;
  readonly connection: string;
  readonly names: ReturnType<typeof imapServer>;
  readonly current: () => boolean;
}) {
  const colors = usePalette();
  const { t } = useLocalization();
  const formats = useFormats();
  const account = use(AccountContext);
  const showOutbox = use(ShowOutboxContext);
  const responses = imapInvitationResponses(inbox, useOutbox(), connection);
  const state = useSyncExternalStore(responses.subscribe, () =>
    responses.state(invitation),
  );
  const earlier = useSyncExternalStore(responses.subscribe, () =>
    responses.earlier(invitation),
  );
  // The Outbox keeps a response until the mail server can be reached, so being offline blocks none.
  const { status } = invitationResponding(t, formats, {
    invitation,
    state,
    sync: undefined,
    provider,
    others: 0,
    earlier,
    server,
  });
  useStatusAnnouncement(status);
  const inOutbox =
    state.kind === 'waiting' ||
    state.kind === 'undo-refused' ||
    state.kind === 'queued' ||
    state.kind === 'sending';
  const unknown = state.kind === 'unknown' || state.kind === 'checking';
  // Try Again takes Undo's place once storage refused it.
  const undo = state.kind === 'waiting' || state.kind === 'undo-refused';
  const viewInOutbox = (inOutbox || unknown) && showOutbox !== undefined;
  // A refused sign-in leaves every choice; the mailbox's password is entered in its Settings.
  const settings = state.kind === 'authentication' && account !== undefined;
  return (
    <View style={[styles.card, { backgroundColor: colors.fillQuiet }]}>
      <Details
        details={invitation.details}
        earlier={earlier}
        older={state.kind === 'older'}
        invited={[
          t('invitation.you'),
          t('invitation.yourAddress', {
            address: invitation.address,
            provider,
          }),
        ]}
      />
      <Status {...status}>
        {state.kind === 'older' ||
        state.kind === 'removed' ||
        unknown ? null : (
          <Choices
            chosen={state.kind === 'sent' ? state.choice : undefined}
            off={inOutbox}
            onChoose={(choice) => {
              if (current()) {
                void responses.respond(invitation, choice, t);
              }
            }}
          />
        )}
        {settings ? (
          <Actions>
            <Action
              label={t('invitation.mailboxSettings')}
              onPress={() => {
                if (current()) {
                  account.openAccount('mailboxes', undefined, {
                    mailbox: connection,
                  });
                }
              }}
            />
          </Actions>
        ) : null}
        {undo || viewInOutbox ? (
          <Actions>
            {undo ? (
              <Action
                label={t(
                  state.kind === 'waiting' ? 'outbox.undo' : 'outbox.tryAgain',
                )}
                onPress={() => {
                  if (current()) {
                    void responses.undo(invitation);
                  }
                }}
              />
            ) : null}
            {viewInOutbox ? (
              <Action
                label={t('invitation.viewInOutbox')}
                onPress={() => {
                  if (current()) {
                    showOutbox();
                  }
                }}
              />
            ) : null}
          </Actions>
        ) : null}
      </Status>
    </View>
  );
}

// An invitation the opened mailbox's address can answer.
function Invited({
  inbox,
  invitation,
  connection,
  current,
}: {
  readonly inbox: InvitationInbox;
  readonly invitation: Invitation;
  readonly connection: string | undefined;
  readonly current: () => boolean;
}) {
  const colors = usePalette();
  const { t } = useLocalization();
  const provider = invitationProvider(
    t,
    useMailbox()?.provider,
    invitation.address,
  );
  // Invited at other addresses of the Profile too, each address is listed instead of You.
  const others = alsoInvited(invitation, useMailboxes());
  const responses = invitationResponses(inbox);
  const earlier = useSyncExternalStore(responses.subscribe, () =>
    responses.earlier(invitation),
  );
  const older = useSyncExternalStore(
    responses.subscribe,
    () => responses.state(invitation).kind === 'older',
  );
  const yours = t('invitation.yourAddress', {
    address: invitation.address,
    provider,
  });
  return (
    <View style={[styles.card, { backgroundColor: colors.fillQuiet }]}>
      <Details
        details={invitation.details}
        invited={
          others.length === 0
            ? [t('invitation.you'), yours]
            : [
                yours,
                ...others.map(({ address: other, provider: kind }) =>
                  t('invitation.yourAddress', {
                    address: other,
                    provider: invitationProvider(t, kind, other),
                  }),
                ),
              ]
        }
        earlier={earlier}
        older={older}
      />
      {/* A new invitation starts with no open question or announcement from the last one. */}
      <Responding
        key={`${invitation.address}\n${invitation.uid}\n${invitation.sequence}`}
        inbox={inbox}
        invitation={invitation}
        others={others.length}
        earlier={earlier}
        connection={connection}
        current={current}
      />
    </View>
  );
}
