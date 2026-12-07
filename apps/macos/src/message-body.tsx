import type { Translate } from '@private-email/localization';
import type { MenuSection } from '@private-email/mail-core/context-menu';
import type {
  ImapBodyState,
  ImapInbox,
} from '@private-email/mail-core/imap-inbox';
import type {
  GmailInbox,
  MessageBodyState,
  ReceivedAttachment,
  SavedCopy,
} from '@private-email/mail-core/inbox-store';
import type {
  BodyLink,
  MessagePresentation,
  ReadableBody,
} from '@private-email/mail-core/message-body';
import type { Dispatch, ReactNode, SetStateAction } from 'react';
import type { LayoutChangeEvent, ScrollViewProps } from 'react-native';
import type {
  ShouldStartLoadRequest,
  WebViewEvent,
} from 'react-native-webview/lib/WebViewTypes';

import {
  inspectLink,
  linkDestination,
  messageLinkAt,
} from '@private-email/mail-core/link-inspection';
import {
  decodeMessageContentSize,
  decodeMessageFitShift,
  decodeRemoteImagePositions,
  labelImagePlaceholders,
} from '@private-email/mail-core/message-body';
import Clipboard from '@react-native-clipboard/clipboard';
import {
  createContext,
  Fragment,
  use,
  useEffect,
  useLayoutEffect,
  useMemo,
  useRef,
  useState,
  useSyncExternalStore,
} from 'react';
import {
  ActivityIndicator,
  Linking,
  Pressable,
  ScrollView,
  Text,
  View,
} from 'react-native';
import { WebView } from 'react-native-webview';

import { Action } from './action.tsx';
import { useWindowIdentifier } from './command-palette.tsx';
import {
  AnnouncedAlert,
  askInSheet,
  Button,
  ContextMenu,
  Notice,
  SFSymbol,
} from './design.tsx';
import { InvitationCard } from './invitation.tsx';
import { useLocalization } from './localization.ts';
import { useProviderName } from './mailbox.tsx';
import { styles } from './message-body-styles.ts';
import { useOffersPrint } from './message-print.tsx';
import { AssistanceContext, MessageSummary } from './message-summary.tsx';
import { useShownZoom, useShowsFormatted } from './message-zoom.tsx';
import { fittedDocument, useFitWideMessages } from './reading.ts';
import { useRemoteImages } from './remote-content.tsx';
import { windowHost } from './settings-window-client.ts';
import { usePalette } from './theme.ts';
import { MessageTranslation, TranslationContext } from './translation.tsx';
import { UnsubscribeBanner } from './unsubscribe.tsx';

// A taller document scrolls inside its view instead of the reader.
const heightCap = 20_000;

// A link awaiting confirmation, with the check that its body is still the one on screen and the
// subscription that reports when that may change.
interface PendingLink {
  // The store whose body showed the link; only its identity is compared.
  readonly inbox: object;
  readonly id: string;
  readonly link: BodyLink;
  readonly current: () => boolean;
  readonly subscribe: (listener: () => void) => () => void;
}

const noSubscription = () => () => undefined;

// Discards a pending confirmation chosen in one message's body, keeping one another message of
// the same window owns.
export const withoutLinkFrom =
  (inbox: object, id: string) => (pending: PendingLink | undefined) =>
    pending?.inbox === inbox && pending.id === id ? undefined : pending;

export const LinkConfirmationContext = createContext<
  Dispatch<SetStateAction<PendingLink | undefined>> | undefined
>(undefined);

// What Save As… did for one of the reader's attachments: the copy it saved, or nothing saved, in
// the chosen folder when known.
export type SaveOutcome =
  | Readonly<{ kind: 'saved'; copy: SavedCopy }>
  | Readonly<{ kind: 'failed'; name: string; folder: string | undefined }>;

// Starts a save in the reader showing the message, returning how to report its outcome; none
// outside a reader.
export const SaveOutcomeContext = createContext<
  (() => (outcome: SaveOutcome) => void) | undefined
>(undefined);

// Whether the reader's Profile saves received attachments to Downloads on this Mac, and how a copy
// saved there remembers it; none outside a signed-in reader.
export const DownloadsContext = createContext<
  Readonly<{ remembered: boolean; remember: () => void }> | undefined
>(undefined);

// Hands the system web, mail and telephone addresses only, whatever the caller passes.
export async function openLink(href: string) {
  const destination = linkDestination(href);
  if (destination === undefined) {
    return;
  }
  try {
    await Linking.openURL(destination);
  } catch {
    // A refused system handoff leaves the reader usable.
  }
}

