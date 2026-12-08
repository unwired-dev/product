#import <React/RCTBridgeModule.h>
#import <React/RCTConvert.h>
#import <React/RCTEventEmitter.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import <WebKit/WebKit.h>
#if UNWIRED_NATIVE_TESTING
#import <React/RCTSurfacePresenterStub.h>
#endif

// The Commands… menu item, Command-K, tells the key window's JavaScript to open its Command Palette;
// View's hidden Move to…, V, opens it at Move to…'s folder choice.
NSNotificationName const UnwiredOpenCommandPalette = @"UnwiredOpenCommandPalette";
// View › Refresh, Command-R, tells the key window's JavaScript to synchronize its Inbox.
NSNotificationName const UnwiredRefresh = @"UnwiredRefresh";
// View › Zoom In, Zoom Out and Actual Size tell the key window's JavaScript to zoom its open message.
NSNotificationName const UnwiredZoom = @"UnwiredZoom";
// File › Print…, Command-P, tells an Inbox window's JavaScript to print its open message.
NSNotificationName const UnwiredPrint = @"UnwiredPrint";
// View › Next Message (J) and Previous Message (K) tell an Inbox window's JavaScript to open the
// message row below or above its selected one.
NSNotificationName const UnwiredMoveSelection = @"UnwiredMoveSelection";
// Shift-Down and Shift-Up, View's hidden Extend Selection, tell an Inbox window's JavaScript to
// select the message row below or above the last one it selected.
NSNotificationName const UnwiredExtendSelection = @"UnwiredExtendSelection";
// Escape, which the app takes from its key events, tells a selecting Inbox window's JavaScript to end selecting.
NSNotificationName const UnwiredClearSelection = @"UnwiredClearSelection";
// Edit's hidden Archive, Delete and Pin tell an Inbox window's JavaScript to organize its open
// message.
NSNotificationName const UnwiredOrganize = @"UnwiredOrganize";
// Edit › Select All, Command-A, outside text tells an Inbox window's JavaScript to select every
// listed message.
NSNotificationName const UnwiredSelectAll = @"UnwiredSelectAll";
// Command-1, View's hidden All Inboxes, tells an Inbox window's JavaScript to show All Inboxes.
NSNotificationName const UnwiredAllInboxes = @"UnwiredAllInboxes";
// Command-F, Edit's hidden Search, tells an Inbox window's JavaScript to focus its search field.
NSNotificationName const UnwiredSearch = @"UnwiredSearch";
// Help › Keyboard Shortcuts tells an Inbox window's JavaScript to open its Keyboard Shortcuts sheet.
NSNotificationName const UnwiredShortcuts = @"UnwiredShortcuts";
// File's hidden Reply (R), Reply All (Shift-R) and Forward (F) tell an Inbox window's JavaScript to
// respond to its open message.
NSNotificationName const UnwiredRespond = @"UnwiredRespond";
// File › New Message, Command-N, tells an Inbox window's JavaScript to start a Draft.
NSNotificationName const UnwiredNewMessage = @"UnwiredNewMessage";
// Edit › Undo, Command-Z, tells an Inbox window's JavaScript to undo its last organizing action.
NSNotificationName const UnwiredUndo = @"UnwiredUndo";
// Command-Return, File's hidden Send, tells a window's JavaScript to send its open Draft.
NSNotificationName const UnwiredSendDraft = @"UnwiredSendDraft";
// Format › Increase Indent and Decrease Indent tell a composer body's JavaScript to nest its
// selected list items.
NSNotificationName const UnwiredIndent = @"UnwiredIndent";
// Closing a window whose composer holds unsaved edits asks its JavaScript first.
NSNotificationName const UnwiredWindowShouldClose = @"UnwiredWindowShouldClose";

// The windows whose composer holds edits that closing them would lose.
static NSMutableSet<NSString *> *guardedWindows(void)
{
  static NSMutableSet<NSString *> *windows;
  static dispatch_once_t once;
  dispatch_once(&once, ^{ windows = [NSMutableSet set]; });
  return windows;
}

// Called on the main thread by the window and application delegates.
BOOL UnwiredCloseGuarded(NSString *identifier)
{
  return identifier != nil && [guardedWindows() containsObject:identifier];
}

// Each Inbox window's Mail Profile, which AppKit saves with its restorable state.
static NSMutableDictionary<NSString *, NSString *> *windowProfiles(void)
{
  static NSMutableDictionary<NSString *, NSString *> *profiles;
  static dispatch_once_t once;
  dispatch_once(&once, ^{ profiles = [NSMutableDictionary dictionary]; });
  return profiles;
}

