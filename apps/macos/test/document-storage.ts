import { createMailTemplates } from '@private-email/mail-core/mail-templates';

// One encrypted document on this device for the synthetic account, as native code keeps Mail
// Templates and Send Reminders; `refusing` makes a write, and `unreadable` a read, fail as locked
// storage does.
export function documentStorage() {
  const state = {
    revision: 0,
    document: null as string | null,
    refusing: false,
    unreadable: false,
  };
  return {
    state,
    open: () =>
      state.unreadable
        ? Promise.reject(Object.assign(new Error('locked'), { code: 'locked' }))
        : Promise.resolve({
            owner: 'synthetic-product-account',
            revision: state.revision,
            document: state.document,
          }),
    commit: (owner: string, expectedRevision: number, document: string) => {
      if (state.refusing || expectedRevision !== state.revision) {
        return Promise.reject(
          Object.assign(new Error('locked'), { code: 'locked' }),
        );
      }
      Object.assign(state, { revision: expectedRevision + 1, document });
      return Promise.resolve({ owner, revision: state.revision });
    },
  };
}

// Mail Template storage on this device for `registration`'s account.
export function templateStorage(
  registration: Parameters<typeof createMailTemplates>[1],
) {
  const { state, open, commit } = documentStorage();
  const native = { openMailTemplates: open, commitMailTemplates: commit };
  return { state, store: createMailTemplates(native, registration) };
}
