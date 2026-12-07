import { defineConfig } from 'vitest/config';

export default defineConfig({
  test: {
    globals: true,
    maxWorkers: '50%',
    restoreMocks: true,
  },
});