NSString *UnwiredWindowProfile(NSString *identifier)
{
  return identifier == nil ? nil : windowProfiles()[identifier];
}

// A restored window keeps its Profile even if it quits before its JavaScript reports one. A nil
// Profile forgets the window's, as closing it does.
void UnwiredRecordWindowProfile(NSString *identifier, NSString *profile)
{
  if (identifier != nil) windowProfiles()[identifier] = profile;
}

// The Inbox windows whose reader shows formatted mail, which View's zoom items zoom.
static NSMutableSet<NSString *> *zoomableWindows(void)
{
  static NSMutableSet<NSString *> *windows;
  static dispatch_once_t once;
  dispatch_once(&once, ^{ windows = [NSMutableSet set]; });
  return windows;
}

BOOL UnwiredMessageZoomable(NSString *identifier)
{
  return identifier != nil && [zoomableWindows() containsObject:identifier];
}

// The Inbox windows whose reader can print its open message, which File › Print… prints.
static NSMutableSet<NSString *> *printableWindows(void)
{
  static NSMutableSet<NSString *> *windows;
  static dispatch_once_t once;
  dispatch_once(&once, ^{ windows = [NSMutableSet set]; });
  return windows;
}

BOOL UnwiredMessagePrintable(NSString *identifier)
{
  return identifier != nil && [printableWindows() containsObject:identifier];
}

// The Inbox windows selecting messages in their list, whose Escape ends selecting.
static NSMutableSet<NSString *> *selectingWindows(void)
{
  static NSMutableSet<NSString *> *windows;
  static dispatch_once_t once;
  dispatch_once(&once, ^{ windows = [NSMutableSet set]; });
  return windows;
}

BOOL UnwiredInboxSelecting(NSString *identifier)
{
  return identifier != nil && [selectingWindows() containsObject:identifier];
}

// One printed message: an offscreen WebKit view lays out the page JavaScript prepared, then the
// system print panel prints it as a sheet on the window, or, for Export as PDF…, it is saved as a
// PDF where the save panel chose. The page loads nothing: its own policy allows only inline styles
// and data images, the view runs no page JavaScript, keeps no data and cancels every navigation
// after the page itself.
@interface UnwiredMessagePrint : NSObject <WKNavigationDelegate>
@end

@implementation UnwiredMessagePrint {
  WKWebView *_view;
  NSWindow *_window;
  NSString *_title;
  // Where Export as PDF… saves the page; nil when it prints.
  NSURL *_destination;
  RCTPromiseResolveBlock _resolve;
  RCTPromiseRejectBlock _reject;
}

// The print panel does not retain its delegate.
static NSMutableSet<UnwiredMessagePrint *> *openPrints(void)
{
  static NSMutableSet<UnwiredMessagePrint *> *prints;
  static dispatch_once_t once;
  dispatch_once(&once, ^{ prints = [NSMutableSet set]; });
  return prints;
}

+ (void)print:(NSString *)html title:(NSString *)title destination:(NSURL *)destination
       window:(NSWindow *)window resolver:(RCTPromiseResolveBlock)resolve rejecter:(RCTPromiseRejectBlock)reject
{
  UnwiredMessagePrint *print = [UnwiredMessagePrint new];
  print->_window = window;
  print->_title = [title copy];
  print->_destination = destination;
  print->_resolve = resolve;
  print->_reject = reject;
  WKWebViewConfiguration *configuration = [WKWebViewConfiguration new];
  configuration.websiteDataStore = WKWebsiteDataStore.nonPersistentDataStore;
  configuration.defaultWebpagePreferences.allowsContentJavaScript = NO;
  configuration.mediaTypesRequiringUserActionForPlayback = WKAudiovisualMediaTypeAll;
  // The width between the default margins of the person's paper.
  NSPrintInfo *info = NSPrintInfo.sharedPrintInfo;
  CGFloat width = info.paperSize.width - info.leftMargin - info.rightMargin;
  print->_view = [[WKWebView alloc] initWithFrame:NSMakeRect(0, 0, MAX(width, 1), 1) configuration:configuration];
  print->_view.appearance = [NSAppearance appearanceNamed:NSAppearanceNameAqua];
  print->_view.navigationDelegate = print;
  [openPrints() addObject:print];
  [print->_view loadHTMLString:html baseURL:nil];
}

