const { exec } = RegExp.prototype;

// Returns regular expression results as Hermes can: positional captures without `groups`.
export const omitNamedGroups = () =>
  vi.spyOn(RegExp.prototype, 'exec').mockImplementation(function (
    this: Readonly<RegExp>,
    text: string,
  ) {
    const result = exec.call(this, text);
    delete result?.groups;
    return result;
  });
