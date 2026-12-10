import type { Translate } from '@private-email/localization';

import type {
  ImapCapabilities,
  ImapFolder,
  ImapMessage,
} from './imap-model.ts';
import type { ChosenFolders } from './registration-snapshot.ts';

import { gmailActionCopy } from './gmail-actions.ts';
import { inboxFolder } from './imap-model.ts';

/**
 * Explains an IMAP outcome without offering replay of an uncertain move.
 *
 * @param {Translate} t - Translates the outcome.
 * @param {object} notice - The action's outcome.
 * @param {string} provider - The mailbox's provider name.
 * @returns {string} The visible and announced outcome.
 */
export const imapActionCopy = (
  t: Translate,
  notice: Parameters<typeof gmailActionCopy>[1],
  provider: string,
) =>
  notice.kind === 'blocked'
    ? t('imapActions.uncertain', { subject: notice.message.subject })
    : gmailActionCopy(t, notice, provider);

// IMAP has no labels: archive, Trash and Spam are folders the server declares by special-use role.
// Without a declared role, or a server that moves without expunging other messages, the action is
// not offered.
const roles = [
  ['archive', 'archive'],
  ['trash', 'trash'],
  ['spam', 'junk'],
] as const;

// A connection's folders and what its server advertised, as its Inbox state carries them.
type Listing = Readonly<{
  folders: readonly ImapFolder[];
  capabilities: ImapCapabilities | undefined;
}>;

export const imapRoleFolder = (
  folders: readonly ImapFolder[],
  role: string,
) => {
  const matches = folders.filter(
    ({ selectable, roles: declared }) => selectable && declared.includes(role),
  );
  return matches.length === 1 ? matches[0]?.name : undefined;
};

export const imapHoldsAll = (folder: ImapFolder) =>
  folder.selectable && folder.roles.includes('all');

// The folder with the role, unless it is also the server's \All folder, which holds mail found
// nowhere else too.
export const imapOwnFolder = (folders: readonly ImapFolder[], role: string) => {
  const name = imapRoleFolder(folders, role);
  return folders.some((folder) => folder.name === name && imapHoldsAll(folder))
    ? undefined
    : name;
};

// A connection's folders with the Spam and Trash folders the person chose taking each role its
// server marks no folder with. Where it marks several, the choice is ignored: the unchosen ones
// would lose the role and their mail would show in All Mail. The role stays unknown while a
// chosen folder is missing from the listing or cannot be selected; no other folder is ever
// substituted.
export const withChosenRoles = (
  folders: readonly ImapFolder[],
  chosen: ChosenFolders | undefined,
) => {
  const assigned = new Map<string, string>(
    (['junk', 'trash'] as const).flatMap((role) => {
      const name = chosen?.[role];
      return name === undefined ||
        folders.some(
          ({ selectable, roles: declared }) =>
            selectable && declared.includes(role),
        )
        ? []
        : [[role, name] as const];
    }),
  );
  if (assigned.size === 0) {
    return folders;
  }
  return folders.map((folder) => ({
    ...folder,
    roles: [
      ...folder.roles,
      ...[...assigned]
        .filter(([, name]) => folder.selectable && name === folder.name)
        .map(([role]) => role),
    ],
  }));
};

/**
 * Lists a message's quick actions: its read state and star, then moves to the
 * folders the server declares for archive, Trash and Spam. Mail in Trash or
 * Spam moves back to the Inbox instead, as Gmail's does.
 *
 * @example
 *   imapQuickActions(t, message, state);
 *
 * @param {Translate} t - Localizes each action's label.
 * @param {ImapMessage} message - The message the actions change.
 * @param {Listing} listing - The connection's folders, and what its server
 *   advertised; unknown capabilities offer no moves.
 * @returns {readonly object[]} Each action's name, label and change.
 */
export const imapQuickActions = (
  t: Translate,
  message: ImapMessage,
  { folders, capabilities }: Listing,
) => {
  // A folder the server marks as Trash or Spam offers Move to Inbox even when it marks several.
  const removed = folders.some(
    ({ name, roles: declared }) =>
      name === message.folder &&
      ['trash', 'junk'].some((role) => declared.includes(role)),
  );
  const moves: ReadonlyArray<
    Readonly<{
      kind: 'archive' | 'trash' | 'spam' | 'restore';
      destination: string;
    }>
  > = (
    removed
      ? [{ kind: 'restore', destination: inboxFolder } as const]
      : roles.flatMap(([kind, role]) => {
          const destination = imapRoleFolder(folders, role);
          return destination === undefined ? [] : [{ kind, destination }];
        })
  ).filter(({ destination }) => destination !== message.folder);
  const actions: ReadonlyArray<
    | Readonly<{ kind: 'read' | 'unread' | 'star' | 'unstar' }>
    | (typeof moves)[number]
  > = [
    { kind: message.unread ? 'read' : 'unread' },
    { kind: message.flagged === true ? 'unstar' : 'star' },
    ...(capabilities?.moves === true ? moves : []),
  ];
  return actions.map((action) => ({
    name: action.kind,
    label: t(`gmailActions.label.${action.kind}`),
    action,
  }));
};

/**
 * Lists the folders a message can move to: every other selectable folder, in
 * the server's order.
 *
 * @example
 *   imapMoveTargets(message, state);
 *
 * @param {ImapMessage} message - The message to move.
 * @param {Listing} listing - The connection's folders, and what its server
 *   advertised; unknown capabilities offer none.
 * @returns {readonly ImapFolder[]} The folders offered under Move to.
 */
export const imapMoveTargets = (
  message: ImapMessage,
  { folders, capabilities }: Listing,
) =>
  capabilities?.moves === true
    ? folders.filter(
        ({ name, selectable }) => selectable && name !== message.folder,
      )
    : [];

// Search covers the Inbox, then folders with another declared role, then the rest, leaving out
// Trash and Spam as Gmail's search does.
const unsearched = new Set(['trash', 'junk']);
export const searchedFolders = (folders: readonly ImapFolder[]) => {
  const inbox = folders.find(({ name }) => name === inboxFolder);
  const candidates = folders.filter(
    ({ selectable, roles: declared }) =>
      selectable && !declared.some((role) => unsearched.has(role)),
  );
  return [
    ...(inbox?.roles.some((role) => unsearched.has(role)) === true
      ? []
      : [inboxFolder]),
    ...candidates
      .filter(
        ({ name, roles: declared }) =>
          name !== inboxFolder && declared.length > 0,
      )
      .map(({ name }) => name),
    ...candidates
      .filter(
        ({ name, roles: declared }) =>
          name !== inboxFolder && declared.length === 0,
      )
      .map(({ name }) => name),
  ];
};