- (void)webView:(WKWebView *)webView decidePolicyForNavigationAction:(WKNavigationAction *)action
    decisionHandler:(void (^)(WKNavigationActionPolicy))decisionHandler
{
  BOOL page = action.navigationType == WKNavigationTypeOther && action.targetFrame.isMainFrame &&
      [action.request.URL.absoluteString isEqualToString:@"about:blank"];
  decisionHandler(page ? WKNavigationActionPolicyAllow : WKNavigationActionPolicyCancel);
}

- (void)webView:(WKWebView *)webView didFinishNavigation:(WKNavigation *)navigation
{
  // The window may have closed, or opened another sheet, while the page laid out; a PDF needs no
  // panel on it.
  if (_destination == nil && (!_window.isVisible || _window.attachedSheet != nil)) {
    [self finish:nil];
    return;
  }
  NSPrintInfo *info = [NSPrintInfo.sharedPrintInfo copy];
  info.horizontalPagination = NSPrintingPaginationModeFit;
  info.verticallyCentered = NO;
  // No header or footer with the page's internal address or a date, whatever the print settings.
  info.dictionary[NSPrintHeaderAndFooter] = @NO;
  if (_destination != nil) {
    info.jobDisposition = NSPrintSaveJob;
    info.dictionary[NSPrintJobSavingURL] = _destination;
  }
  NSPrintOperation *operation = [_view printOperationWithPrintInfo:info];
  // WebKit prints blank pages from a view that was never sized for printing.
  operation.view.frame = _view.bounds;
  // The subject names the job and a PDF saved from the panel.
  operation.jobTitle = _title;
  operation.showsPrintPanel = _destination == nil;
  operation.showsProgressPanel = _destination == nil;
  [operation runOperationModalForWindow:_window delegate:self
                         didRunSelector:@selector(printOperationDidRun:success:contextInfo:) contextInfo:NULL];
}

- (void)webView:(WKWebView *)webView didFailNavigation:(WKNavigation *)navigation withError:(NSError *)error
{
  [self finish:error];
}

- (void)webView:(WKWebView *)webView didFailProvisionalNavigation:(WKNavigation *)navigation withError:(NSError *)error
{
  [self finish:error];
}

- (void)webViewWebContentProcessDidTerminate:(WKWebView *)webView
{
  [self finish:[NSError errorWithDomain:WKErrorDomain code:WKErrorWebContentProcessTerminated userInfo:nil]];
}

// WebKit prints on its own thread, where AppKit may call this.
// A print the person cancelled succeeds; a PDF that was not written fails.
- (void)printOperationDidRun:(NSPrintOperation *)operation success:(BOOL)success contextInfo:(void *)contextInfo
{
  NSError *error = success || _destination == nil
      ? nil : [NSError errorWithDomain:NSCocoaErrorDomain code:NSFileWriteUnknownError userInfo:nil];
  dispatch_async(dispatch_get_main_queue(), ^{ [self finish:error]; });
}

- (void)finish:(NSError *)error
{
  if (_resolve == nil) return;
  if (error == nil) {
    _resolve(nil);
  } else {
    _reject(@"unavailable", nil, nil);
  }
  _resolve = nil;
  _reject = nil;
  _view.navigationDelegate = nil;
  [openPrints() removeObject:self];
}

@end

// Which of Decrease Indent and Increase Indent each composer body's selected list items allow.
static NSMutableDictionary<NSString *, NSArray<NSNumber *> *> *composerIndents(void)
{
  static NSMutableDictionary<NSString *, NSArray<NSNumber *> *> *indents;
  static dispatch_once_t once;
  dispatch_once(&once, ^{ indents = [NSMutableDictionary dictionary]; });
  return indents;
}

BOOL UnwiredComposerIndents(NSString *body, BOOL indent)
{
  return body != nil && [composerIndents()[body][indent ? 1 : 0] boolValue];
}

NSString *UnwiredGuardedWindow(void)
{
  for (NSWindow *window in NSApp.windows) {
    if (UnwiredCloseGuarded(window.identifier)) return window.identifier;
  }
  return nil;
}

// AppDelegate.mm opens each New Message window and folder choice sheet.
@protocol UnwiredComposerWindows
- (void)openComposerForDraft:(NSString *)draft profile:(NSString *)profile origin:(NSString *)origin;
- (void)openWindowWithProfile:(NSString *)profile draft:(NSString *)draft;
- (void)openFolderChoiceInWindow:(NSString *)identifier connection:(NSString *)connection profile:(NSString *)profile;
- (void)openBlockDomainInWindow:(NSString *)identifier sender:(NSDictionary *)sender;
- (void)fitSheet:(NSString *)identifier height:(double)height;
- (void)closeSheet:(NSString *)identifier;
- (NSString *)takeMailLink:(NSString *)identifier;
@end

