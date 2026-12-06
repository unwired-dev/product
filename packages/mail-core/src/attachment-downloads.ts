import * as Effect from 'effect/Effect';
import * as Predicate from 'effect/Predicate';
import * as Schema from 'effect/Schema';

import type { ReadProgress, SyncFailure } from './mailbox-read.ts';
import type { BodyDocument } from './message-body.ts';

import { rejectionCode, runLogged } from './diagnostics.ts';
import { malformed, rejected } from './mailbox-read.ts';
import { attachmentLimit, partBytes } from './message-body.ts';

// A received attachment's availability on this device. 'oversized' attachments are listed but
// never downloaded; 'damaged' means the provider's bytes were incomplete or did not decode.
export type AttachmentState =
  | {
      readonly kind: 'available' | 'oversized' | 'downloading' | 'downloaded';
    }
  | {
      readonly kind: 'unavailable';
      readonly reason:
        | 'download'
        | 'authentication'
        | 'missing'
        | 'locked'
        | 'failed'
        | 'damaged';
    };

export type ReceivedAttachment = Readonly<{
  locator: string;
  name: string;
  mimeType: string;
  size: number;
  state: AttachmentState;
}>;

export type AttachmentFailure = Extract<
  AttachmentState,
  { kind: 'unavailable' }
>['reason'];

type Descriptor = NonNullable<BodyDocument['attachments']>[number];
type Scope = Readonly<{ address: string; generation: string }>;

// The native module's Downloaded Attachment operations for one Mailbox Connection.
export interface NativeAttachments {
  // Writes a verified Downloaded Attachment's base64url bytes into the connection's private
  // temporary storage, which native code clears with the connection. Resolves `{ file }`, an opaque
  // name; the data never leaves this device.
  readonly saveAttachment: (
    mailbox: Readonly<{ address: string; generation: string }>,
    attachment: Readonly<{ name: string; data: string; size: number }>,
  ) => Promise<unknown>;
  // Deletes a saved attachment; deleting is allowed after the mailbox's generation changed.
  readonly discardAttachment: (
    mailbox: Readonly<{ address: string; generation: string }>,
    file: string,
  ) => Promise<unknown>;
  // Shows the system Attachment Preview, the system share sheet, or the Save to Files picker on
  // iPhone and iPad and the save panel on the Mac, for a saved attachment. Saving resolves once
  // the person saved a copy, with its name, folder and link, once they cancelled, with
  // `{ cancelled: true }`, or, on the Mac, once writing to the chosen folder failed, with
  // `{ failed: folder }`. On the Mac a copy saved in Downloads also carries `downloads: true`, and
  // saving straight to Downloads resolves `{ exists: folder }` when it refuses a name already there.
  // A `request` repeated after a renewed generation refused it presents from its first window.
  // oxlint-disable-next-line eslint/max-params -- A repeated presentation's name rides on the native call.
  readonly presentAttachment: (
    mailbox: Readonly<{ address: string; generation: string }>,
    file: string,
    action: AttachmentAction,
    request: string,
  ) => Promise<unknown>;
}

export type AttachmentAction = 'open' | 'share' | 'save' | DownloadsSave;
// On the Mac, a copy straight to Downloads: refusing a name already there, keeping both under a
// free name, or replacing the file.
export type DownloadsSave =
  | 'downloads'
  | 'downloadsKeepBoth'
  | 'downloadsReplace';