// Confirms a link's full destination in a sheet on the reader's window before the system opens
// it. A link with warning signs explains them and offers copying it instead. The sheet closes
// once its body or Inbox leaves the reader.
export function LinkConfirmationProvider({
  children,
  inbox,
  ids,
  flat = false,
}: {
  readonly children: ReactNode;
  readonly inbox: object | undefined;
  // The messages whose bodies the reader shows: the opened message, or each one of its Thread.
  readonly ids: readonly string[];
  // Leaves `children` direct children of their parent, its sheet anchor beside them: a Thread's
  // messages stay the reader's content, which AppKit keeps in place as those above lay out.
  readonly flat?: boolean;
}) {
  const colors = usePalette();
  const { t } = useLocalization();
  const [pending, setPending] = useState<PendingLink>();
  // Compare the render owner too: layout cleanup has not invalidated the old reader yet.
  const shown = useSyncExternalStore(
    pending?.subscribe ?? noSubscription,
    () =>
      pending !== undefined &&
      pending.inbox === inbox &&
      ids.includes(pending.id) &&
      pending.current(),
  );
  const anchor = useRef<View>(null);
  useEffect(() => {
    if (pending === undefined || !shown) {
      return undefined;
    }
    const { link, current } = pending;
    const reasons = inspectLink(link.href, link.text);
    const open = () => {
      void openLink(link.href);
    };
    // Each button's label and what choosing it does; Cancel does nothing.
    const choices: ReadonlyArray<readonly [string, (() => void)?]> =
      reasons.length === 0
        ? [[t('messageBody.openLink'), open], [t('common.cancel')]]
        : [
            [t('common.cancel')],
            [
              t('messageBody.copyLink'),
              () => {
                Clipboard.setString(link.href);
              },
            ],
            [t('messageBody.proceed'), open],
          ];
    const buttons = choices.map(([label]) => label);
    const question = askInSheet(
      anchor.current,
      reasons.length === 0
        ? {
            title: t('messageBody.confirmLink'),
            detail: '',
            buttons,
            symbol: { name: 'link', color: colors.textSecondary },
            passage: link.href,
          }
        : {
            title: t('messageBody.cautionTitle'),
            detail: [
              t('messageBody.cautionLink'),
              ...reasons.map((reason) =>
                t('messageBody.warning', {
                  warning: t(`linkWarnings.${reason}`),
                }),
              ),
            ].join('\n'),
            buttons,
            cancel: 0,
            destructive: 2,
            symbol: {
              name: 'exclamationmark.shield',
              color: colors.statusWarning,
            },
            passage: link.href,
          },
    );
    let asking = true;
    const answer = async () => {
      const choice = await question.answer;
      if (!asking) {
        return;
      }
      setPending((value) => (value === pending ? undefined : value));
      // Rechecked as the answer arrives: the body or its Inbox may have closed meanwhile.
      if (choice !== null && current()) {
        choices[choice]?.[1]?.();
      }
    };
    void answer();
    return () => {
      asking = false;
      question.retire();
    };
  }, [colors, pending, shown, t]);
  return (
    <LinkConfirmationContext value={setPending}>
      {flat ? (
        <>
          {children}
          <View
            ref={anchor}
            collapsable={false}
            style={styles.anchor}
          />
        </>
      ) : (
        <View
          ref={anchor}
          collapsable={false}
          style={styles.fill}>
          {children}
        </View>
      )}
    </LinkConfirmationContext>
  );
}

// Keyboard and switch access to every link: each control opens the same confirmation.
function MessageLinks({
  links,
  onChoose,
  onCopy,
}: {
  readonly links: readonly BodyLink[];
  readonly onChoose: (link: BodyLink) => void;
  readonly onCopy: (link: BodyLink) => void;
}) {
  const colors = usePalette();
  const { t } = useLocalization();
  const [focused, setFocused] = useState<number>();
  return links.map((link, index) => (
    <ContextMenu
      // Links of one body never reorder, and a destination may repeat.
      // oxlint-disable-next-line react/no-array-index-key
      key={index}
      sections={[
        {
          items: [
            {
              key: `open\n${link.href}`,
              title: t('contextMenu.openLink'),
              symbol: 'link',
              run: () => {
                onChoose(link);
              },
            },
          ],
        },
        {
          items: [
            {
              key: `copy\n${link.href}`,
              title: t('contextMenu.copyLink'),
              symbol: 'doc.on.doc',
              run: () => {
                onCopy(link);
              },
            },
          ],
        },
      ]}>
      <Pressable
        testID="message-link-control"
        accessibilityRole="link"
        accessibilityLabel={link.text === '' ? link.href : link.text}
        accessibilityHint={link.href}
        enableFocusRing={false}
        focusable
        onFocus={() => {
          setFocused(index);
        }}
        onBlur={() => {
          setFocused(undefined);
        }}
        onPress={() => {
          onChoose(link);
        }}
        style={({ pressed }) => [
          styles.linkControl,
          {
            backgroundColor: pressed
              ? colors.accentSelectionSubtle
              : 'transparent',
            borderColor:
              focused === index ? colors.accentInk : colors.surfaceContent,
          },
        ]}>
        <Text
          style={[
            styles.secondary,
            { color: colors.accentInk, textDecorationLine: 'underline' },
          ]}>
          {link.text === '' ? link.href : link.text}
        </Text>
      </Pressable>
    </ContextMenu>
  ));
}

// The plain-text presentation, and the fallback when rich presentation is unavailable.
function ReadableText({
  readable,
  onChoose,
  onCopy,
}: {
  readonly readable: ReadableBody;
  readonly onChoose: (link: BodyLink) => void;
  readonly onCopy: (link: BodyLink) => void;
}) {
  const colors = usePalette();
  const { t } = useLocalization();
  if (readable.paragraphs.length === 0) {
    return (
      <Text style={[styles.paragraph, { color: colors.textSecondary }]}>
        {t('messageBody.empty')}
      </Text>
    );
  }
  return readable.paragraphs.map((spans, paragraph) => (
    // Paragraphs of one body never reorder.
    // oxlint-disable-next-line react/no-array-index-key
    <Fragment key={paragraph}>
      <Text
        selectable
        style={[styles.paragraph, { color: colors.textPrimary }]}>
        {spans.map(({ text, href }, span) =>
          href === undefined ? (
            text
          ) : (
            <Text
              // oxlint-disable-next-line react/no-array-index-key
              key={span}
              accessibilityHint={href}
              accessibilityRole="link"
              onPress={() => {
                onChoose({ href, text });
              }}
              style={[styles.link, { color: colors.accentInk }]}>
              {text}
            </Text>
          ),
        )}
      </Text>
      <MessageLinks
        links={spans.flatMap(({ text, href }) =>
          href === undefined ? [] : [{ href, text }],
        )}
        onChoose={onChoose}
        onCopy={onCopy}
      />
    </Fragment>
  ));
}