#if UNWIRED_NATIVE_TESTING
// AppDelegate.mm writes the timing journeys' evidence.
@protocol UnwiredLifecycle
- (void)recordLifecycle:(NSString *)event extra:(NSDictionary *)extra;
- (void)observeMounts:(id<RCTSurfacePresenterObserver>)observer;
@end
#endif

@interface UnwiredCommands : RCTEventEmitter <RCTBridgeModule>
@end

#if UNWIRED_NATIVE_TESTING
@interface UnwiredCommands () <RCTSurfacePresenterObserver> {
  // The surface whose next mount shows the selection recordSelectionShown armed, or 0.
  NSInteger _selectionRootTag;
  BOOL _selectionLinkable;
  BOOL _observingMounts;
}
@end
#endif

@implementation UnwiredCommands
RCT_EXPORT_MODULE()

+ (BOOL)requiresMainQueueSetup { return YES; }
- (dispatch_queue_t)methodQueue { return dispatch_get_main_queue(); }
- (NSArray<NSString *> *)supportedEvents { return @[@"openCommandPalette", @"refresh", @"zoom", @"print", @"moveSelection", @"extendSelection", @"clearSelection", @"allInboxes", @"search", @"shortcuts", @"newMessage", @"undo", @"sendDraft", @"respond", @"organize", @"selectAll", @"indent", @"windowShouldClose", @"settingsClosed"]; }

- (void)startObserving
{
  [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(openCommandPalette:)
      name:UnwiredOpenCommandPalette object:nil];
  [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(refresh:)
      name:UnwiredRefresh object:nil];
  [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(zoom:)
      name:UnwiredZoom object:nil];
  [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(print:)
      name:UnwiredPrint object:nil];
  [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(moveSelection:)
      name:UnwiredMoveSelection object:nil];
  [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(extendSelection:)
      name:UnwiredExtendSelection object:nil];
  [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(clearSelection:)
      name:UnwiredClearSelection object:nil];
  [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(organize:)
      name:UnwiredOrganize object:nil];
  [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(selectAll:)
      name:UnwiredSelectAll object:nil];
  [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(allInboxes:)
      name:UnwiredAllInboxes object:nil];
  [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(search:)
      name:UnwiredSearch object:nil];
  [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(shortcuts:)
      name:UnwiredShortcuts object:nil];
  [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(respond:)
      name:UnwiredRespond object:nil];
  [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(newMessage:)
      name:UnwiredNewMessage object:nil];
  [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(undo:)
      name:UnwiredUndo object:nil];
  [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(sendDraft:)
      name:UnwiredSendDraft object:nil];
  [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(indent:)
      name:UnwiredIndent object:nil];
  [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(windowShouldClose:)
      name:UnwiredWindowShouldClose object:nil];
  [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(settingsClosed:)
      name:@"UnwiredSettingsClosed" object:nil];
}

- (void)stopObserving
{
  [NSNotificationCenter.defaultCenter removeObserver:self];
}

- (void)openCommandPalette:(NSNotification *)notification
{
  NSMutableDictionary *body = [NSMutableDictionary dictionaryWithObject:notification.object ?: @"" forKey:@"window"];
  // View's hidden Move to… (V) names the command whose choices the palette opens at.
  body[@"command"] = notification.userInfo[@"command"];
  [self sendEventWithName:@"openCommandPalette" body:body];
}

- (void)refresh:(NSNotification *)notification
{
  [self sendEventWithName:@"refresh" body:@{@"window": notification.object ?: @""}];
}

- (void)zoom:(NSNotification *)notification
{
  [self sendEventWithName:@"zoom" body:@{@"window": notification.object ?: @"",
      @"direction": notification.userInfo[@"direction"]}];
}

- (void)print:(NSNotification *)notification
{
  [self sendEventWithName:@"print" body:@{@"window": notification.object ?: @""}];
}

- (void)moveSelection:(NSNotification *)notification
{
  [self sendEventWithName:@"moveSelection" body:@{@"window": notification.object ?: @"",
      @"direction": notification.userInfo[@"direction"]}];
}

- (void)extendSelection:(NSNotification *)notification
{
  [self sendEventWithName:@"extendSelection" body:@{@"window": notification.object ?: @"",
      @"direction": notification.userInfo[@"direction"]}];
}

