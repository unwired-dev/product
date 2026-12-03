import {
  createProfileChoices,
  createWindowPlaces,
} from '@private-email/mail-core/profile-windows';

import { native } from './host.ts';

// The device's Startup Profile, which a new window opens. AppKit restores each window's own.
export const createWindowProfileChoices = () =>
  createProfileChoices({
    preference: (key) => native().preference(key),
    setPreference: (key, value) => native().setPreference(key, value),
  });

// Settings edits the device preference; each open window keeps its own launch choices.
export const profileChoices = createWindowProfileChoices();

// Each Inbox window's chosen view and selected message, which AppKit's restored window shows again.
export const windowPlaces = createWindowPlaces({
  openWindowPlaces: () => native().openWindowPlaces(),
  commitWindowPlaces: (owner, expectedRevision, document) =>
    native().commitWindowPlaces(owner, expectedRevision, document),
});
