// Drives the hosted suite's IMAP fixture as XCTest does when it relaunches the test process.
import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { once } from 'node:events';
import {
  existsSync,
  mkdirSync,
  mkdtempSync,
  readFileSync,
  rmSync,
} from 'node:fs';
import path from 'node:path';
import { test } from 'node:test';
import { setTimeout as sleep } from 'node:timers/promises';
import tls from 'node:tls';
import { fileURLToPath } from 'node:url';

const root = fileURLToPath(new URL('..', import.meta.url));

test(
  'a relaunched test process starts afresh, and one launch still never copies twice',
  { timeout: 30_000 },
  async (t) => {
    mkdirSync(path.join(root, 'scratchpad'), { recursive: true });
    const directory = mkdtempSync(path.join(root, 'scratchpad/imap-fixture-'));
    const fixture = spawn(
      process.execPath,
      [
        path.join(root, 'native/private-inbox/integration/imap-server.mjs'),
        directory,
      ],
      { stdio: ['ignore', 'pipe', 'pipe'] },
    );
    const exited = once(fixture, 'close');
    t.after(async () => {
      fixture.kill('SIGKILL');
      await exited;
      rmSync(directory, { recursive: true, force: true });
    });
    let log = '';
    const record = (bytes) => {
      log += bytes;
    };
    fixture.stdout.on('data', record);
    fixture.stderr.on('data', record);
    const port = path.join(directory, 'port');
    while (!existsSync(port) || readFileSync(port, 'utf8') === '') {
      assert.equal(fixture.exitCode, null, log);
      await sleep(20);
    }

    // Sends each command after the reply to the one before, and returns every reply.
    const converse = async (user, launch, commands) => {
      const socket = tls.connect({
        host: 'localhost',
        port: Number(readFileSync(port, 'utf8')),
        ca: readFileSync(path.join(directory, 'ca.pem')),
      });
      let received = '';
      socket.on('data', (bytes) => {
        received += bytes;
      });
      // The last conversation ends in a reset, when the fixture stops.
      socket.on('error', record);
      const reply = async (pattern) => {
        while (!pattern.test(received) && !socket.destroyed) {
          await sleep(5);
        }
        const answer = received;
        received = '';
        return answer;
      };
      await reply(/ready\r\n/u);
      const replies = [];
      for (const command of [
        `LOGIN "${user}" "synthetic-password-${launch}"`,
        ...commands,
      ]) {
        socket.write(`A1 ${command}\r\n`);
        replies.push(await reply(/^A1 .*\r\n/mu));
      }
      socket.destroy();
      return replies.join('');
    };
    const copy = ['SELECT "INBOX"', 'UID COPY 11 "Archive"'];
    const message = 'Message-ID: <copy@example.invalid>\r\n';
    const search = 'UID SEARCH HEADER "Message-ID" "<copy@example.invalid>"';

    for (const launch of ['first', 'second']) {
      assert.match(await converse('no-move', launch, copy), /COPYUID 9 11 22/u);
      const sent = await converse('synthetic', launch, [
        'EXAMINE "Sent"',
        search,
        `APPEND "Sent" (\\Seen) {${message.length}}\r\n${message}`,
        search,
      ]);
      assert.match(sent, /\* SEARCH\r\n/u, 'No Sent copy exists yet');
      assert.match(sent, /\* SEARCH 31\r\n/u, 'The filed copy is found');
      const listing = ['NAMESPACE', 'LIST "" "Shared/*"'];
      const refused = await converse('namespace-shift', launch, listing);
      assert.match(refused, /"Shared\/"[^]*BYE Session ends/u);
    }
    assert.equal(fixture.exitCode, null, log);

    assert.doesNotMatch(await converse('no-move', 'second', copy), /COPYUID/u);
    await exited;
    assert.match(log, /Resuming a copy receipt must never copy again/u);
    // The log dates each connection's progress without its commands.
    assert.match(
      log,
      /^\S+Z (?<port>\d+) accepted\n\S+Z \k<port> secured\n\S+Z \k<port> logged in\n\S+Z \k<port> closed$/mu,
    );
    assert.doesNotMatch(log, /synthetic-password|Message-ID|Archive/u);
  },
);