- (void)clearSelection:(NSNotification *)notification
{
  [self sendEventWithName:@"clearSelection" body:@{@"window": notification.object ?: @""}];
}

- (void)organize:(NSNotification *)notification
{
  [self sendEventWithName:@"organize" body:@{@"window": notification.object ?: @"",
      @"direction": notification.userInfo[@"direction"]}];
}

- (void)selectAll:(NSNotification *)notification
{
  [self sendEventWithName:@"selectAll" body:@{@"window": notification.object ?: @""}];
}

- (void)allInboxes:(NSNotification *)notification
{
  [self sendEventWithName:@"allInboxes" body:@{@"window": notification.object ?: @""}];
}

- (void)shortcuts:(NSNotification *)notification
{
  [self sendEventWithName:@"shortcuts" body:@{@"window": notification.object ?: @""}];
}

- (void)search:(NSNotification *)notification
{
  [self sendEventWithName:@"search" body:@{@"window": notification.object ?: @""}];
}

- (void)respond:(NSNotification *)notification
{
  [self sendEventWithName:@"respond" body:@{@"window": notification.object ?: @"",
      @"direction": notification.userInfo[@"direction"]}];
}

- (void)newMessage:(NSNotification *)notification
{
  [self sendEventWithName:@"newMessage" body:@{@"window": notification.object ?: @""}];
}

- (void)undo:(NSNotification *)notification
{
  [self sendEventWithName:@"undo" body:@{@"window": notification.object ?: @""}];
}

- (void)sendDraft:(NSNotification *)notification
{
  [self sendEventWithName:@"sendDraft" body:@{@"window": notification.object ?: @""}];
}

- (void)indent:(NSNotification *)notification
{
  [self sendEventWithName:@"indent" body:@{@"body": notification.object,
      @"direction": notification.userInfo[@"direction"]}];
}

- (void)windowShouldClose:(NSNotification *)notification
{
  [self sendEventWithName:@"windowShouldClose" body:@{@"window": notification.object ?: @"",
      @"quitting": notification.userInfo[@"quitting"] ?: @NO}];
}

- (void)settingsClosed:(NSNotification *)notification
{
  [self sendEventWithName:@"settingsClosed" body:notification.object];
}

// The control that had keyboard focus in each window when its Command Palette opened, which
// closing the palette hands focus back to: an Inbox row or button as well as a text field. Weak,
// so a closed window is forgotten; a removed control can live on in React Native's recycled views.
static NSMapTable<NSWindow *, NSView *> *savedResponders(void)
{
  static NSMapTable<NSWindow *, NSView *> *responders;
  static dispatch_once_t once;
  dispatch_once(&once, ^{ responders = [NSMapTable weakToWeakObjectsMapTable]; });
  return responders;
}

static NSWindow *windowNamed(NSString *identifier)
{
  for (NSWindow *window in NSApp.windows) {
    if ([window.identifier isEqualToString:identifier]) return window;
  }
  return nil;
}

RCT_EXPORT_METHOD(saveFocus:(NSString *)identifier)
{
  NSWindow *window = windowNamed(identifier);
  if (window == nil) return;
  // Forget an earlier opening's control, which a palette that left with its screen never restored:
  // React Native recycles a removed view into another place, which could otherwise get focus.
  [savedResponders() removeObjectForKey:window];
  NSResponder *responder = window.firstResponder;
  // A focused text field edits through the window's shared field editor; keep the field itself.
  if ([responder isKindOfClass:NSTextView.class] && ((NSTextView *)responder).isFieldEditor) {
    responder = (NSResponder *)((NSTextView *)responder).delegate;
  }
  if ([responder isKindOfClass:NSView.class]) {
    [savedResponders() setObject:(NSView *)responder forKey:window];
  }
}

// The composer marks its window while closing it would lose edits.
RCT_EXPORT_METHOD(guardClose:(NSString *)identifier guarded:(BOOL)guarded)
{
  if (guarded) {
    [guardedWindows() addObject:identifier];
  } else {
    [guardedWindows() removeObject:identifier];
  }
}

// A refused close also cancels any Quit waiting for this composer.
RCT_EXPORT_METHOD(finishClose:(NSString *)identifier allowed:(BOOL)allowed)
{
  if (!allowed) {
    [NSNotificationCenter.defaultCenter postNotificationName:@"UnwiredWindowCloseCancelled" object:identifier];
    return;
  }
  [guardedWindows() removeObject:identifier];
  NSWindow *window = windowNamed(identifier);
  // A window already closed, as when a New Message window's composer closed it first, has no content.
  if (window.contentViewController != nil) [window performClose:nil];
}

