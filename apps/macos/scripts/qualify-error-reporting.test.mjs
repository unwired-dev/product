import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { once } from 'node:events';
import {
  cpSync,
  existsSync,
  mkdirSync,
  mkdtempSync,
  readFileSync,
  rmSync,
  writeFileSync,
} from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { test } from 'node:test';
import { setTimeout as delay } from 'node:timers/promises';

// Stand-ins for the tools the run calls before its first scenario step. `curl` is that step: it
// reports that both scripts have started and then blocks.
const tools = {
  clang: '',
  curl: 'touch "$BASE/started"; exec sleep 30',
  defaults:
    'case $1 in read) cat "$BASE/dialog" ;; write) printf %s "$4" >"$BASE/dialog" ;; esac',
  node: 'exec sleep 30',
  python3: String.raw`app="$(dirname "$4")/Cleanup.app/Contents/MacOS"; mkdir -p "$app"
printf '#!/bin/sh\ntouch "$BASE/cleaned"\n' >"$app/cleanup"; chmod +x "$app/cleanup"
echo dev.unwired.mock.test`,
  swiftc: '',
};
const info = `<?xml version="1.0"?><plist version="1.0"><dict>
<key>UnwiredErrorReportingQualification</key><true/>
<key>UnwiredNativeErrorReportingQualified</key><true/>
<key>UnwiredConvexURL</key><string>https://qualification-loopback.convex.site</string>
</dict></plist>`;

for (const [signal, status] of [
  ['SIGINT', 130],
  ['SIGTERM', 143],
]) {
  test(
    `${signal} during a scenario restores crash dialogs and removes the mock app`,
    { skip: process.platform !== 'darwin' },
    async (t) => {
      const base = mkdtempSync(path.join(os.tmpdir(), 'qualify-reporting-'));
      t.after(() => rmSync(base, { recursive: true, force: true }));
      const scripts = path.join(base, 'apps/macos/scripts');
      const app = path.join(base, 'UnwiredMail.app');
      for (const directory of [scripts, `${app}/Contents`, `${base}/bin`]) {
        mkdirSync(directory, { recursive: true });
      }
      for (const file of [
        'qualify-error-reporting.zsh',
        'error-reporting-qualification/scenario.zsh',
      ]) {
        cpSync(path.join(import.meta.dirname, file), path.join(scripts, file));
      }
      writeFileSync(path.join(app, 'Contents/Info.plist'), info);
      writeFileSync(path.join(base, 'dialog'), 'developer');
      for (const [name, body] of Object.entries(tools)) {
        writeFileSync(path.join(base, 'bin', name), `#!/bin/sh\n${body}\n`, {
          mode: 0o755,
        });
      }
      const child = spawn(
        '/bin/zsh',
        [path.join(scripts, 'qualify-error-reporting.zsh'), app, 'forward'],
        {
          // Ctrl-C reaches the whole process group.
          detached: true,
          env: {
            BASE: base,
            HOME: base,
            PATH: `${base}/bin:/usr/bin:/bin`,
            __ETC_ZSHENV_SOURCED: '1',
          },
          stdio: 'ignore',
        },
      );
      const closed = once(child, 'close');
      const deadline = Date.now() + 20_000;
      while (!existsSync(path.join(base, 'started')) && Date.now() < deadline) {
        await delay(50);
      }
      assert.equal(readFileSync(path.join(base, 'dialog'), 'utf8'), 'none');
      process.kill(-child.pid, signal);
      const [code] = await closed;
      assert.equal(
        readFileSync(path.join(base, 'dialog'), 'utf8'),
        'developer',
      );
      assert.equal(existsSync(path.join(base, 'cleaned')), true);
      assert.equal(code, status);
    },
  );
}
