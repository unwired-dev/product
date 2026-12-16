/* oxlint-disable typescript/prefer-readonly-parameter-types -- Tests change the controlled server between steps. */
import * as Arr from 'effect/Array';
import * as Base64 from 'effect/encoding/Base64';
import * as Order from 'effect/Order';
import * as Struct from 'effect/Struct';

import type { NativeImapMailbox } from '../imap-inbox.ts';

import { createSyntheticRemoteContent } from './remote-content.ts';
import { createSyntheticAttachments } from './saved-attachments.ts';

// A controlled IMAP server behind one connection, with the encrypted cache native code keeps for
// it. Synchronization answers as the native engine does: without a checkpoint at the folder's
// UIDVALIDITY it lists the newest messages again; otherwise it reads the flags of the known
// messages that remain and the messages that arrived since the checkpoint.

interface ServerMessage {
  uid: number;
  flags: string[];
  received: number;
  sender: string;
  address: string;
  subject: string;
  // Its envelope's date, where it names one.
  sent?: number;
  // The addresses in its To, Cc and Bcc.
  recipients: readonly string[];
  // Its Message-ID, In-Reply-To and References in header order.
  messageId?: string;
  inReplyTo?: string;
  references?: readonly string[];
  raw: string;
}
interface ServerFolder {
  name: string;
  roles: string[];
  // False for a container that holds other folders but no messages (\Noselect).
  selectable: boolean;
  uidValidity: number;
  uidNext: number;
  messages: ServerMessage[];
}

const newestUid = Order.flip(
  Order.mapInput(Order.Number, ({ uid }: Readonly<ServerMessage>) => uid),
);

// The top-level fields used by the synthetic FETCH responses, unfolded.
const mimeHeaders = (raw: string) =>
  (raw.split(/\r\n\r\n/u)[0] ?? '')
    .replaceAll(/\r\n[ \t]+/gu, ' ')
    .split('\r\n')
    .flatMap((line) => {
      const match =
        /^(?<name>content-(?:type|disposition)|list-id|message-id|in-reply-to|references):\s*(?<value>.*)$/iu.exec(
          line,
        );
      return match?.groups === undefined
        ? []
        : [{ name: match.groups.name ?? '', value: match.groups.value ?? '' }];
    });

// What a FETCH of the message's envelope, flags, date, size, Content-Type and List-Id fields
// reports.
const envelope = ({ raw, ...message }: Readonly<ServerMessage>) => {
  const headers = mimeHeaders(raw);
  const fields = (field: string) =>
    headers
      .filter(({ name }) => name.toLowerCase() === field)
      .map(({ value }) => value);
  const ids = (field: string) => fields(field)[0]?.match(/<[^<>\s]+>/gu) ?? [];
  const [messageId] = ids('message-id');
  const [inReplyTo] = ids('in-reply-to');
  const references = ids('references');
  const contentTypes = fields('content-type');
  return {
    ...(messageId === undefined ? {} : { messageId }),
    ...(inReplyTo === undefined ? {} : { inReplyTo }),
    ...(references.length === 0 ? {} : { references }),
    ...message,
    size: raw.length,
    ...(contentTypes.length === 0 ? {} : { contentTypes }),
    listIds: fields('list-id'),
  };
};

const rejection = (code: string) =>
  Promise.reject(Object.assign(new Error(`Synthetic ${code}`), { code }));

// The newest `limit` messages of [above, below) a history read reports, the cursor below them and
// which of the `known` UIDs remain.
const historyPageOf = (
  folder: Readonly<ServerFolder>,
  request: Readonly<{
    above: number;
    below?: number;
    limit: number;
    known: readonly number[];
  }>,
) => {
  const below = request.below ?? folder.uidNext;
  const range = Arr.sort(
    folder.messages.filter(({ uid }) => uid >= request.above && uid < below),
    newestUid,
  );
  const page = range.slice(0, request.limit);
  const known = new Set(request.known);
  return {
    uidValidity: folder.uidValidity,
    uidNext: folder.uidNext,
    total: folder.messages.length,
    messages: page.map(envelope),
    below:
      range.length > request.limit
        ? (page.at(-1)?.uid ?? request.above)
        : Math.min(below, request.above),
    present: folder.messages
      .filter(({ uid }) => known.has(uid))
      .map(({ uid }) => uid),
  };
};

