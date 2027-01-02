import type { Translate } from '@private-email/localization';

import * as Schema from 'effect/Schema';

import type { GmailMessage } from './mailbox-message.ts';
import type { MailProvider } from './registration-snapshot.ts';

// Gmail organizes mail with labels: Inbox, Trash, Spam, read state and stars are system labels
// that one message modify request adds or removes. Microsoft mail uses the same actions on its
// folders, whose IDs are URL-safe base64; native Gmail code accepts only Gmail's label IDs. An
// Outlook category's label is its name of at most 255 characters in unpadded base64url.
const LabelId = Schema.String.check(
  Schema.isPattern(/^(?:[\w=-]{1,512}|CATEGORY_[\w-]{1,1020})$/u),
);

export const GmailActionSchema = Schema.Struct({
  kind: Schema.Literals([
    'read',
    'unread',
    'star',
    'unstar',
    'archive',
    'trash',
    'spam',
    'label',
    'unlabel',
    'move',
    // Undoes a removal from the Inbox: archive, move, trash or spam.
    'restore',
  ]),
  add: Schema.Array(LabelId),
  remove: Schema.Array(LabelId),
});
export type GmailAction = typeof GmailActionSchema.Type;

export const GmailLabelSchema = Schema.Struct({
  id: LabelId,
  name: Schema.String,
  // Graph supplies folder names separately from their display path; older caches omit them.
  path: Schema.optionalKey(Schema.Array(Schema.String)),
  // Whether the path starts at Graph's discovered Inbox, independent of its display name.
  inboxPath: Schema.optionalKey(Schema.Boolean),
});
export type GmailLabel = typeof GmailLabelSchema.Type;

// Gmail's All Mail view has no label of its own: it lists every message outside Spam and Trash.
export const allMail = 'ALL_MAIL';
// The views every Gmail mailbox has after its Inbox and its own labels.
export const systemViews = [allMail, 'SPAM', 'TRASH'] as const;
// A Microsoft mailbox's well-known folders after its Inbox, by their role's label: Sent Items,
// Archive, Junk Email and Deleted Items.
const microsoftViews = ['SENT', 'ARCHIVE', 'SPAM', 'TRASH'] as const;
// The organizing action whose folder each Microsoft role view lists; without that folder's role,
// neither the action nor the view is offered.
const folderActions = {
  ARCHIVE: 'archive',
  SPAM: 'spam',
  TRASH: 'trash',
} as const;
// Gmail has no Archive label: its Archive lists the received mail taken out of the Inbox, outside
// Spam and Trash.
export const gmailArchive = 'ARCHIVED';
// The views a mailbox offers besides its Inbox and its own labels or folders.
export const providerViews = (
  provider: MailProvider | undefined,
  unavailableActions: ReadonlyArray<GmailAction['kind']> = [],
): readonly string[] =>
  provider === 'microsoft-graph'
    ? microsoftViews.filter(
        (view) =>
          view === 'SENT' || !unavailableActions.includes(folderActions[view]),
      )
    : systemViews;
// Microsoft's Drafts and Outbox, which only All Mail lists.
export const microsoftAllMailViews = ['DRAFT', 'OUTBOX'] as const;
// The views a mailbox can open: its sidebar's, and those only Unified Mailboxes list.
export const offeredViews = (
  provider: MailProvider | undefined,
  unavailableActions?: ReadonlyArray<GmailAction['kind']>,
): readonly string[] =>
  provider === 'microsoft-graph'
    ? [...providerViews(provider, unavailableActions), ...microsoftAllMailViews]
    : [...systemViews, 'SENT', gmailArchive];

export const gmailAction = {
  read: { kind: 'read', add: [], remove: ['UNREAD'] },
  unread: { kind: 'unread', add: ['UNREAD'], remove: [] },
  star: { kind: 'star', add: ['STARRED'], remove: [] },
  unstar: { kind: 'unstar', add: [], remove: ['STARRED'] },
  archive: { kind: 'archive', add: [], remove: ['INBOX'] },
  trash: { kind: 'trash', add: ['TRASH'], remove: ['INBOX'] },
  spam: { kind: 'spam', add: ['SPAM'], remove: ['INBOX'] },
  label: (label: string): GmailAction => ({
    kind: 'label',
    add: [label],
    remove: [],
  }),
  unlabel: (label: string): GmailAction => ({
    kind: 'unlabel',
    add: [],
    remove: [label],
  }),
  // Gmail's aggregate and immutable Sent views remove Inbox; Microsoft moves out of its folder.
  move: (
    label: string,
    view = 'INBOX',
    provider: MailProvider = 'gmail',
  ): GmailAction => ({
    kind: 'move',
    add: [label],
    remove:
      label === view
        ? []
        : [
            view === allMail ||
            view === gmailArchive ||
            (view === 'SENT' && provider === 'gmail')
              ? 'INBOX'
              : view,
          ],
  }),
  // Takes a message out of Trash or Spam and back into the Inbox.
  restore: (view: string) => ({
    kind: 'restore' as const,
    add: ['INBOX'],
    remove: [view],
  }),
} as const satisfies Record<
  string,
  GmailAction | ((label: string) => GmailAction)
