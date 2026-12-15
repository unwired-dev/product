import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { createRequire } from 'node:module';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

import * as Schema from 'effect/Schema';

import { verifyPrivateInboxPins } from '../../../scripts/verify-private-inbox-pins.ts';

const require = createRequire(import.meta.url);
const root = path.resolve(
  process.argv[2] ?? fileURLToPath(new URL('../', import.meta.url)),
);
const autolinkingSchema = Schema.fromJsonString(
  Schema.Struct({
    root: Schema.String,
    reactNativePath: Schema.String,
    dependencies: Schema.Record(Schema.String, Schema.Unknown),
  }),
);
const reactNative = fileURLToPath(
  new URL('../node_modules/.bin/react-native', import.meta.url),
);
const autolinking = Schema.decodeSync(autolinkingSchema)(
  execFileSync(reactNative, ['config'], { cwd: root, encoding: 'utf8' }),
);
assert.equal(
  autolinking.reactNativePath,
  path.dirname(require.resolve('react-native-macos/package.json')),
);
assert.equal(autolinking.root, root);
// Clipboard and the isolated WebKit message reader are the reviewed native modules.
assert.deepEqual(
  Object.keys(autolinking.dependencies),
  ['@react-native-clipboard/clipboard', 'react-native-webview'],
  'Review native modules before expanding the Mac autolinking scope.',
);
const podSchema = Schema.fromJsonString(
  Schema.Array(Schema.NullOr(Schema.String)),
);
const podOutput = execFileSync(
  'ruby',
  [
    fileURLToPath(new URL('verify-pods.rb', import.meta.url)),
    path.join(root, 'macos/Podfile'),
  ],
  { encoding: 'utf8' },
);
assert.deepEqual(
  Schema.decodeSync(podSchema)(podOutput),
  ['GoogleSignIn'],
  'Review pods before expanding the Mac Podfile scope.',
);
verifyPrivateInboxPins();
process.stdout.write('Verified host-only Mac autolinking and Podfile pods.\n');
