import healthResponseJson from '../fixtures/health.response.json' with { type: 'json' };
import { healthResponseFixture } from '../src/health.ts';

describe('health contract', () => {
  it('fixture matches the committed JSON file Swift tests decode', () => {
    expect.assertions(1);

    expect(healthResponseJson).toStrictEqual(healthResponseFixture);
  });
});
