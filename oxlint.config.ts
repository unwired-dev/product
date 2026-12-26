import type { DummyRuleMap } from 'oxlint';

import convexPlugin from '@convex-dev/eslint-plugin';
import { buildOxlintConfig } from '@rajzik/oxlint-config';

import { effectConfig } from './scripts/oxlint-effect-policy.ts';
import { testPaddingOverride } from './scripts/oxlint-test-padding.ts';

// oxlint-disable-next-line typescript/no-unsafe-type-assertion -- the plugin declares its recommended configuration as `any`.
const convexRecommended = convexPlugin.configs.recommended as ReadonlyArray<{
  files: string[];
  rules: DummyRuleMap;
}>;

export default buildOxlintConfig({
  jsdoc: true,
  node: true,
  turbo: true,
  overrides: {
    jsPlugins: ['@convex-dev/eslint-plugin'],
    extends: [effectConfig],
    ignorePatterns: [
      '**/convex/_generated/**',
      // The Expo and animation skill bundles are pinned upstream code, not application code.
      '.agents/skills/expo-*/**',
    ],
    rules: {
      'unicorn/max-nested-calls': 'allow',
    },
    overrides: [
      ...convexRecommended.map(({ files, rules }) => ({
        files,
        rules,
      })),
      testPaddingOverride,
      {
        // Convex documents expose `_id` and `_creationTime`.
        files: ['packages/convex/**/*.ts'],
        rules: {
          'eslint/no-underscore-dangle': 'allow',
          // Convex contexts, documents, and ids are generated mutable types.
          'typescript/prefer-readonly-parameter-types': 'allow',
        },
      },
      {
        // Metro loads repository build helpers as CommonJS modules.
        files: ['scripts/**/*.cjs', 'packages/draft-editor/build.cjs'],
        rules: {
          'import/unambiguous': 'allow',
          'typescript/no-require-imports': 'allow',
          'typescript/no-var-requires': 'allow',
        },
      },
      {
        // dependency-cruiser loads its configuration synchronously as CommonJS, which reads each package manifest.
        files: ['.dependency-cruiser.cjs'],
        rules: {
          'import/unambiguous': 'allow',
          'import/no-dynamic-require': 'allow',
          'node/global-require': 'allow',
          'node/no-sync': 'allow',
          'typescript/no-require-imports': 'allow',
          'typescript/no-var-requires': 'allow',
        },
      },
      {
        // Repository tooling runs as short-lived Node scripts and configures itself from the environment.
        files: ['scripts/**', 'packages/draft-editor/build.cjs'],
        rules: {
          'node/no-process-env': 'allow',
          'node/no-sync': 'allow',
        },
      },
      {
        // use_figma runs this file as one returned expression inside an async function in Figma.
        files: ['packages/mail-core/scripts/export-figma-variables.js'],
        rules: {
          'import/unambiguous': 'allow',
          'unicorn/prefer-top-level-await': 'allow',
          'unicorn/consistent-function-scoping': 'allow',
        },
      },
      {
        files: ['**/*.test.ts', '**/*.test.tsx'],
        // Vitest rule settings only apply where an override enables the plugin.
        plugins: ['vitest'],
        rules: {
          'node/no-sync': 'allow',
          // Conflicts with vitest/prefer-strict-boolean-matchers.
          'vitest/prefer-to-be-falsy': 'allow',
          // Conflicts with vitest/prefer-called-once.
          'vitest/prefer-called-times': 'allow',
        },
      },
    ],
  },
});
