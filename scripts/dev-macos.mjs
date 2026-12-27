// Runs Metro in this terminal, so its keyboard shortcuts work, while the Debug Mac app builds and
// opens. A failed build stops Metro and sets the exit code; stopping Metro stops the build.
import { spawn } from 'node:child_process';

const app = ['run', '--cwd', 'apps/macos'];
const metro = spawn('bun', [...app, 'dev'], { stdio: 'inherit' });
// Its own process group, so stopping it also stops xcodebuild. Its output is piped because Node
// resets a shared terminal when it exits, which would end Metro's keyboard input.
const build = spawn('bun', [...app, 'macos'], {
  detached: true,
  stdio: ['ignore', 'pipe', 'pipe'],
});
build.stdout.pipe(process.stdout);
build.stderr.pipe(process.stderr);

build.on('exit', (code) => {
  if (code !== 0) {
    metro.kill();
  }
});
metro.on('exit', (code) => {
  if (build.exitCode === null && build.signalCode === null) {
    process.kill(-build.pid);
  }
  process.exitCode = build.exitCode > 0 ? build.exitCode : (code ?? 1);
});
for (const signal of ['SIGINT', 'SIGTERM', 'SIGHUP']) {
  process.on(signal, () => {
    metro.kill(signal);
  });
}