>;

// Spam and Trash list only their own messages, and every other view leaves them out.
export const inView = (view: string, labels: readonly string[]) => {
  if (view === 'SPAM' || view === 'TRASH') {
    return labels.includes(view);
  }
  if (labels.includes('SPAM') || labels.includes('TRASH')) {
    return false;
  }
  if (view === gmailArchive) {
    return ['INBOX', 'SENT', 'DRAFT'].every((label) => !labels.includes(label));
  }
  return view === allMail || labels.includes(view);
};

export const inInbox = (labels: readonly string[]) => inView('INBOX', labels);

// Caches saved before labels were kept contain only Inbox membership and read state.
export const labelsOf = (message: GmailMessage) =>
  message.labels ?? (message.unread ? ['INBOX', 'UNREAD'] : ['INBOX']);

// Microsoft's names for the well-known folders it lists after the Inbox.
const microsoftTitles = {
  SENT: 'mailboxes.sentItems',
  ARCHIVE: 'mailboxes.archive',
  SPAM: 'mailboxes.junkEmail',
  TRASH: 'mailboxes.deletedItems',
} as const;

// A view's name: the Inbox, one of the mailbox's own labels or folders, Gmail's All Mail, Spam or
// Trash, or Microsoft's Sent Items, Archive, Junk Email or Deleted Items.
export const gmailViewTitle = (
  t: Translate,
  view: string,
  {
    labels,
    provider,
  }: Readonly<{ labels: readonly GmailLabel[]; provider: MailProvider }>,
) => {
  const microsoft = microsoftViews.find((known) => known === view);
  if (provider === 'microsoft-graph' && microsoft !== undefined) {
    return t(microsoftTitles[microsoft]);
  }
  if (view === allMail) {
    return t('mailboxes.allMail');
  }
  if (view === 'SENT' || view === gmailArchive) {
    return t(view === 'SENT' ? 'mailboxes.sent' : 'mailboxes.archive');
  }
  if (view === 'SPAM' || view === 'TRASH') {
    return t(view === 'SPAM' ? 'mailboxes.spam' : 'mailboxes.trash');
  }
  return labels.find(({ id }) => id === view)?.name ?? t('inbox.title');
};

const viewSymbols: Readonly<Record<string, string>> = {
  INBOX: 'tray',
  [allMail]: 'tray.2',
  SPAM: 'xmark.bin',
  TRASH: 'trash',
  SENT: 'paperplane',
  ARCHIVE: 'archivebox',
  [gmailArchive]: 'archivebox',
};
// The SF Symbol of a view's sidebar row; a label is a folder.
export const gmailViewSymbol = (view: string) => viewSymbols[view] ?? 'folder';

export const relabel = (labels: readonly string[], action: GmailAction) => [
  ...labels.filter((label) => !action.remove.includes(label)),
  ...action.add.filter((label) => !labels.includes(label)),
];

// See `resultView`.
const placeOf = (labels: readonly string[], provider: MailProvider) => {
  const place = ['INBOX', 'SPAM', 'TRASH'].find((label) =>
    labels.includes(label),
  );
  if (place !== undefined || provider === 'gmail') {
    return place ?? allMail;
  }
  return (
    labels.find(
      (label) => label !== 'UNREAD' && !label.startsWith('CATEGORY_'),
    ) ?? allMail
  );
};

// Undo of an action that took a message out of the Inbox. A Microsoft message is in one folder, so
// it returns to that one, or to the Inbox when Graph did not name it.
export const restoreAfter = (
  action: GmailAction,
  before: readonly string[] = ['INBOX'],
  provider: MailProvider = 'gmail',
): GmailAction | undefined => {
  if (inInbox(relabel(['INBOX'], action))) {
    return undefined;
  }
  const place = placeOf(before, provider);
  return {
    kind: 'restore',
    add:
      provider === 'microsoft-graph'
        ? [place === allMail ? 'INBOX' : place]
        : action.remove.filter((label) => before.includes(label)),
    remove: action.add.filter((label) => !before.includes(label)),
  };
};

// The change that reverses a notice's: Not Spam moves back to Spam, and a removal from the Inbox
// back to where it was. An Undo is final, and Move to Inbox from Trash offers none.
export const undoOf = ({
  kind,
  action,
  message,
  undoing,
  provider,
}: Readonly<{
  kind: string;
  action: GmailAction;
  message: Readonly<{ labels?: readonly string[] }>;
  undoing?: true;
  provider?: MailProvider;
}>) => {
  if (kind !== 'done' || undoing === true) {
    return undefined;
  }
  return action.kind === 'restore' && action.remove.includes('SPAM')
    ? gmailAction.spam
    : restoreAfter(action, message.labels, provider);
};

