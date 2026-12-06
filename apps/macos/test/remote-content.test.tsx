import type { ImapInbox } from '@private-email/mail-core/imap-inbox';
import type { RemoteContentSettingsStore } from '@private-email/mail-core/remote-content';
import type { TurboModule } from 'react-native';

import { createImapInbox } from '@private-email/mail-core/imap-inbox';
import { createInboxStore } from '@private-email/mail-core/inbox-store';
import { createRemoteContentSettings } from '@private-email/mail-core/remote-content';
import { createSyntheticGmail } from '@private-email/mail-core/testing/gmail-mailbox';
import { createSyntheticImap } from '@private-email/mail-core/testing/imap-mailbox';
import { act, fireEvent, render, screen } from '@testing-library/react-native';
import * as Schema from 'effect/Schema';
import {
  AccessibilityInfo,
  DeviceEventEmitter,
  Pressable,
  ScrollView,
  Text,
  TurboModuleRegistry,
  View,
} from 'react-native';

import { MessageBody, ReaderScrollView } from '../src/message-body.tsx';
import { MessagePrintScope } from '../src/message-print.tsx';
import { setMessageZoom } from '../src/reading.ts';
import {
  RemoteContentContext,
  RemoteContentSettings,
} from '../src/remote-content.tsx';
import { settingsButton } from '../src/settings.tsx';
import { chooseMenuItem } from './native-menu.ts';

// A 1×1 PNG served by the controlled image server.
const photo =
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII=';
const source = 'https://images.example/photo.png';
const decodeUpdates = Schema.decodeSync(
  Schema.fromJsonString(Schema.Array(Schema.String)),
);

// The reader's document starts 200 points into the scroll content. Jest's React Native mocks
// share untyped native method stubs, so the stubs are typed loosely here.
/* oxlint-disable typescript/no-unsafe-type-assertion -- Untyped Jest native method stubs. */
const placeDocument = (queued?: Array<(...values: number[]) => void>) => {
  jest
    .spyOn(ScrollView.prototype as never, 'getNativeScrollRef')
    .mockReturnValue({} as never);
  jest.spyOn(View.prototype as never, 'measureLayout').mockImplementation(((
    _relative: unknown,
    success: (...values: number[]) => void,
  ) => {
    if (queued === undefined) {
      success(0, 200, 320, 400);
    } else {
      queued.push(success);
    }
  }) as never);
};
/* oxlint-enable typescript/no-unsafe-type-assertion */

const settingsWith = (stored: string | null) =>
  createRemoteContentSettings({
    remoteContentSettings: () => Promise.resolve({ settings: stored }),
    setRemoteContentSettings: () => Promise.resolve(null),
    clearRemoteContent: () => Promise.resolve(null),
  });

const measured = (top: number) => ({
  contentSize: { width: 320, height: 4000 },
  remoteImages: [{ index: 0, top, bottom: top + 100 }],
});

// The reader's scroll view is the only host element above the message.
const readerRoot = () => {
  const scroll = screen.root;
  if (scroll === null) {
    throw new Error('Expected the reader to render');
  }
  return scroll;
};

async function openReader(
  settings: RemoteContentSettingsStore,
  html = `<p>Weekly news</p><img src="${source}" alt="Photo">`,
) {
  const gmail = createSyntheticGmail();
  gmail.serveRemote(source, { data: photo });
  const id = gmail.deliver({
    content: { html },
  });
  const inbox = createInboxStore(gmail.native);
  await inbox.load();
  const app = await render(
    <RemoteContentContext value={settings}>
      <ReaderScrollView>
        <MessageBody
          inbox={inbox}
          id={id}
          connection="connection-a"
        />
      </ReaderScrollView>
    </RemoteContentContext>,
  );
  const scroll = readerRoot();
  await act(() => {
    fireEvent(scroll, 'layout', { nativeEvent: { layout: { height: 600 } } });
  });
  return { gmail, inbox, app, scroll };
}

