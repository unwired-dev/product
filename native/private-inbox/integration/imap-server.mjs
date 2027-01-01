// Synthetic protocol fixture, used only by the hosted vault test runner on an owned simulator.
/* eslint-disable node/no-sync -- Certificate setup and runner evidence must finish before announcing readiness or exit. */
import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { readFileSync, writeFileSync } from 'node:fs';
import path from 'node:path';
import tls from 'node:tls';

import { listenOnLoopback } from './loopback.mjs';

const [directory] = process.argv.slice(2);
assert.ok(directory, 'Expected the runner-owned fixture directory');
const file = (name) => path.join(directory, name);
const openssl = (...args) => execFileSync('openssl', args, { stdio: 'ignore' });
openssl(
  'req',
  '-x509',
  '-newkey',
  'rsa:2048',
  '-nodes',
  '-days',
  '1',
  '-subj',
  '/CN=Unwired Synthetic IMAP CA',
  '-addext',
  'basicConstraints=critical,CA:TRUE',
  '-keyout',
  file('ca.key'),
  '-out',
  file('ca.pem'),
);
openssl(
  'req',
  '-newkey',
  'rsa:2048',
  '-nodes',
  '-subj',
  '/CN=localhost',
  '-keyout',
  file('server.key'),
  '-out',
  file('server.csr'),
);
writeFileSync(
  file('server.ext'),
  [
    'basicConstraints=critical,CA:FALSE',
    'subjectAltName=DNS:localhost',
    'extendedKeyUsage=serverAuth',
  ].join('\n'),
);
openssl(
  'x509',
  '-req',
  '-in',
  file('server.csr'),
  '-CA',
  file('ca.pem'),
  '-CAkey',
  file('ca.key'),
  '-CAcreateserial',
  '-days',
  '1',
  '-extfile',
  file('server.ext'),
  '-out',
  file('server.pem'),
);

const windowSize = 1024 * 1024;
const messageLimit = 40 * windowSize;
const raw = Buffer.from(
  'Subject: Controlled IMAP\r\nContent-Type: text/plain\r\n\r\nControlled body\r\n',
);
// UIDNEXT per folder: a large folder with old uncached messages, and a small one after arrivals
// were expunged.
const uidNexts = { Large: 512, Sparse: 402 };
const uidNextOf = (command) =>
  Object.entries(uidNexts).find(([folder]) => command.includes(folder))?.[1] ??
  12;
const operations = new Set();
// The controlled message's References field, folded over two lines, its Content-Type and List-Id:
// the controlled message is `multipart/mixed` and names no list, UID 12 is plain text from a list
// with a malformed ID before its Thread root, and has a second sender.
// UID 15's fields are declared past
// the read's MIME header budget and UID 16's past the session's literal limit; each must refuse the
// read before its bytes.
const listedFields = (uid) =>
  `References: ${uid === 12 ? '<.bad@example.invalid> ' : ''}<root@example.invalid>\r\n <parent@example.invalid>\r\nContent-Type: ${uid === 12 ? 'text/plain; charset=utf-8\r\nList-Id: Weekly news\r\n <news.example.invalid>' : 'Multipart/Mixed;\r\n boundary="mixed"'}\r\n\r\n`;
const oversizedReferences = { 15: 256 * 1024 + 1, 16: 40 * 1024 * 1024 + 1 };
const referencesOf = (uid) => {
  const oversized = oversizedReferences[uid];
  const section = 'BODY[HEADER.FIELDS (References Content-Type List-Id)]';
  if (oversized === undefined) {
    const fields = listedFields(uid);
    return `${section} {${fields.length}}\r\n${fields}`;
  }
  operations.add(`oversized-references-${uid}`);
  return `${section} {${oversized}}\r\n`;
};
// The message a metadata FETCH names: UID 12, 15, 16 or the controlled message.
const namedUid = (command) =>
  Number(/^UID FETCH (?<uid>1[256]) /u.exec(command)?.groups?.uid ?? 11);