// What the Inbox says about an organizing action's outcome at `provider`, the mail provider's
// name; only unsaved changes are counted.
export const gmailActionCopy = (
  t: Translate,
  {
    kind,
    action,
    message,
    count = 1,
    undoing = false,
  }: Readonly<{
    kind: 'done' | 'rejected' | 'unsaved' | 'blocked';
    // An IMAP change uses the same kinds.
    action: Readonly<{ kind: GmailAction['kind'] }>;
    message: Readonly<{ subject: string }>;
    count?: number;
    // Whether the change is itself an Undo: one to Spam reports nothing.
    undoing?: boolean;
  }>,
  provider: string,
) =>
  kind === 'unsaved'
    ? t('gmailActions.unsaved', {
        context: action.kind,
        subject: message.subject,
        count,
        provider,
      })
    : t(`gmailActions.${kind}`, {
        context:
          kind === 'done' && undoing && action.kind === 'spam'
            ? 'notSpamUndone'
            : action.kind,
        subject: message.subject,
        provider,
      });

// A message whose Gmail labels are not known yet, from a cache saved before labels were kept,
// offers no actions until it is listed again: Undo could not tell which labels it already had.
export const canOrganize = (message: GmailMessage) =>
  message.labels !== undefined;

// The view a mail server result is in, whose actions it offers: the Inbox, Spam or Trash, else
// Gmail's All Mail or the one Microsoft folder that holds it.
export const resultView = (
  message: GmailMessage,
  provider: MailProvider = 'gmail',
) => placeOf(labelsOf(message), provider);

// Whether an action takes a message shown in `view` out of it.
export const leavesView = (
  view: string,
  labels: readonly string[],
  action: GmailAction,
) => inView(view, labels) && !inView(view, relabel(labels, action));

// A label name typed to create, read as Gmail reads it: a slash nests the label in the one named
// before it, and names that differ only in case are the same label.
export const typedLabel = (labels: readonly GmailLabel[], typed: string) => {
  const name = typed.trim();
  const slash = name.lastIndexOf('/');
  return {
    name,
    // An existing label of that name, which Gmail would refuse to create again.
    existing:
      labels.find((label) => label.name === name) ??
      labels.find((label) => label.name.toLowerCase() === name.toLowerCase()),
    parent: slash > 0 ? name.slice(0, slash) : undefined,
    leaf: name.slice(slash + 1),
  };
};

// The provider's star is offered only by the Command Palette: toolbars, menus and rows leave it out.
export const paletteOnly = (name: string) =>
  name === 'star' || name === 'unstar';

// Microsoft mail has no star; its Spam is the Junk Email folder. Mail in Gmail's Trash or Spam
// moves back to the Inbox instead of being archived, trashed or reported again.
export const quickActions = (
  t: Translate,
  message: GmailMessage,
  {
    provider = 'gmail',
    unavailableActions = [],
    view = 'INBOX',
  }: Readonly<{
    provider?: MailProvider;
    unavailableActions?: ReadonlyArray<GmailAction['kind']> | undefined;
    view?: string | undefined;
  }> = {},
) =>
  (canOrganize(message)
    ? [
        message.unread ? gmailAction.read : gmailAction.unread,
        ...(provider === 'gmail'
          ? [
              message.labels?.includes('STARRED') === true
                ? gmailAction.unstar
                : gmailAction.star,
            ]
          : []),
        ...(view === 'TRASH' || view === 'SPAM'
          ? [gmailAction.restore(view)]
          : [
              // A label or All Mail can list mail already out of the Inbox, which Archive cannot move.
              ...(view === 'INBOX' || message.labels?.includes('INBOX') === true
                ? [gmailAction.archive]
                : []),
              gmailAction.trash,
              gmailAction.spam,
            ]),
      ]
    : []
  )
    .filter((action) => !unavailableActions.includes(action.kind))
    .map((action) => ({
      name: action.kind,
      label: t(`gmailActions.label.${action.kind}`),
      action,
    }));

// Gmail's vacation responder, the mailbox's Out of Office, as Gmail stores it: a field Gmail
// leaves out is off or empty, and times are milliseconds since the epoch.
export const GmailVacationSchema = Schema.Struct({
  enableAutoReply: Schema.optionalKey(Schema.Boolean),
  responseSubject: Schema.optionalKey(Schema.String),
  responseBodyPlainText: Schema.optionalKey(Schema.String),
  responseBodyHtml: Schema.optionalKey(Schema.String),
  restrictToContacts: Schema.optionalKey(Schema.Boolean),
  restrictToDomain: Schema.optionalKey(Schema.Boolean),
  startTime: Schema.optionalKey(
    Schema.String.check(Schema.isPattern(/^\d{1,15}$/u)),
  ),
  endTime: Schema.optionalKey(
    Schema.String.check(Schema.isPattern(/^\d{1,15}$/u)),
  ),
});
export type GmailVacation = typeof GmailVacationSchema.Type;

// A change to the vacation responder: each named field takes the value, and null leaves it out, as
// Gmail stores a setting that is off or empty. Fields not named keep what Gmail has.
export type GmailVacationChange = {
  readonly [Field in keyof GmailVacation]?: GmailVacation[Field] | null;
};