// What the reader's scroll view shows, so Remote Message Content loads only near it.
interface ReaderViewport {
  readonly subscribe: (listener: () => void) => () => void;
  // `extent` is the content's height; `floor` an offset the content reaches at least a viewport
  // beyond, so the reader can scroll it to the top.
  readonly get: () => Readonly<{
    offset: number;
    height: number;
    extent: number;
    floor?: number | undefined;
  }>;
  readonly content: () =>
    | ReturnType<ScrollView['getNativeScrollRef']>
    | undefined;
  // Scrolls back to the header, where the reader's notices show.
  readonly top: () => void;
  readonly scrollTo: (offset: number) => void;
  readonly reserve: (floor: number | undefined) => void;
}

const ReaderViewportContext = createContext<ReaderViewport | undefined>(
  undefined,
);

// Scrolls the reader back to its header; nothing outside a reader.
export const useReaderTop = () => use(ReaderViewportContext)?.top;
export const useReaderViewport = () => use(ReaderViewportContext);

// Gives `children` a reader whose top is `top`: an older opened message in a Thread.
export function ReaderTop({
  top,
  children,
}: {
  readonly top: () => void;
  readonly children: ReactNode;
}) {
  const viewport = use(ReaderViewportContext);
  const value = useMemo(
    () => viewport && { ...viewport, top },
    [viewport, top],
  );
  return (
    <ReaderViewportContext value={value}>{children}</ReaderViewportContext>
  );
}

// Keeps the first view at least partly visible where it is.
const keptPosition = { minIndexForVisible: 0 };

// The reader's scrolling content, reporting its visible range to the documents inside it.
export function ReaderScrollView({
  children,
  contentContainerStyle,
  keepsPosition = false,
}: Pick<ScrollViewProps, 'children' | 'contentContainerStyle'> & {
  // AppKit keeps what the reader shows in place as content above it lays out: a Thread's
  // messages while newer ones load or arrive.
  readonly keepsPosition?: boolean;
}) {
  const scroll = useRef<ScrollView>(null);
  // oxlint-disable-next-line react/hook-use-state -- The viewport store is created once and updates its listeners.
  const [viewport] = useState(() => {
    const listeners = new Set<() => void>();
    let visible: ReturnType<ReaderViewport['get']> = {
      offset: 0,
      height: 0,
      extent: 0,
    };
    const update = (next: Partial<typeof visible>) => {
      visible = { ...visible, ...next };
      for (const listener of listeners) {
        listener();
      }
    };
    return {
      subscribe: (listener: () => void) => {
        listeners.add(listener);
        return () => {
          listeners.delete(listener);
        };
      },
      get: () => visible,
      content: () => scroll.current?.getNativeScrollRef(),
      top: () => {
        scroll.current?.scrollTo({ y: 0 });
      },
      scrollTo: (offset: number) => {
        scroll.current?.scrollTo({ y: offset, animated: false });
        update({ offset });
      },
      reserve: (floor: number | undefined) => {
        update({ floor });
      },
      update,
    };
  });
  const minHeight = useSyncExternalStore(viewport.subscribe, () => {
    const { floor, height } = viewport.get();
    return floor === undefined ? undefined : floor + height;
  });
  return (
    <ReaderViewportContext value={viewport}>
      <ScrollView
        ref={scroll}
        contentContainerStyle={
          minHeight === undefined
            ? contentContainerStyle
            : [contentContainerStyle, { minHeight }]
        }
        maintainVisibleContentPosition={
          keepsPosition ? keptPosition : undefined
        }
        scrollEventThrottle={100}
        onContentSizeChange={(_width, extent) => {
          viewport.update({ extent });
        }}
        onLayout={({ nativeEvent }) => {
          viewport.update({ height: nativeEvent.layout.height });
        }}
        onScroll={({ nativeEvent }) => {
          viewport.update({
            offset: nativeEvent.contentOffset.y,
            height: nativeEvent.layoutMeasurement.height,
          });
        }}>
        {children}
      </ScrollView>
    </ReaderViewportContext>
  );
}

