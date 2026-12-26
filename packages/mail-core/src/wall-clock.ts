import * as DateTime from 'effect/DateTime';
import * as Option from 'effect/Option';

const day = 86_400_000;

// `at`'s date and time on the clocks of `timeZone`, counted as if they were UTC, or none in a time
// zone the platform does not know. Effect's zoned DateTime reads the offset from the time zone's
// name, which Hermes splits into parts ("GMT", "+", "01", …), so on the device it reads every
// offset as zero; the date and time parts read the same everywhere.
export const wallClock = (timeZone: string) =>
  Option.map(DateTime.zoneMakeNamed(timeZone), () => {
    const format = new Intl.DateTimeFormat('en-US', {
      timeZone,
      hourCycle: 'h23',
      year: 'numeric',
      month: 'numeric',
      day: 'numeric',
      hour: 'numeric',
      minute: 'numeric',
      second: 'numeric',
    });
    return (at: number) => {
      const parts = new Map(
        format
          .formatToParts(at)
          .map(({ type, value }) => [type, Number(value)]),
      );
      const part = (type: Intl.DateTimeFormatPartTypes) => parts.get(type) ?? 0;
      return Date.UTC(
        part('year'),
        part('month') - 1,
        part('day'),
        part('hour'),
        part('minute'),
        part('second'),
      );
    };
  });

// The instant `clock` reads `wall` at, from the offsets a day either side of it: the first of the
// two in an hour the clock repeats, and as if the clock had not changed yet in one it skips.
export const instantAt = (clock: (at: number) => number, wall: number) => {
  const offsetAt = (at: number) => clock(at) - at;
  const before = wall - offsetAt(wall - day);
  if (clock(before) === wall) {
    return before;
  }
  const after = wall - offsetAt(wall + day);
  return clock(after) === wall ? after : before;
};