// Expand moves a composer's saved Draft into its own New Message window.
RCT_EXPORT_METHOD(openComposer:(NSString *)draft profile:(NSString *)profile origin:(NSString *)origin)
{
  [(id<UnwiredComposerWindows>)NSApp.delegate openComposerForDraft:draft profile:profile origin:origin];
}

// The `mailto:` link the Inbox window was opened for, once; null afterwards.
RCT_EXPORT_METHOD(takeMailLink:(NSString *)identifier resolver:(RCTPromiseResolveBlock)resolve rejecter:(RCTPromiseRejectBlock)reject)
{
  resolve([(id<UnwiredComposerWindows>)NSApp.delegate takeMailLink:identifier] ?: (id)kCFNull);
}

// A New Message window's Draft returns to a new Inbox window of its Mail Profile.
RCT_EXPORT_METHOD(openInbox:(NSString *)profile draft:(NSString *)draft)
{
  [(id<UnwiredComposerWindows>)NSApp.delegate openWindowWithProfile:profile draft:draft];
}

// Brings a window forward, as a New Message window's Draft returns to its Inbox window.
RCT_EXPORT_METHOD(focusWindow:(NSString *)identifier)
{
  NSWindow *window = windowNamed(identifier);
  [window deminiaturize:nil];
  [window makeKeyAndOrderFront:nil];
}

// Choose Folders… opens an IMAP connection's Spam and Trash choice as a sheet on the Inbox window.
RCT_EXPORT_METHOD(openFolderChoice:(NSString *)identifier connection:(NSString *)connection profile:(NSString *)profile)
{
  [(id<UnwiredComposerWindows>)NSApp.delegate openFolderChoiceInWindow:identifier connection:connection profile:profile];
}

// Block Domain… opens the sender's domain block sheet on the Inbox window.
RCT_EXPORT_METHOD(openBlockDomain:(NSString *)identifier sender:(NSDictionary *)sender)
{
  [(id<UnwiredComposerWindows>)NSApp.delegate openBlockDomainInWindow:identifier sender:sender];
}

// The sheet takes its content's height, and shows once it first has one.
RCT_EXPORT_METHOD(fitSheet:(NSString *)identifier height:(double)height)
{
  [(id<UnwiredComposerWindows>)NSApp.delegate fitSheet:identifier height:height];
}

// A sheet's Cancel, its finished action, or a choice no longer offered ends it.
RCT_EXPORT_METHOD(closeSheet:(NSString *)identifier)
{
  [(id<UnwiredComposerWindows>)NSApp.delegate closeSheet:identifier];
}

// Every Inbox window's Settings entry points open the one Settings window, as Command-, does.
RCT_EXPORT_METHOD(openSettings:(nonnull NSNumber *)requestSerial)
{
  [NSApp sendAction:NSSelectorFromString(@"showSettings:") to:NSApp.delegate from:requestSerial];
}

void UnwiredForgetComposerTyping(NSString *identifier);

// The composer's controls end marks the body shows for typing ahead of JavaScript.
RCT_EXPORT_METHOD(forgetComposerTyping:(NSString *)identifier)
{
  UnwiredForgetComposerTyping(identifier);
}

void UnwiredShowComposerSelection(NSString *identifier, NSRange range, NSColor *color);

// The body shows the selection the Link Editor links while the editor has focus.
RCT_EXPORT_METHOD(showComposerSelection:(NSString *)identifier selection:(NSDictionary *)selection color:(id)color)
{
  NSUInteger start = [RCTConvert NSUInteger:selection[@"start"]];
  NSUInteger end = [RCTConvert NSUInteger:selection[@"end"]];
  UnwiredShowComposerSelection(identifier, NSMakeRange(start, end > start ? end - start : 0), [RCTConvert NSColor:color]);
}

NSDictionary *UnwiredComposerCharacterFrame(NSString *identifier, NSUInteger index);

// The composer reports what its body's selected list items allow, and nothing once it closes.
RCT_EXPORT_METHOD(setComposerIndents:(NSString *)body outdent:(BOOL)outdent indent:(BOOL)indent)
{
  if (outdent || indent) {
    composerIndents()[body] = @[@(outdent), @(indent)];
  } else {
    [composerIndents() removeObjectForKey:body];
  }
}

