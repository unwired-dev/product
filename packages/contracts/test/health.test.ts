import { healthResponseFixture } from '../src/health.ts';
import healthResponseJson from './health.response.json' with { type: 'json' };

describe('health contract', () => {
  it('fixture matches the committed JSON file Swift tests decode', () => {
    expect.assertions(1);

    expect(healthResponseJson).toStrictEqual(healthResponseFixture);
  });
});
