import { fileURLToPath } from 'node:url';

import type { DummyRuleMap, OxlintConfig } from 'oxlint';

import * as EffectPresets from '@effect/tsgo/oxlint-presets';

// Effect code uses Effect services for console, time, randomness, HTTP, JSON and configuration.
const effectNativeRules: DummyRuleMap = Object.fromEntries(
  [
    'crypto-random-uuid-in-effect',
    'global-console-in-effect',
    'global-date-in-effect',
    'global-fetch-in-effect',
    'global-random-in-effect',
    'global-timers-in-effect',
    'prefer-schema-over-json',
    'process-env-in-effect',
  ].map((rule) => [`effecttsgo/${rule}`, 'deny']),
);

// The shared config enables all categories; select Effect rule sets explicitly.
export const effectRules: DummyRuleMap = {
  ...Object.fromEntries(
    Object.values(EffectPresets.presets).flatMap((preset) =>
      Object.keys(preset.rules ?? {}).map((rule) => [rule, 'allow']),
    ),
  ),
  ...EffectPresets.recommended.rules,
  ...effectNativeRules,
  // Effect values, Schema errors and translation functions are immutable, though their types are
  // not deeply readonly.
  'typescript/prefer-readonly-parameter-types': [
    'warn',
    {
      allow: [
        { from: 'package', package: 'effect', name: ['Effect', 'SchemaError'] },
        // @private-email/localization's i18next translation function; path matchers do not apply here.
        'Translate',
      ],
      ignoreInferredTypes: true,
      treatMethodsAsReadonly: true,
    },
  ],
  // Schema.TaggedError<Self>()(…) is a class factory, not an Error call missing `new`.
  'unicorn/throw-new-error': 'allow',
};

// Untrusted input is decoded with Schema; errors are tagged.
export const boundaryRules: DummyRuleMap = {
  'effect-boundaries/no-json-parse': 'deny',
  'effect-boundaries/no-object-typeof-guard': 'deny',
  'effecttsgo/extends-native-error': 'deny',
};

const plugin = (name: string): string =>
  fileURLToPath(new URL(`oxlint-${name}.mjs`, import.meta.url));

// The Effect plugins, preset and rules every Oxlint config in the repository applies.
export const effectConfig: OxlintConfig = {
  jsPlugins: [
    { name: 'effect-imports', specifier: plugin('effect-imports') },
    { name: 'effect-boundaries', specifier: plugin('effect-boundaries') },
  ],
  extends: [EffectPresets.recommended],
  rules: {
    'effect-imports/namespace-imports': 'deny',
    'import/no-namespace': ['warn', { ignore: ['effect/**', '@effect/**'] }],
    ...effectRules,
    ...boundaryRules,
    'unicorn/max-nested-calls': 'allow',
    'eslint/one-var': 'allow',
    // Function declarations are hoisted.
    'eslint/no-use-before-define': ['deny', { functions: false }],
  },
};