// The metadata a FETCH asks for, for the message it names.
// fallow-ignore-next-line complexity -- Exercised by the hosted native TLS test; the static JS test graph cannot see its real SwiftMail callers.
const metadataFields = (command, uid, size = raw.length) => [
  `UID ${uid}`,
  ...(command.includes('FLAGS') ? [String.raw`FLAGS (\Flagged)`] : []),
  ...(command.includes('RFC822.SIZE') ? [`RFC822.SIZE ${size}`] : []),
  ...(command.includes('INTERNALDATE')
    ? ['INTERNALDATE "11-Oct-2026 10:00:00 +0000"']
    : []),
  ...(command.includes('ENVELOPE')
    ? [
        `ENVELOPE ("11 Oct 2026 09:00:00 +0000" "Controlled IMAP" (("Synthetic Sender" NIL "sender" "example.invalid")${uid === 12 ? '(NIL NIL "second" "example.invalid")' : ''}) NIL NIL (("Chen, Maya" NIL "maya" "example.invalid")(NIL NIL "Friends" NIL)(NIL NIL "ben" "example.invalid")(NIL NIL NIL NIL)) ((NIL NIL "MAYA" "example.invalid")) ((NIL NIL "secret" "example.invalid")) "<parent@example.invalid>" "<controlled@example.invalid>")`,
      ]
    : []),
  // SwiftMail quotes the field name.
  ...(/BODY\.PEEK\[HEADER\.FIELDS \("?REFERENCES"? "?CONTENT-TYPE"? "?LIST-ID"?\)\]/iu.test(
    command,
  )
    ? [referencesOf(uid)]
    : []),
];
// A resumed folder lists envelopes only for what arrived since its checkpoint.
const assertResumed = (command, { large, sparse }) => {
  if (!command.includes('ENVELOPE')) {
    return;
  }
  assert.ok(
    !large,
    'A resumed folder without arrivals must not list its newest messages again',
  );
  if (sparse) {
    assert.match(command, /^UID FETCH 12:\* /u);
  }
};
// What one launch of the test process changed. XCTest can relaunch the tests against this fixture,
// so each launch names itself in its password and starts afresh (#4529).
const launches = new Map();
const launchOf = (command) => {
  const id = /synthetic-password-(?<id>[\w-]+)/u.exec(command)?.groups?.id;
  assert.ok(id, 'A login names its test launch');
  if (!launches.has(id)) {
    launches.set(id, {
      // Set while a stalled source that has sent its first bytes stays open, so each test attempt
      // observes its own transfer; `stalled-probe` sees it as one message.
      stalling: false,
      // Set while Held's SELECT waits for a reply the server never sends; `held-probe` sees it as
      // one message.
      holding: false,
      // Namespace-shift's server drops its first session after refusing the shared LIST, and its
      // next session no longer reports the shared namespace. Only a NAMESPACE that session answers
      // after its LIST counts: SwiftMail's reconnect inside a command leaves its own namespaces
      // unchanged.
      shifted: false,
      copies: 0,
      // Sent copies appended by Message-ID; filing the same message again must find, not append.
      appended: new Set(),
    });
  }
  return launches.get(id);
};
// RFC 2342 §5.9: Tilde's other users' prefix `~` does not end in its delimiter, so its root `~`
// also matches the `~*` LIST.
const namespacesOf = ({ user, listing, launch }) => {
  if (user === 'tilde') {
    return '(("INBOX/" "/")) (("~" "/")) NIL';
  }
  if (user === 'namespace-shift' && launch.shifted) {
    if (listing) {
      operations.add('namespace-shift');
    }
    return '(("" "/")) NIL NIL';
  }
  return '(("" "/")) NIL (("Shared/" "/"))';
};
const discoverNamespaces = (socket, tag, { failed, session }) => {
  if (failed) {
    operations.add('namespace-refused');
    socket.write(`${tag} NO Namespace temporarily unavailable\r\n`);
  } else {
    operations.add('namespace');
    socket.write(
      `* NAMESPACE ${namespacesOf(session)}\r\n${tag} OK Completed\r\n`,
    );
  }
};
// Sends `total` responses without ever answering the command. A flood far past what fits in the
// socket buffers ends early only when the client stops at its bound and closes the session.
const flood = (socket, { total, response, operation }) => {
  let index = 0;
  const send = () => {
    while (!socket.destroyed && index < total) {
      index += 1;
      if (!socket.write(response(index))) {
        socket.once('drain', send);
        return;
      }
    }
  };
  socket.once('close', () => {
    if (index < total) {
      operations.add(operation);
    }
  });
  send();
};
// Exactly 1,001 LIST responses fail only a client whose bound is 1,000 or lower.
const floodFolders = (socket, total) =>
  flood(socket, {
    total,
    response: (index) => `* LIST (\\HasNoChildren) "/" "Folder ${index}"\r\n`,
    operation: 'folder-flood',
  });
// The reserved ASCII name folds case; a Unicode lookalike and an inbox role do not.
const folders =
  '* LIST (\\HasNoChildren) "/" "Inbox"\r\n* LIST (\\HasNoChildren \\Archive) "/" "Archive"\r\n* LIST (\\HasNoChildren) "/" "ınbox"\r\n* LIST (\\HasNoChildren \\Inbox) "/" "Primary"\r\n';
// Exactly as many responses as the client's bound allows.
const foldersAtLimit = Array.from(
  { length: 1000 },
  (_, index) => `* LIST (\\HasNoChildren) "/" "Folder ${index + 1}"\r\n`,
).join('');
const listFolders = (socket, command, { overflowing, listed, user }) => {
  operations.add('list');
  if (overflowing) {
    floodFolders(socket, overflowing);
  } else if (user === 'tilde' && /~"?$/u.test(command)) {
    socket.write('* LIST (\\Noselect) "/" "~"\r\n');
  } else if (command.includes('Shared/')) {
    operations.add('shared-list');
    socket.write('* LIST (\\HasNoChildren) "/" "Shared/Team"\r\n');
  } else if (!command.includes('Shared')) {
    socket.write(listed);
  }
};
// What each synthetic user's server advertises: organizing needs MOVE, or UIDPLUS for a targeted
// expunge; waiting needs IDLE.
const capabilitiesOf = (user, namespaces) =>
  [
    'IMAP4rev1',
    ...(namespaces ? ['NAMESPACE'] : []),
    ...({
      synthetic: ['MOVE', 'UIDPLUS', 'IDLE'],
      'no-move': ['UIDPLUS'],
      'large-search': ['ESEARCH'],
      history: ['ESEARCH'],
    }[user] ?? []),
  ].join(' ');
