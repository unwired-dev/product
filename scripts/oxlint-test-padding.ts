import type { OxlintOverride } from 'oxlint';

// Oxlint 1.96 added these blank-line style rules for tests; adopting them would rewrite about
// 14,000 lines across 193 test files, so a separate change decides whether to. The shared config
// enables them in a test override that names the vitest plugin, so this one must name it too.
export const testPaddingOverride: OxlintOverride = {
  files: ['**/tests/**', '**/__tests__/**', '**/*.test.{ts,tsx,js,jsx}'],
  plugins: ['vitest'],
  rules: {
    'vitest/padding-around-after-all-blocks': 'allow',
    'vitest/padding-around-after-each-blocks': 'allow',
    'vitest/padding-around-all': 'allow',
    'vitest/padding-around-before-all-blocks': 'allow',
    'vitest/padding-around-before-each-blocks': 'allow',
    'vitest/padding-around-describe-blocks': 'allow',
    'vitest/padding-around-expect-groups': 'allow',
    'vitest/padding-around-test-blocks': 'allow',
  },
};
