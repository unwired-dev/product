import type { OxlintConfig } from 'oxlint';

import { buildOxlintConfig } from '@rajzik/oxlint-config';

import { effectConfig } from './oxlint-effect-policy.ts';
import { testPaddingOverride } from './oxlint-test-padding.ts';

// The mobile and Mac apps lint with the root's plugins and Effect rules, plus React.
export const buildAppOxlintConfig = (
  ignorePatterns: readonly string[],
): OxlintConfig =>
  buildOxlintConfig({
    react: true,
    jsdoc: true,
    turbo: true,
    overrides: {
      extends: [effectConfig],
      ignorePatterns: [...ignorePatterns],
      rules: {
        'react/forbid-component-props': 'allow',
        'react/jsx-no-literals': 'allow',
        'react/style-prop-object': ['warn', { allow: ['StatusBar'] }],
      },
      overrides: [
        testPaddingOverride,
        {
          files: ['*.cjs'],
          rules: {
            'import/unambiguous': 'allow',
            'typescript/no-require-imports': 'allow',
            'typescript/no-var-requires': 'allow',
          },
        },
        {
          files: ['**/*.tsx'],
          rules: { 'typescript/prefer-readonly-parameter-types': 'allow' },
        },
        {
          // Tests use synchronous setup and pure Schema decoders, as allowed by the root config.
          files: ['**/*.test.ts', '**/*.test.tsx'],
          // Node rule settings only apply where an override enables the plugin.
          plugins: ['node'],
          rules: { 'node/no-sync': 'allow' },
        },
      ],
    },
  });