// The sanitized document in an isolated WebKit view: no page JavaScript, non-persistent data,
// no link previews, and every navigation cancelled. A chosen link goes to the confirmation.
// The view stays hidden behind a placeholder until its first layout is measured. Blocked remote
// images within one viewport of the visible range are reported as they come near. The mounted
// document takes the reader's Message Zoom in place, keeping its selection and the text being read
// where it is, and, with `fit`, shrinks a wider document to the view's width.
function RichDocument({
  rich,
  zoom,
  fit,
  onChoose,
  onFailure,
  onNear,
}: {
  readonly rich: NonNullable<MessagePresentation['rich']>;
  readonly zoom: number;
  readonly fit: boolean;
  readonly onChoose: (link: BodyLink) => void;
  readonly onFailure: () => void;
  readonly onNear: (urls: readonly string[]) => void;
}) {
  const colors = usePalette();
  const { t } = useLocalization();
  // The laid-out width; a later different width lays the document out and measures it again.
  const [width, setWidth] = useState<number>();
  // oxlint-disable-next-line react/hook-use-state -- This mounted navigation keeps its original source.
  const [source] = useState(() => {
    const html = labelImagePlaceholders(
      rich.initialDocument,
      t('messageBody.imageNotLoaded'),
    );
    return { html: fit ? fittedDocument(html) : html };
  });
  const container = useRef<View>(null);
  const viewport = use(ReaderViewportContext);
  const [layout, setLayout] = useState(0);
  // The shown view's `layout`, advanced as soon as it is replaced so its late events are ignored.
  const live = useRef(0);
  const [height, setHeight] = useState<number>();
  const [contentWidth, setContentWidth] = useState(0);
  const [positions, setPositions] = useState<
    ReturnType<typeof decodeRemoteImagePositions>
  >([]);
  // How far the view has scrolled inside its document, and the check it reruns.
  const inner = useRef(0);
  // The reader offset to restore once a refit's or a zoom change's new height lays out.
  const anchor = useRef<number>(undefined);
  useLayoutEffect(() => {
    if (anchor.current !== undefined) {
      viewport?.scrollTo(anchor.current);
      anchor.current = undefined;
    }
  });
  const near = useRef<() => void>(undefined);
  // fallow-ignore-start code-duplication -- iPhone and iPad keep the same view-replacement guards: the apps share no UI package.
  // An outgoing document, such as one replaced by a Fit Wide Messages change, withdraws its images.
  const withdraw = useRef(onNear);
  useEffect(() => {
    withdraw.current = onNear;
  });
  useEffect(
    () => () => {
      withdraw.current([]);
    },
    [],
  );
  useEffect(() => {
    if (
      viewport === undefined ||
      height === undefined ||
      positions.length === 0
    ) {
      return undefined;
    }
    let active = true;
    let measurement = 0;
    // The view this render shows, even when the effect runs after a resize replaced it.
    const shown = layout;
    const request = () => {
      if (live.current !== shown) {
        return;
      }
      measurement += 1;
      const revision = measurement;
      const { offset, height: visible } = viewport.get();
      const content = viewport.content();
      if (content === undefined || content === null) {
        return;
      }
      container.current?.measureLayout(content, (_left, top) => {
        if (!active || revision !== measurement || live.current !== shown) {
          return;
        }
        // A document taller than its view scrolls inside it; only images inside the view count.
        const start = top - inner.current;
        const bottom = top + Math.min(height, heightCap);
        const urls = positions
          .filter((position) => {
            const upper = Math.max(start + position.top, top);
            const lower = Math.min(start + position.bottom, bottom);
            return (
              upper < lower &&
              lower >= offset - visible &&
              upper <= offset + 2 * visible
            );
          })
          .flatMap(({ index }) => rich.remote.images[index] ?? []);
        onNear(urls);
      });
    };
    request();
    near.current = request;
    const unsubscribe = viewport.subscribe(request);
    return () => {
      active = false;
      near.current = undefined;
      unsubscribe();
    };
  }, [viewport, height, positions, rich, onNear, layout]);
  // Wider content, such as unwrappable text, scrolls sideways inside the view.
  const wide = width !== undefined && contentWidth > width;
  const choose = ({ url, navigationType }: ShouldStartLoadRequest) => {
    if (url === 'about:blank') {
      return navigationType === 'other';
    }
    if (navigationType === 'click') {
      const link = messageLinkAt(rich.links, url);
      if (link !== undefined) {
        onChoose(link);
      }
    }
    return false;
  };
  return (
    <View
      ref={container}
      onLayout={({ nativeEvent }: LayoutChangeEvent) => {
        const next = Math.round(nativeEvent.layout.width);
        if (width !== undefined && width !== next) {
          // The replacement view reports its images afresh; the old ones are withdrawn.
          live.current += 1;
          inner.current = 0;
          onNear([]);
          setHeight(undefined);
          setLayout(live.current);
        }
        setWidth(next);
      }}>
      {height === undefined ? (
        <ActivityIndicator accessibilityLabel={t('messageBody.opening')} />
      ) : null}
      {
        <WebView
          key={layout}
          // fallow-ignore-end code-duplication
          accessibilityLabel={t('messageBody.message')}
          allowsInlineMediaPlayback={false}
          allowsLinkPreview={false}
          cacheEnabled={false}
          // An array: the macOS wrapper passes the prop through, and React Native macOS 0.83 reads
          // a string where the native view expects an array, which crashes the app.
          dataDetectorTypes={['none']}
          incognito
          javaScriptCanOpenWindowsAutomatically={false}
          javaScriptEnabled={false}
          mediaPlaybackRequiresUserAction
          onContentProcessDidTerminate={onFailure}
          onContentSizeChange={(event: WebViewEvent): void => {
            const measured = decodeMessageContentSize(event.nativeEvent);
            if (measured === undefined || layout !== live.current) {
              return;
            }
            const apply = () => {
              setPositions(decodeRemoteImagePositions(event.nativeEvent));
              setHeight(measured.height);
              setContentWidth(measured.width);
            };
            const shift = decodeMessageFitShift(event.nativeEvent);
            const content = viewport?.content();
            if (
              shift === 0 ||
              height === undefined ||
              viewport === undefined ||
              !content
            ) {
              apply();
              return;
            }
            // A refit or a zoom change to a new scale keeps the text at the top of the reader in place.
            container.current?.measureLayout(content, (_left, top) => {
              if (layout !== live.current) {
                return;
              }
              const read = viewport.get().offset - top;
              if (read >= 0 && read < Math.min(height, heightCap)) {
                const next =
                  top +
                  Math.max(
                    0,
                    Math.min(
                      read + shift,
                      Math.min(measured.height, heightCap),
                    ),
                  );
                if (measured.height === height) {
                  viewport.scrollTo(next);
                } else {
                  anchor.current = next;
                }
              }
              apply();
            });
          }}
          onError={onFailure}
          onShouldStartLoadWithRequest={choose}
          // fallow-ignore-start code-duplication -- iPhone and iPad keep the same view-replacement guards: the apps share no UI package.
          onScroll={({ nativeEvent }) => {
            if (layout === live.current) {
              inner.current = nativeEvent.contentOffset.y;
              near.current?.();
            }
          }}
          // Every URL reaches `choose`; the wrapper would otherwise open unlisted origins itself.
          originWhitelist={['*']}
          // Without bounce, the view keeps only sideways wheel scrolling; vertical scrolling of a
          // normal-height document goes to the reader.
          bounces={height !== undefined && height > heightCap}
          scrollEnabled={height !== undefined && (height > heightCap || wide)}
          setSupportMultipleWindows={false}
          source={source}
          nativeConfig={{
            props: {
              remoteImageUpdates: rich.remote.updates,
              messageZoom: zoom,
            },
          }}
          style={[
            styles.rich,
            {
              backgroundColor: colors.surfaceContent,
              height: Math.min(height ?? 1, heightCap),
            },
            height === undefined ? styles.hidden : undefined,
          ]}
          // fallow-ignore-end code-duplication
        />
      }
    </View>
  );
}

