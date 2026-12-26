import * as Effect from 'effect/Effect';

import type { NativeRegistrationVault } from '../src/registration-flow.ts';

import { createRegistrationFlow as registrationPrograms } from '../src/registration-flow.ts';
import { createRegistration } from '../src/registration.ts';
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
  const programs = Object.entries<
    (...args: readonly never[]) => Effect.Effect<unknown, unknown>
  >(registrationPrograms(vault));
  // oxlint-disable-next-line typescript/no-unsafe-type-assertion -- Object.fromEntries does not type the program names it keeps.
  return Object.fromEntries(
    programs.map(([name, program]) => [
      name,
      (...args: readonly never[]) => Effect.runPromise(program(...args)),
    ]),
  ) as RegistrationFlow;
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

// A restored registration store whose next activation `hold` starts and stops at its first vault
// read, until released.
export const heldActivation = async (vault: NativeRegistrationVault) => {
  let beforeRead: (() => Promise<void>) | undefined = undefined;
  const store = createRegistration({
    ...vault,
    registration: async () => {
      const hook = beforeRead;
      beforeRead = undefined;
      await hook?.();
      return vault.registration();
    },
  });
  await store.restore();
  return {
    store,
    hold: async () => {
      const entered = Promise.withResolvers<undefined>();
      const released = Promise.withResolvers<undefined>();
      beforeRead = async () => {
        entered.resolve(undefined);
        await released.promise;
      };
      const resuming = store.resume();
      await entered.promise;
      return {
        resuming,
        release: () => {
          released.resolve(undefined);
        },
      };
    },
  };
};