// A plain-text message with the headers its envelope reports.
export const syntheticRaw = (subject: string, body: string) =>
  [
    'From: Synthetic Sender <sender@example.invalid>',
    'To: alex@example.invalid',
    `Subject: ${subject}`,
    'MIME-Version: 1.0',
    'Content-Type: text/plain; charset=utf-8',
    'Content-Transfer-Encoding: quoted-printable',
    '',
    body,
  ].join('\r\n');

// Text segments as sent, with each asset named in place of its bytes.
const rawOf = (
  segments: Parameters<NativeImapMailbox['imapSend']>[0]['segments'],
) =>
  segments
    .map((segment) =>
      'text' in segment ? segment.text : `[asset ${segment.asset.id}]`,
    )
    .join('');
const subjectOf = (raw: string) =>
  /^Subject: (?<subject>.*)$/mu.exec(raw)?.groups?.subject ?? '';

// The messages, by ascending UID, an envelope read names.
const envelopeRead = <A extends Readonly<{ uid: number }>>(
  listed: readonly A[],
  request: Parameters<NativeImapMailbox['imapEnvelopes']>[1],
) => {
  if ('uids' in request) {
    const wanted = new Set(request.uids);
    return listed.filter(({ uid }) => wanted.has(uid));
  }
  if ('from' in request) {
    if (listed.length === 0) {
      return [];
    }
    // `listed` is ascending by UID; binary search for the first UID >= `request.from`.
    // `UID n:*` always names the newest message, even one below n.
    let low = 0;
    let high = listed.length;
    while (low < high) {
      const mid = Math.floor((low + high) / 2);
      if ((listed[mid]?.uid ?? 0) < request.from) {
        low = mid + 1;
      } else {
        high = mid;
      }
    }
    const start = Math.min(low, listed.length - 1);
    return listed.slice(start);
  }
  return listed.slice(
    Math.max(0, request.total - request.newest),
    request.total,
  );
};

