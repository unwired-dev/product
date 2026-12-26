const unsettled = () => undefined;

// A promise the test settles.
export function deferred() {
  let settle: (value?: unknown) => void = unsettled;
  let fail: (reason: unknown) => void = unsettled;
  // oxlint-disable-next-line promise/avoid-new -- Hold the native answer until the test settles it.
  const promise = new Promise<unknown>((resolve, reject) => {
    settle = resolve;
    fail = reject;
  });
  return { promise, resolve: settle, reject: fail };
}
