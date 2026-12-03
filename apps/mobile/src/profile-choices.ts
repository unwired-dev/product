import {
  createProfileChoices,
  createWindowPlaces,
} from '@private-email/mail-core/profile-windows';

import { native } from './host.ts';

// The window's last shown and Startup Profiles, saved on this device.
export const createWindowProfileChoices = () =>
  createProfileChoices({
    preference: (key) => native().preference(key),
    setPreference: (key, value) => native().setPreference(key, value),
  });

// Settings edits the device preference; each open window keeps its own launch choices.
export const profileChoices = createWindowProfileChoices();

// The scene's chosen view and selected message in each Mail Profile, which a relaunch shows again.
export const windowPlaces = createWindowPlaces({
  openWindowPlaces: () => native().openWindowPlaces(),
  commitWindowPlaces: (owner, expectedRevision, document) =>
    native().commitWindowPlaces(owner, expectedRevision, document),
});
