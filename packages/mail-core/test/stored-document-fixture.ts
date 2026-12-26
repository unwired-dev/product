import type { RegistrationSnapshot } from '@private-email/mail-core/registration';

const refuse = (code: string) =>
  Promise.reject(Object.assign(new Error(code), { code }));

// Native storage as a settings store sees it: one document for the signed-in account, replaced
// only from the revision read, and the registration that names the account.
export const storedDocument = () => {
  const state: {
    account: string;
    // `cached` while registration has not verified again, as offline after a relaunch.
    kind: 'connected' | 'cached' | 'signed-out';
    locked: boolean;
    revision: number;
    owner?: string;
    document?: string;
    commits: number;
    // Runs before the next commit, as another writer would.
    before?: () => void;
    // Holds the next read's reply, as a slow native read would.
    reading?: Promise<undefined>;
  } = {
    account: 'account-1',
    kind: 'connected',
    locked: false,
    revision: 0,
    commits: 0,
  };
  const open = async () => {
    if (state.locked) {
      return refuse('locked');
    }
    const reply = {
      owner: state.account,
      revision: state.revision,
      document: state.owner === state.account ? state.document : null,
    };
    await state.reading;
    return reply;
  };
  const commit = (
    owner: string,
    expectedRevision: number,
    document: string,
  ) => {
    state.before?.();
    state.before = undefined;
    if (state.locked) {
      return refuse('locked');
    }
    if (owner !== state.account) {
      return refuse('mailbox-invalidated');
    }
    if (state.revision !== expectedRevision) {
      return refuse('conflict');
    }
    state.commits += 1;
    Object.assign(state, { revision: expectedRevision + 1, owner, document });
    return Promise.resolve({ owner, revision: state.revision });
  };
  // Registration as the store reads it: whichever account is signed in now.
  const registration = {
    getSnapshot: () => ({
      snapshot: {
        kind: state.kind,
        productAccountId: state.account,
        signInProvider: 'google',
        mailboxes: '[]',
      } satisfies RegistrationSnapshot,
      busy: false,
      failed: false,
    }),
  };
  return { state, open, commit, registration };
};
