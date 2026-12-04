// A tapped Outbox notification's Mail Profile waits until a mail shell follows the taps;
// `switched` says a shell already switched the window to that Profile.
type OpenOutbox = (profile: string, switched: boolean) => void;
let follower: OpenOutbox | undefined = undefined;
let waiting: Parameters<OpenOutbox> | undefined = undefined;

export const openTappedOutbox = (profile: string) => {
  if (follower === undefined) {
    waiting = [profile, false];
  } else {
    follower(profile, false);
  }
};

// The shell that follows next opens the Outbox of `profile`, which the window now shows.
export const openOutboxAfterSwitch = (profile: string) => {
  waiting = [profile, true];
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
