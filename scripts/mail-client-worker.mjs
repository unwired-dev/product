import process from 'node:process';

// The Swift test runner cannot cancel its children after a crash or SIGKILL.
// macOS reparents them to launchd. Check before loading the fixture as well as
// while it runs, without keeping a completed one-shot script alive.
function checkParent() {
  if (process.ppid === 1) {
    // oxlint-disable-next-line unicorn/no-process-exit -- the fixture may still have open handles.
    process.exit(1);
  }
}

checkParent();
setInterval(checkParent, 500).unref();