export function Presentation({
  presentation,
  onChoose,
  onCopy,
  onFailure,
  onNear,
  onLoadImages,
}: {
  readonly presentation: MessagePresentation;
  readonly onChoose: (link: BodyLink) => void;
  readonly onCopy: (link: BodyLink) => void;
  readonly onFailure: () => void;
  readonly onNear: (urls: readonly string[]) => void;
  // Present while this presentation still needs consent to load its remote images.
  readonly onLoadImages: (() => void) | undefined;
}) {
  const colors = usePalette();
  const { t } = useLocalization();
  const { rich, readable } = presentation;
  const zoom = useShownZoom();
  const fit = useFitWideMessages();
  // A new source gets a new native view; remote-image node changes keep this navigation.
  const [navigation, setNavigation] = useState(() => ({
    document: rich?.initialDocument,
    key: 0,
  }));
  let current = navigation;
  if (navigation.document !== rich?.initialDocument) {
    current = { document: rich?.initialDocument, key: navigation.key + 1 };
    setNavigation(current);
  }
  const richKey = current.key;
  // Keep only the failed document's identity so its HTML and inline bytes can be released.
  const [failed, setFailed] = useState<number>();
  useShowsFormatted(rich !== undefined && failed !== richKey);
  const offered =
    onLoadImages !== undefined &&
    rich !== undefined &&
    failed !== richKey &&
    rich.remote.pending.length > 0;
  let notice: ReactNode = null;
  if (offered) {
    notice = (
      <Notice
        icon="photo"
        message={t('messageBody.remoteImages')}>
        <Action
          label={t('messageBody.loadImages')}
          onPress={onLoadImages}
        />
      </Notice>
    );
  } else if (readable.hidesImages) {
    notice = (
      <Text style={[styles.secondary, { color: colors.textSecondary }]}>
        {t('messageBody.images')}
      </Text>
    );
  }
  return (
    <>
      {notice}
      {rich === undefined || failed === richKey ? (
        <ReadableText
          readable={readable}
          onChoose={onChoose}
          onCopy={onCopy}
        />
      ) : (
        <>
          <RichDocument
            key={`${richKey}:${fit}`}
            rich={rich}
            zoom={zoom / 100}
            fit={fit}
            onNear={onNear}
            onChoose={onChoose}
            onFailure={() => {
              setFailed(richKey);
              onFailure();
            }}
          />
          <MessageLinks
            links={rich.links}
            onChoose={onChoose}
            onCopy={onCopy}
          />
        </>
      )}
    </>
  );
}

export const fileSize = (
  t: Translate,
  format: Intl.NumberFormat,
  bytes: number,
) => {
  if (bytes < 1024) {
    return t('attachment.bytes', { count: bytes, size: format.format(bytes) });
  }
  return bytes < 1024 * 1024
    ? t('attachment.kilobytes', { size: format.format(bytes / 1024) })
    : t('attachment.megabytes', {
        size: format.format(bytes / (1024 * 1024)),
      });
};

// `bytes` in the unit `fileSize` shows `of` in, without the unit: the 1.9 of "1.9 of 3.1 MB".
export const sizeAmount = (
  format: Intl.NumberFormat,
  bytes: number,
  of: number,
) => {
  if (of < 1024) {
    return format.format(bytes);
  }
  return format.format(bytes / (of < 1024 * 1024 ? 1024 : 1024 * 1024));
};

const attachmentStatus = (
  t: Translate,
  state: ReceivedAttachment['state'],
  provider: string | undefined,
) => {
  if (state.kind === 'downloading') {
    return t('attachment.downloading');
  }
  if (state.kind === 'oversized') {
    return t('attachment.oversized');
  }
  // An IMAP connection's copy names its mail server, not a provider.
  return state.kind === 'unavailable'
    ? t(
        `attachment.${state.reason}`,
        provider === undefined ? { context: 'imap' } : { provider },
      )
    : undefined;
};

// A Downloaded Attachment as a Draft can copy it, through its mailbox's current generation.
export type SavedAttachment = NonNullable<
  ReturnType<GmailInbox['holdAttachmentFile']>
>;
// The Gmail, Microsoft or IMAP Inbox whose received attachments a reader shows.
type AttachmentSource = Pick<
  GmailInbox,
  | 'subscribe'
  | 'messageAttachments'
  | 'downloadAttachment'
  | 'cancelAttachment'
  | 'presentAttachment'
  | 'saveAttachmentCopy'
  | 'saveAttachmentToDownloads'
  | 'holdAttachmentFile'