// A copy the person saved: its actual name, its folder as Files or Finder names it, and the link
// that shows it in Files, or on the Mac its file URL, which Finder reveals, and whether it is in
// Downloads.
const savedCopy = Schema.Struct({
  name: Schema.NonEmptyString,
  folder: Schema.NonEmptyString,
  show: Schema.String.check(
    Schema.isPattern(/^(?:shareddocuments|file):\/\//u),
  ),
  downloads: Schema.optional(Schema.Literal(true)),
});
const decodeSaveReply = Schema.decodeUnknownEffect(
  Schema.Union([
    savedCopy,
    Schema.Struct({ cancelled: Schema.Literal(true) }),
    Schema.Struct({ failed: Schema.NonEmptyString }),
    Schema.Struct({ exists: Schema.NonEmptyString }),
  ]),
);
export type SavedCopy = typeof savedCopy.Type;

const attachmentStates = {
  available: { kind: 'available' },
  oversized: { kind: 'oversized' },
  downloading: { kind: 'downloading' },
  downloaded: { kind: 'downloaded' },
} as const satisfies Record<string, AttachmentState>;

const decodeSavedAttachment = Schema.decodeUnknownEffect(
  Schema.Struct({
    file: Schema.String.check(Schema.isPattern(/^[\dA-Fa-f-]{36}$/u)),
  }),
);

// The provider sent bytes that do not decode to the attachment's declared size.
export class AttachmentDamaged extends Schema.TaggedError<
  AttachmentDamaged,
  { readonly brand: unique symbol }
>()('AttachmentDamaged', {}) {}

export const sameAttachment = (left: Descriptor, right: Descriptor) =>
  left.locator === right.locator &&
  left.name === right.name &&
  left.mimeType === right.mimeType &&
  left.size === right.size;

// Folder-derived message IDs can contain any delimiter, so prefix them with their length.
const attachmentKey = (id: string, locator: string) =>
  `${id.length}:${id}${locator}`;

// How often a presentation rejected for a renewed generation looks for the Inbox to open it.
const renewalPoll = 250;
// Names each presentation for native code, which keeps a refused one's window by name.
let presentations = 0;

// Hears a download's bytes received so far of its listed size.
export type DownloadProgress = (received: number, size: number) => void;

// Hears a read's bytes as a download's, at most its listed size; an empty file has no progress.
const sizedProgress = (
  progress: DownloadProgress | undefined,
  size: number,
): ReadProgress | undefined =>
  progress === undefined || size === 0
    ? undefined
    : (received) => {
        progress(Math.min(received, size), size);
      };

// Each opened message's attachment downloads by message and locator, for one mailbox's Inbox. A saved
// file belongs to the mailbox scope it was saved in; the Inbox discards it when its message
// leaves memory. `fetch` reads the listed attachment's base64url bytes again from the provider,
// and `failed` says what the row shows for a failed fetch or save: a reason, or 'stale' to offer
// Download again.
export function createAttachmentDownloads<S extends Scope, E>(
  native: NativeAttachments,
  {
    scope,
    owner,
    readable,
    listed,
    fetch,
    failed,
    notify,
  }: Readonly<{
    // The open mailbox generation, and a value that changes when the open Inbox closes.
    scope: () => S | undefined;
    owner: () => number;
    readable: (id: string) => boolean;
    listed: (id: string) => readonly Descriptor[] | undefined;
    // `progress` hears the attachment's bytes received so far.
    // oxlint-disable-next-line eslint/max-params -- The progress handler rides on the provider read.
    fetch: (
      scope: S,
      id: string,
      attachment: Descriptor,
      progress: ReadProgress | undefined,
    ) => Effect.Effect<
      Readonly<{ data: string; size?: number | undefined }>,
      E
    >;
    failed: (
      // oxlint-disable-next-line typescript/prefer-readonly-parameter-types -- Failures are tagged values.
      failure: Exclude<E, AttachmentDamaged> | SyncFailure,
      reading: number,
      id: string,
    ) => Effect.Effect<AttachmentFailure | 'stale'>;
    notify: () => void;
  }>,
) {
  type Download = Readonly<{
    state: AttachmentState;
    saved?: Readonly<{ scope: S; file: string }>;
    abort?: AbortController;
    // The running download, which a second request for the same attachment awaits.
    operation?: Promise<void>;
  }>;
  const downloads = new Map<string, Download>();
  const views = new Map<string, readonly ReceivedAttachment[]>();
  // Saved files a Draft is still copying, by file, and the discards that wait for those copies.
  const holds = new Map<string, number>();
  const waiting = new Map<string, Readonly<{ scope: S; file: string }>>();
  // Previews and share sheets the system has not shown yet, by saved file.
  const presenting = new Map<string, Promise<void>>();
  // Saved files with a presentation waiting for a renewed generation, which native code repeats
  // from the window it was asked in; another request for one meanwhile is not presented.
  const renewing = new Set<string>();
  // Whether the Inbox's latest attempt to open its cache failed for a reason other than a pending
  // restore; a presentation waiting for a renewed generation gives up meanwhile.
  let unopened = false;
  const discardSaved = (
    saved: Readonly<{ scope: S; file: string }> | undefined,
  ) => {
    if (saved !== undefined && holds.has(saved.file)) {
      waiting.set(saved.file, saved);
    } else if (saved !== undefined) {
      void runLogged(
        Effect.tryPromise({
          try: () => native.discardAttachment(saved.scope, saved.file),
          catch: (cause) => rejected(cause, 'failed'),
        }).pipe(
          Effect.catchTag('SyncFailure', ({ diagnostic }) =>
            Effect.logError('Attachment was not discarded:', diagnostic),
          ),
        ),
      );
    }
  };
  const setDownload = (
    id: string,
    locator: string,
    // oxlint-disable-next-line typescript/prefer-readonly-parameter-types -- The controller is only kept to abort.
    next: Download | undefined,
  ) => {
    const key = attachmentKey(id, locator);
    if (next === undefined) {
      downloads.delete(key);
    } else {
      downloads.set(key, next);
    }
    views.delete(id);
    notify();
  };
  const drop = (key: string) => {
    const download = downloads.get(key);
    downloads.delete(key);
    download?.abort?.abort();
    discardSaved(download?.saved);
  };
  const descriptor = (id: string, locator: string) =>
    listed(id)?.find((attachment) => attachment.locator === locator);
  // Whether a saved file belongs to the open mailbox generation; one saved before it changed is
  // unreadable.
  const savedIn = (saved: Readonly<{ scope: S }>, opened: S) =>
    saved.scope.address === opened.address &&
    saved.scope.generation === opened.generation;

  // Downloads one listed attachment into private temporary storage, resolving once it settles; a
  // request while it runs returns the same Promise. Cancelling, closing the message or a change of
  // mailbox drops the result and deletes any file saved for it. `again` downloads it once more
  // even when a file is saved, as when the device removed that file. `progress` hears the bytes
  // received so far of a download this request starts.
  const download = (
    id: string,
    locator: string,
    {
      again = false,
      progress,
    }: Readonly<{
      again?: boolean;
      progress?: DownloadProgress | undefined;
    }> = {},
  ): Promise<void> => {
    const key = attachmentKey(id, locator);
    const opened = scope();
    const attachment = descriptor(id, locator);
    if (again && downloads.get(key)?.saved !== undefined) {
      drop(key);
    }
    const current = downloads.get(key);
    if (current?.state.kind === 'downloading') {
      return current.operation ?? Promise.resolve();
    }
    if (
      opened === undefined ||
      !readable(id) ||
      attachment === undefined ||
      attachment.size > attachmentLimit ||
      (current?.saved !== undefined && savedIn(current.saved, opened))
    ) {
      return Promise.resolve();
    }
    // A file saved before the mailbox generation changed is downloaded again.
    discardSaved(current?.saved);
    const reading = owner();
    const abort = new AbortController();
    const live = () =>
      owner() === reading && downloads.get(key)?.abort === abort;
    // Saving and recording the file cannot be interrupted, so a cancelled download still deletes it.
    const save = (data: string, size: number) =>
      Effect.tryPromise({
        try: () =>
          native.saveAttachment(opened, { name: attachment.name, data, size }),
        catch: (cause) => rejected(cause, 'failed'),
      }).pipe(
        Effect.flatMap(decodeSavedAttachment),
        Effect.mapError((failure) =>
          Schema.isSchemaError(failure)
            ? malformed(failure, 'failed')
            : failure,
        ),
        Effect.flatMap(({ file }) =>
          Effect.sync(() => {
            const saved = { scope: opened, file };
            if (live()) {
              setDownload(id, locator, {
                state: attachmentStates.downloaded,
                saved,
              });
            } else {
              discardSaved(saved);
            }
          }),
        ),
        Effect.uninterruptible,
      );
    const program = fetch(
      opened,
      id,
      attachment,
      sizedProgress(progress, attachment.size),
    ).pipe(
      // Only base64url data decoding to exactly its size is kept.
      Effect.flatMap(
        ({
          data,
          size,
        }): Effect.Effect<void, SyncFailure | AttachmentDamaged> =>
          size === undefined ||
          size > attachmentLimit ||
          partBytes(data, size) === undefined
            ? Effect.fail(new AttachmentDamaged())
            : save(data, size),
      ),
      Effect.asVoid,
      Effect.catchIf(
        (failure): failure is AttachmentDamaged =>
          failure instanceof AttachmentDamaged,
        () =>
          Effect.logError('Attachment download failed:', 'damaged').pipe(
            Effect.as('damaged' as const),
          ),
      ),
      // oxlint-disable-next-line promise/prefer-await-to-then, promise/prefer-await-to-callbacks -- Effect's typed error channel.
      Effect.catch((error) => failed(error, reading, id)),
      Effect.flatMap((failure) =>
        Effect.sync(() => {
          if (failure === undefined || !live()) {
            return;
          }
          setDownload(
            id,
            locator,
            failure === 'stale'
              ? undefined
              : { state: { kind: 'unavailable', reason: failure } },
          );
        }),
      ),
    );
    // The row cancels immediately; the Promise waits for any uninterruptible provider read or save.
    const cancelled = Effect.callback<unknown>((resume) => {
      if (abort.signal.aborted) {
        resume(Effect.void);
      }
      abort.signal.addEventListener('abort', () => {
        resume(Effect.void);
      });
    });
    // The program starts synchronously, so it is recorded first and published with its operation:
    // a result it reaches at once still applies, and a subscriber asking again awaits it.
    downloads.set(key, { state: attachmentStates.downloading, abort });
    const operation = runLogged(
      Effect.raceFirst(program, cancelled).pipe(Effect.asVoid),
    );
    if (live()) {
      setDownload(id, locator, {
        state: attachmentStates.downloading,
        abort,
        operation,
      });
    }
    return operation;
  };

  // Hands a Downloaded Attachment to the system, succeeding with the native reply, or undefined
  // when it was not presented. A file the device no longer has, or one saved for another mailbox,
  // is downloaded again. One saved before a foreground restore renewed the same mailbox's
  // generation is presented through the current generation, which native code checks. Native
  // code renews the generation before the Inbox opens it again, so a request rejected for that
  // waits for the Inbox to open the renewed generation and is presented once more, from the
  // window it was asked in.
  const present = (id: string, locator: string, action: AttachmentAction) => {
    const saved = downloads.get(attachmentKey(id, locator));
    const opened = scope();
    const file = saved?.saved;
    if (
      file === undefined ||
      opened === undefined ||
      !readable(id) ||
      renewing.has(file.file)
    ) {
      return Effect.void;
    }
    const reading = owner();
    presentations += 1;
    const request = String(presentations);
    const kept = () => downloads.get(attachmentKey(id, locator)) === saved;
    const stale = () =>
      Effect.sync(() => {
        if (kept()) {
          setDownload(id, locator, undefined);
          discardSaved(file);
        }
      });
    // The open mailbox once its generation is no longer `previous`, or undefined once this Inbox
    // closes or cannot open its cache, or its message no longer keeps the file.
    const renewed = Effect.fnUntraced(function* (previous: S) {
      for (;;) {
        yield* Effect.sleep(renewalPoll);
        const next = scope();
        if (owner() !== reading || next === undefined || !kept()) {
          return undefined;
        }
        if (next.generation !== previous.generation) {
          return next;
        }
        if (unopened) {
          return undefined;
        }
      }
    });
    // Whether this request waits for a renewed generation, which holds off other requests for the
    // file until it settles.
    let claimed = false;
    const attempt = (through: S): Effect.Effect<unknown> =>
      file.scope.address === through.address
        ? Effect.tryPromise({
            try: () =>
              native.presentAttachment(through, file.file, action, request),
            catch: (cause) => rejected(cause, 'failed'),
          }).pipe(
            // Only a file the device no longer has is downloaded again; a presenter that could
            // not show the file keeps it.
            Effect.catchTag('SyncFailure', ({ kind, cause, diagnostic }) =>
              kind === 'invalidated' && (claimed || !renewing.has(file.file))
                ? Effect.sync(() => {
                    claimed = true;
                    renewing.add(file.file);
                  }).pipe(
                    Effect.andThen(renewed(through)),
                    Effect.flatMap((next) =>
                      next === undefined ? Effect.undefined : attempt(next),
                    ),
                  )
                : Effect.logError(
                    'Attachment could not be presented:',
                    diagnostic,
                  ).pipe(
                    Effect.andThen(
                      rejectionCode(cause) === 'attachment-missing'
                        ? stale()
                        : Effect.void,
                    ),
                    Effect.as(undefined),
                  ),
            ),
          )
        : stale().pipe(Effect.as(undefined));
    return attempt(opened).pipe(
      Effect.ensuring(
        Effect.sync(() => {
          if (claimed) {
            renewing.delete(file.file);
          }
        }),
      ),
    );
  };

  // Saves a copy of a Downloaded Attachment, decoding the native reply; 'failed' when nothing was
  // saved for a reason the reply does not name.
  const saveCopy = (
    id: string,
    locator: string,
    action: Extract<AttachmentAction, 'save' | DownloadsSave>,
  ) =>
    present(id, locator, action).pipe(
      Effect.flatMap((reply) =>
        reply === undefined
          ? Effect.succeed('failed' as const)
          : decodeSaveReply(reply).pipe(
              Effect.map((copy) => {
                if ('cancelled' in copy) {
                  return 'cancelled' as const;
                }
                return 'failed' in copy ? { failedIn: copy.failed } : copy;
              }),
              Effect.tapError((failure) =>
                Effect.logError(
                  'Saved attachment reply was malformed:',
                  malformed(failure, 'failed').diagnostic,
                ),
              ),
              Effect.orElseSucceed(() => 'failed' as const),
            ),
      ),
    );

  return {
    // An opened message's received attachments with their availability, once its body is ready;
    // listing them never downloads their bytes.
    messageAttachments: (id: string) => {
      const attachments = listed(id);
      if (attachments === undefined) {
        return undefined;
      }
      const cached = views.get(id);
      if (cached !== undefined) {
        return cached;
      }
      const view = attachments.map((attachment): ReceivedAttachment => ({
        ...attachment,
        state:
          downloads.get(attachmentKey(id, attachment.locator))?.state ??
          (attachment.size > attachmentLimit
            ? attachmentStates.oversized
            : attachmentStates.available),
      }));
      views.set(id, view);
      return view;
    },
    downloadAttachment: download,
    cancelAttachment: (id: string, locator: string) => {
      const { state, abort } = downloads.get(attachmentKey(id, locator)) ?? {};
      if (state?.kind === 'downloading') {
        setDownload(id, locator, undefined);
        abort?.abort();
      }
    },
    // Opens the system Attachment Preview or share sheet for a Downloaded Attachment. Another Open
    // or Share before the system shows it waits for that one instead of stacking a second.
    presentAttachment: (
      id: string,
      locator: string,
      action: 'open' | 'share',
    ) => {
      const file = downloads.get(attachmentKey(id, locator))?.saved?.file;
      if (file === undefined) {
        return Promise.resolve();
      }
      const pending = presenting.get(file);
      if (pending !== undefined) {
        return pending;
      }
      const shown = (async () => {
        try {
          await runLogged(present(id, locator, action).pipe(Effect.asVoid));
        } finally {
          presenting.delete(file);
        }
      })();
      presenting.set(file, shown);
      return shown;
    },
    // Saves a copy of a Downloaded Attachment where the person chooses. Resolves the saved copy,
    // 'cancelled', the chosen folder when writing there failed, or 'failed' when nothing was saved
    // for another reason.
    saveAttachmentCopy: (id: string, locator: string) =>
      runLogged(
        saveCopy(id, locator, 'save').pipe(
          Effect.map((saved) =>
            Predicate.hasProperty(saved, 'exists')
              ? ('failed' as const)
              : saved,
          ),
        ),
      ),
    // On the Mac, saves a copy straight to Downloads. Resolves as saveAttachmentCopy does, or
    // `{ exists: folder }` when `to` refuses a name already there.
    saveAttachmentToDownloads: (
      id: string,
      locator: string,
      to: DownloadsSave,
    ) =>
      runLogged(
        saveCopy(id, locator, to).pipe(
          Effect.map((saved) =>
            saved === 'cancelled' ? ('failed' as const) : saved,
          ),
        ),
      ),
    // A Downloaded Attachment saved for the open mailbox generation, which a Draft can copy; native
    // code reads it only while that generation is current. The file stays on the device, even
    // after its message's last reader closes, until `release` is called once the copy settled.
    holdAttachmentFile: (id: string, locator: string) => {
      const saved = downloads.get(attachmentKey(id, locator))?.saved;
      const attachment = descriptor(id, locator);
      const opened = scope();
      if (
        saved === undefined ||
        attachment === undefined ||
        opened === undefined ||
        !readable(id) ||
        !savedIn(saved, opened)
      ) {
        return undefined;
      }
      const { file } = saved;
      holds.set(file, (holds.get(file) ?? 0) + 1);
      let held = true;
      return {
        name: attachment.name,
        type: attachment.mimeType,
        address: opened.address,
        generation: opened.generation,
        file,
        release: () => {
          if (!held) {
            return;
          }
          held = false;
          const count = (holds.get(file) ?? 1) - 1;
          if (count > 0) {
            holds.set(file, count);
            return;
          }
          holds.delete(file);
          const discarded = waiting.get(file);
          waiting.delete(file);
          discardSaved(discarded);
        },
      };
    },
    // The Inbox opened its cache, or could not: while it cannot, a presentation waiting for a
    // renewed generation fails and keeps its file for another try.
    cacheOpened: (unreadable: boolean) => {
      unopened = unreadable;
    },
    // Drops the downloads of one message, or of every message, deleting their saved files. With
    // a reason, their rows say why they cannot be downloaded again.
    discard: (id?: string, reason?: AttachmentFailure) => {
      const prefix = id === undefined ? undefined : attachmentKey(id, '');
      for (const key of downloads.keys()) {
        if (prefix === undefined || key.startsWith(prefix)) {
          drop(key);
        }
      }
      if (id === undefined) {
        views.clear();
        return;
      }
      if (reason !== undefined) {
        const state = { kind: 'unavailable', reason } as const;
        for (const { locator } of listed(id) ?? []) {
          downloads.set(attachmentKey(id, locator), { state });
        }
      }
      views.delete(id);
    },
    // A refreshed body keeps a download only while its attachment's descriptor is unchanged; a
    // changed or removed attachment at the same position loses its saved file.
    discardChanged: (id: string, next: BodyDocument) => {
      const previous = listed(id) ?? [];
      const kept = new Set(
        (next.attachments ?? [])
          .filter((attachment) =>
            previous.some((before) => sameAttachment(before, attachment)),
          )
          .map(({ locator }) => locator),
      );
      const prefix = attachmentKey(id, '');
      for (const key of downloads.keys()) {
        if (key.startsWith(prefix) && !kept.has(key.slice(prefix.length))) {
          drop(key);
        }
      }
      views.delete(id);
    },
  };
}