// Folders the server no longer selects, and a destination it refuses.
const gone = /(?:^|[ "])Gone"?$/u;
// Organizing commands on the selected folder: read state, the star, MOVE, and COPY with a UID
// EXPUNGE.
// fallow-ignore-next-line complexity -- Exercised by the hosted native TLS test; the static JS test graph cannot see its real SwiftMail callers.
const organize = (socket, { launch }, { tag, command }) => {
  if (/^UID STORE 11 [+-]FLAGS(?:\.SILENT)? \(\\Seen\)$/u.test(command)) {
    operations.add(command.includes('+FLAGS') ? 'store-seen' : 'store-unseen');
    socket.write(`${tag} OK Stored\r\n`);
  } else if (
    /^UID STORE 11 [+-]FLAGS(?:\.SILENT)? \(\\Flagged\)$/u.test(command)
  ) {
    operations.add(
      command.includes('+FLAGS') ? 'store-flagged' : 'store-unflagged',
    );
    socket.write(`${tag} OK Stored\r\n`);
  } else if (
    /^UID STORE 11 \+FLAGS(?:\.SILENT)? \(\\Deleted\)$/u.test(command)
  ) {
    operations.add('store-deleted');
    socket.write(`${tag} OK Stored\r\n`);
  } else if (/^UID MOVE 11 "?Missing"?$/u.test(command)) {
    operations.add('move-refused');
    socket.write(`${tag} NO [TRYCREATE] No such mailbox\r\n`);
  } else if (/^UID MOVE 11 "?Drop"?$/u.test(command)) {
    // The connection drops after the change was sent, as a lost reply.
    operations.add('move-dropped');
    socket.destroy();
  } else if (/^UID MOVE 11 "?Partial"?$/u.test(command)) {
    operations.add('move-partial');
    socket.write(
      `* OK [COPYUID 9 11 24] Copied\r\n${tag} NO Partial completion\r\n`,
    );
  } else if (/^UID MOVE 11 "?Archive"?$/u.test(command)) {
    operations.add('move');
    socket.write(
      `* OK [COPYUID 9 11 21] Moved\r\n* 1 EXPUNGE\r\n${tag} OK Done\r\n`,
    );
  } else if (/^UID COPY 11 "?Archive"?$/u.test(command)) {
    launch.copies += 1;
    assert.equal(
      launch.copies,
      1,
      'Resuming a copy receipt must never copy again',
    );
    operations.add('copy');
    socket.write(`${tag} OK [COPYUID 9 11 22] Copied\r\n`);
  } else if (/^UID COPY 11 "?Unmapped"?$/u.test(command)) {
    operations.add('copy-unmapped');
    socket.write(`${tag} OK Copied without receipt\r\n`);
  } else if (/^UID COPY 11 "?DropCopy"?$/u.test(command)) {
    operations.add('copy-dropped');
    socket.destroy();
  } else if (command === 'UID EXPUNGE 11') {
    operations.add('expunge');
    socket.write(`* 1 EXPUNGE\r\n${tag} OK Expunged\r\n`);
  } else {
    // A plain EXPUNGE would remove other clients' deleted messages too.
    assert.fail(`Unexpected organizing command: ${command}`);
  }
};
// The shared namespace LIST a user's server refuses: its subtree or its root.
const refusedLists = {
  'shared-wildcard': /Shared\/\*/u,
  'shared-root': /Shared"?$/u,
  'namespace-shift': /Shared\/\*/u,
  tilde: /~\*/u,
};
// Zimbra refuses a wildcard in its other users' namespace, for one.
const refuseList = (socket, tag, { user, launch }) => {
  operations.add('shared-refused');
  const refusal = `${tag} NO LIST failed: wildcards not permitted\r\n`;
  if (user === 'namespace-shift' && !launch.shifted) {
    launch.shifted = true;
    // A BYE with the refusal tells the client the session ended before it sends its next LIST;
    // a bare close often reaches it later, failing that LIST instead of logging in again.
    socket.end(`${refusal}* BYE Session ends\r\n`);
  } else {
    socket.write(refusal);
  }
};
// The user name a LOGIN presents, which chooses the synthetic server's variation.
const userOf = (command) =>
  /^LOGIN "?(?<name>[\w-]+)"? /u.exec(command)?.groups?.name ?? '';
// A probe's Inbox is empty until its stalled source or held SELECT has started.
const existsOf = ({ large, user, launch }) => {
  if (large) {
    return 500;
  }
  if (user === 'held-probe') {
    return launch.holding ? 1 : 0;
  }
  return user === 'stalled-probe' && !launch.stalling ? 0 : 1;
};
// SELECT for organizing, EXAMINE for reading; a removed folder refuses both.
// fallow-ignore-next-line complexity -- Exercised by the hosted native TLS test; the static JS test graph cannot see its real SwiftMail callers.
const selectFolder = (socket, session, { tag, command }) => {
  if (gone.test(command)) {
    operations.add('gone');
    socket.write(`${tag} NO Mailbox does not exist\r\n`);
    return;
  }
  if (/(?:^|[ "])Held"?$/u.test(command)) {
    // Never answers: the command ends only when the client closes its session.
    session.launch.holding = true;
    socket.once('close', () => {
      session.launch.holding = false;
      operations.add('held-closed');
    });
    return;
  }
  const writable = command.startsWith('SELECT ');
  operations.add(writable ? 'select' : 'examine');
  session.selected = command
    .slice(command.indexOf(' ') + 1)
    .replaceAll('"', '');
  session.identified = !command.includes('NoValidity');
  session.large = command.includes('Large');
  session.sparse = command.includes('Sparse');
  if (!session.identified) {
    operations.add('unidentified');
  }
  socket.write(
    `* FLAGS (\\Flagged)\r\n* ${existsOf(session)} EXISTS\r\n* 0 RECENT\r\n${session.identified ? `* OK [UIDVALIDITY ${session.selected === 'Archive' ? 9 : 7}] Stable\r\n` : ''}* OK [UIDNEXT ${uidNextOf(command)}] Next\r\n`,
  );
  socket.write(
    writable
      ? `${tag} OK [READ-WRITE] Selected\r\n`
      : `${tag} OK [READ-ONLY] Examined\r\n`,
  );
};
// Answers a text search: a query's fields go as their own search keys beside its text, and fields
// the server cannot search alone as ALL.
// fallow-ignore-next-line complexity -- Exercised by the hosted native TLS test; the static JS test graph cannot see its real SwiftMail callers.
const answerSearch = (socket, session, { tag, command }) => {
  const fields = / TEXT "?Fields"? | ALL$/u.test(command);
  assert.match(
    command,
    fields
      ? /^UID SEARCH (?:TEXT "?Fields"? FROM "?anna"? SINCE 1-Oct-2026 BEFORE 2-Oct-2026|ALL)$/u
      : /TEXT "?Controlled"?$/u,
  );
  if (fields) {
    operations.add(command.endsWith(' ALL') ? 'search-all' : 'search-fields');
  } else {
    operations.add('search');
  }
  if (session.user === 'large-search') {
    operations.add('large-search');
    socket.write(
      `* ESEARCH (TAG "${tag}") UID COUNT 4000000000 MIN 1 MAX 4000000000 ALL 1:4000000000\r\n${tag} OK Completed\r\n`,
    );
  } else {
    socket.write(`* SEARCH 11\r\n${tag} OK Completed\r\n`);
  }
};

// Commands beyond reading: selecting, organizing on the selected Inbox, a UID the folder no
// longer holds, search, and IDLE with its DONE. Returns false for any other command.
// fallow-ignore-next-line complexity -- Exercised by the hosted native TLS test; the static JS test graph cannot see its real SwiftMail callers.
const answerChange = (socket, session, { tag, command }) => {
  if (command === 'DONE') {
    assert.ok(session.idling, 'DONE outside IDLE');
    operations.add('idle-done');
    const answer = `${session.idling} OK Idle terminated\r\n`;
    // Late's events arrive between DONE and its answer, and still reach the wait.
    if (session.selected === 'Late') {
      operations.add('idle-late');
      socket.write('* OK [ALERT] Maintenance tonight\r\n');
      setTimeout(() => {
        socket.write(`* 2 EXISTS\r\n${answer}`);
      }, 100);
    } else {
      socket.write(answer);
    }
    session.idling = '';
  } else if (/^(?:EXAMINE|SELECT) /u.test(command)) {
    selectFolder(socket, session, { tag, command });
  } else if (
    command.startsWith('UID FETCH 13 ') ||
    command.startsWith('UID FETCH 23 ')
  ) {
    operations.add('absent');
    socket.write(`${tag} OK Completed\r\n`);
  } else if (/^UID (?:STORE|MOVE|COPY|EXPUNGE) /u.test(command)) {
    assert.equal(session.selected, 'INBOX', 'Organizing needs the Inbox');
    organize(socket, session, { tag, command });
  } else if (command.startsWith('UID FETCH 22 ')) {
    assert.equal(session.selected, 'Archive');
    socket.write(`* 1 FETCH (UID 22 FLAGS ())\r\n${tag} OK Completed\r\n`);
  } else if (command.startsWith('UID FETCH 3999999951:4000000000 ')) {
    assert.equal(session.user, 'large-search');
    operations.add('bounded-search-fetch');
    socket.write(
      `* 1 FETCH (${metadataFields(command, 4_000_000_000).join(' ')})\r\n${tag} OK Completed\r\n`,
    );
  } else if (/^UID SEARCH .*HEADER/u.test(command)) {
    // A Sent copy is found by its Message-ID: Seznam Email drops the connection on a Content-Type
    // search.
    assert.equal(session.selected, 'Sent');
    const { appended } = session.launch;
    const id = /HEADER "?Message-ID"? "?<(?<id>[^>"\s]+)>"?$/iu.exec(command)
      ?.groups?.id;
    assert.ok(id, `Unexpected Sent search: ${command}`);
    operations.add(appended.has(id) ? 'sent-found' : 'sent-search');
    socket.write(
      `* SEARCH${appended.has(id) ? ' 31' : ''}\r\n${tag} OK Completed\r\n`,
    );
  } else if (/^UID SEARCH .*UID \d+:\d+ ALL$/u.test(command)) {
    // History reads search bounded UID windows; the reply overstates them with a billions-wide range.
    // An ESEARCH reply carries every item SwiftMail asks for: COUNT, MIN, MAX and ALL.
    assert.equal(session.user, 'history');
    operations.add('history-search');
    socket.write(
      `* ESEARCH (TAG "${tag}") UID COUNT 3999999994 MIN 1 MAX 4000000000 ALL 1:3,7,11:4000000000\r\n${tag} OK Completed\r\n`,
    );
  } else if (command.startsWith('UID SEARCH ')) {
    answerSearch(socket, session, { tag, command });
  } else if (command === 'IDLE') {
    operations.add('idle');
    session.idling = tag;
    socket.write('+ idling\r\n');
    // The Inbox receives mail while waited on; Quiet never changes.
    if (session.selected === 'INBOX') {
      setTimeout(() => {
        socket.write('* 2 EXISTS\r\n');
      }, 100);
    }
  } else {
    return false;
  }
  return true;
};
// Serves a source of `total` bytes in the ranges asked for, each filled with its window's number.
// The client asks for at most one window at a time and one byte past its limit.
const rangedSource = (total, operation) => (socket, tag, command) => {
  const match = /BODY\.PEEK\[\]<(?<offset>\d+)\.(?<count>\d+)>/u.exec(command);
  const offset = Number(match.groups.offset);
  const count = Number(match.groups.count);
  assert.ok(count <= windowSize && offset + count <= messageLimit + 1);
  const bytes = Buffer.alloc(
    Math.min(count, total - offset),
    Math.floor(offset / windowSize),
  );
  socket.write(`* 1 FETCH (UID 11 BODY[]<${offset}> {${bytes.length}}\r\n`);
  socket.write(bytes);
  socket.write(`)\r\n${tag} OK Read\r\n`);
  if (bytes.length < count || offset === messageLimit) {
    operations.add(operation);
  }
};
// RFC822.SIZE where it is not the controlled message's length. Seznam Email reports 2 bytes too few
// for each nested multipart section (#4902).
const reportedSizes = {
  'full-size': messageLimit,
  'understated-source': raw.length - 4,
  'understated-window': windowSize - 2,
};
const bodyReplies = new Map([
  ['full-size', rangedSource(messageLimit, 'source-full')],
  ['understated-window', rangedSource(windowSize + 2, 'source-understated')],
  ['endless-source', rangedSource(Infinity, 'source-endless')],
  [
    'repeated-group',
    (socket, tag) => {
      operations.add('source-repeated');
      const group = `* 1 FETCH (UID 11 BODY[]<0> {${raw.length}}\r\n${raw})\r\n`;
      socket.write(`${group}${group}${tag} OK Read\r\n`);
    },
  ],
  [
    'oversized-group',
    (socket) => {
      // The first FETCH is complete. A second group must not buffer a full message.
      operations.add('source-oversized-group');
      socket.write(
        `* 1 FETCH (UID 11 BODY[]<0> {${raw.length}}\r\n${raw})\r\n`,
      );
      socket.write(`* 1 FETCH (UID 11 BODY[]<0> {${messageLimit}}\r\n`);
    },
  ],
  [
    'short-source',
    (socket, tag) => {
      operations.add('source-short');
      socket.write(
        `* 1 FETCH (UID 11 BODY[]<0> {1}\r\na)\r\n${tag} OK Read\r\n`,
      );
    },
  ],
  [
    'wrong-source',
    (socket, tag) => {
      operations.add('source-wrong');
      socket.write(`* 1 FETCH (BODY[]<0> {${raw.length}}\r\n`);
      socket.write(raw);
      socket.write(` UID 12)\r\n${tag} OK Read\r\n`);
    },
  ],
  [
    'wrong-section',
    (socket) => {
      operations.add('source-section');
      socket.write(`* 1 FETCH (UID 11 BODY[1]<0> {${raw.length}}\r\n`);
    },
  ],
  [
    'duplicate-source',
    (socket) => {
      operations.add('source-duplicate');
      socket.write(`* 1 FETCH (UID 11 BODY[]<0> {1}\r\na BODY[]<0> {1}\r\n`);
    },
  ],
  [
    'split-source',
    (socket) => {
      // The second literal fits by itself but would take the reply over the cap.
      // Send no more bytes. The client must refuse the declaration without waiting.
      operations.add('source-split');
      socket.write(`* 1 FETCH (UID 11 BODY[]<0> {${raw.length}}\r\n`);
      socket.write(raw);
      socket.write(` BODY[]<0> {${windowSize}}\r\n`);
    },
  ],
]);

// Replies no command asked for, as another client's change sends them: UID 3's flags with its size
// and, before its own reply, a requested message's flags, once without its UID.
const unsolicited = (uid) => {
  operations.add('fetch-unsolicited');
  return `* 9 FETCH (UID 3 RFC822.SIZE 10 FLAGS (\\Seen))\r\n* 1 FETCH (FLAGS (\\Flagged))\r\n* 1 FETCH (UID ${uid} FLAGS (\\Flagged))\r\n`;
};

// A change to the last requested message after its own reply. A FETCH by sequence number may leave out
// its UID. A UID FETCH may then renumber the messages, so its last flags are the next message's.
const changedSince = (command, held) => {
  const change = String.raw`RFC822.SIZE 10 FLAGS (\Seen)`;
  return command.startsWith('UID ')
    ? `* ${held.length} FETCH (UID ${held.at(-1)} ${change})\r\n* 1 EXPUNGE\r\n* ${held.length} FETCH (FLAGS (\\Deleted))\r\n`
    : `* ${held.length} FETCH (${change})\r\n`;
};

// Answers prefetch's preflight, a FETCH of MIME header fields.
const answerPreflight = (socket, session, { tag, command, section }) => {
  // Prefetch's preflight names only MIME header fields: no body, size or structure.
  operations.add('mime-headers');
  assert.doesNotMatch(command, /ENVELOPE|RFC822|BODYSTRUCTURE|BODY\.PEEK\[\]/u);
  if (command.startsWith('UID FETCH 12 ')) {
    // A header literal declared beyond its bound, with no bytes: the native parser must
    // refuse before buffering them; a timeout is a regression.
    operations.add('oversized-headers');
    socket.write(`* 1 FETCH (UID 12 BODY[${section}] {${256 * 1024 + 1}}\r\n`);
    return;
  }
  if (command.startsWith('UID FETCH 14 ')) {
    // One message's fields split across two literals, each within its bound, that together
    // exceed the reply's budget: the client must refuse the second declaration before its
    // bytes, which never come.
    operations.add('headers-split');
    const half = 128 * 1024 + 1;
    socket.write(
      `* 1 FETCH (UID 14 BODY[${section}] {${half}}\r\n${'a'.repeat(half)} BODY[${section}] {${half}}\r\n`,
    );
    return;
  }
  if (command.startsWith('UID FETCH 18 ')) {
    // Another message had this sequence number earlier in the read, so SwiftMail cannot tell whose
    // fields these are.
    operations.add('headers-renumbered');
    const fields = 'Content-Type: multipart/mixed; boundary=b\r\n\r\n';
    socket.write(
      `* 1 FETCH (UID 3 FLAGS (\\Seen))\r\n* 1 FETCH (UID 18 BODY[${section}] {${fields.length}}\r\n${fields})\r\n${tag} OK Read\r\n`,
    );
    return;
  }
  assert.match(command, /^UID FETCH 11 /u);
  const fields = 'Content-Type: text/plain;\r\n charset=utf-8\r\n\r\n';
  socket.write(
    `${session.user === 'history' ? unsolicited(11) : ''}* 1 FETCH (UID 11 BODY[${section}] {${fields.length}}\r\n${fields})\r\n${tag} OK Read\r\n`,
  );
};

// Answers a FETCH: prefetch's MIME header fields, a message body, or metadata.
// fallow-ignore-next-line complexity -- Exercised by the hosted native TLS test; the static JS test graph cannot see its real SwiftMail callers.
const answerFetch = (socket, session, { tag, command }) => {
  assert.ok(
    session.identified,
    'An unidentified folder must not fetch messages',
  );
  assert.ok(!command.includes('BODY['), 'Body reads must use PEEK');
  const section =
    /BODY\.PEEK\[(?<fields>HEADER\.FIELDS \([^)]*CONTENT-DISPOSITION[^)]*\))\]/iu.exec(
      command,
    )?.groups?.fields;
  if (section !== undefined) {
    answerPreflight(socket, session, { tag, command, section });
  } else if (command.includes('BODY.PEEK[]')) {
    operations.add('body');
    const reply = bodyReplies.get(session.user);
    if (command.startsWith('UID FETCH 12 ')) {
      operations.add('oversized');
      // Send only the hostile declaration. The native parser must refuse before waiting
      // for or retaining payload; a timeout is a regression, not a passing refusal.
      socket.write(`* 1 FETCH (UID 12 BODY[]<0> {${40 * 1024 * 1024 + 1}}\r\n`);
    } else if (reply) {
      reply(socket, tag, command);
    } else if (session.user === 'stalled-source') {
      // Sends the first bytes of a larger source, then nothing: the transfer ends early only
      // when the client cancels the read and closes its session.
      socket.write(`* 1 FETCH (UID 11 BODY[]<0> {${raw.length}}\r\n`);
      socket.write(raw.subarray(0, 1));
      session.launch.stalling = true;
      socket.once('close', () => {
        session.launch.stalling = false;
        operations.add('source-cancelled');
      });
    } else {
      assert.match(command, /^UID FETCH 11 /u);
      socket.write(`* 1 FETCH (UID 11 BODY[]<0> {${raw.length}}\r\n`);
      socket.write(raw);
      socket.write(`)\r\n${tag} OK Read\r\n`);
    }
  } else if (session.user === 'history') {
    // One reply per named UID after unsolicited ones, so the page carries only the window's newest
    // messages. A FETCH by sequence number names both messages.
    const uids =
      /^UID FETCH (?<set>[\d,:]+) /u.exec(command)?.groups?.set ?? '7,11';
    operations.add(
      command.includes('ENVELOPE') ? 'history-fetch' : 'history-known',
    );
    const held = uids
      .split(',')
      .map(Number)
      .filter((uid) => [2, 3, 7, 11].includes(uid));
    assert.ok(held.length <= 2, `History fetch is unbounded: ${command}`);
    socket.write(
      `${unsolicited(held[0])}${held.map((uid, index) => `* ${index + 1} FETCH (${metadataFields(command, uid).join(' ')})\r\n`).join('')}${changedSince(command, held)}${tag} OK Completed\r\n`,
    );
  } else if (command.startsWith('UID FETCH 14 ')) {
    // Answers one named message with unsolicited replies for others, without end.
    flood(socket, {
      total: 1_000_000,
      response: (index) =>
        `* ${index} FETCH (UID ${index} FLAGS (\\Flagged))\r\n`,
      operation: 'fetch-flood',
    });
  } else {
    assertResumed(command, session);
    operations.add(command.includes('ENVELOPE') ? 'metadata' : 'flags-or-size');
    const fields = metadataFields(
      command,
      session.large ? 511 : namedUid(command),
      reportedSizes[session.user],
    );
    socket.write(
      `* ${session.large ? 500 : 1} FETCH (${fields.join(' ')})\r\n${tag} OK Completed\r\n`,
    );
  }
};

