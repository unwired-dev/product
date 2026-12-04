// A tapped Outbox notification's Mail Profile waits until a mail shell follows the taps;
// `switched` says a shell already switched the window to that Profile, and `current` says the
// notification's Product Account is still signed in and has it.
type OpenOutbox = (
  profile: string,
  current: () => boolean,
  switched: boolean,
) => void;
let follower: OpenOutbox | undefined = undefined;
let waiting: Parameters<OpenOutbox> | undefined = undefined;

export const openTappedOutbox = (profile: string, current: () => boolean) => {
  if (follower === undefined) {
    waiting = [profile, current, false];
  } else {
    follower(profile, current, false);
  }
};

// The shell that follows next opens the Outbox of `profile`, which the window now shows.
export const openOutboxAfterSwitch = (
  profile: string,
  current: () => boolean,
) => {
  waiting = [profile, current, true];
};

export const followOpenedOutboxes = (open: OpenOutbox) => {
  follower = open;
  if (waiting !== undefined) {
    const tap = waiting;
    waiting = undefined;
    open(...tap);
  }
  return () => {
    if (follower === open) {
      follower = undefined;
    }
  };
};