// An Inbox window's reader reports whether it shows formatted mail, and not once it closes.
RCT_EXPORT_METHOD(setMessageZoomable:(NSString *)identifier zoomable:(BOOL)zoomable)
{
  if (zoomable) {
    [zoomableWindows() addObject:identifier];
  } else {
    [zoomableWindows() removeObject:identifier];
  }
}

// An Inbox window's reader reports whether it can print its open message, and not once it closes.
RCT_EXPORT_METHOD(setMessagePrintable:(NSString *)identifier printable:(BOOL)printable)
{
  if (printable) {
    [printableWindows() addObject:identifier];
  } else {
    [printableWindows() removeObject:identifier];
  }
}

// An Inbox window reports while its list is selecting messages, and not once it ends.
RCT_EXPORT_METHOD(setInboxSelecting:(NSString *)identifier selecting:(BOOL)selecting)
{
  if (selecting) {
    [selectingWindows() addObject:identifier];
  } else {
    [selectingWindows() removeObject:identifier];
  }
}

// Print… for the reader's open message: the system print panel as a sheet on the window, for the
// page JavaScript prepared. Resolves once the panel closes, printed or cancelled, and at once
// while another sheet is open; rejects when the page could not be laid out.
RCT_EXPORT_METHOD(printMessage:(NSString *)identifier html:(NSString *)html title:(NSString *)title
                  resolver:(RCTPromiseResolveBlock)resolve rejecter:(RCTPromiseRejectBlock)reject)
{
  NSWindow *window = windowNamed(identifier);
  if (window == nil || !window.isVisible) {
    reject(@"unavailable", nil, nil);
    return;
  }
  if (window.attachedSheet != nil) {
    resolve(nil);
    return;
  }
  [UnwiredMessagePrint print:html title:title destination:nil window:window resolver:resolve rejecter:reject];
}

// Export as PDF… for the reader's open message: the system save panel as a sheet on the window,
// named after `title`, then the page JavaScript prepared saved there as a paginated PDF. Resolves
// once the PDF is written or the panel is cancelled, and at once while another sheet is open;
// rejects when the page could not be laid out or written.
RCT_EXPORT_METHOD(exportMessagePDF:(NSString *)identifier html:(NSString *)html title:(NSString *)title
                  resolver:(RCTPromiseResolveBlock)resolve rejecter:(RCTPromiseRejectBlock)reject)
{
  NSWindow *window = windowNamed(identifier);
  if (window == nil || !window.isVisible) {
    reject(@"unavailable", nil, nil);
    return;
  }
  if (window.attachedSheet != nil) {
    resolve(nil);
    return;
  }
  NSSavePanel *panel = [NSSavePanel savePanel];
  panel.allowedContentTypes = @[UTTypePDF];
  // A file name cannot hold a slash or a colon, and a subject such as "Contract.docx" keeps its own
  // ending before the PDF's.
  NSCharacterSet *separators = [NSCharacterSet characterSetWithCharactersInString:@"/:"];
  NSString *name = [[title componentsSeparatedByCharactersInSet:separators] componentsJoinedByString:@"-"];
  if (name.length > 0 && [name.pathExtension caseInsensitiveCompare:@"pdf"] != NSOrderedSame) {
    name = [name stringByAppendingString:@".pdf"];
  }
  panel.nameFieldStringValue = name;
  [panel beginSheetModalForWindow:window completionHandler:^(NSModalResponse response) {
    if (response != NSModalResponseOK || panel.URL == nil) {
      resolve(nil);
      return;
    }
    [UnwiredMessagePrint print:html title:title destination:panel.URL window:window resolver:resolve rejecter:reject];
  }];
}

// Where the body shows a character, for a menu opened under it; null once it is gone. An index that
// is NaN, negative or beyond NSUInteger is refused, since casting it is undefined behavior.
RCT_EXPORT_METHOD(composerCharacterFrame:(NSString *)identifier index:(double)index resolver:(RCTPromiseResolveBlock)resolve rejecter:(RCTPromiseRejectBlock)reject)
{
  if (!(index >= 0 && index < (double)NSUIntegerMax)) {
    reject(@"invalid-index", nil, nil);
    return;
  }
  resolve(UnwiredComposerCharacterFrame(identifier, (NSUInteger)index) ?: (id)kCFNull);
}

// The Settings window closes itself once no Inbox can open, as after signing out.
RCT_EXPORT_METHOD(closeSettings)
{
  [NSApp sendAction:NSSelectorFromString(@"closeSettings:") to:NSApp.delegate from:nil];
}