>;
type SaveReply = Exclude<
  Awaited<ReturnType<AttachmentSource['saveAttachmentToDownloads']>>,
  Readonly<{ exists: string }>
>;
// Starts a new message with a Downloaded Attachment, where the reader can open a composer. The
// file is resolved only after leaving an open composer.
export const AttachContext = createContext<
  ((saved: () => Promise<SavedAttachment | undefined>) => void) | undefined
>(undefined);

// One received attachment: its name and size, and what can be done with it now.
function AttachmentRow({
  inbox,
  id,
  attachment,
  current,
  provider,
}: {
  readonly inbox: AttachmentSource;
  readonly id: string;
  readonly attachment: ReceivedAttachment;
  // The mailbox provider's name, which status copy refers to; an IMAP mail server has none.
  readonly provider: string | undefined;
  // False once native input from a previous reader arrives after the message changed.
  readonly current: () => boolean;
}) {
  const colors = usePalette();
  const attach = use(AttachContext);
  const report = use(SaveOutcomeContext);
  const downloads = use(DownloadsContext);
  const window = useWindowIdentifier();
  const anchor = useRef<View>(null);
  const asking = useRef<ReturnType<typeof askInSheet>>(undefined);
  // Leaving the reader withdraws a name-collision question still open.
  useLayoutEffect(
    () => () => {
      asking.current?.retire();
    },
    [],
  );
  const { t, settings } = useLocalization();
  const sizeFormat = useMemo(
    () => new Intl.NumberFormat(settings.locale, { maximumFractionDigits: 1 }),
    [settings.locale],
  );
  const { locator, name, size, state } = attachment;
  const status = attachmentStatus(t, state, provider);
  let actions: ReactNode = null;
  let menu: readonly MenuSection[] = [];
  if (state.kind === 'available') {
    actions = (
      <Action
        label={t('attachment.downloadAction')}
        accessibilityLabel={t('attachment.downloadLabel', { name })}
        onPress={() => {
          if (current()) {
            void inbox.downloadAttachment(id, locator);
          }
        }}
      />
    );
  } else if (state.kind === 'downloading') {
    actions = (
      <Action
        label={t('common.cancel')}
        accessibilityLabel={t('attachment.cancelLabel', { name })}
        onPress={() => {
          if (current()) {
            inbox.cancelAttachment(id, locator);
          }
        }}
      />
    );
  } else if (state.kind === 'downloaded') {
    const open = () => {
      if (current()) {
        void inbox.presentAttachment(id, locator, 'open');
      }
    };
    const share = () => {
      if (current()) {
        void inbox.presentAttachment(id, locator, 'share');
      }
    };
    // A file saved before the mailbox generation changed is downloaded again first.
    const attachNew = () => {
      if (current()) {
        attach?.(async () => {
          if (!current()) {
            return undefined;
          }
          await inbox.downloadAttachment(id, locator);
          return current() ? inbox.holdAttachmentFile(id, locator) : undefined;
        });
      }
    };
    // Tells the reader what a save did; it drops a result once it stopped showing the message. A
    // copy saved in Downloads lets this Profile save there directly from then on.
    const settle = (
      shown: (outcome: SaveOutcome) => void,
      saved: SaveReply,
    ) => {
      if (saved === 'failed' || 'failedIn' in saved) {
        const folder = saved === 'failed' ? undefined : saved.failedIn;
        shown({ kind: 'failed', name, folder });
        return;
      }
      if (saved.downloads === true) {
        downloads?.remember();
      }
      shown({ kind: 'saved', copy: saved });
    };
    // Saves a copy where the person chooses, saying nothing when they cancel.
    const save = () => {
      if (!current() || report === undefined) {
        return;
      }
      const shown = report();
      // The save panel opens on the key window, and a context menu also opens in one that is not.
      windowHost()?.focusWindow(window);
      void (async () => {
        const saved = await inbox.saveAttachmentCopy(id, locator);
        if (saved !== 'cancelled') {
          settle(shown, saved);
        }
      })();
    };
    // Asks what to do with a name already in Downloads: Keep Both, the default, or Replace saves
    // the copy; Cancel, or leaving the message, saves nothing and says nothing.
    const resolveCollision = async (folder: string) => {
      asking.current?.retire();
      if (!current()) {
        return undefined;
      }
      const asked = askInSheet(anchor.current, {
        title: t('attachment.exists', { name }),
        detail: t('attachment.existsIn', { folder }),
        buttons: [
          t('attachment.keepBoth'),
          t('attachment.replace'),
          t('common.cancel'),
        ],
      });
      asking.current = asked;
      const choice = await asked.answer;
      if (asking.current !== asked || (choice !== 0 && choice !== 1)) {
        return undefined;
      }
      asking.current = undefined;
      if (!current()) {
        return undefined;
      }
      const saved = await inbox.saveAttachmentToDownloads(
        id,
        locator,
        choice === 0 ? 'downloadsKeepBoth' : 'downloadsReplace',
      );
      return saved !== 'failed' && 'exists' in saved ? 'failed' : saved;
    };
    const saveToDownloads = () => {
      if (!current() || report === undefined) {
        return;
      }
      const shown = report();
      void (async () => {
        const first = await inbox.saveAttachmentToDownloads(
          id,
          locator,
          'downloads',
        );
        const saved =
          first !== 'failed' && 'exists' in first
            ? await resolveCollision(first.exists)
            : first;
        if (saved !== undefined) {
          settle(shown, saved);
        }
      })();
    };
    menu = [
      {
        items: [
          {
            key: 'quickLook',
            title: t('contextMenu.quickLook'),
            symbol: 'eye',
            run: open,
          },
        ],
      },
      ...(report === undefined
        ? []
        : [
            {
              items: [
                ...(downloads?.remembered === true
                  ? [
                      {
                        key: 'saveToDownloads',
                        title: t('attachment.saveToDownloads'),
                        symbol: 'arrow.down.circle',
                        run: saveToDownloads,
                      },
                    ]
                  : []),
                {
                  key: 'saveAs',
                  title: t('attachment.saveAs'),
                  symbol: 'square.and.arrow.down',
                  run: save,
                },
              ],
            },
          ]),
      {
        items: [
          {
            key: 'share',
            title: t('contextMenu.share'),
            symbol: 'square.and.arrow.up',
            run: share,
          },
        ],
      },
    ];
    actions = (
      <>
        <Action
          label={t('attachment.open')}
          accessibilityLabel={t('attachment.openLabel', { name })}
          onPress={open}
        />
        <Action
          label={t('attachment.share')}
          accessibilityLabel={t('attachment.shareLabel', { name })}
          onPress={share}
        />
        {attach === undefined ? null : (
          <Action
            label={t('attachment.attachToNew')}
            accessibilityLabel={t('attachment.attachToNewLabel', { name })}
            onPress={attachNew}
          />
        )}
      </>
    );
  } else if (state.kind === 'unavailable') {
    actions =
      state.reason === 'missing' ? null : (
        <Action
          label={t('common.retry')}
          accessibilityLabel={t('attachment.retryLabel', { name })}
          onPress={() => {
            if (current()) {
              void inbox.downloadAttachment(id, locator);
            }
          }}
        />
      );
  }
  return (
    <ContextMenu sections={menu}>
      <View
        ref={anchor}
        style={[styles.attachment, { backgroundColor: colors.fillQuiet }]}>
        <SFSymbol
          name="doc"
          color={colors.textSecondary}
        />
        <View style={styles.attachmentText}>
          <View
            accessible
            accessibilityRole="text"
            accessibilityLabel={name}>
            <Text
              style={[styles.attachmentName, { color: colors.textPrimary }]}>
              {name}
            </Text>
          </View>
          <Text style={[styles.secondary, { color: colors.textSecondary }]}>
            {fileSize(t, sizeFormat, size)}
          </Text>
          {status === undefined ? null : (
            <Text
              accessibilityLiveRegion="polite"
              style={[styles.secondary, { color: colors.textSecondary }]}>
              {status}
            </Text>
          )}
          <View style={styles.actions}>{actions}</View>
        </View>
      </View>
    </ContextMenu>
  );
}

