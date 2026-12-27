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

// A formatted part as Hermes gives it: GMT+01:00 as "GMT", then "+", "01" and ":00" apart.
const splitOffset = (
  part: Readonly<Intl.DateTimeFormatPart>,
): Intl.DateTimeFormatPart[] => {
  const offset = /^GMT(?<sign>[+-])(?<hours>\d\d):(?<minutes>\d\d)$/u.exec(
    part.value,
  );
  if (part.type !== 'timeZoneName' || offset === null) {
    return [part];
  }
  const { sign = '', hours = '', minutes = '' } = offset.groups ?? {};
  return [
    { type: 'timeZoneName', value: 'GMT' },
    { type: 'literal', value: sign },
    { type: 'minute', value: hours },
    { type: 'literal', value: `:${minutes}` },
  ];
};

// Splits every time zone offset into parts, as Hermes does, until the returned mock is restored.
export const splitOffsets = () => {
  const { formatToParts } = Intl.DateTimeFormat.prototype;
  return vi
    .spyOn(Intl.DateTimeFormat.prototype, 'formatToParts')
    .mockImplementation(function (this: Intl.DateTimeFormat, at) {
      return formatToParts.call(this, at).flatMap(splitOffset);
    });
};
