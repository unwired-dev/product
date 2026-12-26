import { spawnSync } from 'node:child_process';
import { argv } from 'node:process';

const [script, ...args] = argv.slice(2);
const result = spawnSync('/bin/zsh', [script, ...args], { stdio: 'inherit' });
if (result.error) {
  throw result.error;
}
process.exitCode = result.status ?? 1;