// A width change reaches the view that holds the message's WebView.
const resize = async (
  webview: ReturnType<typeof screen.getByTestId>,
  width: number,
) => {
  const frame = webview.parent;
  if (frame?.props.onLayout === undefined) {
    throw new Error('Expected the WebView inside a measured view');
  }
  await act(() => {
    fireEvent(frame, 'layout', {
      nativeEvent: { layout: { width, height: 400 } },
    });
  });
};

const finishMeasurement = (queued: Array<(...values: number[]) => void>) => {
  const callback = queued.shift();
  if (callback === undefined) {
    throw new Error('Expected a queued native measurement');
  }
  // oxlint-disable-next-line promise/prefer-await-to-callbacks -- Exercise React Native’s actual deferred layout callback.
  callback(0, 200, 320, 400);
};

// Substitute only the native menu and window boundary that Print… uses.
const commandModule = (
  host: TurboModule & Readonly<Record<string, unknown>>,
) => {
  const get = TurboModuleRegistry.get.bind(TurboModuleRegistry);
  jest
    .spyOn(TurboModuleRegistry, 'get')
    .mockImplementation((name) =>
      name === 'UnwiredCommands' ? host : get(name),
    );
};

// Rendered host/store journeys: only WebKit's measurement and the image server are substituted.
describe('remote message content in the reader', () => {
  /* oxlint-disable vitest/max-expects -- One reader journey checks consent, navigation identity and reversible local nodes. */
  it('loads and hides local image nodes without replacing the mounted document', async () => {
    expect.hasAssertions();
    placeDocument();
    const settings = settingsWith(null);
    await settings.load();
    const { gmail, app } = await openReader(settings);
    try {
      const webview = await screen.findByTestId('message-webview');
      await act(() => {
        fireEvent(webview, 'contentSizeChange', { nativeEvent: measured(0) });
      });
      // Under Ask, nothing is fetched until the person chooses Load Images.
      expect(gmail.remoteFetches).toStrictEqual([]);
      const navigation = webview.props.source;
      await act(() => {
        fireEvent.press(screen.getByRole('button', { name: 'Load Images' }));
      });
      expect(gmail.remoteFetches).toStrictEqual([source]);
      const loaded = await screen.findByTestId('message-webview');
      expect(loaded).toBe(webview);
      expect(loaded.props.source).toBe(navigation);
      expect(navigation.html).not.toContain('src="data:image/png;base64,');
      const nodes = decodeUpdates(
        loaded.props.nativeConfig.props.remoteImageUpdates,
      );
      expect(nodes).toHaveLength(1);
      expect(nodes[0]).toContain('<img data-remote="0"');
      expect(nodes[0]).toContain('src="data:image/png;base64,');
      expect(nodes[0]).not.toContain('images.example');
      expect(screen.queryByRole('button', { name: 'Load Images' })).toBeNull();

      await act(() => settings.setPolicy('never'));
      const hidden = await screen.findByTestId('message-webview');
      expect(hidden).toBe(webview);
      expect(hidden.props.source).toBe(navigation);
      const blocked = decodeUpdates(
        hidden.props.nativeConfig.props.remoteImageUpdates,
      );
      expect(blocked[0]).toContain('data-remote="0"');
      expect(blocked[0]).not.toContain('<img');
      expect(blocked[0]).not.toContain('src=');
      expect(gmail.remoteFetches).toStrictEqual([source]);
    } finally {
      await app.unmount();
    }
  });

  /* oxlint-enable vitest/max-expects */

  it('requires Load Images again after Never interrupts an Ask presentation', async () => {
    expect.hasAssertions();
    placeDocument();
    const settings = settingsWith(null);
    await settings.load();
    const later = 'https://images.example/later.png';
    const { gmail, app, scroll } = await openReader(
      settings,
      `<p>Weekly news</p><img src="${source}" alt="Photo"><img src="${later}" alt="Later">`,
    );
    gmail.serveRemote(later, { data: photo });
    const both = {
      contentSize: { width: 320, height: 4000 },
      remoteImages: [
        { index: 0, top: 0, bottom: 100 },
        { index: 1, top: 3000, bottom: 3100 },
      ],
    };
    try {
      const webview = await screen.findByTestId('message-webview');
      await act(() => {
        fireEvent(webview, 'contentSizeChange', { nativeEvent: both });
      });
      await act(() => {
        fireEvent.press(screen.getByRole('button', { name: 'Load Images' }));
      });
      expect(gmail.remoteFetches).toStrictEqual([source]);
      // Another window switches the mailbox to Never and back while this reader stays open.
      await act(async () => {
        await settings.setPolicy('never');
        await settings.setPolicy('ask');
      });
      // Scrolling the later image into view fetches nothing until consent is given again.
      await act(() => {
        fireEvent.scroll(scroll, {
          nativeEvent: {
            contentOffset: { y: 2600 },
            layoutMeasurement: { height: 600 },
          },
        });
      });
      expect(gmail.remoteFetches).toStrictEqual([source]);
      expect(screen.getByRole('button', { name: 'Load Images' })).toBeVisible();
    } finally {
      await app.unmount();
    }
  });

  it('loads an image past the height cap once WebKit scrolls it near inside the view', async () => {
    expect.hasAssertions();
    placeDocument();
    const settings = settingsWith(null);
    await settings.load();
    const later = 'https://images.example/later.png';
    const { gmail, app, scroll } = await openReader(
      settings,
      `<p>Weekly news</p><img src="${source}" alt="Photo"><img src="${later}" alt="Later">`,
    );
    gmail.serveRemote(later, { data: photo });
    try {
      const webview = await screen.findByTestId('message-webview');
      // A zoomed document taller than the 20,000-point view; the later image is past its cap.
      await act(() => {
        fireEvent(webview, 'contentSizeChange', {
          nativeEvent: {
            contentSize: { width: 320, height: 30_000 },
            remoteImages: [
              { index: 0, top: 0, bottom: 100 },
              { index: 1, top: 25_000, bottom: 25_100 },
            ],
          },
        });
      });
      await act(() => {
        fireEvent.press(screen.getByRole('button', { name: 'Load Images' }));
      });
      const first = [...gmail.remoteFetches];
      // WebKit scrolls its 30,000-point document to the end of the 20,000-point view, and the
      // reader brings that view's lower part near.
      await act(() => {
        fireEvent.scroll(webview, {
          nativeEvent: { contentOffset: { x: 0, y: 10_000 } },
        });
      });
      await act(() => {
        fireEvent.scroll(scroll, {
          nativeEvent: {
            contentOffset: { y: 14_600 },
            layoutMeasurement: { height: 600 },
          },
        });
      });
      expect({ first, scrolled: gmail.remoteFetches }).toStrictEqual({
        first: [source],
        scrolled: [source, later],
      });
    } finally {
      await app.unmount();
    }
  });

  it('withdraws queued images when a width change replaces the document', async () => {
    expect.hasAssertions();
    placeDocument();
    const always = settingsWith('{"policy":"always","overrides":{}}');
    await always.load();
    const sources = Array.from(
      { length: 7 },
      (_, index) => `https://images.example/photo-${index}.png`,
    );
    const { gmail, inbox, app } = await openReader(
      always,
      sources.map((url) => `<img src="${url}" alt="Photo">`).join(''),
    );
    const loads = jest.spyOn(inbox, 'loadRemoteImages');
    try {
      gmail.pauseRemote();
      const webview = await screen.findByTestId('message-webview');
      await resize(webview, 320);
      await act(() => {
        fireEvent(webview, 'contentSizeChange', {
          nativeEvent: {
            contentSize: { width: 320, height: 4000 },
            remoteImages: sources.map((_, index) => ({
              index,
              top: 0,
              bottom: 100,
            })),
          },
        });
      });
      // Six fetches run per message; the seventh waits its turn.
      expect(gmail.remoteFetches).toHaveLength(6);
      await resize(webview, 400);
      await act(async () => {
        gmail.resumeRemote();
        // Each request settles once its sources, the queued one included, have ended.
        await Promise.all(loads.mock.results.map(({ value }) => value));
      });
      expect(gmail.remoteFetches).toStrictEqual(sources.slice(0, 6));
    } finally {
      await app.unmount();
    }
  });

  it('ignores a late scroll from the view a width change replaced', async () => {
    expect.hasAssertions();
    placeDocument();
    const settings = settingsWith('{"policy":"always","overrides":{}}');
    await settings.load();
    const later = 'https://images.example/later.png';
    const { gmail, app, scroll } = await openReader(
      settings,
      `<p>Weekly news</p><img src="${source}" alt="Photo"><img src="${later}" alt="Later">`,
    );
    gmail.serveRemote(later, { data: photo });
    // A document taller than the 20,000-point view; the later image is past its cap.
    const size = {
      nativeEvent: {
        contentSize: { width: 320, height: 30_000 },
        remoteImages: [
          { index: 0, top: 0, bottom: 100 },
          { index: 1, top: 25_000, bottom: 25_100 },
        ],
      },
    };
    try {
      const retired = await screen.findByTestId('message-webview');
      await resize(retired, 320);
      await act(() => {
        fireEvent(retired, 'contentSizeChange', size);
      });
      // Native events already queued for the retired view still reach its handler.
      const { onScroll: lateScroll } = retired.props;
      await resize(retired, 400);
      const replacement = screen.getByTestId('message-webview');
      expect(replacement).not.toBe(retired);
      await act(() => {
        fireEvent(replacement, 'contentSizeChange', size);
      });
      // The retired view's scroll to its end arrives late, and the reader then scrolls to where
      // that view's lower part would be.
      await act(() => {
        lateScroll({ nativeEvent: { contentOffset: { x: 0, y: 10_000 } } });
      });
      await act(() => {
        fireEvent.scroll(scroll, {
          nativeEvent: {
            contentOffset: { y: 14_600 },
            layoutMeasurement: { height: 600 },
          },
        });
      });
      expect(gmail.remoteFetches).toStrictEqual([source]);
    } finally {
      await app.unmount();
    }
  });

  it('requires Load Images again after another Inbox shows the same Gmail ID', async () => {
    expect.hasAssertions();
    placeDocument();
    const settings = settingsWith(null);
    await settings.load();
    const later = 'https://images.example/later.png';
    const html = `<p>Weekly news</p><img src="${source}" alt="Photo"><img src="${later}" alt="Later">`;
    const make = async () => {
      const gmail = createSyntheticGmail();
      gmail.serveRemote(source, { data: photo });
      gmail.serveRemote(later, { data: photo });
      const id = gmail.deliver({ content: { html } });
      const inbox = createInboxStore(gmail.native);
      await inbox.load();
      return { gmail, inbox, id };
    };
    const first = await make();
    const other = await make();
    // Gmail IDs repeat across mailboxes; these synthetic Inboxes number theirs the same way.
    expect(other.id).toBe(first.id);
    const reader = (inbox: typeof first.inbox) => (
      <RemoteContentContext value={settings}>
        <ReaderScrollView>
          <MessageBody
            inbox={inbox}
            id={first.id}
            connection="connection-a"
          />
        </ReaderScrollView>
      </RemoteContentContext>
    );
    const both = {
      contentSize: { width: 320, height: 4000 },
      remoteImages: [
        { index: 0, top: 0, bottom: 100 },
        { index: 1, top: 3000, bottom: 3100 },
      ],
    };
    const app = await render(reader(first.inbox));
    try {
      const scroll = readerRoot();
      await act(() => {
        fireEvent(scroll, 'layout', {
          nativeEvent: { layout: { height: 600 } },
        });
      });
      await act(async () => {
        fireEvent(
          await screen.findByTestId('message-webview'),
          'contentSizeChange',
          {
            nativeEvent: both,
          },
        );
      });
      await act(() => {
        fireEvent.press(screen.getByRole('button', { name: 'Load Images' }));
      });
      expect(first.gmail.remoteFetches).toStrictEqual([source]);
      // The same reader shows the other Inbox's message, then the first one again.
      await act(() => app.rerender(reader(other.inbox)));
      await act(() => app.rerender(reader(first.inbox)));
      await act(async () => {
        fireEvent(
          await screen.findByTestId('message-webview'),
          'contentSizeChange',
          {
            nativeEvent: both,
          },
        );
      });
      await act(() => {
        fireEvent.scroll(scroll, {
          nativeEvent: {
            contentOffset: { y: 2600 },
            layoutMeasurement: { height: 600 },
          },
        });
      });
      expect(first.gmail.remoteFetches).toStrictEqual([source]);
      expect(screen.getByRole('button', { name: 'Load Images' })).toBeVisible();
    } finally {
      await app.unmount();
    }
  });

  it('fetches one normalized resource for every admitted equivalent occurrence', async () => {
    expect.hasAssertions();
    placeDocument();
    const settings = settingsWith(null);
    await settings.load();
    const { gmail, app } = await openReader(
      settings,
      '<p>Photos</p><img src="HTTPS://IMAGES.EXAMPLE:443/photo.png#one"><img src="https://images.example/photo.png#two"><img src="https://images.example/photo.png">',
    );
    try {
      const webview = await screen.findByTestId('message-webview');
      await act(() => {
        fireEvent(webview, 'contentSizeChange', {
          nativeEvent: {
            ...measured(0),
            remoteImages: [0, 1, 2].map((index) => ({
              index,
              top: 0,
              bottom: 100,
            })),
          },
        });
      });
      await act(() => {
        fireEvent.press(screen.getByRole('button', { name: 'Load Images' }));
      });
      expect(gmail.remoteFetches).toStrictEqual([source]);
      const nodes = decodeUpdates(
        webview.props.nativeConfig.props.remoteImageUpdates,
      );
      expect(nodes).toHaveLength(3);
      expect(
        nodes.map((node) => /<img data-remote="\d"/u.exec(node)?.[0]),
      ).toStrictEqual([
        '<img data-remote="0"',
        '<img data-remote="1"',
        '<img data-remote="2"',
      ]);
      expect(
        nodes.map((node) => node.includes('src="data:image/png;base64,')),
      ).toStrictEqual([true, true, true]);
    } finally {
      await app.unmount();
    }
  });

  it('retires measurements after scrolling away, revoking automatic loading or closing', async () => {
    expect.hasAssertions();
    const queued: Array<(...values: number[]) => void> = [];
    placeDocument(queued);
    const settings = settingsWith('{"policy":"always","overrides":{}}');
    await settings.load();
    const { gmail, app, scroll } = await openReader(settings);
    try {
      const webview = await screen.findByTestId('message-webview');
      await act(() => {
        fireEvent(webview, 'contentSizeChange', { nativeEvent: measured(0) });
      });
      await act(() => {
        fireEvent.scroll(scroll, {
          nativeEvent: {
            contentOffset: { y: 2000 },
            layoutMeasurement: { height: 600 },
          },
        });
      });
      // The earlier near measurement finishes after the newer scroll position.
      await act(() => finishMeasurement(queued));
      expect(gmail.remoteFetches).toStrictEqual([]);
      await act(() => finishMeasurement(queued));
      await act(() => {
        fireEvent.scroll(scroll, {
          nativeEvent: {
            contentOffset: { y: 0 },
            layoutMeasurement: { height: 600 },
          },
        });
      });
      await act(() => settings.setPolicy('ask'));
      await act(() => finishMeasurement(queued));
      expect(gmail.remoteFetches).toStrictEqual([]);
      await act(() => finishMeasurement(queued));
      expect(screen.getByRole('button', { name: 'Load Images' })).toBeVisible();
      await act(() => {
        fireEvent.scroll(scroll, {
          nativeEvent: {
            contentOffset: { y: 100 },
            layoutMeasurement: { height: 600 },
          },
        });
      });
      await app.unmount();
      await act(() => finishMeasurement(queued));
      expect(gmail.remoteFetches).toStrictEqual([]);
    } finally {
      await app.unmount();
    }
  });

  it('prints the remote images the reader loaded and leaves the others blocked', async () => {
    expect.hasAssertions();
    placeDocument();
    const printMessage = jest
      .fn<Promise<unknown>, [string, string, string]>()
      .mockResolvedValue(null);
    commandModule({
      addListener: () => undefined,
      removeListeners: () => undefined,
      setMessagePrintable: () => undefined,
      printMessage,
    });
    const settings = settingsWith('{"policy":"always","overrides":{}}');
    await settings.load();
    const gmail = createSyntheticGmail();
    const far = 'https://images.example/far.png';
    gmail.serveRemote(source, { data: photo });
    gmail.serveRemote(far, { data: photo });
    const id = gmail.deliver({
      content: {
        html: `<p>Weekly news</p><img src="${source}" alt="Photo"><img src="${far}" alt="Far">`,
      },
    });
    const inbox = createInboxStore(gmail.native);
    await inbox.load();
    const app = await render(
      <RemoteContentContext value={settings}>
        <ReaderScrollView>
          <MessagePrintScope>
            <MessageBody
              inbox={inbox}
              id={id}
              subject="Weekly news"
              message={{
                name: 'News Desk',
                address: 'news@example.invalid',
                receivedAt: 0,
              }}
              connection="connection-a"
            />
          </MessagePrintScope>
        </ReaderScrollView>
      </RemoteContentContext>,
    );
    try {
      await act(() => {
        fireEvent(readerRoot(), 'layout', {
          nativeEvent: { layout: { height: 600 } },
        });
      });
      const webview = await screen.findByTestId('message-webview');
      // The first image is in view and loads; the second is far below and stays blocked.
      await act(() => {
        fireEvent(webview, 'contentSizeChange', {
          nativeEvent: {
            contentSize: { width: 320, height: 4000 },
            remoteImages: [
              { index: 0, top: 0, bottom: 100 },
              { index: 1, top: 3800, bottom: 3900 },
            ],
          },
        });
      });
      expect(gmail.remoteFetches).toStrictEqual([source]);
      await act(async () => {
        DeviceEventEmitter.emit('print', { window: 'inbox-window-' });
        await Promise.resolve();
      });
      const html = String(printMessage.mock.lastCall?.[1]);
      expect(html).toContain(`src="data:image/png;base64,${photo}"`);
      expect(html).toContain('class="blocked-image" data-remote="1"');
      expect(html).not.toContain('images.example');
      expect(gmail.remoteFetches).toStrictEqual([source]);
    } finally {
      await app.unmount();
    }
  });

  it('never loads under Never, and under Always only near the visible range', async () => {
    expect.hasAssertions();
    placeDocument();
    const never = settingsWith(
      '{"policy":"always","overrides":{"connection-a":"never"}}',
    );
    await never.load();
    const blocked = await openReader(never);
    try {
      const webview = await screen.findByTestId('message-webview');
      await act(() => {
        fireEvent(webview, 'contentSizeChange', { nativeEvent: measured(0) });
      });
      expect(blocked.gmail.remoteFetches).toStrictEqual([]);
      expect(screen.queryByRole('button', { name: 'Load Images' })).toBeNull();
      expect(
        screen.getByText('Images in this message are not loaded.'),
      ).toBeVisible();
    } finally {
      await blocked.app.unmount();
    }

    const always = settingsWith('{"policy":"always","overrides":{}}');
    await always.load();
    const { gmail, app, scroll } = await openReader(always);
    try {
      const webview = await screen.findByTestId('message-webview');
      // Two viewports below the visible range is outside the one-viewport margin.
      await act(() => {
        fireEvent(webview, 'contentSizeChange', {
          nativeEvent: measured(1800),
        });
      });
      expect(gmail.remoteFetches).toStrictEqual([]);
      await act(() => {
        fireEvent.scroll(scroll, {
          nativeEvent: {
            contentOffset: { y: 900 },
            layoutMeasurement: { height: 600 },
          },
        });
      });
      expect(gmail.remoteFetches).toStrictEqual([source]);
    } finally {
      await app.unmount();
    }
  });

  it('keeps the text being read in place when Message Zoom crosses the 20,000-point view', async () => {
    expect.hasAssertions();
    placeDocument();
    const scrollTo = jest
      .spyOn(ScrollView.prototype, 'scrollTo')
      .mockReturnValue(undefined);
    const always = settingsWith('{"policy":"always","overrides":{}}');
    await always.load();
    const { app, scroll } = await openReader(always);
    const size = (height: number, fitShift: number) => ({
      nativeEvent: {
        ...measured(0),
        contentSize: { width: 320, height },
        fitShift,
      },
    });
    try {
      const webview = await screen.findByTestId('message-webview');
      const { source: mounted } = webview.props;
      await act(() => {
        fireEvent(webview, 'contentSizeChange', size(16_000, 0));
      });
      // The person reads 15,000 points into the document, which starts 200 points down.
      await act(() => {
        fireEvent.scroll(scroll, {
          nativeEvent: {
            contentOffset: { y: 15_200 },
            layoutMeasurement: { height: 600 },
          },
        });
      });
      await act(() => {
        setMessageZoom(125);
      });
      // Zoomed in, the document grows 500 points past the view's height: WebKit scrolls the view by
      // that much and the line being read, now 18,750 points down, sits 3,250 points lower in it.
      await act(() => {
        fireEvent(webview, 'contentSizeChange', size(20_500, 3250));
      });
      await act(() => {
        setMessageZoom(100);
      });
      // Zoomed out again, the document fits its view, and the line returns 3,250 points up.
      await act(() => {
        fireEvent(webview, 'contentSizeChange', size(16_000, -3250));
      });
      // At the document's top, with WebKit scrolled inside the zoomed view, zooming out below the
      // cap returns WebKit from its last 500 points to its top, and the line read moves 400 points down the reader.
      await act(() => {
        fireEvent.scroll(scroll, {
          nativeEvent: {
            contentOffset: { y: 200 },
            layoutMeasurement: { height: 600 },
          },
        });
      });
      await act(() => {
        setMessageZoom(125);
      });
      await act(() => {
        fireEvent(webview, 'contentSizeChange', size(20_500, 0));
      });
      await act(() => {
        setMessageZoom(100);
      });
      await act(() => {
        fireEvent(webview, 'contentSizeChange', size(16_000, 400));
      });
      const shown = await screen.findByTestId('message-webview');
      expect({
        mounted: shown.props.source === mounted,
        zoom: shown.props.nativeConfig.props.messageZoom,
        scrolled: scrollTo.mock.calls,
      }).toStrictEqual({
        mounted: true,
        zoom: 1,
        scrolled: [
          [{ y: 18_450, animated: false }],
          [{ y: 15_200, animated: false }],
          [{ y: 600, animated: false }],
        ],
      });
    } finally {
      await app.unmount();
      setMessageZoom(100);
    }
  });
});

