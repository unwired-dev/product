import type { RowMotion } from '../src/organize-motion.tsx';

import { dividerBelow } from '../src/organize-motion.tsx';

// Which rows of a search section carry the divider, and how it moves: '-' rests.
function dividers(
  moving: Readonly<Record<string, RowMotion['kind']>>,
  data: readonly string[],
  reduced = false,
) {
  const section = { data };
  return data.flatMap((row) => {
    const divider = dividerBelow(
      row,
      { section, topSection: section },
      (item) => {
        const kind = moving[item];
        return kind === undefined ? undefined : { kind, wait: false, reduced };
      },
    );
    return divider === undefined
      ? []
      : [`${row} ${divider.motion?.kind ?? '-'}`];
  });
}

describe('top match divider', () => {
  it('moves the divider with the rows as the top match leaves and returns', () => {
    expect.hasAssertions();
    const rows = ['a', 'b', 'c'];
    expect(dividers({}, rows)).toStrictEqual(['a -']);
    // The leaving row carries its own divider while the next match's divider grows beneath it.
    expect(dividers({ a: 'leaving' }, rows)).toStrictEqual([
      'a -',
      'b returning',
    ]);
    expect(dividers({ a: 'returning' }, rows)).toStrictEqual([
      'a -',
      'b leaving',
    ]);
  });

  it('collapses the divider with the second of two matches', () => {
    expect.hasAssertions();
    const rows = ['a', 'b'];
    expect(dividers({ a: 'leaving' }, rows)).toStrictEqual(['a -']);
    expect(dividers({ b: 'leaving' }, rows)).toStrictEqual(['a leaving']);
    expect(dividers({ b: 'returning' }, rows)).toStrictEqual(['a returning']);
    expect(dividers({}, ['a'])).toStrictEqual([]);
  });

  it('never moves the divider under Reduce Motion', () => {
    expect.hasAssertions();
    expect(dividers({ a: 'returning' }, ['a', 'b', 'c'], true)).toStrictEqual([
      'a -',
    ]);
  });
});
