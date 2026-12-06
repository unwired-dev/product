import * as Effect from 'effect/Effect';

import type { NativeRegistrationVault } from '../src/registration-flow.ts';

import { createRegistrationFlow as registrationPrograms } from '../src/registration-flow.ts';
import {
  createSyntheticDevice,
  createSyntheticVault,
} from '../src/testing/registration-vault.ts';

type Programs = ReturnType<typeof registrationPrograms>;
// The registration programs as Promises, for the flow journeys; the store composes the programs.
export type RegistrationFlow = {
  readonly [Method in keyof Programs]: (
    ...args: Parameters<Programs[Method]>
  ) => Promise<unknown>;
};

export const createRegistrationFlow = (
  vault: NativeRegistrationVault,
): RegistrationFlow => {
  const flow = registrationPrograms(vault);
  return {
    snapshot: () => Effect.runPromise(flow.snapshot()),
    restore: () => Effect.runPromise(flow.restore()),
    signIn: (provider) => Effect.runPromise(flow.signIn(provider)),
    addMailbox: (provider, chooseAccount) =>
      Effect.runPromise(flow.addMailbox(provider, chooseAccount)),
    authorizeMailbox: (connection) =>
      Effect.runPromise(flow.authorizeMailbox(connection)),
    authorizeMailboxSettings: (connection, access) =>
      Effect.runPromise(flow.authorizeMailboxSettings(connection, access)),
    connectImap: (setup) => Effect.runPromise(flow.connectImap(setup)),
    removeMailbox: (connection) =>
      Effect.runPromise(flow.removeMailbox(connection)),
    createProfile: (name, style) =>
      Effect.runPromise(flow.createProfile(name, style)),
    renameProfile: (profile, name) =>
      Effect.runPromise(flow.renameProfile(profile, name)),
    restyleProfile: (profile, style) =>
      Effect.runPromise(flow.restyleProfile(profile, style)),
    ensureSession: () => Effect.runPromise(flow.ensureSession()),
    removeProfile: (profile) => Effect.runPromise(flow.removeProfile(profile)),
    moveMailbox: (connection, profile) =>
      Effect.runPromise(flow.moveMailbox(connection, profile)),
    notifyMailbox: (connection, enabled) =>
      Effect.runPromise(flow.notifyMailbox(connection, enabled)),
    chooseFolders: (connection, folders) =>
      Effect.runPromise(flow.chooseFolders(connection, folders)),
    arrangeMailboxes: (profile, order, from) =>
      Effect.runPromise(flow.arrangeMailboxes(profile, order, from)),
    colorMailbox: (connection, color) =>
      Effect.runPromise(flow.colorMailbox(connection, color)),
    chooseSendingDefault: (profile, connection) =>
      Effect.runPromise(flow.chooseSendingDefault(profile, connection)),
    chooseSignature: (connection, signature) =>
      Effect.runPromise(flow.chooseSignature(connection, signature)),
    link: (provider) => Effect.runPromise(flow.link(provider)),
    confirmRecoveryKey: (entry) =>
      Effect.runPromise(flow.confirmRecoveryKey(entry)),
    recoverWithRecoveryKey: (entry) =>
      Effect.runPromise(flow.recoverWithRecoveryKey(entry)),
    approveEnrollment: (requestId, code) =>
      Effect.runPromise(flow.approveEnrollment(requestId, code)),
    declineEnrollment: (requestId) =>
      Effect.runPromise(flow.declineEnrollment(requestId)),
    revokeTrustedDevice: (trustedDeviceId) =>
      Effect.runPromise(flow.revokeTrustedDevice(trustedDeviceId)),
    confirmRevocation: (entry) =>
      Effect.runPromise(flow.confirmRevocation(entry)),
    cancelRevocation: () => Effect.runPromise(flow.cancelRevocation()),
    // oxlint-disable-next-line node/no-sync -- The async private-sync program performs no synchronous Node I/O.
    refreshPrivateSync: () => Effect.runPromise(flow.refreshPrivateSync()),
    checkForApproval: () => Effect.runPromise(flow.checkForApproval()),
    adoptKeyRotation: () => Effect.runPromise(flow.adoptKeyRotation()),
    signOut: () => Effect.runPromise(flow.signOut()),
    deleteProductAccount: () => Effect.runPromise(flow.deleteProductAccount()),
  };
};

// The registration flow over the synthetic native vault. Each relaunch is a new process over the
// same device Keychain, providers and backend.
export const launch = () => {
  const synthetic = createSyntheticVault();
  return {
    ...synthetic,
    flow: createRegistrationFlow(synthetic.vault),
    relaunch: () =>
      createRegistrationFlow(createSyntheticVault(synthetic).vault),
    // Another installation signing in to the same backend with the same providers.
    otherDevice: () => {
      const other = createSyntheticVault({
        ...createSyntheticDevice(),
        google: synthetic.google,
        apple: synthetic.apple,
        backend: synthetic.backend,
      });
      return { ...other, flow: createRegistrationFlow(other.vault) };
    },
  };
};