// The IMAP Inbox's only listed message.
const firstMessage = (inbox: ImapInbox) => {
  const state = inbox.getSnapshot();
  const id = state.kind === 'ready' ? state.messages[0]?.id : undefined;
  if (id === undefined) {
    throw new Error('Expected the delivered IMAP message');
  }
  return id;
};

describe('remote message content in IMAP mail', () => {
  it('loads IMAP remote images once the person chooses Load Images, and offers the IMAP mailbox its own policy', async () => {
    expect.hasAssertions();
    placeDocument();
    const settings = settingsWith(null);
    await settings.load();
    const imap = createSyntheticImap({ address: 'imap@example.invalid' });
    imap.serveRemote(source, { data: photo });
    imap.deliver('INBOX', {
      subject: 'Weekly news',
      raw: [
        'From: Synthetic Sender <sender@example.invalid>',
        'To: imap@example.invalid',
        'Subject: Weekly news',
        'MIME-Version: 1.0',
        'Content-Type: text/html; charset=utf-8',
        '',
        `<p>Weekly news</p><img src="${source}" alt="Photo">`,
      ].join('\r\n'),
    });
    const inbox = createImapInbox(imap.native, { connection: 'imap-a' });
    await inbox.load();
    const id = firstMessage(inbox);
    const reader = await render(
      <RemoteContentContext value={settings}>
        <ReaderScrollView>
          <MessageBody
            inbox={inbox}
            id={id}
            connection="imap-a"
          />
        </ReaderScrollView>
      </RemoteContentContext>,
    );
    try {
      await act(() => {
        fireEvent(readerRoot(), 'layout', {
          nativeEvent: { layout: { height: 600 } },
        });
      });
      const webview = await screen.findByTestId('message-webview');
      await act(() => {
        fireEvent(webview, 'contentSizeChange', { nativeEvent: measured(0) });
      });
      // Under Ask, nothing is fetched until the person chooses Load Images.
      expect(imap.remoteFetches).toStrictEqual([]);
      await act(() => {
        fireEvent.press(screen.getByRole('button', { name: 'Load Images' }));
      });
      expect(imap.remoteFetches).toStrictEqual([source]);
      expect(screen.queryByRole('button', { name: 'Load Images' })).toBeNull();
    } finally {
      await reader.unmount();
    }

    const page = await render(
      <RemoteContentContext value={settings}>
        <RemoteContentSettings
          button={(label, action) => (
            <Pressable
              accessibilityRole="button"
              onPress={() => {
                void action();
              }}>
              <Text>{label}</Text>
            </Pressable>
          )}
          mailboxes={[
            {
              id: 'imap-a',
              provider: 'imap',
              address: 'imap@example.invalid',
              imap: {
                host: 'imap.example.invalid',
                port: 993,
                username: 'imap',
              },
              state: 'connected',
              profile: 'default',
            },
          ]}
        />
      </RemoteContentContext>,
    );
    try {
      await act(() => {
        fireEvent.press(
          screen.getByRole('button', {
            name: 'Remote images for imap@example.invalid',
          }),
        );
      });
      await chooseMenuItem('Never');
      expect(settings.getSnapshot()?.overrides).toStrictEqual({
        'imap-a': 'never',
      });
    } finally {
      await page.unmount();
    }
  });
});