export function createSyntheticImap({
  address = 'alex@example.invalid',
}: Readonly<{ address?: string }> = {}) {
  const folders = new Map<string, ServerFolder>([
    [
      'INBOX',
      {
        name: 'INBOX',
        roles: ['inbox'],
        selectable: true,
        uidValidity: 7,
        uidNext: 1,
        messages: [],
      },
    ],
  ]);
  const server = {
    // The code every server read rejects with, such as `gmail-unavailable` for a refused
    // password or `offline`.
    failure: undefined as string | undefined,
    reads: [] as string[],
    // What the server advertises: MOVE or UIDPLUS, and IDLE.
    capabilities: { moves: true, idle: true },
    // UIDPLUS without MOVE: COPY returns COPYUID before the source's deletion.
    copyOnly: false,
    // Applies the next change, then loses its reply as a dropped connection would.
    loseReply: false,
    // Changes the server applied, in order.
    changes: [] as string[],
    // Sessions opened and not yet closed.
    sessions: new Set<string>(),
    // The code history reads alone reject with, as a server failing mid-backfill would.
    historyFailure: undefined as string | undefined,
  };
  let sessionCount = 0;
  // The folder each open session last selected or examined.
  const examining = new Map<string, ServerFolder>();
  // The connection's SMTP server: what it accepted, and the code its next submission rejects
  // with, such as `smtp-refused`, `smtp-rejected`, `offline` or `delivery-unknown`. `lost`
  // accepts the next submission and loses its reply, as a dropped connection would; `stopped`
  // accepts it and never answers, as when the app stops meanwhile.
  const smtp = {
    accepted: [] as Array<{ raw: string; recipients: readonly string[] }>,
    failure: undefined as string | undefined,
    lost: false,
    stopped: false,
  };
  // IDLE waits in progress by session; `notify` ends them with the events the server sent.
  const idles = new Map<
    string,
    Readonly<{
      end: (events: readonly string[]) => void;
      close: () => void;
    }>
  >();
  const cache = {
    revision: 0,
    generation: 'generation-1',
    owner: undefined as string | undefined,
    document: null as string | null,
    availability: undefined as 'retry' | undefined,
    commits: 0,
  };
  // History segments saved beside the document, by name.
  const segments = new Map<string, string>();
  const bodies = new Map<string, string>();
  // Each saved body's eviction tier: opened, prefetched, or an exclusion marker.
  const tiers = new Map<string, string>();
  // Downloaded Attachments native code saved for the connection.
  const files = createSyntheticAttachments(
    (owner) => owner.generation === cache.generation,
  );

  const folder = (name: string) => {
    const found = folders.get(name);
    if (found === undefined) {
      throw new Error(`No synthetic folder ${name}`);
    }
    return found;
  };
  const reach = () =>
    server.failure === undefined ? undefined : rejection(server.failure);
  const historyRefusal = () =>
    reach() ??
    (server.historyFailure === undefined
      ? undefined
      : rejection(server.historyFailure));
  // A command on a session that is not open is refused, as native code refuses a closed handle.
  const inSession = (session: string) =>
    server.sessions.has(session) ? reach() : rejection('mailbox-invalidated');
  // The folder a message read names at its UIDVALIDITY, or the server's rejection.
  const examined = (
    request: Readonly<{ folder: string; uidValidity: number }>,
  ) => {
    const failed = reach();
    if (failed !== undefined) {
      return failed;
    }
    const current = folder(request.folder);
    return current.uidValidity === request.uidValidity
      ? current
      : rejection('imap-changed');
  };

  // Applies or loses a change's reply, as the connection would.
  const answer = (reply: unknown) => {
    if (server.loseReply) {
      server.loseReply = false;
      return rejection('imap-interrupted');
    }
    return Promise.resolve(reply);
  };
  const selected = (session: string) => {
    const current = examining.get(session);
    if (current === undefined) {
      throw new Error('Command before SELECT or EXAMINE');
    }
    return current;
  };
  // MOVE or COPY of one message, with the new UID the server reports.
  const transfer = (
    request: Readonly<{ session: string; uid: number; destination: string }>,
    move: boolean,
  ) => {
    const failed = inSession(request.session);
    if (failed !== undefined) {
      return failed;
    }
    if (!server.capabilities.moves || (move && server.copyOnly)) {
      return rejection('imap-unsupported');
    }
    const source = selected(request.session);
    const destination = folders.get(request.destination);
    if (destination === undefined) {
      return rejection('imap-rejected');
    }
    const message = source.messages.find(({ uid }) => uid === request.uid);
    if (message === undefined) {
      return Promise.resolve({});
    }
    if (move) {
      source.messages = source.messages.filter((item) => item !== message);
    }
    const uid = destination.uidNext;
    destination.uidNext += 1;
    destination.messages.push({ ...message, uid });
    server.changes.push(
      `${move ? 'move' : 'copy'} ${source.name} ${request.uid} ${destination.name}`,
    );
    return answer({ uidValidity: destination.uidValidity, uid });
  };

  // A controlled image server for the connection's Remote Message Content.
  const remote = createSyntheticRemoteContent(
    (owner) =>
      owner.address === address && owner.generation === cache.generation,
    () => address,
  );
  const openedCache = () =>
    Promise.resolve({
      revision: cache.revision,
      address,
      generation: cache.generation,
      ...(cache.owner === undefined ? {} : { owner: cache.owner }),
      document: cache.document,
      ...(cache.availability === undefined
        ? {}
        : { availability: cache.availability }),
    });
  const native: NativeImapMailbox = {
    ...remote.native,
    imapSend: (message) => {
      const { failure } = smtp;
      smtp.failure = undefined;
      if (failure !== undefined) {
        return rejection(failure);
      }
      smtp.accepted.push({
        raw: rawOf(message.segments),
        recipients: message.recipients,
      });
      if (smtp.lost) {
        smtp.lost = false;
        return rejection('delivery-unknown');
      }
      if (smtp.stopped) {
        // oxlint-disable-next-line promise/avoid-new -- A submission that never answers.
        return new Promise<never>(() => {
          // Never settles.
        });
      }
      return Promise.resolve({ accepted: true });
    },
    imapAppend: (_mailbox, request) => {
      server.reads.push(`append ${request.folder}`);
      const failed = inSession(request.session);
      if (failed !== undefined) {
        return failed;
      }
      const sent = folders.get(request.folder);
      if (sent === undefined) {
        return rejection('imap-missing');
      }
      const raw = rawOf(request.segments);
      sent.messages.push({
        uid: sent.uidNext,
        flags: [String.raw`\Seen`],
        received: Date.UTC(2026, 9, 1, 9, sent.uidNext),
        sender: 'Alex',
        address,
        subject: subjectOf(raw),
        recipients: [],
        raw,
      });
      sent.uidNext += 1;
      server.changes.push(`append ${request.folder}`);
      return answer({});
    },
    imapOpen: () => {
      server.reads.push('login');
      const failed = reach();
      if (failed !== undefined) {
        return failed;
      }
      sessionCount += 1;
      const session = `session-${sessionCount}`;
      server.sessions.add(session);
      return Promise.resolve({ session });
    },
    imapCapabilities: (_mailbox, { session }) =>
      inSession(session) ??
      Promise.resolve({
        capabilities: [
          'IMAP4rev1',
          ...(server.capabilities.moves
            ? [...(server.copyOnly ? [] : ['MOVE']), 'UIDPLUS']
            : []),
          ...(server.capabilities.idle ? ['IDLE'] : []),
        ],
      }),
    imapListFolders: (_mailbox, { session }) => {
      server.reads.push('folders');
      return (
        inSession(session) ??
        Promise.resolve({
          folders: [...folders.values()].map(({ name, roles, selectable }) => ({
            name,
            // The special-use attributes the roles come from, as LIST reports them.
            attributes: [
              ...roles.map(
                (role) => `\\${role.charAt(0).toUpperCase()}${role.slice(1)}`,
              ),
              ...(selectable ? [] : [String.raw`\Noselect`]),
            ],
            delimiter: '/',
          })),
        })
      );
    },
    imapClose: (_mailbox, { session }) => {
      server.sessions.delete(session);
      idles.get(session)?.close();
      idles.delete(session);
      examining.delete(session);
      return Promise.resolve({});
    },
    imapExamine: (_mailbox, { session, folder: name }) => {
      server.reads.push(`examine ${name}`);
      // A refused EXAMINE reaches the maintained bridge as unavailable.
      const current = folders.get(name);
      if (!current?.selectable) {
        return inSession(session) ?? rejection('unavailable');
      }
      examining.set(session, current);
      return (
        inSession(session) ??
        Promise.resolve({
          uidValidity: current.uidValidity,
          uidNext: current.uidNext,
          messages: current.messages.length,
        })
      );
    },
    imapEnvelopes: (_mailbox, request) => {
      const current = examining.get(request.session);
      if (current === undefined) {
        throw new Error('Envelopes read before EXAMINE');
      }
      // `current.messages` is already maintained in ascending UID order.
      const read = envelopeRead(current.messages, request);
      return (
        inSession(request.session) ??
        Promise.resolve({ messages: read.map(envelope) })
      );
    },
    imapSelect: (_mailbox, { session, folder: name }) => {
      const failed = inSession(session);
      if (failed !== undefined) {
        return failed;
      }
      const current = folders.get(name);
      if (!current?.selectable) {
        return rejection('imap-missing');
      }
      examining.set(session, current);
      return Promise.resolve({ uidValidity: current.uidValidity });
    },
    imapFlags: (_mailbox, { session, uids }) =>
      inSession(session) ??
      Promise.resolve({
        flags: selected(session)
          .messages.filter(({ uid }) => uids.includes(uid))
          .map(({ uid, flags }) => ({ uid, flags })),
      }),
    imapStore: (_mailbox, { session, uid, flag, set }) => {
      const failed = inSession(session);
      if (failed !== undefined) {
        return failed;
      }
      const current = selected(session);
      const message = current.messages.find((item) => item.uid === uid);
      if (message === undefined) {
        return Promise.resolve({});
      }
      const name = {
        seen: String.raw`\Seen`,
        flagged: String.raw`\Flagged`,
        deleted: String.raw`\Deleted`,
      }[flag];
      message.flags = [
        ...message.flags.filter((each) => each !== name),
        ...(set ? [name] : []),
      ];
      const named = { seen: ['unread', 'read'], flagged: ['unflag', 'flag'] };
      if (flag !== 'deleted') {
        server.changes.push(
          `${named[flag][set ? 1 : 0]} ${current.name} ${uid}`,
        );
      }
      return answer({});
    },
    imapMove: (_mailbox, request) => transfer(request, true),
    imapCopy: (_mailbox, request) => transfer(request, false),
    imapExpunge: (_mailbox, { session, uid }) => {
      const failed = inSession(session);
      if (failed !== undefined) {
        return failed;
      }
      if (!server.capabilities.moves) {
        return rejection('imap-unsupported');
      }
      const current = selected(session);
      const deleted = current.messages.find(
        (item) => item.uid === uid && item.flags.includes(String.raw`\Deleted`),
      );
      if (deleted !== undefined) {
        current.messages = current.messages.filter((item) => item !== deleted);
        server.changes.push(`delete ${current.name} ${uid}`);
      }
      return answer({});
    },
    imapSearch: (_mailbox, request) => {
      const { session, folder: name, newest } = request;
      server.reads.push(`search ${name}`);
      const current = folders.get(name);
      if (current === undefined) {
        return inSession(session) ?? rejection('imap-missing');
      }
      examining.set(session, current);
      // A text matches the subject or the message case-insensitively, a field the sender or the
      // day received, as UTC, and a Message-ID its header.
      const matching =
        request.messageId === undefined
          ? ({ subject, raw, ...message }: ServerMessage) => {
              const text = request.query.toLowerCase();
              const day = new Date(message.received).toISOString().slice(0, 10);
              return (
                (subject.toLowerCase().includes(text) ||
                  raw.toLowerCase().includes(text)) &&
                (request.fields ?? []).every(({ field, value }) => {
                  if (field === 'from') {
                    return `${message.sender} ${message.address}`
                      .toLowerCase()
                      .includes(value.toLowerCase());
                  }
                  return field === 'since' ? day >= value : day < value;
                })
              );
            }
          : ({ raw }: ServerMessage) =>
              `\r\n${raw.split('\r\n\r\n')[0] ?? ''}\r\n`.includes(
                `\r\nMessage-ID: <${request.messageId}>\r\n`,
              );
      const matches = Arr.sort(current.messages.filter(matching), newestUid);
      return (
        inSession(session) ??
        Promise.resolve({
          uidValidity: current.uidValidity,
          uids: matches.slice(0, newest).map(({ uid }) => uid),
          total: matches.length,
        })
      );
    },
    imapIdle: (_mailbox, request) => {
      server.reads.push(`idle ${request.folder}`);
      return (
        inSession(request.session) ??
        // oxlint-disable-next-line promise/avoid-new -- The controlled server holds the wait until the test notifies it or the session closes.
        new Promise((resolve, reject) => {
          idles.set(request.session, {
            end: (events) => {
              resolve({ events });
            },
            close: () => {
              reject(
                Object.assign(new Error('Synthetic mailbox-invalidated'), {
                  code: 'mailbox-invalidated',
                }),
              );
            },
          });
        })
      );
    },
    // The newest messages of the requested UID range, as native code's bounded UID searches find
    // them, and the known UIDs still present.
    imapHistory: (_mailbox, request) => {
      server.reads.push(`history ${request.folder} ${request.below ?? 'next'}`);
      const current = folders.get(request.folder);
      return (
        historyRefusal() ??
        (current === undefined
          ? rejection('imap-missing')
          : Promise.resolve(historyPageOf(current, request)))
      );
    },

    imapMessage: (_mailbox, request) => {
      server.reads.push(`message ${request.folder} ${request.uid}`);
      const current = examined(request);
      if (current instanceof Promise) {
        return current;
      }
      const message = current.messages.find(({ uid }) => uid === request.uid);
      return message === undefined
        ? rejection('imap-missing')
        : Promise.resolve({
            data: Base64.encode(new TextEncoder().encode(message.raw)),
          });
    },
    imapHeaders: (_mailbox, request) => {
      server.reads.push(`headers ${request.folder} ${request.uids.join(',')}`);
      const current = examined(request);
      if (current instanceof Promise) {
        return current;
      }
      const wanted = new Set(request.uids);
      return Promise.resolve({
        messages: current.messages
          .filter(({ uid }) => wanted.has(uid))
          .map(({ uid, raw }) => ({
            uid,
            headers: mimeHeaders(raw).filter(({ name }) =>
              name.toLowerCase().startsWith('content-'),
            ),
          })),
      });
    },
    openMailbox: () => openedCache(),
    openCachedMailbox: () => openedCache(),
    // Writes history segments before the document, then removes those `keep` leaves out.
    // oxlint-disable-next-line eslint/max-params -- The history write rides on the native commit.
    commitMailbox: (mailbox, expectedRevision, document, history) => {
      if (mailbox.generation !== cache.generation) {
        return rejection('mailbox-invalidated');
      }
      if (expectedRevision !== cache.revision) {
        return rejection('conflict');
      }
      for (const [name, segment] of Object.entries(history?.segments ?? {})) {
        segments.set(name, segment);
      }
      cache.revision += 1;
      cache.commits += 1;
      cache.document = document;
      if (history !== undefined) {
        const kept = new Set(history.keep);
        for (const name of segments.keys()) {
          if (!kept.has(name)) {
            segments.delete(name);
          }
        }
      }
      return Promise.resolve({
        revision: cache.revision,
        address,
        generation: cache.generation,
      });
    },
    openMailboxSegment: (_mailbox, name) =>
      Promise.resolve({ document: segments.get(name) ?? null }),
    openMessageBody: (_mailbox, id) =>
      Promise.resolve({ document: bodies.get(id) ?? null }),
    commitMessageBody: (_mailbox, id, admission) => {
      if (
        admission.expectedRevision !== undefined &&
        admission.expectedRevision !== cache.revision
      ) {
        return rejection('conflict');
      }
      bodies.set(id, admission.document);
      tiers.set(id, admission.tier);
      return Promise.resolve({ admitted: true });
    },
    readMessageBodies: (_mailbox, ids) =>
      Promise.resolve({ documents: ids.map((id) => bodies.get(id) ?? null) }),
    listMessageBodies: (_mailbox, ids) =>
      Promise.resolve({
        stored: ids.filter((id) => bodies.has(id)),
        excluded: ids.filter(
          (id) => bodies.has(id) && tiers.get(id) === 'excluded',
        ),
      }),
    ...files.native,
    // Removes every body not named, only at the cache revision the caller read.
    retainMessageBodies: (mailbox, ids) => {
      if (mailbox.revision !== cache.revision) {
        return rejection('conflict');
      }
      const kept = new Set(ids);
      for (const id of bodies.keys()) {
        if (!kept.has(id)) {
          bodies.delete(id);
        }
      }
      return Promise.resolve(null);
    },
  };

  return {
    native,
    server,
    smtp,
    cache,
    segments,
    bodies,
    tiers,
    files,
    ...remote.controls,
    // Ends every IDLE wait with the events the server sent: new mail by default, none as the wait's
    // bound would.
    notify: (events: readonly string[] = ['exists']) => {
      const waiting = [...idles.values()];
      idles.clear();
      for (const { end } of waiting) {
        end(events);
      }
    },
    idling: () => idles.size,
    // Delivers a message to a folder, as an SMTP injection would.
    deliver: (
      name: string,
      message: Readonly<{
        subject: string;
        body?: string;
        raw?: string;
        received?: number;
        sent?: number;
        flags?: string[];
        sender?: string;
        address?: string;
        recipients?: readonly string[];
        messageId?: string;
        inReplyTo?: string;
        references?: readonly string[];
      }>,
    ) => {
      const current = folder(name);
      const uid = current.uidNext;
      current.uidNext += 1;
      current.messages.push({
        uid,
        flags: message.flags ?? [],
        // Older than any recent working set, so only mail a test dates is prefetched.
        received: message.received ?? Date.UTC(2020, 0, 1, 9, uid),
        ...(message.sent === undefined ? {} : { sent: message.sent }),
        sender: message.sender ?? 'Synthetic Sender',
        address: message.address ?? 'sender@example.invalid',
        subject: message.subject,
        recipients: message.recipients ?? [],
        ...Struct.pick(message, ['messageId', 'inReplyTo', 'references']),
        raw: message.raw ?? syntheticRaw(message.subject, message.body ?? ''),
      });
      return uid;
    },
    addFolder: (name: string, roles: string[] = [], selectable = true) => {
      folders.set(name, {
        name,
        roles,
        selectable,
        uidValidity: 3,
        uidNext: 1,
        messages: [],
      });
    },
    // Deletes a folder, as another client removing or renaming it would.
    removeFolder: (name: string, keepContainer = false) => {
      if (keepContainer) {
        folder(name).selectable = false;
      } else {
        folders.delete(name);
      }
    },
    setFlags: (name: string, uid: number, flags: string[]) => {
      const message = folder(name).messages.find((item) => item.uid === uid);
      if (message !== undefined) {
        message.flags = flags;
      }
    },
    expunge: (name: string, uid: number) => {
      const current = folder(name);
      current.messages = current.messages.filter((item) => item.uid !== uid);
    },
    // The server recreated the folder: every UID from before is gone.
    renumber: (name: string) => {
      const current = folder(name);
      current.uidValidity += 1;
      current.messages = current.messages.map((message, index) => ({
        ...message,
        uid: current.uidNext + index,
      }));
      current.uidNext += current.messages.length;
    },
  };
}