// The Settings window's palette returns to an Inbox window, as Window > Show Inbox does.
RCT_EXPORT_METHOD(focusInbox)
{
  [NSApp sendAction:NSSelectorFromString(@"focusInbox:") to:NSApp.delegate from:nil];
}

// Show in Finder for a copy the person saved: Finder opens its folder with the file selected.
RCT_EXPORT_METHOD(showInFinder:(NSString *)url)
{
  NSURL *file = [NSURL URLWithString:url];
  if (file.isFileURL) [NSWorkspace.sharedWorkspace activateFileViewerSelectingURLs:@[ file ]];
}

RCT_EXPORT_METHOD(setWindowProfile:(NSString *)identifier profile:(NSString *)profile)
{
  NSWindow *window = windowNamed(identifier);
  // A report still queued when its window closed would keep the Profile closing forgot.
  if (window.contentViewController == nil) return;
  windowProfiles()[identifier] = profile;
  [window invalidateRestorableState];
}

// Show Sidebar / Hide Sidebar: AppKit animates the Inbox window's sidebar, unless Reduce Motion is on.
RCT_EXPORT_METHOD(toggleSidebar:(NSString *)identifier)
{
  NSSplitViewController *split = (NSSplitViewController *)windowNamed(identifier).contentViewController;
  if (![split isKindOfClass:NSSplitViewController.class]) return;
  NSSplitViewItem *sidebar = split.splitViewItems.firstObject;
  if (sidebar.behavior != NSSplitViewItemBehaviorSidebar) return;
  if (NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion) {
    sidebar.collapsed = !sidebar.collapsed;
  } else {
    [split toggleSidebar:nil];
  }
}

RCT_EXPORT_METHOD(restoreFocus:(NSString *)identifier)
{
  NSWindow *window = windowNamed(identifier);
  if (window == nil) return;
  NSView *view = [savedResponders() objectForKey:window];
  [savedResponders() removeObjectForKey:window];
  // Only a control still in this window gets focus back.
  if (view.window == window) {
    [window makeFirstResponder:view];
  }
}

#if UNWIRED_NATIVE_TESTING
// The typing journey's notes from the Draft editor page (#2962), timed on the page's clock in
// milliseconds since 1970. They become text-edit and text-drawn records on CLOCK_UPTIME_RAW, as the
// app's text view probe writes them, with the key window display's frame interval. One offset
// converts every note, so notes the page timed alike stay in order.
RCT_EXPORT_METHOD(recordPageProbe:(NSDictionary *)note)
{
  static double offset;
  static dispatch_once_t measured;
  dispatch_once(&measured, ^{
    offset = NSDate.date.timeIntervalSince1970 * 1000 - clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1e6;
  });
  NSMutableDictionary *extra = [@{@"uptime": @([note[@"epoch"] doubleValue] - offset), @"source": @"page"} mutableCopy];
  if (note[@"frameEpoch"] != nil) {
    NSScreen *screen = NSApp.keyWindow.screen ?: NSScreen.mainScreen;
    extra[@"frameStart"] = @([note[@"frameEpoch"] doubleValue] - offset);
    extra[@"milliseconds"] = @(1000.0 / MAX(screen.maximumFramesPerSecond, 1));
  }
  if (note[@"text"] != nil) extra[@"text"] = note[@"text"];
  if (note[@"marks"] != nil) extra[@"marks"] = note[@"marks"];
  [(id<UnwiredLifecycle>)NSApp.delegate recordLifecycle:note[@"event"] extra:extra];
}

// The selection-change journey measures from each key press to the mount of the format bar's
// commit that shows its selection. The commit's layout effect calls this before Fabric mounts it:
// React Native queues the mount at the end of the JavaScript task, after this call on the main
// queue, so the record waits for that surface's next mount.
RCT_EXPORT_METHOD(recordSelectionShown:(BOOL)linkable rootTag:(double)rootTag)
{
  _selectionRootTag = (NSInteger)rootTag;
  _selectionLinkable = linkable;
  if (!_observingMounts) {
    _observingMounts = YES;
    [(id<UnwiredLifecycle>)NSApp.delegate observeMounts:self];
  }
}

- (void)didMountComponentsWithRootTag:(NSInteger)rootTag
{
  if (rootTag != _selectionRootTag) return;
  _selectionRootTag = 0;
  [(id<UnwiredLifecycle>)NSApp.delegate recordLifecycle:@"selection-shown"
      extra:@{@"uptime": @(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1e6), @"linkable": @(_selectionLinkable)}];
}
#endif
@end
