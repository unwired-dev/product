import { spawnSync } from 'node:child_process';
import { argv, exit, stderr } from 'node:process';

const [script, ...args] = argv.slice(2);
if (!script) {
  stderr.write('Usage: node scripts/run-zsh.mjs <script.zsh> [args...]\n');
  exit(2);
}

const result = spawnSync('/bin/zsh', [script, ...args], { stdio: 'inherit' });
if (result.error) {
  throw result.error;
}
process.exitCode = result.status ?? 1;