// The real settings store serializes writes while its controls remain usable.
describe('remote content settings feedback', () => {
  const warning =
    'Couldn’t save this change. Remote Message Content is still set to Always Load. Try again.';

  it.each([
    { firstSaved: false, text: undefined, speech: [] },
    { firstSaved: true, text: warning, speech: [[warning]] },
  ])(
    'keeps feedback current when overlapping writes start with saved=$firstSaved',
    async ({ firstSaved, text, speech }) => {
      expect.hasAssertions();
      let accept: () => void = () => undefined;
      let refuse: (reason: unknown) => void = () => undefined;
      // oxlint-disable-next-line promise/avoid-new -- Hold the first native write so another choice can start before it settles.
      const first = new Promise<null>((resolve, reject) => {
        accept = () => {
          resolve(null);
        };
        refuse = reject;
      });
      const refused = Object.assign(new Error('Synthetic refusal'), {
        code: 'locked',
      });
      const write = jest
        .fn(() => Promise.resolve(null))
        .mockReturnValueOnce(first)
        // oxlint-disable-next-line vitest/prefer-mock-return-shorthand -- Create the rejection only when this serialized native write starts.
        .mockImplementationOnce(() =>
          // oxlint-disable-next-line vitest/no-conditional-in-test -- Select the table's second native outcome lazily, without an unhandled rejection.
          firstSaved ? Promise.reject(refused) : Promise.resolve(null),
        );
      const settings = createRemoteContentSettings({
        remoteContentSettings: () => Promise.resolve({ settings: null }),
        setRemoteContentSettings: write,
        clearRemoteContent: () => Promise.resolve(null),
      });
      await settings.load();
      const announce = jest.mocked(AccessibilityInfo.announceForAccessibility);
      announce.mockClear();
      const page = await render(
        <RemoteContentContext value={settings}>
          <RemoteContentSettings
            button={settingsButton(false)}
            mailboxes={[]}
          />
        </RemoteContentContext>,
      );
      const choose = async (label: string) => {
        await act(() => {
          fireEvent.press(
            screen.getByRole('button', { name: 'On this device' }),
          );
        });
        await chooseMenuItem(label);
      };
      try {
        await choose('Always Load');
        await choose('Never');
        await act(async () => {
          // oxlint-disable-next-line vitest/no-conditional-in-test -- The table drives both native settlement orders through the real store.
          if (firstSaved) {
            accept();
          } else {
            refuse(refused);
          }
          await first.catch(() => undefined);
        });
        expect(
          screen.queryByText(/^Couldn’t save this change/u)?.props.children,
        ).toBe(text);
        expect(announce.mock.calls).toStrictEqual(speech);
      } finally {
        accept();
        await page.unmount();
      }
    },
  );
});
