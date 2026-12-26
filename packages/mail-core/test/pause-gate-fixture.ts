// Stops a fake inside a call: the fake awaits `pass()`, the test awaits `reached`, then calls `open()`.
export const pauseGate = () => {
  const reached = Promise.withResolvers<undefined>();
  const opened = Promise.withResolvers<undefined>();
  return {
    reached: reached.promise,
    pass: () => {
      reached.resolve(undefined);
      return opened.promise;
    },
    open: () => {
      opened.resolve(undefined);
    },
  };
};