// A message can carry thousands of parts, so rows render in bounded batches.
const attachmentBatch = 20;

// The opened message's received attachments. Listing them downloads nothing; each downloads
// only when asked, and opens or shares through the system.
export function ReceivedAttachments({
  inbox,
  id,
  current,
  provider,
}: {
  readonly inbox: AttachmentSource;
  readonly id: string;
  readonly current: () => boolean;
  readonly provider: string | undefined;
}) {
  const colors = usePalette();
  const { t } = useLocalization();
  const attachments = useSyncExternalStore(inbox.subscribe, () =>
    inbox.messageAttachments(id),
  );
  // The expansion belongs to one Inbox and message; Gmail IDs repeat across mailboxes.
  const [expanded, setExpanded] = useState({
    inbox,
    id,
    count: attachmentBatch,
  });
  const shown =
    expanded.inbox === inbox && expanded.id === id
      ? expanded.count
      : attachmentBatch;
  if (attachments === undefined || attachments.length === 0) {
    return null;
  }
  return (
    <View style={[styles.attachments, { borderTopColor: colors.separator }]}>
      <Text
        accessibilityRole="header"
        style={[styles.secondary, { color: colors.textSecondary }]}>
        {t('attachment.count', { count: attachments.length })}
      </Text>
      <View style={styles.attachmentList}>
        {attachments.slice(0, shown).map((attachment) => (
          <AttachmentRow
            key={attachment.locator}
            inbox={inbox}
            id={id}
            attachment={attachment}
            current={current}
            provider={provider}
          />
        ))}
      </View>
      {attachments.length > shown ? (
        <Action
          label={t('attachment.more', {
            count: Math.min(attachmentBatch, attachments.length - shown),
          })}
          accessibilityLabel={t('attachment.moreLabel', {
            count: attachments.length - shown,
          })}
          onPress={() => {
            setExpanded({ inbox, id, count: shown + attachmentBatch });
          }}
        />
      ) : null}
    </View>
  );
}

// The opened Gmail or IMAP message's body, from this device or downloaded on demand. Remote
// Message Content follows the connection's policy, attachments download on request, and links
// open only after the person confirms the destination shown here.
// A body that cannot be shown: the reason's sentence, and Try Again unless the message is gone.
export function BodyUnavailable({
  reason,
  provider,
  onTryAgain,
}: {
  readonly reason: Extract<
    MessageBodyState | ImapBodyState,
    { kind: 'unavailable' }
  >['reason'];
  readonly provider: string | undefined;
  readonly onTryAgain: () => void;
}) {
  const colors = usePalette();
  const { t } = useLocalization();
  // A download that could not happen says "this Mac", as the frame does.
  const sentence =
    reason === 'download' || reason === 'imap-download'
      ? t(`messageBody.${reason}`, { provider, context: 'mac' })
      : t(`messageBody.${reason}`, { provider });
  return (
    <View style={[styles.banner, { backgroundColor: colors.fillQuiet }]}>
      <AnnouncedAlert style={[styles.secondary, { color: colors.textPrimary }]}>
        {sentence}
      </AnnouncedAlert>
      {reason === 'missing' || reason === 'imap-missing' ? null : (
        <Button
          label={t('common.retry')}
          onPress={onTryAgain}
        />
      )}
    </View>
  );
}

