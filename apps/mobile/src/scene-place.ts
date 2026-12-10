import type { WindowPlace } from '@private-email/mail-core/profile-windows';
import type { RefObject } from 'react';

import { inboxFolder } from '@private-email/mail-core/imap-inbox';
import { listedFolder } from '@private-email/mail-core/mailboxes';
import { createWindowPlaces } from '@private-email/mail-core/profile-windows';
import { router } from 'expo-router';
import { use, useCallback, useEffect, useRef, useState } from 'react';

import type { MailboxView } from './sidebar.tsx';

import { native } from './host.ts';
import { useMailboxes, useProfile } from './mailbox.tsx';
import { AccountContext } from './registration-gate.tsx';

// The scene's chosen view and selected message in each Mail Profile, which a relaunch shows again.
export const windowPlaces = createWindowPlaces({
  openWindowPlaces: () => native().openWindowPlaces(),
  commitWindowPlaces: (owner, revision, document) =>
    native().commitWindowPlaces(owner, revision, document),
});

// The app's one scene keeps a place in each Mail Profile, under that Profile's token.
const sceneToken = (profile: string) => `scene\n${profile}`;

/**
 * The scene's place in the shown Mail Profile: its chosen view and selected
 * message. A launch without a link reads it once and selects its message; the
 * shell waits while `reading`.
 *
 * @param {object} options - When the launch restores.
 * @param {boolean} options.restoring - Whether the launch has not yet restored.
 * @param {object} options.stillRestoring - Whether it still restores now: a
 *   notification, Draft or link opened meanwhile ends it before the next
 *   render.
 * @param {boolean} options.linked - Whether the route targets a Profile or
 *   message.
 * @param {boolean} options.drafting - Whether the launch opens a Draft, which
 *   keeps the saved view but not its message.
 * @param {Function} options.onRestored - Ends restoring for this launch.
 * @returns {object} The restored place, and saving the current one.
 */
export function useScenePlace({
  restoring,
  stillRestoring,
  linked,
  drafting,
  onRestored,
}: Readonly<{
  restoring: boolean;
  stillRestoring: Readonly<RefObject<boolean>>;
  linked: boolean;
  drafting: boolean;
  onRestored: () => void;
}>) {
  const account = use(AccountContext)?.account ?? '';
  const profile = useProfile();
  const reads = restoring && !linked && account !== '';
  const [saved, setSaved] = useState<
    Readonly<{
      account: string;
      profile: string;
      place: WindowPlace | undefined;
    }>
  >();
  useEffect(() => {
    if (!reads) {
      return undefined;
    }
    let current = true;
    const read = async () => {
      const place = await windowPlaces.read(account, sceneToken(profile));
      if (!current || !stillRestoring.current) {
        return;
      }
      if (
        !drafting &&
        place?.profile === profile &&
        place.selected !== undefined
      ) {
        router.replace({
          pathname: '/message/[id]',
          params: { ...place.selected, profileId: profile },
        });
      }
      setSaved({
        account,
        profile,
        place:
          drafting && place !== undefined
            ? { profile: place.profile, view: place.view }
            : place,
      });
    };
    void read();
    return () => {
      current = false;
    };
  }, [reads, drafting, account, profile, stillRestoring]);
  const read = saved?.account === account && saved.profile === profile;
  const reading = reads && !read;
  useEffect(() => {
    if (restoring && !reading) {
      onRestored();
    }
  }, [restoring, reading, onRestored]);
  const onPlace = useCallback(
    (place: WindowPlace) => {
      if (account !== '') {
        void windowPlaces.save(account, sceneToken(place.profile), place);
      }
    },
    [account],
  );
  return {
    reading,
    // Its own message route links the launch, so the place applies until the shell mounts.
    initialPlace:
      restoring && read && saved.place?.profile === profile
        ? saved.place
        : undefined,
    onPlace,
  };
}

/**
 * Keeps the scene's place whenever it changes. A restored IMAP folder is read
 * again once its mailbox opens, as choosing it in Mailboxes does, and a
 * restored message stays selected only if the list, read from this device,
 * still has it.
 *
 * @param {object} options - The shell's place.
 * @param {WindowPlace | undefined} options.initialPlace - The place the launch
 *   restored.
 * @param {Function} options.onPlace - Saves the place.
 * @param {MailboxView} options.view - The chosen view.
 * @param {object} options.reader - The route's selected message.
 * @param {string | undefined} options.reader.id - The message's id.
 * @param {string | undefined} options.reader.mailbox - Its mailbox.
 * @param {string | undefined} options.reader.folder - Its IMAP folder, if any.
 * @param {Function} options.onUnlisted - Closes the reader.
 * @returns {Function | undefined} The Inbox's check of the restored message.
 */
export function useKeptPlace({
  initialPlace,
  onPlace,
  view,
  reader: { id, mailbox, folder },
  onUnlisted,
}: Readonly<{
  initialPlace: WindowPlace | undefined;
  onPlace: (place: WindowPlace) => void;
  view: MailboxView;
  reader: Readonly<{
    id: string | undefined;
    mailbox: string | undefined;
    folder: string | undefined;
  }>;
  onUnlisted: () => void;
}>) {
  const profile = useProfile();
  const mailboxes = useMailboxes();
  useEffect(() => {
    onPlace({
      profile,
      view,
      ...(id === undefined || mailbox === undefined
        ? {}
        : {
            selected: {
              mailbox,
              id,
              ...(folder === undefined ? {} : { folder }),
            },
          }),
    });
  }, [onPlace, profile, view, id, mailbox, folder]);
  const reopening = useRef(initialPlace?.view);
  useEffect(() => {
    const restored = reopening.current;
    const opened = mailboxes.find((item) => item.id === restored?.mailbox);
    if (restored === undefined || opened?.state.kind !== 'ready') {
      return;
    }
    reopening.current = undefined;
    const listed = listedFolder([opened], restored);
    if (
      !listed.dropped &&
      listed.folder !== inboxFolder &&
      'openFolder' in opened.inbox
    ) {
      void opened.inbox.openFolder(listed.folder);
    }
  }, [mailboxes]);
  // The restored message, until the list says whether it still has it.
  const [restored, setRestored] = useState(initialPlace?.selected);
  return restored !== undefined &&
    restored.id === id &&
    restored.mailbox === mailbox
    ? (listed: boolean) => {
        setRestored(undefined);
        if (!listed) {
          onUnlisted();
        }
      }
    : undefined;
}