// The runner keeps this as server.log. It dates each connection's progress, never a command, so a
// stalled handshake or reply can be told from a test process that did not run.
const report = (port, event) => {
  process.stdout.write(`${new Date().toISOString()} ${port} ${event}\n`);
};
const sockets = new Set();
let connected = 0;
let closed = 0;
const server = tls.createServer(
  {
    key: readFileSync(file('server.key')),
    cert: readFileSync(file('server.pem')),
    minVersion: 'TLSv1.2',
  },
  (socket) => {
    assert.ok(['TLSv1.2', 'TLSv1.3'].includes(socket.getProtocol()));
    connected += 1;
    sockets.add(socket);
    const port = socket.remotePort;
    report(port, 'secured');
    socket.on('close', () => {
      report(port, 'closed');
      sockets.delete(socket);
      closed += 1;
    });
    socket.on('error', () => {
      socket.destroy();
    });
    socket.write('* OK [CAPABILITY IMAP4rev1] Controlled server ready\r\n');
    let input = '';
    let overflowing = 0;
    let listed = folders;
    let namespaces = false;
    let namespaceFailure = false;
    let user = '';
    const session = {
      user: '',
      selected: '',
      idling: '',
      identified: false,
      large: false,
      sparse: false,
      literal: undefined,
      launch: undefined,
    };
    const appendLiteral = () => {
      const { appended } = session.launch;
      const { tag, size } = session.literal;
      const message = input.slice(0, size);
      input = input.slice(size + 2);
      session.literal = undefined;
      const id = /^Message-ID: <(?<id>[^>\r]+)>\r$/mu.exec(message)?.groups?.id;
      assert.ok(id, 'An appended Sent copy carries its Message-ID');
      assert.ok(!appended.has(id), 'A Sent copy must never be appended twice');
      appended.add(id);
      operations.add('append');
      socket.write(`${tag} OK [APPENDUID 9 31] Appended\r\n`);
    };
    // fallow-ignore-next-line complexity -- Exercised by the hosted native TLS test; the static JS test graph cannot see its real SwiftMail callers.
    const answerLine = (line) => {
      const separator = line.indexOf(' ');
      const tag = line.slice(0, separator);
      const command = line.slice(separator + 1);
      const ok = () => socket.write(`${tag} OK Completed\r\n`);
      const literal = /^APPEND "?Sent"? \(\\Seen\) \{(?<size>\d+)\}$/u.exec(
        command,
      );
      if (literal?.groups?.size !== undefined) {
        session.literal = { tag, size: Number(literal.groups.size) };
        socket.write('+ Ready for the message\r\n');
      } else if (answerChange(socket, session, { tag, command })) {
        // Answered above.
      } else if (command === 'CAPABILITY') {
        socket.write(`* CAPABILITY ${capabilitiesOf(user, namespaces)}\r\n`);
        ok();
      } else if (command.startsWith('LOGIN ')) {
        if (command.includes('refused')) {
          operations.add('refused');
          socket.write(`${tag} NO [AUTHENTICATIONFAILED] Refused\r\n`);
        } else {
          user = userOf(command);
          session.user = user;
          session.launch = launchOf(command);
          report(port, 'logged in');
          overflowing = 0;
          if (command.includes('many-folders')) {
            overflowing = 100_000;
          } else if (command.includes('folder-limit')) {
            overflowing = 1001;
          }
          listed = command.includes('folders-at-limit')
            ? foldersAtLimit
            : folders;
          namespaceFailure = command.includes('namespace-failure');
          namespaces = [
            'namespace-failure',
            'namespaced',
            'shared-wildcard',
            'shared-root',
            'tilde',
            'namespace-shift',
          ].some((name) => command.includes(name));
          ok();
        }
      } else if (command === 'NAMESPACE') {
        discoverNamespaces(socket, tag, {
          failed: namespaceFailure,
          session,
        });
      } else if (
        command.startsWith('LIST ') &&
        refusedLists[user]?.test(command)
      ) {
        refuseList(socket, tag, session);
      } else if (command.startsWith('LIST ')) {
        session.listing = true;
        listFolders(socket, command, { overflowing, listed, user });
        if (overflowing === 0) {
          ok();
        }
      } else if (/^(?:UID )?FETCH /u.test(command)) {
        answerFetch(socket, session, { tag, command });
      } else if (command === 'LOGOUT') {
        operations.add('logout');
        socket.end(`* BYE Logging out\r\n${tag} OK Logout\r\n`);
      } else {
        // Includes non-PEEK body reads and plain EXPUNGE: reading never mutates mail.
        assert.fail(`Unexpected fixture command: ${command}`);
      }
    };
    socket.on('data', (bytes) => {
      input += bytes.toString('ascii');
      assert.ok(input.length <= 8192, 'Fixture command exceeded its bound');
      let end = -1;
      // An APPEND's message arrives as a literal after the continuation request.
      while (
        session.literal === undefined
          ? (end = input.indexOf('\r\n')) !== -1
          : input.length >= session.literal.size + 2
      ) {
        if (session.literal === undefined) {
          const line = input.slice(0, end);
          input = input.slice(end + 2);
          answerLine(line);
        } else {
          appendLiteral();
        }
      }
    });
  },
);
server.on('connection', (socket) => {
  report(socket.remotePort, 'accepted');
});
server.on('tlsClientError', (error, socket) => {
  // A reset connection no longer knows its port.
  report(socket.remotePort ?? 'unknown', `handshake failed ${error.code}`);
  socket.destroy();
});
listenOnLoopback(server, () => {
  writeFileSync(file('port'), String(server.address().port));
});
process.on('SIGTERM', () => {
  const remaining = sockets.size;
  for (const socket of sockets) {
    socket.destroy();
  }
  server.close(() => {
    assert.ok(connected >= 9, 'Real adapter sessions did not run');
    assert.equal(remaining, 0, 'Native adapter left a TLS session open');
    assert.equal(closed, connected, 'Native adapter left a TLS session open');
    assert.deepEqual([...operations].toSorted(), [
      'absent',
      'append',
      'body',
      'bounded-search-fetch',
      'copy',
      'copy-dropped',
      'copy-unmapped',
      'examine',
      'expunge',
      'fetch-flood',
      'fetch-unsolicited',
      'flags-or-size',
      'folder-flood',
      'gone',
      'headers-renumbered',
      'headers-split',
      'held-closed',
      'history-fetch',
      'history-known',
      'history-search',
      'idle',
      'idle-done',
      'idle-late',
      'large-search',
      'list',
      'logout',
      'metadata',
      'mime-headers',
      'move',
      'move-dropped',
      'move-partial',
      'move-refused',
      'namespace',
      'namespace-refused',
      'namespace-shift',
      'oversized',
      'oversized-headers',
      'oversized-references-15',
      'oversized-references-16',
      'refused',
      'search',
      'search-all',
      'search-fields',
      'select',
      'sent-found',
      'sent-search',
      'shared-list',
      'shared-refused',
      'source-cancelled',
      'source-duplicate',
      'source-endless',
      'source-full',
      'source-oversized-group',
      'source-repeated',
      'source-section',
      'source-short',
      'source-split',
      'source-understated',
      'source-wrong',
      'store-deleted',
      'store-flagged',
      'store-seen',
      'store-unflagged',
      'store-unseen',
      'unidentified',
    ]);
    writeFileSync(
      file('result.json'),
      JSON.stringify({ connected, closed, operations: [...operations] }),
    );
  });
});
