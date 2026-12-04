import { receivedMailLink } from '../src/mail-link.tsx';
import { leaveComposerForLink } from '../src/mailbox.tsx';

async function afterLeaving(path: string) {
  return (await leaveComposerForLink()) ? path : null;
}

// A link delivered while the app runs leaves an open composer the way any other destination does;
// a composer that cannot finish stays open and the link is dropped. The launch link stays
// synchronous so the navigation container does not suspend. A `mailto:` link routes nowhere: it
// waits in memory for a New Message, which leaves an open composer itself.
export function redirectSystemPath({
  path,
  initial,
}: Readonly<{ path: string; initial: boolean }>) {
  if (receivedMailLink(path)) {
    return initial ? '/' : null;
  }
  return initial ? path : afterLeaving(path);
}