export function MessageBody({
  inbox,
  id,
  subject,
  connection,
  message,
}: {
  readonly inbox: GmailInbox | ImapInbox;
  readonly id: string;
  // Read by an explicitly requested summary with the body.
  readonly subject?: string | undefined;
  // The Mailbox Connection whose remote content policy applies.
  readonly connection?: string | undefined;
  // The message's sender and arrival, which its Unsubscribe banner names and dates from.
  readonly message?: Parameters<typeof UnsubscribeBanner>[0]['sender'] &
    Readonly<{ receivedAt: number }>;
}) {
  const colors = usePalette();
  const { t } = useLocalization();
  const provider = useProviderName();
  // oxlint-disable-next-line react/hook-use-state -- This immutable reader identity has no setter.
  const [reader] = useState(() => Symbol('message reader'));
  // An IMAP connection's copy names its mail server, not a provider.
  const imap = 'openFolder' in inbox;
  const remoteImages = useRemoteImages({
    inbox,
    id,
    reader,
    connection,
    current,
  });
  const body = useSyncExternalStore(inbox.subscribe, () =>
    inbox.messageBody(id, reader),
  );
  const confirm = use(LinkConfirmationContext);
  // The message this reader shows, cleared as soon as it changes or closes, so input queued for a
  // previous message is recognized before any passive cleanup runs.
  const showing = useRef<{
    readonly inbox: GmailInbox | ImapInbox;
    readonly id: string;
  }>(undefined);
  useLayoutEffect(() => {
    showing.current = { inbox, id };
    return () => {
      showing.current = undefined;
    };
  }, [inbox, id]);
  const printAnchor = useRef<View>(null);
  useOffersPrint({
    body,
    subject,
    message,
    anchor: printAnchor,
    showing,
    inbox,
    id,
  });
  useEffect(() => {
    const release = inbox.retainMessage(id, reader);
    void inbox.readMessage(id);
    return release;
  }, [inbox, id, reader]);
  // A replaced or closed body discards a confirmation chosen in it.
  useEffect(() => {
    if (body?.kind !== 'ready') {
      return undefined;
    }
    return () => {
      confirm?.(withoutLinkFrom(inbox, id));
    };
  }, [body, confirm, inbox, id]);

  if (body === undefined || body.kind === 'loading') {
    return (
      <View style={styles.downloading}>
        <View
          accessible
          accessibilityLabel={t('messageBody.downloading')}
          accessibilityRole="progressbar"
          style={styles.status}>
          <ActivityIndicator />
          <Text style={[styles.secondary, { color: colors.textSecondary }]}>
            {t('messageBody.downloading')}
          </Text>
        </View>
        {/* Static lines where the body will appear, so Reduce Motion has nothing to stop. */}
        {(['100%', '92%', '97%', '63%'] as const).map((width) => (
          <View
            key={width}
            style={[
              styles.placeholder,
              { width, backgroundColor: colors.fillQuiet },
            ]}
          />
        ))}
      </View>
    );
  }

  // fallow-ignore-start code-duplication -- Mobile keeps its own copy: the apps share no UI package.
  if (body.kind === 'unavailable') {
    return (
      <BodyUnavailable
        reason={body.reason}
        provider={provider}
        onTryAgain={() => {
          void inbox.readMessage(id);
        }}
      />
    );
  }
  // fallow-ignore-end code-duplication

  // Native input can be queued before the owner changes and delivered afterward, so a stale
  // choice shows nothing.
  function current() {
    return (
      showing.current?.inbox === inbox &&
      showing.current.id === id &&
      inbox.messageBody(id, reader) === body
    );
  }
  return (
    <View
      ref={printAnchor}
      collapsable={false}
      style={styles.body}>
      <AssistanceRow>
        <MessageSummary
          source={inbox}
          id={id}
          subject={subject}
          body={body.presentation.readable}
        />
        <MessageTranslation
          source={inbox}
          id={id}
          body={body.presentation.readable}
        />
      </AssistanceRow>
      {message === undefined ? null : (
        <UnsubscribeBanner
          inbox={inbox}
          id={id}
          sender={message}
          receivedAt={message.receivedAt}
        />
      )}
      <InvitationCard
        inbox={inbox}
        id={id}
        connection={connection}
        current={current}
      />
      <Presentation
        onCopy={(link) => {
          if (current()) {
            Clipboard.setString(link.href);
          }
        }}
        presentation={body.presentation}
        onNear={remoteImages.handleNear}
        onLoadImages={remoteImages.handleLoadImages}
        onFailure={() => {
          if (current()) {
            inbox.discardRichMessage(id, body.presentation, reader);
          }
        }}
        onChoose={(link) => {
          if (current()) {
            confirm?.({ inbox, id, link, current, subscribe: inbox.subscribe });
          }
        }}
      />
      <ReceivedAttachments
        inbox={inbox}
        id={id}
        current={current}
        provider={imap ? undefined : provider}
      />
    </View>
  );
}

// The reader's Summarize and Translate row. While neither can run, it takes no place, so the body
// keeps the reader's 16pt rhythm beneath the message header.
export function AssistanceRow({ children }: { readonly children: ReactNode }) {
  const assistance = use(AssistanceContext);
  const translation = use(TranslationContext);
  return assistance === undefined && translation === undefined ? null : (
    <View style={styles.assistance}>{children}</View>
  );
}
